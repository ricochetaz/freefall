unit Freefall.UI.BrainProcess;

{ The bundled brain (public #1213), a port of clients\windows\src\brain.rs.

  The MSI puts the client in bin\ and the brain's Python one folder up, in
  brain\python\. When nothing listens at the brain URL and the bundled brain
  is there, the client starts it, waits until it listens, and stops it when
  the run ends. If the brain exits first or never listens, the error carries
  the brain's own output.

  Split for testability, same as the rest of stage 6:
  - Pure surface (no Win32): the bundled-python layout rule, the brain
    command arguments, the URL -> loopback address parse, the decision table
    behind ensure(), the error-text builders. The headless suite drives
    these plus two cmd.exe stand-in spawns.
  - Live surface (Win32): the TCP listening probe, the process spawn, the
    pipe reader threads, the stop policy. CreateProcessW is loaded through
    GetProcAddress(GetModuleHandle('kernel32.dll'), 'CreateProcessW') - the
    static Winapi.Windows.CreateProcess AVs on this machine (verified).

  Parity notes vs brain.rs:
  - localhost resolves to 127.0.0.1 for --host (Rust takes the first
    to_socket_addrs() result, which is 127.0.0.1 on this setup); [::1]
    passes '::1' through.
  - 'exit code N' matches describe(); the unix-only 'stopped by a signal'
    branch has no Windows equivalent (processes always end with a code).
  - Output lines are kept with the same LAST-200 window and the same
    'brain: ' error rendering (LF-joined, like the Rust strings). }

interface

uses
  System.Generics.Collections, System.IOUtils, System.SyncObjs, System.Types,
  Freefall.Protocol.Types;

const
  { How long a brain may take to listen. Its first start can be slow while
    Windows scans the files; the Start menu entry waits as long. }
  FFBrainStartWaitMs = 60000;

  { Milliseconds between listening polls. }
  FFBrainPollMs = 200;

  { The most brain output lines kept for an error (the last ones). }
  FFBrainKeepLines = 200;

  { The environment flag that makes the brain exit when our stdin closes,
    so no brain outlives the run even if the client crashes. }
  FFBrainExitEnv = 'FREEFALL_EXIT_WITH_APP';

  { The owner-token environment the brain must NOT inherit: a brain given an
    owner token serves only the app holding it. }
  FFBrainOwnerTokenEnv = 'FREEFALL_OWNER_TOKEN';

  { The hint added to "cannot reach the brain" when this client did not
    start one (no bundled brain next to it, or a brain that stopped). }
  FFBrainStartHint =
    'Start the brain first: run freefall-brain.cmd in another terminal and ' +
    'leave it open, or start Freefall from the Start menu. If you pass ' +
    '--brain with another port, give the brain the same port ' +
    '(freefall-brain.cmd --port N).';

type
  { What ensure() decided, without touching sockets or processes: the URL
    was bad, something already listens, there is no bundled brain, or the
    bundled brain must be started (APython then carries its path). }
  TFFEnsureOutcome = (eoInvalidUrl, eoAlreadyListening, eoNoBundledBrain,
    eoStart);

  { One reader thread's state: the pipe to drain, the shared output list
    and its lock. Internal plumbing of TFFStartedBrain. }
  TFFReaderState = record
    Read: THandle;
    Lock: TCriticalSection;
    Lines: TList<string>;
    Keep: Integer;
  end;
  PFFReaderState = ^TFFReaderState;

  { A brain this client started. Freeing it stops the brain (parity with the
    Rust Drop impl). }
  TFFStartedBrain = class
  strict private
    FProcess: THandle;
    FStdinWrite: THandle;
    FOutRead: THandle;
    FErrRead: THandle;
    FLock: TCriticalSection;
    FLines: TList<string>;
    FThreads: TArray<THandle>;
    FStates: TArray<PFFReaderState>;
    FThreadCount: Integer;
    FStopped: Boolean;
    constructor Create;
    function SpawnWatch(const AAppName, ACommandLine, AHost: string;
      APort, AWaitMs: Integer; out AErr: string): Boolean;
    procedure StartReader(ARead: THandle);
    function Snapshot: TArray<string>;
  public
    { Spawn ACommandLine (as AAppName, '' lets CreateProcess parse it from
      the command line) and wait up to AWaitMs for it to listen at
      AHost:APort. On success ABrain owns the child and stops it when freed;
      on failure AErr says why, with what the child printed, and ABrain
      stays nil. The production command line comes from FFBrainCommandLine;
      tests pass a cmd.exe stand-in. }
    class function Start(const AAppName, ACommandLine, AHost: string;
      APort, AWaitMs: Integer; out ABrain: TFFStartedBrain;
      out AErr: string): Boolean;
    { The brain's notes so far (missing keys, the checker it fell back to). }
    function Notes: TArray<string>;
    { When the brain has exited during the run: True with the reason in
      AWhy; False while it is still running. }
    function Exited(out AWhy: string): Boolean;
    { Stop the brain and collect the rest of its output. Safe to repeat. }
    procedure Stop;
    destructor Destroy; override;
  end;

{ The bundled brain's Python for the client executable at AExe:
  <install>\bin\freefall-windows.exe -> <install>\brain\python\python.exe.
  True with APython when python.exe exists there; False outside an install
  (a cargo build, a copied binary, a bare file name). }
function FFBundledPython(const AExe: string; out APython: string): Boolean;

{ The arguments freefall-brain.cmd runs on the given address: isolated,
  no bytecode, the serve subcommand on the client's host and port. }
function FFBrainCommandArgs(const AHost: string; APort: Integer): TArray<string>;

{ The full spawn line for CreateProcessW: the quoted python path followed by
  the args (FFBrainCommandArgs). Quoting the exe lets CreateProcessW take the
  same string as lpCommandLine while lpApplicationName stays the real path. }
function FFBrainCommandLine(const APython: string;
  const AArgs: array of string): string;

{ Parse a brain ws:// URL into the loopback address the brain command uses.
  Parity with loopback_addr (clients\core\src\transport.rs): ws:// only,
  path must be FF_ENDPOINT_PATH, no credentials, host must be loopback
  (127.0.0.1, localhost, [::1]). AHost is the literal for --host (localhost
  resolves to 127.0.0.1, [::1] passes '::1'); AErr explains refusals. }
function FFBrainAddressFromUrl(const AUrl: string; out AHost: string;
  out APort: Integer; out AErr: string): Boolean;

{ The address text used in messages: host:port, bracketed for IPv6. }
function FFBrainAddrText(const AHost: string; APort: Integer): string;

{ The ensure() decision without touching the machine: AListening tells
  whether something already accepts connections at the URL's address. }
function FFEnsureDecision(const AUrl, AExe: string; AListening: Boolean;
  out APython: string; out AErr: string): TFFEnsureOutcome;

{ The brain's notes so far: the lines starting with 'note:'. }
function FFBrainNotes(const ALines: array of string): TArray<string>;

{ What the brain printed, one 'brain:' line each, for an error message;
  ' It printed nothing.' when it said nothing. }
function FFBrainPrinted(const ALines: array of string): string;

{ How an exit is described in a message ('exit code N'). }
function FFBrainExitText(const AExitCode: Cardinal): string;

{ Keep the last AKeep lines (the collector's window). }
function FFKeepLastLines(const ALines: array of string;
  AKeep: Integer): TArray<string>;

{ Whether something accepts connections at the address (300 ms budget,
  parity with brain.rs listening()). AHost must be an address literal
  ('127.0.0.1' or '::1'), as FFBrainAddressFromUrl produces. }
function FFBrainListening(const AHost: string; APort: Integer): Boolean;

{ Before a run: if nothing listens at AUrl and this client is the one in an
  install, start the bundled brain and wait up to AWaitMs for it. ABrain
  stays nil when a brain (or anything else) already listens or there is no
  bundled brain - the run then connects, or says it cannot reach the brain,
  as before. AErr only for a bad URL or a brain that fails to come up. }
function FFEnsureBrain(const AUrl, AExe: string; AWaitMs: Integer;
  out ABrain: TFFStartedBrain; out AErr: string): Boolean;

{ The owner process id behind whatever listens at the address: 0 when
  nothing listens there, AErr on a lookup failure. AHost is an address
  literal from FFBrainAddressFromUrl; '::1' is refused with AErr (the
  IPv4 listening table only). Powers "stop the brain even when this
  client did not start it". }
function FFListeningPid(const AHost: string; APort: Integer;
  out AErr: string): DWORD;

{ The executable path behind a process id; '' when it cannot be read. }
function FFProcessTextName(APID: DWORD): string;

{ End a process by id; False with AErr when it cannot be opened or ended. }
function FFKillPid(APID: DWORD; out AErr: string): Boolean;

implementation

uses
  System.Diagnostics, System.SysUtils, Winapi.Windows, Winapi.WinSock;

const
  FF_AF_INET6 = 23;

type
  { sockaddr_in6, declared locally: Winapi.WinSock only carries the IPv4
    sockaddr_in. }
  TFFSockAddrIn6 = record
    sin6_family: Word;
    sin6_port: Word;
    sin6_flowinfo: DWORD;
    sin6_addr: array[0..15] of Byte;
    sin6_scope_id: DWORD;
  end;

var
  FWinsockOk: Boolean = False;

{ connect() with a raw address pointer: the RTL declares the IPv4 shape
  only, so the probe declares it as a static import - the loader resolves
  it at program load. (Name-based GetProcAddress lookups misbehaved inside
  the runner process on this machine - verified.) }
function FFConnect(s: TSocket; name: Pointer; namelen: Integer): Integer; stdcall;
  external 'ws2_32.dll' name 'connect';

{ Host-to-network short, for socket ports. }
function FFNet16(Value: Word): Word;
begin
  Result := Word(((Value and $FF) shl 8) or ((Value shr 8) and $FF));
end;

function FFBrainAddrText(const AHost: string; APort: Integer): string;
begin
  if SameText(AHost, '::1') then
    Result := '[' + AHost + ']:' + IntToStr(APort)
  else
    Result := AHost + ':' + IntToStr(APort);
end;

function FFBrainAddressFromUrl(const AUrl: string; out AHost: string;
  out APort: Integer; out AErr: string): Boolean;
var
  Rest, Authority, Path, Portion, Host: string;
  Slash, I, Port: Integer;
begin
  AHost := '';
  APort := 0;
  AErr := '';
  if Copy(AUrl, 1, 5) <> 'ws://' then
  begin
    AErr := 'only ws:// to a local brain is supported';
    Exit(False);
  end;
  Rest := Copy(AUrl, 6, MaxInt);
  Slash := Pos('/', Rest);
  if Slash = 0 then
  begin
    Authority := Rest;
    Path := '';
  end
  else
  begin
    Authority := Copy(Rest, 1, Slash - 1);
    Path := Copy(Rest, Slash, MaxInt);
  end;
  if Path <> FF_ENDPOINT_PATH then
  begin
    AErr := 'brain URL must end in ' + FF_ENDPOINT_PATH;
    Exit(False);
  end;
  if Pos('@', Authority) > 0 then
  begin
    AErr := 'no credentials in the brain URL';
    Exit(False);
  end;
  Host := '';
  Portion := '';
  if Authority <> '' then
  begin
    if Authority[1] = '[' then
    begin
      Slash := Pos(']', Authority);
      if Slash = 0 then
      begin
        AErr := 'bad brain address';
        Exit(False);
      end;
      Host := Copy(Authority, 2, Slash - 2);
      Portion := Copy(Authority, Slash + 1, MaxInt);
      if (Portion <> '') and (Portion[1] <> ':') then
      begin
        AErr := 'bad brain address';
        Exit(False);
      end;
      Delete(Portion, 1, 1);
    end
    else
    begin
      Slash := 0;
      for I := Length(Authority) downto 1 do
        if Authority[I] = ':' then
        begin
          Slash := I;
          Break;
        end;
      if Slash > 0 then
      begin
        Host := Copy(Authority, 1, Slash - 1);
        Portion := Copy(Authority, Slash + 1, MaxInt);
      end
      else
      begin
        Host := Authority;
        Portion := '';
      end;
    end;
  end;
  if not (SameText(Host, '127.0.0.1') or SameText(Host, 'localhost') or
    SameText(Host, '::1')) then
  begin
    AErr := 'the brain must be on this machine (loopback), got ''' +
      Host + '''';
    Exit(False);
  end;
  if Portion = '' then
  begin
    AErr := 'bad brain address: the URL must carry the brain port';
    Exit(False);
  end;
  for I := 1 to Length(Portion) do
    if not CharInSet(Portion[I], ['0'..'9']) then
    begin
      AErr := 'bad brain address: port must be digits';
      Exit(False);
    end;
  Port := StrToIntDef(Portion, -1);
  if (Port < 1) or (Port > 65535) then
  begin
    AErr := 'bad brain address: port out of range';
    Exit(False);
  end;
  if SameText(Host, 'localhost') then
    AHost := '127.0.0.1'
  else if SameText(Host, '::1') then
    AHost := '::1'
  else
    AHost := '127.0.0.1';
  APort := Port;
  Result := True;
end;

function FFBundledPython(const AExe: string; out APython: string): Boolean;
var
  Dir1, Dir2: string;
begin
  APython := '';
  Dir1 := TPath.GetDirectoryName(AExe);
  if Dir1 = '' then
    Exit(False);
  Dir2 := TPath.GetDirectoryName(Dir1);
  if Dir2 = '' then
    Exit(False);
  APython := TPath.Combine(TPath.Combine(TPath.Combine(Dir2, 'brain'),
    'python'), 'python.exe');
  Result := TFile.Exists(APython);
  if not Result then
    APython := '';
end;

function FFBrainCommandArgs(const AHost: string; APort: Integer): TArray<string>;
begin
  { -I: isolated, so user site-packages, PYTHONPATH and PYTHONUSERBASE
    cannot load code into the brain (as freefall-brain.cmd). }
  SetLength(Result, 9);
  Result[0] := '-I';
  Result[1] := '-B';
  Result[2] := '-m';
  Result[3] := 'freefall.cli';
  Result[4] := 'serve';
  Result[5] := '--host';
  Result[6] := AHost;
  Result[7] := '--port';
  Result[8] := IntToStr(APort);
end;

function FFBrainCommandLine(const APython: string;
  const AArgs: array of string): string;
var
  I: Integer;
begin
  Result := '"' + APython + '"';
  for I := Low(AArgs) to High(AArgs) do
    Result := Result + ' ' + AArgs[I];
end;

function FFEnsureDecision(const AUrl, AExe: string; AListening: Boolean;
  out APython: string; out AErr: string): TFFEnsureOutcome;
var
  Host: string;
  Port: Integer;
begin
  APython := '';
  AErr := '';
  if not FFBrainAddressFromUrl(AUrl, Host, Port, AErr) then
    Exit(eoInvalidUrl);
  if AListening then
    Exit(eoAlreadyListening);
  if not FFBundledPython(AExe, APython) then
    Exit(eoNoBundledBrain);
  Result := eoStart;
end;

function FFBrainNotes(const ALines: array of string): TArray<string>;
var
  I, N: Integer;
begin
  N := 0;
  for I := Low(ALines) to High(ALines) do
    if Copy(ALines[I], 1, 5) = 'note:' then
      Inc(N);
  SetLength(Result, N);
  N := 0;
  for I := Low(ALines) to High(ALines) do
    if Copy(ALines[I], 1, 5) = 'note:' then
    begin
      Result[N] := ALines[I];
      Inc(N);
    end;
end;

function FFBrainPrinted(const ALines: array of string): string;
var
  I: Integer;
begin
  if Length(ALines) = 0 then
    Exit(' It printed nothing.');
  Result := ' Its output:';
  for I := Low(ALines) to High(ALines) do
    Result := Result + #10 + 'brain: ' + ALines[I];
end;

function FFBrainExitText(const AExitCode: Cardinal): string;
begin
  Result := 'exit code ' + IntToStr(AExitCode);
end;

function FFKeepLastLines(const ALines: array of string;
  AKeep: Integer): TArray<string>;
var
  I: Integer;
begin
  if Length(ALines) <= AKeep then
  begin
    SetLength(Result, Length(ALines));
    for I := Low(ALines) to High(ALines) do
      Result[I] := ALines[I];
    Exit;
  end;
  SetLength(Result, AKeep);
  for I := 0 to AKeep - 1 do
    Result[I] := ALines[High(ALines) - AKeep + 1 + I];
end;

{ ------------------------------------------------------------------ }
{ The live part: the listening probe.                                 }

function FFProbe(AF: Integer; var Addr; AddrLen: Integer): Boolean;
var
  S: TSocket;
  Mode: u_long;
  WS: TFDSet;
  TV: TTimeVal;
  ErrVal: Integer;
  ErrLen: Integer;
  R, E: Integer;
begin
  Result := False;
  if not FWinsockOk then
    Exit;
  S := socket(AF, SOCK_STREAM, 0);
  if S = INVALID_SOCKET then
    Exit;
  try
    { Non-blocking connect, then a bounded wait for it to settle. }
    Mode := 1;
    ioctlsocket(S, FIONBIO, Mode);
    R := FFConnect(S, @Addr, AddrLen);
    if R <> 0 then
    begin
      E := WSAGetLastError;
      if (E <> WSAEINPROGRESS) and (E <> WSAEWOULDBLOCK) then
        Exit;
      FD_ZERO(WS);
      FD_SET(S, WS);
      TV.tv_sec := 0;
      TV.tv_usec := 300000;
      R := select(0, nil, @WS, nil, @TV);
      if R <= 0 then
        Exit;
    end;
    { Writable: settled either way - ask for the verdict. }
    ErrVal := 0;
    ErrLen := SizeOf(ErrVal);
    Result := (getsockopt(S, SOL_SOCKET, SO_ERROR,
      PAnsiChar(@ErrVal), ErrLen) = 0) and (ErrVal = 0);
  finally
    closesocket(S);
  end;
end;

function FFBrainListening(const AHost: string; APort: Integer): Boolean;
var
  V4: TSockAddrIn;
  V6: TFFSockAddrIn6;
begin
  Result := False;
  if not FWinsockOk then
    Exit;
  if SameText(AHost, '::1') then
  begin
    FillChar(V6, SizeOf(V6), 0);
    V6.sin6_family := FF_AF_INET6;
    V6.sin6_port := FFNet16(Word(APort));
    V6.sin6_addr[15] := 1;
    Exit(FFProbe(FF_AF_INET6, V6, SizeOf(V6)));
  end;
  FillChar(V4, SizeOf(V4), 0);
  V4.sin_family := AF_INET;
  V4.sin_port := FFNet16(Word(APort));
  V4.sin_addr.S_addr := inet_addr('127.0.0.1');
  Result := FFProbe(AF_INET, V4, SizeOf(V4));
end;

{ ------------------------------------------------------------------ }
{ The live part: stop by listening port. The table comes from
  GetExtendedTcpTable (iphlpapi.dll), declared statically like the
  WinHTTP half of Freefall.Transport.WinHttp - no import library, and
  no name-based GetProcAddress in the middle (verified misbehaving in
  the runner on this machine). Mingw-w64 layout for MIB_TCPROW_OWNER_PID:
  state 0, local addr 4, local port 8, remote addr 12, remote port 16,
  owning pid 20; 24-byte rows after the entry count. Ports travel in
  network order (FFNet16), addresses in network byte order, so the
  inet_addr() value compares as-is. }

const
  FF_TCP_TABLE_OWNER_PID_LISTENER = 3;
    { mstcpapi TCP_TABLE_OWNER_PID_LISTENER: listening rows only }
  FF_MIB_TCP_STATE_LISTEN = 2;
    { MIB_TCP_STATE_LISTEN }

type
  TFFMibTcpRowOwnerPid = record
    dwState: DWORD;
    dwLocalAddr: DWORD;
    dwLocalPort: DWORD;
    dwRemoteAddr: DWORD;
    dwRemotePort: DWORD;
    dwOwningPid: DWORD;
  end;
  PFFMibTcpRowOwnerPid = ^TFFMibTcpRowOwnerPid;

function GetExtendedTcpTable(pTcpTable: Pointer; pdwBufSize: PDWORD;
  bOrder: BOOL; ulAf: ULONG; TableClass: ULONG; Reserved: ULONG): DWORD;
  stdcall; external 'iphlpapi.dll' name 'GetExtendedTcpTable';

function QueryFullProcessImageNameW(hProcess: THandle; dwFlags: DWORD;
  lpExeName: PWideChar; lpdwSize: PDWORD): BOOL;
  stdcall; external 'kernel32.dll' name 'QueryFullProcessImageNameW';

function FFListeningPid(const AHost: string; APort: Integer;
  out AErr: string): DWORD;
var
  Size: DWORD;
  Table: Pointer;
  I: Integer;
  Code: DWORD;
  Row: PFFMibTcpRowOwnerPid;
  WantAddr: DWORD;
begin
  AErr := '';
  Result := 0;
  if SameText(AHost, '::1') then
  begin
    AErr := 'stopping by port only knows IPv4; a ::1 brain must be ' +
      'stopped the way it was started';
    Exit;
  end;
  if (APort < 1) or (APort > 65535) then
  begin
    AErr := 'the port is out of range';
    Exit;
  end;
  Size := 0;
  Code := GetExtendedTcpTable(nil, @Size, False, AF_INET,
    FF_TCP_TABLE_OWNER_PID_LISTENER, 0);
  if Code <> ERROR_INSUFFICIENT_BUFFER then
  begin
    AErr := 'the listening-table lookup failed (win32 code ' +
      IntToStr(Code) + ')';
    Exit;
  end;
  Table := VirtualAlloc(nil, Size, MEM_COMMIT, PAGE_READWRITE);
  if Table = nil then
  begin
    AErr := 'the listening table will not fit in memory';
    Exit;
  end;
  try
    Code := GetExtendedTcpTable(Table, @Size, False, AF_INET,
      FF_TCP_TABLE_OWNER_PID_LISTENER, 0);
    if Code <> 0 then
    begin
      AErr := 'the listening table read failed (win32 code ' +
        IntToStr(Code) + ')';
      Exit;
    end;
    WantAddr := DWORD(inet_addr(PAnsiChar(AnsiString(AHost))));
    for I := 0 to Integer(PDWORD(Table)^) - 1 do
    begin
      Row := PFFMibTcpRowOwnerPid(PByte(Table) + 4 +
        I * SizeOf(TFFMibTcpRowOwnerPid));
      if (Row.dwState = FF_MIB_TCP_STATE_LISTEN) and
        (Row.dwLocalPort = DWORD(FFNet16(Word(APort)))) and
        (Row.dwLocalAddr = WantAddr) then
      begin
        Result := Row.dwOwningPid;
        Break;
      end;
    end;
  finally
    VirtualFree(Table, 0, MEM_RELEASE);
  end;
end;

function FFProcessTextName(APID: DWORD): string;
var
  H: THandle;
  Buf: array[0..511] of WideChar;
  Len: DWORD;
begin
  Result := '';
  H := OpenProcess($1000, False, APID);  { PROCESS_QUERY_LIMITED_INFORMATION }
  if H = 0 then
    Exit;
  try
    FillChar(Buf, SizeOf(Buf), 0);
    Len := 512;
    if QueryFullProcessImageNameW(H, 0, @Buf[0], @Len) then
      Result := string(PWideChar(@Buf[0]));
  finally
    CloseHandle(H);
  end;
end;

function FFKillPid(APID: DWORD; out AErr: string): Boolean;
var
  H: THandle;
begin
  AErr := '';
  Result := False;
  H := OpenProcess(PROCESS_TERMINATE, False, APID);
  if H = 0 then
  begin
    AErr := 'cannot open process ' + IntToStr(APID) + ': ' +
      SysErrorMessage(GetLastError);
    Exit;
  end;
  try
    Result := TerminateProcess(H, 0);
    if not Result then
      AErr := 'cannot stop process ' + IntToStr(APID) + ': ' +
        SysErrorMessage(GetLastError);
  finally
    CloseHandle(H);
  end;
end;

{ ------------------------------------------------------------------ }
{ The live part: the spawned brain.                                  }

type
  TFFCreateProcessW = function(
    lpApplicationName: PWideChar;
    lpCommandLine: PWideChar;
    lpProcessAttributes: Pointer;
    lpThreadAttributes: Pointer;
    bInheritHandles: BOOL;
    dwCreationFlags: DWORD;
    lpEnvironment: Pointer;
    lpCurrentDirectory: PWideChar;
    lpStartupInfo: Pointer;
    lpProcessInformation: Pointer): BOOL;

{ Decode one output line: UTF-8 when it is valid, best effort otherwise
  (parity with Rust's from_utf8_lossy for diagnostics). }
function FFDecodeLine(const ABuf: TBytes; ALen: Integer): string;
var
  Flags: DWORD;
  W: Integer;
begin
  Result := '';
  if ALen <= 0 then
    Exit;
  Flags := MB_ERR_INVALID_CHARS;
  W := MultiByteToWideChar(CP_UTF8, Flags, PAnsiChar(@ABuf[0]), ALen,
    nil, 0);
  if W = 0 then
  begin
    Flags := 0;
    W := MultiByteToWideChar(CP_UTF8, Flags, PAnsiChar(@ABuf[0]), ALen,
      nil, 0);
  end;
  if W <= 0 then
    Exit;
  SetLength(Result, W);
  MultiByteToWideChar(CP_UTF8, Flags, PAnsiChar(@ABuf[0]), ALen,
    PWideChar(Result), W);
end;

{ The reader thread body: drain one pipe into the shared list, keeping the
  last FFBrainKeepLines lines (parity with brain.rs read_lines). }
function FFReaderThread(Parameter: Pointer): DWORD;
var
  St: PFFReaderState;
  Buf: array[0..4095] of Byte;
  Acc: TBytes;
  Read: DWORD;
  Off, I: Integer;

  procedure AddLine(ALen: Integer);
  var
    L: Integer;
  begin
    { Rust's read_lines does trim_end; cmd.exe emits CRLF, so drop the
      trailing CR (and any stray ones) before storing the line. }
    L := ALen;
    while (L > 0) and (Acc[L - 1] = $0D) do
      Dec(L);
    if L > 0 then
    begin
      St.Lock.Enter;
      try
        St.Lines.Add(FFDecodeLine(Acc, L));
        if St.Lines.Count > St.Keep then
          St.Lines.Delete(0);
      finally
        St.Lock.Leave;
      end;
    end;
  end;

begin
  Result := 0;
  St := Parameter;
  if St = nil then
    Exit;
  SetLength(Acc, 0);
  while True do
  begin
    if not ReadFile(St.Read, Buf[0], Length(Buf), Read, nil) then
      Break;
    if Read = 0 then
      Break;
    Off := Length(Acc);
    SetLength(Acc, Off + Integer(Read));
    Move(Buf[0], Acc[Off], Read);
    I := 0;
    while I < Length(Acc) do
      if Acc[I] = $0A then
      begin
        AddLine(I);
        Delete(Acc, 0, I + 1);
        I := 0;
      end
      else
        Inc(I);
  end;
  { The pipe closed: flush a trailing partial line, like BufRead's last
    read_until. }
  AddLine(Length(Acc));
end;

{ The child environment: everything inherited, minus the owner token, with
  FREEFALL_EXIT_WITH_APP=1 forced (parity with brain.rs command()). }
function FFBrainEnvBlock(out ABlock: TBytes): Boolean;
var
  Base: LPWSTR;
  P: PWideChar;
  S: string;
  Eq: Integer;
  SeenExit: Boolean;
  Buf: TBytes;

  procedure AddPair(const APair: string);
  var
    Off, L: Integer;
  begin
    Off := Length(Buf);
    L := Length(APair);
    SetLength(Buf, Off + L * 2 + 1);
    if L > 0 then
      Move(PWideChar(APair)^, Buf[Off], L * 2);
    Buf[Off + L * 2] := 0;
  end;

begin
  ABlock := nil;
  Base := GetEnvironmentStringsW;
  if Base = nil then
    Exit(False);
  try
    P := PWideChar(Base);
    SeenExit := False;
    while P^ <> #0 do
    begin
      SetString(S, P, -1);
      Inc(P, Length(S) + 1);
      Eq := Pos('=', S);
      if Eq > 1 then
      begin
        if Copy(S, 1, Eq - 1) = FFBrainOwnerTokenEnv then
          Continue;
        if Copy(S, 1, Eq - 1) = FFBrainExitEnv then
        begin
          AddPair(FFBrainExitEnv + '=1');
          SeenExit := True;
          Continue;
        end;
      end;
      AddPair(S);
    end;
    if not SeenExit then
      AddPair(FFBrainExitEnv + '=1');
    SetLength(Buf, Length(Buf) + 1);
    Buf[High(Buf)] := 0;
    ABlock := Buf;
    Result := True;
  finally
    FreeEnvironmentStringsW(Base);
  end;
end;

{ TFFStartedBrain }

constructor TFFStartedBrain.Create;
begin
  inherited Create;
  FProcess := 0;
  FStdinWrite := 0;
  FOutRead := 0;
  FErrRead := 0;
  FThreadCount := 0;
  FStopped := False;
  FLock := TCriticalSection.Create;
  FLines := TList<string>.Create;
end;

class function TFFStartedBrain.Start(const AAppName, ACommandLine,
  AHost: string; APort, AWaitMs: Integer; out ABrain: TFFStartedBrain;
  out AErr: string): Boolean;
var
  Brain: TFFStartedBrain;
begin
  ABrain := nil;
  AErr := '';
  Result := False;
  Brain := TFFStartedBrain.Create;
  if Brain.SpawnWatch(AAppName, ACommandLine, AHost, APort, AWaitMs,
    AErr) then
  begin
    ABrain := Brain;
    Exit(True);
  end;
  Brain.Free;
end;

procedure TFFStartedBrain.StartReader(ARead: THandle);
var
  St: PFFReaderState;
  Tid: DWORD;
begin
  New(St);
  St.Read := ARead;
  St.Lock := FLock;
  St.Lines := FLines;
  St.Keep := FFBrainKeepLines;
  SetLength(FThreads, FThreadCount + 1);
  SetLength(FStates, FThreadCount + 1);
  FThreads[FThreadCount] := CreateThread(nil, 0,
    TFNThreadStartRoutine(@FFReaderThread), St, 0, Tid);
  FStates[FThreadCount] := St;
  Inc(FThreadCount);
end;

function TFFStartedBrain.SpawnWatch(const AAppName, ACommandLine,
  AHost: string; APort, AWaitMs: Integer; out AErr: string): Boolean;
var
  K32: HMODULE;
  Fn: TFFCreateProcessW;
  Env: TBytes;
  EnvBuf: PByte;
  SI: STARTUPINFOW;
  PI: PROCESS_INFORMATION;
  SA: SECURITY_ATTRIBUTES;
  StdInChild, StdInParent: THandle;
  StdOutParent, StdOutChild: THandle;
  StdErrParent, StdErrChild: THandle;
  Code: DWORD;
  Watch: TStopwatch;
  AddrText: string;
  AppNamePtr: PWideChar;

  procedure CloseOpened;
  begin
    if StdInChild <> 0 then CloseHandle(StdInChild);
    if StdInParent <> 0 then CloseHandle(StdInParent);
    if StdOutParent <> 0 then CloseHandle(StdOutParent);
    if StdOutChild <> 0 then CloseHandle(StdOutChild);
    if StdErrParent <> 0 then CloseHandle(StdErrParent);
    if StdErrChild <> 0 then CloseHandle(StdErrChild);
  end;

begin
  AErr := '';
  Result := False;
  SA.nLength := SizeOf(SA);
  SA.lpSecurityDescriptor := nil;
  SA.bInheritHandle := True;
  AddrText := FFBrainAddrText(AHost, APort);
  if AAppName = '' then
    AppNamePtr := nil
  else
    AppNamePtr := PWideChar(AAppName);
  if not FFBrainEnvBlock(Env) then
  begin
    AErr := 'cannot start the bundled brain (' + AAppName +
      '): cannot build the environment block';
    Exit;
  end;
  StdInChild := 0;
  StdInParent := 0;
  StdOutParent := 0;
  StdOutChild := 0;
  StdErrParent := 0;
  StdErrChild := 0;
  EnvBuf := nil;
  if Length(Env) > 0 then
  begin
    GetMem(EnvBuf, Length(Env));
    Move(Env[0], EnvBuf^, Length(Env));
  end;
  try
    if not CreatePipe(StdInChild, StdInParent, @SA, 0) then
    begin
      AErr := 'cannot start the bundled brain (' + AAppName + '): ' +
        SysErrorMessage(GetLastError);
      Exit;
    end;
    if not CreatePipe(StdOutParent, StdOutChild, @SA, 0) then
    begin
      AErr := 'cannot start the bundled brain (' + AAppName + '): ' +
        SysErrorMessage(GetLastError);
      CloseOpened;
      Exit;
    end;
    if not CreatePipe(StdErrParent, StdErrChild, @SA, 0) then
    begin
      AErr := 'cannot start the bundled brain (' + AAppName + '): ' +
        SysErrorMessage(GetLastError);
      CloseOpened;
      Exit;
    end;
    FillChar(SI, SizeOf(SI), 0);
    SI.cb := SizeOf(SI);
    SI.dwFlags := STARTF_USESTDHANDLES;
    SI.hStdInput := StdInChild;
    SI.hStdOutput := StdOutChild;
    SI.hStdError := StdErrChild;
    K32 := GetModuleHandle('kernel32.dll');
    if K32 = 0 then
    begin
      AErr := 'cannot start the bundled brain (' + AAppName +
        '): kernel32.dll unavailable';
      CloseOpened;
      Exit;
    end;
    Fn := TFFCreateProcessW(GetProcAddress(K32, 'CreateProcessW'));
    if not Assigned(Fn) then
    begin
      AErr := 'cannot start the bundled brain (' + AAppName +
        '): CreateProcessW unavailable';
      CloseOpened;
      Exit;
    end;
    if not Fn(AppNamePtr, PWideChar(ACommandLine), nil, nil, True, 0,
      EnvBuf, nil, @SI, @PI) then
    begin
      AErr := 'cannot start the bundled brain (' + AAppName + '): ' +
        SysErrorMessage(GetLastError);
      CloseOpened;
      Exit;
    end;
    FProcess := PI.hProcess;
    CloseHandle(PI.hThread);
    CloseHandle(StdInChild);
    CloseHandle(StdOutChild);
    CloseHandle(StdErrChild);
    FStdinWrite := StdInParent;
    FOutRead := StdOutParent;
    FErrRead := StdErrParent;
    StartReader(FOutRead);
    StartReader(FErrRead);
  finally
    if EnvBuf <> nil then
      FreeMem(EnvBuf);
  end;
  { Wait for the listen, reporting an exit or a timeout with the brain's
    own output (parity with StartedBrain::start). }
  Watch := TStopwatch.StartNew;
  while True do
  begin
    if GetExitCodeProcess(FProcess, Code) and (Code <> STILL_ACTIVE) then
    begin
      Stop;
      AErr := 'the brain exited (' + FFBrainExitText(Code) +
        ') before it listened on ' + AddrText + '.' +
        FFBrainPrinted(Snapshot);
      Exit(False);
    end;
    if FFBrainListening(AHost, APort) then
      Exit(True);
    if Watch.ElapsedMilliseconds >= AWaitMs then
    begin
      Stop;
      AErr := 'the brain did not listen on ' + AddrText + ' within ' +
        IntToStr(AWaitMs div 1000) + ' s, so it was stopped.' +
        FFBrainPrinted(Snapshot);
      Exit(False);
    end;
    Sleep(FFBrainPollMs);
  end;
end;

function TFFStartedBrain.Snapshot: TArray<string>;
begin
  FLock.Enter;
  try
    Result := FLines.ToArray;
  finally
    FLock.Leave;
  end;
end;

function TFFStartedBrain.Notes: TArray<string>;
begin
  Result := FFBrainNotes(Snapshot);
end;

function TFFStartedBrain.Exited(out AWhy: string): Boolean;
var
  Code: DWORD;
begin
  AWhy := '';
  Result := False;
  if (FProcess = 0) or FStopped then
    Exit;
  if not GetExitCodeProcess(FProcess, Code) or (Code = STILL_ACTIVE) then
    Exit;
  Stop;
  AWhy := 'the brain exited (' + FFBrainExitText(Code) +
    ') during the run.' + FFBrainPrinted(Snapshot);
  Result := True;
end;

procedure TFFStartedBrain.Stop;
var
  I: Integer;
begin
  if FStopped then
    Exit;
  FStopped := True;
  { Closing our copy of stdin: the brain exits when its stdin closes
    (parity: dropping the child's stdin handle). }
  if FStdinWrite <> 0 then
  begin
    CloseHandle(FStdinWrite);
    FStdinWrite := 0;
  end;
  if FProcess <> 0 then
  begin
    TerminateProcess(FProcess, 0);
    WaitForSingleObject(FProcess, INFINITE);
  end;
  { Join the readers; they end once the pipes break. }
  for I := 0 to FThreadCount - 1 do
    if FThreads[I] <> 0 then
    begin
      WaitForSingleObject(FThreads[I], INFINITE);
      CloseHandle(FThreads[I]);
      FThreads[I] := 0;
      Dispose(FStates[I]);
      FStates[I] := nil;
    end;
  if FOutRead <> 0 then
  begin
    CloseHandle(FOutRead);
    FOutRead := 0;
  end;
  if FErrRead <> 0 then
  begin
    CloseHandle(FErrRead);
    FErrRead := 0;
  end;
end;

destructor TFFStartedBrain.Destroy;
begin
  Stop;
  if FProcess <> 0 then
  begin
    CloseHandle(FProcess);
    FProcess := 0;
  end;
  FLines.Free;
  FLock.Free;
  inherited;
end;

function FFEnsureBrain(const AUrl, AExe: string; AWaitMs: Integer;
  out ABrain: TFFStartedBrain; out AErr: string): Boolean;
var
  Host: string;
  Port: Integer;
  Python: string;
  Outcome: TFFEnsureOutcome;
begin
  ABrain := nil;
  AErr := '';
  if not FFBrainAddressFromUrl(AUrl, Host, Port, AErr) then
    Exit(False);
  Outcome := FFEnsureDecision(AUrl, AExe, FFBrainListening(Host, Port),
    Python, AErr);
  if Outcome = eoInvalidUrl then
    Exit(False);
  if (Outcome = eoAlreadyListening) or (Outcome = eoNoBundledBrain) then
    Exit(True);
  { Parity with ensure()'s eprintln: say what is about to happen. }
  Writeln('No brain is running at ' + FFBrainAddrText(Host, Port) +
    ': starting the bundled brain. It stops when this run ends.');
  Result := TFFStartedBrain.Start(Python,
    FFBrainCommandLine(Python, FFBrainCommandArgs(Host, Port)),
    Host, Port, AWaitMs, ABrain, AErr);
  if not Result then
    ABrain := nil;
end;

procedure InitWinsock;
var
  D: TWSAData;
begin
  FillChar(D, SizeOf(D), 0);
  if WSAStartup($0202, D) = 0 then
    FWinsockOk := True;
end;

initialization
  InitWinsock;

finalization
  if FWinsockOk then
    WSACleanup;

end.