unit Freefall.Backend.Win.Capture;

{ The real IFFCapture for Windows. Full-screen Grab primarily uses DXGI
  desktop duplication (IDXGIOutput1::DuplicateOutput): the desktop is copied
  into a staging texture, read back as BGRA, and handed to the same finisher
  as the GDI path. Duplication state (D3D11 device + context + duplication +
  staging texture) is cached in the capture object and rebuilt lazily when
  the target display changes or the device dies; several consecutive failed
  acquisitions tear it down and park the DXGI path briefly. When duplication
  is unavailable (no WDDM desktop, RDP, protected content, ...) Grab falls
  back to the GDI route (GetDC(0) + BitBlt), so a frame always comes back on
  a working display. Plan semantics mirror Freefall.Backend.Fakes: HasKeep
  blacks out everything outside the keep rects (global coordinates), Region
  crops to a sub-rectangle (global coordinates, all-zero means the whole
  monitor). Frames go through Freefall.Images: downscale to <= 1920 wide,
  JPEG quality band 70-80. The Private path (APlan.HasKeep) leaves DXGI alone:
  it enumerates the bound target's own top windows, PrintWindow-ladder each,
  composites them on black over the plan's region, stamps the frame with the
  plan's owner, and fails closed when nothing capturable is on screen - never
  a fallback to the monitor (mirrors clients/windows/src/win/capture.rs).
  StartTime on Windows entries stays 0 - the process-probe stage pins it, so
  window selection filters by pid only. }

interface

uses
  System.SysUtils, System.Math, Winapi.Windows, Winapi.DXGI,
  Winapi.DXGI1_2, Winapi.D3D11, Winapi.D3DCommon, Winapi.DxgiFormat,
  Freefall.Backend, Freefall.Privacy, Freefall.Protocol.Types,
  Freefall.Images, Freefall.Backend.Win.Display,
  Freefall.Backend.Win.WindowList, Freefall.Backend.Win.Capture.Window;

type
  TFFWinCapture = class(TInterfacedObject, IFFCapture)
  private
    { Cached desktop-duplication state. FDup is rebuilt lazily; all handles
      are interface-referenced COM objects, freed by nilling the fields. }
    FDup: IDXGIOutputDuplication;
    FDevice: ID3D11Device;
    FContext: ID3D11DeviceContext;
    FStaging: ID3D11Texture2D;
    FStagingW, FStagingH: Cardinal;
    FIndex: Cardinal;        { display FDup was opened for; valid while FDup <> nil }
    FFails: Integer;         { consecutive failed acquisitions/grabs }
    FCooldown: Integer;      { Grabs that skip the DXGI path after a give-up }
    procedure ResetDuplication;
    function EnsureDuplication(ADisplay: Cardinal): Boolean;
    function EnsureStaging(AWidth, AHeight: Cardinal): Boolean;
    function ReadDesktop(const AResource: IDXGIResource; AOriginX, AOriginY,
      AW, AH: Integer; var ABitmap: TFFBitmap): Boolean;
    function GrabDup(ADisplay: Cardinal; const ADispRect, ACropRect: TRect;
      const APlan: TFFCapturePlan; out AFrame: TFFFrame;
      out AErr: string): Boolean;
    function GrabDesk(const ACropRect: TRect; const APlan: TFFCapturePlan;
      out AFrame: TFFFrame; out AErr: string): Boolean;
    { Private-mode grab: the bound target's own windows, PrintWindow-laddered,
      composited on black over the region; fails closed, never the monitor. }
    function GrabPrivate(const APlan: TFFCapturePlan; const ACropRect: TRect;
      out AFrame: TFFFrame; out AErr: string): Boolean;
    { JPEG-encode ABitmap, state the post-downscale geometry and stamp the
      frame owner from the plan. }
    function EncodeBitmap(const ABitmap: TFFBitmap;
      const APlan: TFFCapturePlan; out AFrame: TFFFrame;
      out AErr: string): Boolean;
  public
    procedure Refresh;
    function Displays: TArray<TFFDisplayInfo>;
    function DisplayBounds(ADisplay: Cardinal; out ARect: TFFRect4): Boolean;
    function Windows: TArray<TFFWindowInfo>;
    function Grab(ADisplay: Cardinal; const APlan: TFFCapturePlan;
      out AFrame: TFFFrame; out AErr: string): Boolean;
  end;

function FFMakeWinCapture: IFFCapture;

implementation

const
  { Per-acquisition wait; a Grab retries this many times before enough
    waiting gives up on duplication and takes the GDI route. }
  FF_DUP_TIMEOUT_MS = 150;
  FF_DUP_ATTEMPTS = 3;
  { After this many failed acquisitions the duplication is torn down and
    the DXGI path is parked for the next this-many Grabs. }
  FF_DUP_GIVEUP = 3;
  FF_DUP_COOLDOWN = 5;

procedure TFFWinCapture.Refresh;
begin
  { Displays re-read the monitors live on every call; the duplication handle
    is revalidated on demand - a dropped display surfaces as a device error
    and the next Grab rebuilds from scratch. }
end;

function TFFWinCapture.Displays: TArray<TFFDisplayInfo>;
var
  Rects: TArray<TRect>;
  Names: TArray<string>;
  I, Count: Integer;
begin
  Count := FFEnumerateDisplays(Rects, Names);
  SetLength(Result, Count);
  for I := 0 to Count - 1 do
  begin
    Result[I].Id := Cardinal(I);
    Result[I].WidthPt := Rects[I].Right - Rects[I].Left;
    Result[I].HeightPt := Rects[I].Bottom - Rects[I].Top;
    Result[I].Scale := 1; { physical pixels, no logical point conversion }
    Result[I].Origin[0] := Rects[I].Left;
    Result[I].Origin[1] := Rects[I].Top;
  end;
end;

function TFFWinCapture.DisplayBounds(ADisplay: Cardinal;
  out ARect: TFFRect4): Boolean;
var
  Rects: TArray<TRect>;
  Names: TArray<string>;
  Index, Count: Integer;
begin
  Result := False;
  ARect[0] := 0;
  ARect[1] := 0;
  ARect[2] := 0;
  ARect[3] := 0;
  Count := FFEnumerateDisplays(Rects, Names);
  Index := Integer(ADisplay);
  if (Index < 0) or (Index >= Count) then
    Exit;
  ARect[0] := Rects[Index].Left;
  ARect[1] := Rects[Index].Top;
  ARect[2] := Rects[Index].Right - Rects[Index].Left;
  ARect[3] := Rects[Index].Bottom - Rects[Index].Top;
  Result := True;
end;

function TFFWinCapture.Windows: TArray<TFFWindowInfo>;
var
  Tops: TArray<TFFTopWindow>;
  Count, I: Integer;
begin
  Count := FFEnumerateTopWindows(Tops);
  SetLength(Result, Count);
  for I := 0 to Count - 1 do
  begin
    Result[I].Owner.Pid := Tops[I].Pid;
    Result[I].Owner.StartTime := 0; { pinned by the probe stage, later }
    Result[I].Rect[0] := Tops[I].Bounds.Left;
    Result[I].Rect[1] := Tops[I].Bounds.Top;
    Result[I].Rect[2] := Tops[I].Bounds.Right - Tops[I].Bounds.Left;
    Result[I].Rect[3] := Tops[I].Bounds.Bottom - Tops[I].Bounds.Top;
    Result[I].OnScreen := True;
  end;
end;

procedure TFFWinCapture.ResetDuplication;
begin
  FDup := nil;
  FStaging := nil;
  FStagingW := 0;
  FStagingH := 0;
  FContext := nil;
  FDevice := nil;
end;

function TFFWinCapture.EnsureDuplication(ADisplay: Cardinal): Boolean;
var
  Factory: IDXGIFactory1;
  Adapter: IDXGIAdapter;
  Output: IDXGIOutput;
  Output1: IDXGIOutput1;
  Desc: TDXGIOutputDesc;
  Rects: TArray<TRect>;
  Names: TArray<string>;
  Count, A, O: Integer;
  Found: Boolean;
  Levels: array[0..2] of D3D_FEATURE_LEVEL;
  FL: D3D_FEATURE_LEVEL;
  HR: HResult;
begin
  Result := (FDup <> nil) and (FIndex = ADisplay);
  if Result then
    Exit;
  ResetDuplication;

  Count := FFEnumerateDisplays(Rects, Names);
  if (Count <= 0) or (Integer(ADisplay) >= Count) then
    Exit;

  HR := CreateDXGIFactory1(IID_IDXGIFactory1, Factory);
  if HR <> S_OK then
    Exit;

  { Walk adapters and their outputs looking for the one whose desktop
    coordinates cover this display (physical pixels). }
  Found := False;
  A := 0;
  repeat
    HR := Factory.EnumAdapters(A, Adapter);
    if HR <> S_OK then
      Break;
    Inc(A);
    O := 0;
    repeat
      HR := Adapter.EnumOutputs(O, Output);
      if HR <> S_OK then
        Break;
      Inc(O);
      if Output.GetDesc(Desc) = S_OK then
        if (Desc.DesktopCoordinates.Left = Rects[ADisplay].Left) and
           (Desc.DesktopCoordinates.Top = Rects[ADisplay].Top) and
           (Desc.DesktopCoordinates.Right = Rects[ADisplay].Right) and
           (Desc.DesktopCoordinates.Bottom = Rects[ADisplay].Bottom) then
        begin
          Found := True;
          Break;
        end;
    until Found;
  until Found;
  if not Found then
    Exit;

  Levels[0] := D3D_FEATURE_LEVEL_11_0;
  Levels[1] := D3D_FEATURE_LEVEL_10_1;
  Levels[2] := D3D_FEATURE_LEVEL_10_0;
  HR := D3D11CreateDevice(Adapter, D3D_DRIVER_TYPE_HARDWARE, 0,
    D3D11_CREATE_DEVICE_BGRA_SUPPORT, @Levels, Length(Levels),
    D3D11_SDK_VERSION, FDevice, FL, FContext);
  if (HR <> S_OK) or (FDevice = nil) or (FContext = nil) then
  begin
    ResetDuplication;
    Exit;
  end;

  if Output.QueryInterface(IID_IDXGIOutput1, Output1) <> S_OK then
  begin
    ResetDuplication;
    Exit;
  end;
  if Output1.DuplicateOutput(FDevice, FDup) <> S_OK then
  begin
    ResetDuplication;
    Exit;
  end;
  FIndex := ADisplay;
  Result := True;
end;

function TFFWinCapture.EnsureStaging(AWidth, AHeight: Cardinal): Boolean;
var
  Desc: D3D11_TEXTURE2D_DESC;
begin
  Result := (FStaging <> nil) and (FStagingW = AWidth) and (FStagingH = AHeight);
  if Result then
    Exit;
  FStaging := nil;
  FillChar(Desc, SizeOf(Desc), 0);
  Desc.Width := AWidth;
  Desc.Height := AHeight;
  Desc.MipLevels := 1;
  Desc.ArraySize := 1;
  Desc.Format := DXGI_FORMAT_B8G8R8A8_UNORM;
  Desc.SampleDesc.Count := 1;
  Desc.SampleDesc.Quality := 0;
  Desc.MiscFlags := 0;
  Desc.Usage := D3D11_USAGE_STAGING;
  Desc.BindFlags := 0;
  Desc.CPUAccessFlags := D3D11_MAP_READ;
  Result := S_OK = FDevice.CreateTexture2D(Desc, nil, FStaging);
  if Result then
  begin
    FStagingW := AWidth;
    FStagingH := AHeight;
  end
  else
    FStaging := nil;
end;

function TFFWinCapture.ReadDesktop(const AResource: IDXGIResource;
  AOriginX, AOriginY, AW, AH: Integer; var ABitmap: TFFBitmap): Boolean;
var
  Texture: ID3D11Texture2D;
  TexDesc: D3D11_TEXTURE2D_DESC;
  Mapped: D3D11_MAPPED_SUBRESOURCE;
  Src: PByte;
  Y: Integer;
  HR: HResult;
begin
  Result := False;
  ABitmap := Default(TFFBitmap);
  if not FFMakeBitmap(AW, AH, ABitmap) then
    Exit;
  HR := AResource.QueryInterface(IID_ID3D11Texture2D, Texture);
  if HR <> S_OK then
    Exit;
  Texture.GetDesc(TexDesc);
  if (Cardinal(TexDesc.Width) < Cardinal(AOriginX + AW)) or
     (Cardinal(TexDesc.Height) < Cardinal(AOriginY + AH)) then
    Exit;
  if not EnsureStaging(TexDesc.Width, TexDesc.Height) then
    Exit;
  FContext.CopyResource(FStaging, Texture);
  HR := FContext.Map(FStaging, 0, D3D11_MAP_READ, 0, Mapped);
  if HR <> S_OK then
    Exit;
  try
    Src := PByte(Mapped.pData);
    for Y := 0 to AH - 1 do
      Move(Src[(AOriginY + Y) * Integer(Mapped.RowPitch) + AOriginX * 4],
        ABitmap.Pix[Y * AW * 4], AW * 4);
  finally
    FContext.Unmap(FStaging, 0);
  end;
  Result := True;
end;

function TFFWinCapture.GrabDup(ADisplay: Cardinal; const ADispRect,
  ACropRect: TRect; const APlan: TFFCapturePlan; out AFrame: TFFFrame;
  out AErr: string): Boolean;
var
  Info: TDXGIOutduplFrameInfo;
  Resource: IDXGIResource;
  Bitmap: TFFBitmap;
  Attempt: Integer;
  HR: HResult;
begin
  Result := False;
  AErr := '';
  if not EnsureDuplication(ADisplay) then
  begin
    Inc(FFails);
    if FFails >= FF_DUP_GIVEUP then
    begin
      ResetDuplication;
      FFails := 0;
      FCooldown := FF_DUP_COOLDOWN;
    end;
    Exit;
  end;

  for Attempt := 1 to FF_DUP_ATTEMPTS do
  begin
    Resource := nil;
    HR := FDup.AcquireNextFrame(FF_DUP_TIMEOUT_MS, Info, Resource);
    if (HR = S_OK) and (Resource <> nil) then
      try
        if ReadDesktop(Resource, ACropRect.Left - ADispRect.Left,
            ACropRect.Top - ADispRect.Top, ACropRect.Right - ACropRect.Left,
            ACropRect.Bottom - ACropRect.Top, Bitmap) then
        begin
          FFails := 0;
          Result := EncodeBitmap(Bitmap, APlan, AFrame, AErr);
          Break;
        end;
      finally
        FDup.ReleaseFrame;
        Resource := nil;
      end;
  end;

  if not Result then
  begin
    Inc(FFails);
    if FFails >= FF_DUP_GIVEUP then
    begin
      ResetDuplication;
      FFails := 0;
      FCooldown := FF_DUP_COOLDOWN;
    end;
  end;
end;

function TFFWinCapture.GrabDesk(const ACropRect: TRect;
  const APlan: TFFCapturePlan; out AFrame: TFFFrame; out AErr: string): Boolean;
var
  ScreenDC, MemDC: HDC;
  DIB: HBITMAP;
  OldBmp: HGDIOBJ;
  Info: TBitmapInfo;
  PV: Pointer;
  Bitmap: TFFBitmap;
begin
  Result := False;
  AErr := '';
  AFrame := Default(TFFFrame);

  ScreenDC := GetDC(0);
  DIB := 0;
  PV := nil;
  try
    FillChar(Info, SizeOf(Info), 0);
    Info.bmiHeader.biSize := SizeOf(Info.bmiHeader);
    Info.bmiHeader.biWidth := ACropRect.Right - ACropRect.Left;
    Info.bmiHeader.biHeight := -(ACropRect.Bottom - ACropRect.Top); { top-down }
    Info.bmiHeader.biPlanes := 1;
    Info.bmiHeader.biBitCount := 32;
    DIB := CreateDIBSection(ScreenDC, Info, DIB_RGB_COLORS, PV, 0, 0);
    if (DIB = 0) or (PV = nil) then
    begin
      AErr := 'CreateDIBSection failed';
      Exit;
    end;
    MemDC := CreateCompatibleDC(0);
    if MemDC = 0 then
    begin
      AErr := 'CreateCompatibleDC failed';
      Exit;
    end;
    OldBmp := SelectObject(MemDC, DIB);
    try
      if not BitBlt(MemDC, 0, 0, ACropRect.Right - ACropRect.Left,
          ACropRect.Bottom - ACropRect.Top, ScreenDC, ACropRect.Left,
          ACropRect.Top, SRCCOPY) then
      begin
        AErr := 'BitBlt failed';
        Exit;
      end;
    finally
      SelectObject(MemDC, OldBmp);
      DeleteDC(MemDC);
    end;
    if not FFMakeBitmap(ACropRect.Right - ACropRect.Left,
        ACropRect.Bottom - ACropRect.Top, Bitmap) then
    begin
      AErr := 'bitmap allocation failed';
      Exit;
    end;
    Move(PV^, Bitmap.Pix[0], Length(Bitmap.Pix));
  finally
    if DIB <> 0 then
      DeleteObject(DIB);
    ReleaseDC(0, ScreenDC);
  end;
  Result := EncodeBitmap(Bitmap, APlan, AFrame, AErr);
end;

function TFFWinCapture.EncodeBitmap(const ABitmap: TFFBitmap;
  const APlan: TFFCapturePlan; out AFrame: TFFFrame; out AErr: string): Boolean;
var
  FW, FH: Cardinal;
begin
  Result := False;
  AErr := '';

  { Encode. FFEncodeJpeg downscales to <= 1920 wide itself; the frame
    meta must state the post-downscale geometry. }
  if not FFEncodeJpeg(ABitmap, 0, AFrame.Jpeg) then
  begin
    AErr := 'jpeg encode failed';
    Exit;
  end;
  FW := Cardinal(ABitmap.Width);
  FH := Cardinal(ABitmap.Height);
  if FW > FF_MAX_WIRE_WIDTH then
  begin
    FH := (FH * FF_MAX_WIRE_WIDTH) div FW;
    FW := FF_MAX_WIRE_WIDTH;
  end;
  AFrame.Width := FW;
  AFrame.Height := FH;
  { Full-screen frames carry no owner; a Private frame is attributed to the
    bound instance the plan names (FrameGuard then checks it). }
  AFrame.HasOwner := APlan.HasOwner;
  AFrame.Owner := APlan.Owner;
  Result := True;
end;

function TFFWinCapture.GrabPrivate(const APlan: TFFCapturePlan;
  const ACropRect: TRect; out AFrame: TFFFrame; out AErr: string): Boolean;
var
  Tops: TArray<TFFTopWindow>;
  Mine: TArray<TFFTopWindow>;
  Count, I: Integer;
  Canvas: TFFBitmap;
  Notes: string;
begin
  Result := False;
  AErr := '';
  AFrame := Default(TFFFrame);

  if not APlan.HasOwner then
  begin
    AErr := 'capture: Private mode without a bound target';
    Exit;
  end;

  { The bound target's own top windows, z-order preserved (topmost first, the
    order FFEnumerateTopWindows yields). Filtering by pid only: the start-time
    pin waits for the process-probe stage, and a pid collision is caught by the
    FrameGuard on the frame it stamps. }
  Count := FFEnumerateTopWindows(Tops);
  SetLength(Mine, 0);
  for I := 0 to Count - 1 do
    if Tops[I].Pid = APlan.Owner.Pid then
    begin
      SetLength(Mine, Length(Mine) + 1);
      Mine[High(Mine)] := Tops[I];
    end;

  if Length(Mine) = 0 then
  begin
    AErr := 'capture: no window of the target app on screen';
    Exit;
  end;

  { Composite on black over the region; a hung/blank/failed window is skipped
    inside the ladder, and nothing painted is an honest failure (fail closed). }
  if not FFComposeWindowCanvas(ACropRect, Mine, Canvas, Notes) then
  begin
    AErr := 'capture: no window of the target app on screen';
    if Notes <> '' then
      AErr := AErr + ' (' + Notes + ')';
    Exit;
  end;

  Result := EncodeBitmap(Canvas, APlan, AFrame, AErr);
end;

function TFFWinCapture.Grab(ADisplay: Cardinal; const APlan: TFFCapturePlan;
  out AFrame: TFFFrame; out AErr: string): Boolean;
var
  Rects: TArray<TRect>;
  Names: TArray<string>;
  Index, Count: Integer;
  DispRect, CropRect: TRect;
  CL, CT, CR, CB: Integer;
begin
  Result := False;
  AErr := '';
  AFrame := Default(TFFFrame);

  Count := FFEnumerateDisplays(Rects, Names);
  Index := Integer(ADisplay);
  if (Count <= 0) or (Index < 0) or (Index >= Count) then
  begin
    AErr := 'display ' + IntToStr(ADisplay) + ' not found (' +
      IntToStr(Count) + ' attached)';
    Exit;
  end;
  DispRect := Rects[Index];

  { Region crop (global coordinates). All-zero Region means "the monitor". }
  CropRect := DispRect;
  if (APlan.Region[2] > 0) and (APlan.Region[3] > 0) then
  begin
    CL := Max(Round(APlan.Region[0]), DispRect.Left);
    CT := Max(Round(APlan.Region[1]), DispRect.Top);
    CR := Min(Round(APlan.Region[0]) + Round(APlan.Region[2]), DispRect.Right);
    CB := Min(Round(APlan.Region[1]) + Round(APlan.Region[3]), DispRect.Bottom);
    if (CR <= CL) or (CB <= CT) then
    begin
      AErr := 'region lies outside the display';
      Exit;
    end;
    CropRect.Left := CL;
    CropRect.Top := CT;
    CropRect.Right := CR;
    CropRect.Bottom := CB;
  end;

  { Private mode (HasKeep): composite the bound target's own windows on black,
    never the monitor. Fails closed when nothing capturable is on screen. }
  if APlan.HasKeep then
    Exit(GrabPrivate(APlan, CropRect, AFrame, AErr));

  { Prefer duplication; it stays cached, so steady-state captures cost one
    GPU copy. Any failure here falls straight to the GDI route. }
  if FCooldown > 0 then
    Dec(FCooldown)
  else if GrabDup(ADisplay, DispRect, CropRect, APlan, AFrame, AErr) then
    Exit(True);
  Result := GrabDesk(CropRect, APlan, AFrame, AErr);
end;

function FFMakeWinCapture: IFFCapture;
begin
  Result := TFFWinCapture.Create;
end;

end.