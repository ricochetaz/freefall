unit Test.Session;

{ Port of the decision goldens in clients/core/src/safety.rs (check_mode) and
  session.rs (refusal_hint, open gating, platform_of, run_element: re-read
  identity, element_disabled, the background-focus refusal, the dry-run verbs
  and the line-to-action mapping). Exact strings and ranks the Rust reference
  asserts, headless with no Win32. }

interface

uses
  DUnitX.TestFramework;

type
  [TestFixture]
  TSessionTests = class
  public
    [Test] procedure PostsNothingModes;
    [Test] procedure PlatformFromName;
    [Test] procedure ModeGateMatchesRust;
    [Test] procedure ModeMismatchSpellings;
    [Test] procedure RefusalHintOneFamily;
    [Test] procedure OpenGating;
    [Test] procedure ReReadIdentity;
    [Test] procedure DisabledElement;
    [Test] procedure BackgroundFocusRefusal;
    [Test] procedure ElementActionVerbs;
    [Test] procedure ElementLineAction;
    [Test] procedure ElementErrorStrings;
  end;

implementation

uses
  System.SysUtils, Freefall.Protocol.Types, Freefall.Plan, Freefall.Lines,
  Freefall.Session;

procedure TSessionTests.PostsNothingModes;
begin
  Assert.IsTrue(FFModePostsNothing(fmDryRun));
  Assert.IsTrue(FFModePostsNothing(fmGuide));
  Assert.IsFalse(FFModePostsNothing(fmBackground));
  Assert.IsFalse(FFModePostsNothing(fmDrive));
end;

procedure TSessionTests.PlatformFromName;
begin
  Assert.AreEqual('windows', FFPlatformOfClientName('freefall-windows/0.2'));
  Assert.AreEqual('linux', FFPlatformOfClientName('freefall-linux/1.0'));
  Assert.AreEqual('', FFPlatformOfClientName('freefall-macos/0.1'));
  Assert.AreEqual('', FFPlatformOfClientName('Freefall-Delphi'));
  { No slash: the whole name is the base. }
  Assert.AreEqual('windows', FFPlatformOfClientName('freefall-windows'));
end;

procedure TSessionTests.ModeGateMatchesRust;
var
  Ok: Boolean;
  Err: string;
begin
  { check_mode(Mode::DryRun, Some(DryRun), false, false) is ok }
  Ok := FFCheckMode(fmDryRun, True, fmDryRun, False, False, Err);
  Assert.IsTrue(Ok);
  Assert.AreEqual('', Err);

  { check_mode(Mode::DryRun, Some(Drive), true, true) is err (mode mismatch) }
  Ok := FFCheckMode(fmDryRun, True, fmDrive, True, True, Err);
  Assert.IsFalse(Ok);
  Assert.AreEqual('bad_command: mode drive in a dry-run session', Err);

  { check_mode(Mode::Background, None, false, false) -> no_target_app }
  Ok := FFCheckMode(fmBackground, False, fmDryRun, False, False, Err);
  Assert.IsFalse(Ok);
  Assert.AreEqual('no_target_app', Err);

  { check_mode(Mode::Drive, None, false, true) -> needs consent }
  Ok := FFCheckMode(fmDrive, False, fmDryRun, False, True, Err);
  Assert.IsFalse(Ok);
  Assert.AreEqual('bad_command: drive needs consent', Err);

  { check_mode(Mode::Drive, None, true, false) -> ok }
  Ok := FFCheckMode(fmDrive, False, fmDryRun, True, False, Err);
  Assert.IsTrue(Ok);

  { guide never acts, even bound and consented }
  Ok := FFCheckMode(fmGuide, False, fmDryRun, True, True, Err);
  Assert.IsFalse(Ok);
  Assert.AreEqual('bad_command: guide mode never acts', Err);

  { guide with a matching command mode still never acts }
  Ok := FFCheckMode(fmGuide, True, fmGuide, True, True, Err);
  Assert.IsFalse(Ok);
  Assert.AreEqual('bad_command: guide mode never acts', Err);
end;

procedure TSessionTests.ModeMismatchSpellings;
var
  Ok: Boolean;
  Err: string;
begin
  Ok := FFCheckMode(fmBackground, True, fmDrive, True, True, Err);
  Assert.IsFalse(Ok);
  Assert.AreEqual('bad_command: mode drive in a background session', Err);

  Ok := FFCheckMode(fmDrive, True, fmBackground, False, False, Err);
  Assert.IsFalse(Ok);
  Assert.AreEqual('bad_command: mode background in a drive session', Err);
end;

procedure TSessionTests.RefusalHintOneFamily;
var
  PointerOnly: TFFPlannedEventList;
  KeysOnly: TFFPlannedEventList;
  Mixed: TFFPlannedEventList;
  SleepOnly: TFFPlannedEventList;
  Nothing: TFFPlannedEventList;

  procedure AddPointer(E: TFFPlannedEventKind);
  begin
    SetLength(PointerOnly, Length(PointerOnly) + 1);
    PointerOnly[High(PointerOnly)].Kind := E;
  end;

  procedure AddKey(E: TFFPlannedEventKind);
  begin
    SetLength(KeysOnly, Length(KeysOnly) + 1);
    KeysOnly[High(KeysOnly)].Kind := E;
  end;

begin
  AddPointer(pekMouseMove);
  AddPointer(pekMouseDown);
  AddPointer(pekMouseUp);
  AddPointer(pekScroll);
  Assert.AreEqual(FFPointerRefusalHint, FFRefusalHint(PointerOnly));

  AddKey(pekKeyDown);
  AddKey(pekKeyUp);
  AddKey(pekUnicode);
  Assert.AreEqual(FFKeyboardRefusalHint, FFRefusalHint(KeysOnly));

  SetLength(Mixed, 2);
  Mixed[0].Kind := pekMouseMove;
  Mixed[1].Kind := pekKeyDown;
  Assert.AreEqual('', FFRefusalHint(Mixed));

  SetLength(SleepOnly, 1);
  SleepOnly[0].Kind := pekSleep;
  Assert.AreEqual('', FFRefusalHint(SleepOnly));

  { empty: nothing to post }
  Assert.AreEqual('', FFRefusalHint(Nothing));
end;

procedure TSessionTests.OpenGating;
var
  Planned: Boolean;
  Err: string;
begin
  { private session, same app (case and .exe ignored): planned in dry-run }
  Assert.IsTrue(FFCheckOpen(True, 'Notepad.exe', 'notepad', fmDryRun, Planned, Err));
  Assert.IsTrue(Planned);
  Assert.AreEqual('', Err);

  { private session, different app: off_target_app }
  Assert.IsFalse(FFCheckOpen(True, 'Notepad.exe', 'calc', fmDryRun, Planned, Err));
  Assert.AreEqual('off_target_app', Err);

  { non-private full screen: dry-run plans the open }
  Assert.IsTrue(FFCheckOpen(False, '', 'Notepad', fmDryRun, Planned, Err));
  Assert.IsTrue(Planned);

  { non-private, real mode: no launcher yet }
  Assert.IsFalse(FFCheckOpen(False, '', 'Notepad', fmBackground, Planned, Err));
  Assert.IsFalse(Planned);
  Assert.AreEqual('bad_command: this client cannot open apps or folders yet', Err);
end;

function MakeButton(const ATitle: string): TFFAxElement;
var
  E: TFFAxElement;
begin
  E := Default(TFFAxElement);
  E.HasN := True;
  E.N := 5;
  E.Role := 'button';
  E.HasTitle := True;
  E.Title := ATitle;
  E.X := 10;
  E.Y := 20;
  E.W := 30;
  E.H := 40;
  Result := E;
end;

procedure TSessionTests.ReReadIdentity;
var
  Old, Now: TFFAxElement;
begin
  Old := MakeButton('OK');
  Now := Old; { identical copy }
  Assert.IsTrue(FFElementSame(Old, Now));

  { one pixel of drift on every side still matches }
  Now.X := Old.X + 1;
  Now.Y := Old.Y - 1;
  Now.W := Old.W + 1;
  Now.H := Old.H - 1;
  Assert.IsTrue(FFElementSame(Old, Now));

  { two pixels of drift is another element }
  Now.Y := Old.Y + 2;
  Assert.IsFalse(FFElementSame(Old, Now));
  Now.Y := Old.Y;

  { a different role never matches }
  Now.Role := 'field';
  Assert.IsFalse(FFElementSame(Old, Now));
  Now.Role := 'button';

  { name fields compare as options: one side present, the other absent }
  Now.HasTitle := False;
  Assert.IsFalse(FFElementSame(Old, Now));

  { both absent matches; both present and equal matches }
  Old.HasTitle := False;
  Now.HasTitle := False;
  Assert.IsTrue(FFElementSame(Old, Now));
  Old.HasTitle := True;
  Old.Title := 'OK';
  Now.HasTitle := True;
  Now.Title := 'OK';
  Assert.IsTrue(FFElementSame(Old, Now));

  { present but different text never matches }
  Old.Title := 'Cancel';
  Assert.IsFalse(FFElementSame(Old, Now));

  { label, placeholder and id behave the same as title: each step isolates
    one difference so the rest of the record stays equal }
  Old := MakeButton('OK');
  Now := Old;
  Now.HasLabel := True;
  Now.LabelName := 'go';
  Assert.IsFalse(FFElementSame(Old, Now)); { one side present, the other absent }
  Old.HasLabel := True;
  Old.LabelName := 'stop';
  Assert.IsFalse(FFElementSame(Old, Now)); { both present, different value }
  Old.LabelName := 'go';
  Assert.IsTrue(FFElementSame(Old, Now)); { both present, equal value }

  Now.HasPlaceholder := True;
  Now.Placeholder := 'name';
  Assert.IsFalse(FFElementSame(Old, Now));
  Old.HasPlaceholder := True;
  Old.Placeholder := 'time';
  Assert.IsFalse(FFElementSame(Old, Now));
  Old.Placeholder := 'name';
  Assert.IsTrue(FFElementSame(Old, Now));

  Now.HasId := True;
  Now.Id := 'send';
  Assert.IsFalse(FFElementSame(Old, Now));
  Old.HasId := True;
  Old.Id := 'cancel';
  Assert.IsFalse(FFElementSame(Old, Now));
  Old.Id := 'send';
  Assert.IsTrue(FFElementSame(Old, Now));
end;

procedure TSessionTests.DisabledElement;
var
  E: TFFAxElement;
begin
  { the wire field absent says nothing about state: usable }
  E := Default(TFFAxElement);
  Assert.IsFalse(FFElementDisabled(E));

  { present with value false: disabled }
  E.HasEnabled := True;
  E.Enabled := False;
  Assert.IsTrue(FFElementDisabled(E));

  { table rows never carry this, but present-with-true stays usable }
  E.Enabled := True;
  Assert.IsFalse(FFElementDisabled(E));
end;

procedure TSessionTests.BackgroundFocusRefusal;
begin
  { focus anywhere in background mode steals the foreground }
  Assert.IsTrue(FFBackgroundFocusRefusal(fmBackground, eaFocus, 'button'));
  { press on the focusing roles refuses too }
  Assert.IsTrue(FFBackgroundFocusRefusal(fmBackground, eaPress, 'field'));
  Assert.IsTrue(FFBackgroundFocusRefusal(fmBackground, eaPress, 'combobox'));
  Assert.IsTrue(FFBackgroundFocusRefusal(fmBackground, eaPress, 'document'));
  { press elsewhere is fine; insert never refuses here }
  Assert.IsFalse(FFBackgroundFocusRefusal(fmBackground, eaPress, 'button'));
  Assert.IsFalse(FFBackgroundFocusRefusal(fmBackground, eaInsert, 'field'));
  { other modes are not gated by this rule }
  Assert.IsFalse(FFBackgroundFocusRefusal(fmDryRun, eaFocus, 'field'));
  Assert.IsFalse(FFBackgroundFocusRefusal(fmDrive, eaFocus, 'field'));
  Assert.IsFalse(FFBackgroundFocusRefusal(fmGuide, eaPress, 'document'));
end;

procedure TSessionTests.ElementActionVerbs;
begin
  Assert.AreEqual('press', FFElementActionVerb(eaPress));
  Assert.AreEqual('focus', FFElementActionVerb(eaFocus));
  Assert.AreEqual('insert', FFElementActionVerb(eaInsert));
end;

procedure TSessionTests.ElementLineAction;
var
  Err: string;
  Line: TFFLine;
  N: Cardinal;
  Typed: string;
  Action: TFFElementAction;
begin
  { press #N and focus #N: id and action, no text }
  Assert.IsTrue(FFLineParse('press #3', Err, Line));
  Assert.IsTrue(FFLineElementAction(Line, N, Typed, Action));
  Assert.IsTrue(N = 3);
  Assert.IsTrue(Action = eaPress);
  Assert.AreEqual('', Typed);

  Assert.IsTrue(FFLineParse('focus #9', Err, Line));
  Assert.IsTrue(FFLineElementAction(Line, N, Typed, Action));
  Assert.IsTrue(N = 9);
  Assert.IsTrue(Action = eaFocus);
  Assert.AreEqual('', Typed);

  { type #N "text": insert carries the text }
  Assert.IsTrue(FFLineParse('type #7 "hello"', Err, Line));
  Assert.IsTrue(FFLineElementAction(Line, N, Typed, Action));
  Assert.IsTrue(N = 7);
  Assert.IsTrue(Action = eaInsert);
  Assert.AreEqual('hello', Typed);

  { non-element lines carry no element action }
  Assert.IsTrue(FFLineParse('click 10 20', Err, Line));
  Assert.IsFalse(FFLineElementAction(Line, N, Typed, Action));
end;

procedure TSessionTests.ElementErrorStrings;
begin
  Assert.AreEqual('bad_command: element line without a table',
    FFErrElementNoTable);
  Assert.AreEqual('bad_command: element id differs from the table reference',
    FFErrElementIdDiffers);
  Assert.AreEqual(
    'background_focus: focusing would steal the foreground in Background ' +
    'mode; use coordinates or Drive mode', FFErrBackgroundFocus);
  Assert.AreEqual('element_disabled', FFErrElementDisabled);
end;

end.