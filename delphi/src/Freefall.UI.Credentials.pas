unit Freefall.UI.Credentials;

{ API keys through Windows Credential Manager: one generic credential per
  provider, target Freefall/<provider>, username = the environment variable
  the brain reads that key from. The brain only ever gets keys as process
  environment variables (brain.rs parity) - never on disk, never in
  settings.ini. The store is the IFFCredentialStore seam so tests and the
  fake paths never touch the real credential store. }

interface

uses
  System.SysUtils, Winapi.Windows, Winapi.WinCred;

const
  { Credential target prefix: Freefall/<provider>. }
  FFCredPrefix = 'Freefall';

{ The credential target name for a provider: 'Freefall/' + the provider,
  lower-cased and trimmed so the name stays stable whatever case the user
  picked in the UI. }
function FFCredentialTarget(const AProvider: string): string;

{ The environment variable a provider's key rides on in the brain process,
  mirroring src/freefall/config.py key_envs. Empty when a provider needs no
  key ('fake') or is unknown to the table. }
function FFProviderApiKeyEnv(const AProvider: string): string;

type
  { One place that loads, saves and deletes provider API keys. }
  IFFCredentialStore = interface
    ['{4B7F2C9D-1E63-4A88-B2F0-9C51D7E3A604}']
    { Load the stored key for the provider; False with AErr on any failure,
      including "no key stored yet" (AErr says so). }
    function LoadKey(const AProvider: string; out AKey: string;
      out AErr: string): Boolean;
    { Store the key for the provider, replacing any previous one. An empty
      AKey clears the stored blob. }
    function SaveKey(const AProvider: string; const AKey: string;
      out AErr: string): Boolean;
    { Remove the stored key. Removing when nothing is stored succeeds. }
    function DeleteKey(const AProvider: string; out AErr: string): Boolean;
  end;

  { Lives in the Windows Credential Manager (advapi32 cred APIs, UCRED
    declarations from Winapi.WinCred). }
  TFFCredManStore = class(TInterfacedObject, IFFCredentialStore)
  public
    function LoadKey(const AProvider: string; out AKey: string;
      out AErr: string): Boolean;
    function SaveKey(const AProvider: string; const AKey: string;
      out AErr: string): Boolean;
    function DeleteKey(const AProvider: string; out AErr: string): Boolean;
  end;

implementation

function FFCredentialTarget(const AProvider: string): string;
begin
  Result := FFCredPrefix + '/' + LowerCase(Trim(AProvider));
end;

function FFProviderApiKeyEnv(const AProvider: string): string;
begin
  if SameText(AProvider, 'openai') then
    Result := 'OPENAI_API_KEY'
  else if SameText(AProvider, 'anthropic') then
    Result := 'ANTHROPIC_API_KEY'
  else if SameText(AProvider, 'gemini') then
    Result := 'GEMINI_API_KEY'
  else if SameText(AProvider, 'openrouter') then
    Result := 'OPENROUTER_API_KEY'
  else if SameText(AProvider, 'deepseek') then
    Result := 'DEEPSEEK_API_KEY'
  else if SameText(AProvider, 'vercel') then
    Result := 'AI_GATEWAY_API_KEY'
  else if SameText(AProvider, 'openai-compatible') then
    Result := 'OPENAI_COMPATIBLE_API_KEY'
  else
    Result := '';
end;

function TFFCredManStore.LoadKey(const AProvider: string;
  out AKey: string; out AErr: string): Boolean;
var
  Cred: PCREDENTIALW;
begin
  AKey := '';
  AErr := '';
  Cred := nil;
  if not CredReadW(PWideChar(FFCredentialTarget(AProvider)),
      CRED_TYPE_GENERIC, 0, Cred) then
  begin
    AErr := SysErrorMessage(GetLastError);
    Exit(False);
  end;
  try
    if (Cred.CredentialBlob <> nil) and
      ((Cred.CredentialBlobSize and 1) = 0) then
      SetString(AKey, PWideChar(Cred.CredentialBlob),
        Cred.CredentialBlobSize div 2);
    Result := True;
  finally
    CredFree(Cred);
  end;
end;

function TFFCredManStore.SaveKey(const AProvider: string;
  const AKey: string; out AErr: string): Boolean;
var
  Target, User: string;
  Cred: CREDENTIALW;
  Blob: PByte;
begin
  AErr := '';
  Target := FFCredentialTarget(AProvider);
  User := FFProviderApiKeyEnv(AProvider);
  if User = '' then
    User := 'api-key';
  FillChar(Cred, SizeOf(Cred), 0);
  Cred.&Type := CRED_TYPE_GENERIC;
  Cred.TargetName := PWideChar(Target);
  Cred.UserName := PWideChar(User);
  Cred.Persist := CRED_PERSIST_ENTERPRISE;
  if AKey <> '' then
  begin
    GetMem(Blob, Length(AKey) * SizeOf(WideChar));
    try
      Move(AKey[1], Blob^, Length(AKey) * SizeOf(WideChar));
      Cred.CredentialBlob := Blob;
      Cred.CredentialBlobSize := Length(AKey) * SizeOf(WideChar);
      Result := CredWriteW(@Cred, 0);
    finally
      FreeMem(Blob);
    end;
  end
  else
  begin
    { An empty key clears the blob but keeps the credential. }
    Result := CredWriteW(@Cred, 0);
  end;
  if not Result then
    AErr := SysErrorMessage(GetLastError);
end;

function TFFCredManStore.DeleteKey(const AProvider: string;
  out AErr: string): Boolean;
begin
  AErr := '';
  if not CredDeleteW(PWideChar(FFCredentialTarget(AProvider)),
      CRED_TYPE_GENERIC, 0) then
  begin
    { ERROR_NOT_FOUND = 1168; missing target means already gone. }
    if GetLastError = DWORD(1168) then
      Exit(True);
    AErr := SysErrorMessage(GetLastError);
    Exit(False);
  end;
  Result := True;
end;

end.