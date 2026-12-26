unit Freefall.UI.BrainConfig;

{ Which brain runs inside the GUI: the provider spec in config.toml and the
  vendor base URLs behind it.

  The single source of truth for the chosen provider stays %USERPROFILE%\.
  config\freefall\config.toml (parity with config.py CONFIG_PATHS[0]); the
  GUI settings.ini never holds this data (its parser rejects unknown keys).
  Split for testability, same as the rest of stage 6:
  - Pure surface (no Win32, no disk): the spec split/join (parity with
    config.py split_spec), the TOML edits over the file text ('provider' as
    a top-level key, the [base_urls] table), the base-URL resolution (the
    FREEFALL_<V>_BASE_URL env beat, parity with base_url_unchecked), the
    URL safety check (parity with check_base_url) and the /models JSON.
  - Live surface: the config.toml read/write (bytes preserved: LF, no BOM,
    comments kept, untouched lines never rewritten) and the HTTP GET of
    <base-url>/models over classic WinHTTP (same call pattern as
    Freefall.Transport.WinHttp, minus the WebSocket half).

  Parity notes vs config.py:
  - split_spec partitions at the first ':', lowercases/trims the vendor and
    trims the model; no separator means an empty model.
  - base_url_unchecked takes the env value first, else the [base_urls]
    table entry, and drops trailing slashes from whichever won.
  - check_base_url accepts http/https with a host, refuses credentials and
    cleartext http to a non-loopback host unless
    FREEFALL_ALLOW_CLEARTEXT_BASE_URL=1; the message never echoes the URL.
  - The /models answer is OpenAI-style (the data array lists objects, each
    with an id); the native ollama shape (the models array, each with a
    name) is the fallback.
}

interface

uses
  System.SysUtils;

{ Split a provider spec ("openrouter:google/gemini") exactly like
  config.py split_spec. AVendor is trimmed and lowercased; AModel is the
  rest trimmed; a spec without ':' yields an empty model. }
procedure FFSpecSplit(const ASpec: string; out AVendor, AModel: string);

{ The inverse: the spec string as it goes into config.toml. }
function FFSpecJoin(const AVendor, AModel: string): string;

{ Quote text as a TOML basic string (escape '\' and '"'), wrapped in '"'. }
function FFTomlQuote(const AText: string): string;

{ Read a TOML basic string back: strip the quotes, undo the escapes this
  unit writes (pass-through for anything else). }
function FFTomlUnquote(const AValue: string): string;

{ The value of a top-level key ("provider"), '' and False when absent.
  Top-level means before the first [section] header. }
function FFGetTopLevel(const AToml: string; const AKey: string;
  out AValue: string): Boolean;

{ Set or replace a top-level key, keeping every other byte of the text:
  an existing line is rewritten in place; a new line goes before the first
  [section] header, or at the end when the file has no headers. AValue is
  raw text and gets quoted. }
function FFSetTopLevel(const AToml, AKey, AValue: string): string;

{ The string value of AVendor inside the [base_urls] table; '' and False
  when neither the table nor the entry exists. }
function FFGetBaseUrl(const AToml, AVendor: string; out AUrl: string): Boolean;

{ Set or replace one [base_urls] entry: rewrite the vendor's line when it
  exists, append it inside the table (before the next header) when the
  table exists, or add the whole table at the end otherwise. }
function FFSetBaseUrl(const AToml, AVendor, AUrl: string): string;

{ The env name that overrides a vendor's base URL: upper, '-' becomes '_'
  ("openai-compatible" -> "FREEFALL_OPENAI_COMPATIBLE_BASE_URL"). }
function FFBaseUrlEnvName(const AVendor: string): string;

{ Resolve a vendor's base URL the way Config.base_url_unchecked does: the
  env value wins when non-empty, else the file value; trailing '/' dropped.
  '' when neither is set. }
function FFResolveBaseUrl(const AEnvValue, AFileValue: string): string;

{ The default base URL of a vendor, parity with config.py DEFAULT_BASE_URLS;
  the vendor match is case-insensitive. False when it is not a default. }
function FFDefaultBaseUrl(const AVendor: string; out AUrl: string): Boolean;

{ The extra vendors the [base_urls] table defines, in file order. }
function FFBaseUrlKeys(const AToml: string): TArray<string>;

{ Every vendor the picker should offer: the defaults, the table's extras and
  the vendor of the current spec, lowercased and deduplicated. }
function FFVendorList(const AToml, ASpec: string): TArray<string>;

{ The base URL a vendor resolves to: the env value first, then the
  [base_urls] table, then the default (the defaults preload the table in
  config.py). Trailing '/' stripped; '' and False when nothing is set. }
function FFVendorBaseUrl(const AToml, AVendor, AEnvValue: string;
  out AUrl: string): Boolean;

{ The /models endpoint for a base URL (trailing slashes dropped, '/models'
  appended). }
function FFModelsUrl(const ABaseUrl: string): string;

{ Loopback like config.py _is_loopback: 'localhost', '[::1]', any 127/8
  IPv4 name or address, '::1' and its ::ffff:127/8 mapped form. }
function FFIsLoopbackHost(const AHost: string): Boolean;

{ The safety check of a base URL (parity with check_base_url): http or
  https scheme, a host present, no credentials, and cleartext http only to
  a loopback host unless AClearTextOk. AErr never echoes the URL (it may
  hold a credential); it names the vendor instead. }
function FFCheckBaseUrl(const AVendor, ABaseUrl: string; AClearTextOk: Boolean;
  out AErr: string): Boolean;

{ The model ids of a /models answer: OpenAI "data"[].id first, the native
  ollama "models"[].name shape as the fallback. A present-but-empty list is
  success with no models; a missing or malformed one is False with AErr.
  Non-object entries are skipped, never fatal. }
function FFModelsFromAnswer(const AText: string; out AModels: TArray<string>;
  out AErr: string): Boolean;

{ %USERPROFILE%\.config\freefall\config.toml (parity with CONFIG_PATHS[0]). }
function FFConfigTomlPath: string;

{ The config file as text. A missing file is not an error: AText comes back
  '' (nothing chosen yet). False only when the read failed; AErr says why. }
function FFLoadConfigToml(out AText: string; out AErr: string): Boolean;

{ Back the text to the config file (creating the folder when needed). Bytes
  only: no BOM is prepended, no line ending is touched. False with AErr on
  a failed write. }
function FFSaveConfigToml(const AText: string; out AErr: string): Boolean;

{ The provider spec the config chooses ('' when unset). Same error rules
  as FFLoadConfigToml. }
function FFLoadProvider(out ASpec: string; out AErr: string): Boolean;

{ One HTTP round trip to <ABaseUrl>/models and the parse of the answer.
  False with a readable AErr on a bad URL, a non-200 answer, a WinHTTP
  failure (12002 becomes a timeout message) or a malformed answer. }
function FFLoadVendorModels(const ABaseUrl: string; out AModels: TArray<string>;
  out AErr: string): Boolean;

implementation

uses
  System.Classes, System.Generics.Collections, System.IOUtils, System.Json,
  Winapi.Windows, Winapi.WinHTTP, Freefall.Protocol.Json;

const
  FF_HTTP_AGENT = 'Freefall-Delphi/0.1';
  FF_ERR_TIMEOUT = 12002; { ERROR_WINHTTP_TIMEOUT }
  FF_QUERY_STATUS_CODE = 19; { WINHTTP_QUERY_STATUS_CODE }
  FF_QUERY_FLAG_NUMBER = $20000000;
  FF_MAX_MODELS_BYTES = 8 * 1024 * 1024;

{ ---- pure: spec split/join ---- }

procedure FFSpecSplit(const ASpec: string; out AVendor, AModel: string);
var
  Colon: Integer;
begin
  Colon := Pos(':', ASpec);
  if Colon = 0 then
  begin
    AVendor := Trim(ASpec).ToLower;
    AModel := '';
  end
  else
  begin
    AVendor := Trim(Copy(ASpec, 1, Colon - 1)).ToLower;
    AModel := Trim(Copy(ASpec, Colon + 1, MaxInt));
  end;
end;

function FFSpecJoin(const AVendor, AModel: string): string;
begin
  Result := AVendor + ':' + AModel;
end;

{ ---- pure: TOML strings ---- }

function FFTomlQuote(const AText: string): string;
var
  I: Integer;
begin
  Result := '"';
  for I := 1 to Length(AText) do
    if CharInSet(AText[I], ['\', '"']) then
      Result := Result + '\' + AText[I]
    else
      Result := Result + AText[I];
  Result := Result + '"';
end;

function FFTomlUnquote(const AValue: string): string;
var
  I: Integer;
  Ch: Char;
begin
  Result := Trim(AValue);
  if (Length(Result) < 2) or (Result[1] <> '"') then
    Exit;
  { Rebuild the interior: drop the quotes, undo the escapes this unit
    writes. Unclosed quotes end the string at the end of the value. }
  SetLength(Result, 0);
  I := 2;
  while I <= Length(AValue) do
  begin
    Ch := AValue[I];
    if (Ch = '\') and (I < Length(AValue)) and
      CharInSet(AValue[I + 1], ['\', '"']) then
    begin
      Result := Result + AValue[I + 1];
      Inc(I, 2);
    end
    else if Ch = '"' then
      Exit
    else
    begin
      Result := Result + Ch;
      Inc(I);
    end;
  end;
end;

{ ---- pure: TOML line helpers (the file is read line-wise, rejoined with
       LF; untouched lines keep their bytes) ---- }

function FFSplitLines(const S: string): TArray<string>;
var
  Start, I: Integer;
begin
  SetLength(Result, 0);
  Start := 1;
  I := 1;
  while I <= Length(S) do
    if S[I] = #10 then
    begin
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := Copy(S, Start, I - Start);
      Start := I + 1;
      Inc(I);
    end
    else
      Inc(I);
  SetLength(Result, Length(Result) + 1);
  Result[High(Result)] := Copy(S, Start, Length(S) - Start + 1);
end;

function FFJoinLines(const Lines: TArray<string>): string;
var
  I: Integer;
begin
  Result := '';
  for I := Low(Lines) to High(Lines) do
  begin
    if I > Low(Lines) then
      Result := Result + #10;
    Result := Result + Lines[I];
  end;
end;

function FFIsSectionHeader(const ALine: string): Boolean;
var
  S: string;
begin
  S := Trim(ALine);
  Result := (Length(S) >= 2) and (S[1] = '[') and (S[Length(S)] = ']');
end;

{ The key of a "key = value" line, '' when the line is not one. }
function FFTomlKeyOf(const ALine: string): string;
var
  S: string;
  Eq: Integer;
begin
  Result := '';
  S := Trim(ALine);
  Eq := Pos('=', S);
  if Eq > 1 then
    Result := Trim(Copy(S, 1, Eq - 1));
end;

{ The raw value part of a "key = value" line (everything after '=', trimmed
  on both sides; comments are the caller's business). }
function FFTomlValueOf(const ALine: string): string;
var
  Eq: Integer;
begin
  Eq := Pos('=', Trim(ALine));
  Result := '';
  if Eq > 0 then
    Result := Trim(Copy(ALine, Eq + 1, MaxInt));
end;

{ Find a top-level line for AKey; -1 when absent. Stops at the first section
  header: keys below it belong to that section. }
function FFTopLevelIndexOf(const Lines: TArray<string>;
  const AKey: string): Integer;
var
  I: Integer;
begin
  Result := -1;
  for I := Low(Lines) to High(Lines) do
  begin
    if FFIsSectionHeader(Lines[I]) then
      Exit;
    if FFTomlKeyOf(Lines[I]) = AKey then
      Exit(I);
  end;
end;

function FFGetTopLevel(const AToml: string; const AKey: string;
  out AValue: string): Boolean;
var
  Lines: TArray<string>;
  Idx: Integer;
begin
  AValue := '';
  Result := False;
  if AToml = '' then
    Exit;
  Lines := FFSplitLines(AToml);
  Idx := FFTopLevelIndexOf(Lines, AKey);
  if Idx < 0 then
    Exit;
  AValue := FFTomlUnquote(FFTomlValueOf(Lines[Idx]));
  Result := True;
end;

function FFSetTopLevel(const AToml, AKey, AValue: string): string;
var
  Lines: TArray<string>;
  Idx, InsertAt: Integer;
begin
  Lines := FFSplitLines(AToml);
  Idx := FFTopLevelIndexOf(Lines, AKey);
  if Idx >= 0 then
  begin
    Lines[Idx] := AKey + ' = ' + FFTomlQuote(AValue);
    Exit(FFJoinLines(Lines));
  end;
  { Insert before the first section header. The split always ends with one
    final element (possibly empty), so "before the header" is exact. }
  InsertAt := -1;
  for Idx := Low(Lines) to High(Lines) do
    if FFIsSectionHeader(Lines[Idx]) then
    begin
      InsertAt := Idx;
      Break;
    end;
  if InsertAt < 0 then
  begin
    { No header: append at the end, before a trailing empty line if any. }
    InsertAt := High(Lines) + 1;
    if (High(Lines) >= Low(Lines)) and (Lines[High(Lines)] = '') then
      InsertAt := High(Lines);
  end;
  SetLength(Lines, Length(Lines) + 1);
  for Idx := High(Lines) downto InsertAt + 1 do
    Lines[Idx] := Lines[Idx - 1];
  Lines[InsertAt] := AKey + ' = ' + FFTomlQuote(AValue);
  Result := FFJoinLines(Lines);
end;

{ Locate the [base_urls] header strictly (Trim only); -1 when absent. }
function FFBaseUrlsIndex(const Lines: TArray<string>): Integer;
var
  I: Integer;
begin
  Result := -1;
  for I := Low(Lines) to High(Lines) do
    if Trim(Lines[I]) = '[base_urls]' then
      Exit(I);
end;

{ The next section header strictly after FromIdx; High+1 when none follows.
  Insert position: before a trailing empty line (a file ending with LF), so
  appends land above it, not below it. }
function FFNextHeaderAfter(const Lines: TArray<string>;
  FromIdx: Integer): Integer;
var
  I: Integer;
begin
  for I := FromIdx + 1 to High(Lines) do
    if FFIsSectionHeader(Lines[I]) then
      Exit(I);
  Result := High(Lines) + 1;
  if (High(Lines) > FromIdx) and (Lines[High(Lines)] = '') then
    Result := High(Lines);
end;

function FFGetBaseUrl(const AToml, AVendor: string; out AUrl: string): Boolean;
var
  Lines: TArray<string>;
  Start, Stop, I: Integer;
begin
  AUrl := '';
  Result := False;
  if AToml = '' then
    Exit;
  Lines := FFSplitLines(AToml);
  Start := FFBaseUrlsIndex(Lines);
  if Start < 0 then
    Exit;
  Stop := FFNextHeaderAfter(Lines, Start);
  for I := Start + 1 to Stop - 1 do
    if FFTomlKeyOf(Lines[I]) = AVendor then
    begin
      AUrl := FFTomlUnquote(FFTomlValueOf(Lines[I]));
      Exit(True);
    end;
end;

function FFSetBaseUrl(const AToml, AVendor, AUrl: string): string;
var
  Lines: TArray<string>;
  Start, I, InsertAt: Integer;
begin
  Lines := FFSplitLines(AToml);
  Start := FFBaseUrlsIndex(Lines);
  if Start < 0 then
  begin
    { No table yet: append it at the end of the file. }
    InsertAt := High(Lines) + 1;
    if (High(Lines) >= Low(Lines)) and (Lines[High(Lines)] = '') then
      InsertAt := High(Lines);
    SetLength(Lines, Length(Lines) + 2);
    for I := High(Lines) downto InsertAt + 1 do
      Lines[I] := Lines[I - 1];
    Lines[InsertAt] := '[base_urls]';
    Lines[InsertAt + 1] := AVendor + ' = ' + FFTomlQuote(AUrl);
    Exit(FFJoinLines(Lines));
  end;
  { Table exists: rewrite the vendor's line, or insert inside the table. }
  for I := Start + 1 to FFNextHeaderAfter(Lines, Start) - 1 do
    if FFTomlKeyOf(Lines[I]) = AVendor then
    begin
      Lines[I] := AVendor + ' = ' + FFTomlQuote(AUrl);
      Exit(FFJoinLines(Lines));
    end;
  InsertAt := FFNextHeaderAfter(Lines, Start);
  SetLength(Lines, Length(Lines) + 1);
  for I := High(Lines) downto InsertAt + 1 do
    Lines[I] := Lines[I - 1];
  Lines[InsertAt] := AVendor + ' = ' + FFTomlQuote(AUrl);
  Result := FFJoinLines(Lines);
end;

{ ---- pure: base URL resolution and check ---- }

function FFBaseUrlEnvName(const AVendor: string): string;
var
  I: Integer;
begin
  Result := 'FREEFALL_';
  for I := 1 to Length(AVendor) do
    if AVendor[I] = '-' then
      Result := Result + '_'
    else
      Result := Result + AVendor[I];
  Result := Result + '_BASE_URL';
  Result := Result.ToUpper;
end;

function FFResolveBaseUrl(const AEnvValue, AFileValue: string): string;
begin
  { Parity with base_url_unchecked: the env value or the table value, the
    winner's trailing slashes stripped. }
  if AEnvValue <> '' then
    Result := AEnvValue
  else
    Result := AFileValue;
  while (Length(Result) > 0) and (Result[Length(Result)] = '/') do
    Delete(Result, Length(Result), 1);
end;

{ Parity with config.py DEFAULT_BASE_URLS: what a vendor resolves to when
  neither the env nor the [base_urls] table names it. }
const
  FFDefaultVendors: array[0..10] of string = (
    'openai', 'anthropic', 'gemini', 'openrouter', 'deepseek', 'vercel',
    'ollama', 'lmstudio', 'vllm', 'openai-compatible', 'whisper-local');
  FFDefaultBaseUrls: array[0..10] of string = (
    'https://api.openai.com/v1', 'https://api.anthropic.com/v1',
    'https://generativelanguage.googleapis.com/v1beta',
    'https://openrouter.ai/api/v1', 'https://api.deepseek.com',
    'https://ai-gateway.vercel.sh/v1', 'http://localhost:11434/v1',
    'http://localhost:1234/v1', 'http://localhost:8000/v1',
    'http://localhost:8000/v1', 'http://127.0.0.1:8178/v1');

function FFDefaultBaseUrl(const AVendor: string; out AUrl: string): Boolean;
var
  I: Integer;
begin
  AUrl := '';
  Result := False;
  for I := Low(FFDefaultVendors) to High(FFDefaultVendors) do
    if SameText(FFDefaultVendors[I], AVendor) then
    begin
      AUrl := FFDefaultBaseUrls[I];
      Exit(True);
    end;
end;

function FFVendorBaseUrl(const AToml, AVendor, AEnvValue: string;
  out AUrl: string): Boolean;
var
  FileValue: string;
begin
  { Precedence: env value, then the table, then the built-in default; the
    winner's trailing slashes go (FFResolveBaseUrl). A '' AUrl plus False
    means nothing is set for this vendor. }
  AUrl := FFResolveBaseUrl(AEnvValue, '');
  if AUrl <> '' then
    Exit(True);
  if FFGetBaseUrl(ATOML, AVendor, FileValue) and (FileValue <> '') then
  begin
    AUrl := FFResolveBaseUrl('', FileValue);
    Exit(AUrl <> '');
  end;
  Exit(FFDefaultBaseUrl(AVendor, AUrl));
end;

function FFBaseUrlKeys(const AToml: string): TArray<string>;
var
  Lines: TArray<string>;
  Start, Stop, I: Integer;
  Key: string;
  Dup: Boolean;
  J: Integer;
begin
  SetLength(Result, 0);
  if AToml = '' then
    Exit;
  Lines := FFSplitLines(AToml);
  Start := FFBaseUrlsIndex(Lines);
  if Start < 0 then
    Exit;
  Stop := FFNextHeaderAfter(Lines, Start);
  for I := Start + 1 to Stop - 1 do
  begin
    Key := FFTomlKeyOf(Lines[I]);
    if Key = '' then
      Continue;
    Dup := False;
    for J := Low(Result) to High(Result) do
      if SameText(Result[J], Key) then
      begin
        Dup := True;
        Break;
      end;
    if not Dup then
    begin
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := Key;
    end;
  end;
end;

function FFVendorList(const AToml, ASpec: string): TArray<string>;
var
  Vendor, Model: string;
  Keys: TArray<string>;
  I: Integer;

  procedure Add(const ACand: string);
  var
    K: Integer;
  begin
    if ACand = '' then
      Exit;
    for K := Low(Result) to High(Result) do
      if SameText(Result[K], ACand) then
        Exit;
    SetLength(Result, Length(Result) + 1);
    Result[High(Result)] := ACand;
  end;

begin
  SetLength(Result, 0);
  for I := Low(FFDefaultVendors) to High(FFDefaultVendors) do
    Add(FFDefaultVendors[I]);
  Keys := FFBaseUrlKeys(ATOML);
  for I := Low(Keys) to High(Keys) do
    Add(Keys[I]);
  FFSpecSplit(ASpec, Vendor, Model);
  Add(Vendor);
end;

function FFModelsUrl(const ABaseUrl: string): string;
begin
  Result := Trim(ABaseUrl);
  while (Length(Result) > 0) and (Result[Length(Result)] = '/') do
    Delete(Result, Length(Result), 1);
  Result := Result + '/models';
end;

function FFIsLoopbackHost(const AHost: string): Boolean;
var
  Name: string;
  I, Seg, Value, Chars: Integer;
begin
  Name := Trim(AHost).ToLower;
  { One bracket pair and trailing dots go, like the host names a URL can
    carry ("[::1]", "localhost."). }
  if (Length(Name) >= 2) and (Name[1] = '[') and (Name[Length(Name)] = ']') then
    Name := Copy(Name, 2, Length(Name) - 2);
  while (Length(Name) > 0) and (Name[Length(Name)] = '.') do
    Delete(Name, Length(Name), 1);
  Result := (Name = 'localhost') or (Name = '::1');
  if Result then
    Exit;
  if Copy(Name, 1, 7) = '::ffff:' then
    Name := Copy(Name, 8, MaxInt);
  if Name = '::1' then
    Exit(True);
  { IPv4 dotted quad in 127/8: four decimal octets, each 0..255, and the
    first one 127 - the canonical shape config.py's ip_address parses (its
    shorthand forms stay refused here: cleartext to them needs the env
    flag either way). }
  Seg := 1;
  Value := 0;
  Chars := 0;
  for I := 1 to Length(Name) do
  begin
    if Name[I] = '.' then
    begin
      if (Chars = 0) or (Value > 255) or ((Seg = 1) and (Value <> 127)) then
        Exit(False);
      Inc(Seg);
      Value := 0;
      Chars := 0;
    end
    else if not CharInSet(Name[I], ['0'..'9']) then
      Exit(False)
    else
    begin
      Value := Value * 10 + Ord(Name[I]) - Ord('0');
      Inc(Chars);
      if Value > 255 then
        Exit(False);
    end;
  end;
  if (Chars = 0) or (Value > 255) or ((Seg = 1) and (Value <> 127)) then
    Exit(False);
  Result := Seg = 4;
end;

function FFCheckBaseUrl(const AVendor, ABaseUrl: string; AClearTextOk: Boolean;
  out AErr: string): Boolean;
var
  Sep, I: Integer;
  Scheme, Rest, Authority, Host, Portion: string;
begin
  AErr := '';
  Result := False;
  Sep := Pos('://', ABaseUrl);
  if Sep > 0 then
    Scheme := LowerCase(Copy(ABaseUrl, 1, Sep - 1))
  else
    Scheme := '';
  if (Scheme <> 'http') and (Scheme <> 'https') then
  begin
    AErr := 'base URL for ' + AVendor + ' must be an http:// or https:// URL';
    Exit;
  end;
  Rest := Copy(ABaseUrl, Sep + 3, MaxInt);
  Sep := Length(Rest) + 1;
  for I := 1 to Length(Rest) do
    if CharInSet(Rest[I], ['/', '?', '#']) then
    begin
      Sep := I;
      Break;
    end;
  Authority := Copy(Rest, 1, Sep - 1);
  if Pos('@', Authority) > 0 then
  begin
    AErr := 'base URL for ' + AVendor + ' must not contain credentials';
    Exit;
  end;
  Host := Authority;
  Portion := '';
  if (Length(Host) > 0) and (Host[1] = '[') then
  begin
    Sep := Pos(']', Host);
    if Sep = 0 then
    begin
      AErr := 'base URL for ' + AVendor + ' is not a valid URL';
      Exit;
    end;
    Portion := Copy(Host, Sep + 1, MaxInt);
    Host := Copy(Host, 2, Sep - 2);
    if (Portion <> '') and (Portion[1] <> ':') then
    begin
      AErr := 'base URL for ' + AVendor + ' is not a valid URL';
      Exit;
    end;
    if Portion <> '' then
      Delete(Portion, 1, 1);
  end
  else
  begin
    Sep := 0;
    for I := Length(Host) downto 1 do
      if Host[I] = ':' then
      begin
        Sep := I;
        Break;
      end;
    if Sep > 0 then
    begin
      Portion := Copy(Host, Sep + 1, MaxInt);
      Delete(Host, Sep, Length(Host) - Sep + 1);
    end;
  end;
  for I := 1 to Length(Portion) do
    if not CharInSet(Portion[I], ['0'..'9']) then
    begin
      AErr := 'base URL for ' + AVendor + ' is not a valid URL';
      Exit;
    end;
  { config.py reads parts.port, which raises past 65535; match that bound so
    ":99999" is refused the same way (an empty port stays legal, matching
    urlsplit's None). }
  if (Length(Portion) > 5) or ((Length(Portion) > 0) and
    (StrToInt(Portion) > 65535)) then
  begin
    AErr := 'base URL for ' + AVendor + ' is not a valid URL';
    Exit;
  end;
  Host := LowerCase(Host);
  if Host = '' then
  begin
    AErr := 'base URL for ' + AVendor + ' must be an http:// or https:// URL';
    Exit;
  end;
  if (Scheme = 'http') and not FFIsLoopbackHost(Host) and not AClearTextOk then
  begin
    AErr := 'base URL for ' + AVendor + ' uses cleartext http:// to ''' + Host +
      ''', which would send keys and screenshots unencrypted; use https://, an ' +
      'SSH tunnel to a local port, or set FREEFALL_ALLOW_CLEARTEXT_BASE_URL=1';
    Exit;
  end;
  Result := True;
end;

function FFModelsFromAnswer(const AText: string; out AModels: TArray<string>;
  out AErr: string): Boolean;
var
  Obj: TJSONObject;
  Arr: TJSONArray;
  Item: TJSONValue;
  Id: string;
  List: TStringList;
  I: Integer;
begin
  AErr := '';
  SetLength(AModels, 0);
  Result := False;
  try
    Obj := FFParseObject(AText);
  except
    on E: EFFJson do
    begin
      AErr := 'the answer is not a JSON object (' + E.Message + ')';
      Exit;
    end;
  end;
  List := TStringList.Create;
  try
    if FFReadArray(Obj, 'data', Arr) then
    begin
      for Item in Arr do
      begin
        if not (Item is TJSONObject) then
          Continue;
        if FFReadString(TJSONObject(Item), 'id', Id) and (Id <> '') then
          List.Add(Id);
      end;
    end
    else if FFReadArray(Obj, 'models', Arr) then
    begin
      for Item in Arr do
      begin
        if not (Item is TJSONObject) then
          Continue;
        if FFReadString(TJSONObject(Item), 'name', Id) and (Id <> '') then
          List.Add(Id);
      end;
    end
    else
    begin
      AErr := 'the answer has no "data" or "models" list';
      Exit;
    end;
    Result := True;
    SetLength(AModels, List.Count);
    for I := 0 to List.Count - 1 do
      AModels[I] := List[I];
  finally
    List.Free;
  end;
end;

{ ---- live: the config file ---- }

function FFConfigTomlPath: string;
begin
  Result := TPath.Combine(TPath.Combine(TPath.Combine(
    GetEnvironmentVariable('USERPROFILE'), '.config'), 'freefall'),
    'config.toml');
end;

function FFLoadConfigToml(out AText: string; out AErr: string): Boolean;
begin
  AText := '';
  AErr := '';
  Result := True;
  if not TFile.Exists(FFConfigTomlPath) then
    Exit;
  try
    AText := TEncoding.UTF8.GetString(TFile.ReadAllBytes(FFConfigTomlPath));
  except
    on E: Exception do
    begin
      AErr := 'cannot read ' + FFConfigTomlPath + ': ' + E.Message;
      Result := False;
    end;
  end;
end;

function FFSaveConfigToml(const AText: string; out AErr: string): Boolean;
var
  Dir: string;
begin
  AErr := '';
  Result := True;
  Dir := TPath.GetDirectoryName(FFConfigTomlPath);
  try
    if not TDirectory.Exists(Dir) then
      TDirectory.CreateDirectory(Dir);
    { Bytes only: TEncoding.UTF8.GetBytes never emits a BOM, so LF and
      every other byte of AText go through untouched. }
    TFile.WriteAllBytes(FFConfigTomlPath, TEncoding.UTF8.GetBytes(AText));
  except
    on E: Exception do
    begin
      AErr := 'cannot write ' + FFConfigTomlPath + ': ' + E.Message;
      Result := False;
    end;
  end;
end;

function FFLoadProvider(out ASpec: string; out AErr: string): Boolean;
var
  Text: string;
begin
  ASpec := '';
  if not FFLoadConfigToml(Text, AErr) then
    Exit(False);
  Result := FFGetTopLevel(Text, 'provider', ASpec);
end;

{ ---- live: the /models fetch ---- }

function FFWinErrText(Code: DWORD): string;
begin
  if Code = FF_ERR_TIMEOUT then
    Result := 'timeout'
  else
    Result := 'win32 code ' + IntToStr(Code);
end;

function FFLoadVendorModels(const ABaseUrl: string; out AModels: TArray<string>;
  out AErr: string): Boolean;
var
  Url, Rest, Authority, Path, Host, Portion: string;
  Sep, I, Port, Off: Integer;
  Secure: Boolean;
  Session, Connect, Request: HINTERNET;
  Status, Len, Got: DWORD;
  Buffer: array[0..65535] of Byte;
  Answer: TBytes;
  Text: string;
begin
  AErr := '';
  SetLength(AModels, 0);
  Result := False;
  Url := Trim(ABaseUrl);
  while (Length(Url) > 0) and (Url[Length(Url)] = '/') do
    Delete(Url, Length(Url), 1);
  Sep := Pos('://', Url);
  if (Sep = 0) or ((LowerCase(Copy(Url, 1, Sep - 1)) <> 'http') and
    (LowerCase(Copy(Url, 1, Sep - 1)) <> 'https')) then
  begin
    AErr := 'the server URL must start with http:// or https://';
    Exit;
  end;
  Secure := LowerCase(Copy(Url, 1, Sep - 1)) = 'https';
  Rest := Copy(Url, Sep + 3, MaxInt);
  Sep := Length(Rest) + 1;
  for I := 1 to Length(Rest) do
    if CharInSet(Rest[I], ['/', '?', '#']) then
    begin
      Sep := I;
      Break;
    end;
  Authority := Copy(Rest, 1, Sep - 1);
  Path := Copy(Rest, Sep, MaxInt);
  if Pos('@', Authority) > 0 then
  begin
    AErr := 'the server URL must not contain credentials';
    Exit;
  end;
  Port := 0;
  Host := Authority;
  Portion := '';
  if (Length(Host) > 0) and (Host[1] = '[') then
  begin
    Sep := Pos(']', Host);
    if (Sep = 0) or (Sep = Length(Host)) then
    begin
      AErr := 'the server URL is not a valid URL';
      Exit;
    end;
    Portion := Copy(Host, Sep + 1, MaxInt);
    Host := Copy(Host, 2, Sep - 2);
    if (Portion <> '') and (Portion[1] = ':') then
      Delete(Portion, 1, 1)
    else if Portion <> '' then
    begin
      AErr := 'the server URL is not a valid URL';
      Exit;
    end;
  end
  else
  begin
    Sep := 0;
    for I := Length(Host) downto 1 do
      if Host[I] = ':' then
      begin
        Sep := I;
        Break;
      end;
    if Sep > 0 then
    begin
      Portion := Copy(Host, Sep + 1, MaxInt);
      Delete(Host, Sep, Length(Host) - Sep + 1);
    end;
  end;
  if Portion <> '' then
  begin
    for I := 1 to Length(Portion) do
      if not CharInSet(Portion[I], ['0'..'9']) then
      begin
        AErr := 'the server URL is not a valid URL';
        Exit;
      end;
    Port := StrToIntDef(Portion, 0);
  end;
  if Port = 0 then
    if Secure then
      Port := 443
    else
      Port := 80;
  if (Port < 1) or (Port > 65535) then
  begin
    AErr := 'the server URL is not a valid URL';
    Exit;
  end;
  if Host = '' then
  begin
    AErr := 'the server URL must carry a host';
    Exit;
  end;
  if Path = '' then
    Path := '/';
  while (Length(Path) > 0) and (Path[Length(Path)] = '/') do
    Delete(Path, Length(Path), 1);
  Path := Path + '/models';

  Session := WinHttpOpen(FF_HTTP_AGENT, WINHTTP_ACCESS_TYPE_NO_PROXY,
    WINHTTP_NO_PROXY_NAME, WINHTTP_NO_PROXY_BYPASS, 0);
  if Session = nil then
  begin
    AErr := 'WinHttpOpen failed';
    Exit;
  end;
  try
    { Resolve, connect, send and read timeouts; a stalled server lands as
      12002 below and becomes a human message. }
    WinHttpSetTimeouts(Session, 10000, 10000, 15000, 15000);
    Connect := WinHttpConnect(Session, PWideChar(Host), Word(Port), 0);
    if Connect = nil then
    begin
      AErr := 'cannot reach ' + Host + ':' + IntToStr(Port) +
        ' (win32 ' + IntToStr(GetLastError) + ')';
      Exit;
    end;
    try
      if Secure then
        Request := WinHttpOpenRequest(Connect, 'GET', PWideChar(Path), nil,
          WINHTTP_NO_REFERER, WINHTTP_DEFAULT_ACCEPT_TYPES,
          WINHTTP_FLAG_SECURE)
      else
        Request := WinHttpOpenRequest(Connect, 'GET', PWideChar(Path), nil,
          WINHTTP_NO_REFERER, WINHTTP_DEFAULT_ACCEPT_TYPES, 0);
      if Request = nil then
      begin
        AErr := 'WinHttpOpenRequest failed';
        Exit;
      end;
      try
        if not WinHttpSendRequest(Request, WINHTTP_NO_ADDITIONAL_HEADERS, 0,
            WINHTTP_NO_REQUEST_DATA, 0, 0, 0) then
        begin
          AErr := 'the request was not sent (' +
            FFWinErrText(GetLastError) + ')';
          Exit;
        end;
        if not WinHttpReceiveResponse(Request, nil) then
        begin
          AErr := 'no answer from the server (' +
            FFWinErrText(GetLastError) + ')';
          Exit;
        end;
        Len := SizeOf(Status);
        if not WinHttpQueryHeaders(Request,
            FF_QUERY_STATUS_CODE or FF_QUERY_FLAG_NUMBER, nil, @Status, Len, nil) then
        begin
          AErr := 'cannot read the HTTP status the server answered';
          Exit;
        end;
        if Status <> 200 then
        begin
          AErr := 'the server answered HTTP ' + IntToStr(Status);
          Exit;
        end;
        SetLength(Answer, 0);
        repeat
          Got := 0;
          if not WinHttpReadData(Request, Buffer, SizeOf(Buffer), @Got) then
          begin
            AErr := 'the answer was cut short (' +
              FFWinErrText(GetLastError) + ')';
            Exit;
          end;
          if Got = 0 then
            Break;
          if Length(Answer) + Integer(Got) > FF_MAX_MODELS_BYTES then
          begin
            AErr := 'the answer grows past ' +
              IntToStr(FF_MAX_MODELS_BYTES div (1024 * 1024)) + ' MB';
            Exit;
          end;
          Off := Length(Answer);
          SetLength(Answer, Off + Integer(Got));
          Move(Buffer[0], Answer[Off], Integer(Got));
        until False;
        Text := TEncoding.UTF8.GetString(Answer);
      finally
        WinHttpCloseHandle(Request);
      end;
    finally
      WinHttpCloseHandle(Connect);
    end;
  finally
    WinHttpCloseHandle(Session);
  end;
  Result := FFModelsFromAnswer(Text, AModels, AErr);
end;

end.