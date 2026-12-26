unit Freefall.Audio.Playback;

{ Voice downlink playback orchestrator. Headless: it takes the render seam
  (IFFAudioOut from Freefall.Backend), receives every voice_out payload the
  client routed (kind 3, little-endian PCM16 mono at the voice target rate),
  resamples it to the device rate, and writes it to the device; Stop ends
  playback. No Win32 here - the real render device is a later slice, and this
  unit runs on the console harness through fakes. Mirrors the stage 8b
  Freefall.Audio.Capture. }

interface

uses
  System.SysUtils, Freefall.Backend, Freefall.Audio.Resample;

type
  { Plays the brain's voice stream on one device. Start opens the device at
    its rate; Write feeds one wire-rate chunk (resampled inside); Stop ends
    playback. Safely idempotent: a second Stop does nothing. }
  TFFVoicePlayback = class
  private
    FAudioOut: IFFAudioOut;
    FRate: Integer;  { device rate: chunks are resampled to it }
    FRunning: Boolean;
  public
    constructor Create(const AAudioOut: IFFAudioOut; ADeviceRate: Integer);
    { True while playback is live. }
    property Running: Boolean read FRunning;
    { Begin playback at the device rate; False + AErr when the device cannot
      start. }
    function Start(out AErr: string): Boolean;
    { One voice_out payload: little-endian PCM16 mono at FFVoiceTargetRate.
      Resampled to the device rate and written. Dropped before Start and
      after Stop; empty payloads and bad rates never break playback. }
    procedure Write(const APcm: TBytes);
    { Stop playback and release the device. Idempotent: a second call is a
      no-op. Late chunks are dropped before the device stops. }
    procedure Stop;
  end;

implementation

constructor TFFVoicePlayback.Create(const AAudioOut: IFFAudioOut;
  ADeviceRate: Integer);
begin
  inherited Create;
  if not Assigned(AAudioOut) then
    raise Exception.Create('FFVoicePlayback: AAudioOut required');
  FAudioOut := AAudioOut;
  FRate := ADeviceRate;
  FRunning := False;
end;

function TFFVoicePlayback.Start(out AErr: string): Boolean;
begin
  AErr := '';
  if FRunning then
  begin
    AErr := 'voice playback already running';
    Exit(False);
  end;
  Result := FAudioOut.Start(FRate, AErr);
  if Result then
    FRunning := True;
end;

procedure TFFVoicePlayback.Write(const APcm: TBytes);
var
  OutPcm: TBytes;
begin
  { A chunk may arrive after Stop (device still draining); drop it. An empty
    chunk carries no audio, so skip it too rather than write an empty chunk. }
  if (not FRunning) or (Length(APcm) = 0) then
    Exit;
  OutPcm := nil;
  if not FFResamplePcm16LeTo(APcm, FFVoiceTargetRate, FRate, OutPcm) then
    Exit; { bad rate: drop the chunk, keep playback alive }
  FAudioOut.Write(OutPcm);
end;

procedure TFFVoicePlayback.Stop;
begin
  if not FRunning then
    Exit; { idempotent: nothing running, nothing to stop }
  FRunning := False; { late chunks are dropped before the device stops }
  FAudioOut.Stop;
end;

end.