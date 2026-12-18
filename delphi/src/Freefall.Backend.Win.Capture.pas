unit Freefall.Backend.Win.Capture;

{ The real IFFCapture for Windows. Full-screen Grab reads the monitor's
  rectangle straight off the virtual desktop (GetDC(0) + BitBlt), so every
  attached monitor works without extra plumbing. The planned upgrade is
  DXGI desktop duplication (IDXGIOutput1::DuplicateOutput, change gating,
  2-5 fps); it keeps this IFFCapture surface, so nothing above notices.
  Plan semantics mirror Freefall.Backend.Fakes: HasKeep blacks out
  everything outside the keep rects (global coordinates), Region crops to
  a sub-rectangle (global coordinates, all-zero means the whole monitor).
  Frames go through Freefall.Images: downscale to <= 1920 wide, JPEG
  quality band 70-80. Private-mode compositing lives in
  Freefall.Backend.Win.Capture.Window and joins Grab when target bindings
  land (stage 3). StartTime on Windows entries stays 0 - the process-probe
  stage pins it. }

interface

uses
  System.SysUtils, System.Math, Winapi.Windows, Freefall.Backend,
  Freefall.Privacy, Freefall.Protocol.Types, Freefall.Images,
  Freefall.Backend.Win.Display, Freefall.Backend.Win.WindowList;

type
  TFFWinCapture = class(TInterfacedObject, IFFCapture)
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

procedure TFFWinCapture.Refresh;
begin
  { Displays re-read the monitors live on every call; nothing to reset. }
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

function TFFWinCapture.Grab(ADisplay: Cardinal; const APlan: TFFCapturePlan;
  out AFrame: TFFFrame; out AErr: string): Boolean;
var
  Rects: TArray<TRect>;
  Names: TArray<string>;
  Index, Count: Integer;
  DL, DT, DR, DB, BL, BT, BR, BB: Integer;
  GX0, GY0, GX1, GY1: Integer;
  ScreenDC, MemDC: HDC;
  OldBmp: HGDIOBJ;
  DIB: HBITMAP;
  Info: TBitmapInfo;
  PV: Pointer;
  Bitmap: TFFBitmap;
  CX, CY, K, KX0, KY0, KX1, KY1: Integer;
  Cover: Boolean;
  FW, FH: Cardinal;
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

  { Monitor rect, physical pixels. }
  DL := Rects[Index].Left;
  DT := Rects[Index].Top;
  DR := Rects[Index].Right;
  DB := Rects[Index].Bottom;
  BL := DL;
  BT := DT;
  BR := DR;
  BB := DB;

  { Region crop (global coordinates). All-zero Region means "the monitor". }
  if (APlan.Region[2] > 0) and (APlan.Region[3] > 0) then
  begin
    GX0 := Round(APlan.Region[0]);
    GY0 := Round(APlan.Region[1]);
    GX1 := GX0 + Round(APlan.Region[2]);
    GY1 := GY0 + Round(APlan.Region[3]);
    BL := Max(GX0, DL);
    BT := Max(GY0, DT);
    BR := Min(GX1, DR);
    BB := Min(GY1, DB);
    if (BR <= BL) or (BB <= BT) then
    begin
      AErr := 'region lies outside the display';
      Exit;
    end;
  end;

  { Grab the cropped rectangle straight off the virtual desktop. }
  ScreenDC := GetDC(0);
  DIB := 0;
  PV := nil;
  try
    FillChar(Info, SizeOf(Info), 0);
    Info.bmiHeader.biSize := SizeOf(Info.bmiHeader);
    Info.bmiHeader.biWidth := BR - BL;
    Info.bmiHeader.biHeight := -(BB - BT); { top-down }
    Info.bmiHeader.biPlanes := 1;
    Info.bmiHeader.biBitCount := 32;
    DIB := CreateDIBSection(ScreenDC, Info, DIB_RGB_COLORS, PV, 0, 0);
    if (DIB = 0) or (PV = nil) then
    begin
      AErr := 'CreateDIBSection failed';
      Exit;
    end;
    MemDC := CreateCompatibleDC(0);
    OldBmp := SelectObject(MemDC, DIB);
    try
      if not BitBlt(MemDC, 0, 0, BR - BL, BB - BT, ScreenDC, BL, BT, SRCCOPY) then
      begin
        AErr := 'BitBlt failed';
        Exit;
      end;
    finally
      SelectObject(MemDC, OldBmp);
      DeleteDC(MemDC);
    end;
    if not FFMakeBitmap(BR - BL, BB - BT, Bitmap) then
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

  { Keep-mask: black out everything outside the keep rects (global px).
    Per-pixel scan; the keep list is tiny, this is not a hot path. }
  if APlan.HasKeep and (Length(APlan.Keep) > 0) then
  begin
    for CY := 0 to Bitmap.Height - 1 do
      for CX := 0 to Bitmap.Width - 1 do
      begin
        GX0 := BL + CX;
        GY0 := BT + CY;
        Cover := False;
        for K := 0 to High(APlan.Keep) do
        begin
          KX0 := Round(APlan.Keep[K][0]);
          KY0 := Round(APlan.Keep[K][1]);
          KX1 := KX0 + Round(APlan.Keep[K][2]);
          KY1 := KY0 + Round(APlan.Keep[K][3]);
          if (GX0 >= KX0) and (GX0 < KX1) and (GY0 >= KY0) and (GY0 < KY1) then
          begin
            Cover := True;
            Break;
          end;
        end;
        if not Cover then
        begin
          K := (CY * Bitmap.Width + CX) * 4;
          Bitmap.Pix[K] := 0;
          Bitmap.Pix[K + 1] := 0;
          Bitmap.Pix[K + 2] := 0;
          Bitmap.Pix[K + 3] := 0;
        end;
      end;
  end;

  { Encode. FFEncodeJpeg downscales to <= 1920 wide itself; the frame
    meta must state the post-downscale geometry. }
  if not FFEncodeJpeg(Bitmap, 0, AFrame.Jpeg) then
  begin
    AErr := 'jpeg encode failed';
    Exit;
  end;
  FW := Bitmap.Width;
  FH := Bitmap.Height;
  if FW > FF_MAX_WIRE_WIDTH then
  begin
    FH := (FH * FF_MAX_WIRE_WIDTH) div FW;
    FW := FF_MAX_WIRE_WIDTH;
  end;
  AFrame.Width := FW;
  AFrame.Height := FH;
  AFrame.HasOwner := False;
  Result := True;
end;

function FFMakeWinCapture: IFFCapture;
begin
  Result := TFFWinCapture.Create;
end;

end.