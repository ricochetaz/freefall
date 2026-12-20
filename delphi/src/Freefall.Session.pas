unit Freefall.Session;

{ Session-side decisions that never touch the OS: the mode gate, the refusal
  hint for a failed background post, the `open` gating, and the element-path
  decisions (re-read identity, element_disabled, the background-focus refusal,
  the dry-run verbs and the line-to-action mapping). Exact ports of
  clients/core/src/safety.rs::check_mode, session::run_element and the refusal
  / open helpers in clients/core/src/session.rs. The command queue pump and
  the wiring of the element table build on these and live in the
  backend-driven session; this unit is the headless, deterministic core they
  call, so it is testable without Win32. }

interface

uses
  System.SysUtils, Freefall.Protocol.Types, Freefall.Plan, Freefall.Lines;

type
  { What an element line acts with: press, focus or insert of text. A
    session-local stand-in for Rust's AxAction::Press / Focus / Insert, so the
    decision core stays independent of the backend's action type
    (TFFAxActionKind in Freefall.Backend mirrors it when the action runs). }
  TFFElementAction = (eaPress, eaFocus, eaInsert);

const
  { Exact strings the brain and tests expect. }
  FFErrNoTargetApp = 'no_target_app';
  FFErrOffTargetApp = 'off_target_app';
  FFErrStoppedByUser = 'bad_command: stopped by the user';
  FFErrInterruptedByUser = 'bad_command: interrupted by the user';
  FFErrGuideNeverActs = 'bad_command: guide mode never acts';
  FFErrDriveNeedsConsent = 'bad_command: drive needs consent';
  FFErrCannotOpenApp = 'bad_command: this client cannot open apps or folders yet';
  FFNoFrameMapping = 'no_frame_mapping';
  FFStaleTarget = 'stale_target';
  FFErrElementDisabled = 'element_disabled';
  FFErrElementNoTable = 'bad_command: element line without a table';
  FFErrElementIdDiffers =
    'bad_command: element id differs from the table reference';
  FFErrBackgroundFocus =
    'background_focus: focusing would steal the foreground in Background ' +
    'mode; use coordinates or Drive mode';

  FFPointerRefusalHint =
    'Background pointer input refused. Check that the requested point is ' +
    'inside the target window and unobstructed.';
  FFKeyboardRefusalHint =
    'Background keyboard/text input refused. Check that the target window is ' +
    'still open and the intended field is selected.';

{ Modes where nothing is ever posted to an app: dry-run and guide. Mirrors
  Mode::posts_nothing. }
function FFModePostsNothing(AMode: TFFMode): Boolean;

{ Platform the binary declares from its name: "freefall-windows/..." is
  windows, "freefall-linux/..." is linux; anything else declares none. Mirrors
  protocol::platform_of. Empty string means "not declared". }
function FFPlatformOfClientName(const AClientName: string): string;

{ May a command with an optional cmd_mode run in a session of ASessionMode?
  AErr carries the exact bad_command reason (empty on allow). Mirrors
  safety::check_mode. ABound is whether a target app is bound. }
function FFCheckMode(ASessionMode: TFFMode; AHasCmdMode: Boolean;
  ACmdMode: TFFMode; ADriveConsent: Boolean; ABound: Boolean;
  out AErr: string): Boolean;

{ Attribute a refusal only when the planned events identify exactly one input
  family. Empty string when both families, neither, or no events. Mirrors
  session::refusal_hint. }
function FFRefusalHint(const AEvents: TFFPlannedEventList): string;

{ `open "name"` gating. App keys are trimmed, lowercased and stripped of a
  trailing ".exe". A private session opens only its own target app; dry-run
  plans the open (ADryRunPlanned True, no error); any real mode has no launcher
  yet and says so (AErr). Mirrors session::open. }
function FFCheckOpen(APrivate: Boolean; const ATargetName: string;
  const AName: string; ASessionMode: TFFMode; out ADryRunPlanned: Boolean;
  out AErr: string): Boolean;

{ What element line acts on: its #N id, the text an insert line carries
  (empty for press/focus) and the action. False when the line is not an
  element line. AN is meaningful only when True. Mirrors the Line::
  PressElement / FocusElement / TypeElement match in session::run_element. }
function FFLineElementAction(const ALine: TFFLine; out AN: Cardinal;
  out AText: string; out AAction: TFFElementAction): Boolean;

{ Is the element reported disabled? The wire flag appears only when the
  element is disabled (enabled: Some(false) in Rust), so disabled means the
  flag is present with the value false; absent or true is usable. Mirrors the
  `current.enabled == Some(false)` check in run_element. }
function FFElementDisabled(const AElement: TFFAxElement): Boolean;

{ Does Background mode refuse this action because it would steal the
  foreground (#747)? Focus always does; Press does on field / combobox /
  document, because pressing a text field focuses it; Insert never does.
  Mirrors the Mode::Background check in run_element. }
function FFBackgroundFocusRefusal(AMode: TFFMode; AAction: TFFElementAction;
  const ARole: string): Boolean;

{ After the re-read, is it the same element? Role equal, the four name fields
  equal as options (same presence, same value when present), and every
  geometry coordinate within one pixel. Mirrors the re-read comparison in
  run_element. }
function FFElementSame(const AOld, ANew: TFFAxElement): Boolean;

{ The verb the dry-run result names for the action. Mirrors the dry-run match
  in run_element: Press -> press, Focus -> focus, Insert -> insert. }
function FFElementActionVerb(AAction: TFFElementAction): string;

implementation

function FFModePostsNothing(AMode: TFFMode): Boolean;
begin
  Result := (AMode = fmDryRun) or (AMode = fmGuide);
end;

function FFPlatformOfClientName(const AClientName: string): string;
var
  Slash: Integer;
  Base: string;
begin
  Slash := AClientName.IndexOf('/');
  if Slash >= 0 then
    Base := AClientName.Substring(0, Slash)
  else
    Base := AClientName;
  if SameText(Base, 'freefall-windows') then
    Result := 'windows'
  else if SameText(Base, 'freefall-linux') then
    Result := 'linux'
  else
    Result := '';
end;

function FFCheckMode(ASessionMode: TFFMode; AHasCmdMode: Boolean;
  ACmdMode: TFFMode; ADriveConsent: Boolean; ABound: Boolean;
  out AErr: string): Boolean;
begin
  AErr := '';
  { A command whose mode differs from the session's is refused first. }
  if AHasCmdMode and (ACmdMode <> ASessionMode) then
  begin
    AErr := 'bad_command: mode ' + ModeToWire(ACmdMode) + ' in a ' +
      ModeToWire(ASessionMode) + ' session';
    Exit(False);
  end;

  case ASessionMode of
    fmDryRun:
      Result := True;
    fmGuide:
    begin
      { Defense in depth: guide never acts, bound and consented or not. }
      AErr := FFErrGuideNeverActs;
      Result := False;
    end;
    fmBackground:
      if ABound then
        Result := True
      else
      begin
        AErr := FFErrNoTargetApp;
        Result := False;
      end;
    fmDrive:
      if ADriveConsent then
        Result := True
      else
      begin
        AErr := FFErrDriveNeedsConsent;
        Result := False;
      end;
  else
    Result := False;
  end;
end;

function FFRefusalHint(const AEvents: TFFPlannedEventList): string;
var
  Pointer: Boolean;
  Keys: Boolean;
  I: Integer;
begin
  Pointer := False;
  Keys := False;
  for I := 0 to High(AEvents) do
    case AEvents[I].Kind of
      pekMouseMove, pekMouseDown, pekMouseUp, pekScroll:
        Pointer := True;
      pekKeyDown, pekKeyUp, pekUnicode:
        Keys := True;
      pekSleep:
        ;
    end;
  if Pointer and not Keys then
    Result := FFPointerRefusalHint
  else if Keys and not Pointer then
    Result := FFKeyboardRefusalHint
  else
    Result := '';
end;

function FFAppKey(const AName: string): string;
begin
  Result := LowerCase(Trim(AName));
  { trim_end_matches removes every trailing ".exe". }
  while Length(Result) >= 4 do
    if Copy(Result, Length(Result) - 3, 4) = '.exe' then
      Result := Copy(Result, 1, Length(Result) - 4)
    else
      Break;
end;

function FFCheckOpen(APrivate: Boolean; const ATargetName: string;
  const AName: string; ASessionMode: TFFMode; out ADryRunPlanned: Boolean;
  out AErr: string): Boolean;
begin
  AErr := '';
  ADryRunPlanned := False;
  if APrivate and (FFAppKey(AName) <> FFAppKey(ATargetName)) then
  begin
    AErr := FFErrOffTargetApp;
    Exit(False);
  end;
  if ASessionMode = fmDryRun then
  begin
    ADryRunPlanned := True;
    Exit(True);
  end;
  AErr := FFErrCannotOpenApp;
  Exit(False);
end;

function FFLineElementAction(const ALine: TFFLine; out AN: Cardinal;
  out AText: string; out AAction: TFFElementAction): Boolean;
begin
  AText := '';
  case ALine.Kind of
    lkPressElement:
      AAction := eaPress;
    lkFocusElement:
      AAction := eaFocus;
    lkTypeElement:
    begin
      AAction := eaInsert;
      AText := ALine.Text;
    end;
  else
    Exit(False);
  end;
  AN := Cardinal(ALine.ElementId);
  Result := True;
end;

function FFElementDisabled(const AElement: TFFAxElement): Boolean;
begin
  Result := AElement.HasEnabled and (not AElement.Enabled);
end;

function FFBackgroundFocusRefusal(AMode: TFFMode; AAction: TFFElementAction;
  const ARole: string): Boolean;
begin
  if AMode <> fmBackground then
    Exit(False);
  if AAction = eaFocus then
    Exit(True);
  Result := (AAction = eaPress) and ((ARole = 'field') or (ARole = 'combobox')
    or (ARole = 'document'));
end;

function FFOptionSame(const AHasOld, AHasNew: Boolean;
  const AOld, ANew: string): Boolean;
begin
  Result := (AHasOld = AHasNew) and ((not AHasOld) or (AOld = ANew));
end;

function FFElementSame(const AOld, ANew: TFFAxElement): Boolean;
begin
  if AOld.Role <> ANew.Role then
    Exit(False);
  if not FFOptionSame(AOld.HasTitle, ANew.HasTitle, AOld.Title, ANew.Title) then
    Exit(False);
  if not FFOptionSame(AOld.HasLabel, ANew.HasLabel,
    AOld.LabelName, ANew.LabelName) then
    Exit(False);
  if not FFOptionSame(AOld.HasPlaceholder, ANew.HasPlaceholder,
    AOld.Placeholder, ANew.Placeholder) then
    Exit(False);
  if not FFOptionSame(AOld.HasId, ANew.HasId, AOld.Id, ANew.Id) then
    Exit(False);
  if Abs(AOld.X - ANew.X) > 1 then
    Exit(False);
  if Abs(AOld.Y - ANew.Y) > 1 then
    Exit(False);
  if Abs(AOld.W - ANew.W) > 1 then
    Exit(False);
  if Abs(AOld.H - ANew.H) > 1 then
    Exit(False);
  Result := True;
end;

function FFElementActionVerb(AAction: TFFElementAction): string;
begin
  case AAction of
    eaPress:
      Result := 'press';
    eaFocus:
      Result := 'focus';
  else
    Result := 'insert';
  end;
end;

end.