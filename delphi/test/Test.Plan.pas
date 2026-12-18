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
    [Test] procedure MappingMapsFramePixels;
    [Test] procedure MappingRejectsOutsidePoints;
    [Test] procedure PlansClickComboAndText;
    [Test] procedure PlanAllLineKinds;
    [Test] procedure EventTextUsesWireFormat;
  end;

implementation

uses
  System.SysUtils, System.Classes, Freefall.Protocol.Types, Freefall.Plan,
  Freefall.Lines;

{ Parse one line and plan it against the MAP mapping; propagates errors. }
function PlanText(const AText: string; out AEvs: TFFPlannedEventList;
  out AErr: string): Boolean;
var
  L: TFFLine;
  M: TFFMapping;
begin
  M.RegionX := 100; M.RegionY := 50; M.RegionW := 640; M.RegionH := 400;
  M.FrameW := 1280; M.FrameH := 800;
  if not FFLineParse(AText, AErr, L) then
    Exit(False);
  Result := FFLinePlan(L, M, AEvs, AErr);
end;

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

procedure TPlanTests.MappingMapsFramePixels;
var
  M: TFFMapping;
  GX, GY: Double;
  Err: string;
begin
  M.RegionX := 100; M.RegionY := 50; M.RegionW := 640; M.RegionH := 400;
  M.FrameW := 1280; M.FrameH := 800;
  Assert.IsTrue(FFMappingToGlobal(M, 0, 0, GX, GY, Err));
  Assert.IsTrue(Abs(GX - 100.25) < 0.0001);
  Assert.IsTrue(Abs(GY - 50.25) < 0.0001);
  Assert.IsTrue(FFMappingToGlobal(M, 1279, 799, GX, GY, Err));
  Assert.IsTrue(Abs(GX - 739.75) < 0.0001);
  Assert.IsTrue(Abs(GY - 449.75) < 0.0001);
end;

procedure TPlanTests.MappingRejectsOutsidePoints;
var
  M: TFFMapping;
  GX, GY: Double;
  Err: string;
begin
  M.RegionX := 100; M.RegionY := 50; M.RegionW := 640; M.RegionH := 400;
  M.FrameW := 1280; M.FrameH := 800;
  Assert.IsFalse(FFMappingToGlobal(M, 1280, 0, GX, GY, Err));
  Assert.IsFalse(FFMappingToGlobal(M, -1, 0, GX, GY, Err));
  Assert.IsFalse(FFMappingToGlobal(M, 0, 800, GX, GY, Err));
  Assert.AreEqual('bad_command: point outside the frame', Err);
end;

procedure TPlanTests.PlansClickComboAndText;
var
  M: TFFMapping;
  L: TFFLine;
  Evs: TFFPlannedEventList;
  Err: string;
begin
  M.RegionX := 100; M.RegionY := 50; M.RegionW := 640; M.RegionH := 400;
  M.FrameW := 1280; M.FrameH := 800;

  Assert.IsTrue(FFLineParse('click 640 360', Err, L));
  Assert.IsTrue(FFLinePlan(L, M, Evs, Err));
  Assert.IsTrue(Length(Evs) = 3);
  Assert.AreEqual('mouse_move 420.2 230.2', FFEventText(Evs[0]));
  Assert.AreEqual('mouse_down left', FFEventText(Evs[1]));
  Assert.AreEqual('mouse_up left', FFEventText(Evs[2]));

  Assert.IsTrue(FFLineParse('press cmd+shift+t', Err, L));
  Assert.IsTrue(FFLinePlan(L, M, Evs, Err));
  Assert.IsTrue(Length(Evs) = 6);
  Assert.AreEqual('key_down cmd', FFEventText(Evs[0]));
  Assert.AreEqual('key_down shift', FFEventText(Evs[1]));
  Assert.AreEqual('key_down t', FFEventText(Evs[2]));
  Assert.AreEqual('key_up t', FFEventText(Evs[3]));
  Assert.AreEqual('key_up shift', FFEventText(Evs[4]));
  Assert.AreEqual('key_up cmd', FFEventText(Evs[5]));

  Assert.IsTrue(FFLineParse('type "secret words"', Err, L));
  Assert.IsTrue(FFLinePlan(L, M, Evs, Err));
  Assert.AreEqual('unicode 12 chars', FFEventText(Evs[0]));

  Assert.IsTrue(FFLineParse('click 5000 5', Err, L));
  Assert.IsFalse(FFLinePlan(L, M, Evs, Err));
end;

procedure TPlanTests.PlanAllLineKinds;
var
  M: TFFMapping;
  L: TFFLine;
  Evs: TFFPlannedEventList;
  Err: string;

  procedure Plan(const AText: string);
  begin
    Assert.IsTrue(FFLineParse(AText, Err, L));
    Assert.IsTrue(FFLinePlan(L, M, Evs, Err));
  end;

begin
  M.RegionX := 100; M.RegionY := 50; M.RegionW := 640; M.RegionH := 400;
  M.FrameW := 1280; M.FrameH := 800;

  Plan('move 10 20');
  Assert.IsTrue(Length(Evs) = 1);
  Assert.IsTrue(Evs[0].Kind = pekMouseMove);

  Plan('double 640 360');
  Assert.IsTrue(Length(Evs) = 5);
  Assert.IsTrue((Evs[0].Kind = pekMouseMove) and (Evs[1].Kind = pekMouseDown)
    and (Evs[2].Kind = pekMouseUp) and (Evs[3].Kind = pekMouseDown)
    and (Evs[4].Kind = pekMouseUp));

  Plan('drag 1 2 3 4');
  Assert.IsTrue(Length(Evs) = 4);
  Assert.IsTrue((Evs[0].Kind = pekMouseMove) and (Evs[1].Kind = pekMouseDown)
    and (Evs[2].Kind = pekMouseMove) and (Evs[3].Kind = pekMouseUp));

  Plan('scroll 100 100 5 3');
  Assert.IsTrue(Length(Evs) = 2);
  Assert.IsTrue(Evs[0].Kind = pekMouseMove);
  Assert.IsTrue((Evs[1].Kind = pekScroll) and (Evs[1].DX = 5)
    and (Evs[1].DY = 3));

  Plan('hold control');
  Assert.IsTrue(Length(Evs) = 1);
  Assert.IsTrue(Evs[0].Kind = pekKeyDown);

  Plan('hold mouse');
  Assert.IsTrue(Length(Evs) = 1);
  Assert.IsTrue(Evs[0].Kind = pekMouseDown);

  Plan('release control');
  Assert.IsTrue(Length(Evs) = 1);
  Assert.IsTrue(Evs[0].Kind = pekKeyUp);

  Plan('release all');
  Assert.IsTrue(Length(Evs) = 0);

  Plan('wait 500');
  Assert.IsTrue(Length(Evs) = 1);
  Assert.IsTrue((Evs[0].Kind = pekSleep) and (Evs[0].Ms = 500));

  Plan('press #3');
  Assert.IsTrue(Length(Evs) = 0);
  Plan('type #2 "x"');
  Assert.IsTrue(Length(Evs) = 0);
  Plan('focus #9');
  Assert.IsTrue(Length(Evs) = 0);
  Plan('open "App"');
  Assert.IsTrue(Length(Evs) = 0);
  Plan('say "hi"');
  Assert.IsTrue(Length(Evs) = 0);
end;

procedure TPlanTests.EventTextUsesWireFormat;
var
  E: TFFPlannedEvent;
  S: string;
begin
  E.Kind := pekMouseMove; E.X := 420.25; E.Y := 230.25;
  Assert.AreEqual('mouse_move 420.2 230.2', FFEventText(E));

  E.Kind := pekMouseMove; E.X := -3.25; E.Y := 0;
  Assert.AreEqual('mouse_move -3.2 0.0', FFEventText(E));

  E.Kind := pekMouseDown; E.Button := bLeft;
  Assert.AreEqual('mouse_down left', FFEventText(E));
  E.Kind := pekMouseDown; E.Button := bRight;
  Assert.AreEqual('mouse_down right', FFEventText(E));
  E.Kind := pekMouseUp; E.Button := bMiddle;
  Assert.AreEqual('mouse_up middle', FFEventText(E));

  E.Kind := pekScroll; E.DX := 3; E.DY := -4;
  Assert.AreEqual('scroll 3 -4', FFEventText(E));

  E.Kind := pekKeyDown; E.Key := 'ctrl';
  Assert.AreEqual('key_down ctrl', FFEventText(E));
  E.Kind := pekKeyUp; E.Key := 'ctrl';
  Assert.AreEqual('key_up ctrl', FFEventText(E));

  E.Kind := pekUnicode; E.Text := 'secret words';
  Assert.AreEqual('unicode 12 chars', FFEventText(E));

  { A surrogate pair counts as one character. }
  S := 'a';
  S := S + Char($D83D);
  S := S + Char($DE00);
  E.Kind := pekUnicode; E.Text := S;
  Assert.AreEqual('unicode 2 chars', FFEventText(E));

  E.Kind := pekSleep; E.Ms := 500;
  Assert.AreEqual('sleep 500', FFEventText(E));
end;

end.