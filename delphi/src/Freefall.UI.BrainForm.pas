unit Freefall.UI.BrainForm;

{ The Brain dialog: starts and stops the brain, picks the model the brain
  runs, and adds a model server (vendor + base URL, then GET <base>/models
  to list what the server offers).

  The chosen provider is the single source of truth config.toml
  (%USERPROFILE%\.config\freefall\config.toml, parity with config.py
  CONFIG_PATHS[0]); settings.ini never holds it - its strict parser rejects
  unknown keys - so this dialog reads and writes the TOML directly through
  Freefall.UI.BrainConfig.

  Stopping has two paths, per the stop policy:
  - a brain this dialog started ends through TFFStartedBrain.Stop (graceful:
    stdin close, then terminate, then join the reader threads);
  - anything else listening at the brain URL is named first (process name +
    pid from the listening table) and killed only after confirmation,
    even when a session started it.

  The form owns no session logic; the popover form owns the session. }

interface

uses
  System.SysUtils, System.Classes, System.Types, System.UITypes,
  Vcl.Forms, Vcl.Controls, Vcl.Graphics, Vcl.StdCtrls, Vcl.Dialogs,
  Freefall.UI.BrainConfig, Freefall.UI.BrainProcess, Freefall.UI.Settings;

{$R *.dfm}

type
  TFFBrainForm = class(TForm)
  strict private
    { The brain URL the session would use (from settings.ini). }
    FBrainUrl: string;
    { The brain this dialog started; Stop ends it gracefully. Nil when the
      brain runs elsewhere. }
    FStartedBrain: TFFStartedBrain;
    { config.toml as text, kept current; rewritten on Use/Add server. }
    FConfig: string;
    { The provider spec the dialog was seeded with ('' when unset); feeds
      the vendor list and the model field. }
    FSelSpec: string;
    { Guards VendorChanged while the seed fills the combos. }
    FSeeding: Boolean;

    lblStatus: TLabel;
    cboVendor, cboModel: TComboBox;
    lblAdd: TLabel;
    edtNewVendor, edtNewUrl: TEdit;
    btnStart, btnStop, btnRefresh: TButton;
    btnAddServer, btnUse, btnClose: TButton;

    procedure BuildControls;
    procedure RefreshStatus;
    procedure RefreshVendors;
    { Live-fetch the models of AVendor into cboModel. ASilent suppresses the
      error dialogs (the open-time fetch; the buttons ask loud). }
    procedure LoadModels(const AVendor: string; ASilent: Boolean);
    function VendorIndexOf(const AVendor: string): Integer;
    procedure VendorChanged(Sender: TObject);
    procedure StartClicked(Sender: TObject);
    procedure StopClicked(Sender: TObject);
    procedure RefreshClicked(Sender: TObject);
    procedure UseClicked(Sender: TObject);
    procedure AddServerClicked(Sender: TObject);
    procedure FreeStarted;
  public
    constructor Create(AOwner: TComponent); override;
    destructor Destroy; override;
    { Fill the fields from the app settings (call after construction). }
    procedure Seed(const ASettings: TFFAppSettings);
  end;

{ Show the Brain dialog seeded from ASettings. The dialog owns its own
  brain handle and config writes; closing it just closes the window. }
procedure FFShowBrain(const ASettings: TFFAppSettings);

implementation

const
  FFLblWidth = 96;
  FFFieldX = 118;
  FFFieldWidth = 250;
  FFRowHeight = 34;
  FFTopY = 18;

  { The dialog's total height: three field rows, the start/stop/fetch row,
    the add-server block, and the use/close row, with the usual margins. }
  FFClientHeight = FFTopY + (FFRowHeight * 3) + 26 + 12 + 26 +
    (FFRowHeight * 2) + 26 + 12 + 26 + 16;

  { The env flag that lifts the cleartext-http refusal, parity with
    check_base_url in config.py. }
  FFAllowCleartextEnv = 'FREEFALL_ALLOW_CLEARTEXT_BASE_URL';

procedure TFFBrainForm.BuildControls;

  procedure AddRow(const ACaption: string; AEdit: TWinControl; ATop: Integer);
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

  { Status line: what the brain is doing right now. }
  lblStatus := TLabel.Create(Self);
  lblStatus.Parent := Self;
  lblStatus.Left := 16;
  lblStatus.Top := Y - 2;
  lblStatus.Width := FFFieldX + FFFieldWidth - 16;
  lblStatus.Height := 18;
  lblStatus.Font.Color := clGray;
  Y := Y + FFRowHeight;

  cboVendor := TComboBox.Create(Self);
  cboVendor.Style := csDropDownList;
  cboVendor.OnChange := VendorChanged;
  AddRow('Vendor', cboVendor, Y);
  Y := Y + FFRowHeight;

  cboModel := TComboBox.Create(Self);
  cboModel.Style := csDropDown;
  AddRow('Model', cboModel, Y);
  Y := Y + FFRowHeight;

  { Start / Stop / Fetch models. }
  btnStart := TButton.Create(Self);
  btnStart.Parent := Self;
  btnStart.Left := FFFieldX;
  btnStart.Top := Y;
  btnStart.Width := 74;
  btnStart.Height := 26;
  btnStart.Caption := 'Start brain';
  btnStart.OnClick := StartClicked;

  btnStop := TButton.Create(Self);
  btnStop.Parent := Self;
  btnStop.Left := FFFieldX + 88;
  btnStop.Top := Y;
  btnStop.Width := 74;
  btnStop.Height := 26;
  btnStop.Caption := 'Stop brain';
  btnStop.OnClick := StopClicked;

  btnRefresh := TButton.Create(Self);
  btnRefresh.Parent := Self;
  btnRefresh.Left := FFFieldX + 176;
  btnRefresh.Top := Y;
  btnRefresh.Width := 74;
  btnRefresh.Height := 26;
  btnRefresh.Caption := 'Fetch models';
  btnRefresh.OnClick := RefreshClicked;
  Y := Y + 26 + 12;

  lblAdd := TLabel.Create(Self);
  lblAdd.Parent := Self;
  lblAdd.Left := 16;
  lblAdd.Top := Y;
  lblAdd.Width := 320;
  lblAdd.Height := 18;
  lblAdd.Caption := 'Add a model server';
  lblAdd.Font.Style := [fsBold];
  Y := Y + 26;

  edtNewVendor := TEdit.Create(Self);
  AddRow('Vendor', edtNewVendor, Y);
  Y := Y + FFRowHeight;

  edtNewUrl := TEdit.Create(Self);
  AddRow('Base URL', edtNewUrl, Y);
  Y := Y + FFRowHeight;

  btnAddServer := TButton.Create(Self);
  btnAddServer.Parent := Self;
  btnAddServer.Left := FFFieldX + FFFieldWidth - 88;
  btnAddServer.Top := Y;
  btnAddServer.Width := 88;
  btnAddServer.Height := 26;
  btnAddServer.Caption := 'Add server';
  btnAddServer.OnClick := AddServerClicked;
  Y := Y + 26 + 12;

  btnClose := TButton.Create(Self);
  btnClose.Parent := Self;
  btnClose.Left := FFFieldX + FFFieldWidth - 88;
  btnClose.Top := Y;
  btnClose.Width := 88;
  btnClose.Height := 26;
  btnClose.Caption := 'Close';
  btnClose.ModalResult := mrCancel;
  btnClose.Cancel := True;

  btnUse := TButton.Create(Self);
  btnUse.Parent := Self;
  btnUse.Left := btnClose.Left - 96;
  btnUse.Top := Y;
  btnUse.Width := 88;
  btnUse.Height := 26;
  btnUse.Caption := 'Use model';
  btnUse.Default := True;
  btnUse.OnClick := UseClicked;
end;

constructor TFFBrainForm.Create(AOwner: TComponent);
begin
  inherited Create(AOwner);
  Name := 'FFBrainForm';
  Caption := 'Freefall Brain';
  BorderStyle := bsDialog;
  BorderIcons := [biSystemMenu];
  ClientWidth := FFFieldX + FFFieldWidth + 16;
  ClientHeight := FFClientHeight;
  Position := poScreenCenter;
  FBrainUrl := '';
  FStartedBrain := nil;
  FConfig := '';
  FSelSpec := '';
  FSeeding := False;
  BuildControls;
end;

destructor TFFBrainForm.Destroy;
begin
  FreeStarted;
  inherited;
end;

procedure TFFBrainForm.FreeStarted;
begin
  if FStartedBrain <> nil then
  begin
    FStartedBrain.Free;
    FStartedBrain := nil;
  end;
end;

procedure TFFBrainForm.Seed(const ASettings: TFFAppSettings);
var
  Vendor, Model, Err: string;
begin
  FBrainUrl := Trim(ASettings.BrainUrl);
  FSeeding := True;
  try
    FConfig := '';
    if not FFLoadConfigToml(FConfig, Err) then
    begin
      FConfig := '';
      MessageDlg('config.toml could not be read: ' + Err, mtWarning,
        [mbOk], 0);
    end;
    FSelSpec := '';
    FFGetTopLevel(FConfig, 'provider', FSelSpec);
    RefreshVendors;
    FFSpecSplit(FSelSpec, Vendor, Model);
    if Vendor <> '' then
      cboVendor.ItemIndex := VendorIndexOf(Vendor);
    if Model <> '' then
      cboModel.Text := Model;
  finally
    FSeeding := False;
  end;
  RefreshStatus;
end;

procedure TFFBrainForm.RefreshVendors;
var
  Vendors: TArray<string>;
  I: Integer;
  Want: string;
begin
  Want := Trim(cboVendor.Text);
  Vendors := FFVendorList(FConfig, FSelSpec);
  cboVendor.Items.BeginUpdate;
  try
    cboVendor.Items.Clear;
    for I := Low(Vendors) to High(Vendors) do
      cboVendor.Items.Add(Vendors[I]);
  finally
    cboVendor.Items.EndUpdate;
  end;
  if Length(Vendors) = 0 then
  begin
    cboVendor.ItemIndex := -1;
    Exit;
  end;
  if Want <> '' then
    cboVendor.ItemIndex := VendorIndexOf(Want)
  else
    cboVendor.ItemIndex := 0;
end;

function TFFBrainForm.VendorIndexOf(const AVendor: string): Integer;
var
  I: Integer;
begin
  Result := -1;
  for I := 0 to cboVendor.Items.Count - 1 do
    if SameText(cboVendor.Items[I], AVendor) then
      Exit(I);
end;

procedure TFFBrainForm.RefreshStatus;
var
  Host: string;
  Port: Integer;
  Err: string;
  Running: Boolean;
begin
  if not FFBrainAddressFromUrl(FBrainUrl, Host, Port, Err) then
  begin
    lblStatus.Caption := 'Brain URL is not usable: ' + Err;
    lblStatus.Font.Color := clRed;
    btnStart.Enabled := False;
    btnStop.Enabled := False;
    Exit;
  end;
  Running := FFBrainListening(Host, Port);
  if Running then
  begin
    lblStatus.Caption := 'Brain is running at ' +
      FFBrainAddrText(Host, Port) + '. Stop it here to change the server.';
    lblStatus.Font.Color := clDefault;
  end
  else
  begin
    lblStatus.Caption := 'Brain is not running at ' +
      FFBrainAddrText(Host, Port) + '.';
    lblStatus.Font.Color := clGray;
  end;
  btnStart.Enabled := not Running;
  btnStop.Enabled := Running;
end;

procedure TFFBrainForm.LoadModels(const AVendor: string; ASilent: Boolean);
var
  Base, Err, Want: string;
  Models: TArray<string>;
  I, Sel: Integer;
begin
  Want := Trim(cboModel.Text);
  if not FFVendorBaseUrl(FConfig, AVendor,
      GetEnvironmentVariable(FFBaseUrlEnvName(AVendor)), Base) then
  begin
    if not ASilent then
      MessageDlg('No base URL is set for ''' + AVendor +
        '''. Add the server below first.', mtWarning, [mbOk], 0);
    Exit;
  end;
  if not FFLoadVendorModels(Base, Models, Err) then
  begin
    if not ASilent then
      MessageDlg('The models of ' + AVendor + ' could not be fetched: ' +
        Err, mtWarning, [mbOk], 0);
    Exit;
  end;
  cboModel.Items.BeginUpdate;
  try
    cboModel.Items.Clear;
    for I := Low(Models) to High(Models) do
      cboModel.Items.Add(Models[I]);
  finally
    cboModel.Items.EndUpdate;
  end;
  Sel := -1;
  if (Want <> '') and (Length(Models) > 0) then
    for I := Low(Models) to High(Models) do
      if Models[I] = Want then
      begin
        Sel := I;
        Break;
      end;
  if (Sel < 0) and (Length(Models) > 0) then
    Sel := 0;
  if Sel >= 0 then
    cboModel.ItemIndex := Sel
  else
    cboModel.Text := Want;
end;

procedure TFFBrainForm.VendorChanged(Sender: TObject);
begin
  if not FSeeding then
    LoadModels(Trim(cboVendor.Text), False);
end;

procedure TFFBrainForm.StartClicked(Sender: TObject);
var
  Brain: TFFStartedBrain;
  Err: string;
begin
  FreeStarted;
  if not FFEnsureBrain(FBrainUrl, ParamStr(0), FFBrainStartWaitMs, Brain,
      Err) then
  begin
    MessageDlg('The brain could not be started: ' + Err, mtError,
      [mbOk], 0);
    Exit;
  end;
  if Brain = nil then
    MessageDlg('Something already listens at the brain address, or no ' +
      'bundled brain was found next to the client.', mtInformation,
      [mbOk], 0)
  else
    FStartedBrain := Brain;
  RefreshStatus;
end;

procedure TFFBrainForm.StopClicked(Sender: TObject);
var
  Host: string;
  Port: Integer;
  Err: string;
  Pid: DWORD;
  Name: string;
begin
  { The brain this dialog started: the graceful path. }
  if FStartedBrain <> nil then
  begin
    FreeStarted;
    RefreshStatus;
    Exit;
  end;
  if not FFBrainAddressFromUrl(FBrainUrl, Host, Port, Err) then
  begin
    MessageDlg('The brain URL is not usable: ' + Err, mtError, [mbOk], 0);
    Exit;
  end;
  Pid := FFListeningPid(Host, Port, Err);
  if Err <> '' then
  begin
    MessageDlg('The brain could not be stopped: ' + Err, mtError,
      [mbOk], 0);
    Exit;
  end;
  if Pid = Cardinal(0) then
  begin
    MessageDlg('Nothing listens at ' + FFBrainAddrText(Host, Port) + '.',
      mtInformation, [mbOk], 0);
    RefreshStatus;
    Exit;
  end;
  Name := ExtractFileName(FFProcessTextName(Pid));
  if Name = '' then
    Name := 'process ' + IntToStr(Pid);
  if MessageDlg('Stop ' + Name + ' (process ' + IntToStr(Pid) +
      ') serving the brain?', mtConfirmation, [mbYes, mbNo], 0) <> mrYes then
    Exit;
  if not FFKillPid(Pid, Err) then
  begin
    MessageDlg('The brain could not be stopped: ' + Err, mtError,
      [mbOk], 0);
    Exit;
  end;
  RefreshStatus;
end;

procedure TFFBrainForm.RefreshClicked(Sender: TObject);
begin
  LoadModels(Trim(cboVendor.Text), False);
end;

procedure TFFBrainForm.UseClicked(Sender: TObject);
var
  Vendor, Model, Text, Err, Spec: string;
begin
  Vendor := Trim(cboVendor.Text);
  Model := Trim(cboModel.Text);
  if Vendor = '' then
  begin
    MessageDlg('Pick a vendor first.', mtWarning, [mbOk], 0);
    Exit;
  end;
  if Model = '' then
  begin
    MessageDlg('Pick a model first (Fetch models if the list is empty).',
      mtWarning, [mbOk], 0);
    Exit;
  end;
  if not FFLoadConfigToml(Text, Err) then
  begin
    MessageDlg('config.toml could not be read: ' + Err, mtError,
      [mbOk], 0);
    Exit;
  end;
  Spec := FFSpecJoin(Vendor, Model);
  Text := FFSetTopLevel(Text, 'provider', Spec);
  if not FFSaveConfigToml(Text, Err) then
  begin
    MessageDlg('config.toml could not be saved: ' + Err, mtError,
      [mbOk], 0);
    Exit;
  end;
  FConfig := Text;
  FSelSpec := Spec;
  MessageDlg('The brain will run ' + Spec + ' from the next connect on.',
    mtInformation, [mbOk], 0);
end;

procedure TFFBrainForm.AddServerClicked(Sender: TObject);
var
  Vendor, Url, Text, Err: string;
  ClearTextOk: Boolean;
begin
  Vendor := Trim(LowerCase(edtNewVendor.Text));
  Url := Trim(edtNewUrl.Text);
  if (Vendor = '') or (Url = '') then
  begin
    MessageDlg('Fill in both the vendor and the base URL.', mtWarning,
      [mbOk], 0);
    Exit;
  end;
  ClearTextOk :=
    GetEnvironmentVariable(FFAllowCleartextEnv) = '1';
  if not FFCheckBaseUrl(Vendor, Url, ClearTextOk, Err) then
  begin
    MessageDlg(Err, mtWarning, [mbOk], 0);
    Exit;
  end;
  if not FFLoadConfigToml(Text, Err) then
  begin
    MessageDlg('config.toml could not be read: ' + Err, mtError,
      [mbOk], 0);
    Exit;
  end;
  Text := FFSetBaseUrl(Text, Vendor, Url);
  if not FFSaveConfigToml(Text, Err) then
  begin
    MessageDlg('config.toml could not be saved: ' + Err, mtError,
      [mbOk], 0);
    Exit;
  end;
  FConfig := Text;
  RefreshVendors;
  cboVendor.ItemIndex := VendorIndexOf(Vendor);
  edtNewVendor.Text := '';
  edtNewUrl.Text := '';
  MessageDlg('Server added: ' + Vendor + ' -> ' + Url +
    '. Fetch its models and pick one.', mtInformation, [mbOk], 0);
end;

procedure FFShowBrain(const ASettings: TFFAppSettings);
var
  Dlg: TFFBrainForm;
begin
  Dlg := TFFBrainForm.Create(nil);
  try
    Dlg.Seed(ASettings);
    Dlg.ShowModal;
  finally
    Dlg.Free;
  end;
end;

end.