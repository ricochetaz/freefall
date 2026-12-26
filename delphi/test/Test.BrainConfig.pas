unit Test.BrainConfig;

{ Pure tests for Freefall.UI.BrainConfig, all headless: the provider spec
  split/join (parity with config.py split_spec), the line-wise TOML edits
  that keep every untouched byte (comments, LF endings, section order), the
  base-URL precedence (env beats [base_urls] beats the built-in defaults),
  the URL safety check (parity with check_base_url, including the port
  bound and the never-echo-the-URL rule) and the /models answer parse
  (OpenAI data first, ollama models as the fallback). }

interface

uses
  DUnitX.TestFramework;

type
  [TestFixture]
  TBrainConfigTests = class
  public
    [Test]
    procedure SpecSplitMatchesPythonPartition;
    [Test]
    procedure SpecJoinInvertsSplit;
    [Test]
    procedure TomlQuoteRoundTripKeepsEscapes;
    [Test]
    procedure GetTopLevelReadsOnlyTopLevelKeys;
    [Test]
    procedure SetTopLevelRewritesInPlaceKeepingOtherBytes;
    [Test]
    procedure SetTopLevelInsertsBeforeFirstSectionHeader;
    [Test]
    procedure SetTopLevelAppendsWhenThereIsNoHeader;
    [Test]
    procedure SetTopLevelOnEmptyFileProducesOneLine;
    [Test]
    procedure GetBaseUrlReadsTheTableStrictly;
    [Test]
    procedure SetBaseUrlAddsTheWholeTableWhenAbsent;
    [Test]
    procedure SetBaseUrlRewritesAnExistingEntryInPlace;
    [Test]
    procedure SetBaseUrlInsertsInsideTheExistingTable;
    [Test]
    procedure BaseUrlEnvNameMatchesConfigPy;
    [Test]
    procedure ResolveBaseUrlEnvWinsAndTrimsSlashes;
    [Test]
    procedure DefaultBaseUrlsMatchConfigPy;
    [Test]
    procedure VendorBaseUrlPrecedenceIsEnvTableDefault;
    [Test]
    procedure VendorListHasDefaultsTableExtrasAndSpecVendorOnce;
    [Test]
    procedure ModelsUrlStripsTrailingSlashes;
    [Test]
    procedure LoopbackHostsMatchPythonIsLoopback;
    [Test]
    procedure CheckBaseUrlAcceptsHttpsWithLoopbackCleartext;
    [Test]
    procedure CheckBaseUrlRefusesRemoteCleartextUnlessFlagged;
    [Test]
    procedure CheckBaseUrlRefusesCredentialsAndMalformedUrls;
    [Test]
    procedure ModelsFromAnswerPrefersDataThenOllama;
    [Test]
    procedure ModelsFromAnswerRejectsMissingAndBrokenLists;
    [Test]
    procedure ModelsFromAnswerSkipsNonObjectAndEmptyIdEntries;
  end;

implementation

uses
  System.SysUtils, Freefall.UI.BrainConfig;

{ Does the vendor appear in the list (case-insensitive, like FFVendorList)? }
function HasVendor(const AVendors: TArray<string>; const AName: string): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := Low(AVendors) to High(AVendors) do
    if SameText(AVendors[I], AName) then
      Exit(True);
end;

{ ------- tests ------- }

procedure TBrainConfigTests.SpecSplitMatchesPythonPartition;
var
  Vendor, Model: string;
begin
  FFSpecSplit('openrouter:google/gemini-2.5-flash', Vendor, Model);
  Assert.IsTrue((Vendor = 'openrouter') and (Model = 'google/gemini-2.5-flash'),
    'plain split');
  FFSpecSplit(' Ollama : llama3 ', Vendor, Model);
  Assert.IsTrue((Vendor = 'ollama') and (Model = 'llama3'),
    'vendor trimmed and lowercased, model trimmed');
  FFSpecSplit('vendor', Vendor, Model);
  Assert.IsTrue((Vendor = 'vendor') and (Model = ''),
    'no separator: empty model');
  FFSpecSplit(':model', Vendor, Model);
  Assert.IsTrue((Vendor = '') and (Model = 'model'), 'empty vendor');
  FFSpecSplit('vendor:', Vendor, Model);
  Assert.IsTrue((Vendor = 'vendor') and (Model = ''), 'empty model side');
  FFSpecSplit('a:b:c', Vendor, Model);
  Assert.IsTrue((Vendor = 'a') and (Model = 'b:c'),
    'partition at the FIRST colon, rest kept as-is');
  FFSpecSplit('  OpenAI:gpt-4  ', Vendor, Model);
  Assert.IsTrue((Vendor = 'openai') and (Model = 'gpt-4'),
    'whitespace around both sides goes');
  FFSpecSplit('', Vendor, Model);
  Assert.IsTrue((Vendor = '') and (Model = ''), 'empty spec');
end;

procedure TBrainConfigTests.SpecJoinInvertsSplit;
var
  Vendor, Model: string;
begin
  Assert.IsTrue(FFSpecJoin('openrouter', 'google/gemini-2.5-flash') =
    'openrouter:google/gemini-2.5-flash', 'join builds vendor:model');
  Assert.IsTrue(FFSpecJoin('ollama', '') = 'ollama:',
    'empty model keeps the colon');
  FFSpecSplit('openai:gpt-4o', Vendor, Model);
  Assert.IsTrue(FFSpecJoin(Vendor, Model) = 'openai:gpt-4o',
    'split then join round-trips');
end;

procedure TBrainConfigTests.TomlQuoteRoundTripKeepsEscapes;
begin
  Assert.IsTrue(FFTomlQuote('a"b\c') = '"a\"b\\c"',
    'quotes and backslashes are escaped');
  Assert.IsTrue(FFTomlUnquote('"a\"b\\c"') = 'a"b\c',
    'unquote undoes the escapes');
  Assert.IsTrue(FFTomlUnquote(FFTomlQuote('https://x/v1')) = 'https://x/v1',
    'plain text round-trips');
  Assert.IsTrue(FFTomlUnquote(FFTomlQuote('')) = '', 'empty string round-trips');
  Assert.IsTrue(FFTomlUnquote('bare') = 'bare',
    'unquoted garbage passes through as-is');
  Assert.IsTrue(FFTomlUnquote('') = '', 'empty unquoted passes through');
end;

procedure TBrainConfigTests.GetTopLevelReadsOnlyTopLevelKeys;
const
  CLF = #10;
var
  Atlas, Value: string;
begin
  Atlas := '# lead comment' + CLF +
    'provider = "ollama:llama3"' + CLF +
    CLF +
    '[settings]' + CLF +
    'max_turns = 5' + CLF;
  Value := 'stale';
  Assert.IsTrue(FFGetTopLevel(Atlas, 'provider', Value), 'found');
  Assert.IsTrue(Value = 'ollama:llama3', 'value read back');
  Value := 'stale';
  Assert.IsFalse(FFGetTopLevel(Atlas, 'max_turns', Value),
    'keys below a section header are not top-level');
  Assert.IsTrue(Value = '', 'a miss leaves the out empty');
  Assert.IsFalse(FFGetTopLevel(Atlas, 'Provider', Value),
    'keys are case-sensitive');
  Assert.IsFalse(FFGetTopLevel('', 'provider', Value), 'empty file misses');
end;

procedure TBrainConfigTests.SetTopLevelRewritesInPlaceKeepingOtherBytes;
const
  CLF = #10;
var
  Src, Out, Value: string;
begin
  Src := '# lead comment' + CLF +
    'provider = "old:spec"' + CLF +
    CLF +
    '[settings]' + CLF +
    'max_turns = 5' + CLF;
  Out := FFSetTopLevel(Src, 'provider', 'new:spec');
  Assert.IsTrue(Out = '# lead comment' + CLF +
    'provider = "new:spec"' + CLF +
    CLF +
    '[settings]' + CLF +
    'max_turns = 5' + CLF,
    'only the provider line changed; every other byte survived');
  Value := '';
  Assert.IsTrue(FFGetTopLevel(Out, 'provider', Value) and (Value = 'new:spec'),
    'the rewrite reads back');
end;

procedure TBrainConfigTests.SetTopLevelInsertsBeforeFirstSectionHeader;
const
  CLF = #10;
var
  Src, Out: string;
begin
  Src := 'title = "x"' + CLF + CLF + '[settings]' + CLF + 'max_turns = 5' + CLF;
  Out := FFSetTopLevel(Src, 'provider', 'ollama');
  Assert.IsTrue(Out = 'title = "x"' + CLF + CLF +
    'provider = "ollama"' + CLF +
    '[settings]' + CLF + 'max_turns = 5' + CLF,
    'the new key lands directly above the first section header');
end;

procedure TBrainConfigTests.SetTopLevelAppendsWhenThereIsNoHeader;
const
  CLF = #10;
var
  Src, Out: string;
begin
  Src := 'title = "x"' + CLF;
  Out := FFSetTopLevel(Src, 'provider', 'ollama');
  Assert.IsTrue(Out = 'title = "x"' + CLF + 'provider = "ollama"' + CLF,
    'appended as the last line, before the trailing LF');
end;

procedure TBrainConfigTests.SetTopLevelOnEmptyFileProducesOneLine;
const
  CLF = #10;
var
  Out, Value: string;
begin
  Out := FFSetTopLevel('', 'provider', 'ollama');
  Assert.IsTrue(Out = 'provider = "ollama"' + CLF,
    'an empty file gets exactly the one key line');
  Assert.IsTrue(FFGetTopLevel(Out, 'provider', Value) and (Value = 'ollama'),
    'and the result reads back');
end;

procedure TBrainConfigTests.GetBaseUrlReadsTheTableStrictly;
const
  CLF = #10;
var
  Src, Url: string;
begin
  Src := 'provider = "x"' + CLF + CLF +
    '[base_urls]' + CLF +
    'ollama = "http://localhost:11434/v1"' + CLF + CLF +
    '[other]' + CLF +
    'ollama = "http://wrong"' + CLF;
  Url := 'stale';
  Assert.IsTrue(FFGetBaseUrl(Src, 'ollama', Url), 'found');
  Assert.IsTrue(Url = 'http://localhost:11434/v1',
    'the first table wins, later sections are not searched');
  Url := 'stale';
  Assert.IsFalse(FFGetBaseUrl(Src, 'nosuch', Url), 'missing vendor missed');
  Assert.IsTrue(Url = '', 'a miss leaves the out empty');
  Url := 'stale';
  Assert.IsFalse(FFGetBaseUrl('[other]' + CLF + 'ollama = "http://x"' + CLF,
    'ollama', Url), 'a key under another header is not the table');
  Assert.IsTrue(Url = '', 'the out stays empty');
  Url := 'stale';
  Assert.IsFalse(FFGetBaseUrl('', 'ollama', Url), 'no table at all missed');
  Assert.IsTrue(Url = '', 'the out stays empty');
end;

procedure TBrainConfigTests.SetBaseUrlAddsTheWholeTableWhenAbsent;
const
  CLF = #10;
var
  Src, Out, Url: string;
begin
  Src := '# config' + CLF + 'provider = "ollama"';
  Out := FFSetBaseUrl(Src, 'myvendor', 'http://127.0.0.1:9000/v1');
  Assert.IsTrue(Out = '# config' + CLF +
    'provider = "ollama"' + CLF +
    '[base_urls]' + CLF +
    'myvendor = "http://127.0.0.1:9000/v1"',
    'the table is appended after the whole file');
  Url := '';
  Assert.IsTrue(FFGetBaseUrl(Out, 'myvendor', Url), 'reads back');
  Assert.IsTrue(Url = 'http://127.0.0.1:9000/v1', 'with its URL');

  { A file ending in LF keeps that LF at the very end: the table goes above
    the trailing empty line. }
  Src := '# config' + CLF + 'provider = "ollama"' + CLF;
  Out := FFSetBaseUrl(Src, 'myvendor', 'http://x/v1');
  Assert.IsTrue(Out = '# config' + CLF +
    'provider = "ollama"' + CLF +
    '[base_urls]' + CLF +
    'myvendor = "http://x/v1"' + CLF,
    'the table lands above the trailing LF');
end;

procedure TBrainConfigTests.SetBaseUrlRewritesAnExistingEntryInPlace;
const
  CLF = #10;
var
  Src, Out, Url: string;
begin
  Src := '# c' + CLF +
    '[base_urls]' + CLF +
    'ollama = "http://a/v1"' + CLF +
    'lmstudio = "http://b/v1"' + CLF +
    '# trailing comment' + CLF;
  Out := FFSetBaseUrl(Src, 'ollama', 'http://new/v1');
  Assert.IsTrue(Out = '# c' + CLF +
    '[base_urls]' + CLF +
    'ollama = "http://new/v1"' + CLF +
    'lmstudio = "http://b/v1"' + CLF +
    '# trailing comment' + CLF,
    'only the vendor line changed');
  Url := '';
  Assert.IsTrue(FFGetBaseUrl(Out, 'ollama', Url) and (Url = 'http://new/v1'),
    'the new value reads back');
  Assert.IsTrue(FFGetBaseUrl(Out, 'lmstudio', Url) and (Url = 'http://b/v1'),
    'the other vendor is untouched');
end;

procedure TBrainConfigTests.SetBaseUrlInsertsInsideTheExistingTable;
const
  CLF = #10;
var
  Src, Out, Url: string;
begin
  Src := '[base_urls]' + CLF + 'ollama = "http://a/v1"' + CLF + CLF +
    '[other]' + CLF + 'x = 1' + CLF;
  Out := FFSetBaseUrl(Src, 'lmstudio', 'http://b/v1');
  Assert.IsTrue(Out = '[base_urls]' + CLF + 'ollama = "http://a/v1"' + CLF +
    CLF + 'lmstudio = "http://b/v1"' + CLF + '[other]' + CLF + 'x = 1' + CLF,
    'the new entry stays inside [base_urls], before the next header');
  Url := '';
  Assert.IsTrue(FFGetBaseUrl(Out, 'lmstudio', Url) and (Url = 'http://b/v1'),
    'inside the table, so it reads back');
end;

procedure TBrainConfigTests.BaseUrlEnvNameMatchesConfigPy;
begin
  Assert.IsTrue(FFBaseUrlEnvName('openai-compatible') =
    'FREEFALL_OPENAI_COMPATIBLE_BASE_URL', 'dashes become underscores');
  Assert.IsTrue(FFBaseUrlEnvName('ollama') = 'FREEFALL_OLLAMA_BASE_URL',
    'plain vendor');
  Assert.IsTrue(FFBaseUrlEnvName('OpenAI') = 'FREEFALL_OPENAI_BASE_URL',
    'uppercased like config.py vendor.upper()');
end;

procedure TBrainConfigTests.ResolveBaseUrlEnvWinsAndTrimsSlashes;
begin
  Assert.IsTrue(FFResolveBaseUrl('https://env/v1', 'https://file/v1') =
    'https://env/v1', 'the env value wins');
  Assert.IsTrue(FFResolveBaseUrl('', 'https://file/v1///') = 'https://file/v1',
    'trailing slashes go');
  Assert.IsTrue(FFResolveBaseUrl('https://env/v1//', 'https://file/v1') =
    'https://env/v1', 'the winner is the one trimmed');
  Assert.IsTrue(FFResolveBaseUrl('', '') = '', 'neither set');
end;

procedure TBrainConfigTests.DefaultBaseUrlsMatchConfigPy;
var
  Url: string;
begin
  Assert.IsTrue(FFDefaultBaseUrl('openai', Url) and
    (Url = 'https://api.openai.com/v1'), 'openai');
  Assert.IsTrue(FFDefaultBaseUrl('OLLAMA', Url) and
    (Url = 'http://localhost:11434/v1'), 'case-insensitive match');
  Assert.IsTrue(FFDefaultBaseUrl('vercel', Url) and
    (Url = 'https://ai-gateway.vercel.sh/v1'), 'vercel');
  Assert.IsTrue(FFDefaultBaseUrl('whisper-local', Url) and
    (Url = 'http://127.0.0.1:8178/v1'), 'whisper-local');
  Assert.IsTrue(FFDefaultBaseUrl('openai-compatible', Url) and
    (Url = 'http://localhost:8000/v1'), 'openai-compatible');
  Url := 'stale';
  Assert.IsFalse(FFDefaultBaseUrl('nosuchvendor', Url), 'unknown vendor');
  Assert.IsTrue(Url = '', 'and no URL comes out');
end;

procedure TBrainConfigTests.VendorBaseUrlPrecedenceIsEnvTableDefault;
const
  CLF = #10;
var
  Src, Url: string;
begin
  Src := '[base_urls]' + CLF + 'lmstudio = "http://myhost:1234/v1"' + CLF;
  Assert.IsTrue(FFVendorBaseUrl(Src, 'lmstudio', '', Url) and
    (Url = 'http://myhost:1234/v1'), 'the table beats the default');
  Assert.IsTrue(FFVendorBaseUrl(Src, 'lmstudio', 'http://env/v1/', Url) and
    (Url = 'http://env/v1'), 'the env beats the table, slashes trimmed');
  Assert.IsTrue(FFVendorBaseUrl(Src, 'openai', '', Url) and
    (Url = 'https://api.openai.com/v1'), 'nothing set: the default');
  Url := 'stale';
  Assert.IsFalse(FFVendorBaseUrl('', 'nosuchvendor', '', Url),
    'no env, no table, no default');
  Assert.IsTrue(Url = '', 'and no URL comes out');
end;

procedure TBrainConfigTests.VendorListHasDefaultsTableExtrasAndSpecVendorOnce;
const
  CLF = #10;
var
  Keys, Vendors: TArray<string>;
begin
  Keys := FFBaseUrlKeys('[base_urls]' + CLF +
    '# comment' + CLF +
    'foo = "http://a"' + CLF +
    'FOO = "http://b"' + CLF +
    'bar = "http://c"' + CLF);
  Assert.IsTrue(Length(Keys) = 2, 'comments skipped, case-insensitive dedupe');
  Assert.IsTrue((Keys[0] = 'foo') and (Keys[1] = 'bar'),
    'file order kept');
  Assert.IsTrue(Length(FFBaseUrlKeys('')) = 0, 'no table: no keys');

  Vendors := FFVendorList('', '');
  Assert.IsTrue(Length(Vendors) = 11, 'the defaults alone, no duplicates');
  Assert.IsTrue(HasVendor(Vendors, 'openrouter'), 'openrouter is there');

  Vendors := FFVendorList('[base_urls]' + CLF + 'extra = "http://x"' + CLF,
    'myvendor:m');
  Assert.IsTrue(Length(Vendors) = 13, 'defaults + the table extra + the spec vendor');
  Assert.IsTrue(HasVendor(Vendors, 'extra'), 'the table extra is offered');
  Assert.IsTrue(Vendors[High(Vendors)] = 'myvendor',
    'the spec vendor lands last');

  Vendors := FFVendorList('', 'ollama:llama3');
  Assert.IsTrue(Length(Vendors) = 11,
    'a spec vendor that is already a default does not duplicate');
end;

procedure TBrainConfigTests.ModelsUrlStripsTrailingSlashes;
begin
  Assert.IsTrue(FFModelsUrl('http://a/v1') = 'http://a/v1/models',
    'plain append');
  Assert.IsTrue(FFModelsUrl('http://a/v1///') = 'http://a/v1/models',
    'every trailing slash goes');
  Assert.IsTrue(FFModelsUrl(' http://a/v1 ') = 'http://a/v1/models',
    'whitespace trimmed first');
end;

procedure TBrainConfigTests.LoopbackHostsMatchPythonIsLoopback;
  procedure Check(const AHost: string; AExpected: Boolean);
  begin
    Assert.AreEqual(AExpected, FFIsLoopbackHost(AHost), AHost);
  end;
begin
  Check('localhost', True);
  Check('LocalHost', True);
  Check('localhost.', True);
  Check('[::1]', True);
  Check('::1', True);
  Check('127.0.0.1', True);
  Check('127.9.99.2', True);
  Check('::ffff:127.0.0.1', True);
  Check('::ffff:10.1.2.3', False);
  Check('example.com', False);
  Check('10.0.0.1', False);
  Check('192.168.1.5', False);
  Check('0.0.0.0', False);
  Check('', False);
  Check('1271.2.3.4', False);
  Check('127.1', False);
  Check('127.0.0.1.evil', False);
  Check('::2', False);
  Check('localhost.exfil.net', False);
  Check('127.0.256.1', False);
end;

procedure TBrainConfigTests.CheckBaseUrlAcceptsHttpsWithLoopbackCleartext;
var
  Err: string;
begin
  Assert.IsTrue(FFCheckBaseUrl('openai', 'https://api.openai.com/v1', False, Err),
    'https is fine');
  Assert.IsTrue(Err = '', 'no error text on success');
  Assert.IsTrue(FFCheckBaseUrl('ollama', 'http://localhost:11434/v1', False, Err),
    'cleartext to localhost is fine');
  Assert.IsTrue(FFCheckBaseUrl('ollama', 'http://127.0.0.1:11434/v1', False, Err),
    'cleartext to 127/8 is fine');
  Assert.IsTrue(FFCheckBaseUrl('ollama', 'http://[::1]:11434/v1', False, Err),
    'cleartext to ::1 is fine');
  Assert.IsTrue(FFCheckBaseUrl('x', 'HTTP://LOCALHOST:11434/v1', False, Err),
    'scheme and host are case-insensitive');
  Assert.IsTrue(FFCheckBaseUrl('x', 'https://[2001:db8::1]/v1', False, Err),
    'https to a remote IPv6 host is fine');
  Assert.IsTrue(FFCheckBaseUrl('x', 'https://host:65535/v1', False, Err),
    'the top legal port is fine');
end;

procedure TBrainConfigTests.CheckBaseUrlRefusesRemoteCleartextUnlessFlagged;
var
  Err: string;
begin
  Assert.IsFalse(FFCheckBaseUrl('vendor', 'http://example.com/v1', False, Err),
    'cleartext to a remote host is refused');
  Assert.IsTrue(Pos('cleartext', Err) > 0, 'the message says why');
  Assert.IsTrue(Pos('http://example.com/v1', Err) = 0,
    'the URL itself is never echoed');
  Assert.IsTrue(FFCheckBaseUrl('vendor', 'http://example.com/v1', True, Err),
    'with the env flag (AClearTextOk) it passes');
  Assert.IsTrue(Err = '', 'and says nothing');
end;

procedure TBrainConfigTests.CheckBaseUrlRefusesCredentialsAndMalformedUrls;
var
  Err: string;
begin
  Err := '';
  Assert.IsFalse(FFCheckBaseUrl('x', 'https://user:pass@api.openai.com/v1',
    False, Err), 'credentials are refused');
  Assert.IsTrue(Pos('credentials', Err) > 0, 'the message says why');
  Assert.IsTrue((Pos('user', Err) = 0) and (Pos('pass', Err) = 0),
    'the credentials themselves are never echoed');
  Assert.IsFalse(FFCheckBaseUrl('x', 'ftp://host/v1', False, Err),
    'a non-http scheme is refused');
  Assert.IsTrue(Pos('http:// or https://', Err) > 0, 'the message names the fix');
  Assert.IsFalse(FFCheckBaseUrl('x', 'host/v1', False, Err),
    'a scheme-less URL is refused');
  Assert.IsTrue(Pos('http:// or https://', Err) > 0, 'same message');
  Assert.IsFalse(FFCheckBaseUrl('x', 'https://', False, Err),
    'an empty host is refused');
  Assert.IsTrue(Pos('http:// or https://', Err) > 0, 'same message');
  Assert.IsFalse(FFCheckBaseUrl('x', 'https://api.openai.com:8x/v1', False, Err),
    'a non-digit port is refused');
  Assert.IsTrue(Pos('not a valid URL', Err) > 0, 'the message says invalid');
  Assert.IsFalse(FFCheckBaseUrl('x', 'https://api.openai.com:99999/v1', False, Err),
    'a port above 65535 is refused, like config.py parts.port');
  Assert.IsTrue(Pos('not a valid URL', Err) > 0, 'the message says invalid');
  Assert.IsFalse(FFCheckBaseUrl('x', 'https://[::1/v1', False, Err),
    'an unclosed bracket is refused');
  Assert.IsTrue(Pos('not a valid URL', Err) > 0, 'the message says invalid');
end;

procedure TBrainConfigTests.ModelsFromAnswerPrefersDataThenOllama;
var
  Models: TArray<string>;
  Err: string;
begin
  Assert.IsTrue(FFModelsFromAnswer(
    '{"data":[{"id":"gpt-4"},{"id":"gpt-3.5-turbo"}]}', Models, Err),
    'the OpenAI shape parses');
  Assert.IsTrue(Length(Models) = 2, 'two ids');
  Assert.IsTrue((Models[0] = 'gpt-4') and (Models[1] = 'gpt-3.5-turbo'),
    'in order');
  Assert.IsTrue(FFModelsFromAnswer(
    '{"models":[{"name":"llama3"},{"name":"mistral"}]}', Models, Err),
    'the ollama-native shape parses');
  Assert.IsTrue(Length(Models) = 2, 'two names');
  Assert.IsTrue((Models[0] = 'llama3') and (Models[1] = 'mistral'),
    'in order');
  Assert.IsTrue(FFModelsFromAnswer(
    '{"data":[{"id":"a"}],"models":[{"name":"b"}]}', Models, Err),
    'both shapes: data wins');
  Assert.IsTrue((Length(Models) = 1) and (Models[0] = 'a'), 'only the data id');
  Assert.IsTrue(FFModelsFromAnswer(
    '{"data":[],"models":[{"name":"b"}]}', Models, Err),
    'a present-but-empty data list is success');
  Assert.IsTrue(Length(Models) = 0, 'with no models');
  Assert.IsTrue(Err = '', 'and no error');
end;

procedure TBrainConfigTests.ModelsFromAnswerRejectsMissingAndBrokenLists;
var
  Models: TArray<string>;
  Err: string;
begin
  Assert.IsFalse(FFModelsFromAnswer('{"foo":1}', Models, Err),
    'neither list present');
  Assert.IsTrue((Pos('data', Err) > 0) and (Pos('models', Err) > 0),
    'the error names both shapes');
  Assert.IsFalse(FFModelsFromAnswer('not json', Models, Err),
    'garbage is not an object');
  Assert.IsTrue(Pos('JSON object', Err) > 0, 'the error says so');
  Assert.IsFalse(FFModelsFromAnswer('[]', Models, Err),
    'a JSON array at top level is refused');
  Assert.IsTrue(Pos('JSON object', Err) > 0, 'the error says so');
end;

procedure TBrainConfigTests.ModelsFromAnswerSkipsNonObjectAndEmptyIdEntries;
var
  Models: TArray<string>;
  Err: string;
begin
  Assert.IsTrue(FFModelsFromAnswer(
    '{"data":["plain",7,{"id":"kept"},null,{"other":"x"}]}', Models, Err),
    'non-object and shapeless entries are skipped, not fatal');
  Assert.IsTrue((Length(Models) = 1) and (Models[0] = 'kept'),
    'only the shaped entry survives');
  Assert.IsTrue(FFModelsFromAnswer('{"data":[{"model":"no id here"}]}',
    Models, Err), 'entries without an id still leave success');
  Assert.IsTrue(Length(Models) = 0, 'with no models');
  Assert.IsTrue(FFModelsFromAnswer('{"data":[{"id":""}]}', Models, Err),
    'an empty id is skipped');
  Assert.IsTrue(Length(Models) = 0, 'yielding nothing');
end;

end.