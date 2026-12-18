unit Freefall.Protocol.Types;

{ Wire vocabulary shared by every Freefall client unit: the event names, the
  modes, the capabilities and the enumerations of protocol/freefall-protocol.v1.json.
  Nothing here touches Win32, so the whole vocabulary is testable headless. }

interface

uses
  System.SysUtils;

const
  FF_PROTOCOL_MAJOR = 1;
  FF_ENDPOINT_PATH = '/v1/session';
  FF_DEFAULT_BRAIN_URL = 'ws://127.0.0.1:8765/v1/session';
  FF_DEFAULT_MODE = 'dry-run';
  FF_CLIENT_NAME = 'Freefall-Delphi';
  FF_MEDIA_HEADER_BYTES = 13;
  FF_MAX_CMD_ID_LEN = 128;

type
  TFFMode = (fmDryRun, fmBackground, fmDrive, fmGuide);
  TFFCapture = (ccScreen, ccApp);
  TFFPlatform = (pfMacOS, pfWindows, pfLinux);
  TFFMediaType = (mtScreenFrame = 1, mtAudioIn = 2, mtVoiceOut = 3);
  TFFSafetyOutcome = (soAllow, soConfirm, soBlock);
  TFFTaskState = (tsActive, tsQueued, tsDone, tsStopped);
  TFFInkShape = (isCircle, isRect, isArrow, isLine, isText, isClear);
  TFFDrawEventKind = (dekCleared, dekDismissed, dekMoved, dekPaused, dekResumed);
  TFFDrawBy = (dbUser, dbClient);
  TFFNackScope = (nsUserInput, nsEscape, nsPermission);
  TFFEventDirection = (edClientToBrain, edBrainToClient);

  TFFModeSet = set of TFFMode;

  TFFStringArray = array of string;

  { Geometry helpers mirroring the wire shapes: [x,y] points, [x,y,w,h]
    rects in points or pixels, [w,h] sizes. }
  TFFPoint2 = array[0..1] of Double;
  TFFRect4 = array[0..3] of Double;
  TFFUInt2 = array[0..1] of Cardinal;
  TFFInt4 = array[0..3] of Int64;

  { display.info entry of session.create (protocol $defs/Display). }
  TFFDisplayInfo = record
    Id: Cardinal;
    WidthPt: Double;
    HeightPt: Double;
    Scale: Double;
    Origin: TFFPoint2;
  end;

  { One row of the accessibility element table (protocol $defs/AxElement).
    Optional wire fields carry a Has flag; x/y/w/h are frame pixels. "label"
    is a reserved word so it is LabelName. Enabled is present only when the
    element is disabled (enabled: Some(false) in Rust), else the field is
    absent. The Enabled value itself is the real state: false only on a
    disabled element, true otherwise. }
  TFFAxElement = record
    HasN: Boolean;
    N: Cardinal;
    Role: string;
    HasTitle: Boolean;
    Title: string;
    HasLabel: Boolean;
    LabelName: string;
    HasPlaceholder: Boolean;
    Placeholder: string;
    HasId: Boolean;
    Id: string;
    HasValue: Boolean;
    Value: string;
    HasEnabled: Boolean;
    Enabled: Boolean;
    X: Int64;
    Y: Int64;
    W: Int64;
    H: Int64;
  end;

function ModeToWire(M: TFFMode): string;
function ModeFromWire(const S: string; out M: TFFMode): Boolean;
function ModeListToWire(const M: TFFModeSet): TFFStringArray;
function CaptureToWire(C: TFFCapture): string;
function PlatformToWire(P: TFFPlatform): string;
function PlatformFromWire(const S: string; out P: TFFPlatform): Boolean;
function SafetyOutcomeToWire(O: TFFSafetyOutcome): string;
function TaskStateFromWire(const S: string; out T: TFFTaskState): Boolean;
function NackScopeToWire(S: TFFNackScope): string;
function InkShapeToWire(S: TFFInkShape): string;
function InkShapeFromWire(const S: string; out K: TFFInkShape): Boolean;
function DrawEventKindToWire(K: TFFDrawEventKind): string;
function DrawEventKindFromWire(const S: string; out K: TFFDrawEventKind): Boolean;
function DrawByToWire(B: TFFDrawBy): string;
function MediaKindToByte(K: TFFMediaType): Byte;
function MediaKindFromByte(B: Byte; out K: TFFMediaType): Boolean;
function MediaName(K: TFFMediaType): string;

function IsKnownMode(const S: string): Boolean;
function IsKnownModeValue(const M: TFFMode): Boolean;

{ Event names }
function IsKnownEvent(const S: string): Boolean;
function EventDirection(const S: string): TFFEventDirection;
function IsClientEvent(const S: string): Boolean;
function IsBrainEvent(const S: string): Boolean;

{ Shared enumerations from the schema }
function ModeNames: TFFStringArray;
function CapabilityNames: TFFStringArray;
function IsKnownCapability(const S: string): Boolean;
function ClientErrorNames: TFFStringArray;
function IsKnownClientError(const S: string): Boolean;
function ObservedViaNames: TFFStringArray;
function IsKnownObservedVia(const S: string): Boolean;
function TaskStateNames: TFFStringArray;

implementation

const
  MODE_NAMES: array[0..3] of string = ('dry-run', 'background', 'drive', 'guide');

  EVENT_NAMES: array[0..33] of string = (
    'session.create', 'input.text.append', 'input.audio.end',
    'computer.command.results', 'computer.input.nack', 'task.activate',
    'task.dismiss', 'task.finish', 'confirm.reply', 'client.state',
    'media.frame.meta', 'live.start', 'live.stop', 'ax.result', 'ax.elements',
    'memory.set', 'answer.insert', 'draw.event', 'routines.set',
    'session.created', 'computer.label.updated', 'computer.commands',
    'computer.safety.started', 'computer.safety.finished', 'confirm.request',
    'ink.draw', 'say', 'task.updated', 'clock.report', 'error', 'live.state',
    'live.transcript', 'live.activity', 'ax.query');

  CAPABILITY_NAMES: array[0..6] of string = (
    'ax.query', 'ax.elements', 'live', 'voice.out', 'draw', 'draw.visible',
    'routines');

  CLIENT_ERROR_NAMES: array[0..10] of string = (
    'stale_target', 'no_frame_mapping', 'no_target_app', 'off_target_window',
    'off_target_element', 'element_disabled', 'background_focus',
    'bad_command', 'draw_limit', 'draw_secure_field', 'draw_paused');

  OBSERVED_VIA_NAMES: array[0..9] of string = (
    'ax-press', 'ax-focus', 'ax-insert', 'ax-value', 'ax-confirm',
    'pid-events', 'hid-events', 'dry-run', 'noop', 'overlay');

  TASK_STATE_NAMES: array[0..3] of string = (
    'active', 'queued', 'done', 'stopped');

function FindInArray(const Names: array of string; const S: string): Boolean;
var
  I: Integer;
begin
  for I := Low(Names) to High(Names) do
    if Names[I] = S then
      Exit(True);
  Result := False;
end;

function DupArray(const Names: array of string): TFFStringArray;
var
  I: Integer;
begin
  SetLength(Result, Length(Names));
  for I := Low(Names) to High(Names) do
    Result[I] := Names[I];
end;

function ModeToWire(M: TFFMode): string;
begin
  Result := MODE_NAMES[Ord(M)];
end;

function ModeFromWire(const S: string; out M: TFFMode): Boolean;
var
  I: Integer;
begin
  for I := Low(MODE_NAMES) to High(MODE_NAMES) do
    if MODE_NAMES[I] = S then
    begin
      M := TFFMode(I);
      Exit(True);
    end;
  M := fmDryRun;
  Result := False;
end;

function ModeListToWire(const M: TFFModeSet): TFFStringArray;
var
  Mode: TFFMode;
begin
  SetLength(Result, 0);
  for Mode := Low(TFFMode) to High(TFFMode) do
    if Mode in M then
    begin
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := ModeToWire(Mode);
    end;
end;

function CaptureToWire(C: TFFCapture): string;
begin
  case C of
    ccScreen:
      Result := 'screen';
  else
    Result := 'app';
  end;
end;

function PlatformToWire(P: TFFPlatform): string;
begin
  case P of
    pfMacOS:
      Result := 'macos';
    pfWindows:
      Result := 'windows';
  else
    Result := 'linux';
  end;
end;

function PlatformFromWire(const S: string; out P: TFFPlatform): Boolean;
begin
  if S = 'macos' then
    P := pfMacOS
  else if S = 'windows' then
    P := pfWindows
  else if S = 'linux' then
    P := pfLinux
  else
  begin
    P := pfWindows;
    Exit(False);
  end;
  Result := True;
end;

function SafetyOutcomeToWire(O: TFFSafetyOutcome): string;
begin
  case O of
    soAllow:
      Result := 'allow';
    soConfirm:
      Result := 'confirm';
  else
    Result := 'block';
  end;
end;

function TaskStateFromWire(const S: string; out T: TFFTaskState): Boolean;
begin
  Result := True;
  if S = 'active' then
    T := tsActive
  else if S = 'queued' then
    T := tsQueued
  else if S = 'done' then
    T := tsDone
  else if S = 'stopped' then
    T := tsStopped
  else
  begin
    T := tsActive;
    Exit(False);
  end;
end;

function NackScopeToWire(S: TFFNackScope): string;
begin
  case S of
    nsUserInput:
      Result := 'user-input';
    nsEscape:
      Result := 'escape';
  else
    Result := 'permission';
  end;
end;

function InkShapeToWire(S: TFFInkShape): string;
begin
  case S of
    isCircle:
      Result := 'circle';
    isRect:
      Result := 'rect';
    isArrow:
      Result := 'arrow';
    isLine:
      Result := 'line';
    isText:
      Result := 'text';
  else
    Result := 'clear';
  end;
end;

function InkShapeFromWire(const S: string; out K: TFFInkShape): Boolean;
begin
  Result := True;
  if S = 'circle' then
    K := isCircle
  else if S = 'rect' then
    K := isRect
  else if S = 'arrow' then
    K := isArrow
  else if S = 'line' then
    K := isLine
  else if S = 'text' then
    K := isText
  else if S = 'clear' then
    K := isClear
  else
  begin
    K := isClear;
    Exit(False);
  end;
end;

function DrawEventKindToWire(K: TFFDrawEventKind): string;
begin
  case K of
    dekCleared:
      Result := 'cleared';
    dekDismissed:
      Result := 'dismissed';
    dekMoved:
      Result := 'moved';
    dekPaused:
      Result := 'paused';
  else
    Result := 'resumed';
  end;
end;

function DrawEventKindFromWire(const S: string; out K: TFFDrawEventKind): Boolean;
begin
  Result := True;
  if S = 'cleared' then
    K := dekCleared
  else if S = 'dismissed' then
    K := dekDismissed
  else if S = 'moved' then
    K := dekMoved
  else if S = 'paused' then
    K := dekPaused
  else if S = 'resumed' then
    K := dekResumed
  else
  begin
    K := dekCleared;
    Exit(False);
  end;
end;

function DrawByToWire(B: TFFDrawBy): string;
begin
  if B = dbUser then
    Result := 'user'
  else
    Result := 'client';
end;

function MediaKindToByte(K: TFFMediaType): Byte;
begin
  Result := Byte(Ord(K));
end;

function MediaKindFromByte(B: Byte; out K: TFFMediaType): Boolean;
begin
  case B of
    1:
      K := mtScreenFrame;
    2:
      K := mtAudioIn;
    3:
      K := mtVoiceOut;
  else
    Result := False;
    Exit;
  end;
  Result := True;
end;

function MediaName(K: TFFMediaType): string;
begin
  case K of
    mtScreenFrame:
      Result := 'screen_frame';
    mtAudioIn:
      Result := 'audio_in';
  else
    Result := 'voice_out';
  end;
end;

function ModeNames: TFFStringArray;
begin
  Result := DupArray(MODE_NAMES);
end;

function CapabilityNames: TFFStringArray;
begin
  Result := DupArray(CAPABILITY_NAMES);
end;

function ClientErrorNames: TFFStringArray;
begin
  Result := DupArray(CLIENT_ERROR_NAMES);
end;

function ObservedViaNames: TFFStringArray;
begin
  Result := DupArray(OBSERVED_VIA_NAMES);
end;

function TaskStateNames: TFFStringArray;
begin
  Result := DupArray(TASK_STATE_NAMES);
end;

function IsKnownMode(const S: string): Boolean;
begin
  Result := FindInArray(MODE_NAMES, S);
end;

function IsKnownModeValue(const M: TFFMode): Boolean;
begin
  Result := Ord(M) <= High(MODE_NAMES);
end;

function IsKnownCapability(const S: string): Boolean;
begin
  Result := FindInArray(CAPABILITY_NAMES, S);
end;

function IsKnownClientError(const S: string): Boolean;
begin
  Result := FindInArray(CLIENT_ERROR_NAMES, S);
end;

function IsKnownObservedVia(const S: string): Boolean;
begin
  Result := FindInArray(OBSERVED_VIA_NAMES, S);
end;

function IsKnownEvent(const S: string): Boolean;
begin
  Result := FindInArray(EVENT_NAMES, S);
end;

function EventDirection(const S: string): TFFEventDirection;
begin
  if (S = 'session.created') or (S = 'computer.label.updated') or
     (S = 'computer.commands') or (S = 'computer.safety.started') or
     (S = 'computer.safety.finished') or (S = 'confirm.request') or
     (S = 'ink.draw') or (S = 'say') or (S = 'task.updated') or
     (S = 'clock.report') or (S = 'error') or (S = 'live.state') or
     (S = 'live.transcript') or (S = 'live.activity') or
     (S = 'ax.query') then
    Exit(edBrainToClient);
  Exit(edClientToBrain);
end;

function IsClientEvent(const S: string): Boolean;
begin
  Result := IsKnownEvent(S) and (EventDirection(S) = edClientToBrain);
end;

function IsBrainEvent(const S: string): Boolean;
begin
  Result := IsKnownEvent(S) and (EventDirection(S) = edBrainToClient);
end;

end.