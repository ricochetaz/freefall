unit Freefall.InkRender;

{ Pure ink -> BGRA rasterization for the overlay (stage 7b, pure logic - no
  Win32, no windows). It writes premultiplied BGRA pixels into a
  Freefall.Images.TFFBitmap that the overlay window later blits with
  UpdateLayeredWindowIndirect. Kept in its own unit so the drawing rules are
  unit-testable headlessly. Mark colors are source-over blended with the color
  premultiplied into the darkness - the correct math for a per-pixel-alpha
  layered window. Only rect/circle/line/arrow draw into pixels; clear wipes the
  board and text is layered by the overlay, so neither paints here. }

interface

uses
  System.SysUtils, System.Math,
  Freefall.Ink,
  Freefall.Images,
  Freefall.Protocol.Types;

const
  { Stroke thickness for arrow/line marks. }
  FFInkLineThickness = 5;

{ Blend a source color into one BGRA pixel at APtr (order B,G,R,A). Source-over
  with the color premultiplied into the darkness: outRGB = RGB*A/255 +
  dstRGB*(255-A)/255, outA = A + dstA*(255-A)/255. }
procedure FFBlendPixel(APtr: PByte; const AColor: TFFInkColor);

{ Fill the geometry between AL..AR (exclusive) and AT..AB (exclusive), one
  pixel per blend, skipping anything outside [0,Width)x[0,Height). Rect and
  ellipse tops fill the interior; a right-edge ellipse fills a whole box. }
procedure FFBlendRect(ABitmap: TFFBitmap; AL, AT, AR, AB: Integer;
  const AColor: TFFInkColor);
procedure FFBlendEllipse(ABitmap: TFFBitmap; AL, AT, AR, AB: Integer;
  const AColor: TFFInkColor);
procedure FFBlendLine(ABitmap: TFFBitmap; AX1, AY1, AX2, AY2: Integer;
  const AColor: TFFInkColor; AThickness: Integer);

{ Rasterize one mark onto the bitmap. isClear draws nothing (a clear wipes the
  board, it does not paint) and returns False; text is not painted here, the
  overlay draws it. Returns True when something was drawn. }
function FFRenderInkMark(const AMark: TFFInkMark;
  ABitmap: TFFBitmap): Boolean;

{ Clear the bitmap to fully transparent (alpha 0 everywhere) and rasterize
  every live mark. Allocates the bitmap. False on a bad size. }
function FFRenderInkBoard(const ALive: TArray<TFFInkMark>; AWidth, AHeight:
  Integer; out ABitmap: TFFBitmap): Boolean;

implementation

procedure FFBlendPixel(APtr: PByte; const AColor: TFFInkColor);
var
  S, Oa: Integer;
begin
  S := AColor.A;
  { APtr[0]=B, APtr[1]=G, APtr[2]=R, APtr[3]=A. None premultiplied on write. }
  APtr[0] := Byte((AColor.B * S) div 255 + (APtr[0] * (255 - S)) div 255);
  APtr[1] := Byte((AColor.G * S) div 255 + (APtr[1] * (255 - S)) div 255);
  APtr[2] := Byte((AColor.R * S) div 255 + (APtr[2] * (255 - S)) div 255);
  Oa := S + (APtr[3] * (255 - S)) div 255;
  if Oa > 255 then
    Oa := 255;
  APtr[3] := Byte(Oa);
end;

procedure FFBlendRect(ABitmap: TFFBitmap; AL, AT, AR, AB: Integer;
  const AColor: TFFInkColor);
var
  X, Y, Idx: Integer;
begin
  if (AR <= AL) or (AB <= AT) then
    Exit;
  for Y := AT to AB - 1 do
    if (Y >= 0) and (Y < ABitmap.Height) then
      for X := AL to AR - 1 do
        if (X >= 0) and (X < ABitmap.Width) then
        begin
          Idx := (Y * ABitmap.Width + X) * 4;
          FFBlendPixel(@ABitmap.Pix[Idx], AColor);
        end;
end;

procedure FFBlendEllipse(ABitmap: TFFBitmap; AL, AT, AR, AB: Integer;
  const AColor: TFFInkColor);
var
  X, Y, Idx: Integer;
  Nx, Ny, Rxs, Rys, DXv, DYv: Double;
begin
  if (AR <= AL) or (AB <= AT) then
    Exit;
  Nx := (AL + AR) / 2.0;
  Ny := (AT + AB) / 2.0;
  Rxs := (AR - AL) / 2.0;
  Rys := (AB - AT) / 2.0;
  for Y := AT to AB - 1 do
    if (Y >= 0) and (Y < ABitmap.Height) then
      for X := AL to AR - 1 do
        if (X >= 0) and (X < ABitmap.Width) then
        begin
          DXv := (X - Nx) / Rxs;
          DYv := (Y - Ny) / Rys;
          if DXv * DXv + DYv * DYv <= 1 then
          begin
            Idx := (Y * ABitmap.Width + X) * 4;
            FFBlendPixel(@ABitmap.Pix[Idx], AColor);
          end;
        end;
end;

procedure FFBlendLine(ABitmap: TFFBitmap; AX1, AY1, AX2, AY2: Integer;
  const AColor: TFFInkColor; AThickness: Integer);
var
  Tr, DX, DY, D2, Steps, I, PX, PY: Integer;
begin
  if AThickness < 1 then
    AThickness := 1;
  Tr := AThickness div 2;
  DX := AX2 - AX1;
  DY := AY2 - AY1;
  D2 := Sqr(DX) + Sqr(DY);
  if D2 = 0 then
  begin
    FFBlendEllipse(ABitmap, AX1 - Tr, AY1 - Tr, AX1 + Tr + 1, AY1 + Tr + 1,
      AColor);
    Exit;
  end;
  Steps := Round(Sqrt(D2)) + 1;
  if Steps < 1 then
    Steps := 1;
  for I := 0 to Steps do
  begin
    PX := AX1 + (DX * I) div Steps;
    PY := AY1 + (DY * I) div Steps;
    FFBlendEllipse(ABitmap, PX - Tr, PY - Tr, PX + Tr + 1, PY + Tr + 1,
      AColor);
  end;
end;

function FFRenderInkMark(const AMark: TFFInkMark; ABitmap: TFFBitmap): Boolean;
begin
  Result := False;
  case AMark.Shape of
    isRect:
      begin
        FFBlendRect(ABitmap, AMark.X, AMark.Y, AMark.X + AMark.W,
          AMark.Y + AMark.H, AMark.Color);
        Result := True;
      end;
    isCircle:
      begin
        FFBlendEllipse(ABitmap, AMark.X, AMark.Y, AMark.X + AMark.W,
          AMark.Y + AMark.H, AMark.Color);
        Result := True;
      end;
    isArrow, isLine:
      begin
        FFBlendLine(ABitmap, AMark.X, AMark.Y, AMark.X2, AMark.Y2,
          AMark.Color, FFInkLineThickness);
        Result := True;
      end;
  else
  end;
end;

function FFRenderInkBoard(const ALive: TArray<TFFInkMark>; AWidth, AHeight:
  Integer; out ABitmap: TFFBitmap): Boolean;
var
  I: Integer;
begin
  ABitmap.Width := 0;
  ABitmap.Height := 0;
  ABitmap.Pix := nil;
  Result := FFMakeBitmap(AWidth, AHeight, ABitmap);
  if not Result then
    Exit;
  for I := 0 to High(ALive) do
    FFRenderInkMark(ALive[I], ABitmap);
end;

end.