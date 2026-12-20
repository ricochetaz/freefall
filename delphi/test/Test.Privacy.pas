unit Test.Privacy;

{ Port of the privacy.rs goldens: the element table (holds only the bound
  target, drops secure subtrees and other processes, truncates at the cap)
  and, from stage 2, plan_capture/private_display/FrameGuard. Headless, no
  Win32. }

interface

uses
  DUnitX.TestFramework;

type
  [TestFixture]
  TPrivacyTests = class
  public
    [Test] procedure TableHoldsOnlyTargetAndSkipsSecure;
    [Test] procedure TruncatesAtTheCap;
    [Test] procedure FullScreenPlanCoversTheDisplay;
    [Test] procedure PrivatePlanCropsAndRefusesClosed;
    [Test] procedure PrivateDisplayFollowsTheTopWindow;
    [Test] procedure GuardLatchesOnForeignFrameAndPidReuse;
    [Test] procedure FrontmostAppIsTheTargetNameOnlyWhenItIsFront;
  end;

implementation

uses
  System.SysUtils, Freefall.Protocol.Types, Freefall.Privacy;

type
  { A probe with one canned start time (Rust's Probe(Some(..))). }
  TProbeStub = class(TInterfacedObject, IFFProcessProbe)
  strict private
    FHas: Boolean;
    FStart: UInt64;
  public
    constructor Create(AHas: Boolean; AStart: UInt64);
    function StartTime(APid: Cardinal; out AStartTime: UInt64): Boolean;
  end;

function MakeBinding(const APid: Cardinal; const AStart: UInt64): TFFTargetBinding;
var
  B: TFFTargetBinding;
begin
  B.Pid := APid;
  B.StartTime := AStart;
  Result := B;
end;

function MakeRect(const AX, AY, AW, AH: Int64): TFFInt4;
var
  R: TFFInt4;
begin
  R[0] := AX;
  R[1] := AY;
  R[2] := AW;
  R[3] := AH;
  Result := R;
end;

{ Point rect and window, mirroring the Rust test helpers. Scalar rect so the
  caller needs no constant-array type (Delphi types [...] by its elements). }
function MakeWin(const AOwner: TFFTargetBinding; AX, AY, AW, AH: Double;
  const AOnScreen: Boolean): TFFWindowInfo;
var
  W: TFFWindowInfo;
begin
  W.Owner := AOwner;
  W.Rect[0] := AX;
  W.Rect[1] := AY;
  W.Rect[2] := AW;
  W.Rect[3] := AH;
  W.OnScreen := AOnScreen;
  Result := W;
end;

function MakeDisplay(const AId: Cardinal; const AOriginY: Double;
  const AOriginX: Double; const AWidth, AHeight: Double): TFFDisplayInfo;
var
  D: TFFDisplayInfo;
begin
  D.Id := AId;
  D.Origin[0] := AOriginX;
  D.Origin[1] := AOriginY;
  D.WidthPt := AWidth;
  D.HeightPt := AHeight;
  D.Scale := 1.0;
  Result := D;
end;

{ Node with owner set and enabled, matching the Rust test helper. }
function MakeNode(const ARole, ATitle: string; const AOwner: TFFTargetBinding;
  const ARect: TFFInt4): TFFAxNode;
var
  N: TFFAxNode;
begin
  N := Default(TFFAxNode);
  N.Role := ARole;
  N.Title := ATitle;
  N.Enabled := True;
  N.HasOwner := True;
  N.Owner := AOwner;
  N.Rect := ARect;
  Result := N;
end;

constructor TProbeStub.Create(AHas: Boolean; AStart: UInt64);
begin
  inherited Create;
  FHas := AHas;
  FStart := AStart;
end;

function TProbeStub.StartTime(APid: Cardinal; out AStartTime: UInt64): Boolean;
begin
  AStartTime := FStart;
  Result := FHas;
end;

procedure TPrivacyTests.TableHoldsOnlyTargetAndSkipsSecure;
var
  App, Other: TFFTargetBinding;
  Login, Password: TFFAxNode;
  Frame: TFFUInt2;
  Roots: TArray<TFFAxNode>;
  Rows: TArray<TFFAxElement>;
  Truncated: Boolean;
begin
  App := MakeBinding(42, 1000);
  Other := MakeBinding(7, 5);

  Login := MakeNode('group', 'login', App, MakeRect(0, 0, 400, 300));

  Password := MakeNode('field', 'Password', App, MakeRect(10, 50, 200, 20));
  Password.Secure := True;
  SetLength(Password.Children, 1);
  Password.Children[0] := MakeNode('text', 'inner', App, MakeRect(12, 52, 10, 10));

  SetLength(Login.Children, 7);
  Login.Children[0] := MakeNode('text', 'Welcome', App, MakeRect(10, 0, 80, 10));
  Login.Children[1] := Password;
  Login.Children[2] := MakeNode('button', 'Sign in', App, MakeRect(100, 100, 60, 20));
  Login.Children[3] := MakeNode('button', 'Later', App, MakeRect(10, 10, 50, 20));
  Login.Children[4] := MakeNode('field', 'User', App, MakeRect(10, 20, 200, 20));
  Login.Children[5] := MakeNode('button', 'Other app', Other, MakeRect(10, 200, 60, 20));
  Login.Children[6] := MakeNode('button', 'Offscreen', App, MakeRect(5000, 5000, 10, 10));
  Login.Children[3].Enabled := False;

  SetLength(Roots, 1);
  Roots[0] := Login;

  Frame[0] := 400;
  Frame[1] := 300;

  FFElementTable(Roots, App, Frame, Rows, Truncated);

  { Enabled controls in reading order first (User above Sign in), then
    disabled, then content; secure subtree, other process, off-frame center
    and the 'group' wrapper itself are absent. }
  Assert.IsFalse(Truncated);
  Assert.IsTrue(Length(Rows) = 4);

  Assert.IsTrue(Rows[0].HasN);
  Assert.IsTrue(Rows[0].N = 1);
  Assert.AreEqual('field', Rows[0].Role);
  Assert.AreEqual('User', Rows[0].Title);
  Assert.IsTrue(Rows[0].X = 10);
  Assert.IsTrue(Rows[0].Y = 20);
  Assert.IsFalse(Rows[0].HasEnabled);

  Assert.IsTrue(Rows[1].HasN);
  Assert.IsTrue(Rows[1].N = 2);
  Assert.AreEqual('button', Rows[1].Role);
  Assert.AreEqual('Sign in', Rows[1].Title);
  Assert.IsFalse(Rows[1].HasEnabled);

  Assert.IsTrue(Rows[2].HasN);
  Assert.IsTrue(Rows[2].N = 3);
  Assert.AreEqual('button', Rows[2].Role);
  Assert.AreEqual('Later', Rows[2].Title);
  Assert.IsTrue(Rows[2].HasEnabled);
  Assert.IsTrue(Rows[2].Enabled = False);

  Assert.IsTrue(Rows[3].HasN);
  Assert.IsTrue(Rows[3].N = 4);
  Assert.AreEqual('text', Rows[3].Role);
  Assert.AreEqual('Welcome', Rows[3].Title);
  Assert.IsFalse(Rows[3].HasEnabled);
end;

procedure TPrivacyTests.TruncatesAtTheCap;
var
  App: TFFTargetBinding;
  Frame: TFFUInt2;
  Many: TArray<TFFAxNode>;
  Rows: TArray<TFFAxElement>;
  Truncated: Boolean;
  I: Integer;
begin
  App := MakeBinding(42, 1000);
  Frame[0] := 400;
  Frame[1] := 300;

  SetLength(Many, 200);
  for I := 0 to High(Many) do
    Many[I] := MakeNode('button', 'b', App, MakeRect(I, 0, 1, 1));

  FFElementTable(Many, App, Frame, Rows, Truncated);

  Assert.IsTrue(Truncated);
  Assert.IsTrue(Length(Rows) = FFMaxElements);
  Assert.IsTrue(Rows[0].N = 1);
  Assert.IsTrue(Rows[FFMaxElements - 1].N = FFMaxElements);
end;

procedure TPrivacyTests.FullScreenPlanCoversTheDisplay;
var
  Plan: TFFCapturePlan;
  Refusal: string;
  Bounds: TFFRect4;
begin
  Bounds[0] := 0.0; Bounds[1] := 0.0; Bounds[2] := 1920.0; Bounds[3] := 1080.0;
  Assert.IsTrue(FFPlanCapture(False, Default(TFFTargetBinding), Bounds, nil,
    Plan, Refusal));
  Assert.IsTrue(Plan.Region[0] = 0.0);
  Assert.IsTrue(Plan.Region[1] = 0.0);
  Assert.IsTrue(Plan.Region[2] = 1920.0);
  Assert.IsTrue(Plan.Region[3] = 1080.0);
  Assert.IsFalse(Plan.HasKeep);
  Assert.IsFalse(Plan.HasWindows);
end;

procedure TPrivacyTests.PrivatePlanCropsAndRefusesClosed;
var
  App, Other, Reused: TFFTargetBinding;
  Wins: TArray<TFFWindowInfo>;
  Plan: TFFCapturePlan;
  Refusal: string;
  Bounds: TFFRect4;
begin
  App := MakeBinding(42, 1000);
  Other := MakeBinding(7, 5);
  Reused := MakeBinding(42, 2000);

  SetLength(Wins, 5);
  Wins[0] := MakeWin(App, 100.0, 100.0, 400.0, 300.0, True);
  Wins[1] := MakeWin(App, 600.0, 120.0, 100.0, 100.0, True);
  Wins[2] := MakeWin(Other, 0.0, 0.0, 1920.0, 1080.0, True);
  Wins[3] := MakeWin(Reused, 50.0, 50.0, 10.0, 10.0, True);
  Wins[4] := MakeWin(App, 900.0, 900.0, 50.0, 50.0, False);

  Bounds[0] := 0.0; Bounds[1] := 0.0; Bounds[2] := 1920.0; Bounds[3] := 1080.0;

  Assert.IsTrue(FFPlanCapture(True, App, Bounds, Wins, Plan, Refusal));
  Assert.IsTrue(Abs(Plan.Region[0] - 92.0) < 0.0001);
  Assert.IsTrue(Abs(Plan.Region[1] - 92.0) < 0.0001);
  Assert.IsTrue(Abs(Plan.Region[2] - 616.0) < 0.0001);
  Assert.IsTrue(Abs(Plan.Region[3] - 316.0) < 0.0001);
  Assert.IsTrue(Plan.HasKeep);
  Assert.IsTrue(Length(Plan.Keep) = 2);
  Assert.IsTrue(Plan.HasWindows);
  Assert.IsTrue(Plan.Windows = 2);

  { Only other apps' windows, or the target minimized: nothing at all. }
  SetLength(Wins, 3);
  Wins[0] := MakeWin(Other, 0.0, 0.0, 1920.0, 1080.0, True);
  Wins[1] := MakeWin(Reused, 50.0, 50.0, 10.0, 10.0, True);
  Wins[2] := MakeWin(App, 900.0, 900.0, 50.0, 50.0, False);
  Assert.IsFalse(FFPlanCapture(True, App, Bounds, Wins, Plan, Refusal));
  Assert.AreEqual('NoTargetWindow', Refusal);
end;

procedure TPrivacyTests.PrivateDisplayFollowsTheTopWindow;
var
  App, Other, Reused: TFFTargetBinding;
  Displays: TArray<TFFDisplayInfo>;
  Wins, None: TArray<TFFWindowInfo>;
  Tie: TArray<TFFWindowInfo>;
  Id: Cardinal;
begin
  App := MakeBinding(42, 1000);
  Other := MakeBinding(7, 5);
  Reused := MakeBinding(42, 2000);

  SetLength(Displays, 2);
  Displays[0] := MakeDisplay(1, 0.0, 0.0, 1280.0, 800.0);
  Displays[1] := MakeDisplay(7, -200.0, -1280.0, 1280.0, 800.0);

  SetLength(Wins, 6);
  Wins[0] := MakeWin(Other, 50.0, 50.0, 800.0, 500.0, True);
  Wins[1] := MakeWin(Reused, 50.0, 50.0, 800.0, 500.0, True);
  Wins[2] := MakeWin(App, 50.0, 50.0, 800.0, 500.0, False);
  Wins[3] := MakeWin(App, 10.0, -150.0, 100.0, 50.0, True);
  Wins[4] := MakeWin(App, -320.0, 50.0, 400.0, 200.0, True);
  Wins[5] := MakeWin(App, 50.0, 50.0, 800.0, 500.0, True);
  Assert.IsTrue(FFPrivateDisplay(App, Displays, Wins, Id));
  Assert.IsTrue(Id = 7);

  SetLength(None, 4);
  None[0] := Wins[0]; None[1] := Wins[1]; None[2] := Wins[2]; None[3] := Wins[3];
  Assert.IsFalse(FFPrivateDisplay(App, Displays, None, Id));

  SetLength(Tie, 1);
  Tie[0] := MakeWin(App, -100.0, 10.0, 200.0, 50.0, True);
  Assert.IsTrue(FFPrivateDisplay(App, Displays, Tie, Id));
  Assert.IsTrue(Id = 1);
end;

procedure TPrivacyTests.GuardLatchesOnForeignFrameAndPidReuse;
var
  App, Other: TFFTargetBinding;
  Alive: IFFProcessProbe;
  G: TFFFrameGuard;
begin
  App := MakeBinding(42, 1000);
  Other := MakeBinding(7, 5);
  Alive := TProbeStub.Create(True, 1000);

  G := TFFFrameGuard.Create(True, App);
  try
    Assert.IsTrue(G.Allow(True, App, Alive));
    Assert.IsFalse(G.Allow(True, Other, Alive));
    Assert.IsFalse(G.Allow(True, App, Alive));   { stays stopped for good }
    Assert.AreEqual('frame not from the bound target', G.Reason);
  finally
    G.Free;
  end;

  G := TFFFrameGuard.Create(True, App);
  try
    Assert.IsFalse(G.Allow(True, App, TProbeStub.Create(True, 2000)));
    Assert.AreEqual('target exited or its pid was reused', G.Reason);
  finally
    G.Free;
  end;

  G := TFFFrameGuard.Create(True, App);
  try
    Assert.IsFalse(G.Allow(False, Default(TFFTargetBinding), Alive));
    Assert.AreEqual('frame not from the bound target', G.Reason);
  finally
    G.Free;
  end;

  G := TFFFrameGuard.Create(False, Default(TFFTargetBinding));
  try
    Assert.IsTrue(G.Allow(False, Default(TFFTargetBinding),
      TProbeStub.Create(False, 0)));
  finally
    G.Free;
  end;
end;

procedure TPrivacyTests.FrontmostAppIsTheTargetNameOnlyWhenItIsFront;
var
  App, Other: TFFTargetBinding;
  Name: string;
begin
  App := MakeBinding(42, 1000);
  Other := MakeBinding(7, 5);

  { Private scope, the bound instance is frontmost: its name goes on the wire. }
  Assert.IsTrue(FFFrontmostForWire(True, App, True, App, 'FixtureApp', Name));
  Assert.AreEqual('FixtureApp', Name);

  { Private scope, another instance is frontmost: no name leaves. }
  Assert.IsFalse(FFFrontmostForWire(True, Other, True, App, 'FixtureApp', Name));
  Assert.AreEqual('', Name);

  { Full-screen scope: never a name, even with a frontmost owner set. }
  Assert.IsFalse(FFFrontmostForWire(True, Other, False,
    Default(TFFTargetBinding), '', Name));
  Assert.AreEqual('', Name);

  { Private scope, the frontmost owner is unknown: no name. }
  Assert.IsFalse(FFFrontmostForWire(False, Default(TFFTargetBinding), True,
    App, 'FixtureApp', Name));
  Assert.AreEqual('', Name);
end;

end.
