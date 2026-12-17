unit Test.Types;

interface

uses
  DUnitX.TestFramework;

type
  [TestFixture]
  TTypesTests = class
  public
    [Test] procedure ModeWireRoundTrip;
    [Test] procedure ModeFromWireUnknownIsFalse;
    [Test] procedure IsKnownModeLookup;
    [Test] procedure IsKnownEventLookup;
    [Test] procedure EventDirectionIsConsistent;
    [Test] procedure MediaKindByteRoundTrip;
    [Test] procedure ModeNamesHasFour;
    [Test] procedure ModeListToWireCount;
    [Test] procedure CapabilityNamesNotEmpty;
  end;

implementation

uses
  System.SysUtils, Freefall.Protocol.Types;

procedure TTypesTests.ModeWireRoundTrip;
var
  M: TFFMode;
begin
  Assert.AreEqual('dry-run', ModeToWire(fmDryRun));
  Assert.AreEqual('background', ModeToWire(fmBackground));
  Assert.AreEqual('drive', ModeToWire(fmDrive));
  Assert.AreEqual('guide', ModeToWire(fmGuide));

  Assert.IsTrue(ModeFromWire('dry-run', M) and (M = fmDryRun));
  Assert.IsTrue(ModeFromWire('background', M) and (M = fmBackground));
  Assert.IsTrue(ModeFromWire('drive', M) and (M = fmDrive));
  Assert.IsTrue(ModeFromWire('guide', M) and (M = fmGuide));
end;

procedure TTypesTests.ModeFromWireUnknownIsFalse;
var
  M: TFFMode;
begin
  Assert.IsFalse(ModeFromWire('turbo', M));
  Assert.IsFalse(ModeFromWire('', M));
end;

procedure TTypesTests.IsKnownModeLookup;
begin
  Assert.IsTrue(IsKnownMode('dry-run'));
  Assert.IsTrue(IsKnownMode('guide'));
  Assert.IsFalse(IsKnownMode('turbo'));
  Assert.IsFalse(IsKnownMode(''));
end;

procedure TTypesTests.IsKnownEventLookup;
begin
  Assert.IsTrue(IsKnownEvent('session.create'));
  Assert.IsTrue(IsKnownEvent('input.text.append'));
  Assert.IsTrue(IsKnownEvent('computer.commands'));
  Assert.IsFalse(IsKnownEvent('no.such.event'));
  Assert.IsFalse(IsKnownEvent(''));
end;

procedure TTypesTests.EventDirectionIsConsistent;
begin
  Assert.IsTrue(IsClientEvent('session.create'));
  Assert.IsFalse(IsClientEvent('computer.commands'));
  Assert.IsTrue(IsBrainEvent('computer.commands'));
end;

procedure TTypesTests.MediaKindByteRoundTrip;
var
  K: TFFMediaType;
begin
  Assert.IsTrue(MediaKindToByte(mtScreenFrame) = 1);
  Assert.IsTrue(MediaKindToByte(mtAudioIn) = 2);
  Assert.IsTrue(MediaKindToByte(mtVoiceOut) = 3);

  Assert.IsTrue(MediaKindFromByte(1, K) and (K = mtScreenFrame));
  Assert.IsTrue(MediaKindFromByte(2, K) and (K = mtAudioIn));
  Assert.IsTrue(MediaKindFromByte(3, K) and (K = mtVoiceOut));
  Assert.IsFalse(MediaKindFromByte(9, K));
  Assert.IsFalse(MediaKindFromByte(0, K));
end;

procedure TTypesTests.ModeNamesHasFour;
begin
  Assert.IsTrue(Length(ModeNames) = 4);
  Assert.AreEqual('dry-run', ModeNames[0]);
end;

procedure TTypesTests.ModeListToWireCount;
var
  Arr: TFFStringArray;
begin
  Arr := ModeListToWire([fmDryRun, fmDrive]);
  Assert.IsTrue(Length(Arr) = 2);
end;

procedure TTypesTests.CapabilityNamesNotEmpty;
begin
  Assert.IsTrue(Length(CapabilityNames) > 0);
  Assert.IsTrue(IsKnownCapability(CapabilityNames[0]));
end;

end.