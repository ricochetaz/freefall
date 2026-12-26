unit Freefall.Audio.Resample;

{ Stage 8b core: pure PCM16 mono resampling for the voice path. No Win32, no
  WinAPI - fully headless and unit-testable. The WASAPI capture (8b) feeds
  its captured frames here before handing them to SendAudio; the playback path
  (8c) resamples each voice_out frame to the device rate with
  FFResamplePcm16LeTo. Linear interpolation is the MVP; resampler-grade
  antialiasing (soxr and friends) is deliberately out of scope. }

interface

uses
  System.SysUtils;

const
  { Target sample rate for the voice uplink/downlink (PCM16 mono). }
  FFVoiceTargetRate = 24000;

{ Resample a mono PCM16 sample stream from ASrcRate to ADstRate by linear
  interpolation. Samples are Int16-range integers. Returns False when either
  rate is non-positive. An empty input yields an empty output. When the rates
  are equal the samples pass through unchanged. Duration is preserved, so the
  output length is round(inCount * ADstRate / ASrcRate). }
function FFResamplePcm16(const ASrc: array of Integer; ASrcRate: Integer;
  ADstRate: Integer; out ADst: TArray<Integer>): Boolean;

{ Byte-level convenience for the wire path: decode little-endian PCM16,
  resample to FFVoiceTargetRate, re-encode little-endian PCM16. Returns False
  on a non-positive source rate; an empty buffer yields an empty buffer. }
function FFResamplePcm16Le(const ASrc: TBytes; ASrcRate: Integer;
  out ADst: TBytes): Boolean;

{ Like FFResamplePcm16Le but resamples to an arbitrary destination rate
  instead of FFVoiceTargetRate. Playback uses it to fit the render device. }
function FFResamplePcm16LeTo(const ASrc: TBytes; ASrcRate: Integer;
  ADstRate: Integer; out ADst: TBytes): Boolean;

implementation

uses
  Freefall.Protocol.Media;

function FFResamplePcm16(const ASrc: array of Integer; ASrcRate: Integer;
  ADstRate: Integer; out ADst: TArray<Integer>): Boolean;
var
  N, M, I, Base: Integer;
  Pos, Frac, V: Double;
begin
  ADst := nil;
  if (ASrcRate <= 0) or (ADstRate <= 0) then
    Exit(False);
  N := Length(ASrc);
  if N = 0 then
  begin
    SetLength(ADst, 0);
    Exit(True);
  end;
  if ASrcRate = ADstRate then
  begin
    SetLength(ADst, N);
    Move(ASrc[0], ADst[0], N * SizeOf(Integer));
    Exit(True);
  end;
  { Preserve duration: outCount = round(inCount * dstRate / srcRate). }
  M := Round((Double(N) * Double(ADstRate)) / Double(ASrcRate));
  if M < 0 then
    M := 0;
  SetLength(ADst, M);
  for I := 0 to M - 1 do
  begin
    Pos := (Double(I) * Double(ASrcRate)) / Double(ADstRate);
    Base := Trunc(Pos);
    if Base >= N - 1 then
    begin
      { Past the last source sample: hold the final value. }
      ADst[I] := ASrc[N - 1];
      Continue;
    end;
    Frac := Pos - Base;
    V := ASrc[Base] + Frac * (ASrc[Base + 1] - ASrc[Base]);
    if V > 32767 then
      V := 32767;
    if V < -32768 then
      V := -32768;
    ADst[I] := Round(V);
  end;
  Result := True;
end;

function FFResamplePcm16LeTo(const ASrc: TBytes; ASrcRate: Integer;
  ADstRate: Integer; out ADst: TBytes): Boolean;
var
  InSamples: TArray<Integer>;
  OutSamples: TArray<Integer>;
begin
  ADst := nil;
  InSamples := nil;
  OutSamples := nil;
  FFDecodePcm16(ASrc, 0, InSamples);
  if not FFResamplePcm16(InSamples, ASrcRate, ADstRate, OutSamples) then
    Exit(False);
  ADst := FFEncodePcm16(OutSamples);
  Result := True;
end;

function FFResamplePcm16Le(const ASrc: TBytes; ASrcRate: Integer;
  out ADst: TBytes): Boolean;
begin
  Result := FFResamplePcm16LeTo(ASrc, ASrcRate, FFVoiceTargetRate, ADst);
end;

end.