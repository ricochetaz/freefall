unit Test.TalkGate;

interface

uses
  DUnitX.TestFramework;

type
  [TestFixture]
  TFFTalkGateTests = class
  public
    [Test] procedure SpaceAloneNeverEndsTheTalk;
    [Test] procedure FullComboEndsOnSpaceRelease;
    [Test] procedure ComboAlsoEndsWhenCtrlLiftsFirst;
    [Test] procedure BothCtrlKeysHoldTheCombo;
    [Test] procedure StrayKeysNeverEndTheTalk;
    [Test] procedure KeyRepeatIsHarmless;
    [Test] procedure ComboRunsAgainAfterEnding;
    [Test] procedure ResetForgetsHeldKeys;
  end;

implementation

uses
  Freefall.UI.TalkGate;

{ Shorthand: feed one key event and return the break verdict. }
function FeedKeys(var Gate: TFFTalkGate; AKey: Cardinal;
  ADown: Boolean): Boolean;
begin
  Result := Gate.Feed(AKey, ADown);
end;

{ Typing a plain Space anywhere (ask field, another app) must never end a
  talk session: without Ctrl the combo is never up, so no break is ever
  reported. }
procedure TFFTalkGateTests.SpaceAloneNeverEndsTheTalk;
var
  Gate: TFFTalkGate;
begin
  Gate.Reset;
  Assert.IsFalse(FeedKeys(Gate, FFTG_KEY_SPACE, True));
  Assert.IsFalse(FeedKeys(Gate, FFTG_KEY_SPACE, False));
  Assert.IsFalse(Gate.ComboDown);
end;

{ The canonical press-and-hold: Ctrl down, Space down, Space up ends it. }
procedure TFFTalkGateTests.FullComboEndsOnSpaceRelease;
var
  Gate: TFFTalkGate;
begin
  Gate.Reset;
  Assert.IsFalse(FeedKeys(Gate, FFTG_KEY_CTRL_L, True));
  Assert.IsFalse(FeedKeys(Gate, FFTG_KEY_SPACE, True));
  Assert.IsTrue(FeedKeys(Gate, FFTG_KEY_SPACE, False));
  Assert.IsFalse(FeedKeys(Gate, FFTG_KEY_CTRL_L, False));
end;

{ Releasing Ctrl first also breaks the combo; the later Space release must
  not fire a second end. }
procedure TFFTalkGateTests.ComboAlsoEndsWhenCtrlLiftsFirst;
var
  Gate: TFFTalkGate;
begin
  Gate.Reset;
  FeedKeys(Gate, FFTG_KEY_CTRL_L, True);
  FeedKeys(Gate, FFTG_KEY_SPACE, True);
  Assert.IsTrue(FeedKeys(Gate, FFTG_KEY_CTRL_L, False));
  Assert.IsFalse(FeedKeys(Gate, FFTG_KEY_SPACE, False));
end;

{ Two Ctrl keys: the combo lives while any Ctrl is down; it breaks only when
  the last one lifts (or Space goes first). }
procedure TFFTalkGateTests.BothCtrlKeysHoldTheCombo;
var
  Gate: TFFTalkGate;
begin
  Gate.Reset;
  FeedKeys(Gate, FFTG_KEY_CTRL_L, True);
  FeedKeys(Gate, FFTG_KEY_CTRL_R, True);
  Assert.IsFalse(FeedKeys(Gate, FFTG_KEY_SPACE, True));
  Assert.IsFalse(FeedKeys(Gate, FFTG_KEY_CTRL_L, False));
  Assert.IsTrue(FeedKeys(Gate, FFTG_KEY_SPACE, False));
  Assert.IsFalse(FeedKeys(Gate, FFTG_KEY_CTRL_R, False));
end;

{ Keys outside the combo never touch the state; the noise around it leaves
  the combo intact, so lifting its keys still ends the talk exactly once. }
procedure TFFTalkGateTests.StrayKeysNeverEndTheTalk;
var
  Gate: TFFTalkGate;
begin
  Gate.Reset;
  Assert.IsFalse(FeedKeys(Gate, FFTG_KEY_CTRL_L, True));
  Assert.IsFalse(FeedKeys(Gate, $1B, True));
  Assert.IsFalse(FeedKeys(Gate, $1B, False));
  Assert.IsFalse(FeedKeys(Gate, Ord('A'), True));
  Assert.IsFalse(FeedKeys(Gate, FFTG_KEY_SPACE, True));
  Assert.IsTrue(FeedKeys(Gate, FFTG_KEY_SPACE, False));
end;

{ Held keys auto-repeat: repeated Space-downs are idempotent and the single
  release still ends exactly once. }
procedure TFFTalkGateTests.KeyRepeatIsHarmless;
var
  Gate: TFFTalkGate;
begin
  Gate.Reset;
  FeedKeys(Gate, FFTG_KEY_CTRL_L, True);
  FeedKeys(Gate, FFTG_KEY_SPACE, True);
  Assert.IsFalse(FeedKeys(Gate, FFTG_KEY_SPACE, True));
  Assert.IsFalse(FeedKeys(Gate, FFTG_KEY_SPACE, True));
  Assert.IsTrue(FeedKeys(Gate, FFTG_KEY_SPACE, False));
  Assert.IsFalse(FeedKeys(Gate, FFTG_KEY_SPACE, False));
end;

{ After a break the gate is ready for the next press-and-hold cycle. }
procedure TFFTalkGateTests.ComboRunsAgainAfterEnding;
var
  Gate: TFFTalkGate;
begin
  Gate.Reset;
  FeedKeys(Gate, FFTG_KEY_CTRL_L, True);
  FeedKeys(Gate, FFTG_KEY_SPACE, True);
  Assert.IsTrue(FeedKeys(Gate, FFTG_KEY_SPACE, False));
  FeedKeys(Gate, FFTG_KEY_CTRL_L, False);
  FeedKeys(Gate, FFTG_KEY_CTRL_L, True);
  FeedKeys(Gate, FFTG_KEY_SPACE, True);
  Assert.IsTrue(FeedKeys(Gate, FFTG_KEY_SPACE, False));
end;

{ Reset forgets everything held: a stale combo cannot fire a break later. }
procedure TFFTalkGateTests.ResetForgetsHeldKeys;
var
  Gate: TFFTalkGate;
begin
  Gate.Reset;
  FeedKeys(Gate, FFTG_KEY_CTRL_L, True);
  FeedKeys(Gate, FFTG_KEY_SPACE, True);
  Gate.Reset;
  Assert.IsFalse(FeedKeys(Gate, FFTG_KEY_SPACE, False));
  Assert.IsFalse(FeedKeys(Gate, FFTG_KEY_CTRL_L, False));
end;

end.