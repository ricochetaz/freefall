unit Freefall.Runner;

{ The backend-driven session: the command pump clients/core/src/session.rs
  runs between brain messages. It owns the frame-mapping queue and the
  numbered element-table queue, applies the safety gates and the element-path
  decisions from Freefall.Session, and wires pointer lines into IFFInput.Post
  and element lines into IFFAccessibility.Act. Everything runs against the
  backend interfaces, so the fakes in Freefall.Backend.Fakes make it headless.
  Mirrors session::run / session::run_element / session::send_table, with
  larger retention windows than the Rust client's 16 frames / 8 tables (see
  the constants below). }

interface

uses
  System.SysUtils, System.Generics.Collections,
  Freefall.Protocol.Types, Freefall.Protocol.Envelope,
  Freefall.Lines, Freefall.Plan,
  Freefall.Session, Freefall.Privacy, Freefall.Backend, Freefall.Safety;

const
  { The desktop client keeps more mappings and tables than the Rust
    reference (16/8): a confirmation can hold a turn for up to 60 s (longer
    while the mouse rests on the pill pauses its countdown) while capture
    keeps sending one frame per second. 128 frames cover over two minutes of
    that wait and 64 tables keep the turn's element table readable; each
    frame mapping is only a handful of integers. }
  FFKeepFrames = 128;
  FFKeepTables = 64;

type
  { One frame mapping kept for later commands. }
  TFFFrameEntry = record
    Seq: Cardinal;
    Mapping: TFFMapping;
  end;

  { One numbered element table kept for element lines. }
  TFFTableEntry = record
    Name: string;
    Rows: TArray<TFFAxElement>;
  end;

  { What a user event took away, mirroring the InputNack the Rust session
    sends on a takeover or a kill: the nack scope, the drained command ids,
    the released held names and the failed results to report for them. }
  TFFUserInterrupt = record
    Scope: TFFNackScope;
    CmdIds: TArray<string>;
    Released: TFFStringArray;
    Failed: TArray<TFFCommandResult>;
  end;

  { Runs brain commands against the input and accessibility backends.
    One instance per session; not thread-safe. }
  TFFRunner = class
  private
    FInput: IFFInput;
    FAx: IFFAccessibility;
    FMode: TFFMode;
    FDriveConsent: Boolean;
    FPlatform: string;
    FStopped: Boolean;
    FBound: TFFTargetBinding;
    FHasBound: Boolean;
    FTargetName: string;
    FFrames: TList<TFFFrameEntry>;
    FTables: TList<TFFTableEntry>;
    FLastRows: TArray<TFFAxElement>;
    FLastFrame: TFFUInt2;
    FHasLastTable: Boolean;
    FTableSerial: Cardinal;
    FRefusalCmd: string;
    FRefusalHint: string;
    FFQueue: TList<TFFWireCommand>;
    FArbiter: TFFInputArbiter;
    FWake: Double;
    FHasWake: Boolean;
    function FindFrame(ASeq: Cardinal; out AMapping: TFFMapping): Boolean;
    function FindTable(const AName: string;
      out ARows: TArray<TFFAxElement>): Boolean;
    procedure PushFrame(ASeq: Cardinal; const AMapping: TFFMapping);
    procedure PushTable(const AName: string;
      const ARows: TArray<TFFAxElement>);
    { var, not out: RunCommand has already set ARes.CmdId/At before this call;
      an out parameter would zero the fields RunElement leaves untouched. }
    function RunElement(const ACmd: TFFWireCommand; AN: Cardinal;
      const AText: string; AAction: TFFElementAction;
      var ARes: TFFCommandResult): Boolean;
  public
    constructor Create(const AInput: IFFInput; const AAx: IFFAccessibility;
      AMode: TFFMode; ADriveConsent: Boolean; const APlatform: string);
    destructor Destroy; override;
    property Mode: TFFMode read FMode;
    property Stopped: Boolean read FStopped;
    property HasBound: Boolean read FHasBound;
    property Bound: TFFTargetBinding read FBound;
    property TargetName: string read FTargetName;
    { The background refusal recorded after a failed post (empty when none). }
    property RefusalCmd: string read FRefusalCmd;
    property RefusalHint: string read FRefusalHint;
    { The user stopped the session: every later command is refused. }
    procedure Stop;
    { Bind the session to one app instance (Private scope). AName is the app
      name open commands are checked against. }
    procedure Bind(const ABinding: TFFTargetBinding; const AName: string);
    { Record a frame mapping without an element table (fullscreen scope). }
    procedure AddFrame(const ASeq: Cardinal; const AMapping: TFFMapping);
    { Record a frame mapping and, when bound, read the element table for it:
      the same elements and frame as the last table resend the last name with
      AUnchanged, otherwise a new tN table is queued (cap FFKeepTables). }
    function PublishFrame(ASeq: Cardinal; const ARegion: TFFRect4;
      const ASize: TFFUInt2; const ARoots: TArray<TFFAxNode>;
      out ATableName: string; out AElements: TArray<TFFAxElement>;
      out AUnchanged: Boolean; out ATruncated: Boolean;
      out AErr: string): Boolean;
    { session.rs ax.query: read the bound target's tree afresh over the last
      frame mapping and build its element table. Unbound, or before the first
      frame: empty rows, AHasFrame False, nothing read. AErr carries a
      tree-read failure; AFrame is the frame the table was cut for. }
    function QueryTable(out ARows: TArray<TFFAxElement>;
      out AHasFrame: Boolean; out AFrame: TFFUInt2;
      out AErr: string): Boolean;
    { Run one brain command; ARes carries ok/error/observed exactly the way
      computer.command.results reports it. ANow is the frame clock (at). }
    procedure RunCommand(const ACmd: TFFWireCommand; ANow: Double;
      out ARes: TFFCommandResult);
    { ---- the session queue and the safety wiring (session.rs) ---- }
    { Append a command to the queue run_queue drains, oldest first. }
    procedure Enqueue(const ACmd: TFFWireCommand);
    function QueueCount: Integer;
    { A `wait` at the head of the queue is pending until its deadline. }
    property WakePending: Boolean read FHasWake;
    procedure ClearWake;
    { Let go of everything the agent holds, as a stop does; returns the names. }
    procedure ReleaseInput(out AReleased: TFFStringArray);
    { Feed one user-input event (session::on_user_event). Returns the decision;
      AInterrupt carries the nack scope, the drained ids, the released names and
      the failed results when the decision is not Ignore. }
    function OnUserEvent(const AEvent: TFFUserEvent; ANow: Double;
      out AInterrupt: TFFUserInterrupt): TFFDecision;
    { Feed a batch of events (session::poll_user over a supplied monitor): the
      strongest decision wins; AInterrupts collects each nack in order. }
    function PollUser(const AEvents: TArray<TFFUserEvent>; ANow: Double;
      out AInterrupts: TArray<TFFUserInterrupt>): TFFDecision;

    { ---- the session queue drain (session::run_queue) ---- }
    { Drop every queued command and any pending wait, as the brain's Label
      Paused/Listening does; the caller still releases held input. }
    procedure ClearQueue;
    { Run the head command once, honouring the wait gate: a `wait` line at the
      front defers the queue until its deadline passes (returns False, leaving
      the queue intact); otherwise the command runs, is popped, and ARes carries
      its result. ANow is the frame clock in seconds; a wait line carries
      milliseconds. The caller loops this with the per-command user poll (the OS
      input monitor is the Win-hooks stage), mirroring session::run_queue. }
    function RunNext(ANow: Double; out ARes: TFFCommandResult): Boolean;
  end;

implementation

function RowsEqual(const A, B: TArray<TFFAxElement>): Boolean;
var
  I: Integer;
begin
  if Length(A) <> Length(B) then
    Exit(False);
  for I := 0 to High(A) do
  begin
    if A[I].N <> B[I].N then
      Exit(False);
    if A[I].Role <> B[I].Role then
      Exit(False);
    if A[I].HasTitle <> B[I].HasTitle then
      Exit(False);
    if A[I].HasTitle and (A[I].Title <> B[I].Title) then
      Exit(False);
    if A[I].HasLabel <> B[I].HasLabel then
      Exit(False);
    if A[I].HasLabel and (A[I].LabelName <> B[I].LabelName) then
      Exit(False);
    if A[I].HasPlaceholder <> B[I].HasPlaceholder then
      Exit(False);
    if A[I].HasPlaceholder and (A[I].Placeholder <> B[I].Placeholder) then
      Exit(False);
    if A[I].HasId <> B[I].HasId then
      Exit(False);
    if A[I].HasId and (A[I].Id <> B[I].Id) then
      Exit(False);
    if A[I].HasValue <> B[I].HasValue then
      Exit(False);
    if A[I].HasValue and (A[I].Value <> B[I].Value) then
      Exit(False);
    if A[I].HasEnabled <> B[I].HasEnabled then
      Exit(False);
    if A[I].HasEnabled and (A[I].Enabled <> B[I].Enabled) then
      Exit(False);
    if (A[I].X <> B[I].X) or (A[I].Y <> B[I].Y) or
       (A[I].W <> B[I].W) or (A[I].H <> B[I].H) then
      Exit(False);
  end;
  Result := True;
end;

constructor TFFRunner.Create(const AInput: IFFInput;
  const AAx: IFFAccessibility; AMode: TFFMode; ADriveConsent: Boolean;
  const APlatform: string);
begin
  inherited Create;
  FInput := AInput;
  FAx := AAx;
  FMode := AMode;
  FDriveConsent := ADriveConsent;
  FPlatform := APlatform;
  FFrames := TList<TFFFrameEntry>.Create;
  FTables := TList<TFFTableEntry>.Create;
  FFQueue := TList<TFFWireCommand>.Create;
  FArbiter := TFFInputArbiter.Create;
  FWake := 0;
  FHasWake := False;
end;

destructor TFFRunner.Destroy;
begin
  FFrames.Free;
  FTables.Free;
  FFQueue.Free;
  FArbiter.Free;
  inherited;
end;

procedure TFFRunner.Stop;
begin
  FStopped := True;
end;

procedure TFFRunner.Bind(const ABinding: TFFTargetBinding;
  const AName: string);
begin
  FBound := ABinding;
  FHasBound := True;
  FTargetName := AName;
end;

function TFFRunner.FindFrame(ASeq: Cardinal;
  out AMapping: TFFMapping): Boolean;
var
  I: Integer;
begin
  for I := FFrames.Count - 1 downto 0 do
    if FFrames[I].Seq = ASeq then
    begin
      AMapping := FFrames[I].Mapping;
      Exit(True);
    end;
  Exit(False);
end;

function TFFRunner.FindTable(const AName: string;
  out ARows: TArray<TFFAxElement>): Boolean;
var
  I: Integer;
begin
  for I := FTables.Count - 1 downto 0 do
    if FTables[I].Name = AName then
    begin
      ARows := FTables[I].Rows;
      Exit(True);
    end;
  Exit(False);
end;

procedure TFFRunner.PushFrame(ASeq: Cardinal; const AMapping: TFFMapping);
var
  Entry: TFFFrameEntry;
begin
  Entry.Seq := ASeq;
  Entry.Mapping := AMapping;
  FFrames.Add(Entry);
  while FFrames.Count > FFKeepFrames do
    FFrames.Delete(0);
end;

procedure TFFRunner.PushTable(const AName: string;
  const ARows: TArray<TFFAxElement>);
var
  Entry: TFFTableEntry;
begin
  Entry.Name := AName;
  Entry.Rows := ARows;
  FTables.Add(Entry);
  while FTables.Count > FFKeepTables do
    FTables.Delete(0);
end;

procedure TFFRunner.AddFrame(const ASeq: Cardinal;
  const AMapping: TFFMapping);
begin
  PushFrame(ASeq, AMapping);
end;

function TFFRunner.PublishFrame(ASeq: Cardinal; const ARegion: TFFRect4;
  const ASize: TFFUInt2; const ARoots: TArray<TFFAxNode>;
  out ATableName: string; out AElements: TArray<TFFAxElement>;
  out AUnchanged: Boolean; out ATruncated: Boolean;
  out AErr: string): Boolean;
var
  Mapping: TFFMapping;
  Nodes: TArray<TFFAxNode>;
  Rows: TArray<TFFAxElement>;
begin
  ATableName := '';
  SetLength(AElements, 0);
  AUnchanged := False;
  ATruncated := False;
  AErr := '';
  Mapping.RegionX := ARegion[0];
  Mapping.RegionY := ARegion[1];
  Mapping.RegionW := ARegion[2];
  Mapping.RegionH := ARegion[3];
  Mapping.FrameW := Integer(ASize[0]);
  Mapping.FrameH := Integer(ASize[1]);
  PushFrame(ASeq, Mapping);
  if not FHasBound then
    Exit(True);
  if not FAx.Tree(FBound, ARegion, ASize, Nodes, AErr) then
    Exit(False);
  FFElementTable(Nodes, FBound, ASize, Rows, ATruncated);
  AElements := Rows;
  if FHasLastTable and RowsEqual(FLastRows, Rows) and
    (FLastFrame[0] = ASize[0]) and (FLastFrame[1] = ASize[1]) then
  begin
    { Same elements and frame as the last table: resend the last name. }
    if FTables.Count > 0 then
      ATableName := FTables[FTables.Count - 1].Name;
    AUnchanged := True;
    Exit(True);
  end;
  Inc(FTableSerial);
  ATableName := 't' + IntToStr(FTableSerial);
  PushTable(ATableName, Rows);
  FLastRows := Rows;
  FLastFrame := ASize;
  FHasLastTable := True;
  Exit(True);
end;

function TFFRunner.QueryTable(out ARows: TArray<TFFAxElement>;
  out AHasFrame: Boolean; out AFrame: TFFUInt2; out AErr: string): Boolean;
var
  Mapping: TFFMapping;
  Region: TFFRect4;
  Nodes: TArray<TFFAxNode>;
  Truncated: Boolean;
begin
  SetLength(ARows, 0);
  AHasFrame := False;
  AFrame[0] := 0;
  AFrame[1] := 0;
  AErr := '';
  if not FHasBound or (FFrames.Count = 0) then
    Exit(True);
  AHasFrame := True;
  Mapping := FFrames[FFrames.Count - 1].Mapping;
  Region[0] := Mapping.RegionX;
  Region[1] := Mapping.RegionY;
  Region[2] := Mapping.RegionW;
  Region[3] := Mapping.RegionH;
  AFrame[0] := Cardinal(Mapping.FrameW);
  AFrame[1] := Cardinal(Mapping.FrameH);
  if not FAx.Tree(FBound, Region, AFrame, Nodes, AErr) then
    Exit(False);
  FFElementTable(Nodes, FBound, AFrame, ARows, Truncated);
  Exit(True);
end;

function TFFRunner.RunElement(const ACmd: TFFWireCommand; AN: Cardinal;
  const AText: string; AAction: TFFElementAction;
  var ARes: TFFCommandResult): Boolean;
var
  Rows: TArray<TFFAxElement>;
  I: Integer;
  Found: Boolean;
  Mapping: TFFMapping;
  Nodes: TArray<TFFAxNode>;
  TreeErr: string;
  TableRows: TArray<TFFAxElement>;
  Truncated: Boolean;
  Element: TFFAxElement;
  Act: TFFAxAction;
  Via: string;
  ActErr: string;
begin
  Result := True;
  if not FHasBound then
  begin
    ARes.HasError := True;
    ARes.Error := FFErrNoTargetApp;
    Exit;
  end;
  if not ACmd.HasElement then
  begin
    ARes.HasError := True;
    ARes.Error := FFErrElementNoTable;
    Exit;
  end;
  if Cardinal(ACmd.ElementN) <> AN then
  begin
    ARes.HasError := True;
    ARes.Error := FFErrElementIdDiffers;
    Exit;
  end;
  if not FindTable(ACmd.ElementTable, Rows) then
  begin
    ARes.HasError := True;
    ARes.Error := FFStaleTarget;
    Exit;
  end;
  Found := False;
  Element := Default(TFFAxElement);
  for I := 0 to High(Rows) do
    if Rows[I].HasN and (Rows[I].N = AN) then
    begin
      Element := Rows[I];
      Found := True;
      Break;
    end;
  if not Found then
  begin
    ARes.HasError := True;
    ARes.Error := FFStaleTarget;
    Exit;
  end;
  if FFrames.Count = 0 then
  begin
    ARes.HasError := True;
    ARes.Error := FFNoFrameMapping;
    Exit;
  end;
  Mapping := FFrames[FFrames.Count - 1].Mapping;
  { The frame is [w, h]; rebuild the TFFUInt2 the backends expect. }
  var Region: TFFRect4;
  var Size: TFFUInt2;
  Region[0] := Mapping.RegionX;
  Region[1] := Mapping.RegionY;
  Region[2] := Mapping.RegionW;
  Region[3] := Mapping.RegionH;
  Size[0] := Cardinal(Mapping.FrameW);
  Size[1] := Cardinal(Mapping.FrameH);
  if not FAx.Tree(FBound, Region, Size, Nodes, TreeErr) then
  begin
    ARes.HasError := True;
    ARes.Error := TreeErr;
    Exit;
  end;
  FFElementTable(Nodes, FBound, Size, TableRows, Truncated);
  Found := False;
  for I := 0 to High(TableRows) do
    if FFElementSame(Element, TableRows[I]) then
    begin
      Element := TableRows[I];
      Found := True;
      Break;
    end;
  if not Found then
  begin
    ARes.HasError := True;
    ARes.Error := FFStaleTarget;
    Exit;
  end;
  if FFElementDisabled(Element) and (AAction <> eaFocus) then
  begin
    ARes.HasError := True;
    ARes.Error := FFErrElementDisabled;
    Exit;
  end;
  if FFBackgroundFocusRefusal(FMode, AAction, Element.Role) then
  begin
    ARes.HasError := True;
    ARes.Error := FFErrBackgroundFocus;
    Exit;
  end;
  ARes.HasElementReadBack := True;
  ARes.Role := Element.Role;
  ARes.HasTitle := Element.HasTitle;
  ARes.Title := Element.Title;
  ARes.HasLabel := Element.HasLabel;
  ARes.LabelName := Element.LabelName;
  if FMode = fmDryRun then
  begin
    ARes.Ok := True;
    ARes.HasVia := True;
    ARes.Via := 'dry-run';
    SetLength(ARes.Planned, 1);
    ARes.Planned[0] := 'ax ' + FFElementActionVerb(AAction) + ' #' +
      IntToStr(AN);
    Exit;
  end;
  case AAction of
    eaPress:
      Act.Kind := aakPress;
    eaFocus:
      Act.Kind := aakFocus;
  else
    Act.Kind := aakInsert;
  end;
  Act.Text := AText;
  if FAx.Act(FBound, Element, Act, Via, ActErr) then
  begin
    ARes.Ok := True;
    ARes.HasVia := True;
    ARes.Via := Via;
  end
  else
  begin
    ARes.HasError := True;
    ARes.Error := ActErr;
  end;
end;

procedure TFFRunner.RunCommand(const ACmd: TFFWireCommand; ANow: Double;
  out ARes: TFFCommandResult);
var
  Line: TFFLine;
  Err: string;
  N: Cardinal;
  EText: string;
  EAction: TFFElementAction;
  Seq: Cardinal;
  Mapping: TFFMapping;
  Events: TFFPlannedEventList;
  Via: string;
  PostErr: string;
  Released: TFFStringArray;
  Ups: TArray<TFFPlannedEvent>;
  RelErr: string;
  Hint: string;
  DryPlanned: Boolean;
  I: Integer;
begin
  ARes := Default(TFFCommandResult);
  ARes.CmdId := ACmd.CmdId;
  ARes.At := ANow;

  if FStopped then
  begin
    ARes.HasError := True;
    ARes.Error := FFErrStoppedByUser;
    Exit;
  end;
  if not FFLineParse(ACmd.Line, Err, Line) then
  begin
    ARes.HasError := True;
    ARes.Error := 'bad_command: ' + Err;
    Exit;
  end;
  if not FFLinePostsInput(Line) then
  begin
    ARes.Ok := True;
    ARes.HasVia := True;
    ARes.Via := 'noop';
    Exit;
  end;
  if not FFCheckMode(FMode, ACmd.HasMode, ACmd.Mode, FDriveConsent,
    FHasBound, Err) then
  begin
    ARes.HasError := True;
    ARes.Error := Err;
    Exit;
  end;

  if FFLineIsElement(Line) then
  begin
    if FFLineElementAction(Line, N, EText, EAction) then
      RunElement(ACmd, N, EText, EAction, ARes)
    else
    begin
      ARes.HasError := True;
      ARes.Error := FFErrElementNoTable;
    end;
    Exit;
  end;

  if (Line.Kind = lkRelease) and (Line.Key = 'all') then
  begin
    { Rust checks Mode::DryRun only: guide mode actually releases what the
      agent still holds. }
    if FMode = fmDryRun then
    begin
      ARes.Ok := True;
      ARes.HasVia := True;
      ARes.Via := 'dry-run';
      SetLength(ARes.Planned, 1);
      ARes.Planned[0] := 'release all';
    end
    else
    begin
      { A release failure is logged, never fatal: released stays empty. }
      Released := nil;
      FInput.ReleaseAll(Released, RelErr);
      ARes.Ok := True;
      ARes.HasVia := True;
      ARes.Via := 'hid-events';
      ARes.HasReleased := True;
      SetLength(ARes.Released, Length(Released));
      for I := 0 to High(Released) do
        ARes.Released[I] := Released[I];
    end;
    Exit;
  end;

  if Line.Kind = lkOpen then
  begin
    if not FFCheckOpen(FHasBound, FTargetName, Line.Target, FMode,
      DryPlanned, Err) then
    begin
      ARes.HasError := True;
      ARes.Error := Err;
    end
    else
    begin
      ARes.Ok := True;
      ARes.HasVia := True;
      ARes.Via := 'dry-run';
      SetLength(ARes.Planned, 1);
      ARes.Planned[0] := 'open';
    end;
    Exit;
  end;

  if ACmd.HasFrameSeq then
    Seq := ACmd.FrameSeq
  else if ACmd.HasSeq then
    Seq := ACmd.Seq
  else
  begin
    ARes.HasError := True;
    ARes.Error := FFNoFrameMapping;
    Exit;
  end;
  if not FindFrame(Seq, Mapping) then
  begin
    ARes.HasError := True;
    ARes.Error := FFNoFrameMapping;
    Exit;
  end;
  if not FFLinePlan(Line, Mapping, Events, Err) then
  begin
    ARes.HasError := True;
    ARes.Error := Err;
    Exit;
  end;

  if FMode = fmDryRun then
  begin
    ARes.Ok := True;
    ARes.HasVia := True;
    ARes.Via := 'dry-run';
    SetLength(ARes.Planned, Length(Events));
    for I := 0 to High(Events) do
      ARes.Planned[I] := FFEventText(Events[I]);
    Exit;
  end;

  SetLength(Ups, Length(Events));
  for I := 0 to High(Events) do
    Ups[I] := Events[I];
  if FInput.Post(Ups, FMode, FHasBound, FBound, Via, PostErr) then
  begin
    ARes.Ok := True;
    ARes.HasVia := True;
    ARes.Via := Via;
  end
  else
  begin
    { Part of the events may have gone out: let go of anything the agent
      still holds before reporting the failure. }
    Released := nil;
    FInput.LetGo(Released, RelErr);
    Hint := '';
    if (FPlatform = 'windows') and (FMode = fmBackground) and
      (PostErr = 'off_target_window') then
      Hint := FFRefusalHint(Events);
    if Hint <> '' then
    begin
      FRefusalCmd := ACmd.CmdId;
      FRefusalHint := Hint;
    end;
    ARes.HasError := True;
    ARes.Error := PostErr;
  end;
end;

procedure TFFRunner.Enqueue(const ACmd: TFFWireCommand);
begin
  FFQueue.Add(ACmd);
end;

function TFFRunner.QueueCount: Integer;
begin
  Result := FFQueue.Count;
end;

procedure TFFRunner.ClearWake;
begin
  FHasWake := False;
  FWake := 0;
end;

procedure TFFRunner.ReleaseInput(out AReleased: TFFStringArray);
var
  Err: string;
begin
  SetLength(AReleased, 0);
  if FFModePostsNothing(FMode) then
    Exit;
  { A release failure is logged, never fatal: nothing counts as released. }
  if not FInput.LetGo(AReleased, Err) then
    SetLength(AReleased, 0);
end;

function TFFRunner.OnUserEvent(const AEvent: TFFUserEvent; ANow: Double;
  out AInterrupt: TFFUserInterrupt): TFFDecision;
var
  Interrupts: Boolean;
  Busy: Boolean;
  Held: TFFStringArray;
  I: Integer;
  Res: TFFCommandResult;
begin
  AInterrupt.Scope := nsUserInput;
  SetLength(AInterrupt.CmdIds, 0);
  SetLength(AInterrupt.Released, 0);
  SetLength(AInterrupt.Failed, 0);

  { Takeover applies outside background/guide, and only while commands are in
    flight or the agent holds a key or button. Esc twice applies in every mode. }
  Interrupts := (FMode <> fmBackground) and (FMode <> fmGuide);
  Held := FInput.HeldNames;
  Busy := Interrupts and ((FFQueue.Count > 0) or (Length(Held) > 0));
  Result := FArbiter.Observe(AEvent, Busy);
  if Result = ddIgnore then
    Exit;

  if Result = ddKillAll then
  begin
    FStopped := True;
    AInterrupt.Scope := nsEscape;
  end
  else
    AInterrupt.Scope := nsUserInput;

  { Let go of whatever the agent holds, drop any pending wait, and drain the
    queue: every command left behind fails as interrupted by the user. }
  ReleaseInput(AInterrupt.Released);
  FHasWake := False;
  FWake := 0;
  SetLength(AInterrupt.CmdIds, FFQueue.Count);
  SetLength(AInterrupt.Failed, FFQueue.Count);
  for I := 0 to FFQueue.Count - 1 do
  begin
    AInterrupt.CmdIds[I] := FFQueue[I].CmdId;
    Res := Default(TFFCommandResult);
    Res.CmdId := FFQueue[I].CmdId;
    Res.Ok := False;
    Res.At := ANow;
    Res.HasError := True;
    Res.Error := FFErrInterruptedByUser;
    AInterrupt.Failed[I] := Res;
  end;
  FFQueue.Clear;
end;

function TFFRunner.PollUser(const AEvents: TArray<TFFUserEvent>;
  ANow: Double; out AInterrupts: TArray<TFFUserInterrupt>): TFFDecision;
var
  Strongest: TFFDecision;
  I: Integer;
  D: TFFDecision;
  Intr: TFFUserInterrupt;
begin
  SetLength(AInterrupts, 0);
  Strongest := ddIgnore;
  for I := 0 to High(AEvents) do
  begin
    D := OnUserEvent(AEvents[I], ANow, Intr);
    if D <> ddIgnore then
    begin
      SetLength(AInterrupts, Length(AInterrupts) + 1);
      AInterrupts[High(AInterrupts)] := Intr;
      if D = ddKillAll then
        Strongest := ddKillAll
      else if Strongest = ddIgnore then
        Strongest := ddInterrupt;
    end;
  end;
  Result := Strongest;
end;

procedure TFFRunner.ClearQueue;
begin
  FFQueue.Clear;
  FHasWake := False;
  FWake := 0;
end;

function TFFRunner.RunNext(ANow: Double; out ARes: TFFCommandResult): Boolean;
var
  Cmd: TFFWireCommand;
  Line: TFFLine;
  Err: string;
begin
  Result := False;
  ARes := Default(TFFCommandResult);
  if FFQueue.Count = 0 then
    Exit;
  Cmd := FFQueue[0];
  { A `wait` line at the head defers the queue until its deadline; once the
    time is up the wait runs (as a no-op) and the queue moves on. }
  if FFLineParse(Cmd.Line, Err, Line) and (Line.Kind = lkWait) and
    not FStopped then
  begin
    if not FHasWake then
    begin
      FWake := ANow + (Line.Ms / 1000.0);
      FHasWake := True;
    end;
    if ANow < FWake then
      Exit;
    FHasWake := False;
    FWake := 0;
  end;
  RunCommand(Cmd, ANow, ARes);
  FFQueue.Delete(0);
  Result := True;
end;

end.