unit Test.Ink;

{ Ink model tests: named/hex color parsing, board lifetime against a caller
  clock (ttl boundaries, clear wipes, prune only the expired), survivor order. }

interface

uses
  DUnitX.TestFramework, Freefall.Ink;

type
  [TestFixture]
  TInkTests = class
  private
    { Parse a raw ink.draw JSON payload through FFInkDrawToMark. }
    function Draw(const Js: string; ANow: Int64;
      out MK: TFFInkMark; out Err: string): Boolean;
  public
    [Test]
    procedure NamedColorsResolve;
    [Test]
    procedure UnknownColorsRejected;
    [Test]
    procedure SixDigitHexIsOpaque;
    [Test]
    procedure EightDigitHexCarriesAlpha;
    [Test]
    procedure MalformedHexRejected;
    [Test]
    procedure AddedMarksStayLiveUntilExpiry;
    [Test]
    procedure ZeroTtlExpiresAtOnce;
    [Test]
    procedure ClearShapeMarkWipesTheBoard;
    [Test]
    procedure PruneKeepsOnlyUnexpired;
    [Test]
    procedure LiveReturnsSurvivorsInOrder;
    [Test]
    procedure SameSetComparesEveryField;
    [Test]
    procedure CountAloneMissesTheSwap;
    [Test]
    procedure ParserRectFoldsBox;
    [Test]
    procedure ParserCircleRadiusBecomesWidth;
    [Test]
    procedure ParserDefaultsWidthAndZeroes;
    [Test]
    procedure ParserTextCarriesText;
    [Test]
    procedure ParserTtlDefaultAndZero;
    [Test]
    procedure ParserColorFallbackAndNames;
    [Test]
    procedure ParserBadShapeErrs;
    [Test]
    procedure ParserClearFlag;
  end;

implementation

uses
  System.Json,
  Freefall.Protocol.Json,
  Freefall.Protocol.Types;

function MakeMark(const AShape: TFFInkShape; AX: Integer; ACreated: Int64;
  AExpires: Int64): TFFInkMark;
var
  C: TFFInkColor;
begin
  C.R := 1;
  C.G := 2;
  C.B := 3;
  C.A := 255;
  Result.Shape := AShape;
  Result.X := AX;
  Result.Y := 0;
  Result.X2 := 0;
  Result.Y2 := 0;
  Result.W := 10;
  Result.H := 10;
  Result.Text := '';
  Result.Color := C;
  Result.CreatedAtMs := ACreated;
  Result.ExpiresAtMs := AExpires;
end;

procedure TInkTests.NamedColorsResolve;
var
  C: TFFInkColor;
begin
  Assert.IsTrue(FFInkParseColor('red', C), 'red parses');
  Assert.IsTrue((C.R = $FF) and (C.G = $00) and (C.B = $00) and (C.A = $FF),
    'red is pure red, opaque');
  Assert.IsTrue(FFInkParseColor('mint', C), 'mint parses');
  Assert.IsTrue((C.R = $98) and (C.G = $FF) and (C.B = $98), 'mint value');
  Assert.IsTrue(FFInkParseColor('gray', C), 'gray parses');
  Assert.IsTrue((C.R = $80) and (C.G = $80) and (C.B = $80), 'gray value');
  Assert.IsTrue(FFInkParseColor('RED', C), 'case-insensitive');
  Assert.IsTrue(FFInkParseColor('indigo', C), 'indigo parses');
  Assert.IsTrue((C.R = $4B) and (C.G = $00) and (C.B = $82), 'indigo value');
end;

procedure TInkTests.UnknownColorsRejected;
var
  C: TFFInkColor;
begin
  Assert.IsFalse(FFInkParseColor('crimson', C), 'not in the table');
  Assert.IsFalse(FFInkParseColor('grey', C), 'strict: only gray is listed');
  Assert.IsFalse(FFInkParseColor('', C), 'empty');
  Assert.IsFalse(FFInkParseColor(' red ', C), 'no trimming');
end;

procedure TInkTests.SixDigitHexIsOpaque;
var
  C: TFFInkColor;
begin
  Assert.IsTrue(FFInkParseColor('#4285ff', C), 'brain blue parses');
  Assert.IsTrue((C.R = $42) and (C.G = $85) and (C.B = $FF) and (C.A = $FF),
    'opaque');
  Assert.IsTrue(FFInkParseColor('#4285FF', C), 'uppercase hex');
  Assert.IsTrue(FFInkParseColor('#000000', C), 'black hex');
end;

procedure TInkTests.EightDigitHexCarriesAlpha;
var
  C: TFFInkColor;
begin
  Assert.IsTrue(FFInkParseColor('#4285ff80', C), 'with alpha parses');
  Assert.IsTrue((C.R = $42) and (C.G = $85) and (C.B = $FF) and (C.A = $80),
    'alpha kept');
end;

procedure TInkTests.MalformedHexRejected;
var
  C: TFFInkColor;
begin
  Assert.IsFalse(FFInkParseColor('#4285f', C), 'five digits');
  Assert.IsFalse(FFInkParseColor('#4285ZZ', C), 'non-hex digits');
  Assert.IsFalse(FFInkParseColor('4285ff', C), 'missing hash');
  Assert.IsFalse(FFInkParseColor('#4285fffff', C), 'nine hex digits - too many');
  Assert.IsFalse(FFInkParseColor('#', C), 'hash alone');
end;

procedure TInkTests.AddedMarksStayLiveUntilExpiry;
var
  B: TFFInkBoard;
  S: TArray<TFFInkMark>;
begin
  B := TFFInkBoard.Create;
  try
    B.Add(MakeMark(isRect, 7, 1000, 2200));
    Assert.IsTrue(B.Count = 1, 'added');
    S := B.Live(1500);
    Assert.IsTrue(Length(S) = 1, 'alive mid-life');
    Assert.IsTrue(S[0].X = 7, 'survivor content');
    S := B.Live(2200);
    Assert.IsTrue(Length(S) = 0, 'expires at the deadline itself');
    Assert.IsTrue(B.Count = 0, 'pruned');
  finally
    B.Free;
  end;
end;

procedure TInkTests.ZeroTtlExpiresAtOnce;
var
  B: TFFInkBoard;
begin
  B := TFFInkBoard.Create;
  try
    B.Add(MakeMark(isRect, 3, 500, 500));
    Assert.IsTrue(B.Count = 1, 'added');
    Assert.IsTrue(Length(B.Live(500)) = 0, 'ttl 0 is gone immediately');
    Assert.IsTrue(Length(B.Live(1500)) = 0, 'and stays gone');
  finally
    B.Free;
  end;
end;

procedure TInkTests.ClearShapeMarkWipesTheBoard;
var
  B: TFFInkBoard;
begin
  B := TFFInkBoard.Create;
  try
    B.Add(MakeMark(isRect, 1, 100, 5000));
    B.Add(MakeMark(isText, 2, 100, 5000));
    Assert.IsTrue(B.Count = 2, 'two marks');
    B.Add(MakeMark(isClear, 0, 100, 5000));
    Assert.IsTrue(B.Count = 0, 'a clear mark wipes the board');
    B.Add(MakeMark(isRect, 1, 100, 5000));
    B.Clear;
    Assert.IsTrue(B.Count = 0, 'Clear works too');
  finally
    B.Free;
  end;
end;

procedure TInkTests.PruneKeepsOnlyUnexpired;
var
  B: TFFInkBoard;
begin
  B := TFFInkBoard.Create;
  try
    B.Add(MakeMark(isRect, 1, 0, 1000));
    B.Add(MakeMark(isRect, 2, 0, 2000));
    B.Add(MakeMark(isRect, 3, 0, 3000));
    B.Prune(1500);
    Assert.IsTrue(B.Count = 2, 'one expired, two left');
    B.Prune(2000);
    Assert.IsTrue(B.Count = 1, 'the 2000 one is gone at its deadline');
    B.Prune(2500);
    Assert.IsTrue(B.Count = 1, 'nothing else to prune');
  finally
    B.Free;
  end;
end;

procedure TInkTests.LiveReturnsSurvivorsInOrder;
var
  B: TFFInkBoard;
  S: TArray<TFFInkMark>;
begin
  B := TFFInkBoard.Create;
  try
    B.Add(MakeMark(isRect, 10, 0, 2000));
    B.Add(MakeMark(isRect, 20, 0, 1500));
    B.Add(MakeMark(isRect, 30, 0, 2500));
    S := B.Live(1999);
    Assert.IsTrue(Length(S) = 2, 'the 1500 mark expired');
    Assert.IsTrue((S[0].X = 10) and (S[1].X = 30), 'order kept');
  finally
    B.Free;
  end;
end;

procedure TInkTests.SameSetComparesEveryField;
var
  A, B: TArray<TFFInkMark>;
  M: TFFInkMark;
begin
  SetLength(A, 0);
  SetLength(B, 0);
  Assert.IsTrue(FFInkSameSet(A, B), 'empty equals empty');

  M := MakeMark(isRect, 5, 100, 2000);
  SetLength(A, 1);
  A[0] := M;
  SetLength(B, 1);
  B[0] := M;
  Assert.IsTrue(FFInkSameSet(A, B), 'same mark');

  B[0].X := 6;
  Assert.IsFalse(FFInkSameSet(A, B), 'X differs');
  B[0] := M;
  B[0].Text := 'hi';
  Assert.IsFalse(FFInkSameSet(A, B), 'Text differs');
  B[0] := M;
  B[0].Color.A := 128;
  Assert.IsFalse(FFInkSameSet(A, B), 'Color differs');
  B[0] := M;
  B[0].ExpiresAtMs := 3000;
  Assert.IsFalse(FFInkSameSet(A, B), 'expiry differs');
  B[0] := M;
  SetLength(B, 0);
  Assert.IsFalse(FFInkSameSet(A, B), 'length differs');
end;

procedure TInkTests.CountAloneMissesTheSwap;
var
  Board: TFFInkBoard;
  OldS, NewS: TArray<TFFInkMark>;
  M: TFFInkMark;
begin
  Board := TFFInkBoard.Create;
  try
    M := MakeMark(isRect, 1, 0, 1000);
    Board.Add(M);
    M := MakeMark(isRect, 2, 1000, 2000);
    OldS := Board.Live(999);
    Board.Add(M);
    NewS := Board.Live(1000);
    Assert.IsTrue(Length(OldS) = 1, 'old mark alive before its deadline');
    Assert.IsTrue(Length(NewS) = 1, 'new mark alive after the swap');
    Assert.IsTrue(not FFInkSameSet(OldS, NewS),
      'count equal, set changed - the overlay must repaint');
  finally
    Board.Free;
  end;
end;

function TInkTests.Draw(const Js: string; ANow: Int64;
  out MK: TFFInkMark; out Err: string): Boolean;
var
  Data: TJSONObject;
begin
  Data := FFParseObject(Js);
  try
    Result := FFInkDrawToMark(Data, ANow, MK, Err);
  finally
    Data.Free;
  end;
end;

procedure TInkTests.ParserRectFoldsBox;
var
  MK: TFFInkMark;
  Err: string;
begin
  Assert.IsTrue(Draw('{"shape":"rect","params":{"x":10,"y":20,"w":100,"h":50},' +
    '"ttl_ms":1500}', 1000, MK, Err), Err);
  Assert.IsTrue(MK.Shape = isRect);
  Assert.IsTrue((MK.X = 10) and (MK.Y = 20) and (MK.W = 100) and (MK.H = 50));
  Assert.IsTrue(MK.X2 = 110, 'X2 = X + W');
  Assert.IsTrue(MK.CreatedAtMs = 1000);
  Assert.IsTrue(MK.ExpiresAtMs = 2500);
end;

procedure TInkTests.ParserCircleRadiusBecomesWidth;
var
  MK: TFFInkMark;
  Err: string;
begin
  Assert.IsTrue(Draw('{"shape":"circle","params":{"x":5,"y":5,"r":30}}',
    1000, MK, Err), Err);
  Assert.IsTrue(MK.Shape = isCircle);
  Assert.IsTrue((MK.W = 60) and (MK.H = 60), 'r doubles to w/h');
  Assert.IsTrue((MK.X = 5) and (MK.Y = 5));
  Assert.IsTrue(MK.ExpiresAtMs = 1000 + FFInkDefaultTtlMs, 'default ttl');
end;

procedure TInkTests.ParserDefaultsWidthAndZeroes;
var
  MK: TFFInkMark;
  Err: string;
begin
  Assert.IsTrue(Draw('{"shape":"rect","params":{}}', 500, MK, Err), Err);
  Assert.IsTrue((MK.X = 0) and (MK.Y = 0));
  Assert.IsTrue((MK.W = 40) and (MK.H = 40), 'w/h default 40');
end;

procedure TInkTests.ParserTextCarriesText;
var
  MK: TFFInkMark;
  Err: string;
begin
  Assert.IsTrue(Draw('{"shape":"text","params":{"x":1,"y":2,"w":10,"h":4,' +
    '"text":"hi"}}', 700, MK, Err), Err);
  Assert.IsTrue(MK.Shape = isText);
  Assert.IsTrue(MK.Text = 'hi');
  Assert.IsTrue((MK.X = 1) and (MK.W = 10) and (MK.H = 4));
end;

procedure TInkTests.ParserTtlDefaultAndZero;
var
  MK: TFFInkMark;
  Err: string;
begin
  Assert.IsTrue(Draw('{"shape":"rect","params":{},"ttl_ms":0}', 2000, MK, Err),
    Err);
  Assert.IsTrue(MK.CreatedAtMs = 2000);
  Assert.IsTrue(MK.ExpiresAtMs = 2000, 'ttl 0 expires at once');

  Assert.IsTrue(Draw('{"shape":"rect","params":{}}', 3000, MK, Err), Err);
  Assert.IsTrue(MK.ExpiresAtMs = 3000 + FFInkDefaultTtlMs, 'default ttl_ms 1200');
end;

procedure TInkTests.ParserColorFallbackAndNames;
var
  MK: TFFInkMark;
  Err: string;
begin
  Assert.IsTrue(Draw('{"shape":"rect","params":{},"color":"#zzzzzz"}',
    1, MK, Err), Err);
  Assert.IsTrue((MK.Color.R = 0) and (MK.Color.G = 0) and (MK.Color.B = $FF),
    'bad color falls back to blue');
  Assert.IsTrue(MK.Color.A = $FF);

  Assert.IsTrue(Draw('{"shape":"rect","params":{},"color":"#ff0000"}',
    1, MK, Err), Err);
  Assert.IsTrue((MK.Color.R = $FF) and (MK.Color.G = 0) and (MK.Color.B = 0));

  Assert.IsTrue(Draw('{"shape":"rect","params":{},"color":"red"}',
    1, MK, Err), Err);
  Assert.IsTrue((MK.Color.R = $FF) and (MK.Color.B = 0));

  Assert.IsTrue(Draw('{"shape":"rect","params":{}}', 1, MK, Err), Err);
  Assert.IsTrue(MK.Color.B = $FF, 'absent color is blue');
end;

procedure TInkTests.ParserBadShapeErrs;
var
  MK: TFFInkMark;
  Err: string;
begin
  Assert.IsFalse(Draw('{"shape":"weird","params":{}}', 1, MK, Err));
  Assert.IsTrue(Err <> '', 'bad shape reports an error');
  Assert.IsFalse(Draw('{"params":{}}', 1, MK, Err));
  Assert.IsTrue(Err <> '', 'missing shape reports an error');
end;

procedure TInkTests.ParserClearFlag;
var
  MK: TFFInkMark;
  Err: string;
begin
  Assert.IsTrue(Draw('{"shape":"clear"}', 1, MK, Err), Err);
  Assert.IsTrue(MK.Shape = isClear);
end;

end.