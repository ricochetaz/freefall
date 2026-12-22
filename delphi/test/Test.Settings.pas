unit Test.Settings;

{ settings.ini goldens: strictness (unknown sections and keys are errors),
  format/parse round trip, and the file helpers against a real temp file. }

interface

uses
  DUnitX.TestFramework;

type
  [TestFixture]
  TSettingsTests = class
  public
    [Test]
    procedure DefaultsCarryTheBrainUrlAndLocalDecider;
    [Test]
    procedure FormatThenParseRoundTrips;
    [Test]
    procedure ParseRejectsAnUnknownSection;
    [Test]
    procedure ParseRejectsAKeyBeforeAnySection;
    [Test]
    procedure ParseRejectsAnUnknownKey;
    [Test]
    procedure ParseRejectsADuplicateKey;
    [Test]
    procedure ParseRejectsAnUnknownMode;
    [Test]
    procedure ParseRejectsABadDriveConsent;
    [Test]
    procedure ParseHandlesTheOnboardingStepWord;
    [Test]
    procedure ParseAcceptsCommentsLfAndWhitespace;
    [Test]
    procedure FileHelpersRoundTripAndLoadTheMissingFileAsDefaults;
  end;

implementation

uses
  System.SysUtils, System.IOUtils, Freefall.Protocol.Types,
  Freefall.UI.Settings;

procedure TSettingsTests.DefaultsCarryTheBrainUrlAndLocalDecider;
var
  S: TFFAppSettings;
begin
  S := FFDefaultSettings;
  Assert.IsTrue(S.BrainUrl = 'ws://127.0.0.1:8765/v1/session', 'brain url');
  Assert.IsTrue(S.Mode = FF_DEFAULT_MODE, 'mode');
  Assert.IsTrue(S.Decider = 'local', 'decider');
  Assert.IsTrue(S.Provider = '', 'provider empty');
  Assert.IsTrue(S.Model = '', 'model empty');
  Assert.IsTrue(S.Python = '', 'python empty');
  Assert.IsTrue(not S.DriveConsent, 'drive consent starts off');
  Assert.IsTrue(S.OnboardingStep = '', 'onboarding not started');
end;

procedure TSettingsTests.FormatThenParseRoundTrips;
var
  S, Back: TFFAppSettings;
  Err: string;
begin
  S := FFDefaultSettings;
  S.BrainUrl := 'ws://127.0.0.1:9999/v1/session';
  S.Mode := 'background';
  S.Provider := 'anthropic';
  S.Model := 'claude';
  S.Decider := 'local';
  S.Python := 'C:\tools\py\python.exe';
  S.DriveConsent := True;
  S.OnboardingStep := 'permissions';
  Assert.IsTrue(FFParseSettings(FFFormatSettings(S), Back, Err), Err);
  Assert.IsTrue(Err = '', 'no error on a formatted file');
  Assert.IsTrue(Back.BrainUrl = S.BrainUrl, 'brain url');
  Assert.IsTrue(Back.Mode = S.Mode, 'mode');
  Assert.IsTrue(Back.Provider = S.Provider, 'provider');
  Assert.IsTrue(Back.Model = S.Model, 'model');
  Assert.IsTrue(Back.Decider = S.Decider, 'decider');
  Assert.IsTrue(Back.Python = S.Python, 'python');
  Assert.IsTrue(Back.DriveConsent, 'drive consent');
  Assert.IsTrue(Back.OnboardingStep = S.OnboardingStep, 'onboarding step');
end;

procedure TSettingsTests.ParseRejectsAnUnknownSection;
var
  S: TFFAppSettings;
  Err: string;
begin
  Assert.IsTrue(not FFParseSettings('[brain]' + #13#10 + 'x = 1', S, Err),
    'unknown section is an error');
  Assert.IsTrue(Err <> '', 'an error message is given');
end;

procedure TSettingsTests.ParseRejectsAKeyBeforeAnySection;
var
  S: TFFAppSettings;
  Err: string;
begin
  Assert.IsTrue(not FFParseSettings('mode = dry-run', S, Err),
    'a key outside a section is an error');
  Assert.IsTrue(Err <> '', 'an error message is given');
end;

procedure TSettingsTests.ParseRejectsAnUnknownKey;
var
  S: TFFAppSettings;
  Err: string;
begin
  Assert.IsTrue(not FFParseSettings('[session]' + #13#10 + 'widget = 1',
    S, Err), 'unknown key is an error');
  Assert.IsTrue(Err <> '', 'an error message is given');
end;

procedure TSettingsTests.ParseRejectsADuplicateKey;
var
  S: TFFAppSettings;
  Err: string;
begin
  Assert.IsTrue(not FFParseSettings('[session]' + #13#10 +
    'mode = dry-run' + #13#10 + 'mode = drive', S, Err),
    'a repeated key is an error');
  Assert.IsTrue(Err <> '', 'an error message is given');
end;

procedure TSettingsTests.ParseRejectsAnUnknownMode;
var
  S: TFFAppSettings;
  Err: string;
begin
  Assert.IsTrue(not FFParseSettings('[session]' + #13#10 + 'mode = sleepy',
    S, Err), 'an unknown mode is an error');
  Assert.IsTrue(Err <> '', 'an error message is given');
end;

procedure TSettingsTests.ParseRejectsABadDriveConsent;
var
  S: TFFAppSettings;
  Err: string;
begin
  Assert.IsTrue(not FFParseSettings('[session]' + #13#10 +
    'drive_consent = yes', S, Err), 'drive_consent is 0 or 1');
  Assert.IsTrue(Err <> '', 'an error message is given');
end;

procedure TSettingsTests.ParseHandlesTheOnboardingStepWord;
var
  S: TFFAppSettings;
  Err: string;
begin
  Assert.IsTrue(not FFParseSettings('[session]' + #13#10 +
    'onboarding_step = brainstorm', S, Err),
    'an unknown page word is an error');
  Assert.IsTrue(Err <> '', 'an error message is given');

  Assert.IsTrue(FFParseSettings('[session]' + #13#10 +
    'onboarding_step = practice', S, Err), Err);
  Assert.IsTrue(S.OnboardingStep = 'practice', 'known word stored');

  { Absent key keeps the default; empty value means "not started". }
  Assert.IsTrue(FFParseSettings('[session]' + #13#10 +
    'onboarding_step =', S, Err), Err);
  Assert.IsTrue(S.OnboardingStep = '', 'empty stays empty');

  Assert.IsTrue(FFParseSettings('[paths]' + #13#10 +
    'python = x', S, Err), Err);
  Assert.IsTrue(S.OnboardingStep = '', 'missing key falls back to default');
end;

procedure TSettingsTests.ParseAcceptsCommentsLfAndWhitespace;
var
  S: TFFAppSettings;
  Err: string;
begin
  { Comments, bare LF line ends and stray spaces around keys and values. }
  Assert.IsTrue(FFParseSettings(
    '# a comment' + #10 + '; another comment' + #10 +
    '[paths]' + #10 + 'python = C:\py\python.exe ' + #10 +
    '[session]' + #10 + ' mode = dry-run ' + #10,
    S, Err), Err);
  Assert.IsTrue(S.Python = 'C:\py\python.exe', 'python trimmed');
  Assert.IsTrue(S.Mode = 'dry-run', 'mode parsed');
  Assert.IsTrue(S.BrainUrl = FFDefaultBrainUrl, 'missing key keeps default');
end;

procedure TSettingsTests.FileHelpersRoundTripAndLoadTheMissingFileAsDefaults;
var
  S, Back: TFFAppSettings;
  Err, P: string;
begin
  S := FFDefaultSettings;
  S.BrainUrl := 'ws://127.0.0.1:9001/v1/session';
  S.Mode := 'drive';
  S.Provider := 'anthropic';
  S.Model := 'claude-sonnet';
  S.Python := 'C:\tools\py\python.exe';
  S.DriveConsent := True;
  S.OnboardingStep := 'voice';
  P := TPath.GetTempFileName;
  try
    FFSaveSettingsFile(P, S, Err);
    Assert.IsTrue(Err = '', 'save: ' + Err);
    Assert.IsTrue(FFLoadSettingsFile(P, Back, Err), 'load: ' + Err);
    Assert.IsTrue(Err = '', 'load: ' + Err);
    Assert.IsTrue(Back.BrainUrl = S.BrainUrl, 'brain url round trip');
    Assert.IsTrue(Back.Mode = S.Mode, 'mode round trip');
    Assert.IsTrue(Back.Provider = S.Provider, 'provider round trip');
    Assert.IsTrue(Back.Model = S.Model, 'model round trip');
    Assert.IsTrue(Back.Python = S.Python, 'python round trip');
    Assert.IsTrue(Back.DriveConsent, 'drive consent round trip');
    Assert.IsTrue(Back.OnboardingStep = S.OnboardingStep,
      'onboarding step round trip');

    { A missing file is the defaults, not an error. }
    Assert.IsTrue(FFLoadSettingsFile(P + '.absent', Back, Err),
      'missing file loads');
    Assert.IsTrue(Back.BrainUrl = FFDefaultBrainUrl, 'default brain url');
    Assert.IsTrue(Back.Mode = FF_DEFAULT_MODE, 'default mode');
    Assert.IsTrue(Err = '', 'no error for a missing file');
  finally
    if FileExists(P) then
      DeleteFile(P);
  end;
end;

end.