unit Freefall.Safety;

{ Client-side safety decisions, mirroring clients/core/src/safety.rs: the
  double-Escape kill switch, the input arbiter that tells the agent's own
  input from the user's, and the confirmation policy a UI-less client answers
  with. Pure logic only, no Win32 - everything is tested headless. }

interface

const
  { Tag stamped on every input event the agent posts, so the monitor can tell
    agent input from the user's. Same value as the Python core and the Rust
    client. }
  FFEventTag: Int64 = $05C7D1FE;

type
  { One user-input event as the hooks report it. Kind mirrors the Rust
    UserEventKind variants one to one. }
  TFFUserEventKind = (ukekKeyDown, ukekKeyDownEscape, ukekKeyUp,
    ukekMouseDown, ukekMouseUp, ukekMouseMove, ukekScroll);

  TFFUserEvent = record
    Kind: TFFUserEventKind;
    { EVENT_TAG when the OS reports agent-posted input. }
    Tag: Int64;
    { Client-clock seconds. }
    At: Double;
  end;

  { What the session does with one observed user event. }
  TFFDecision = (ddIgnore, ddInterrupt, ddKillAll);

  { The answer to confirm.request. Both auto-answers mirror the Rust
    ConfirmPolicy (deny is its default); cpPrompt hands the request to the
    UI layer instead: the client parks it (TFFClient + TFFConfirmFlow) and
    the caller answers or lets the countdown expire (timeout = denial). }
  TFFConfirmPolicy = (cpDeny, cpApprove, cpPrompt);

  { Double-Escape stop: two Escapes inside the window trigger it; a later
    trigger keeps the first reason. Mirrors KillSwitch. }
  TFFKillSwitch = record
    FHasLast: Boolean;
    FLast: Double;
    FReason: string;
    function Stopped: Boolean;
    function Reason: string;
    { Returns True when this Escape is the second within the window. }
    function OnEscape(At: Double): Boolean;
    procedure Trigger(const AWhy: string);
    procedure Reset;
  end;

  { Watches user input and decides what the session must do. Mirrors
    InputArbiter: owns the kill switch and the recent-move window. }
  TFFInputArbiter = class
  private
    FKill: TFFKillSwitch;
    FMoves: TArray<Double>;
  public
    constructor Create;
    { Observe one user event; AAgentBusy tells whether the agent is acting
      (only while busy does user input interrupt). }
    function Observe(const AEvent: TFFUserEvent;
      AAgentBusy: Boolean): TFFDecision;
    property Kill: TFFKillSwitch read FKill;
  end;

const
  FFConfirmPolicyDefault: TFFConfirmPolicy = cpDeny;

function FFKillSwitchNew: TFFKillSwitch;

implementation

const
  { Seconds between two Escapes that count as a stop. }
  FFKillWindowS = 1.0;

  { Mouse moves inside this window count towards the interrupt triple. }
  FFMovesWindowS = 0.25;

function FFKillSwitchNew: TFFKillSwitch;
begin
  Result.FHasLast := False;
  Result.FLast := 0.0;
  Result.FReason := '';
end;

function TFFKillSwitch.Stopped: Boolean;
begin
  Result := FReason <> '';
end;

function TFFKillSwitch.Reason: string;
begin
  Result := FReason;
end;

function TFFKillSwitch.OnEscape(At: Double): Boolean;
begin
  if FHasLast and (At - FLast >= 0.0) and (At - FLast <= FFKillWindowS) then
  begin
    Trigger('Esc pressed twice');
    FHasLast := False;
    Result := True;
  end
  else
  begin
    FHasLast := True;
    FLast := At;
    Result := False;
  end;
end;

procedure TFFKillSwitch.Trigger(const AWhy: string);
begin
  if FReason = '' then
    FReason := AWhy;
end;

procedure TFFKillSwitch.Reset;
begin
  FReason := '';
  FLast := 0.0;
  FHasLast := False;
end;

constructor TFFInputArbiter.Create;
begin
  FKill := FFKillSwitchNew;
  SetLength(FMoves, 0);
end;

function TFFInputArbiter.Observe(const AEvent: TFFUserEvent;
  AAgentBusy: Boolean): TFFDecision;
var
  I, J: Integer;
begin
  { Agent-posted input never counts as user intent. }
  if AEvent.Tag = FFEventTag then
    Exit(ddIgnore);

  if AEvent.Kind = ukekKeyDownEscape then
  begin
    if FKill.OnEscape(AEvent.At) then
      Exit(ddKillAll);
    if AAgentBusy then
      Exit(ddInterrupt);
    Exit(ddIgnore);
  end;

  { Idle machine: nothing interrupts. }
  if not AAgentBusy then
    Exit(ddIgnore);

  case AEvent.Kind of
    ukekKeyDown, ukekMouseDown, ukekScroll:
      Result := ddInterrupt;
    ukekMouseMove:
      begin
        { Keep only moves inside the window, then push this one; three in
          the window is a takeover. }
        J := 0;
        for I := 0 to High(FMoves) do
          if AEvent.At - FMoves[I] <= FFMovesWindowS then
          begin
            FMoves[J] := FMoves[I];
            Inc(J);
          end;
        SetLength(FMoves, J + 1);
        FMoves[J] := AEvent.At;
        if Length(FMoves) >= 3 then
          Result := ddInterrupt
        else
          Result := ddIgnore;
      end;
    ukekKeyUp, ukekMouseUp:
      Result := ddIgnore;
  else
    Result := ddIgnore;
  end;
end;

end.