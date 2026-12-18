unit Test.Privacy;

{ Port of the element_table goldens in clients/core/src/privacy.rs: the table
  holds only the bound target, drops secure subtrees, other processes and
  off-frame nodes, orders by (group, rect top, rect left), and truncates at
  FFMaxElements. Headless, no Win32. }

interface

uses
  DUnitX.TestFramework;

type
  [TestFixture]
  TPrivacyTests = class
  public
    [Test] procedure TableHoldsOnlyTargetAndSkipsSecure;
    [Test] procedure TruncatesAtTheCap;
  end;

implementation

uses
  System.SysUtils, Freefall.Protocol.Types, Freefall.Privacy;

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

end.
