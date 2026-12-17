unit Freefall.Protocol.Media;

{ Binary frames: a 13-byte header (`>BdI`: kind u8, ts f64, seq u32, all big
  endian) followed by the payload. PCM16 samples inside the payload are little
  endian, the header is big endian - see x-media in the schema. }

interface

uses
  System.SysUtils;

const
  FF_HEADER_SIZE = 13;

type
  TFFMediaHeader = record
    Kind: Byte;
    Ts: Double;
    Seq: Cardinal;
  end;

  TFFMediaFrame = record
    Header: TFFMediaHeader;
    Payload: TBytes;
  end;

function FFMakeHeader(K: Byte; Ts: Double; Seq: Cardinal): TBytes;
function FFReadHeader(const Data: TBytes; Offset: Integer;
  out Header: TFFMediaHeader): Boolean;
function FFFrame(K: Byte; const Header: TFFMediaHeader;
  const Payload: TBytes): TBytes;
function FFSplitFrame(const Data: TBytes; out Header: TFFMediaHeader;
  out Payload: TBytes): Boolean;
function FFHeaderBytes(K: Byte; Ts: Double; Seq: Cardinal): TBytes;

{ PCM16 mono, little endian samples (audio_in and voice_out). }
function FFEncodePcm16(const Samples: array of Integer): TBytes;
function FFDecodePcm16(const Data: TBytes; Offset: Integer;
  out Samples: TArray<Integer>): Integer;

implementation

function FFMakeHeader(K: Byte; Ts: Double; Seq: Cardinal): TBytes;
var
  Bits: Int64;
  I: Integer;
begin
  SetLength(Result, FF_HEADER_SIZE);
  Result[0] := K;
  Bits := 0;
  Move(Ts, Bits, SizeOf(Bits));
  { Little endian bits -> big endian bytes: write forward, then reverse. }
  for I := 0 to 7 do
    Result[1 + I] := Byte((Bits shr (8 * (7 - I))) and $FF);
  Result[9] := Byte((Seq shr 24) and $FF);
  Result[10] := Byte((Seq shr 16) and $FF);
  Result[11] := Byte((Seq shr 8) and $FF);
  Result[12] := Byte(Seq and $FF);
end;

function FFReadHeader(const Data: TBytes; Offset: Integer;
  out Header: TFFMediaHeader): Boolean;
var
  Bits: Int64;
  I: Integer;
begin
  Header.Kind := 0;
  Header.Ts := 0;
  Header.Seq := 0;
  if (Offset < 0) or (Offset + FF_HEADER_SIZE > Length(Data)) then
    Exit(False);
  Header.Kind := Data[Offset];
  Bits := 0;
  for I := 0 to 7 do
    Bits := Bits or (Int64(Data[Offset + 1 + I]) shl (8 * (7 - I)));
  Move(Bits, Header.Ts, SizeOf(Header.Ts));
  Header.Seq := (UInt32(Data[Offset + 9]) shl 24) or
    (UInt32(Data[Offset + 10]) shl 16) or (UInt32(Data[Offset + 11]) shl 8) or
    UInt32(Data[Offset + 12]);
  Result := True;
end;

function FFHeaderBytes(K: Byte; Ts: Double; Seq: Cardinal): TBytes;
begin
  Result := FFMakeHeader(K, Ts, Seq);
end;

function FFFrame(K: Byte; const Header: TFFMediaHeader;
  const Payload: TBytes): TBytes;
var
  Head: TBytes;
begin
  Head := FFMakeHeader(Header.Kind, Header.Ts, Header.Seq);
  SetLength(Result, Length(Head) + Length(Payload));
  Move(Head[0], Result[0], Length(Head));
  if Length(Payload) > 0 then
    Move(Payload[0], Result[Length(Head)], Length(Payload));
end;

function FFSplitFrame(const Data: TBytes; out Header: TFFMediaHeader;
  out Payload: TBytes): Boolean;
begin
  Header.Kind := 0;
  Header.Ts := 0;
  Header.Seq := 0;
  SetLength(Payload, 0);
  if not FFReadHeader(Data, 0, Header) then
    Exit(False);
  SetLength(Payload, Length(Data) - FF_HEADER_SIZE);
  if Length(Payload) > 0 then
    Move(Data[FF_HEADER_SIZE], Payload[0], Length(Payload));
  Result := True;
end;

function FFEncodePcm16(const Samples: array of Integer): TBytes;
var
  I: Integer;
  V: Integer;
begin
  SetLength(Result, Length(Samples) * 2);
  for I := 0 to High(Samples) do
  begin
    V := Samples[I];
    if V > 32767 then
      V := 32767;
    if V < -32768 then
      V := -32768;
    Result[I * 2] := Byte(V and $FF);
    Result[I * 2 + 1] := Byte((V shr 8) and $FF);
  end;
end;

function FFDecodePcm16(const Data: TBytes; Offset: Integer;
  out Samples: TArray<Integer>): Integer;
var
  I, V: Integer;
begin
  Result := (Length(Data) - Offset) div 2;
  SetLength(Samples, Result);
  for I := 0 to Result - 1 do
  begin
    V := Integer(Data[Offset + I * 2]) or (Integer(Data[Offset + I * 2 + 1]) shl 8);
    if V > 32767 then
      Dec(V, 65536);
    Samples[I] := V;
  end;
end;

end.