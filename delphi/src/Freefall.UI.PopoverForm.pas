unit Freefall.UI.PopoverForm;

{ The tray popover form (stage 6 GUI slice). It arranges what the pure ports
  already produce - it owns no logic of its own:

    Freefall.UI.Settings   persisted settings (mode, drive consent)
    Freefall.UI.TaskBook   task records -> the "Recent" rows
    Freefall.UI.Buddy      buddy words for the status indicator
    Freefall.UI.Popover    mode words/titles/notes, status word, row wording

  The layout mirrors PopoverView.swift: header (brand + status dot + word), a
  brain note strip, the ask field, the mode segments with their hint note, the
  Recent rows (FFRecentCount of them + an empty hint) and the footer
  (History/Settings/Brain/Quit). Controls are built in code; the form starts hidden
  in the tray and pops up under the tray icon.

  The live-connect slice wires the shell to a real session: btnConnect hands
  the URL to a worker thread that connects the raw-socket transport and runs
  TFFClient.Start off the UI thread (Start busy-polls until session.created);
  a 250 ms timer then pumps the session on the main thread and routes every
  parsed frame through the pure Freefall.UI.Bridge (task/label/say/ask queue),
  so the form itself stays logic-free. Ask sends through the session when
  connected and otherwise queues into the Bridge until the next connect. While
  connected the note strip doubles as the answer strip: the last say line
  renders as the brain's answer, an error frame turns the strip red
  ("Problem: ..."), and every admit clears both so a fresh session starts
  clean. A pending confirmation owns the strip first (the session runs with
  Confirm = cpPrompt): summary + countdown, Yes/No buttons, and the hover
  over the strip pauses the countdown; a timeout is answered as denial by
  the client itself. Before connecting, FFEnsureBrain (Freefall.UI.BrainProcess)
  makes sure something answers the brain URL - it starts the bundled brain and
  waits when none is listening, and the form stops that child on teardown. }

interface

uses
  System.Classes, System.SysUtils, System.SyncObjs, System.UITypes,
  Vcl.Buttons, Vcl.Controls, Vcl.Dialogs, Vcl.ExtCtrls, Vcl.Forms,
  Vcl.Graphics, Vcl.Menus, Vcl.StdCtrls, Winapi.Messages, Winapi.Windows,
  Freefall.Backend,
  Freefall.Audio.Capture, Freefall.Audio.Playback, Freefall.Ink,
  Freefall.Client,
  Freefall.Protocol.Envelope, Freefall.Protocol.Types,
  Freefall.Safety, Freefall.Transport, Freefall.Transport.Socket,
  Freefall.UI.Bridge, Freefall.UI.BrainProcess, Freefall.UI.Confirm,
  Freefall.UI.Overlay,
  Freefall.UI.Popover, Freefall.UI.Settings, Freefall.UI.SettingsForm,
  Freefall.UI.BrainForm,
  Freefall.UI.TaskBook, Freefall.UI.TalkGate,
  Freefall.Backend.Win.Audio, Freefall.Backend.Win.Audio.Out,
  Freefall.Backend.Win.Ax,
  Freefall.Backend.Win.Capture, Freefall.Backend.Win.Hooks,
  Freefall.Backend.Win.Input, Freefall.Backend.Win.Probe;

{$R *.dfm}

const
  { The popover box size (PopoverView.swift fixes width 360). }
  FFPopoverWidth = 360;
  FFPopoverHeight = 362;

  { Pump cadence (ms) and the connect settle budget: Start gives up waiting
    for session.created after FFConnectSettleMs, mirroring the harness. }
  FFRefreshMs = 250;
  FFConnectSettleMs = 10000;

  { The four mode words in switcher order (the Popover wire words). }
  FFModeWords: array[0..3] of string = (FFModeDryRun, FFModeBackground,
    FFModeDrive, FFModeGuide);

type
  TFFPopoverForm = class(TForm)
  strict private
    { State the form shows. Connection, buddy and task state live in the
      Bridge; the form only draws them. }
    FSettingsPath: string;
    FSettings: TFFAppSettings;
    FQuitRequested: Boolean;
    FBridge: TFFBridge;
    FClient: TFFClient;
    { The bundled brain this client itself started (nothing was listening at
      the brain URL); the form stops it on teardown. Nil when someone else's
      brain serves the session or none was started. }
    FBrain: TFFStartedBrain;

    { Connect handoff: the worker thread posts its result here under
      FConnectLock; the pump timer takes it on the main thread. }
    FConnectLock: TCriticalSection;
    FFConnectWorker: TThread;
    FConnectReady: Boolean;
    FConnectOk: Boolean;
    FConnectClient: TFFClient;
    FConnectErr: string;
    { Last failure text shown on the brain strip. }
    FFailNote: string;

    FTimer: TTimer;

    { Stage-8 voice uplink: the push-to-talk orchestrator over the real WASAPI
      mic; nil outside a connected session. The talk hotkey (held Ctrl+Space)
      opens it; letting go of the combo closes it again. }
    FCapture: TFFVoiceCapture;
    { Stage-8c voice downlink: the playback orchestrator over the real WASAPI
      render endpoint; nil outside a connected session. VoiceSink chunks land
      here; Stop runs with the session teardown. }
    FPlayback: TFFVoicePlayback;
    { Global push-to-talk wiring: the Ctrl+Space press is owned by a system
      hotkey (WM_HOTKEY starts the mic); a low-level keyboard hook watches the
      releases, so letting go of the combo ends the utterance. Both live only
      while the form's window exists. }
    FTalkHotkeyIn: Boolean;    { Ctrl+Space registered for this window }
    FTalkWiringTried: Boolean; { registration attempted once; failures stick }
    FTalkHook: HHOOK;          { WH_KEYBOARD_LL handle, 0 while not installed }
    FTalkGate: TFFTalkGate;    { combo state fed by the hook's key events }
    { Stage-7b ink overlay: layered window painting the board's live marks. }
    FOverlay: TFFOverlay;
    { Last live-mark count painted; -1 = nothing painted yet, so the next tick
      forces the first overlay update. }
    FLivePainted: Integer;
    { The live set behind the last paint; RefreshOverlay repaints when the
      set differs, not merely when the count does. }
    FLiveLast: TArray<TFFInkMark>;

    { Header }
    lblBrand, lblStatus: TLabel;
    dotStatus: TPanel;

    { Brain note strip (shown while not connected). }
    pnlBrain: TPanel;
    lblBrainNote: TLabel;
    btnConnect: TButton;

    { Confirm pill: Yes/No live inside the strip while a confirmation is
      pending; the last hover sync state keeps the countdown paused while
      the mouse rests on the strip. }
    btnYes, btnNo: TButton;
    FConfirmHovering: Boolean;
    { A pending confirmation pins the popover above other windows (including
      a full-screen Start/search opened by the brain) until it is answered.
      FConfirmAutoShown remembers a popover opened only for that pill so it
      returns to the tray once the answer is in. }
    FConfirmPinned: Boolean;
    FConfirmAutoShown: Boolean;
    { FConfirmMoved records that the pill was stepped out from under a shell
      window (Start/search) that covers the popover's usual spot; the home
      position is restored once the confirmation resolves. }
    FConfirmMoved: Boolean;
    FConfirmHomeLeft: Integer;
    FConfirmHomeTop: Integer;
    { The answer hotkeys (Ctrl+Alt+Y / Ctrl+Alt+N) are registered only while
      a confirmation is pending, so the pill can be answered even when a
      shell or text-input window hides it. }
    FConfirmHotkeysIn: Boolean;

    { Ask field }
    edtAsk: TEdit;
    btnAsk: TButton;

    { Mode switcher + note }
    FModeButtons: array[0..3] of TSpeedButton;
    lblModeNote: TLabel;

    { Recent rows }
    lblRecentHeader: TLabel;
    lblRecentEmpty: TLabel;
    FRowPanels: array[0..2] of TPanel;
    FRowGlyph: array[0..2] of TLabel;
    FRowTitle: array[0..2] of TLabel;
    FRowDuration: array[0..2] of TLabel;
    FRowAgo: array[0..2] of TLabel;

    { Footer }
    btnHistory, btnSettings, btnBrain, btnQuit: TButton;

    { Tray }
    FTrayIcon: TTrayIcon;
    FTrayIconHandle: TIcon;

    procedure BuildLayout;
    procedure BuildTray;
    procedure ModeButton(Sender: TObject);
    procedure AskClicked(Sender: TObject);
    procedure ConnectClicked(Sender: TObject);
    procedure FormKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
    procedure QuitClicked(Sender: TObject);
    procedure SettingsClicked(Sender: TObject);
    procedure BrainClicked(Sender: TObject);
    procedure ConfirmYesClicked(Sender: TObject);
    procedure ConfirmNoClicked(Sender: TObject);
    function ConfirmMouseInside: Boolean;
    procedure FormCloseQuery(Sender: TObject; var CanClose: Boolean);
    procedure TrayClicked(Sender: TObject);
    procedure TogglePopover(Sender: TObject);
    procedure ShowAtWorkAreaCorner;
    procedure RefreshAll;
    procedure RefreshStatus;
    procedure RefreshBrain;
    procedure RefreshMode;
    procedure RefreshRecent;
    function TailTitle(const ATitle: string): string;
    procedure SaveSettings;

    { Live connect: worker off the UI thread, result latched under
      FConnectLock, taken and applied by the pump timer. }
    procedure BeginConnect(const AUrl: string);
    procedure StartConnectWorker(const AUrl: string;
      const ACfg: TFFClientConfig; const ABacks: TFFBackends);
    procedure TimerTick(Sender: TObject);
    function TakeConnectResult(out AOk: Boolean; out AClient: TFFClient;
      out AErr: string): Boolean;
    procedure AdmitClient(Client: TFFClient);
    procedure ShowConnectFailed(const AErr: string);
    procedure ShowBroken(const AErr: string);
    procedure SyncConfirmPill;
    { True when a live point inside the brain strip is not on the popover any
      more: the window actually shown there belongs to another window (the
      Start/search flyout sits in a higher band than a plain topmost app). }
    function PillIsCovered: Boolean;
    { Move the popover to a work-area corner the foreground window does not
      cover, remembering its home spot. No-op once moved or when visible. }
    procedure StepPillOutFromUnder;
    procedure RestorePillHome;
    { Register / drop the Ctrl+Alt+Y / Ctrl+Alt+N answer hotkeys; they exist
      only while a confirmation is pending. }
    procedure EnableConfirmHotkeys;
    procedure DisableConfirmHotkeys;
    procedure HandleFrame(const AEnv: TFFEnvelope);
    procedure JoinConnectWorker;
    procedure ReleaseSession;
    { Redraw the ink overlay from the board; repaints only when the live-mark
      count changed so idle ticks stay free. }
    procedure RefreshOverlay;
    { Esc: wipe the overlay and tell the brain with draw.event cleared. Only
      fires while marks are actually on screen, so the double-escape stop still
      works when nothing is drawn. }
    procedure InkClearPressed;
    { Voice uplink: build/tear down the orchestrator. }
    procedure MakeVoiceCapture;
    procedure FreeVoiceCapture;
    { Voice downlink: build/tear down the playback orchestrator. }
    procedure MakeVoicePlayback;
    procedure FreeVoicePlayback;
    { Push-to-talk wiring: the system hotkey and the release hook; start and
      stop run on the UI thread only. }
    procedure TalkWireUp;
    procedure TalkTearDown;
    procedure TalkStart;
    procedure TalkStop;
    procedure TalkFeedKey(AKey: Cardinal; ADown: Boolean);
  protected
    procedure WndProc(var Message: TMessage); override;
  public
    constructor Create(AOwner: TComponent); override;
    destructor Destroy; override;
  end;

implementation

const
  { The talk hotkey id handed to RegisterHotKey; WM_HOTKEY carries it back. }
  FFHotkeyTalkId = $4646;

  { Confirm answer hotkeys, live only while a confirmation is pending: they
    let the user answer Y/N even when the pill cannot be seen (a shell or the
    text-input window covering the whole screen). WM_HOTKEY carries the id. }
  FFHotkeyConfirmYesId = $4647;
  FFHotkeyConfirmNoId = $4648;

  { Private message the keyboard hook raises to hand raw Ctrl/Space key
    events to the UI thread (wParam = vk code, lParam = 1 down, 0 up).
    WM_APP keeps it out of the window-message range. }
  FFMsgTalkKey = WM_APP + 1;

  { WS_EX_NOACTIVATE (Win32): clicks do not activate the window, so answering
    a confirm pill leaves focus on the app the brain is working in. }
  FFWSExNoActivate = DWORD($08000000);

var
  { The window the keyboard hook posts key events to; 0 while no hook lives. }
  FFTalkHookWnd: HWND = 0;

{ The WH_KEYBOARD_LL callback: watch Ctrl and Space only, forward their state
  to the form's UI thread, pass everything else on untouched. It runs on the
  thread that installed it and must stay fast - Stop joins the WASAPI worker,
  so closing the utterance happens in WndProc, never here. Same shape as
  FFKeyboardHook in Freefall.Backend.Win.Hooks (same struct, same chain). }
function FFTalkKeyHook(NCode: Integer; WParam: WPARAM;
  LParam: LPARAM): LRESULT; stdcall;
var
  K: PFFKBDLLHOOKSTRUCT;
  Down: Boolean;
begin
  Result := CallNextHookEx(0, NCode, WParam, LParam);
  if NCode <> HC_ACTION then
    Exit;
  case WParam of
    WM_KEYDOWN, WM_SYSKEYDOWN:
      Down := True;
    WM_KEYUP, WM_SYSKEYUP:
      Down := False;
  else
    Exit;
  end;
  if LParam = 0 then
    Exit;
  K := PFFKBDLLHOOKSTRUCT(LParam);
  case K.vkCode of
    VK_SPACE, VK_CONTROL, VK_LCONTROL, VK_RCONTROL:
      { No type casts here: the parameter names WParam/LParam shadow the
        WPARAM/LPARAM type names, and the implicit widening fits anyway. }
      PostMessage(FFTalkHookWnd, FFMsgTalkKey, K.vkCode, Ord(Down));
  end;
end;

constructor TFFPopoverForm.Create(AOwner: TComponent);
var
  Err: string;
  I: Integer;
begin
  inherited Create(AOwner);
  Name := 'FFPopoverForm';
  Caption := 'Freefall';
  BorderStyle := bsNone;
  BorderWidth := 0;
  ClientWidth := FFPopoverWidth;
  ClientHeight := FFPopoverHeight;
  KeyPreview := True;
  OnKeyDown := FormKeyDown;
  OnCloseQuery := FormCloseQuery;

  { settings.ini lives beside the executable; a missing or broken file keeps
    the defaults (the strict parse errors are shown by the settings slice). }
  FSettingsPath := IncludeTrailingPathDelimiter(ExtractFilePath(ParamStr(0)))
    + 'settings.ini';
  FSettings := FFDefaultSettings;
  if not FFLoadSettingsFile(FSettingsPath, FSettings, Err) then
    FSettings := FFDefaultSettings;

  FBridge := TFFBridge.Create;
  FClient := nil;
  FBrain := nil;
  FConnectLock := TCriticalSection.Create;
  FConnectReady := False;
  FConnectOk := False;
  FConnectClient := nil;
  FConnectErr := '';
  FFailNote := '';
  FConfirmHovering := False;
  FConfirmPinned := False;
  FConfirmAutoShown := False;
  FConfirmMoved := False;
  FConfirmHomeLeft := 0;
  FConfirmHomeTop := 0;
  FConfirmHotkeysIn := False;
  FQuitRequested := False;
  FCapture := nil;
  FPlayback := nil;
  FTalkHotkeyIn := False;
  FTalkWiringTried := False;
  FTalkHook := 0;
  FTalkGate.Reset;
  FOverlay := nil;
  FLivePainted := -1;

  BuildLayout;
  BuildTray;
  for I := 0 to 3 do
    FModeButtons[I].Tag := I;

  { The pump timer drains the live session into the Bridge on the main
    thread; it is the only consumer of the client's frames. }
  FTimer := TTimer.Create(Self);
  FTimer.Interval := FFRefreshMs;
  FTimer.OnTimer := TimerTick;
  FTimer.Enabled := True;
  RefreshAll;
end;

destructor TFFPopoverForm.Destroy;
begin
  { Retire the global input wiring first: no hotkey or hook message may reach
    the form while the session is taken apart. }
  TalkTearDown;
  JoinConnectWorker;
  ReleaseSession;
  if FOverlay <> nil then
    FOverlay.Free;
  FConnectLock.Free;
  FBridge.Free;
  inherited;
end;

procedure TFFPopoverForm.WndProc(var Message: TMessage);
begin
  { The talk wiring attaches itself to the first message the window sees -
    by then the handle exists and RegisterHotKey can bind to it. }
  if not FTalkWiringTried then
    TalkWireUp;
  case Message.Msg of
    WM_HOTKEY:
      if Message.WParam = FFHotkeyTalkId then
      begin
        Message.Result := 0;
        TalkStart;
        Exit;
      end
      else if Message.WParam = FFHotkeyConfirmYesId then
      begin
        Message.Result := 0;
        ConfirmYesClicked(nil);
        Exit;
      end
      else if Message.WParam = FFHotkeyConfirmNoId then
      begin
        Message.Result := 0;
        ConfirmNoClicked(nil);
        Exit;
      end;
    FFMsgTalkKey:
      begin
        Message.Result := 0;
        TalkFeedKey(Cardinal(Message.WParam), Message.LParam <> 0);
        Exit;
      end;
  end;
  inherited WndProc(Message);
end;

procedure TFFPopoverForm.BuildLayout;
var
  I: Integer;
begin
  { Header: brand, status dot, status word. }
  lblBrand := TLabel.Create(Self);
  lblBrand.Parent := Self;
  lblBrand.Left := 12;
  lblBrand.Top := 12;
  lblBrand.Width := 120;
  lblBrand.Height := 20;
  lblBrand.Caption := 'Freefall';
  lblBrand.Font.Size := 13;
  lblBrand.Font.Style := [fsBold];

  dotStatus := TPanel.Create(Self);
  dotStatus.Parent := Self;
  dotStatus.Left := 238;
  dotStatus.Top := 16;
  dotStatus.Width := 10;
  dotStatus.Height := 10;
  dotStatus.BevelOuter := bvNone;
  dotStatus.Color := clGray;

  lblStatus := TLabel.Create(Self);
  lblStatus.Parent := Self;
  lblStatus.Left := 252;
  lblStatus.Top := 13;
  lblStatus.Width := 98;
  lblStatus.Height := 18;
  lblStatus.Alignment := taRightJustify;

  { Brain note strip: why the brain is absent, with a retry. }
  pnlBrain := TPanel.Create(Self);
  pnlBrain.Parent := Self;
  pnlBrain.Left := 8;
  pnlBrain.Top := 46;
  pnlBrain.Width := 344;
  pnlBrain.Height := 42;
  pnlBrain.BevelOuter := bvNone;

  lblBrainNote := TLabel.Create(Self);
  lblBrainNote.Parent := pnlBrain;
  lblBrainNote.Left := 8;
  lblBrainNote.Top := 6;
  lblBrainNote.Width := 236;
  lblBrainNote.Height := 30;
  lblBrainNote.WordWrap := True;

  btnConnect := TButton.Create(Self);
  btnConnect.Parent := pnlBrain;
  btnConnect.Left := 252;
  btnConnect.Top := 9;
  btnConnect.Width := 84;
  btnConnect.Height := 24;
  btnConnect.Caption := 'Connect';
  btnConnect.Enabled := False;
  btnConnect.ShowHint := True;
  btnConnect.Hint := 'Open a session to the brain.';
  btnConnect.OnClick := ConnectClicked;

  { Confirm pill buttons: live inside the strip while a confirmation is
    pending (RefreshBrain owns their visibility). }
  btnYes := TButton.Create(Self);
  btnYes.Parent := pnlBrain;
  btnYes.Left := 202;
  btnYes.Top := 8;
  btnYes.Width := 58;
  btnYes.Height := 26;
  btnYes.Caption := 'Yes';
  btnYes.OnClick := ConfirmYesClicked;

  btnNo := TButton.Create(Self);
  btnNo.Parent := pnlBrain;
  btnNo.Left := 268;
  btnNo.Top := 8;
  btnNo.Width := 68;
  btnNo.Height := 26;
  btnNo.Caption := 'No';
  btnNo.OnClick := ConfirmNoClicked;

  { Ask field. }
  edtAsk := TEdit.Create(Self);
  edtAsk.Parent := Self;
  edtAsk.Left := 8;
  edtAsk.Top := 96;
  edtAsk.Width := 258;
  edtAsk.Height := 26;

  btnAsk := TButton.Create(Self);
  btnAsk.Parent := Self;
  btnAsk.Left := 272;
  btnAsk.Top := 96;
  btnAsk.Width := 80;
  btnAsk.Height := 26;
  btnAsk.Caption := 'Ask';
  btnAsk.OnClick := AskClicked;

  { Mode switcher, one button per wire mode. }
  for I := 0 to 3 do
  begin
    FModeButtons[I] := TSpeedButton.Create(Self);
    FModeButtons[I].Parent := Self;
    FModeButtons[I].Left := 8 + I * 86;
    FModeButtons[I].Top := 148;
    FModeButtons[I].Width := 82;
    FModeButtons[I].Height := 26;
    FModeButtons[I].OnClick := ModeButton;
  end;

  lblModeNote := TLabel.Create(Self);
  lblModeNote.Parent := Self;
  lblModeNote.Left := 10;
  lblModeNote.Top := 180;
  lblModeNote.Width := 340;
  lblModeNote.Height := 48;
  lblModeNote.WordWrap := True;

  { Recent block: header, up to FFRecentCount rows, the empty hint. }
  lblRecentHeader := TLabel.Create(Self);
  lblRecentHeader.Parent := Self;
  lblRecentHeader.Left := 10;
  lblRecentHeader.Top := 236;
  lblRecentHeader.Width := 100;
  lblRecentHeader.Height := 16;
  lblRecentHeader.Caption := 'Recent';
  lblRecentHeader.Font.Color := clGray;

  lblRecentEmpty := TLabel.Create(Self);
  lblRecentEmpty.Parent := Self;
  lblRecentEmpty.Left := 22;
  lblRecentEmpty.Top := 256;
  lblRecentEmpty.Width := 320;
  lblRecentEmpty.Height := 20;
  lblRecentEmpty.Caption := 'Nothing yet. Ask for something above.';
  lblRecentEmpty.Font.Color := clGray;

  for I := 0 to 2 do
  begin
    FRowPanels[I] := TPanel.Create(Self);
    FRowPanels[I].Parent := Self;
    FRowPanels[I].Left := 8;
    FRowPanels[I].Top := 256 + I * 24;
    FRowPanels[I].Width := 344;
    FRowPanels[I].Height := 22;
    FRowPanels[I].BevelOuter := bvNone;

    FRowGlyph[I] := TLabel.Create(Self);
    FRowGlyph[I].Parent := FRowPanels[I];
    FRowGlyph[I].Left := 2;
    FRowGlyph[I].Top := 2;
    FRowGlyph[I].Width := 16;
    FRowGlyph[I].Height := 18;
    FRowGlyph[I].Alignment := taCenter;

    FRowTitle[I] := TLabel.Create(Self);
    FRowTitle[I].Parent := FRowPanels[I];
    FRowTitle[I].Left := 22;
    FRowTitle[I].Top := 2;
    FRowTitle[I].Width := 210;
    FRowTitle[I].Height := 18;

    FRowDuration[I] := TLabel.Create(Self);
    FRowDuration[I].Parent := FRowPanels[I];
    FRowDuration[I].Left := 240;
    FRowDuration[I].Top := 2;
    FRowDuration[I].Width := 58;
    FRowDuration[I].Height := 18;
    FRowDuration[I].Alignment := taRightJustify;
    FRowDuration[I].Font.Color := clGray;

    FRowAgo[I] := TLabel.Create(Self);
    FRowAgo[I].Parent := FRowPanels[I];
    FRowAgo[I].Left := 304;
    FRowAgo[I].Top := 2;
    FRowAgo[I].Width := 38;
    FRowAgo[I].Height := 18;
    FRowAgo[I].Alignment := taRightJustify;
    FRowAgo[I].Font.Color := clGray;
  end;

  { Footer: History / Settings / Brain / Quit. History opens nothing yet;
    Settings and Brain open their dialogs; Quit terminates the app. }
  btnHistory := TButton.Create(Self);
  btnHistory.Parent := Self;
  btnHistory.Left := 10;
  btnHistory.Top := 330;
  btnHistory.Width := 64;
  btnHistory.Height := 24;
  btnHistory.Caption := 'History';
  btnHistory.Enabled := False;
  btnHistory.ShowHint := True;
  btnHistory.Hint := 'The history window comes with a later slice.';

  btnSettings := TButton.Create(Self);
  btnSettings.Parent := Self;
  btnSettings.Left := 80;
  btnSettings.Top := 330;
  btnSettings.Width := 70;
  btnSettings.Height := 24;
  btnSettings.Caption := 'Settings';
  btnSettings.OnClick := SettingsClicked;

  btnBrain := TButton.Create(Self);
  btnBrain.Parent := Self;
  btnBrain.Left := 156;
  btnBrain.Top := 330;
  btnBrain.Width := 60;
  btnBrain.Height := 24;
  btnBrain.Caption := 'Brain';
  btnBrain.OnClick := BrainClicked;

  btnQuit := TButton.Create(Self);
  btnQuit.Parent := Self;
  btnQuit.Left := 286;
  btnQuit.Top := 330;
  btnQuit.Width := 62;
  btnQuit.Height := 24;
  btnQuit.Caption := 'Quit';
  btnQuit.OnClick := QuitClicked;
end;

procedure TFFPopoverForm.BuildTray;
var
  Menu: TPopupMenu;
  ShowItem, SepItem, QuitItem: TMenuItem;
begin
  FTrayIconHandle := TIcon.Create;
  FTrayIconHandle.Handle := LoadIcon(0, IDI_APPLICATION);

  Menu := TPopupMenu.Create(Self);
  ShowItem := TMenuItem.Create(Self);
  ShowItem.Caption := 'Show / Hide';
  ShowItem.OnClick := TogglePopover;
  SepItem := TMenuItem.Create(Self);
  SepItem.Caption := '-';
  QuitItem := TMenuItem.Create(Self);
  QuitItem.Caption := 'Quit';
  QuitItem.OnClick := QuitClicked;
  Menu.Items.Add(ShowItem);
  Menu.Items.Add(SepItem);
  Menu.Items.Add(QuitItem);

  FTrayIcon := TTrayIcon.Create(Self);
  FTrayIcon.Hint := 'Freefall';
  FTrayIcon.PopupMenu := Menu;
  FTrayIcon.OnClick := TrayClicked;
  FTrayIcon.Icon := FTrayIconHandle;
  FTrayIcon.Visible := True;
end;

procedure TFFPopoverForm.TrayClicked(Sender: TObject);
begin
  TogglePopover(Self);
end;

procedure TFFPopoverForm.TogglePopover(Sender: TObject);
begin
  if Visible then
    Visible := False
  else
  begin
    ShowAtWorkAreaCorner;
    RefreshAll;
    Visible := True;
  end;
end;

procedure TFFPopoverForm.ShowAtWorkAreaCorner;
var
  WA: TRect;
begin
  WA := Screen.WorkAreaRect;
  Left := WA.Right - Width;
  Top := WA.Bottom - Height;
  if Left < WA.Left then
    Left := WA.Left;
  if Top < WA.Top then
    Top := WA.Top;
end;

procedure TFFPopoverForm.RefreshStatus;
begin
  lblStatus.Caption := FBridge.StatusWord;
  case FBridge.Connection of
    csOff:
      dotStatus.Color := clGray;
    csConnecting:
      dotStatus.Color := clYellow;
    csUnreachable:
      dotStatus.Color := clRed;
  else
    dotStatus.Color := clGreen;
  end;
end;

procedure TFFPopoverForm.RefreshBrain;
var
  PillUp: Boolean;
begin
  { Reset strip chrome first; each state re-setts what it needs. }
  lblBrainNote.Width := 236;
  lblBrainNote.Font.Color := clBlack;
  btnConnect.Visible := True;
  btnYes.Visible := False;
  btnNo.Visible := False;
  PillUp := (FClient <> nil) and FClient.ConfirmPending;
  if PillUp then
  begin
    { A pending confirmation owns the strip: the answer comes before any
      say/error text is read. Hovering the strip pauses the countdown. }
    pnlBrain.Visible := True;
    lblBrainNote.Width := 186;
    btnConnect.Visible := False;
    btnYes.Visible := True;
    btnNo.Visible := True;
    lblBrainNote.Caption := 'Confirm: ' + FClient.ConfirmSummary + ' (' +
      IntToStr(Round(FClient.ConfirmLeftS)) + 's)';
    if Visible and (ConfirmMouseInside <> FConfirmHovering) then
    begin
      FConfirmHovering := ConfirmMouseInside;
      FClient.ConfirmHover(FConfirmHovering);
    end;
  end
  else
  begin
    { Nothing pending: drop the hover state so the next request starts from
      a clean flow (no caller call needed - the flow ignores it). }
    FConfirmHovering := False;
    case FBridge.Connection of
      csConnected:
        { The session is up: the strip speaks only with a brain problem or the
          last answer line; a problem outranks the answer. }
        if Trim(FBridge.LastErrorText) <> '' then
        begin
          pnlBrain.Visible := True;
          lblBrainNote.Width := 328;
          lblBrainNote.Font.Color := clRed;
          btnConnect.Visible := False;
          lblBrainNote.Caption := 'Problem: ' + FBridge.LastErrorText;
        end
        else if Trim(FBridge.LastSaid) <> '' then
        begin
          pnlBrain.Visible := True;
          lblBrainNote.Width := 328;
          btnConnect.Visible := False;
          lblBrainNote.Caption := FBridge.LastSaid;
        end
        else
          pnlBrain.Visible := False;
      csConnecting:
        begin
          pnlBrain.Visible := True;
          lblBrainNote.Caption := 'Connecting to the brain...';
          btnConnect.Caption := 'Connect';
          btnConnect.Enabled := False;
        end;
      csUnreachable:
        begin
          pnlBrain.Visible := True;
          if Trim(FFailNote) <> '' then
            lblBrainNote.Caption := 'Brain unreachable: ' + FFailNote
          else
            lblBrainNote.Caption := 'Brain unreachable.';
          btnConnect.Caption := 'Retry';
          btnConnect.Enabled := True;
        end;
    else
      begin
        pnlBrain.Visible := True;
        lblBrainNote.Caption := 'No session yet. Notes go in the box below; press Ask to queue, Connect to start.';
        btnConnect.Caption := 'Connect';
        btnConnect.Enabled := True;
      end;
    end;
  end;
end;

procedure TFFPopoverForm.RefreshMode;
var
  I: Integer;
  Eff: string;
begin
  Eff := FFModeAfterConsent(FFModeOrDefault(FSettings.Mode),
    FSettings.DriveConsent);
  for I := 0 to 3 do
  begin
    FModeButtons[I].Caption := FFModeTitle(FFModeWords[I]);
    FModeButtons[I].Enabled := (FFModeWords[I] <> FFModeDrive) or
      FSettings.DriveConsent;
    FModeButtons[I].Down := FFModeWords[I] = Eff;
    if FFModeWords[I] = Eff then
      FModeButtons[I].Font.Style := [fsBold]
    else
      FModeButtons[I].Font.Style := [];
  end;
  lblModeNote.Caption := FFModeNote(Eff);
end;

procedure TFFPopoverForm.RefreshRecent;
var
  I: Integer;
  Recs: TFFTaskRecords;
  Line: TFFRecentLine;
begin
  Recs := FBridge.Tasks.Recent(FFRecentCount);
  for I := 0 to 2 do
    if I < Length(Recs) then
    begin
      Line := FFRecentLine(Recs[I], Now);
      FRowPanels[I].Visible := True;
      if Line.Landed then
      begin
        FRowGlyph[I].Caption := 'V';
        FRowGlyph[I].Font.Color := clGreen;
      end
      else
      begin
        FRowGlyph[I].Caption := 'X';
        FRowGlyph[I].Font.Color := clRed;
      end;
      FRowTitle[I].Caption := TailTitle(Line.Title);
      FRowDuration[I].Caption := Line.Duration;
      FRowAgo[I].Caption := Line.Ago;
    end
    else
      FRowPanels[I].Visible := False;
  lblRecentEmpty.Visible := Length(Recs) = 0;
end;

procedure TFFPopoverForm.RefreshAll;
begin
  RefreshStatus;
  RefreshBrain;
  RefreshMode;
  RefreshRecent;
end;

function TFFPopoverForm.TailTitle(const ATitle: string): string;
begin
  if Length(ATitle) <= 46 then
    Result := ATitle
  else
    Result := Copy(ATitle, 1, 43) + '...';
end;

procedure TFFPopoverForm.ModeButton(Sender: TObject);
var
  Word: string;
begin
  Word := FFModeWords[TButton(Sender).Tag];
  if (Word = FFModeDrive) and not FSettings.DriveConsent then
    Exit;
  FSettings.Mode := Word;
  SaveSettings;
  RefreshAll;
end;

procedure TFFPopoverForm.SaveSettings;
var
  Err: string;
begin
  FFSaveSettingsFile(FSettingsPath, FSettings, Err);
  if Err <> '' then
    MessageDlg('Settings were not saved: ' + Err, mtWarning, [mbOk], 0);
end;

procedure TFFPopoverForm.SettingsClicked(Sender: TObject);
var
  NewSettings: TFFAppSettings;
begin
  { The dialog edits the persisted record and hands it back; saving to
    settings.ini and re-reading the UI stay here (the dialog owns no disk). }
  if not FFShowSettings(FSettings, NewSettings) then
    Exit;
  FSettings := NewSettings;
  SaveSettings;
  RefreshAll;
end;

procedure TFFPopoverForm.BrainClicked(Sender: TObject);
begin
  { The dialog owns its own brain handle and config writes (config.toml);
    closing it just closes the window, and the settings.ini stays here. }
  FFShowBrain(FSettings);
end;

procedure TFFPopoverForm.AskClicked(Sender: TObject);
var
  Text, Err: string;
begin
  Text := Trim(edtAsk.Text);
  edtAsk.Text := '';
  if Text = '' then
    Exit;
  if (FClient <> nil) and (FBridge.Connection = csConnected) then
  begin
    if not FClient.SendText(Text, Err) then
      MessageDlg('The brain refused the request: ' + Err,
        mtWarning, [mbOk], 0);
  end
  else
  { Not connected: the Bridge holds the text until a connect flushes it. }
    FBridge.EnqueueAsk(Text);
end;

procedure TFFPopoverForm.ConnectClicked(Sender: TObject);
var
  Url, Err: string;
begin
  if (FBridge.Connection = csConnecting) or
     (FBridge.Connection = csConnected) then
    Exit;
  Url := Trim(FSettings.BrainUrl);
  if not FFCheckBrainUrl(Url, Err) then
  begin
    MessageDlg('Brain URL rejected: ' + Err, mtWarning, [mbOk], 0);
    Exit;
  end;
  BeginConnect(Url);
end;

procedure TFFPopoverForm.BeginConnect(const AUrl: string);
var
  Cfg: TFFClientConfig;
  Backs: TFFBackends;
  Mode: TFFMode;
  AxErr: string;
begin
  FFailNote := '';
  FBridge.SetConnection(csConnecting);
  RefreshAll;

  { Windows backends on the main thread (UIA wants COM here, and VCL does not
    initialize it). A UIA failure is not fatal: dry-run and background still
    run without the element table. }
  Backs.Capture := FFMakeWinCapture;
  Backs.Ax := FFMakeWinAx(False, AxErr);
  if Backs.Ax = nil then
    MessageDlg('Accessibility backend unavailable: ' + AxErr,
      mtWarning, [mbOk], 0);
  Backs.Input := TFFWinInput.Create;
  Backs.Probe := TFFWinProbe.Create;

  if not ModeFromWire(FSettings.Mode, Mode) then
    Mode := fmBackground;
  Cfg.Mode := Mode;
  { The popover answers confirmations itself: the client parks the request,
    the strip's pill decides, and a countdown timeout is a denial. }
  Cfg.Confirm := cpPrompt;
  Cfg.Platform := 'windows';
  Cfg.ClientName := '';
  Cfg.BoundName := '';
  Cfg.DriveConsent := FSettings.DriveConsent;
  Cfg.Display := 0;
  { The bundled ink overlay is present in the GUI build, so the client may
    draw - declare the draw capability. }
  Cfg.InkOverlay := True;
  { Voice playback is wired (stage 8c): the client plays voice_out frames on
    the default WASAPI render endpoint, so declare the capability. }
  Cfg.VoiceOut := True;
  StartConnectWorker(AUrl, Cfg, Backs);
end;

procedure TFFPopoverForm.StartConnectWorker(const AUrl: string;
  const ACfg: TFFClientConfig; const ABacks: TFFBackends);
begin
  FConnectLock.Enter;
  try
    FConnectReady := False;
    FConnectOk := False;
    FConnectClient := nil;
    FConnectErr := '';
  finally
    FConnectLock.Leave;
  end;

  { Connect blocks on the wire and Start busy-polls until session.created,
    so both run off the UI thread. The result is latched under the lock; the
    pump timer takes it on the main thread and assigns the sink only there,
    keeping every Bridge mutation on one thread. }
  FFConnectWorker := TThread.CreateAnonymousThread(
    procedure
    var
      T: TFFSocketTransport;
      C: TFFClient;
      B: TFFStartedBrain;
      Ok: Boolean;
      Err: string;
      Latch: Boolean;
    begin
      B := nil;
      Err := '';
      { Before the wire, make sure a brain answers at the URL: when this client
        is in an install and nothing listens yet, FFEnsureBrain starts the
        bundled brain and waits for it. It owns the started child in B (nil when
        one was already there or none can be started), and the form keeps it for
        the whole run (stopped on teardown). A bad URL or a brain that fails to
        come up is reported and short-circuits the connect. }
      if not FFEnsureBrain(AUrl, ParamStr(0), FFBrainStartWaitMs, B, Err) then
      begin
        FConnectLock.Enter;
        try
          FConnectReady := True;
          FConnectOk := False;
          FConnectErr := Err;
          FConnectClient := nil;
        finally
          FConnectLock.Leave;
        end;
        Exit;
      end;
      if B <> nil then
        FBrain := B;
      T := TFFSocketTransport.Create;
      C := nil;
      try
        Ok := T.Connect(AUrl, Err);
        if Ok then
        begin
          C := TFFClient.Create(T, ABacks, ACfg);
          { The client owns the transport from here on; nothing frees T. }
          Ok := C.Start(FFConnectSettleMs, Err);
        end;
      except
        on E: Exception do
        begin
          Ok := False;
          Err := E.Message;
        end;
      end;
      Latch := Ok and (C <> nil);
      FConnectLock.Enter;
      try
        FConnectReady := True;
        FConnectOk := Latch;
        FConnectErr := Err;
        if Latch then
          FConnectClient := C
        else
        begin
          FConnectClient := nil;
          if C <> nil then
            C.Free;
        end;
      finally
        FConnectLock.Leave;
      end;
      if not Latch then
        T.Free;  { no interface reference is left; this slot owns it }
    end);
  FFConnectWorker.Start;
end;

procedure TFFPopoverForm.TimerTick(Sender: TObject);
var
  Client: TFFClient;
  Ok: Boolean;
  Err: string;
  EventType: string;
begin
  if TakeConnectResult(Ok, Client, Err) then
  begin
    if Ok then
      AdmitClient(Client)
    else
      ShowConnectFailed(Err);
  end
  else if FClient <> nil then
  begin
    { The socket transport never blocks: rrTimeout is instant, so an idle
      pump only runs the queue drain. }
    if not FClient.Pump(0, EventType, Err) then
      ShowBroken(Err)
    else
    { The brain works from the frames the client sends: CaptureTick keeps
      the stream flowing (once a second by the client clock, the reference
      client's rhythm), so the brain never waits for its first frame.
      Capture errors surface through the task result, never here. }
      FClient.CaptureTick(Err);
  end;
  { A confirm request may have just arrived, or its answer may have landed:
    keep the Yes/No pill visible above other windows only while pending. }
  SyncConfirmPill;
  { Overlay redraws the board's live marks only when the live set changed, so
    mostly idle ticks cost nothing. }
  RefreshOverlay;
  if Visible then
    RefreshAll;
end;

function TFFPopoverForm.TakeConnectResult(out AOk: Boolean;
  out AClient: TFFClient; out AErr: string): Boolean;
begin
  Result := False;
  AOk := False;
  AClient := nil;
  AErr := '';
  FConnectLock.Enter;
  try
    if FConnectReady then
    begin
      FConnectReady := False;
      AOk := FConnectOk;
      AErr := FConnectErr;
      if AOk then
        AClient := FConnectClient;
      FConnectOk := False;
      FConnectClient := nil;
      FConnectErr := '';
      Result := True;
    end;
  finally
    FConnectLock.Leave;
  end;
end;

procedure TFFPopoverForm.AdmitClient(Client: TFFClient);
var
  Texts: TArray<string>;
  SendErr: string;
  I: Integer;
begin
  FClient := Client;
  { A fresh session starts clean: the previous session's answer lines and
    problem text go away, and no stale confirmation state lingers. }
  FBridge.ResetBrainOutput;
  DisableConfirmHotkeys;
  RestorePillHome;
  FConfirmHovering := False;
  { The sink only runs on the main thread (the pump timer), so every Bridge
    mutation stays here. }
  FClient.FrameSink := HandleFrame;
  { Voice uplink for this session: the real WASAPI mic behind the
    orchestrator. It stays idle until the talk hotkey (held Ctrl+Space)
    opens it. }
  MakeVoiceCapture;
  { Voice downlink for this session: voice_out frames land on the speaker
    orchestrator. A dead speaker is only a warning - the session lives on
    without voice-out. }
  MakeVoicePlayback;
  Client.VoiceSink := procedure(const APcm: TBytes)
    begin
      { Runs on the pump thread; the orchestrator resamples and queues, so
        this never blocks. Chunks after Stop are dropped silently. }
      if FPlayback <> nil then
        FPlayback.Write(APcm);
    end;
  { Bring up the ink overlay for this session; the empty FLiveLast against a
    live board forces the first refresh. }
  if FOverlay = nil then
    FOverlay := TFFOverlay.Create;
  FLivePainted := -1;
  SetLength(FLiveLast, 0);
  FBridge.SetConnection(csConnected);
  RefreshAll;

  { Anything typed while offline goes out in order. }
  if FBridge.FlushPending(Texts) then
    for I := 0 to High(Texts) do
      if not FClient.SendText(Texts[I], SendErr) then
        MessageDlg('The queued request did not go through: ' + SendErr,
          mtWarning, [mbOk], 0);
end;

procedure TFFPopoverForm.ShowConnectFailed(const AErr: string);
begin
  if Trim(AErr) <> '' then
    FFailNote := AErr
  else
    FFailNote := 'the brain did not answer';
  FBridge.SetConnection(csUnreachable);
  RefreshAll;
end;

procedure TFFPopoverForm.ShowBroken(const AErr: string);
begin
  { The session died mid-flight: drop the client (which frees the socket
    transport and joins its reader) and go back to Retry. }
  if FClient <> nil then
  begin
    FClient.Free;
    FClient := nil;
  end;
  if Trim(AErr) <> '' then
    FFailNote := AErr
  else
    FFailNote := 'the session ended';
  FBridge.SetConnection(csUnreachable);
  RefreshAll;
end;

procedure TFFPopoverForm.SyncConfirmPill;
var
  Ex: DWORD;
  Pending: Boolean;
begin
  Pending := (FClient <> nil) and FClient.ConfirmPending;
  if Pending then
  begin
    if not FConfirmPinned then
    begin
      FConfirmPinned := True;
      FConfirmAutoShown := not Visible;
      { Answering the pill must not pull focus away from the window the next
        line is meant for (for example Return typed into Start/search):
        NOACTIVATE lets Yes/No take clicks without activating the popover. }
      Ex := DWORD(GetWindowLong(Handle, GWL_EXSTYLE));
      SetWindowLong(Handle, GWL_EXSTYLE, Longint(Ex or FFWSExNoActivate));
      { A confirmation must always be answerable: grab the answer hotkeys and
        raise a tray balloon, so the user can reply even if a shell window
        opened over the pill. }
      EnableConfirmHotkeys;
      if FTrayIcon <> nil then
      begin
        FTrayIcon.BalloonTitle := 'Freefall needs an answer';
        FTrayIcon.BalloonHint := 'Confirm ' + FClient.ConfirmSummary +
          '? Yes = Ctrl+Alt+Y, No = Ctrl+Alt+N';
        FTrayIcon.ShowBalloonHint;
      end;
    end;
    if not Visible then
    begin
      ShowAtWorkAreaCorner;
      Visible := True;
    end;
    { Re-assert every tick: the brain may have opened a full-screen topmost
      window (Windows Start/search) over the pill while waiting for an answer. }
    SetWindowPos(Handle, HWND_TOPMOST, 0, 0, 0, 0,
      SWP_NOMOVE or SWP_NOSIZE or SWP_NOACTIVATE);
    { Topmost does not beat the Start/search flyout - it lives in a higher
      window band - so when the popover is covered, step it aside. }
    StepPillOutFromUnder;
  end
  else if FConfirmPinned then
  begin
    FConfirmPinned := False;
    SetWindowPos(Handle, HWND_NOTOPMOST, 0, 0, 0, 0,
      SWP_NOMOVE or SWP_NOSIZE or SWP_NOACTIVATE);
    Ex := DWORD(GetWindowLong(Handle, GWL_EXSTYLE));
    SetWindowLong(Handle, GWL_EXSTYLE,
      Longint(Ex and not FFWSExNoActivate));
    DisableConfirmHotkeys;
    RestorePillHome;
    if FConfirmAutoShown then
      Visible := False;
    FConfirmAutoShown := False;
  end;
end;

function TFFPopoverForm.PillIsCovered: Boolean;
var
  Pts: array[0..2] of TPoint;
  W: HWND;
  I: Integer;
begin
  { True unless a live point inside the strip still belongs to the popover;
    WindowFromPoint answers in real z-order, so a higher-band shell flyout
    shows up here even though the popover is topmost within the app band. }
  Result := True;
  if not Visible then
    Exit;
  Pts[0].X := Left + pnlBrain.Left + 4;
  Pts[0].Y := Top + pnlBrain.Top + 4;
  Pts[1].X := Left + pnlBrain.Left + pnlBrain.Width div 2;
  Pts[1].Y := Top + pnlBrain.Top + pnlBrain.Height div 2;
  Pts[2].X := Left + pnlBrain.Left + pnlBrain.Width - 4;
  Pts[2].Y := Top + pnlBrain.Top + pnlBrain.Height - 4;
  for I := 0 to 2 do
  begin
    W := WindowFromPoint(Pts[I]);
    if (W = 0) or (GetAncestor(W, GA_ROOT) <> Handle) then
      Exit(True);
  end;
  Result := False;
end;

procedure TFFPopoverForm.StepPillOutFromUnder;
var
  Fg: HWND;
  FR: TRect;
  Spot: TPoint;
begin
  { Move at most once per confirmation: the remembered home must not be
    overwritten by an already-moved position. }
  if FConfirmMoved then
    Exit;
  if not PillIsCovered then
    Exit;
  Fg := GetForegroundWindow;
  if (Fg = 0) or (GetAncestor(Fg, GA_ROOT) = Handle) then
    Exit;
  if not GetWindowRect(Fg, FR) then
    Exit;
  FConfirmHomeLeft := Left;
  FConfirmHomeTop := Top;
  Spot := FFPillCorner(Screen.WorkAreaRect, Width, Height, [FR]);
  Left := Spot.X;
  Top := Spot.Y;
  FConfirmMoved := True;
  { Take the new spot to the top of the app band so the move is not itself
    hidden behind a same-band window. }
  SetWindowPos(Handle, HWND_TOPMOST, 0, 0, 0, 0,
    SWP_NOMOVE or SWP_NOSIZE or SWP_NOACTIVATE);
end;

procedure TFFPopoverForm.RestorePillHome;
begin
  if not FConfirmMoved then
    Exit;
  FConfirmMoved := False;
  Left := FConfirmHomeLeft;
  Top := FConfirmHomeTop;
end;

procedure TFFPopoverForm.EnableConfirmHotkeys;
var
  YesOk, NoOk: Boolean;
begin
  if FConfirmHotkeysIn then
    Exit;
  { Either registration may fail (another app owns the combo); the pill stays
    usable either way, so both are tried and the flag says something is in. }
  YesOk := RegisterHotKey(Handle, FFHotkeyConfirmYesId,
    MOD_CONTROL or MOD_ALT or MOD_NOREPEAT, Ord('Y'));
  NoOk := RegisterHotKey(Handle, FFHotkeyConfirmNoId,
    MOD_CONTROL or MOD_ALT or MOD_NOREPEAT, Ord('N'));
  FConfirmHotkeysIn := YesOk or NoOk;
end;

procedure TFFPopoverForm.DisableConfirmHotkeys;
begin
  if not FConfirmHotkeysIn then
    Exit;
  FConfirmHotkeysIn := False;
  UnregisterHotKey(Handle, FFHotkeyConfirmYesId);
  UnregisterHotKey(Handle, FFHotkeyConfirmNoId);
end;

procedure TFFPopoverForm.HandleFrame(const AEnv: TFFEnvelope);
begin
  { Pure routing lives in the Bridge; the form never inspects payloads. }
  if AEnv.EventType = 'task.updated' then
    FBridge.ApplyTaskUpdated(AEnv, ModeToWire(FClient.Mode), Now)
  else if AEnv.EventType = 'computer.label.updated' then
    FBridge.ApplyLabelUpdated(AEnv)
  else if AEnv.EventType = 'say' then
    FBridge.ApplySay(AEnv)
  else if AEnv.EventType = 'error' then
    FBridge.ApplyError(AEnv);
end;

procedure TFFPopoverForm.JoinConnectWorker;
var
  Waited: Integer;
begin
  if FFConnectWorker = nil then
    Exit;
  if not FFConnectWorker.Finished then
  begin
    { Connect on loopback answers immediately and Start gives up after
      FFConnectSettleMs, so any realistic run finishes inside this budget;
      past it the worker is abandoned (the process is leaving anyway). }
    Waited := 0;
    while (not FFConnectWorker.Finished) and (Waited < 20000) do
    begin
      Sleep(25);
      Inc(Waited, 25);
    end;
  end;
  { The thread frees itself (FreeOnTerminate); keep no reference. }
  FFConnectWorker := nil;
end;

procedure TFFPopoverForm.ReleaseSession;
begin
  if FTimer <> nil then
    FTimer.Enabled := False;
  { A confirmation cannot outlive the session it belongs to. }
  DisableConfirmHotkeys;
  { Voice first: stopping closes the utterance and joins the WASAPI worker,
    so no chunk can reach the client being freed below; the captured session
    reference stays valid until the capture object is gone. }
  FreeVoiceCapture;
  { Downlink next: Stop joins the render worker and clears the queue before
    the speakers go away; the sink closure already stopped firing after this
    client died. }
  FreeVoicePlayback;
  if FClient <> nil then
  begin
    { Freeing the client releases the socket transport: shutdown closes the
      socket and the reader thread joins within its bounded wait. }
    FClient.Free;
    FClient := nil;
  end;
  { Drop any drawn marks with the session so nothing lingers on screen. }
  if FOverlay <> nil then
  begin
    FOverlay.ClearAll;
    FLivePainted := 0;
    SetLength(FLiveLast, 0);
  end;
  { Stop the brain this client started (if any); Stop joins its reader threads
    and the freed handle ends the child process. }
  if FBrain <> nil then
  begin
    FBrain.Free;
    FBrain := nil;
  end;
end;

procedure TFFPopoverForm.FormKeyDown(Sender: TObject; var Key: Word;
  Shift: TShiftState);
begin
  if Key = 13 then
  begin
    if ActiveControl = edtAsk then
    begin
      Key := 0;
      btnAsk.Click;
    end;
  end
  else if Key = VK_ESCAPE then
  begin
    { Wipe the ink board; only while something is drawn, so the double-escape
      session stop still works when nothing is on screen. }
    Key := 0;
    InkClearPressed;
  end;
  { Ctrl+Space no longer lands here: the system hotkey consumes the combo
    before any window sees it, and the press-and-hold talk runs through
    WM_HOTKEY plus the release hook (TalkWireUp). }
end;

procedure TFFPopoverForm.QuitClicked(Sender: TObject);
begin
  { Quit ends the message loop; Close alone would leave the loop spinning. }
  FQuitRequested := True;
  Close;
  Application.Terminate;
end;

procedure TFFPopoverForm.ConfirmYesClicked(Sender: TObject);
var
  Ev: TFFConfirmEvent;
  Err: string;
begin
  if FClient = nil then
    Exit;
  { An approval inside the settle window is ignored by the flow (the next
    click lands); a transport failure kills the session view. }
  Ev := FClient.ConfirmAnswer(True, Err);
  if (Ev = cfeNone) and (Err <> '') then
    ShowBroken(Err);
end;

procedure TFFPopoverForm.ConfirmNoClicked(Sender: TObject);
var
  Ev: TFFConfirmEvent;
  Err: string;
begin
  if FClient = nil then
    Exit;
  { A denial always counts; a transport failure kills the session view. }
  Ev := FClient.ConfirmAnswer(False, Err);
  if (Ev = cfeNone) and (Err <> '') then
    ShowBroken(Err);
end;

function TFFPopoverForm.ConfirmMouseInside: Boolean;
var
  P: TPoint;
  Ok: LongBool;
begin
  { Screen point vs the strip rectangle, in form coordinates. }
  Ok := GetCursorPos(P);
  if not Ok then
    Exit(False);
  Dec(P.x, Left + pnlBrain.Left);
  Dec(P.y, Top + pnlBrain.Top);
  Result := (P.x >= 0) and (P.y >= 0) and
    (P.x < pnlBrain.Width) and (P.y < pnlBrain.Height);
end;

procedure TFFPopoverForm.RefreshOverlay;
var
  Live: TArray<TFFInkMark>;
begin
  if (FOverlay = nil) or (FClient = nil) then
    Exit;
  Live := FClient.InkBoard.Live(FClient.NowMs);
  { Repaint when the live set changed, not just when the count did: a mark
    expiring exactly as another arrives keeps the count but swaps what is on
    screen. Idle sets compare equal, so idle ticks still cost nothing. }
  if not FFInkSameSet(Live, FLiveLast) then
  begin
    FOverlay.UpdateMarks(Live);
    FLiveLast := Live;
    FLivePainted := Length(Live);
  end;
end;

procedure TFFPopoverForm.InkClearPressed;
var
  Err: string;
begin
  if (FOverlay = nil) or (FLivePainted <= 0) then
    Exit;
  FOverlay.ClearAll;
  FLivePainted := 0;
  SetLength(FLiveLast, 0);
  if FClient <> nil then
  begin
    if not FClient.SendDrawCleared(Err) then
      ShowBroken(Err);
  end;
end;

{ Voice uplink: build or tear down the orchestrator over the real WASAPI mic. }

procedure TFFPopoverForm.MakeVoiceCapture;
var
  Err: string;
  Client: TFFClient;
  SendA: TFFVoiceSendAudio;
  SendE: TFFVoiceSendEnd;
begin
  FreeVoiceCapture;
  if FClient = nil then
    Exit;
  { Bind the session by value: chunk callbacks arrive on the WASAPI worker
    thread, and Stop joins that worker before returning, so the captured
    client reference outlives every send the closure can make. The hooks are
    procedure-typed (Delphi 11 anonymous methods cannot return a value); the
    wire verdict is dropped and the error text flows through the out param,
    which Stop hands back to the caller. }
  Client := FClient;
  SendA := procedure(const APcm: TBytes; out AErr: string)
    begin
      Client.SendAudio(APcm, AErr);
    end;
  SendE := procedure(out AErr: string)
    begin
      Client.SendAudioEnd(AErr);
    end;
  FCapture := TFFVoiceCapture.Create(FFMakeWASAPIAudioIn(Err), SendA, SendE);
end;

procedure TFFPopoverForm.FreeVoiceCapture;
var
  Err: string;
begin
  if FCapture = nil then
    Exit;
  { Stop closes the utterance (one input.audio.end) and joins the capture
    worker, so the session behind the callbacks stays valid while it drains. }
  if FCapture.Running then
    FCapture.Stop(Err);
  FCapture.Free;
  FCapture := nil;
end;

procedure TFFPopoverForm.MakeVoicePlayback;
var
  Err: string;
  Dev: IFFAudioOut;
begin
  FreeVoicePlayback;
  { Build the speaker orchestrator at the one rate the device exposes. A
    failure (no speaker, device busy) is a warning only: the session keeps
    running without voice-out. }
  Dev := FFMakeWASAPIAudioOut(Err);
  FPlayback := TFFVoicePlayback.Create(Dev, FFPlaybackRate);
  if not FPlayback.Start(Err) then
  begin
    FPlayback.Free;
    FPlayback := nil;
    MessageDlg('Voice playback unavailable: ' + Err, mtWarning, [mbOk], 0);
  end;
end;

procedure TFFPopoverForm.FreeVoicePlayback;
begin
  if FPlayback <> nil then
  begin
    { Stop joins the render worker before the device object dies; VoiceSink
      keeps working after this point only to drop late chunks. }
    FPlayback.Stop;
    FPlayback.Free;
    FPlayback := nil;
  end;
end;

{ Push-to-talk wiring: the system hotkey opens the mic on held Ctrl+Space,
  the low-level hook feeds key releases into the gate, and the first break of
  the combo closes the utterance. The wiring binds to the window handle, so it
  goes up once, on the first message the window receives. }

procedure TFFPopoverForm.TalkWireUp;
var
  Mod0: HINST;
begin
  if FTalkWiringTried then
    Exit;
  FTalkWiringTried := True;
  { Hotkey first: without it nothing can ever start, so a release hook would
    guard nothing. A failed registration (another app owns Ctrl+Space) leaves
    talk off for this run - the rest of the popover keeps working. }
  if not RegisterHotKey(Handle, FFHotkeyTalkId, MOD_CONTROL or MOD_NOREPEAT,
      VK_SPACE) then
    Exit;
  FTalkHotkeyIn := True;
  Mod0 := GetModuleHandleW(nil);
  FFTalkHookWnd := Handle;
  FTalkHook := SetWindowsHookExW(WH_KEYBOARD_LL, FFTalkKeyHook, Mod0, 0);
  if FTalkHook = 0 then
  begin
    { The hook was refused: drop the hotkey again so no start can ever arrive
      without its stop. }
    UnregisterHotKey(Handle, FFHotkeyTalkId);
    FTalkHotkeyIn := False;
    FFTalkHookWnd := 0;
    Exit;
  end;
  { Seed the gate from the live key state: a combo key already held when the
    wiring went up would otherwise be missed forever, and its release would
    never be seen. GetAsyncKeyState reads the physical state right now; any
    later release still arrives through the hook and fixes the state. }
  if GetAsyncKeyState(VK_LCONTROL) < 0 then
    FTalkGate.Feed(FFTG_KEY_CTRL_L, True);
  if GetAsyncKeyState(VK_RCONTROL) < 0 then
    FTalkGate.Feed(FFTG_KEY_CTRL_R, True);
  if GetAsyncKeyState(VK_SPACE) < 0 then
    FTalkGate.Feed(FFTG_KEY_SPACE, True);
end;

procedure TFFPopoverForm.TalkTearDown;
begin
  if FTalkHook <> 0 then
  begin
    UnhookWindowsHookEx(FTalkHook);
    FTalkHook := 0;
    FFTalkHookWnd := 0;
  end;
  if FTalkHotkeyIn then
  begin
    UnregisterHotKey(Handle, FFHotkeyTalkId);
    FTalkHotkeyIn := False;
  end;
end;

procedure TFFPopoverForm.TalkStart;
var
  Err: string;
begin
  { WM_HOTKEY: the combo went down. Without a live session there is nothing
    to feed, so the press is ignored; a device that cannot start warns and
    the session lives on. }
  if FClient = nil then
    Exit;
  if FCapture = nil then
    MakeVoiceCapture;
  if (FCapture = nil) or (FClient = nil) then
    Exit;
  if FCapture.Running then
    Exit;
  if not FCapture.Start(Err) then
    MessageDlg('Voice capture failed: ' + Err, mtWarning, [mbOk], 0);
end;

procedure TFFPopoverForm.TalkStop;
var
  Err: string;
begin
  { The combo broke - a finger left Space or Ctrl. Close an open capture; the
    failed close costs only that one transcript, the session stays alive. }
  if (FCapture = nil) or (not FCapture.Running) then
    Exit;
  FCapture.Stop(Err);
  if Err <> '' then
    MessageDlg('Voice close failed: ' + Err, mtWarning, [mbOk], 0);
end;

procedure TFFPopoverForm.TalkFeedKey(AKey: Cardinal; ADown: Boolean);
begin
  { One raw key event from the hook. A break of the held combo ends the
    utterance; every other event is bookkeeping the gate keeps to itself. }
  if FTalkGate.Feed(AKey, ADown) then
    TalkStop;
end;

procedure TFFPopoverForm.FormCloseQuery(Sender: TObject;
  var CanClose: Boolean);
begin
  CanClose := FQuitRequested;
  if CanClose then
    ReleaseSession
  else
    Visible := False;
end;

end.