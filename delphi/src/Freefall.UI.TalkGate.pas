unit Freefall.UI.TalkGate;

{ The push-to-talk combo state machine, pure: tracks which of the Ctrl and
  Space keys are physically down and reports the moment the combo breaks.
  The start of an utterance is owned by RegisterHotKey (WM_HOTKEY on the
  form); this gate only decides when it ends - the first release of Ctrl or
  Space while both were down. No Win32, no VCL: fully headless-testable.
  The low-level keyboard hook feeds it raw key events (PopoverForm). }

interface

const
  { Virtual-key codes the gate reacts to; the same values Winapi.Windows
    carries (VK_SPACE, VK_CONTROL, VK_LCONTROL, VK_RCONTROL). Mirrored here so
    the unit stays dependency-free. }
  FFTG_KEY_SPACE = $20;
  FFTG_KEY_CTRL = $11;
  FFTG_KEY_CTRL_L = $A2;
  FFTG_KEY_CTRL_R = $A3;

type
  TFFTalkGate = record
    FSpaceDown: Boolean;
    FCtrlLDown: Boolean;
    FCtrlRDown: Boolean;
    { True while the full combo (Space and at least one Ctrl) is down. }
    function ComboDown: Boolean;
    { Forget every held key. }
    procedure Reset;
    { Feed one key event (ADown: key-down or key-up). Returns True exactly
      once per combo break: the combo was fully down before the event and is
      not after it. Keys outside the combo never change state and never end
      the talk - typing a plain Space anywhere is safe. }
    function Feed(AKey: Cardinal; ADown: Boolean): Boolean;
  end;

implementation

function TFFTalkGate.ComboDown: Boolean;
begin
  Result := FSpaceDown and (FCtrlLDown or FCtrlRDown);
end;

procedure TFFTalkGate.Reset;
begin
  FSpaceDown := False;
  FCtrlLDown := False;
  FCtrlRDown := False;
end;

function TFFTalkGate.Feed(AKey: Cardinal; ADown: Boolean): Boolean;
var
  WasDown: Boolean;
begin
  WasDown := ComboDown;
  case AKey of
    FFTG_KEY_SPACE:
      FSpaceDown := ADown;
    FFTG_KEY_CTRL, FFTG_KEY_CTRL_L:
      FCtrlLDown := ADown;
    FFTG_KEY_CTRL_R:
      FCtrlRDown := ADown;
  else
    Exit(False);
  end;
  Result := WasDown and not ComboDown;
end;

end.