unit Freefall.Backend.Win.Audio;

{ WASAPI microphone capture: the real IFFAudioIn behind Freefall.Audio.Capture.
  The orchestrator keeps resampling, rate checks and drop rules; this unit only
  streams PCM16 mono from the default capture endpoint.

  MVP shape (per the slice decision): request mono PCM 16-bit @ 48000 Hz in
  shared mode, poll GetBuffer on a worker thread, and report every packet as
  one TFFAudioChunk with Rate = 48000. The orchestrator resamples 48k -> the
  voice target rate downstream, so nothing else happens here.

  The COM declarations mirror the vtable order of the Windows SDK headers
  (verified against the windows crate 0.62.2 metadata, same as the Ax unit):
  every method up to the last one used is declared, unused slots included, or
  the slot indices drift and the calls land on the wrong pointers. GetService
  sits LAST in IAudioClient (not first as some SDK copies claim); it is used
  to reach IAudioCaptureClient. }

interface

uses
  Winapi.Windows, Winapi.ActiveX,
  System.SysUtils, System.Classes, System.SyncObjs,
  Freefall.Backend;

const
  { Enumerators and constants the calls pass by value. }
  FFDataFlowCapture = 1;       { eCapture }
  FFRoleMultimedia = 1;        { eMultimedia endpoint role }
  FFShareModeShared = 0;       { AUDCLNT_SHAREMODE_SHARED }
  FFStreamFlagsNone = 0;       { no AUDCLNT_STREAMFLAGS_* set }

  { The capture MVP format: mono 16-bit PCM at 48 kHz. Every chunk claims
    FFCaptureRate so the resampler has one known source rate. }
  FFCaptureRate = 48000;
  FFCaptureChannels = 1;
  FFCaptureBits = 16;

  { Life cycle bounds, same spirit as the Hooks unit's start/stop budgets. }
  FFStartTimeoutMs = 5000;
  FFStopTimeoutMs = 5000;
  FFIdlePollMs = 25;           { how long one idle GetBuffer wait lasts }

  { E_NOINTERFACE: the capture client a GetService must never hand back as nil. }
  FFENoInterface: HResult = HResult($80004002);

  { Class and interface ids, verbatim from the SDK and confirmed in the
    windows 0.62.2 metadata: the MMDeviceEnumerator coclass plus the four
    interfaces this unit drives. }
  CLSID_MMDeviceEnumerator: TGUID = '{BCDE0395-E52F-467C-8E3D-C4579291692E}';
  IID_IMMDeviceEnumerator: TGUID = '{A95664D2-9614-4F35-A746-DE8DB63617E6}';
  IID_IMMDevice: TGUID = '{D666063F-1587-4E43-81F1-B948E807363F}';
  IID_IAudioClient: TGUID = '{1CB9AD4C-DBFA-4C32-B178-C2F568A703B2}';
  IID_IAudioCaptureClient: TGUID = '{C8ADBD64-E71E-48A0-A4DE-185C395CD317}';

type
  { WAVEFORMATEX layout, mirrored here because the RTL Winapi units do not
    carry it; field offsets verified against the windows crate metadata. }
  TFFWaveFormatEx = record
    wFormatTag: Word;         { WAVE_FORMAT_PCM }
    nChannels: Word;
    nSamplesPerSec: Cardinal;
    nAvgBytesPerSec: Cardinal;
    nBlockAlign: Word;
    wBitsPerSample: Word;
    cbSize: Word;             { 0: no extension block }
  end;

  { IAudioClient, methods up to GetService (the last one used): Initialize,
    through Start/Stop, then GetService for the capture client. Slot order is
    the SDK order, every unused slot declared too. Initialize takes StreamFlags
    as its second parameter (audclnt.h and the windows crate 0.62.2 agree; the
    original declaration here omitted it, which shifted every Win64 argument).}
  IFFAudioClient = interface(IUnknown)
    ['{1CB9AD4C-DBFA-4C32-B178-C2F568A703B2}']
    function Initialize(AShareMode: Cardinal; AStreamFlags: Cardinal;
      ABufferDuration: Cardinal; APeriodicity: Int64;
      const AFormat: TFFWaveFormatEx; ASessionGuid: Pointer): HResult;
      stdcall;
    function GetBufferSize(out ANumFrames: Cardinal): HResult; stdcall;
    function GetStreamLatency(out ALatency: Int64): HResult; stdcall;
    function GetCurrentPadding(out APadding: Cardinal): HResult; stdcall;
    function IsFormatSupported(AShareMode: Cardinal;
      const AFormat: TFFWaveFormatEx;
      out AClosestMatch: Pointer): HResult; stdcall;
    function GetMixFormat(out AFormat: Pointer): HResult; stdcall;
    function GetDevicePeriod(out ADefaultPeriod: Int64;
      out AMinimumPeriod: Int64): HResult; stdcall;
    function Start: HResult; stdcall;
    function Stop: HResult; stdcall;
    function Reset: HResult; stdcall;
    function SetEventHandle(AHandle: THandle): HResult; stdcall;
    function GetService(const AIID: TGUID; out AService: IUnknown): HResult;
      stdcall;
  end;

  { IMMDevice: only Activate is used; OpenPropertyStore/GetId/GetState come
    after it and stay undeclared. }
  IMMDeviceRoot = interface(IUnknown)
    ['{D666063F-1587-4E43-81F1-B948E807363F}']
    function Activate(const AIID: TGUID; AClsCtx: Cardinal;
      AActivationParams: Pointer; out AClient: IFFAudioClient): HResult;
      stdcall;
  end;

  { IMMDeviceEnumerator: EnumAudioEndpoints is declared for the slot count;
    GetDefaultAudioEndpoint is the one that runs. }
  IFFMMDeviceEnumerator = interface(IUnknown)
    ['{A95664D2-9614-4F35-A746-DE8DB63617E6}']
    function EnumAudioEndpoints(ADataFlow: Cardinal; AStateMask: Cardinal;
      out ADevices: Pointer): HResult; stdcall;
    function GetDefaultAudioEndpoint(ADataFlow: Cardinal; ARole: Cardinal;
      out ADevice: IMMDeviceRoot): HResult; stdcall;
  end;

  { IAudioCaptureClient: all three methods run; no slots follow GetNextPacketSize. }
  IFFAudioCaptureClient = interface(IUnknown)
    ['{C8ADBD64-E71E-48A0-A4DE-185C395CD317}']
    function GetBuffer(out AData: Pointer; out ANumFrames: Cardinal;
      out AFlags: Cardinal; ADevicePos: PInt64; AQpcPos: PInt64): HResult;
      stdcall;
    function ReleaseBuffer(ANumFramesRead: Cardinal): HResult; stdcall;
    function GetNextPacketSize(out ANumFrames: Cardinal): HResult; stdcall;
  end;

  { The real microphone backend behind IFFAudioIn. Start brings up the
    default capture endpoint on a worker thread and streams chunks to the hook
    from that thread; Stop alone releases everything, and is safe to call
    before/after Start and more than once. }
  TFFWASAPIAudioIn = class(TInterfacedObject, IFFAudioIn)
  private
    FHook: TFFAudioChunkHook;   { kept alive for the thread's whole run }
    FFeed: TEvent;              { set to ask the thread to stop }
    FDone: TEvent;              { set once the thread finished cleanly }
    FErr: string;               { the thread's verdict, read after FReady }

    procedure FFSetFmt(out AFormat: TFFWaveFormatEx);
    procedure FFDrain(const ACapture: IFFAudioCaptureClient);
    procedure FFRun(const AReady: TEvent);
  public
    function Start(const AHook: TFFAudioChunkHook; out AErr: string): Boolean;
    procedure Stop;
    destructor Destroy; override;
  end;

{ Bring up one WASAPI microphone backend. AErr stays empty on success. }
function FFMakeWASAPIAudioIn(out AErr: string): IFFAudioIn;

implementation

{ "audio: <what>: <win32 text>" for a failed HRESULT, mirroring the Ax unit's
  FFComErr so the caller gets the same shaped error string. }
function FFComErr(const AWhat: string; AHR: HResult): string;
var
  Buf: array[0..255] of WideChar;
  Len: DWORD;
begin
  Result := 'audio: ' + AWhat + ': ';
  Len := FormatMessage(FORMAT_MESSAGE_FROM_SYSTEM or FORMAT_MESSAGE_IGNORE_INSERTS,
    nil, AHR and $FFFF, LANG_NEUTRAL, @Buf, Length(Buf), nil);
  if Len = 0 then
    Result := Result + 'HRESULT ' + IntToHex(Cardinal(AHR), 8)
  else
    Result := Result + Trim(string(PWideChar(@Buf)));
end;

procedure TFFWASAPIAudioIn.FFSetFmt(out AFormat: TFFWaveFormatEx);
begin
  AFormat.wFormatTag := $0001;              { WAVE_FORMAT_PCM }
  AFormat.nChannels := FFCaptureChannels;
  AFormat.nSamplesPerSec := FFCaptureRate;
  AFormat.nAvgBytesPerSec := FFCaptureRate * FFCaptureChannels *
    (FFCaptureBits div 8);
  AFormat.nBlockAlign := FFCaptureChannels * (FFCaptureBits div 8);
  AFormat.wBitsPerSample := FFCaptureBits;
  AFormat.cbSize := 0;
end;

procedure TFFWASAPIAudioIn.FFDrain(const ACapture: IFFAudioCaptureClient);
var
  Hr: HResult;
  Data: Pointer;
  Frames: Cardinal;
  Flags: Cardinal;
  Bytes: TBytes;
  Chunk: TFFAudioChunk;
begin
  while FFeed.WaitFor(FFIdlePollMs) <> wrSignaled do
  begin
    Hr := ACapture.GetBuffer(Data, Frames, Flags, nil, nil);
    if Failed(Hr) then
    begin
      FErr := FFComErr('capture buffer', Hr);
      Exit;
    end;
    if Frames > 0 then
    begin
      SetLength(Bytes, Frames * 2);
      Move(Data^, Bytes[0], Length(Bytes));
      Hr := ACapture.ReleaseBuffer(Frames);
      if Failed(Hr) then
      begin
        FErr := FFComErr('capture release', Hr);
        Exit;
      end;
      Chunk.Rate := FFCaptureRate;
      Chunk.Pcm := Bytes;
      try
        FHook(Chunk);
      except
        on E: Exception do
        begin
          FErr := 'audio: sink: ' + E.Message;
          Exit;
        end;
      end;
    end;
  end;
end;

procedure TFFWASAPIAudioIn.FFRun(const AReady: TEvent);
var
  Hr: HResult;
  Step: string;
  Enumerator: IFFMMDeviceEnumerator;
  Device: IMMDeviceRoot;
  Client: IFFAudioClient;
  Capture: IFFAudioCaptureClient;
  Svc: IUnknown;
  WFmt: TFFWaveFormatEx;
begin
  Hr := CoInitialize(nil);
  Step := 'com init';
  if Failed(Hr) then
  begin
    if FErr = '' then
      FErr := FFComErr(Step, Hr);
  end
  else
  begin
    Step := 'enumerator';
    Hr := CoCreateInstance(CLSID_MMDeviceEnumerator, nil,
      CLSCTX_INPROC_SERVER, IID_IMMDeviceEnumerator, Enumerator);
    if Succeeded(Hr) and (Enumerator <> nil) then
    begin
      Step := 'default capture endpoint';
      Hr := Enumerator.GetDefaultAudioEndpoint(FFDataFlowCapture,
        FFRoleMultimedia, Device);
      if Succeeded(Hr) and (Device <> nil) then
      begin
        Step := 'audio client';
        Hr := Device.Activate(IID_IAudioClient, CLSCTX_INPROC_SERVER, nil,
          Client);
        if Succeeded(Hr) and (Client <> nil) then
        begin
          Step := 'client start';
          FFSetFmt(WFmt);
          Hr := Client.Initialize(FFShareModeShared, FFStreamFlagsNone, 0, 0,
            WFmt, nil);
          if Succeeded(Hr) then
            Hr := Client.Start;
          if Succeeded(Hr) then
          begin
            Step := 'capture client';
            Hr := Client.GetService(IID_IAudioCaptureClient, Svc);
            if Succeeded(Hr) and (Svc = nil) then
              Hr := FFENoInterface;
            if Succeeded(Hr) then
            begin
              AReady.SetEvent;
              Capture := Svc as IFFAudioCaptureClient;
              FFDrain(Capture);
              Hr := Client.Stop;   { stopping a half-open capture may fail }
            end;
          end;
        end;
      end;
    end;
    if Failed(Hr) and (FErr = '') then
      FErr := FFComErr(Step, Hr);
    CoUninitialize;
  end;
  AReady.SetEvent;
  FDone.SetEvent;
end;

function TFFWASAPIAudioIn.Start(const AHook: TFFAudioChunkHook;
  out AErr: string): Boolean;
var
  Ready: TEvent;
  Thread: TThread;
  Abandoned: Boolean;
begin
  AErr := '';
  Result := False;
  Abandoned := False;
  if FFeed <> nil then
  begin
    AErr := 'audio: already started';
    Exit;
  end;
  FHook := AHook;
  FErr := '';   { stale verdict from a previous run must not block this one }
  { Manual-reset, starts unset: the thread signals once it is verdict-ready. }
  FFeed := TEvent.Create(nil, False, False, '');
  FDone := TEvent.Create(nil, False, False, '');
  Ready := TEvent.Create(nil, False, False, '');
  try
    Thread := TThread.CreateAnonymousThread(
      procedure
      begin
        FFRun(Ready);
      end);
    Thread.Start;
    if Ready.WaitFor(FFStartTimeoutMs) = wrSignaled then
    begin
      if FErr = '' then
        Result := True
      else
        AErr := FErr;
    end
    else
    begin
      { The thread never reported. Ask it to stop; if it will not answer at
        all, keep the events alive rather than free them under a thread that
        may still touch them. }
      FFeed.SetEvent;
      if FDone.WaitFor(FFStopTimeoutMs) = wrSignaled then
        AErr := 'audio: capture thread did not start'
      else
      begin
        Abandoned := True;
        AErr := 'audio: capture thread did not start';
      end;
    end;
  finally
    if not Abandoned then
    begin
      Ready.Free;
      Ready := nil;
    end;
  end;
  if Result then
    Exit(True);
  { Not started (or start failed): retire the events so Stop/Destroy stay clean. }
  FFeed.Free;
  FFeed := nil;
  FDone.Free;
  FDone := nil;
  FHook := nil;
end;

procedure TFFWASAPIAudioIn.Stop;
begin
  if FFeed = nil then
    Exit;
  FFeed.SetEvent;
  if FDone.WaitFor(FFStopTimeoutMs) <> wrSignaled then
    Exit;   { thread wedged; leave the totals alone rather than free under it }
  FFeed.Free;
  FFeed := nil;
  FDone.Free;
  FDone := nil;
  FHook := nil;
end;

destructor TFFWASAPIAudioIn.Destroy;
begin
  Stop;
  inherited;
end;

function FFMakeWASAPIAudioIn(out AErr: string): IFFAudioIn;
begin
  AErr := '';
  Result := TFFWASAPIAudioIn.Create;
end;

end.
