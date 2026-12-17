unit Freefall.Privacy;

{ What a client may capture and read: the process binding, the window list,
  the capture plan and one accessibility node, plus the process-probe seam.
  Stage 0 carries the data shapes and the probe; FrameGuard, plan_capture and
  the element-table filter land with the capture/AX stages.
  Mirrors clients/core/src/privacy.rs. }

interface

uses
  System.SysUtils, Freefall.Protocol.Types;

type
  { One app instance. A pid alone can be reused; the start time pins it. }
  TFFTargetBinding = record
    Pid: Cardinal;
    StartTime: UInt64;
  end;

  { A top-level window as the OS lists it, rect in global points. }
  TFFWindowInfo = record
    Owner: TFFTargetBinding;
    Rect: TFFRect4;
    OnScreen: Boolean;
  end;

  { What one frame may show. Region is in global points; when Keep is set
    (Private mode) everything outside those rects is blacked out; Windows
    counts the target's windows in the frame. }
  TFFCapturePlan = record
    Region: TFFRect4;
    HasKeep: Boolean;
    Keep: array of TFFRect4;
    HasWindows: Boolean;
    Windows: Cardinal;
  end;

  { One accessibility node as an OS backend reads it, rect in frame pixels.
    Optional strings are empty when absent; Secure nodes are never listed and
    nothing under them is. Children indirects through a dynamic array, so the
    record does not contain itself by value. }
  TFFAxNode = record
    Role: string;
    Title: string;
    LabelName: string;
    Placeholder: string;
    Id: string;
    Value: string;
    Enabled: Boolean;
    Secure: Boolean;
    HasOwner: Boolean;
    Owner: TFFTargetBinding;
    Rect: TFFInt4;
    Children: array of TFFAxNode;
  end;

  { Answers whether a pid is still the same process. }
  IFFProcessProbe = interface
    ['{5D2F7A91-3C64-4B0E-8A17-9E4C2D6B8F03}']
    function StartTime(APid: Cardinal; out AStartTime: UInt64): Boolean;
  end;

implementation

end.