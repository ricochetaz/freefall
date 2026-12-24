unit Test.Audio;

{ Resampler tests: pure PCM16 mono resampling to the voice target rate, plus
  the little-endian byte wire wrapper. Headless - no Win32, runs on the
  console harness. Mirrors the stage 8b core that the WASAPI capture will feed. }

interface

uses
  DUnitX.TestFramework, System.SysUtils, Freefall.Audio.Resample,
  Freefall.Protocol.Media;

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

end.