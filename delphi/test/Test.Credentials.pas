unit Test.Credentials;

{ Credential naming (target name, key environment names, mirroring
  src/freefall/config.py key_envs) and the store contract on a fake store.
  The CredMan store itself is Win32-only and is checked live, not in the
  suite. }

interface

uses
  DUnitX.TestFramework;

type
  [TestFixture]
  TCredentialTests = class
  public
    [Test]
    procedure TargetNameIsFreefallSlashProviderLowerCased;
    [Test]
    procedure ProvidersMapToTheirKeyEnvironmentNames;
    [Test]
    procedure FakeStoreRoundTripsKeys;
    [Test]
    procedure FakeStoreLoadMissingFailsWithAReason;
    [Test]
    procedure FakeStoreDeleteIsIdempotent;
  end;

implementation

uses
  System.Classes, System.Generics.Collections, Freefall.UI.Credentials;

type
  { A store seam for tests: plain dictionary, nothing else. It mirrors the
    CredMan contract the fake promises: loading a missing key fails with a
    reason, deleting a missing one succeeds. }
  TFakeCredStore = class(TInterfacedObject, IFFCredentialStore)
  strict private
    FKeys: TDictionary<string, string>;
  public
    constructor Create;
    destructor Destroy; override;
    function LoadKey(const AProvider: string; out AKey: string;
      out AErr: string): Boolean;
    function SaveKey(const AProvider: string; const AKey: string;
      out AErr: string): Boolean;
    function DeleteKey(const AProvider: string; out AErr: string): Boolean;
  end;

constructor TFakeCredStore.Create;
begin
  inherited Create;
  FKeys := TDictionary<string, string>.Create;
end;

destructor TFakeCredStore.Destroy;
begin
  FKeys.Free;
  inherited Destroy;
end;

function TFakeCredStore.LoadKey(const AProvider: string; out AKey: string;
  out AErr: string): Boolean;
begin
  AKey := '';
  AErr := '';
  if not FKeys.TryGetValue(FFCredentialTarget(AProvider), AKey) then
  begin
    AKey := '';
    AErr := 'no key stored for ' + AProvider;
    Exit(False);
  end;
  Result := True;
end;

function TFakeCredStore.SaveKey(const AProvider: string;
  const AKey: string; out AErr: string): Boolean;
var
  Tgt: string;
begin
  AErr := '';
  Tgt := FFCredentialTarget(AProvider);
  if FKeys.ContainsKey(Tgt) then
    FKeys.Items[Tgt] := AKey
  else
    FKeys.Add(Tgt, AKey);
  Result := True;
end;

function TFakeCredStore.DeleteKey(const AProvider: string;
  out AErr: string): Boolean;
var
  Tgt: string;
begin
  AErr := '';
  Tgt := FFCredentialTarget(AProvider);
  if FKeys.ContainsKey(Tgt) then
    FKeys.Remove(Tgt);
  Result := True;
end;

procedure TCredentialTests.TargetNameIsFreefallSlashProviderLowerCased;
begin
  Assert.IsTrue(FFCredentialTarget('Anthropic') = 'Freefall/anthropic',
    'lower-cased provider');
  Assert.IsTrue(FFCredentialTarget(' openai ') = 'Freefall/openai',
    'trimmed provider');
  Assert.IsTrue(FFCredentialTarget('fake') = 'Freefall/fake',
    'fake provider gets its own target');
end;

procedure TCredentialTests.ProvidersMapToTheirKeyEnvironmentNames;
begin
  Assert.IsTrue(FFProviderApiKeyEnv('openai') = 'OPENAI_API_KEY', 'openai');
  Assert.IsTrue(FFProviderApiKeyEnv('anthropic') = 'ANTHROPIC_API_KEY',
    'anthropic');
  Assert.IsTrue(FFProviderApiKeyEnv('gemini') = 'GEMINI_API_KEY', 'gemini');
  Assert.IsTrue(FFProviderApiKeyEnv('openrouter') = 'OPENROUTER_API_KEY',
    'openrouter');
  Assert.IsTrue(FFProviderApiKeyEnv('deepseek') = 'DEEPSEEK_API_KEY',
    'deepseek');
  Assert.IsTrue(FFProviderApiKeyEnv('vercel') = 'AI_GATEWAY_API_KEY',
    'vercel');
  Assert.IsTrue(
    FFProviderApiKeyEnv('openai-compatible') = 'OPENAI_COMPATIBLE_API_KEY',
    'openai-compatible');
  Assert.IsTrue(FFProviderApiKeyEnv('fake') = '', 'fake needs no key');
  Assert.IsTrue(FFProviderApiKeyEnv('some-unknown-vendor') = '',
    'unknown vendor has no env name');
end;

procedure TCredentialTests.FakeStoreRoundTripsKeys;
var
  Store: IFFCredentialStore;
  Key, Err: string;
begin
  Store := TFakeCredStore.Create;
  Assert.IsTrue(Store.SaveKey('anthropic', 'sk-ant-first', Err), Err);
  Assert.IsTrue(Store.LoadKey('anthropic', Key, Err), Err);
  Assert.IsTrue(Key = 'sk-ant-first', 'first key');

  { Saving again replaces. }
  Assert.IsTrue(Store.SaveKey('anthropic', 'sk-ant-second', Err), Err);
  Assert.IsTrue(Store.LoadKey('anthropic', Key, Err), Err);
  Assert.IsTrue(Key = 'sk-ant-second', 'replaced key');
end;

procedure TCredentialTests.FakeStoreLoadMissingFailsWithAReason;
var
  Store: IFFCredentialStore;
  Key, Err: string;
begin
  Store := TFakeCredStore.Create;
  Assert.IsTrue(not Store.LoadKey('openai', Key, Err), 'no key yet');
  Assert.IsTrue(Key = '', 'no key leaks out');
  Assert.IsTrue(Err <> '', 'the reason is told');
end;

procedure TCredentialTests.FakeStoreDeleteIsIdempotent;
var
  Store: IFFCredentialStore;
  Key, Err: string;
begin
  Store := TFakeCredStore.Create;
  Assert.IsTrue(Store.SaveKey('deepseek', 'sk-deep', Err), Err);
  Assert.IsTrue(Store.DeleteKey('deepseek', Err), Err);
  { Deleting again - nothing there - still succeeds, like CredDeleteW on a
    missing target treated as gone. }
  Assert.IsTrue(Store.DeleteKey('deepseek', Err), 'deleting again is fine');
  Assert.IsTrue(not Store.LoadKey('deepseek', Key, Err), 'gone after delete');
end;

end.