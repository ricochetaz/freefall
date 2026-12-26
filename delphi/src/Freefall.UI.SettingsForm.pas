unit Freefall.UI.SettingsForm;

{ The settings dialog (minimal slice). It edits the persisted TFFAppSettings
  record (Freefall.UI.Settings) and hands the edited record back; saving to
  settings.ini stays with the caller (the popover form), so this unit owns no
  disk access and no session logic. Controls are built in code, mirroring the
  popover form; the dfm is only the minimal shell the VCL streaming needs.

  Validation matches the connect path: the brain URL must pass FFCheckBrainUrl,
  and Drive mode requires drive consent. The record round-trips through
  Seed/Collect so it can be exercised without showing the dialog. }

interface

uses
  System.SysUtils, System.UITypes, System.Classes,
  Vcl.Forms, Vcl.Controls, Vcl.StdCtrls, Vcl.Dialogs,
  Freefall.UI.Popover, Freefall.UI.Settings, Freefall.Transport;

{$R *.dfm}

type
  TFFSettingsForm = class(TForm)
  private
    edtBrainUrl: TEdit;
    cboMode: TComboBox;
    edtProvider: TEdit;
    edtModel: TEdit;
    edtDecider: TEdit;
    edtPython: TEdit;
    chkDrive: TCheckBox;
    btnOk: TButton;
    btnCancel: TButton;
    procedure BuildControls;
    procedure OkClicked(Sender: TObject);
    function Collect: TFFAppSettings;
    procedure Seed(const ASettings: TFFAppSettings);
  public
    constructor Create(AOwner: TComponent); override;
    { Fill the fields from a record (call after construction). }
    procedure LoadSettings(const ASettings: TFFAppSettings);
    { Read the fields back into a record. }
    function Settings: TFFAppSettings;
  end;

{ Show the dialog seeded with ACurrent. When the user saves, AResult receives
  the edited record and the function returns True. Cancel (or closing the
  dialog) returns False and leaves AResult untouched. }
function FFShowSettings(const ACurrent: TFFAppSettings;
  out AResult: TFFAppSettings): Boolean;

implementation

const
  { The mode picker order mirrors the wire words. }
  FFModeOrder: array[0..3] of string = (FFModeDryRun, FFModeBackground,
    FFModeDrive, FFModeGuide);

  FFLblWidth = 96;
  FFFieldX = 118;
  FFFieldWidth = 250;
  FFRowHeight = 34;
  FFTopY = 18;

procedure TFFSettingsForm.BuildControls;
  procedure AddRow(const ACaption: string; AEdit: TWinControl;
    ATop: Integer);
  var
    Lbl: TLabel;
  begin
    Lbl := TLabel.Create(Self);
    Lbl.Parent := Self;
    Lbl.Left := 16;
    Lbl.Top := ATop + 4;
    Lbl.Width := FFLblWidth;
    Lbl.Height := 18;
    Lbl.Caption := ACaption;
    AEdit.Parent := Self;
    AEdit.Left := FFFieldX;
    AEdit.Top := ATop;
    AEdit.Width := FFFieldWidth;
  end;
var
  Y: Integer;
begin
  Y := FFTopY;

  edtBrainUrl := TEdit.Create(Self);
  edtBrainUrl.Text := '';
  AddRow('Brain URL', edtBrainUrl, Y);
  Inc(Y, FFRowHeight);

  cboMode := TComboBox.Create(Self);
  cboMode.Parent := Self;
  cboMode.Style := csDropDownList;
  cboMode.Items.Add(FFModeTitle(FFModeDryRun));
  cboMode.Items.Add(FFModeTitle(FFModeBackground));
  cboMode.Items.Add(FFModeTitle(FFModeDrive));
  cboMode.Items.Add(FFModeTitle(FFModeGuide));
  AddRow('Mode', cboMode, Y);
  Inc(Y, FFRowHeight);

  edtProvider := TEdit.Create(Self);
  AddRow('Provider', edtProvider, Y);
  Inc(Y, FFRowHeight);

  edtModel := TEdit.Create(Self);
  AddRow('Model', edtModel, Y);
  Inc(Y, FFRowHeight);

  edtDecider := TEdit.Create(Self);
  AddRow('Decider', edtDecider, Y);
  Inc(Y, FFRowHeight);

  edtPython := TEdit.Create(Self);
  AddRow('Python path', edtPython, Y);
  Inc(Y, FFRowHeight);

  chkDrive := TCheckBox.Create(Self);
  chkDrive.Parent := Self;
  chkDrive.Left := FFFieldX;
  chkDrive.Top := Y;
  chkDrive.Width := FFFieldWidth;
  chkDrive.Height := 20;
  chkDrive.Caption := 'Allow Drive mode';
  Inc(Y, FFRowHeight + 6);

  btnCancel := TButton.Create(Self);
  btnCancel.Parent := Self;
  btnCancel.Left := FFFieldX + FFFieldWidth - 80;
  btnCancel.Top := Y;
  btnCancel.Width := 80;
  btnCancel.Height := 26;
  btnCancel.Caption := 'Cancel';
  btnCancel.ModalResult := mrCancel;
  btnCancel.Cancel := True;

  btnOk := TButton.Create(Self);
  btnOk.Parent := Self;
  btnOk.Left := btnCancel.Left - 88;
  btnOk.Top := Y;
  btnOk.Width := 80;
  btnOk.Height := 26;
  btnOk.Caption := 'Save';
  btnOk.Default := True;
  btnOk.OnClick := OkClicked;
end;

constructor TFFSettingsForm.Create(AOwner: TComponent);
begin
  inherited Create(AOwner);
  Name := 'FFSettingsForm';
  Caption := 'Freefall Settings';
  BorderStyle := bsDialog;
  BorderIcons := [biSystemMenu];
  ClientWidth := FFFieldX + FFFieldWidth + 16;
  ClientHeight := FFTopY + (FFRowHeight * 6) + FFRowHeight + 40 + 16;
  Position := poScreenCenter;
  BuildControls;
end;

procedure TFFSettingsForm.Seed(const ASettings: TFFAppSettings);
var
  I: Integer;
begin
  edtBrainUrl.Text := ASettings.BrainUrl;
  edtProvider.Text := ASettings.Provider;
  edtModel.Text := ASettings.Model;
  edtDecider.Text := ASettings.Decider;
  edtPython.Text := ASettings.Python;
  chkDrive.Checked := ASettings.DriveConsent;
  I := 0;
  while (I <= High(FFModeOrder)) and (FFModeOrder[I] <> ASettings.Mode) do
    Inc(I);
  if I > High(FFModeOrder) then
    I := 1; { unknown mode falls back to background }
  cboMode.ItemIndex := I;
end;

function TFFSettingsForm.Collect: TFFAppSettings;
begin
  Result.BrainUrl := Trim(edtBrainUrl.Text);
  Result.Mode := FFModeOrder[cboMode.ItemIndex];
  Result.Provider := Trim(edtProvider.Text);
  Result.Model := Trim(edtModel.Text);
  Result.Decider := Trim(edtDecider.Text);
  Result.Python := Trim(edtPython.Text);
  Result.DriveConsent := chkDrive.Checked;
  Result.OnboardingStep := '';
end;

procedure TFFSettingsForm.LoadSettings(const ASettings: TFFAppSettings);
begin
  Seed(ASettings);
end;

function TFFSettingsForm.Settings: TFFAppSettings;
begin
  Result := Collect;
end;

procedure TFFSettingsForm.OkClicked(Sender: TObject);
var
  S: TFFAppSettings;
  Err: string;
begin
  S := Collect;
  if not FFCheckBrainUrl(S.BrainUrl, Err) then
  begin
    MessageDlg('Brain URL rejected: ' + Err, mtWarning, [mbOk], 0);
    Exit;
  end;
  if (S.Mode = FFModeDrive) and (not S.DriveConsent) then
  begin
    MessageDlg('Drive mode needs drive consent. Tick "Allow Drive mode" ' +
      'or choose another mode.', mtWarning, [mbOk], 0);
    Exit;
  end;
  ModalResult := mrOk;
end;

function FFShowSettings(const ACurrent: TFFAppSettings;
  out AResult: TFFAppSettings): Boolean;
var
  Dlg: TFFSettingsForm;
begin
  AResult := ACurrent;
  Dlg := TFFSettingsForm.Create(nil);
  try
    Dlg.LoadSettings(ACurrent);
    Result := (Dlg.ShowModal = mrOk);
    if Result then
      AResult := Dlg.Settings;
  finally
    Dlg.Free;
  end;
end;

end.