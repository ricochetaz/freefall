unit Freefall.Backend.Fakes;

{ Fake OS backends: a fixture frame, a scripted accessibility tree, an input
  recorder. They run on any OS and never touch the real screen, pointer or
  keyboard, so the whole client is testable headless. Mirrors
  clients/core/src/fakes.rs. }

interface

uses
  System.SysUtils, System.Generics.Collections, Freefall.Protocol.Types,
  Freefall.Privacy, Freefall.Plan, Freefall.Backend;

{$I fixtures\FFFixtureFrame.inc}

type
  { One recorded accessibility action: what was acted on and the action. }
  TFFAxActed = record
    Name: string;
    Action: TFFAxAction;
  end;

  { One recorded posted event plus the mode it went out under. }
  TFFPostedItem = record
    Mode: TFFMode;
    Event: TFFPlannedEvent;
  end;

  { Screen capture fake: a fixed display, a window list, an optional owner and
    a grab counter. grab always returns the fixture frame. }
  TFakeCapture = class(TInterfacedObject, IFFCapture)
  public
    Display: TFFDisplayInfo;
    Extra: TArray<TFFDisplayInfo>;
    WindowList: TArray<TFFWindowInfo>;
    HasOwner: Boolean;
    Owner: TFFTargetBinding;
    Grabs: Integer;
    constructor Create;
    procedure Refresh;
    procedure AddExtraDisplay(const ADisplay: TFFDisplayInfo);
    function Displays: TArray<TFFDisplayInfo>;
    function DisplayBounds(ADisplay: Cardinal; out ARect: TFFRect4): Boolean;
    function Windows: TArray<TFFWindowInfo>;
    function Grab(ADisplay: Cardinal; const APlan: TFFCapturePlan;
      out AFrame: TFFFrame; out AErr: string): Boolean;
  end;

  { Accessibility fake: a scripted tree and recorded reads/actions. }
  TFakeAccessibility = class(TInterfacedObject, IFFAccessibility)
  public
    TreeNodes: TArray<TFFAxNode>;
    ActedList: TList<TFFAxActed>;
    ReadList: TList<TFFTargetBinding>;
    constructor Create;
    destructor Destroy; override;
    function Tree(ATarget: TFFTargetBinding; const ARegion: TFFRect4;
      const AFrame: TFFUInt2; out ANodes: TArray<TFFAxNode>;
      out AErr: string): Boolean;
    function Act(ATarget: TFFTargetBinding; const AElement: TFFAxElement;
      const AAction: TFFAxAction; out AVia: string;
      out AErr: string): Boolean;
  end;

  { Input fake: records what would be posted and what is held. FailAfter makes
    the next post stop after that many events, then releases, as a real backend
    cut short by Windows must. }
  TFakeInput = class(TInterfacedObject, IFFInput)
  public
    Posted: TList<TFFPostedItem>;
    Held: TFFHeld;
    Released: TList<TFFStringArray>;
    FailAfter: Integer;
    constructor Create;
    destructor Destroy; override;
    function Name: string;
    function Post(const AEvents: TArray<TFFPlannedEvent>; AMode: TFFMode;
      AHasTarget: Boolean; const ATarget: TFFTargetBinding; out AVia: string;
      out AErr: string): Boolean;
    function HeldNames: TFFStringArray;
    function ReleaseAll(out AReleased: TFFStringArray;
      out AErr: string): Boolean;
    function LetGo(out AReleased: TFFStringArray;
      out AErr: string): Boolean;
  private
    function DoRelease(const AUps: TFFPlannedEventList): TFFStringArray;
  end;

  { Process-probe fake: a pid -> start-time map. }
  TFakeProbe = class(TInterfacedObject, IFFProcessProbe)
  public
    Alive: TDictionary<Cardinal, UInt64>;
    constructor Create;
    destructor Destroy; override;
    function StartTime(APid: Cardinal; out AStartTime: UInt64): Boolean;
    procedure AddAlive(APid: Cardinal; AStartTime: UInt64);
  end;

  { Microphone fake: records starts and stops, can be told to refuse, and
    lets a test push scripted chunks through the hook as if the device
    produced them. Push is a no-op once stopped. }
  TFakeAudioIn = class(TInterfacedObject, IFFAudioIn)
  private
    FHook: TFFAudioChunkHook;
    FRunning: Boolean;
  public
    FailStart: Boolean;
    StartCount: Integer;
    StopCount: Integer;
    function Start(const AHook: TFFAudioChunkHook; out AErr: string): Boolean;
    procedure Stop;
    { Deliver a chunk at ARate through the hook, as if the device produced
      it. Dropped when not running. }
    procedure Push(const APcm: TBytes; ARate: Integer);
    property Running: Boolean read FRunning;
  end;

  { Speaker for the voice downlink (stage 8c): records the start rate, every
    written chunk, and the stops; can be told to refuse the start. Written
    chunks stay in Written for inspection. }
  TFakeAudioOut = class(TInterfacedObject, IFFAudioOut)
  public
    FailStart: Boolean;
    StartCount: Integer;
    StopCount: Integer;
    WriteCount: Integer;
    StartedRate: Integer;
    Written: TArray<TBytes>;
    function Start(ARate: Integer; out AErr: string): Boolean;
    procedure Write(const APcm: TBytes);
    procedure Stop;
  end;

  { All four fakes plus the boxed backends, so a test can inspect any of them. }
  TFFFakeBackends = record
    Backends: TFFBackends;
    Capture: TFakeCapture;
    Ax: TFakeAccessibility;
    Input: TFakeInput;
    Probe: TFakeProbe;
  end;

{ Build the fake backends. When AHasTarget, the capture reports frames from
  that app instance, lists one window for it, and the probe says it is alive. }
function FFMakeFakeBackends(AHasTarget: Boolean;
  const ATarget: TFFTargetBinding): TFFFakeBackends;

implementation

{ TFakeCapture }

constructor TFakeCapture.Create;
begin
  inherited;
  Display.Id := 1;
  Display.WidthPt := 1280;
  Display.HeightPt := 800;
  Display.Scale := 1;
  Display.Origin[0] := 0;
  Display.Origin[1] := 0;
  HasOwner := False;
  Grabs := 0;
end;

procedure TFakeCapture.Refresh;
begin
  { the fake already answers from fixed state }
end;

procedure TFakeCapture.AddExtraDisplay(const ADisplay: TFFDisplayInfo);
begin
  SetLength(Extra, Length(Extra) + 1);
  Extra[High(Extra)] := ADisplay;
end;

function TFakeCapture.Displays: TArray<TFFDisplayInfo>;
var
  I: Integer;
begin
  SetLength(Result, Length(Extra) + 1);
  Result[0] := Display;
  for I := 0 to High(Extra) do
    Result[I + 1] := Extra[I];
end;

function TFakeCapture.DisplayBounds(ADisplay: Cardinal;
  out ARect: TFFRect4): Boolean;
var
  I: Integer;
begin
  if ADisplay = Display.Id then
  begin
    ARect[0] := Display.Origin[0];
    ARect[1] := Display.Origin[1];
    ARect[2] := Display.WidthPt;
    ARect[3] := Display.HeightPt;
    Result := True;
  end
  else
  begin
    Result := False;
    for I := 0 to High(Extra) do
      if ADisplay = Extra[I].Id then
      begin
        ARect[0] := Extra[I].Origin[0];
        ARect[1] := Extra[I].Origin[1];
        ARect[2] := Extra[I].WidthPt;
        ARect[3] := Extra[I].HeightPt;
        Result := True;
        Break;
      end;
  end;
end;

function TFakeCapture.Windows: TArray<TFFWindowInfo>;
begin
  Result := WindowList;
end;

function TFakeCapture.Grab(ADisplay: Cardinal; const APlan: TFFCapturePlan;
  out AFrame: TFFFrame; out AErr: string): Boolean;
begin
  Inc(Grabs);
  AErr := '';
  SetLength(AFrame.Jpeg, Length(FFFixtureFrameJpeg));
  Move(FFFixtureFrameJpeg[0], AFrame.Jpeg[0], Length(FFFixtureFrameJpeg));
  AFrame.Width := FFFixtureFrameWidth;
  AFrame.Height := FFFixtureFrameHeight;
  if APlan.HasKeep then
  begin
    AFrame.HasOwner := HasOwner;
    AFrame.Owner := Owner;
  end
  else
    AFrame.HasOwner := False;
  Result := True;
end;

{ TFakeAccessibility }

constructor TFakeAccessibility.Create;
begin
  inherited;
  ActedList := TList<TFFAxActed>.Create;
  ReadList := TList<TFFTargetBinding>.Create;
end;

destructor TFakeAccessibility.Destroy;
begin
  ActedList.Free;
  ReadList.Free;
  inherited;
end;

function TFakeAccessibility.Tree(ATarget: TFFTargetBinding;
  const ARegion: TFFRect4; const AFrame: TFFUInt2;
  out ANodes: TArray<TFFAxNode>; out AErr: string): Boolean;
begin
  AErr := '';
  ReadList.Add(ATarget);
  ANodes := TreeNodes;
  Result := True;
end;

function TFakeAccessibility.Act(ATarget: TFFTargetBinding;
  const AElement: TFFAxElement; const AAction: TFFAxAction;
  out AVia: string; out AErr: string): Boolean;
var
  Item: TFFAxActed;
begin
  AErr := '';
  if AElement.HasTitle then
    Item.Name := AElement.Title
  else if AElement.HasLabel then
    Item.Name := AElement.LabelName
  else
    Item.Name := '';
  Item.Action := AAction;
  ActedList.Add(Item);
  case AAction.Kind of
    aakPress: AVia := 'ax-press';
    aakFocus: AVia := 'ax-focus';
    aakInsert: AVia := 'ax-insert';
  else
    AVia := '';
  end;
  Result := True;
end;

{ TFakeInput }

constructor TFakeInput.Create;
begin
  inherited;
  Posted := TList<TFFPostedItem>.Create;
  Released := TList<TFFStringArray>.Create;
  Held := TFFHeld.Create;
  FailAfter := -1;
end;

destructor TFakeInput.Destroy;
begin
  Posted.Free;
  Released.Free;
  Held.Free;
  inherited;
end;

function TFakeInput.Name: string;
begin
  Result := 'fake';
end;

function TFakeInput.Post(const AEvents: TArray<TFFPlannedEvent>;
  AMode: TFFMode; AHasTarget: Boolean; const ATarget: TFFTargetBinding;
  out AVia: string; out AErr: string): Boolean;
var
  Cut: Integer;
  Limit: Integer;
  I: Integer;
  Item: TFFPostedItem;
begin
  if (AMode = fmDryRun) or (AMode = fmGuide) then
    raise Exception.Create(
      'dry-run and guide must never reach an input backend');
  AErr := '';
  Cut := FailAfter;
  FailAfter := -1;
  Limit := Length(AEvents);
  if (Cut >= 0) and (Cut < Limit) then
    Limit := Cut;
  for I := 0 to Limit - 1 do
  begin
    Item.Mode := AMode;
    Item.Event := AEvents[I];
    Posted.Add(Item);
    Held.Apply(AEvents[I]);
  end;
  if (Cut >= 0) and (Cut < Length(AEvents)) then
  begin
    DoRelease(Held.ReleaseEvents);
    AErr := 'input: blocked part way (fake)';
    Result := False;
    Exit;
  end;
  if (AMode = fmBackground) and AHasTarget then
    AVia := 'pid-events'
  else
    AVia := 'hid-events';
  Result := True;
end;

function TFakeInput.HeldNames: TFFStringArray;
begin
  Result := Held.Names;
end;

function TFakeInput.ReleaseAll(out AReleased: TFFStringArray;
  out AErr: string): Boolean;
begin
  AErr := '';
  AReleased := DoRelease(Held.ReleaseEvents);
  Result := True;
end;

function TFakeInput.LetGo(out AReleased: TFFStringArray;
  out AErr: string): Boolean;
begin
  AErr := '';
  AReleased := DoRelease(Held.LetGoEvents);
  Result := True;
end;

function TFakeInput.DoRelease(const AUps: TFFPlannedEventList): TFFStringArray;
var
  Names: TFFStringArray;
  Mode: TFFMode;
  Item: TFFPostedItem;
  I: Integer;
begin
  Names := Held.Names;
  if Posted.Count > 0 then
    Mode := Posted[Posted.Count - 1].Mode
  else
    Mode := fmDrive;
  for I := 0 to High(AUps) do
  begin
    Item.Mode := Mode;
    Item.Event := AUps[I];
    Posted.Add(Item);
  end;
  Held.Clear;
  Released.Add(Names);
  Result := Names;
end;

{ TFakeProbe }

constructor TFakeProbe.Create;
begin
  inherited;
  Alive := TDictionary<Cardinal, UInt64>.Create;
end;

destructor TFakeProbe.Destroy;
begin
  Alive.Free;
  inherited;
end;

function TFakeProbe.StartTime(APid: Cardinal; out AStartTime: UInt64): Boolean;
begin
  Result := Alive.TryGetValue(APid, AStartTime);
end;

procedure TFakeProbe.AddAlive(APid: Cardinal; AStartTime: UInt64);
begin
  Alive.AddOrSetValue(APid, AStartTime);
end;

{ TFakeAudioIn }

function TFakeAudioIn.Start(const AHook: TFFAudioChunkHook;
  out AErr: string): Boolean;
begin
  Inc(StartCount);
  AErr := '';
  if FailStart then
  begin
    AErr := 'fake mic refused to start';
    Exit(False);
  end;
  FHook := AHook;
  FRunning := True;
  Result := True;
end;

procedure TFakeAudioIn.Stop;
begin
  Inc(StopCount);
  FRunning := False;
end;

procedure TFakeAudioIn.Push(const APcm: TBytes; ARate: Integer);
var
  Chunk: TFFAudioChunk;
begin
  if (not FRunning) or (not Assigned(FHook)) then
    Exit;
  Chunk.Rate := ARate;
  Chunk.Pcm := APcm;
  FHook(Chunk);
end;

{ TFakeAudioOut }

function TFakeAudioOut.Start(ARate: Integer; out AErr: string): Boolean;
begin
  Inc(StartCount);
  AErr := '';
  if FailStart then
  begin
    AErr := 'fake speaker refused to start';
    Exit(False);
  end;
  StartedRate := ARate;
  Result := True;
end;

procedure TFakeAudioOut.Write(const APcm: TBytes);
begin
  Inc(WriteCount);
  SetLength(Written, WriteCount);
  Written[WriteCount - 1] := APcm;
end;

procedure TFakeAudioOut.Stop;
begin
  Inc(StopCount);
end;

{ factory }

function FFMakeFakeBackends(AHasTarget: Boolean;
  const ATarget: TFFTargetBinding): TFFFakeBackends;
var
  Capture: TFakeCapture;
  Ax: TFakeAccessibility;
  Input: TFakeInput;
  Probe: TFakeProbe;
  Win: TFFWindowInfo;
begin
  Capture := TFakeCapture.Create;
  Ax := TFakeAccessibility.Create;
  Input := TFakeInput.Create;
  Probe := TFakeProbe.Create;
  if AHasTarget then
  begin
    Capture.HasOwner := True;
    Capture.Owner := ATarget;
    Win.Owner := ATarget;
    Win.Rect[0] := 100;
    Win.Rect[1] := 100;
    Win.Rect[2] := 800;
    Win.Rect[3] := 500;
    Win.OnScreen := True;
    SetLength(Capture.WindowList, 1);
    Capture.WindowList[0] := Win;
    Probe.AddAlive(ATarget.Pid, ATarget.StartTime);
  end;
  Result.Backends.Capture := Capture;
  Result.Backends.Ax := Ax;
  Result.Backends.Input := Input;
  Result.Backends.Probe := Probe;
  Result.Capture := Capture;
  Result.Ax := Ax;
  Result.Input := Input;
  Result.Probe := Probe;
end;

end.