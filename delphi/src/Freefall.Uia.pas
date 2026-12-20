unit Freefall.Uia;

{ UI Automation elements to the core's normalized accessibility nodes:
  control ids and roles, the cached property ids, value-read rules, the
  frame-rect mapping, locate (re-identification of a table element among the
  live tree) and the action plan without the pointer (UiaAct / plan_act).
  Pure: the real IUIAutomation backend reads properties into TFFUiaElement
  and hands them here, so the mapping and the privacy rules are testable on
  any OS. Port of clients/windows/src/uia.rs. }

interface

uses
  System.SysUtils, Freefall.Protocol.Types, Freefall.Privacy, Freefall.Backend;

const
  { UIA_*ControlTypeId values. }
  FFCTL_BUTTON = 50000;
  FFCTL_CHECK_BOX = 50002;
  FFCTL_COMBO_BOX = 50003;
  FFCTL_EDIT = 50004;
  FFCTL_HYPERLINK = 50005;
  FFCTL_IMAGE = 50006;
  FFCTL_LIST_ITEM = 50007;
  FFCTL_MENU_ITEM = 50011;
  FFCTL_RADIO_BUTTON = 50013;
  FFCTL_SLIDER = 50015;
  FFCTL_SPINNER = 50016;
  FFCTL_TAB_ITEM = 50019;
  FFCTL_TEXT = 50020;
  FFCTL_TREE_ITEM = 50024;
  FFCTL_DATA_ITEM = 50029;
  FFCTL_DOCUMENT = 50030;
  FFCTL_SPLIT_BUTTON = 50031;
  FFCTL_WINDOW = 50032;

  { UIA_*PropertyId values the backend's one cache request holds. The value
    (ValuePattern.Value) is deliberately not cached: it is read afterwards for
    text fields only, and never for a password field or anything under it. }
  FFPROP_BOUNDING_RECTANGLE = 30001;
  FFPROP_PROCESS_ID = 30002;
  FFPROP_CONTROL_TYPE = 30003;
  FFPROP_NAME = 30005;
  FFPROP_IS_ENABLED = 30010;
  FFPROP_AUTOMATION_ID = 30011;
  FFPROP_HELP_TEXT = 30013;
  FFPROP_IS_PASSWORD = 30019;

  { The cached property ids, in the order the backend requests them. }
  FFCachedProperties: array[0..7] of Integer = (
    FFPROP_BOUNDING_RECTANGLE, FFPROP_PROCESS_ID, FFPROP_CONTROL_TYPE,
    FFPROP_NAME, FFPROP_IS_ENABLED, FFPROP_AUTOMATION_ID, FFPROP_HELP_TEXT,
    FFPROP_IS_PASSWORD);

  { Longest field value put in an element table. }
  FFMaxValueChars = 200;

type
  { Answers the start time of a pid (GetProcessTimes), so each node carries
    the app instance it belongs to; False when the pid is gone or unknown. }
  TFFStartLookup = reference to function(APid: Cardinal;
    out AStartTime: UInt64): Boolean;

  { The control patterns an element supports, asked at act time. }
  TFFPatterns = record
    Invoke: Boolean;
    Toggle: Boolean;
    SelectionItem: Boolean;
    ExpandCollapse: Boolean;
    Value: Boolean;
    { LegacyIAccessiblePattern: classic Win32 controls that offer none of
      the patterns above still have a default action. }
    DefaultAction: Boolean;
  end;

  { The UIA properties the backend caches for each element. }
  TFFUiaElement = record
    { Index of the live element in the backend's store. }
    Handle: Integer;
    Patterns: TFFPatterns;
    ControlType: Integer;
    Name: string;
    AutomationId: string;
    HelpText: string;
    { ValuePattern.Value; never read for password fields. }
    HasValue: Boolean;
    Value: string;
    IsEnabled: Boolean;
    IsPassword: Boolean;
    ProcessId: Cardinal;
    { BoundingRectangle mapped to frame pixels by the backend. }
    Rect: TFFInt4;
    Children: TArray<TFFUiaElement>;
  end;

  { What the backend does through UI Automation for one action. }
  TFFUiaActKind = (uakInvoke, uakToggle, uakSelect, uakExpand,
    uakDefaultAction, uakFocus, uakSetValue);

  TFFUiaAct = record
    Kind: TFFUiaActKind;
    { For uakSetValue: the whole new value. }
    Value: string;
  end;

{ UIA control id to the core role name (uia.rs::role). }
function FFRole(AControlType: Integer): string;

{ Is the value of this element read for the table? Text fields and combo
  boxes only, never a password field, never anything under one. }
function FFReadsValue(AControlType: Integer; AIsPassword, AUnderPassword: Boolean): Boolean;

{ A field value as the table holds it: at most FFMaxValueChars characters. }
function FFClipValue(const AValue: string): string;

{ Some-string helper: the string when it has content, else ''. }
function FFNonEmpty(const S: string): string;

{ observed.via for a planned action. }
function FFUiaActVia(const AAct: TFFUiaAct): string;

{ One UIA element to one core ax node (uia.rs::to_ax). Password nodes never
  carry a value and never list children. }
function FFToAx(const AElement: TFFUiaElement;
  const AStart: TFFStartLookup): TFFAxNode;

{ A BoundingRectangle ([left, top, width, height] in screen pixels) to
  pixels of the frame that shows ARegion (global points) at AFrame size. }
procedure FFFrameRect(const AScreen, ARegion: TFFRect4; const AFrame: TFFUInt2;
  out AOut: TFFInt4);

{ The live element the session picked from the table: walked with the same
  rules as the table (other processes and password subtrees skipped), same
  role and names, rect within a pixel. False when it is gone. }
function FFLocate(const ARoots: TArray<TFFUiaElement>;
  const AElement: TFFAxElement; const AStart: TFFStartLookup;
  const ATarget: TFFTargetBinding; out AFound: TFFUiaElement): Boolean;

{ Pick the pattern for an action, without the pointer. AHasCurrent/
  ACurrentValue is the field's ValuePattern.Value read just before (never for
  a password field); typed text is appended to it. ABackground is the session
  mode: in Background mode actions whose whole point is focusing are refused
  with a recoverable background_focus error. Invoke/SetValue still run. }
function FFPlanAct(const AElement: TFFUiaElement; const AAction: TFFAxAction;
  const AHasCurrent: Boolean; const ACurrentValue: string;
  ABackground: Boolean; out AAct: TFFUiaAct; out AErr: string): Boolean;

implementation

function FFRole(AControlType: Integer): string;
begin
  case AControlType of
    FFCTL_BUTTON, FFCTL_SPLIT_BUTTON:
      Result := 'button';
    FFCTL_EDIT:
      Result := 'field';
    { A whole page or document: not a text field for the focus floor. }
    FFCTL_DOCUMENT:
      Result := 'document';
    FFCTL_HYPERLINK:
      Result := 'link';
    FFCTL_TAB_ITEM:
      Result := 'tab';
    FFCTL_MENU_ITEM:
      Result := 'menuitem';
    FFCTL_DATA_ITEM:
      Result := 'cell';
    FFCTL_LIST_ITEM, FFCTL_TREE_ITEM:
      Result := 'row';
    FFCTL_CHECK_BOX:
      Result := 'checkbox';
    FFCTL_RADIO_BUTTON:
      Result := 'radio';
    FFCTL_COMBO_BOX:
      Result := 'combobox';
    FFCTL_SLIDER, FFCTL_SPINNER:
      Result := 'slider';
    FFCTL_TEXT:
      Result := 'text';
    FFCTL_IMAGE:
      Result := 'image';
    FFCTL_WINDOW:
      Result := 'window';
  else
    Result := 'group';
  end;
end;

function FFReadsValue(AControlType: Integer;
  AIsPassword, AUnderPassword: Boolean): Boolean;
begin
  Result := False;
  if AIsPassword or AUnderPassword then
    Exit;
  Result := (AControlType = FFCTL_EDIT) or (AControlType = FFCTL_COMBO_BOX);
end;

function FFClipValue(const AValue: string): string;
begin
  if Length(AValue) <= FFMaxValueChars then
    Result := AValue
  else
    Result := Copy(AValue, 1, FFMaxValueChars);
end;

function FFNonEmpty(const S: string): string;
begin
  if Trim(S) <> '' then
    Result := S
  else
    Result := '';
end;

function FFUiaActVia(const AAct: TFFUiaAct): string;
begin
  case AAct.Kind of
    uakSetValue:
      Result := 'ax-value';
    uakFocus:
      Result := 'ax-focus';
  else
    Result := 'ax-press';
  end;
end;

function FFToAx(const AElement: TFFUiaElement;
  const AStart: TFFStartLookup): TFFAxNode;
var
  Node: TFFAxNode;
  StartTime: UInt64;
  I: Integer;
begin
  Node := Default(TFFAxNode);
  Node.Role := FFRole(AElement.ControlType);
  Node.Title := FFNonEmpty(AElement.Name);
  Node.LabelName := FFNonEmpty(AElement.HelpText);
  Node.Id := FFNonEmpty(AElement.AutomationId);
  if AElement.IsPassword then
    Node.Value := ''
  else if AElement.HasValue then
    Node.Value := AElement.Value;
  Node.Enabled := AElement.IsEnabled;
  Node.Secure := AElement.IsPassword;
  if AStart(AElement.ProcessId, StartTime) then
  begin
    Node.HasOwner := True;
    Node.Owner.Pid := AElement.ProcessId;
    Node.Owner.StartTime := StartTime;
  end;
  Node.Rect := AElement.Rect;
  if not AElement.IsPassword then
  begin
    SetLength(Node.Children, Length(AElement.Children));
    for I := 0 to High(AElement.Children) do
      Node.Children[I] := FFToAx(AElement.Children[I], AStart);
  end;
  Result := Node;
end;

{ Rust f64::round: half away from zero (Delphi Round is banker's). }
procedure FFIRound(AValue: Double; out ARounded: Int64);
begin
  if AValue >= 0 then
    ARounded := Int64(Trunc(AValue + 0.5))
  else
    ARounded := -Int64(Trunc(-AValue + 0.5));
end;

procedure FFFrameRect(const AScreen, ARegion: TFFRect4; const AFrame: TFFUInt2;
  out AOut: TFFInt4);
var
  SX, SY: Double;
begin
  SX := Double(AFrame[0]) / ARegion[2];
  SY := Double(AFrame[1]) / ARegion[3];
  FFIRound((AScreen[0] - ARegion[0]) * SX, AOut[0]);
  FFIRound((AScreen[1] - ARegion[1]) * SY, AOut[1]);
  FFIRound(AScreen[2] * SX, AOut[2]);
  FFIRound(AScreen[3] * SY, AOut[3]);
end;

function FFCloseRect(A, B: Int64): Boolean;
begin
  Result := Abs(A - B) <= 1;
end;

function FFLocateWalk(const AElement: TFFUiaElement;
  const ATableElement: TFFAxElement; const AStart: TFFStartLookup;
  const ATarget: TFFTargetBinding; out AFound: TFFUiaElement): Boolean;
var
  Bare: TFFUiaElement;
  Node: TFFAxNode;
  StartTime: UInt64;
  I: Integer;
begin
  Result := False;
  if AElement.IsPassword then
    Exit;
  if (AElement.ProcessId <> ATarget.Pid)
    or (not AStart(AElement.ProcessId, StartTime))
    or (StartTime <> ATarget.StartTime) then
    Exit;
  { Compare with an empty-children copy, as the Rust locate does. }
  Bare := AElement;
  SetLength(Bare.Children, 0);
  Node := FFToAx(Bare, AStart);
  if (Node.Role = ATableElement.Role)
    and (Node.Title = ATableElement.Title)
    and (Node.LabelName = ATableElement.LabelName)
    and (Node.Id = ATableElement.Id)
    and FFCloseRect(Node.Rect[0], ATableElement.X)
    and FFCloseRect(Node.Rect[1], ATableElement.Y)
    and FFCloseRect(Node.Rect[2], ATableElement.W)
    and FFCloseRect(Node.Rect[3], ATableElement.H) then
  begin
    AFound := AElement;
    Exit(True);
  end;
  for I := 0 to High(AElement.Children) do
    if FFLocateWalk(AElement.Children[I], ATableElement, AStart, ATarget,
        AFound) then
      Exit(True);
end;

function FFLocate(const ARoots: TArray<TFFUiaElement>;
  const AElement: TFFAxElement; const AStart: TFFStartLookup;
  const ATarget: TFFTargetBinding; out AFound: TFFUiaElement): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to High(ARoots) do
    if FFLocateWalk(ARoots[I], AElement, AStart, ATarget, AFound) then
      Exit(True);
end;

function FFPlanAct(const AElement: TFFUiaElement; const AAction: TFFAxAction;
  const AHasCurrent: Boolean; const ACurrentValue: string;
  ABackground: Boolean; out AAct: TFFUiaAct; out AErr: string): Boolean;
var
  IsField: Boolean;
  WantsFocus: Boolean;
begin
  AErr := '';
  AAct := Default(TFFUiaAct);
  if AElement.IsPassword then
  begin
    AErr := 'bad_command: secure text fields are never read or typed by element';
    Exit(False);
  end;
  IsField := (FFRole(AElement.ControlType) = 'field')
    or (FFRole(AElement.ControlType) = 'combobox')
    or (FFRole(AElement.ControlType) = 'document');
  if ABackground then
  begin
    { Press on a field plans to Focus (below): same refusal. }
    WantsFocus := (AAction.Kind = aakFocus)
      or ((AAction.Kind = aakPress) and IsField);
    if WantsFocus then
    begin
      AErr := 'background_focus: focusing would steal the foreground in '
        + 'Background mode; use coordinates or Drive mode';
      Exit(False);
    end;
  end;
  case AAction.Kind of
    aakFocus:
      AAct.Kind := uakFocus;
    aakPress:
      if AElement.Patterns.Invoke then
        AAct.Kind := uakInvoke
      else if AElement.Patterns.Toggle then
        AAct.Kind := uakToggle
      else if AElement.Patterns.SelectionItem then
        AAct.Kind := uakSelect
      else if AElement.Patterns.ExpandCollapse then
        AAct.Kind := uakExpand
      else if IsField then
        { "press #N" on a text field focuses it (the planner prompt says so). }
        AAct.Kind := uakFocus
      else if AElement.Patterns.DefaultAction then
        { Only when no modern pattern is there: one action, chosen here. }
        AAct.Kind := uakDefaultAction
      else
      begin
        AErr := 'bad_command: element has no press action';
        Exit(False);
      end;
  else
    if not AElement.Patterns.Value then
    begin
      AErr := 'bad_command: element takes no text';
      Exit(False);
    end;
    if not AHasCurrent then
    begin
      AErr := 'bad_command: could not read the current field value';
      Exit(False);
    end;
    AAct.Kind := uakSetValue;
    AAct.Value := ACurrentValue + AAction.Text;
  end;
  Result := True;
end;

end.