unit Freefall.Backend.Win.WindowList;

{ Top-level window enumeration for screen capture, plus the two Win32 calls
  the Private-mode capture needs that Winapi.Windows does not carry:
  PrintWindow and IsHungAppWindow. Filters follow the stage-2 plan:
  EnumWindows, then IsWindowVisible, !IsIconic, not DWM-cloaked, and a
  non-empty title. Bounds prefer DWMWA_EXTENDED_FRAME_BOUNDS (no invisible
  resize borders) and fall back to GetWindowRect. All coordinates are
  physical pixels: the process must be per-monitor DPI aware before any
  capture (see Freefall.Backend.Win.Dpi). }

interface

uses
  System.SysUtils, Winapi.Windows, Winapi.DwmApi;

const
  FF_PW_CLIENTONLY = $1;             { PW_CLIENTONLY }
  FF_PW_RENDERFULLCONTENT = $2;      { PW_RENDERFULLCONTENT }
  FF_DWMWA_CLOAKED = 14;
  FF_DWMWA_EXTENDED_FRAME_BOUNDS = 9;

{ PrintWindow(hwnd, hdc, flags) - PaintWindow's friend: renders the window's
  content into hdc without showing it. Declared here because Winapi.Windows
  omits it. Under a DPI-aware process the bitmap handed to hdc is physical. }
function PrintWindow(_hWnd: HWND; _hdcBlt: HDC; _nFlags: UINT): BOOL; stdcall;
  external user32 name 'PrintWindow';

{ True while the app behind hwnd is hung. PrintWindow on such a window can
  block the caller forever, so every capture pass must skip these first. }
function IsHungAppWindow(_hWnd: HWND): BOOL; stdcall;
  external user32 name 'IsHungAppWindow';

type
  { One top-level window as the capture layer sees it. EnumWindows yields
    top of z-order first; the harness keeps that order as the paint order.
    Bounds are physical pixels; StartTime stays 0 until the process-probe
    stage pins the owner binding. }
  TFFTopWindow = record
    Hwnd: HWND;
    Pid: Cardinal;
    Title: string;
    Bounds: TRect;
  end;

{ Enumerate capturable top-level windows. AWindows receives the z-order
  list, the result is the count. Single-threaded use; buffers are global. }
function FFEnumerateTopWindows(out AWindows: TArray<TFFTopWindow>): Integer;

{ Physical bounds of one window: DWM extended frame bounds, else
  GetWindowRect. Both give physical pixels under a DPI-aware process. }
function FFWindowPhysicalBounds(_hWnd: HWND; out ARect: TRect): Boolean;

implementation

const
  FF_ENUM_GROW = 128;

var
  FEnumBuf: TArray<TFFTopWindow>;
  FEnumCount: Integer;

function FFWindowPhysicalBounds(_hWnd: HWND; out ARect: TRect): Boolean;
begin
  if DwmGetWindowAttribute(_hWnd, FF_DWMWA_EXTENDED_FRAME_BOUNDS, @ARect,
      SizeOf(ARect)) = S_OK then
    Result := True
  else
    Result := GetWindowRect(_hWnd, ARect);
end;

function ReadWindowTitle(_hWnd: HWND): string;
var
  Len: Integer;
  Buf: string;
begin
  Result := '';
  Len := GetWindowTextLengthW(_hWnd);
  if Len <= 0 then
    Exit;
  { Buf holds Len chars (plus the implicit nul); asking for Len+1 lets the
    API null-terminate inside our buffer without overflowing it. }
  SetLength(Buf, Len);
  GetWindowTextW(_hWnd, PChar(Buf), Len + 1);
  SetString(Result, PChar(Buf), Len);
end;

function IsCloaked(_hWnd: HWND): Boolean;
var
  Cloaked: DWORD;
begin
  Result := False;
  if DwmGetWindowAttribute(_hWnd, FF_DWMWA_CLOAKED, @Cloaked,
      SizeOf(Cloaked)) = S_OK then
    Result := Cloaked <> 0;
end;

procedure CollectWindow(_hWnd: HWND; _lParam: LPARAM); stdcall;
var
  Entry: TFFTopWindow;
  Pid: DWORD;
begin
  if not IsWindowVisible(_hWnd) then Exit;
  if IsIconic(_hWnd) then Exit;
  if IsCloaked(_hWnd) then Exit;
  if GetWindowThreadProcessId(_hWnd, Pid) = 0 then Exit;
  Entry.Title := ReadWindowTitle(_hWnd);
  if Entry.Title = '' then Exit;
  if not FFWindowPhysicalBounds(_hWnd, Entry.Bounds) then Exit;
  Entry.Hwnd := _hWnd;
  Entry.Pid := Pid;
  if FEnumCount = Length(FEnumBuf) then
    SetLength(FEnumBuf, FEnumCount + FF_ENUM_GROW);
  FEnumBuf[FEnumCount] := Entry;
  Inc(FEnumCount);
end;

function FFEnumerateTopWindows(out AWindows: TArray<TFFTopWindow>): Integer;
var
  I: Integer;
begin
  FEnumCount := 0;
  SetLength(FEnumBuf, 0);
  EnumWindows(@CollectWindow, 0);
  SetLength(AWindows, FEnumCount);
  { Element-wise copy, not Move: TFFTopWindow.Title is a managed string.
    Move would alias the same string buffers into both arrays without a
    reference increment, so whichever array finalizes first frees the
    titles and the other is left with dangling pointers (double free). }
  for I := 0 to FEnumCount - 1 do
    AWindows[I] := FEnumBuf[I];
  Result := FEnumCount;
end;

end.