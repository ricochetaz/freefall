unit Freefall.Plan;

{ The OS-neutral events an input backend posts and the held-key tracker that
  knows what the agent is holding down. Stage 0 carries the event vocabulary
  and Held; the line grammar (Lines.pas) and plan() land in the dry-run stage.
  Mirrors clients/core/src/plan.rs. }

interface

uses
  System.SysUtils, System.Classes, System.Generics.Collections,
  Freefall.Lines, Freefall.Protocol.Types;

type
  TFFButton = (bLeft, bRight, bMiddle);

  TFFPlannedEventKind = (pekMouseMove, pekMouseDown, pekMouseUp, pekScroll,
    pekKeyDown, pekKeyUp, pekUnicode, pekSleep);

  { One event the input backend would post. Only the fields of the active
    Kind are meaningful. }
  TFFPlannedEvent = record
    Kind: TFFPlannedEventKind;
    X: Double;
    Y: Double;
    Button: TFFButton;
    DX: Integer;
    DY: Integer;
    Key: string;
    Text: string;
    Ms: UInt64;
  end;

  TFFPlannedEventList = array of TFFPlannedEvent;

  { How the pixels of one frame map to global points, mirroring plan::Mapping.
    Region is the area the frame shows [x, y, w, h] in global points; frame is
    the [width, height] of the frame in pixels. }
  TFFMapping = record
    RegionX: Double;
    RegionY: Double;
    RegionW: Double;
    RegionH: Double;
    FrameW: Integer;
    FrameH: Integer;
  end;

  { What the agent holds after posting: keys pressed and not released, mouse
    buttons, where the last move went and where the first held button went down
    (a stop lets go there). Mirrors Rust Held. }
  TFFHeld = class
  private
    FKeys: TStringList;
    FButtons: TList<TFFButton>;
    FHasPointer: Boolean;
    FPointerX: Double;
    FPointerY: Double;
    FHasPressedAt: Boolean;
    FPressedX: Double;
    FPressedY: Double;
  public
    constructor Create;
    destructor Destroy; override;
    procedure Apply(const AEvent: TFFPlannedEvent);
    function IsEmpty: Boolean;
    function Keys: TFFStringArray;
    function Names: TFFStringArray;
    function ReleaseEvents: TFFPlannedEventList;
    function LetGoEvents: TFFPlannedEventList;
    procedure Clear;
  end;

{ "hold mouse right" parses to the key mouse_right: that button. }
function MouseButtonFromKey(const AKey: string; out AButton: TFFButton): Boolean;
function ButtonName(AButton: TFFButton): string;

{ Map one frame-pixel point to global points. Out of frame gives the exact
  Rust error. Mirrors Mapping::to_global. }
function FFMappingToGlobal(const AMap: TFFMapping; APX: Integer; APY: Integer;
  out AX: Double; out AY: Double; out AErr: string): Boolean;

{ Events for a parsed line, in the order Rust plan() produces them. Notes
  lkDrag moves to the start, presses, moves to the end and lifts; click moves
  then posts N down/up pairs; press goes down through the keys then up in
  reverse. Element/open/no-input kinds carry no pointer events. A mapping fail
  (point outside the frame) gives FFMappingToGlobal's error. Mirrors plan(). }
function FFLinePlan(const ALine: TFFLine; const AMap: TFFMapping;
  out AEvents: TFFPlannedEventList; out AErr: string): Boolean;

{ One event as the string Dry-run reports (`observed.planned`). Coordinates
  are one decimal place, rounded half-to-even like Rust's format. Mirrors the
  Display impl for PlannedEvent. }
function FFEventText(const AEvent: TFFPlannedEvent): string;

implementation

function MouseButtonFromKey(const AKey: string; out AButton: TFFButton): Boolean;
begin
  if SameText(AKey, 'mouse_left') then
    AButton := bLeft
  else if SameText(AKey, 'mouse_right') then
    AButton := bRight
  else if SameText(AKey, 'mouse_middle') then
    AButton := bMiddle
  else
    Exit(False);
  Result := True;
end;

function ButtonName(AButton: TFFButton): string;
begin
  case AButton of
    bLeft: Result := 'mouse_left';
    bRight: Result := 'mouse_right';
    bMiddle: Result := 'mouse_middle';
  else
    Result := '';
  end;
end;

{ TFFHeld }

constructor TFFHeld.Create;
begin
  FKeys := TStringList.Create;
  FButtons := TList<TFFButton>.Create;
  FHasPointer := False;
  FHasPressedAt := False;
end;

destructor TFFHeld.Destroy;
begin
  FButtons.Free;
  FKeys.Free;
  inherited;
end;

procedure TFFHeld.Apply(const AEvent: TFFPlannedEvent);
var
  I: Integer;
begin
  case AEvent.Kind of
    pekKeyDown:
      if FKeys.IndexOf(AEvent.Key) < 0 then
        FKeys.Add(AEvent.Key);
    pekKeyUp:
      begin
        I := FKeys.IndexOf(AEvent.Key);
        if I >= 0 then
          FKeys.Delete(I);
      end;
    pekMouseMove:
      begin
        FHasPointer := True;
        FPointerX := AEvent.X;
        FPointerY := AEvent.Y;
      end;
    pekMouseDown:
      begin
        I := FButtons.IndexOf(AEvent.Button);
        if I < 0 then
        begin
          if FButtons.Count = 0 then
          begin
            FHasPressedAt := FHasPointer;
            FPressedX := FPointerX;
            FPressedY := FPointerY;
          end;
          FButtons.Add(AEvent.Button);
        end;
      end;
    pekMouseUp:
      begin
        I := FButtons.IndexOf(AEvent.Button);
        if I >= 0 then
          FButtons.Delete(I);
        if FButtons.Count = 0 then
          FHasPressedAt := False;
      end;
  else
    ;
  end;
end;

function TFFHeld.IsEmpty: Boolean;
begin
  Result := (FKeys.Count = 0) and (FButtons.Count = 0);
end;

function TFFHeld.Keys: TFFStringArray;
var
  I: Integer;
begin
  SetLength(Result, FKeys.Count);
  for I := 0 to FKeys.Count - 1 do
    Result[I] := FKeys[I];
end;

function TFFHeld.Names: TFFStringArray;
var
  I: Integer;
begin
  SetLength(Result, FKeys.Count + FButtons.Count);
  for I := 0 to FKeys.Count - 1 do
    Result[I] := FKeys[I];
  for I := 0 to FButtons.Count - 1 do
    Result[FKeys.Count + I] := ButtonName(FButtons[I]);
end;

function TFFHeld.ReleaseEvents: TFFPlannedEventList;
var
  I: Integer;
  E: TFFPlannedEvent;
begin
  SetLength(Result, FButtons.Count + FKeys.Count);
  I := 0;
  for var B in FButtons do
  begin
    E.Kind := pekMouseUp;
    E.Button := B;
    Result[I] := E;
    Inc(I);
  end;
  for I := FKeys.Count - 1 downto 0 do
  begin
    E.Kind := pekKeyUp;
    E.Key := FKeys[I];
    Result[FButtons.Count + (FKeys.Count - 1 - I)] := E;
  end;
end;

function TFFHeld.LetGoEvents: TFFPlannedEventList;
var
  Base: TFFPlannedEventList;
  E: TFFPlannedEvent;
  Back: Boolean;
begin
  Base := ReleaseEvents;
  Back := FHasPressedAt and (FButtons.Count > 0);
  SetLength(Result, Length(Base) + Integer(Back));
  if Back then
  begin
    E.Kind := pekMouseMove;
    E.X := FPressedX;
    E.Y := FPressedY;
    Result[0] := E;
    for var J := 0 to High(Base) do
      Result[J + 1] := Base[J];
  end
  else
    for var J := 0 to High(Base) do
      Result[J] := Base[J];
end;

procedure TFFHeld.Clear;
begin
  FKeys.Clear;
  FButtons.Clear;
  FHasPressedAt := False;
end;

{ ---- stage 3: mapping, plan builder, wire event text ---- }

function FFMappingToGlobal(const AMap: TFFMapping; APX: Integer; APY: Integer;
  out AX: Double; out AY: Double; out AErr: string): Boolean;
begin
  if (APX < 0) or (APY < 0) or (APX >= AMap.FrameW) or (APY >= AMap.FrameH) then
  begin
    AErr := 'bad_command: point outside the frame';
    Exit(False);
  end;
  AX := AMap.RegionX + (APX + 0.5) * (AMap.RegionW / AMap.FrameW);
  AY := AMap.RegionY + (APY + 0.5) * (AMap.RegionH / AMap.FrameH);
  Result := True;
end;

function FFButtonOf(ALineBtn: TFFLineButton): TFFButton;
begin
  case ALineBtn of
    llbLeft: Result := bLeft;
    llbRight: Result := bRight;
  else
    Result := bMiddle;
  end;
end;

procedure FFAddEvent(var AList: TFFPlannedEventList;
  const AEvent: TFFPlannedEvent);
begin
  SetLength(AList, Length(AList) + 1);
  AList[High(AList)] := AEvent;
end;

function FFAddMove(const AMap: TFFMapping; APX: Integer; APY: Integer;
  var AList: TFFPlannedEventList; out AErr: string): Boolean;
var
  GX: Double;
  GY: Double;
  E: TFFPlannedEvent;
begin
  if not FFMappingToGlobal(AMap, APX, APY, GX, GY, AErr) then
    Exit(False);
  E.Kind := pekMouseMove;
  E.X := GX;
  E.Y := GY;
  FFAddEvent(AList, E);
  Result := True;
end;

function FFLinePlan(const ALine: TFFLine; const AMap: TFFMapping;
  out AEvents: TFFPlannedEventList; out AErr: string): Boolean;
var
  E: TFFPlannedEvent;
  Btn: TFFButton;
  I: Integer;
begin
  SetLength(AEvents, 0);
  AErr := '';

  case ALine.Kind of
    lkMove:
      Result := FFAddMove(AMap, ALine.X, ALine.Y, AEvents, AErr);

    lkClick:
      begin
        if not FFAddMove(AMap, ALine.X, ALine.Y, AEvents, AErr) then
          Exit(False);
        for I := 1 to ALine.Clicks do
        begin
          E.Kind := pekMouseDown;
          E.Button := FFButtonOf(ALine.Button);
          FFAddEvent(AEvents, E);
          E.Kind := pekMouseUp;
          FFAddEvent(AEvents, E);
        end;
        Result := True;
      end;

    lkDouble:
      begin
        if not FFAddMove(AMap, ALine.X, ALine.Y, AEvents, AErr) then
          Exit(False);
        for I := 1 to 2 do
        begin
          E.Kind := pekMouseDown;
          E.Button := bLeft;
          FFAddEvent(AEvents, E);
          E.Kind := pekMouseUp;
          FFAddEvent(AEvents, E);
        end;
        Result := True;
      end;

    lkDrag:
      begin
        if not FFAddMove(AMap, ALine.X, ALine.Y, AEvents, AErr) then
          Exit(False);
        E.Kind := pekMouseDown;
        E.Button := bLeft;
        FFAddEvent(AEvents, E);
        if not FFAddMove(AMap, ALine.X2, ALine.Y2, AEvents, AErr) then
          Exit(False);
        E.Kind := pekMouseUp;
        E.Button := bLeft;
        FFAddEvent(AEvents, E);
        Result := True;
      end;

    lkScroll:
      begin
        if not FFAddMove(AMap, ALine.X, ALine.Y, AEvents, AErr) then
          Exit(False);
        E.Kind := pekScroll;
        E.DX := ALine.DX;
        E.DY := ALine.DY;
        FFAddEvent(AEvents, E);
        Result := True;
      end;

    lkType:
      begin
        E.Kind := pekUnicode;
        E.Text := ALine.Text;
        FFAddEvent(AEvents, E);
        Result := True;
      end;

    lkPress:
      begin
        for I := 0 to High(ALine.Keys) do
        begin
          E.Kind := pekKeyDown;
          E.Key := ALine.Keys[I];
          FFAddEvent(AEvents, E);
        end;
        for I := High(ALine.Keys) downto 0 do
        begin
          E.Kind := pekKeyUp;
          E.Key := ALine.Keys[I];
          FFAddEvent(AEvents, E);
        end;
        Result := True;
      end;

    lkHold:
      begin
        if MouseButtonFromKey(ALine.Key, Btn) then
        begin
          E.Kind := pekMouseDown;
          E.Button := Btn;
        end
        else
        begin
          E.Kind := pekKeyDown;
          E.Key := ALine.Key;
        end;
        FFAddEvent(AEvents, E);
        Result := True;
      end;

    lkRelease:
      begin
        if ALine.Key = 'all' then
          Result := True
        else
        begin
          if MouseButtonFromKey(ALine.Key, Btn) then
          begin
            E.Kind := pekMouseUp;
            E.Button := Btn;
          end
          else
          begin
            E.Kind := pekKeyUp;
            E.Key := ALine.Key;
          end;
          FFAddEvent(AEvents, E);
          Result := True;
        end;
      end;

    lkWait:
      begin
        E.Kind := pekSleep;
        E.Ms := ALine.Ms;
        FFAddEvent(AEvents, E);
        Result := True;
      end;

  else
    Result := True;
  end;
end;

function FFCharCount(const S: string): Integer;
var
  I: Integer;
  C: Integer;
begin
  Result := 0;
  I := 1;
  while I <= Length(S) do
  begin
    Inc(Result);
    C := Ord(S[I]);
    if (C >= $D800) and (C <= $DBFF) and (I < Length(S)) then
    begin
      C := Ord(S[I + 1]);
      if (C >= $DC00) and (C <= $DFFF) then
        Inc(I, 2)
      else
        Inc(I);
    end
    else
      Inc(I);
  end;
end;

function FFFmt1(V: Double): string;
var
  T: Int64;
  Frac: Double;
  AbsV: Double;
  Neg: Boolean;
begin
  Neg := V < 0;
  if Neg then
    AbsV := -V
  else
    AbsV := V;
  T := Trunc(AbsV * 10.0);
  Frac := AbsV * 10.0 - T;
  if (Frac > 0.5) or ((Frac = 0.5) and (T mod 2 = 1)) then
    Inc(T);
  if Neg then
    Result := '-' + IntToStr(T div 10) + '.' + IntToStr(T mod 10)
  else
    Result := IntToStr(T div 10) + '.' + IntToStr(T mod 10);
end;

function FFEventText(const AEvent: TFFPlannedEvent): string;
  function Word(const B: TFFButton): string;
  begin
    case B of
      bLeft: Result := 'left';
      bRight: Result := 'right';
    else
      Result := 'middle';
    end;
  end;
begin
  case AEvent.Kind of
    pekMouseMove:
      Result := 'mouse_move ' + FFFmt1(AEvent.X) + ' ' + FFFmt1(AEvent.Y);
    pekMouseDown:
      Result := 'mouse_down ' + Word(AEvent.Button);
    pekMouseUp:
      Result := 'mouse_up ' + Word(AEvent.Button);
    pekScroll:
      Result := 'scroll ' + IntToStr(AEvent.DX) + ' ' + IntToStr(AEvent.DY);
    pekKeyDown:
      Result := 'key_down ' + AEvent.Key;
    pekKeyUp:
      Result := 'key_up ' + AEvent.Key;
    pekUnicode:
      Result := 'unicode ' + IntToStr(FFCharCount(AEvent.Text)) + ' chars';
    pekSleep:
      Result := 'sleep ' + IntToStr(Integer(AEvent.Ms));
  else
    Result := '';
  end;
end;

end.