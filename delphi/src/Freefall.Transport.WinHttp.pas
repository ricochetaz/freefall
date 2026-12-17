unit Freefall.Transport.WinHttp;

{ Stage-1 real transport: one WinHTTP WebSocket connection to a loopback
  brain, implementing the stage-0 IFFTransport seam so session code never
  notices the switch (Freefall.Transport.pas).

  Design notes:
  - Winapi.WinHTTP ships every classic WinHttp call but none of the
    WebSocket half (CompleteUpgrade / Send / Receive), so those are declared
    here against winhttp.dll exactly the way the RTL declares the rest
    (external, stdcall; no import library needed).
  - One reader thread owns the blocking WinHttpWebSocketReceive loop and
    pushes whole messages into a TFFInbox; Recv() only drains that inbox, so
    callers keep the stage-0 semantics: one frame per call, rrTimeout when
    the deadline passes, ikClosed once the peer is gone.
  - Messages larger than FF_WS_BUFFER_SIZE arrive as fragments; fragments
    are concatenated until the message frame lands, then the whole message
    is enqueued (binary or UTF-8 text, 8 MiB cap like the brain). Notes
    that Delphi has no continue statement: the loop body is one if/else,
    never two exits.
  - TFFInbox has no internal lock, so every Push/Pop/Close/IsClosed here
    runs inside the shared TCriticalSection; the section dies with the last
    reader, never while one can still touch it.
  - Close() skips the graceful WebSocket handshake on purpose: the reader is
    parked in a blocking receive and only one WinHttp call may be pending per
    handle, so a close frame cannot be sent while it blocks. Closing the
    socket handle aborts the pending receive, the reader joins quickly, and
    the brain sees a plain disconnect, which the websockets server handles.
  - URL safety is not re-invented here: Connect() funnels the URL through
    FFCheckBrainUrl first (ws:// only, loopback host, /v1/session path). }

interface

uses
  Winapi.Windows, Winapi.WinHTTP, System.SysUtils, System.Classes,
  System.SyncObjs, Freefall.Protocol.Types, Freefall.Transport;

const
  FF_UPGRADE_OPTION_TO_WEB_SOCKET = 114;  { WINHTTP_OPTION_UPGRADE_TO_WEB_SOCKET }
  FF_WS_BINARY_MESSAGE = 0;
  FF_WS_BINARY_FRAGMENT = 1;
  FF_WS_UTF8_MESSAGE = 2;
  FF_WS_UTF8_FRAGMENT = 3;
  FF_WS_BUFFER_SIZE = 65536;
  FF_WS_MAX_MESSAGE = 8 * 1024 * 1024;  { the brain caps frames at 8 MiB }
  FF_AGENT: string = 'Freefall-Delphi/0.1';

type
  { Reader thread: blocks in WinHttpWebSocketReceive, reassembles fragments
    and pushes one TFFIncoming per message into FInbox. It stops on an API
    error (normally the owner closing the socket handle underneath it), on a
    zero-byte read (peer closed cleanly), then closes the inbox so Recv
    reports ikClosed. StopReason carries a human-readable why, read only
    after the thread has finished. }
  TFFWsReader = class(TThread)
  private
    FSocket: HINTERNET;
    FInbox: IFFInbox;
    FCrit: TCriticalSection;
    FStopReason: string;
  protected
    procedure Execute; override;
  public
    constructor Create(ASocket: HINTERNET; AInbox: IFFInbox; ACrit: TCriticalSection);
    property StopReason: string read FStopReason;
  end;

  { One WebSocket endpoint. Connect() must succeed before anything is sent;
    Recv() mirrors the stage-0 fake exactly, so session code stays unchanged.
    After Close() the object is dead but StopReason stays readable. }
  TFFWinHttpTransport = class(TInterfacedObject, IFFTransport)
  private
    FSession: HINTERNET;
    FConnect: HINTERNET;
    FRequest: HINTERNET;
    FSocket: HINTERNET;
    FClosed: Boolean;
    FInbox: IFFInbox;
    FCrit: TCriticalSection;
    FReader: TFFWsReader;
    FLastStop: string;
    procedure FailConnect(out AErr: string; const AWhy: string);
    function SendRaw(ByteType: DWORD; const Data: TBytes; out AErr: string): Boolean;
  public
    constructor Create;
    destructor Destroy; override;
    function Connect(const AUrl: string; out AErr: string): Boolean;
    function SendText(const AText: string; out AErr: string): Boolean;
    function SendBinary(const ABytes: TBytes; out AErr: string): Boolean;
    function Recv(ATimeoutMs: Cardinal; out AIncoming: TFFIncoming;
      out AErr: string): TFFRecvResult;
    procedure Close;
    { Why the reader stopped: readable while running and after Close. ''
      while the transport was never connected or is running normally. }
    function StopReason: string;
  end;

implementation

const
  FF_ERR_TIMEOUT = 12002;            { ERROR_WINHTTP_TIMEOUT }
  FF_ERR_INVALID_HANDLE_STATE = 12019;
  FF_QUERY_STATUS_CODE = 19;         { WINHTTP_QUERY_STATUS_CODE }
  FF_QUERY_FLAG_NUMBER = $20000000;   { WINHTTP_QUERY_FLAG_NUMBER }

{ Win32 last-error suffix for connect diagnostics: " (win32 12007)". }
function Win32ErrSuffix: string;
begin
  Result := ' (win32 ' + IntToStr(GetLastError) + ')';
end;

{ The WebSocket half of winhttp.dll. Same declaration style as the RTL's own
  Winapi.WinHTTP (external, stdcall): the linker emits the import table from
  the DLL name, no import library needed. }

function WinHttpWebSocketCompleteUpgrade(hRequest: HINTERNET;
  dwContext: DWORD_PTR): HINTERNET;
  stdcall; external 'winhttp.dll' name 'WinHttpWebSocketCompleteUpgrade';

function WinHttpWebSocketSend(hWebSocket: HINTERNET; eBufferType: DWORD;
  pvBuffer: Pointer; dwBufferLength: DWORD): DWORD;
  stdcall; external 'winhttp.dll' name 'WinHttpWebSocketSend';

function WinHttpWebSocketReceive(hWebSocket: HINTERNET; pvBuffer: Pointer;
  dwBufferLength: DWORD; out pdwBytesRead: DWORD;
  out peBufferType: DWORD): DWORD;
  stdcall; external 'winhttp.dll' name 'WinHttpWebSocketReceive';

function FFWinErrText(Code: DWORD): string;
begin
  case Code of
    FF_ERR_TIMEOUT:
      Result := 'timeout';
    FF_ERR_INVALID_HANDLE_STATE:
      Result := 'handle no longer usable (closed)';
  else
    Result := 'WinHTTP code ' + IntToStr(Code);
  end;
end;

{ ------- TFFWsReader ------- }

constructor TFFWsReader.Create(ASocket: HINTERNET; AInbox: IFFInbox;
  ACrit: TCriticalSection);
begin
  inherited Create(True);
  FSocket := ASocket;
  FInbox := AInbox;
  FCrit := ACrit;
  FStopReason := '';
end;

procedure TFFWsReader.Execute;
var
  Buf: TBytes;
  N, BufType: DWORD;
  Acc: TBytes;
  AccLen: Integer;
  Msg: TFFIncoming;
  Full: Integer;
begin
  SetLength(Buf, FF_WS_BUFFER_SIZE);
  AccLen := 0;
  while not Terminated do
  begin
    N := 0;
    BufType := 0;
    if WinHttpWebSocketReceive(FSocket, @Buf[0], FF_WS_BUFFER_SIZE, N, BufType)
      <> 0 then
    begin
      { The owner usually closed the socket handle: the pending call returns
        an error. That is the normal shutdown path, not a failure. }
      Break;
    end;
    if N = 0 then
    begin
      { Peer closed cleanly: no more data will arrive. }
      Break;
    end;
    if (BufType = FF_WS_BINARY_FRAGMENT) or (BufType = FF_WS_UTF8_FRAGMENT) then
    begin
      { One fragment of a longer message: keep it aside until the message
        frame lands. }
      if AccLen + Integer(N) > FF_WS_MAX_MESSAGE then
      begin
        FStopReason := 'message exceeds ' + IntToStr(FF_WS_MAX_MESSAGE) + ' bytes';
        Break;
      end;
      SetLength(Acc, AccLen + Integer(N));
      Move(Buf[0], Acc[AccLen], Integer(N));
      Inc(AccLen, Integer(N));
    end
    else if (BufType = FF_WS_BINARY_MESSAGE) or (BufType = FF_WS_UTF8_MESSAGE) then
    begin
      { A message frame: fold in any fragment lead first. }
      Full := AccLen + Integer(N);
      if Full > FF_WS_MAX_MESSAGE then
      begin
        FStopReason := 'message exceeds ' + IntToStr(FF_WS_MAX_MESSAGE) + ' bytes';
        Break;
      end;
      SetLength(Msg.Bytes, Full);
      if AccLen > 0 then
        Move(Acc[0], Msg.Bytes[0], AccLen);
      if Integer(N) > 0 then
        Move(Buf[0], Msg.Bytes[AccLen], Integer(N));
      if BufType = FF_WS_BINARY_MESSAGE then
      begin
        Msg.Kind := ikBinary;
        Msg.Text := '';
      end
      else
      begin
        Msg.Kind := ikText;
        Msg.Text := TEncoding.UTF8.GetString(Msg.Bytes);
        Msg.Bytes := nil;
      end;
      FCrit.Enter;
      try
        FInbox.Push(Msg);
      finally
        FCrit.Leave;
      end;
      AccLen := 0;
      SetLength(Acc, 0);
    end
    else
    begin
      FStopReason := 'unexpected websocket buffer type ' + IntToStr(BufType);
      Break;
    end;
  end;
  FCrit.Enter;
  try
    FInbox.Close;
  finally
    FCrit.Leave;
  end;
end;

{ ------- TFFWinHttpTransport ------- }

constructor TFFWinHttpTransport.Create;
begin
  inherited Create;
  FSession := nil;
  FConnect := nil;
  FRequest := nil;
  FSocket := nil;
  FClosed := True;
  FInbox := TFFInbox.Create;
  FCrit := nil;  { created only on a successful upgrade, alongside the reader }
  FReader := nil;
  FLastStop := '';
end;

destructor TFFWinHttpTransport.Destroy;
begin
  Close;
  if (FReader = nil) or FReader.Finished then
  begin
    if FReader <> nil then
      FReader.Free;
    if FCrit <> nil then
      FCrit.Free;
  end;
  { The inbox object outlives this if an abandoned reader still holds its
    interface reference, so no dangling pointer is possible. }
  FInbox := nil;
  inherited;
end;

procedure TFFWinHttpTransport.FailConnect(out AErr: string; const AWhy: string);
begin
  AErr := AWhy;
  if FRequest <> nil then
  begin
    WinHttpCloseHandle(FRequest);
    FRequest := nil;
  end;
  if FConnect <> nil then
  begin
    WinHttpCloseHandle(FConnect);
    FConnect := nil;
  end;
  if FSession <> nil then
  begin
    WinHttpCloseHandle(FSession);
    FSession := nil;
  end;
end;

function TFFWinHttpTransport.Connect(const AUrl: string; out AErr: string): Boolean;
var
  Rest, Authority, Path, Host, Portion: string;
  Port: Word;
  Bracket, Slash, I: Integer;
  Upgrade: BOOL;
  Status: DWORD;
  Len: DWORD;
begin
  AErr := '';
  Result := False;
  if not FFCheckBrainUrl(AUrl, AErr) then
    Exit;

  { FFCheckBrainUrl guarantees ws:// + loopback host + FF_ENDPOINT_PATH. }
  Rest := Copy(AUrl, 6, MaxInt);  { strip 'ws://' }
  Slash := Pos('/', Rest);
  if Slash = 0 then
  begin
    Authority := Rest;
    Path := FF_ENDPOINT_PATH;
  end
  else
  begin
    Authority := Copy(Rest, 1, Slash - 1);
    Path := Copy(Rest, Slash, MaxInt);
  end;

  Port := 80;
  Portion := '';
  if (Authority <> '') and (Authority[1] = '[') then
  begin
    Bracket := Pos(']', Authority);
    if Bracket = 0 then
    begin
      AErr := 'malformed IPv6 host literal';
      Exit;
    end;
    Host := Copy(Authority, 2, Bracket - 2);
    Portion := Copy(Authority, Bracket + 1, MaxInt);
    if Portion <> '' then
      Delete(Portion, 1, 1);  { the ':' }
  end
  else
  begin
    for I := Length(Authority) downto 1 do
      if Authority[I] = ':' then
      begin
        Host := Copy(Authority, 1, I - 1);
        Portion := Copy(Authority, I + 1, MaxInt);
        Break;
      end;
    if Host = '' then
      Host := Authority;
  end;
  if Portion <> '' then
  begin
    for I := 1 to Length(Portion) do
      if not CharInSet(Portion[I], ['0'..'9']) then
      begin
        AErr := 'port must be digits, got ''' + Portion + '''';
        Exit;
      end;
    Port := Word(StrToIntDef(Portion, 80));
  end;
  if Host = '' then
  begin
    AErr := 'URL has no host';
    Exit;
  end;

  FSession := WinHttpOpen(PWideChar(FF_AGENT), WINHTTP_ACCESS_TYPE_NO_PROXY,
    WINHTTP_NO_PROXY_NAME, WINHTTP_NO_PROXY_BYPASS, 0);
  if FSession = nil then
  begin
    AErr := 'WinHttpOpen failed';
    Exit;
  end;
  FConnect := WinHttpConnect(FSession, PWideChar(Host), Port, 0);
  if FConnect = nil then
  begin
    FailConnect(AErr, 'cannot connect to ' + Host + ':' + IntToStr(Port));
    Exit;
  end;
  FRequest := WinHttpOpenRequest(FConnect, 'GET', PWideChar(Path), nil,
    WINHTTP_NO_REFERER, WINHTTP_DEFAULT_ACCEPT_TYPES, 0);
  if FRequest = nil then
  begin
    FailConnect(AErr, 'WinHttpOpenRequest failed');
    Exit;
  end;
  Upgrade := True;
  if not WinHttpSetOption(FRequest, FF_UPGRADE_OPTION_TO_WEB_SOCKET,
      @Upgrade, SizeOf(Upgrade)) then
  begin
    FailConnect(AErr, 'cannot enable the WebSocket upgrade' + Win32ErrSuffix);
    Exit;
  end;
  if not WinHttpSendRequest(FRequest, WINHTTP_NO_ADDITIONAL_HEADERS, 0,
      WINHTTP_NO_REQUEST_DATA, 0, WINHTTP_IGNORE_REQUEST_TOTAL_LENGTH, 0) then
  begin
    FailConnect(AErr, 'request send failed' + Win32ErrSuffix);
    Exit;
  end;
  if not WinHttpReceiveResponse(FRequest, nil) then
  begin
    FailConnect(AErr, 'no response from the brain' + Win32ErrSuffix);
    Exit;
  end;
  Len := SizeOf(Status);  { WINHTTP_QUERY_FLAG_NUMBER wants a DWORD buffer }
  if not WinHttpQueryHeaders(FRequest, FF_QUERY_STATUS_CODE or FF_QUERY_FLAG_NUMBER,
      nil, @Status, Len, nil) then
  begin
    FailConnect(AErr, 'cannot read the HTTP status the brain answered');
    Exit;
  end;
  if Status <> 101 then
  begin
    FailConnect(AErr, 'the brain answered HTTP ' + IntToStr(Status) +
      ' instead of 101 Switching Protocols');
    Exit;
  end;
  FSocket := WinHttpWebSocketCompleteUpgrade(FRequest, 0);
  if FSocket = nil then
  begin
    FailConnect(AErr, 'the WebSocket upgrade was refused');
    Exit;
  end;

  FCrit := TCriticalSection.Create;
  FReader := TFFWsReader.Create(FSocket, FInbox, FCrit);
  FReader.Start;
  FClosed := False;
  Result := True;
end;

function TFFWinHttpTransport.SendRaw(ByteType: DWORD; const Data: TBytes;
  out AErr: string): Boolean;
var
  Code: DWORD;
  P: Pointer;
begin
  AErr := '';
  Result := False;
  if FClosed or (FSocket = nil) then
  begin
    AErr := 'transport is closed';
    Exit;
  end;
  if Length(Data) > 0 then
    P := @Data[0]
  else
    P := nil;
  Code := WinHttpWebSocketSend(FSocket, ByteType, P, DWORD(Length(Data)));
  if Code <> 0 then
  begin
    AErr := 'send failed: ' + FFWinErrText(Code);
    Exit;
  end;
  Result := True;
end;

function TFFWinHttpTransport.SendText(const AText: string;
  out AErr: string): Boolean;
begin
  Result := SendRaw(FF_WS_UTF8_MESSAGE, TEncoding.UTF8.GetBytes(AText), AErr);
end;

function TFFWinHttpTransport.SendBinary(const ABytes: TBytes;
  out AErr: string): Boolean;
begin
  Result := SendRaw(FF_WS_BINARY_MESSAGE, ABytes, AErr);
end;

function TFFWinHttpTransport.Recv(ATimeoutMs: Cardinal;
  out AIncoming: TFFIncoming; out AErr: string): TFFRecvResult;
var
  Deadline: Int64;
  Got, Closed: Boolean;
begin
  AErr := '';
  AIncoming.Kind := ikText;
  AIncoming.Text := '';
  AIncoming.Bytes := nil;
  Deadline := GetTickCount64 + ATimeoutMs;
  while GetTickCount64 <= Deadline do
  begin
    { One locked drawer of the inbox; before Connect() no reader exists, so
      the plain calls are safe too. }
    if FCrit <> nil then
      FCrit.Enter;
    try
      Got := FInbox.Pop(AIncoming);
      Closed := FInbox.IsClosed;
    finally
      if FCrit <> nil then
        FCrit.Leave;
    end;
    if Got then
      Exit(rrIncoming);
    if Closed then
    begin
      AIncoming.Kind := ikClosed;
      AIncoming.Text := '';
      AIncoming.Bytes := nil;
      Exit(rrIncoming);
    end;
    Sleep(5);
  end;
  Result := rrTimeout;
end;

procedure TFFWinHttpTransport.Close;
var
  Spins: Integer;
begin
  if FClosed and (FSocket = nil) and (FCrit = nil) then
    Exit;
  FClosed := True;
  if FSocket <> nil then
  begin
    { Closing the handle aborts the reader's pending receive and the join
      below succeeds; the brain sees a plain disconnect. }
    WinHttpCloseHandle(FSocket);
    FSocket := nil;
  end;
  if (FReader <> nil) and (FCrit <> nil) then
  begin
    FReader.Terminate;
    Spins := 0;
    while (not FReader.Finished) and (Spins < 150) do
    begin
      Sleep(20);
      Inc(Spins);
    end;
    if FReader.Finished then
    begin
      FLastStop := FReader.StopReason;
      FReader.Free;
      FReader := nil;
      FCrit.Free;
      FCrit := nil;
    end;
    { Not finished: the thread stays parked, the object and its section are
      leaked on purpose. Freeing a running thread or its section would crash
      whoever touches them next; this path should never happen. }
  end;
  if FRequest <> nil then
  begin
    WinHttpCloseHandle(FRequest);
    FRequest := nil;
  end;
  if FConnect <> nil then
  begin
    WinHttpCloseHandle(FConnect);
    FConnect := nil;
  end;
  if FSession <> nil then
  begin
    WinHttpCloseHandle(FSession);
    FSession := nil;
  end;
end;

function TFFWinHttpTransport.StopReason: string;
begin
  if FReader <> nil then
    Result := FReader.StopReason
  else
    Result := FLastStop;
end;

end.