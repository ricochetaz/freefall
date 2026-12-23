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
  (History/Settings/Quit). Controls are built in code; the form starts hidden
  in the tray and pops up under the tray icon. No network/brain yet - the
  Connect and Ask buttons are placeholders wired in the live-connect slice. }

interface

uses
  System.Classes, System.SysUtils, System.UITypes, Vcl.Buttons, Vcl.Controls,
  Vcl.Dialogs, Vcl.ExtCtrls, Vcl.Forms, Vcl.Graphics, Vcl.Menus, Vcl.StdCtrls,
  Winapi.Windows, Freefall.UI.Buddy, Freefall.UI.Popover,
  Freefall.UI.Settings, Freefall.UI.TaskBook;

const
  { The popover box size (PopoverView.swift fixes width 360). }
  FFPopoverWidth = 360;
  FFPopoverHeight = 362;

  { The four mode words in switcher order (the Popover wire words). }
  FFModeWords: array[0..3] of string = (FFModeDryRun, FFModeBackground,
    FFModeDrive, FFModeGuide);

type
  TFFPopoverForm = class(TForm)
  strict private
    { State the form shows. }
    FSettingsPath: string;
    FSettings: TFFAppSettings;
    FStatus: TFFConnectionStatus;
    FBuddy: TFFMenuBarActivity;
    FBook: TFFTaskBook;
    FSession: string;
    FQuitRequested: Boolean;

    { Header }
    lblBrand, lblStatus: TLabel;
    dotStatus: TPanel;

    { Brain note strip (shown while not connected). }
    pnlBrain: TPanel;
    lblBrainNote: TLabel;
    btnConnect: TButton;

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
    btnHistory, btnSettings, btnQuit: TButton;

    { Tray }
    FTrayIcon: TTrayIcon;
    FTrayIconHandle: TIcon;

    procedure BuildLayout;
    procedure BuildTray;
    procedure ModeButton(Sender: TObject);
    procedure AskClicked(Sender: TObject);
    procedure FormKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
    procedure QuitClicked(Sender: TObject);
    procedure FormCloseQuery(Sender: TObject; var CanClose: Boolean);
    procedure TrayClicked(Sender: TObject);
    procedure TogglePopover(Sender: TObject);
    procedure ShowAtWorkAreaCorner;
    procedure RefreshAll;
    procedure RefreshStatus;
    procedure RefreshMode;
    procedure RefreshRecent;
    function TailTitle(const ATitle: string): string;
    procedure SaveSettings;
  public
    constructor Create(AOwner: TComponent); override;
    destructor Destroy; override;
  end;

implementation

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

  FStatus := csOff;
  FBuddy.State := bsIdle;
  FBuddy.MicrophoneOpen := False;
  FSession := '';
  FQuitRequested := False;
  FBook := TFFTaskBook.Create;

  BuildLayout;
  BuildTray;
  for I := 0 to 3 do
    FModeButtons[I].Tag := I;
  RefreshAll;
end;

destructor TFFPopoverForm.Destroy;
begin
  FBook.Free;
  inherited;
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
  btnConnect.Caption := 'Retry';
  btnConnect.Enabled := False;
  btnConnect.ShowHint := True;
  btnConnect.Hint := 'Retrying the brain lands with the live-connect slice.';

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

  { Footer: History / Settings / Quit. History and Settings open the windows
    of later slices; Quit terminates the app. }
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
  btnSettings.ShowHint := True;
  btnSettings.Hint := 'The settings window comes with a later slice.';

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
  lblStatus.Caption := FFStatusWord(FStatus,
    FFBuddyStateWord(FBuddy.DisplayLabel));
  case FStatus of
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
  Recs := FBook.Recent(FFRecentCount);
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

procedure TFFPopoverForm.AskClicked(Sender: TObject);
begin
  { The live slice sends the draft as a task request; until then say so once. }
  MessageDlg('Sending the query to the brain lands with the live-connect slice.',
    mtInformation, [mbOk], 0);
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
  end;
end;

procedure TFFPopoverForm.QuitClicked(Sender: TObject);
begin
  { Quit ends the message loop; Close alone would leave the loop spinning. }
  FQuitRequested := True;
  Close;
  Application.Terminate;
end;

procedure TFFPopoverForm.FormCloseQuery(Sender: TObject;
  var CanClose: Boolean);
begin
  CanClose := FQuitRequested;
  if not CanClose then
    Visible := False;
end;

end.