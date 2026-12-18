unit Freefall.Backend.Win.Dpi;

{ Process-level DPI awareness, once, before any window work. The plan wants
  PER_MONITOR_AWARE_V2 so every coordinate we hand the wire is a physical
  pixel and the log takes scale = 1. System.Win.HighDpi already picks the
  right call per OS build (PMv2 on Win10 >= 1703, per-monitor below, plain
  DPI on 8.1); this thin wrapper only reports what happened. }

interface

uses
  System.Win.HighDpi, Winapi.Windows;

{ Establish DPI awareness if the process is not aware yet. ADetail describes
  the outcome ('already-aware', 'set', 'refused'). False only when the OS
  refused and awareness is still missing. }
function FFEnsureProcessDpiAware(out ADetail: string): Boolean;

implementation

function FFEnsureProcessDpiAware(out ADetail: string): Boolean;
begin
  if IsDpiAware then
  begin
    ADetail := 'already-aware';
    Result := True;
  end
  else if SetHighDpiAware then
  begin
    ADetail := 'set';
    Result := True;
  end
  else
  begin
    ADetail := 'refused';
    Result := False;
  end;
end;

end.