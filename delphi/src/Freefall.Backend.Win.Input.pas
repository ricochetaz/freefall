unit Freefall.Backend.Win.Input;

{ Input backend, ported from clients/windows/src/win/input.rs. Background
  mode: window messages posted to the bound target only - the window under
  the point, checked against the target's pid and start time, the target's
  focused window for keys - so the pointer never moves and nothing reaches
  the foreground app. Drive mode: SendInput records tagged with FFEventTag
  in dwExtraInfo, refused while the user holds a modifier, kept on the
  target's window in Private mode; what the agent holds is tracked and
  released (FFDrive, ReleaseWith). }

interface

uses
  System.SysUtils, Winapi.Windows, Freefall.Backend, Freefall.Background,
  Freefall.Keys, Freefall.Plan, Freefall.Privacy, Freefall.Protocol.Types,
  Freefall.Safety;

type
  { The real IFFInput; the headless tests use Freefall.Backend.Fakes
    instead. This is the only unit that touches Win32 for input. }
  TFFWinInput = class(TInterfacedObject, IFFInput)
  private
    FHeld: TFFHeld;
    function Drive(const AEvents: TArray<TFFPlannedEvent>;
      AHasTarget: Boolean; const ATarget: TFFTargetBinding;
      out AErr: string): Boolean;
    function ReleaseWith(const AUseLetGo: Boolean;
      out AReleased: TFFStringArray; out AErr: string): Boolean;
  public
    constructor Create;
    destructor Destroy; override;
    function Name: string;
    function Post(const AEvents: TArray<TFFPlannedEvent>; AMode: TFFMode;
      AHasTarget: Boolean; const ATarget: TFFTargetBinding; out AVia: string;
      out AErr: string): Boolean;
    function HeldNames: TFFStringArray;
    function ReleaseAll(out AReleased: TFFStringArray; out AErr: string): Boolean;
    function LetGo(out AReleased: TFFStringArray; out AErr: string): Boolean;
  end;

implementation

uses
  Freefall.Backend.Win.Probe, Freefall.Backend.Win.Hooks;

{ The char message keyboard text arrives as in background mode. }
const
  FF_WM_CHAR = $0102;

{ GetAsyncKeyState's high bit: the key is down right now. }
function FFIsKeyDown(AVk: Word): Boolean;
begin
  Result := GetAsyncKeyState(Integer(AVk)) < 0;
end;

{ Floor of a global point, as Rust's f64::floor: down for negatives too. }
function FFFloorCoord(V: Double): Integer;
var
  T: Integer;
begin
  T := Trunc(V);
  if T > V then
    Dec(T);
  Result := T;
end;

{ The extended virtual keys, so message lparams carry the same bit. }
function FFInExtendedVks(AVk: Word): Boolean;
var
  I: Integer;
begin
  for I := 0 to High(FFExtendedVks) do
    if FFExtendedVks[I] = AVk then
      Exit(True);
  Result := False;
end;

{ The window is the bound instance's (same pid, same start time). }
function FFOwnedBy(AHwnd: HWND; const ATarget: TFFTargetBinding): Boolean;
var
  Start: UInt64;
begin
  Result := (AHwnd <> 0) and (FFPidOf(AHwnd) = ATarget.Pid)
    and FFStartTimeRaw(ATarget.Pid, Start) and (Start = ATarget.StartTime);
end;

{ The names joined for the blocked-release message, as Rust's join(", "). }
function FFJoinNames(const ANames: TFFStringArray): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to High(ANames) do
  begin
    if I > 0 then
      Result := Result + ', ';
    Result := Result + ANames[I];
  end;
end;

{ The event-list alias Freefall.Plan declares and the array the backend
  interface uses are different types to the compiler; copy element by
  element, as the runner already does. }
function FFPlannedList(const AEvents: TArray<TFFPlannedEvent>):
  TFFPlannedEventList;
var
  I: Integer;
begin
  SetLength(Result, Length(AEvents));
  for I := 0 to High(AEvents) do
    Result[I] := AEvents[I];
end;

{ PostMessageW; the window was checked to be the target's. Returns false and
  an 'input: post: ...' error when Windows refuses the message. }
function FFPost(AHwnd: HWND; AMsg: Cardinal; AWParam: WPARAM; ALParam: LPARAM;
  out AErr: string): Boolean;
begin
  Result := PostMessageW(AHwnd, AMsg, AWParam, ALParam);
  if Result then
    Exit;
  AErr := 'input: post: ' + SysErrorMessage(GetLastError);
end;

{ The point the Win32 queries are asked for: floored global coordinates. }
function FFPointAt(AX: Double; AY: Double): TPoint;
begin
  Result.X := FFFloorCoord(AX);
  Result.Y := FFFloorCoord(AY);
end;

{ The virtual desktop and the foreground thread's keyboard layout. }
procedure FFScreenAndLayout(out AScreen: TFFVirtualScreen; out AHKL: HKL);
var
  Thread: DWORD;
begin
  AScreen[0] := GetSystemMetrics(SM_XVIRTUALSCREEN);
  AScreen[1] := GetSystemMetrics(SM_YVIRTUALSCREEN);
  AScreen[2] := GetSystemMetrics(SM_CXVIRTUALSCREEN);
  AScreen[3] := GetSystemMetrics(SM_CYVIRTUALSCREEN);
  Thread := GetWindowThreadProcessId(GetForegroundWindow, nil);
  AHKL := GetKeyboardLayout(Thread);
end;

{ FFRecords' layout callback: VkKeyScanExW's raw result, -1 when the
  layout has no key for the character. A WideChar is one UTF-16 unit,
  so there is nothing to reject, unlike Rust's char. }
function FFMakeLayout(AHKL: HKL): TFFLayoutFn;
begin
  Result :=
    function(ACh: WideChar): Integer
    begin
      Result := VkKeyScanExW(ACh, AHKL);
    end;
end;

{ One SendInput call for a batch of records; Rust's input/send: sleeps
  are skipped, an empty batch counts as all records accepted. }
function FFSendRecords(const ARecords: TArray<TFFRecord>): Integer;
var
  Inputs: TArray<TInput>;
  R: TFFRecord;
  N, I: Integer;
begin
  SetLength(Inputs, Length(ARecords));
  N := 0;
  for I := 0 to High(ARecords) do
  begin
    R := ARecords[I];
    if R.Kind = rkSleep then
      Continue;
    if R.Kind = rkMouse then
    begin
      Inputs[N].mi.dx := R.Dx;
      Inputs[N].mi.dy := R.Dy;
      Inputs[N].mi.mouseData := Cardinal(R.Data);
      Inputs[N].mi.dwFlags := R.Flags;
      Inputs[N].mi.time := 0;
      Inputs[N].mi.dwExtraInfo := FFEventTag;
    end
    else
    begin
      Inputs[N].ki.wVk := R.Vk;
      Inputs[N].ki.wScan := R.Scan;
      Inputs[N].ki.dwFlags := R.Flags;
      Inputs[N].ki.time := 0;
      Inputs[N].ki.dwExtraInfo := FFEventTag;
    end;
    Inc(N);
  end;
  if N = 0 then
    Exit(Length(ARecords));
  Result := Integer(SendInput(N, Inputs[0], SizeOf(TInput)));
end;

{ The target's control that takes keys: the thread's focus window; when
  that is null (the app is in the background), the caret's window, then
  the active window, then the target's topmost window. Each candidate
  must belong to the target. }
function FFFocusWindow(const ATarget: TFFTargetBinding; out AHwnd: HWND;
  out AErr: string): Boolean;
var
  Windows: TArray<TFFWindowEntry>;
  Paint: TArray<TFFPaintEntry>;
  Top: HWND;
  Owner: TFFOwner;
  Thread: DWORD;
  Gui: TGUIThreadInfo;
  Candidates: TArray<NativeInt>;
  Found: NativeInt;
begin
  Result := False;
  AErr := '';
  AHwnd := 0;
  Windows := FFWindows();
  FFPaintOrder(Windows, ATarget, Paint);
  if Length(Paint) = 0 then
  begin
    AErr := 'off_target_window';
    Exit;
  end;
  Top := HWND(Paint[High(Paint)].Hwnd);
  { A Store app's input thread is its CoreWindow's, not the frame host's. }
  Owner := FFOwnerOf(Top);
  Top := Owner.Hwnd;
  Thread := GetWindowThreadProcessId(Top, nil);
  Gui.cbSize := SizeOf(Gui);
  SetLength(Candidates, 3);
  if GetGUIThreadInfo(Thread, Gui) then
  begin
    Candidates[0] := NativeInt(Gui.hwndFocus);
    Candidates[1] := NativeInt(Gui.hwndCaret);
    Candidates[2] := NativeInt(Gui.hwndActive);
  end
  else
  begin
    Candidates[0] := 0;
    Candidates[1] := 0;
    Candidates[2] := 0;
  end;
  Found := FFFirstWindow(Candidates, NativeInt(Top));
  AHwnd := HWND(Found);
  if not FFOwnedBy(AHwnd, ATarget) then
  begin
    AErr := 'off_target_window';
    Exit;
  end;
  Result := True;
end;

{ Background mode: post every message to a window checked to be the
  target's; the pointer never moves and nothing reaches the foreground
  app. Messages the target is dead refuse with 'off_target_window'. }
function FFBackgroundPost(const AEvents: TArray<TFFPlannedEvent>;
  const ATarget: TFFTargetBinding; out AErr: string): Boolean;
var
  Msgs: TArray<TFFMsg>;
  M: TFFMsg;
  H: HWND;
  P, C: TPoint;
  Focus: HWND;
  HaveFocus: Boolean;
  I: Integer;
begin
  Result := False;
  AErr := '';
  if not FFMessages(AEvents, Msgs, AErr) then
    Exit;
  Focus := 0;
  HaveFocus := False;
  for I := 0 to High(Msgs) do
  begin
    M := Msgs[I];
    case M.Kind of
      mkMouse:
        begin
          P.X := FFFloorCoord(M.X);
          P.Y := FFFloorCoord(M.Y);
          H := WindowFromPoint(P);
          if not FFOwnedBy(H, ATarget) then
          begin
            AErr := 'off_target_window';
            Exit;
          end;
          C := P;
          ScreenToClient(H, C);
          if not FFPost(H, M.MsgId, WPARAM(M.WParam),
            LPARAM(FFPointLParam(C.X, C.Y)), AErr) then
            Exit;
        end;
      mkWheel:
        begin
          P.X := FFFloorCoord(M.X);
          P.Y := FFFloorCoord(M.Y);
          H := WindowFromPoint(P);
          if not FFOwnedBy(H, ATarget) then
          begin
            AErr := 'off_target_window';
            Exit;
          end;
          if not FFPost(H, M.MsgId,
            WPARAM(Cardinal(Word(M.Delta)) shl 16),
            LPARAM(FFPointLParam(P.X, P.Y)), AErr) then
            Exit;
        end;
      mkKey:
        begin
          if not HaveFocus then
          begin
            if not FFFocusWindow(ATarget, Focus, AErr) then
              Exit;
            HaveFocus := True;
          end;
          if not FFPost(Focus, M.MsgId, WPARAM(M.Vk),
            LPARAM(FFKeyLParam(M.MsgId, MapVirtualKeyW(M.Vk, MAPVK_VK_TO_VSC),
              FFInExtendedVks(M.Vk))), AErr) then
            Exit;
        end;
      mkChar:
        begin
          if not HaveFocus then
          begin
            if not FFFocusWindow(ATarget, Focus, AErr) then
              Exit;
            HaveFocus := True;
          end;
          if not FFPost(Focus, FF_WM_CHAR, WPARAM(M.Unit16), LPARAM(1),
            AErr) then
            Exit;
        end;
      mkSleep:
        Sleep(DWORD(M.Ms));
    end;
  end;
  Result := True;
end;

constructor TFFWinInput.Create;
begin
  inherited Create;
  FHeld := TFFHeld.Create;
end;

destructor TFFWinInput.Destroy;
begin
  FHeld.Free;
  inherited Destroy;
end;

function TFFWinInput.Name: string;
begin
  Result := 'win32';
end;

function TFFWinInput.Post(const AEvents: TArray<TFFPlannedEvent>; AMode: TFFMode;
  AHasTarget: Boolean; const ATarget: TFFTargetBinding; out AVia: string;
  out AErr: string): Boolean;
begin
  Result := False;
  AVia := '';
  AErr := '';
  case AMode of
    fmBackground:
      begin
        if not AHasTarget then
        begin
          AErr := 'no_target_app';
          Exit;
        end;
        if FFBackgroundPost(AEvents, ATarget, AErr) then
        begin
          AVia := 'pid-events';
          Exit(True);
        end;
      end;
    fmDrive:
      begin
        if Drive(AEvents, AHasTarget, ATarget, AErr) then
        begin
          AVia := 'hid-events';
          Exit(True);
        end;
      end;
  else
    AErr := 'bad_command: nothing is posted in this mode';
  end;
end;

function TFFWinInput.HeldNames: TFFStringArray;
begin
  Result := FHeld.Names;
end;

function TFFWinInput.ReleaseAll(out AReleased: TFFStringArray;
  out AErr: string): Boolean;
begin
  Result := ReleaseWith(False, AReleased, AErr);
end;

function TFFWinInput.LetGo(out AReleased: TFFStringArray;
  out AErr: string): Boolean;
begin
  Result := ReleaseWith(True, AReleased, AErr);
end;

function TFFWinInput.ReleaseWith(const AUseLetGo: Boolean;
  out AReleased: TFFStringArray; out AErr: string): Boolean;
var
  Names: TFFStringArray;
  Screen: TFFVirtualScreen;
  KbdLayout: HKL;
  Records: TArray<TFFRecord>;
begin
  Result := False;
  AErr := '';
  SetLength(AReleased, 0);
  if FHeld.IsEmpty then
    Exit(True);
  Names := FHeld.Names;
  FFScreenAndLayout(Screen, KbdLayout);
  if AUseLetGo then
    FFLetGoRecords(FHeld, Screen, FFMakeLayout(KbdLayout), Records)
  else
    FFReleaseRecords(FHeld, Screen, FFMakeLayout(KbdLayout), Records);
  { Forget them either way: retrying a blocked release would only repeat. }
  FHeld.Clear;
  if FFSendRecords(Records) < Length(Records) then
  begin
    AErr := 'input: Windows blocked releasing ' + FFJoinNames(Names);
    Exit;
  end;
  AReleased := Names;
  Result := True;
end;

function TFFWinInput.Drive(const AEvents: TArray<TFFPlannedEvent>;
  AHasTarget: Boolean; const ATarget: TFFTargetBinding; out AErr: string):
  Boolean;
var
  Screen: TFFVirtualScreen;
  KbdLayout: HKL;
  Planned: TFFPlannedEventList;
  Watch: TFFTypingWatch;
  Cursor: TPoint;
  Front: HWND;
  OnPoint: TFFPointOnTargetFn;
  Modifiers: TFFModifiersFn;
  OnWindow: TFFOnTargetFn;
  FrontFn: TFFFrontFn;
  SleepFn: TFFSleepFn;
  PauseFn: TFFPauseFn;
begin
  Result := False;
  AErr := '';
  Planned := FFPlannedList(AEvents);
  if not FFModifierGuard(FFIsKeyDown, FFHeldVks(FHeld), AErr) then
    Exit;
  if AHasTarget then
  begin
    { Private mode: the pointer and the keys stay on the bound app, as in
      background mode. Checked before anything is sent. }
    Cursor.X := 0;
    Cursor.Y := 0;
    GetCursorPos(Cursor); { a read can fail; as in Rust, the default stands }
    Front := GetForegroundWindow();
    OnPoint :=
      function(APointX: Double; APointY: Double): Boolean
      begin
        Result := FFOwnedBy(WindowFromPoint(FFPointAt(APointX, APointY)),
          ATarget);
      end;
    if not FFRequireOnTarget(Planned, Cursor.X, Cursor.Y, OnPoint,
      FFOwnedBy(Front, ATarget), AErr) then
      Exit;
  end;
  FFScreenAndLayout(Screen, KbdLayout);
  Modifiers :=
    function(const AHeld: TFFHeld): string
    var
      E: string;
    begin
      if FFModifierGuard(FFIsKeyDown, FFHeldVks(AHeld), E) then
        Result := ''
      else
        Result := E;
    end;
  OnWindow :=
    function(AWindow: NativeInt): Boolean
    begin
      if not AHasTarget then
        Exit(True);
      Result := FFOwnedBy(HWND(AWindow), ATarget);
    end;
  FrontFn :=
    function: NativeInt
    begin
      Result := NativeInt(GetForegroundWindow());
    end;
  Watch := TFFTypingWatch.Create(FFUserInputCount, Modifiers, FrontFn,
    OnWindow);
  SleepFn :=
    procedure(AMs: UInt64)
    begin
      Sleep(DWORD(AMs));
    end;
  PauseFn :=
    function(AMs: UInt64; const AHeld: TFFHeld): string
    var
      E: string;
    begin
      Sleep(DWORD(AMs));
      if Watch.Check(AHeld, E) then
        Result := ''
      else
        Result := E;
    end;
  if not FFDrive(Planned, Screen, FFMakeLayout(KbdLayout), FHeld,
    FFSendRecords, SleepFn, PauseFn, AErr) then
    Exit;
  Result := True;
end;

end.