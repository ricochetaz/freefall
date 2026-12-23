unit Test.Buddy;

{ Buddy indicator: wire label -> state mapping, display words, and the menu bar
  activity decisions (mic-driven display label, busy flag). Mirrors BuddyState
  from Theme.swift and MenuBarActivity from AppState.swift. }

interface

uses
  DUnitX.TestFramework;

type
  [TestFixture]
  TBuddyTests = class
  public
    [Test]
    procedure TheFiveKnownLabelsMapOneToOne;
    [Test]
    procedure AnythingElseCollapsesToIdle;
    [Test]
    procedure WordsMatchTheDisplayStrings;
    [Test]
    procedure IdleWordIsEmpty;
    [Test]
    procedure TheMicDecidesOnlyIdleAndListening;
    [Test]
    procedure OtherStatesPassThroughTheDisplayUnchanged;
    [Test]
    procedure AnOpenMicMakesItActive;
    [Test]
    procedure BusyStatesAreActiveWithoutTheMic;
    [Test]
    procedure QuietStatesStayInactiveWithoutTheMic;
  end;

implementation

uses
  Freefall.UI.Buddy;

procedure TBuddyTests.TheFiveKnownLabelsMapOneToOne;
begin
  Assert.IsTrue(FFBuddyStateFromLabel('Listening') = bsListening, 'Listening');
  Assert.IsTrue(FFBuddyStateFromLabel('Thinking') = bsThinking, 'Thinking');
  Assert.IsTrue(FFBuddyStateFromLabel('Working') = bsWorking, 'Working');
  Assert.IsTrue(FFBuddyStateFromLabel('Paused') = bsPaused, 'Paused');
  Assert.IsTrue(FFBuddyStateFromLabel('Waiting for you') = bsWaiting,
    'Waiting for you');
end;

procedure TBuddyTests.AnythingElseCollapsesToIdle;
begin
  Assert.IsTrue(FFBuddyStateFromLabel('Idle') = bsIdle, 'Idle example word');
  Assert.IsTrue(FFBuddyStateFromLabel('') = bsIdle, 'empty label');
  Assert.IsTrue(FFBuddyStateFromLabel('listening') = bsIdle, 'case matters');
  Assert.IsTrue(FFBuddyStateFromLabel('Error') = bsIdle, 'not a wire label');
  Assert.IsTrue(FFBuddyStateFromLabel(' Done ') = bsIdle, 'no trimming');
end;

procedure TBuddyTests.WordsMatchTheDisplayStrings;
begin
  Assert.IsTrue(FFBuddyStateWord(bsListening) = 'Listening', 'listening');
  Assert.IsTrue(FFBuddyStateWord(bsThinking) = 'Thinking', 'thinking');
  Assert.IsTrue(FFBuddyStateWord(bsWorking) = 'Working', 'working');
  Assert.IsTrue(FFBuddyStateWord(bsWaiting) = 'Waiting for you', 'waiting');
  Assert.IsTrue(FFBuddyStateWord(bsPaused) = 'Paused', 'paused');
  Assert.IsTrue(FFBuddyStateWord(bsError) = 'Error', 'error');
  Assert.IsTrue(FFBuddyStateWord(bsDone) = 'Done', 'done');
end;

procedure TBuddyTests.IdleWordIsEmpty;
begin
  Assert.IsTrue(FFBuddyStateWord(bsIdle) = '', 'idle prints nothing');
end;

procedure TBuddyTests.TheMicDecidesOnlyIdleAndListening;
var
  A: TFFMenuBarActivity;
begin
  A.State := bsListening;
  A.MicrophoneOpen := True;
  Assert.IsTrue(A.DisplayLabel = bsListening, 'listening with the mic stays');
  A.MicrophoneOpen := False;
  Assert.IsTrue(A.DisplayLabel = bsIdle, 'listening without the mic goes idle');
  A.State := bsIdle;
  A.MicrophoneOpen := True;
  Assert.IsTrue(A.DisplayLabel = bsListening, 'idle with the mic shows listening');
  A.MicrophoneOpen := False;
  Assert.IsTrue(A.DisplayLabel = bsIdle, 'idle stays idle');
end;

procedure TBuddyTests.OtherStatesPassThroughTheDisplayUnchanged;
var
  States: array[0..4] of TFFBuddyState;
  A: TFFMenuBarActivity;
  I: Integer;
begin
  States[0] := bsThinking;
  States[1] := bsWorking;
  States[2] := bsWaiting;
  States[3] := bsPaused;
  States[4] := bsError;
  for I := 0 to High(States) do
  begin
    A.State := States[I];
    A.MicrophoneOpen := True;
    Assert.IsTrue(A.DisplayLabel = States[I], 'passes with the mic open');
    A.MicrophoneOpen := False;
    Assert.IsTrue(A.DisplayLabel = States[I], 'passes with the mic closed');
  end;
end;

procedure TBuddyTests.AnOpenMicMakesItActive;
var
  States: array[0..7] of TFFBuddyState;
  A: TFFMenuBarActivity;
  I: Integer;
begin
  States[0] := bsIdle;
  States[1] := bsListening;
  States[2] := bsThinking;
  States[3] := bsWorking;
  States[4] := bsWaiting;
  States[5] := bsPaused;
  States[6] := bsError;
  States[7] := bsDone;
  A.MicrophoneOpen := True;
  for I := 0 to High(States) do
  begin
    A.State := States[I];
    Assert.IsTrue(A.IsActive, 'mic open is busy');
  end;
end;

procedure TBuddyTests.BusyStatesAreActiveWithoutTheMic;
var
  States: array[0..2] of TFFBuddyState;
  A: TFFMenuBarActivity;
  I: Integer;
begin
  States[0] := bsThinking;
  States[1] := bsWorking;
  States[2] := bsWaiting;
  A.MicrophoneOpen := False;
  for I := 0 to High(States) do
  begin
    A.State := States[I];
    Assert.IsTrue(A.IsActive, 'a busy label is busy itself');
  end;
end;

procedure TBuddyTests.QuietStatesStayInactiveWithoutTheMic;
var
  States: array[0..4] of TFFBuddyState;
  A: TFFMenuBarActivity;
  I: Integer;
begin
  States[0] := bsIdle;
  States[1] := bsListening;
  States[2] := bsPaused;
  States[3] := bsError;
  States[4] := bsDone;
  A.MicrophoneOpen := False;
  for I := 0 to High(States) do
  begin
    A.State := States[I];
    Assert.IsFalse(A.IsActive, 'quiet without the mic');
  end;
end;

end.