unit Freefall.Backend.Win.Hooks;

{ The user-input monitor: WH_KEYBOARD_LL and WH_MOUSE_LL on a thread of their
  own, ported from clients/windows/src/hooks.rs (the pure mapping) and
  clients/windows/src/win/monitor.rs (the thread). Every event is passed on
  (CallNextHookEx); a copy is queued for the owner to drain, which is where
  the Rust session pumps its channel. Events the agent itself posted carry
  FFEventTag in dwExtraInfo, so the count and the arbiter ignore them.
  Background mode posts window messages that never pass through these hooks.

  When the message loop fails, the monitor marks itself lost: Esc twice can
  no longer be seen, so draining also reports two Esc presses (fail-safe) and
  the typing count reports FF_HOOKS_LOST_COUNT (typing stops at once). }

interface

uses
  System.SysUtils, System.Classes, System.SyncObjs, Winapi.Windows,
  Freefall.Safety;

const
  { Message codes the hooks recognise, the mirrors of hooks.rs. WM_QUIT
    lives in Winapi.Messages rather than Winapi.Windows, so it gets its
    own copy here. }
  FF_WM_QUIT = $0012;
  FF_WM_KEYDOWN = $0100;
  FF_WM_KEYUP = $0101;
  FF_WM_SYSKEYDOWN = $0104;
  FF_WM_SYSKEYUP = $0105;
  FF_WM_MOUSEMOVE = $0200;
  FF_WM_LBUTTONDOWN = $0201;
  FF_WM_LBUTTONUP = $0202;
  FF_WM_RBUTTONDOWN = $0204;
  FF_WM_RBUTTONUP = $0205;
  FF_WM_MBUTTONDOWN = $0207;
  FF_WM_MBUTTONUP = $0208;
  FF_WM_MOUSEWHEEL = $020A;
  FF_WM_MOUSEHWHEEL = $020E;
  FF_WM_XBUTTONDOWN = $020B;
  FF_WM_XBUTTONUP = $020C;
  FF_VK_ESCAPE = $1B;

  { What the typing count reports once the hooks are lost: stops typing at
    once. Same number as Freefall.Keys FFHooksLostCount. }
  FF_HOOKS_LOST_COUNT: UInt64 = $FFFFFFFFFFFFFFFF;

type
  { The low-level hook structures: Winapi carries none of them, so the SDK
    layout is mirrored here (field order verified by probe). }
  TFFKBDLLHOOKSTRUCT = record
    vkCode: Cardinal;
    scanCode: Cardinal;
    flags: Cardinal;
    time: Cardinal;
    dwExtraInfo: ULONG_PTR;
  end;

  TFFMSLLHOOKSTRUCT = record
    pt: TPoint;
    mouseData: Cardinal;
    flags: Cardinal;
    time: Cardinal;
    dwExtraInfo: ULONG_PTR;
  end;

  { Named pointer types: casting a value to the anonymous '^RECORD' form is
    a compiler error, these are what works. }
  PFFKBDLLHOOKSTRUCT = ^TFFKBDLLHOOKSTRUCT;
  PFFMSLLHOOKSTRUCT = ^TFFMSLLHOOKSTRUCT;

  { What a GetMessageW result means for a message loop: a message to dispatch
    (non-zero), WM_QUIT (0), or an error (-1). Treating -1 as a message, the
    way BOOL reads it, spins the loop forever. Mirrors hooks::Pumped. }
  TFFPumped = (pmpMessage, pmpQuit, pmpFailed);

  { One installed monitor. Create through FFStartMonitor, destroy the result. }
  TFFHookMonitor = class
  private
    FThreadID: Cardinal;   { 0 until the hook thread announces itself }
    FHookKb: HHOOK;
    FHookMs: HHOOK;
    FInstallErr: string;
    FDone: TEvent;         { signalled when the hook thread is done }
    constructor Create;
  public
    destructor Destroy; override;
    { Everything the user did since the last call. If the hook thread died,
      Esc twice can no longer be seen: two Esc presses are reported instead
      (fail-safe). Mirrors Monitor::drain. }
    procedure Drain(out AEvents: TArray<TFFUserEvent>);
  end;

{ What a GetMessageW result means for a message loop. Mirrors hooks::pumped. }
function FFPumped(AMsgResult: Integer): TFFPumped;

{ When the hook thread dies, Esc twice can no longer be seen: the session
  stops as if the user pressed it (fail-safe), and the run ends. Mirrors
  hooks::hooks_lost: two Esc presses, untagged, 10 ms apart. }
function FFHooksLost(ANow: Double): TArray<TFFUserEvent>;

{ Input that stops a typed line in drive mode: a key or button press or a
  scroll by the user, not the agent's own tagged input. Releases and plain
  pointer moves do not count. Mirrors hooks::counts_as_user_input. }
function FFCountsAsUserInput(const AEvent: TFFUserEvent): Boolean;

{ KBDLLHOOKSTRUCT fields to an event; AExtra is dwExtraInfo. Mirrors
  hooks::keyboard: WM_SYSKEY* count as key events, Esc tagged as Escape. }
function FFKeyboardEvent(AWParam: Cardinal; AVk: Cardinal; AExtra: Int64;
  ANow: Double; out AEvent: TFFUserEvent): Boolean;

{ MSLLHOOKSTRUCT fields to an event; AExtra is dwExtraInfo. Mirrors
  hooks::mouse: unknown messages yield no event. }
function FFMouseEvent(AWParam: Cardinal; AExtra: Int64; ANow: Double;
  out AEvent: TFFUserEvent): Boolean;

{ The user-input count; FF_HOOKS_LOST_COUNT once the hooks are lost (Esc
  twice can no longer be seen, so typing stops). Mirrors
  win::monitor::user_input_count. }
function FFUserInputCount: UInt64;

{ Install both hooks on their own thread, one monitor per process. The thread
  runs a message loop every event passes through (CallNextHookEx). The 5
  second handshake reports install failures and a thread that never started:
  'monitor: cannot install the low-level hooks' / 'monitor: hook thread did
  not start'. Destroy posts FF_WM_QUIT; the thread unhooks itself. Mirrors
  win::monitor starting and Monitor's Drop. }
function FFStartMonitor(out AErr: string): TFFHookMonitor;

implementation

const
  FF_START_TIMEOUT_MS = 5000;
  FF_STOP_TIMEOUT_MS = 5000;

var
  { Guards the monitor state below; created in initialization. }
  FStateLock: TCriticalSection;
  { Set once the message loop failed; drain reports it and clears it. }
  FLost: Boolean;
  { User key presses, button presses and scrolls, on the hook thread. }
  FUserCount: UInt64;
  { Events waiting for the owner to drain. }
  FQueue: TArray<TFFUserEvent>;
  { Clock origin from monitor start; 0 until the monitor starts. }
  FQpc0: Int64;
  FQpcFreq: Int64;

{ GetMessageW through an Integer return: the Winapi BOOL declaration hides
  the -1 error, which would spin the loop forever. }
function FFGetMessageW(var lpMsg: TMsg; hWnd: HWND; wFilterMin: Cardinal;
  wFilterMax: Cardinal): Integer; stdcall;
  external user32 name 'GetMessageW';

function FFNow: Double;
var
  T: Int64;
begin
  Result := 0;
  if (FQpc0 = 0) or (FQpcFreq = 0) then
    Exit;
  if not QueryPerformanceCounter(T) then
    Exit;
  Result := Double(T - FQpc0) / Double(FQpcFreq);
end;

procedure FFPush(const AEvent: TFFUserEvent);
var
  N: Integer;
begin
  FStateLock.Enter;
  try
    if FFCountsAsUserInput(AEvent) then
      Inc(FUserCount);
    N := Length(FQueue);
    SetLength(FQueue, N + 1);
    FQueue[N] := AEvent;
  finally
    FStateLock.Leave;
  end;
end;

function FFPumped(AMsgResult: Integer): TFFPumped;
begin
  if AMsgResult = 0 then
    Result := pmpQuit
  else if AMsgResult = -1 then
    Result := pmpFailed
  else
    Result := pmpMessage;
end;

function FFHooksLost(ANow: Double): TArray<TFFUserEvent>;
  procedure Add(AT: Double);
  begin
    SetLength(Result, Length(Result) + 1);
    Result[High(Result)].Kind := ukekKeyDownEscape;
    Result[High(Result)].Tag := 0;
    Result[High(Result)].At := AT;
  end;
begin
  SetLength(Result, 0);
  Add(ANow);
  Add(ANow + 0.01);
end;

function FFCountsAsUserInput(const AEvent: TFFUserEvent): Boolean;
begin
  Result := (AEvent.Tag <> FFEventTag) and
    (AEvent.Kind in [ukekKeyDown, ukekKeyDownEscape, ukekMouseDown,
      ukekScroll]);
end;

function FFKeyboardEvent(AWParam: Cardinal; AVk: Cardinal; AExtra: Int64;
  ANow: Double; out AEvent: TFFUserEvent): Boolean;
begin
  if (AWParam = FF_WM_KEYDOWN) or (AWParam = FF_WM_SYSKEYDOWN) then
  begin
    if AVk = FF_VK_ESCAPE then
      AEvent.Kind := ukekKeyDownEscape
    else
      AEvent.Kind := ukekKeyDown;
  end
  else if (AWParam = FF_WM_KEYUP) or (AWParam = FF_WM_SYSKEYUP) then
    AEvent.Kind := ukekKeyUp
  else
    Exit(False);
  AEvent.Tag := AExtra;
  AEvent.At := ANow;
  Result := True;
end;

function FFMouseEvent(AWParam: Cardinal; AExtra: Int64; ANow: Double;
  out AEvent: TFFUserEvent): Boolean;
begin
  if AWParam = FF_WM_MOUSEMOVE then
    AEvent.Kind := ukekMouseMove
  else if (AWParam = FF_WM_LBUTTONDOWN) or (AWParam = FF_WM_RBUTTONDOWN) or
    (AWParam = FF_WM_MBUTTONDOWN) or (AWParam = FF_WM_XBUTTONDOWN) then
    AEvent.Kind := ukekMouseDown
  else if (AWParam = FF_WM_LBUTTONUP) or (AWParam = FF_WM_RBUTTONUP) or
    (AWParam = FF_WM_MBUTTONUP) or (AWParam = FF_WM_XBUTTONUP) then
    AEvent.Kind := ukekMouseUp
  else if (AWParam = FF_WM_MOUSEWHEEL) or (AWParam = FF_WM_MOUSEHWHEEL) then
    AEvent.Kind := ukekScroll
  else
    Exit(False);
  AEvent.Tag := AExtra;
  AEvent.At := ANow;
  Result := True;
end;

function FFUserInputCount: UInt64;
begin
  if FLost then
    Exit(FF_HOOKS_LOST_COUNT);
  Result := FUserCount;
end;

function FFKeyboardHook(NCode: Integer; WParam: WPARAM;
  LParam: LPARAM): LRESULT; stdcall;
var
  K: PFFKBDLLHOOKSTRUCT;
  Ev: TFFUserEvent;
begin
  if NCode = HC_ACTION then
  begin
    K := PFFKBDLLHOOKSTRUCT(LParam);
    if FFKeyboardEvent(Cardinal(WParam), K.vkCode, Int64(K.dwExtraInfo),
      FFNow, Ev) then
      FFPush(Ev);
  end;
  { Always pass the event on; the monitor never swallows input. }
  Result := CallNextHookEx(0, NCode, WParam, LParam);
end;

function FFMouseHook(NCode: Integer; WParam: WPARAM;
  LParam: LPARAM): LRESULT; stdcall;
var
  M: PFFMSLLHOOKSTRUCT;
  Ev: TFFUserEvent;
begin
  if NCode = HC_ACTION then
  begin
    M := PFFMSLLHOOKSTRUCT(LParam);
    if FFMouseEvent(Cardinal(WParam), Int64(M.dwExtraInfo), FFNow, Ev) then
      FFPush(Ev);
  end;
  Result := CallNextHookEx(0, NCode, WParam, LParam);
end;

{ The hook thread: install both hooks on this thread (the thread must run the
  message loop they need), then pump until FF_WM_QUIT or a failed GetMessageW. }
procedure FFRunMonitor(M: TFFHookMonitor; Ready: TEvent);
var
  Mod0: HINST;
  Kb, Ms: HHOOK;
  Msg: TMsg;
  R: Integer;
begin
  try
    M.FThreadID := GetCurrentThreadId;
    Mod0 := GetModuleHandleW(nil);
    Kb := SetWindowsHookExW(WH_KEYBOARD_LL, FFKeyboardHook, Mod0, 0);
    Ms := SetWindowsHookExW(WH_MOUSE_LL, FFMouseHook, Mod0, 0);
    if (Kb = 0) or (Ms = 0) then
    begin
      if Kb <> 0 then
        UnhookWindowsHookEx(Kb);
      if Ms <> 0 then
        UnhookWindowsHookEx(Ms);
      M.FInstallErr := 'monitor: cannot install the low-level hooks';
      Ready.SetEvent;
      Exit;
    end;
    M.FHookKb := Kb;
    M.FHookMs := Ms;
    Ready.SetEvent;
    repeat
      R := FFGetMessageW(Msg, 0, 0, 0);
      case FFPumped(R) of
        pmpQuit:
          Break;
        pmpFailed:
          begin
            { Never spin on -1: end the loop and mark the hooks lost. }
            FStateLock.Enter;
            try
              FLost := True;
            finally
              FStateLock.Leave;
            end;
            Break;
          end;
      else
        begin
          TranslateMessage(Msg);
          DispatchMessageW(Msg);
        end;
      end;
    until False;
  finally
    UnhookWindowsHookEx(M.FHookKb);
    UnhookWindowsHookEx(M.FHookMs);
    { Mark the thread gone before signalling: a late FF_WM_QUIT must not
      reach a thread id another thread may already reuse. }
    M.FThreadID := 0;
    M.FDone.SetEvent;
  end;
end;

constructor TFFHookMonitor.Create;
begin
  inherited Create;
  FThreadID := 0;
  FHookKb := 0;
  FHookMs := 0;
  FInstallErr := '';
  { Manual reset, starts unset: only the hook thread signals it, once. }
  FDone := TEvent.Create(nil, False, False, '');
end;

destructor TFFHookMonitor.Destroy;
begin
  if FThreadID <> 0 then
  begin
    { Ends the hook thread's message loop; it unhooks itself. }
    PostThreadMessageW(FThreadID, FF_WM_QUIT, 0, 0);
    FDone.WaitFor(FF_STOP_TIMEOUT_MS);
  end;
  FDone.Free;
  inherited;
end;

procedure TFFHookMonitor.Drain(out AEvents: TArray<TFFUserEvent>);
var
  Lost: TArray<TFFUserEvent>;
  N: Integer;
begin
  SetLength(AEvents, 0);
  SetLength(Lost, 0);
  FStateLock.Enter;
  try
    if Length(FQueue) > 0 then
    begin
      SetLength(AEvents, Length(FQueue));
      Move(FQueue[0], AEvents[0], Length(FQueue) * SizeOf(TFFUserEvent));
      SetLength(FQueue, 0);
    end;
    if FLost then
    begin
      FLost := False;
      Lost := FFHooksLost(FFNow);
    end;
  finally
    FStateLock.Leave;
  end;
  if Length(Lost) > 0 then
  begin
    N := Length(AEvents);
    SetLength(AEvents, N + Length(Lost));
    Move(Lost[0], AEvents[N], Length(Lost) * SizeOf(TFFUserEvent));
  end;
end;

function FFStartMonitor(out AErr: string): TFFHookMonitor;
var
  M: TFFHookMonitor;
  Ready: TEvent;
  Thread: TThread;
  Abandoned: Boolean;
begin
  AErr := '';
  Result := nil;
  Abandoned := False;
  FQpc0 := 0;
  FQpcFreq := 0;
  { Clock for event times; FFNow stays 0 until the monitor starts. }
  if QueryPerformanceFrequency(FQpcFreq) then
    QueryPerformanceCounter(FQpc0);
  M := TFFHookMonitor.Create;
  { Manual reset, starts unset: the hook thread signals once it is ready. }
  Ready := TEvent.Create(nil, False, False, '');
  try
    Thread := TThread.CreateAnonymousThread(
      procedure
      begin
        FFRunMonitor(M, Ready);
      end);
    Thread.Start;
    if Ready.WaitFor(FF_START_TIMEOUT_MS) = wrSignaled then
    begin
      if M.FInstallErr = '' then
      begin
        Result := M;
        M := nil;
      end
      else
      begin
        { The thread has finished by now; only its report is left. }
        M.FDone.WaitFor(FF_STOP_TIMEOUT_MS);
        AErr := M.FInstallErr;
      end;
    end
    else
    begin
      { The thread never reported. Ask it to stop; if it will not answer at
        all, keep the monitor alive rather than free it under a thread that
        may still touch it. }
      if M.FThreadID <> 0 then
        PostThreadMessageW(M.FThreadID, FF_WM_QUIT, 0, 0);
      if M.FDone.WaitFor(FF_STOP_TIMEOUT_MS) = wrSignaled then
        AErr := 'monitor: hook thread did not start'
      else
      begin
        Abandoned := True;
        AErr := 'monitor: hook thread did not start';
      end;
    end;
  finally
    if not Abandoned then
    begin
      Ready.Free;
      if M <> nil then
        M.Free;
    end;
  end;
end;

initialization
  FStateLock := TCriticalSection.Create;

finalization
  FStateLock.Free;

end.