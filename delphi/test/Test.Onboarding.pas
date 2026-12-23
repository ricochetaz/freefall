unit Test.Onboarding;

{ The first-run flow gates: the share disclosure, the permissions pass-over,
   skip routing, resume replay and the permissions-page rows. Mirrors
   OnboardingFlow from app/Sources/FreefallCore/Onboarding.swift. }

interface

uses
  DUnitX.TestFramework;

type
  [TestFixture]
  TOnboardingTests = class
  public
    [Test]
    procedure FreshFlowStartsAtAgentPage;
    [Test]
    procedure StepKeysRoundTrip;
    [Test]
    procedure ShareGateBlocksContinueWithoutConsent;
    [Test]
    procedure ShareGateOpensWithConsent;
    [Test]
    procedure PermissionsPageSkippedWhenGranted;
    [Test]
    procedure FinishNeedsConsentAndPagesSeen;
    [Test]
    procedure MaySendNeedsConsentAndPastShare;
    [Test]
    procedure BackWalksOnePageAtATime;
    [Test]
    procedure SkipLeavesGatesAlone;
    [Test]
    procedure SkipFromVoiceNeedsConsent;
    [Test]
    procedure ResumeReplaysGates;
    [Test]
    procedure PermissionFocusRowsFoldAllowedOnes;
  end;

implementation

uses
  Freefall.UI.Onboarding;

procedure TOnboardingTests.FreshFlowStartsAtAgentPage;
var
  Flow: TFFOnboardingFlow;
begin
  Flow := TFFOnboardingFlow.Create;
  try
    Assert.IsTrue(Flow.Step = fosAgent, 'starts on the agent page');
    Assert.IsTrue(Flow.Seen(fosAgent), 'the first page counts as shown');
    Assert.IsFalse(Flow.Seen(fosShare), 'later pages are unseen');
    Assert.IsFalse(Flow.Finished, 'not finished');
    Assert.AreEqual('Step 1 of 3', Flow.Position, 'position on first tab');
    Assert.IsFalse(Flow.CanGoBack, 'nowhere behind the first page');
    Assert.IsTrue(Flow.CanSkip, 'skip is offered on the agent page');
    Assert.AreEqual('Agent', FFStepName(fosAgent));
    Assert.AreEqual('What is sent', FFStepName(fosShare));
    Assert.IsTrue(Flow.Step = fosAgent, 'step untouched by the helpers');
  finally
    Flow.Free;
  end;
end;

procedure TOnboardingTests.StepKeysRoundTrip;
var
  Step, Restored: TFFOnboardingStep;
  Ok: Boolean;
begin
  Step := fosAgent;
  while True do
  begin
    Ok := FFStepFromKey(FFStepKey(Step), Restored);
    Assert.IsTrue(Ok, FFStepKey(Step));
    Assert.IsTrue(Restored = Step, FFStepKey(Step));
    if Restored = fosPractice then
      Break;
    Step := TFFOnboardingStep(Ord(Step) + 1);
  end;
  Assert.IsFalse(FFStepFromKey('', Restored), 'empty key fails');
  Assert.IsFalse(FFStepFromKey('nonsense', Restored), 'unknown key fails');
end;

procedure TOnboardingTests.ShareGateBlocksContinueWithoutConsent;
var
  Flow: TFFOnboardingFlow;
  Facts: TFFOnboardingFacts;
begin
  Flow := TFFOnboardingFlow.Create(fosShare);
  try
    Facts.ConsentCovered := False;
    Facts.PermissionsGranted := False;
    Assert.IsFalse(Flow.CanContinue(Facts), 'gate refuses continue');
    Assert.IsFalse(Flow.Next(Facts), 'and refuses the move');
    Assert.IsTrue(Flow.Step = fosShare, 'still on the gate');
  finally
    Flow.Free;
  end;
end;

procedure TOnboardingTests.ShareGateOpensWithConsent;
var
  Flow: TFFOnboardingFlow;
  Facts: TFFOnboardingFacts;
begin
  Flow := TFFOnboardingFlow.Create(fosShare);
  try
    Facts.ConsentCovered := True;
    Facts.PermissionsGranted := False;
    Assert.IsTrue(Flow.CanContinue(Facts), 'consent opens the gate');
    Assert.IsTrue(Flow.Next(Facts), 'move accepted');
    Assert.IsTrue(Flow.Step = fosPermissions, 'lands on permissions');
    Assert.IsTrue(Flow.Seen(fosPermissions), 'permissions counted');
    Assert.IsTrue(Flow.CanEnter(fosVoice, Facts),
      'everything past the share page is enterable with consent');
  finally
    Flow.Free;
  end;
end;

procedure TOnboardingTests.PermissionsPageSkippedWhenGranted;
var
  Flow: TFFOnboardingFlow;
  Facts: TFFOnboardingFacts;
begin
  Flow := TFFOnboardingFlow.Create(fosShare);
  try
    Facts.ConsentCovered := True;
    Facts.PermissionsGranted := True;
    Assert.IsTrue(Flow.Next(Facts), 'move accepted');
    Assert.IsTrue(Flow.Step = fosVoice, 'permissions folded away, straight to Voice');
    Assert.IsTrue(Flow.Seen(fosPermissions),
      'the folded page still counts as shown');
  finally
    Flow.Free;
  end;
end;

procedure TOnboardingTests.FinishNeedsConsentAndPagesSeen;
var
  Flow: TFFOnboardingFlow;
  Facts: TFFOnboardingFacts;
begin
  Flow := TFFOnboardingFlow.Create(fosVoice);
  try
    Facts.ConsentCovered := True;
    Facts.PermissionsGranted := False;
    Assert.IsFalse(Flow.CanFinish(Facts),
      'share and permissions pages never shown');
  finally
    Flow.Free;
  end;

  Flow := TFFOnboardingFlow.WalkedTo(fosVoice);
  try
    Assert.IsTrue(Flow.Step = fosVoice, 'walked to Voice');
    Assert.IsTrue(Flow.Seen(fosShare), 'share shown on the way');
    Assert.IsTrue(Flow.Seen(fosPermissions), 'permissions shown on the way');
    Assert.IsTrue(Flow.CanFinish(Facts), 'all gates cleared');
    Assert.IsTrue(Flow.Next(Facts), 'practice page entered');
    Assert.IsTrue(Flow.Step = fosPractice, 'now on practice');
    Assert.IsFalse(Flow.Finished, 'practice is not the end');
    Assert.IsTrue(Flow.Next(Facts), 'Done finishes');
    Assert.IsTrue(Flow.Finished, 'finished flag set');
    Assert.IsFalse(Flow.CanContinue(Facts), 'nothing to continue after Done');
    Assert.IsFalse(Flow.CanGoBack, 'finished flow cannot go back');
    Assert.IsFalse(Flow.CanSkip, 'finished flow offers no skip');
  finally
    Flow.Free;
  end;
end;

procedure TOnboardingTests.MaySendNeedsConsentAndPastShare;
var
  Flow: TFFOnboardingFlow;
  Facts: TFFOnboardingFacts;
begin
  Flow := TFFOnboardingFlow.Create;
  try
    Facts.ConsentCovered := True;
    Facts.PermissionsGranted := False;
    Assert.IsFalse(Flow.MaySend(Facts), 'agent page may not send');
    Assert.IsTrue(Flow.Next(Facts), 'onto the share page');
    Assert.IsFalse(Flow.MaySend(Facts), 'share page itself may not send yet');
    Assert.IsTrue(Flow.Next(Facts), 'past the gate');
    Assert.IsTrue(Flow.MaySend(Facts), 'permissions page may send with consent');
  finally
    Flow.Free;
  end;

  Facts.ConsentCovered := False;
  Flow := TFFOnboardingFlow.Create(fosPermissions);
  try
    Assert.IsFalse(Flow.MaySend(Facts),
      'without consent nothing may be sent');
  finally
    Flow.Free;
  end;
end;

procedure TOnboardingTests.BackWalksOnePageAtATime;
var
  Flow: TFFOnboardingFlow;
begin
  Flow := TFFOnboardingFlow.Create(fosVoice);
  try
    Assert.IsTrue(Flow.CanGoBack, 'Voice can go back');
    Assert.IsTrue(Flow.Back, 'back taken');
    Assert.IsTrue(Flow.Step = fosPermissions, 'onto Permissions');
    Assert.IsTrue(Flow.Back, 'back taken');
    Assert.IsTrue(Flow.Step = fosShare, 'onto the disclosure');
    Assert.IsTrue(Flow.Back, 'back taken');
    Assert.IsTrue(Flow.Step = fosAgent, 'onto Agent');
    Assert.IsFalse(Flow.CanGoBack, 'Agent is the first page');
    Assert.IsFalse(Flow.Back, 'nowhere behind Agent');
  finally
    Flow.Free;
  end;
end;

procedure TOnboardingTests.SkipLeavesGatesAlone;
var
  Flow: TFFOnboardingFlow;
begin
  Flow := TFFOnboardingFlow.Create(fosAgent);
  try
    Assert.IsTrue(Flow.CanSkip, 'skip on Agent');
    Assert.IsTrue(Flow.SkipTarget = fosShare, 'skip lands on the disclosure');
  finally
    Flow.Free;
  end;

  Flow := TFFOnboardingFlow.Create(fosShare);
  try
    Assert.IsFalse(Flow.CanSkip, 'no skip on a gate');
  finally
    Flow.Free;
  end;

  Flow := TFFOnboardingFlow.Create(fosPermissions);
  try
    Assert.IsFalse(Flow.CanSkip, 'no skip on a gate');
  finally
    Flow.Free;
  end;

  Flow := TFFOnboardingFlow.Create(fosVoice);
  try
    Assert.IsTrue(Flow.CanSkip, 'skip on Voice');
    Assert.IsTrue(Flow.SkipTarget = fosPractice, 'skip lands on practice');
  finally
    Flow.Free;
  end;
end;

procedure TOnboardingTests.SkipFromVoiceNeedsConsent;
var
  Flow: TFFOnboardingFlow;
  Facts: TFFOnboardingFacts;
begin
  Facts.ConsentCovered := False;
  Facts.PermissionsGranted := False;
  Flow := TFFOnboardingFlow.Create(fosVoice);
  try
    Assert.IsFalse(Flow.Skip(Facts),
      'practice page needs the consent at that moment');
    Assert.IsTrue(Flow.Step = fosVoice, 'still on Voice');
  finally
    Flow.Free;
  end;

  Facts.ConsentCovered := True;
  Flow := TFFOnboardingFlow.WalkedTo(fosVoice);
  try
    Assert.IsTrue(Flow.Skip(Facts), 'skip accepted once the consent is given');
    Assert.IsTrue(Flow.Step = fosPractice, 'landed on practice');
    Assert.IsFalse(Flow.CanSkip, 'no skip on the practice page');
  finally
    Flow.Free;
  end;
end;

procedure TOnboardingTests.ResumeReplaysGates;
var
  NoConsent, AllGood: TFFOnboardingFacts;
  Flow: TFFOnboardingFlow;
begin
  NoConsent.ConsentCovered := False;
  NoConsent.PermissionsGranted := True;
  AllGood.ConsentCovered := True;
  AllGood.PermissionsGranted := True;

  Flow := TFFOnboardingFlow.Resume('permissions', NoConsent);
  try
    Assert.IsTrue(Flow.Step = fosShare,
      'without consent resume stops at the disclosure');
    Assert.IsTrue(Flow.Seen(fosAgent), 'agent page replayed');
  finally
    Flow.Free;
  end;

  Flow := TFFOnboardingFlow.Resume('practice', AllGood);
  try
    Assert.IsTrue(Flow.Step = fosPractice,
      'with everything allowed resume walks to practice');
    Assert.IsTrue(Flow.Seen(fosPermissions), 'permissions folded but seen');
    Assert.IsTrue(Flow.Seen(fosVoice), 'Voice replayed');
  finally
    Flow.Free;
  end;

  Flow := TFFOnboardingFlow.Resume('', AllGood);
  try
    Assert.IsTrue(Flow.Step = fosAgent, 'unknown key starts fresh');
  finally
    Flow.Free;
  end;
end;

procedure TOnboardingTests.PermissionFocusRowsFoldAllowedOnes;
var
  Rows: TFFPermissionFocusList;
begin
  Rows := FFPermissionFocusRows([True, False, False]);
  Assert.IsTrue(Length(Rows) = 3, 'one row per permission');
  Assert.IsTrue(Rows[0] = pfDone, 'allowed folds away');
  Assert.IsTrue(Rows[1] = pfCurrent, 'first missing is open');
  Assert.IsTrue(Rows[2] = pfWaiting, 'the rest wait');

  Rows := FFPermissionFocusRows([False, True, False]);
  Assert.IsTrue(Rows[0] = pfCurrent, 'an early gap opens itself');
  Assert.IsTrue(Rows[1] = pfDone, 'later allowed still folds');
  Assert.IsTrue(Rows[2] = pfWaiting, 'and the last one waits');

  Rows := FFPermissionFocusRows([True, True, True]);
  Assert.IsTrue(Rows[0] = pfDone, 'all allowed');
  Assert.IsTrue(Rows[1] = pfDone, 'all allowed');
  Assert.IsTrue(Rows[2] = pfDone, 'all allowed');

  Rows := FFPermissionFocusRows([]);
  Assert.IsTrue(Length(Rows) = 0, 'no permissions, no rows');
end;

end.