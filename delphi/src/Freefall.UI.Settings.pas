unit Freefall.UI.Settings;

{ The persisted local settings (settings.ini): paths, the brain URL, the
  session mode, the onboarding picks (provider/model/decider), where the
  first-run flow left off and the drive consent. API keys never live here -
  they go to the Windows Credential Manager (Freefall.UI.Credentials).
  Parsing and formatting are pure string operations, so the logic is tested
  without touching a disk; the file helpers wrap both. The file format is
  strict: unknown sections and keys are errors, like the protocol schema. }

interface

uses
  System.Classes, System.IOUtils, System.SysUtils, Freefall.Protocol.Types,
  Freefall.UI.Onboarding;

const
  { Where the client looks for the brain unless the user changes it. }
  FFDefaultBrainUrl = 'ws://127.0.0.1:8765/v1/session';

  { The local decider: the brain decides without a paid model. }
  FFDefaultDecider = 'local';

type
  { One persisted settings record. }
  TFFAppSettings = record
    BrainUrl: string;     // ws:// URL of the brain WebSocket endpoint
    Mode: string;         // one of the protocol modes ('dry-run', ...)
    Provider: string;     // brain provider name (empty: not picked yet)
    Model: string;        // model name (empty: provider default)
    Decider: string;      // brain decider spec ('local', ...)
    Python: string;       // brain python.exe (empty: auto-detect)
    DriveConsent: Boolean; // the user granted drive rights (client.state)
    { Where the first run left off: '' = not started yet, else one of the
      FFStepKey words (agent/share/permissions/voice/practice). A file
      without the key keeps ''; resume replays from it through the gates. }
    OnboardingStep: string;
  end;

function FFDefaultSettings: TFFAppSettings;

{ Parse one settings file. AErr carries why the text was rejected. }
function FFParseSettings(const AText: string; out ASettings: TFFAppSettings;
  out AErr: string): Boolean;

{ Format settings as the canonical file text (CRLF, both sections). }
function FFFormatSettings(const ASettings: TFFAppSettings): string;

{ Load APath; a missing file yields the defaults. AErr explains a bad file. }
function FFLoadSettingsFile(const APath: string;
  out ASettings: TFFAppSettings; out AErr: string): Boolean;

{ Write APath as the canonical text. }
procedure FFSaveSettingsFile(const APath: string;
  const ASettings: TFFAppSettings; out AErr: string);

implementation

const
  { The only known sections; unknown sections and keys are errors. }
  SECTION_PATHS = 'paths';
  SECTION_SESSION = 'session';

function FFDefaultSettings: TFFAppSettings;
begin
  Result.BrainUrl := FFDefaultBrainUrl;
  Result.Mode := FF_DEFAULT_MODE;
  Result.Provider := '';
  Result.Model := '';
  Result.Decider := FFDefaultDecider;
  Result.Python := '';
  Result.DriveConsent := False;
  Result.OnboardingStep := '';
end;

function FFFormatSettings(const ASettings: TFFAppSettings): string;
var
  Lines: array[0..9] of string;
  I: Integer;
begin
  Lines[0] := '[' + SECTION_PATHS + ']';
  Lines[1] := 'python=' + Trim(ASettings.Python);
  Lines[2] := '[' + SECTION_SESSION + ']';
  Lines[3] := 'brain_url=' + Trim(ASettings.BrainUrl);
  Lines[4] := 'mode=' + Trim(ASettings.Mode);
  Lines[5] := 'provider=' + Trim(ASettings.Provider);
  Lines[6] := 'model=' + Trim(ASettings.Model);
  Lines[7] := 'decider=' + Trim(ASettings.Decider);
  if ASettings.DriveConsent then
    Lines[8] := 'drive_consent=1'
  else
    Lines[8] := 'drive_consent=0';
  Lines[9] := 'onboarding_step=' + Trim(ASettings.OnboardingStep);
  Result := '';
  for I := 0 to High(Lines) do
  begin
    if I > 0 then
      Result := Result + #13#10;
    Result := Result + Lines[I];
  end;
end;

function FFParseSettings(const AText: string; out ASettings: TFFAppSettings;
  out AErr: string): Boolean;
var
  Seen: TStringList;
  I, Eq: Integer;
  Line, Key, Val, Section, Name: string;
  SeenPaths, SeenSession: Boolean;
  Step: TFFOnboardingStep;
begin
  ASettings := FFDefaultSettings;
  AErr := '';
  Section := '';
  SeenPaths := False;
  SeenSession := False;
  Seen := TStringList.Create;
  try
    I := 1;
    while I <= Length(AText) do
    begin
      Line := '';
      while (I <= Length(AText)) and (AText[I] <> #13) and (AText[I] <> #10) do
      begin
        Line := Line + AText[I];
        Inc(I);
      end;
      while (I <= Length(AText)) and ((AText[I] = #13) or (AText[I] = #10)) do
        Inc(I);
      Line := Trim(Line);
      if (Line = '') or (Line[1] = '#') or (Line[1] = ';') then
        Continue;
      if Line[1] = '[' then
      begin
        if (Length(Line) < 2) or (Line[Length(Line)] <> ']') then
        begin
          AErr := 'malformed section header: ' + Line;
          Exit(False);
        end;
        Name := Trim(Copy(Line, 2, Length(Line) - 2));
        if Name = SECTION_PATHS then
        begin
          if SeenPaths then
          begin
            AErr := 'duplicate section: [' + Name + ']';
            Exit(False);
          end;
          SeenPaths := True;
          Section := SECTION_PATHS;
        end
        else if Name = SECTION_SESSION then
        begin
          if SeenSession then
          begin
            AErr := 'duplicate section: [' + Name + ']';
            Exit(False);
          end;
          SeenSession := True;
          Section := SECTION_SESSION;
        end
        else
        begin
          AErr := 'unknown section: [' + Name + ']';
          Exit(False);
        end;
        Continue;
      end;
      if Section = '' then
      begin
        AErr := 'setting outside a section: ' + Line;
        Exit(False);
      end;
      Eq := Pos('=', Line);
      if Eq = 0 then
      begin
        AErr := 'expected key=value: ' + Line;
        Exit(False);
      end;
      Key := Trim(Copy(Line, 1, Eq - 1));
      Val := Trim(Copy(Line, Eq + 1, MaxInt));
      if Key = '' then
      begin
        AErr := 'empty key on line: ' + Line;
        Exit(False);
      end;
      if Seen.IndexOf(Key) >= 0 then
      begin
        AErr := 'duplicate key: ' + Key;
        Exit(False);
      end;
      if Section = SECTION_PATHS then
      begin
        if Key <> 'python' then
        begin
          AErr := 'unknown key in [paths]: ' + Key;
          Exit(False);
        end;
        Seen.Add(Key);
        ASettings.Python := Val;
      end
      else
      begin
        if Key = 'brain_url' then
        begin
          Seen.Add(Key);
          ASettings.BrainUrl := Val;
        end
        else if Key = 'mode' then
        begin
          if not IsKnownMode(Val) then
          begin
            AErr := 'unknown mode: ' + Val;
            Exit(False);
          end;
          Seen.Add(Key);
          ASettings.Mode := Val;
        end
        else if (Key = 'provider') or (Key = 'model') or (Key = 'decider') then
        begin
          Seen.Add(Key);
          if Key = 'provider' then
            ASettings.Provider := Val
          else if Key = 'model' then
            ASettings.Model := Val
          else
            ASettings.Decider := Val;
        end
        else if Key = 'drive_consent' then
        begin
          if (Val <> '0') and (Val <> '1') then
          begin
            AErr := 'drive_consent must be 0 or 1, got: ' + Val;
            Exit(False);
          end;
          Seen.Add(Key);
          ASettings.DriveConsent := Val = '1';
        end
        else if Key = 'onboarding_step' then
        begin
          { '' = not started yet; otherwise a stable page word. }
          if (Val <> '') and (not FFStepFromKey(Val, Step)) then
          begin
            AErr := 'unknown onboarding step: ' + Val;
            Exit(False);
          end;
          Seen.Add(Key);
          ASettings.OnboardingStep := Val;
        end
        else
        begin
          AErr := 'unknown key in [session]: ' + Key;
          Exit(False);
        end;
      end;
    end;
    Result := True;
  finally
    Seen.Free;
  end;
end;

function FFLoadSettingsFile(const APath: string; out ASettings: TFFAppSettings;
  out AErr: string): Boolean;
var
  Text: string;
begin
  AErr := '';
  if not FileExists(APath) then
  begin
    ASettings := FFDefaultSettings;
    Exit(True);
  end;
  try
    Text := TFile.ReadAllText(APath, TEncoding.UTF8);
  except
    on E: Exception do
    begin
      ASettings := FFDefaultSettings;
      AErr := 'cannot read ' + APath + ': ' + E.Message;
      Exit(False);
    end;
  end;
  { Skip a UTF-8 BOM if the file carries one. }
  if (Length(Text) >= 1) and (Text[1] = #$FEFF) then
    Delete(Text, 1, 1);
  Result := FFParseSettings(Text, ASettings, AErr);
end;

procedure FFSaveSettingsFile(const APath: string;
  const ASettings: TFFAppSettings; out AErr: string);
begin
  AErr := '';
  try
    TFile.WriteAllText(APath, FFFormatSettings(ASettings), TEncoding.UTF8);
  except
    on E: Exception do
      AErr := 'cannot write ' + APath + ': ' + E.Message;
  end;
end;

end.