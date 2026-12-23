unit Test.Bridge;

{ The event bridge: task.updated lands in the task book under
  "<session>/<task id>", computer.label.updated sets the buddy label (and the
  display label pivots on the mic), say lines collect, error frames become the
  problem text, ResetBrainOutput clears both, the ask queue trims and drains,
  and the header word composes connection + buddy state. Mirrors AppState.swift
  wiring (s.events.task / .label / .say / .error) over synthetic envelopes. }

interface

uses
  DUnitX.TestFramework, System.SysUtils,
  Freefall.Protocol.Envelope, Freefall.Protocol.Json,
  Freefall.UI.Bridge, Freefall.UI.Buddy, Freefall.UI.Popover;

type
  [TestFixture]
  TBridgeTests = class
  public
    [Test]
    procedure TaskUpdatedLandsInBookWithRunKey;
    [Test]
    procedure TaskUpdatedUpdatesKnownRunInPlace;
    [Test]
    procedure TaskUpdatedNotesKeepOnlyWhenPresent;
    [Test]
    procedure DoneStateEndsTheStamp;
    [Test]
    procedure SameTaskIdInDifferentSessionsAreSeparateRuns;
    [Test]
    procedure LabelUpdatedSetsTheBuddyState;
    [Test]
    procedure DisplayLabelPivotsOnMicOnlyIdleAndListening;
    [Test]
    procedure StatusWordComposesConnectionAndBuddy;
    [Test]
    procedure SayLinesCollectNewestLast;
    [Test]
    procedure ErrorFrameFillsTheProblemText;
    [Test]
    procedure ResetBrainOutputClearsSayAndProblem;
    [Test]
    procedure ErrorFrameMissingAFieldIsRejected;
    [Test]
    procedure AskQueueTrimsSkipsBlankAndDrains;
  private
    function BrainFrame(const AType, AData: string): TFFEnvelope;
  end;

implementation

function TBridgeTests.BrainFrame(const AType, AData: string): TFFEnvelope;
var
  Json: string;
begin
  Json := '{"type":"' + AType + '","id":"e1","session":"s1","ts":1,"data":' +
    AData + '}';
  Result := TFFEnvelope.Parse(Json);
end;

procedure TBridgeTests.TaskUpdatedLandsInBookWithRunKey;
var
  Env: TFFEnvelope;
  B: TFFBridge;
begin
  Env := BrainFrame('task.updated',
    '{"task_id":"3","state":"active","title":"Search","notes":["one"]}');
  try
    B := TFFBridge.Create;
    try
      Assert.IsTrue(B.ApplyTaskUpdated(Env, 'background', 45000), 'apply ok');
      Assert.IsTrue(B.Tasks.Count = 1, 'one record');
      Assert.IsTrue(B.Tasks.RecordAt(0).Run = 's1/3', 'run key joins session and id');
      Assert.IsTrue(B.Tasks.RecordAt(0).State = 'active', 'state is the wire word');
      Assert.IsTrue(B.Tasks.RecordAt(0).Title = 'Search', 'title carried');
      Assert.IsTrue(B.Tasks.RecordAt(0).Mode = 'background', 'mode carried');
    finally
      B.Free;
    end;
  finally
    Env.Free;
  end;
end;

procedure TBridgeTests.TaskUpdatedUpdatesKnownRunInPlace;
var
  Env1, Env2: TFFEnvelope;
  B: TFFBridge;
begin
  Env1 := BrainFrame('task.updated',
    '{"task_id":"7","state":"active","title":"Read"}');
  Env2 := BrainFrame('task.updated',
    '{"task_id":"7","state":"done","title":"Read"}');
  try
    B := TFFBridge.Create;
    try
      Assert.IsTrue(B.ApplyTaskUpdated(Env1, 'dry-run', 45000), 'first lands');
      Assert.IsTrue(B.ApplyTaskUpdated(Env2, 'dry-run', 45001), 'second updates');
      Assert.IsTrue(B.Tasks.Count = 1, 'in place, not prepended');
      Assert.IsTrue(B.Tasks.RecordAt(0).State = 'done', 'state updated');
    finally
      B.Free;
    end;
  finally
    Env1.Free;
    Env2.Free;
  end;
end;

procedure TBridgeTests.TaskUpdatedNotesKeepOnlyWhenPresent;
var
  Env1, Env2: TFFEnvelope;
  B: TFFBridge;
begin
  Env1 := BrainFrame('task.updated',
    '{"task_id":"9","state":"active","title":"N","notes":["keep"]}');
  Env2 := BrainFrame('task.updated',
    '{"task_id":"9","state":"queued","title":"N"}');
  try
    B := TFFBridge.Create;
    try
      Assert.IsTrue(B.ApplyTaskUpdated(Env1, 'background', 45000), 'first');
      Assert.IsTrue(B.ApplyTaskUpdated(Env2, 'background', 45001), 'second');
      Assert.IsTrue(Length(B.Tasks.RecordAt(0).Notes) = 1, 'notes kept');
      Assert.IsTrue(B.Tasks.RecordAt(0).Notes[0] = 'keep', 'note text kept');
    finally
      B.Free;
    end;
  finally
    Env1.Free;
    Env2.Free;
  end;
end;

procedure TBridgeTests.DoneStateEndsTheStamp;
var
  Env: TFFEnvelope;
  B: TFFBridge;
begin
  Env := BrainFrame('task.updated',
    '{"task_id":"4","state":"done","title":"Finish"}');
  try
    B := TFFBridge.Create;
    try
      Assert.IsTrue(B.ApplyTaskUpdated(Env, 'drive', 45000), 'done lands');
      Assert.IsTrue(B.Tasks.RecordAt(0).HasEnded, 'done ends the stamp');
    finally
      B.Free;
    end;
  finally
    Env.Free;
  end;
end;

procedure TBridgeTests.SameTaskIdInDifferentSessionsAreSeparateRuns;
var
  EnvA, EnvB: TFFEnvelope;
  B: TFFBridge;
begin
  EnvA := TFFEnvelope.Parse(
    '{"type":"task.updated","id":"a","session":"s1","ts":1,' +
    '"data":{"task_id":"2","state":"active","title":"X"}}');
  EnvB := TFFEnvelope.Parse(
    '{"type":"task.updated","id":"b","session":"s2","ts":1,' +
    '"data":{"task_id":"2","state":"active","title":"X"}}');
  try
    B := TFFBridge.Create;
    try
      Assert.IsTrue(B.ApplyTaskUpdated(EnvA, 'background', 45000), 's1 lands');
      Assert.IsTrue(B.ApplyTaskUpdated(EnvB, 'background', 45000), 's2 lands');
      Assert.IsTrue(B.Tasks.Count = 2, 'two sessions make two runs');
      Assert.IsTrue(B.Tasks.RecordAt(0).Run = 's2/2', 'newest first');
      Assert.IsTrue(B.Tasks.RecordAt(1).Run = 's1/2', 'first seen second');
    finally
      B.Free;
    end;
  finally
    EnvA.Free;
    EnvB.Free;
  end;
end;

procedure TBridgeTests.LabelUpdatedSetsTheBuddyState;
var
  Env: TFFEnvelope;
  B: TFFBridge;
begin
  Env := BrainFrame('computer.label.updated', '{"label":"Thinking"}');
  try
    B := TFFBridge.Create;
    try
      Assert.IsTrue(B.ApplyLabelUpdated(Env), 'label applied');
      Assert.IsTrue(B.Buddy.State = bsThinking, 'thinking state');
    finally
      B.Free;
    end;
  finally
    Env.Free;
  end;
end;

procedure TBridgeTests.DisplayLabelPivotsOnMicOnlyIdleAndListening;
var
  B: TFFBridge;
begin
  B := TFFBridge.Create;
  try
    B.SetBuddyState(bsIdle);
    Assert.IsTrue(B.Buddy.DisplayLabel = bsIdle, 'idle closed mic stays idle');
    B.SetMicrophoneOpen(True);
    Assert.IsTrue(B.Buddy.DisplayLabel = bsListening, 'idle open mic shows listening');
    B.SetBuddyState(bsWorking);
    Assert.IsTrue(B.Buddy.DisplayLabel = bsWorking, 'working passes through');
    B.SetMicrophoneOpen(False);
    Assert.IsTrue(B.Buddy.DisplayLabel = bsWorking, 'working unaffected by mic');
  finally
    B.Free;
  end;
end;

procedure TBridgeTests.StatusWordComposesConnectionAndBuddy;
var
  B: TFFBridge;
begin
  B := TFFBridge.Create;
  try
    Assert.IsTrue(B.StatusWord = 'Not connected', 'default off word');
    B.SetConnection(csConnected);
    Assert.IsTrue(B.StatusWord = 'Ready', 'connected idle is Ready');
    B.SetBuddyState(bsWorking);
    Assert.IsTrue(B.StatusWord = 'Working', 'buddy word wins when connected');
    B.SetConnection(csUnreachable);
    Assert.IsTrue(B.StatusWord = 'Not reachable', 'unreachable word passes');
  finally
    B.Free;
  end;
end;

procedure TBridgeTests.SayLinesCollectNewestLast;
var
  Env1, Env2: TFFEnvelope;
  B: TFFBridge;
begin
  Env1 := BrainFrame('say', '{"text":"hello"}');
  Env2 := BrainFrame('say', '{"text":"world"}');
  try
    B := TFFBridge.Create;
    try
      Assert.IsTrue(B.ApplySay(Env1), 'first say ok');
      Assert.IsTrue(B.ApplySay(Env2), 'second say ok');
      Assert.IsTrue(Length(B.Said) = 2, 'two lines collected');
      Assert.IsTrue(B.LastSaid = 'world', 'newest is last');
    finally
      B.Free;
    end;
  finally
    Env1.Free;
    Env2.Free;
  end;
end;

procedure TBridgeTests.ErrorFrameFillsTheProblemText;
var
  Env: TFFEnvelope;
  B: TFFBridge;
begin
  Env := BrainFrame('error',
    '{"code":"stale_target","message":"element went away"}');
  try
    B := TFFBridge.Create;
    try
      Assert.IsTrue(B.ApplyError(Env), 'error applies');
      Assert.IsTrue(B.LastErrorCode = 'stale_target', 'code kept');
      Assert.IsTrue(B.LastErrorMessage = 'element went away', 'message kept');
      Assert.IsTrue(B.LastErrorText = 'stale_target: element went away',
        'one-line problem text');
    finally
      B.Free;
    end;
  finally
    Env.Free;
  end;
end;

procedure TBridgeTests.ResetBrainOutputClearsSayAndProblem;
var
  EnvSay, EnvErr: TFFEnvelope;
  B: TFFBridge;
begin
  EnvSay := BrainFrame('say', '{"text":"hello"}');
  EnvErr := BrainFrame('error', '{"code":"bad","message":"oops"}');
  try
    B := TFFBridge.Create;
    try
      Assert.IsTrue(B.ApplySay(EnvSay), 'say in');
      Assert.IsTrue(B.ApplyError(EnvErr), 'error in');
      Assert.IsTrue(B.LastSaid = 'hello', 'say collected');
      Assert.IsTrue(B.LastErrorText = 'bad: oops', 'problem stored');
      B.ResetBrainOutput;
      Assert.IsTrue(B.LastSaid = '', 'say lines dropped');
      Assert.IsTrue(B.LastErrorCode = '', 'code dropped');
      Assert.IsTrue(B.LastErrorText = '', 'problem dropped');
    finally
      B.Free;
    end;
  finally
    EnvSay.Free;
    EnvErr.Free;
  end;
end;

procedure TBridgeTests.ErrorFrameMissingAFieldIsRejected;
var
  Env: TFFEnvelope;
  B: TFFBridge;
begin
  { Build the frame by hand: TFFEnvelope.Parse would reject it at the schema
    already, so this exercises the reader's own False path. }
  Env := TFFEnvelope.Create('error');
  Env.AssignData(FFParseObject('{"code":"x"}'), True);
  try
    B := TFFBridge.Create;
    try
      Assert.IsFalse(B.ApplyError(Env), 'incomplete error rejected');
      Assert.IsTrue(B.LastErrorText = '', 'nothing half-stored');
    finally
      B.Free;
    end;
  finally
    Env.Free;
  end;
end;

procedure TBridgeTests.AskQueueTrimsSkipsBlankAndDrains;
var
  B: TFFBridge;
  Out: TArray<string>;
begin
  B := TFFBridge.Create;
  try
    B.EnqueueAsk('  hi  ');
    B.EnqueueAsk('');
    B.EnqueueAsk('   ');
    Assert.IsTrue(B.HasPending, 'trimmed request is pending');
    Assert.IsTrue(B.FlushPending(Out), 'drain succeeds');
    Assert.IsTrue(Length(Out) = 1, 'one trimmed request');
    Assert.IsTrue(Out[0] = 'hi', 'trimmed text');
    Assert.IsFalse(B.HasPending, 'queue drained');
    Assert.IsFalse(B.FlushPending(Out), 'second flush empty');
  finally
    B.Free;
  end;
end;

end.