unit Test.Uia;

{ Port of the uia.rs goldens: role mapping, the element table over a cached
  UIA tree (passwords and foreign processes never listed), frame-rect
  mapping, locate among live elements, the pattern plan (plan_act) including
  the background_focus refusals. Headless, no Win32. }

interface

uses
  DUnitX.TestFramework;

type
  [TestFixture]
  TUiaTests = class
  public
    [Test] procedure DocumentIsNotATextField;
    [Test] procedure TableSkipsPasswordsAndForeignProcesses;
    [Test] procedure FrameRectMapsIntoTheFrame;
    [Test] procedure LocateFindsTheButtonAndSkipsPasswords;
    [Test] procedure ActionsPickAPatternWithoutThePointer;
    [Test] procedure DefaultActionIsTheLastPressFallback;
    [Test] procedure ValuesAreReadForPlainFieldsOnly;
    [Test] procedure BackgroundRefusesFocusStealing;
  end;

implementation

uses
  System.SysUtils, Freefall.Protocol.Types, Freefall.Privacy,
  Freefall.Backend, Freefall.Uia;

function MakeRect(const AValues: array of Int64): TFFInt4;
var
  R: TFFInt4;
  I: Integer;
begin
  for I := 0 to High(AValues) do
    R[I] := AValues[I];
  Result := R;
end;

function MakeRect4(const AX, AY, AW, AH: Double): TFFRect4;
var
  R: TFFRect4;
begin
  R[0] := AX;
  R[1] := AY;
  R[2] := AW;
  R[3] := AH;
  Result := R;
end;

function MakeUInt2(AW, AH: Cardinal): TFFUInt2;
var
  U: TFFUInt2;
begin
  U[0] := AW;
  U[1] := AH;
  Result := U;
end;

function MakeBinding(const APid: Cardinal; const AStart: UInt64): TFFTargetBinding;
var
  B: TFFTargetBinding;
begin
  B.Pid := APid;
  B.StartTime := AStart;
  Result := B;
end;

{ pid 10 started at 99, any other pid at 1 (the Rust test's start lambda). }
function StartLookup: TFFStartLookup;
begin
  Result :=
    function(APid: Cardinal; out AStartTime: UInt64): Boolean
    begin
      if APid = 10 then
      begin
        AStartTime := 99;
        Exit(True);
      end;
      AStartTime := 1;
      Result := True;
    end;
end;

function MakeEl(AControlType: Integer; const AName: string; APid: Cardinal;
  const ARect: TFFInt4): TFFUiaElement;
var
  E: TFFUiaElement;
begin
  E := Default(TFFUiaElement);
  E.ControlType := AControlType;
  E.Name := AName;
  E.IsEnabled := True;
  E.ProcessId := APid;
  E.Rect := ARect;
  Result := E;
end;

function MakeAction(AKind: TFFAxActionKind; const AText: string): TFFAxAction;
var
  A: TFFAxAction;
begin
  A.Kind := AKind;
  A.Text := AText;
  Result := A;
end;

{ The Rust fixture: a window with a password field (same name and rect as the
  button), a value field and an invokable button. }
function MakeFixture(out AWindow: TFFUiaElement;
  out AButton, AField, APassword: TFFUiaElement): TFFTargetBinding;
var
  W: TFFUiaElement;
begin
  APassword := MakeEl(FFCTL_EDIT, 'Press me', 10, MakeRect([10, 100, 90, 30]));
  APassword.Handle := 3;
  APassword.IsPassword := True;
  APassword.Patterns.Invoke := True;
  APassword.Patterns.Value := True;

  AField := MakeEl(FFCTL_EDIT, 'Name', 10, MakeRect([10, 20, 200, 24]));
  AField.Handle := 1;
  AField.Patterns.Value := True;

  AButton := MakeEl(FFCTL_BUTTON, 'Press me', 10, MakeRect([10, 100, 90, 30]));
  AButton.Handle := 2;
  AButton.Patterns.Invoke := True;

  W := MakeEl(FFCTL_WINDOW, 'Fixture', 10, MakeRect([0, 0, 400, 300]));
  W.Handle := 0;
  SetLength(W.Children, 3);
  W.Children[0] := APassword;
  W.Children[1] := AField;
  W.Children[2] := AButton;
  AWindow := W;
  Result := MakeBinding(10, 99);
end;

procedure TUiaTests.DocumentIsNotATextField;
begin
  { The brain treats "field" as a text field that keeps focus; a Document
    is a whole web page or document. }
  Assert.AreEqual('document', FFRole(FFCTL_DOCUMENT));
  Assert.AreEqual('field', FFRole(FFCTL_EDIT));
  Assert.AreEqual('button', FFRole(FFCTL_SPLIT_BUTTON));
  Assert.AreEqual('group', FFRole(12345));
end;

procedure TUiaTests.TableSkipsPasswordsAndForeignProcesses;
var
  Me: TFFTargetBinding;
  Window: TFFUiaElement;
  Node: TFFAxNode;
  Roots: TArray<TFFAxNode>;
  Rows: TArray<TFFAxElement>;
  Truncated: Boolean;
  I: Integer;
begin
  Window := MakeEl(FFCTL_WINDOW, 'Sign in', 10, MakeRect([0, 0, 400, 300]));
  SetLength(Window.Children, 4);
  Window.Children[0] := MakeEl(FFCTL_EDIT, 'User', 10, MakeRect([0, 10, 100, 20]));
  Window.Children[1] := MakeEl(FFCTL_EDIT, 'Password', 10, MakeRect([0, 40, 100, 20]));
  Window.Children[1].IsPassword := True;
  Window.Children[1].HasValue := True;
  Window.Children[1].Value := 'hunter2';
  Window.Children[2] := MakeEl(FFCTL_BUTTON, 'OK', 10, MakeRect([0, 80, 50, 20]));
  Window.Children[3] := MakeEl(FFCTL_BUTTON, 'Injected', 11, MakeRect([0, 120, 50, 20]));

  Node := FFToAx(Window, StartLookup());
  Assert.IsTrue(Node.Children[1].Secure);
  Assert.IsTrue(Node.Children[1].Value = '');

  Me := MakeBinding(10, 99);
  SetLength(Roots, 1);
  Roots[0] := Node;
  FFElementTable(Roots, Me, MakeUInt2(400, 300), Rows, Truncated);

  Assert.IsFalse(Truncated);
  Assert.IsTrue(Length(Rows) = 2);
  Assert.AreEqual('field', Rows[0].Role);
  Assert.AreEqual('User', Rows[0].Title);
  Assert.AreEqual('button', Rows[1].Role);
  Assert.AreEqual('OK', Rows[1].Title);
  for I := 0 to High(Rows) do
    Assert.IsTrue(Rows[I].N = Cardinal(I + 1));
end;

procedure TUiaTests.FrameRectMapsIntoTheFrame;
var
  Out: TFFInt4;
begin
  { A 2560-wide region shown in a 1280-wide frame, offset by its origin. }
  FFFrameRect(MakeRect4(300.0, 200.0, 100.0, 40.0),
    MakeRect4(100.0, 100.0, 2560.0, 1600.0), MakeUInt2(1280, 800), Out);
  Assert.IsTrue((Out[0] = 100) and (Out[1] = 50) and (Out[2] = 50)
    and (Out[3] = 20));
  FFFrameRect(MakeRect4(0.0, 0.0, 10.0, 10.0), MakeRect4(0.0, 0.0, 100.0, 100.0),
    MakeUInt2(100, 100), Out);
  Assert.IsTrue((Out[0] = 0) and (Out[1] = 0) and (Out[2] = 10)
    and (Out[3] = 10));
end;

procedure TUiaTests.LocateFindsTheButtonAndSkipsPasswords;
var
  Window, Button, Field, Password: TFFUiaElement;
  Me: TFFTargetBinding;
  Node: TFFAxNode;
  Roots: TArray<TFFAxNode>;
  UiaRoots: TArray<TFFUiaElement>;
  Rows: TArray<TFFAxElement>;
  Truncated: Boolean;
  Row: TFFAxElement;
  Found: TFFUiaElement;
  Moved: TFFAxElement;
begin
  Me := MakeFixture(Window, Button, Field, Password);
  Node := FFToAx(Window, StartLookup());
  SetLength(Roots, 1);
  Roots[0] := Node;
  FFElementTable(Roots, Me, MakeUInt2(400, 300), Rows, Truncated);
  Row := Rows[1]; { the button row: the field 'Name' sorts above it }
  Assert.AreEqual('button', Row.Role);

  SetLength(UiaRoots, 1);
  UiaRoots[0] := Window;

  { The password field has the same name and rect; it is skipped, the button
    found. }
  Assert.IsTrue(FFLocate(UiaRoots, Row, StartLookup(), Me, Found));
  Assert.IsTrue(Found.Handle = 2);

  Moved := Row;
  Moved.Y := Moved.Y + 5;
  Assert.IsFalse(FFLocate(UiaRoots, Moved, StartLookup(), Me, Found));

  { A reused pid (different start time) must not match. }
  Assert.IsFalse(FFLocate(UiaRoots, Row, StartLookup(), MakeBinding(10, 1),
    Found));
end;

procedure TUiaTests.ActionsPickAPatternWithoutThePointer;
var
  Window, Button, Field, Password: TFFUiaElement;
  Check: TFFUiaElement;
  PlainText: TFFUiaElement;
  Me: TFFTargetBinding;
  Act: TFFUiaAct;
  Err: string;
begin
  Me := MakeFixture(Window, Button, Field, Password);

  Assert.IsTrue(FFPlanAct(Button, MakeAction(aakPress, ''), False, '',
    False, Act, Err));
  Assert.IsTrue(Act.Kind = uakInvoke);
  Assert.IsTrue(FFUiaActVia(Act) = 'ax-press');

  Assert.IsTrue(FFPlanAct(Button, MakeAction(aakFocus, ''), False, '',
    False, Act, Err));
  Assert.IsTrue(Act.Kind = uakFocus);
  Assert.IsTrue(FFUiaActVia(Act) = 'ax-focus');

  Assert.IsFalse(FFPlanAct(Button, MakeAction(aakInsert, 'x'), False, '',
    False, Act, Err));

  { Press on a field focuses it. }
  Assert.IsTrue(FFPlanAct(Field, MakeAction(aakPress, ''), False, '',
    False, Act, Err));
  Assert.IsTrue(Act.Kind = uakFocus);

  { Typed text is appended to the value read just before. }
  Assert.IsTrue(FFPlanAct(Field, MakeAction(aakInsert, 'lo'), True, 'hel',
    False, Act, Err));
  Assert.IsTrue((Act.Kind = uakSetValue) and (Act.Value = 'hello'));
  Assert.IsTrue(FFUiaActVia(Act) = 'ax-value');
  Assert.IsTrue(FFPlanAct(Field, MakeAction(aakInsert, 'lo'), True, '',
    False, Act, Err));
  Assert.IsTrue(Act.Value = 'lo');
  Assert.IsFalse(FFPlanAct(Field, MakeAction(aakInsert, 'lo'), False, '',
    False, Act, Err));
  Assert.IsTrue(Err.StartsWith('bad_command: could not read'));

  { Never on a password field. }
  Assert.IsFalse(FFPlanAct(Password, MakeAction(aakInsert, 'secret'), False,
    '', False, Act, Err));
  Assert.IsTrue(Err.StartsWith('bad_command: secure text fields'));
  Assert.IsFalse(FFPlanAct(Password, MakeAction(aakPress, ''), False, '',
    False, Act, Err));

  Check := Default(TFFUiaElement);
  Check.ControlType := FFCTL_CHECK_BOX;
  Check.Patterns.Toggle := True;
  Assert.IsTrue(FFPlanAct(Check, MakeAction(aakPress, ''), False, '',
    False, Act, Err));
  Assert.IsTrue(Act.Kind = uakToggle);

  PlainText := Default(TFFUiaElement);
  PlainText.ControlType := FFCTL_TEXT;
  Assert.IsFalse(FFPlanAct(PlainText, MakeAction(aakPress, ''), False, '',
    False, Act, Err));
  Assert.IsTrue(Err.StartsWith('bad_command: element has no press action'));
end;

procedure TUiaTests.DefaultActionIsTheLastPressFallback;
var
  Legacy, FieldOnly: TFFUiaElement;
  Act: TFFUiaAct;
  Err: string;
begin
  { A classic Win32 control with only LegacyIAccessible: pressable without
    the pointer. }
  Legacy := Default(TFFUiaElement);
  Legacy.ControlType := FFCTL_BUTTON;
  Legacy.Patterns.DefaultAction := True;
  Assert.IsTrue(FFPlanAct(Legacy, MakeAction(aakPress, ''), False, '',
    False, Act, Err));
  Assert.IsTrue((Act.Kind = uakDefaultAction)
    and (FFUiaActVia(Act) = 'ax-press'));

  { A modern pattern always wins. }
  Legacy.Patterns.Invoke := True;
  Assert.IsTrue(FFPlanAct(Legacy, MakeAction(aakPress, ''), False, '',
    False, Act, Err));
  Assert.IsTrue(Act.Kind = uakInvoke);

  { A text field is still focused, not "pressed" (fresh element: the Rust
    test builds one with only the legacy action). }
  FieldOnly := Default(TFFUiaElement);
  FieldOnly.ControlType := FFCTL_EDIT;
  FieldOnly.Patterns.DefaultAction := True;
  Assert.IsTrue(FFPlanAct(FieldOnly, MakeAction(aakPress, ''), False, '',
    False, Act, Err));
  Assert.IsTrue(Act.Kind = uakFocus);

  { Never on a password field. }
  FieldOnly.IsPassword := True;
  Assert.IsFalse(FFPlanAct(FieldOnly, MakeAction(aakPress, ''), False, '',
    False, Act, Err));

  { And never for typing. }
  Legacy := Default(TFFUiaElement);
  Legacy.ControlType := FFCTL_BUTTON;
  Legacy.Patterns.DefaultAction := True;
  Assert.IsFalse(FFPlanAct(Legacy, MakeAction(aakInsert, 'x'), False, '',
    False, Act, Err));
  Assert.IsTrue(Err.StartsWith('bad_command: element takes no text'));
end;

procedure TUiaTests.ValuesAreReadForPlainFieldsOnly;
var
  Long: string;
  I: Integer;
  Found: Boolean;
begin
  Assert.IsTrue(FFReadsValue(FFCTL_EDIT, False, False));
  Assert.IsFalse(FFReadsValue(FFCTL_EDIT, True, False), 'password field');
  Assert.IsFalse(FFReadsValue(FFCTL_EDIT, False, True), 'under a password field');
  Assert.IsFalse(FFReadsValue(FFCTL_BUTTON, False, False));
  Assert.IsFalse(FFReadsValue(FFCTL_DOCUMENT, False, False),
    'documents can be huge');

  Long := '';
  for I := 1 to 500 do
    Long := Long + 'x';
  Assert.IsTrue(Length(FFClipValue(Long)) = FFMaxValueChars);

  Found := False;
  for I := 0 to High(FFCachedProperties) do
    if FFCachedProperties[I] = 30045 then
      Found := True;
  Assert.IsFalse(Found, 'the value is never in the cache request');
end;

procedure TUiaTests.BackgroundRefusesFocusStealing;
var
  Button, Field: TFFUiaElement;
  Act: TFFUiaAct;
  Err: string;
begin
  Button := Default(TFFUiaElement);
  Button.ControlType := FFCTL_BUTTON;
  Button.Patterns.Invoke := True;
  Field := Default(TFFUiaElement);
  Field.ControlType := FFCTL_EDIT;
  Field.Patterns.Value := True;

  { #747: in Background mode, Focus and Press-on-a-field (which plans to
    Focus) would steal the foreground window. Refuse recoverably. }
  Assert.IsFalse(FFPlanAct(Button, MakeAction(aakFocus, ''), False, '',
    True, Act, Err));
  Assert.IsTrue(Err.StartsWith('background_focus'));
  Assert.IsFalse(FFPlanAct(Field, MakeAction(aakPress, ''), False, '',
    True, Act, Err));
  Assert.IsTrue(Err.StartsWith('background_focus'));

  { Invoke and SetValue still run in Background. }
  Assert.IsTrue(FFPlanAct(Button, MakeAction(aakPress, ''), False, '',
    True, Act, Err));
  Assert.IsTrue(Act.Kind = uakInvoke);
  Assert.IsTrue(FFPlanAct(Field, MakeAction(aakInsert, 'x'), True, '',
    True, Act, Err));
  Assert.IsTrue(Act.Kind = uakSetValue);

  { Drive mode (background=false) keeps Focus. }
  Assert.IsTrue(FFPlanAct(Button, MakeAction(aakFocus, ''), False, '',
    False, Act, Err));
  Assert.IsTrue(Act.Kind = uakFocus);
end;

end.