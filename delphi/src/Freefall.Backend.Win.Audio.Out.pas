unit Freefall.Backend.Win.Audio.Out;

{ WASAPI speaker playback: the real IFFAudioOut behind Freefall.Audio.Playback.
  It streams little-endian PCM16 mono from the write queue to the default
  render endpoint.

  The capture sibling (Freefall.Backend.Win.Audio) polls because capture has
  no "device needs data" signal to wait on; render does, so this unit uses the
  documented event-driven path (AUDCLNT_STREAMFLAGS_EVENTCALLBACK +
  SetEventHandle) while keeping the sibling's lifecycle skeleton identical:
  one worker thread owns COM + device + the loop, Ready/FFeed/FFDone events,
  FFComErr verdict text, and the same start/stop budgets. The queue lets the
  pump thread call Write without ever blocking on the device.

  Format mirrors the slice decision: shared mode, PCM 16-bit channel at
  48000 Hz. Write appends; the worker feeds one GetBuffer/ReleaseBuffer pass
  per wake-up (event-driven or a capped 25 ms timeout poll, whichever comes
  first) and drops oldest bytes past a 3 s backlog cap rather than let a
  runaway source grow memory.

  The COM declarations mirror the vtable order verified against the windows
  crate 0.62.2 metadata (same source as the capture sibling): IAudioClient
  Initialize takes StreamFlags second (six parameters); IAudioRenderClient
  exposes only GetBuffer and ReleaseBuffer. The crate shows ReleaseBuffer
  with a second argument the SDK header does not document; it is declared
  here with both and always passes 0, which is correct under either story.

  Lifecycle bounds, same spirit as the capture unit's budgets, plus the GUI
  fact that the client routes voice_out on the pump thread: Start raises the
  device and never joins it again until Stop. }

interface

uses
  Winapi.Windows, Winapi.ActiveX,
  System.SysUtils, System.Classes, System.SyncObjs,
  Freefall.Backend;

const
  { Enumerators and constants the calls pass by value. }
  FFDataFlowRender = 0;        { eRender }
  FFRoleMultimedia = 1;        { eMultimedia endpoint role }
  FFShareModeShared = 0;       { AUDCLNT_SHAREMODE_SHARED }
  FFStreamFlagsEventCallback = $00040000; { AUDCLNT_STREAMFLAGS_EVENTCALLBACK }

  { The render MVP format: mono 16-bit PCM at 48 kHz. The GUI passes this
    same constant to the playback orchestrator so there is one rate. }
  FFPlaybackRate = 48000;
  FFPlaybackChannels = 1;
  FFPlaybackBits = 16;

  { Life cycle bounds, mirroring the capture unit. }
  FFStartTimeoutMs = 5000;
  FFStopTimeoutMs = 5000;
  FFEventWaitMs = 25;          { capped wake so a missed event cannot stall }

  { Backlog cap: at most 3 s of queued audio; beyond it the oldest samples
    are dropped so a demanding source cannot grow memory without bound. }
  FFQueueMaxSeconds = 3;
  FFQueueMaxBytes = FFPlaybackRate * FFPlaybackChannels *
    (FFPlaybackBits div 8) * FFQueueMaxSeconds;

  { E_NOINTERFACE: the render client a GetService must never hand back as nil. }
  FFENoInterface: HResult = HResult($80004002);

  { Class and interface ids, verbatim from the SDK and confirmed in the
    windows 0.62.2 metadata: the MMDeviceEnumerator coclass, the enumerator
    and device interfaces shared with the capture sibling, and the render
    client ids. }
  CLSID_MMDeviceEnumerator: TGUID = '{BCDE0395-E52F-467C-8E3D-C4579291692E}';
  IID_IMMDeviceEnumerator: TGUID = '{A95664D2-9614-4F35-A746-DE8DB63617E6}';
  IID_IMMDevice: TGUID = '{D666063F-1587-4E43-81F1-B948E807363F}';
  IID_IAudioClient: TGUID = '{1CB9AD4C-DBFA-4C32-B178-C2F568A703B2}';
  IID_IAudioRenderClient: TGUID = '{F294ACFC-3146-4483-A7BF-ADDCA7C260E2}';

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

  { IAudioClient, methods up to GetService (the last one used). Slot order
    follows the SDK/crate metadata: Initialize first with StreamFlags as the
    second parameter; every unused slot declared too so indices do not drift. }
  IFFAudioClient = interface(IUnknown)
    ['{1CB9AD4C-DBFA-4C32-B178-C2F568A703B2}']
    function Initialize(AShareMode: Cardinal; AStreamFlags: Cardinal;
      ABufDuration: Cardinal; APeriodicity: Int64;
      const AFormat: TFFWaveFormatEx; ASessionGuid: Pointer): HResult; stdcall;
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

  { IAudioRenderClient: the only two methods after IUnknown. The crate and
    the SDK header disagree on ReleaseBuffer's arity; both parameters are
    declared and the second is always passed 0. }
  IFFAudioRenderClient = interface(IUnknown)
    ['{F294ACFC-3146-4483-A7BF-ADDCA7C260E2}']
    function GetBuffer(ANumFramesRequested: Cardinal;
      out AData: Pointer): HResult; stdcall;
    function ReleaseBuffer(ANumFramesWritten: Cardinal;
      AFlags: Cardinal): HResult; stdcall;
  end;

  { The real speaker backend behind IFFAudioOut. Start brings up the default
    render endpoint on a worker thread in event-driven mode; Write only
    enqueues, so caller threads (the pump/UI thread) never block; Stop alone
    releases everything and is safe before/after Start and more than once. }
  TFFWASAPIAudioOut = class(TInterfacedObject, IFFAudioOut)
  private
    FRate: Integer;            { the rate Start opened the device at }
    FFeed: TEvent;             { set to ask the worker to stop }
    FDone: TEvent;             { set once the worker finished cleanly }
    FErr: string;              { the worker's verdict, read after FReady }
    FLock: TCriticalSection;   { guards the queue fields below }
    FQueue: TBytes;            { queued PCM the worker drains }
    FPos: Integer;             { consumed prefix of FQueue (bytes) }

    procedure FFSetFmt(const ARate: Integer; out AFormat: TFFWaveFormatEx);
    procedure FFCompact;       { drop the consumed prefix of FQueue }
    procedure FFEnqueue(const APcm: TBytes);
    procedure FFTake(const AClient: IFFAudioClient;
      const ARender: IFFAudioRenderClient; ABufferFrames: Cardinal);
    procedure FFRun(const AReady: TEvent);
  public
    constructor Create;
    function Start(ARate: Integer; out AErr: string): Boolean;
    procedure Write(const APcm: TBytes);
    procedure Stop;
    destructor Destroy; override;
  end;

{ Bring up one WASAPI speaker backend. AErr stays empty on success. }
function FFMakeWASAPIAudioOut(out AErr: string): IFFAudioOut;

implementation

constructor TFFWASAPIAudioOut.Create;
begin
  inherited Create;
  FLock := TCriticalSection.Create;
end;

{ "audio: <what>: <win32 text>" for a failed HRESULT, mirroring the capture
  sibling's FFComErr so callers get the same shaped error string. }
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

procedure TFFWASAPIAudioOut.FFSetFmt(const ARate: Integer;
  out AFormat: TFFWaveFormatEx);
begin
  AFormat.wFormatTag := $0001;              { WAVE_FORMAT_PCM }
  AFormat.nChannels := FFPlaybackChannels;
  AFormat.nSamplesPerSec := Cardinal(ARate);
  AFormat.nAvgBytesPerSec := Cardinal(ARate) * FFPlaybackChannels *
    (FFPlaybackBits div 8);
  AFormat.nBlockAlign := FFPlaybackChannels * (FFPlaybackBits div 8);
  AFormat.wBitsPerSample := FFPlaybackBits;
  AFormat.cbSize := 0;
end;

procedure TFFWASAPIAudioOut.FFCompact;
var
  Keep: Integer;
  Buf: TBytes;
begin
  { Called under FLock: drop the consumed prefix so queue memory tracks the
    live backlog, not the bytes ever written. }
  if FPos = 0 then
    Exit;
  Keep := Length(FQueue) - FPos;
  if Keep <= 0 then
  begin
    SetLength(FQueue, 0);
    FPos := 0;
    Exit;
  end;
  SetLength(Buf, Keep);
  Move(FQueue[FPos], Buf[0], Keep * SizeOf(Byte));
  SetLength(FQueue, Keep);
  Move(Buf[0], FQueue[0], Keep * SizeOf(Byte));
  FPos := 0;
end;

procedure TFFWASAPIAudioOut.FFEnqueue(const APcm: TBytes);
var
  Old: Integer;
begin
  if Length(APcm) = 0 then
    Exit;
  FLock.Enter;
  try
    Old := Length(FQueue);
    SetLength(FQueue, Old + Length(APcm));
    Move(APcm[0], FQueue[Old], Length(APcm) * SizeOf(Byte));
    { Overflow guard: beyond the backlog cap, drop the oldest whole samples
      (two bytes each) so the queue stays bounded at any run length. }
    if (Length(FQueue) - FPos) > FFQueueMaxBytes then
    begin
      Old := (Length(FQueue) - FPos - FFQueueMaxBytes) and not 1;
      if Old > 0 then
        Inc(FPos, Old);
    end;
  finally
    FLock.Leave;
  end;
end;

procedure TFFWASAPIAudioOut.FFTake(const AClient: IFFAudioClient;
  const ARender: IFFAudioRenderClient; ABufferFrames: Cardinal);
var
  Hr: HResult;
  Padding: Cardinal;
  Available: Integer;
  Want: Integer;
  Data: Pointer;
begin
  { One pass: how many frames the endpoint can take right now, and one
    GetBuffer/ReleaseBuffer of at most that many. Errors keep FErr intact so
    the loop stops with a verdict. }
  Hr := AClient.GetCurrentPadding(Padding);
  if Failed(Hr) then
  begin
    FErr := FFComErr('render padding', Hr);
    Exit;
  end;
  if Padding >= ABufferFrames then
    Exit; { endpoint full; wait for the next signal }
  Available := Integer(ABufferFrames - Padding);

  FLock.Enter;
  try
    Want := (Length(FQueue) - FPos) div 2;
    if Want > Available then
      Want := Available;
    if Want = 0 then
      Exit; { nothing queued; the endpoint keeps its silence }

    Hr := ARender.GetBuffer(Cardinal(Want), Data);
    if Failed(Hr) then
    begin
      FErr := FFComErr('render buffer', Hr);
      Exit;
    end;
    Move(FQueue[FPos], Data^, Want * 2 * SizeOf(Byte));
    Hr := ARender.ReleaseBuffer(Cardinal(Want), 0);
    if Failed(Hr) then
    begin
      FErr := FFComErr('render release', Hr);
      Exit;
    end;
    Inc(FPos, Want * 2);
    FFCompact;
  finally
    FLock.Leave;
  end;
end;

procedure TFFWASAPIAudioOut.FFRun(const AReady: TEvent);
var
  Hr: HResult;
  Step: string;
  Enumerator: IFFMMDeviceEnumerator;
  Device: IMMDeviceRoot;
  Client: IFFAudioClient;
  Render: IFFAudioRenderClient;
  Svc: IUnknown;
  WFmt: TFFWaveFormatEx;
  BuffFrames: Cardinal;
  AudioEvent: THandle;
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
    AudioEvent := CreateEvent(nil, False, False, nil);  { auto-reset }
    if AudioEvent = 0 then
      FErr := 'audio: render event: CreateEvent failed'
    else
    begin
      Step := 'enumerator';
      Hr := CoCreateInstance(CLSID_MMDeviceEnumerator, nil,
        CLSCTX_INPROC_SERVER, IID_IMMDeviceEnumerator, Enumerator);
      if Succeeded(Hr) and (Enumerator <> nil) then
      begin
        Step := 'default render endpoint';
        Hr := Enumerator.GetDefaultAudioEndpoint(FFDataFlowRender,
          FFRoleMultimedia, Device);
        if Succeeded(Hr) and (Device <> nil) then
        begin
          Step := 'audio client';
          Hr := Device.Activate(IID_IAudioClient, CLSCTX_INPROC_SERVER, nil,
            Client);
          if Succeeded(Hr) and (Client <> nil) then
          begin
            Step := 'client init';
            FFSetFmt(FRate, WFmt);
            Hr := Client.Initialize(FFShareModeShared, FFStreamFlagsEventCallback,
              0, 0, WFmt, nil);
            if Succeeded(Hr) then
            begin
              Step := 'render client';
              Hr := Client.GetService(IID_IAudioRenderClient, Svc);
              if Succeeded(Hr) and (Svc = nil) then
                Hr := FFENoInterface;
              if Succeeded(Hr) then
              begin
                Step := 'event handle';
                Hr := Client.SetEventHandle(AudioEvent);
                if Succeeded(Hr) then
                begin
                  Step := 'client start';
                  Hr := Client.Start;
                end;
              end;
            end;
          end;
        end;
      end;
      if Failed(Hr) then
      begin
        if FErr = '' then
          FErr := FFComErr(Step, Hr);
      end
      else
      begin
        AReady.SetEvent;   { the device is up; the verdict lives in FErr }
        Step := 'stream size';
        Hr := Client.GetBufferSize(BuffFrames);
        if Succeeded(Hr) then
        begin
          repeat
            if FFeed.WaitFor(0) = wrSignaled then
              Break;   { stop requested }
            if WaitForSingleObject(AudioEvent, FFEventWaitMs) = WAIT_OBJECT_0 then
              FFTake(Client, Render, BuffFrames);
            if FErr <> '' then
              Break;
          until False;
          Step := 'client stop';
          Client.Stop;   { stopping a half-open render may fail; ignore }
        end
        else
          FErr := FFComErr(Step, Hr);
      end;
      CloseHandle(AudioEvent);   { closed on every path after creation }
    end;
    CoUninitialize;
  end;
  AReady.SetEvent;
  FDone.SetEvent;
end;

function TFFWASAPIAudioOut.Start(ARate: Integer; out AErr: string): Boolean;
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
  if ARate <= 0 then
  begin
    AErr := 'audio: rate must be positive';
    Exit;
  end;
  FRate := ARate;
  FErr := '';   { stale verdict from a previous run must not block this one }
  FLock.Enter;
  try
    SetLength(FQueue, 0);
    FPos := 0;
  finally
    FLock.Leave;
  end;
  { Manual-reset, starts unset: the worker signals once it is verdict-ready. }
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
      { The worker never reported. Ask it to stop; if it will not answer at
        all, keep the events alive rather than free them under a thread that
        may still touch them. }
      FFeed.SetEvent;
      if FDone.WaitFor(FFStopTimeoutMs) = wrSignaled then
        AErr := 'audio: render thread did not start'
      else
      begin
        Abandoned := True;
        AErr := 'audio: render thread did not start';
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
end;

procedure TFFWASAPIAudioOut.Write(const APcm: TBytes);
begin
  if FFeed = nil then
    Exit;   { not running: drop the chunk rather than leak it }
  FFEnqueue(APcm);
end;

procedure TFFWASAPIAudioOut.Stop;
begin
  if FFeed = nil then
    Exit;
  FFeed.SetEvent;
  if FDone.WaitFor(FFStopTimeoutMs) <> wrSignaled then
    Exit;   { worker wedged; leave the events alone rather than free under it }
  FLock.Enter;
  try
    SetLength(FQueue, 0);
    FPos := 0;
  finally
    FLock.Leave;
  end;
  FFeed.Free;
  FFeed := nil;
  FDone.Free;
  FDone := nil;
end;

destructor TFFWASAPIAudioOut.Destroy;
begin
  Stop;
  FLock.Free;
  inherited;
end;

function FFMakeWASAPIAudioOut(out AErr: string): IFFAudioOut;
begin
  AErr := '';
  Result := TFFWASAPIAudioOut.Create;
end;

end.