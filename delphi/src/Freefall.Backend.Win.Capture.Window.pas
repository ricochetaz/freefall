unit Freefall.Backend.Win.Capture.Window;

{ The stage-2 PrintWindow ladder for Private mode. Rung 1
  PrintWindow(PW_RENDERFULLCONTENT), rung 2 PrintWindow(0), rung 3
  GetWindowDC + BitBlt - stop at the first rung that paints something that
  is not one uniform colour: a solid rectangle is the "blank" answer
  DWM/GPU-composited windows hand back, and an empty frame must never
  reach the brain (fail closed, log the reason instead).
  IsHungAppWindow is checked first, because PrintWindow on a hung window
  blocks the caller forever. Output is top-down BGRA (TFFBitmap from
  Freefall.Images). FFComposeWindowCanvas paints a window list onto a
  black canvas for the requested area, bottom-to-top z-order. }

interface

uses
  System.SysUtils, System.Math, Winapi.Windows, Freefall.Images,
  Freefall.Backend.Win.WindowList;

const
  { Sanity cap: PrintWindow on a ridiculous rectangle would burn memory. }
  FF_PROBE_MAX_DIM = 8192;

type
  { Why the ladder came up empty. }
  TFFWindowFailure = (wfHung, wfBlank, wfFailed);

{ The full ladder for one window. On success ABitmap holds the whole
  window (top-down BGRA) and ARung is 1..3. On failure ARung is 0 and
  AFailure explains why; ABitmap is left empty. }
function FFPrintWindowLadder(_hWnd: HWND; out ABitmap: TFFBitmap;
  out ARung: Integer; out AFailure: TFFWindowFailure): Boolean;

{ Paint AWindows onto a black canvas the size of AArea (physical pixels),
  bottom-to-top z-order so the top window wins overlaps. Blank, hung and
  failed windows are skipped and noted in ANotes; they are never
  composited. False when nothing painted - honest failure instead of an
  all-black frame. }
function FFComposeWindowCanvas(const AArea: TRect;
  const AWindows: TArray<TFFTopWindow>; out ACanvas: TFFBitmap;
  out ANotes: string): Boolean;

implementation

function FFPrintWindowLadder(_hWnd: HWND; out ABitmap: TFFBitmap;
  out ARung: Integer; out AFailure: TFFWindowFailure): Boolean;
var
  Bounds: TRect;
  ScreenDC, MemDC, WinDC: HDC;
  OldBmp: HGDIOBJ;
  DIB: HBITMAP;
  Info: TBitmapInfo;
  PV: Pointer;
  PW, PH: Integer;
  Rung: Integer;
  Ok: Boolean;
  SawBlank: Boolean;
begin
  Result := False;
  ARung := 0;
  ABitmap.Width := 0;
  ABitmap.Height := 0;
  ABitmap.Pix := nil;
  AFailure := wfFailed;
  SawBlank := False;

  { A hung window can block PrintWindow forever - skip the frame. }
  if IsHungAppWindow(_hWnd) then
  begin
    AFailure := wfHung;
    Exit;
  end;

  if not FFWindowPhysicalBounds(_hWnd, Bounds) then
    Exit;
  PW := Bounds.Right - Bounds.Left;
  PH := Bounds.Bottom - Bounds.Top;
  if (PW <= 0) or (PH <= 0) then
    Exit;
  if (PW > FF_PROBE_MAX_DIM) or (PH > FF_PROBE_MAX_DIM) then
    Exit;

  ScreenDC := GetDC(0);
  MemDC := 0;
  DIB := 0;
  OldBmp := 0;
  PV := nil;
  try
    FillChar(Info, SizeOf(Info), 0);
    Info.bmiHeader.biSize := SizeOf(Info.bmiHeader);
    Info.bmiHeader.biWidth := PW;
    Info.bmiHeader.biHeight := -PH; { top-down rows, no flip at the end }
    Info.bmiHeader.biPlanes := 1;
    Info.bmiHeader.biBitCount := 32;
    DIB := CreateDIBSection(ScreenDC, Info, DIB_RGB_COLORS, PV, 0, 0);
    if (DIB = 0) or (PV = nil) then
      Exit;
    MemDC := CreateCompatibleDC(0);
    OldBmp := SelectObject(MemDC, DIB);
    for Rung := 1 to 3 do
    begin
      { Clear the DIB so a failed rung cannot leave the previous rung's
        ghost in the pixels it does not repaint. }
      FillChar(PV^, PW * PH * 4, 0);
      Ok := False;
      case Rung of
        1: Ok := PrintWindow(_hWnd, MemDC, FF_PW_RENDERFULLCONTENT);
        2: Ok := PrintWindow(_hWnd, MemDC, 0);
      else
        begin
          WinDC := GetWindowDC(_hWnd);
          if WinDC <> 0 then
          begin
            try
              Ok := BitBlt(MemDC, 0, 0, PW, PH, WinDC, 0, 0, SRCCOPY);
            finally
              ReleaseDC(_hWnd, WinDC);
            end;
          end;
        end;
      end;

      if Ok then
      begin
        if not FFMakeBitmap(PW, PH, ABitmap) then
          Exit;
        Move(PV^, ABitmap.Pix[0], PW * PH * 4);
        if FFIsUniform(ABitmap) then
        begin
          { Blanking answer: drop it, try the next rung. }
          ABitmap.Width := 0;
          ABitmap.Height := 0;
          ABitmap.Pix := nil;
          SawBlank := True;
        end
        else
        begin
          ARung := Rung;
          Result := True;
          Exit;
        end;
      end;
    end;
  finally
    if MemDC <> 0 then
    begin
      SelectObject(MemDC, OldBmp);
      DeleteDC(MemDC);
    end;
    if DIB <> 0 then
      DeleteObject(DIB);
    ReleaseDC(0, ScreenDC);
  end;

  if not Result and SawBlank then
    AFailure := wfBlank;
end;

function FFComposeWindowCanvas(const AArea: TRect;
  const AWindows: TArray<TFFTopWindow>; out ACanvas: TFFBitmap;
  out ANotes: string): Boolean;
var
  W, H, I, X0, Y0, X1, Y1, Y: Integer;
  Shot: TFFBitmap;
  Rung: Integer;
  Fail: TFFWindowFailure;
  AnyPainted: Boolean;
begin
  Result := False;
  ANotes := '';
  ACanvas.Width := 0;
  ACanvas.Height := 0;
  ACanvas.Pix := nil;

  W := AArea.Right - AArea.Left;
  H := AArea.Bottom - AArea.Top;
  if (W <= 0) or (H <= 0) or (Length(AWindows) = 0) then
    Exit;
  if not FFMakeBitmap(W, H, ACanvas) then
    Exit;
  AnyPainted := False;

  { EnumWindows order is top of z-order first; paint bottom-up so the top
    window wins overlaps. }
  for I := High(AWindows) downto 0 do
  begin
    if not FFPrintWindowLadder(AWindows[I].Hwnd, Shot, Rung, Fail) then
    begin
      if ANotes <> '' then
        ANotes := ANotes + '; ';
      case Fail of
        wfHung: ANotes := ANotes + 'hung';
        wfBlank: ANotes := ANotes + 'blank';
      else
        ANotes := ANotes + 'failed';
      end;
      Continue;
    end;
    X0 := Max(AWindows[I].Bounds.Left, AArea.Left);
    Y0 := Max(AWindows[I].Bounds.Top, AArea.Top);
    X1 := Min(AWindows[I].Bounds.Right, AArea.Right);
    Y1 := Min(AWindows[I].Bounds.Bottom, AArea.Bottom);
    if (X1 <= X0) or (Y1 <= Y0) then
      Continue; { window sits outside the area }
    for Y := Y0 to Y1 - 1 do
      Move(Shot.Pix[((Y - AWindows[I].Bounds.Top) * Shot.Width +
            (X0 - AWindows[I].Bounds.Left)) * 4],
        ACanvas.Pix[((Y - AArea.Top) * W + (X0 - AArea.Left)) * 4],
        (X1 - X0) * 4);
    AnyPainted := True;
  end;

  Result := AnyPainted;
  if not Result then
    ANotes := 'no capturable window content';
end;

end.