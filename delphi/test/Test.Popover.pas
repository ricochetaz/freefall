unit Test.Popover;

{ The popover presenter: mode words and the consent fallback, the header
  status word, elapsed/duration/ago wording and the recent-row assembly.
  Mirrors PopoverView.swift (statusText, elapsed, ago, recent), Components.swift
  (InputMode.title/.note, formatDuration) and AppState.swift (mode init,
  driveConsent fallback, TaskRecord.landed). }

interface

uses
  DUnitX.TestFramework;

type
  [TestFixture]
  TPopoverTests = class
  public
    [Test]
    procedure TheFourModesAreTheWireWords;
    [Test]
    procedure UnknownModeFallsBackToBackground;
    [Test]
    procedure ModeTitlesMatchTheSwitcherLabels;
    [Test]
    procedure ModeNotesMatchThePopoverHints;
    [Test]
    procedure DriveWithoutConsentFallsBackToBackground;
    [Test]
    procedure StatusWordFollowsTheConnectionAndBuddy;
    [Test]
    procedure ElapsedIsMinutesAndPaddedSeconds;
    [Test]
    procedure DurationStepsLikeTheSwiftFormatter;
    [Test]
    procedure AgoUsesMinutesUnderAnHour;
    [Test]
    procedure AgoUsesHoursAndWeekdayNames;
    [Test]
    procedure WeekdayNamesArePinnedToCalendarDates;
    [Test]
    procedure LandedIsExactlyTheDoneState;
    [Test]
    procedure RecentLineCarriesTitleGlyphAndWords;
  end;

implementation

uses
  System.SysUtils, Freefall.UI.Popover, Freefall.UI.TaskBook;

procedure TPopoverTests.TheFourModesAreTheWireWords;
begin
  Assert.IsTrue(FFModeIsKnown(FFModeDryRun), 'dry-run');
  Assert.IsTrue(FFModeIsKnown(FFModeBackground), 'background');
  Assert.IsTrue(FFModeIsKnown(FFModeDrive), 'drive');
  Assert.IsTrue(FFModeIsKnown(FFModeGuide), 'guide');
  Assert.IsTrue(not FFModeIsKnown('Fast'), 'no such mode');
  Assert.IsTrue(not FFModeIsKnown(''), 'empty');
  Assert.IsTrue(not FFModeIsKnown('DRIVE'), 'case matters');
end;

procedure TPopoverTests.UnknownModeFallsBackToBackground;
begin
  Assert.IsTrue(FFModeOrDefault('') = FFModeBackground, 'empty is background');
  Assert.IsTrue(FFModeOrDefault('nope') = FFModeBackground, 'garbage is background');
  Assert.IsTrue(FFModeOrDefault(FFModeDrive) = FFModeDrive, 'drive stays drive');
end;

procedure TPopoverTests.ModeTitlesMatchTheSwitcherLabels;
begin
  Assert.IsTrue(FFModeTitle(FFModeDryRun) = 'Dry-run', 'dry-run title');
  Assert.IsTrue(FFModeTitle(FFModeBackground) = 'Background', 'background title');
  Assert.IsTrue(FFModeTitle(FFModeDrive) = 'Drive', 'drive title');
  Assert.IsTrue(FFModeTitle(FFModeGuide) = 'Guide', 'guide title');
  Assert.IsTrue(FFModeTitle('nope') = '', 'unknown has no title');
end;

procedure TPopoverTests.ModeNotesMatchThePopoverHints;
begin
  Assert.IsTrue(FFModeNote(FFModeDryRun) =
    'Shows what it would do. Nothing is clicked.', 'dry-run note');
  Assert.IsTrue(FFModeNote(FFModeBackground) =
    'Acts in your apps while you keep working. Your pointer stays put.',
    'background note');
  Assert.IsTrue(FFModeNote(FFModeDrive) =
    'Uses your real mouse and keyboard. Move to take over.', 'drive note');
  Assert.IsTrue(FFModeNote(FFModeGuide) =
    'Explains, points and draws. You do the clicking; it never acts.',
    'guide note');
  Assert.IsTrue(FFModeNote('nope') = '', 'unknown has no note');
end;

procedure TPopoverTests.DriveWithoutConsentFallsBackToBackground;
begin
  Assert.IsTrue(FFModeAfterConsent(FFModeDrive, False) = FFModeBackground,
    'drive needs consent');
  Assert.IsTrue(FFModeAfterConsent(FFModeDrive, True) = FFModeDrive,
    'consent keeps drive');
  Assert.IsTrue(FFModeAfterConsent(FFModeBackground, False) = FFModeBackground,
    'other modes pass through');
  Assert.IsTrue(FFModeAfterConsent('nope', False) = 'nope',
    'unknown passes through');
end;

procedure TPopoverTests.StatusWordFollowsTheConnectionAndBuddy;
begin
  Assert.IsTrue(FFStatusWord(csOff, 'Working') = FFStatusOff, 'off');
  Assert.IsTrue(FFStatusWord(csConnecting, '') = FFStatusConnecting,
    'connecting');
  Assert.IsTrue(FFStatusWord(csUnreachable, 'Done') = FFStatusUnreachable,
    'unreachable');
  Assert.IsTrue(FFStatusWord(csConnected, 'Working') = 'Working',
    'buddy word wins while connected');
  Assert.IsTrue(FFStatusWord(csConnected, '') = FFStatusReady,
    'idle buddy shows ready');
end;

procedure TPopoverTests.ElapsedIsMinutesAndPaddedSeconds;
begin
  Assert.IsTrue(FFElapsedText(0) = '0:00', 'zero');
  Assert.IsTrue(FFElapsedText(65) = '1:05', '65 seconds');
  Assert.IsTrue(FFElapsedText(3661) = '61:01', 'no hour rollover');
  Assert.IsTrue(FFElapsedText(59.9) = '0:59', 'fractions truncate');
  Assert.IsTrue(FFElapsedText(-5) = '0:00', 'negative clamps');
end;

procedure TPopoverTests.DurationStepsLikeTheSwiftFormatter;
begin
  Assert.IsTrue(FFDurationText(0) = '0.0 s', 'zero');
  Assert.IsTrue(FFDurationText(4.5) = '4.5 s', 'tenths');
  Assert.IsTrue(FFDurationText(4.04) = '4.0 s', 'rounds to the tenth');
  Assert.IsTrue(FFDurationText(30) = '30 s', 'seconds');
  Assert.IsTrue(FFDurationText(59.6) = '60 s', 'seconds round up');
  Assert.IsTrue(FFDurationText(600) = '10 min', 'minutes');
  Assert.IsTrue(FFDurationText(3599) = '60 min', 'boundary rounds up');
  Assert.IsTrue(FFDurationText(10800) = '3 h', 'hours');
  Assert.IsTrue(FFDurationText(-3) = '0.0 s', 'negative clamps');
end;

procedure TPopoverTests.AgoUsesMinutesUnderAnHour;
var
  T0: TDateTime;
begin
  T0 := EncodeDate(2026, 1, 5);
  Assert.IsTrue(FFAgoText(T0, T0) = '1 m', 'zero clamps to one minute');
  Assert.IsTrue(FFAgoText(T0, T0 + EncodeTime(0, 0, 59, 0)) = '1 m',
    '59 seconds shows one minute');
  Assert.IsTrue(FFAgoText(T0, T0 + EncodeTime(0, 5, 0, 0)) = '5 m',
    'five minutes');
  Assert.IsTrue(FFAgoText(T0, T0 + EncodeTime(0, 59, 0, 0)) = '59 m',
    '59 minutes');
  Assert.IsTrue(FFAgoText(T0, T0 + EncodeTime(1, 0, 0, 0)) = '1 h',
    'one hour flips to the hour branch');
end;

procedure TPopoverTests.AgoUsesHoursAndWeekdayNames;
var
  T0: TDateTime;
begin
  T0 := EncodeDate(2026, 12, 16);
  Assert.IsTrue(FFAgoText(T0, T0 + EncodeTime(2, 0, 0, 0)) = '2 h', 'two hours');
  Assert.IsTrue(FFAgoText(T0, EncodeDate(2026, 12, 23)) = 'Wed',
    'a week old shows the weekday of the start');
end;

procedure TPopoverTests.WeekdayNamesArePinnedToCalendarDates;
begin
  Assert.IsTrue(FFWeekdayName(EncodeDate(2026, 12, 23)) = 'Wed',
    '23 Dec 2026 is a Wednesday');
  Assert.IsTrue(FFWeekdayName(EncodeDate(2026, 12, 20)) = 'Sun',
    '20 Dec 2026 is a Sunday');
  Assert.IsTrue(FFWeekdayName(EncodeDate(2000, 1, 1)) = 'Sat',
    '1 Jan 2000 is a Saturday');
end;

procedure TPopoverTests.LandedIsExactlyTheDoneState;
begin
  Assert.IsTrue(FFLanded('done'), 'done lands');
  Assert.IsTrue(not FFLanded('stopped'), 'stopped does not');
  Assert.IsTrue(not FFLanded('active'), 'active does not');
  Assert.IsTrue(not FFLanded('queued'), 'queued does not');
  Assert.IsTrue(not FFLanded(''), 'empty does not');
end;

procedure TPopoverTests.RecentLineCarriesTitleGlyphAndWords;
var
  Rec: TFFTaskRecord;
  Line: TFFRecentLine;
  T0: TDateTime;
begin
  T0 := EncodeDate(2026, 1, 5) + EncodeTime(9, 0, 0, 0);
  Rec.Id := 'r1';
  Rec.Run := 's1/1';
  Rec.Title := 'Open Notepad';
  Rec.State := 'stopped';
  Rec.Started := T0;
  Rec.HasEnded := True;
  Rec.Ended := T0 + EncodeTime(0, 2, 0, 0);
  Rec.Mode := FFModeBackground;

  Line := FFRecentLine(Rec, T0 + EncodeTime(0, 5, 0, 0));
  Assert.IsTrue(Line.Title = 'Open Notepad', 'title as-is');
  Assert.IsTrue(not Line.Landed, 'stopped is not landed');
  Assert.IsTrue(Line.Duration = '2 min', 'two minutes wording');
  Assert.IsTrue(Line.Ago = '5 m', 'five minutes ago');

  Rec.State := 'done';
  Line := FFRecentLine(Rec, T0 + EncodeTime(0, 5, 0, 0));
  Assert.IsTrue(Line.Landed, 'done lands');
end;

end.