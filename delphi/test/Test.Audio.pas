unit Test.Audio;

{ Resampler tests: pure PCM16 mono resampling to the voice target rate, plus
  the little-endian byte wire wrapper; the push-to-talk orchestrator
  (TFFVoiceCapture) driven through a fake mic; and the playback orchestrator
  (TFFVoicePlayback) driven through a fake speaker. Headless - no Win32, runs
  on the console harness. Mirrors the stage 8b core + capture seam and the
  stage 8c playback seam. }

interface

uses
  DUnitX.TestFramework, System.SysUtils, Freefall.Audio.Resample,
  Freefall.Audio.Capture, Freefall.Audio.Playback, Freefall.Protocol.Media,
  Freefall.Backend, Freefall.Backend.Fakes;

type
  [TestFixture]
  TAudioTests = class
  private
    { Build a dynamic sample array from an integer list. }
    function Samples(const AVals: array of Integer): TArray<Integer>;
    { Element-wise equality of two sample arrays (length included). }
    function SameSeq(const A, B: TArray<Integer>): Boolean;
  public
    [Test]
    procedure EqualRatesPassThrough;
    [Test]
    procedure DownsamplesByTakingEveryOther;
    [Test]
    procedure UpsamplesWithLinearInterpolation;
    [Test]
    procedure EmptyInputYieldsEmptyOutput;
    [Test]
    procedure NonPositiveRateRejected;
    [Test]
    procedure LeWrapperIdentityAtTargetRate;
    [Test]
    procedure LeWrapperDownsamplesToTarget;
  end;

  { Push-to-talk orchestrator: a fake mic feeds chunks, the orchestrator
    resamples and sends them, and Stop closes the utterance once. }
  [TestFixture]
  TFFVoiceCaptureTests = class
  public
    [Test]
    procedure StartFeedsResampledChunks;
    [Test]
    procedure StopClosesTheUtteranceOnce;
    [Test]
    procedure LateChunkAfterStopIsIgnored;
    [Test]
    procedure DeviceStartFailurePropagates;
    [Test]
    procedure StartTwiceIsRejected;
    [Test]
    procedure EmptyChunkIsDroppedAndStreamSurvives;
    [Test]
    procedure BadRateChunkIsDroppedAndStreamSurvives;
  end;

  { Voice-downlink playback orchestrator: the fake speaker records the
    start rate and every written chunk (stage 8c). }
  [TestFixture]
  TFFVoicePlaybackTests = class
  public
    [Test]
    procedure StartOpensSpeakerAtItsRate;
    [Test]
    procedure WritesAreResampledToDeviceRate;
    [Test]
    procedure TargetRatePassthroughKeepsBytes;
    [Test]
    procedure LateWritesAreDroppedAndStopIsIdempotent;
    [Test]
    procedure EmptyWritesAreSkippedAndStreamSurvives;
    [Test]
    procedure SpeakerStartFailurePropagates;
    [Test]
    procedure StartTwiceIsRejected;
  end;

implementation

function TAudioTests.Samples(const AVals: array of Integer): TArray<Integer>;
var
  I: Integer;
begin
  SetLength(Result, Length(AVals));
  for I := 0 to High(AVals) do
    Result[I] := AVals[I];
end;

function TAudioTests.SameSeq(const A, B: TArray<Integer>): Boolean;
var
  I: Integer;
begin
  if Length(A) <> Length(B) then
    Exit(False);
  for I := 0 to High(A) do
    if A[I] <> B[I] then
      Exit(False);
  Result := True;
end;

procedure TAudioTests.EqualRatesPassThrough;
var
  Src, Dst: TArray<Integer>;
begin
  Src := Samples([100, -200, 32767, -32768, 5000]);
  Assert.IsTrue(FFResamplePcm16(Src, 48000, 48000, Dst), 'equal rates ok');
  Assert.IsTrue(Length(Dst) = Length(Src), 'same length on equal rates');
  Assert.IsTrue(SameSeq(Src, Dst), 'samples unchanged on equal rates');
end;

procedure TAudioTests.DownsamplesByTakingEveryOther;
var
  Src, Dst: TArray<Integer>;
begin
  Src := Samples([10, 20, 30, 40]);
  Assert.IsTrue(FFResamplePcm16(Src, 4, 2, Dst), '4->2 downsample ok');
  Assert.IsTrue(Length(Dst) = 2, 'half the samples');
  Assert.IsTrue((Dst[0] = 10) and (Dst[1] = 30), 'every other sample');
end;

procedure TAudioTests.UpsamplesWithLinearInterpolation;
var
  Src, Dst: TArray<Integer>;
begin
  Src := Samples([0, 10]);
  Assert.IsTrue(FFResamplePcm16(Src, 2, 4, Dst), '2->4 upsample ok');
  Assert.IsTrue(Length(Dst) = 4, 'doubled length');
  Assert.IsTrue((Dst[0] = 0) and (Dst[1] = 5) and (Dst[2] = 10) and
    (Dst[3] = 10), 'linear interpolation, tail held');
end;

procedure TAudioTests.EmptyInputYieldsEmptyOutput;
var
  Empty: TArray<Integer>;
  Dst: TArray<Integer>;
begin
  SetLength(Empty, 0);
  Assert.IsTrue(FFResamplePcm16(Empty, 48000, 24000, Dst), 'empty input ok');
  Assert.IsTrue(Length(Dst) = 0, 'empty in, empty out');
end;

procedure TAudioTests.NonPositiveRateRejected;
var
  Src, Dst: TArray<Integer>;
begin
  Src := Samples([1, 2, 3]);
  Assert.IsFalse(FFResamplePcm16(Src, 0, 24000, Dst), 'src rate 0 rejected');
  Assert.IsTrue(Length(Dst) = 0, 'no output on rejection');
  Assert.IsFalse(FFResamplePcm16(Src, 48000, 0, Dst), 'dst rate 0 rejected');
end;

procedure TAudioTests.LeWrapperIdentityAtTargetRate;
var
  Bytes, Out: TBytes;
  Dec: TArray<Integer>;
begin
  Bytes := FFEncodePcm16([1, -1, 32767, -32768, 5000]);
  Assert.IsTrue(FFResamplePcm16Le(Bytes, FFVoiceTargetRate, Out),
    'wrapper ok at target rate');
  Assert.IsTrue(Length(Out) = Length(Bytes), 'byte length preserved');
  FFDecodePcm16(Out, 0, Dec);
  Assert.IsTrue(SameSeq(Dec, Samples([1, -1, 32767, -32768, 5000])),
    'samples round-trip at target rate');
end;

procedure TAudioTests.LeWrapperDownsamplesToTarget;
var
  Bytes, Out: TBytes;
  Dec: TArray<Integer>;
begin
  Bytes := FFEncodePcm16([0, 1000, 2000, 3000]);
  Assert.IsTrue(FFResamplePcm16Le(Bytes, 48000, Out), 'wrapper ok 48k->24k');
  FFDecodePcm16(Out, 0, Dec);
  Assert.IsTrue(Length(Dec) = 2, '48k -> 24k halves the samples');
  Assert.IsTrue((Dec[0] = 0) and (Dec[1] = 2000), 'downsampled values');
end;

procedure TFFVoiceCaptureTests.StartFeedsResampledChunks;
var
  Mic: TFakeAudioIn;
  Cap: TFFVoiceCapture;
  Sent: TArray<TBytes>;
  EndCount: Integer;
  Err: string;
  Dec: TArray<Integer>;
begin
  Mic := TFakeAudioIn.Create;
  Sent := nil;
  EndCount := 0;
  Cap := TFFVoiceCapture.Create(Mic,
    procedure(const APcm: TBytes; out AErr: string)
    begin
      AErr := '';
      SetLength(Sent, Length(Sent) + 1);
      Sent[High(Sent)] := APcm;
    end,
    procedure(out AErr: string)
    begin
      AErr := '';
      Inc(EndCount);
    end);
  try
    Assert.IsTrue(Cap.Start(Err), 'start ok');
    Assert.IsTrue(Cap.Running, 'running after start');
    Mic.Push(FFEncodePcm16([0, 1000, 2000, 3000]), 48000);
    Assert.IsTrue(Length(Sent) = 1, 'one frame sent');
    FFDecodePcm16(Sent[0], 0, Dec);
    Assert.IsTrue(Length(Dec) = 2, 'resampled to target length');
    Assert.IsTrue((Dec[0] = 0) and (Dec[1] = 2000), 'resampled values');
    Cap.Stop(Err);
    Assert.IsFalse(Cap.Running, 'not running after stop');
    Assert.IsTrue(EndCount = 1, 'utterance closed once');
  finally
    Cap.Free;
  end;
end;

procedure TFFVoiceCaptureTests.StopClosesTheUtteranceOnce;
var
  Mic: TFakeAudioIn;
  Cap: TFFVoiceCapture;
  Sent: TArray<TBytes>;
  EndCount: Integer;
  Err: string;
begin
  Mic := TFakeAudioIn.Create;
  Sent := nil;
  EndCount := 0;
  Cap := TFFVoiceCapture.Create(Mic,
    procedure(const APcm: TBytes; out AErr: string)
    begin
      AErr := '';
      SetLength(Sent, Length(Sent) + 1);
      Sent[High(Sent)] := APcm;
    end,
    procedure(out AErr: string)
    begin
      AErr := '';
      Inc(EndCount);
    end);
  try
    Assert.IsTrue(Cap.Start(Err), 'start ok');
    Cap.Stop(Err);
    Cap.Stop(Err);
    Assert.IsTrue(EndCount = 1, 'closed exactly once across two stops');
    Assert.IsFalse(Cap.Running, 'not running');
  finally
    Cap.Free;
  end;
end;

procedure TFFVoiceCaptureTests.LateChunkAfterStopIsIgnored;
var
  Mic: TFakeAudioIn;
  Cap: TFFVoiceCapture;
  Sent: TArray<TBytes>;
  EndCount: Integer;
  Err: string;
begin
  Mic := TFakeAudioIn.Create;
  Sent := nil;
  EndCount := 0;
  Cap := TFFVoiceCapture.Create(Mic,
    procedure(const APcm: TBytes; out AErr: string)
    begin
      AErr := '';
      SetLength(Sent, Length(Sent) + 1);
      Sent[High(Sent)] := APcm;
    end,
    procedure(out AErr: string)
    begin
      AErr := '';
      Inc(EndCount);
    end);
  try
    Assert.IsTrue(Cap.Start(Err), 'start ok');
    Cap.Stop(Err);
    Mic.Push(FFEncodePcm16([1, 2, 3, 4]), 48000);
    Assert.IsTrue(Length(Sent) = 0, 'nothing sent after stop');
    Assert.IsTrue(EndCount = 1, 'utterance closed once');
  finally
    Cap.Free;
  end;
end;

procedure TFFVoiceCaptureTests.DeviceStartFailurePropagates;
var
  Mic: TFakeAudioIn;
  Cap: TFFVoiceCapture;
  Sent: TArray<TBytes>;
  EndCount: Integer;
  Err: string;
begin
  Mic := TFakeAudioIn.Create;
  Mic.FailStart := True;
  Sent := nil;
  EndCount := 0;
  Cap := TFFVoiceCapture.Create(Mic,
    procedure(const APcm: TBytes; out AErr: string)
    begin
      AErr := '';
      SetLength(Sent, Length(Sent) + 1);
      Sent[High(Sent)] := APcm;
    end,
    procedure(out AErr: string)
    begin
      AErr := '';
      Inc(EndCount);
    end);
  try
    Assert.IsFalse(Cap.Start(Err), 'start fails when device refuses');
    Assert.IsTrue(Err <> '', 'error message present');
    Assert.IsFalse(Cap.Running, 'not running after failed start');
    Assert.IsTrue(Length(Sent) = 0, 'nothing sent');
    Assert.IsTrue(EndCount = 0, 'utterance not closed');
  finally
    Cap.Free;
  end;
end;

procedure TFFVoiceCaptureTests.StartTwiceIsRejected;
var
  Mic: TFakeAudioIn;
  Cap: TFFVoiceCapture;
  Sent: TArray<TBytes>;
  EndCount: Integer;
  Err: string;
begin
  Mic := TFakeAudioIn.Create;
  Sent := nil;
  EndCount := 0;
  Cap := TFFVoiceCapture.Create(Mic,
    procedure(const APcm: TBytes; out AErr: string)
    begin
      AErr := '';
      SetLength(Sent, Length(Sent) + 1);
      Sent[High(Sent)] := APcm;
    end,
    procedure(out AErr: string)
    begin
      AErr := '';
      Inc(EndCount);
    end);
  try
    Assert.IsTrue(Cap.Start(Err), 'first start ok');
    Assert.IsFalse(Cap.Start(Err), 'second start rejected');
    Assert.IsTrue(Err <> '', 'error message present');
    Assert.IsTrue(Mic.StartCount = 1, 'device started once');
    Assert.IsTrue(Cap.Running, 'still running');
  finally
    Cap.Free;
  end;
end;

procedure TFFVoiceCaptureTests.EmptyChunkIsDroppedAndStreamSurvives;
var
  Mic: TFakeAudioIn;
  Cap: TFFVoiceCapture;
  Sent: TArray<TBytes>;
  EndCount: Integer;
  Err: string;
  EmptyPcm: TBytes;
begin
  Mic := TFakeAudioIn.Create;
  Sent := nil;
  EndCount := 0;
  Cap := TFFVoiceCapture.Create(Mic,
    procedure(const APcm: TBytes; out AErr: string)
    begin
      AErr := '';
      SetLength(Sent, Length(Sent) + 1);
      Sent[High(Sent)] := APcm;
    end,
    procedure(out AErr: string)
    begin
      AErr := '';
      Inc(EndCount);
    end);
  try
    Assert.IsTrue(Cap.Start(Err), 'start ok');
    Mic.Push(EmptyPcm, 48000);  { empty payload: nothing to send }
    Assert.IsTrue(Length(Sent) = 0, 'empty chunk sends nothing');
    Assert.IsTrue(Cap.Running, 'stream still alive after empty chunk');
    Mic.Push(FFEncodePcm16([0, 1000, 2000, 3000]), 48000);
    Assert.IsTrue(Length(Sent) = 1, 'next real chunk still flows');
    Cap.Stop(Err);
    Assert.IsTrue(EndCount = 1, 'utterance closed once');
  finally
    Cap.Free;
  end;
end;

procedure TFFVoiceCaptureTests.BadRateChunkIsDroppedAndStreamSurvives;
var
  Mic: TFakeAudioIn;
  Cap: TFFVoiceCapture;
  Sent: TArray<TBytes>;
  EndCount: Integer;
  Err: string;
begin
  Mic := TFakeAudioIn.Create;
  Sent := nil;
  EndCount := 0;
  Cap := TFFVoiceCapture.Create(Mic,
    procedure(const APcm: TBytes; out AErr: string)
    begin
      AErr := '';
      SetLength(Sent, Length(Sent) + 1);
      Sent[High(Sent)] := APcm;
    end,
    procedure(out AErr: string)
    begin
      AErr := '';
      Inc(EndCount);
    end);
  try
    Assert.IsTrue(Cap.Start(Err), 'start ok');
    Mic.Push(FFEncodePcm16([1, 2, 3, 4]), 0);  { rate 0: resample rejects }
    Assert.IsTrue(Length(Sent) = 0, 'bad-rate chunk sends nothing');
    Assert.IsTrue(Cap.Running, 'stream still alive after bad rate');
    Mic.Push(FFEncodePcm16([0, 1000, 2000, 3000]), 48000);
    Assert.IsTrue(Length(Sent) = 1, 'next real chunk still flows');
    Cap.Stop(Err);
    Assert.IsTrue(EndCount = 1, 'utterance closed once');
  finally
    Cap.Free;
  end;
end;

procedure TFFVoicePlaybackTests.StartOpensSpeakerAtItsRate;
var
  Speaker: TFakeAudioOut;
  Playback: TFFVoicePlayback;
  Err: string;
begin
  Speaker := TFakeAudioOut.Create;
  Playback := TFFVoicePlayback.Create(Speaker, 48000);
  try
    Assert.IsTrue(Playback.Start(Err), Err);
    Assert.IsTrue(Playback.Running, 'running after start');
    Assert.IsTrue(Speaker.StartCount = 1, 'speaker started once');
    Assert.IsTrue(Speaker.StartedRate = 48000, 'started at the device rate');
  finally
    Playback.Free;
  end;
end;

procedure TFFVoicePlaybackTests.WritesAreResampledToDeviceRate;
var
  Speaker: TFakeAudioOut;
  Playback: TFFVoicePlayback;
  Err: string;
  WirePcm: TBytes;
  Dec: TArray<Integer>;
begin
  Speaker := TFakeAudioOut.Create;
  Playback := TFFVoicePlayback.Create(Speaker, 48000);
  try
    Assert.IsTrue(Playback.Start(Err), Err);
    WirePcm := FFEncodePcm16([1000, 2000]);  { two samples at 24 kHz }
    Playback.Write(WirePcm);
    Assert.IsTrue(Speaker.WriteCount = 1, 'one chunk played');
    FFDecodePcm16(Speaker.Written[0], 0, Dec);
    Assert.IsTrue(Length(Dec) = 4, '24 kHz -> 48 kHz doubles the samples');
    Assert.IsTrue((Dec[0] = 1000) and (Dec[1] = 1500) and (Dec[2] = 2000)
      and (Dec[3] = 2000), 'linear interpolation, tail held');
  finally
    Playback.Free;
  end;
end;

procedure TFFVoicePlaybackTests.TargetRatePassthroughKeepsBytes;
var
  Speaker: TFakeAudioOut;
  Playback: TFFVoicePlayback;
  Err: string;
  WirePcm: TBytes;
  Dec: TArray<Integer>;
begin
  Speaker := TFakeAudioOut.Create;
  Playback := TFFVoicePlayback.Create(Speaker, FFVoiceTargetRate);
  try
    Assert.IsTrue(Playback.Start(Err), Err);
    WirePcm := FFEncodePcm16([7, -7, 32767]);
    Playback.Write(WirePcm);
    Assert.IsTrue(Speaker.WriteCount = 1, 'one chunk played');
    Assert.IsTrue(Length(Speaker.Written[0]) = Length(WirePcm),
      'byte count preserved');
    FFDecodePcm16(Speaker.Written[0], 0, Dec);
    Assert.IsTrue((Length(Dec) = 3) and (Dec[0] = 7) and (Dec[1] = -7)
      and (Dec[2] = 32767), 'samples unchanged at equal rates');
  finally
    Playback.Free;
  end;
end;

procedure TFFVoicePlaybackTests.LateWritesAreDroppedAndStopIsIdempotent;
var
  Speaker: TFakeAudioOut;
  Playback: TFFVoicePlayback;
  Err: string;
  Pcm: TBytes;
begin
  Speaker := TFakeAudioOut.Create;
  Playback := TFFVoicePlayback.Create(Speaker, 48000);
  try
    Pcm := FFEncodePcm16([1, 2, 3, 4]);
    Playback.Write(Pcm);  { before Start: dropped }
    Assert.IsTrue(Speaker.WriteCount = 0, 'nothing played before Start');
    Assert.IsTrue(Playback.Start(Err), Err);
    Playback.Stop;
    Playback.Stop;
    Assert.IsTrue(Speaker.StopCount = 1, 'Stop is idempotent');
    Playback.Write(Pcm);  { after Stop: dropped }
    Assert.IsTrue(Speaker.WriteCount = 0, 'nothing played after Stop');
    Assert.IsFalse(Playback.Running, 'not running after Stop');
  finally
    Playback.Free;
  end;
end;

procedure TFFVoicePlaybackTests.EmptyWritesAreSkippedAndStreamSurvives;
var
  Speaker: TFakeAudioOut;
  Playback: TFFVoicePlayback;
  Err: string;
  EmptyPcm: TBytes;
begin
  Speaker := TFakeAudioOut.Create;
  Playback := TFFVoicePlayback.Create(Speaker, 48000);
  try
    Assert.IsTrue(Playback.Start(Err), Err);
    Playback.Write(EmptyPcm);  { empty payload: nothing to play }
    Assert.IsTrue(Speaker.WriteCount = 0, 'empty chunk writes nothing');
    Assert.IsTrue(Playback.Running, 'still running after empty chunk');
    Playback.Write(FFEncodePcm16([0, 1000]));
    Assert.IsTrue(Speaker.WriteCount = 1, 'next real chunk still plays');
  finally
    Playback.Free;
  end;
end;

procedure TFFVoicePlaybackTests.SpeakerStartFailurePropagates;
var
  Speaker: TFakeAudioOut;
  Playback: TFFVoicePlayback;
  Err: string;
begin
  Speaker := TFakeAudioOut.Create;
  Speaker.FailStart := True;
  Playback := TFFVoicePlayback.Create(Speaker, 48000);
  try
    Assert.IsFalse(Playback.Start(Err), 'start fails when speaker refuses');
    Assert.IsTrue(Err <> '', 'error message present');
    Assert.IsFalse(Playback.Running, 'not running after failed start');
    Playback.Write(FFEncodePcm16([1, 2]));  { dropped: not running }
    Assert.IsTrue(Speaker.WriteCount = 0, 'nothing written');
  finally
    Playback.Free;
  end;
end;

procedure TFFVoicePlaybackTests.StartTwiceIsRejected;
var
  Speaker: TFakeAudioOut;
  Playback: TFFVoicePlayback;
  Err: string;
begin
  Speaker := TFakeAudioOut.Create;
  Playback := TFFVoicePlayback.Create(Speaker, 48000);
  try
    Assert.IsTrue(Playback.Start(Err), 'first start ok');
    Assert.IsFalse(Playback.Start(Err), 'second start rejected');
    Assert.IsTrue(Err <> '', 'error message present');
    Assert.IsTrue(Speaker.StartCount = 1, 'speaker started once');
    Assert.IsTrue(Playback.Running, 'still running');
  finally
    Playback.Free;
  end;
end;

end.