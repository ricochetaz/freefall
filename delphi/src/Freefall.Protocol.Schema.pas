unit Freefall.Protocol.Schema;

{ A hand-written subset of protocol/freefall-protocol.v1.json.

  The schema is checked strictly, the way the brain and the Rust client do it:
  unknown fields are errors (additionalProperties: false), required fields must
  be present, and the shared enumerations (modes, capabilities, client errors)
  are validated. The table below reads like the JSON file, so a protocol change
  is one edit here and one there, and the tests catch the drift.
}

interface

uses
  System.SysUtils, System.Classes, System.Generics.Collections, System.Json,
  Freefall.Protocol.Types;

const
  FFPAT_NONE = 0;
  FFPAT_NONCE = 1;        // ^[A-Za-z0-9]{32,128}$
  FFPAT_HEX64 = 2;        // ^[0-9a-f]{64}$
  FF_MAX_DEPTH = 12;
  FF_U32_MAX = 4294967295;

type
  TFFFieldKind = (fkString, fkNumber, fkInteger, fkBool, fkObject, fkArray,
    fkIdOrString, fkStringOrStringArray);

  TFFArrayKind = (akString, akNumber, akInteger, akBool, akObject);

  TFFField = record
    Name: string;
    Kind: TFFFieldKind;
    Required: Boolean;
    Nullable: Boolean;       { null is an accepted value }
    Def: string;             { nested definition name, for objects and arrays }
    Elem: TFFArrayKind;      { element kind, for arrays }
    MinItems: Integer;
    MaxItems: Integer;
    MinLen: Integer;         { string length bounds, 0 = unbounded }
    MaxLen: Integer;
    MinVal: Double;          { numeric bounds; Set flags say which apply }
    MaxVal: Double;
    MinSet: Boolean;
    MaxSet: Boolean;
    ExclusiveMin: Boolean;   { min is open (scale > 0) }
    Values: string;          { comma-separated allowed values, '' = any }
    Pattern: Integer;        { FFPAT_* }
  end;

  TFFDef = record
    Name: string;
    Events: string;          { event names that use this payload, '' = internal }
    Fields: array of TFFField;
  end;

  TFFDefList = array of TFFDef;

function FFAllDefs: TFFDefList;
function FFDefByName(const Name: string): TFFDef;
function FFDefForEvent(const Event: string): TFFDef;

{ Checks a payload against its definition. Returns True and sets Err to '' when
  valid; otherwise Err holds the first problem. }
function FFCheckObject(const DefName: string; const Data: TJSONObject;
  out Err: string): Boolean;

{ Checks one event payload by event name. }
function FFCheckEvent(const Event: string; const Data: TJSONObject;
  out Err: string): Boolean;

implementation

var
  FDefs: TFFDefList;
  FReady: Boolean = False;

procedure SetField(var F: TFFField; const Name: string; Kind: TFFFieldKind);
begin
  F.Name := Name;
  F.Kind := Kind;
  F.Required := False;
  F.Nullable := False;
  F.MinItems := 0;
  F.MaxItems := 0;
  F.MinLen := 0;
  F.MaxLen := 0;
  F.MinVal := 0;
  F.MaxVal := 0;
  F.MinSet := False;
  F.MaxSet := False;
  F.ExclusiveMin := False;
  F.Pattern := FFPAT_NONE;
end;

function StringField(const Name: string; Req: Boolean = False;
  Nullable: Boolean = False; MaxLen: Integer = 0;
  const Values: string = ''; MinLen: Integer = 0): TFFField;
begin
  SetField(Result, Name, fkString);
  Result.Required := Req;
  Result.Nullable := Nullable;
  Result.MaxLen := MaxLen;
  Result.Values := Values;
  Result.MinLen := MinLen;
end;

function Text1To(const Name: string; const MaxLen: Integer): TFFField;
begin
  Result := StringField(Name, True);
  Result.MinLen := 1;
  Result.MaxLen := MaxLen;
end;

function NumberField(const Name: string; Req: Boolean = False;
  Nullable: Boolean = False; IntOnly: Boolean = False;
  const Min: Double = 0; MinSet: Boolean = False;
  const Max: Double = 0; MaxSet: Boolean = False;
  ExclusiveMin: Boolean = False): TFFField;
begin
  if IntOnly then
    SetField(Result, Name, fkInteger)
  else
    SetField(Result, Name, fkNumber);
  Result.Required := Req;
  Result.Nullable := Nullable;
  Result.MinVal := Min;
  Result.MinSet := MinSet;
  Result.MaxVal := Max;
  Result.MaxSet := MaxSet;
  Result.ExclusiveMin := ExclusiveMin;
end;

{ A sequence number the wire accepts as 0..2^32-1 (seq, frame_seq, display id). }
function SeqField(const Name: string; Req: Boolean = False): TFFField;
begin
  Result := NumberField(Name, Req, False, True, 0, True, FF_U32_MAX, True);
end;

{ A plain non-negative count (width, height, windows). }
function CountField(const Name: string; Req: Boolean = False): TFFField;
begin
  Result := NumberField(Name, Req, False, True, 0, True);
end;

function BoolField(const Name: string; Req: Boolean = False;
  Nullable: Boolean = False): TFFField;
begin
  SetField(Result, Name, fkBool);
  Result.Required := Req;
  Result.Nullable := Nullable;
end;

function ObjField(const Name: string; Req: Boolean = False;
  Nullable: Boolean = False; const Def: string = ''): TFFField;
begin
  SetField(Result, Name, fkObject);
  Result.Required := Req;
  Result.Nullable := Nullable;
  Result.Def := Def;
end;

function ArrField(const Name: string; Req: Boolean = False;
  Elem: TFFArrayKind = akString; const Def: string = '';
  MinItems: Integer = 0; MaxItems: Integer = 0;
  const Values: string = ''): TFFField;
begin
  SetField(Result, Name, fkArray);
  Result.Required := Req;
  Result.Elem := Elem;
  Result.Def := Def;
  Result.MinItems := MinItems;
  Result.MaxItems := MaxItems;
  Result.Values := Values;
end;

function IdField(const Name: string; Req: Boolean = False): TFFField;
begin
  SetField(Result, Name, fkIdOrString);
  Result.Required := Req;
end;

function NotesField(const Name: string): TFFField;
begin
  SetField(Result, Name, fkStringOrStringArray);
end;

function PatternField(const Name: string; Pattern: Integer): TFFField;
begin
  Result := StringField(Name);
  Result.Pattern := Pattern;
end;

function ModeValues: string;
begin
  Result := 'dry-run,background,drive,guide';
end;

function CapabilityValues: string;
begin
  Result := 'ax.query,ax.elements,live,voice.out,draw,draw.visible,routines';
end;

procedure Add(const Name, Events: string; const Fields: array of TFFField);
var
  D: TFFDef;
  I: Integer;
begin
  D.Name := Name;
  D.Events := Events;
  SetLength(D.Fields, Length(Fields));
  for I := 0 to High(Fields) do
    D.Fields[I] := Fields[I];
  SetLength(FDefs, Length(FDefs) + 1);
  FDefs[High(FDefs)] := D;
end;

procedure BuildDefs;
begin
  Add('Empty', 'input.audio.end,live.stop', [
  ]);

  Add('Display', '', [
    SeqField('id', True),
    NumberField('width_pt', True, False, False, 0, True),
    NumberField('height_pt', True, False, False, 0, True),
    NumberField('scale', True, False, False, 0, True, 0, False, True),
    ArrField('origin', True, akNumber, '', 2, 2)
  ]);

  Add('SessionCreate', 'session.create', [
    StringField('client', False, False, 128),
    ArrField('displays', False, akObject, 'Display'),
    ArrField('modes', True, akString, '', 1, 4, ModeValues),
    StringField('mode', True, False, 0, ModeValues),
    StringField('input_backend', False, False, 64),
    StringField('target_app', False, True, 256),
    ArrField('capabilities', False, akString, '', 0, 16, CapabilityValues),
    BoolField('drive_consent'),
    StringField('capture', False, False, 0, 'screen,app'),
    BoolField('confirmations'),
    StringField('platform', False, False, 0, 'macos,windows,linux'),
    BoolField('app_notes'),
    PatternField('owner_nonce', FFPAT_NONCE),
    PatternField('owner_proof', FFPAT_HEX64)
  ]);

  Add('InputTextAppend', 'input.text.append', [
    StringField('text', True),
    BoolField('routine_only'),
    BoolField('replay'),
    BoolField('spoken')
  ]);

  Add('CommandResult', '', [
    StringField('cmd_id', True, False, FF_MAX_CMD_ID_LEN),
    BoolField('ok', True),
    NumberField('at', True),
    StringField('error'),
    ObjField('observed')
  ]);

  Add('CommandResults', 'computer.command.results', [
    ArrField('results', True, akObject, 'CommandResult')
  ]);

  Add('InputNack', 'computer.input.nack', [
    StringField('scope', True, False, 0, 'user-input,escape,permission'),
    ArrField('cmd_ids', True),
    ArrField('released', True)
  ]);

  Add('TaskAction', 'task.activate,task.dismiss,task.finish', [
    IdField('task_id', True)
  ]);

  Add('ConfirmReply', 'confirm.reply', [
    StringField('confirm_id', True),
    BoolField('approved', True)
  ]);

  Add('Pointer', '', [
    NumberField('x', True),
    NumberField('y', True)
  ]);

  Add('AxFocus', '', [
    StringField('role', True),
    StringField('title', True),
    StringField('context'),
    StringField('after_cmd')
  ]);

  Add('ClientState', 'client.state', [
    ArrField('held', True),
    StringField('frontmost_app', False, True),
    StringField('frontmost_bundle', False, True, 255),
    ObjField('pointer', True, False, 'Pointer'),
    BoolField('drive_consent'),
    ObjField('ax_focus', False, False, 'AxFocus'),
    StringField('frames_held', False, False, 200),
    NumberField('frames_held_since')
  ]);

  Add('FrameMeta', 'media.frame.meta', [
    SeqField('seq', True),
    CountField('width'),
    CountField('height'),
    NumberField('display', False, False, True, 0, True, FF_U32_MAX, True),
    NumberField('scale'),
    ArrField('changed_rect', False, akInteger, '', 0, 4),
    ArrField('region', False, akNumber, '', 4, 4),
    CountField('windows'),
    NumberField('captured')
  ]);

  Add('LiveStart', 'live.start', [
    StringField('provider', False, True),
    BoolField('speak', False, True)
  ]);

  Add('AXElement', '', [
    NumberField('n', False, False, True, 1, True),
    StringField('role', True),
    StringField('title'),
    StringField('label'),
    StringField('placeholder'),
    StringField('id'),
    StringField('value'),
    BoolField('enabled'),
    StringField('help'),
    StringField('ancestor'),
    StringField('dialog'),
    StringField('layer', False, False, 0, 'menu,popover,sheet,dialog'),
    CountField('x', True),
    CountField('y', True),
    CountField('w', True),
    CountField('h', True)
  ]);

  Add('AXResult', 'ax.result', [
    StringField('query_id', True),
    StringField('app', False, True),
    ArrField('elements', True, akObject, 'AXElement'),
    ArrField('windows', False, akInteger, '', 4, 4),
    ArrField('frame', False, akInteger, '', 2, 2)
  ]);

  Add('AXElements', 'ax.elements', [
    StringField('table', True),
    SeqField('frame_seq', True),
    ArrField('frame', True, akInteger, '', 2, 2),
    ArrField('elements', False, akObject, 'AXElement', 0, 150),
    BoolField('truncated'),
    BoolField('unchanged')
  ]);

  Add('MemorySet', 'memory.set', [
    StringField('text', True, False, 2000)
  ]);

  Add('AnswerInsert', 'answer.insert', [
    Text1To('text', 2000)
  ]);

  Add('DrawEvent', 'draw.event', [
    StringField('kind', True, False, 0, 'cleared,dismissed,moved,paused,resumed'),
    ArrField('ids', False, akString, '', 0, 32),
    StringField('by', False, False, 0, 'user,client')
  ]);

  Add('RoutineStep', '', [
    StringField('action', True, False, 0, 'press,focus,type,plan'),
    StringField('role', False, False, 64, '', 1),
    StringField('label', False, False, 200, '', 1),
    NumberField('word', False, False, True, 1, True, 512, True)
  ]);

  Add('RoutinePlan', '', [
    Text1To('request', 512),
    Text1To('target', 256),
    ArrField('steps', True, akObject, 'RoutineStep', 1, 40)
  ]);

  Add('Routine', '', [
    Text1To('name', 80),
    ObjField('plan', True, False, 'RoutinePlan')
  ]);

  Add('RoutinesSet', 'routines.set', [
    ArrField('routines', True, akObject, 'Routine', 0, 32)
  ]);

  Add('PointTarget', '', [
    NumberField('x', True),
    NumberField('y', True),
    SeqField('display')
  ]);

  Add('ElementRef', '', [
    StringField('table', True),
    NumberField('n', True, False, True, 1, True)
  ]);

  Add('ImageData', '', [
    StringField('png', True),
    NumberField('width', False, False, True, 1, True),
    NumberField('height', False, False, True, 1, True)
  ]);

  Add('WireCommand', '', [
    StringField('cmd_id', True),
    StringField('line', True),
    SeqField('seq'),
    SeqField('frame_seq'),
    StringField('mode', False, False, 0, ModeValues),
    ObjField('target', False, False, 'PointTarget'),
    ObjField('element', False, False, 'ElementRef'),
    BoolField('ax_only'),
    ObjField('image', False, False, 'ImageData')
  ]);

  Add('Commands', 'computer.commands', [
    ArrField('cmds', True, akObject, 'WireCommand'),
    StringField('turn'),
    SeqField('frame_seq')
  ]);

  Add('SessionCreated', 'session.created', [
    StringField('session', True),
    StringField('brain', True),
    StringField('provider', False, True),
    StringField('decider', False, True),
    StringField('stt', False, True),
    BoolField('routines'),
    BoolField('voice_local'),
    PatternField('owner_proof', FFPAT_HEX64)
  ]);

  Add('LabelUpdated', 'computer.label.updated', [
    StringField('label', True),
    StringField('detail')
  ]);

  Add('SafetyEvent', 'computer.safety.started,computer.safety.finished', [
    StringField('cmd_id', True),
    NumberField('risk', False, True),
    StringField('outcome', False, False, 0, 'allow,confirm,block'),
    StringField('reason', False, True),
    ObjField('target', False, False, 'PointTarget'),
    SeqField('frame_seq'),
    BoolField('withdrawn')
  ]);

  Add('ConfirmRequest', 'confirm.request', [
    StringField('confirm_id', True),
    StringField('cmd_id', False, True),
    StringField('summary', True),
    NumberField('countdown_s', True)
  ]);

  Add('InkDraw', 'ink.draw', [
    StringField('shape', True, False, 0, 'circle,rect,arrow,line,text,clear'),
    ObjField('params', True),
    StringField('color'),
    SeqField('ttl_ms')
  ]);

  Add('Say', 'say', [
    StringField('text', True)
  ]);

  Add('TaskUpdated', 'task.updated', [
    IdField('task_id', True),
    StringField('state', True, False, 0, 'active,queued,done,stopped'),
    StringField('title', True),
    NotesField('notes'),
    ObjField('routine', False, False, 'RoutinePlan'),
    StringField('origin', False, False, 0, 'user,model')
  ]);

  Add('ClockReport', 'clock.report', [
    StringField('cmd_id', True),
    NumberField('obs', False, True),
    NumberField('net', False, True),
    NumberField('inf', False, True),
    NumberField('line', False, True),
    NumberField('disp', False, True),
    NumberField('app', False, True),
    NumberField('fb', False, True)
  ]);

  Add('Error', 'error', [
    StringField('code', True),
    StringField('message', True),
    BoolField('speech_fallback')
  ]);

  Add('LiveState', 'live.state', [
    BoolField('on', True),
    StringField('provider', False, True),
    NumberField('fps', False, True),
    CountField('audio_rate'),
    StringField('error')
  ]);

  Add('LiveTranscript', 'live.transcript', [
    StringField('role', True, False, 0, 'user,agent'),
    StringField('text', True),
    BoolField('final')
  ]);

  Add('LiveActivity', 'live.activity', [
    StringField('who', True, False, 0, 'user,agent'),
    BoolField('active', True),
    BoolField('interrupted')
  ]);

  Add('AXQuery', 'ax.query', [
    StringField('query_id', True),
    StringField('app', False, True)
  ]);
end;

function FFAllDefs: TFFDefList;
begin
  if not FReady then
  begin
    FReady := True;
    BuildDefs;
  end;
  Result := FDefs;
end;

function FFDefByName(const Name: string): TFFDef;
var
  D: TFFDef;
begin
  for D in FFAllDefs do
    if D.Name = Name then
      Exit(D);
  Result.Name := '';
  SetLength(Result.Fields, 0);
end;

function FFDefForEvent(const Event: string): TFFDef;
var
  D: TFFDef;
  Names: TArray<string>;
  I: Integer;
begin
  for D in FFAllDefs do
    if D.Events <> '' then
    begin
      Names := D.Events.Split([',']);
      for I := 0 to High(Names) do
        if Names[I] = Event then
          Exit(D);
    end;
  Result.Name := '';
  SetLength(Result.Fields, 0);
end;

function JsonIsString(const V: TJSONValue): Boolean;
begin
  { TJSONNumber derives from TJSONString, so a number would pass "is TJSONString". }
  Result := (V is TJSONString) and not (V is TJSONNumber);
end;

function CheckPattern(const S: string; Pattern: Integer): Boolean;
var
  I, Count: Integer;
  C: Char;
begin
  Count := Length(S);
  case Pattern of
    FFPAT_NONCE:
      if (Count < 32) or (Count > 128) then
        Exit(False);
    FFPAT_HEX64:
      if Count <> 64 then
        Exit(False);
  else
    Exit(True);
  end;
  for I := 1 to Count do
  begin
    C := S[I];
    case Pattern of
      FFPAT_NONCE:
        if not CharInSet(C, ['A'..'Z', 'a'..'z', '0'..'9']) then
          Exit(False);
      FFPAT_HEX64:
        if not CharInSet(C, ['0'..'9', 'a'..'f']) then
          Exit(False);
    end;
  end;
  Result := True;
end;

function CheckObjectDepth(const DefName: string; const Data: TJSONObject;
  Depth: Integer; out Err: string): Boolean; forward;

function CheckEnum(const Allowed, Value: string): Boolean;
var
  Names: TArray<string>;
  I: Integer;
begin
  if Allowed = '' then
    Exit(True);
  Names := Allowed.Split([',']);
  for I := 0 to High(Names) do
    if Names[I] = Value then
      Exit(True);
  Result := False;
end;

function CheckField(const Path: string; const F: TFFField;
  const Pair: TJSONPair; Depth: Integer; out Err: string): Boolean;
  procedure Fail(const Msg: string);
  begin
    if Err = '' then
    begin
      if Path <> '' then
        Err := Msg + ': ' + Path
      else
        Err := Msg + ': ' + F.Name;
    end;
  end;
var
  Body: TJSONValue;
  Arr: TJSONArray;
  Item: TJSONValue;
  Num: Double;
  Sub: string;
begin
  Result := False;
  Err := '';
  Body := Pair.JsonValue;

  if Body is TJSONNull then
  begin
    if F.Nullable then
      Exit(True);
    Fail('null is not allowed');
    Exit;
  end;

  case F.Kind of
    fkString:
      begin
        if not JsonIsString(Body) then
        begin
          Fail('must be a string');
          Exit;
        end;
        Sub := (Body as TJSONString).Value;
        if (F.MaxLen > 0) and (Length(Sub) > F.MaxLen) then
        begin
          Fail('must be at most ' + IntToStr(F.MaxLen) + ' characters');
          Exit;
        end;
        if (F.MinLen > 0) and (Length(Sub) < F.MinLen) then
        begin
          Fail('must be at least ' + IntToStr(F.MinLen) + ' characters');
          Exit;
        end;
        if (F.Pattern <> FFPAT_NONE) and not CheckPattern(Sub, F.Pattern) then
        begin
          Fail('has the wrong shape');
          Exit;
        end;
        if not CheckEnum(F.Values, Sub) then
        begin
          Fail('must be one of ' + F.Values);
          Exit;
        end;
      end;

    fkNumber, fkInteger:
      begin
        if not (Body is TJSONNumber) then
        begin
          Fail('must be a number');
          Exit;
        end;
        Num := (Body as TJSONNumber).AsDouble;
        if (F.Kind = fkInteger) and (Num <> Trunc(Num)) then
        begin
          Fail('must be an integer');
          Exit;
        end;
        if F.ExclusiveMin then
        begin
          if Num <= F.MinVal then
          begin
            Fail('must be greater than ' + FloatToStr(F.MinVal));
            Exit;
          end;
        end
        else
        begin
          if F.MinSet and (Num < F.MinVal) then
          begin
            Fail('must be at least ' + FloatToStr(F.MinVal));
            Exit;
          end;
          if F.MaxSet and (Num > F.MaxVal) then
          begin
            Fail('must be at most ' + FloatToStr(F.MaxVal));
            Exit;
          end;
        end;
      end;

    fkBool:
      if not (Body is TJSONBool) then
      begin
        Fail('must be a boolean');
        Exit;
      end;

    fkIdOrString:
      if not (JsonIsString(Body) or (Body is TJSONNumber)) then
      begin
        Fail('must be a string or a number');
        Exit;
      end;

    fkStringOrStringArray:
      if JsonIsString(Body) then
        Exit(True)
      else if Body is TJSONArray then
      begin
        for Item in TJSONArray(Body) do
          if not JsonIsString(Item) then
          begin
            Fail('its items must be strings');
            Exit;
          end;
        Exit(True);
      end
      else
      begin
        Fail('must be a string or an array of strings');
        Exit;
      end;

    fkObject:
      begin
        if not (Body is TJSONObject) then
        begin
          Fail('must be an object');
          Exit;
        end;
        if (F.Def <> '') and (Depth >= FF_MAX_DEPTH) then
        begin
          Fail('nests too deep');
          Exit;
        end;
        if (F.Def <> '') and
          not CheckObjectDepth(F.Def, TJSONObject(Body), Depth + 1, Err) then
          Exit;
      end;

    fkArray:
      begin
        if not (Body is TJSONArray) then
        begin
          Fail('must be an array');
          Exit;
        end;
        Arr := TJSONArray(Body);
        if (F.MinItems > 0) and (Arr.Count < F.MinItems) then
        begin
          Fail('needs at least ' + IntToStr(F.MinItems) + ' items');
          Exit;
        end;
        if (F.MaxItems > 0) and (Arr.Count > F.MaxItems) then
        begin
          Fail('takes at most ' + IntToStr(F.MaxItems) + ' items');
          Exit;
        end;
        for Item in Arr do
        begin
          case F.Elem of
            akString:
              if not JsonIsString(Item) then
              begin
                Fail('items must be strings');
                Exit;
              end
              else if not CheckEnum(F.Values, (Item as TJSONString).Value) then
              begin
                Fail('items must be one of ' + F.Values);
                Exit;
              end;
            akNumber:
              if not (Item is TJSONNumber) then
              begin
                Fail('items must be numbers');
                Exit;
              end;
            akInteger:
              if not (Item is TJSONNumber) then
              begin
                Fail('items must be numbers');
                Exit;
              end
              else if (Item as TJSONNumber).AsDouble <>
                Trunc((Item as TJSONNumber).AsDouble) then
              begin
                Fail('items must be integers');
                Exit;
              end;
            akBool:
              if not (Item is TJSONBool) then
              begin
                Fail('items must be booleans');
                Exit;
              end;
            akObject:
              if not (Item is TJSONObject) then
              begin
                Fail('items must be objects');
                Exit;
              end
              else if (F.Def <> '') and (Depth >= FF_MAX_DEPTH) then
              begin
                Fail('nests too deep');
                Exit;
              end
              else if (F.Def <> '') and
                not CheckObjectDepth(F.Def, TJSONObject(Item), Depth + 1, Err) then
                Exit;
          end;
        end;
      end;
  end;
  Result := True;
end;

function CheckObjectDepth(const DefName: string; const Data: TJSONObject;
  Depth: Integer; out Err: string): Boolean;
var
  Def: TFFDef;
  Known: TStringList;
  I: Integer;
  P: TJSONPair;
  Pair: TJSONPair;
  ItemErr: string;
begin
  Err := '';
  if Data = nil then
  begin
    Err := 'the payload is missing';
    Exit(False);
  end;
  if Depth > FF_MAX_DEPTH then
  begin
    Err := 'the payload nests too deep';
    Exit(False);
  end;

  Def := FFDefByName(DefName);
  if Def.Name = '' then
  begin
    Err := 'unknown definition: ' + DefName;
    Exit(False);
  end;

  Known := TStringList.Create;
  try
    Known.CaseSensitive := True;
    Known.StrictDelimiter := True;
    for I := 0 to High(Def.Fields) do
      Known.Add(Def.Fields[I].Name);

    for I := 0 to High(Def.Fields) do
    begin
      Pair := nil;
      for P in Data do
        if P.JsonString.Value = Def.Fields[I].Name then
        begin
          Pair := P;
          Break;
        end;
      if Pair = nil then
      begin
        if Def.Fields[I].Required then
        begin
          Err := 'missing required field: ' + Def.Fields[I].Name;
          Exit(False);
        end;
        Continue;
      end;
      if not CheckField('', Def.Fields[I], Pair, Depth, ItemErr) then
      begin
        Err := ItemErr;
        Exit(False);
      end;
    end;

    for Pair in Data do
      if Known.IndexOf(Pair.JsonString.Value) < 0 then
      begin
        Err := 'unknown field: ' + Pair.JsonString.Value +
          ' (' + DefName + ')';
        Exit(False);
      end;
  finally
    Known.Free;
  end;
  Result := True;
end;

function FFCheckObject(const DefName: string; const Data: TJSONObject;
  out Err: string): Boolean;
begin
  Result := CheckObjectDepth(DefName, Data, 1, Err);
end;

function FFCheckEvent(const Event: string; const Data: TJSONObject;
  out Err: string): Boolean;
begin
  if not IsKnownEvent(Event) then
  begin
    Err := 'unknown event: ' + Event;
    Exit(False);
  end;
  Result := FFCheckObject(FFDefForEvent(Event).Name, Data, Err);
end;

end.