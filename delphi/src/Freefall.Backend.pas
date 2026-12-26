unit Freefall.Backend;

{ The OS seams. Each client implements these for its platform; Backend.Fakes
  implements them for tests on any OS. The session holds a TFFBackends and
  never touches Win32 directly, so every decision is testable headless.
  Mirrors clients/core/src/backend.rs. }

interface

uses
  System.SysUtils, Freefall.Protocol.Types, Freefall.Privacy, Freefall.Plan;

type
  { One encoded frame. Owner is set for a Private-mode frame built only from
    that process's windows, nil for full screen. }
  TFFFrame = record
    Jpeg: TBytes;
    Width: Cardinal;
    Height: Cardinal;
    HasOwner: Boolean;
    Owner: TFFTargetBinding;
  end;

  { An accessibility action: press, focus, or insert text. }
  TFFAxActionKind = (aakPress, aakFocus, aakInsert);

  TFFAxAction = record
    Kind: TFFAxActionKind;
    Text: string;
  end;

  { Screen capture: display layout, window list, and grabbing a frame. }
  IFFCapture = interface
    ['{A4C8E1F3-7B29-4D56-9E31-8F0A2C6D4B78}']
    { Re-read the display layout before bounds are used (no-op when the
      backend already reads live coordinates). }
    procedure Refresh;
    function Displays: TArray<TFFDisplayInfo>;
    { [x,y,w,h] of a display in global points; False when unknown. }
    function DisplayBounds(ADisplay: Cardinal; out ARect: TFFRect4): Boolean;
    { Top-level windows with their owning process (for Private mode). }
    function Windows: TArray<TFFWindowInfo>;
    { Capture what APlan allows; False + AErr when it cannot. }
    function Grab(ADisplay: Cardinal; const APlan: TFFCapturePlan;
      out AFrame: TFFFrame; out AErr: string): Boolean;
  end;

  { Accessibility reads and actions, always limited to the bound target. }
  IFFAccessibility = interface
    ['{B7D3F2A8-4E61-4C39-A825-1D9E7B3C5A64}']
    { The bound target's tree; rects in pixels of the frame that shows
      ARegion at AFrame size. Reads only that process. }
    function Tree(ATarget: TFFTargetBinding; const ARegion: TFFRect4;
      const AFrame: TFFUInt2; out ANodes: TArray<TFFAxNode>;
      out AErr: string): Boolean;
    { Act on an element without the pointer; AVia is the observed.via value
      (ax-press / ax-focus / ax-insert / ax-value). }
    function Act(ATarget: TFFTargetBinding; const AElement: TFFAxElement;
      const AAction: TFFAxAction; out AVia: string; out AErr: string): Boolean;
  end;

  { Posting input events. Background mode delivers to the target only; drive
    mode posts system input. }
  IFFInput = interface
    ['{C9E4A6B2-8F37-4A15-B693-2E7D8C1A9F45}']
    { input_backend in session.create. }
    function Name: string;
    { Post events; AVia is the observed.via value. AHasTarget/ATarget bind
      the events to one app instance in background mode. }
    function Post(const AEvents: TArray<TFFPlannedEvent>; AMode: TFFMode;
      AHasTarget: Boolean; const ATarget: TFFTargetBinding; out AVia: string;
      out AErr: string): Boolean;
    { Keys and buttons the agent holds down now. }
    function HeldNames: TFFStringArray;
    { Let go of everything; returns what was released. }
    function ReleaseAll(out AReleased: TFFStringArray; out AErr: string): Boolean;
    { Let go as a stop does (a held button goes back where it went down). }
    function LetGo(out AReleased: TFFStringArray; out AErr: string): Boolean;
  end;

  { One chunk of microphone audio: little-endian PCM16 mono at ARate Hz. }
  TFFAudioChunk = record
    Rate: Integer;
    Pcm: TBytes;
  end;

  TFFAudioChunkHook = reference to procedure(const AChunk: TFFAudioChunk);

  { Microphone capture for the voice uplink (push-to-talk). Chunks stream to
    the hook until Stop; the client resamples each one to the voice target
    rate before sending it. The real device is a later slice; fakes stand in
    for it here. }
  IFFAudioIn = interface
    ['{9C1D4E7B-5A28-4F31-B6E0-7D8C2A9F41B3}']
    { Begin streaming; chunks flow to AHook at the device rate until Stop.
      False + AErr when the device cannot start. }
    function Start(const AHook: TFFAudioChunkHook; out AErr: string): Boolean;
    { Stop streaming and release the device; safe when not running. }
    procedure Stop;
  end;

  { Speaker playback for the voice downlink (stage 8c). The client routes every
    voice_out payload (kind 3) to the playback orchestrator, which resamples it
    to the device rate and writes the chunks here. The real render device
    (WASAPI render / SAPI) is a later slice; fakes stand in for it here. }
  IFFAudioOut = interface
    ['{6D4F8A2B-9E31-4C57-B0A8-2F1D6C9E4B73}']
    { Open the device at ARate Hz little-endian PCM16 mono; chunks written
      afterwards play at that rate. False + AErr when the device cannot start. }
    function Start(ARate: Integer; out AErr: string): Boolean;
    { Play one chunk of little-endian PCM16 mono at the started rate. }
    procedure Write(const APcm: TBytes);
    { Stop playback and release the device; safe when not running. }
    procedure Stop;
  end;

  { Every OS seam a client needs, so the session is OS-neutral. }
  TFFBackends = record
    Capture: IFFCapture;
    Ax: IFFAccessibility;
    Input: IFFInput;
    Probe: IFFProcessProbe;
  end;

implementation

end.