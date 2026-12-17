unit Freefall.Plan;

{ The OS-neutral events an input backend posts and the held-key tracker that
  knows what the agent is holding down. Stage 0 carries the event vocabulary
  and Held; the line grammar (Lines.pas) and plan() land in the dry-run stage.
  Mirrors clients/core/src/plan.rs. }

interface

uses
  System.SysUtils, System.Classes, System.Generics.Collections,
  Freefall.Protocol.Types;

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

end.