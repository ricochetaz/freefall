unit Freefall.Client;

{ The session loop between brain and client, mirroring clients/core/src/
  session.rs: start/pump/send, the command queue drain (run_queue),
  confirm.reply policy, the ax.result answer and the user-input interrupts
  (computer.input.nack + failed results). Owns the transport, the id counter
  (evt_ + zero-padded hex), the session string, the finished-results batch and the
  TFFRunner. Headless by construction: everything goes through IFFTransport
  and the backend interfaces, so tests drive it over FFMakeMemPair + the
  fakes; the Win hooks and the real WebSocket land on the same seams later. }

interface

uses
  System.SysUtils, System.Generics.Collections, System.Json,
  Freefall.Protocol.Types, Freefall.Protocol.Json,
  Freefall.Protocol.Schema, Freefall.Protocol.Envelope,
  Freefall.Transport, Freefall.Session, Freefall.Safety,
  Freefall.Runner, Freefall.Backend;

const
  { Wire event names the loop emits or answers. The brain-side vocabulary is
    whatever Freefall.Protocol.Schema knows; these are the session's own. }
  FFEventSessionCreate = 'session.create';
  FFEventSessionCreated = 'session.created';
  FFEventCommands = 'computer.commands';
  FFEventCommandResults = 'computer.command.results';
  FFEventInputNack = 'computer.input.nack';
  FFEventConfirmReply = 'confirm.reply';
  FFEventAxResult = 'ax.result';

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
  end;

  { Clock seam: seconds. Tests inject a deterministic function; the default
    reads the RTL clock. }
  TFFNowFunc = reference to function(): Double;

  TFFClient = class
  strict private
    FTransport: IFFTransport;
    FBackends: TFFBackends;
    FCfg: TFFClientConfig;
    FRunner: TFFRunner;
    FNowFn: TFFNowFunc;
    FId: UInt64;
    FSession: string;
    FHasSession: Boolean;
    FSaid: TArray<string>;
    FBrainLog: TArray<string>;
    FFinished: TList<TFFCommandResult>;
    FPending: TArray<TFFUserEvent>;
    function NowSec: Double;
    function GetStopped: Boolean;
    function GetQueueCount: Integer;
    procedure AddSaid(const AText: string);
    procedure AddBrainLog(const AText: string);
    function SendFrame(const AEvent: string; AData: TJSONObject;
      out AErr: string): Boolean;
    function SendResults(out AErr: string): Boolean;
    function SendNack(const AInterrupt: TFFUserInterrupt;
      out AErr: string): Boolean;
    function RunQueue(out AErr: string): Boolean;
    function HandleOne(const AEnv: TFFEnvelope; out AErr: string): Boolean;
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
      frame ('' for nothing / a skipped binary frame). }
    function Pump(ATimeoutMs: Cardinal; out AEventType: string;
      out AErr: string): Boolean;

    { Queue one user-input event for the next drain (the Win hooks feed
      these; tests inject them directly). }
    procedure InjectUserEvent(const AEvent: TFFUserEvent);

    property Session: string read FSession;
    property HasSession: Boolean read FHasSession;
    property Mode: TFFMode read FCfg.Mode;
    property Stopped: Boolean read GetStopped;
    property QueueCount: Integer read GetQueueCount;
    property Clock: TFFNowFunc read FNowFn write FNowFn;
    property Said: TArray<string> read FSaid;
    property BrainLog: TArray<string> read FBrainLog;
    property Runner: TFFRunner read FRunner;
  end;

function FFDefaultClock: Double;

implementation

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
  FNowFn := FFDefaultClock;
  FId := 0;
  FSession := '';
  FHasSession := False;
  SetLength(FSaid, 0);
  SetLength(FBrainLog, 0);
  FFinished := TList<TFFCommandResult>.Create;
  SetLength(FPending, 0);
end;

destructor TFFClient.Destroy;
begin
  FFinished.Free;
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

function TFFClient.HandleOne(const AEnv: TFFEnvelope;
  out AErr: string): Boolean;
var
  ET: string;
  Sess: string;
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
      Approved := (FCfg.Confirm = cpApprove) and not FRunner.Stopped;
      AddBrainLog('confirm ' + BoolToStr(Approved, True) + ': ' + Req.Summary);
      Data := TJSONObject.Create;
      FFWriteConfirmReply(Data, Req.ConfirmId, Approved);
      if not SendFrame(FFEventConfirmReply, Data, AErr) then
        Exit(False);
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
      is read). The full element table lands with the capture stage, so the
      answer carries an empty list for now; the app name appears only for a
      privately bound session. }
    if FFCheckObject('AXQuery', AEnv.Data, CheckErr) then
      if FFReadString(AEnv.Data, 'query_id', QId) then
      begin
        Data := TJSONObject.Create;
        FFWriteString(Data, 'query_id', QId);
        Elems := TJSONArray.Create;
        FFWriteArray(Data, 'elements', Elems);
        Elems.Free;
        if FCfg.BoundName <> '' then
          FFWriteString(Data, 'app', FCfg.BoundName);
        if not SendFrame(FFEventAxResult, Data, AErr) then
          Exit(False);
      end;
  end;
  { task.updated, safety.*, live.*, ink.draw: ignored like BrainEvent::Other. }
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
  I: Integer;
  InputBackend: string;
  ClientName: string;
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

  InfoList := FBackends.Capture.Displays;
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
        Exit(True);   { agent voice: not in this skeleton }
    else
      begin
        try
          Env := TFFEnvelope.Parse(Msg.Text);
          try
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

procedure TFFClient.InjectUserEvent(const AEvent: TFFUserEvent);
var
  N: Integer;
begin
  N := Length(FPending);
  SetLength(FPending, N + 1);
  FPending[N] := AEvent;
end;

end.