unit Freefall.Client;

{ The session loop between brain and client, mirroring clients/core/src/
  session.rs: start/pump/send, the command queue drain (run_queue),
  confirm.reply policy, the ax.result answer and the user-input interrupts
  (computer.input.nack + failed results). Under cpPrompt a confirm.request
  is parked in a TFFConfirmFlow (Freefall.UI.Confirm, pure logic): Confirm*
  methods expose it for the pill UI, ConfirmAnswer settles it, and Pump
  expires the countdown into a denial. Owns the transport, the id counter
  (evt_ + zero-padded hex), the session string, the finished-results batch and the
  TFFRunner. Headless by construction: everything goes through IFFTransport
  and the backend interfaces, so tests drive it over FFMakeMemPair + the
  fakes; the Win hooks and the real WebSocket land on the same seams later. }

interface

uses
  System.SysUtils, System.Generics.Collections, System.Json,
  System.SyncObjs, Freefall.Protocol.Types, Freefall.Protocol.Json,
  Freefall.Protocol.Schema, Freefall.Protocol.Envelope,
  Freefall.Protocol.Media, Freefall.Privacy,
  Freefall.Transport, Freefall.Session, Freefall.Safety,
  Freefall.Plan, Freefall.Runner, Freefall.Backend, Freefall.UI.Confirm,
  Freefall.Ink;

const
  { Wire event names the loop emits or answers. The brain-side vocabulary is
    whatever Freefall.Protocol.Schema knows; these are the session's own. }
  FFEventSessionCreate = 'session.create';
  FFEventSessionCreated = 'session.created';
  FFEventInputTextAppend = 'input.text.append';
  FFEventInputAudioEnd = 'input.audio.end';
  FFEventCommands = 'computer.commands';
  FFEventCommandResults = 'computer.command.results';
  FFEventInputNack = 'computer.input.nack';
  FFEventConfirmReply = 'confirm.reply';
  FFEventAxResult = 'ax.result';
  FFEventFrameMeta = 'media.frame.meta';
  FFEventAxElements = 'ax.elements';
  FFEventClientState = 'client.state';
  { Ink: the brain may push a drawing (ink.draw -> the board) and the client
    reports board upkeep back with draw.event (kind cleared, by user). }
  FFEventInkDraw = 'ink.draw';
  FFEventDrawEvent = 'draw.event';

type
  { One client's startup settings. BoundName '' means full-screen (no bound
    target); a name binds the session to that app for Private scope. }
  TFFClientConfig = record
    Mode: TFFMode;
    Confirm: TFFConfirmPolicy;
    Platform: string;    { wire value ('windows'); '' omits the field }
    ClientName: string;  { '' -> FF_CLIENT_NAME }
    BoundName: string;   { '' -> full screen, else the Private target app }
    DriveConsent: Boolean;
    { True when the bundled ink overlay is present: the client can render
      ink.draw marks, so it declares the draw capability. False drops it and
      the brain only sends point + the four v1 lines. }
    InkOverlay: Boolean;
    { True when a voice-out path is wired (WASAPI/SAPI playback, stage 8c): the
      client declares voice.out so the brain may stream voice_out frames. The
      bytes still need a sink to land (VoiceSink); this only advertises the
      ability. False keeps the brain silent and the wire unchanged. }
    VoiceOut: Boolean;
    { The display captures run on. 0 -> the first display the backend lists. }
    Display: Cardinal;
  end;

  { Clock seam: seconds. Tests inject a deterministic function; the default
    reads the RTL clock. }
  TFFNowFunc = reference to function(): Double;

  { One parsed brain frame handed to the UI router (the popover Bridge). The
    sink runs on the thread that calls Pump, right after a frame parses and
    before HandleOne handles it; a malformed frame never reaches it. The GUI
    assigns its router only after Start returns, so Bridge state changes stay
    on the main thread. }
  TFFFrameSink = reference to procedure(const AEnv: TFFEnvelope);

  { A voice_out media frame (kind 3) handed to the playback layer. APcm is the
    raw PCM16 24 kHz mono payload (little-endian samples) exactly as it arrived;
    the sink decodes or feeds it to WASAPI/SAPI. Runs on the Pump thread, like
    the frame sink. Nil by default, so frames without a sink are dropped. }
  TFFVoiceSink = reference to procedure(const APcm: TBytes);

  TFFClient = class
  strict private
    FTransport: IFFTransport;
    FBackends: TFFBackends;
    FCfg: TFFClientConfig;
    FRunner: TFFRunner;
    FConfirm: TFFConfirmFlow;
    FNowFn: TFFNowFunc;
    FSink: TFFFrameSink;
    FVoiceSink: TFFVoiceSink;
    FId: UInt64;
    FSession: string;
    FHasSession: Boolean;
    { The provider the brain reported on session.created ('vendor:model'),
      empty when the field is absent or null. }
    FProvider: string;
    FSaid: TArray<string>;
    FBrainLog: TArray<string>;
    FFinished: TList<TFFCommandResult>;
    FPending: TArray<TFFUserEvent>;
    FSeq: Cardinal;
    { Media sequence counter: SendAudio runs on the WASAPI capture thread and
      CaptureOnce on the UI thread, so the increment is serialized. }
    FSeqLock: TCriticalSection;
    FGuard: TFFFrameGuard;
    FGuardBound: Boolean;
    { Last capture instant gating CaptureTick, in the client clock's units.
      The constructor starts it below zero so the very first pump tick is
      due on any clock base. }
    FCaptureAt: Double;
    FInk: TFFInkBoard;
    function NowSec: Double;
    function GetStopped: Boolean;
    function GetQueueCount: Integer;
    procedure AddSaid(const AText: string);
    procedure AddBrainLog(const AText: string);
    function SendFrame(const AEvent: string; AData: TJSONObject;
      out AErr: string): Boolean;
    { The next media sequence number; safe from any thread. }
    function NextSeq: Cardinal;
    function SendResults(out AErr: string): Boolean;
    function SendNack(const AInterrupt: TFFUserInterrupt;
      out AErr: string): Boolean;
    function SendAxElements(const AMsg: TFFAxElementsMsg;
      out AErr: string): Boolean;
    function RunQueue(out AErr: string): Boolean;
    function HandleOne(const AEnv: TFFEnvelope; out AErr: string): Boolean;
    { Splits a binary media frame and, when it is a voice_out (kind 3) with a
      sink assigned, hands the PCM payload to VoiceSink. Anything else is
      dropped; a malformed frame is dropped too. Never fails. }
    procedure RouteVoice(const ABytes: TBytes);
    { Builds and sends one confirm.reply; SendFrame takes ownership of the
      object. Used by the auto-policies, by ConfirmAnswer and by expiry. }
    function SendConfirmReply(const AConfirmId: string; AApproved: Boolean;
      out AErr: string): Boolean;
    { Builds and sends one draw.event (kind/by as given, optional ids array).
      Used by SendDrawCleared and any future dismiss/pause reporting. }
    function SendDrawEvent(const AKind: string; const ABy: string;
      const AIDs: TArray<string>; out AErr: string): Boolean;
  public
    constructor Create(const ATransport: IFFTransport;
      const ABackends: TFFBackends; const AConfig: TFFClientConfig);
    destructor Destroy; override;

    { Send session.create and wait for session.created. AErr is
      'no session.created from the brain' when the deadline passes. The
      deadline needs a clock that advances (the fake transport never
      blocks). }
    function Start(ATimeoutMs: Cardinal; out AErr: string): Boolean;

    { Receive and handle at most one frame. rrTimeout runs the queue drain
      (nothing arrived); closed -> AErr 'brain closed the session'. Returns
      False on a transport or parse error; AEventType names the handled
      frame ('' for nothing / a skipped binary frame). When FrameSink is
      assigned, every parsed frame passes through it before HandleOne. }
    function Pump(ATimeoutMs: Cardinal; out AEventType: string;
      out AErr: string): Boolean;

    { Queue one user-input event for the next drain (the Win hooks feed
      these; tests inject them directly). }
    procedure InjectUserEvent(const AEvent: TFFUserEvent);

    { Mirrors session.rs send_text: posts input.text.append carrying the
      given text. False plus AErr only on a schema or transport failure. }
    function SendText(const AText: string; out AErr: string): Boolean;

    { Push-to-talk audio uplink (stage 8): one audio_in media frame (kind 2),
      PCM16 24 kHz mono little-endian samples packed in APcm. Bumps the frame
      seq like a screen capture. False plus AErr only on a transport failure. }
    function SendAudio(const APcm: TBytes; out AErr: string): Boolean;

    { Marks the end of a spoken utterance: input.audio.end (empty data). The
      brain runs STT on everything sent since the previous end. False plus AErr
      on a schema or transport failure. }
    function SendAudioEnd(out AErr: string): Boolean;

    { Grab one frame and send it with its metadata (session::capture_once):
      refresh the layout, plan, grab, guard, bump seq, send the binary, the
      media.frame.meta, and - when bound - the ax.elements table. Stops
      silently (False, no error) when the session is stopped, the guard has
      latched, or the plan refuses the target. AErr only carries transport,
      grab and serialization failures. }
    function CaptureOnce(out AErr: string): Boolean;

    { Keeps the session's frame stream flowing: the brain waits for frames of
      every task, so a connected client must keep sending them. At most one
      capture per FFCaptureIntervalSec of the client clock - the reference
      client's once-per-second rhythm - so a UI timer may call this on every
      tick without hammering the grab. True only when a frame went out this
      call. False when the session is not live (not started or stopped) or
      it is not yet time; a refused one-shot is silent like CaptureOnce (no
      AErr); transport and grab failures arrive exactly like CaptureOnce. }
    function CaptureTick(out AErr: string): Boolean;

    { Mirrors session.rs send_state: a client.state frame naming the held keys,
      the pointer position, and the frontmost app (the bound target's name, only
      when that exact instance is frontmost; another app's name is never sent).
      drive_consent rides only in Drive mode. The caller (the Win hooks at the
      emission point, or a test) supplies the held keys and pointer; this method
      does not decide when to send. False plus AErr only on a schema or transport
      failure. }
    function SendState(const AHeld: TFFStringArray; APointerX, APointerY: Double;
      AHasFrontmost: Boolean; const AFrontmost: TFFTargetBinding;
      out AErr: string): Boolean;

    { Interactive confirm (cfg Confirm = cpPrompt). The client parks the
      request in a TFFConfirmFlow; these methods are the pill's handle and
      all read the client clock, so the caller never keeps its own. }
    function ConfirmPending: Boolean;
    function ConfirmSummary: string;
    { Seconds left on the parked countdown (0 when nothing is pending). }
    function ConfirmLeftS: Double;
    { Mouse enters/leaves the pill: the countdown pauses while inside. }
    procedure ConfirmHover(Inside: Boolean);
    { The user's answer. cfeApproved/cfeDenied send confirm.reply and return
      the event; cfeSettleIgnored (approval inside the settle window) and
      cfeNone send nothing; AErr only carries a transport failure (then the
      result is cfeNone). }
    function ConfirmAnswer(AApproved: Boolean;
      out AErr: string): TFFConfirmEvent;

    property Session: string read FSession;
    property HasSession: Boolean read FHasSession;
    property Provider: string read FProvider;
    property Mode: TFFMode read FCfg.Mode;
    property Display: Cardinal read FCfg.Display;
    property Stopped: Boolean read GetStopped;
    property QueueCount: Integer read GetQueueCount;
    property Guard: TFFFrameGuard read FGuard;
    property Clock: TFFNowFunc read FNowFn write FNowFn;
    { Optional receive hook: every parsed brain frame passes here before
      HandleOne sees it (see TFFFrameSink). Nil by default. }
    property FrameSink: TFFFrameSink read FSink write FSink;
    { Optional voice_out receive hook (see TFFVoiceSink). Nil by default, so a
      voice_out frame with no sink is dropped on the floor. }
    property VoiceSink: TFFVoiceSink read FVoiceSink write FVoiceSink;
    property Said: TArray<string> read FSaid;
    property BrainLog: TArray<string> read FBrainLog;
    property Runner: TFFRunner read FRunner;

    { Ink marks the brain pushes (ink.draw) land on the board; caller renders
      them. InkLiveCount = marks still unexpired once Prune has run. }
    property InkBoard: TFFInkBoard read FInk;
    function InkLiveCount: Integer;

    { Send draw.event kind=cleared by=user: the overlay was cleared (Esc /
      the clear-board path). False plus AErr only on a transport failure. }
    function SendDrawCleared(out AErr: string): Boolean;

    { The session clock in milliseconds. Paint/overlay code shares this so mark
      expiry lines up with what ink.draw recorded (CreatedAtMs/ExpiresAtMs). }
    function NowMs: Int64;
  end;

function FFDefaultClock: Double;

implementation

const
  { The pace of the GUI frame pump: one screen frame per second, the rhythm
    of the reference client loop (clients/core/src/runner.rs wait_for_task).
    In the client clock's units, seconds. }
  FFCaptureIntervalSec = 1.0;

function FFDefaultClock: Double;
begin
  { Days since 0001-01-01 -> seconds of wall clock. }
  Result := Now * 86400.0;
end;

constructor TFFClient.Create(const ATransport: IFFTransport;
  const ABackends: TFFBackends; const AConfig: TFFClientConfig);
begin
  inherited Create;
  FTransport := ATransport;
  FBackends := ABackends;
  FCfg := AConfig;
  FRunner := TFFRunner.Create(ABackends.Input, ABackends.Ax,
    AConfig.Mode, AConfig.DriveConsent, AConfig.Platform);
  FConfirm := TFFConfirmFlow.Create;
  FNowFn := FFDefaultClock;
  FSink := nil;
  FVoiceSink := nil;
  FId := 0;
  FSession := '';
  FHasSession := False;
  FProvider := '';
  SetLength(FSaid, 0);
  SetLength(FBrainLog, 0);
  FFinished := TList<TFFCommandResult>.Create;
  SetLength(FPending, 0);
  FSeq := 0;
  FSeqLock := TCriticalSection.Create;
  FGuard := nil;
  FGuardBound := False;
  FCaptureAt := -FFCaptureIntervalSec;
  FInk := TFFInkBoard.Create;
end;

destructor TFFClient.Destroy;
begin
  FSeqLock.Free;
  FFinished.Free;
  FGuard.Free;
  FConfirm.Free;
  FInk.Free;
  FRunner.Free;
  inherited;
end;

function TFFClient.NowSec: Double;
begin
  Result := FNowFn();
end;

function TFFClient.GetStopped: Boolean;
begin
  Result := FRunner.Stopped;
end;

function TFFClient.GetQueueCount: Integer;
begin
  Result := FRunner.QueueCount;
end;

procedure TFFClient.AddSaid(const AText: string);
var
  N: Integer;
begin
  N := Length(FSaid);
  SetLength(FSaid, N + 1);
  FSaid[N] := AText;
end;

procedure TFFClient.AddBrainLog(const AText: string);
var
  N: Integer;
begin
  N := Length(FBrainLog);
  SetLength(FBrainLog, N + 1);
  FBrainLog[N] := AText;
end;

function TFFClient.SendFrame(const AEvent: string; AData: TJSONObject;
  out AErr: string): Boolean;
var
  Env: TFFEnvelope;
  SendErr: string;
begin
  AErr := '';
  Inc(FId);
  Env := TFFEnvelope.Create(AEvent);
  try
    Env.Id := Format('evt_%.16x', [FId]);
    if FHasSession then
      Env.SetSession(FSession)
    else
      Env.SetSessionNull;
    Env.SetTs(NowSec);
    Env.AssignData(AData, True);
    try
      Env.Validate;
    except
      on E: EFFEnvelope do
      begin
        AErr := E.Message;
        Exit(False);
      end;
    end;
    if not FTransport.SendText(Env.ToJson, SendErr) then
    begin
      AErr := SendErr;
      Exit(False);
    end;
    Result := True;
  finally
    Env.Free;
  end;
end;

function TFFClient.SendResults(out AErr: string): Boolean;
var
  Data: TJSONObject;
  Arr: TArray<TFFCommandResult>;
begin
  if FFinished.Count = 0 then
  begin
    AErr := '';
    Exit(True);
  end;
  Arr := FFinished.ToArray;
  FFinished.Clear;
  Data := TJSONObject.Create;
  FFWriteCommandResults(Data, Arr);
  Result := SendFrame(FFEventCommandResults, Data, AErr);
end;

function TFFClient.SendNack(const AInterrupt: TFFUserInterrupt;
  out AErr: string): Boolean;
var
  Data: TJSONObject;
  Ids: TFFStringArray;
  I: Integer;
begin
  SetLength(Ids, Length(AInterrupt.CmdIds));
  for I := 0 to High(AInterrupt.CmdIds) do
    Ids[I] := AInterrupt.CmdIds[I];
  Data := TJSONObject.Create;
  FFWriteInputNack(Data, AInterrupt.Scope, Ids, AInterrupt.Released);
  Result := SendFrame(FFEventInputNack, Data, AErr);
end;

function TFFClient.SendAxElements(const AMsg: TFFAxElementsMsg;
  out AErr: string): Boolean;
var
  Data: TJSONObject;
begin
  Data := TJSONObject.Create;
  FFWriteAxElements(Data, AMsg);
  Result := SendFrame(FFEventAxElements, Data, AErr);
end;

function TFFClient.SendState(const AHeld: TFFStringArray; APointerX,
  APointerY: Double; AHasFrontmost: Boolean; const AFrontmost: TFFTargetBinding;
  out AErr: string): Boolean;
var
  Data: TJSONObject;
  State: TFFClientState;
  WireName: string;
  I: Integer;
begin
  State := Default(TFFClientState);
  SetLength(State.Held, Length(AHeld));
  for I := 0 to High(AHeld) do
    State.Held[I] := AHeld[I];
  State.HasPointer := True;
  State.PointerX := APointerX;
  State.PointerY := APointerY;
  if FFFrontmostForWire(AHasFrontmost, AFrontmost, FRunner.HasBound,
      FRunner.Bound, FRunner.TargetName, WireName) then
  begin
    State.HasFrontmostApp := True;
    State.FrontmostApp := WireName;
  end;
  if FCfg.Mode = fmDrive then
  begin
    State.HasDriveConsent := True;
    State.DriveConsent := FCfg.DriveConsent;
  end;
  Data := TJSONObject.Create;
  FFWriteClientState(Data, State);
  Result := SendFrame(FFEventClientState, Data, AErr);
end;

{ session::send_text: the text goes to the brain as input.text.append. }
function TFFClient.SendText(const AText: string; out AErr: string): Boolean;
var
  Data: TJSONObject;
begin
  AErr := '';
  Data := TJSONObject.Create;
  FFWriteString(Data, 'text', AText);
  Result := SendFrame(FFEventInputTextAppend, Data, AErr);
end;

{ Push-to-talk uplink: one audio_in media frame (kind 2). Mirrors the screen
  capture's binary send (bump seq, kind, PCM payload). No privacy guard here -
  the mic is the user's own channel, not a screen region. SendFrame-free: the
  bytes go straight onto the transport. }
function TFFClient.SendAudio(const APcm: TBytes; out AErr: string): Boolean;
var
  Header: TFFMediaHeader;
  Bytes: TBytes;
  Seq: Cardinal;
begin
  AErr := '';
  Seq := NextSeq;
  Header.Kind := MediaKindToByte(mtAudioIn);
  Header.Ts := NowSec;
  Header.Seq := Seq;
  Bytes := FFFrame(Header.Kind, Header, APcm);
  Result := FTransport.SendBinary(Bytes, AErr);
end;

function TFFClient.NextSeq: Cardinal;
begin
  FSeqLock.Enter;
  try
    Inc(FSeq);
    Result := FSeq;
  finally
    FSeqLock.Leave;
  end;
end;

{ input.audio.end: empty data tells the brain the utterance is over, so it runs
  STT on everything sent since the previous end. SendFrame takes Data. }
function TFFClient.SendAudioEnd(out AErr: string): Boolean;
var
  Data: TJSONObject;
begin
  AErr := '';
  Data := TJSONObject.Create;
  Result := SendFrame(FFEventInputAudioEnd, Data, AErr);
end;

{ session::capture_once: one frame end to end - layout refresh, plan, grab,
  guard, binary send, media.frame.meta, and the ax.elements table when bound. }
function TFFClient.CaptureOnce(out AErr: string): Boolean;
var
  Inv: string;
  Display: Cardinal;
  Bound: Boolean;
  CapturedAt: Double;
  Bounds: TFFRect4;
  Plan: TFFCapturePlan;
  Mapping: TFFMapping;
  Refusal: string;
  Frame: TFFFrame;
  GrabErr: string;
  Size: TFFUInt2;
  Meta: TFFFrameMeta;
  Msg: TFFAxElementsMsg;
  TableName: string;
  Elements: TArray<TFFAxElement>;
  Unchanged, Truncated: Boolean;
  Data: TJSONObject;
  Header: TFFMediaHeader;
  Bytes: TBytes;
  Seq: Cardinal;
  Roots: TArray<TFFAxNode>;
begin
  AErr := '';
  Result := False;
  if Stopped then
    Exit;
  if (FGuard <> nil) and FGuard.Tripped then
    Exit;

  FBackends.Capture.Refresh;

  Bound := FRunner.HasBound;
  Display := FCfg.Display;
  if (Display = 0) and (Length(FBackends.Capture.Displays) > 0) then
    Display := FBackends.Capture.Displays[0].Id;
  if not FBackends.Capture.DisplayBounds(Display, Bounds) then
  begin
    AErr := 'unknown display';
    Exit;
  end;

  if not FFPlanCapture(Bound, FRunner.Bound, Bounds,
    FBackends.Capture.Windows, Plan, Refusal) then
  begin
    AddBrainLog('no frame: ' + Refusal);
    Exit;
  end;

  { Commands run in this same loop, so every input acknowledged so far was
    posted before this instant and none during the grab. }
  CapturedAt := NowSec;
  if not FBackends.Capture.Grab(Display, Plan, Frame, GrabErr) then
  begin
    AErr := GrabErr;
    Exit;
  end;

  if (FGuard = nil) or ((not FGuard.Tripped) and (FGuardBound <> Bound)) then
  begin
    FGuard.Free;
    FGuard := TFFFrameGuard.Create(Bound, FRunner.Bound);
    FGuardBound := Bound;
  end;
  if not FGuard.Allow(Frame.HasOwner, Frame.Owner, FBackends.Probe) then
  begin
    AddBrainLog('capture stopped: ' + FGuard.Reason);
    Exit;
  end;

  Seq := NextSeq;
  Size[0] := Frame.Width;
  Size[1] := Frame.Height;

  Header.Kind := MediaKindToByte(mtScreenFrame);
  Header.Ts := NowSec;
  Header.Seq := Seq;
  Bytes := FFFrame(Header.Kind, Header, Frame.Jpeg);
  if not FTransport.SendBinary(Bytes, GrabErr) then
  begin
    AErr := GrabErr;
    Exit;
  end;

  Meta := Default(TFFFrameMeta);
  Meta.Seq := Seq;
  Meta.Width := Integer(Frame.Width);
  Meta.HasWidth := True;
  Meta.Height := Integer(Frame.Height);
  Meta.HasHeight := True;
  Meta.Display := Display;
  Meta.HasDisplay := True;
  Meta.Scale := Frame.Width / Plan.Region[2];
  Meta.HasScale := True;
  if Plan.HasKeep then
  begin
    SetLength(Meta.Region, 4);
    Meta.Region[0] := Plan.Region[0];
    Meta.Region[1] := Plan.Region[1];
    Meta.Region[2] := Plan.Region[2];
    Meta.Region[3] := Plan.Region[3];
  end;
  if Plan.HasWindows then
  begin
    Meta.HasWindows := True;
    Meta.Windows := Integer(Plan.Windows);
  end;
  Meta.Captured := CapturedAt;
  Meta.HasCaptured := True;
  Data := TJSONObject.Create;
  FFWriteFrameMeta(Data, Meta);
  if not SendFrame(FFEventFrameMeta, Data, Inv) then
    Exit;

  { Every captured frame is a mapping later lines resolve their seq against;
    only a bound target also gets an element table from PublishFrame. }
  Mapping.RegionX := Plan.Region[0];
  Mapping.RegionY := Plan.Region[1];
  Mapping.RegionW := Plan.Region[2];
  Mapping.RegionH := Plan.Region[3];
  Mapping.FrameW := Integer(Size[0]);
  Mapping.FrameH := Integer(Size[1]);
  if not Bound then
    FRunner.AddFrame(Seq, Mapping);

  if Bound then
  begin
    { Runner.PublishFrame reads the tree itself and dedups the table; the
      roots are left empty and its outputs frame the ax.elements message. }
    SetLength(Roots, 0);
    if not FRunner.PublishFrame(Seq, Plan.Region, Size, Roots, TableName,
      Elements, Unchanged, Truncated, Inv) then
    begin
      AErr := Inv;
      Exit;
    end;
    Msg := Default(TFFAxElementsMsg);
    Msg.Table := TableName;
    Msg.FrameSeq := Seq;
    Msg.Frame[0] := Size[0];
    Msg.Frame[1] := Size[1];
    if Unchanged then
    begin
      Msg.HasUnchanged := True;
      Msg.Unchanged := True;
    end
    else
    begin
      Msg.HasElements := True;
      Msg.Rows := Elements;
      if Truncated then
      begin
        Msg.HasTruncated := True;
        Msg.Truncated := True;
      end;
    end;
    if not SendAxElements(Msg, Inv) then
      Exit;
  end;
  Result := True;
end;

{ The GUI frame pump: the brain needs frames from the moment a task starts
  and on every turn, so a connected session keeps them flowing - one capture
  per FFCaptureIntervalSec, spaced by the client clock. The stamp moves
  before the grab, so a capture that fails is not retried before the next
  interval either. }
function TFFClient.CaptureTick(out AErr: string): Boolean;
var
  NowV: Double;
begin
  AErr := '';
  Result := False;
  { No session yet, or stopped: the brain is not waiting for frames. }
  if Stopped or (not FHasSession) then
    Exit;
  NowV := NowSec;
  if NowV - FCaptureAt < FFCaptureIntervalSec then
    Exit;
  FCaptureAt := NowV;
  Result := CaptureOnce(AErr);
end;

{ run_queue: poll the user first, then run the head command until a wait
  holds the queue back; send one results frame at the end. }
function TFFClient.RunQueue(out AErr: string): Boolean;
var
  Decision: TFFDecision;
  Interrupts: TArray<TFFUserInterrupt>;
  Res: TFFCommandResult;
  I, J: Integer;
begin
  AErr := '';
  while FRunner.QueueCount > 0 do
  begin
    if Length(FPending) > 0 then
    begin
      Decision := FRunner.PollUser(FPending, NowSec, Interrupts);
      SetLength(FPending, 0);
      if Decision <> ddIgnore then
      begin
        for I := 0 to High(Interrupts) do
        begin
          if not SendNack(Interrupts[I], AErr) then
            Exit(False);
          for J := 0 to High(Interrupts[I].Failed) do
            FFinished.Add(Interrupts[I].Failed[J]);
        end;
        Break;
      end;
    end;
    if not FRunner.RunNext(NowSec, Res) then
      Break;
    FFinished.Add(Res);
  end;
  Result := SendResults(AErr);
end;

function TFFClient.SendConfirmReply(const AConfirmId: string;
  AApproved: Boolean; out AErr: string): Boolean;
var
  Data: TJSONObject;
begin
  Data := TJSONObject.Create;
  FFWriteConfirmReply(Data, AConfirmId, AApproved);
  Result := SendFrame(FFEventConfirmReply, Data, AErr);
end;

function TFFClient.SendDrawEvent(const AKind: string; const ABy: string;
  const AIDs: TArray<string>; out AErr: string): Boolean;
var
  Data: TJSONObject;
  Arr: TJSONArray;
  Id: string;
begin
  Data := TJSONObject.Create;
  FFWriteString(Data, 'kind', AKind);
  if Length(AIDs) > 0 then
  begin
    Arr := TJSONArray.Create;
    for Id in AIDs do
      Arr.AddElement(TJSONString.Create(Id));
    FFWriteArray(Data, 'ids', Arr);
    Arr.Free;
  end;
  FFWriteString(Data, 'by', ABy);
  Result := SendFrame(FFEventDrawEvent, Data, AErr);
end;

function TFFClient.SendDrawCleared(out AErr: string): Boolean;
begin
  Result := SendDrawEvent('cleared', 'user', [], AErr);
end;

function TFFClient.NowMs: Int64;
begin
  Result := Round(NowSec * 1000.0);
end;

function TFFClient.InkLiveCount: Integer;
var
  L: TArray<TFFInkMark>;
begin
  L := FInk.Live(Round(NowSec * 1000.0));
  Result := Length(L);
end;

function TFFClient.HandleOne(const AEnv: TFFEnvelope;
  out AErr: string): Boolean;
var
  ET: string;
  Sess: string;
  Prov: string;
  Lbl: TFFLabelUpdated;
  Released: TFFStringArray;
  Ev: TFFCommandsEvent;
  Req: TFFConfirmRequest;
  SayRec: TFFSay;
  ErrRec: TFFError;
  QId: string;
  CheckErr: string;
  Data: TJSONObject;
  Elems: TJSONArray;
  Rows: TArray<TFFAxElement>;
  HasFrame: Boolean;
  QFrame: TFFUInt2;
  Mark: TFFInkMark;
  Approved: Boolean;
  I: Integer;
begin
  AErr := '';
  Result := True;
  ET := AEnv.EventType;

  if ET = FFEventSessionCreated then
  begin
    if not FFReadString(AEnv.Data, 'session', Sess) then
    begin
      AErr := 'session.created carries no session';
      Exit(False);
    end;
    FSession := Sess;
    FHasSession := True;
    { Nullable: FFReadString leaves Prov empty when the field is absent,
      null, or not a string, and that is a legal session.created. }
    FFReadString(AEnv.Data, 'provider', Prov);
    FProvider := Prov;
  end
  else if ET = 'computer.label.updated' then
  begin
    if FFReadLabelUpdated(AEnv.Data, Lbl) then
      if (Lbl.LabelName = 'Paused') or (Lbl.LabelName = 'Listening') then
      begin
        { The task ended: what is left never runs, nothing stays held. }
        FRunner.ClearQueue;
        FRunner.ReleaseInput(Released);
      end;
  end
  else if ET = FFEventCommands then
  begin
    if FFReadCommands(AEnv.Data, Ev) then
    begin
      for I := 0 to High(Ev.Cmds) do
        FRunner.Enqueue(Ev.Cmds[I]);
      if not RunQueue(AErr) then
        Exit(False);
    end;
  end
  else if ET = 'confirm.request' then
  begin
    if FFReadConfirmRequest(AEnv.Data, Req) then
    begin
      if FCfg.Confirm = cpPrompt then
      begin
        { Hand the request to the UI layer: the flow parks it (a new request
          replaces the pending one) and the pill decides - ConfirmAnswer,
          or the countdown expiring into a denial on the next Pump. }
        FConfirm.Request(Req.ConfirmId, Req.Summary, Req.CountdownS, NowSec);
      end
      else
      begin
        Approved := (FCfg.Confirm = cpApprove) and not FRunner.Stopped;
        AddBrainLog('confirm ' + BoolToStr(Approved, True) + ': ' + Req.Summary);
        if not SendConfirmReply(Req.ConfirmId, Approved, AErr) then
          Exit(False);
      end;
    end;
  end
  else if ET = 'say' then
  begin
    if FFReadSay(AEnv.Data, SayRec) then
      AddSaid(SayRec.Text);
  end
  else if ET = 'error' then
  begin
    if FFReadError(AEnv.Data, ErrRec) then
      AddBrainLog('brain error ' + ErrRec.Code + ': ' + ErrRec.Message);
  end
  else if ET = 'ax.query' then
  begin
    { Only the bound target's elements; without one, nothing (no other app
      is read). The rows are a fresh tree read over the last frame mapping,
      exactly like session.rs: a cached table would go stale between the
      capture and the query. The app name appears only for a privately
      bound session. }
    if FFCheckObject('AXQuery', AEnv.Data, CheckErr) then
      if FFReadString(AEnv.Data, 'query_id', QId) then
      begin
        if not FRunner.QueryTable(Rows, HasFrame, QFrame, AErr) then
          Exit(False);
        Data := TJSONObject.Create;
        FFWriteString(Data, 'query_id', QId);
        Elems := TJSONArray.Create;
        FFAppendAxElements(Elems, Rows);
        FFWriteArray(Data, 'elements', Elems);
        Elems.Free;
        if HasFrame then
        begin
          Elems := TJSONArray.Create;
          Elems.AddElement(FFNumber(Int64(QFrame[0])));
          Elems.AddElement(FFNumber(Int64(QFrame[1])));
          FFWriteArray(Data, 'frame', Elems);
          Elems.Free;
        end;
        if FCfg.BoundName <> '' then
          FFWriteString(Data, 'app', FCfg.BoundName);
        if not SendFrame(FFEventAxResult, Data, AErr) then
          Exit(False);
      end;
  end
  else if ET = FFEventInkDraw then
  begin
    { The brain asks for a drawing. Fold it onto the board; a mark the schema
      won't accept (or a bad shape) is logged and dropped so a stray frame
      never breaks the loop. }
    if FFCheckObject('InkDraw', AEnv.Data, CheckErr) then
    begin
      if FFInkDrawToMark(AEnv.Data, Round(NowSec * 1000.0), Mark, CheckErr) then
        FInk.Add(Mark)
      else
        AddBrainLog('ink.draw ignored: ' + CheckErr);
    end
    else
      AddBrainLog('ink.draw ignored: ' + CheckErr);
  end;
  { task.updated, safety.*, live.*: ignored like BrainEvent::Other. }
end;

function TFFClient.Start(ATimeoutMs: Cardinal; out AErr: string): Boolean;
var
  Modes: TFFModeSet;
  Caps: TFFStringArray;
  Disps: TJSONArray;
  Disp: TJSONObject;
  Origin: TJSONArray;
  Display: TFFDisplayInfo;
  Data: TJSONObject;
  InfoList: TArray<TFFDisplayInfo>;
  EvType: string;
  Deadline: Double;
  RemMs: Double;
  RemI: Int64;
  Rem: Cardinal;
  I, J: Integer;
  InputBackend: string;
  ClientName: string;
  Carry: TFFDisplayInfo;
begin
  AErr := '';
  Result := False;

  Modes := [fmDryRun];
  if FCfg.Mode <> fmDryRun then
    Include(Modes, FCfg.Mode);

  if FCfg.BoundName <> '' then
  begin
    SetLength(Caps, 2);
    Caps[0] := 'ax.query';
    Caps[1] := 'ax.elements';
  end
  else
  begin
    SetLength(Caps, 1);
    Caps[0] := 'ax.query';
  end;

  { The bundled ink overlay renders ink.draw marks, so the client declares the
    draw capability. draw.visible stays off: the overlay layer is excluded from
    capture (WDA_EXCLUDEFROMCAPTURE), so the model never sees its own marks. }
  if FCfg.InkOverlay then
  begin
    SetLength(Caps, Length(Caps) + 1);
    Caps[High(Caps)] := 'draw';
  end;

  { A wired voice-out path (stage 8c playback) lets the brain stream voice_out.
    Off by default: the brain stays silent and the wire is unchanged. }
  if FCfg.VoiceOut then
  begin
    SetLength(Caps, Length(Caps) + 1);
    Caps[High(Caps)] := 'voice.out';
  end;

  InfoList := FBackends.Capture.Displays;

  { The brain reads frame geometry off the first listed display until frame
    metadata arrives (parity session.rs start): on Windows with a bound target
    (Private), the bound display takes the head slot - the same move Rust
    makes with displays[..=index].rotate_right(1). Full-screen (unbound) and
    non-Windows clients keep the backend enumeration order. }
  if (FCfg.Platform = 'windows') and (FCfg.BoundName <> '') then
    for I := 0 to High(InfoList) do
      if InfoList[I].Id = FCfg.Display then
      begin
        if I > 0 then
        begin
          Carry := InfoList[I];
          for J := I downto 1 do
            InfoList[J] := InfoList[J - 1];
          InfoList[0] := Carry;
        end;
        Break;
      end;

  Disps := TJSONArray.Create;
  try
    for I := 0 to High(InfoList) do
    begin
      Display := InfoList[I];
      Disp := TJSONObject.Create;
      Disp.AddPair(TJSONPair.Create('id', FFNumber(Int64(Display.Id))));
      Disp.AddPair(TJSONPair.Create('width_pt', FFNumber(Display.WidthPt)));
      Disp.AddPair(TJSONPair.Create('height_pt', FFNumber(Display.HeightPt)));
      Disp.AddPair(TJSONPair.Create('scale', FFNumber(Display.Scale)));
      Origin := TJSONArray.Create;
      Origin.AddElement(FFNumber(Display.Origin[0]));
      Origin.AddElement(FFNumber(Display.Origin[1]));
      Disp.AddPair(TJSONPair.Create('origin', Origin));
      Disps.AddElement(Disp);
    end;

    if FFModePostsNothing(FCfg.Mode) then
      InputBackend := 'dry-run'
    else
      InputBackend := FBackends.Input.Name;
    if FCfg.ClientName <> '' then
      ClientName := FCfg.ClientName
    else
      ClientName := FF_CLIENT_NAME;

    Data := TJSONObject.Create;
    FFWriteSessionCreate(Data, Modes, FCfg.Mode, '', Disps, Caps,
      InputBackend, FCfg.Platform, ClientName);
    if FCfg.BoundName <> '' then
      FFWriteString(Data, 'target_app', FCfg.BoundName);
    if FCfg.Mode = fmDrive then
      Data.AddPair('drive_consent', FCfg.DriveConsent);

    if not SendFrame(FFEventSessionCreate, Data, AErr) then
      Exit(False);
  finally
    Disps.Free;
  end;

  Deadline := NowSec + (ATimeoutMs / 1000.0);
  repeat
    EvType := '';
    if ATimeoutMs = 0 then
      Rem := 0
    else
    begin
      RemMs := (Deadline - NowSec) * 1000.0;
      if RemMs < 0.0 then
        RemMs := 0.0;
      RemI := Trunc(RemMs);
      Rem := Cardinal(RemI);
    end;
    if not Pump(Rem, EvType, AErr) then
      Exit(False);
    if EvType = FFEventSessionCreated then
      Exit(True);
  until NowSec >= Deadline;
  AErr := 'no session.created from the brain';
end;

function TFFClient.Pump(ATimeoutMs: Cardinal; out AEventType: string;
  out AErr: string): Boolean;
var
  Msg: TFFIncoming;
  Res: TFFRecvResult;
  RecvErr: string;
  Env: TFFEnvelope;
begin
  AEventType := '';
  AErr := '';
  { A parked confirmation whose countdown ran out is a denial (план:
    таймаут = отказ). Checked before the receive so a stale pill can never
    outlive its deadline, even while nothing arrives. }
  if FConfirm.Pending and (FConfirm.PollDue(NowSec) = cfeExpired) then
    if not SendConfirmReply(FConfirm.ConfirmId, False, AErr) then
      Exit(False);
  Res := FTransport.Recv(ATimeoutMs, Msg, RecvErr);
  case Res of
    rrError:
      begin
        AErr := RecvErr;
        Exit(False);
      end;
    rrTimeout:
      begin
        { Nothing arrived: the queue drain still runs, as in the Rust pump. }
        if not RunQueue(AErr) then
          Exit(False);
        Exit(True);
      end;
  else
    case Msg.Kind of
      ikClosed:
        begin
          AErr := 'brain closed the session';
          Exit(False);
        end;
      ikBinary:
        begin
          { voice_out (kind 3) hands its PCM to the playback sink; every other
            media kind is ignored. A bad frame never breaks the session. }
          RouteVoice(Msg.Bytes);
          Exit(True);
        end;
    else
      begin
        try
          Env := TFFEnvelope.Parse(Msg.Text);
          try
            if Assigned(FSink) then
              FSink(Env);
            AEventType := Env.EventType;
            if not HandleOne(Env, AErr) then
              Exit(False);
          finally
            Env.Free;
          end;
        except
          on E: EFFEnvelope do
          begin
            AErr := E.Message;
            Exit(False);
          end;
        end;
        Exit(True);
      end;
    end;
  end;
end;

{ Split a binary media frame and route a voice_out payload to the sink. Any
  other kind, a malformed frame, or a missing sink is a silent drop: one bad
  voice frame must never tear down the session. }
procedure TFFClient.RouteVoice(const ABytes: TBytes);
var
  Header: TFFMediaHeader;
  Payload: TBytes;
begin
  if not FFSplitFrame(ABytes, Header, Payload) then
    Exit;
  if (Header.Kind = MediaKindToByte(mtVoiceOut)) and Assigned(FVoiceSink) then
    FVoiceSink(Payload);
end;

procedure TFFClient.InjectUserEvent(const AEvent: TFFUserEvent);
var
  N: Integer;
begin
  N := Length(FPending);
  SetLength(FPending, N + 1);
  FPending[N] := AEvent;
end;

function TFFClient.ConfirmPending: Boolean;
begin
  Result := FConfirm.Pending;
end;

function TFFClient.ConfirmSummary: string;
begin
  Result := FConfirm.SummaryText;
end;

function TFFClient.ConfirmLeftS: Double;
begin
  Result := FConfirm.Remaining(NowSec);
end;

procedure TFFClient.ConfirmHover(Inside: Boolean);
begin
  FConfirm.Hover(Inside, NowSec);
end;

function TFFClient.ConfirmAnswer(AApproved: Boolean;
  out AErr: string): TFFConfirmEvent;
begin
  AErr := '';
  Result := FConfirm.Answer(AApproved, NowSec);
  if (Result = cfeApproved) or (Result = cfeDenied) then
    if not SendConfirmReply(FConfirm.ConfirmId, Result = cfeApproved, AErr) then
      Result := cfeNone;
end;

end.