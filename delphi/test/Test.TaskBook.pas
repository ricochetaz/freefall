unit Test.TaskBook;

{ The task book: run keys, prepend-on-first-sight, in-place updates, the
   end stamp, session-scoped active lookup, the recent list and the 200-cap
   retention rules. Mirrors TaskBook from app/Sources/FreefallApp/AppState.swift. }

interface

uses
  DUnitX.TestFramework;

type
  [TestFixture]
  TTaskBookTests = class
  public
    [Test]
    procedure AFirstSeenTaskLandsAtTheFront;
    [Test]
    procedure ASecondTaskPrependsOverTheFirst;
    [Test]
    procedure ASeenRunAgainUpdatesInPlace;
    [Test]
    procedure NotesOnlyReplaceWhenPresent;
    [Test]
    procedure EndingStampsOnceForDoneAndStopped;
    [Test]
    procedure SameIdInDifferentSessionsAreSeparateRuns;
    [Test]
    procedure RunKeyJoinsSessionAndTask;
    [Test]
    procedure ActiveIndexIsScopedToTheSession;
    [Test]
    procedure RecentTakesTheFirstThreeNonActive;
    [Test]
    procedure FinishedHistoryIsCappedAt200;
    [Test]
    procedure UnfinishedCurrentSessionSurvivesTheCap;
    [Test]
    procedure UnfinishedOldSessionConsumesCapSlots;
  end;

implementation

uses
  System.SysUtils, Freefall.Protocol.Types, Freefall.UI.TaskBook;

function HasRun(const Book: TFFTaskBook; const ARun: string): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to Book.Count - 1 do
    if Book.RecordAt(I).Run = ARun then
      Exit(True);
end;

procedure TTaskBookTests.AFirstSeenTaskLandsAtTheFront;
var
  Book: TFFTaskBook;
  R: TFFTaskRecord;
  Notes: TFFStringArray;
begin
  Book := TFFTaskBook.Create;
  try
    Notes := nil;
    Book.Update('t1', 'active', 'open file', False, Notes, 's', 'dry-run', 45000.25);
    Assert.IsTrue(Book.Count = 1, 'one record');
    R := Book.RecordAt(0);
    Assert.IsTrue(R.Id <> '', 'its own id');
    Assert.IsTrue(R.Run = 's/t1', 'run key');
    Assert.IsTrue(R.Title = 'open file', R.Title);
    Assert.IsTrue(R.State = 'active', R.State);
    Assert.IsTrue(R.Started = 45000.25, 'started at the update time');
    Assert.IsFalse(R.HasEnded, 'still running');
    Assert.IsTrue(R.Mode = 'dry-run', 'mode at first sight');
    Assert.IsTrue(Length(R.Notes) = 0, 'no notes');
  finally
    Book.Free;
  end;
end;

procedure TTaskBookTests.ASecondTaskPrependsOverTheFirst;
var
  Book: TFFTaskBook;
  Notes: TFFStringArray;
begin
  Book := TFFTaskBook.Create;
  try
    Notes := nil;
    Book.Update('t1', 'active', 'first', False, Notes, 's', 'dry-run', 100.0);
    Book.Update('t2', 'queued', 'second', False, Notes, 's', 'dry-run', 101.0);
    Assert.IsTrue(Book.Count = 2, 'two records');
    Assert.IsTrue(Book.RecordAt(0).Run = 's/t2', 'newest at the front');
    Assert.IsTrue(Book.RecordAt(1).Run = 's/t1', 'older behind it');
  finally
    Book.Free;
  end;
end;

procedure TTaskBookTests.ASeenRunAgainUpdatesInPlace;
var
  Book: TFFTaskBook;
  Notes: TFFStringArray;
  OldId: string;
begin
  Book := TFFTaskBook.Create;
  try
    Notes := nil;
    Book.Update('t1', 'active', 'first', False, Notes, 's', 'dry-run', 100.0);
    Book.Update('t2', 'queued', 'second', False, Notes, 's', 'dry-run', 101.0);
    OldId := Book.RecordAt(1).Id;
    Book.Update('t1', 'done', 'renamed', False, Notes, 's', 'dry-run', 102.0);
    Assert.IsTrue(Book.Count = 2, 'no duplicate');
    Assert.IsTrue(Book.RecordAt(1).Run = 's/t1', 'same slot');
    Assert.IsTrue(Book.RecordAt(1).State = 'done', 'state moved on');
    Assert.IsTrue(Book.RecordAt(1).Title = 'renamed', 'title updated');
    Assert.IsTrue(Book.RecordAt(1).Id = OldId, 'id kept');
    Assert.IsTrue(Book.RecordAt(1).Started = 100.0, 'started kept');
  finally
    Book.Free;
  end;
end;

procedure TTaskBookTests.NotesOnlyReplaceWhenPresent;
var
  Book: TFFTaskBook;
  Notes: TFFStringArray;
begin
  Book := TFFTaskBook.Create;
  try
    SetLength(Notes, 1);
    Notes[0] := 'note one';
    Book.Update('t1', 'active', 'x', True, Notes, 's', 'dry-run', 100.0);
    Assert.IsTrue(Book.RecordAt(0).Notes[0] = 'note one', 'notes stored');
    { Frames without notes keep what the record already had. }
    Book.Update('t1', 'active', 'y', False, Notes, 's', 'dry-run', 101.0);
    Assert.IsTrue(Book.RecordAt(0).Notes[0] = 'note one', 'notes kept');
    { An explicit empty list clears them. }
    SetLength(Notes, 0);
    Book.Update('t1', 'active', 'z', True, Notes, 's', 'dry-run', 102.0);
    Assert.IsTrue(Length(Book.RecordAt(0).Notes) = 0, 'notes cleared');
  finally
    Book.Free;
  end;
end;

procedure TTaskBookTests.EndingStampsOnceForDoneAndStopped;
var
  Book: TFFTaskBook;
  Notes: TFFStringArray;
begin
  Book := TFFTaskBook.Create;
  try
    Notes := nil;
    Book.Update('t1', 'done', 'a', False, Notes, 's', 'dry-run', 100.0);
    Assert.IsTrue(Book.RecordAt(0).HasEnded, 'done ends at once');
    Assert.IsTrue(Book.RecordAt(0).Ended = 100.0, 'stamped');
    Book.Update('t1', 'done', 'a', False, Notes, 's', 'dry-run', 200.0);
    Assert.IsTrue(Book.RecordAt(0).Ended = 100.0, 'never restamped');

    Book.Update('t2', 'stopped', 'b', False, Notes, 's', 'dry-run', 300.0);
    Assert.IsTrue(Book.RecordAt(0).HasEnded, 'stopped also ends');
    Assert.IsTrue(Book.RecordAt(0).Ended = 300.0, 'stamped at its own time');

    Book.Update('t3', 'active', 'c', False, Notes, 's', 'dry-run', 400.0);
    Assert.IsFalse(Book.RecordAt(0).HasEnded, 'active never ends');
  finally
    Book.Free;
  end;
end;

procedure TTaskBookTests.SameIdInDifferentSessionsAreSeparateRuns;
var
  Book: TFFTaskBook;
  Notes: TFFStringArray;
begin
  Book := TFFTaskBook.Create;
  try
    Notes := nil;
    Book.Update('t1', 'active', 'a-run', False, Notes, 'a', 'dry-run', 100.0);
    Book.Update('t1', 'active', 'b-run', False, Notes, 'b', 'dry-run', 101.0);
    Assert.IsTrue(Book.Count = 2, 'two runs, same bare id');
    Book.Update('t1', 'done', 'a-run', False, Notes, 'a', 'dry-run', 102.0);
    Assert.IsTrue(Book.RecordAt(1).State = 'done', 'a finished');
    Assert.IsTrue(Book.RecordAt(0).State = 'active', 'b untouched');
    Assert.IsTrue(HasRun(Book, 'a/t1'), 'a run key');
    Assert.IsTrue(HasRun(Book, 'b/t1'), 'b run key');
  finally
    Book.Free;
  end;
end;

procedure TTaskBookTests.RunKeyJoinsSessionAndTask;
begin
  Assert.IsTrue(FFRunKey('s', '7') = 's/7', 'session and task');
  Assert.IsTrue(FFRunKey('', '7') = '/7', 'empty session keeps the slash');
  Assert.IsTrue(FFRunKey('s', '') = 's/', 'prefix form');
end;

procedure TTaskBookTests.ActiveIndexIsScopedToTheSession;
var
  Book: TFFTaskBook;
  Notes: TFFStringArray;
begin
  Book := TFFTaskBook.Create;
  try
    Notes := nil;
    Book.Update('t1', 'active', 'a', False, Notes, 'a', 'dry-run', 100.0);
    Book.Update('t9', 'active', 'b', False, Notes, 'b', 'dry-run', 101.0);
    Assert.IsTrue(Book.ActiveIndex('b') = 0, 'newest session active first');
    Assert.IsTrue(Book.ActiveIndex('a') = 1, 'older session found');
    Assert.IsTrue(Book.ActiveIndex('c') = -1, 'no task of that session');
    Book.Update('t1', 'done', 'a', False, Notes, 'a', 'dry-run', 102.0);
    Assert.IsTrue(Book.ActiveIndex('a') = -1, 'stale active not returned');
    Assert.IsTrue(Book.ActiveIndex('b') = 0, 'other session untouched');
  finally
    Book.Free;
  end;
end;

procedure TTaskBookTests.RecentTakesTheFirstThreeNonActive;
var
  Book: TFFTaskBook;
  Notes: TFFStringArray;
  Recent: TFFTaskRecords;
begin
  Book := TFFTaskBook.Create;
  try
    Notes := nil;
    Book.Update('r1', 'active', 'x', False, Notes, 's', 'dry-run', 100.0);
    Book.Update('r2', 'queued', 'x', False, Notes, 's', 'dry-run', 101.0);
    Book.Update('r3', 'done', 'x', False, Notes, 's', 'dry-run', 102.0);
    Book.Update('r4', 'active', 'x', False, Notes, 's', 'dry-run', 103.0);
    Book.Update('r5', 'done', 'x', False, Notes, 's', 'dry-run', 104.0);
    { List order: r5 r4 r3 r2 r1; active rows skipped, cap honoured. }
    Recent := Book.Recent(FFRecentCount);
    Assert.IsTrue(Length(Recent) = 3, 'capped');
    Assert.IsTrue(Recent[0].Run = 's/r5', 'newest first');
    Assert.IsTrue(Recent[1].Run = 's/r3', 'active row skipped');
    Assert.IsTrue(Recent[2].Run = 's/r2', 'queued still a recent row');
    Assert.IsTrue(Length(Book.Recent(0)) = 0, 'zero cap');
  finally
    Book.Free;
  end;
end;

procedure TTaskBookTests.FinishedHistoryIsCappedAt200;
var
  Book: TFFTaskBook;
  Notes: TFFStringArray;
  I: Integer;
begin
  Book := TFFTaskBook.Create;
  try
    Notes := nil;
    for I := 1 to 250 do
      Book.Update('t' + IntToStr(I), 'done', 'task', False, Notes,
        's', 'dry-run', 1000.0 + I);
    Assert.IsTrue(Book.Count = FFHistoryCap, 'capped at 200');
    Assert.IsTrue(HasRun(Book, 's/t250'), 'newest kept');
    Assert.IsTrue(not HasRun(Book, 's/t1'), 'oldest dropped');
    Assert.IsTrue(HasRun(Book, 's/t51'), 'the 200th newest kept');
    Assert.IsTrue(not HasRun(Book, 's/t50'), 'one past the cap dropped');
  finally
    Book.Free;
  end;
end;

procedure TTaskBookTests.UnfinishedCurrentSessionSurvivesTheCap;
var
  Book: TFFTaskBook;
  Notes: TFFStringArray;
  I: Integer;
begin
  Book := TFFTaskBook.Create;
  try
    Notes := nil;
    for I := 1 to 250 do
      Book.Update('t' + IntToStr(I), 'done', 'task', False, Notes,
        's', 'dry-run', 1000.0 + I);
    Book.Update('live', 'active', 'live task', False, Notes,
      's', 'dry-run', 2000.0);
    Assert.IsTrue(Book.Count = FFHistoryCap + 1, 'unfinished row extra');
    Assert.IsTrue(Book.ActiveIndex('s') = 0, 'the live task is active');
    Assert.IsTrue(HasRun(Book, 's/live'), 'never dropped');
  finally
    Book.Free;
  end;
end;

procedure TTaskBookTests.UnfinishedOldSessionConsumesCapSlots;
var
  Book: TFFTaskBook;
  Notes: TFFStringArray;
  I: Integer;
begin
  { 200 finished records of an old session, then one unfinished row that can
    never finish: it must count toward the cap instead of living forever. }
  Book := TFFTaskBook.Create;
  try
    Notes := nil;
    for I := 1 to 200 do
      Book.Update('t' + IntToStr(I), 'done', 'task', False, Notes,
        'old', 'dry-run', 1000.0 + I);
    Assert.IsTrue(Book.Count = FFHistoryCap, 'filled to the cap');
    Book.Update('u', 'active', 'stuck', False, Notes,
      'old2', 'dry-run', 2000.0);
    Assert.IsTrue(Book.Count = FFHistoryCap + 1, 'stuck row sits on top');
    { One more event under a third session: the stuck row is now counted,
      and the oldest finished records pay for it. }
    Book.Update('v', 'done', 'fresh', False, Notes,
      'new', 'dry-run', 3000.0);
    Assert.IsTrue(Book.Count = FFHistoryCap, 'cap still 200');
    Assert.IsTrue(HasRun(Book, 'old2/u'), 'the counted row stayed');
  finally
    Book.Free;
  end;
end;

end.