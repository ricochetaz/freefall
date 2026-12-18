unit Test.Lines;

{ Port of the golden tests in clients/core/src/lines.rs: the demo script and
  element lines, the way the model writes lines, open, and the malformed
  list. Values and error strings are the ones the Rust reference asserts. }

interface

uses
  DUnitX.TestFramework;

type
  [TestFixture]
  TLinesTests = class
  public
    [Test] procedure ParsesDemoScriptAndElements;
    [Test] procedure ReadsLinesAsModelsWriteThem;
    [Test] procedure ParsesOpen;
    [Test] procedure RejectsMalformedLines;
  end;

implementation

uses
  System.SysUtils, Freefall.Lines;

function ParseOk(const AText: string; out ALine: TFFLine): Boolean;
var
  Err: string;
begin
  Result := FFLineParse(AText, Err, ALine);
end;

procedure TLinesTests.ParsesDemoScriptAndElements;
var
  L: TFFLine;
begin
  Assert.IsTrue(ParseOk('move 640 360', L));
  Assert.IsTrue((L.Kind = lkMove) and (L.X = 640) and (L.Y = 360));

  Assert.IsTrue(ParseOk('click 640 360 right x2', L));
  Assert.IsTrue((L.Kind = lkClick) and (L.X = 640) and (L.Y = 360)
    and (L.Button = llbRight) and (L.Clicks = 2));

  Assert.IsTrue(ParseOk('type "hello \"you\"\n"', L));
  Assert.IsTrue((L.Kind = lkType) and (L.Text = 'hello "you"' + #10));

  Assert.IsTrue(ParseOk('press cmd+Space', L));
  Assert.IsTrue((L.Kind = lkPress) and (Length(L.Keys) = 2)
    and (L.Keys[0] = 'cmd') and (L.Keys[1] = 'space'));

  Assert.IsTrue(ParseOk('press #3', L));
  Assert.IsTrue((L.Kind = lkPressElement) and (L.ElementId = 3));

  Assert.IsTrue(ParseOk('click #3', L));
  Assert.IsTrue((L.Kind = lkPressElement) and (L.ElementId = 3));

  Assert.IsTrue(ParseOk('type #2 "Jev"', L));
  Assert.IsTrue((L.Kind = lkTypeElement) and (L.ElementId = 2)
    and (L.Text = 'Jev'));

  Assert.IsTrue(ParseOk('focus #9', L));
  Assert.IsTrue((L.Kind = lkFocusElement) and (L.ElementId = 9));

  Assert.IsTrue(ParseOk('say "This is a dry run."', L));
  Assert.IsTrue((L.Kind = lkNoInput) and (L.Verb = 'say'));

  Assert.IsTrue(ParseOk('drag 1 2 3 4', L));
  var PX: Integer;
  var PY: Integer;
  Assert.IsTrue(FFLineHasPoint(L, PX, PY) and (PX = 1) and (PY = 2));

  Assert.IsTrue(ParseOk('hold Control', L));
  Assert.IsTrue((L.Kind = lkHold) and (L.Key = 'control'));

  Assert.IsTrue(ParseOk('hold mouse', L));
  Assert.IsTrue((L.Kind = lkHold) and (L.Key = 'mouse_left'));

  Assert.IsTrue(ParseOk('hold mouse right', L));
  Assert.IsTrue((L.Kind = lkHold) and (L.Key = 'mouse_right'));

  Assert.IsTrue(ParseOk('release mouse', L));
  Assert.IsTrue((L.Kind = lkRelease) and (L.Key = 'mouse_left'));

  Assert.IsTrue(ParseOk('release all', L));
  Assert.IsTrue((L.Kind = lkRelease) and (L.Key = 'all'));

  Assert.IsFalse(ParseOk('hold mouse sideways', L));
end;

procedure TLinesTests.ReadsLinesAsModelsWriteThem;
var
  L: TFFLine;
begin
  { CLICK 10, 20 -> left click, commas and case ignored }
  Assert.IsTrue(ParseOk('CLICK 10, 20', L));
  Assert.IsTrue((L.Kind = lkClick) and (L.X = 10) and (L.Y = 20)
    and (L.Button = llbLeft) and (L.Clicks = 1));

  { click 10.6 20.5 -> half-to-even rounding }
  Assert.IsTrue(ParseOk('click 10.6 20.5', L));
  Assert.IsTrue((L.Kind = lkClick) and (L.X = 11) and (L.Y = 20));

  Assert.IsTrue(ParseOk('right_click 3 4', L));
  Assert.IsTrue((L.Kind = lkClick) and (L.X = 3) and (L.Y = 4)
    and (L.Button = llbRight));

  Assert.IsTrue(ParseOk('double_click 3 4', L));
  Assert.IsTrue((L.Kind = lkDouble) and (L.X = 3) and (L.Y = 4));

  Assert.IsTrue(ParseOk('hover 3 4', L));
  Assert.IsTrue((L.Kind = lkMove) and (L.X = 3) and (L.Y = 4));

  Assert.IsTrue(ParseOk('sleep 250 ms', L));
  Assert.IsTrue((L.Kind = lkWait) and (L.Ms = 250));

  Assert.IsTrue(ParseOk('hotkey ctrl + t', L));
  Assert.IsTrue((L.Kind = lkPress) and (Length(L.Keys) = 2)
    and (L.Keys[0] = 'ctrl') and (L.Keys[1] = 't'));

  Assert.IsTrue(ParseOk('press cmd++', L));
  Assert.IsTrue((L.Kind = lkPress) and (Length(L.Keys) = 2)
    and (L.Keys[0] = 'cmd') and (L.Keys[1] = '+'));

  Assert.IsTrue(ParseOk('press cmd+,', L));
  Assert.IsTrue((L.Kind = lkPress) and (Length(L.Keys) = 2)
    and (L.Keys[0] = 'cmd') and (L.Keys[1] = ','));

  Assert.IsTrue(ParseOk('type hello', L));
  Assert.IsTrue((L.Kind = lkType) and (L.Text = 'hello'));

  Assert.IsTrue(ParseOk('write ''hi''', L));
  Assert.IsTrue((L.Kind = lkType) and (L.Text = 'hi'));

  Assert.IsTrue(ParseOk('type: "a"', L));
  Assert.IsTrue((L.Kind = lkType) and (L.Text = 'a'));

  Assert.IsTrue(ParseOk('type "it\''s"', L));
  Assert.IsTrue((L.Kind = lkType) and (L.Text = 'it''s'));

  Assert.IsTrue(ParseOk('type "C:\dir"', L));
  Assert.IsTrue((L.Kind = lkType) and (L.Text = 'C:\dir'));

  Assert.IsTrue(ParseOk('type "a" b', L));
  Assert.IsTrue((L.Kind = lkType) and (L.Text = '"a" b'));
end;

procedure TLinesTests.ParsesOpen;
var
  L: TFFLine;
begin
  Assert.IsTrue(ParseOk('open "Notepad"', L));
  Assert.IsTrue((L.Kind = lkOpen) and (L.Target = 'Notepad'));
  Assert.IsTrue(FFLinePostsInput(L));
end;

procedure TLinesTests.RejectsMalformedLines;
var
  L: TFFLine;
  Err: string;
  LongType: string;
begin
  Assert.IsFalse(FFLineParse('', Err, L));

  if ParseOk('click', L) then Assert.Fail('click accepted');
  if ParseOk('click 1', L) then Assert.Fail('click 1 accepted');
  if ParseOk('click 1 2 sideways', L) then Assert.Fail('sideways option');
  if ParseOk('click 1 2 x9', L) then Assert.Fail('x9 option');
  if ParseOk('click 1e3 2', L) then Assert.Fail('exponent number');
  if ParseOk('click1 2', L) then Assert.Fail('click1 verb');
  if ParseOk('type "cut off', L) then Assert.Fail('unterminated');
  if ParseOk('type ""', L) then Assert.Fail('empty type');
  if ParseOk('press', L) then Assert.Fail('press without key');
  if ParseOk('press a++b', L) then Assert.Fail('empty combo key');
  if ParseOk('press +', L) then Assert.Fail('plus alone');
  if ParseOk('focus 3', L) then Assert.Fail('focus without #');
  if ParseOk('press #0', L) then Assert.Fail('element id zero');
  if ParseOk('press #3 x2', L) then Assert.Fail('element options');
  if ParseOk('right_click #3', L) then Assert.Fail('right_click element');
  if ParseOk('type #2 hello', L) then Assert.Fail('type element unquoted');
  if ParseOk('hold mouse sideways', L) then Assert.Fail('bad mouse button');
  if ParseOk('wait 99999', L) then Assert.Fail('wait too long');
  if ParseOk('scroll 0 0 0 2147483648', L) then Assert.Fail('scroll overflow');
  if ParseOk('open ""', L) then Assert.Fail('open empty');
  if ParseOk('open "a' + #10 + 'b"', L) then Assert.Fail('open control char');
  if ParseOk('rm -rf /', L) then Assert.Fail('unknown verb');

  LongType := 'type "' + StringOfChar('a', FFMaxTypeChars + 1) + '"';
  if ParseOk(LongType, L) then Assert.Fail('type too long');
end;

end.