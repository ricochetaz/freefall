unit Test.InkRender;

{ Pure rasterization tests for Freefall.InkRender over a manual BGRA pixel
  buffer: premultiplied source-over blending, rect/circle/line coverage, the
  clear shape painting nothing, and FFRenderInkBoard allocating + clearing to
  transparent. Headless, deterministic. }

interface

uses
  DUnitX.TestFramework, System.SysUtils,
  Freefall.Images, Freefall.Ink, Freefall.InkRender,
  Freefall.Protocol.Types;

type
  [TestFixture]
  TInkRenderTests = class
  private
    { Read a B,G,R,A pixel of a zeroed bitmap at (X,Y). }
    function PixelAt(const B: TFFBitmap; AX, AY: Integer): TBytes;
    { Build an opaque color with the given channels and alpha. }
    function MakeColor(R, G, B, A: Byte): TFFInkColor;
  public
    [Test]
    procedure BlendPixelPremultipliesSrcOverTransparent;
    [Test]
    procedure BlendPixelGrowsAlphaWithoutLosingHue;
    [Test]
    procedure RectCoversInteriorOnly;
    [Test]
    procedure CircleLeavesOuterCorners;
    [Test]
    procedure LineMarksBothEndpointsAndMidpoint;
    [Test]
    procedure ClearShapePaintsNothing;
    [Test]
    procedure RenderBoardClearsAndThenPaints;
    [Test]
    procedure OutOfBoundsPixelsAreClipped;
  end;

implementation

function TInkRenderTests.PixelAt(const B: TFFBitmap; AX, AY: Integer): TBytes;
var
  Idx: Integer;
begin
  SetLength(Result, 4);
  Idx := (AY * B.Width + AX) * 4;
  Result[0] := B.Pix[Idx];
  Result[1] := B.Pix[Idx + 1];
  Result[2] := B.Pix[Idx + 2];
  Result[3] := B.Pix[Idx + 3];
end;

function TInkRenderTests.MakeColor(R, G, B, A: Byte): TFFInkColor;
begin
  Result.R := R;
  Result.G := G;
  Result.B := B;
  Result.A := A;
end;

procedure TInkRenderTests.BlendPixelPremultipliesSrcOverTransparent;
var
  B: TFFBitmap;
  P: PByte;
begin
  Assert.IsTrue(FFMakeBitmap(4, 4, B), 'bitmap allocated');
  try
    FFBlendPixel(@B.Pix[0], MakeColor(255, 128, 64, 255));
    { B,G,R premultiplied by A/255=1, so unchanged; alpha becomes 255. }
    Assert.AreEqual(Byte(64), PixelAt(B, 0, 0)[0]);  { B }
    Assert.AreEqual(Byte(128), PixelAt(B, 0, 0)[1]);  { G }
    Assert.AreEqual(Byte(255), PixelAt(B, 0, 0)[2]);  { R }
    Assert.AreEqual(Byte(255), PixelAt(B, 0, 0)[3]);  { A }
  finally
    B.Pix := nil;
  end;
end;

procedure TInkRenderTests.BlendPixelGrowsAlphaWithoutLosingHue;
var
  B: TFFBitmap;
begin
  Assert.IsTrue(FFMakeBitmap(4, 4, B), 'bitmap allocated');
  try
    FFBlendPixel(@B.Pix[0], MakeColor(255, 0, 0, 128));  { opaque red, a=50% }
    Assert.AreEqual(Byte(128), PixelAt(B, 0, 0)[3]);  { A }
    Assert.AreEqual(Byte(128), PixelAt(B, 0, 0)[2]);  { R premult = 255*128/255 }
  finally
    B.Pix := nil;
  end;
end;

procedure TInkRenderTests.RectCoversInteriorOnly;
var
  B: TFFBitmap;
begin
  Assert.IsTrue(FFMakeBitmap(10, 10, B), 'bitmap allocated');
  try
    FFBlendRect(B, 2, 2, 6, 6, MakeColor(0, 0, 255, 255));
    { interior covered }
    Assert.AreEqual(Byte(255), PixelAt(B, 2, 2)[0]);
    Assert.AreEqual(Byte(0), PixelAt(B, 6, 2)[0]);  { right past }
    { corner untouched }
    Assert.AreEqual(Byte(0), PixelAt(B, 1, 1)[0]);
  finally
    B.Pix := nil;
  end;
end;

procedure TInkRenderTests.CircleLeavesOuterCorners;
var
  B: TFFBitmap;
begin
  Assert.IsTrue(FFMakeBitmap(12, 12, B), 'bitmap allocated');
  try
    FFBlendEllipse(B, 2, 2, 10, 10, MakeColor(0, 255, 0, 255));
    { center covered }
    Assert.AreEqual(Byte(255), PixelAt(B, 6, 6)[1]);
    { corners of the bounding box not covered }
    Assert.AreEqual(Byte(0), PixelAt(B, 2, 2)[1]);
    Assert.AreEqual(Byte(0), PixelAt(B, 9, 9)[1]);
  finally
    B.Pix := nil;
  end;
end;

procedure TInkRenderTests.LineMarksBothEndpointsAndMidpoint;
var
  B: TFFBitmap;
begin
  Assert.IsTrue(FFMakeBitmap(40, 40, B), 'bitmap allocated');
  try
    FFBlendLine(B, 2, 2, 30, 30, MakeColor(255, 255, 0, 255), FFInkLineThickness);
    { endpoints }
    Assert.IsTrue((PixelAt(B, 2, 2)[2] > 0) or (PixelAt(B, 3, 3)[2] > 0) or
      (PixelAt(B, 4, 4)[2] > 0), 'endpoint drawn');
    Assert.IsTrue((PixelAt(B, 30, 30)[2] > 0) or (PixelAt(B, 31, 31)[2] > 0) or
      (PixelAt(B, 29, 29)[2] > 0), 'endpoint drawn');
    { midpoint }
    Assert.IsTrue((PixelAt(B, 16, 16)[2] > 0) or (PixelAt(B, 17, 16)[2] > 0) or
      (PixelAt(B, 16, 17)[2] > 0), 'midpoint drawn');
  finally
    B.Pix := nil;
  end;
end;

procedure TInkRenderTests.ClearShapePaintsNothing;
var
  B: TFFBitmap;
  M: TFFInkMark;
  Drawn: Boolean;
begin
  Assert.IsTrue(FFMakeBitmap(8, 8, B), 'bitmap allocated');
  try
    M.Shape := isClear;
    M.Color := MakeColor(255, 0, 0, 255);
    M.X := 0; M.Y := 0; M.W := 4; M.H := 4;
    Drawn := FFRenderInkMark(M, B);
    Assert.IsFalse(Drawn, 'clear does not paint');
    Assert.AreEqual(Byte(0), PixelAt(B, 2, 2)[3], 'nothing rendered');
  finally
    B.Pix := nil;
  end;
end;

procedure TInkRenderTests.RenderBoardClearsAndThenPaints;
var
  B: TFFBitmap;
  M, M2: TFFInkMark;
  Board: TArray<TFFInkMark>;
begin
  Assert.IsTrue(FFMakeBitmap(2, 2, B), 'bitmap allocated');
  B.Pix := nil;  { discard on FFRenderInkBoard owns the buffer }

  M.Shape := isRect;
  M.Color := MakeColor(255, 0, 0, 255);
  M.X := 0; M.Y := 0; M.W := 2; M.H := 2;
  M2.Shape := isRect;
  M2.Color := MakeColor(0, 0, 255, 255);
  M2.X := 1; M2.Y := 0; M2.W := 1; M2.H := 2;
  SetLength(Board, 2);
  Board[0] := M;
  Board[1] := M2;

  Assert.IsTrue(FFRenderInkBoard(Board, 2, 2, B), 'board rendered');
  try
    Assert.AreEqual(Byte(255), PixelAt(B, 0, 0)[2]);  { red drawn }
    Assert.AreEqual(Byte(0), PixelAt(B, 0, 0)[0]);    { no green side }
    Assert.AreEqual(Byte(255), PixelAt(B, 1, 0)[0]);  { blue drawn over }
  finally
    B.Pix := nil;
  end;
end;

procedure TInkRenderTests.OutOfBoundsPixelsAreClipped;
var
  B: TFFBitmap;
begin
  Assert.IsTrue(FFMakeBitmap(4, 4, B), 'bitmap allocated');
  try
    { negative origin and oversized extent must not raise or write out. }
    FFBlendRect(B, -2, -2, 6, 6, MakeColor(0, 0, 255, 255));
    Assert.AreEqual(Byte(255), PixelAt(B, 0, 0)[0]);
  finally
    B.Pix := nil;
  end;
end;

end.