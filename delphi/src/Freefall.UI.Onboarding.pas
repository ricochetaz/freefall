unit Freefall.UI.Onboarding;

{ The first-run flow as a pure state machine, ported one for one from
  app/Sources/FreefallCore/Onboarding.swift, so its gates are testable
  headless: no Win32, no clock, no disk. The GUI (stage 6 part 3 wiring)
  feeds fresh facts on every move.

  Three steps on screen (Agent, Permissions, Voice), then an optional
  practice run. The Agent tab has two pages: pick the agent, then what is
  sent and to whom, because who receives data depends on the agent.

  Two pages are gates that Skip never passes:
  - share: the disclosure (what is sent, and to whom). Nothing moves past
    it until the consent covers every company that would receive data.
  - permissions: Accessibility, Screen Recording, Microphone. Continue
    works without a grant, because the OS cannot be forced and each one
    can be turned on later. When all are already allowed the page is
    passed over (counted as seen): finished setup is never asked again.
  The only thing that may send a frame (the dry run on the practice page)
  comes after both, and needs the consent at that moment. }

interface

uses
  System.SysUtils;

const
  { How many tabs sit at the top of every page. }
  FFOnboardingTabCount = 3;

type
  { The five pages in order; the ordinals match the Swift raw values. }
  TFFOnboardingStep = (fosAgent, fosShare, fosPermissions, fosVoice, fosPractice);

  { The tabs shown above every page; practice belongs to none. }
  TFFOnboardingTab = (fotAgent, fotPermissions, fotVoice);

  { What the app knows right now, read fresh on every move. }
  TFFOnboardingFacts = record
    { The accepted consent covers everyone who would receive data now. }
    ConsentCovered: Boolean;
    { Accessibility, Screen Recording and Microphone are all allowed now. }
    PermissionsGranted: Boolean;
  end;

  { One row per permission on the permissions page: the allowed ones fold
    into one line, the first missing one is open with its button, the
    rest wait below it. }
  TFFPermissionFocus = (pfDone, pfCurrent, pfWaiting);
  TFFPermissionFocusList = array of TFFPermissionFocus;

{ Page helpers. Stable words for persistence, not raw ordinals. }

{ The short name of the page. }
function FFStepName(AStep: TFFOnboardingStep): string;

{ The saved storage key of the page ("" is not a valid round trip). }
function FFStepKey(AStep: TFFOnboardingStep): string;

{ Skip never moves past a gate; only share and permissions gate. }
function FFStepIsGate(AStep: TFFOnboardingStep): Boolean;

{ Key back to step; False for unknown keys (resume then starts fresh). }
function FFStepFromKey(const AKey: string; out AStep: TFFOnboardingStep): Boolean;

{ The tab number this page sits in (1..FFOnboardingTabCount), or 0 when
  the page belongs to no tab (practice). }
function FFStepTabNumber(AStep: TFFOnboardingStep): Integer;

{ The permissions page rows in page order for the granted flags. }
function FFPermissionFocusRows(const AGranted: array of Boolean): TFFPermissionFocusList;

type
  { The first-run flow with its two gates. }
  TFFOnboardingFlow = class
  strict private
    FStep: TFFOnboardingStep;
    FSeen: set of TFFOnboardingStep;
    FFinished: Boolean;
    { Move to a page, counted as shown. }
    procedure Go(AStep: TFFOnboardingStep);
  public
    constructor Create(AStep: TFFOnboardingStep = fosAgent);
    function Step: TFFOnboardingStep;
    function Finished: Boolean;
    { Was this page ever shown (or passed over as already done)? }
    function Seen(AStep: TFFOnboardingStep): Boolean;
    { "Step 2 of 3", or "Practice, optional" after the three steps. }
    function Position: string;
    function CanGoBack: Boolean;
    { Skip is offered on the agent page (it lands on the disclosure) and on
      Voice (it lands on the practice page). Never on a gate, and not on
      the practice page, whose Done already finishes. }
    function CanSkip: Boolean;
    { Where Skip goes: the next gate, else the practice page. }
    function SkipTarget: TFFOnboardingStep;
    { May the user leave this page forward? }
    function CanContinue(const AFacts: TFFOnboardingFacts): Boolean;
    { Done needs the consent and the permissions page shown (or passed over
      because everything was already allowed). }
    function CanFinish(const AFacts: TFFOnboardingFacts): Boolean;
    { Can a page be entered from here with these facts? Everything after
      the share page needs the consent. }
    function CanEnter(AStep: TFFOnboardingStep; const AFacts: TFFOnboardingFacts): Boolean;
    { May anything be sent (a frame, audio, a request to the model)? Only
      after the share page was shown and with the consent covering everyone. }
    function MaySend(const AFacts: TFFOnboardingFacts): Boolean;
    function Back: Boolean;
    { Continue. On the last page it finishes. Returns false when refused.
      Leaving the share page with every permission already allowed goes
      straight to Voice: the permissions page has nothing left to do. }
    function Next(const AFacts: TFFOnboardingFacts): Boolean;
    function Skip(const AFacts: TFFOnboardingFacts): Boolean;
    { A flow that reached AStep through every page before it, with the
      consent given (screenshots and previews). }
    class function WalkedTo(AStep: TFFOnboardingStep): TFFOnboardingFlow;
    { Where a first run left off (ASavedKey is a FFStepKey), reached
      through the same moves and gates as by hand: without the consent it
      stops at the disclosure, and allowed permissions are passed over. An
      empty or unknown key starts from the first page. }
    class function Resume(const ASavedKey: string;
      const AFacts: TFFOnboardingFacts): TFFOnboardingFlow;
  end;

implementation

function FFStepName(AStep: TFFOnboardingStep): string;
begin
  case AStep of
    fosAgent: Result := 'Agent';
    fosShare: Result := 'What is sent';
    fosPermissions: Result := 'Permissions';
    fosVoice: Result := 'Voice';
    fosPractice: Result := 'Practice';
  else
    Result := 'Unknown';
  end;
end;

function FFStepKey(AStep: TFFOnboardingStep): string;
begin
  case AStep of
    fosAgent: Result := 'agent';
    fosShare: Result := 'share';
    fosPermissions: Result := 'permissions';
    fosVoice: Result := 'voice';
    fosPractice: Result := 'practice';
  else
    Result := '';
  end;
end;

function FFStepIsGate(AStep: TFFOnboardingStep): Boolean;
begin
  Result := (AStep = fosShare) or (AStep = fosPermissions);
end;

function FFStepFromKey(const AKey: string; out AStep: TFFOnboardingStep): Boolean;
begin
  if AKey = 'agent' then
    AStep := fosAgent
  else if AKey = 'share' then
    AStep := fosShare
  else if AKey = 'permissions' then
    AStep := fosPermissions
  else if AKey = 'voice' then
    AStep := fosVoice
  else if AKey = 'practice' then
    AStep := fosPractice
  else
    Exit(False);
  Result := True;
end;

function FFStepTabNumber(AStep: TFFOnboardingStep): Integer;
begin
  case AStep of
    fosAgent, fosShare: Result := 1;
    fosPermissions: Result := 2;
    fosVoice: Result := 3;
  else
    Result := 0;
  end;
end;

function FFPermissionFocusRows(
  const AGranted: array of Boolean): TFFPermissionFocusList;
var
  I, First: Integer;
begin
  { First = the index of the first missing permission, or -1 when none. }
  First := -1;
  for I := 0 to High(AGranted) do
    if (not AGranted[I]) and (First = -1) then
      First := I;
  SetLength(Result, Length(AGranted));
  for I := 0 to High(AGranted) do
    if AGranted[I] then
      Result[I] := pfDone
    else if I = First then
      Result[I] := pfCurrent
    else
      Result[I] := pfWaiting;
end;

constructor TFFOnboardingFlow.Create(AStep: TFFOnboardingStep);
begin
  inherited Create;
  FStep := AStep;
  FSeen := [AStep];
  FFinished := False;
end;

procedure TFFOnboardingFlow.Go(AStep: TFFOnboardingStep);
begin
  FStep := AStep;
  Include(FSeen, AStep);
end;

function TFFOnboardingFlow.Step: TFFOnboardingStep;
begin
  Result := FStep;
end;

function TFFOnboardingFlow.Finished: Boolean;
begin
  Result := FFinished;
end;

function TFFOnboardingFlow.Seen(AStep: TFFOnboardingStep): Boolean;
begin
  Result := AStep in FSeen;
end;

function TFFOnboardingFlow.Position: string;
begin
  if FFStepTabNumber(FStep) = 0 then
    Result := 'Practice, optional'
  else
    Result := 'Step ' + IntToStr(FFStepTabNumber(FStep)) + ' of ' +
      IntToStr(FFOnboardingTabCount);
end;

function TFFOnboardingFlow.CanGoBack: Boolean;
begin
  Result := (FStep <> fosAgent) and (not FFinished);
end;

function TFFOnboardingFlow.CanSkip: Boolean;
begin
  Result := ((FStep = fosAgent) or (FStep = fosVoice)) and (not FFinished);
end;

function TFFOnboardingFlow.CanContinue(const AFacts: TFFOnboardingFacts): Boolean;
begin
  if FFinished then
    Result := False
  else if FStep = fosShare then
    Result := AFacts.ConsentCovered
  else if FStep = fosPractice then
    Result := CanFinish(AFacts)
  else
    Result := True;
end;

function TFFOnboardingFlow.CanFinish(const AFacts: TFFOnboardingFacts): Boolean;
begin
  Result := AFacts.ConsentCovered and Seen(fosShare) and Seen(fosPermissions);
end;

function TFFOnboardingFlow.CanEnter(AStep: TFFOnboardingStep;
  const AFacts: TFFOnboardingFacts): Boolean;
begin
  if AStep <= fosShare then
    Result := True
  else
    Result := AFacts.ConsentCovered and Seen(fosShare);
end;

function TFFOnboardingFlow.MaySend(const AFacts: TFFOnboardingFacts): Boolean;
begin
  Result := AFacts.ConsentCovered and Seen(fosShare) and
    (FStep > fosShare);
end;

function TFFOnboardingFlow.Back: Boolean;
begin
  if not CanGoBack then
    Exit(False);
  case FStep of
    fosVoice: Go(fosPermissions);
    fosPermissions: Go(fosShare);
    fosShare: Go(fosAgent);
    fosPractice: Go(fosVoice);
  else
    Exit(False);
  end;
  Result := True;
end;

function TFFOnboardingFlow.Next(const AFacts: TFFOnboardingFacts): Boolean;
var
  Target: TFFOnboardingStep;
begin
  if not CanContinue(AFacts) then
    Exit(False);
  if FStep = fosPractice then
  begin
    FFinished := True;
    Exit(True);
  end;
  Target := TFFOnboardingStep(Ord(FStep) + 1);
  if not CanEnter(Target, AFacts) then
    Exit(False);
  if Target = fosPermissions then
    if AFacts.PermissionsGranted then
    begin
      { Nothing left to do on that page: fold it away. }
      Include(FSeen, fosPermissions);
      Target := fosVoice;
    end;
  Go(Target);
  Result := True;
end;

function TFFOnboardingFlow.SkipTarget: TFFOnboardingStep;
var
  S: TFFOnboardingStep;
begin
  { The first gate above the current page, else the practice page. }
  for S := fosAgent to fosPractice do
    if (S > FStep) and FFStepIsGate(S) then
      Exit(S);
  Exit(fosPractice);
end;

function TFFOnboardingFlow.Skip(const AFacts: TFFOnboardingFacts): Boolean;
begin
  Result := False;
  if not CanSkip then
    Exit;
  if not CanEnter(SkipTarget, AFacts) then
    Exit;
  Go(SkipTarget);
  Result := True;
end;

class function TFFOnboardingFlow.WalkedTo(
  AStep: TFFOnboardingStep): TFFOnboardingFlow;
var
  Facts: TFFOnboardingFacts;
begin
  Result := TFFOnboardingFlow.Create;
  Facts.ConsentCovered := True;
  Facts.PermissionsGranted := False;
  while Result.Step < AStep do
    if not Result.Next(Facts) then
      Break;
end;

class function TFFOnboardingFlow.Resume(const ASavedKey: string;
  const AFacts: TFFOnboardingFacts): TFFOnboardingFlow;
var
  Target: TFFOnboardingStep;
begin
  Result := TFFOnboardingFlow.Create;
  if not FFStepFromKey(ASavedKey, Target) then
    Exit;
  while Result.Step < Target do
    if not Result.Next(AFacts) then
      Break;
end;

end.