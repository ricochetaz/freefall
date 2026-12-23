unit Freefall.UI.Overlay;

{ Layered on-screen overlay that paints the ink marks the brain puts on the
  drawing board (stage 7b). A topmost, click-through, never-activated window
  spanning the virtual desktop, excluded from capture so the brain's screenshots
  stay clean (WDA_EXCLUDEFROMCAPTURE). Pixels come from Freefall.InkRender.

  Compile-verified only: whether the pixels and window actually appear on the
  desktop needs a live display and can't be checked headlessly. The client
  hands us the board's live marks (TFFOverlay.UpdateMarks) after each pump; a
  clear is Esc -> client.SendDrawCleared + TFFOverlay.ClearAll. }

interface

uses
  Winapi.Windows, System.SysUtils, System.Classes, Forms,
  Freefall.Ink, Freefall.InkRender, Freefall.Images;

const
  { Window style bits (values fixed by the Win32 SDK). }
  WALayered = $00080000;
  WATransparent = $00000020;
  WATopMost = $00000008;
  WANoActivate = $08000000;
  WAToolWindow = $00000080;

  { Blend helper values. }
  AC_SRC_OVER = 0;
  AC_SRC_ALPHA = 2;
  ULW_ALPHA = $00000002;
  WDA_EXCLUDEFROMCAPTURE = $00000011;
  BI_RGB = 0;
  DIB_RGB_COLORS = 0;

type
  TFFOverlay = class
  strict private
    FForm: TForm;
    FBmpBits: Pointer;
    FBmpH: HBITMAP;
    FDC: HDC;
    FW, FH: Integer;
    procedure EnsureWindow;
    procedure Repaint(const AMarks: TArray<TFFInkMark>);
    procedure TearDownWindow;
  public
    constructor Create;
    destructor Destroy; override;

    { Redraw the overlay with exactly these marks (transparent elsewhere). }
    procedure UpdateMarks(const AMarks: TArray<TFFInkMark>);
    { Wipe the board. }
    procedure ClearAll;
  end;

implementation

{ UpdateLayeredWindow(hwnd, hdcDest, ppos, psize, hdcSrc, pposSrc, colorKey,
  pBlend, flags) - the source bitmap is a per-pixel-alpha 32bpp DIB. }
function UpdateLayeredWindow(hwnd: HWND; hdcDst: HDC; pptDst: PPoint;
  psize: PSize; hdcSrc: HDC; pptSrc: PPoint; crKey: COLORREF;
    pBlend: PByte; dwFlags: DWORD): BOOL; stdcall;
  external user32 name 'UpdateLayeredWindow';

function SetWindowDisplayAffinity(hwnd: HWND; affinity: DWORD): BOOL; stdcall;
  external user32 name 'SetWindowDisplayAffinity';

constructor TFFOverlay.Create;
begin
  inherited Create;
  FForm := nil;
  FBmpBits := nil;
  FBmpH := 0;
  FDC := 0;
  FW := 0;
  FH := 0;
end;

destructor TFFOverlay.Destroy;
begin
  TearDownWindow;
  inherited Destroy;
end;

procedure TFFOverlay.EnsureWindow;
var
  Ex: DWORD;
  Bmi: TBitmapInfo;
  CPos: TPoint;
begin
  if FForm <> nil then
    Exit;
  FW := GetSystemMetrics(SM_CXVIRTUALSCREEN);
  FH := GetSystemMetrics(SM_CYVIRTUALSCREEN);
  CPos.X := GetSystemMetrics(SM_XVIRTUALSCREEN);
  CPos.Y := GetSystemMetrics(SM_YVIRTUALSCREEN);
  if (FW <= 0) or (FH <= 0) then
    Exit;

  FForm := TForm.Create(nil);
  FForm.FormStyle := fsStayOnTop;
  FForm.BorderStyle := bsNone;
  FForm.Left := CPos.X;
  FForm.Top := CPos.Y;
  FForm.Width := FW;
  FForm.Height := FH;

  { Touching .Handle forces the window to exist so the style can be written. }
  Ex := DWORD(GetWindowLong(FForm.Handle, GWL_EXSTYLE));
  Ex := Ex or WALayered or WATransparent or WATopMost or WANoActivate
    or WAToolWindow;
  SetWindowLong(FForm.Handle, GWL_EXSTYLE, Longint(Ex));
  SetWindowDisplayAffinity(FForm.Handle, WDA_EXCLUDEFROMCAPTURE);

  { 32bpp top-down DIB: the per-pixel alpha channel carries the ink. }
  FillChar(Bmi, SizeOf(Bmi), 0);
  Bmi.bmiHeader.biSize := SizeOf(Bmi.bmiHeader);
  Bmi.bmiHeader.biWidth := FW;
  Bmi.bmiHeader.biHeight := -FH;
  Bmi.bmiHeader.biPlanes := 1;
  Bmi.bmiHeader.biBitCount := 32;
  Bmi.bmiHeader.biCompression := BI_RGB;
  FDC := CreateCompatibleDC(0);
  FBmpH := CreateDIBSection(FDC, Bmi, DIB_RGB_COLORS, FBmpBits, 0, 0);
  if FBmpH <> 0 then
    SelectObject(FDC, FBmpH);
end;

procedure TFFOverlay.TearDownWindow;
begin
  if FBmpH <> 0 then
  begin
    DeleteObject(FBmpH);
    FBmpH := 0;
    FBmpBits := nil;
  end;
  if FDC <> 0 then
  begin
    DeleteDC(FDC);
    FDC := 0;
  end;
  if FForm <> nil then
  begin
    FForm.Free;
    FForm := nil;
  end;
end;

procedure TFFOverlay.Repaint(const AMarks: TArray<TFFInkMark>);
var
  Canvas: TFFBitmap;
  Blend: array[0..3] of Byte;
  Src: TPoint;
  Dst: TPoint;
  Size: TSize;
begin
  EnsureWindow;
  if (FBmpH = 0) or (FW <= 0) or (FH <= 0) then
    Exit;

  { Always render into a fresh zeroed bitmap (empty marks = fully transparent)
    and blit it to the DIB's alpha channel. }
  Canvas.Width := 0;
  Canvas.Height := 0;
  Canvas.Pix := nil;
  if not FFRenderInkBoard(AMarks, FW, FH, Canvas) then
    Exit;
  if Length(Canvas.Pix) >= FW * FH * 4 then
    CopyMemory(FBmpBits, @Canvas.Pix[0], FW * FH * 4);

  Blend[0] := AC_SRC_OVER;
  Blend[1] := 0;
  Blend[2] := $FF;
  Blend[3] := AC_SRC_ALPHA;
  Src.X := 0;
  Src.Y := 0;
  Dst.X := GetSystemMetrics(SM_XVIRTUALSCREEN);
  Dst.Y := GetSystemMetrics(SM_YVIRTUALSCREEN);
  Size.cx := FW;
  Size.cy := FH;
  UpdateLayeredWindow(FForm.Handle, 0, @Dst, @Size, FDC, @Src, 0,
    @Blend, ULW_ALPHA);
end;

procedure TFFOverlay.UpdateMarks(const AMarks: TArray<TFFInkMark>);
begin
  Repaint(AMarks);
end;

procedure TFFOverlay.ClearAll;
begin
  Repaint([]);
end;

end.