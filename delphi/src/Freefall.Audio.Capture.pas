unit Freefall.Audio.Capture;

{ Push-to-talk voice uplink orchestrator. Headless: it takes the mic seam
  (IFFAudioIn from Freefall.Backend) and the client's two send hooks, resamples
  every chunk to the voice target rate, feeds it on, and closes the utterance
  on stop. No Win32 here - the real WASAPI device is a later slice, and this
  unit runs on the console harness through fakes. Mirrors stage 8b. }

interface

uses
  System.SysUtils, Freefall.Backend, Freefall.Audio.Resample;

type
  { The client's audio uplink hooks: one resampled audio frame (kind 2), and
    one utterance close (input.audio.end). They mirror TFFClient.SendAudio /
    TFFClient.SendAudioEnd parameter-wise so the orchestrator never sees the
    client; Delphi 11 anonymous methods cannot return a value, and the
    orchestrator never reads one, so both hooks are procedures - the send
    sites drop the client's Boolean verdict and keep its error text. }
  TFFVoiceSendAudio = reference to procedure(const APcm: TBytes;
    out AErr: string);
  TFFVoiceSendEnd = reference to procedure(out AErr: string);

  { Captures while the caller holds the talk key. Start begins streaming;
    Stop ends the device and closes the utterance exactly once. Safely
    idempotent: a second Stop does nothing. }
  TFFVoiceCapture = class
  private
    FAudioIn: IFFAudioIn;
    FSendAudio: TFFVoiceSendAudio;
    FSendEnd: TFFVoiceSendEnd;
    FRunning: Boolean;
    procedure HandleChunk(const AChunk: TFFAudioChunk);
  public
    constructor Create(const AAudioIn: IFFAudioIn;
      const ASendAudio: TFFVoiceSendAudio; const ASendEnd: TFFVoiceSendEnd);
    { True while a capture is live. }
    property Running: Boolean read FRunning;
    { Begin streaming; False + AErr when the device cannot start. }
    function Start(out AErr: string): Boolean;
    { Stop the device and close the utterance. Idempotent: a second call is
      a no-op. AErr carries the close failure; the device stops either way. }
    procedure Stop(out AErr: string);
  end;

implementation

constructor TFFVoiceCapture.Create(const AAudioIn: IFFAudioIn;
  const ASendAudio: TFFVoiceSendAudio; const ASendEnd: TFFVoiceSendEnd);
begin
  inherited Create;
  if not Assigned(AAudioIn) then
    raise Exception.Create('FFVoiceCapture: AAudioIn required');
  FAudioIn := AAudioIn;
  FSendAudio := ASendAudio;
  FSendEnd := ASendEnd;
  FRunning := False;
end;

procedure TFFVoiceCapture.HandleChunk(const AChunk: TFFAudioChunk);
var
  OutPcm: TBytes;
  Err: string;
begin
  { A chunk may arrive after Stop (device still draining); drop it. An empty
    chunk carries no audio, so skip it too rather than send an empty frame. }
  if (not FRunning) or (Length(AChunk.Pcm) = 0) then
    Exit;
  OutPcm := nil;
  if not FFResamplePcm16Le(AChunk.Pcm, AChunk.Rate, OutPcm) then
    Exit; { bad rate: drop the chunk, keep the stream alive }
  FSendAudio(OutPcm, Err);
end;

function TFFVoiceCapture.Start(out AErr: string): Boolean;
begin
  AErr := '';
  if FRunning then
  begin
    AErr := 'voice capture already running';
    Exit(False);
  end;
  Result := FAudioIn.Start(
    procedure(const AChunk: TFFAudioChunk)
    begin
      HandleChunk(AChunk);
    end, AErr);
  if Result then
    FRunning := True;
end;

procedure TFFVoiceCapture.Stop(out AErr: string);
begin
  AErr := '';
  if not FRunning then
    Exit; { idempotent: nothing running, nothing to close }
  FRunning := False; { late chunks are dropped before the device stops }
  FAudioIn.Stop;
  FSendEnd(AErr);
end;

end.