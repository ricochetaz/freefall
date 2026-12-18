unit Test.Session;

{ Port of the decision goldens in clients/core/src/safety.rs (check_mode) and
  session.rs (refusal_hint, open gating, platform_of). Exact strings and ranks
  the Rust reference asserts, headless with no Win32. }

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
  end;

implementation

uses
  System.SysUtils, Freefall.Protocol.Types, Freefall.Plan, Freefall.Session;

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

end.