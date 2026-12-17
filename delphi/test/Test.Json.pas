unit Test.Json;

interface

uses
  DUnitX.TestFramework;

type
  [TestFixture]
  TJsonTests = class
  public
    [Test] procedure WriteReadRoundTrip;
    [Test] procedure CompactThenParseRoundTrip;
    [Test] procedure HasAndKeys;
    [Test] procedure ReadIdOrStringBothForms;
    [Test] procedure NumberRoundTripStaysNumeric;
  end;

implementation

uses
  System.SysUtils, System.Json, Freefall.Protocol.Json;

procedure TJsonTests.WriteReadRoundTrip;
var
  Obj: TJSONObject;
  S: string;
  D: Double;
  I: Int64;
  B: Boolean;
begin
  Obj := TJSONObject.Create;
  try
    FFWriteString(Obj, 'name', 'hello');
    FFWriteNumber(Obj, 'temp', 2.5);
    FFWriteInt(Obj, 'count', 7);
    FFWriteBool(Obj, 'flag', True);

    Assert.IsTrue(FFReadString(Obj, 'name', S) and (S = 'hello'));
    Assert.IsTrue(FFReadNumber(Obj, 'temp', D));
    Assert.IsTrue(D = 2.5);
    Assert.IsTrue(FFReadInt(Obj, 'count', I) and (I = 7));
    Assert.IsTrue(FFReadBool(Obj, 'flag', B) and B);
  finally
    Obj.Free;
  end;
end;

procedure TJsonTests.CompactThenParseRoundTrip;
var
  Obj, Back: TJSONObject;
  Text: string;
  S: string;
begin
  Obj := TJSONObject.Create;
  try
    FFWriteString(Obj, 's', 'abc');
    Text := FFCompact(Obj);
  finally
    Obj.Free;
  end;

  Back := FFParseObject(Text);
  try
    Assert.IsNotNull(Back);
    Assert.IsTrue(FFReadString(Back, 's', S) and (S = 'abc'));
  finally
    Back.Free;
  end;
end;

procedure TJsonTests.HasAndKeys;
var
  Obj: TJSONObject;
  Keys: TArray<string>;
begin
  Obj := TJSONObject.Create;
  try
    FFWriteString(Obj, 'a', '1');
    FFWriteString(Obj, 'b', '2');
    Assert.IsTrue(FFHas(Obj, 'a'));
    Assert.IsTrue(FFHas(Obj, 'b'));
    Assert.IsFalse(FFHas(Obj, 'c'));
    Keys := FFKeys(Obj);
    Assert.IsTrue(Length(Keys) = 2);
  finally
    Obj.Free;
  end;
end;

procedure TJsonTests.ReadIdOrStringBothForms;
var
  Obj: TJSONObject;
  S: string;
  N: Int64;
begin
  Obj := TJSONObject.Create;
  try
    FFWriteString(Obj, 'id', 'abc');
    Assert.IsTrue(FFReadIdOrString(Obj, 'id', S, N));
    Assert.AreEqual('abc', S);

    FFWriteInt(Obj, 'id', 42);
    Assert.IsTrue(FFReadIdOrString(Obj, 'id', S, N));
    Assert.IsTrue(N = 42);
  finally
    Obj.Free;
  end;
end;

procedure TJsonTests.NumberRoundTripStaysNumeric;
var
  Obj, Back: TJSONObject;
  Text: string;
  D: Double;
begin
  Obj := TJSONObject.Create;
  try
    FFWriteNumber(Obj, 'x', 3.25);
    Text := FFCompact(Obj);
  finally
    Obj.Free;
  end;

  Back := FFParseObject(Text);
  try
    Assert.IsTrue(FFReadNumber(Back, 'x', D));
    Assert.IsTrue(D = 3.25);
  finally
    Back.Free;
  end;
end;

end.