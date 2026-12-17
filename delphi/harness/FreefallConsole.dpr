program FreefallConsole;

{ Stage-0 CLI harness. No sockets, no windows: everything runs against the
  in-memory transport pair (FFMakeMemPair) and the fake backends, so the whole
  protocol stack can be exercised by hand before the WebSocket backend exists.

  Usage:
    FreefallConsole                 interactive REPL
    FreefallConsole <command> ...   one-shot command, then exit

  Commands:
    help                            this text
    demo                            scripted stage-0 round trip, prints frames
    send <event> [k=v ...]          build+validate an envelope, send on endpoint A
    recv [--from a|b] [--timeout ms] wait for one frame and print it
    frame <seq>                     fake capture -> fixture JPEG -> binary frame on A
    meta <seq>                      send media.frame.meta for <seq> on endpoint A
    inspect                         dump the fake backend state
    exit                            quit (REPL only)

  Endpoint A is the console side, endpoint B stands in for the brain. Need a
  frame you just sent? "send ..." and "frame ..." put it on A; read it back
  with "recv --from b". }

{$APPTYPE CONSOLE}

uses
  System.SysUtils,
  System.Classes,
  System.Json,
  Freefall.Protocol.Types,
  Freefall.Protocol.Json,
  Freefall.Protocol.Envelope,
  Freefall.Protocol.Media,
  Freefall.Transport,
  Freefall.Plan,
  Freefall.Privacy,
  Freefall.Backend,
  Freefall.Backend.Fakes;

var
  FA, FB: IFFTransport;
  FBackends: TFFFakeBackends;
  FIdCounter: Integer;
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
  Show('  send <event> [k=v ...]          build+validate, send on endpoint A');
  Show('  recv [--from a|b] [--timeout ms]');
  Show('  frame <seq>                     fake capture -> binary frame on A');
  Show('  meta <seq>                      media.frame.meta on A');
  Show('  inspect                         fake backend state dump');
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
    SendEnvelope(Env, FA, 'A->channel');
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
  Peer := FA;
  Lab := 'A';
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
  if not FA.SendBinary(Bytes, Err) then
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
    SendEnvelope(Env, FA, 'A->channel');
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

{ ------- the scripted demo ------- }

procedure DemoClientCreate;
var
  Disp: TJSONObject;
  Orig: TJSONArray;
  Disps: TJSONArray;
  Env: TFFEnvelope;
begin
  Show('-- session.create (client -> brain)');
  Disp := TJSONObject.Create;
  Disp.AddPair(TJSONPair.Create('id', FFNumber(Int64(1))));
  Disp.AddPair(TJSONPair.Create('width_pt', FFNumber(Int64(1280))));
  Disp.AddPair(TJSONPair.Create('height_pt', FFNumber(Int64(800))));
  Disp.AddPair(TJSONPair.Create('scale', FFNumber(1.0)));
  Orig := TJSONArray.Create;
  Orig.AddElement(FFNumber(Int64(0)));
  Orig.AddElement(FFNumber(Int64(0)));
  Disp.AddPair(TJSONPair.Create('origin', Orig));
  Disps := TJSONArray.Create;
  Disps.AddElement(Disp);

  Env := MakeClientEnvelope('session.create');
  try
    FFWriteSessionCreate(Env.Data, [fmDryRun], fmDryRun, 'screen', Disps,
      ['ax.query'], 'dry-run', 'windows', 'freefall-console');
    SendEnvelope(Env, FA, 'A->channel');
  finally
    Env.Free;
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
  Res: TFFCommandResult;
  Env: TFFEnvelope;
begin
  Show('-- computer.command.results (client -> brain)');
  Res.CmdId := 'cmd-1';
  Res.Ok := True;
  Res.At := NextTs;
  Res.HasError := False;
  Res.HasVia := True;
  Res.Via := 'hid-events';
  SetLength(Res.Planned, 2);
  Res.Planned[0] := 'key ctrl down';
  Res.Planned[1] := 'key ctrl up';
  Env := MakeClientEnvelope('computer.command.results');
  try
    FFWriteCommandResults(Env.Data, [Res]);
    SendEnvelope(Env, FA, 'A->channel');
  finally
    Env.Free;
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
    FFWriteString(Cmd, 'line', 'circle 100 100 5');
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

  DemoClientCreate;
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
  else if Low = 'send' then
    CmdSend(Args)
  else if Low = 'recv' then
    CmdRecv(Args)
  else if Low = 'frame' then
    CmdFrame(Args)
  else if Low = 'meta' then
    CmdMeta(Args)
  else if Low = 'inspect' then
    CmdInspect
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
  FSessionId := 'harness-session';
  FFMakeMemPair(FA, FB);
  FBackends := FFMakeFakeBackends(False, Default(TFFTargetBinding));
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