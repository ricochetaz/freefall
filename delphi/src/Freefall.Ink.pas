unit Freefall.Ink;

{ The ink model for on-screen drawings (stage 7, pure logic - no Win32, no
  windows). The brain asks for a drawing with an ink.draw envelope (shape,
  params, optional color, optional ttl_ms) and a clear wipes the board.
  Semantics ported from the reference clients (app/Sources FreefallClient
  ClientSession.ink): a mark lives until CreatedAtMs + ttl_ms, ttl_ms absent
  means FFInkDefaultTtlMs (1200), ttl_ms = 0 expires at once; a mark of shape
  clear wipes the board. Colors are the x-draw table: the fifteen names
  (case-insensitive) or #RRGGBB / #RRGGBBAA. The caller passes the clock (the
  board has no timer): Live/Prune decide what is still alive. }

interface

uses
  System.SysUtils, System.Json,
  Freefall.Protocol.Types, Freefall.Protocol.Json;

const
  { An ink.draw without ttl_ms shows for this long (the reference default). }
  FFInkDefaultTtlMs = 1200;

  { When color is absent or unparsable the mark falls back to this (the
    reference palette's canopy blue), so a stray color never drops a frame. }
  FFInkDefaultColorHex = 'blue';

type
  { One parsed color: opaque bytes, premultiplied-ready for a layered window. }
  TFFInkColor = record
    R: Byte;
    G: Byte;
    B: Byte;
    A: Byte;
  end;

  { One drawn mark in frame pixels. Circle/rect: X/Y top-left, W/H size (the
    caller folds the brain's params into the box the way the reference does:
    w/h from params, a circle's r becoming W = H = 2r with r defaulting to
    10, w/h defaulting to 40). Arrow/line: X/Y start, X2/Y2 end.
    Text: X/Y anchor, Text content. }
  TFFInkMark = record
    Shape: TFFInkShape;
    X: Integer;
    Y: Integer;
    X2: Integer;
    Y2: Integer;
    W: Integer;
    H: Integer;
    Text: string;
    Color: TFFInkColor;
    CreatedAtMs: Int64;
    ExpiresAtMs: Int64;
  end;

  { The marks currently on screen. Add appends (a clear-shaped mark wipes
    everything instead); Clear drops all; Prune removes expired marks against
    the given clock; Live returns the survivors. Plain dynamic array: no
    timers, no windows, no clock of its own. }
  TFFInkBoard = class
  strict private
    FMarks: TArray<TFFInkMark>;
  public
    constructor Create;
    procedure Add(const AMark: TFFInkMark);
    procedure Clear;
    procedure Prune(ANowMs: Int64);
    function Live(ANowMs: Int64): TArray<TFFInkMark>;
    function Count: Integer;
  end;

{ Whether two live sets hold the same marks in the same order. The overlay
  repaints only when this flips, so a mark expiring exactly as another one
  arrives still repaints: both sets keep the same count, but what is on
  screen differs. Boards are append-only and Live keeps that order, so a
  position-wise compare is exact. }
function FFInkSameSet(const A, B: TArray<TFFInkMark>): Boolean;

{ Named colors from the protocol x-draw table (case-insensitive) or hex
  '#RRGGBB' / '#RRGGBBAA'. False on anything else - the caller decides what a
  bad color means (default or reject). }
function FFInkParseColor(const AText: string; out AColor: TFFInkColor): Boolean;

{ Fold one ink.draw payload into a live mark, mirroring ClientSession.ink:
  x/y default 0, w from params.w (else r*2, else 40), h = params.h (else w);
  ttl absent -> FFInkDefaultTtlMs, ttl = 0 expires at ANowMs; a text mark
  carries params.text. ANowMs seeds CreatedAtMs and the expiry math - pass the
  clock, this function holds none. color absent/garbage -> FFInkDefaultColorHex.
  AErr only if the shape is not one of the six. }
function FFInkDrawToMark(const AData: TJSONObject; ANowMs: Int64;
  out AMark: TFFInkMark; out AErr: string): Boolean;

implementation

{ ---- colors ---- }

type
  TFFNamedColor = record
    Name: string;
    R: Byte;
    G: Byte;
    B: Byte;
  end;

const
  FFNamedColors: array[0..14] of TFFNamedColor = (
    (Name: 'red';    R: $FF; G: $00; B: $00),
    (Name: 'orange'; R: $FF; G: $A5; B: $00),
    (Name: 'yellow'; R: $FF; G: $FF; B: $00),
    (Name: 'green';  R: $00; G: $80; B: $00),
    (Name: 'mint';   R: $98; G: $FF; B: $98),
    (Name: 'teal';   R: $00; G: $80; B: $80),
    (Name: 'cyan';   R: $00; G: $FF; B: $FF),
    (Name: 'blue';   R: $00; G: $00; B: $FF),
    (Name: 'indigo'; R: $4B; G: $00; B: $82),
    (Name: 'purple'; R: $80; G: $00; B: $80),
    (Name: 'pink';   R: $FF; G: $C0; B: $CB),
    (Name: 'brown';  R: $A5; G: $2A; B: $2A),
    (Name: 'gray';   R: $80; G: $80; B: $80),
    (Name: 'white';  R: $FF; G: $FF; B: $FF),
    (Name: 'black';  R: $00; G: $00; B: $00)
  );

function HexVal(C: Char): Integer;
begin
  if (C >= '0') and (C <= '9') then
    Result := Ord(C) - Ord('0')
  else if (C >= 'A') and (C <= 'F') then
    Result := Ord(C) - Ord('A') + 10
  else if (C >= 'a') and (C <= 'f') then
    Result := Ord(C) - Ord('a') + 10
  else
    Result := -1;
end;

{ One byte from two hex digits; -1 when either digit is invalid. }
function HexByte(const S: string; I: Integer): Integer;
var
  Hi, Lo: Integer;
begin
  Hi := HexVal(S[I]);
  Lo := HexVal(S[I + 1]);
  if (Hi < 0) or (Lo < 0) then
    Exit(-1);
  Result := Hi * 16 + Lo;
end;

function FFInkParseColor(const AText: string; out AColor: TFFInkColor): Boolean;
var
  Low: string;
  I: Integer;
  V: Integer;
begin
  Result := False;
  AColor.R := 0;
  AColor.G := 0;
  AColor.B := 0;
  AColor.A := 0;
  Low := LowerCase(AText);
  for I := 0 to High(FFNamedColors) do
    if FFNamedColors[I].Name = Low then
    begin
      AColor.R := FFNamedColors[I].R;
      AColor.G := FFNamedColors[I].G;
      AColor.B := FFNamedColors[I].B;
      AColor.A := $FF;
      Exit(True);
    end;
  if (Length(Low) <> 7) and (Length(Low) <> 9) then
    Exit;
  if Low[1] <> '#' then
    Exit;
  V := HexByte(Low, 2);
  if V < 0 then
    Exit;
  AColor.R := Byte(V);
  V := HexByte(Low, 4);
  if V < 0 then
    Exit;
  AColor.G := Byte(V);
  V := HexByte(Low, 6);
  if V < 0 then
    Exit;
  AColor.B := Byte(V);
  AColor.A := $FF;
  if Length(Low) = 9 then
  begin
    V := HexByte(Low, 8);
    if V < 0 then
      Exit;
    AColor.A := Byte(V);
  end;
  Result := True;
end;

{ ---- board ---- }

constructor TFFInkBoard.Create;
begin
  inherited Create;
  SetLength(FMarks, 0);
end;

procedure TFFInkBoard.Add(const AMark: TFFInkMark);
begin
  if AMark.Shape = isClear then
  begin
    Clear;
    Exit;
  end;
  SetLength(FMarks, Length(FMarks) + 1);
  FMarks[High(FMarks)] := AMark;
end;

procedure TFFInkBoard.Clear;
begin
  SetLength(FMarks, 0);
end;

procedure TFFInkBoard.Prune(ANowMs: Int64);
var
  I, Keep: Integer;
begin
  Keep := 0;
  for I := 0 to High(FMarks) do
    if FMarks[I].ExpiresAtMs > ANowMs then
    begin
      if Keep <> I then
        FMarks[Keep] := FMarks[I];
      Inc(Keep);
    end;
  SetLength(FMarks, Keep);
end;

function TFFInkBoard.Live(ANowMs: Int64): TArray<TFFInkMark>;
var
  I: Integer;
begin
  Prune(ANowMs);
  SetLength(Result, Length(FMarks));
  { Element-wise copy, not Move: TFFInkMark.Text is a managed string. Move
    would alias the same string buffers into both arrays without a reference
    increment, so dropping the returned set would free marks the board still
    owns (double free). }
  for I := 0 to High(FMarks) do
    Result[I] := FMarks[I];
end;

function TFFInkBoard.Count: Integer;
begin
  Result := Length(FMarks);
end;

function FFInkSameSet(const A, B: TArray<TFFInkMark>): Boolean;
var
  I: Integer;
begin
  if Length(A) <> Length(B) then
    Exit(False);
  for I := 0 to High(A) do
    if (A[I].Shape <> B[I].Shape) or
      (A[I].X <> B[I].X) or (A[I].Y <> B[I].Y) or
      (A[I].X2 <> B[I].X2) or (A[I].Y2 <> B[I].Y2) or
      (A[I].W <> B[I].W) or (A[I].H <> B[I].H) or
      (A[I].Text <> B[I].Text) or
      (A[I].Color.R <> B[I].Color.R) or (A[I].Color.G <> B[I].Color.G) or
      (A[I].Color.B <> B[I].Color.B) or (A[I].Color.A <> B[I].Color.A) or
      (A[I].CreatedAtMs <> B[I].CreatedAtMs) or
      (A[I].ExpiresAtMs <> B[I].ExpiresAtMs) then
      Exit(False);
  Result := True;
end;

{ ---- ink.draw -> mark ---- }

function FFInkDrawToMark(const AData: TJSONObject; ANowMs: Int64;
  out AMark: TFFInkMark; out AErr: string): Boolean;
var
  ShapeStr, ColorStr, Text: string;
  Shape: TFFInkShape;
  Dx, Dy, Dw, Dh, Dr: Double;
  TTL: Int64;
  Color: TFFInkColor;
  P: TJSONObject;
begin
  { A clear frames nothing; seed everything so an absent field stays sane. }
  AMark.Shape := isRect;
  AMark.X := 0;
  AMark.Y := 0;
  AMark.X2 := 0;
  AMark.Y2 := 0;
  AMark.W := 0;
  AMark.H := 0;
  AMark.Text := '';
  AMark.Color.R := 0;
  AMark.Color.G := 0;
  AMark.Color.B := 0;
  AMark.Color.A := 0;
  AMark.CreatedAtMs := ANowMs;
  AMark.ExpiresAtMs := ANowMs;

  if not FFReadString(AData, 'shape', ShapeStr) or
    not InkShapeFromWire(ShapeStr, Shape) then
  begin
    AErr := 'ink.draw: bad shape';
    Exit(False);
  end;
  AMark.Shape := Shape;

  { Params hold x/y/w/h (or r) and, for text, text. Required when not clear,
    but being lenient here keeps a stray frame from killing the loop. }
  Dx := 0;
  Dy := 0;
  Dw := 40;
  Dh := 40;
  if FFReadObject(AData, 'params', P) then
  begin
    FFReadNumber(P, 'x', Dx);
    FFReadNumber(P, 'y', Dy);
    if not FFReadNumber(P, 'w', Dw) then
    begin
      if FFReadNumber(P, 'r', Dr) then
        Dw := Dr * 2
      else
        Dw := 40;
    end;
    if not FFReadNumber(P, 'h', Dh) then
      Dh := Dw;
    FFReadString(P, 'text', Text);
  end;

  TTL := FFInkDefaultTtlMs;
  if not FFReadInt(AData, 'ttl_ms', TTL) then
    TTL := FFInkDefaultTtlMs;

  ColorStr := '';
  FFReadString(AData, 'color', ColorStr);
  if ColorStr = '' then
    FFInkParseColor(FFInkDefaultColorHex, Color)
  else if not FFInkParseColor(ColorStr, Color) then
    FFInkParseColor(FFInkDefaultColorHex, Color);

  AMark.X := Round(Dx);
  AMark.Y := Round(Dy);
  AMark.X2 := AMark.X + Round(Dw);
  AMark.Y2 := AMark.Y + Round(Dh);
  AMark.W := Round(Dw);
  AMark.H := Round(Dh);
  AMark.Text := Text;
  AMark.Color := Color;
  AMark.CreatedAtMs := ANowMs;
  AMark.ExpiresAtMs := ANowMs + TTL;
  Result := True;
end;

end.