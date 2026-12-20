unit Test.Client;

{ Session-loop tests for Freefall.Client over FFMakeMemPair + the fake
  backends, fully headless. Mirrors the session.rs decisions: start waits
  for session.created, commands run through the queue and go out as
  computer.command.results, confirm.reply follows the policy, user input
  produces computer.input.nack + failed results, Paused/Listening clear the
  queue, ax.query answers with the (still empty) element table, and the
  wait gate holds until the injected clock moves. }

interface

uses
  DUnitX.TestFramework, System.SysUtils, System.Json,
  Freefall.Protocol.Types, Freefall.Protocol.Json,
  Freefall.Protocol.Envelope, Freefall.Transport, Freefall.Safety,
  Freefall.Session, Freefall.Privacy, Freefall.Backend.Fakes,
  Freefall.Client;

type
  TClientTests = class
  private
    FNowVal: Double;
    FNowAdvances: Boolean;
  public
    [Test]
    procedure StartSendsCreateAndStoresSession;
    [Test]
    procedure StartTimesOutWithoutBrain;
    [Test]
    procedure CommandsRunAndResultsGoOut;
    [Test]
    procedure ConfirmDefaultDenies;
    [Test]
    procedure ConfirmApprovePolicyApproves;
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
    procedure WaitGateHoldsUntilTheClockMoves;
    [Test]
    procedure SayAndErrorAreRecorded;
  end;

implementation

var
  GBrainId: Integer = 0;

{ A zero target binding for the fakes with no target. }
function ZeroTarget: TFFTargetBinding;
begin
  Result.Pid := 0;
  Result.StartTime := 0;
end;

{ Build the client over a fresh mem pair; AB is the brain side. AFab must
  stay alive in the caller (it owns the fake objects). }
procedure MakeClient(out AClient: TFFClient; out AB: IFFTransport;
  out AFab: TFFFakeBackends; AMode: TFFMode; AConfirm: TFFConfirmPolicy;
  const ABoundName: string = '');
var
  A: IFFTransport;
  Cfg: TFFClientConfig;
begin
  FFMakeMemPair(A, AB);
  AFab := FFMakeFakeBackends(False, ZeroTarget);
  Cfg.Mode := AMode;
  Cfg.Confirm := AConfirm;
  Cfg.Platform := 'windows';
  Cfg.ClientName := '';
  Cfg.BoundName := ABoundName;
  Cfg.DriveConsent := False;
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

    Assert.IsTrue(Length(C.Said) = 1);
    Assert.IsTrue(C.Said[0] = 'hello there');
    Assert.IsTrue(Length(C.BrainLog) = 1);
    Assert.IsTrue(C.BrainLog[0] = 'brain error stale_target: gone missing');
  finally
    C.Free;
  end;
end;

end.