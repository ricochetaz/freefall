unit Freefall.Transport.Socket;

{ Stage-1 real transport over a raw TCP socket: hand-rolled HTTP Upgrade
  handshake (RFC 6455) and client-masked framing, behind the same
  IFFTransport seam the WinHTTP attempt used (Freefall.Transport.WinHttp.pas),
  so session code never notices which wire implementation is live.

  Why raw socket instead of WinHTTP: on this machine
  WinHttpSetOption(handle, WINHTTP_OPTION_UPGRADE_TO_WEB_SOCKET = 114) fails
  with ERROR_INVALID_PARAMETER (87) for every buffer shape and every proxy
  setting, and setting the Upgrade headers by hand gets them stripped before
  the request leaves the process (verified with ctypes and Delphi probes).
  A .NET ClientWebSocket connects to the fake brain fine, so the path itself
  is healthy. Freefall.Transport.WinHttp.pas stays in the tree for reference;
  this unit is the live wire.

  Design notes (mirroring the WinHttp unit):
  - URL safety is not re-invented: Connect() funnels the URL through
    FFCheckBrainUrl first (ws:// only, loopback host, FF_ENDPOINT_PATH path),
    then parses host/port itself. IPv6 loopback literals are refused with a
    clear message; 'localhost' maps to 127.0.0.1.
  - Handshake: GET FF_ENDPOINT_PATH with Host, Upgrade: websocket,
    Connection: Upgrade, Sec-WebSocket-Key (16 pseudo-random bytes, base64)
    and Sec-WebSocket-Version: 13. The reply must be HTTP 101 carrying
    Upgrade: websocket and the correct Sec-WebSocket-Accept (base64 of
    SHA1(key + FF_WS_GUID)); THashSHA1 does the digest.
  - One reader thread (TFFSocketReader) owns the blocking recv loop: it
    parses RFC 6455 frames (opcodes, 7/16/64-bit payload lengths, mask bit,
    fragmentation, control frames), answers ping with pong, and pushes whole
    messages into TFFInbox. Recv() therefore keeps the stage-0 semantics:
    one frame per call, rrTimeout when nothing arrived, ikClosed once the
    peer is gone. Payloads over FF_WS_MAX_MESSAGE are refused.
  - Client frames are always masked (RFC 6455 section 5.1). Mask keys come
    from a tiny LCG shared by the caller thread and the reader thread; a
    duplicated key is still a valid mask and a torn word cannot happen at
    Cardinal size, so no lock is taken around the draws.
  - FCrit (created alongside the reader, freed in the destructor after
    Close) guards every inbox push/pop and every socket write, because the
    reader may emit a pong while the caller sends an envelope.
  - Close() is idempotent: shutdown(SD_BOTH) unblocks the reader's recv,
    the socket closes, the reader joins within a bounded wait, the inbox
    closes, so Recv reports ikClosed and the harness winds down cleanly.
  - Winsock is initialized once (WSAStartup 2.2) and never cleaned up; the
    stack lives for the life of the process.
}

interface

uses
  System.SysUtils, System.Classes, System.SyncObjs, System.Hash,
  Winapi.WinSock, Freefall.Transport, Freefall.Protocol.Types;

const
  FF_WS_GUID = '258EAFA5-E914-47DA-95CA-C5AB0DC85B11';
  FF_WS_MAX_MESSAGE = 8 * 1024 * 1024;  { the brain caps frames at 8 MiB }

type
  { Reader thread: blocks in recv, parses frames, reassembles fragments,
    answers pings, and pushes one TFFIncoming per message into FInbox. It
    stops on a socket error or a clean peer close (then closes the inbox so
    Recv reports ikClosed) or on a protocol violation. StopReason carries a
    human-readable why, readable after the thread has finished. }
  TFFSocketReader = class(TThread)
  private
    FSock: TSocket;
    FInbox: IFFInbox;
    FCrit: TCriticalSection;
    FStopReason: string;
    procedure PushMsg(const AMsg: TFFIncoming);
    procedure RespondPong(const APayload: TBytes);
  protected
    procedure Execute; override;
  public
    constructor Create(ASock: TSocket; AInbox: IFFInbox;
      ACrit: TCriticalSection);
    property StopReason: string read FStopReason;
  end;

  { Raw-socket WebSocket endpoint. Connect() must succeed before anything is
    sent; Recv() mirrors the stage-0 fake exactly. After Close() the object is
    dead but StopReason stays readable. }
  TFFSocketTransport = class(TInterfacedObject, IFFTransport)
  private
    FSocket: TSocket;
    FConnected: Boolean;
    FInbox: IFFInbox;
    FCrit: TCriticalSection;
    FReader: TFFSocketReader;
    procedure AbortSocket;
    function SendFrameOp(AOp: Byte; const AData: TBytes;
      out AErr: string): Boolean;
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

type
  { Mask keys need a named type: Delphi rejects inline array types in
    subprogram parameter and result positions (var blocks accept them,
    formal parameter lists do not). }
  TFFMaskKey = array[0..3] of Byte;

var
  FWSAData: TWSAData;
  FWSAStarted: Boolean = False;
  FFRngState: Cardinal = $5A17C0DE;

function FFWSAReady: Boolean;
begin
  if FWSAStarted then
    Exit(True);
  if WSAStartup($0202, FWSAData) <> 0 then
    Exit(False);
  FWSAStarted := True;
  Result := True;
end;

function FFNextRandom: Cardinal;
begin
  FFRngState := FFRngState * 1664525 + 1013904223;
  Result := FFRngState;
end;

function FFBase64(const AData: TBytes): string;
const
  alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
var
  I, Idx: Integer;
begin
  Result := '';
  I := 0;
  while I < Length(AData) do
  begin
    Idx := LongInt(AData[I]) shl 16;
    if I + 1 < Length(AData) then
      Idx := Idx or (LongInt(AData[I + 1]) shl 8);
    if I + 2 < Length(AData) then
      Idx := Idx or LongInt(AData[I + 2]);
    Result := Result + alphabet[(Idx shr 18) and $3F + 1];
    Result := Result + alphabet[(Idx shr 12) and $3F + 1];
    if I + 1 < Length(AData) then
      Result := Result + alphabet[(Idx shr 6) and $3F + 1]
    else
      Result := Result + '=';
    if I + 2 < Length(AData) then
      Result := Result + alphabet[Idx and $3F + 1]
    else
      Result := Result + '=';
    Inc(I, 3);
  end;
end;

function FFMakeSecKey: string;
var
  Bytes: TBytes;
  I: Integer;
begin
  SetLength(Bytes, 16);
  for I := 0 to 15 do
    Bytes[I] := Byte(FFNextRandom shr 24);
  Result := FFBase64(Bytes);
end;

function FFComputeAccept(const ASecKey: string): string;
begin
  Result := FFBase64(THashSHA1.GetHashBytes(ASecKey + FF_WS_GUID));
end;

procedure FFNextMaskKey(var AMask: TFFMaskKey);
var
  R: Cardinal;
  I: Integer;
begin
  for I := 0 to 3 do
  begin
    R := FFNextRandom;
    AMask[I] := Byte(R shr 24);
  end;
end;

function FFMaskedFrame(AOp: Byte; const AData: TBytes;
  out AFrame: TBytes): Boolean;
var
  Len, MaskOff, I: Integer;
  Mask: TFFMaskKey;
begin
  Result := False;
  Len := Length(AData);
  if Len > FF_WS_MAX_MESSAGE then
    Exit;
  if Len < 126 then
  begin
    MaskOff := 2;
    SetLength(AFrame, 6 + Len);
    AFrame[0] := Byte($80 or AOp);
    AFrame[1] := Byte($80 or Len);
  end
  else if Len < 65536 then
  begin
    MaskOff := 4;
    SetLength(AFrame, 8 + Len);
    AFrame[0] := Byte($80 or AOp);
    AFrame[1] := Byte($80 or 126);
    AFrame[2] := Byte((Len shr 8) and $FF);
    AFrame[3] := Byte(Len and $FF);
  end
  else
  begin
    MaskOff := 10;
    SetLength(AFrame, 14 + Len);
    AFrame[0] := Byte($80 or AOp);
    AFrame[1] := Byte($80 or 127);
    AFrame[2] := 0;
    AFrame[3] := 0;
    AFrame[4] := 0;
    AFrame[5] := 0;
    AFrame[6] := Byte((Len shr 24) and $FF);
    AFrame[7] := Byte((Len shr 16) and $FF);
    AFrame[8] := Byte((Len shr 8) and $FF);
    AFrame[9] := Byte(Len and $FF);
  end;
  FFNextMaskKey(Mask);
  Move(Mask[0], AFrame[MaskOff], 4);
  if Len > 0 then
    Move(AData[0], AFrame[MaskOff + 4], Len);
  for I := 0 to Len - 1 do
    AFrame[MaskOff + 4 + I] :=
      AFrame[MaskOff + 4 + I] xor Mask[I mod 4];
  Result := True;
end;

function FFSocketWriteAll(ASock: TSocket; const ABytes: TBytes): Boolean;
var
  Sent, N: Integer;
  Q: PByte;
begin
  Result := False;
  Sent := 0;
  while Sent < Length(ABytes) do
  begin
    Q := @ABytes[Sent];
    N := send(ASock, Q^, Length(ABytes) - Sent, 0);
    if N <= 0 then
      Exit;
    Inc(Sent, N);
  end;
  Result := True;
end;

function FFRecvExact(ASock: TSocket; ABuf: PByte; ACount: Integer): Boolean;
var
  P: PByte;
  Filled, N: Integer;
begin
  Result := False;
  P := ABuf;
  Filled := 0;
  while Filled < ACount do
  begin
    N := recv(ASock, P^, ACount - Filled, 0);
    if N <= 0 then
      Exit;
    Inc(P, N);
    Inc(Filled, N);
  end;
  Result := True;
end;

function FFReadHttpLine(ASock: TSocket; out ALine: string): Boolean;
var
  B: Byte;
  N: Integer;
begin
  Result := False;
  ALine := '';
  while True do
  begin
    N := recv(ASock, B, 1, 0);
    if N <> 1 then
      Exit;
    if (B = 13) or (B = 10) then
    begin
      if B = 10 then
        Exit(True);
    end
    else
    begin
      ALine := ALine + Chr(B);
      if Length(ALine) > 16384 then
        Exit;
    end;
  end;
end;

function FFTrim(const S: string): string;
var
  A, B: Integer;
begin
  A := 1;
  B := Length(S);
  while (A <= B) and CharInSet(S[A], [' ', #9, #13, #10]) do
    Inc(A);
  while (B >= A) and CharInSet(S[B], [' ', #9, #13, #10]) do
    Dec(B);
  Result := Copy(S, A, B - A + 1);
end;
{ ------- TFFSocketReader ------- }

constructor TFFSocketReader.Create(ASock: TSocket; AInbox: IFFInbox;
  ACrit: TCriticalSection);
begin
  inherited Create(True);
  FSock := ASock;
  FInbox := AInbox;
  FCrit := ACrit;
  FStopReason := '';
end;

procedure TFFSocketReader.PushMsg(const AMsg: TFFIncoming);
begin
  FCrit.Enter;
  try
    FInbox.Push(AMsg);
  finally
    FCrit.Leave;
  end;
end;

procedure TFFSocketReader.RespondPong(const APayload: TBytes);
var
  Frame: TBytes;
begin
  if FFMaskedFrame($0A, APayload, Frame) then
  begin
    FCrit.Enter;
    try
      FFSocketWriteAll(FSock, Frame);
    finally
      FCrit.Leave;
    end;
  end;
end;

procedure TFFSocketReader.Execute;
var
  Head: array[0..1] of Byte;
  Tmp: array[0..7] of Byte;
  Fin: Boolean;
  Op: Byte;
  Masked: Boolean;
  PayloadLen: Int64;
  MaskKey: TFFMaskKey;
  Payload: TBytes;
  Acc: TBytes;
  AccLen: Integer;
  Pending: Byte;
  Msg: TFFIncoming;
  I: Integer;
begin
  Pending := 0;
  AccLen := 0;
  while not Terminated do
  begin
    if not FFRecvExact(FSock, @Head[0], 2) then
      Break;
    Fin := (Head[0] and $80) <> 0;
    Op := Byte(Head[0] and $0F);
    if (Head[0] and $70) <> 0 then
    begin
      FStopReason := 'reserved bits set in a frame header';
      Break;
    end;
    Masked := (Head[1] and $80) <> 0;
    PayloadLen := Head[1] and $7F;
    if PayloadLen = 126 then
    begin
      if not FFRecvExact(FSock, @Tmp[0], 2) then
        Break;
      PayloadLen := (Int64(Tmp[0]) shl 8) or Int64(Tmp[1]);
    end
    else if PayloadLen = 127 then
    begin
      if not FFRecvExact(FSock, @Tmp[0], 8) then
        Break;
      if (Tmp[0] <> 0) or ((Tmp[1] and $F0) <> 0) then
      begin
        FStopReason := 'payload length too large';
        Break;
      end;
      PayloadLen := 0;
      for I := 2 to 7 do
        PayloadLen := (PayloadLen shl 8) or Int64(Tmp[I]);
    end;
    if PayloadLen > FF_WS_MAX_MESSAGE then
    begin
      FStopReason := 'payload exceeds the 8 MiB cap';
      Break;
    end;
    if Masked then
      if not FFRecvExact(FSock, @MaskKey[0], 4) then
        Break;
    SetLength(Payload, Integer(PayloadLen));
    if (PayloadLen > 0) and
       (not FFRecvExact(FSock, @Payload[0], Integer(PayloadLen))) then
      Break;
    if Masked then
      for I := 0 to Integer(PayloadLen) - 1 do
        Payload[I] := Payload[I] xor MaskKey[I mod 4];

    if Op >= $8 then
    begin
      if Op = $8 then
        Break;  { peer closed: the inbox closes below, Recv sees ikClosed }
      if Op = $9 then
        RespondPong(Payload);
      { $A pongs and unknown control frames are ignored }
    end
    else if Op = 0 then
    begin
      if Pending = 0 then
      begin
        FStopReason := 'continuation frame without a start';
        Break;
      end;
      if AccLen + Integer(PayloadLen) > FF_WS_MAX_MESSAGE then
      begin
        FStopReason := 'message exceeds the 8 MiB cap';
        Break;
      end;
      SetLength(Acc, AccLen + Integer(PayloadLen));
      if PayloadLen > 0 then
        Move(Payload[0], Acc[AccLen], Integer(PayloadLen));
      Inc(AccLen, Integer(PayloadLen));
      if Fin then
      begin
        Msg.Bytes := Acc;
        if Pending = $1 then
        begin
          Msg.Kind := ikText;
          Msg.Text := TEncoding.UTF8.GetString(Msg.Bytes);
          Msg.Bytes := nil;
        end
        else
          Msg.Kind := ikBinary;
        PushMsg(Msg);
        AccLen := 0;
        SetLength(Acc, 0);
        Pending := 0;
      end;
    end
    else
    begin
      if Pending <> 0 then
      begin
        FStopReason := 'data frame interleaved with a fragmented message';
        Break;
      end;
      if Fin then
      begin
        if Op = $1 then
        begin
          Msg.Kind := ikText;
          Msg.Text := TEncoding.UTF8.GetString(Payload);
          Msg.Bytes := nil;
        end
        else
        begin
          Msg.Kind := ikBinary;
          Msg.Bytes := Payload;
          Msg.Text := '';
        end;
        PushMsg(Msg);
      end
      else
      begin
        Pending := Op;
        AccLen := Length(Payload);
        SetLength(Acc, AccLen);
        if AccLen > 0 then
          Move(Payload[0], Acc[0], AccLen);
      end;
    end;
  end;
  FCrit.Enter;
  try
    FInbox.Close;
  finally
    FCrit.Leave;
  end;
end;
{ ------- TFFSocketTransport ------- }

constructor TFFSocketTransport.Create;
begin
  inherited Create;
  FSocket := INVALID_SOCKET;
  FConnected := False;
  FInbox := TFFInbox.Create;
  FCrit := nil;
  FReader := nil;
end;

destructor TFFSocketTransport.Destroy;
begin
  Close;
  if (FReader = nil) or FReader.Finished then
  begin
    if FReader <> nil then
      FReader.Free;
    if FCrit <> nil then
      FCrit.Free;
    FCrit := nil;
  end;
  { The inbox object outlives this if an abandoned reader still holds its
    interface reference, so no dangling pointer is possible. }
  FInbox := nil;
  inherited;
end;

procedure TFFSocketTransport.AbortSocket;
begin
  if FSocket <> INVALID_SOCKET then
  begin
    shutdown(FSocket, 2);  { SD_BOTH }
    closesocket(FSocket);
    FSocket := INVALID_SOCKET;
  end;
end;

function TFFSocketTransport.SendFrameOp(AOp: Byte; const AData: TBytes;
  out AErr: string): Boolean;
var
  Frame: TBytes;
begin
  Result := False;
  AErr := '';
  if not FConnected then
  begin
    AErr := 'transport is not connected';
    Exit;
  end;
  if Length(AData) > FF_WS_MAX_MESSAGE then
  begin
    AErr := 'frame exceeds the 8 MiB cap';
    Exit;
  end;
  if not FFMaskedFrame(AOp, AData, Frame) then
  begin
    AErr := 'frame encoding failed';
    Exit;
  end;
  FCrit.Enter;
  try
    if not FFSocketWriteAll(FSocket, Frame) then
    begin
      AErr := 'send failed (wsact ' + IntToStr(WSAGetLastError) + ')';
      FConnected := False;
      AbortSocket;
      Exit;
    end;
  finally
    FCrit.Leave;
  end;
  Result := True;
end;

function TFFSocketTransport.SendText(const AText: string;
  out AErr: string): Boolean;
var
  Bytes: TBytes;
begin
  Bytes := TEncoding.UTF8.GetBytes(AText);
  Result := SendFrameOp($01, Bytes, AErr);
end;

function TFFSocketTransport.SendBinary(const ABytes: TBytes;
  out AErr: string): Boolean;
begin
  Result := SendFrameOp($02, ABytes, AErr);
end;

function TFFSocketTransport.Connect(const AUrl: string;
  out AErr: string): Boolean;
var
  Rest, Authority, Host, Portion, HostHeader, Line, Name, Value: string;
  AnsiHost: AnsiString;
  Slash, PortVal, I, P: Integer;
  Port: Word;
  Addr: TSockAddr;
  Resolved: Cardinal;
  Key, Accept, Request: string;
  ReqBytes: TBytes;
  Headers: TStringList;
  GotUpgrade, GotAccept, Failed: Boolean;
begin
  AErr := '';
  Result := False;
  if not FFCheckBrainUrl(AUrl, AErr) then
    Exit;

  { FFCheckBrainUrl guarantees ws:// + loopback host + FF_ENDPOINT_PATH. }
  Rest := Copy(AUrl, 6, MaxInt);  { strip 'ws://' }
  Slash := Pos('/', Rest);
  if Slash = 0 then
    Authority := Rest
  else
    Authority := Copy(Rest, 1, Slash - 1);
  if (Authority <> '') and (Authority[1] = '[') then
  begin
    AErr := 'IPv6 loopback is not supported by this transport; use ' +
      'ws://127.0.0.1:<port>' + FF_ENDPOINT_PATH;
    Exit;
  end;

  Host := Authority;
  Portion := '';
  for I := Length(Authority) downto 1 do
    if Authority[I] = ':' then
    begin
      Host := Copy(Authority, 1, I - 1);
      Portion := Copy(Authority, I + 1, MaxInt);
      Break;
    end;
  Port := 80;
  if Portion <> '' then
  begin
    if not TryStrToInt(Portion, PortVal) or (PortVal <= 0) or
       (PortVal > 65535) then
    begin
      AErr := 'invalid port in URL';
      Exit;
    end;
    Port := Word(PortVal);
  end;
  if SameText(Host, 'localhost') then
    Host := '127.0.0.1';  { IPv4 loopback stand-in }
  if Portion <> '' then
    HostHeader := Host + ':' + Portion
  else
    HostHeader := Host;

  if not FFWSAReady then
  begin
    AErr := 'WSAStartup failed';
    Exit;
  end;
  FSocket := socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
  if FSocket = INVALID_SOCKET then
  begin
    AErr := 'socket() failed (wsact ' + IntToStr(WSAGetLastError) + ')';
    Exit;
  end;
  AnsiHost := AnsiString(Host);
  FillChar(Addr, SizeOf(Addr), 0);
  Addr.sin_family := AF_INET;
  Addr.sin_port := htons(Port);
  Resolved := Cardinal(inet_addr(PAnsiChar(AnsiHost)));
  if Resolved = INADDR_NONE then
  begin
    AErr := 'cannot resolve loopback host ''' + Host + '''';
    AbortSocket;
    Exit;
  end;
  Addr.sin_addr.S_addr := Resolved;
  { Qualified call: inside method Connect, the bare identifier 'connect'
    would resolve to this class's own method, shadowing the Winsock one. }
  if Winapi.WinSock.connect(FSocket, Addr, SizeOf(Addr)) = SOCKET_ERROR then
  begin
    AErr := 'connect to ' + HostHeader + ' failed (wsact ' +
      IntToStr(WSAGetLastError) + ')';
    AbortSocket;
    Exit;
  end;
  { Handshake. }
  Key := FFMakeSecKey;
  Accept := FFComputeAccept(Key);
  { CRLF is written with DELCHARCODES-CARRIER syntax: Delphi character
    literals must be decimal (#13#10) or $-prefixed hex (#$0D#$0A). A bare
    '#0D' parses as #0 followed by a stray identifier - E2066 bao many lines. }
  Request :=
    'GET ' + FF_ENDPOINT_PATH + ' HTTP/1.1' + #13#10 +
    'Host: ' + HostHeader + #13#10 +
    'Upgrade: websocket' + #13#10 +
    'Connection: Upgrade' + #13#10 +
    'Sec-WebSocket-Key: ' + Key + #13#10 +
    'Sec-WebSocket-Version: 13' + #13#10 + #13#10;
  ReqBytes := TEncoding.ANSI.GetBytes(Request);
  if not FFSocketWriteAll(FSocket, ReqBytes) then
  begin
    AErr := 'handshake send failed (wsact ' + IntToStr(WSAGetLastError) + ')';
    AbortSocket;
    Exit;
  end;

  Headers := TStringList.Create;
  try
    Failed := False;
    if not FFReadHttpLine(FSocket, Line) then
    begin
      AErr := 'connection closed during handshake';
      Failed := True;
    end
    else if Copy(Line, 1, 5) <> 'HTTP/' then
    begin
      AErr := 'unexpected handshake reply: ' + Copy(Line, 1, 80);
      Failed := True;
    end
    else
    begin
      P := Pos(' ', Line);
      if (P = 0) or (Copy(Line, P + 1, 3) <> '101') then
      begin
        AErr := 'expected HTTP 101, got: ' + Copy(Line, 1, 80);
        Failed := True;
      end
      else
      begin
        while not Failed do
        begin
          if not FFReadHttpLine(FSocket, Line) then
          begin
            AErr := 'connection closed during handshake headers';
            Failed := True;
          end
          else if Line = '' then
            Break
          else
          begin
            Headers.Add(Line);
            if Headers.Count > 200 then
            begin
              AErr := 'too many handshake headers';
              Failed := True;
            end;
          end;
        end;
        GotUpgrade := False;
        GotAccept := False;
        for I := 0 to Headers.Count - 1 do
        begin
          P := Pos(':', Headers[I]);
          if P > 0 then
          begin
            Name := LowerCase(FFTrim(Copy(Headers[I], 1, P - 1)));
            Value := FFTrim(Copy(Headers[I], P + 1, MaxInt));
            if Name = 'upgrade' then
              GotUpgrade := SameText(Value, 'websocket')
            else if Name = 'sec-websocket-accept' then
              GotAccept := (Value = Accept);
          end;
        end;
        if not GotUpgrade then
        begin
          AErr := 'handshake reply lacks Upgrade: websocket';
          Failed := True;
        end
        else if not GotAccept then
        begin
          AErr := 'handshake reply has a wrong Sec-WebSocket-Accept';
          Failed := True;
        end;
      end;
    end;

    if Failed then
    begin
      AbortSocket;
      Exit;
    end;
  finally
    Headers.Free;
  end;

  FCrit := TCriticalSection.Create;
  FReader := TFFSocketReader.Create(FSocket, FInbox, FCrit);
  FReader.Start;
  FConnected := True;
  Result := True;
end;

function TFFSocketTransport.Recv(ATimeoutMs: Cardinal;
  out AIncoming: TFFIncoming; out AErr: string): TFFRecvResult;
begin
  AErr := '';
  AIncoming.Kind := ikText;
  AIncoming.Text := '';
  AIncoming.Bytes := nil;
  if FCrit <> nil then
  begin
    FCrit.Enter;
    try
      if FInbox.Pop(AIncoming) then
      begin
        Result := rrIncoming;
        Exit;
      end;
      if FInbox.IsClosed then
      begin
        AIncoming.Kind := ikClosed;
        AIncoming.Text := '';
        AIncoming.Bytes := nil;
        Result := rrIncoming;
        Exit;
      end;
    finally
      FCrit.Leave;
    end;
  end;
  { The reader thread delivers asynchronously; an empty inbox is an instant
    timeout, exactly like the stage-0 fake. ATimeoutMs is the caller budget. }
  Result := rrTimeout;
end;

procedure TFFSocketTransport.Close;
var
  Waited: Integer;
begin
  if FConnected then
  begin
    FConnected := False;
    if FSocket <> INVALID_SOCKET then
    begin
      shutdown(FSocket, 2);  { SD_BOTH: unblocks the reader's recv }
      closesocket(FSocket);
      FSocket := INVALID_SOCKET;
    end;
  end;
  if FReader <> nil then
  begin
    Waited := 0;
    while (not FReader.Finished) and (Waited < 3000) do
    begin
      Sleep(25);
      Inc(Waited, 25);
    end;
  end;
end;

function TFFSocketTransport.StopReason: string;
begin
  if FReader <> nil then
    Result := FReader.StopReason
  else
    Result := '';
end;

end.
