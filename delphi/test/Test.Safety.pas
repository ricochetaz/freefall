unit Test.Safety;

{ Port of the safety.rs goldens: two Escapes inside the window kill, a slow
  first Escape restarts the window, agent-tagged input is ignored while user
  input interrupts only the busy agent, mouse moves count only inside the
  0.25 s window, the kill reason sticks and resets, and the confirmation
  default denies. Headless, no Win32. }

interface

uses
  DUnitX.TestFramework;

type
  [TestFixture]
  TSafetyTests = class
  public
    [Test] procedure EscapeTwiceWithinASecondKills;
    [Test] procedure AgentInputIsIgnoredAndUserInputInterrupts;
    [Test] procedure TaggedEscapeNeverKills;
    [Test] procedure EscapeWindowIsInclusiveAndRejectsGoingBack;
    [Test] procedure MouseMovesCountOnlyInsideTheWindow;
    [Test] procedure BusyAgentSeesEveryKind;
    [Test] procedure KillSwitchReasonSticksAndResets;
    [Test] procedure ConfirmPolicyDefaultsToDeny;
  end;

implementation

uses
  System.SysUtils, Freefall.Safety;

function UserEvent(AKind: TFFUserEventKind; ATag: Int64; AT: Double): TFFUserEvent;
var
  E: TFFUserEvent;
begin
  E.Kind := AKind;
  E.Tag := ATag;
  E.At := AT;
  Result := E;
end;

procedure TSafetyTests.EscapeTwiceWithinASecondKills;
var
  A: TFFInputArbiter;
begin
  A := TFFInputArbiter.Create;
  try
    Assert.IsTrue(A.Observe(UserEvent(ukekKeyDownEscape, 0, 0.0), False) = ddIgnore);
    { Too slow: the first Escape restarts the window. }
    Assert.IsTrue(A.Observe(UserEvent(ukekKeyDownEscape, 0, 1.5), False) = ddIgnore);
    Assert.IsTrue(A.Observe(UserEvent(ukekKeyDownEscape, 0, 2.2), True) = ddKillAll);
    Assert.IsTrue(A.Kill.Stopped);
    Assert.IsTrue(A.Kill.Reason = 'Esc pressed twice');
  finally
    A.Free;
  end;
end;

procedure TSafetyTests.AgentInputIsIgnoredAndUserInputInterrupts;
var
  A: TFFInputArbiter;
begin
  A := TFFInputArbiter.Create;
  try
    Assert.IsTrue(A.Observe(UserEvent(ukekMouseDown, FFEventTag, 0.0), True) = ddIgnore);
    Assert.IsTrue(A.Observe(UserEvent(ukekMouseDown, 0, 0.1), True) = ddInterrupt);
    Assert.IsTrue(A.Observe(UserEvent(ukekKeyDown, 0, 0.2), False) = ddIgnore);
    Assert.IsTrue(A.Observe(UserEvent(ukekMouseMove, 0, 1.0), True) = ddIgnore);
    Assert.IsTrue(A.Observe(UserEvent(ukekMouseMove, 0, 1.1), True) = ddIgnore);
    Assert.IsTrue(A.Observe(UserEvent(ukekMouseMove, 0, 1.2), True) = ddInterrupt);
  finally
    A.Free;
  end;
end;

procedure TSafetyTests.TaggedEscapeNeverKills;
var
  A: TFFInputArbiter;
begin
  A := TFFInputArbiter.Create;
  try
    Assert.IsTrue(A.Observe(UserEvent(ukekKeyDownEscape, FFEventTag, 0.0), True) = ddIgnore);
    Assert.IsTrue(A.Observe(UserEvent(ukekKeyDownEscape, FFEventTag, 0.1), True) = ddIgnore);
    Assert.IsFalse(A.Kill.Stopped);
  finally
    A.Free;
  end;
end;

procedure TSafetyTests.EscapeWindowIsInclusiveAndRejectsGoingBack;
var
  A, B: TFFInputArbiter;
begin
  A := TFFInputArbiter.Create;
  try
    Assert.IsTrue(A.Observe(UserEvent(ukekKeyDownEscape, 0, 0.0), False) = ddIgnore);
    { Exactly the window: still a kill. }
    Assert.IsTrue(A.Observe(UserEvent(ukekKeyDownEscape, 0, 1.0), False) = ddKillAll);
    Assert.IsTrue(A.Kill.Stopped);
  finally
    A.Free;
  end;

  B := TFFInputArbiter.Create;
  try
    Assert.IsTrue(B.Observe(UserEvent(ukekKeyDownEscape, 0, 0.0), False) = ddIgnore);
    { Time went backwards: no trigger, the marker moves back. }
    Assert.IsTrue(B.Observe(UserEvent(ukekKeyDownEscape, 0, -0.5), False) = ddIgnore);
    { 0.5 - (-0.5) = 1.0, exactly the window again: kill. }
    Assert.IsTrue(B.Observe(UserEvent(ukekKeyDownEscape, 0, 0.5), True) = ddKillAll);
  finally
    B.Free;
  end;
end;

procedure TSafetyTests.MouseMovesCountOnlyInsideTheWindow;
var
  A: TFFInputArbiter;
begin
  A := TFFInputArbiter.Create;
  try
    Assert.IsTrue(A.Observe(UserEvent(ukekMouseMove, 0, 0.0), True) = ddIgnore);
    { 0.0 fell out of the 0.25 s window. }
    Assert.IsTrue(A.Observe(UserEvent(ukekMouseMove, 0, 1.0), True) = ddIgnore);
    Assert.IsTrue(A.Observe(UserEvent(ukekMouseMove, 0, 1.1), True) = ddIgnore);
    Assert.IsTrue(A.Observe(UserEvent(ukekMouseMove, 0, 1.2), True) = ddInterrupt);
  finally
    A.Free;
  end;

  A := TFFInputArbiter.Create;
  try
    { An idle machine ignores every move, however many. }
    Assert.IsTrue(A.Observe(UserEvent(ukekMouseMove, 0, 5.0), False) = ddIgnore);
    Assert.IsTrue(A.Observe(UserEvent(ukekMouseMove, 0, 5.1), False) = ddIgnore);
    Assert.IsTrue(A.Observe(UserEvent(ukekMouseMove, 0, 5.2), False) = ddIgnore);
  finally
    A.Free;
  end;
end;

procedure TSafetyTests.BusyAgentSeesEveryKind;
var
  A: TFFInputArbiter;
begin
  A := TFFInputArbiter.Create;
  try
    Assert.IsTrue(A.Observe(UserEvent(ukekKeyDown, 0, 0.1), True) = ddInterrupt);
    Assert.IsTrue(A.Observe(UserEvent(ukekMouseDown, 0, 0.2), True) = ddInterrupt);
    Assert.IsTrue(A.Observe(UserEvent(ukekScroll, 0, 0.3), True) = ddInterrupt);
    Assert.IsTrue(A.Observe(UserEvent(ukekKeyUp, 0, 0.4), True) = ddIgnore);
    Assert.IsTrue(A.Observe(UserEvent(ukekMouseUp, 0, 0.5), True) = ddIgnore);
  finally
    A.Free;
  end;
end;

procedure TSafetyTests.KillSwitchReasonSticksAndResets;
var
  K: TFFKillSwitch;
begin
  K := FFKillSwitchNew;
  Assert.IsTrue(K.OnEscape(0.0) = False);
  Assert.IsFalse(K.Stopped);
  Assert.IsTrue(K.OnEscape(0.9) = True);
  Assert.IsTrue(K.Stopped);
  Assert.IsTrue(K.Reason = 'Esc pressed twice');
  { A later trigger keeps the first reason. }
  K.Trigger('user closed the window');
  Assert.IsTrue(K.Reason = 'Esc pressed twice');
  K.Reset;
  Assert.IsFalse(K.Stopped);
  Assert.IsTrue(K.Reason = '');
  { Window restarted from scratch. }
  Assert.IsTrue(K.OnEscape(0.0) = False);
  Assert.IsTrue(K.OnEscape(0.9) = True);
end;

procedure TSafetyTests.ConfirmPolicyDefaultsToDeny;
begin
  Assert.IsTrue(FFConfirmPolicyDefault = cpDeny);
end;

end.