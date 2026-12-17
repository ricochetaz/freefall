unit Test.Media;

interface

uses
  DUnitX.TestFramework;

type
  [TestFixture]
  TMediaTests = class
  public
    [Test] procedure HeaderRoundTrip;
    [Test] procedure HeaderBigEndianSeqAndTsLayout;
    [Test] procedure FrameSplitRoundTrip;
    [Test] procedure PcmEncodeDecodeRoundTrip;
    [Test] procedure PcmClampsOutOfRange;
    [Test] procedure ShortBufferSplitsToFalse;
  end;

implementation

uses
  System.SysUtils, Freefall.Protocol.Media;

const
  TsTol = 0.000001;

procedure TMediaTests.HeaderRoundTrip;
var
  Head: TBytes;
  H: TFFMediaHeader;
begin
  Head := FFMakeHeader(1, 1234.5, 99);
  Assert.IsTrue(Length(Head) = FF_HEADER_SIZE);
  Assert.IsTrue(FFReadHeader(Head, 0, H));
  Assert.AreEqual(1, Integer(H.Kind));
  Assert.IsTrue(Abs(H.Ts - 1234.5) < TsTol);
  Assert.AreEqual(99, Integer(H.Seq));
end;

procedure TMediaTests.HeaderBigEndianSeqAndTsLayout;
var
  Head: TBytes;
  H: TFFMediaHeader;
begin
  Head := FFMakeHeader(2, -7.25, 16777215);
  Assert.IsTrue(FFReadHeader(Head, 0, H));
  Assert.AreEqual(2, Integer(H.Kind));
  Assert.IsTrue(Abs(H.Ts + 7.25) < TsTol);
  Assert.AreEqual(16777215, Integer(H.Seq));
  Assert.AreEqual($FF, Integer(Head[12]));
end;

procedure TMediaTests.FrameSplitRoundTrip;
var
  Payload: TBytes;
  Frame: TBytes;
  H: TFFMediaHeader;
  Back: TBytes;
begin
  SetLength(Payload, 5);
  Payload[0] := $AA;
  Payload[4] := $5B;
  H.Kind := 3;
  H.Ts := 42.5;
  H.Seq := 7;
  Frame := FFFrame(3, H, Payload);
  Assert.IsTrue(FFSplitFrame(Frame, H, Back));
  Assert.AreEqual(3, Integer(H.Kind));
  Assert.IsTrue(Abs(H.Ts - 42.5) < TsTol);
  Assert.AreEqual(7, Integer(H.Seq));
  Assert.AreEqual(Length(Payload), Length(Back));
  Assert.AreEqual($AA, Integer(Back[0]));
  Assert.AreEqual($5B, Integer(Back[4]));
end;

procedure TMediaTests.PcmEncodeDecodeRoundTrip;
var
  Samples: TArray<Integer>;
  Enc: TBytes;
  Dec: TArray<Integer>;
  Count: Integer;
begin
  SetLength(Samples, 3);
  Samples[0] := 100;
  Samples[1] := -200;
  Samples[2] := 32767;
  Enc := FFEncodePcm16(Samples);
  Assert.IsTrue(Length(Enc) = 6);
  Count := FFDecodePcm16(Enc, 0, Dec);
  Assert.AreEqual(3, Count);
  Assert.AreEqual(100, Dec[0]);
  Assert.AreEqual(-200, Dec[1]);
  Assert.AreEqual(32767, Dec[2]);
end;

procedure TMediaTests.PcmClampsOutOfRange;
var
  Samples: TArray<Integer>;
  Enc: TBytes;
  Dec: TArray<Integer>;
begin
  SetLength(Samples, 2);
  Samples[0] := 40000;
  Samples[1] := -40000;
  Enc := FFEncodePcm16(Samples);
  Assert.IsTrue(Length(Enc) = 4);
  Assert.AreEqual(2, FFDecodePcm16(Enc, 0, Dec));
  Assert.AreEqual(32767, Dec[0]);
  Assert.AreEqual(-32768, Dec[1]);
end;

procedure TMediaTests.ShortBufferSplitsToFalse;
var
  Data: TBytes;
  H: TFFMediaHeader;
  Payload: TBytes;
begin
  SetLength(Data, 5);
  Assert.IsFalse(FFSplitFrame(Data, H, Payload));
end;

end.