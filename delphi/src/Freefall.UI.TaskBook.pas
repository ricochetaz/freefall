unit Freefall.UI.TaskBook;

{ Task bookkeeping for the desktop UI, mirroring TaskBook from AppState.swift:
  brain events land on the record of their own run. The brain numbers tasks
  from 1 in every session, so a bare task id is not unique - the run key is
  "<session>/<task id>". A task first seen gets a fresh record (its own id,
  start time and mode) even when an older run had the same task id; seen
  again it updates in place (state, title, notes; the end stamp lands once
  when the task ends or is stopped).

  History keeps the newest FFHistoryCap finished records plus this session's
  unfinished runs: an unfinished record of an earlier session never finishes
  (the app or the brain quit mid-task), so it counts toward the cap like a
  finished one instead of staying forever.

  The popover renders this list. The Swift book's command-step recording and
  clock-report lookup (TaskBook.record / stepIndex) stay with the Runner-side
  path and are not part of this unit. }

interface

uses
  System.SysUtils, Freefall.Protocol.Types;

const
  { How many finished records the book keeps. }
  FFHistoryCap = 200;

  { How many rows the popover lists under the active task. }
  FFRecentCount = 3;

type
  { One task as the book saw it. }
  TFFTaskRecord = record
    Id: string;         // unique per first sight (the GUI's own key)
    Run: string;        // "<session>/<task id>"
    Title: string;
    State: string;      // active | queued | done | stopped
    Started: TDateTime;
    HasEnded: Boolean;  // set once when the task ended
    Ended: TDateTime;   // meaningful when HasEnded
    Mode: string;       // session mode at first sight
    Notes: TFFStringArray;
  end;

  TFFTaskRecords = array of TFFTaskRecord;

{ The run key of a task: "<session>/<task id>"; an empty session still gets
  the slash, like the Swift "\(session ?? "")/\(task)". }
function FFRunKey(const ASession, ATaskId: string): string;

type
  { The task book: newest first, retention applied on every update. }
  TFFTaskBook = class
  strict private
    FTasks: TFFTaskRecords;
    FSeq: Integer;
    { Drop finished records beyond FFHistoryCap; this session's unfinished
      runs always stay. }
    procedure Retain(const ASession: string);
  public
    constructor Create;
    function Count: Integer;
    function RecordAt(AIndex: Integer): TFFTaskRecord;
    { Apply one task.updated frame. A first-seen task prepends a fresh record
      (Started = ANow; the end stamp lands at once when it already ended);
      a known run updates in place. Notes replace only when AHasNotes.
      Retention runs after every update. }
    procedure Update(const ATaskId, AState, ATitle: string;
      AHasNotes: Boolean; const ANotes: array of string;
      const ASession, AMode: string; ANow: TDateTime);
    { Index of this session's active task, or -1. A stale active record of
      an earlier session is never returned. }
    function ActiveIndex(const ASession: string): Integer;
    { Up to ACap records in list order (newest first), skipping the active
      one - the popover's "recent" rows. }
    function Recent(const ACap: Integer): TFFTaskRecords;
  end;

implementation

function FFRunKey(const ASession, ATaskId: string): string;
begin
  Result := ASession + '/' + ATaskId;
end;

function RunHasPrefix(const ARun, APrefix: string): Boolean;
begin
  Result := Copy(ARun, 1, Length(APrefix)) = APrefix;
end;

function CloneNotes(const ANotes: array of string): TFFStringArray;
var
  I: Integer;
begin
  SetLength(Result, Length(ANotes));
  for I := 0 to High(ANotes) do
    Result[I] := ANotes[I];
end;

constructor TFFTaskBook.Create;
begin
  inherited Create;
  FSeq := 1;
end;

function TFFTaskBook.Count: Integer;
begin
  Result := Length(FTasks);
end;

function TFFTaskBook.RecordAt(AIndex: Integer): TFFTaskRecord;
begin
  Result := FTasks[AIndex];
end;

procedure TFFTaskBook.Retain(const ASession: string);
var
  Prefix: string;
  I, Kept, W: Integer;
begin
  Prefix := ASession + '/';
  Kept := 0;
  W := 0;
  for I := 0 to High(FTasks) do
  begin
    if ((FTasks[I].State = 'active') or (FTasks[I].State = 'queued')) and
      RunHasPrefix(FTasks[I].Run, Prefix) then
    begin
      { This session's unfinished run stays, uncounted. }
      FTasks[W] := FTasks[I];
      Inc(W);
    end
    else
    begin
      Inc(Kept);
      if Kept <= FFHistoryCap then
      begin
        FTasks[W] := FTasks[I];
        Inc(W);
      end;
    end;
  end;
  SetLength(FTasks, W);
end;

procedure TFFTaskBook.Update(const ATaskId, AState, ATitle: string;
  AHasNotes: Boolean; const ANotes: array of string;
  const ASession, AMode: string; ANow: TDateTime);
var
  Key: string;
  I: Integer;
begin
  Key := FFRunKey(ASession, ATaskId);
  for I := 0 to High(FTasks) do
  begin
    if FTasks[I].Run <> Key then
      Continue;
    FTasks[I].State := AState;
    FTasks[I].Title := ATitle;
    if AHasNotes then
      FTasks[I].Notes := CloneNotes(ANotes);
    if (AState = 'done') or (AState = 'stopped') then
      if not FTasks[I].HasEnded then
      begin
        FTasks[I].HasEnded := True;
        FTasks[I].Ended := ANow;
      end;
    Retain(ASession);
    Exit;
  end;

  { First sight: a fresh record at the front. }
  SetLength(FTasks, Length(FTasks) + 1);
  for I := Length(FTasks) - 1 downto 1 do
    FTasks[I] := FTasks[I - 1];
  FTasks[0].Id := 'task-' + IntToStr(FSeq);
  Inc(FSeq);
  FTasks[0].Run := Key;
  FTasks[0].Title := ATitle;
  FTasks[0].State := AState;
  FTasks[0].Started := ANow;
  FTasks[0].HasEnded := (AState = 'done') or (AState = 'stopped');
  if FTasks[0].HasEnded then
    FTasks[0].Ended := ANow;
  FTasks[0].Mode := AMode;
  if AHasNotes then
    FTasks[0].Notes := CloneNotes(ANotes)
  else
    FTasks[0].Notes := nil;
  Retain(ASession);
end;

function TFFTaskBook.ActiveIndex(const ASession: string): Integer;
var
  Prefix: string;
  I: Integer;
begin
  Prefix := ASession + '/';
  Result := -1;
  for I := 0 to High(FTasks) do
    if (FTasks[I].State = 'active') and RunHasPrefix(FTasks[I].Run, Prefix) then
      Exit(I);
end;

function TFFTaskBook.Recent(const ACap: Integer): TFFTaskRecords;
var
  I: Integer;
begin
  SetLength(Result, 0);
  if ACap <= 0 then
    Exit;
  for I := 0 to High(FTasks) do
    if (Length(Result) < ACap) and (FTasks[I].State <> 'active') then
    begin
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := FTasks[I];
    end;
end;

end.