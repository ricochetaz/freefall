unit Freefall.Protocol.Json;

{ Thin, strict wrappers over System.Json.

  The protocol rejects unknown fields (additionalProperties: false) and the
  brain may send fields as string, number, bool or null. Reading a field with
  the wrong type must not raise EAbstractError or silently coerce: every helper
  below reports what it found and leaves the caller in control. Notes:

  - TJSONNumber derives from TJSONString, so a number would answer "is a
    string"; the readers here check the class explicitly.
  - Numbers are written with TJSONNumber (shortest round-trip) so a value
    never comes back different from the one sent.
  - TJSONObject.Pairs is an indexed property; iteration goes through the
    object's enumerator ("for P in Obj do").
}

interface

uses
  System.Classes, System.SysUtils, System.Generics.Collections, System.Json;

type
  EFFJson = class(Exception);

function FFPair(const Obj: TJSONObject; const Name: string): TJSONPair;
function FFHas(const Obj: TJSONObject; const Name: string): Boolean;
function FFKeys(const Obj: TJSONObject): TArray<string>;

function FFReadString(const Obj: TJSONObject; const Name: string;
  out S: string): Boolean;
function FFReadNumber(const Obj: TJSONObject; const Name: string;
  out V: Double): Boolean;
function FFReadInt(const Obj: TJSONObject; const Name: string;
  out V: Int64): Boolean;
function FFReadBool(const Obj: TJSONObject; const Name: string;
  out V: Boolean): Boolean;
function FFReadObject(const Obj: TJSONObject; const Name: string;
  out Sub: TJSONObject): Boolean;
function FFReadArray(const Obj: TJSONObject; const Name: string;
  out Arr: TJSONArray): Boolean;
function FFReadIdOrString(const Obj: TJSONObject; const Name: string;
  out S: string; out V: Int64): Boolean;

procedure FFWriteString(const Obj: TJSONObject; const Name: string;
  const S: string);
procedure FFWriteStringOrNull(const Obj: TJSONObject; const Name: string;
  const S: string; AIsNull: Boolean);
procedure FFWriteNumber(const Obj: TJSONObject; const Name: string;
  V: Double);
procedure FFWriteInt(const Obj: TJSONObject; const Name: string; V: Int64);
procedure FFWriteBool(const Obj: TJSONObject; const Name: string;
  V: Boolean);
procedure FFWriteObject(const Obj: TJSONObject; const Name: string;
  const Sub: TJSONObject);
procedure FFWriteArray(const Obj: TJSONObject; const Name: string;
  const Arr: TJSONArray);

function FFNumber(V: Double): TJSONNumber; overload;
function FFNumber(V: Int64): TJSONNumber; overload;

function FFStringArray(const Names: array of string): TJSONArray;

function FFParseObject(const Text: string): TJSONObject;
function FFCompact(const Value: TJSONValue): string;

implementation

function FFPair(const Obj: TJSONObject; const Name: string): TJSONPair;
var
  P: TJSONPair;
begin
  Result := nil;
  if Obj = nil then
    Exit;
  for P in Obj do
    if P.JsonString.Value = Name then
      Exit(P);
end;

function FFHas(const Obj: TJSONObject; const Name: string): Boolean;
begin
  Result := FFPair(Obj, Name) <> nil;
end;

function FFKeys(const Obj: TJSONObject): TArray<string>;
var
  P: TJSONPair;
begin
  SetLength(Result, 0);
  if Obj = nil then
    Exit;
  for P in Obj do
  begin
    SetLength(Result, Length(Result) + 1);
    Result[High(Result)] := P.JsonString.Value;
  end;
end;

function FFReadString(const Obj: TJSONObject; const Name: string;
  out S: string): Boolean;
var
  P: TJSONPair;
begin
  S := '';
  P := FFPair(Obj, Name);
  Result := (P <> nil) and (P.JsonValue is TJSONString) and
    not (P.JsonValue is TJSONNumber);
  if Result then
    S := (P.JsonValue as TJSONString).Value;
end;

function FFReadNumber(const Obj: TJSONObject; const Name: string;
  out V: Double): Boolean;
var
  P: TJSONPair;
begin
  V := 0;
  P := FFPair(Obj, Name);
  Result := (P <> nil) and (P.JsonValue is TJSONNumber);
  if Result then
    V := (P.JsonValue as TJSONNumber).AsDouble;
end;

function FFReadInt(const Obj: TJSONObject; const Name: string;
  out V: Int64): Boolean;
var
  D: Double;
begin
  V := 0;
  Result := FFReadNumber(Obj, Name, D);
  if Result then
    V := Round(D);
end;

function FFReadBool(const Obj: TJSONObject; const Name: string;
  out V: Boolean): Boolean;
var
  P: TJSONPair;
begin
  V := False;
  P := FFPair(Obj, Name);
  Result := (P <> nil) and (P.JsonValue is TJSONBool);
  if Result then
    V := (P.JsonValue as TJSONBool).AsBoolean;
end;

function FFReadObject(const Obj: TJSONObject; const Name: string;
  out Sub: TJSONObject): Boolean;
var
  P: TJSONPair;
begin
  Sub := nil;
  P := FFPair(Obj, Name);
  Result := (P <> nil) and (P.JsonValue is TJSONObject);
  if Result then
    Sub := TJSONObject(P.JsonValue);
end;

function FFReadArray(const Obj: TJSONObject; const Name: string;
  out Arr: TJSONArray): Boolean;
var
  P: TJSONPair;
begin
  Arr := nil;
  P := FFPair(Obj, Name);
  Result := (P <> nil) and (P.JsonValue is TJSONArray);
  if Result then
    Arr := TJSONArray(P.JsonValue);
end;

{ task_id is allowed to be a number or a string; the caller learns which came
  back through AIsNumber. }
function FFReadIdOrString(const Obj: TJSONObject; const Name: string;
  out S: string; out V: Int64): Boolean;
var
  P: TJSONPair;
begin
  S := '';
  V := 0;
  P := FFPair(Obj, Name);
  if P = nil then
    Exit(False);
  if P.JsonValue is TJSONNumber then
  begin
    V := Round((P.JsonValue as TJSONNumber).AsDouble);
    S := IntToStr(V);
    Exit(True);
  end;
  if (P.JsonValue is TJSONString) and not (P.JsonValue is TJSONNumber) then
  begin
    S := (P.JsonValue as TJSONString).Value;
    Exit(True);
  end;
  Result := False;
end;

procedure FFWriteString(const Obj: TJSONObject; const Name: string;
  const S: string);
var
  Old: TJSONPair;
begin
  Old := Obj.RemovePair(Name);
  if Old <> nil then
    Old.Free;
  Obj.AddPair(Name, S);
end;

procedure FFWriteStringOrNull(const Obj: TJSONObject; const Name: string;
  const S: string; AIsNull: Boolean);
var
  Old: TJSONPair;
begin
  Old := Obj.RemovePair(Name);
  if Old <> nil then
    Old.Free;
  if AIsNull then
    Obj.AddPair(TJSONPair.Create(Name, TJSONNull.Create))
  else
    Obj.AddPair(Name, S);
end;

procedure FFWriteNumber(const Obj: TJSONObject; const Name: string; V: Double);
var
  Old: TJSONPair;
begin
  Old := Obj.RemovePair(Name);
  if Old <> nil then
    Old.Free;
  Obj.AddPair(Name, V);
end;

procedure FFWriteInt(const Obj: TJSONObject; const Name: string; V: Int64);
var
  Old: TJSONPair;
begin
  Old := Obj.RemovePair(Name);
  if Old <> nil then
    Old.Free;
  Obj.AddPair(Name, V);
end;

procedure FFWriteBool(const Obj: TJSONObject; const Name: string;
  V: Boolean);
var
  Old: TJSONPair;
begin
  Old := Obj.RemovePair(Name);
  if Old <> nil then
    Old.Free;
  Obj.AddPair(Name, V);
end;

procedure FFWriteObject(const Obj: TJSONObject; const Name: string;
  const Sub: TJSONObject);
var
  Old: TJSONPair;
begin
  Old := Obj.RemovePair(Name);
  if Old <> nil then
    Old.Free;
  Obj.AddPair(TJSONPair.Create(Name, Sub.Clone as TJSONObject));
end;

procedure FFWriteArray(const Obj: TJSONObject; const Name: string;
  const Arr: TJSONArray);
var
  Old: TJSONPair;
begin
  Old := Obj.RemovePair(Name);
  if Old <> nil then
    Old.Free;
  Obj.AddPair(TJSONPair.Create(Name, Arr.Clone as TJSONArray));
end;

function FFNumber(V: Double): TJSONNumber;
begin
  Result := TJSONNumber.Create(V);
end;

function FFNumber(V: Int64): TJSONNumber;
begin
  Result := TJSONNumber.Create(V);
end;

function FFStringArray(const Names: array of string): TJSONArray;
var
  I: Integer;
begin
  Result := TJSONArray.Create;
  for I := Low(Names) to High(Names) do
    Result.AddElement(TJSONString.Create(Names[I]));
end;

function FFParseObject(const Text: string): TJSONObject;
var
  Root: TJSONValue;
begin
  { The string overload encodes as UTF-8 internally; UseBool so true/false
    parse as TJSONBool, RaiseExc off so bad input returns nil. }
  Root := TJSONValue.ParseJSONValue(Text, True, False);
  try
    if (Root = nil) or not (Root is TJSONObject) then
      raise EFFJson.Create('not a JSON object');
    Result := TJSONObject(Root);
    Root := nil;
  finally
    Root.Free;
  end;
end;

function FFCompact(const Value: TJSONValue): string;
begin
  Result := Value.ToString;
end;

end.
