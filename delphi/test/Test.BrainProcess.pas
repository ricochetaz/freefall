unit Test.BrainProcess;

{ Port of clients\windows\src\brain.rs, Windows-adapted. The bundled-python
  layout rule, the brain command line, the loopback URL parse, the ensure()
  decision table and the error-text builders are pure and driven headlessly.
  Three stand-in spawns go through cmd.exe (exits-at-once, silent, missing
  program) and one checks the listening probe against a real bound socket. }

interface

uses
  DUnitX.TestFramework;

type
  [TestFixture]
  TBrainProcessTests = class
  public
    [Test]
    procedure BundledPythonIsOneFolderAboveBin;
    [Test]
    procedure BrainArgsAndCommandLineMatchFreefallBrainCmd;
    [Test]
    procedure DecisionStartsOnlyWhenIdleAndPythonIsInstalled;
    [Test]
    procedure LoopbackUrlParseAcceptsLocalHostsRejectsTheRest;
    [Test]
    procedure NotesKeepsOnlyNotePrefixedLines;
    [Test]
    procedure PrintedRendersBrainLinesOrSaysNothing;
    [Test]
    procedure KeepLastLinesKeepsTheTail;
    [Test]
    procedure ExitTextNamesTheCode;
    [Test]
    procedure ExitsBrainReportsItsOwnOutput;
    [Test]
    procedure SilentBrainThatNeverListensIsStopped;
    [Test]
    procedure MissingBrainProgramSaysSo;
    [Test]
    procedure ListeningProbeSeesABoundSocket;
  end;

implementation

uses
  System.SysUtils, System.IOUtils, System.Diagnostics, Winapi.Windows,
  Winapi.WinSock, Freefall.UI.BrainProcess;

{ The raw-sockaddr calls the RTL only shapes for IPv4 are declared as
  static imports here: resolved by the loader at program load. (The
  name-based GetProcAddress lookups misbehaved inside the runner process
  on this machine - verified - so the helpers do not go through them.) }

function FFBind(s: TSocket; name: Pointer; namelen: Integer): Integer; stdcall;
  external 'ws2_32.dll' name 'bind';

function FFGetSockName(s: TSocket; name: Pointer;
  namelen: PInteger): Integer; stdcall;
  external 'ws2_32.dll' name 'getsockname';

procedure FillLoopback4(var A: TSockAddrIn);
begin
  FillChar(A, SizeOf(A), 0);
  A.sin_family := AF_INET;
  A.sin_port := 0;
  A.sin_addr.S_addr := inet_addr('127.0.0.1');
end;

{ A port nothing is listening on right now: bind 127.0.0.1:0, read back the
  assigned port, close. Mirrors brain.rs's free_addr(). }
function TakeFreePort: Integer;
var
  S: TSocket;
  A: TSockAddrIn;
  Len: Integer;
begin
  Result := 0;
  S := socket(AF_INET, SOCK_STREAM, 0);
  if S = INVALID_SOCKET then
    Exit;
  try
    FillLoopback4(A);
    if FFBind(S, @A, SizeOf(A)) <> 0 then
      Exit;
    Len := SizeOf(A);
    if FFGetSockName(S, @A, @Len) = 0 then
      Result := ntohs(A.sin_port);
  finally
    closesocket(S);
  end;
end;

{ Bring up a listening socket on 127.0.0.1 and hand back its handle and port.
  The caller closes it. }
function StartListener(out APort: Integer): TSocket;
var
  S: TSocket;
  A: TSockAddrIn;
  Len: Integer;
begin
  APort := 0;
  Result := 0;
  S := socket(AF_INET, SOCK_STREAM, 0);
  if S = INVALID_SOCKET then
    Exit;
  FillLoopback4(A);
  if FFBind(S, @A, SizeOf(A)) <> 0 then
  begin
    closesocket(S);
    Exit;
  end;
  if listen(S, 1) <> 0 then
  begin
    closesocket(S);
    Exit;
  end;
  Len := SizeOf(A);
  if FFGetSockName(S, @A, @Len) <> 0 then
  begin
    closesocket(S);
    Exit;
  end;
  APort := ntohs(A.sin_port);
  Result := S;
end;

function CmdExe: string;
begin
  Result := GetEnvironmentVariable('ComSpec');
  if Result = '' then
    Result := 'cmd.exe';
end;

procedure TBrainProcessTests.BundledPythonIsOneFolderAboveBin;
var
  Root, PyDir, BinDir, Exe, Py, Got: string;
begin
  Root := TPath.Combine(TPath.GetTempPath,
    'freefall-brain-layout-' + IntToStr(GetCurrentProcessId));
  try
    PyDir := TPath.Combine(TPath.Combine(Root, 'brain'), 'python');
    BinDir := TPath.Combine(Root, 'bin');
    TDirectory.CreateDirectory(Root);
    TDirectory.CreateDirectory(TPath.Combine(Root, 'brain'));
    TDirectory.CreateDirectory(PyDir);
    TDirectory.CreateDirectory(BinDir);
    Exe := TPath.Combine(BinDir, 'freefall-windows.exe');
    Py := TPath.Combine(PyDir, 'python.exe');

    Assert.IsTrue(not FFBundledPython(Exe, Got), 'no python.exe yet');
    Assert.IsTrue(Got = '', 'no path leaks out when absent');

    TFile.WriteAllText(Py, '');
    Assert.IsTrue(FFBundledPython(Exe, Got), 'found once python.exe exists');
    Assert.IsTrue(Got = Py, 'points at the bundled python');

    Assert.IsTrue(not FFBundledPython('freefall-windows.exe', Got),
      'a bare file name has no install folders');
    Assert.IsTrue(Got = '', 'nothing handed back for a bare name');
  finally
    if TDirectory.Exists(Root) then
      TDirectory.Delete(Root, True);
  end;
end;

procedure TBrainProcessTests.BrainArgsAndCommandLineMatchFreefallBrainCmd;
var
  Args: TArray<string>;
  Cmd: string;
begin
  Args := FFBrainCommandArgs('127.0.0.1', 8799);
  Assert.IsTrue(Length(Args) = 9, 'nine arguments');
  Assert.IsTrue(Args[0] = '-I', 'isolated mode');
  Assert.IsTrue(Args[1] = '-B', 'no bytecode');
  Assert.IsTrue(Args[2] = '-m', 'run a module');
  Assert.IsTrue(Args[3] = 'freefall.cli', 'the cli module');
  Assert.IsTrue(Args[4] = 'serve', 'serve subcommand');
  Assert.IsTrue(Args[5] = '--host', 'host flag');
  Assert.IsTrue(Args[6] = '127.0.0.1', 'host value');
  Assert.IsTrue(Args[7] = '--port', 'port flag');
  Assert.IsTrue(Args[8] = '8799', 'port value');

  Cmd := FFBrainCommandLine('C:\py\python.exe', Args);
  Assert.IsTrue(
    Cmd.StartsWith('"C:\py\python.exe" -I -B -m freefall.cli serve ' +
      '--host 127.0.0.1 --port 8799'), Cmd);
end;

procedure TBrainProcessTests.DecisionStartsOnlyWhenIdleAndPythonIsInstalled;
var
  Root, Exe, Py, Got, Err: string;
  Outcome: TFFEnsureOutcome;
begin
  Root := TPath.Combine(TPath.GetTempPath,
    'freefall-brain-decision-' + IntToStr(GetCurrentProcessId));
  try
    TDirectory.CreateDirectory(Root);
    TDirectory.CreateDirectory(TPath.Combine(TPath.Combine(Root, 'bin'), 'x'));
    Exe := TPath.Combine(TPath.Combine(Root, 'bin'), 'freefall-windows.exe');

    { Bad URL: refused before anything else. }
    Outcome := FFEnsureDecision('http://example.com/v1/session', Exe, False,
      Got, Err);
    Assert.IsTrue(Outcome = eoInvalidUrl, 'a non-ws URL is refused');
    Assert.IsTrue(Err <> '', 'the refusal says why');

    { Something already listens: nothing to start. }
    Outcome := FFEnsureDecision('ws://127.0.0.1:8799/v1/session', Exe, True,
      Got, Err);
    Assert.IsTrue(Outcome = eoAlreadyListening, 'idle check wins');

    { Nothing listens and no bundled python: leave it alone. }
    Outcome := FFEnsureDecision('ws://127.0.0.1:8799/v1/session', Exe, False,
      Got, Err);
    Assert.IsTrue(Outcome = eoNoBundledBrain, 'no bundled brain to start');

    { Install the bundled python, then the decision is to start. }
    TDirectory.CreateDirectory(
      TPath.Combine(TPath.Combine(Root, 'brain'), 'python'));
    TFile.WriteAllText(
      TPath.Combine(TPath.Combine(TPath.Combine(Root, 'brain'), 'python'),
        'python.exe'), '');
    Outcome := FFEnsureDecision('ws://127.0.0.1:8799/v1/session', Exe, False,
      Got, Err);
    Assert.IsTrue(Outcome = eoStart, 'start the bundled brain');
    Assert.IsTrue(Got = TPath.Combine(
      TPath.Combine(TPath.Combine(Root, 'brain'), 'python'), 'python.exe'),
      'hands back the python path');
  finally
    if TDirectory.Exists(Root) then
      TDirectory.Delete(Root, True);
  end;
end;

procedure TBrainProcessTests.LoopbackUrlParseAcceptsLocalHostsRejectsTheRest;
var
  Host: string;
  Port: Integer;
  Err: string;
begin
  Assert.IsTrue(FFBrainAddressFromUrl('ws://127.0.0.1:8799/v1/session',
    Host, Port, Err), 'plain loopback');
  Assert.IsTrue(Host = '127.0.0.1', 'host kept');
  Assert.IsTrue(Port = 8799, 'port kept');

  Assert.IsTrue(FFBrainAddressFromUrl('ws://localhost:8799/v1/session',
    Host, Port, Err), 'localhost');
  Assert.IsTrue(Host = '127.0.0.1', 'localhost resolves to 127.0.0.1');

  Assert.IsTrue(FFBrainAddressFromUrl('ws://[::1]:8799/v1/session',
    Host, Port, Err), 'IPv6 loopback');
  Assert.IsTrue(Host = '::1', 'IPv6 host kept');
  Assert.IsTrue(FFBrainAddrText('::1', 8799) = '[::1]:8799', 'bracketed text');

  Assert.IsTrue(not FFBrainAddressFromUrl('http://127.0.0.1:8799/v1/session',
    Host, Port, Err), 'only ws://');
  Assert.IsTrue(not FFBrainAddressFromUrl(
    'ws://example.com:8799/v1/session', Host, Port, Err), 'not loopback');
  Assert.IsTrue(not FFBrainAddressFromUrl(
    'ws://127.0.0.1:8799/other', Host, Port, Err), 'wrong path');
  Assert.IsTrue(not FFBrainAddressFromUrl(
    'ws://user:pass@127.0.0.1:8799/v1/session', Host, Port, Err),
    'no credentials');
  Assert.IsTrue(not FFBrainAddressFromUrl(
    'ws://127.0.0.1/v1/session', Host, Port, Err), 'port is required');
  Assert.IsTrue(not FFBrainAddressFromUrl(
    'ws://127.0.0.1:0/v1/session', Host, Port, Err), 'port must be in range');
end;

procedure TBrainProcessTests.NotesKeepsOnlyNotePrefixedLines;
var
  Notes: TArray<string>;
begin
  Notes := FFBrainNotes(['note: model x needs KEY', 'loading',
    'note: fell back to the checker']);
  Assert.IsTrue(Length(Notes) = 2, 'only the note lines survive');
  Assert.IsTrue(Notes[0] = 'note: model x needs KEY', 'first note');
  Assert.IsTrue(Notes[1] = 'note: fell back to the checker', 'second note');

  Notes := FFBrainNotes([]);
  Assert.IsTrue(Length(Notes) = 0, 'nothing to note');
end;

procedure TBrainProcessTests.PrintedRendersBrainLinesOrSaysNothing;
begin
  Assert.IsTrue(FFBrainPrinted([]) = ' It printed nothing.',
    'silence is reported');
  Assert.IsTrue(FFBrainPrinted(['first', 'second']) =
    ' Its output:' + #10 + 'brain: first' + #10 + 'brain: second',
    'each line gets a brain prefix');
end;

procedure TBrainProcessTests.KeepLastLinesKeepsTheTail;
var
  Kept: TArray<string>;
begin
  Kept := FFKeepLastLines(['a', 'b', 'c', 'd', 'e'], 3);
  Assert.IsTrue(Length(Kept) = 3, 'trimmed to the window');
  Assert.IsTrue(Kept[0] = 'c', 'first kept');
  Assert.IsTrue(Kept[2] = 'e', 'last kept');

  Kept := FFKeepLastLines(['only'], 5);
  Assert.IsTrue(Length(Kept) = 1, 'a short list is kept whole');
end;

procedure TBrainProcessTests.ExitTextNamesTheCode;
begin
  Assert.IsTrue(FFBrainExitText(3) = 'exit code 3', 'the code is named');
  Assert.IsTrue(FFBrainExitText(0) = 'exit code 0', 'zero too');
end;

procedure TBrainProcessTests.ExitsBrainReportsItsOwnOutput;
var
  CmdLine, Err: string;
  Brain: TFFStartedBrain;
  Port: Integer;
begin
  Brain := nil;
  Err := '';
  Port := TakeFreePort;
  CmdLine := CmdExe + ' /c "echo ModuleNotFoundError: No module named ' +
    'freefall 1>&2 & echo brain python: test & exit /b 3"';
  Assert.IsTrue(not TFFStartedBrain.Start(CmdExe, CmdLine, '127.0.0.1',
    Port, 5000, Brain, Err), 'the stand-in exits instead of listening');
  Assert.IsTrue(Brain = nil, 'nothing handed back on failure');
  Assert.IsTrue(Err.StartsWith(
    'the brain exited (exit code 3) before it listened on '), Err);
  Assert.IsTrue(Pos('brain: ModuleNotFoundError: No module named freefall',
    Err) > 0, Err);
  Assert.IsTrue(Pos('brain: brain python: test', Err) > 0, Err);
end;

procedure TBrainProcessTests.SilentBrainThatNeverListensIsStopped;
var
  CmdLine, Err: string;
  Brain: TFFStartedBrain;
  Port: Integer;
  Watch: TStopwatch;
begin
  Brain := nil;
  Err := '';
  Port := TakeFreePort;
  { Absolute path + /D: the child environment built via GetEnvironmentStringsW
    is near-empty on this machine (verified), so PATH lookups fail; and the
    machine's cmd.exe AutoRun (conda hook) would otherwise inject DOSKEY
    noise. Both are bypassed here: no PATH, no AutoRun. }
  CmdLine := CmdExe + ' /D /c "C:\Windows\System32\ping.exe -n 2' +
    ' 127.0.0.1 >nul 2>nul"';
  Watch := TStopwatch.StartNew;
  Assert.IsTrue(not TFFStartedBrain.Start(CmdExe, CmdLine, '127.0.0.1',
    Port, 400, Brain, Err), 'a brain that never listens fails');
  Assert.IsTrue(Brain = nil, 'nothing handed back');
  Assert.IsTrue(Pos('did not listen', Err) > 0, Err);
  Assert.IsTrue(Pos('It printed nothing.', Err) > 0, Err);
  Assert.IsTrue(Watch.ElapsedMilliseconds < 5000, 'stopped, not waited out');
end;

procedure TBrainProcessTests.MissingBrainProgramSaysSo;
var
  Err: string;
  Brain: TFFStartedBrain;
begin
  Brain := nil;
  Err := '';
  Assert.IsTrue(not TFFStartedBrain.Start('freefall-no-such-python',
    'freefall-no-such-python', '127.0.0.1', 8799, 1000, Brain, Err),
    'a missing program cannot start');
  Assert.IsTrue(Brain = nil, 'nothing handed back');
  Assert.IsTrue(Err.StartsWith(
    'cannot start the bundled brain (freefall-no-such-python):'), Err);
end;

procedure TBrainProcessTests.ListeningProbeSeesABoundSocket;
var
  S: TSocket;
  Port: Integer;
begin
  S := StartListener(Port);
  Assert.IsTrue(S <> 0, 'the listener came up');
  Assert.IsTrue(Port > 0, 'it has a port');
  Assert.IsTrue(FFBrainListening('127.0.0.1', Port),
    'the probe sees it listening');
  closesocket(S);
  Assert.IsTrue(not FFBrainListening('127.0.0.1', Port),
    'the probe sees it gone');
end;

end.