unit Test.ConfirmFlow;

{ The confirmation state machine: countdown, hover pause, the settle gate on
  approvals, expiry-as-denial and the wait clamp. Mirrors BuddyModel.Confirm
  and ClientSession.confirmWait from the Swift client. }

interface

uses
  DUnitX.TestFramework;

type
  [TestFixture]
  TConfirmFlowTests = class
  public
    [Test]
    procedure RequestStartsAPendingConfirm;
    [Test]
    procedure CountdownIsClampedToOneSecondFloor;
    [Test]
    procedure CountdownRunsDownWithTime;
    [Test]
    procedure HoverPausesTheCountdown;
    [Test]
    procedure ApproveBeforeSettleIsIgnored;
    [Test]
    procedure ApproveAtSettleBoundaryCounts;
    [Test]
    procedure DenyCountsEvenInstantly;
    [Test]
    procedure AnswersWithoutPendingAreNoops;
    [Test]
    procedure ExpiryAnswersNoAndClears;
    [Test]
    procedure WaitTakesTheShorterSide;
    [Test]
    procedure WaitFallsBackOnBogusValues;
    [Test]
    procedure ASecondRequestReplacesTheFirst;
    [Test]
    procedure PillCornerStaysTopLeftWhenClear;
    [Test]
    procedure PillCornerStepsAsideFromTheRightShellPanel;
    [Test]
    procedure PillCornerSkipsABlockedLeftSide;
    [Test]
    procedure PillCornerFallsBackToBottomRightWhenAllCovered;
  end;

implementation

uses
  System.Types, Freefall.UI.Confirm;

procedure TConfirmFlowTests.RequestStartsAPendingConfirm;
var
  Flow: TFFConfirmFlow;
begin
  Flow := TFFConfirmFlow.Create;
  try
    Assert.IsTrue(not Flow.Pending, 'starts empty');
    Flow.Request('c1', 'press return (send)', 60.0, 100.0);
    Assert.IsTrue(Flow.Pending, 'pending after request');
    Assert.IsTrue(Flow.ConfirmId = 'c1', Flow.ConfirmId);
    Assert.IsTrue(Flow.SummaryText = 'press return (send)', Flow.SummaryText);
    Assert.IsTrue(Abs(Flow.Remaining(100.0) - 60.0) < 0.001,
      'full countdown at request time');
  finally
    Flow.Free;
  end;
end;

procedure TConfirmFlowTests.CountdownIsClampedToOneSecondFloor;
var
  Flow: TFFConfirmFlow;
begin
  Flow := TFFConfirmFlow.Create;
  try
    Flow.Request('c2', 'tiny', 0.4, 0.0);
    Assert.IsTrue(Abs(Flow.Remaining(0.0) - 1.0) < 0.001,
      'sub-second countdown lifted to 1 s');
    Flow.Request('c3', 'negative', -5.0, 0.0);
    Assert.IsTrue(Abs(Flow.Remaining(0.0) - 1.0) < 0.001,
      'nonsense countdown lifted to 1 s');
  finally
    Flow.Free;
  end;
end;

procedure TConfirmFlowTests.CountdownRunsDownWithTime;
var
  Flow: TFFConfirmFlow;
begin
  Flow := TFFConfirmFlow.Create;
  try
    Flow.Request('c1', 'x', 10.0, 5.0);
    Assert.IsTrue(Abs(Flow.Remaining(7.5) - 7.5) < 0.001, '2.5 s gone');
    Assert.IsTrue(Abs(Flow.Remaining(100.0)) < 0.001,
      'bottomes out at zero, never negative');
  finally
    Flow.Free;
  end;
end;

procedure TConfirmFlowTests.HoverPausesTheCountdown;
var
  Flow: TFFConfirmFlow;
begin
  Flow := TFFConfirmFlow.Create;
  try
    Flow.Request('c1', 'x', 3.0, 0.0);
    Flow.Hover(True, 0.2);
    Assert.IsTrue(Flow.Hovering, 'hover reported');
    Assert.IsTrue(Abs(Flow.Remaining(1.0) - 2.8) < 0.001,
      'frozen at the 0.2 s mark while hovering');
    Flow.Hover(False, 1.0);
    Assert.IsTrue(not Flow.Hovering, 'hover ended');
    Assert.IsTrue(Abs(Flow.Remaining(1.0) - 2.8) < 0.001,
      'no jump when the pointer leaves');
    Assert.IsTrue(Abs(Flow.Remaining(2.0) - 1.8) < 0.001,
      'runs on from where the pause froze it');
  finally
    Flow.Free;
  end;
end;

procedure TConfirmFlowTests.ApproveBeforeSettleIsIgnored;
var
  Flow: TFFConfirmFlow;
begin
  Flow := TFFConfirmFlow.Create;
  try
    Flow.Request('c1', 'x', 30.0, 0.0);
    Assert.IsTrue(Flow.Answer(True, 0.4) = cfeSettleIgnored,
      'an approval 0.4 s in is refused');
    Assert.IsTrue(Flow.Pending, 'the pill stays for the user');
  finally
    Flow.Free;
  end;
end;

procedure TConfirmFlowTests.ApproveAtSettleBoundaryCounts;
var
  Flow: TFFConfirmFlow;
begin
  Flow := TFFConfirmFlow.Create;
  try
    Flow.Request('c1', 'x', 30.0, 0.0);
    Assert.IsTrue(Flow.Answer(True, 0.5) = cfeApproved,
      'exactly the settle window counts as the user');
    Assert.IsTrue(not Flow.Pending, 'resolved');
    Assert.IsTrue(Flow.ConfirmId = 'c1', 'id kept for the reply');
  finally
    Flow.Free;
  end;
end;

procedure TConfirmFlowTests.DenyCountsEvenInstantly;
var
  Flow: TFFConfirmFlow;
begin
  Flow := TFFConfirmFlow.Create;
  try
    Flow.Request('c1', 'x', 30.0, 0.0);
    Assert.IsTrue(Flow.Answer(False, 0.0) = cfeDenied,
      'a denial counts from the first millisecond');
    Assert.IsTrue(not Flow.Pending, 'resolved');
    Assert.IsTrue(Flow.ConfirmId = 'c1', 'id kept for the reply');
  finally
    Flow.Free;
  end;
end;

procedure TConfirmFlowTests.AnswersWithoutPendingAreNoops;
var
  Flow: TFFConfirmFlow;
begin
  Flow := TFFConfirmFlow.Create;
  try
    Assert.IsTrue(Flow.Answer(True, 1.0) = cfeNone, 'nothing to approve');
    Assert.IsTrue(Flow.Answer(False, 1.0) = cfeNone, 'nothing to deny');
    Assert.IsTrue(Flow.PollDue(1.0) = cfeNone, 'nothing to expire');
    Assert.IsTrue(Abs(Flow.Remaining(1.0)) < 0.001, 'no time left to report');
    Flow.Hover(True, 0.5);
    Assert.IsTrue(not Flow.Hovering, 'hover without a pill does nothing');
  finally
    Flow.Free;
  end;
end;

procedure TConfirmFlowTests.ExpiryAnswersNoAndClears;
var
  Flow: TFFConfirmFlow;
begin
  Flow := TFFConfirmFlow.Create;
  try
    Flow.Request('c1', 'x', 2.0, 0.0);
    Assert.IsTrue(Flow.PollDue(1.5) = cfeNone, 'not due yet');
    Assert.IsTrue(Flow.Pending, 'still waiting');
    Assert.IsTrue(Flow.PollDue(2.0) = cfeExpired, 'due at zero');
    Assert.IsTrue(not Flow.Pending, 'cleared');
    Assert.IsTrue(Abs(Flow.Remaining(2.0)) < 0.001, 'zero left');
    Assert.IsTrue(Flow.PollDue(5.0) = cfeNone, 'no second expiry');
  finally
    Flow.Free;
  end;
end;

procedure TConfirmFlowTests.WaitTakesTheShorterSide;
begin
  Assert.IsTrue(FFConfirmWait(60.0, 3.0) = 3.0,
    'the settings cap wins when shorter');
  Assert.IsTrue(FFConfirmWait(5.0, 10.0) = 5.0,
    'the brain countdown wins when shorter');
end;

procedure TConfirmFlowTests.WaitFallsBackOnBogusValues;
var
  Bits: UInt64;
  Nan, Inf: Double;
begin
  { NaN and +Inf are built from their bit patterns: FFIsFinite reads the
    exponent by integer mask, so no floating point comparison ever sees a
    non-finite value and no FP trap can fire anywhere in this flow. }
  Bits := $7FF8000000000000; { canonical quiet NaN }
  Move(Bits, Nan, SizeOf(Double));
  Bits := $7FF0000000000000; { +Infinity }
  Move(Bits, Inf, SizeOf(Double));
  Assert.IsTrue(FFConfirmWait(Nan, 3.0) = 3.0,
    'a nonsense countdown falls back to the cap');
  Assert.IsTrue(FFConfirmWait(60.0, Nan) = 10.0,
    'a nonsense cap falls back to the 10 s default');
  Assert.IsTrue(FFConfirmWait(60.0, 0.0) = 10.0,
    'a zero cap falls back to the default');
  Assert.IsTrue(FFConfirmWait(Inf, 5.0) = 5.0,
    'an infinite countdown falls back to the cap');
  Assert.IsTrue(FFConfirmWait(0.0, 8.0) = 8.0,
    'a zero countdown falls back to the cap');
  Assert.IsTrue(FFConfirmWait(-3.0, 4.0) = 4.0,
    'a negative countdown falls back to the cap');
end;

procedure TConfirmFlowTests.ASecondRequestReplacesTheFirst;
var
  Flow: TFFConfirmFlow;
begin
  Flow := TFFConfirmFlow.Create;
  try
    Flow.Request('c1', 'first', 30.0, 0.0);
    Flow.Request('c2', 'second', 5.0, 10.0);
    Assert.IsTrue(Flow.Pending, 'still pending');
    Assert.IsTrue(Flow.ConfirmId = 'c2', Flow.ConfirmId);
    Assert.IsTrue(Flow.SummaryText = 'second', Flow.SummaryText);
    Assert.IsTrue(Abs(Flow.Remaining(10.0) - 5.0) < 0.001,
      'the new countdown starts fresh');
    Assert.IsTrue(Flow.Answer(True, 10.3) = cfeSettleIgnored,
      'the settle window restarts with the new pill');
    Assert.IsTrue(Flow.Answer(True, 11.0) = cfeApproved, 'then counts');
  finally
    Flow.Free;
  end;
end;

procedure TConfirmFlowTests.PillCornerStaysTopLeftWhenClear;
var
  W: TRect;
  P: TPoint;
begin
  W := Rect(0, 0, 2560, 1440);
  P := FFPillCorner(W, 360, 362, []);
  Assert.IsTrue(P.X = FFPillMargin, 'left-edge spot kept');
  Assert.IsTrue(P.Y = FFPillMargin, 'top-edge spot kept');
end;

procedure TConfirmFlowTests.PillCornerStepsAsideFromTheRightShellPanel;
var
  W, Panel: TRect;
  P: TPoint;
begin
  { The Windows 11 Start/search flyout sits on the right and covers the
    popover's usual bottom-right spot; the pill steps to the free top-left. }
  W := Rect(0, 0, 2560, 1440);
  Panel := Rect(1907, 0, 2560, 1440);
  P := FFPillCorner(W, 360, 362, [Panel]);
  Assert.IsTrue(P.X = FFPillMargin, 'moved clear to the left');
  Assert.IsTrue(P.Y = FFPillMargin, 'moved clear to the top');
end;

procedure TConfirmFlowTests.PillCornerSkipsABlockedLeftSide;
var
  W, Blocked: TRect;
  P: TPoint;
begin
  W := Rect(0, 0, 2560, 1440);
  Blocked := Rect(0, 0, 800, 800);
  P := FFPillCorner(W, 360, 362, [Blocked]);
  Assert.IsTrue(P.X = 2560 - FFPillMargin - 360, 'took the right edge');
  Assert.IsTrue(P.Y = FFPillMargin, 'still at the top');
end;

procedure TConfirmFlowTests.PillCornerFallsBackToBottomRightWhenAllCovered;
var
  W, Everywhere: TRect;
  P: TPoint;
begin
  W := Rect(0, 0, 2560, 1440);
  Everywhere := Rect(0, 0, 2560, 1440);
  P := FFPillCorner(W, 360, 362, [Everywhere]);
  Assert.IsTrue(P.X = 2560 - FFPillMargin - 360, 'bottom-right x');
  Assert.IsTrue(P.Y = 1440 - FFPillMargin - 362, 'bottom-right y');
end;

end.