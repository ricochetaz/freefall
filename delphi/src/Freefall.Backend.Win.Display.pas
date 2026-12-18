unit Freefall.Backend.Win.Display;

{ Monitor enumeration for the real capture backend (IFFCapture.Displays /
  DisplayBounds). Coordinates are physical pixels because the process is
  per-monitor DPI aware (Freefall.Backend.Win.Dpi): GetMonitorInfo's rects
  need no virtualisation and the wire scale stays 1.0. EnumDisplayMonitors
  drives the crawl, GetMonitorInfoW fills each rect. The RTL baoMONITORINFO
  omits szDevice, so a local struct with the device name is declared here. }

interface

uses
  System.SysUtils, Winapi.Windows, Winapi.MultiMon;

{ Current monitors: physical rects plus device names (\\.\DISPLAY1 ...),
  leftmost monitor first. Returns the count. }
function FFEnumerateDisplays(out ARects: TArray<TRect>;
  out ADeviceNames: TArray<string>): Integer;

implementation

type
  { Local copy of MONITORINFO - the RTL record drops szDevice. }
  TFFMonitorInfo = record
    cbSize: DWORD;
    rcMonitor: TRect;
    rcWork: TRect;
    dwFlags: DWORD;
    szDevice: array[0..31] of WideChar;
  end;

function GetMonitorInfoW(_hMonitor: HMONITOR; var _lpInfo: TFFMonitorInfo): BOOL;
  stdcall;
  external user32 name 'GetMonitorInfoW';

var
  FRects: TArray<TRect>;
  FNames: TArray<string>;
  FCount: Integer;

function MonitorCollectProc(_hm: HMONITOR; _dc: HDC; _r: PRect;
  _l: LPARAM): Boolean; stdcall;
var
  Info: TFFMonitorInfo;
  Len: Integer;
begin
  Result := True; { keep enumerating even if one monitor fails }
  Info.cbSize := SizeOf(Info);
  if not GetMonitorInfoW(_hm, Info) then
    Exit;
  Inc(FCount);
  SetLength(FRects, FCount);
  SetLength(FNames, FCount);
  FRects[FCount - 1] := Info.rcMonitor;
  Len := 0;
  while (Len < 32) and (Info.szDevice[Len] <> #0) do
    Inc(Len);
  SetString(FNames[FCount - 1], PWideChar(@Info.szDevice[0]), Len);
end;

function FFEnumerateDisplays(out ARects: TArray<TRect>;
  out ADeviceNames: TArray<string>): Integer;
begin
  FCount := 0;
  SetLength(FRects, 0);
  SetLength(FNames, 0);
  EnumDisplayMonitors(0, nil, @MonitorCollectProc, 0);
  SetLength(ARects, FCount);
  if FCount > 0 then
    Move(FRects[0], ARects[0], FCount * SizeOf(TRect));
  if FCount > 0 then
    ADeviceNames := FNames
  else
    SetLength(ADeviceNames, 0);
  Result := FCount;
end;

end.