unit Freefall.UI.Bridge;

{ The event router between a live session and the popover state, mirroring
  AppState.swift's wiring (s.events.task / .label / .say / .error): task.updated
  lands in the task book under "<session>/<task id>", computer.label.updated sets
  the buddy indicator state, say lines collect for the answer bubble, and the
  error frame becomes the problem text. The connection
  status stays here; the header word composes through Popover's FFStatusWord over
  the buddy display word. The ask queue (AppState.ask's pendingText) holds request
  text typed before the session is up; a caller that is already connected sends
  the text itself and never enqueues.
  Pure: the protocol readers parse the frames (FFReadTaskUpdated etc.), no Win32,
  no VCL - headless and testable against synthetic envelopes. }

interface

uses
  System.SysUtils, Freefall.Protocol.Types, Freefall.Protocol.Envelope,
  Freefall.UI.Buddy, Freefall.UI.Popover, Freefall.UI.TaskBook;

type
  TFFBridge = class
  strict private
    FTasks: TFFTaskBook;
    FBuddy: TFFMenuBarActivity;
    FConnection: TFFConnectionStatus;
    FSaid: TArray<string>;
    FPending: TArray<string>;
    { The latest error frame of the session: code and message. }
    FErrCode: string;
    FErrMsg: string;
  public
    constructor Create;
    destructor Destroy; override;

    { task.updated -> parse with the protocol reader, then land in the book.
      ANow stamps new records and the end stamp; AMode is the session's wire
      mode word. False on a bad payload (unknown state, missing task id). }
    function ApplyTaskUpdated(const AEnv: TFFEnvelope; const AMode: string;
      ANow: TDateTime): Boolean;

    { computer.label.updated -> buddy state (the wire label collapses). }
    function ApplyLabelUpdated(const AEnv: TFFEnvelope): Boolean;

    { say -> collect the line, newest last. }
    function ApplySay(const AEnv: TFFEnvelope): Boolean;

    { error -> remember the latest problem (code + message). False on a bad
      payload. }
    function ApplyError(const AEnv: TFFEnvelope): Boolean;

    { A fresh session starts clean: the problem text and the say lines
      collected from a previous session are dropped. }
    procedure ResetBrainOutput;

    procedure SetConnection(const AStatus: TFFConnectionStatus);
    procedure SetMicrophoneOpen(const AOpen: Boolean);
    procedure SetBuddyState(const AState: TFFBuddyState);

    { The header word: a connection word, or the buddy display word / "Ready"
      when connected (Popover FFStatusWord). }
    function StatusWord: string;

    { The ask queue: EnqueueAsk trims and skips blanks; FlushPending drains. }
    procedure EnqueueAsk(const AText: string);
    function HasPending: Boolean;
    function FlushPending(out ATexts: TArray<string>): Boolean;

    property Tasks: TFFTaskBook read FTasks;
    property Buddy: TFFMenuBarActivity read FBuddy;
    property Connection: TFFConnectionStatus read FConnection;
    property Said: TArray<string> read FSaid;
    function LastSaid: string;
    property LastErrorCode: string read FErrCode;
    property LastErrorMessage: string read FErrMsg;
    { The problem as one line: "code: message" (whichever side is set). }
    function LastErrorText: string;
  end;

implementation

{ The task book stores the state as the wire word; the reader hands the enum. }
function FFTaskStateWord(const AState: TFFTaskState): string;
begin
  case AState of
    tsActive:
      Result := 'active';
    tsQueued:
      Result := 'queued';
    tsDone:
      Result := 'done';
  else
    Result := 'stopped';
  end;
end;

constructor TFFBridge.Create;
begin
  inherited Create;
  FTasks := TFFTaskBook.Create;
  FBuddy.State := bsIdle;
  FBuddy.MicrophoneOpen := False;
  FConnection := csOff;
  SetLength(FSaid, 0);
  SetLength(FPending, 0);
end;

destructor TFFBridge.Destroy;
begin
  FTasks.Free;
  inherited;
end;

function TFFBridge.ApplyTaskUpdated(const AEnv: TFFEnvelope; const AMode: string;
  ANow: TDateTime): Boolean;
var
  Task: TFFTaskUpdated;
begin
  Result := False;
  if not FFReadTaskUpdated(AEnv.Data, Task) then
    Exit;
  { The Swift decoder refuses a frame without a task id; keep that guard. }
  if Task.TaskId = '' then
    Exit;
  FTasks.Update(Task.TaskId, FFTaskStateWord(Task.State), Task.Title,
    Length(Task.Notes) > 0, Task.Notes, AEnv.Session, AMode, ANow);
  Result := True;
end;

function TFFBridge.ApplyLabelUpdated(const AEnv: TFFEnvelope): Boolean;
var
  Lbl: TFFLabelUpdated;
begin
  Result := False;
  if not FFReadLabelUpdated(AEnv.Data, Lbl) then
    Exit;
  FBuddy.State := FFBuddyStateFromLabel(Lbl.LabelName);
  Result := True;
end;

function TFFBridge.ApplySay(const AEnv: TFFEnvelope): Boolean;
var
  Say: TFFSay;
  N: Integer;
begin
  Result := False;
  if not FFReadSay(AEnv.Data, Say) then
    Exit;
  N := Length(FSaid);
  SetLength(FSaid, N + 1);
  FSaid[N] := Say.Text;
  Result := True;
end;

function TFFBridge.ApplyError(const AEnv: TFFEnvelope): Boolean;
var
  ErrRec: TFFError;
begin
  Result := False;
  if not FFReadError(AEnv.Data, ErrRec) then
    Exit;
  FErrCode := ErrRec.Code;
  FErrMsg := ErrRec.Message;
  Result := True;
end;

procedure TFFBridge.ResetBrainOutput;
begin
  FErrCode := '';
  FErrMsg := '';
  SetLength(FSaid, 0);
end;

procedure TFFBridge.SetConnection(const AStatus: TFFConnectionStatus);
begin
  FConnection := AStatus;
end;

procedure TFFBridge.SetMicrophoneOpen(const AOpen: Boolean);
begin
  FBuddy.MicrophoneOpen := AOpen;
end;

procedure TFFBridge.SetBuddyState(const AState: TFFBuddyState);
begin
  FBuddy.State := AState;
end;

function TFFBridge.StatusWord: string;
begin
  Result := FFStatusWord(FConnection, FFBuddyStateWord(FBuddy.DisplayLabel));
end;

procedure TFFBridge.EnqueueAsk(const AText: string);
var
  N: Integer;
begin
  { AppState.ask: trim; an empty request never queues. }
  if Trim(AText) = '' then
    Exit;
  N := Length(FPending);
  SetLength(FPending, N + 1);
  FPending[N] := Trim(AText);
end;

function TFFBridge.HasPending: Boolean;
begin
  Result := Length(FPending) > 0;
end;

function TFFBridge.FlushPending(out ATexts: TArray<string>): Boolean;
begin
  if Length(FPending) = 0 then
  begin
    SetLength(ATexts, 0);
    Exit(False);
  end;
  ATexts := FPending;
  SetLength(FPending, 0);
  Result := True;
end;

function TFFBridge.LastSaid: string;
begin
  if Length(FSaid) = 0 then
    Exit('');
  Result := FSaid[High(FSaid)];
end;

function TFFBridge.LastErrorText: string;
begin
  if FErrCode = '' then
    Exit(FErrMsg);
  if FErrMsg = '' then
    Exit(FErrCode);
  Result := FErrCode + ': ' + FErrMsg;
end;

end.