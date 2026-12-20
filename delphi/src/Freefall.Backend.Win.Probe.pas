unit Freefall.Backend.Win.Probe;

{ Process identity and the top-level window list, ported from
  clients/windows/src/win/probe.rs plus the pure decisions of
  clients/windows/src/winlist.rs. The raw reads (OpenProcess +
  GetProcessTimes, EnumWindows, GetWindowThreadProcessId, IsWindowVisible,
  IsIconic, DwmGetWindowAttribute with DWMWA_CLOAKED /
  DWMWA_EXTENDED_FRAME_BOUNDS, GetClassNameW, EnumChildWindows for Store
  app frames, the process image path) live here; the attribution rules are
  pure records in, records out, so tests cover them headless.

  A Store app frame (ApplicationFrameWindow) belongs to the app's own
  process through its CoreWindow child, so binding Calculator never binds
  the frame host that draws every Store app; any other program can
  register that class name, so the re-attribution only happens when the
  frame's own process is ApplicationFrameHost.exe (public #75). A
  suspended frame's CoreWindow child is gone and it stays with the host.
  The image path pins a pid to one process instance (pid plus creation
  time); a process counts as alive only while a zero-timeout wait on its
  handle times out (a handle outlives the process; signalled means
  exited). Windows Terminal holds many tabs, each running its own
  program, so Private mode refuses it outright (public #919). }

interface

uses
  System.SysUtils, Winapi.Windows, Winapi.DwmApi,
  Freefall.Protocol.Types, Freefall.Privacy,
  Freefall.Backend.Win.WindowList;

const
  { The frame every Store (UWP) app is drawn in, its own window inside it,
    and the process that draws every frame. }
  FF_FRAME_HOST_CLASS = 'ApplicationFrameWindow';
  FF_CORE_WINDOW_CLASS = 'Windows.UI.Core.CoreWindow';
  FF_FRAME_HOST_IMAGE = 'ApplicationFrameHost.exe';

  { The console host Private mode never binds (public #919). }
  FF_TERMINAL_NAME = 'WindowsTerminal';

  { Access rights probe.rs opens with, and the names Winapi does not carry. }
  FF_PROCESS_QUERY_LIMITED_INFORMATION = $1000;
  FF_PROCESS_SYNCHRONIZE = $00100000;
  FF_PROCESS_NAME_WIN32 = 0;
  FF_WAIT_TIMEOUT = $102;

type
  { One child of a Store app frame: its class, process and handle. }
  TFFHostedChild = record
    WinClass: string;
    Pid: Cardinal;
    Hwnd: NativeInt;
  end;

  { One top-level window as EnumWindows reports it, in z-order (topmost
    first). Hwnd is an integer so the pure side stays OS-neutral. }
  TFFRawWindow = record
    Hwnd: NativeInt;
    Pid: Cardinal;
    Visible: Boolean;
    { DWMWA_CLOAKED: on another virtual desktop, or a suspended UWP frame. }
    Cloaked: Boolean;
    Iconic: Boolean;
    { WS_EX_TOOLWINDOW without WS_EX_APPWINDOW (tooltips and floating
      palettes still count: they are the app's pixels; only invisible
      ones are dropped). }
    Tool: Boolean;
    { DWMWA_EXTENDED_FRAME_BOUNDS [left, top, right, bottom] in physical
      pixels, without the invisible resize borders. }
    Bounds: TFFInt4;
    { GetClassNameW. }
    WinClass: string;
    { A Store app frame's child windows; empty otherwise. }
    Hosted: TArray<TFFHostedChild>;
    { The window's own process image is ApplicationFrameHost.exe (read
      only for windows of FF_FRAME_HOST_CLASS). }
    FrameHost: Boolean;
  end;

  { The app process and UI Automation window a top-level window belongs to. }
  TFFOwner = record
    Pid: Cardinal;
    Hwnd: NativeInt;
  end;

  { One window with its process instance, as FFWindowInfos reports it. }
  TFFWindowEntry = record
    Hwnd: NativeInt;
    { The window UI Automation starts from: for a Store frame the app's own
      CoreWindow child, otherwise the window itself (win/ax.rs owner_of). }
    OwnerHwnd: NativeInt;
    Info: TFFWindowInfo;
  end;

  { A Private-mode window rect in paint order (bottom first). }
  TFFPaintEntry = record
    Hwnd: NativeInt;
    Rect: TFFRect4;
  end;

  { Callback seams, mirroring the Rust closures: the process creation time
    (False when the pid is gone, exited or unreadable), and the full image
    path (False when unreadable). }
  TFFStartTimeFn = reference to function(APid: Cardinal;
    out AStartTime: UInt64): Boolean;
  TFFImagePathFn = reference to function(APid: Cardinal;
    out APath: string): Boolean;

{ QueryFullProcessImageNameW - the full image path a process runs from. }
function QueryFullProcessImageNameW(hProcess: THandle; dwFlags: DWORD;
  lpExeName: LPWSTR; lpdwSize: PDWORD): BOOL; stdcall;
  external kernel32 name 'QueryFullProcessImageNameW';

{ A FILETIME (100 ns ticks since 1601) as one number: the process creation
  time that pins a pid to one process instance. }
function FFFileTime(ALow: Cardinal; AHigh: Cardinal): UInt64;

{ The image path names the Store frame host (any folder, any case). }
function FFIsFrameHostImage(const AImagePath: string): Boolean;

{ The app process a top-level window belongs to, and the window UI
  Automation starts from. A Store app frame is attributed to the app's own
  process through its CoreWindow child; only a window whose class is the
  frame's and whose process is ApplicationFrameHost.exe is re-attributed. }
function FFOwnerWindow(const AWindow: TFFRawWindow): TFFOwner;

{ Visible windows (not cloaked, not minimized) with their owning app
  instance; windows whose process start time cannot be read are left out
  (they can never match a binding). Order kept: topmost first. }
procedure FFWindowInfos(const ARaws: TArray<TFFRawWindow>;
  const AStartTime: TFFStartTimeFn; out AList: TArray<TFFWindowEntry>);

{ The target's windows to capture in Private mode, bottom first (paint
  order), so where two of its windows overlap the upper one wins. }
procedure FFPaintOrder(const AList: TArray<TFFWindowEntry>;
  const ABinding: TFFTargetBinding; out AOrder: TArray<TFFPaintEntry>);

{ The first non-zero window of ACandidates, else AFallback (the target's
  topmost window). Background keys go there. }
function FFFirstWindow(const ACandidates: TArray<NativeInt>;
  AFallback: NativeInt): NativeInt;

{ `--private NAME`: the executable's file stem, case-insensitive (notepad,
  Notepad.exe and a full path all match notepad.exe). }
function FFExeMatches(const AImagePath: string; const AName: string): Boolean;

{ Pick the app instance for `--private NAME`: the process of the topmost
  visible window whose executable matches. AImage answers the image path
  of a pid. Windows Terminal is refused outright (public #919); a program
  running inside Windows Terminal gets the conhost hint. Mirrors
  winlist::find_target. }
function FFFindTarget(const AList: TArray<TFFWindowEntry>; const AName: string;
  const AImage: TFFImagePathFn; out ABinding: TFFTargetBinding;
  out AErr: string): Boolean;

{ ---- the raw Win32 reads (win/probe.rs) ---- }

{ The creation time of a running process (FILETIME ticks); False when the
  pid is gone, has exited, or cannot be opened. No memoization across
  calls: a pid that died and was reused must answer with the new
  instance's time, which is what the frame guard and the owner checks
  rely on (Rust memoizes only inside one enumeration pass, in win/ax.rs). }
function FFStartTimeRaw(APid: Cardinal; out AStartTime: UInt64): Boolean;

{ Full image path of a process (for `--private NAME`). }
function FFImagePathRaw(APid: Cardinal; out APath: string): Boolean;

{ The process of a window; an invalid hwnd yields pid 0. }
function FFPidOf(AHwnd: HWND): Cardinal;

{ GetClassNameW of a window; a stale handle yields ''. }
function FFClassName(AHwnd: HWND): string;

{ The app process and UI Automation window a live top-level window belongs
  to, reading its class, children and frame-host image here and then the
  pure FFOwnerWindow. }
function FFOwnerOf(AHwnd: HWND): TFFOwner;

{ Every top-level window, topmost first (EnumWindows order). }
function FRawWindows: TArray<TFFRawWindow>;

{ Visible top-level windows with their app instance, topmost first. }
function FFWindows: TArray<TFFWindowEntry>;

{ The real process probe for the frame guard and the owner checks. }
type
  TFFWinProbe = class(TInterfacedObject, IFFProcessProbe)
  public
    function StartTime(APid: Cardinal; out AStartTime: UInt64): Boolean;
  end;

implementation

const
  FF_ENUM_GROW = 128;

var
  FEnumHwnds: TArray<HWND>;
  FEnumCount: Integer;

function FFFileTime(ALow: Cardinal; AHigh: Cardinal): UInt64;
begin
  Result := (UInt64(AHigh) shl 32) or UInt64(ALow);
end;

function FFFileNamePart(const APath: string): string;
var
  I: Integer;
begin
  Result := APath;
  for I := Length(APath) downto 1 do
    if (APath[I] = '\') or (APath[I] = '/') then
      Exit(Copy(APath, I + 1, MaxInt));
end;

{ Rust strips ".exe" and ".EXE" exactly (case-sensitive, both spellings). }
function FFStripExe(const APath: string): string;
begin
  if Length(APath) >= 4 then
  begin
    if Copy(APath, Length(APath) - 3, 4) = '.exe' then
      Exit(Copy(APath, 1, Length(APath) - 4));
    if Copy(APath, Length(APath) - 3, 4) = '.EXE' then
      Exit(Copy(APath, 1, Length(APath) - 4));
  end;
  Result := APath;
end;

function FFIsFrameHostImage(const AImagePath: string): Boolean;
begin
  Result := SameText(FFFileNamePart(AImagePath), FF_FRAME_HOST_IMAGE);
end;

function FFExeMatches(const AImagePath: string; const AName: string): Boolean;
var
  Stem: string;
  Want: string;
begin
  Stem := FFStripExe(FFFileNamePart(AImagePath));
  Want := FFStripExe(FFFileNamePart(AName));
  Result := (Want <> '') and SameText(Stem, Want);
end;

{ Rust's Debug form of a str: quoted, with " and \ escaped. }
function FFDebugStr(const AStr: string): string;
var
  I: Integer;
begin
  Result := '"';
  for I := 1 to Length(AStr) do
  begin
    if (AStr[I] = '"') or (AStr[I] = '\') then
      Result := Result + '\' + AStr[I]
    else
      Result := Result + AStr[I];
  end;
  Result := Result + '"';
end;

function FFOwnerWindow(const AWindow: TFFRawWindow): TFFOwner;
var
  I: Integer;
begin
  if (AWindow.WinClass = FF_FRAME_HOST_CLASS) and AWindow.FrameHost then
    for I := 0 to High(AWindow.Hosted) do
      if (AWindow.Hosted[I].WinClass = FF_CORE_WINDOW_CLASS)
        and (AWindow.Hosted[I].Pid <> AWindow.Pid) then
      begin
        Result.Pid := AWindow.Hosted[I].Pid;
        Result.Hwnd := AWindow.Hosted[I].Hwnd;
        Exit;
      end;
  Result.Pid := AWindow.Pid;
  Result.Hwnd := AWindow.Hwnd;
end;

procedure FFWindowInfos(const ARaws: TArray<TFFRawWindow>;
  const AStartTime: TFFStartTimeFn; out AList: TArray<TFFWindowEntry>);
var
  I: Integer;
  W: TFFRawWindow;
  Owner: TFFOwner;
  StartTime: UInt64;
  E: TFFWindowEntry;
begin
  SetLength(AList, 0);
  for I := 0 to High(ARaws) do
  begin
    W := ARaws[I];
    if not W.Visible then
      Continue;
    Owner := FFOwnerWindow(W);
    StartTime := 0;
    if not AStartTime(Owner.Pid, StartTime) then
      Continue;
    E.Hwnd := W.Hwnd;
    E.OwnerHwnd := Owner.Hwnd;
    E.Info.Owner.Pid := Owner.Pid;
    E.Info.Owner.StartTime := StartTime;
    E.Info.Rect[0] := W.Bounds[0];
    E.Info.Rect[1] := W.Bounds[1];
    E.Info.Rect[2] := W.Bounds[2] - W.Bounds[0];
    E.Info.Rect[3] := W.Bounds[3] - W.Bounds[1];
    E.Info.OnScreen := W.Visible and (not W.Cloaked) and (not W.Iconic)
      and (W.Bounds[2] > W.Bounds[0]) and (W.Bounds[3] > W.Bounds[1]);
    SetLength(AList, Length(AList) + 1);
    AList[High(AList)] := E;
  end;
end;

procedure FFPaintOrder(const AList: TArray<TFFWindowEntry>;
  const ABinding: TFFTargetBinding; out AOrder: TArray<TFFPaintEntry>);
var
  I: Integer;
  P: TFFPaintEntry;
begin
  SetLength(AOrder, 0);
  for I := High(AList) downto 0 do
    if (AList[I].Info.Owner.Pid = ABinding.Pid)
      and (AList[I].Info.Owner.StartTime = ABinding.StartTime)
      and AList[I].Info.OnScreen then
    begin
      P.Hwnd := AList[I].Hwnd;
      P.Rect := AList[I].Info.Rect;
      SetLength(AOrder, Length(AOrder) + 1);
      AOrder[High(AOrder)] := P;
    end;
end;

function FFFirstWindow(const ACandidates: TArray<NativeInt>;
  AFallback: NativeInt): NativeInt;
var
  I: Integer;
begin
  for I := 0 to High(ACandidates) do
    if ACandidates[I] <> 0 then
      Exit(ACandidates[I]);
  Result := AFallback;
end;

function FFFindTarget(const AList: TArray<TFFWindowEntry>; const AName: string;
  const AImage: TFFImagePathFn; out ABinding: TFFTargetBinding;
  out AErr: string): Boolean;
var
  I: Integer;
  Pid: Cardinal;
  Path: string;
  TerminalVisible: Boolean;
begin
  Result := False;
  AErr := '';
  ABinding.Pid := 0;
  ABinding.StartTime := 0;

  { Windows Terminal holds many tabs, each running its own program, so
    binding it could show or type into the wrong tab: refused outright,
    whatever windows are on screen (public #919). }
  if FFExeMatches(AName, FF_TERMINAL_NAME) then
  begin
    AErr := 'Private mode cannot share Windows Terminal: its tabs can hold '
      + 'other programs, so the agent could see or type into the wrong one. '
      + 'Start the shell in a console window of its own (for example '
      + 'conhost.exe powershell) and name the shell instead '
      + '(--private powershell)';
    Exit;
  end;

  for I := 0 to High(AList) do
  begin
    if not AList[I].Info.OnScreen then
      Continue;
    Pid := AList[I].Info.Owner.Pid;
    Path := '';
    if AImage(Pid, Path) and FFExeMatches(Path, AName) then
    begin
      ABinding := AList[I].Info.Owner;
      Exit(True);
    end;
  end;

  { Windows Terminal draws cmd, PowerShell and every other console program
    it hosts, so those have no window of their own and `--private cmd`
    finds nothing (public #919). Binding Terminal instead would share
    every Terminal window and every tab, other programs included, so the
    hint never suggests it. }
  TerminalVisible := False;
  for I := 0 to High(AList) do
    if AList[I].Info.OnScreen then
    begin
      Pid := AList[I].Info.Owner.Pid;
      Path := '';
      if AImage(Pid, Path) and FFExeMatches(Path, FF_TERMINAL_NAME) then
      begin
        TerminalVisible := True;
        Break;
      end;
    end;

  AErr := 'no visible window of an app named ' + FFDebugStr(AName)
    + '; start it first';
  if TerminalVisible then
    AErr := AErr + '. If it runs in Windows Terminal, Private mode cannot '
      + 'share it: Windows Terminal shows it inside a window whose tabs can '
      + 'hold other programs. Start it in a console window of its own '
      + '(conhost.exe ' + FFFileNamePart(AName) + ') and try again';
end;

function FFStartTimeRaw(APid: Cardinal; out AStartTime: UInt64): Boolean;
var
  H: THandle;
  Created: TFileTime;
  Exited: TFileTime;
  Kernel: TFileTime;
  User: TFileTime;
begin
  AStartTime := 0;
  Result := False;
  if APid = 0 then
    Exit;
  { Query access plus SYNCHRONIZE (to tell a live process from an exited
    one); the handle is owned here and closed once. }
  H := OpenProcess(FF_PROCESS_QUERY_LIMITED_INFORMATION
    or FF_PROCESS_SYNCHRONIZE, False, APid);
  if H = 0 then
    Exit;
  try
    { A process object outlives its process while anyone holds a handle.
      Signalled means exited. (GetProcessTimes' exit time is undefined
      while the process runs, so it cannot answer this.) }
    if WaitForSingleObject(H, 0) <> FF_WAIT_TIMEOUT then
      Exit;
    if not GetProcessTimes(H, Created, Exited, Kernel, User) then
      Exit;
    AStartTime := FFFileTime(Created.dwLowDateTime, Created.dwHighDateTime);
    Result := AStartTime <> 0;
  finally
    CloseHandle(H);
  end;
end;

function FFImagePathRaw(APid: Cardinal; out APath: string): Boolean;
var
  H: THandle;
  Buf: array[0..1023] of WideChar;
  Len: DWORD;
begin
  APath := '';
  Result := False;
  if APid = 0 then
    Exit;
  H := OpenProcess(FF_PROCESS_QUERY_LIMITED_INFORMATION, False, APid);
  if H = 0 then
    Exit;
  try
    FillChar(Buf[0], SizeOf(Buf), 0);
    Len := Length(Buf);
    if not QueryFullProcessImageNameW(H, FF_PROCESS_NAME_WIN32,
        PWideChar(@Buf[0]), @Len) then
      Exit;
    if Integer(Len) > Length(Buf) then
      Len := Length(Buf);
    if Len > 0 then
    begin
      SetString(APath, PWideChar(@Buf[0]), Integer(Len));
      Result := True;
    end;
  finally
    CloseHandle(H);
  end;
end;

function FFPidOf(AHwnd: HWND): Cardinal;
var
  Pid: DWORD;
begin
  Pid := 0;
  { An invalid hwnd yields pid 0. }
  GetWindowThreadProcessId(AHwnd, Pid);
  Result := Pid;
end;

function FFClassName(AHwnd: HWND): string;
var
  Buf: array[0..255] of WideChar;
  N: Integer;
begin
  FillChar(Buf[0], SizeOf(Buf), 0);
  N := GetClassNameW(AHwnd, PWideChar(@Buf[0]), Length(Buf));
  if N < 0 then
    N := 0;
  if N > Length(Buf) then
    N := Length(Buf);
  if N = 0 then
    Exit('');
  SetString(Result, PWideChar(@Buf[0]), N);
end;

function FFCollectHwnd(AHwnd: HWND; ALParam: LPARAM): BOOL; stdcall;
begin
  if FEnumCount = Length(FEnumHwnds) then
    SetLength(FEnumHwnds, FEnumCount + FF_ENUM_GROW);
  FEnumHwnds[FEnumCount] := AHwnd;
  Inc(FEnumCount);
  Result := True;
end;

function FFHostedChildren(AHwnd: HWND; const AWinClass: string): TArray<TFFHostedChild>;
var
  I: Integer;
  C: TFFHostedChild;
begin
  SetLength(Result, 0);
  if AWinClass <> FF_FRAME_HOST_CLASS then
    Exit;
  { The callback only pushes into FEnumHwnds, which outlives the call. }
  FEnumCount := 0;
  SetLength(FEnumHwnds, 0);
  EnumChildWindows(AHwnd, @FFCollectHwnd, 0);
  SetLength(Result, FEnumCount);
  for I := 0 to FEnumCount - 1 do
  begin
    C.WinClass := FFClassName(FEnumHwnds[I]);
    C.Pid := FFPidOf(FEnumHwnds[I]);
    C.Hwnd := NativeInt(FEnumHwnds[I]);
    Result[I] := C;
  end;
end;

function FFOwnerOf(AHwnd: HWND): TFFOwner;
var
  W: TFFRawWindow;
  Path: string;
begin
  W.Hwnd := NativeInt(AHwnd);
  W.Pid := FFPidOf(AHwnd);
  W.WinClass := FFClassName(AHwnd);
  W.Visible := False;
  W.Cloaked := False;
  W.Iconic := False;
  W.Tool := False;
  W.Bounds[0] := 0;
  W.Bounds[1] := 0;
  W.Bounds[2] := 0;
  W.Bounds[3] := 0;
  W.Hosted := FFHostedChildren(AHwnd, W.WinClass);
  if W.WinClass = FF_FRAME_HOST_CLASS then
  begin
    Path := '';
    W.FrameHost := FFImagePathRaw(W.Pid, Path) and FFIsFrameHostImage(Path);
  end
  else
    W.FrameHost := False;
  Result := FFOwnerWindow(W);
end;

function FFReadRawWindow(AHwnd: HWND): TFFRawWindow;
var
  Cloaked: DWORD;
  Ex: Int64;
  R: TRect;
  Path: string;
begin
  { Read-only queries on a window handle; a stale handle fails harmlessly. }
  Result.Hwnd := NativeInt(AHwnd);
  Result.Pid := FFPidOf(AHwnd);
  Result.WinClass := FFClassName(AHwnd);
  Result.Hosted := FFHostedChildren(AHwnd, Result.WinClass);
  Result.Visible := IsWindowVisible(AHwnd);
  Cloaked := 0;
  Result.Cloaked := (DwmGetWindowAttribute(AHwnd, FF_DWMWA_CLOAKED,
    @Cloaked, SizeOf(Cloaked)) = S_OK) and (Cloaked <> 0);
  Result.Iconic := IsIconic(AHwnd);
  ZeroMemory(@R, SizeOf(R));
  if not FFWindowPhysicalBounds(AHwnd, R) then
  begin
    R.Left := 0;
    R.Top := 0;
    R.Right := 0;
    R.Bottom := 0;
  end;
  Result.Bounds[0] := R.Left;
  Result.Bounds[1] := R.Top;
  Result.Bounds[2] := R.Right;
  Result.Bounds[3] := R.Bottom;
  if Result.WinClass = FF_FRAME_HOST_CLASS then
  begin
    Path := '';
    Result.FrameHost := FFImagePathRaw(Result.Pid, Path) and FFIsFrameHostImage(Path);
  end
  else
    Result.FrameHost := False;
  Ex := GetWindowLongPtrW(AHwnd, GWL_EXSTYLE);
  Result.Tool := (Ex and WS_EX_TOOLWINDOW <> 0) and (Ex and WS_EX_APPWINDOW = 0);
end;

function FRawWindows: TArray<TFFRawWindow>;
var
  Hwnds: TArray<HWND>;
  I: Integer;
begin
  SetLength(Result, 0);
  FEnumCount := 0;
  SetLength(FEnumHwnds, 0);
  if not EnumWindows(@FFCollectHwnd, 0) then
    Exit;
  { Copy the handles out first: FFReadRawWindow enumerates children,
    which reuses the same scratch buffer. }
  SetLength(Hwnds, FEnumCount);
  for I := 0 to FEnumCount - 1 do
    Hwnds[I] := FEnumHwnds[I];
  SetLength(Result, FEnumCount);
  for I := 0 to FEnumCount - 1 do
    Result[I] := FFReadRawWindow(Hwnds[I]);
end;

function FFWindows: TArray<TFFWindowEntry>;
var
  Raw: TArray<TFFRawWindow>;
begin
  Raw := FRawWindows;
  FFWindowInfos(Raw, FFStartTimeRaw, Result);
end;

{ TFFWinProbe }

function TFFWinProbe.StartTime(APid: Cardinal; out AStartTime: UInt64): Boolean;
begin
  Result := FFStartTimeRaw(APid, AStartTime);
end;

end.