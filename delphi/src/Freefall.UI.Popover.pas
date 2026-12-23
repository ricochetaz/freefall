unit Freefall.UI.Popover;

{ Pure popover model for the tray app. It turns engine state into the words
  and rows the VCL popover renders, mirroring PopoverView.swift: the mode
  switch (InputMode wire words from FreefallCore/Protocol.swift, title/note
  from Components.swift, and the drive-consent fallback from AppState), the
  header status word (statusText: connection state, or the buddy display word
  when connected), and the "Recent" rows (TaskRecord.landed for the glyph,
  formatDuration wording, and the ago text: minutes under an hour, hours under
  a day, weekday name beyond).

  Time values are quantised to whole milliseconds before any truncation, so
  binary dust in TDateTime arithmetic can never flip a displayed second.
  Pure strings and finite numbers: headless and testable; the form itself only
  lays these out. }

interface

uses
  System.SysUtils, Freefall.UI.TaskBook;

const
  { The four InputMode wire words (FreefallCore/Protocol.swift). }
  FFModeDryRun = 'dry-run';
  FFModeBackground = 'background';
  FFModeDrive = 'drive';
  FFModeGuide = 'guide';

  { Header status words (PopoverView.statusText). }
  FFStatusOff = 'Not connected';
  FFStatusConnecting = 'Connecting';
  FFStatusUnreachable = 'Not reachable';
  FFStatusReady = 'Ready';

type
  { Brain connection state behind the header word. }
  TFFConnectionStatus = (csOff, csConnecting, csUnreachable, csConnected);

  { One "Recent" row of the popover (PopoverView.recent). }
  TFFRecentLine = record
    Title: string;     // the record title as-is
    Landed: Boolean;   // state 'done': check glyph, otherwise failed glyph
    Duration: string;  // formatDuration wording: "4.5 s", "30 s", "10 min", "3 h"
    Ago: string;       // "<n> m" under an hour, "<n> h" under a day, weekday
  end;

{ The four wire modes are exactly the InputMode cases. }
function FFModeIsKnown(const AMode: string): Boolean;

{ Unknown or empty mode falls back to background (AppState mode init). }
function FFModeOrDefault(const AMode: string): string;

{ Segment label of the mode switcher (InputMode.title). }
function FFModeTitle(const AMode: string): string;

{ Hint line under the mode switcher (InputMode.note). }
function FFModeNote(const AMode: string): string;

{ driveConsent didSet: without drive consent the drive mode falls back to
  background. Any other mode passes through unchanged. }
function FFModeAfterConsent(const AMode: string; ADriveConsent: Boolean): string;

{ The one header word: a connection word, or when connected the buddy display
  word (an idle buddy word is empty and shows "Ready"). }
function FFStatusWord(const AStatus: TFFConnectionStatus;
  const ABuddyWord: string): string;

{ Seconds between the record start and its end stamp (ANow while the task is
  still open), quantised to whole milliseconds. May be negative (a stale end
  stamp); the text builders clamp. }
function FFTaskSeconds(const ARec: TFFTaskRecord; ANow: TDateTime): Double;

{ "%d:%02d" of the truncated seconds (PopoverView.elapsed). }
function FFElapsedText(ASeconds: Double): string;

{ Stepped duration wording (Components.formatDuration): "<x.x> s" under ten
  seconds, "<x> s" under a minute, "<x> min" under an hour, "<x> h" above. }
function FFDurationText(ASeconds: Double): string;

{ landed: the state word 'done' (TaskRecord.landed). }
function FFLanded(const AState: string): Boolean;

{ Short weekday name of a date ('Sat'..'Fri'), from the TDateTime day number
  (day 0 = 1899-12-30, a Saturday). }
function FFWeekdayName(const ADate: TDateTime): string;

{ "<n> m" under an hour, "<n> h" under a day, else the weekday name of the
  start date (PopoverView.ago). }
function FFAgoText(const AFrom, ANow: TDateTime): string;

{ One recent row for a record: title, glyph, duration and ago. }
function FFRecentLine(const ARec: TFFTaskRecord; ANow: TDateTime): TFFRecentLine;

implementation

const
  SecsPerDay = 86400;

  { Day names indexed by the TDateTime day number mod 7. Day 0 is
    1899-12-30, a Saturday, so index 2 (1900-01-01) is Monday. }
  FFWeekdayNames: array[0..6] of string =
    ('Sat', 'Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri');

function FFModeIsKnown(const AMode: string): Boolean;
begin
  Result := (AMode = FFModeDryRun) or (AMode = FFModeBackground) or
    (AMode = FFModeDrive) or (AMode = FFModeGuide);
end;

function FFModeOrDefault(const AMode: string): string;
begin
  if FFModeIsKnown(AMode) then
    Result := AMode
  else
    Result := FFModeBackground;
end;

function FFModeTitle(const AMode: string): string;
begin
  if AMode = FFModeDryRun then
    Result := 'Dry-run'
  else if AMode = FFModeBackground then
    Result := 'Background'
  else if AMode = FFModeDrive then
    Result := 'Drive'
  else if AMode = FFModeGuide then
    Result := 'Guide'
  else
    Result := '';
end;

function FFModeNote(const AMode: string): string;
begin
  if AMode = FFModeDryRun then
    Result := 'Shows what it would do. Nothing is clicked.'
  else if AMode = FFModeBackground then
    Result := 'Acts in your apps while you keep working. Your pointer stays put.'
  else if AMode = FFModeDrive then
    Result := 'Uses your real mouse and keyboard. Move to take over.'
  else if AMode = FFModeGuide then
    Result := 'Explains, points and draws. You do the clicking; it never acts.'
  else
    Result := '';
end;

function FFModeAfterConsent(const AMode: string; ADriveConsent: Boolean): string;
begin
  if (AMode = FFModeDrive) and (not ADriveConsent) then
    Result := FFModeBackground
  else
    Result := AMode;
end;

function FFStatusWord(const AStatus: TFFConnectionStatus;
  const ABuddyWord: string): string;
begin
  case AStatus of
    csOff:
      Result := FFStatusOff;
    csConnecting:
      Result := FFStatusConnecting;
    csUnreachable:
      Result := FFStatusUnreachable;
  else
    if ABuddyWord = '' then
      Result := FFStatusReady
    else
      Result := ABuddyWord;
  end;
end;

function FFTaskSeconds(const ARec: TFFTaskRecord; ANow: TDateTime): Double;
var
  ATo: TDateTime;
  Raw: Double;
begin
  if ARec.HasEnded then
    ATo := ARec.Ended
  else
    ATo := ANow;
  Raw := (ATo - ARec.Started) * SecsPerDay;
  { Quantise to whole milliseconds: TDateTime fractional arithmetic leaves
    binary dust that a bare truncation could turn 90.0 into 89. }
  Result := Round(Raw * 1000) / 1000;
end;

function FFElapsedText(ASeconds: Double): string;
var
  S: Integer;
  M: Integer;
  R: Integer;
begin
  if ASeconds < 0 then
    S := 0
  else
    S := Integer(Trunc(ASeconds));
  M := S div 60;
  R := S mod 60;
  if R < 10 then
    Result := IntToStr(M) + ':0' + IntToStr(R)
  else
    Result := IntToStr(M) + ':' + IntToStr(R);
end;

function FFDurationText(ASeconds: Double): string;
var
  T: Integer;
begin
  if ASeconds < 0 then
    ASeconds := 0;
  if ASeconds < 10 then
  begin
    T := Integer(Round(ASeconds * 10));
    Result := IntToStr(T div 10) + '.' + IntToStr(T mod 10) + ' s';
  end
  else if ASeconds < 60 then
    Result := IntToStr(Integer(Round(ASeconds))) + ' s'
  else if ASeconds < 3600 then
    Result := IntToStr(Integer(Round(ASeconds / 60))) + ' min'
  else
    Result := IntToStr(Integer(Round(ASeconds / 3600))) + ' h';
end;

function FFLanded(const AState: string): Boolean;
begin
  Result := AState = 'done';
end;

function FFWeekdayName(const ADate: TDateTime): string;
var
  N: Integer;
begin
  N := Integer(Trunc(ADate)) mod 7;
  if N < 0 then
    Inc(N, 7);
  Result := FFWeekdayNames[N];
end;

function FFAgoText(const AFrom, ANow: TDateTime): string;
var
  S: Double;
  M: Integer;
begin
  S := (ANow - AFrom) * SecsPerDay;
  S := Round(S * 1000) / 1000;
  if S < 3600 then
  begin
    M := Integer(Trunc(S / 60));
    if M < 1 then
      M := 1;
    Result := IntToStr(M) + ' m';
  end
  else if S < 86400 then
    Result := IntToStr(Integer(Trunc(S / 3600))) + ' h'
  else
    Result := FFWeekdayName(AFrom);
end;

function FFRecentLine(const ARec: TFFTaskRecord; ANow: TDateTime): TFFRecentLine;
begin
  Result.Title := ARec.Title;
  Result.Landed := FFLanded(ARec.State);
  Result.Duration := FFDurationText(FFTaskSeconds(ARec, ANow));
  Result.Ago := FFAgoText(ARec.Started, ANow);
end;

end.