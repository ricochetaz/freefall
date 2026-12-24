program FreefallConsole;

{ CLI harness. The stage-0 core runs against the in-memory transport pair
  (FFMakeMemPair) and the fake backends, so the whole protocol stack can be
  exercised by hand. Stage 1 adds conn/livedemo: the same envelope code over a
  raw-socket WebSocket to the fake brain (loopback only).

  Usage:
    FreefallConsole                 interactive REPL
    FreefallConsole <command> ...   one-shot command, then exit

  Commands:
    help                            this text
    demo                            scripted stage-0 round trip, prints frames
    conn <ws-url>                   connect to a real brain (loopback ws:// only)
    livedemo [ws-url]               dry-run task against a connected brain
    close                           drop the live connection
    send <event> [k=v ...]          build+validate an envelope, send (live when connected)
    recv [--from a|b] [--timeout ms] wait for one frame and print it
    frame <seq>                     fake capture -> fixture JPEG (live when connected)
    meta <seq>                      send media.frame.meta (live when connected)
    pwprobe [pattern] [--png]       PrintWindow ladder matrix over top-level windows
    livecap [display]               real full-screen capture -> bin\livecap_N.jpg
    ax [pid|title-substring] [--all] live UIA tree dump (read-only)
    loop                            scripted TFFClient session round trip
    inspect                         dump the fake backend state
    exit                            quit (REPL only)

  Endpoint A is the console side, endpoint B stands in for the brain. Need a
  frame you just sent? "send ..." and "frame ..." put it on A; read it back
  with "recv --from b". }

{$APPTYPE CONSOLE}

uses
  System.SysUtils,
  System.Classes,
  System.Diagnostics,
  System.Json,
  Freefall.Protocol.Types,
  Freefall.Protocol.Json,
  Freefall.Protocol.Envelope,
  Freefall.Protocol.Media,
  Freefall.Transport,
  Freefall.Transport.Socket,
  Freefall.Plan,
  Freefall.Privacy,
  Freefall.Safety,
  Freefall.Backend,
  Freefall.Backend.Fakes,
  Freefall.Runner,
  Freefall.Client,
  Freefall.Images,
  Freefall.Backend.Win.Dpi,
  Freefall.Backend.Win.Capture,
  Freefall.Backend.Win.Capture.Window,
  Freefall.Backend.Win.WindowList,
  Freefall.Backend.Win.Probe,
  Freefall.Backend.Win.Audio,
  Freefall.Backend.Win.Ax,
  Freefall.Backend.Win.Hooks,
  Freefall.Backend.Win.Input,
  Vcl.Graphics,
  Vcl.Imaging.pngimage;

var
  FA, FB: IFFTransport;
  FLive: IFFTransport;
  FBackends: TFFFakeBackends;
  FWinCapture: IFFCapture;
  FIdCounter: Integer;
  FFrameSeq: Cardinal;
  FShotSeq: Integer;
  FDpiDetail: string;
  FSessionId: string;

procedure Show(const S: string);
begin
  WriteLn(S);
end;

function NextTs: Double;
begin
  Inc(FIdCounter);
  Result := FIdCounter;
end;

function HexByte(B: Byte): string;
const
  Digits: array[0..15] of Char =
    '0123456789ABCDEF';
begin
  Result := Digits[Byte(B shr 4)] + Digits[Byte(B and $F)];
end;

function MediaKindName(K: Byte): string;
begin
  case K of
    1: Result := 'screen_frame';
    2: Result := 'audio_in';
    3: Result := 'voice_out';
  else
    Result := 'unknown';
  end;
end;

function KindName(K: TFFPlannedEventKind): string;
begin
  case K of
    pekMouseMove: Result := 'mouse_move';
    pekMouseDown: Result := 'mouse_down';
    pekMouseUp: Result := 'mouse_up';
    pekScroll: Result := 'scroll';
    pekKeyDown: Result := 'key_down';
    pekKeyUp: Result := 'key_up';
    pekUnicode: Result := 'unicode';
    pekSleep: Result := 'sleep';
  end;
end;

function JoinStrings(const Names: TFFStringArray): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to High(Names) do
  begin
    if I > 0 then
      Result := Result + ',';
    Result := Result + Names[I];
  end;
end;

{ Clip a title for one-line harness output; MaxLen caps the visible part. }
function Clip(const S: string; MaxLen: Integer): string;
begin
  if Length(S) > MaxLen then
    Result := Copy(S, 1, MaxLen) + '.'
  else
    Result := S;
end;

function WinFailName(F: TFFWindowFailure): string;
begin
  case F of
    wfHung: Result := 'skipped (window hung)';
    wfBlank: Result := 'blank (ladder saw no paintable content)';
    wfFailed: Result := 'failed (ladder exhausted: bounds or API)';
  else
    Result := 'failed';
  end;
end;

{ Stage-2 spike helper: one top-down BGRA bitmap to a .png file on disk.
  Rows are copied straight into a 24-bit TBitmap (alpha lane dropped),
  then the RTL PNG writer saves it. Use for eyeballing PrintWindow output. }
procedure SaveBmpAsPng(const APath: string; const ABitmap: TFFBitmap);
var
  Bmp: TBitmap;
  Png: TPngImage;
  Stream: TFileStream;
  X, Y: Integer;
  Dst, Src: PByte;
begin
  Bmp := TBitmap.Create;
  Png := TPngImage.Create;
  Stream := nil;
  try
    Bmp.PixelFormat := pf24bit;
    Bmp.Width := ABitmap.Width;
    Bmp.Height := ABitmap.Height;
    { pf24bit rows count bottom-up and carry 3 bytes per pixel. }
    for Y := 0 to ABitmap.Height - 1 do
    begin
      Dst := Bmp.ScanLine[ABitmap.Height - 1 - Y];
      Src := @ABitmap.Pix[Y * ABitmap.Width * 4];
      for X := 0 to ABitmap.Width - 1 do
      begin
        Dst^ := Src^;
        Dst[1] := Src[1];
        Dst[2] := Src[2];
        Inc(Dst, 3);
        Inc(Src, 4);
      end;
    end;
    Png.Assign(Bmp);
    Stream := TFileStream.Create(APath, fmCreate);
    Png.SaveToStream(Stream);
  finally
    if Stream <> nil then
      Stream.Free;
    Png.Free;
    Bmp.Free;
  end;
end;

{ Target for send/frame/meta: the live WebSocket once one is connected,
  otherwise endpoint A of the in-memory pair. Endpoint B stays the fake brain. }
function LivePeer: IFFTransport;
begin
  if FLive <> nil then
    Exit(FLive);
  Result := FA;
end;

{ ------- envelope helpers ------- }

function SendEnvelope(Env: TFFEnvelope; Peer: IFFTransport;
  const ALab: string): Boolean;
var
  Err: string;
begin
  Result := False;
  try
    Env.Validate;
  except
    on E: EFFEnvelope do
    begin
      Show('  validation rejected: ' + E.Message);
      Exit;
    end;
  end;
  Show('  -> ' + ALab + ': ' + Env.ToJson);
  if not Peer.SendText(Env.ToJson, Err) then
  begin
    Show('  send failed (' + ALab + '): ' + Err);
    Exit;
  end;
  Result := True;
end;

function MakeClientEnvelope(const AEvent: string): TFFEnvelope;
begin
  Result := TFFEnvelope.Create(AEvent);
end;

{ Brain-to-client frames need id + session + ts; fill them in automatically. }
function MakeBrainEnvelope(const AEvent: string): TFFEnvelope;
begin
  Result := TFFEnvelope.Create(AEvent);
  Inc(FIdCounter);
  Result.Id := 'h' + IntToStr(FIdCounter);
  Result.SetSession(FSessionId);
  Result.SetTs(FIdCounter);
end;

procedure PrintIncoming(const Msg: TFFIncoming; const ALab: string);
var
  H: TFFMediaHeader;
  I: Integer;
  S: string;
begin
  case Msg.Kind of
    ikText:
      Show('  <- ' + ALab + ' (text): ' + Msg.Text);
    ikBinary:
      begin
        if not FFReadHeader(Msg.Bytes, 0, H) then
        begin
          Show('  <- ' + ALab + ' (binary): short frame');
          Exit;
        end;
        Show('  <- ' + ALab + ' (binary): kind=' + MediaKindName(H.Kind) +
          ' ts=' + FloatToStr(H.Ts) + ' seq=' + IntToStr(H.Seq) +
          ' payload=' + IntToStr(Length(Msg.Bytes) - FF_HEADER_SIZE) +
          ' bytes');
        S := '';
        for I := 0 to FF_HEADER_SIZE - 1 do
          S := S + HexByte(Msg.Bytes[I]);
        Show('     head: ' + S);
      end;
    ikClosed:
      Show('  <- ' + ALab + ': closed');
  end;
end;

procedure RecvOne(Peer: IFFTransport; ATimeoutMs: Cardinal;
  const ALab: string);
var
  Msg: TFFIncoming;
  Err: string;
  Res: TFFRecvResult;
begin
  Res := Peer.Recv(ATimeoutMs, Msg, Err);
  case Res of
    rrTimeout:
      Show('  <- ' + ALab + ': nothing within ' + IntToStr(ATimeoutMs) + ' ms');
    rrError:
      Show('  <- ' + ALab + ': recv error: ' + Err);
  else
    PrintIncoming(Msg, ALab);
  end;
end;

{ ------- commands ------- }

procedure CmdHelp;
begin
  Show('commands:');
  Show('  demo                            scripted stage-0 round trip');
  Show('  conn <ws-url>                   connect to a live brain (loopback ws:// only)');
  Show('  livedemo [ws-url]               dry-run task against a live brain');
  Show('  close                           drop the live connection');
  Show('  send <event> [k=v ...]          build+validate, send (live when connected)');
  Show('  recv [--from a|b] [--timeout ms]');
  Show('  frame <seq>                     fake capture -> binary frame (live when connected)');
  Show('  meta <seq>                      media.frame.meta (live when connected)');
  Show('  pwprobe [pattern] [--png]       PrintWindow ladder matrix (stage-2 spike)');
  Show('  livecap [display]               real full-screen capture -> livecap_N.jpg');
  Show('  loop                            scripted TFFClient session round trip');
  Show('  inspect                         fake backend state dump');
  Show('  win                             stage-4 Win backend wiring (input/probe/monitor)');
  Show('  ax [pid|title] [--all]          live UIA tree dump (read-only)');
  Show('  exit                            quit');
end;

procedure CmdSend(const Args: TArray<string>);
var
  Event, Key, Val: string;
  Env: TFFEnvelope;
  I, Eq: Integer;
  Ok: Boolean;
begin
  if Length(Args) = 0 then
  begin
    Show('usage: send <event> [k=v ...]');
    Exit;
  end;
  Event := Args[0];
  if not IsKnownEvent(Event) then
  begin
    Show('unknown event: ' + Event);
    Exit;
  end;
  Ok := True;
  for I := 1 to High(Args) do
  begin
    Eq := Pos('=', Args[I]);
    if Eq <= 1 then
    begin
      Show('bad pair (want key=value): ' + Args[I]);
      Ok := False;
      Break;
    end;
  end;
  if not Ok then
    Exit;
  if EventDirection(Event) = edBrainToClient then
    Env := MakeBrainEnvelope(Event)
  else
    Env := MakeClientEnvelope(Event);
  try
    for I := 1 to High(Args) do
    begin
      Eq := Pos('=', Args[I]);
      Key := Copy(Args[I], 1, Eq - 1);
      Val := Copy(Args[I], Eq + 1, MaxInt);
      FFWriteString(Env.Data, Key, Val);
    end;
    SendEnvelope(Env, LivePeer, 'out');
  finally
    Env.Free;
  end;
end;

procedure CmdRecv(const Args: TArray<string>);
var
  Peer: IFFTransport;
  Lab: string;
  Timeout: Cardinal;
  I: Integer;
begin
  Peer := LivePeer;
  Lab := 'out';
  Timeout := 1000;
  I := 0;
  while I < Length(Args) do
  begin
    if SameText(Args[I], '--from') then
    begin
      if (I + 1 < Length(Args)) and SameText(Args[I + 1], 'b') then
      begin
        Peer := FB;
        Lab := 'B';
      end;
      Inc(I);
    end
    else if SameText(Args[I], '--timeout') then
    begin
      if I + 1 < Length(Args) then
        Timeout := StrToIntDef(Args[I + 1], Timeout);
      Inc(I);
    end;
    Inc(I);
  end;
  RecvOne(Peer, Timeout, Lab);
end;

procedure CmdFrame(const Args: TArray<string>);
var
  Seq: Cardinal;
  Plan: TFFCapturePlan;
  Frame: TFFFrame;
  H: TFFMediaHeader;
  Bytes: TBytes;
  Err: string;
begin
  if Length(Args) = 0 then
  begin
    Show('usage: frame <seq>');
    Exit;
  end;
  Seq := StrToIntDef(Args[0], 0);
  Plan := Default(TFFCapturePlan);
  if not FBackends.Capture.Grab(1, Plan, Frame, Err) then
  begin
    Show('capture failed: ' + Err);
    Exit;
  end;
  H.Kind := 1;
  H.Ts := NextTs;
  H.Seq := Seq;
  Bytes := FFFrame(1, H, Frame.Jpeg);
  Err := '';
  if not LivePeer.SendBinary(Bytes, Err) then
  begin
    Show('send failed: ' + Err);
    Exit;
  end;
  Show('frame seq=' + IntToStr(Seq) + ': ' + IntToStr(Integer(Frame.Width)) +
    'x' + IntToStr(Integer(Frame.Height)) + ', jpeg ' +
    IntToStr(Length(Frame.Jpeg)) +
    ' bytes, wire ' + IntToStr(Length(Bytes)) + ' bytes (read with: ' +
    'recv --from b)');
end;

procedure CmdMeta(const Args: TArray<string>);
var
  Seq: Cardinal;
  Meta: TFFFrameMeta;
  Env: TFFEnvelope;
begin
  if Length(Args) = 0 then
  begin
    Show('usage: meta <seq>');
    Exit;
  end;
  Seq := StrToIntDef(Args[0], 0);
  Meta := Default(TFFFrameMeta);
  Meta.Seq := Seq;
  Meta.Width := FFFixtureFrameWidth;
  Meta.HasWidth := True;
  Meta.Height := FFFixtureFrameHeight;
  Meta.HasHeight := True;
  Meta.Display := 1;
  Meta.HasDisplay := True;
  Meta.Scale := 1;
  Meta.HasScale := True;
  Env := MakeClientEnvelope('media.frame.meta');
  try
    FFWriteFrameMeta(Env.Data, Meta);
    SendEnvelope(Env, LivePeer, 'out');
  finally
    Env.Free;
  end;
end;

procedure CmdInspect;
var
  I: Integer;
  Item: TFFPostedItem;
  Names: TFFStringArray;
  S: string;
begin
  Show('capture:   grabs=' + IntToStr(FBackends.Capture.Grabs) +
    ' owner=' + BoolToStr(FBackends.Capture.HasOwner));
  if FBackends.Capture.HasOwner then
    Show('           pid=' + IntToStr(FBackends.Capture.Owner.Pid) +
      ' start=' + UIntToStr(FBackends.Capture.Owner.StartTime));
  Show('windows:   ' + IntToStr(Length(FBackends.Capture.WindowList)));
  Show('input:     posted=' + IntToStr(FBackends.Input.Posted.Count) +
    ' releases=' + IntToStr(FBackends.Input.Released.Count));
  for I := 0 to FBackends.Input.Posted.Count - 1 do
  begin
    Item := FBackends.Input.Posted[I];
    S := '  [' + IntToStr(I) + '] ' + ModeToWire(Item.Mode) + ' ' +
      KindName(Item.Event.Kind);
    if Item.Event.Key <> '' then
      S := S + ', key=' + Item.Event.Key;
    Show(S);
  end;
  Names := FBackends.Input.Held.Names;
  S := 'held:      ' + IntToStr(Length(Names));
  if Length(Names) > 0 then
    S := S + ', ' + JoinStrings(Names);
  Show(S);
end;

{ ------- stage-4 Drive: real Win backend wiring ------- }

{ Decimal string of a UInt64 (start times are 64-bit FILETIME ticks). }
function FFUint64Str(V: UInt64): string;
var
  S: string;
  U: UInt64;
begin
  if V = 0 then
    Exit('0');
  S := '';
  U := V;
  while U > 0 do
  begin
    S := Char(Ord('0') + Integer(U mod 10)) + S;
    U := U div 10;
  end;
  Result := S;
end;

{ Wire the real Windows backends and exercise them read-only: the input
  backend, the process probe and the live user-input monitor. Nothing is
  posted to the OS and the headless suite never calls this (it drives the
  fakes), so this is the stage-4 drive wiring probe: it proves the three Win
  units link into the program and assemble into TFFBackends. }
procedure CmdWin;
var
  Backends: TFFBackends;
  Monitor: TFFHookMonitor;
  MonitorErr: string;
  Wins: TArray<TFFWindowEntry>;
  Events: TArray<TFFUserEvent>;
  StartTime: UInt64;
  Img: string;
  I: Integer;
begin
  Show('== Freefall Win backends (stage-4 drive wiring) ==');

  Backends.Input := TFFWinInput.Create;
  Backends.Probe := TFFWinProbe.Create;
  Show('input: ' + Backends.Input.Name);

  Wins := FFWindows;
  Show('windows: ' + IntToStr(Length(Wins)));
  for I := 0 to High(Wins) do
  begin
    if I >= 5 then
    begin
      Show('  ... ' + IntToStr(Length(Wins) - 5) + ' more');
      Break;
    end;
    Show('  [' + IntToStr(I) + '] pid=' + IntToStr(Wins[I].Info.Owner.Pid) +
      ' start=' + FFUint64Str(Wins[I].Info.Owner.StartTime));
  end;

  if Length(Wins) > 0 then
  begin
    if FFStartTimeRaw(Wins[0].Info.Owner.Pid, StartTime) then
      Show('raw start: ' + FFUint64Str(StartTime));
    if FFImagePathRaw(Wins[0].Info.Owner.Pid, Img) then
      Show('raw image: ' + Img);
    if Backends.Probe.StartTime(Wins[0].Info.Owner.Pid, StartTime) then
      Show('probe start: ' + FFUint64Str(StartTime));
  end;
  Backends.Probe := nil;

  { Live user-input monitor: install, drain once, tear down. }
  Monitor := FFStartMonitor(MonitorErr);
  if Monitor = nil then
    Show('monitor: ' + MonitorErr)
  else
  begin
    Show('monitor: hooks installed, user inputs=' +
      FFUint64Str(FFUserInputCount));
    Monitor.Drain(Events);
    Show('drain: ' + IntToStr(Length(Events)) + ' event(s)');
    Monitor.Free;
  end;
  Backends.Input := nil;
end;

{ Live UIA tree dump, read-only (no Act): pick a window by pid or title
  substring (default the topmost one), bind the target from the probe list,
  and read that app's accessibility tree through the real COM backend.
  --all walks every matching window instead of the first match. }
procedure CmdAx(const Args: TArray<string>);
const
  FFMaxLines = 80;
var
  Tops: TArray<TFFTopWindow>;
  Wins: TArray<TFFWindowEntry>;
  Count, I, J, Shown, TotalNodes, PidFilter: Integer;
  Filter: string;
  All: Boolean;
  Target: TFFTargetBinding;
  Region: TFFRect4;
  Frame: TFFUInt2;
  Ax: IFFAccessibility;
  Nodes: TArray<TFFAxNode>;
  Err: string;
  Found: Boolean;

  procedure WalkNode(const ANode: TFFAxNode; ADepth: Integer);
  var
    K: Integer;
    Line: string;
  begin
    Inc(TotalNodes);
    if Shown >= FFMaxLines then
      Exit;
    Inc(Shown);
    Line := StringOfChar(' ', ADepth * 2) + ANode.Role;
    if ANode.Title <> '' then
      Line := Line + ' "' + Clip(ANode.Title, 40) + '"';
    if ANode.LabelName <> '' then
      Line := Line + ' [' + Clip(ANode.LabelName, 30) + ']';
    if ANode.Value <> '' then
      Line := Line + ' = ' + Clip(ANode.Value, 40);
    if not ANode.Enabled then
      Line := Line + ' (off)';
    Show(Line);
    for K := 0 to High(ANode.Children) do
      WalkNode(ANode.Children[K], ADepth + 1);
  end;

begin
  Shown := 0;
  Filter := '';
  All := False;
  for I := 0 to High(Args) do
    if SameText(Args[I], '--all') then
      All := True
    else if Filter = '' then
      Filter := Args[I]
    else
    begin
      Show('usage: ax [pid|title-substring] [--all]');
      Exit;
    end;

  Count := FFEnumerateTopWindows(Tops);
  if Count = 0 then
  begin
    Show('no top-level windows');
    Exit;
  end;
  Wins := FFWindows;
  PidFilter := StrToIntDef(Filter, -1);

  for I := 0 to Count - 1 do
  begin
    if Filter <> '' then
      if PidFilter >= 0 then
      begin
        if Cardinal(PidFilter) <> Tops[I].Pid then
          Continue;
      end
      else if Pos(UpperCase(Filter), UpperCase(Tops[I].Title)) = 0 then
        Continue;

    Found := False;
    for J := 0 to High(Wins) do
      if Wins[J].Info.Owner.Pid = Tops[I].Pid then
      begin
        Found := True;
        Target := Wins[J].Info.Owner;
        Region := Wins[J].Info.Rect;
        Break;
      end;
    if not Found then
    begin
      Show('  skip pid=' + IntToStr(Tops[I].Pid) + ': no probe binding');
      Continue;
    end;

    Frame[0] := Round(Region[2]);
    Frame[1] := Round(Region[3]);
    if Ax = nil then
    begin
      Ax := FFMakeWinAx(False, Err);
      if (Ax = nil) or (Err <> '') then
      begin
        Show('ax backend: ' + Err);
        Exit;
      end;
    end;

    TotalNodes := 0;
    if not Ax.Tree(Target, Region, Frame, Nodes, Err) then
    begin
      Show('  tree pid=' + IntToStr(Tops[I].Pid) + ': ' + Err);
      Continue;
    end;
    Show('" ' + Clip(Tops[I].Title, 60) + '" pid=' + IntToStr(Tops[I].Pid) +
      ' rect=' + IntToStr(Round(Region[2])) + 'x' + IntToStr(Round(Region[3])));
    for J := 0 to High(Nodes) do
      WalkNode(Nodes[J], 0);
    Show('  roots=' + IntToStr(Length(Nodes)) + ' nodes=' + IntToStr(TotalNodes));
    if not All then
      Exit;
  end;
  if Shown >= FFMaxLines then
    Show('  ... output capped at ' + IntToStr(FFMaxLines) + ' lines');
end;

{ ------- stage-2 spike commands ------- }

procedure CmdPwProbe(const Args: TArray<string>);
var
  Pattern: string;
  WantPng: Boolean;
  A: string;
  Tops: TArray<TFFTopWindow>;
  Count, I, Rung: Integer;
  Shot: TFFBitmap;
  Fail: TFFWindowFailure;
  Sw: TStopwatch;
  BinDir: string;
begin
  Pattern := '';
  WantPng := False;
  for A in Args do
    if SameText(A, '--png') then
      WantPng := True
    else if Pattern = '' then
      Pattern := A;

  Count := FFEnumerateTopWindows(Tops);
  Show('pwprobe: ' + IntToStr(Count) + ' top-level windows enumerated');
  if Pattern <> '' then
    Show('title filter: ' + Pattern);

  BinDir := ExtractFilePath(ParamStr(0)) + 'spike';
  if WantPng then
  begin
    try
      ForceDirectories(BinDir);
    except
      on E: Exception do
      begin
        Show('cannot create ' + BinDir + ': ' + E.Message);
        WantPng := False;
      end;
    end;
    if WantPng then
      Show('where rung > 0: PNG dumps -> ' + BinDir);
  end;

  for I := 0 to Count - 1 do
  begin
    if (Pattern <> '') and
       (Pos(UpperCase(Pattern), UpperCase(Tops[I].Title)) = 0) then
      Continue;
    Sw := TStopwatch.StartNew;
    if FFPrintWindowLadder(Tops[I].Hwnd, Shot, Rung, Fail) then
    begin
      Show('#' + IntToStr(I) + ' pid=' + IntToStr(Integer(Tops[I].Pid)) +
        ' rung=' + IntToStr(Rung) + ' ' + IntToStr(Shot.Width) + 'x' +
        IntToStr(Shot.Height) + ' ' + IntToStr(Sw.ElapsedMilliseconds) +
        'ms  "' + Clip(Tops[I].Title, 48) + '"');
      if WantPng then
        SaveBmpAsPng(BinDir + '\' + IntToStr(Integer(Tops[I].Pid)) + '_' +
          IntToStr(I) + '.png', Shot);
    end
    else
      Show('#' + IntToStr(I) + ' pid=' + IntToStr(Integer(Tops[I].Pid)) +
        ' rung=0 (' + IntToStr(Sw.ElapsedMilliseconds) + 'ms) ' +
        WinFailName(Fail) + '  "' + Clip(Tops[I].Title, 48) + '"');
  end;
  Show('pwprobe done');
end;

procedure CmdLiveCap(const Args: TArray<string>);
var
  Disps: TArray<TFFDisplayInfo>;
  I, Idx: Integer;
  Plan: TFFCapturePlan;
  Frame: TFFFrame;
  Err: string;
  Path: string;
  Stream: TFileStream;
  Sw: TStopwatch;
begin
  if FWinCapture = nil then
    FWinCapture := FFMakeWinCapture;

  Disps := FWinCapture.Displays;
  Show('displays: ' + IntToStr(Length(Disps)));
  for I := 0 to High(Disps) do
    Show('  [' + IntToStr(I) + '] ' + IntToStr(Round(Disps[I].WidthPt)) +
      'x' + IntToStr(Round(Disps[I].HeightPt)) + ' at (' +
      IntToStr(Round(Disps[I].Origin[0])) + ', ' +
      IntToStr(Round(Disps[I].Origin[1])) + ')');

  Idx := 0;
  if Length(Args) > 0 then
    Idx := StrToIntDef(Args[0], 0);
  if (Idx < 0) or (Idx >= Length(Disps)) then
  begin
    Show('display ' + IntToStr(Idx) + ' not found');
    Exit;
  end;

  Plan := Default(TFFCapturePlan);
  Inc(FShotSeq);
  Path := ExtractFilePath(ParamStr(0)) + 'livecap_' + IntToStr(Idx) + '_' +
    IntToStr(FShotSeq) + '.jpg';
  Sw := TStopwatch.StartNew;
  if not FWinCapture.Grab(Cardinal(Idx), Plan, Frame, Err) then
  begin
    Show('grab failed: ' + Err);
    Exit;
  end;
  Show('grabbed ' + IntToStr(Frame.Width) + 'x' + IntToStr(Frame.Height) +
    ', ' + IntToStr(Length(Frame.Jpeg)) + ' bytes in ' +
    IntToStr(Sw.ElapsedMilliseconds) + ' ms');
  Stream := TFileStream.Create(Path, fmCreate);
  try
    Stream.Write(Frame.Jpeg[0], Length(Frame.Jpeg));
  finally
    Stream.Free;
  end;
  Show('saved: ' + Path);
end;

{ ------- the scripted demo ------- }

{ Build a runner bound to fake backends for one scripted target: a window tree
  (an enabled button and a disabled field) and one published frame, so element
  and pointer lines have something to act on. The caller owns ARunner. }
procedure BuildRunnerSession(out ARig: TFFFakeBackends; out ARunner: TFFRunner;
  out ATableName: string);
var
  Binding: TFFTargetBinding;
  Region: TFFRect4;
  Size: TFFUInt2;
  Nodes: TArray<TFFAxNode>;
  Node: TFFAxNode;
  Elements: TArray<TFFAxElement>;
  Unchanged: Boolean;
  Truncated: Boolean;
  Err: string;
begin
  ATableName := '';
  Binding.Pid := 4242;
  Binding.StartTime := 777;
  ARig := FFMakeFakeBackends(True, Binding);

  Node := Default(TFFAxNode);
  Node.Role := 'button';
  Node.Title := 'Save';
  Node.Enabled := True;
  Node.HasOwner := True;
  Node.Owner := Binding;
  Node.Rect[0] := 100; Node.Rect[1] := 50;
  Node.Rect[2] := 60; Node.Rect[3] := 20;
  SetLength(Nodes, 2);
  Nodes[0] := Node;
  Node := Default(TFFAxNode);
  Node.Role := 'field';
  Node.Title := 'Search';
  Node.Enabled := False;
  Node.HasOwner := True;
  Node.Owner := Binding;
  Node.Rect[0] := 100; Node.Rect[1] := 120;
  Node.Rect[2] := 200; Node.Rect[3] := 24;
  Nodes[1] := Node;
  ARig.Ax.TreeNodes := Nodes;

  ARunner := TFFRunner.Create(ARig.Input, ARig.Ax, fmDryRun, False,
    'windows');
  ARunner.Bind(Binding, 'demo app');

  Region[0] := 0; Region[1] := 0; Region[2] := 1280; Region[3] := 800;
  Size[0] := 1280; Size[1] := 800;
  if not ARunner.PublishFrame(1, Region, Size, Nodes, ATableName, Elements,
      Unchanged, Truncated, Err) then
    ATableName := '';
end;

{ Print one batch of command results the way computer.command.results carries
  them: ok/error, via, planned events, element read-back and released names. }
procedure PrintResults(const AResults: TArray<TFFCommandResult>);
var
  R: TFFCommandResult;
  I, J: Integer;
  S: string;
begin
  for I := 0 to High(AResults) do
  begin
    R := AResults[I];
    if R.HasError then
      Show('  result ' + R.CmdId + ': error ' + R.Error)
    else if R.HasVia then
      Show('  result ' + R.CmdId + ': ok via=' + R.Via)
    else
      Show('  result ' + R.CmdId + ': ok');
    for J := 0 to High(R.Planned) do
      Show('    planned[' + IntToStr(J) + '] ' + R.Planned[J]);
    if R.HasElementReadBack then
    begin
      S := '    element role=' + R.Role;
      if R.HasTitle then
        S := S + ' title=' + R.Title;
      if R.HasLabel then
        S := S + ' label=' + R.LabelName;
      Show(S);
    end;
    if R.HasReleased then
    begin
      S := '    released';
      for J := 0 to High(R.Released) do
        S := S + ' ' + R.Released[J];
      Show(S);
    end;
  end;
end;

procedure AddDemoDisplay(Disps: TJSONArray);
var
  Disp: TJSONObject;
  Orig: TJSONArray;
begin
  Disp := TJSONObject.Create;
  Disp.AddPair(TJSONPair.Create('id', FFNumber(Int64(1))));
  Disp.AddPair(TJSONPair.Create('width_pt', FFNumber(Int64(1280))));
  Disp.AddPair(TJSONPair.Create('height_pt', FFNumber(Int64(800))));
  Disp.AddPair(TJSONPair.Create('scale', FFNumber(1.0)));
  Orig := TJSONArray.Create;
  Orig.AddElement(FFNumber(Int64(0)));
  Orig.AddElement(FFNumber(Int64(0)));
  Disp.AddPair(TJSONPair.Create('origin', Orig));
  Disps.AddElement(Disp);
end;

procedure DemoClientCreate(APeer: IFFTransport);
var
  Disps: TJSONArray;
  Env: TFFEnvelope;
begin
  Show('-- session.create (client -> brain)');
  Disps := TJSONArray.Create;
  try
    AddDemoDisplay(Disps);
    Env := MakeClientEnvelope('session.create');
    try
      FFWriteSessionCreate(Env.Data, [fmDryRun], fmDryRun, 'screen', Disps,
        ['ax.query'], 'dry-run', 'windows', 'freefall-console');
      SendEnvelope(Env, APeer, 'A->channel');
    finally
      Env.Free;
    end;
  finally
    Disps.Free;
  end;
end;

procedure DemoBrainSessionCreated;
var
  Env: TFFEnvelope;
begin
  Show('-- session.created (brain -> client, scripted reply)');
  Env := MakeBrainEnvelope('session.created');
  try
    FFWriteString(Env.Data, 'session', FSessionId);
    FFWriteString(Env.Data, 'brain', 'fake:demo');
    FFWriteString(Env.Data, 'provider', 'fake');
    SendEnvelope(Env, FB, 'B->channel');
  finally
    Env.Free;
  end;
  RecvOne(FA, 100, 'A');
end;

procedure DemoInputText;
var
  Env: TFFEnvelope;
begin
  Show('-- input.text.append (client -> brain)');
  Env := MakeClientEnvelope('input.text.append');
  try
    FFWriteInputText(Env.Data, 'show me a dry run', False, False);
    SendEnvelope(Env, FA, 'A->channel');
  finally
    Env.Free;
  end;
end;

procedure DemoCommandResults;
var
  Rig: TFFFakeBackends;
  Runner: TFFRunner;
  TableName: string;
  Results: TArray<TFFCommandResult>;
  Cmd: TFFWireCommand;
  Env: TFFEnvelope;
begin
  Show('-- computer.command.results (client -> brain, run through TFFRunner)');
  BuildRunnerSession(Rig, Runner, TableName);
  try
    SetLength(Results, 3);

    { Element line: identity re-read, read-back, and the dry-run plan of the
      ax verb against the published table. }
    Cmd := Default(TFFWireCommand);
    Cmd.CmdId := 'cmd-1';
    Cmd.Line := 'press #1';
    Cmd.HasElement := True;
    Cmd.ElementTable := TableName;
    Cmd.ElementN := 1;
    Runner.RunCommand(Cmd, NextTs, Results[0]);

    { Pointer line: planned move + click in the published frame. }
    Cmd := Default(TFFWireCommand);
    Cmd.CmdId := 'cmd-2';
    Cmd.Line := 'click 100 100';
    Cmd.HasSeq := True;
    Cmd.Seq := 1;
    Runner.RunCommand(Cmd, NextTs, Results[1]);

    { Release-all line: the dry-run plans the release. }
    Cmd := Default(TFFWireCommand);
    Cmd.CmdId := 'cmd-3';
    Cmd.Line := 'release all';
    Runner.RunCommand(Cmd, NextTs, Results[2]);

    PrintResults(Results);
    Env := MakeClientEnvelope('computer.command.results');
    try
      FFWriteCommandResults(Env.Data, Results);
      SendEnvelope(Env, FA, 'A->channel');
    finally
      Env.Free;
    end;
  finally
    Runner.Free;
  end;
end;

procedure DemoFakeInput;
var
  Events: TArray<TFFPlannedEvent>;
  Released: TFFStringArray;
  Via: string;
  Err: string;
begin
  Show('-- fake input backend: post, hold, release');
  SetLength(Events, 4);
  Events[0].Kind := pekKeyDown;
  Events[0].Key := 'ctrl';
  Events[1].Kind := pekKeyDown;
  Events[1].Key := 'a';
  Events[2].Kind := pekKeyUp;
  Events[2].Key := 'a';
  Events[3].Kind := pekKeyUp;
  Events[3].Key := 'ctrl';
  if not FBackends.Input.Post(Events, fmDrive, False,
      Default(TFFTargetBinding), Via, Err) then
  begin
    Show('  post failed: ' + Err);
    Exit;
  end;
  Show('  posted 4 events via=' + Via);
  Show('  held: ' + JoinStrings(FBackends.Input.Held.Names));
  if FBackends.Input.ReleaseAll(Released, Err) then
    Show('  released: ' + JoinStrings(Released))
  else
    Show('  release failed: ' + Err);
end;

procedure DemoBinaryFrame;
var
  Plan: TFFCapturePlan;
  Frame: TFFFrame;
  H: TFFMediaHeader;
  Bytes: TBytes;
  Meta: TFFFrameMeta;
  Env: TFFEnvelope;
  Err: string;
begin
  Show('-- capture fixture frame -> binary screen_frame');
  Plan := Default(TFFCapturePlan);
  if not FBackends.Capture.Grab(1, Plan, Frame, Err) then
  begin
    Show('  capture failed: ' + Err);
    Exit;
  end;
  Show('  captured ' + IntToStr(Integer(Frame.Width)) + 'x' +
    IntToStr(Integer(Frame.Height)) +
    ', jpeg ' + IntToStr(Length(Frame.Jpeg)) + ' bytes');
  H.Kind := 1;
  H.Ts := NextTs;
  H.Seq := 7;
  Bytes := FFFrame(1, H, Frame.Jpeg);
  if not FA.SendBinary(Bytes, Err) then
  begin
    Show('  send failed: ' + Err);
    Exit;
  end;
  Show('  sent binary screen_frame seq=7 on endpoint A');
  RecvOne(FB, 100, 'B');

  Show('-- media.frame.meta (client -> brain)');
  Meta := Default(TFFFrameMeta);
  Meta.Seq := 7;
  Meta.Width := Frame.Width;
  Meta.HasWidth := True;
  Meta.Height := Frame.Height;
  Meta.HasHeight := True;
  Meta.Display := 1;
  Meta.HasDisplay := True;
  Meta.Scale := 1;
  Meta.HasScale := True;
  Env := MakeClientEnvelope('media.frame.meta');
  try
    FFWriteFrameMeta(Env.Data, Meta);
    SendEnvelope(Env, FA, 'A->channel');
  finally
    Env.Free;
  end;
end;

procedure DemoBrainToClient;
var
  Env: TFFEnvelope;
  Cmd: TJSONObject;
  Cmds: TJSONArray;
begin
  Show('-- scripted brain -> client frames');

  Env := MakeBrainEnvelope('say');
  try
    FFWriteString(Env.Data, 'text', 'demo: one line from the brain');
    SendEnvelope(Env, FB, 'B->channel');
  finally
    Env.Free;
  end;
  RecvOne(FA, 100, 'A');

  Env := MakeBrainEnvelope('computer.commands');
  try
    Cmd := TJSONObject.Create;
    FFWriteString(Cmd, 'cmd_id', 'c-1');
    FFWriteString(Cmd, 'line', 'click 100 100');
    Cmds := TJSONArray.Create;
    Cmds.AddElement(Cmd);
    FFWriteArray(Env.Data, 'cmds', Cmds);
    FFWriteString(Env.Data, 'turn', 't-1');
    SendEnvelope(Env, FB, 'B->channel');
  finally
    Env.Free;
  end;
  RecvOne(FA, 100, 'A');

  Env := MakeBrainEnvelope('task.updated');
  try
    FFWriteString(Env.Data, 'task_id', 'task-1');
    FFWriteString(Env.Data, 'state', 'active');
    FFWriteString(Env.Data, 'title', 'Demo task');
    SendEnvelope(Env, FB, 'B->channel');
  finally
    Env.Free;
  end;
  RecvOne(FA, 100, 'A');

  Env := MakeBrainEnvelope('computer.label.updated');
  try
    FFWriteString(Env.Data, 'label', 'demo window');
    SendEnvelope(Env, FB, 'B->channel');
  finally
    Env.Free;
  end;
  RecvOne(FA, 100, 'A');

  Env := MakeBrainEnvelope('error');
  try
    FFWriteString(Env.Data, 'code', 'stale_target');
    FFWriteString(Env.Data, 'message', 'demo error frame');
    SendEnvelope(Env, FB, 'B->channel');
  finally
    Env.Free;
  end;
  RecvOne(FA, 100, 'A');
end;

procedure CmdDemo;
var
  Err: string;
begin
  Show('== FreefallConsole demo (in-memory transport + fakes) ==');
  if not FFCheckBrainUrl('ws://127.0.0.1:8765/v1/session', Err) then
    Show('guard problem: ' + Err);
  Show('URL guard accepts ws://127.0.0.1:8765/v1/session');
  if FFCheckBrainUrl('wss://example.com/x', Err) then
    Show('guard problem: wss should be refused')
  else
    Show('URL guard refuses wss:// (' + Err + ')');
  Show('');

  DemoClientCreate(FA);
  RecvOne(FB, 100, 'B');
  DemoBrainSessionCreated;
  Show('');
  DemoInputText;
  RecvOne(FB, 100, 'B');
  DemoCommandResults;
  RecvOne(FB, 100, 'B');
  Show('');
  DemoFakeInput;
  Show('');
  DemoBinaryFrame;
  Show('');
  DemoBrainToClient;
  Show('');
  Show('demo done');
end;

{ ------- the session loop: TFFClient against a scripted fake brain ------- }

{ One scripted brain frame sent on the far side of the pair. AData is taken
  over by the envelope, like the test-side BrainFrame helper. }
procedure ScriptBrainFrame(AB: IFFTransport; const AEvent: string;
  AData: TJSONObject; const ASession: string; out AErr: string);
var
  Env: TFFEnvelope;
begin
  Inc(FIdCounter);
  Env := TFFEnvelope.Create(AEvent);
  AErr := '';
  try
    Env.Id := 'lb' + IntToStr(FIdCounter);
    Env.SetSession(ASession);
    Env.SetTs(FIdCounter);
    Env.AssignData(AData, True);
    Env.Validate;
    if not AB.SendText(Env.ToJson, AErr) then
      Show('  brain send failed: ' + AErr)
  except
    on E: EFFEnvelope do
      Show('  scripted frame ' + AEvent + ' rejected: ' + E.Message);
  end;
  Env.Free;
end;

{ Read one text frame off the brain side of the pair. }
function BrainRecvText(AB: IFFTransport; out AJson: string;
  out AErr: string): Boolean;
var
  Msg: TFFIncoming;
  Res: TFFRecvResult;
begin
  AJson := '';
  Res := AB.Recv(0, Msg, AErr);
  if (Res <> rrIncoming) or (Msg.Kind <> ikText) then
  begin
    if AErr = '' then
      AErr := 'expected a text frame from the client';
    Exit(False);
  end;
  AJson := Msg.Text;
  Exit(True);
end;

{ Read one binary frame off the brain side of the pair. }
function BrainRecvBinary(AB: IFFTransport; out ABytes: Integer;
  out AErr: string): Boolean;
var
  Msg: TFFIncoming;
  Res: TFFRecvResult;
begin
  ABytes := 0;
  Res := AB.Recv(0, Msg, AErr);
  if (Res <> rrIncoming) or (Msg.Kind <> ikBinary) then
  begin
    if AErr = '' then
      AErr := 'expected a binary frame from the client';
    Exit(False);
  end;
  ABytes := Length(Msg.Bytes);
  Exit(True);
end;

procedure CmdLoop;
var
  Local, Brain: IFFTransport;
  Fab: TFFFakeBackends;
  Cfg: TFFClientConfig;
  Client: TFFClient;
  Binding: TFFTargetBinding;
  Node: TFFAxNode;
  Nodes: TArray<TFFAxNode>;
  Region: TFFRect4;
  Size: TFFUInt2;
  Elements: TArray<TFFAxElement>;
  TableName: string;
  Unchanged, Truncated: Boolean;
  Data, Cmd, Elem: TJSONObject;
  Arr: TJSONArray;
  Bytes: Integer;
  ErrType, Err, Text: string;

  { Parse one results frame the client sent and print it the demo way. }
  procedure DumpResults(const AText: string);
  var
    Env: TFFEnvelope;
    Results: TArray<TFFCommandResult>;
  begin
    Env := TFFEnvelope.Parse(AText);
    try
      if Env.EventType <> 'computer.command.results' then
        Show('   unexpected event: ' + Env.EventType)
      else if FFReadCommandResults(Env.Data, Results) then
        PrintResults(Results)
      else
        Show('   results payload failed schema');
    finally
      Env.Free;
    end;
  end;

  { Parse the frame metadata and print its geometry. }
  procedure DumpFrameMeta(const AText: string);
  var
    Env: TFFEnvelope;
    Sq, W, H: Double;
  begin
    Env := TFFEnvelope.Parse(AText);
    try
      FFReadNumber(Env.Data, 'seq', Sq);
      FFReadNumber(Env.Data, 'width', W);
      FFReadNumber(Env.Data, 'height', H);
      Show('   frame meta: seq=' + IntToStr(Round(Sq)) + ', size=' +
        IntToStr(Round(W)) + 'x' + IntToStr(Round(H)));
    finally
      Env.Free;
    end;
  end;

  { Parse the element table frame and print what it carries. }
  procedure DumpAxElements(const AText: string);
  var
    Env: TFFEnvelope;
    Tbl: string;
    Arr: TJSONArray;
  begin
    Env := TFFEnvelope.Parse(AText);
    try
      if FFReadString(Env.Data, 'table', Tbl) then
        Show('   elements: table=' + Tbl);
      if FFReadArray(Env.Data, 'elements', Arr) then
        Show('   elements: ' + IntToStr(Arr.Count) + ' rows')
      else
        Show('   elements: unchanged frame');
    finally
      Env.Free;
    end;
  end;

  { Enqueue one command batch on the brain side; the wire shape mirrors
    the schema (cmds[], turn). }
  procedure BrainSendsCommands(const ACmdId, ALine, ATurn: string;
    const ATable: string; AFrameSeq: Integer);
  begin
    Data := TJSONObject.Create;
    Arr := TJSONArray.Create;
    Cmd := TJSONObject.Create;
    FFWriteString(Cmd, 'cmd_id', ACmdId);
    FFWriteString(Cmd, 'line', ALine);
    if ATable <> '' then
    begin
      Elem := TJSONObject.Create;
      FFWriteString(Elem, 'table', ATable);
      FFWriteNumber(Elem, 'n', 1);
      FFWriteObject(Cmd, 'element', Elem);
      Elem.Free;
    end;
    Arr.AddElement(Cmd);
    FFWriteArray(Data, 'cmds', Arr);
    Arr.Free;
    FFWriteString(Data, 'turn', ATurn);
    if AFrameSeq > 0 then
      FFWriteNumber(Data, 'frame_seq', AFrameSeq);
    ScriptBrainFrame(Brain, 'computer.commands', Data, 'loop-session', Err);
  end;

begin
  Show('== FreefallConsole loop (TFFClient over FFMakeMemPair + fake brain) ==');
  FFMakeMemPair(Local, Brain);
  Binding.Pid := 4242;
  Binding.StartTime := 777;
  Fab := FFMakeFakeBackends(True, Binding);

  Cfg.Mode := fmDryRun;
  Cfg.Confirm := cpDeny;
  Cfg.Platform := 'windows';
  Cfg.ClientName := '';
  Cfg.BoundName := '';
  Cfg.DriveConsent := False;
  Client := TFFClient.Create(Local, Fab.Backends, Cfg);
  try
    { Script the happy answer so the deadline is met instantly. }
    Data := TJSONObject.Create;
    FFWriteString(Data, 'session', 'loop-session');
    FFWriteString(Data, 'brain', 'fake-loop');
    ScriptBrainFrame(Brain, 'session.created', Data, 'loop-session', Err);

    Show('-- start');
    if not Client.Start(1000, Err) then
    begin
      Show('   start failed: ' + Err);
      Exit;
    end;
    Show('   session: ' + Client.Session);

    { Start left the session.create on the brain side; drain it so the next
      brain-side read is the frame under test. }
    if not BrainRecvText(Brain, Text, Err) then
    begin
      Show('   no session.create arrived: ' + Err);
      Exit;
    end;
    Show('   brain saw: ' + Text);

    { A noop round trip: brain sends commands, the client drains them and
      the results frame goes back. }
    Show('-- drain: say via computer.commands / computer.command.results');
    BrainSendsCommands('loop-1', 'say hello from the loop', 't-1', '', 0);
    if not Client.Pump(0, ErrType, Err) then
    begin
      Show('   pump failed: ' + Err);
      Exit;
    end;
    Show('   handled: ' + ErrType + ', queue=' +
      IntToStr(Client.QueueCount));
    Show('   results went back:');
    if BrainRecvText(Brain, Text, Err) then
      DumpResults(Text)
    else
      Show('   no results frame: ' + Err);

    { An element round trip: bind + publish a table on the client's runner,
      then the brain's "press #1" runs through run_element. }
    Show('-- drain: press #1 through the published element table');
    Node := Default(TFFAxNode);
    Node.Role := 'button';
    Node.Title := 'Save';
    Node.Enabled := True;
    Node.HasOwner := True;
    Node.Owner := Binding;
    Node.Rect[0] := 100; Node.Rect[1] := 50;
    Node.Rect[2] := 60; Node.Rect[3] := 20;
    SetLength(Nodes, 1);
    Nodes[0] := Node;
    Fab.Ax.TreeNodes := Nodes;
    Client.Runner.Bind(Binding, 'loop app');
    Region[0] := 0; Region[1] := 0; Region[2] := 1280; Region[3] := 800;
    Size[0] := 1280; Size[1] := 800;
    if not Client.Runner.PublishFrame(1, Region, Size, Nodes, TableName,
      Elements, Unchanged, Truncated, Err) then
    begin
      Show('   publish failed: ' + Err);
      Exit;
    end;
    BrainSendsCommands('loop-2', 'press #1', 't-2', TableName, 1);
    if not Client.Pump(0, ErrType, Err) then
    begin
      Show('   pump failed: ' + Err);
      Exit;
    end;
    Show('   handled: ' + ErrType + ', queue=' +
      IntToStr(Client.QueueCount));
    Show('   results went back:');
    if BrainRecvText(Brain, Text, Err) then
      DumpResults(Text)
    else
      Show('   no results frame: ' + Err);

    { Capture wiring: one end-to-end frame over the fake screen - the binary
      payload, the frame metadata and, since the session is bound, the
      ax.elements table (session::capture_once). }
    Show('-- capture: CaptureOnce end to end');
    if not Client.CaptureOnce(Err) then
    begin
      Show('   capture failed: ' + Err);
      Exit;
    end;
    if BrainRecvBinary(Brain, Bytes, Err) then
      Show('   binary frame: ' + IntToStr(Bytes) + ' bytes')
    else
    begin
      Show('   no binary frame: ' + Err);
      Exit;
    end;
    if BrainRecvText(Brain, Text, Err) then
      DumpFrameMeta(Text)
    else
      Show('   no frame meta: ' + Err);
    if BrainRecvText(Brain, Text, Err) then
      DumpAxElements(Text)
    else
      Show('   no element table: ' + Err);

    { An idle pump: nothing arrives, the empty drain sends nothing. }
    if Client.Pump(5, ErrType, Err) then
    begin
      if ErrType = '' then
        Show('-- idle pump ok, nothing pending')
      else
        Show('-- idle pump ok (event: ' + ErrType + ')');
    end
    else
      Show('-- idle pump failed: ' + Err);

    Show('loop complete: start/drain/capture/pump/send all green');
  finally
    Client.Free;
  end;
end;

{ ------- stage 1: live brain over raw-socket WebSocket ------- }

const
  FF_LIVE_SETTLE_MS = 10000;        { wait for session.created after create }
  FF_LIVE_DEMO_BUDGET_MS = 120000;  { give the scripted dry-run this long }

function ConnectLive(const AUrl: string): Boolean;
var
  T: TFFSocketTransport;
  Err: string;
begin
  Result := False;
  if FLive <> nil then
  begin
    Show('already connected; run "close" first');
    Exit;
  end;
  T := TFFSocketTransport.Create;
  if T.Connect(AUrl, Err) then
  begin
    FLive := T;
    Show('connected to ' + AUrl);
    Result := True;
  end
  else
    Show('connect failed: ' + Err);
end;

procedure CmdConnect(const Args: TArray<string>);
var
  Url: string;
begin
  Url := FF_DEFAULT_BRAIN_URL;
  if Length(Args) > 0 then
    Url := Args[0];
  ConnectLive(Url);
end;

procedure CmdClose;
begin
  if FLive = nil then
  begin
    Show('not connected');
    Exit;
  end;
  FLive.Close;
  FLive := nil;
  Show('closed');
end;

procedure SendSyntheticFrame(Seq: Cardinal);
var
  Plan: TFFCapturePlan;
  Frame: TFFFrame;
  H: TFFMediaHeader;
  Bytes: TBytes;
  Err: string;
begin
  Plan := Default(TFFCapturePlan);
  if not FBackends.Capture.Grab(1, Plan, Frame, Err) then
  begin
    Show('capture failed: ' + Err);
    Exit;
  end;
  H.Kind := 1;
  H.Ts := NextTs;
  H.Seq := Seq;
  Bytes := FFFrame(1, H, Frame.Jpeg);
  Err := '';
  if not FLive.SendBinary(Bytes, Err) then
    Show('frame send failed: ' + Err)
  else
    Show('sent synthetic frame seq=' + IntToStr(Seq) + ' (jpeg ' +
      IntToStr(Length(Frame.Jpeg)) + ' bytes)');
end;

procedure SendFrameMeta(Seq: Cardinal);
var
  Meta: TFFFrameMeta;
  Env: TFFEnvelope;
begin
  Meta := Default(TFFFrameMeta);
  Meta.Seq := Seq;
  Meta.Width := FFFixtureFrameWidth;
  Meta.HasWidth := True;
  Meta.Height := FFFixtureFrameHeight;
  Meta.HasHeight := True;
  Meta.Display := 1;
  Meta.HasDisplay := True;
  Meta.Scale := 1;
  Meta.HasScale := True;
  Env := MakeClientEnvelope('media.frame.meta');
  try
    FFWriteFrameMeta(Env.Data, Meta);
    SendEnvelope(Env, FLive, 'livedemo->brain');
  finally
    Env.Free;
  end;
end;

procedure SendCommandResults(const Events: TFFCommandsEvent);
var
  Rig: TFFFakeBackends;
  Runner: TFFRunner;
  TableName: string;
  Results: TArray<TFFCommandResult>;
  Cmd: TFFWireCommand;
  Env: TFFEnvelope;
  I: Integer;
begin
  BuildRunnerSession(Rig, Runner, TableName);
  try
    SetLength(Results, Length(Events.Cmds));
    for I := 0 to High(Events.Cmds) do
    begin
      Cmd := Events.Cmds[I];
      if not Cmd.HasFrameSeq and not Cmd.HasSeq then
      begin
        { The scripted brain sends lines without seq: run them against frame
          1, the one BuildRunnerSession published. }
        Cmd.HasSeq := True;
        Cmd.Seq := 1;
      end;
      Runner.RunCommand(Cmd, NextTs, Results[I]);
    end;
    PrintResults(Results);
    Env := MakeClientEnvelope('computer.command.results');
    try
      FFWriteCommandResults(Env.Data, Results);
      SendEnvelope(Env, FLive, 'livedemo->brain');
    finally
      Env.Free;
    end;
  finally
    Runner.Free;
  end;
end;

function TaskStateName(S: TFFTaskState): string;
begin
  case S of
    tsActive: Result := 'active';
    tsQueued: Result := 'queued';
    tsDone: Result := 'done';
    tsStopped: Result := 'stopped';
  end;
end;

function TryParseBrain(const Json: string; out Env: TFFEnvelope): Boolean;
begin
  Env := nil;
  try
    Env := TFFEnvelope.Parse(Json);
    Result := True;
  except
    on E: EFFEnvelope do
    begin
      Show('  <- unparseable frame: ' + Json);
      Result := False;
    end;
  end;
end;

{ Dispatch one brain text frame; True when the task reached a final state. }
function HandleBrainText(const Txt: string): Boolean;
var
  Env: TFFEnvelope;
  Cmds: TFFCommandsEvent;
  Task: TFFTaskUpdated;
  Req: TFFConfirmRequest;
  E: TFFError;
  SayV: TFFSay;
  Env2: TFFEnvelope;
  I: Integer;
begin
  Result := False;
  if not TryParseBrain(Txt, Env) then
    Exit;
  try
    Show('  <- brain: ' + Env.EventType);
    if Env.EventType = 'computer.commands' then
    begin
      if FFReadCommands(Env.Data, Cmds) then
      begin
        for I := 0 to High(Cmds.Cmds) do
          Show('     cmd ' + Cmds.Cmds[I].CmdId + ': ' + Cmds.Cmds[I].Line);
        SendCommandResults(Cmds);
      end
      else
        Show('     (commands payload failed schema)');
    end
    else if Env.EventType = 'confirm.request' then
    begin
      if FFReadConfirmRequest(Env.Data, Req) then
      begin
        Show('     confirm: ' + Req.Summary + ' -> approving');
        Env2 := MakeClientEnvelope('confirm.reply');
        try
          FFWriteConfirmReply(Env2.Data, Req.ConfirmId, True);
          SendEnvelope(Env2, FLive, 'livedemo->brain');
        finally
          Env2.Free;
        end;
      end;
    end
    else if Env.EventType = 'task.updated' then
    begin
      if FFReadTaskUpdated(Env.Data, Task) then
      begin
        Show('     task ' + Task.TaskId + ': ' + TaskStateName(Task.State));
        if Task.Title <> '' then
          Show('     title: ' + Task.Title);
        Result := Task.State in [tsDone, tsStopped];
      end
      else
        Show('     (task.updated payload failed schema)');
    end
    else if Env.EventType = 'error' then
    begin
      if FFReadError(Env.Data, E) then
        Show('     error ' + E.Code + ': ' + E.Message)
      else
        Show('     (error payload failed schema)');
    end
    else if Env.EventType = 'say' then
    begin
      if FFReadSay(Env.Data, SayV) then
        Show('     say: ' + SayV.Text)
      else
        Show('     (say payload failed schema)');
    end
    else
      Show('     ' + Txt);
  finally
    Env.Free;
  end;
end;

function WaitType(const AType: string; ATimeoutMs: Cardinal): Boolean;
var
  Msg: TFFIncoming;
  Env: TFFEnvelope;
  Err: string;
  Res: TFFRecvResult;
  Sw: TStopwatch;
begin
  Result := False;
  Sw := TStopwatch.StartNew;
  while Sw.ElapsedMilliseconds < ATimeoutMs do
  begin
    Res := FLive.Recv(500, Msg, Err);
    case Res of
      rrTimeout:
        ;
      rrError:
        begin
          Show('recv error: ' + Err);
          Exit;
        end;
    else
      if Msg.Kind = ikClosed then
      begin
        Show('brain closed the connection');
        Exit;
      end
      else if Msg.Kind = ikText then
      begin
        if TryParseBrain(Msg.Text, Env) then
          try
            if Env.EventType = AType then
            begin
              Show('  <- brain: ' + AType);
              Result := True;
              Break;
            end;
            Show('  <- brain: ' + Env.EventType);
          finally
            Env.Free;
          end;
      end;
    end;
  end;
end;

procedure CmdLiveDemo(const Args: TArray<string>);
var
  Msg: TFFIncoming;
  Env: TFFEnvelope;
  Err: string;
  Res: TFFRecvResult;
  Sw: TStopwatch;
  Done: Boolean;
begin
  Show('== FreefallConsole livedemo (live brain, dry-run task) ==');
  if FLive = nil then
  begin
    if Length(Args) > 0 then
      ConnectLive(Args[0])
    else
    begin
      Show('usage: livedemo [ws-url]  (or run "conn <ws-url>" first)');
      Exit;
    end;
    if FLive = nil then
      Exit;
  end;

  DemoClientCreate(FLive);
  Show('waiting for session.created ...');
  if not WaitType('session.created', FF_LIVE_SETTLE_MS) then
  begin
    Show('no session.created within ' + IntToStr(FF_LIVE_SETTLE_MS) + ' ms');
    Exit;
  end;

  Inc(FFrameSeq);
  SendSyntheticFrame(FFrameSeq);
  SendFrameMeta(FFrameSeq);

  Env := MakeClientEnvelope('input.text.append');
  try
    FFWriteInputText(Env.Data, 'show me a dry run', False, False);
    SendEnvelope(Env, FLive, 'livedemo->brain');
  finally
    Env.Free;
  end;

  Show('-- drain: scripted dry-run (budget ' +
    IntToStr(FF_LIVE_DEMO_BUDGET_MS div 1000) + ' s) --');
  Sw := TStopwatch.StartNew;
  Done := False;
  while not Done and (Sw.ElapsedMilliseconds < FF_LIVE_DEMO_BUDGET_MS) do
  begin
    Res := FLive.Recv(500, Msg, Err);
    case Res of
      rrTimeout:
        ;
      rrError:
        begin
          Show('recv error: ' + Err);
          Break;
        end;
    else
      case Msg.Kind of
        ikClosed:
          begin
            Show('brain closed the connection');
            Break;
          end;
        ikBinary:
          PrintIncoming(Msg, 'brain');
      else
        Done := HandleBrainText(Msg.Text);
      end;
    end;
  end;

  if Done then
    Show('live demo complete: task reached its end state')
  else
    Show('live demo unfinished (budget expired, error or closed)');
end;

{ ------- dispatch ------- }

function RunCommand(const Cmd: string; const Args: TArray<string>): Boolean;
var
  Low: string;
begin
  Low := LowerCase(Cmd);
  Result := True;
  if (Low = 'help') or (Low = '?') then
    CmdHelp
  else if Low = 'demo' then
    CmdDemo
  else if Low = 'conn' then
    CmdConnect(Args)
  else if Low = 'livedemo' then
    CmdLiveDemo(Args)
  else if Low = 'close' then
    CmdClose
  else if Low = 'send' then
    CmdSend(Args)
  else if Low = 'recv' then
    CmdRecv(Args)
  else if Low = 'frame' then
    CmdFrame(Args)
  else if Low = 'meta' then
    CmdMeta(Args)
  else if Low = 'pwprobe' then
    CmdPwProbe(Args)
  else if Low = 'livecap' then
    CmdLiveCap(Args)
  else if Low = 'loop' then
    CmdLoop
  else if Low = 'inspect' then
    CmdInspect
  else if Low = 'win' then
    CmdWin
  else if Low = 'ax' then
    CmdAx(Args)
  else if (Low = 'exit') or (Low = 'quit') then
    Result := False
  else
    Show('unknown command: ' + Cmd + ' (try: help)');
end;

function RunLine(const Parts: TStringList): Boolean;
var
  Arr: TArray<string>;
  I: Integer;
begin
  if Parts.Count = 0 then
    Exit(True);
  SetLength(Arr, Parts.Count - 1);
  for I := 1 to Parts.Count - 1 do
    Arr[I - 1] := Parts[I];
  Result := RunCommand(Parts[0], Arr);
end;

procedure Main;
var
  Parts: TStringList;
  Line: string;
  W: string;
begin
  Parts := TStringList.Create;
  try
    if ParamCount > 0 then
    begin
      Parts.Add(ParamStr(1));
      for var I := 2 to ParamCount do
        Parts.Add(ParamStr(I));
      RunLine(Parts);
    end
    else
    begin
      Show('FreefallConsole - type help, demo or exit');
      while True do
      begin
        Write('ff> ');
        try
          ReadLn(Line);
        except
          on E: EReadError do
            Break;
        end;
        Line := Trim(Line);
        if Line <> '' then
        begin
          Parts.Clear;
          for W in Line.Split([' ']) do
            if W <> '' then
              Parts.Add(W);
          if not RunLine(Parts) then
            Break;
        end;
      end;
    end;
  finally
    Parts.Free;
  end;
end;

begin
  FIdCounter := 0;
  FFrameSeq := 0;
  FShotSeq := 0;
  FSessionId := 'harness-session';
  FFMakeMemPair(FA, FB);
  FBackends := FFMakeFakeBackends(False, Default(TFFTargetBinding));
  if not FFEnsureProcessDpiAware(FDpiDetail) then
    Show('dpi: ' + FDpiDetail + ' (coordinates may virtualise)')
  else
    Show('dpi: ' + FDpiDetail);
  try
    Main;
  except
    on E: Exception do
    begin
      Show('error: ' + E.Message);
      ExitCode := 1;
    end;
  end;
end.