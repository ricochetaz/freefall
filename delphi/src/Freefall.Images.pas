unit Freefall.Images;

{ Pixel buffers and wire encoding for the capture path. BGRA is the carrier
  between capture APIs and the encoder. FFEncodeJpeg downscales to
  FF_MAX_WIRE_WIDTH with nearest-neighbour sampling and JPEG-encodes at
  FF_JPEG_QUALITY (the plan's 70-80 band). The current encoder is Delphi's
  own JPEG writer; a WIC backend drops in behind the same seam when the
  header work lands. FFIsUniform backs the stage-2 blank-frame detector:
  the sampled pixels must be one exact colour, which is what PrintWindow
  answers for windows DWM will not render into us. }

interface

uses
  System.SysUtils, System.Classes, Vcl.Graphics, Vcl.Imaging.jpeg;

const
  FF_MAX_WIRE_WIDTH = 1920;
  FF_JPEG_QUALITY = 78;
  FF_BLANK_GRID = 32; { 32x32 = 1024 sampled pixels }

type
  { Top-down BGRA buffer: Pix holds Width*Height*4 bytes, order B,G,R,A. }
  TFFBitmap = record
    Width: Integer;
    Height: Integer;
    Pix: TBytes;
  end;

{ Allocate a zeroed bitmap. False when W/H are not positive or memory
  allocation fails. }
function FFMakeBitmap(AWidth, AHeight: Integer; out ABitmap: TFFBitmap): Boolean;

{ Nearest-neighbour resize. False on invalid sizes. }
function FFResizeBitmap(const ASrc: TFFBitmap; ANewWidth: Integer;
  out ADst: TFFBitmap): Boolean;

{ BGRA -> JPEG bytes. Widths above FF_MAX_WIRE_WIDTH are downscaled first.
  AQuality 1..100 ranks the encoder; 0 means FF_JPEG_QUALITY. False on bad
  input or encoder failure. }
function FFEncodeJpeg(const ABitmap: TFFBitmap; AQuality: Cardinal;
  out AJpeg: TBytes): Boolean;

{ Uniformity probe: samples at most FF_BLANK_GRID^2 evenly spread pixels and
  reports True only when they are all the same colour (B,G,R,A equal too).
  A solid rectangle read back from PrintWindow is a blank frame, not
  content, and must not climb to the brain. }
function FFIsUniform(const ABitmap: TFFBitmap): Boolean;

implementation

function FFMakeBitmap(AWidth, AHeight: Integer; out ABitmap: TFFBitmap): Boolean;
begin
  if (AWidth <= 0) or (AHeight <= 0) then
  begin
    ABitmap.Width := 0;
    ABitmap.Height := 0;
    ABitmap.Pix := nil;
    Result := False;
    Exit;
  end;
  ABitmap.Width := AWidth;
  ABitmap.Height := AHeight;
  SetLength(ABitmap.Pix, AWidth * AHeight * 4);
  Result := True;
end;

function FFResizeBitmap(const ASrc: TFFBitmap; ANewWidth: Integer;
  out ADst: TFFBitmap): Boolean;
var
  NatH, Y, X, SX, SY: Integer;
begin
  Result := False;
  ADst.Width := 0;
  ADst.Height := 0;
  ADst.Pix := nil;
  if (ASrc.Width <= 0) or (ASrc.Height <= 0) or (ANewWidth <= 0) then
    Exit;
  NatH := ASrc.Height * ANewWidth div ASrc.Width;
  if NatH <= 0 then
    NatH := 1;
  if not FFMakeBitmap(ANewWidth, NatH, ADst) then
    Exit;
  for Y := 0 to NatH - 1 do
  begin
    SY := Y * ASrc.Height div NatH;
    for X := 0 to ANewWidth - 1 do
    begin
      SX := X * ASrc.Width div ANewWidth;
      Move(ASrc.Pix[(SY * ASrc.Width + SX) * 4],
        ADst.Pix[(Y * ANewWidth + X) * 4], 4);
    end;
  end;
  Result := True;
end;

function FFEncodeJpeg(const ABitmap: TFFBitmap; AQuality: Cardinal;
  out AJpeg: TBytes): Boolean;
var
  Work, Scaled: TFFBitmap;
  Bmp: TBitmap;
  Stream: TMemoryStream;
  Jpg: TJPEGImage;
  X, Y, Q: Integer;
  RowPtr, PixPtr: PByte;
begin
  Result := False;
  AJpeg := nil;

  if (ABitmap.Width <= 0) or (ABitmap.Height <= 0) or
     (Length(ABitmap.Pix) < ABitmap.Width * ABitmap.Height * 4) then
    Exit;

  Work := ABitmap;
  if Work.Width > FF_MAX_WIRE_WIDTH then
  begin
    { Scaled is a distinct record: resizing in place over the source would
      free the block FFResizeBitmap still reads from. }
    if not FFResizeBitmap(Work, FF_MAX_WIRE_WIDTH, Scaled) then
      Exit;
    Work := Scaled;
  end;

  Bmp := TBitmap.Create;
  Stream := TMemoryStream.Create;
  Jpg := TJPEGImage.Create;
  try
    Bmp.PixelFormat := pf24bit;
    Bmp.Width := Work.Width;
    Bmp.Height := Work.Height;
    for Y := 0 to Work.Height - 1 do
    begin
      RowPtr := PByte(Bmp.ScanLine[Y]);
      PixPtr := @Work.Pix[Y * Work.Width * 4];
      for X := 0 to Work.Width - 1 do
      begin
        RowPtr^ := PixPtr^;         { B }
        RowPtr[1] := PixPtr[1];     { G }
        RowPtr[2] := PixPtr[2];     { R }
        Inc(RowPtr, 3);
        Inc(PixPtr, 4);
      end;
    end;

    Q := AQuality;
    if (Q <= 0) or (Q > 100) then
      Q := FF_JPEG_QUALITY;

    Jpg.Assign(Bmp);
    Jpg.CompressionQuality := Q;
    Jpg.Compress;
    Stream.Clear;
    Jpg.SaveToStream(Stream);
    if Stream.Size <= 0 then
      Exit;
    SetLength(AJpeg, Stream.Size);
    Move(Stream.Memory^, AJpeg[0], Stream.Size);
    Result := True;
  finally
    Jpg.Free;
    Stream.Free;
    Bmp.Free;
  end;
end;

function FFIsUniform(const ABitmap: TFFBitmap): Boolean;
var
  StepX, StepY, X, Y, Idx: Integer;
  B0, B1, B2, B3: Byte;
begin
  Result := False;
  if (ABitmap.Width <= 0) or (ABitmap.Height <= 0) or
     (Length(ABitmap.Pix) < ABitmap.Width * ABitmap.Height * 4) then
    Exit;
  StepX := ABitmap.Width div FF_BLANK_GRID;
  if StepX < 1 then StepX := 1;
  StepY := ABitmap.Height div FF_BLANK_GRID;
  if StepY < 1 then StepY := 1;
  X := StepX div 2;
  Y := StepY div 2;
  if X >= ABitmap.Width then X := ABitmap.Width - 1;
  if Y >= ABitmap.Height then Y := ABitmap.Height - 1;
  Idx := (Y * ABitmap.Width + X) * 4;
  B0 := ABitmap.Pix[Idx];
  B1 := ABitmap.Pix[Idx + 1];
  B2 := ABitmap.Pix[Idx + 2];
  B3 := ABitmap.Pix[Idx + 3];
  Result := True;
  while Y < ABitmap.Height do
  begin
    while X < ABitmap.Width do
    begin
      Idx := (Y * ABitmap.Width + X) * 4;
      if (ABitmap.Pix[Idx] <> B0) or (ABitmap.Pix[Idx + 1] <> B1) or
         (ABitmap.Pix[Idx + 2] <> B2) or (ABitmap.Pix[Idx + 3] <> B3) then
        Exit(False);
      Inc(X, StepX);
    end;
    X := StepX div 2;
    Inc(Y, StepY);
  end;
end;

end.