unit Test.Schema;

interface

uses
  DUnitX.TestFramework;

type
  [TestFixture]
  TSchemaTests = class
  public
    [Test] procedure DefForEventLookup;
    [Test] procedure UnknownEventLookupIsEmpty;
    [Test] procedure EmptyEventAcceptsEmptyData;
    [Test] procedure UnknownFieldIsRejected;
    [Test] procedure MissingRequiredFieldIsRejected;
    [Test] procedure UnknownEventTypeIsRejected;
    [Test] procedure AbsentOptionalFieldsAreAccepted;
    [Test] procedure DisplayScaleMustBeGreaterThanZero;
    [Test] procedure SpeechFallbackFlagIsAcceptedOnError;
    [Test] procedure SpokenFlagIsAcceptedOnTextInput;
  end;

implementation

uses
  System.SysUtils, System.Json, Freefall.Protocol.Schema;

procedure TSchemaTests.DefForEventLookup;
begin
  Assert.AreEqual('SessionCreate', FFDefForEvent('session.create').Name);
  Assert.AreEqual('Empty', FFDefForEvent('live.stop').Name);
  Assert.AreEqual('Empty', FFDefForEvent('input.audio.end').Name);
end;

procedure TSchemaTests.UnknownEventLookupIsEmpty;
var
  D: TFFDef;
begin
  D := FFDefForEvent('no.such.event');
  Assert.AreEqual('', D.Name);
  Assert.IsTrue(Length(D.Fields) = 0);
end;

procedure TSchemaTests.EmptyEventAcceptsEmptyData;
var
  Data: TJSONObject;
  Err: string;
begin
  Data := TJSONObject.Create;
  try
    Assert.IsTrue(FFCheckEvent('input.audio.end', Data, Err));
    Assert.AreEqual('', Err);
  finally
    Data.Free;
  end;
end;

procedure TSchemaTests.UnknownFieldIsRejected;
var
  Data: TJSONObject;
  Err: string;
begin
  Data := TJSONObject.Create;
  try
    Data.AddPair('nonsense', 'x');
    Assert.IsFalse(FFCheckEvent('input.audio.end', Data, Err));
    Assert.IsTrue(Err <> '');
  finally
    Data.Free;
  end;
end;

procedure TSchemaTests.MissingRequiredFieldIsRejected;
var
  Data: TJSONObject;
  Err: string;
begin
  Data := TJSONObject.Create;
  try
    { session.create requires 'modes' and a known mode value. }
    Assert.IsFalse(FFCheckEvent('session.create', Data, Err));
    Assert.IsTrue(Err <> '');
  finally
    Data.Free;
  end;
end;

procedure TSchemaTests.UnknownEventTypeIsRejected;
var
  Data: TJSONObject;
  Err: string;
begin
  Data := TJSONObject.Create;
  try
    Assert.IsFalse(FFCheckEvent('no.such.event', Data, Err));
    Assert.IsTrue(Err <> '');
  finally
    Data.Free;
  end;
end;

{ Regression: a field lookup for a name that is absent used to leave the
  collection's last pair in the search variable, so the absent field got
  validated against the wrong value ("must be a boolean: routine_only").
  Optional fields that are not present must simply be skipped. }
procedure TSchemaTests.AbsentOptionalFieldsAreAccepted;
var
  Data: TJSONObject;
  Cred: TJSONObject;
  Err: string;
begin
  Data := TJSONObject.Create;
  try
    Data.AddPair('text', TJSONString.Create('hello'));
    Assert.IsTrue(FFCheckEvent('input.text.append', Data, Err));
    Assert.AreEqual('', Err);
  finally
    Data.Free;
  end;

  Cred := TJSONObject.Create;
  try
    Cred.AddPair('cmd_id', TJSONString.Create('c-1'));
    Cred.AddPair('ok', TJSONBool.Create(True));
    Cred.AddPair('at', TJSONNumber.Create(3));
    Assert.IsTrue(FFCheckObject('CommandResult', Cred, Err));
    Assert.AreEqual('', Err);
  finally
    Cred.Free;
  end;
end;

{ The protocol says scale: exclusiveMinimum 0, so scale = 1 is valid and
  scale = 0 is not. }
procedure TSchemaTests.DisplayScaleMustBeGreaterThanZero;
var
  Disp: TJSONObject;
  Disp2: TJSONObject;
  Orig: TJSONArray;
  Orig2: TJSONArray;
  Err: string;
begin
  Orig := TJSONArray.Create;
  Orig.AddElement(TJSONNumber.Create(0));
  Orig.AddElement(TJSONNumber.Create(0));
  Disp := TJSONObject.Create;
  Disp.AddPair('id', TJSONNumber.Create(1));
  Disp.AddPair('width_pt', TJSONNumber.Create(1280));
  Disp.AddPair('height_pt', TJSONNumber.Create(800));
  Disp.AddPair(TJSONPair.Create('scale', TJSONNumber.Create(1)));
  Disp.AddPair(TJSONPair.Create('origin', Orig));
  try
    Assert.IsTrue(FFCheckObject('Display', Disp, Err));
    Assert.AreEqual('', Err);
  finally
    Disp.Free;
  end;

  Orig2 := TJSONArray.Create;
  Orig2.AddElement(TJSONNumber.Create(0));
  Orig2.AddElement(TJSONNumber.Create(0));
  Disp2 := TJSONObject.Create;
  Disp2.AddPair('id', TJSONNumber.Create(1));
  Disp2.AddPair('width_pt', TJSONNumber.Create(1280));
  Disp2.AddPair('height_pt', TJSONNumber.Create(800));
  Disp2.AddPair(TJSONPair.Create('scale', TJSONNumber.Create(0)));
  Disp2.AddPair(TJSONPair.Create('origin', Orig2));
  try
    Assert.IsFalse(FFCheckObject('Display', Disp2, Err));
    Assert.IsTrue(Err <> '');
  finally
    Disp2.Free;
  end;
end;

{ Protocol lockstep: an error frame may carry speech_fallback (optional
  bool) - strict validation must accept it, not reject the frame. }
procedure TSchemaTests.SpeechFallbackFlagIsAcceptedOnError;
var
  Data: TJSONObject;
  Err: string;
begin
  Data := TJSONObject.Create;
  try
    Data.AddPair('code', TJSONString.Create('audio'));
    Data.AddPair('message', TJSONString.Create('No key for OpenAI speech.'));
    Data.AddPair('speech_fallback', TJSONBool.Create(True));
    Assert.IsTrue(FFCheckObject('Error', Data, Err));
    Assert.AreEqual('', Err);
  finally
    Data.Free;
  end;
end;

{ Protocol lockstep: text input may carry spoken - the client transcribed a
  push-to-talk on device after the brain answered error speech_fallback. }
procedure TSchemaTests.SpokenFlagIsAcceptedOnTextInput;
var
  Data: TJSONObject;
  Err: string;
begin
  Data := TJSONObject.Create;
  try
    Data.AddPair('text', TJSONString.Create('open safari'));
    Data.AddPair('spoken', TJSONBool.Create(True));
    Assert.IsTrue(FFCheckEvent('input.text.append', Data, Err));
    Assert.AreEqual('', Err);
  finally
    Data.Free;
  end;
end;

end.