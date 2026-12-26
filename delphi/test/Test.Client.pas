unit Test.Client;

{ Session-loop tests for Freefall.Client over FFMakeMemPair + the fake
  backends, fully headless. Mirrors the session.rs decisions: start waits
  for session.created, commands run through the queue and go out as
  computer.command.results, confirm.reply follows the policy (cpPrompt
  parks the request: settle window, hover pause, timeout = denial), user
  input produces computer.input.nack + failed results, Paused/Listening
  clear the queue, ax.query answers with the (still empty) element table,
  and the wait gate holds until the injected clock moves. }

interface

uses
  DUnitX.TestFramework, System.SysUtils, System.Json,
  Freefall.Protocol.Types, Freefall.Protocol.Json, Freefall.Protocol.Media,
  Freefall.Protocol.Envelope, Freefall.Transport, Freefall.Safety,
  Freefall.Session, Freefall.Privacy, Freefall.Backend,
  Freefall.Backend.Fakes, Freefall.Client, Freefall.Audio.Capture,
  Freefall.Audio.Playback, Freefall.UI.Confirm;

type
  TClientTests = class
  private
    FNowVal: Double;
    FNowAdvances: Boolean;
  public
    [Test]
    procedure StartSendsCreateAndStoresSession;
    [Test]
    procedure StartStoresProviderFromSessionCreated;
    [Test]
    procedure StartProviderStaysEmptyWhenAbsent;
    [Test]
    procedure StartOrdersBoundDisplayFirstWhenPrivate;
    [Test]
    procedure StartTimesOutWithoutBrain;
    [Test]
    procedure SendTextPostsInputTextAppend;
    [Test]
    procedure CommandsRunAndResultsGoOut;
    [Test]
    procedure ConfirmDefaultDenies;
    [Test]
    procedure ConfirmApprovePolicyApproves;
    [Test]
    procedure ConfirmPromptParksUntilAnswered;
    [Test]
    procedure ConfirmPromptExpiresIntoDenial;
    [Test]
    procedure ConfirmPromptHoverPausesTheCountdown;
    [Test]
    procedure UserInputInterruptNacksAndFails;
    [Test]
    procedure DoubleEscapeStopsTheSession;
    [Test]
    procedure LabelPausedClearsTheQueue;
    [Test]
    procedure AxQueryAnswerCarriesNoAppWhenUnbound;
    [Test]
    procedure AxQueryAnswerCarriesAppWhenBound;
    [Test]
    procedure AxQueryReadsTheTreeFreshAfterCapture;
    [Test]
    procedure WaitGateHoldsUntilTheClockMoves;
    [Test]
    procedure InkDrawFoldsOntoTheBoard;
    [Test]
    procedure DrawClearedSendsTheEvent;
    [Test]
    procedure DrawCapabilityWhenOverlayBundled;
    [Test]
    procedure SayAndErrorAreRecorded;
    [Test]
    procedure CaptureOnceFullScreenSendsBinaryAndMeta;
    [Test]
    procedure CaptureOnceFullScreenRecordsFrameMappingForCommands;
    [Test]
    procedure CaptureOnceRefusesWhenTheTargetWindowIsGone;
    [Test]
    procedure CaptureOnceGuardStopsOnAForeignFrame;
    [Test]
    procedure CaptureOnceBoundPublishesTheElementTable;
    [Test]
    procedure CaptureTickSendsOneFramePerSecond;
    [Test]
    procedure CaptureTickSkipsWhenNoSession;
    [Test]
    procedure SendStateCarriesHeldPointerAndFrontmostForTheBoundTarget;
    [Test]
    procedure SendStateSilencesFrontmostWhenTargetIsNotFrontmost;
    [Test]
    procedure SendStateOmitsDriveConsentOutsideDriveMode;
    [Test]
    procedure SinkSeesParsedBrainFrames;
    [Test]
    procedure SinkDoesNotSeeSkippedOrBrokenFrames;
    [Test]
    procedure AudioInGoesOutAsBinaryFrame;
    [Test]
    procedure AudioEndSendsEmptyInputAudioEnd;
    [Test]
    procedure VoiceOutFrameFeedsTheSink;
    [Test]
    procedure OtherBinaryFramesAreIgnored;
    [Test]
    procedure VoiceOutCapabilityJoinsTheList;
    [Test]
    procedure VoiceUplinkFlowsThroughTheCapture;
    [Test]
    procedure VoiceOutFlowsThroughThePlayback;
  end;

implementation

var
  GBrainId: Integer = 0;
  GSinkSeen: string = '';
  { Captured voice_out payload for the sink tests: how many times the sink
    fired and the bytes it last received. }
  GVoiceCalls: Integer = 0;
  GVoicePcm: TBytes;
  { Fixed clock for the interactive-confirm tests: the client reads it via
    C.Clock, and the tests move GNow by hand. }
  GNow: Double;

{ Build the client over a fresh mem pair; AB is the brain side. AFab must
  stay alive in the caller (it owns the fake objects). }
procedure MakeClient(out AClient: TFFClient; out AB: IFFTransport;
  out AFab: TFFFakeBackends; AMode: TFFMode; AConfirm: TFFConfirmPolicy;
  const ABoundName: string = ''; AHasTarget: Boolean = False;
  ADisplay: Cardinal = 1; AConsent: Boolean = False;
  AInkOverlay: Boolean = False; AVoiceOut: Boolean = False);
var
  A: IFFTransport;
  Cfg: TFFClientConfig;
  Target: TFFTargetBinding;
begin
  FFMakeMemPair(A, AB);
  Target.Pid := 4242;
  Target.StartTime := 777;
  AFab := FFMakeFakeBackends(AHasTarget, Target);
  Cfg.Mode := AMode;
  Cfg.Confirm := AConfirm;
  Cfg.Platform := 'windows';
  Cfg.ClientName := '';
  Cfg.BoundName := ABoundName;
  Cfg.DriveConsent := AConsent;
  Cfg.Display := ADisplay;
  Cfg.InkOverlay := AInkOverlay;
  Cfg.VoiceOut := AVoiceOut;
  AClient := TFFClient.Create(A, AFab.Backends, Cfg);
end;

{ A valid brain frame (id, session, ts filled) as JSON text. Takes
  ownership of AData. }
function BrainFrame(const AEvent: string; AData: TJSONObject;
  const ASession: string): string;
var
  Env: TFFEnvelope;
begin
  Inc(GBrainId);
  Env := TFFEnvelope.Create(AEvent);
  try
    Env.Id := 'b' + IntToStr(GBrainId);
    Env.SetSession(ASession);
    Env.SetTs(GBrainId);
    Env.AssignData(AData, True);
    Env.Validate;
    Result := Env.ToJson;
  finally
    Env.Free;
  end;
end;

function RecvText(AB: IFFTransport; out AJson: string;
  out AErr: string): Boolean;
var
  Msg: TFFIncoming;
  R: TFFRecvResult;
  Err: string;
begin
  AJson := '';
  AErr := '';
  R := AB.Recv(0, Msg, Err);
  if (R <> rrIncoming) or (Msg.Kind <> ikText) then
  begin
    AErr := 'no text frame from the client';
    Exit(False);
  end;
  AJson := Msg.Text;
  Result := True;
end;

procedure FillCmd(Arr: TJSONArray; const ACmdId, ALine: string);
var
  Cmd: TJSONObject;
begin
  Cmd := TJSONObject.Create;
  FFWriteString(Cmd, 'cmd_id', ACmdId);
  FFWriteString(Cmd, 'line', ALine);
  Arr.AddElement(Cmd);
end;

{ ------- tests ------- }

procedure TClientTests.StartSendsCreateAndStoresSession;
var
  C: TFFClient;
  B: IFFTransport;
  Fab: TFFFakeBackends;
  Data: TJSONObject;
  Json, Err: string;
  Env: TFFEnvelope;
  Arr, Caps: TJSONArray;
begin
  MakeClient(C, B, Fab, fmDryRun, cpDeny);
  try
    Data := TJSONObject.Create;
    FFWriteString(Data, 'session', 's-42');
    FFWriteString(Data, 'brain', 'test-brain');
    Assert.IsTrue(B.SendText(BrainFrame('session.created', Data, 's-42'), Err));
    Assert.IsTrue(Err = '');

    Assert.IsTrue(C.Start(1000, Err), Err);
    Assert.IsTrue(C.HasSession, 'start stored a session');
    Assert.IsTrue(C.Session = 's-42', 'session id matches the brain');

    { What the client sent: session.create on the brain side. }
    Assert.IsTrue(RecvText(B, Json, Err), Err);
    Env := TFFEnvelope.Parse(Json);
    try
      Assert.IsTrue(Env.EventType = 'session.create', 'event name');
      Assert.IsTrue(Env.SessionIsNull, 'session is null before created');
      Assert.IsTrue(Env.Id = 'evt_0000000000000001', 'first id');
      Assert.IsTrue(FFReadString(Env.Data, 'mode', Json)
        and (Json = 'dry-run'), 'mode is dry-run');
      Assert.IsTrue(FFReadArray(Env.Data, 'modes', Arr), 'modes array');
      Assert.IsTrue(Arr.Count = 1, 'one mode listed');
      Assert.IsTrue(FFReadString(Env.Data, 'input_backend', Json)
        and (Json = 'dry-run'), 'input backend is dry-run');
      Assert.IsTrue(FFReadString(Env.Data, 'client', Json)
        and (Json = FF_CLIENT_NAME), 'client name');
      Assert.IsTrue(FFReadString(Env.Data, 'platform', Json)
        and (Json = 'windows'), 'platform is windows');
      Assert.IsTrue(FFReadArray(Env.Data, 'displays', Arr), 'displays array');
      Assert.IsTrue(Arr.Count = 1, 'one display listed');
      Assert.IsTrue(FFReadArray(Env.Data, 'capabilities', Caps),
        'capabilities array');
      Assert.IsTrue(Caps.Count = 1, 'unbound: one capability');
      Assert.IsTrue((Caps.Items[0] as TJSONString).Value = 'ax.query',
        'capability is ax.query');
    finally
      Env.Free;
    end;
    Assert.IsTrue(C.QueueCount = 0, 'queue empty after start');
  finally
    C.Free;
  end;
end;

procedure TClientTests.StartStoresProviderFromSessionCreated;
var
  C: TFFClient;
  B: IFFTransport;
  Fab: TFFFakeBackends;
  Data: TJSONObject;
  Err: string;
begin
  MakeClient(C, B, Fab, fmDryRun, cpDeny);
  try
    Data := TJSONObject.Create;
    FFWriteString(Data, 'session', 's-7');
    FFWriteString(Data, 'brain', 'test-brain');
    FFWriteString(Data, 'provider', 'ollama:llama3');
    Assert.IsTrue(B.SendText(BrainFrame('session.created', Data, 's-7'), Err));
    Assert.IsTrue(C.Start(1000, Err), Err);
    Assert.IsTrue(C.Provider = 'ollama:llama3',
      'the provider of session.created reaches the client');
  finally
    C.Free;
  end;
end;

procedure TClientTests.StartProviderStaysEmptyWhenAbsent;
var
  C: TFFClient;
  B: IFFTransport;
  Fab: TFFFakeBackends;
  Data: TJSONObject;
  Err: string;
begin
  MakeClient(C, B, Fab, fmDryRun, cpDeny);
  try
    Data := TJSONObject.Create;
    FFWriteString(Data, 'session', 's-8');
    FFWriteString(Data, 'brain', 'test-brain');
    Assert.IsTrue(B.SendText(BrainFrame('session.created', Data, 's-8'), Err));
    Assert.IsTrue(C.Start(1000, Err), Err);
    Assert.IsTrue(C.Provider = '',
      'session.created without a provider stays empty');
  finally
    C.Free;
  end;
end;

procedure TClientTests.StartTimesOutWithoutBrain;
var
  C: TFFClient;
  B: IFFTransport;
  Fab: TFFFakeBackends;
  Err: string;
begin
  FNowVal := 0.0;
  FNowAdvances := True;
  MakeClient(C, B, Fab, fmDryRun, cpDeny);
  try
    { A clock that advances one second per read: the Start deadline passes. }
    C.Clock := function(): Double
      begin
        Result := FNowVal;
        if FNowAdvances then
          FNowVal := FNowVal + 1.0;
      end;
    Assert.IsFalse(C.Start(1000, Err));
    Assert.IsTrue(Err = 'no session.created from the brain');
    Assert.IsFalse(C.HasSession);
  finally
    C.Free;
  end;
end;

procedure TClientTests.SendTextPostsInputTextAppend;
var
  C: TFFClient;
  B: IFFTransport;
  Fab: TFFFakeBackends;
  Json, Err, S: string;
  Env: TFFEnvelope;
begin
  MakeClient(C, B, Fab, fmDryRun, cpDeny);
  try
    Assert.IsTrue(C.SendText('hello from the test', Err), Err);
    Assert.IsTrue(Err = '', 'no error on success');

    { The client posted input.text.append carrying the text. }
    Assert.IsTrue(RecvText(B, Json, Err), Err);
    Env := TFFEnvelope.Parse(Json);
    try
      Assert.IsTrue(Env.EventType = 'input.text.append', 'event name');
      Assert.IsTrue(FFReadString(Env.Data, 'text', S)
        and (S = 'hello from the test'), 'text carried');
    finally
      Env.Free;
    end;
  finally
    C.Free;
  end;
end;

procedure TClientTests.StartOrdersBoundDisplayFirstWhenPrivate;
var
  C: TFFClient;
  B: IFFTransport;
  Fab: TFFFakeBackends;
  Second: TFFDisplayInfo;
  Data: TJSONObject;
  Json, Err: string;
  Env: TFFEnvelope;
  Arr: TJSONArray;
  Id: Double;
begin
  MakeClient(C, B, Fab, fmDryRun, cpDeny, 'Target App', True, 2);
  try
    Second.Id := 2;
    Second.WidthPt := 1920;
    Second.HeightPt := 1080;
    Second.Scale := 1;
    Second.Origin[0] := 1280;
    Second.Origin[1] := 0;
    Fab.Capture.AddExtraDisplay(Second);

    Data := TJSONObject.Create;
    FFWriteString(Data, 'session', 's-42');
    FFWriteString(Data, 'brain', 'test-brain');
    Assert.IsTrue(B.SendText(BrainFrame('session.created', Data, 's-42'), Err));
    Assert.IsTrue(C.Start(1000, Err), Err);

    Assert.IsTrue(RecvText(B, Json, Err), Err);
    Env := TFFEnvelope.Parse(Json);
    try
      Assert.IsTrue(Env.EventType = 'session.create', 'event name');
      Assert.IsTrue(FFReadArray(Env.Data, 'displays', Arr), 'displays array');
      Assert.IsTrue(Arr.Count = 2, 'both displays listed');
      Assert.IsTrue(FFReadNumber(Arr.Items[0] as TJSONObject, 'id', Id)
        and (Id = 2.0), 'the bound display heads the list');
      Assert.IsTrue(FFReadNumber(Arr.Items[1] as TJSONObject, 'id', Id)
        and (Id = 1.0), 'the other display follows');
    finally
      Env.Free;
    end;
  finally
    C.Free;
  end;
end;

procedure TClientTests.CommandsRunAndResultsGoOut;
var
  C: TFFClient;
  B: IFFTransport;
  Fab: TFFFakeBackends;
  Data: TJSONObject;
  Cmds: TJSONArray;
  Json, Err, S: string;
  Ok: Boolean;
  At: Double;
  Env: TFFEnvelope;
  Arr, RArr: TJSONArray;
  Obs, Observed: TJSONObject;
  EvType: string;
begin
  MakeClient(C, B, Fab, fmDryRun, cpDeny);
  try
    Data := TJSONObject.Create;
    FFWriteString(Data, 'session', 's-42');
    FFWriteString(Data, 'brain', 'test-brain');
    Assert.IsTrue(B.SendText(BrainFrame('session.created', Data, 's-42'), Err));
    Assert.IsTrue(C.Start(1000, Err), Err);

    { Start left the session.create the client sent waiting on the brain
      side; drain it so the next reply read is the results frame. }
    Assert.IsTrue(RecvText(B, Json, Err), Err);

    Data := TJSONObject.Create;
    Cmds := TJSONArray.Create;
    FillCmd(Cmds, 'c1', 'say hello');
    FFWriteArray(Data, 'cmds', Cmds);
    Cmds.Free;
    FFWriteString(Data, 'turn', 't1');
    Assert.IsTrue(B.SendText(BrainFrame('computer.commands', Data, 's-42'), Err));

    Err := '';
    Assert.IsTrue(C.Pump(0, EvType, Err), Err);
    Assert.IsTrue(EvType = 'computer.commands', 'frame type');
    Assert.IsTrue(C.QueueCount = 0, 'queue drained');

    { The noop result went out as computer.command.results. }
    Assert.IsTrue(RecvText(B, Json, Err), Err);
    Env := TFFEnvelope.Parse(Json);
    try
      Assert.IsTrue(Env.EventType = 'computer.command.results',
        'results event');
      Assert.IsTrue(Env.Session = 's-42', 'session s-42');
      Assert.IsTrue(Env.Id = 'evt_0000000000000002', 'second id');
      Assert.IsTrue(FFReadArray(Env.Data, 'results', RArr), 'results array');
      Assert.IsTrue(RArr.Count = 1, 'one result');
      Obs := RArr.Items[0] as TJSONObject;
      Assert.IsTrue(FFReadString(Obs, 'cmd_id', S) and (S = 'c1'),
        'cmd id c1');
      Assert.IsTrue(FFReadBool(Obs, 'ok', Ok) and Ok, 'ok is true');
      Assert.IsTrue(FFReadNumber(Obs, 'at', At), 'at is present');
      Assert.IsTrue(At >= 0, 'at is non-negative');
      Assert.IsTrue(FFReadObject(Obs, 'observed', Observed),
        'observed object');
      Assert.IsTrue(FFReadString(Observed, 'via', S) and (S = 'noop'),
        'via is noop');
    finally
      Env.Free;
    end;
  finally
    C.Free;
  end;
end;

procedure TClientTests.ConfirmDefaultDenies;
var
  C: TFFClient;
  B: IFFTransport;
  Fab: TFFFakeBackends;
  Data: TJSONObject;
  Json, Err, S: string;
  Ok: Boolean;
  Env: TFFEnvelope;
  EvType: string;
begin
  MakeClient(C, B, Fab, fmDryRun, cpDeny);
  try
    Data := TJSONObject.Create;
    FFWriteString(Data, 'confirm_id', 'cf1');
    FFWriteString(Data, 'cmd_id', 'c9');
    FFWriteString(Data, 'summary', 'press save');
    FFWriteNumber(Data, 'countdown_s', 5);
    Assert.IsTrue(B.SendText(BrainFrame('confirm.request', Data, 's-42'), Err));

    Err := '';
    Assert.IsTrue(C.Pump(0, EvType, Err), Err);
    Assert.IsTrue(EvType = 'confirm.request');

    Assert.IsTrue(RecvText(B, Json, Err), Err);
    Env := TFFEnvelope.Parse(Json);
    try
      Assert.IsTrue(Env.EventType = 'confirm.reply');
      Assert.IsTrue(Env.SessionIsNull);
      Assert.IsTrue(FFReadString(Env.Data, 'confirm_id', S) and (S = 'cf1'));
      Assert.IsTrue(FFReadBool(Env.Data, 'approved', Ok) and not Ok);
    finally
      Env.Free;
    end;
  finally
    C.Free;
  end;
end;

procedure TClientTests.ConfirmApprovePolicyApproves;
var
  C: TFFClient;
  B: IFFTransport;
  Fab: TFFFakeBackends;
  Data: TJSONObject;
  Json, Err, S: string;
  Ok: Boolean;
  Env: TFFEnvelope;
  EvType: string;
begin
  MakeClient(C, B, Fab, fmDryRun, cpApprove);
  try
    Data := TJSONObject.Create;
    FFWriteString(Data, 'confirm_id', 'cf2');
    FFWriteString(Data, 'cmd_id', 'c9');
    FFWriteString(Data, 'summary', 'press save');
    FFWriteNumber(Data, 'countdown_s', 5);
    Assert.IsTrue(B.SendText(BrainFrame('confirm.request', Data, 's-42'), Err));

    Err := '';
    Assert.IsTrue(C.Pump(0, EvType, Err), Err);
    Assert.IsTrue(EvType = 'confirm.request');

    Assert.IsTrue(RecvText(B, Json, Err), Err);
    Env := TFFEnvelope.Parse(Json);
    try
      Assert.IsTrue(Env.EventType = 'confirm.reply');
      Assert.IsTrue(FFReadString(Env.Data, 'confirm_id', S) and (S = 'cf2'));
      Assert.IsTrue(FFReadBool(Env.Data, 'approved', Ok) and Ok);
    finally
      Env.Free;
    end;
  finally
    C.Free;
  end;
end;

procedure TClientTests.ConfirmPromptParksUntilAnswered;
var
  C: TFFClient;
  B: IFFTransport;
  Fab: TFFFakeBackends;
  Data: TJSONObject;
  Json, Err, S: string;
  Ok: Boolean;
  Ev: TFFConfirmEvent;
  Env: TFFEnvelope;
  EvType: string;
begin
  GNow := 0.0;
  MakeClient(C, B, Fab, fmDryRun, cpPrompt);
  try
    C.Clock := function(): Double
      begin
        Result := GNow;
      end;
    Data := TJSONObject.Create;
    FFWriteString(Data, 'confirm_id', 'cf7');
    FFWriteString(Data, 'cmd_id', 'c9');
    FFWriteString(Data, 'summary', 'press save');
    FFWriteNumber(Data, 'countdown_s', 5);
    Assert.IsTrue(B.SendText(BrainFrame('confirm.request', Data, 's-42'), Err));

    Err := '';
    Assert.IsTrue(C.Pump(0, EvType, Err), Err);
    Assert.IsTrue(EvType = 'confirm.request');
    { Nothing went out yet: cpPrompt never auto-replies. }
    Assert.IsFalse(RecvText(B, Json, Err), 'no reply while parked');
    Assert.IsTrue(C.ConfirmPending, 'confirm parked');
    Assert.IsTrue(C.ConfirmSummary = 'press save', 'summary kept');
    Assert.IsTrue((C.ConfirmLeftS > 4.9) and (C.ConfirmLeftS <= 5.0),
      'countdown intact');

    { An approval inside the settle window is not the user's. }
    GNow := 0.2;
    Ev := C.ConfirmAnswer(True, Err);
    Assert.IsTrue(Ev = cfeSettleIgnored, 'too-fresh approval ignored');
    Assert.IsTrue(C.ConfirmPending, 'pill stays pending');
    Assert.IsFalse(RecvText(B, Json, Err), 'no reply for the ignored approval');

    { Past the settle window the same approval lands. }
    GNow := 0.6;
    Ev := C.ConfirmAnswer(True, Err);
    Assert.IsTrue(Ev = cfeApproved, 'approval counts');
    Assert.IsFalse(C.ConfirmPending, 'pill cleared');

    Assert.IsTrue(RecvText(B, Json, Err), Err);
    Env := TFFEnvelope.Parse(Json);
    try
      Assert.IsTrue(Env.EventType = 'confirm.reply');
      Assert.IsTrue(FFReadString(Env.Data, 'confirm_id', S) and (S = 'cf7'));
      Assert.IsTrue(FFReadBool(Env.Data, 'approved', Ok) and Ok);
    finally
      Env.Free;
    end;
  finally
    C.Free;
  end;
end;

procedure TClientTests.ConfirmPromptExpiresIntoDenial;
var
  C: TFFClient;
  B: IFFTransport;
  Fab: TFFFakeBackends;
  Data: TJSONObject;
  Json, Err, S: string;
  Ok: Boolean;
  Env: TFFEnvelope;
  EvType: string;
begin
  GNow := 0.0;
  MakeClient(C, B, Fab, fmDryRun, cpPrompt);
  try
    C.Clock := function(): Double
      begin
        Result := GNow;
      end;
    Data := TJSONObject.Create;
    FFWriteString(Data, 'confirm_id', 'cf8');
    FFWriteString(Data, 'summary', 'delete file');
    FFWriteNumber(Data, 'countdown_s', 2);
    Assert.IsTrue(B.SendText(BrainFrame('confirm.request', Data, 's-42'), Err));

    Err := '';
    Assert.IsTrue(C.Pump(0, EvType, Err), Err);

    { Countdown runs out: the next pump answers "no" on the wire. }
    GNow := 2.5;
    Err := '';
    Assert.IsTrue(C.Pump(0, EvType, Err), Err);
    Assert.IsFalse(C.ConfirmPending, 'expired confirm is gone');

    Assert.IsTrue(RecvText(B, Json, Err), Err);
    Env := TFFEnvelope.Parse(Json);
    try
      Assert.IsTrue(Env.EventType = 'confirm.reply');
      Assert.IsTrue(FFReadString(Env.Data, 'confirm_id', S) and (S = 'cf8'));
      Assert.IsTrue(FFReadBool(Env.Data, 'approved', Ok) and not Ok);
    finally
      Env.Free;
    end;
  finally
    C.Free;
  end;
end;

procedure TClientTests.ConfirmPromptHoverPausesTheCountdown;
var
  C: TFFClient;
  B: IFFTransport;
  Fab: TFFFakeBackends;
  Data: TJSONObject;
  Json, Err, S: string;
  Ok: Boolean;
  Env: TFFEnvelope;
  EvType: string;
begin
  GNow := 0.0;
  MakeClient(C, B, Fab, fmDryRun, cpPrompt);
  try
    C.Clock := function(): Double
      begin
        Result := GNow;
      end;
    Data := TJSONObject.Create;
    FFWriteString(Data, 'confirm_id', 'cf9');
    FFWriteString(Data, 'summary', 'send email');
    FFWriteNumber(Data, 'countdown_s', 5);
    Assert.IsTrue(B.SendText(BrainFrame('confirm.request', Data, 's-42'), Err));

    Err := '';
    Assert.IsTrue(C.Pump(0, EvType, Err), Err);

    { Mouse rests on the pill at t=1: the countdown freezes there. }
    GNow := 1.0;
    C.ConfirmHover(True);
    GNow := 9.0;
    Err := '';
    Assert.IsTrue(C.Pump(0, EvType, Err), Err);
    Assert.IsTrue(C.ConfirmPending, 'hovered pill does not expire');
    Assert.IsTrue((C.ConfirmLeftS > 3.9) and (C.ConfirmLeftS < 4.1),
      'countdown frozen at ~4s left');

    { Leaving at t=9 banks the pause; the remaining 4s run out by t=13. }
    C.ConfirmHover(False);
    GNow := 13.0;
    Err := '';
    Assert.IsTrue(C.Pump(0, EvType, Err), Err);
    Assert.IsFalse(C.ConfirmPending, 'expired after leaving');

    Assert.IsTrue(RecvText(B, Json, Err), Err);
    Env := TFFEnvelope.Parse(Json);
    try
      Assert.IsTrue(Env.EventType = 'confirm.reply');
      Assert.IsTrue(FFReadString(Env.Data, 'confirm_id', S) and (S = 'cf9'));
      Assert.IsTrue(FFReadBool(Env.Data, 'approved', Ok) and not Ok);
    finally
      Env.Free;
    end;
  finally
    C.Free;
  end;
end;

procedure TClientTests.UserInputInterruptNacksAndFails;
var
  C: TFFClient;
  B: IFFTransport;
  Fab: TFFFakeBackends;
  Data: TJSONObject;
  Cmds: TJSONArray;
  Ev: TFFUserEvent;
  Json, Err, S: string;
  Env: TFFEnvelope;
  Arr, RArr: TJSONArray;
  Obs: TJSONObject;
  Ok: Boolean;
  EvType: string;
begin
  MakeClient(C, B, Fab, fmDrive, cpDeny);
  try
    { One user keypress while commands are in flight: a takeover. }
    Ev.Kind := ukekKeyDown;
    Ev.Tag := 0;
    Ev.At := 3.0;
    C.InjectUserEvent(Ev);

    Data := TJSONObject.Create;
    Cmds := TJSONArray.Create;
    FillCmd(Cmds, 'c1', 'say a');
    FillCmd(Cmds, 'c2', 'say b');
    FFWriteArray(Data, 'cmds', Cmds);
    Cmds.Free;
    Assert.IsTrue(B.SendText(BrainFrame('computer.commands', Data, 's-42'), Err));

    Err := '';
    Assert.IsTrue(C.Pump(0, EvType, Err), Err);
    Assert.IsTrue(EvType = 'computer.commands', 'frame type');
    Assert.IsTrue(C.QueueCount = 0, 'queue drained');
    Assert.IsTrue(not C.Stopped);

    { 1) computer.input.nack: user-input scope, both drained ids. }
    Assert.IsTrue(RecvText(B, Json, Err), Err);
    Env := TFFEnvelope.Parse(Json);
    try
      Assert.IsTrue(Env.EventType = 'computer.input.nack');
      Assert.IsTrue(Env.SessionIsNull);
      Assert.IsTrue(FFReadString(Env.Data, 'scope', S) and (S = 'user-input'));
      Assert.IsTrue(FFReadArray(Env.Data, 'cmd_ids', Arr));
      Assert.IsTrue(Arr.Count = 2);
      Assert.IsTrue(FFReadArray(Env.Data, 'released', Arr));
      Assert.IsTrue(Arr.Count = 0);
    finally
      Env.Free;
    end;

    { 2) computer.command.results: both failed as interrupted by the user. }
    Assert.IsTrue(RecvText(B, Json, Err), Err);
    Env := TFFEnvelope.Parse(Json);
    try
      Assert.IsTrue(Env.EventType = 'computer.command.results');
      Assert.IsTrue(FFReadArray(Env.Data, 'results', RArr));
      Assert.IsTrue(RArr.Count = 2);
      Obs := RArr.Items[0] as TJSONObject;
      Assert.IsTrue(FFReadString(Obs, 'cmd_id', S) and (S = 'c1'));
      Assert.IsTrue(FFReadBool(Obs, 'ok', Ok) and not Ok);
      Assert.IsTrue(FFReadString(Obs, 'error', S)
        and (S = FFErrInterruptedByUser));
      Obs := RArr.Items[1] as TJSONObject;
      Assert.IsTrue(FFReadString(Obs, 'cmd_id', S) and (S = 'c2'));
      Assert.IsTrue(FFReadBool(Obs, 'ok', Ok) and not Ok);
      Assert.IsTrue(FFReadString(Obs, 'error', S)
        and (S = FFErrInterruptedByUser));
    finally
      Env.Free;
    end;
  finally
    C.Free;
  end;
end;

procedure TClientTests.DoubleEscapeStopsTheSession;
var
  C: TFFClient;
  B: IFFTransport;
  Fab: TFFFakeBackends;
  Data: TJSONObject;
  Cmds: TJSONArray;
  Ev: TFFUserEvent;
  Json, Err, S: string;
  Env: TFFEnvelope;
  Arr, RArr: TJSONArray;
  Obs: TJSONObject;
  Ok: Boolean;
  EvType: string;
begin
  { Background mode: a single Escape never interrupts, only the double one
    kills - keeps the kill test free of interrupt noise. }
  MakeClient(C, B, Fab, fmBackground, cpDeny);
  try
    Ev.Kind := ukekKeyDownEscape;
    Ev.Tag := 0;
    Ev.At := 1.0;
    C.InjectUserEvent(Ev);
    Ev.At := 1.6;
    C.InjectUserEvent(Ev);

    Data := TJSONObject.Create;
    Cmds := TJSONArray.Create;
    FillCmd(Cmds, 'c1', 'say x');
    FFWriteArray(Data, 'cmds', Cmds);
    Cmds.Free;
    Assert.IsTrue(B.SendText(BrainFrame('computer.commands', Data, 's-42'), Err));

    Err := '';
    Assert.IsTrue(C.Pump(0, EvType, Err), Err);
    Assert.IsTrue(EvType = 'computer.commands');
    Assert.IsTrue(C.Stopped);

    { nack: escape scope, the drained command id. }
    Assert.IsTrue(RecvText(B, Json, Err), Err);
    Env := TFFEnvelope.Parse(Json);
    try
      Assert.IsTrue(Env.EventType = 'computer.input.nack');
      Assert.IsTrue(FFReadString(Env.Data, 'scope', S) and (S = 'escape'));
      Assert.IsTrue(FFReadArray(Env.Data, 'cmd_ids', Arr));
      Assert.IsTrue(Arr.Count = 1);
    finally
      Env.Free;
    end;

    { the command failed as interrupted by the user. }
    Assert.IsTrue(RecvText(B, Json, Err), Err);
    Env := TFFEnvelope.Parse(Json);
    try
      Assert.IsTrue(Env.EventType = 'computer.command.results');
      Assert.IsTrue(FFReadArray(Env.Data, 'results', RArr));
      Assert.IsTrue(RArr.Count = 1);
      Obs := RArr.Items[0] as TJSONObject;
      Assert.IsTrue(FFReadString(Obs, 'cmd_id', S) and (S = 'c1'));
      Assert.IsTrue(FFReadBool(Obs, 'ok', Ok) and not Ok);
      Assert.IsTrue(FFReadString(Obs, 'error', S)
        and (S = FFErrInterruptedByUser));
    finally
      Env.Free;
    end;

    { A later command is refused: stopped by the user. }
    Data := TJSONObject.Create;
    Cmds := TJSONArray.Create;
    FillCmd(Cmds, 'c2', 'say y');
    FFWriteArray(Data, 'cmds', Cmds);
    Cmds.Free;
    Assert.IsTrue(B.SendText(BrainFrame('computer.commands', Data, 's-42'), Err));
    Err := '';
    Assert.IsTrue(C.Pump(0, EvType, Err), Err);
    Assert.IsTrue(RecvText(B, Json, Err), Err);
    Env := TFFEnvelope.Parse(Json);
    try
      Assert.IsTrue(Env.EventType = 'computer.command.results');
      Assert.IsTrue(FFReadArray(Env.Data, 'results', RArr));
      Assert.IsTrue(RArr.Count = 1);
      Obs := RArr.Items[0] as TJSONObject;
      Assert.IsTrue(FFReadString(Obs, 'cmd_id', S) and (S = 'c2'));
      Assert.IsTrue(FFReadBool(Obs, 'ok', Ok) and not Ok);
      Assert.IsTrue(FFReadString(Obs, 'error', S)
        and (S = FFErrStoppedByUser));
    finally
      Env.Free;
    end;
  finally
    C.Free;
  end;
end;

procedure TClientTests.LabelPausedClearsTheQueue;
var
  C: TFFClient;
  B: IFFTransport;
  Fab: TFFFakeBackends;
  Data: TJSONObject;
  Cmds: TJSONArray;
  Json, Err: string;
  EvType: string;
begin
  MakeClient(C, B, Fab, fmDryRun, cpDeny);
  try
    Data := TJSONObject.Create;
    Cmds := TJSONArray.Create;
    FillCmd(Cmds, 'w1', 'wait 5000');
    FFWriteArray(Data, 'cmds', Cmds);
    Cmds.Free;
    Assert.IsTrue(B.SendText(BrainFrame('computer.commands', Data, 's-42'), Err));
    Err := '';
    Assert.IsTrue(C.Pump(0, EvType, Err), Err);
    Assert.IsTrue(EvType = 'computer.commands');
    Assert.IsTrue(C.QueueCount = 1);
    { The wait holds the queue: nothing was sent yet. }
    Assert.IsFalse(RecvText(B, Json, Err));

    Data := TJSONObject.Create;
    FFWriteString(Data, 'label', 'Paused');
    Assert.IsTrue(B.SendText(BrainFrame('computer.label.updated', Data, 's-42'), Err));
    Err := '';
    Assert.IsTrue(C.Pump(0, EvType, Err), Err);
    Assert.IsTrue(EvType = 'computer.label.updated');
    Assert.IsTrue(C.QueueCount = 0);
  finally
    C.Free;
  end;
end;

procedure TClientTests.AxQueryAnswerCarriesNoAppWhenUnbound;
var
  C: TFFClient;
  B: IFFTransport;
  Fab: TFFFakeBackends;
  Data: TJSONObject;
  Json, Err, S: string;
  Env: TFFEnvelope;
  Arr: TJSONArray;
  EvType: string;
begin
  MakeClient(C, B, Fab, fmDryRun, cpDeny);
  try
    Data := TJSONObject.Create;
    FFWriteString(Data, 'query_id', 'q1');
    Assert.IsTrue(B.SendText(BrainFrame('ax.query', Data, 's-42'), Err));
    Err := '';
    Assert.IsTrue(C.Pump(0, EvType, Err), Err);
    Assert.IsTrue(RecvText(B, Json, Err), Err);
    Env := TFFEnvelope.Parse(Json);
    try
      Assert.IsTrue(Env.EventType = 'ax.result');
      Assert.IsTrue(FFReadString(Env.Data, 'query_id', S) and (S = 'q1'));
      Assert.IsTrue(FFReadArray(Env.Data, 'elements', Arr));
      Assert.IsTrue(Arr.Count = 0);
      Assert.IsFalse(FFHas(Env.Data, 'app'));
    finally
      Env.Free;
    end;
  finally
    C.Free;
  end;
end;

procedure TClientTests.AxQueryAnswerCarriesAppWhenBound;
var
  C: TFFClient;
  B: IFFTransport;
  Fab: TFFFakeBackends;
  Data: TJSONObject;
  Json, Err, S: string;
  Env: TFFEnvelope;
  EvType: string;
begin
  MakeClient(C, B, Fab, fmDryRun, cpDeny, 'Notepad');
  try
    Data := TJSONObject.Create;
    FFWriteString(Data, 'query_id', 'q2');
    Assert.IsTrue(B.SendText(BrainFrame('ax.query', Data, 's-42'), Err));
    Err := '';
    Assert.IsTrue(C.Pump(0, EvType, Err), Err);
    Assert.IsTrue(RecvText(B, Json, Err), Err);
    Env := TFFEnvelope.Parse(Json);
    try
      Assert.IsTrue(Env.EventType = 'ax.result');
      Assert.IsTrue(FFReadString(Env.Data, 'query_id', S) and (S = 'q2'));
      Assert.IsTrue(FFReadString(Env.Data, 'app', S) and (S = 'Notepad'));
    finally
      Env.Free;
    end;
  finally
    C.Free;
  end;
end;

{ session.rs reads a fresh tree per ax.query; the answer must not come from
  a cached table. After a capture, the fake tree grows a second button and
  the query answers with both, the frame of the last capture, and the fake
  records exactly one extra tree read. }
procedure TClientTests.AxQueryReadsTheTreeFreshAfterCapture;
var
  C: TFFClient;
  B: IFFTransport;
  Fab: TFFFakeBackends;
  Data: TJSONObject;
  Json, Err, S: string;
  Env: TFFEnvelope;
  Msg: TFFIncoming;
  R: TFFRecvResult;
  Arr, FArr: TJSONArray;
  El: TJSONObject;
  Node: TFFAxNode;
  Nodes: TArray<TFFAxNode>;
  Binding: TFFTargetBinding;
  J: Integer;
  NumSave, NumSearch: Integer;
  EvType: string;
begin
  MakeClient(C, B, Fab, fmDryRun, cpDeny, 'Notepad', True);
  try
    Data := TJSONObject.Create;
    FFWriteString(Data, 'session', 's-42');
    FFWriteString(Data, 'brain', 'test-brain');
    Assert.IsTrue(B.SendText(BrainFrame('session.created', Data, 's-42'), Err));
    Assert.IsTrue(C.Start(1000, Err), Err);
    Assert.IsTrue(RecvText(B, Json, Err), Err);

    Binding.Pid := 4242;
    Binding.StartTime := 777;
    C.Runner.Bind(Binding, 'Notepad');

    Node := Default(TFFAxNode);
    Node.Role := 'button';
    Node.Title := 'Save';
    Node.Enabled := True;
    Node.HasOwner := True;
    Node.Owner := Binding;
    Node.Rect[0] := 100;
    Node.Rect[1] := 50;
    Node.Rect[2] := 60;
    Node.Rect[3] := 20;
    SetLength(Nodes, 1);
    Nodes[0] := Node;
    Fab.Ax.TreeNodes := Nodes;

    Assert.IsTrue(C.CaptureOnce(Err), Err);

    { Drain the capture: binary frame, meta, ax.elements. }
    R := B.Recv(0, Msg, Err);
    Assert.IsTrue((R = rrIncoming) and (Msg.Kind = ikBinary), 'binary frame');
    Assert.IsTrue(RecvText(B, Json, Err), Err);
    Assert.IsTrue(RecvText(B, Json, Err), Err);

    { The tree grows since the capture: a second button appears. }
    SetLength(Nodes, 2);
    Node := Default(TFFAxNode);
    Node.Role := 'button';
    Node.Title := 'Search';
    Node.Enabled := True;
    Node.HasOwner := True;
    Node.Owner := Binding;
    Node.Rect[0] := 100;
    Node.Rect[1] := 90;
    Node.Rect[2] := 60;
    Node.Rect[3] := 20;
    Nodes[1] := Node;
    Fab.Ax.TreeNodes := Nodes;

    Data := TJSONObject.Create;
    FFWriteString(Data, 'query_id', 'q9');
    Assert.IsTrue(B.SendText(BrainFrame('ax.query', Data, 's-42'), Err));
    Err := '';
    Assert.IsTrue(C.Pump(0, EvType, Err), Err);
    Assert.IsTrue(RecvText(B, Json, Err), Err);
    Env := TFFEnvelope.Parse(Json);
    try
      Assert.IsTrue(Env.EventType = 'ax.result', 'ax result event');
      Assert.IsTrue(FFReadString(Env.Data, 'query_id', S) and (S = 'q9'),
        'query id echoed');
      Assert.IsTrue(FFReadString(Env.Data, 'app', S) and (S = 'Notepad'),
        'app name for the private target');
      Assert.IsTrue(FFReadArray(Env.Data, 'elements', Arr), 'elements');
      Assert.IsTrue(Arr.Count = 2, 'both buttons in the fresh table');
      NumSave := 0;
      NumSearch := 0;
      for J := 0 to Arr.Count - 1 do
      begin
        El := Arr.Items[J] as TJSONObject;
        Assert.IsTrue(FFReadString(El, 'title', S), 'title present');
        if S = 'Save' then
          NumSave := NumSave + 1
        else if S = 'Search' then
          NumSearch := NumSearch + 1;
      end;
      Assert.IsTrue(NumSave = 1, 'Save in the answer');
      Assert.IsTrue(NumSearch = 1, 'Search in the answer');
      Assert.IsTrue(FFReadArray(Env.Data, 'frame', FArr), 'frame present');
      Assert.IsTrue(FArr.Items[0].ToJSON = '1280', 'frame width');
      Assert.IsTrue(FArr.Items[1].ToJSON = '800', 'frame height');
    finally
      Env.Free;
    end;

    { Capture read once, the query read again: no cached answer. }
    Assert.IsTrue(Fab.Ax.ReadList.Count = 2, 'two tree reads');
  finally
    C.Free;
  end;
end;

procedure TClientTests.WaitGateHoldsUntilTheClockMoves;
var
  C: TFFClient;
  B: IFFTransport;
  Fab: TFFFakeBackends;
  Data: TJSONObject;
  Cmds: TJSONArray;
  Json, Err, S: string;
  Env: TFFEnvelope;
  RArr: TJSONArray;
  Obs: TJSONObject;
  At: Double;
  EvType: string;
begin
  FNowVal := 0.0;
  FNowAdvances := False;
  MakeClient(C, B, Fab, fmDryRun, cpDeny);
  try
    C.Clock := function(): Double
      begin
        Result := FNowVal;
      end;

    Data := TJSONObject.Create;
    Cmds := TJSONArray.Create;
    FillCmd(Cmds, 'w1', 'wait 5000');
    FillCmd(Cmds, 's1', 'say done');
    FFWriteArray(Data, 'cmds', Cmds);
    Cmds.Free;
    Assert.IsTrue(B.SendText(BrainFrame('computer.commands', Data, 's-42'), Err));

    Err := '';
    Assert.IsTrue(C.Pump(0, EvType, Err), Err);
    Assert.IsTrue(EvType = 'computer.commands');
    Assert.IsTrue(C.QueueCount = 2);
    { The wait is not over: nothing runs, nothing is sent. }
    Assert.IsFalse(RecvText(B, Json, Err));

    FNowVal := 6.0;
    Err := '';
    Assert.IsTrue(C.Pump(0, EvType, Err), Err);
    Assert.IsTrue(C.QueueCount = 0);

    Assert.IsTrue(RecvText(B, Json, Err), Err);
    Env := TFFEnvelope.Parse(Json);
    try
      Assert.IsTrue(Env.EventType = 'computer.command.results');
      Assert.IsTrue(FFReadArray(Env.Data, 'results', RArr));
      Assert.IsTrue(RArr.Count = 2);
      Obs := RArr.Items[0] as TJSONObject;
      Assert.IsTrue(FFReadString(Obs, 'cmd_id', S) and (S = 'w1'));
      Assert.IsTrue(FFReadNumber(Obs, 'at', At) and (At = 6.0));
      Obs := RArr.Items[1] as TJSONObject;
      Assert.IsTrue(FFReadString(Obs, 'cmd_id', S) and (S = 's1'));
    finally
      Env.Free;
    end;
  finally
    C.Free;
  end;
end;

procedure TClientTests.SayAndErrorAreRecorded;
var
  C: TFFClient;
  B: IFFTransport;
  Fab: TFFFakeBackends;
  Data: TJSONObject;
  Err: string;
  EvType: string;
begin
  MakeClient(C, B, Fab, fmDryRun, cpDeny);
  try
    Data := TJSONObject.Create;
    FFWriteString(Data, 'text', 'hello there');
    Assert.IsTrue(B.SendText(BrainFrame('say', Data, 's-42'), Err));
    Err := '';
    Assert.IsTrue(C.Pump(0, EvType, Err), Err);
    Assert.IsTrue(EvType = 'say');

    Data := TJSONObject.Create;
    FFWriteString(Data, 'code', 'stale_target');
    FFWriteString(Data, 'message', 'gone missing');
    Assert.IsTrue(B.SendText(BrainFrame('error', Data, 's-42'), Err));
    Err := '';
    Assert.IsTrue(C.Pump(0, EvType, Err), Err);

    { speech_fallback rides along: the frame must still parse and log }
    Data := TJSONObject.Create;
    FFWriteString(Data, 'code', 'audio');
    FFWriteString(Data, 'message', 'No key for OpenAI speech. See Settings.');
    FFWriteBool(Data, 'speech_fallback', True);
    Assert.IsTrue(B.SendText(BrainFrame('error', Data, 's-42'), Err));
    Err := '';
    Assert.IsTrue(C.Pump(0, EvType, Err), Err);

    Assert.IsTrue(Length(C.Said) = 1);
    Assert.IsTrue(C.Said[0] = 'hello there');
    Assert.IsTrue(Length(C.BrainLog) = 2);
    Assert.IsTrue(C.BrainLog[0] = 'brain error stale_target: gone missing');
    Assert.IsTrue(C.BrainLog[1] = 'brain error audio: No key for OpenAI speech. See Settings.');
  finally
    C.Free;
  end;
end;

{ ------- capture: CaptureOnce (stage 2) ------- }

{ Unbound client: one full-screen capture goes out as a binary screen frame
  plus a media.frame.meta without region or windows. }
procedure TClientTests.CaptureOnceFullScreenSendsBinaryAndMeta;
var
  C: TFFClient;
  B: IFFTransport;
  Fab: TFFFakeBackends;
  Data: TJSONObject;
  Json, Err: string;
  Env: TFFEnvelope;
  Msg: TFFIncoming;
  R: TFFRecvResult;
  Header: TFFMediaHeader;
  Payload: TBytes;
  I: Int64;
  Scale: Double;
  Arr: TJSONArray;
begin
  MakeClient(C, B, Fab, fmDryRun, cpDeny);
  try
    Data := TJSONObject.Create;
    FFWriteString(Data, 'session', 's-42');
    FFWriteString(Data, 'brain', 'test-brain');
    Assert.IsTrue(B.SendText(BrainFrame('session.created', Data, 's-42'), Err));
    Assert.IsTrue(C.Start(1000, Err), Err);
    Assert.IsTrue(RecvText(B, Json, Err), Err);

    Assert.IsTrue(C.CaptureOnce(Err), Err);
    Assert.IsTrue(Err = '');

    { Binary: the screen frame, seq 1, fixture jpeg bytes. }
    R := B.Recv(0, Msg, Err);
    Assert.IsTrue((R = rrIncoming) and (Msg.Kind = ikBinary), 'binary frame');
    Assert.IsTrue(FFSplitFrame(Msg.Bytes, Header, Payload), 'media header');
    Assert.IsTrue(Header.Kind = Byte(mtScreenFrame), 'screen frame kind');
    Assert.IsTrue(Header.Seq = 1, 'seq 1');
    Assert.IsTrue(Length(Payload) = Length(FFFixtureFrameJpeg),
      'payload is the fixture jpeg');

    { Meta: full display size, scale 1, no region, no windows. }
    Assert.IsTrue(RecvText(B, Json, Err), Err);
    Env := TFFEnvelope.Parse(Json);
    try
      Assert.IsTrue(Env.EventType = 'media.frame.meta', 'meta event');
      Assert.IsTrue(FFReadInt(Env.Data, 'seq', I) and (I = 1), 'seq 1');
      Assert.IsTrue(FFReadInt(Env.Data, 'width', I) and (I = 1280), 'width');
      Assert.IsTrue(FFReadInt(Env.Data, 'height', I) and (I = 800), 'height');
      Assert.IsTrue(FFReadInt(Env.Data, 'display', I) and (I = 1), 'display');
      Assert.IsTrue(FFReadNumber(Env.Data, 'scale', Scale) and (Scale = 1.0),
        'scale 1');
      Assert.IsTrue(not FFReadArray(Env.Data, 'region', Arr), 'no region');
      Assert.IsTrue(not FFReadInt(Env.Data, 'windows', I), 'no windows');
    finally
      Env.Free;
    end;
  finally
    C.Free;
  end;
end;

{ Unbound client: a captured full-screen frame is recorded as a mapping, so a
  pointer line resolved against that frame reaches the input backend rather
  than failing with no_frame_mapping. }
procedure TClientTests.CaptureOnceFullScreenRecordsFrameMappingForCommands;
var
  C: TFFClient;
  B: IFFTransport;
  Fab: TFFFakeBackends;
  Data: TJSONObject;
  Cmds: TJSONArray;
  Cmd, Obs, Observed: TJSONObject;
  Json, Err, S, EvType, Via: string;
  Env: TFFEnvelope;
  Msg: TFFIncoming;
  R: TFFRecvResult;
  RArr: TJSONArray;
  Ok: Boolean;
  At: Double;
begin
  MakeClient(C, B, Fab, fmDrive, cpDeny, '', False, 1, True);
  try
    Data := TJSONObject.Create;
    FFWriteString(Data, 'session', 's-42');
    FFWriteString(Data, 'brain', 'test-brain');
    Assert.IsTrue(B.SendText(BrainFrame('session.created', Data, 's-42'), Err));
    Assert.IsTrue(C.Start(1000, Err), Err);
    Assert.IsTrue(RecvText(B, Json, Err), Err);

    Assert.IsTrue(C.CaptureOnce(Err), Err);
    R := B.Recv(0, Msg, Err);
    Assert.IsTrue((R = rrIncoming) and (Msg.Kind = ikBinary), 'binary frame');
    Assert.IsTrue(RecvText(B, Json, Err), Err);

    { A click on the captured frame: full-screen has no element table. }
    Data := TJSONObject.Create;
    Cmds := TJSONArray.Create;
    Cmd := TJSONObject.Create;
    FFWriteString(Cmd, 'cmd_id', 'c1');
    FFWriteString(Cmd, 'line', 'click 100 100 left');
    FFWriteNumber(Cmd, 'seq', 1);
    FFWriteNumber(Cmd, 'frame_seq', 1);
    FFWriteString(Cmd, 'mode', 'drive');
    Cmds.AddElement(Cmd);
    FFWriteArray(Data, 'cmds', Cmds);
    Cmds.Free;
    FFWriteString(Data, 'turn', 't1');
    Assert.IsTrue(B.SendText(BrainFrame('computer.commands', Data, 's-42'), Err));

    Err := '';
    Assert.IsTrue(C.Pump(0, EvType, Err), Err);
    Assert.IsTrue(RecvText(B, Json, Err), Err);
    Env := TFFEnvelope.Parse(Json);
    try
      Assert.IsTrue(Env.EventType = 'computer.command.results', 'results event');
      Assert.IsTrue(FFReadArray(Env.Data, 'results', RArr), 'results array');
      Assert.IsTrue(RArr.Count = 1, 'one result');
      Obs := RArr.Items[0] as TJSONObject;
      Assert.IsTrue(FFReadString(Obs, 'cmd_id', S) and (S = 'c1'), 'cmd id c1');
      Assert.IsTrue(FFReadBool(Obs, 'ok', Ok) and Ok, 'ok is true');
      Assert.IsTrue(FFReadNumber(Obs, 'at', At), 'at present');
      Assert.IsTrue(FFReadObject(Obs, 'observed', Observed), 'observed object');
      Assert.IsTrue(FFReadString(Observed, 'via', Via) and (Via = 'hid-events'),
        'via is hid-events');
    finally
      Env.Free;
    end;
    Assert.IsTrue(Fab.Input.Posted.Count > 0, 'click posted to input');
  finally
    C.Free;
  end;
end;

{ Bound client whose binding owns no window: the private plan refuses and
  says so in BrainLog; nothing is grabbed or sent. }
procedure TClientTests.CaptureOnceRefusesWhenTheTargetWindowIsGone;
var
  C: TFFClient;
  B: IFFTransport;
  Fab: TFFFakeBackends;
  Data: TJSONObject;
  Json, Err: string;
  Msg: TFFIncoming;
  R: TFFRecvResult;
  Binding: TFFTargetBinding;
begin
  MakeClient(C, B, Fab, fmDryRun, cpDeny, '', True);
  try
    Data := TJSONObject.Create;
    FFWriteString(Data, 'session', 's-42');
    FFWriteString(Data, 'brain', 'test-brain');
    Assert.IsTrue(B.SendText(BrainFrame('session.created', Data, 's-42'), Err));
    Assert.IsTrue(C.Start(1000, Err), Err);
    Assert.IsTrue(RecvText(B, Json, Err), Err);

    { The fake shows a window of pid 4242; this binding owns none. }
    Binding.Pid := 9999;
    Binding.StartTime := 1;
    C.Runner.Bind(Binding, 'ghost');

    Assert.IsFalse(C.CaptureOnce(Err));
    Assert.IsTrue(Err = '', 'a refusal is not a transport error');
    Assert.IsTrue(Length(C.BrainLog) = 1, 'one refusal logged');
    Assert.IsTrue(C.BrainLog[0] = 'no frame: NoTargetWindow', 'refusal text');
    Assert.IsTrue(Fab.Capture.Grabs = 0, 'nothing was grabbed');
    R := B.Recv(0, Msg, Err);
    Assert.IsTrue(R = rrTimeout, 'nothing reached the brain');
  finally
    C.Free;
  end;
end;

{ Bound client, frame from the right pid but a reused start time: the guard
  latches, capture stops, and the latch never releases. }
procedure TClientTests.CaptureOnceGuardStopsOnAForeignFrame;
var
  C: TFFClient;
  B: IFFTransport;
  Fab: TFFFakeBackends;
  Data: TJSONObject;
  Json, Err: string;
  Msg: TFFIncoming;
  R: TFFRecvResult;
  Binding: TFFTargetBinding;
begin
  MakeClient(C, B, Fab, fmDryRun, cpDeny, '', True);
  try
    Data := TJSONObject.Create;
    FFWriteString(Data, 'session', 's-42');
    FFWriteString(Data, 'brain', 'test-brain');
    Assert.IsTrue(B.SendText(BrainFrame('session.created', Data, 's-42'), Err));
    Assert.IsTrue(C.Start(1000, Err), Err);
    Assert.IsTrue(RecvText(B, Json, Err), Err);

    Binding.Pid := 4242;
    Binding.StartTime := 777;
    C.Runner.Bind(Binding, 'demo app');
    { The pid is alive but under a new start time: pid reuse. }
    Fab.Probe.AddAlive(4242, 888);

    Assert.IsFalse(C.CaptureOnce(Err));
    Assert.IsTrue(Err = '');
    Assert.IsTrue(Fab.Capture.Grabs = 1, 'the grab happened first');
    Assert.IsTrue(Length(C.BrainLog) = 1, 'one stop logged');
    Assert.IsTrue(C.BrainLog[0] =
      'capture stopped: target exited or its pid was reused', 'stop text');
    Assert.IsTrue(C.Guard <> nil);
    Assert.IsTrue(C.Guard.Tripped, 'guard latched');
    R := B.Recv(0, Msg, Err);
    Assert.IsTrue(R = rrTimeout, 'nothing reached the brain');

    { The latch is permanent: no second attempt, no second log line. }
    Assert.IsFalse(C.CaptureOnce(Err));
    Assert.IsTrue(Length(C.BrainLog) = 1, 'still one stop logged');
  finally
    C.Free;
  end;
end;

{ Bound client with a scripted tree: binary + meta (private crop) + the
  numbered ax.elements table, then an unchanged re-send under t1. }
procedure TClientTests.CaptureOnceBoundPublishesTheElementTable;
var
  C: TFFClient;
  B: IFFTransport;
  Fab: TFFFakeBackends;
  Data: TJSONObject;
  Json, Err, S, Tbl: string;
  Env: TFFEnvelope;
  Msg: TFFIncoming;
  R: TFFRecvResult;
  Header: TFFMediaHeader;
  Payload: TBytes;
  Arr, EArr: TJSONArray;
  El: TJSONObject;
  Node: TFFAxNode;
  Nodes: TArray<TFFAxNode>;
  Binding: TFFTargetBinding;
  I: Int64;
  Present: Boolean;
begin
  MakeClient(C, B, Fab, fmDryRun, cpDeny, '', True);
  try
    Data := TJSONObject.Create;
    FFWriteString(Data, 'session', 's-42');
    FFWriteString(Data, 'brain', 'test-brain');
    Assert.IsTrue(B.SendText(BrainFrame('session.created', Data, 's-42'), Err));
    Assert.IsTrue(C.Start(1000, Err), Err);
    Assert.IsTrue(RecvText(B, Json, Err), Err);

    Binding.Pid := 4242;
    Binding.StartTime := 777;
    C.Runner.Bind(Binding, 'demo app');

    Node := Default(TFFAxNode);
    Node.Role := 'button';
    Node.Title := 'Save';
    Node.Enabled := True;
    Node.HasOwner := True;
    Node.Owner := Binding;
    Node.Rect[0] := 100;
    Node.Rect[1] := 50;
    Node.Rect[2] := 60;
    Node.Rect[3] := 20;
    SetLength(Nodes, 1);
    Nodes[0] := Node;
    Fab.Ax.TreeNodes := Nodes;

    Assert.IsTrue(C.CaptureOnce(Err), Err);
    Assert.IsTrue(Fab.Capture.Grabs = 1, 'one grab');

    { Binary screen frame, seq 1. }
    R := B.Recv(0, Msg, Err);
    Assert.IsTrue((R = rrIncoming) and (Msg.Kind = ikBinary), 'binary frame');
    Assert.IsTrue(FFSplitFrame(Msg.Bytes, Header, Payload), 'media header');
    Assert.IsTrue(Header.Seq = 1, 'seq 1');
    Assert.IsTrue(Length(Payload) = Length(FFFixtureFrameJpeg), 'jpeg payload');

    { Meta: private crop of window (100,100,800,500) plus the 8pt padding,
      one window counted. }
    Assert.IsTrue(RecvText(B, Json, Err), Err);
    Env := TFFEnvelope.Parse(Json);
    try
      Assert.IsTrue(Env.EventType = 'media.frame.meta', 'meta event');
      Assert.IsTrue(FFReadInt(Env.Data, 'seq', I) and (I = 1), 'seq 1');
      Assert.IsTrue(FFReadArray(Env.Data, 'region', Arr), 'region present');
      Assert.IsTrue(Arr.Count = 4, 'region has four numbers');
      Assert.IsTrue(Arr.Items[0].ToJSON = '92', 'region x');
      Assert.IsTrue(Arr.Items[1].ToJSON = '92', 'region y');
      Assert.IsTrue(Arr.Items[2].ToJSON = '816', 'region w');
      Assert.IsTrue(Arr.Items[3].ToJSON = '516', 'region h');
      Assert.IsTrue(FFReadInt(Env.Data, 'windows', I) and (I = 1),
        'one window counted');
    finally
      Env.Free;
    end;

    { ax.elements: table t1 with the single enabled button. }
    Assert.IsTrue(RecvText(B, Json, Err), Err);
    Env := TFFEnvelope.Parse(Json);
    try
      Assert.IsTrue(Env.EventType = 'ax.elements', 'ax elements event');
      Assert.IsTrue(FFReadString(Env.Data, 'table', Tbl) and (Tbl = 't1'),
        'table t1');
      Assert.IsTrue(FFReadInt(Env.Data, 'frame_seq', I) and (I = 1),
        'frame_seq 1');
      Assert.IsTrue(FFReadArray(Env.Data, 'frame', Arr), 'frame present');
      Assert.IsTrue(Arr.Items[0].ToJSON = '1280', 'frame width');
      Assert.IsTrue(Arr.Items[1].ToJSON = '800', 'frame height');
      Assert.IsTrue(FFReadArray(Env.Data, 'elements', EArr), 'elements');
      Assert.IsTrue(EArr.Count = 1, 'one element');
      El := EArr.Items[0] as TJSONObject;
      Assert.IsTrue(FFReadInt(El, 'n', I) and (I = 1), 'n 1');
      Assert.IsTrue(FFReadString(El, 'role', S) and (S = 'button'), 'role');
      Assert.IsTrue(FFReadString(El, 'title', S) and (S = 'Save'), 'title');
      Assert.IsTrue(FFReadInt(El, 'x', I) and (I = 100), 'x');
      Assert.IsTrue(FFReadInt(El, 'y', I) and (I = 50), 'y');
      Assert.IsTrue(FFReadInt(El, 'w', I) and (I = 60), 'w');
      Assert.IsTrue(FFReadInt(El, 'h', I) and (I = 20), 'h');
      Assert.IsFalse(FFReadBool(El, 'enabled', Present),
        'enabled field absent when enabled');
      Assert.IsFalse(FFReadBool(Env.Data, 'truncated', Present),
        'no truncation flag');
    finally
      Env.Free;
    end;

    { Second identical capture: same tree, same frame -> unchanged under t1. }
    Assert.IsTrue(C.CaptureOnce(Err), Err);
    R := B.Recv(0, Msg, Err);
    Assert.IsTrue((R = rrIncoming) and (Msg.Kind = ikBinary), 'binary again');
    Assert.IsTrue(FFSplitFrame(Msg.Bytes, Header, Payload), 'header again');
    Assert.IsTrue(Header.Seq = 2, 'seq 2');

    Assert.IsTrue(RecvText(B, Json, Err), Err);
    Env := TFFEnvelope.Parse(Json);
    try
      Assert.IsTrue(Env.EventType = 'media.frame.meta', 'meta again');
    finally
      Env.Free;
    end;

    Assert.IsTrue(RecvText(B, Json, Err), Err);
    Env := TFFEnvelope.Parse(Json);
    try
      Assert.IsTrue(Env.EventType = 'ax.elements', 'ax elements again');
      Assert.IsTrue(FFReadString(Env.Data, 'table', Tbl) and (Tbl = 't1'),
        'same table name');
      Assert.IsTrue(FFReadInt(Env.Data, 'frame_seq', I) and (I = 2),
        'frame_seq 2');
      Assert.IsTrue(FFReadBool(Env.Data, 'unchanged', Present) and Present,
        'unchanged flag');
      Assert.IsFalse(FFReadArray(Env.Data, 'elements', EArr),
        'no element payload on the unchanged resend');
      Assert.IsFalse(FFReadBool(Env.Data, 'truncated', Present),
        'no truncation flag');
    finally
      Env.Free;
    end;
  finally
    C.Free;
  end;
end;

{ ------- capture: CaptureTick (the GUI frame pump) ------- }

{ The pump matches the reference rhythm: one frame per second of the client
  clock. The first tick is due at once, an early retry sits out, and once a
  second passes the next tick goes with the following seq. }
procedure TClientTests.CaptureTickSendsOneFramePerSecond;
var
  C: TFFClient;
  B: IFFTransport;
  Fab: TFFFakeBackends;
  Data: TJSONObject;
  Json, Err: string;
  Env: TFFEnvelope;
  Msg: TFFIncoming;
  R: TFFRecvResult;
  Header: TFFMediaHeader;
  Payload: TBytes;
  I: Int64;
begin
  MakeClient(C, B, Fab, fmDryRun, cpDeny);
  try
    Data := TJSONObject.Create;
    FFWriteString(Data, 'session', 's-42');
    FFWriteString(Data, 'brain', 'test-brain');
    Assert.IsTrue(B.SendText(BrainFrame('session.created', Data, 's-42'), Err));
    Assert.IsTrue(C.Start(1000, Err), Err);
    Assert.IsTrue(RecvText(B, Json, Err), Err);

    GNow := 0.0;
    C.Clock := function(): Double
      begin
        Result := GNow;
      end;

    { First tick: binary frame + meta, seq 1. }
    Assert.IsTrue(C.CaptureTick(Err), Err);
    R := B.Recv(0, Msg, Err);
    Assert.IsTrue((R = rrIncoming) and (Msg.Kind = ikBinary), 'binary frame');
    Assert.IsTrue(FFSplitFrame(Msg.Bytes, Header, Payload), 'media header');
    Assert.IsTrue(Header.Kind = Byte(mtScreenFrame), 'screen frame kind');
    Assert.IsTrue(Header.Seq = 1, 'seq 1');

    Assert.IsTrue(RecvText(B, Json, Err), Err);
    Env := TFFEnvelope.Parse(Json);
    try
      Assert.IsTrue(Env.EventType = 'media.frame.meta', 'meta event');
      Assert.IsTrue(FFReadInt(Env.Data, 'seq', I) and (I = 1), 'meta seq 1');
    finally
      Env.Free;
    end;

    { Half an interval later: not due yet, the wire stays quiet. }
    GNow := 0.5;
    Assert.IsFalse(C.CaptureTick(Err));
    Assert.IsTrue(Err = '', 'not due is silent');
    R := B.Recv(0, Msg, Err);
    Assert.IsTrue(R = rrTimeout, 'nothing sent early');

    { A full interval after the last frame: due again, seq 2. }
    GNow := 1.0;
    Assert.IsTrue(C.CaptureTick(Err), Err);
    R := B.Recv(0, Msg, Err);
    Assert.IsTrue((R = rrIncoming) and (Msg.Kind = ikBinary), 'binary again');
    Assert.IsTrue(FFSplitFrame(Msg.Bytes, Header, Payload), 'media header');
    Assert.IsTrue(Header.Seq = 2, 'seq 2');
  finally
    C.Free;
  end;
end;

{ A client without a session stays off the wire: the pump does nothing
  before session.created has been answered. }
procedure TClientTests.CaptureTickSkipsWhenNoSession;
var
  C: TFFClient;
  B: IFFTransport;
  Fab: TFFFakeBackends;
  Err: string;
  Msg: TFFIncoming;
  R: TFFRecvResult;
begin
  MakeClient(C, B, Fab, fmDryRun, cpDeny);
  try
    GNow := 5.0;
    C.Clock := function(): Double
      begin
        Result := GNow;
      end;
    Assert.IsFalse(C.CaptureTick(Err), 'no session, no frame');
    Assert.IsTrue(Err = '', 'silently skipped');
    R := B.Recv(0, Msg, Err);
    Assert.IsTrue(R = rrTimeout, 'nothing on the wire');
  finally
    C.Free;
  end;
end;

procedure TClientTests.SendStateCarriesHeldPointerAndFrontmostForTheBoundTarget;
var
  C: TFFClient;
  B: IFFTransport;
  Fab: TFFFakeBackends;
  Json, Err: string;
  Env: TFFEnvelope;
  State: TFFClientState;
  Binding: TFFTargetBinding;
  Held: TFFStringArray;
begin
  MakeClient(C, B, Fab, fmDrive, cpDeny, 'demo app', True, 1, True);
  try
    Binding.Pid := 4242;
    Binding.StartTime := 777;
    C.Runner.Bind(Binding, 'demo app');

    SetLength(Held, 2);
    Held[0] := 'Shift';
    Held[1] := 'Control';
    Assert.IsTrue(C.SendState(Held, 600, 400, True, Binding, Err), Err);
    Assert.IsTrue(Err = '');

    Assert.IsTrue(RecvText(B, Json, Err), Err);
    Env := TFFEnvelope.Parse(Json);
    try
      Assert.IsTrue(Env.EventType = 'client.state', 'event name');
      Assert.IsTrue(FFReadClientState(Env.Data, State), 'payload parses');
      Assert.IsTrue(Length(State.Held) = 2, 'two held keys');
      Assert.IsTrue(State.Held[0] = 'Shift', 'held 0');
      Assert.IsTrue(State.Held[1] = 'Control', 'held 1');
      Assert.IsTrue(State.HasPointer, 'pointer present');
      Assert.IsTrue(State.PointerX = 600, 'pointer x');
      Assert.IsTrue(State.PointerY = 400, 'pointer y');
      Assert.IsTrue(State.HasFrontmostApp and (State.FrontmostApp = 'demo app'),
        'the bound target, when frontmost, names itself');
      Assert.IsTrue(State.HasDriveConsent and State.DriveConsent,
        'drive consent rides in Drive mode');
    finally
      Env.Free;
    end;
  finally
    C.Free;
  end;
end;

procedure TClientTests.SendStateSilencesFrontmostWhenTargetIsNotFrontmost;
var
  C: TFFClient;
  B: IFFTransport;
  Fab: TFFFakeBackends;
  Json, Err: string;
  Env: TFFEnvelope;
  State: TFFClientState;
  Binding: TFFTargetBinding;
  Other: TFFTargetBinding;
  Held: TFFStringArray;
begin
  MakeClient(C, B, Fab, fmDrive, cpDeny, 'demo app', True, 1, True);
  try
    Binding.Pid := 4242;
    Binding.StartTime := 777;
    C.Runner.Bind(Binding, 'demo app');

    { A different instance is frontmost: its name never leaves the client. }
    Other.Pid := 9999;
    Other.StartTime := 1;
    Assert.IsTrue(C.SendState(Held, 600, 400, True, Other, Err), Err);
    Assert.IsTrue(Err = '');

    Assert.IsTrue(RecvText(B, Json, Err), Err);
    Env := TFFEnvelope.Parse(Json);
    try
      Assert.IsTrue(FFReadClientState(Env.Data, State), 'payload parses');
      Assert.IsFalse(State.HasFrontmostApp, 'no frontmost name for another app');
      Assert.IsTrue(State.HasPointer, 'pointer still present');
      Assert.IsTrue(Length(State.Held) = 0, 'no held keys');
      Assert.IsTrue(State.HasDriveConsent, 'drive consent rides in Drive mode');
    finally
      Env.Free;
    end;
  finally
    C.Free;
  end;
end;

procedure TClientTests.SendStateOmitsDriveConsentOutsideDriveMode;
var
  C: TFFClient;
  B: IFFTransport;
  Fab: TFFFakeBackends;
  Json, Err: string;
  Env: TFFEnvelope;
  State: TFFClientState;
  Binding: TFFTargetBinding;
  Held: TFFStringArray;
begin
  MakeClient(C, B, Fab, fmDryRun, cpDeny, 'demo app', True, 1, True);
  try
    Binding.Pid := 4242;
    Binding.StartTime := 777;
    C.Runner.Bind(Binding, 'demo app');

    Assert.IsTrue(C.SendState(Held, 10, 20, False, Default(TFFTargetBinding),
      Err), Err);
    Assert.IsTrue(Err = '');

    Assert.IsTrue(RecvText(B, Json, Err), Err);
    Env := TFFEnvelope.Parse(Json);
    try
      Assert.IsTrue(FFReadClientState(Env.Data, State), 'payload parses');
      Assert.IsFalse(State.HasDriveConsent, 'no drive consent outside Drive mode');
      Assert.IsFalse(State.HasFrontmostApp, 'no frontmost named');
      Assert.IsTrue(State.HasPointer, 'pointer present');
    finally
      Env.Free;
    end;
  finally
    C.Free;
  end;
end;

procedure TClientTests.SinkSeesParsedBrainFrames;
var
  C: TFFClient;
  B: IFFTransport;
  Fab: TFFFakeBackends;
  Data: TJSONObject;
  Err, EvType: string;
begin
  MakeClient(C, B, Fab, fmDryRun, cpDeny);
  try
    Data := TJSONObject.Create;
    FFWriteString(Data, 'session', 's-sink');
    FFWriteString(Data, 'brain', 'test-brain');
    Assert.IsTrue(B.SendText(BrainFrame('session.created', Data, 's-sink'), Err),
      Err);

    Assert.IsTrue(C.Start(1000, Err), Err);

    GSinkSeen := '';
    C.FrameSink := procedure(const AEnv: TFFEnvelope)
      begin
        if GSinkSeen <> '' then
          GSinkSeen := GSinkSeen + ',';
        GSinkSeen := GSinkSeen + AEnv.EventType;
      end;

    { An accepted frame: the sink sees the parsed envelope, then the pump
      still handles the frame itself. }
    Data := TJSONObject.Create;
    FFWriteString(Data, 'text', 'hello');
    Assert.IsTrue(B.SendText(BrainFrame('say', Data, 's-sink'), Err), Err);
    Assert.IsTrue(C.Pump(1000, EvType, Err), Err);
    Assert.IsTrue(EvType = 'say', 'the frame was handled');
    Assert.IsTrue(GSinkSeen = 'say', 'the sink saw the parsed frame');

    { A label frame travels the same way. }
    Data := TJSONObject.Create;
    FFWriteString(Data, 'label', 'Thinking');
    Assert.IsTrue(B.SendText(
      BrainFrame('computer.label.updated', Data, 's-sink'), Err), Err);
    Assert.IsTrue(C.Pump(1000, EvType, Err), Err);
    Assert.IsTrue(GSinkSeen = 'say,computer.label.updated', 'label frame seen');

    { An idle pump takes nothing into the sink. }
    Assert.IsTrue(C.Pump(1000, EvType, Err), Err);
    Assert.IsTrue(GSinkSeen = 'say,computer.label.updated',
      'an idle pump does not touch the sink');
  finally
    C.Free;
  end;
end;

procedure TClientTests.SinkDoesNotSeeSkippedOrBrokenFrames;
var
  C: TFFClient;
  B: IFFTransport;
  Fab: TFFFakeBackends;
  Data: TJSONObject;
  Err, EvType: string;
begin
  MakeClient(C, B, Fab, fmDryRun, cpDeny);
  try
    Data := TJSONObject.Create;
    FFWriteString(Data, 'session', 's-sink2');
    FFWriteString(Data, 'brain', 'test-brain');
    Assert.IsTrue(B.SendText(BrainFrame('session.created', Data, 's-sink2'),
      Err), Err);

    Assert.IsTrue(C.Start(1000, Err), Err);

    GSinkSeen := '';
    C.FrameSink := procedure(const AEnv: TFFEnvelope)
      begin
        GSinkSeen := AEnv.EventType;
      end;

    { A frame that is not even JSON never reaches the sink: parsing fails
      first, and the pump reports the error. }
    Assert.IsTrue(B.SendText('this is not json', Err));
    Assert.IsFalse(C.Pump(1000, EvType, Err));
    Assert.IsTrue(Err <> '', 'the parse error is reported');
    Assert.IsTrue(GSinkSeen = '', 'the broken frame skipped the sink');
  finally
    C.Free;
  end;
end;

{ Stage 8 audio plumbing (headless): audio_in uplink, input.audio.end, and the
  voice_out receive sink. The Rust reference leaves all three as no-ops, so this
  is Delphi-original wiring tested purely over the mem pair. }
procedure TClientTests.AudioInGoesOutAsBinaryFrame;
var
  C: TFFClient;
  B: IFFTransport;
  Fab: TFFFakeBackends;
  Data: TJSONObject;
  Json, Err: string;
  Msg: TFFIncoming;
  R: TFFRecvResult;
  Header: TFFMediaHeader;
  Payload, Pcm: TBytes;
  I: Integer;
begin
  MakeClient(C, B, Fab, fmDryRun, cpDeny);
  try
    Data := TJSONObject.Create;
    FFWriteString(Data, 'session', 's-aud');
    FFWriteString(Data, 'brain', 'test-brain');
    Assert.IsTrue(B.SendText(BrainFrame('session.created', Data, 's-aud'), Err),
      Err);
    Assert.IsTrue(C.Start(1000, Err), Err);
    Assert.IsTrue(RecvText(B, Json, Err), Err);  { drain session.create }

    Pcm := FFEncodePcm16([0, 1000, -1000, 32767]);
    Assert.IsTrue(C.SendAudio(Pcm, Err), Err);
    Assert.IsTrue(Err = '');

    R := B.Recv(0, Msg, Err);
    Assert.IsTrue((R = rrIncoming) and (Msg.Kind = ikBinary), 'binary frame');
    Assert.IsTrue(FFSplitFrame(Msg.Bytes, Header, Payload), 'media header');
    Assert.IsTrue(Header.Kind = 2, 'audio_in kind');
    Assert.IsTrue(Header.Seq = 1, 'first binary bumps seq to 1');
    Assert.IsTrue(Header.Ts > 0, 'timestamp set');
    Assert.IsTrue(Length(Payload) = Length(Pcm), 'payload length matches');
    for I := 0 to High(Pcm) do
      Assert.IsTrue(Payload[I] = Pcm[I], 'payload byte ' + IntToStr(I));
  finally
    C.Free;
  end;
end;

procedure TClientTests.AudioEndSendsEmptyInputAudioEnd;
var
  C: TFFClient;
  B: IFFTransport;
  Fab: TFFFakeBackends;
  Data: TJSONObject;
  Json, Err: string;
  Env: TFFEnvelope;
begin
  MakeClient(C, B, Fab, fmDryRun, cpDeny);
  try
    Data := TJSONObject.Create;
    FFWriteString(Data, 'session', 's-aud2');
    FFWriteString(Data, 'brain', 'test-brain');
    Assert.IsTrue(B.SendText(BrainFrame('session.created', Data, 's-aud2'), Err),
      Err);
    Assert.IsTrue(C.Start(1000, Err), Err);
    Assert.IsTrue(RecvText(B, Json, Err), Err);  { drain session.create }

    Assert.IsTrue(C.SendAudioEnd(Err), Err);
    Assert.IsTrue(RecvText(B, Json, Err), Err);
    Env := TFFEnvelope.Parse(Json);
    try
      Assert.IsTrue(Env.EventType = 'input.audio.end', 'event name');
      Assert.IsTrue(Env.Data <> nil, 'data field present');
      Assert.IsTrue(Env.Data.Count = 0, 'data is the empty object');
    finally
      Env.Free;
    end;
  finally
    C.Free;
  end;
end;

procedure TClientTests.VoiceOutFrameFeedsTheSink;
var
  C: TFFClient;
  B: IFFTransport;
  Fab: TFFFakeBackends;
  Data: TJSONObject;
  Json, Err, EvType: string;
  Header: TFFMediaHeader;
  Frame, Pcm: TBytes;
  I: Integer;
begin
  MakeClient(C, B, Fab, fmDryRun, cpDeny);
  try
    Data := TJSONObject.Create;
    FFWriteString(Data, 'session', 's-voz');
    FFWriteString(Data, 'brain', 'test-brain');
    Assert.IsTrue(B.SendText(BrainFrame('session.created', Data, 's-voz'), Err),
      Err);
    Assert.IsTrue(C.Start(1000, Err), Err);
    Assert.IsTrue(RecvText(B, Json, Err), Err);  { drain session.create }

    GVoiceCalls := 0;
    SetLength(GVoicePcm, 0);
    C.VoiceSink := procedure(const APcm: TBytes)
      begin
        Inc(GVoiceCalls);
        GVoicePcm := APcm;
      end;

    Pcm := FFEncodePcm16([7, -7, 32767]);
    Header.Kind := 3;   { voice_out }
    Header.Ts := 123;
    Header.Seq := 9;
    Frame := FFFrame(Header.Kind, Header, Pcm);
    Assert.IsTrue(B.SendBinary(Frame, Err), Err);

    Assert.IsTrue(C.Pump(1000, EvType, Err), Err);
    Assert.IsTrue(GVoiceCalls = 1, 'the sink fired once');
    Assert.IsTrue(Length(GVoicePcm) = Length(Pcm), 'payload size round-trips');
    for I := 0 to High(Pcm) do
      Assert.IsTrue(GVoicePcm[I] = Pcm[I], 'payload byte ' + IntToStr(I));
  finally
    C.Free;
  end;
end;

procedure TClientTests.OtherBinaryFramesAreIgnored;
var
  C: TFFClient;
  B: IFFTransport;
  Fab: TFFFakeBackends;
  Data: TJSONObject;
  Json, Err, EvType: string;
  Header: TFFMediaHeader;
  Frame, Pay, Malformed: TBytes;
begin
  MakeClient(C, B, Fab, fmDryRun, cpDeny);
  try
    Data := TJSONObject.Create;
    FFWriteString(Data, 'session', 's-ign');
    FFWriteString(Data, 'brain', 'test-brain');
    Assert.IsTrue(B.SendText(BrainFrame('session.created', Data, 's-ign'), Err),
      Err);
    Assert.IsTrue(C.Start(1000, Err), Err);
    Assert.IsTrue(RecvText(B, Json, Err), Err);  { drain session.create }

    GVoiceCalls := 0;
    C.VoiceSink := procedure(const APcm: TBytes)
      begin
        Inc(GVoiceCalls);
      end;

    { A screen-frame binary (kind 1) is not voice: dropped, sink untouched. }
    SetLength(Pay, 2);
    Pay[0] := $FF;
    Pay[1] := $FE;
    Header.Kind := 1;
    Header.Ts := 5;
    Header.Seq := 2;
    Frame := FFFrame(Header.Kind, Header, Pay);
    Assert.IsTrue(B.SendBinary(Frame, Err), Err);
    Assert.IsTrue(C.Pump(1000, EvType, Err), Err);
    Assert.IsTrue(GVoiceCalls = 0, 'screen frame did not reach the voice sink');

    { A truncated frame is silently dropped; the pump survives it. }
    SetLength(Malformed, 1);
    Malformed[0] := 0;
    Assert.IsTrue(B.SendBinary(Malformed, Err), Err);
    Assert.IsTrue(C.Pump(1000, EvType, Err), Err);
    Assert.IsTrue(GVoiceCalls = 0, 'malformed frame did not reach the sink');
  finally
    C.Free;
  end;
end;

procedure TClientTests.VoiceOutCapabilityJoinsTheList;
var
  C: TFFClient;
  B: IFFTransport;
  Fab: TFFFakeBackends;
  Data: TJSONObject;
  Json, Err: string;
  Env: TFFEnvelope;
  Caps: TJSONArray;
  Found: Boolean;
  I: Integer;
begin
  MakeClient(C, B, Fab, fmDryRun, cpDeny, '', False, 1, False, False, True);
  try
    Data := TJSONObject.Create;
    FFWriteString(Data, 'session', 's-vozcap');
    FFWriteString(Data, 'brain', 'test-brain');
    Assert.IsTrue(B.SendText(BrainFrame('session.created', Data, 's-vozcap'),
      Err), Err);
    Assert.IsTrue(C.Start(1000, Err), Err);
    Assert.IsTrue(RecvText(B, Json, Err), Err);

    Env := TFFEnvelope.Parse(Json);
    try
      Assert.IsTrue(Env.EventType = 'session.create', 'event name');
      Assert.IsTrue(FFReadArray(Env.Data, 'capabilities', Caps),
        'capabilities array');
      Assert.IsTrue(Caps.Count = 2, 'ax.query + voice.out');
      Found := False;
      for I := 0 to Caps.Count - 1 do
        if (Caps.Items[I] as TJSONString).Value = 'voice.out' then
          Found := True;
      Assert.IsTrue(Found, 'voice.out is advertised');
    finally
      Env.Free;
    end;
  finally
    C.Free;
  end;
end;

{ Stage 8 end to end: a fake mic feeds TFFVoiceCapture, which resamples and
  pushes through the real client onto the wire. Assert the audio_in binary
  frame and the input.audio.end close both land on the brain side. This ties
  the 8a plumbing and the 8b capture seam together over the mem pair. }
procedure TClientTests.VoiceUplinkFlowsThroughTheCapture;
var
  C: TFFClient;
  B: IFFTransport;
  Fab: TFFFakeBackends;
  Mic: TFakeAudioIn;
  Cap: TFFVoiceCapture;
  Data: TJSONObject;
  Json, Err: string;
  Msg: TFFIncoming;
  R: TFFRecvResult;
  Header: TFFMediaHeader;
  Payload: TBytes;
  Dec: TArray<Integer>;
  Env: TFFEnvelope;
begin
  MakeClient(C, B, Fab, fmDryRun, cpDeny);
  Mic := TFakeAudioIn.Create;
  Cap := TFFVoiceCapture.Create(Mic,
    procedure(const APcm: TBytes; out AErr: string)
    begin
      C.SendAudio(APcm, AErr);
    end,
    procedure(out AErr: string)
    begin
      C.SendAudioEnd(AErr);
    end);
  try
    Data := TJSONObject.Create;
    FFWriteString(Data, 'session', 's-vup');
    FFWriteString(Data, 'brain', 'test-brain');
    Assert.IsTrue(B.SendText(BrainFrame('session.created', Data, 's-vup'),
      Err), Err);
    Assert.IsTrue(C.Start(1000, Err), Err);
    Assert.IsTrue(RecvText(B, Json, Err), Err);  { drain session.create }

    Assert.IsTrue(Cap.Start(Err), Err);
    { 48k chunk -> resampled to 24k: [0,1000,2000,3000] -> [0,2000]. }
    Mic.Push(FFEncodePcm16([0, 1000, 2000, 3000]), 48000);

    R := B.Recv(0, Msg, Err);
    Assert.IsTrue((R = rrIncoming) and (Msg.Kind = ikBinary), 'binary frame');
    Assert.IsTrue(FFSplitFrame(Msg.Bytes, Header, Payload), 'media header');
    Assert.IsTrue(Header.Kind = 2, 'audio_in kind');
    Assert.IsTrue(Header.Seq = 1, 'first binary bumps seq to 1');
    FFDecodePcm16(Payload, 0, Dec);
    Assert.IsTrue(Length(Dec) = 2, 'resampled to two samples');
    Assert.IsTrue((Dec[0] = 0) and (Dec[1] = 2000), 'resampled values');

    Cap.Stop(Err);
    Assert.IsTrue(RecvText(B, Json, Err), Err);
    Env := TFFEnvelope.Parse(Json);
    try
      Assert.IsTrue(Env.EventType = 'input.audio.end', 'event name');
      Assert.IsTrue(Env.Data <> nil, 'data field present');
      Assert.IsTrue(Env.Data.Count = 0, 'data is the empty object');
    finally
      Env.Free;
    end;
  finally
    Cap.Free;
    C.Free;
  end;
end;

procedure TClientTests.VoiceOutFlowsThroughThePlayback;
var
  C: TFFClient;
  B: IFFTransport;
  Fab: TFFFakeBackends;
  Speaker: TFakeAudioOut;
  Playback: TFFVoicePlayback;
  Data: TJSONObject;
  Json, Err, EvType: string;
  Header: TFFMediaHeader;
  Frame, Pcm: TBytes;
  Dec: TArray<Integer>;
begin
  MakeClient(C, B, Fab, fmDryRun, cpDeny, '', False, 1, False, False, True);
  try
    Data := TJSONObject.Create;
    FFWriteString(Data, 'session', 's-vozplay');
    FFWriteString(Data, 'brain', 'test-brain');
    Assert.IsTrue(B.SendText(BrainFrame('session.created', Data, 's-vozplay'), Err),
      Err);
    Speaker := TFakeAudioOut.Create;
    Playback := TFFVoicePlayback.Create(Speaker, 48000);
    Assert.IsTrue(Playback.Start(Err), Err);
    C.VoiceSink := procedure(const APcm: TBytes)
      begin
        Playback.Write(APcm);
      end;

    Assert.IsTrue(C.Start(1000, Err), Err);
    Assert.IsTrue(RecvText(B, Json, Err), Err);  { drain session.create }

    Pcm := FFEncodePcm16([1000, 2000]);   { wire at 24 kHz }
    Header.Kind := 3;   { voice_out }
    Header.Ts := 123;
    Header.Seq := 9;
    Frame := FFFrame(Header.Kind, Header, Pcm);
    Assert.IsTrue(B.SendBinary(Frame, Err), Err);

    Assert.IsTrue(C.Pump(1000, EvType, Err), Err);

    Assert.IsTrue(Speaker.WriteCount = 1, 'the speaker played it once');
    FFDecodePcm16(Speaker.Written[0], 0, Dec);
    Assert.IsTrue(Length(Dec) = 4, '24 kHz wire resampled to the 48 kHz device');
    Assert.IsTrue((Dec[0] = 1000) and (Dec[1] = 1500) and (Dec[2] = 2000)
      and (Dec[3] = 2000), 'resampled values');
  finally
    Playback.Free;   { releases the interface, and the speaker with it }
    C.Free;
  end;
end;

procedure TClientTests.InkDrawFoldsOntoTheBoard;
var
  C: TFFClient;
  B: IFFTransport;
  Fab: TFFFakeBackends;
  Data, Params: TJSONObject;
  Json, Err, EvType: string;
begin
  MakeClient(C, B, Fab, fmDryRun, cpDeny);
  try
    Data := TJSONObject.Create;
    FFWriteString(Data, 'shape', 'rect');
    Params := TJSONObject.Create;
    FFWriteNumber(Params, 'x', 10);
    FFWriteNumber(Params, 'y', 20);
    FFWriteNumber(Params, 'w', 100);
    FFWriteNumber(Params, 'h', 50);
    FFWriteObject(Data, 'params', Params);
    Params.Free;
    FFWriteNumber(Data, 'ttl_ms', 1500);

    Json := BrainFrame('ink.draw', Data, 's-ink');
    Assert.IsTrue(B.SendText(Json, Err), Err);  { BrainFrame took Data }
    Err := '';
    Assert.IsTrue(C.Pump(0, EvType, Err), Err);
    Assert.IsTrue(EvType = 'ink.draw');
    Assert.IsTrue(C.InkBoard.Count = 1, 'the mark landed on the board');
  finally
    C.Free;
  end;
end;

procedure TClientTests.DrawClearedSendsTheEvent;
var
  C: TFFClient;
  B: IFFTransport;
  Fab: TFFFakeBackends;
  Json, Err, S: string;
  Env: TFFEnvelope;
begin
  MakeClient(C, B, Fab, fmDryRun, cpDeny);
  try
    Err := '';
    Assert.IsTrue(C.SendDrawCleared(Err), Err);
    Assert.IsTrue(RecvText(B, Json, Err), Err);
    Env := TFFEnvelope.Parse(Json);
    try
      Assert.IsTrue(Env.EventType = 'draw.event');
      Assert.IsTrue(FFReadString(Env.Data, 'kind', S) and (S = 'cleared'));
      Assert.IsTrue(FFReadString(Env.Data, 'by', S) and (S = 'user'));
    finally
      Env.Free;
    end;
  finally
    C.Free;
  end;
end;

procedure TClientTests.DrawCapabilityWhenOverlayBundled;
var
  C: TFFClient;
  B: IFFTransport;
  Fab: TFFFakeBackends;
  Data: TJSONObject;
  Json, Err: string;
  Env: TFFEnvelope;
  Caps: TJSONArray;
begin
  { Same start as StartSendsCreateAndStoresSession, but the ink overlay is
    bundled, so the client declares the draw capability. }
  MakeClient(C, B, Fab, fmDryRun, cpDeny, '', False, 1, False, True);
  try
    Data := TJSONObject.Create;
    FFWriteString(Data, 'session', 's-draw');
    FFWriteString(Data, 'brain', 'test-brain');
    Assert.IsTrue(B.SendText(BrainFrame('session.created', Data, 's-draw'),
      Err), Err);
    Assert.IsTrue(C.Start(1000, Err), Err);

    Assert.IsTrue(RecvText(B, Json, Err), Err);
    Env := TFFEnvelope.Parse(Json);
    try
      Assert.IsTrue(FFReadArray(Env.Data, 'capabilities', Caps),
        'capabilities array');
      Assert.IsTrue(Caps.Count = 2, 'ax.query + draw');
      Assert.IsTrue((Caps.Items[0] as TJSONString).Value = 'ax.query',
        'first capability is ax.query');
      Assert.IsTrue((Caps.Items[1] as TJSONString).Value = 'draw',
        'second capability is draw');
    finally
      Env.Free;
    end;
  finally
    C.Free;
  end;
end;

end.