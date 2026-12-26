unit Test.Runner;

{ Stage-6 runner tests: TFFRunner over the fake backends, fully headless.
  Mirrors the session.rs decisions: dry-run planning, element read-back and
  the stale / missing-frame refusals, release-all (dry-run plan and the real
  release of held keys), the stop gate, and the background off-target
  refusal hint for the pointer and keyboard families. }

interface

uses
  DUnitX.TestFramework, Freefall.Backend, Freefall.Plan,
  Freefall.Protocol.Types, Freefall.Privacy;

type
  { Input stub for the off-target refusal: every post fails with the exact
    error a real Windows backend gives when the point is outside the window. }
  TOffTargetInput = class(TInterfacedObject, IFFInput)
  public
    function Name: string;
    function Post(const AEvents: TArray<TFFPlannedEvent>; AMode: TFFMode;
      AHasTarget: Boolean; const ATarget: TFFTargetBinding;
      out AVia: string; out AErr: string): Boolean;
    function HeldNames: TFFStringArray;
    function ReleaseAll(out AReleased: TFFStringArray;
      out AErr: string): Boolean;
    function LetGo(out AReleased: TFFStringArray; out AErr: string): Boolean;
  end;

  [TestFixture]
  TRunnerTests = class
  public
    [Test] procedure DryRunClickPlansPointerEventsWithoutPosting;
    [Test] procedure ElementPressReadBacksAndPlansTheAxVerb;
    [Test] procedure ElementLineRejectsUnknownTableAndNumber;
    [Test] procedure PointerLineWithoutAFrameIsNoFrameMapping;
    [Test] procedure ReleaseAllDryRunPlansTheRelease;
    [Test] procedure ReleaseAllInDriveReleasesHeldKeys;
    [Test] procedure StoppedRunnerRefusesEveryCommand;
    [Test] procedure OffTargetPostRecordsThePointerRefusalHint;
    [Test] procedure OffTargetPostRecordsTheKeyboardRefusalHint;
    [Test] procedure QueuedCommandIsInterruptedByUserInput;
    [Test] procedure DoubleEscapeKillsTheSessionAndDrainsTheQueue;
    [Test] procedure BackgroundModeIgnoresUserInputButEscStillKills;
    [Test] procedure HeldInputMakesTheAgentBusyAndIsReleasedOnInterrupt;
    [Test] procedure AgentTaggedInputNeverInterruptsTheQueue;
    [Test] procedure PollUserReturnsTheStrongestDecision;
    [Test] procedure OldFrameAndTableSurviveLaterCaptures;
  end;

implementation

uses
  System.SysUtils, Freefall.Protocol.Envelope, Freefall.Backend.Fakes,
  Freefall.Runner, Freefall.Session, Freefall.Safety;

function MakeUserEvent(AKind: TFFUserEventKind; ATag: Int64;
  AT: Double): TFFUserEvent;
var
  E: TFFUserEvent;
begin
  E.Kind := AKind;
  E.Tag := ATag;
  E.At := AT;
  Result := E;
end;

function MakeBinding(const APid: Cardinal; const AStart: UInt64): TFFTargetBinding;
var
  B: TFFTargetBinding;
begin
  B.Pid := APid;
  B.StartTime := AStart;
  Result := B;
end;

{ A runner over fresh fakes bound to one target, with one enabled button in
  the scripted tree and frame 1 published (table t1 when bound). }
function MakeRunner(AMode: TFFMode; ADriveConsent: Boolean;
  out ARig: TFFFakeBackends; out ATableName: string): TFFRunner;
var
  Binding: TFFTargetBinding;
  Region: TFFRect4;
  Size: TFFUInt2;
  Nodes: TArray<TFFAxNode>;
  Node: TFFAxNode;
  Elements: TArray<TFFAxElement>;
  Unchanged: Boolean;
  Truncated: Boolean;
  Err: string;
begin
  ATableName := '';
  Binding := MakeBinding(4242, 777);
  ARig := FFMakeFakeBackends(True, Binding);
  Node := Default(TFFAxNode);
  Node.Role := 'button';
  Node.Title := 'Save';
  Node.Enabled := True;
  Node.HasOwner := True;
  Node.Owner := Binding;
  Node.Rect[0] := 100;
  Node.Rect[1] := 50;
  Node.Rect[2] := 60;
  Node.Rect[3] := 20;
  SetLength(Nodes, 1);
  Nodes[0] := Node;
  ARig.Ax.TreeNodes := Nodes;
  Result := TFFRunner.Create(ARig.Input, ARig.Ax, AMode, ADriveConsent,
    'windows');
  Result.Bind(Binding, 'demo app');
  Region[0] := 0;
  Region[1] := 0;
  Region[2] := 1280;
  Region[3] := 800;
  Size[0] := 1280;
  Size[1] := 800;
  Assert.IsTrue(Result.PublishFrame(1, Region, Size, Nodes, ATableName,
    Elements, Unchanged, Truncated, Err), 'publish failed: ' + Err);
end;

{ TOffTargetInput }

function TOffTargetInput.Name: string;
begin
  Result := 'fake-off-target';
end;

function TOffTargetInput.Post(const AEvents: TArray<TFFPlannedEvent>;
  AMode: TFFMode; AHasTarget: Boolean; const ATarget: TFFTargetBinding;
  out AVia: string; out AErr: string): Boolean;
begin
  AVia := '';
  AErr := 'off_target_window';
  Result := False;
end;

function TOffTargetInput.HeldNames: TFFStringArray;
begin
  Result := nil;
end;

function TOffTargetInput.ReleaseAll(out AReleased: TFFStringArray;
  out AErr: string): Boolean;
begin
  AReleased := nil;
  AErr := '';
  Result := True;
end;

function TOffTargetInput.LetGo(out AReleased: TFFStringArray;
  out AErr: string): Boolean;
begin
  AReleased := nil;
  AErr := '';
  Result := True;
end;

{ TRunnerTests }

procedure TRunnerTests.DryRunClickPlansPointerEventsWithoutPosting;
var
  Rig: TFFFakeBackends;
  Runner: TFFRunner;
  TableName: string;
  Cmd: TFFWireCommand;
  Res: TFFCommandResult;
begin
  Runner := MakeRunner(fmDryRun, False, Rig, TableName);
  try
    Cmd := Default(TFFWireCommand);
    Cmd.CmdId := 'c-click';
    Cmd.Line := 'click 100 100';
    Cmd.HasSeq := True;
    Cmd.Seq := 1;
    Runner.RunCommand(Cmd, 1, Res);
    Assert.IsTrue(Res.Ok);
    Assert.IsFalse(Res.HasError);
    Assert.IsTrue(Res.HasVia);
    Assert.AreEqual('dry-run', Res.Via);
    Assert.IsTrue(Length(Res.Planned) = 3);
    Assert.IsTrue(Copy(Res.Planned[0], 1, 10) = 'mouse_move');
    Assert.AreEqual('mouse_down left', Res.Planned[1]);
    Assert.AreEqual('mouse_up left', Res.Planned[2]);
    { dry-run never reaches an input backend }
    Assert.IsTrue(Rig.Input.Posted.Count = 0);
  finally
    Runner.Free;
  end;
end;

procedure TRunnerTests.ElementPressReadBacksAndPlansTheAxVerb;
var
  Rig: TFFFakeBackends;
  Runner: TFFRunner;
  TableName: string;
  Cmd: TFFWireCommand;
  Res: TFFCommandResult;
begin
  Runner := MakeRunner(fmDryRun, False, Rig, TableName);
  try
    Assert.AreEqual('t1', TableName);
    Cmd := Default(TFFWireCommand);
    Cmd.CmdId := 'c-el';
    Cmd.Line := 'press #1';
    Cmd.HasElement := True;
    Cmd.ElementTable := TableName;
    Cmd.ElementN := 1;
    Runner.RunCommand(Cmd, 1, Res);
    Assert.IsTrue(Res.Ok);
    Assert.IsTrue(Res.HasElementReadBack);
    Assert.AreEqual('button', Res.Role);
    Assert.IsTrue(Res.HasTitle);
    Assert.AreEqual('Save', Res.Title);
    Assert.IsFalse(Res.HasLabel);
    Assert.IsTrue(Res.HasVia);
    Assert.AreEqual('dry-run', Res.Via);
    Assert.IsTrue(Length(Res.Planned) = 1);
    Assert.AreEqual('ax press #1', Res.Planned[0]);
    { dry-run reads the tree but never acts }
    Assert.IsTrue(Rig.Input.Posted.Count = 0);
    Assert.IsTrue(Rig.Ax.ActedList.Count = 0);
    Assert.IsTrue(Rig.Ax.ReadList.Count >= 1);
  finally
    Runner.Free;
  end;
end;

procedure TRunnerTests.ElementLineRejectsUnknownTableAndNumber;
var
  Rig: TFFFakeBackends;
  Runner: TFFRunner;
  TableName: string;
  Cmd: TFFWireCommand;
  Res: TFFCommandResult;
begin
  Runner := MakeRunner(fmDryRun, False, Rig, TableName);
  try
    { number with no row in the published table }
    Cmd := Default(TFFWireCommand);
    Cmd.CmdId := 'c-stale-n';
    Cmd.Line := 'press #9';
    Cmd.HasElement := True;
    Cmd.ElementTable := TableName;
    Cmd.ElementN := 9;
    Runner.RunCommand(Cmd, 1, Res);
    Assert.IsTrue(Res.HasError);
    Assert.AreEqual(FFStaleTarget, Res.Error);

    { table the runner never published }
    Cmd := Default(TFFWireCommand);
    Cmd.CmdId := 'c-stale-t';
    Cmd.Line := 'press #1';
    Cmd.HasElement := True;
    Cmd.ElementTable := 't99';
    Cmd.ElementN := 1;
    Runner.RunCommand(Cmd, 1, Res);
    Assert.IsTrue(Res.HasError);
    Assert.AreEqual(FFStaleTarget, Res.Error);
  finally
    Runner.Free;
  end;
end;

procedure TRunnerTests.PointerLineWithoutAFrameIsNoFrameMapping;
var
  Rig: TFFFakeBackends;
  Runner: TFFRunner;
  TableName: string;
  Cmd: TFFWireCommand;
  Res: TFFCommandResult;
begin
  Runner := MakeRunner(fmDryRun, False, Rig, TableName);
  try
    { no seq at all }
    Cmd := Default(TFFWireCommand);
    Cmd.CmdId := 'c-noseq';
    Cmd.Line := 'click 10 10';
    Runner.RunCommand(Cmd, 1, Res);
    Assert.IsTrue(Res.HasError);
    Assert.AreEqual(FFNoFrameMapping, Res.Error);

    { seq pointing at a frame the runner never recorded }
    Cmd := Default(TFFWireCommand);
    Cmd.CmdId := 'c-badseq';
    Cmd.Line := 'click 10 10';
    Cmd.HasSeq := True;
    Cmd.Seq := 99;
    Runner.RunCommand(Cmd, 1, Res);
    Assert.IsTrue(Res.HasError);
    Assert.AreEqual(FFNoFrameMapping, Res.Error);
  finally
    Runner.Free;
  end;
end;

procedure TRunnerTests.ReleaseAllDryRunPlansTheRelease;
var
  Rig: TFFFakeBackends;
  Runner: TFFRunner;
  TableName: string;
  Cmd: TFFWireCommand;
  Res: TFFCommandResult;
begin
  Runner := MakeRunner(fmDryRun, False, Rig, TableName);
  try
    Cmd := Default(TFFWireCommand);
    Cmd.CmdId := 'c-release';
    Cmd.Line := 'release all';
    Runner.RunCommand(Cmd, 1, Res);
    Assert.IsTrue(Res.Ok);
    Assert.IsTrue(Res.HasVia);
    Assert.AreEqual('dry-run', Res.Via);
    Assert.IsTrue(Length(Res.Planned) = 1);
    Assert.AreEqual('release all', Res.Planned[0]);
    { the backend is never touched in dry-run }
    Assert.IsTrue(Rig.Input.Released.Count = 0);
    Assert.IsTrue(Rig.Input.Posted.Count = 0);
  finally
    Runner.Free;
  end;
end;

procedure TRunnerTests.ReleaseAllInDriveReleasesHeldKeys;
var
  Rig: TFFFakeBackends;
  Runner: TFFRunner;
  TableName: string;
  Cmd: TFFWireCommand;
  Res: TFFCommandResult;
begin
  Runner := MakeRunner(fmDrive, True, Rig, TableName);
  try
    { hold leaves ctrl down, so the fake holds a key }
    Cmd := Default(TFFWireCommand);
    Cmd.CmdId := 'c-hold';
    Cmd.Line := 'hold ctrl';
    Cmd.HasSeq := True;
    Cmd.Seq := 1;
    Runner.RunCommand(Cmd, 1, Res);
    Assert.IsTrue(Res.Ok);
    Assert.IsTrue(Res.HasVia);
    Assert.AreEqual('hid-events', Res.Via);
    Assert.IsTrue(Rig.Input.Posted.Count = 1);
    Assert.IsTrue(Length(Rig.Input.HeldNames) = 1);

    Cmd := Default(TFFWireCommand);
    Cmd.CmdId := 'c-release';
    Cmd.Line := 'release all';
    Runner.RunCommand(Cmd, 2, Res);
    Assert.IsTrue(Res.Ok);
    Assert.IsTrue(Res.HasReleased);
    Assert.IsTrue(Length(Res.Released) = 1);
    Assert.AreEqual('ctrl', Res.Released[0]);
    Assert.AreEqual('hid-events', Res.Via);
    Assert.IsTrue(Rig.Input.Posted.Count = 2);
    Assert.IsTrue(Length(Rig.Input.HeldNames) = 0);
  finally
    Runner.Free;
  end;
end;

procedure TRunnerTests.StoppedRunnerRefusesEveryCommand;
var
  Rig: TFFFakeBackends;
  Runner: TFFRunner;
  TableName: string;
  Cmd: TFFWireCommand;
  Res: TFFCommandResult;
begin
  Runner := MakeRunner(fmDryRun, False, Rig, TableName);
  try
    Runner.Stop;
    Assert.IsTrue(Runner.Stopped);
    Cmd := Default(TFFWireCommand);
    Cmd.CmdId := 'c-after-stop';
    Cmd.Line := 'click 1 1';
    Cmd.HasSeq := True;
    Cmd.Seq := 1;
    Runner.RunCommand(Cmd, 1, Res);
    Assert.IsTrue(Res.HasError);
    Assert.AreEqual(FFErrStoppedByUser, Res.Error);
  finally
    Runner.Free;
  end;
end;

procedure TRunnerTests.OffTargetPostRecordsThePointerRefusalHint;
var
  Rig: TFFFakeBackends;
  Runner: TFFRunner;
  Stub: IFFInput;
  Binding: TFFTargetBinding;
  Region: TFFRect4;
  Size: TFFUInt2;
  TableName: string;
  Elements: TArray<TFFAxElement>;
  Unchanged: Boolean;
  Truncated: Boolean;
  Err: string;
  Cmd: TFFWireCommand;
  Res: TFFCommandResult;
begin
  Binding := MakeBinding(4242, 777);
  Rig := FFMakeFakeBackends(True, Binding);
  Stub := TOffTargetInput.Create;
  Runner := TFFRunner.Create(Stub, Rig.Ax, fmBackground, False, 'windows');
  try
    Runner.Bind(Binding, 'demo app');
    Region[0] := 0;
    Region[1] := 0;
    Region[2] := 1280;
    Region[3] := 800;
    Size[0] := 1280;
    Size[1] := 800;
    Assert.IsTrue(Runner.PublishFrame(1, Region, Size, Rig.Ax.TreeNodes,
      TableName, Elements, Unchanged, Truncated, Err),
      'publish failed: ' + Err);
    { pointer-only events: the hint names the pointer family }
    Cmd := Default(TFFWireCommand);
    Cmd.CmdId := 'c-refuse';
    Cmd.Line := 'click 100 100';
    Cmd.HasSeq := True;
    Cmd.Seq := 1;
    Runner.RunCommand(Cmd, 1, Res);
    Assert.IsTrue(Res.HasError);
    Assert.AreEqual('off_target_window', Res.Error);
    Assert.AreEqual('c-refuse', Runner.RefusalCmd);
    Assert.AreEqual(FFPointerRefusalHint, Runner.RefusalHint);
  finally
    Runner.Free;
  end;
end;

procedure TRunnerTests.OffTargetPostRecordsTheKeyboardRefusalHint;
var
  Rig: TFFFakeBackends;
  Runner: TFFRunner;
  Stub: IFFInput;
  Binding: TFFTargetBinding;
  Region: TFFRect4;
  Size: TFFUInt2;
  TableName: string;
  Elements: TArray<TFFAxElement>;
  Unchanged: Boolean;
  Truncated: Boolean;
  Err: string;
  Cmd: TFFWireCommand;
  Res: TFFCommandResult;
begin
  Binding := MakeBinding(4242, 777);
  Rig := FFMakeFakeBackends(True, Binding);
  Stub := TOffTargetInput.Create;
  Runner := TFFRunner.Create(Stub, Rig.Ax, fmBackground, False, 'windows');
  try
    Runner.Bind(Binding, 'demo app');
    Region[0] := 0;
    Region[1] := 0;
    Region[2] := 1280;
    Region[3] := 800;
    Size[0] := 1280;
    Size[1] := 800;
    Assert.IsTrue(Runner.PublishFrame(1, Region, Size, Rig.Ax.TreeNodes,
      TableName, Elements, Unchanged, Truncated, Err),
      'publish failed: ' + Err);
    { keys-only events: the hint names the keyboard family }
    Cmd := Default(TFFWireCommand);
    Cmd.CmdId := 'c-keys';
    Cmd.Line := 'press ctrl';
    Cmd.HasSeq := True;
    Cmd.Seq := 1;
    Runner.RunCommand(Cmd, 1, Res);
    Assert.IsTrue(Res.HasError);
    Assert.AreEqual('off_target_window', Res.Error);
    Assert.AreEqual('c-keys', Runner.RefusalCmd);
    Assert.AreEqual(FFKeyboardRefusalHint, Runner.RefusalHint);
  finally
    Runner.Free;
  end;
end;

{ ---- session queue and the safety wiring (session.rs poll_user / on_user_event) ---- }

procedure TRunnerTests.QueuedCommandIsInterruptedByUserInput;
var
  Rig: TFFFakeBackends;
  Runner: TFFRunner;
  TableName: string;
  Cmd: TFFWireCommand;
  Decision: TFFDecision;
  Intr: TFFUserInterrupt;
begin
  Runner := MakeRunner(fmDryRun, False, Rig, TableName);
  try
    Cmd := Default(TFFWireCommand);
    Cmd.CmdId := 'c1';
    Cmd.Line := 'click 10 10';
    Runner.Enqueue(Cmd);
    Cmd := Default(TFFWireCommand);
    Cmd.CmdId := 'c2';
    Cmd.Line := 'type "hi"';
    Runner.Enqueue(Cmd);
    Assert.IsTrue(Runner.QueueCount = 2);

    { a queued command makes the agent busy, so user input interrupts it }
    Decision := Runner.OnUserEvent(MakeUserEvent(ukekKeyDown, 0, 0.0), 5.0, Intr);
    Assert.IsTrue(Decision = ddInterrupt);
    Assert.IsTrue(Intr.Scope = nsUserInput);
    Assert.IsTrue(Length(Intr.CmdIds) = 2);
    Assert.AreEqual('c1', Intr.CmdIds[0]);
    Assert.AreEqual('c2', Intr.CmdIds[1]);
    Assert.IsTrue(Length(Intr.Failed) = 2);
    Assert.AreEqual('c1', Intr.Failed[0].CmdId);
    Assert.IsFalse(Intr.Failed[0].Ok);
    Assert.IsTrue(Intr.Failed[0].HasError);
    Assert.AreEqual(FFErrInterruptedByUser, Intr.Failed[0].Error);
    Assert.IsTrue(Runner.QueueCount = 0);
    Assert.IsFalse(Runner.Stopped);
    { dry-run posts nothing, so nothing was held and released }
    Assert.IsTrue(Length(Intr.Released) = 0);
  finally
    Runner.Free;
  end;
end;

procedure TRunnerTests.DoubleEscapeKillsTheSessionAndDrainsTheQueue;
var
  Rig: TFFFakeBackends;
  Runner: TFFRunner;
  TableName: string;
  Cmd: TFFWireCommand;
  Decision: TFFDecision;
  Intr: TFFUserInterrupt;
begin
  Runner := MakeRunner(fmDryRun, False, Rig, TableName);
  try
    { open the Escape window with an empty queue: the first Esc is ignored }
    Decision := Runner.OnUserEvent(MakeUserEvent(ukekKeyDownEscape, 0, 0.0), 5.0, Intr);
    Assert.IsTrue(Decision = ddIgnore);

    { queue a command, then the second Esc within the window kills and drains }
    Cmd := Default(TFFWireCommand);
    Cmd.CmdId := 'c1';
    Cmd.Line := 'click 10 10';
    Runner.Enqueue(Cmd);

    Decision := Runner.OnUserEvent(MakeUserEvent(ukekKeyDownEscape, 0, 0.5), 5.0, Intr);
    Assert.IsTrue(Decision = ddKillAll);
    Assert.IsTrue(Runner.Stopped);
    Assert.IsTrue(Intr.Scope = nsEscape);
    Assert.IsTrue(Length(Intr.CmdIds) = 1);
    Assert.AreEqual('c1', Intr.CmdIds[0]);
    Assert.IsTrue(Length(Intr.Failed) = 1);
    Assert.AreEqual(FFErrInterruptedByUser, Intr.Failed[0].Error);
    Assert.IsTrue(Runner.QueueCount = 0);
  finally
    Runner.Free;
  end;
end;

procedure TRunnerTests.BackgroundModeIgnoresUserInputButEscStillKills;
var
  Rig: TFFFakeBackends;
  Runner: TFFRunner;
  TableName: string;
  Cmd: TFFWireCommand;
  Decision: TFFDecision;
  Intr: TFFUserInterrupt;
begin
  Runner := MakeRunner(fmBackground, False, Rig, TableName);
  try
    Cmd := Default(TFFWireCommand);
    Cmd.CmdId := 'c1';
    Cmd.Line := 'click 10 10';
    Runner.Enqueue(Cmd);

    { background never interrupts on ordinary input, even with a queued command }
    Decision := Runner.OnUserEvent(MakeUserEvent(ukekKeyDown, 0, 0.0), 5.0, Intr);
    Assert.IsTrue(Decision = ddIgnore);
    Assert.IsTrue(Runner.QueueCount = 1);
    Assert.IsFalse(Runner.Stopped);

    { but Esc twice still kills in every mode }
    Decision := Runner.OnUserEvent(MakeUserEvent(ukekKeyDownEscape, 0, 0.0), 5.0, Intr);
    Assert.IsTrue(Decision = ddIgnore);
    Decision := Runner.OnUserEvent(MakeUserEvent(ukekKeyDownEscape, 0, 0.5), 5.0, Intr);
    Assert.IsTrue(Decision = ddKillAll);
    Assert.IsTrue(Runner.Stopped);
    Assert.IsTrue(Intr.Scope = nsEscape);
  finally
    Runner.Free;
  end;
end;

procedure TRunnerTests.HeldInputMakesTheAgentBusyAndIsReleasedOnInterrupt;
var
  Rig: TFFFakeBackends;
  Runner: TFFRunner;
  TableName: string;
  Cmd: TFFWireCommand;
  Res: TFFCommandResult;
  Decision: TFFDecision;
  Intr: TFFUserInterrupt;
begin
  Runner := MakeRunner(fmDrive, True, Rig, TableName);
  try
    { hold a key so the agent is busy holding input }
    Cmd := Default(TFFWireCommand);
    Cmd.CmdId := 'c-hold';
    Cmd.Line := 'hold ctrl';
    Cmd.HasSeq := True;
    Cmd.Seq := 1;
    Runner.RunCommand(Cmd, 1.0, Res);
    Assert.IsTrue(Res.Ok);
    Assert.IsTrue(Length(Rig.Input.HeldNames) = 1);

    { the queue is empty, but the held key makes the agent busy }
    Decision := Runner.OnUserEvent(MakeUserEvent(ukekKeyDown, 0, 0.0), 5.0, Intr);
    Assert.IsTrue(Decision = ddInterrupt);
    Assert.IsTrue(Intr.Scope = nsUserInput);
    Assert.IsTrue(Length(Intr.CmdIds) = 0);
    Assert.IsTrue(Length(Intr.Released) = 1);
    Assert.AreEqual('ctrl', Intr.Released[0]);
    Assert.IsTrue(Length(Rig.Input.HeldNames) = 0);
  finally
    Runner.Free;
  end;
end;

procedure TRunnerTests.AgentTaggedInputNeverInterruptsTheQueue;
var
  Rig: TFFFakeBackends;
  Runner: TFFRunner;
  TableName: string;
  Cmd: TFFWireCommand;
  Decision: TFFDecision;
  Intr: TFFUserInterrupt;
begin
  Runner := MakeRunner(fmDryRun, False, Rig, TableName);
  try
    Cmd := Default(TFFWireCommand);
    Cmd.CmdId := 'c1';
    Cmd.Line := 'click 10 10';
    Runner.Enqueue(Cmd);

    { the agent's own tagged input is never an interruption, busy or not }
    Decision := Runner.OnUserEvent(
      MakeUserEvent(ukekKeyDown, FFEventTag, 0.0), 5.0, Intr);
    Assert.IsTrue(Decision = ddIgnore);
    Assert.IsTrue(Runner.QueueCount = 1);
    Assert.IsFalse(Runner.Stopped);
  finally
    Runner.Free;
  end;
end;

procedure TRunnerTests.PollUserReturnsTheStrongestDecision;
var
  Rig: TFFFakeBackends;
  Runner: TFFRunner;
  TableName: string;
  Cmd: TFFWireCommand;
  Events: TArray<TFFUserEvent>;
  Interrupts: TArray<TFFUserInterrupt>;
  Decision: TFFDecision;
begin
  Runner := MakeRunner(fmDrive, True, Rig, TableName);
  try
    Cmd := Default(TFFWireCommand);
    Cmd.CmdId := 'c1';
    Cmd.Line := 'click 10 10';
    Runner.Enqueue(Cmd);

    SetLength(Events, 3);
    Events[0] := MakeUserEvent(ukekKeyDown, 0, 0.0);
    Events[1] := MakeUserEvent(ukekKeyDownEscape, 0, 1.0);
    Events[2] := MakeUserEvent(ukekKeyDownEscape, 0, 1.5);

    { keydown interrupts and drains the queue; Esc x2 then kills }
    Decision := Runner.PollUser(Events, 5.0, Interrupts);
    Assert.IsTrue(Decision = ddKillAll);
    Assert.IsTrue(Runner.Stopped);
    Assert.IsTrue(Length(Interrupts) = 2);
    Assert.IsTrue(Interrupts[0].Scope = nsUserInput);
    Assert.IsTrue(Interrupts[1].Scope = nsEscape);
  finally
    Runner.Free;
  end;
end;

{ A confirmation can hold a turn for tens of seconds while capture keeps
  sending a frame per second; the frame mapping and the element table the turn
  still references must survive more captures than the old 16-frame/8-table
  caps. }
procedure TRunnerTests.OldFrameAndTableSurviveLaterCaptures;
var
  Rig: TFFFakeBackends;
  Runner: TFFRunner;
  TableName, NextTable: string;
  Cmd: TFFWireCommand;
  Res: TFFCommandResult;
  Region: TFFRect4;
  Size: TFFUInt2;
  Elements: TArray<TFFAxElement>;
  Unchanged, Truncated: Boolean;
  Err: string;
  I: Integer;
begin
  Runner := MakeRunner(fmDryRun, False, Rig, TableName);
  try
    Assert.AreEqual('t1', TableName);
    Region[0] := 0;
    Region[1] := 0;
    Region[2] := 1280;
    Region[3] := 800;
    Size[0] := 1280;
    Size[1] := 800;
    { More captures than the old 16-frame cap, fewer than the 64-table cap. }
    for I := 2 to 40 do
    begin
      Rig.Ax.TreeNodes[0].Title := 'Save ' + IntToStr(I);
      Assert.IsTrue(Runner.PublishFrame(I, Region, Size, Rig.Ax.TreeNodes,
        NextTable, Elements, Unchanged, Truncated, Err), Err);
      Assert.IsFalse(Unchanged, 'a fresh table for the edited title');
    end;
    Rig.Ax.TreeNodes[0].Title := 'Save';

    { The turn's own frame still has a mapping. }
    Cmd := Default(TFFWireCommand);
    Cmd.CmdId := 'c-old-frame';
    Cmd.Line := 'click 100 100';
    Cmd.HasFrameSeq := True;
    Cmd.FrameSeq := 1;
    Runner.RunCommand(Cmd, 1, Res);
    Assert.IsTrue(Res.Ok, Res.Error);
    Assert.IsFalse(Res.HasError);
    Assert.AreEqual('dry-run', Res.Via);

    { And the element table published with that frame is still there. }
    Cmd := Default(TFFWireCommand);
    Cmd.CmdId := 'c-old-table';
    Cmd.Line := 'press #1';
    Cmd.HasElement := True;
    Cmd.ElementTable := TableName;
    Cmd.ElementN := 1;
    Runner.RunCommand(Cmd, 1, Res);
    Assert.IsTrue(Res.Ok, Res.Error);
    Assert.AreEqual('dry-run', Res.Via);
  finally
    Runner.Free;
  end;
end;

end.