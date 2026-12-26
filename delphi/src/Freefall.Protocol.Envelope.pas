unit Freefall.Protocol.Envelope;

{ One WebSocket text frame: type, id, session, ts, data.

  Parsing is strict on purpose - the brain rejects frames it cannot make sense
  of, and so should we:

  - type must be a known event name;
  - only type, id, session, ts and data may appear (additionalProperties);
  - id is 1..128 characters (when present), session is a string or null
    (128 max), ts is a number >= 0 (when present);
  - a brain frame must also be addressed: non-empty id, a real session and a
    ts, so the client can tell whose turn it is;
  - data must satisfy the payload schema for that event
    (Freefall.Protocol.Schema).

  Typed payload records (TFFWireCommand, TFFFrameMeta, ...) and the small
  writer/reader functions live here too, so session logic never touches
  TJSONObject itself. }

interface

uses
  System.SysUtils, System.Classes, System.Generics.Collections, System.Json,
  Freefall.Protocol.Types, Freefall.Protocol.Json, Freefall.Protocol.Schema;

type
  EFFEnvelope = class(Exception);

  TFFEnvelope = class
  strict private
    FType: string;
    FId: string;
    FSession: string;
    FSessionIsSet: Boolean;
    FSessionIsNull: Boolean;
    FTs: Double;
    FTsIsSet: Boolean;
    FData: TJSONObject;
    FOwnerData: Boolean;
  public
    constructor Create(const AType: string = '');
    destructor Destroy; override;

    class function Parse(const Json: string): TFFEnvelope;
    function ToJson: string;

    { Checks the envelope itself and its payload; raises EFFEnvelope. }
    procedure Validate;

    property EventType: string read FType write FType;
    property Id: string read FId write FId;
    property Session: string read FSession;
    property SessionIsSet: Boolean read FSessionIsSet;
    property SessionIsNull: Boolean read FSessionIsNull;
    property Ts: Double read FTs;
    property TsIsSet: Boolean read FTsIsSet;
    property Data: TJSONObject read FData;

    procedure SetSession(const Value: string);
    procedure SetSessionNull;
    procedure SetTs(Value: Double);
    procedure AssignData(Source: TJSONObject; TakeOwnership: Boolean = False);
  end;

  { computer.commands entry. seq/frame_seq are u32 on the wire. }
  TFFWireCommand = record
    CmdId: string;
    Line: string;
    Seq: Cardinal;
    HasSeq: Boolean;
    FrameSeq: Cardinal;
    HasFrameSeq: Boolean;
    Mode: TFFMode;
    HasMode: Boolean;
    TargetX: Double;
    TargetY: Double;
    HasTarget: Boolean;
    TargetDisplay: Cardinal;
    ElementTable: string;
    ElementN: Integer;
    HasElement: Boolean;
    AxOnly: Boolean;
    ImagePng: string;
    ImageWidth: Integer;
    ImageHeight: Integer;
    HasImage: Boolean;
  end;

  TFFCommandsEvent = record
    Cmds: TArray<TFFWireCommand>;
    Turn: string;
    FrameSeq: Cardinal;
    HasFrameSeq: Boolean;
  end;

  TFFCommandResult = record
    CmdId: string;
    Ok: Boolean;
    At: Double;
    Error: string;
    HasError: Boolean;
    Via: string;
    HasVia: Boolean;
    Planned: TArray<string>;
    { observed.element read-back of an element action: role always, title
      and label as nulls when absent (Rust's json! read_back). }
    HasElementReadBack: Boolean;
    Role: string;
    Title: string;
    HasTitle: Boolean;
    LabelName: string;
    HasLabel: Boolean;
    { observed.released of a release-all result (always present then). }
    HasReleased: Boolean;
    Released: TArray<string>;
  end;

  TFFFrameMeta = record
    Seq: Cardinal;
    Width: Integer;
    HasWidth: Boolean;
    Height: Integer;
    HasHeight: Boolean;
    Display: Cardinal;
    HasDisplay: Boolean;
    Scale: Double;
    HasScale: Boolean;
    ChangedRect: TArray<Integer>;
    Region: TArray<Double>;
    Windows: Integer;
    HasWindows: Boolean;
    Captured: Double;
    HasCaptured: Boolean;
  end;

  { ax.elements payload (protocol $defs/AXElements), mirroring the Rust
    Option fields: a fresh table carries rows and no unchanged flag; a dedup
    resend carries the last table name with Unchanged=True and no rows. }
  TFFAxElementsMsg = record
    Table: string;
    FrameSeq: Cardinal;
    Frame: TFFUInt2;
    HasElements: Boolean;
    Rows: TArray<TFFAxElement>;
    HasTruncated: Boolean;
    Truncated: Boolean;
    HasUnchanged: Boolean;
    Unchanged: Boolean;
  end;

  TFFTaskUpdated = record
    TaskId: string;
    TaskIdIsNumber: Boolean;
    TaskIdNumber: Int64;
    State: TFFTaskState;
    Title: string;
    Notes: TArray<string>;
    Origin: string;
    HasOrigin: Boolean;
  end;

  TFFLabelUpdated = record
    LabelName: string;
    Detail: string;
    HasDetail: Boolean;
  end;

  TFFSay = record
    Text: string;
  end;

  TFFError = record
    Code: string;
    Message: string;
    { Push-to-talk only: the brain could not transcribe the recording, so the
      client may transcribe its own copy on device (Optional<bool> in Rust). }
    SpeechFallback: Boolean;
  end;

  TFFConfirmRequest = record
    ConfirmId: string;
    CmdId: string;
    HasCmdId: Boolean;
    Summary: string;
    CountdownS: Double;
  end;

  TFFSafetyEvent = record
    CmdId: string;
    Risk: Double;
    HasRisk: Boolean;
    Outcome: TFFSafetyOutcome;
    HasOutcome: Boolean;
    Reason: string;
    HasReason: Boolean;
    HasTarget: Boolean;
    TargetX: Double;
    TargetY: Double;
    FrameSeq: Cardinal;
    HasFrameSeq: Boolean;
    Withdrawn: Boolean;
  end;

  TFFClientState = record
    Held: TArray<string>;
    FrontmostApp: string;
    HasFrontmostApp: Boolean;
    FrontmostBundle: string;
    HasFrontmostBundle: Boolean;
    PointerX: Double;
    PointerY: Double;
    HasPointer: Boolean;
    DriveConsent: Boolean;
    HasDriveConsent: Boolean;
    FramesHeld: string;
    HasFramesHeld: Boolean;
    FramesHeldSince: Double;
    HasFramesHeldSince: Boolean;
  end;

{ Builders: fill a data object the caller owns and hands to TFFEnvelope. }
procedure FFWriteSessionCreate(Data: TJSONObject; const AModes: TFFModeSet;
  AMode: TFFMode; const ACapture: string; const ADisplays: TJSONArray;
  const ACapabilities: TFFStringArray; const AInputBackend: string;
  const APlatform: string; const AClient: string);
procedure FFWriteInputText(Data: TJSONObject; const Text: string;
  ARoutineOnly: Boolean; AReplay: Boolean);
procedure FFWriteCommandResults(Data: TJSONObject;
  const Results: array of TFFCommandResult);
procedure FFWriteInputNack(Data: TJSONObject; AScope: TFFNackScope;
  const CmdIds: TFFStringArray; const Released: TFFStringArray);
procedure FFWriteConfirmReply(Data: TJSONObject; const ConfirmId: string;
  AApproved: Boolean);
procedure FFWriteTaskAction(Data: TJSONObject; const TaskId: string;
  AIsNumber: Boolean);
procedure FFWriteFrameMeta(Data: TJSONObject; const AMeta: TFFFrameMeta);
{ Fill an elements array with one AXElement object per row (protocol
  $defs/AXElement): role and x/y/w/h always, the optional strings and the
  disabled-only enabled flag only when set. }
procedure FFAppendAxElements(Arr: TJSONArray;
  const Rows: TArray<TFFAxElement>);
procedure FFWriteAxElements(Data: TJSONObject;
  const AMsg: TFFAxElementsMsg);
procedure FFWriteClientState(Data: TJSONObject; const AState: TFFClientState);

{ Readers: validate first, then fetch. All return False on a bad payload. }
function FFReadCommands(const Data: TJSONObject; out Events: TFFCommandsEvent): Boolean;
function FFReadCommandResults(const Data: TJSONObject;
  out Results: TArray<TFFCommandResult>): Boolean;
function FFReadFrameMeta(const Data: TJSONObject; out Meta: TFFFrameMeta): Boolean;
function FFReadTaskUpdated(const Data: TJSONObject; out Task: TFFTaskUpdated): Boolean;
function FFReadLabelUpdated(const Data: TJSONObject; out Lbl: TFFLabelUpdated): Boolean;
function FFReadSay(const Data: TJSONObject; out Say: TFFSay): Boolean;
function FFReadError(const Data: TJSONObject; out ErrRec: TFFError): Boolean;
function FFReadConfirmRequest(const Data: TJSONObject;
  out Req: TFFConfirmRequest): Boolean;
function FFReadSafetyEvent(const Data: TJSONObject; out Ev: TFFSafetyEvent): Boolean;
function FFReadClientState(const Data: TJSONObject; out State: TFFClientState): Boolean;

implementation

function IsJsonString(const V: TJSONValue): Boolean;
begin
  { TJSONNumber derives from TJSONString, so a number would answer "yes" to
    "is a string"; numbers are not strings. }
  Result := (V is TJSONString) and not (V is TJSONNumber);
end;

{ TFFEnvelope }

constructor TFFEnvelope.Create(const AType: string);
begin
  inherited Create;
  FType := AType;
  FSessionIsSet := False;
  FSessionIsNull := False;
  FTsIsSet := False;
  FData := TJSONObject.Create;
  FOwnerData := True;
end;

destructor TFFEnvelope.Destroy;
begin
  if FOwnerData then
    FData.Free;
  inherited;
end;

procedure TFFEnvelope.SetSession(const Value: string);
begin
  FSession := Value;
  FSessionIsSet := True;
  FSessionIsNull := False;
end;

procedure TFFEnvelope.SetSessionNull;
begin
  FSession := '';
  FSessionIsSet := True;
  FSessionIsNull := True;
end;

procedure TFFEnvelope.SetTs(Value: Double);
begin
  FTs := Value;
  FTsIsSet := True;
end;

procedure TFFEnvelope.AssignData(Source: TJSONObject; TakeOwnership: Boolean);
begin
  if (Source = nil) or (Source = FData) then
    Exit;
  if FOwnerData then
    FData.Free;
  FData := Source;
  FOwnerData := TakeOwnership;
end;

function TFFEnvelope.ToJson: string;
var
  Root: TJSONObject;
begin
  Root := TJSONObject.Create;
  try
    FFWriteString(Root, 'type', FType);
    if FId <> '' then
      FFWriteString(Root, 'id', FId);
    if FSessionIsSet then
    begin
      if FSessionIsNull then
        FFWriteStringOrNull(Root, 'session', '', True)
      else
        FFWriteString(Root, 'session', FSession);
    end;
    if FTsIsSet then
      FFWriteNumber(Root, 'ts', FTs);
    if FData <> nil then
      FFWriteObject(Root, 'data', FData);
    Result := FFCompact(Root);
  finally
    Root.Free;
  end;
end;

class function TFFEnvelope.Parse(const Json: string): TFFEnvelope;
var
  Root: TJSONObject;
  Pair: TJSONPair;
  Value: TJSONValue;
begin
  try
    Root := FFParseObject(Json);
  except
    on E: EFFJson do
      raise EFFEnvelope.Create('frame is not a JSON object: ' + E.Message);
  end;
  try
    Result := TFFEnvelope.Create;
    for Pair in Root do
    begin
      Value := Pair.JsonValue;
      if Pair.JsonString.Value = 'type' then
      begin
        if not IsJsonString(Value) then
          raise EFFEnvelope.Create('type must be a string');
        Result.FType := (Value as TJSONString).Value;
      end
      else if Pair.JsonString.Value = 'id' then
      begin
        if not IsJsonString(Value) then
          raise EFFEnvelope.Create('id must be a string');
        if (Value as TJSONString).Value = '' then
          raise EFFEnvelope.Create('id must not be empty');
        Result.FId := (Value as TJSONString).Value;
      end
      else if Pair.JsonString.Value = 'session' then
      begin
        if Value is TJSONNull then
          Result.SetSessionNull
        else if IsJsonString(Value) then
          Result.SetSession((Value as TJSONString).Value)
        else
          raise EFFEnvelope.Create('session must be a string or null');
      end
      else if Pair.JsonString.Value = 'ts' then
      begin
        if not (Value is TJSONNumber) then
          raise EFFEnvelope.Create('ts must be a number');
        Result.FTs := (Value as TJSONNumber).AsDouble;
        Result.FTsIsSet := True;
      end
      else if Pair.JsonString.Value = 'data' then
      begin
        if not (Value is TJSONObject) then
          raise EFFEnvelope.Create('data must be an object');
        { Clone: the parsed tree is freed with Root below. }
        Result.AssignData(TJSONObject(Value).Clone as TJSONObject, True);
      end
      else
        raise EFFEnvelope.Create('unknown envelope field: ' +
          Pair.JsonString.Value);
    end;
    Result.Validate;
  finally
    Root.Free;
  end;
end;

procedure TFFEnvelope.Validate;
var
  Err: string;
begin
  if (FType = '') or not IsKnownEvent(FType) then
    raise EFFEnvelope.Create('unknown event type: ' + FType);

  if Length(FId) > 128 then
    raise EFFEnvelope.Create('id must be 1..128 characters');
  if FSessionIsSet and not FSessionIsNull and (Length(FSession) > 128) then
    raise EFFEnvelope.Create('session is longer than 128 characters');
  if FTsIsSet and (FTs < 0) then
    raise EFFEnvelope.Create('ts must not be negative');

  if EventDirection(FType) = edBrainToClient then
  begin
    if FId = '' then
      raise EFFEnvelope.Create('brain frame is missing id');
    if not FSessionIsSet or FSessionIsNull then
      raise EFFEnvelope.Create('brain frame is missing session');
    if not FTsIsSet then
      raise EFFEnvelope.Create('brain frame is missing ts');
  end;

  if FData = nil then
    raise EFFEnvelope.Create('data is missing');
  if not FFCheckEvent(FType, FData, Err) then
    raise EFFEnvelope.Create(Err);
end;

{ Builders }

procedure FFWriteSessionCreate(Data: TJSONObject; const AModes: TFFModeSet;
  AMode: TFFMode; const ACapture: string; const ADisplays: TJSONArray;
  const ACapabilities: TFFStringArray; const AInputBackend: string;
  const APlatform: string; const AClient: string);
begin
  Data.AddPair('mode', ModeToWire(AMode));
  Data.AddPair('modes', FFStringArray(ModeListToWire(AModes)));
  if ACapture <> '' then
    Data.AddPair('capture', ACapture);
  if ADisplays <> nil then
    FFWriteArray(Data, 'displays', ADisplays);
  if Length(ACapabilities) > 0 then
    FFWriteArray(Data, 'capabilities', FFStringArray(ACapabilities));
  if AInputBackend <> '' then
    Data.AddPair('input_backend', AInputBackend);
  if APlatform <> '' then
    Data.AddPair('platform', APlatform);
  if AClient <> '' then
    Data.AddPair('client', AClient);
end;

procedure FFWriteInputText(Data: TJSONObject; const Text: string;
  ARoutineOnly: Boolean; AReplay: Boolean);
begin
  Data.AddPair('text', Text);
  if ARoutineOnly then
    Data.AddPair('routine_only', True);
  if AReplay then
    Data.AddPair('replay', True);
end;

procedure FFWriteCommandResults(Data: TJSONObject;
  const Results: array of TFFCommandResult);
var
  Arr: TJSONArray;
  Item: TJSONObject;
  Obs: TJSONObject;
  El: TJSONObject;
  I: Integer;
begin
  Arr := TJSONArray.Create;
  for I := 0 to High(Results) do
  begin
    Item := TJSONObject.Create;
    Item.AddPair('cmd_id', Results[I].CmdId);
    Item.AddPair('ok', Results[I].Ok);
    Item.AddPair(TJSONPair.Create('at', FFNumber(Results[I].At)));
    if Results[I].HasError then
      Item.AddPair('error', Results[I].Error);
    if Results[I].HasVia or (Length(Results[I].Planned) > 0) or
      Results[I].HasElementReadBack or Results[I].HasReleased then
    begin
      Obs := TJSONObject.Create;
      if Results[I].HasVia then
        Obs.AddPair('via', Results[I].Via);
      if Length(Results[I].Planned) > 0 then
        FFWriteArray(Obs, 'planned', FFStringArray(Results[I].Planned));
      if Results[I].HasElementReadBack then
      begin
        El := TJSONObject.Create;
        El.AddPair('role', Results[I].Role);
        if Results[I].HasTitle then
          El.AddPair('title', Results[I].Title)
        else
          El.AddPair('title', TJSONNull.Create);
        if Results[I].HasLabel then
          El.AddPair('label', Results[I].LabelName)
        else
          El.AddPair('label', TJSONNull.Create);
        Obs.AddPair('element', El);
      end;
      if Results[I].HasReleased then
        FFWriteArray(Obs, 'released', FFStringArray(Results[I].Released));
      Item.AddPair('observed', Obs);
    end;
    Arr.AddElement(Item);
  end;
  FFWriteArray(Data, 'results', Arr);
end;

procedure FFWriteInputNack(Data: TJSONObject; AScope: TFFNackScope;
  const CmdIds: TFFStringArray; const Released: TFFStringArray);
begin
  Data.AddPair('scope', NackScopeToWire(AScope));
  FFWriteArray(Data, 'cmd_ids', FFStringArray(CmdIds));
  FFWriteArray(Data, 'released', FFStringArray(Released));
end;

procedure FFWriteConfirmReply(Data: TJSONObject; const ConfirmId: string;
  AApproved: Boolean);
begin
  Data.AddPair('confirm_id', ConfirmId);
  Data.AddPair('approved', AApproved);
end;

procedure FFWriteTaskAction(Data: TJSONObject; const TaskId: string;
  AIsNumber: Boolean);
begin
  if AIsNumber then
    Data.AddPair('task_id', StrToInt64Def(TaskId, 0))
  else
    Data.AddPair('task_id', TaskId);
end;

procedure FFWriteFrameMeta(Data: TJSONObject; const AMeta: TFFFrameMeta);
var
  Arr: TJSONArray;
  I: Integer;
begin
  Data.AddPair(TJSONPair.Create('seq', FFNumber(Int64(AMeta.Seq))));
  if AMeta.HasWidth then
    Data.AddPair(TJSONPair.Create('width', FFNumber(Int64(AMeta.Width))));
  if AMeta.HasHeight then
    Data.AddPair(TJSONPair.Create('height', FFNumber(Int64(AMeta.Height))));
  if AMeta.HasDisplay then
    Data.AddPair(TJSONPair.Create('display', FFNumber(Int64(AMeta.Display))));
  if AMeta.HasScale then
    Data.AddPair(TJSONPair.Create('scale', FFNumber(AMeta.Scale)));
  if Length(AMeta.ChangedRect) > 0 then
  begin
    Arr := TJSONArray.Create;
    for I := 0 to High(AMeta.ChangedRect) do
      Arr.AddElement(FFNumber(Int64(AMeta.ChangedRect[I])));
    FFWriteArray(Data, 'changed_rect', Arr);
  end;
  if Length(AMeta.Region) > 0 then
  begin
    Arr := TJSONArray.Create;
    for I := 0 to High(AMeta.Region) do
      Arr.AddElement(FFNumber(AMeta.Region[I]));
    FFWriteArray(Data, 'region', Arr);
  end;
  if AMeta.HasWindows then
    Data.AddPair(TJSONPair.Create('windows', FFNumber(Int64(AMeta.Windows))));
  if AMeta.HasCaptured then
    Data.AddPair(TJSONPair.Create('captured', FFNumber(AMeta.Captured)));
end;

procedure FFAppendAxElements(Arr: TJSONArray; const Rows: TArray<TFFAxElement>);
var
  I: Integer;
  El: TJSONObject;
begin
  for I := 0 to High(Rows) do
  begin
    El := TJSONObject.Create;
    if Rows[I].HasN then
      El.AddPair('n', FFNumber(Int64(Rows[I].N)));
    El.AddPair('role', Rows[I].Role);
    if Rows[I].HasTitle then
      El.AddPair('title', Rows[I].Title);
    if Rows[I].HasLabel then
      El.AddPair('label', Rows[I].LabelName);
    if Rows[I].HasPlaceholder then
      El.AddPair('placeholder', Rows[I].Placeholder);
    if Rows[I].HasId then
      El.AddPair('id', Rows[I].Id);
    if Rows[I].HasValue then
      El.AddPair('value', Rows[I].Value);
    if Rows[I].HasEnabled then
      El.AddPair('enabled', TJSONBool.Create(Rows[I].Enabled));
    El.AddPair(TJSONPair.Create('x', FFNumber(Rows[I].X)));
    El.AddPair(TJSONPair.Create('y', FFNumber(Rows[I].Y)));
    El.AddPair(TJSONPair.Create('w', FFNumber(Rows[I].W)));
    El.AddPair(TJSONPair.Create('h', FFNumber(Rows[I].H)));
    Arr.Add(El);
  end;
end;

procedure FFWriteAxElements(Data: TJSONObject; const AMsg: TFFAxElementsMsg);
var
  Arr: TJSONArray;
begin
  Data.AddPair(TJSONPair.Create('table', AMsg.Table));
  Data.AddPair(TJSONPair.Create('frame_seq', FFNumber(Int64(AMsg.FrameSeq))));
  Arr := TJSONArray.Create;
  Arr.AddElement(FFNumber(Int64(AMsg.Frame[0])));
  Arr.AddElement(FFNumber(Int64(AMsg.Frame[1])));
  FFWriteArray(Data, 'frame', Arr);
  if AMsg.HasElements then
  begin
    Arr := TJSONArray.Create;
    FFAppendAxElements(Arr, AMsg.Rows);
    FFWriteArray(Data, 'elements', Arr);
    if AMsg.HasTruncated then
      Data.AddPair(TJSONPair.Create('truncated',
        TJSONBool.Create(AMsg.Truncated)));
  end;
  if AMsg.HasUnchanged then
    Data.AddPair(TJSONPair.Create('unchanged',
      TJSONBool.Create(AMsg.Unchanged)));
end;

procedure FFWriteClientState(Data: TJSONObject; const AState: TFFClientState);
var
  Held: TJSONArray;
  Pt: TJSONObject;
  I: Integer;
begin
  Held := TJSONArray.Create;
  for I := 0 to High(AState.Held) do
    Held.AddElement(TJSONString.Create(AState.Held[I]));
  FFWriteArray(Data, 'held', Held);
  if AState.HasPointer then
  begin
    Pt := TJSONObject.Create;
    Pt.AddPair(TJSONPair.Create('x', FFNumber(AState.PointerX)));
    Pt.AddPair(TJSONPair.Create('y', FFNumber(AState.PointerY)));
    FFWriteObject(Data, 'pointer', Pt);
  end;
  if AState.HasFrontmostApp then
    FFWriteString(Data, 'frontmost_app', AState.FrontmostApp);
  if AState.HasFrontmostBundle then
    FFWriteString(Data, 'frontmost_bundle', AState.FrontmostBundle);
  if AState.HasDriveConsent then
    Data.AddPair('drive_consent', AState.DriveConsent);
  if AState.HasFramesHeld then
    FFWriteString(Data, 'frames_held', AState.FramesHeld);
  if AState.HasFramesHeldSince then
    Data.AddPair(TJSONPair.Create('frames_held_since',
      FFNumber(AState.FramesHeldSince)));
end;

{ Readers }

function FFReadCommands(const Data: TJSONObject;
  out Events: TFFCommandsEvent): Boolean;
var
  Arr: TJSONArray;
  Sub: TJSONObject;
  Target: TJSONObject;
  ElemObj: TJSONObject;
  ImageObj: TJSONObject;
  Err: string;
  Cmd: TFFWireCommand;
  ModeStr: string;
  I: Integer;
  N: Int64;
begin
  Events := Default(TFFCommandsEvent);
  if not FFCheckObject('Commands', Data, Err) then
    Exit(False);
  if not FFReadArray(Data, 'cmds', Arr) then
    Exit(False);
  SetLength(Events.Cmds, Arr.Count);
  for I := 0 to Arr.Count - 1 do
  begin
    Sub := TJSONObject(Arr.Items[I]);
    Cmd := Default(TFFWireCommand);
    FFReadString(Sub, 'cmd_id', Cmd.CmdId);
    FFReadString(Sub, 'line', Cmd.Line);
    if FFReadInt(Sub, 'seq', N) then
    begin
      Cmd.Seq := Cardinal(N);
      Cmd.HasSeq := True;
    end;
    if FFReadInt(Sub, 'frame_seq', N) then
    begin
      Cmd.FrameSeq := Cardinal(N);
      Cmd.HasFrameSeq := True;
    end;
    if FFReadString(Sub, 'mode', ModeStr) then
    begin
      Cmd.HasMode := ModeFromWire(ModeStr, Cmd.Mode);
      if not Cmd.HasMode then
        Exit(False);
    end;
    if FFReadObject(Sub, 'target', Target) then
    begin
      Cmd.HasTarget := True;
      FFReadNumber(Target, 'x', Cmd.TargetX);
      FFReadNumber(Target, 'y', Cmd.TargetY);
      if FFReadInt(Target, 'display', N) then
        Cmd.TargetDisplay := Cardinal(N);
    end;
    if FFReadObject(Sub, 'element', ElemObj) then
    begin
      Cmd.HasElement := True;
      FFReadString(ElemObj, 'table', Cmd.ElementTable);
      if FFReadInt(ElemObj, 'n', N) then
        Cmd.ElementN := Integer(N);
    end;
    Cmd.AxOnly := FFReadBool(Sub, 'ax_only', Cmd.AxOnly);
    if FFReadObject(Sub, 'image', ImageObj) then
    begin
      Cmd.HasImage := True;
      FFReadString(ImageObj, 'png', Cmd.ImagePng);
      if FFReadInt(ImageObj, 'width', N) then
        Cmd.ImageWidth := Integer(N);
      if FFReadInt(ImageObj, 'height', N) then
        Cmd.ImageHeight := Integer(N);
    end;
    Events.Cmds[I] := Cmd;
  end;
  FFReadString(Data, 'turn', Events.Turn);
  if FFReadInt(Data, 'frame_seq', N) then
  begin
    Events.FrameSeq := Cardinal(N);
    Events.HasFrameSeq := True;
  end;
  Result := True;
end;

function FFReadCommandResults(const Data: TJSONObject;
  out Results: TArray<TFFCommandResult>): Boolean;
var
  Arr: TJSONArray;
  Item: TJSONObject;
  Obs: TJSONObject;
  Plan: TJSONArray;
  El: TJSONObject;
  Rel: TJSONArray;
  Err: string;
  R: TFFCommandResult;
  I: Integer;
  J: Integer;
begin
  SetLength(Results, 0);
  if not FFCheckObject('CommandResults', Data, Err) then
    Exit(False);
  if not FFReadArray(Data, 'results', Arr) then
    Exit(False);
  SetLength(Results, Arr.Count);
  for I := 0 to Arr.Count - 1 do
  begin
    Item := TJSONObject(Arr.Items[I]);
    R := Default(TFFCommandResult);
    FFReadString(Item, 'cmd_id', R.CmdId);
    FFReadBool(Item, 'ok', R.Ok);
    FFReadNumber(Item, 'at', R.At);
    R.HasError := FFReadString(Item, 'error', R.Error);
    if FFReadObject(Item, 'observed', Obs) then
    begin
      R.HasVia := FFReadString(Obs, 'via', R.Via);
      if FFReadArray(Obs, 'planned', Plan) then
      begin
        SetLength(R.Planned, Plan.Count);
        for J := 0 to Plan.Count - 1 do
          if Plan.Items[J] is TJSONString then
            R.Planned[J] := (Plan.Items[J] as TJSONString).Value;
      end;
      if FFReadObject(Obs, 'element', El) then
      begin
        { Rust writes title/label as null when absent; FFReadString is False
          on null, so the Has flags round-trip. }
        R.HasElementReadBack := True;
        FFReadString(El, 'role', R.Role);
        R.HasTitle := FFReadString(El, 'title', R.Title);
        R.HasLabel := FFReadString(El, 'label', R.LabelName);
      end;
      if FFReadArray(Obs, 'released', Rel) then
      begin
        R.HasReleased := True;
        SetLength(R.Released, Rel.Count);
        for J := 0 to Rel.Count - 1 do
          if Rel.Items[J] is TJSONString then
            R.Released[J] := (Rel.Items[J] as TJSONString).Value;
      end;
    end;
    Results[I] := R;
  end;
  Result := True;
end;

function FFReadFrameMeta(const Data: TJSONObject;
  out Meta: TFFFrameMeta): Boolean;
var
  Arr: TJSONArray;
  Err: string;
  N: Int64;
  I: Integer;
begin
  Meta := Default(TFFFrameMeta);
  if not FFCheckObject('FrameMeta', Data, Err) then
    Exit(False);
  FFReadInt(Data, 'seq', N);
  Meta.Seq := Cardinal(N);
  Meta.HasWidth := FFReadInt(Data, 'width', N);
  if Meta.HasWidth then
    Meta.Width := Integer(N);
  Meta.HasHeight := FFReadInt(Data, 'height', N);
  if Meta.HasHeight then
    Meta.Height := Integer(N);
  if FFReadInt(Data, 'display', N) then
  begin
    Meta.HasDisplay := True;
    Meta.Display := Cardinal(N);
  end;
  Meta.HasScale := FFReadNumber(Data, 'scale', Meta.Scale);
  if FFReadInt(Data, 'windows', N) then
  begin
    Meta.HasWindows := True;
    Meta.Windows := Integer(N);
  end;
  Meta.HasCaptured := FFReadNumber(Data, 'captured', Meta.Captured);
  if FFReadArray(Data, 'changed_rect', Arr) then
  begin
    SetLength(Meta.ChangedRect, Arr.Count);
    for I := 0 to Arr.Count - 1 do
      Meta.ChangedRect[I] := Trunc((Arr.Items[I] as TJSONNumber).AsDouble);
  end;
  if FFReadArray(Data, 'region', Arr) then
  begin
    SetLength(Meta.Region, Arr.Count);
    for I := 0 to Arr.Count - 1 do
      Meta.Region[I] := (Arr.Items[I] as TJSONNumber).AsDouble;
  end;
  Result := True;
end;

function FFReadTaskUpdated(const Data: TJSONObject;
  out Task: TFFTaskUpdated): Boolean;
var
  P: TJSONPair;
  Arr: TJSONArray;
  Err: string;
  S: string;
  I: Integer;
begin
  Task := Default(TFFTaskUpdated);
  if not FFCheckObject('TaskUpdated', Data, Err) then
    Exit(False);
  P := FFPair(Data, 'task_id');
  if P <> nil then
  begin
    if P.JsonValue is TJSONNumber then
    begin
      Task.TaskIdIsNumber := True;
      Task.TaskIdNumber := Round((P.JsonValue as TJSONNumber).AsDouble);
      Task.TaskId := IntToStr(Task.TaskIdNumber);
    end
    else
      Task.TaskId := (P.JsonValue as TJSONString).Value;
  end;
  if not FFReadString(Data, 'state', S) then
    Exit(False);
  if not TaskStateFromWire(S, Task.State) then
    Exit(False);
  FFReadString(Data, 'title', Task.Title);
  Task.HasOrigin := FFReadString(Data, 'origin', Task.Origin);
  if FFReadArray(Data, 'notes', Arr) then
  begin
    SetLength(Task.Notes, Arr.Count);
    for I := 0 to Arr.Count - 1 do
      if Arr.Items[I] is TJSONString then
        Task.Notes[I] := (Arr.Items[I] as TJSONString).Value;
  end
  else if FFReadString(Data, 'notes', S) then
  begin
    SetLength(Task.Notes, 1);
    Task.Notes[0] := S;
  end;
  Result := True;
end;

function FFReadLabelUpdated(const Data: TJSONObject;
  out Lbl: TFFLabelUpdated): Boolean;
var
  Err: string;
begin
  Lbl := Default(TFFLabelUpdated);
  if not FFCheckObject('LabelUpdated', Data, Err) then
    Exit(False);
  FFReadString(Data, 'label', Lbl.LabelName);
  Lbl.HasDetail := FFReadString(Data, 'detail', Lbl.Detail);
  Result := True;
end;

function FFReadSay(const Data: TJSONObject; out Say: TFFSay): Boolean;
var
  Err: string;
begin
  Say := Default(TFFSay);
  if not FFCheckObject('Say', Data, Err) then
    Exit(False);
  FFReadString(Data, 'text', Say.Text);
  Result := True;
end;

function FFReadError(const Data: TJSONObject; out ErrRec: TFFError): Boolean;
var
  Err: string;
begin
  ErrRec := Default(TFFError);
  if not FFCheckObject('Error', Data, Err) then
    Exit(False);
  FFReadString(Data, 'code', ErrRec.Code);
  FFReadString(Data, 'message', ErrRec.Message);
  FFReadBool(Data, 'speech_fallback', ErrRec.SpeechFallback);
  Result := True;
end;

function FFReadConfirmRequest(const Data: TJSONObject;
  out Req: TFFConfirmRequest): Boolean;
var
  Err: string;
begin
  Req := Default(TFFConfirmRequest);
  if not FFCheckObject('ConfirmRequest', Data, Err) then
    Exit(False);
  FFReadString(Data, 'confirm_id', Req.ConfirmId);
  Req.HasCmdId := FFReadString(Data, 'cmd_id', Req.CmdId);
  FFReadString(Data, 'summary', Req.Summary);
  FFReadNumber(Data, 'countdown_s', Req.CountdownS);
  Result := True;
end;

function FFReadSafetyEvent(const Data: TJSONObject;
  out Ev: TFFSafetyEvent): Boolean;
var
  Err: string;
  Target: TJSONObject;
  S: string;
  N: Int64;
begin
  Ev := Default(TFFSafetyEvent);
  if not FFCheckObject('SafetyEvent', Data, Err) then
    Exit(False);
  FFReadString(Data, 'cmd_id', Ev.CmdId);
  Ev.HasRisk := FFReadNumber(Data, 'risk', Ev.Risk);
  if FFReadString(Data, 'outcome', S) then
  begin
    Ev.HasOutcome := True;
    if S = 'allow' then
      Ev.Outcome := soAllow
    else if S = 'confirm' then
      Ev.Outcome := soConfirm
    else
      Ev.Outcome := soBlock;
  end;
  Ev.HasReason := FFReadString(Data, 'reason', Ev.Reason);
  if FFReadObject(Data, 'target', Target) then
  begin
    Ev.HasTarget := True;
    FFReadNumber(Target, 'x', Ev.TargetX);
    FFReadNumber(Target, 'y', Ev.TargetY);
  end;
  if FFReadInt(Data, 'frame_seq', N) then
  begin
    Ev.HasFrameSeq := True;
    Ev.FrameSeq := Cardinal(N);
  end;
  Ev.Withdrawn := FFReadBool(Data, 'withdrawn', Ev.Withdrawn);
  Result := True;
end;

function FFReadClientState(const Data: TJSONObject;
  out State: TFFClientState): Boolean;
var
  Err: string;
  Arr: TJSONArray;
  Ptr: TJSONObject;
  I: Integer;
begin
  State := Default(TFFClientState);
  if not FFCheckObject('ClientState', Data, Err) then
    Exit(False);
  if FFReadArray(Data, 'held', Arr) then
  begin
    SetLength(State.Held, Arr.Count);
    for I := 0 to Arr.Count - 1 do
      if Arr.Items[I] is TJSONString then
        State.Held[I] := (Arr.Items[I] as TJSONString).Value;
  end;
  State.HasFrontmostApp := FFReadString(Data, 'frontmost_app', State.FrontmostApp);
  State.HasFrontmostBundle :=
    FFReadString(Data, 'frontmost_bundle', State.FrontmostBundle);
  if FFReadObject(Data, 'pointer', Ptr) then
  begin
    State.HasPointer := True;
    FFReadNumber(Ptr, 'x', State.PointerX);
    FFReadNumber(Ptr, 'y', State.PointerY);
  end;
  State.HasDriveConsent := FFReadBool(Data, 'drive_consent', State.DriveConsent);
  State.HasFramesHeld := FFReadString(Data, 'frames_held', State.FramesHeld);
  State.HasFramesHeldSince :=
    FFReadNumber(Data, 'frames_held_since', State.FramesHeldSince);
  Result := True;
end;

end.
