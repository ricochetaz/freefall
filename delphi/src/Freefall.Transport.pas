unit Freefall.Transport;

{ The brain link. The session talks only through IFFTransport, never through a
  socket directly, so tests drive the in-memory pair created by FFMakeMemPair
  and the real WebSocket endpoint can land in a later stage without touching
  session code. Mirrors clients/core/src/transport.rs: send_text /
  send_binary / recv, plus the loopback-only URL guard FFCheckBrainUrl. }

interface

uses
  System.SysUtils, System.Generics.Collections, Freefall.Protocol.Types;

type
  { One frame received from the brain. Text is a JSON envelope, Binary is a
    media frame, Closed tells the reader the peer went away. }
  TFFIncomingKind = (ikText, ikBinary, ikClosed);

  TFFIncoming = record
    Kind: TFFIncomingKind;
    Text: string;
    Bytes: TBytes;
  end;

  { Outcome of one receive attempt. rrTimeout: nothing arrived within the
    deadline. The fake never blocks, so an empty inbox is an instant timeout. }
  TFFRecvResult = (rrTimeout, rrIncoming, rrError);

  IFFTransport = interface
    ['{C1A7F3E2-9B4D-4A6C-8E05-2F7D9A1B3C48}']
    function SendText(const AText: string; out AErr: string): Boolean;
    function SendBinary(const ABytes: TBytes; out AErr: string): Boolean;
    function Recv(ATimeoutMs: Cardinal; out AIncoming: TFFIncoming;
      out AErr: string): TFFRecvResult;
    procedure Close;
  end;

  { One direction of an in-memory channel. Refcounted interface references
    keep the two ends of FFMakeMemPair alive exactly as long as either side
    still uses them, so nothing leaks and nothing dangles. }
  IFFInbox = interface
    ['{6B2E9D41-7A3C-4F88-9E12-5D0A7C4B9F3E}']
    procedure Push(const AIn: TFFIncoming);
    function Pop(out AIn: TFFIncoming): Boolean;
    procedure Close;
    function IsClosed: Boolean;
  end;

  TFFInbox = class(TInterfacedObject, IFFInbox)
  private
    FQueue: TQueue<TFFIncoming>;
    FClosed: Boolean;
  public
    constructor Create;
    destructor Destroy; override;
    procedure Push(const AIn: TFFIncoming);
    function Pop(out AIn: TFFIncoming): Boolean;
    procedure Close;
    function IsClosed: Boolean;
  end;

  { One end of a fake channel: FInbox receives what the peer sends, FPeerInbox
    carries what this end sends. Close hands the peer a closed inbox and
    forbids further sends on this end. }
  TFFMemEndpoint = class(TInterfacedObject, IFFTransport)
  private
    FInbox: IFFInbox;
    FPeerInbox: IFFInbox;
    FClosed: Boolean;
  public
    constructor Create(const AInbox, APeerInbox: IFFInbox);
    function SendText(const AText: string; out AErr: string): Boolean;
    function SendBinary(const ABytes: TBytes; out AErr: string): Boolean;
    function Recv(ATimeoutMs: Cardinal; out AIncoming: TFFIncoming;
      out AErr: string): TFFRecvResult;
    procedure Close;
  end;

{ Loopback guard: AUrl must be ws:// on this machine (127.0.0.1, localhost or
  [::1]) with path FF_ENDPOINT_PATH and no credentials. Returns False with a
  human-readable reason in AErr otherwise. wss:// is refused: remote brains
  are a later, opt-in step. }
function FFCheckBrainUrl(const AUrl: string; out AErr: string): Boolean;

{ Two endpoints wired together: what A sends arrives at B and vice versa. }
procedure FFMakeMemPair(out A: IFFTransport; out B: IFFTransport);

implementation

{ TFFInbox }

constructor TFFInbox.Create;
begin
  FQueue := TQueue<TFFIncoming>.Create;
  FClosed := False;
end;

destructor TFFInbox.Destroy;
begin
  FQueue.Free;
  inherited;
end;

procedure TFFInbox.Push(const AIn: TFFIncoming);
begin
  FQueue.Enqueue(AIn);
end;

function TFFInbox.Pop(out AIn: TFFIncoming): Boolean;
begin
  Result := FQueue.Count > 0;
  if Result then
    AIn := FQueue.Dequeue
  else
  begin
    AIn.Kind := ikText;
    AIn.Text := '';
    AIn.Bytes := nil;
  end;
end;

procedure TFFInbox.Close;
begin
  FClosed := True;
end;

function TFFInbox.IsClosed: Boolean;
begin
  Result := FClosed;
end;

const
  FF_LOCAL_HOSTS: array[0..2] of string =
    ('127.0.0.1', 'localhost', '[::1]');

function HostIsLocal(const AHost: string): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := Low(FF_LOCAL_HOSTS) to High(FF_LOCAL_HOSTS) do
    if SameText(AHost, FF_LOCAL_HOSTS[I]) then
      Exit(True);
end;

function FFCheckBrainUrl(const AUrl: string; out AErr: string): Boolean;
var
  Rest, Authority, Path, Host, Portion: string;
  Slash: Integer;
  I: Integer;
begin
  AErr := '';
  Result := False;
  if Copy(AUrl, 1, 5) <> 'ws://' then
  begin
    AErr := 'URL must start with ws:// (plain WebSocket to this machine)';
    Exit;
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
    AErr := 'path must be ' + FF_ENDPOINT_PATH + ', got ' + Path;
    Exit;
  end;
  if Authority = '' then
  begin
    AErr := 'URL has no host';
    Exit;
  end;
  if Pos('@', Authority) > 0 then
  begin
    AErr := 'credentials in the URL are not allowed';
    Exit;
  end;
  if Authority[1] = '[' then
  begin
    Slash := Pos(']', Authority);
    if Slash = 0 then
    begin
      AErr := 'malformed IPv6 host literal';
      Exit;
    end;
    Host := Copy(Authority, 1, Slash);
    Portion := Copy(Authority, Slash + 1, MaxInt);
    if (Portion <> '') and (Portion[1] <> ':') then
    begin
      AErr := 'junk after the IPv6 host literal';
      Exit;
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
  if Portion <> '' then
  begin
    for I := 1 to Length(Portion) do
      if not CharInSet(Portion[I], ['0'..'9']) then
      begin
        AErr := 'port must be digits, got ''' + Portion + '''';
        Exit;
      end;
  end;
  if not HostIsLocal(Host) then
  begin
    AErr := 'brain must run on this machine (127.0.0.1, localhost or [::1]), got ''' + Host + '''';
    Exit;
  end;
  Result := True;
end;

{ TFFMemEndpoint }

constructor TFFMemEndpoint.Create(const AInbox, APeerInbox: IFFInbox);
begin
  FInbox := AInbox;
  FPeerInbox := APeerInbox;
  FClosed := False;
end;

function TFFMemEndpoint.SendText(const AText: string; out AErr: string): Boolean;
var
  Frame: TFFIncoming;
begin
  AErr := '';
  if FClosed then
  begin
    AErr := 'transport is closed';
    Exit(False);
  end;
  Frame.Kind := ikText;
  Frame.Text := AText;
  Frame.Bytes := nil;
  FPeerInbox.Push(Frame);
  Result := True;
end;

function TFFMemEndpoint.SendBinary(const ABytes: TBytes;
  out AErr: string): Boolean;
var
  Frame: TFFIncoming;
begin
  AErr := '';
  if FClosed then
  begin
    AErr := 'transport is closed';
    Exit(False);
  end;
  Frame.Kind := ikBinary;
  Frame.Text := '';
  Frame.Bytes := ABytes;
  FPeerInbox.Push(Frame);
  Result := True;
end;

function TFFMemEndpoint.Recv(ATimeoutMs: Cardinal;
  out AIncoming: TFFIncoming; out AErr: string): TFFRecvResult;
begin
  AErr := '';
  if FInbox.Pop(AIncoming) then
    Exit(rrIncoming);
  if FInbox.IsClosed then
  begin
    AIncoming.Kind := ikClosed;
    AIncoming.Text := '';
    AIncoming.Bytes := nil;
    Exit(rrIncoming);
  end;
  { The fake never blocks; a real endpoint would wait ATimeoutMs here. }
  Result := rrTimeout;
end;

procedure TFFMemEndpoint.Close;
begin
  FClosed := True;
  { Hand the peer a closed inbox: queued frames are still delivered first
    (Pop before IsClosed), then one ikClosed frame. }
  FPeerInbox.Close;
end;

procedure FFMakeMemPair(out A: IFFTransport; out B: IFFTransport);
var
  InboxA, InboxB: IFFInbox;
begin
  InboxA := TFFInbox.Create;
  InboxB := TFFInbox.Create;
  A := TFFMemEndpoint.Create(InboxA, InboxB);
  B := TFFMemEndpoint.Create(InboxB, InboxA);
end;

end.