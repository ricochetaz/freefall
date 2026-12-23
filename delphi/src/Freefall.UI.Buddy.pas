unit Freefall.UI.Buddy;

{ Companion-state mapping for the popover indicator, mirroring BuddyState from
  FreefallClient/UI/Theme.swift and MenuBarActivity from AppState.swift. The
  wire label of computer.label.updated collapses onto eight states (the five
  protocol words map one for one, everything else is idle); a display word
  feeds the UI text; and the menu-bar snapshot decides what the indicator shows
  (idle/listening pivot on the microphone, anything else passes through) and
  whether the app counts as busy (mic open, or thinking/working/waiting).
  Error and done are set by app-side code (failed connection, finished task),
  never by a wire label. Pure enum/string logic: headless and testable. The
  palette colours and the connection-gating of the snapshot belong to the
  GUI layer, not to this unit. }

interface

type
  { The state the popover / tray indicator is in. }
  TFFBuddyState = (bsIdle, bsListening, bsThinking, bsWorking, bsWaiting,
    bsPaused, bsError, bsDone);

  { One menu-bar activity snapshot: the current label and whether the mic is
    open. The app computes these from its connection and mic state; this record
    owns the two pure decisions on top of them. }
  TFFMenuBarActivity = record
    { Swift calls this 'label'; Delphi reserves the word LABEL, so the field
      is State. It carries the current buddy label. }
    State: TFFBuddyState;
    MicrophoneOpen: Boolean;
    { The label the UI shows: idle and listening pivot on the microphone
      (open shows listening), everything else passes through unchanged. }
    function DisplayLabel: TFFBuddyState;
    { Whether the app is busy: the mic is open, or the label is
      thinking, working or waiting. }
    function IsActive: Boolean;
  end;

{ The wire label -> state mapping, one for one with BuddyState.init(label:):
  Listening, Thinking, Working and Paused match exactly, 'Waiting for you'
  maps to waiting, everything else (including the 'Idle' example word, case
  mismatches and unknown strings) collapses to idle. }
function FFBuddyStateFromLabel(const ALabel: string): TFFBuddyState;

{ The display word for a state, one for one with BuddyState.word. Idle prints
  nothing; the waiting word keeps the wire spelling 'Waiting for you'. }
function FFBuddyStateWord(const AState: TFFBuddyState): string;

implementation

function FFBuddyStateFromLabel(const ALabel: string): TFFBuddyState;
begin
  if ALabel = 'Listening' then
    Result := bsListening
  else if ALabel = 'Thinking' then
    Result := bsThinking
  else if ALabel = 'Working' then
    Result := bsWorking
  else if ALabel = 'Paused' then
    Result := bsPaused
  else if ALabel = 'Waiting for you' then
    Result := bsWaiting
  else
    Result := bsIdle;
end;

function FFBuddyStateWord(const AState: TFFBuddyState): string;
begin
  case AState of
    bsIdle: Result := '';
    bsListening: Result := 'Listening';
    bsThinking: Result := 'Thinking';
    bsWorking: Result := 'Working';
    bsWaiting: Result := 'Waiting for you';
    bsPaused: Result := 'Paused';
    bsError: Result := 'Error';
    bsDone: Result := 'Done';
  end;
end;

function TFFMenuBarActivity.DisplayLabel: TFFBuddyState;
begin
  { Only idle and listening pivot on the mic; every other label passes through. }
  if (State = bsIdle) or (State = bsListening) then
  begin
    if MicrophoneOpen then
      Exit(bsListening)
    else
      Exit(bsIdle);
  end;
  Exit(State);
end;

function TFFMenuBarActivity.IsActive: Boolean;
begin
  Result := MicrophoneOpen or (State = bsThinking) or (State = bsWorking) or
    (State = bsWaiting);
end;

end.