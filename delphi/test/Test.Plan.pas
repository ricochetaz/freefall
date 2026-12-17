unit Test.Plan;

interface

uses
  DUnitX.TestFramework;

type
  [TestFixture]
  TPlanTests = class
  public
    [Test] procedure MouseKeyLookupRoundTrip;
    [Test] procedure MouseKeyLookupUnknownIsFalse;
    [Test] procedure HeldIsEmptyInitially;
    [Test] procedure HeldTracksPressedKeys;
    [Test] procedure HeldTracksSingleButtonRelease;
    [Test] procedure HeldLetGoReturnsToPressPoint;
    [Test] procedure HeldClearEmptiesEverything;
  end;

implementation

uses
  System.SysUtils, System.Classes, Freefall.Protocol.Types, Freefall.Plan;

procedure TPlanTests.MouseKeyLookupRoundTrip;
var
  B: TFFButton;
begin
  Assert.IsTrue(MouseButtonFromKey('mouse_left', B) and (B = bLeft));
  Assert.IsTrue(MouseButtonFromKey('mouse_right', B) and (B = bRight));
  Assert.IsTrue(MouseButtonFromKey('mouse_middle', B) and (B = bMiddle));
  Assert.AreEqual('mouse_left', ButtonName(bLeft));
  Assert.AreEqual('mouse_right', ButtonName(bRight));
  Assert.AreEqual('mouse_middle', ButtonName(bMiddle));
end;

procedure TPlanTests.MouseKeyLookupUnknownIsFalse;
var
  B: TFFButton;
begin
  Assert.IsFalse(MouseButtonFromKey('keyboard_a', B));
  Assert.IsFalse(MouseButtonFromKey('', B));
end;

procedure TPlanTests.HeldIsEmptyInitially;
var
  Held: TFFHeld;
begin
  Held := TFFHeld.Create;
  try
    Assert.IsTrue(Held.IsEmpty);
    Assert.IsTrue(Length(Held.Keys) = 0);
    Assert.IsTrue(Length(Held.Names) = 0);
    Assert.IsTrue(Length(Held.ReleaseEvents) = 0);
  finally
    Held.Free;
  end;
end;

procedure TPlanTests.HeldTracksPressedKeys;
var
  Held: TFFHeld;
  E: TFFPlannedEvent;
  Keys: TFFStringArray;
begin
  Held := TFFHeld.Create;
  try
    E.Kind := pekKeyDown;
    E.Key := 'ctrl';
    Held.Apply(E);
    Assert.IsFalse(Held.IsEmpty);
    Keys := Held.Keys;
    Assert.IsTrue(Length(Keys) = 1);
    Assert.AreEqual('ctrl', Keys[0]);

    E.Kind := pekKeyUp;
    E.Key := 'ctrl';
    Held.Apply(E);
    Assert.IsTrue(Held.IsEmpty);
  finally
    Held.Free;
  end;
end;

procedure TPlanTests.HeldTracksSingleButtonRelease;
var
  Held: TFFHeld;
  E: TFFPlannedEvent;
  Events: TFFPlannedEventList;
begin
  Held := TFFHeld.Create;
  try
    E.Kind := pekMouseDown;
    E.Button := bRight;
    Held.Apply(E);
    Assert.IsFalse(Held.IsEmpty);

    Events := Held.ReleaseEvents;
    Assert.IsTrue(Length(Events) = 1);
    Assert.AreEqual(pekMouseUp, Events[0].Kind);
    Assert.AreEqual(bRight, Events[0].Button);

    E.Kind := pekMouseUp;
    E.Button := bRight;
    Held.Apply(E);
    Assert.IsTrue(Held.IsEmpty);
  finally
    Held.Free;
  end;
end;

procedure TPlanTests.HeldLetGoReturnsToPressPoint;
var
  Held: TFFHeld;
  E: TFFPlannedEvent;
  Events: TFFPlannedEventList;
begin
  Held := TFFHeld.Create;
  try
    E.Kind := pekMouseMove;
    E.X := 100;
    E.Y := 200;
    Held.Apply(E);

    E.Kind := pekMouseDown;
    E.Button := bLeft;
    Held.Apply(E);

    Events := Held.LetGoEvents;
    Assert.IsTrue(Length(Events) = 2);
    Assert.AreEqual(pekMouseMove, Events[0].Kind);
    Assert.IsTrue(Events[0].X = 100);
    Assert.IsTrue(Events[0].Y = 200);
    Assert.AreEqual(pekMouseUp, Events[1].Kind);
    Assert.AreEqual(bLeft, Events[1].Button);
  finally
    Held.Free;
  end;
end;

procedure TPlanTests.HeldClearEmptiesEverything;
var
  Held: TFFHeld;
  E: TFFPlannedEvent;
begin
  Held := TFFHeld.Create;
  try
    E.Kind := pekKeyDown;
    E.Key := 'shift';
    Held.Apply(E);
    E.Kind := pekMouseDown;
    E.Button := bMiddle;
    Held.Apply(E);
    Assert.IsFalse(Held.IsEmpty);
    Held.Clear;
    Assert.IsTrue(Held.IsEmpty);
  finally
    Held.Free;
  end;
end;

end.