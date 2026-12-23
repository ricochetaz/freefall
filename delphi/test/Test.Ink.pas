unit Test.Ink;

{ Ink model tests: named/hex color parsing, board lifetime against a caller
  clock (ttl boundaries, clear wipes, prune only the expired), survivor order. }

interface

uses
  DUnitX.TestFramework;

type
  [TestFixture]
  TInkTests = class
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
  end;

implementation

uses
  Freefall.Ink,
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

end.