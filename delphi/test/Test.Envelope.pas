unit Test.Envelope;

interface

uses
  DUnitX.TestFramework;

type
  [TestFixture]
  TEnvelopeTests = class
  public
    [Test] procedure ClientFrameRoundTrip;
    [Test] procedure BrainFrameWithoutIdIsRejected;
    [Test] procedure MalformedJsonIsRejected;
    [Test] procedure WrongFieldTypesAreRejected;
    [Test] procedure NullSessionAndTsRoundTrip;
    [Test] procedure SayPayloadRoundTrip;
    [Test] procedure ErrorPayloadSpeechFallbackRoundTrip;
  end;

implementation

uses
  System.SysUtils, System.Json, Freefall.Protocol.Types,
  Freefall.Protocol.Json, Freefall.Protocol.Envelope;

procedure TEnvelopeTests.ClientFrameRoundTrip;
var
  Env: TFFEnvelope;
  Json, Back: string;
begin
  Env := TFFEnvelope.Create('input.audio.end');
  try
    Env.SetTs(12.5);
    Json := Env.ToJson;
  finally
    Env.Free;
  end;

  Env := TFFEnvelope.Parse(Json);
  try
    Assert.AreEqual('input.audio.end', Env.EventType);
    Assert.IsTrue(Env.TsIsSet);
    Assert.IsTrue(Abs(Env.Ts - 12.5) < 0.000001);
    Assert.IsFalse(Env.SessionIsSet);
    Back := Env.ToJson;
    Assert.IsTrue(Pos('"type":"input.audio.end"', Back) > 0);
  finally
    Env.Free;
  end;
end;

procedure TEnvelopeTests.BrainFrameWithoutIdIsRejected;
var
  Env: TFFEnvelope;
begin
  Env := TFFEnvelope.Create('say');
  try
    Env.SetSession('s1');
    Env.SetTs(3);
    { 'say' is brain-to-client: missing id, so Validate must raise
      before any payload is even looked at. }
    Assert.WillRaise(
      procedure
      begin
        Env.Validate;
      end, EFFEnvelope);
  finally
    Env.Free;
  end;
end;

procedure TEnvelopeTests.MalformedJsonIsRejected;
begin
  Assert.WillRaise(
    procedure
    begin
      TFFEnvelope.Parse('not json').Free;
    end, EFFEnvelope);
end;

procedure TEnvelopeTests.WrongFieldTypesAreRejected;
begin
  { type must be a JSON string }
  Assert.WillRaise(
    procedure
    begin
      TFFEnvelope.Parse('{"type":3}').Free;
    end, EFFEnvelope);

  { unknown top-level fields are rejected }
  Assert.WillRaise(
    procedure
    begin
      TFFEnvelope.Parse('{"type":"say","bogus":1}').Free;
    end, EFFEnvelope);
end;

procedure TEnvelopeTests.NullSessionAndTsRoundTrip;
var
  Env: TFFEnvelope;
  Json: string;
begin
  Env := TFFEnvelope.Create('input.audio.end');
  try
    Env.SetSessionNull;
    Env.SetTs(0);
    Json := Env.ToJson;
  finally
    Env.Free;
  end;

  Env := TFFEnvelope.Parse(Json);
  try
    Assert.IsTrue(Env.SessionIsSet);
    Assert.IsTrue(Env.SessionIsNull);
    Assert.IsTrue(Env.TsIsSet);
    Assert.IsTrue(Env.Ts = 0);
  finally
    Env.Free;
  end;
end;

procedure TEnvelopeTests.SayPayloadRoundTrip;
var
  Data: TJSONObject;
  Say: TFFSay;
begin
  Data := TJSONObject.Create;
  try
    FFWriteString(Data, 'text', 'hello');
    Assert.IsTrue(FFReadSay(Data, Say));
    Assert.AreEqual('hello', Say.Text);
  finally
    Data.Free;
  end;
end;

procedure TEnvelopeTests.ErrorPayloadSpeechFallbackRoundTrip;
var
  Data: TJSONObject;
  ErrRec: TFFError;
begin
  Data := TJSONObject.Create;
  try
    FFWriteString(Data, 'code', 'audio');
    FFWriteString(Data, 'message', 'No key for OpenAI speech. See Settings.');
    FFWriteBool(Data, 'speech_fallback', True);
    Assert.IsTrue(FFReadError(Data, ErrRec));
    Assert.AreEqual('audio', ErrRec.Code);
    Assert.AreEqual('No key for OpenAI speech. See Settings.', ErrRec.Message);
    Assert.IsTrue(ErrRec.SpeechFallback);
  finally
    Data.Free;
  end;

  Data := TJSONObject.Create;
  try
    FFWriteString(Data, 'code', 'stale_target');
    FFWriteString(Data, 'message', 'gone missing');
    Assert.IsTrue(FFReadError(Data, ErrRec));
    Assert.IsFalse(ErrRec.SpeechFallback);
  finally
    Data.Free;
  end;
end;

end.