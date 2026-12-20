unit Freefall.Backend.Win.Ax;

{ UI Automation backend: the port of clients/windows/src/win/ax.rs on top of
  the pure layer in Freefall.Uia. One cached element tree per read: the root
  of every top-level window of the bound target, ElementFromHandleBuildCache
  with one cache request (control view, subtree, the FFCachedProperties set),
  then the pure to_ax mapping. Field values are read only for plain text
  fields; a password field, and anything under one, is never read.

  Acting never touches the pointer: InvokePattern, TogglePattern,
  SelectionItemPattern, ExpandCollapsePattern, ValuePattern.SetValue and
  SetFocus on the element the session picked from the table, and as the last
  press choice LegacyIAccessible DoDefaultAction. One action is chosen in
  FFPlanAct; never a password field.

  The COM declarations mirror the vtable order of the Windows SDK headers
  (verified against the windows crate 0.62.2 metadata): every method up to
  the last one used is declared, unused slots included, or the slot indices
  drift and the calls land on the wrong pointers. }

interface

uses
  Winapi.Windows, Winapi.ActiveX,
  Freefall.Protocol.Types, Freefall.Privacy, Freefall.Backend,
  Freefall.Uia, Freefall.Backend.Win.Probe;

const
  { Pattern ids and the cache setup ax.rs passes to the SDK. }
  FFInvokePatternId = 10000;
  FFValuePatternId = 10002;
  FFExpandCollapsePatternId = 10005;
  FFSelectionItemPatternId = 10010;
  FFTogglePatternId = 10015;
  FFLegacyIAccessiblePatternId = 10018;
  FFTreeScopeSubtree = 7;

  { Bounds of one read, so a huge app cannot stall the session. }
  FFMaxAxNodes = 3000;
  FFMaxAxDepth = 40;

  { The UIA class id (CUIAutomation), verbatim from the SDK. }
  CLSID_UIAutomation: TGUID = '{FF48DBA4-60EF-4201-AA87-54103EEF594E}';
  IID_UIAutomationInterface: TGUID = '{30CBE57D-D9D0-452A-AB13-7AC5AC4825EE}';

  { act-time state error: the pattern vanished between the re-query and the
    call. rust's and_then lands the same COM error here. }
  FFPatternMissingHr: HResult = HResult($8000FFFF);

  { Pattern interface ids for GetCurrentPatternAs: the caller receives an
    IUnknown and casts with `as`, which QueryInterfaces on the declared IID. }
  IID_UIAutomationInvokePattern: TGUID = '{FB377FBE-8EA6-46D5-9C73-6499642D3059}';
  IID_UIAutomationTogglePattern: TGUID = '{94CF8058-9B8D-4AB9-8BFD-4CD0A33C8C70}';
  IID_UIAutomationSelectionItemPattern: TGUID = '{A8EFA66A-0FDA-421A-9194-38021F3578EA}';
  IID_UIAutomationExpandCollapsePattern: TGUID = '{619BE086-1F4E-4EE4-BAFA-210128738730}';
  IID_UIAutomationValuePattern: TGUID = '{A94CD8B1-0844-4CD6-9D2D-640537AB39E9}';
  IID_UIAutomationLegacyIAccessiblePattern: TGUID = '{828055AD-355B-4435-86D5-3B51C14A9B1B}';

type
  { Bounding-rectangle slot shape (Win32 RECT). }
  TFFAxRect = record
    Left: Integer;
    Top: Integer;
    Right: Integer;
    Bottom: Integer;
  end;

  { declared first: only carries the FFCachedProperties ids by value. }
  IUIAutomationCondition = interface(IUnknown)
    ['{352FFBA8-0973-437C-A61F-F64CAFD81DF9}']
  end;

  { Cornerstone of the cache request the backend keeps. Declared to slot 8
    because SetTreeFilter (slot 8) is used: Clone..SetTreeFilter in vtable
    order. Getters of the unused slots are declared for the slot count. }
  IUIAutomationCacheRequest = interface(IUnknown)
    ['{B32A92B5-BC25-4078-9C08-D7EE95C48E03}']
    function AddProperty(APropertyId: Integer): HResult; stdcall;
    function AddPattern(APatternId: Integer): HResult; stdcall;
    function Clone(out AClone: IUIAutomationCacheRequest): HResult; stdcall;
    function TreeScope(out AScope: Integer): HResult; stdcall;
    function SetTreeScope(AScope: Integer): HResult; stdcall;
    function TreeFilter(out AFilter: IUIAutomationCondition): HResult; stdcall;
    function SetTreeFilter(const AFilter: IUIAutomationCondition): HResult; stdcall;
  end;

  { The cached-children list. GetElement yields IUnknown and the caller casts
    (QI) so the Element/Array pair does not reference each other cyclically. }
  IUIAutomationElementArray = interface(IUnknown)
    ['{14314595-B4BC-4055-95F2-58F2E42C9855}']
    function Length(out ALength: Cardinal): HResult; stdcall;
    function GetElement(AIndex: Integer; out AElement: IUnknown): HResult; stdcall;
  end;

  { The six patterns. Each carries the slots up to the one used, in the
    vtable order of UIAutomationCore.h / the crate. ValuePattern needs its
    first three; LegacyIAccessible slots 1..13 end at CurrentDefaultAction. }
  IUIAutomationInvokePattern = interface(IUnknown)
    ['{FB377FBE-8EA6-46D5-9C73-6499642D3059}']
    function Invoke: HResult; stdcall;
  end;

  IUIAutomationTogglePattern = interface(IUnknown)
    ['{94CF8058-9B8D-4AB9-8BFD-4CD0A33C8C70}']
    function Toggle: HResult; stdcall;
  end;

  IUIAutomationSelectionItemPattern = interface(IUnknown)
    ['{A8EFA66A-0FDA-421A-9194-38021F3578EA}']
    function Select: HResult; stdcall;
  end;

  IUIAutomationExpandCollapsePattern = interface(IUnknown)
    ['{619BE086-1F4E-4EE4-BAFA-210128738730}']
    function Expand: HResult; stdcall;
  end;

  IUIAutomationValuePattern = interface(IUnknown)
    ['{A94CD8B1-0844-4CD6-9D2D-640537AB39E9}']
    function SetValue(const AValue: PWideChar): HResult; stdcall;
    function CurrentValue(out AValue: PWideChar): HResult; stdcall;
    function CurrentIsReadOnly(out AReadOnly: Integer): HResult; stdcall;
  end;

  IUIAutomationLegacyIAccessiblePattern = interface(IUnknown)
    ['{828055AD-355B-4435-86D5-3B51C14A9B1B}']
    function Select: HResult; stdcall;
    function DoDefaultAction: HResult; stdcall;
    function SetValue(const AValue: PWideChar): HResult; stdcall;
    function CurrentChildId(out AChildId: Integer): HResult; stdcall;
    function CurrentName(out AName: PWideChar): HResult; stdcall;
    function CurrentValue(out AValue: PWideChar): HResult; stdcall;
    function CurrentDescription(out ADescription: PWideChar): HResult; stdcall;
    function CurrentRole(out ARole: Cardinal): HResult; stdcall;
    function CurrentState(out AState: Cardinal): HResult; stdcall;
    function CurrentHelp(out AHelp: PWideChar): HResult; stdcall;
    function CurrentKeyboardShortcut(out AShortcut: PWideChar): HResult; stdcall;
    function GetCurrentSelection(out ASelection: IUnknown): HResult; stdcall;
    function CurrentDefaultAction(out AAction: PWideChar): HResult; stdcall;
  end;

  { The element: every slot up to CachedProviderDescription (the last cached
    one the tree reads) is declared, in the vtable order of the SDK header.
    GetClickablePoint comes after and is unused, so it stays out. }
  IUIAutomationElement = interface(IUnknown)
    ['{D22108AA-8AC5-49A5-837B-37BBB3D7591E}']
    function SetFocus: HResult; stdcall;
    function GetRuntimeId(out ARuntimeId: Pointer): HResult; stdcall;
    function FindFirst(const ACondition: IUIAutomationCondition;
      out AFound: IUIAutomationElement): HResult; stdcall;
    function FindAll(const ACondition: IUIAutomationCondition;
      out AFound: IUIAutomationElement): HResult; stdcall;
    function FindFirstBuildCache(const ACondition: IUIAutomationCondition;
      const ACache: IUIAutomationCacheRequest;
      out AFound: IUIAutomationElement): HResult; stdcall;
    function FindAllBuildCache(const ACondition: IUIAutomationCondition;
      const ACache: IUIAutomationCacheRequest;
      out AFound: IUIAutomationElement): HResult; stdcall;
    function BuildUpdatedCache(const ACache: IUIAutomationCacheRequest): HResult; stdcall;
    function GetCurrentPropertyValue(APropertyId: Integer;
      out AValue: Pointer): HResult; stdcall;
    function GetCurrentPropertyValueEx(APropertyId: Integer; AIgnoreDefault: Integer;
      out AValue: Pointer): HResult; stdcall;
    function GetCachedPropertyValue(APropertyId: Integer;
      out AValue: Pointer): HResult; stdcall;
    function GetCachedPropertyValueEx(APropertyId: Integer; AIgnoreDefault: Integer;
      out AValue: Pointer): HResult; stdcall;
    function GetCurrentPatternAs(APatternId: Integer; ARiid: PGUID;
      out APattern: IUnknown): HResult; stdcall;
    function GetCachedPatternAs(APatternId: Integer; ARiid: PGUID;
      out APattern: IUnknown): HResult; stdcall;
    function GetCurrentPattern(APatternId: Integer;
      out APattern: Pointer): HResult; stdcall;
    function GetCachedPattern(APatternId: Integer;
      out APattern: Pointer): HResult; stdcall;
    function GetCachedParent(out AParent: IUIAutomationElement): HResult; stdcall;
    function GetCachedChildren(out AChildren: IUIAutomationElementArray): HResult; stdcall;
    function CurrentProcessId(out AId: Integer): HResult; stdcall;
    function CurrentControlType(out AType: Integer): HResult; stdcall;
    function CurrentLocalizedControlType(out AText: PWideChar): HResult; stdcall;
    function CurrentName(out AText: PWideChar): HResult; stdcall;
    function CurrentAcceleratorKey(out AText: PWideChar): HResult; stdcall;
    function CurrentAccessKey(out AText: PWideChar): HResult; stdcall;
    function CurrentHasKeyboardFocus(out AFlag: Integer): HResult; stdcall;
    function CurrentIsKeyboardFocusable(out AFlag: Integer): HResult; stdcall;
    function CurrentIsEnabled(out AFlag: Integer): HResult; stdcall;
    function CurrentAutomationId(out AText: PWideChar): HResult; stdcall;
    function CurrentClassName(out AText: PWideChar): HResult; stdcall;
    function CurrentHelpText(out AText: PWideChar): HResult; stdcall;
    function CurrentCulture(out AText: PWideChar): HResult; stdcall;
    function CurrentIsControlElement(out AFlag: Integer): HResult; stdcall;
    function CurrentIsContentElement(out AFlag: Integer): HResult; stdcall;
    function CurrentIsPassword(out AFlag: Integer): HResult; stdcall;
    function CurrentNativeWindowHandle(out AHandle: HWND): HResult; stdcall;
    function CurrentItemType(out AText: PWideChar): HResult; stdcall;
    function CurrentIsOffscreen(out AFlag: Integer): HResult; stdcall;
    function CurrentOrientation(out AValue: Integer): HResult; stdcall;
    function CurrentFrameworkId(out AText: PWideChar): HResult; stdcall;
    function CurrentIsRequiredForForm(out AFlag: Integer): HResult; stdcall;
    function CurrentItemStatus(out AText: PWideChar): HResult; stdcall;
    function CurrentBoundingRectangle(out ARect: TFFAxRect): HResult; stdcall;
    function CurrentLabeledBy(out AElement: IUIAutomationElement): HResult; stdcall;
    function CurrentAriaRole(out AText: PWideChar): HResult; stdcall;
    function CurrentAriaProperties(out AText: PWideChar): HResult; stdcall;
    function CurrentIsDataValidForForm(out AFlag: Integer): HResult; stdcall;
    function CurrentControllerFor(out AElement: IUIAutomationElement): HResult; stdcall;
    function CurrentDescribedBy(out AElement: IUIAutomationElement): HResult; stdcall;
    function CurrentFlowsTo(out AElement: IUIAutomationElement): HResult; stdcall;
    function CurrentProviderDescription(out AText: PWideChar): HResult; stdcall;
    function CachedProcessId(out AId: Integer): HResult; stdcall;
    function CachedControlType(out AType: Integer): HResult; stdcall;
    function CachedLocalizedControlType(out AText: PWideChar): HResult; stdcall;
    function CachedName(out AText: PWideChar): HResult; stdcall;
    function CachedAcceleratorKey(out AText: PWideChar): HResult; stdcall;
    function CachedAccessKey(out AText: PWideChar): HResult; stdcall;
    function CachedHasKeyboardFocus(out AFlag: Integer): HResult; stdcall;
    function CachedIsKeyboardFocusable(out AFlag: Integer): HResult; stdcall;
    function CachedIsEnabled(out AFlag: Integer): HResult; stdcall;
    function CachedAutomationId(out AText: PWideChar): HResult; stdcall;
    function CachedClassName(out AText: PWideChar): HResult; stdcall;
    function CachedHelpText(out AText: PWideChar): HResult; stdcall;
    function CachedCulture(out AText: PWideChar): HResult; stdcall;
    function CachedIsControlElement(out AFlag: Integer): HResult; stdcall;
    function CachedIsContentElement(out AFlag: Integer): HResult; stdcall;
    function CachedIsPassword(out AFlag: Integer): HResult; stdcall;
    function CachedNativeWindowHandle(out AHandle: HWND): HResult; stdcall;
    function CachedItemType(out AText: PWideChar): HResult; stdcall;
    function CachedIsOffscreen(out AFlag: Integer): HResult; stdcall;
    function CachedOrientation(out AValue: Integer): HResult; stdcall;
    function CachedFrameworkId(out AText: PWideChar): HResult; stdcall;
    function CachedIsRequiredForForm(out AFlag: Integer): HResult; stdcall;
    function CachedItemStatus(out AText: PWideChar): HResult; stdcall;
    function CachedBoundingRectangle(out ARect: TFFAxRect): HResult; stdcall;
    function CachedLabeledBy(out AElement: IUIAutomationElement): HResult; stdcall;
    function CachedAriaRole(out AText: PWideChar): HResult; stdcall;
    function CachedAriaProperties(out AText: PWideChar): HResult; stdcall;
    function CachedIsDataValidForForm(out AFlag: Integer): HResult; stdcall;
    function CachedControllerFor(out AElement: IUIAutomationElement): HResult; stdcall;
    function CachedDescribedBy(out AElement: IUIAutomationElement): HResult; stdcall;
    function CachedFlowsTo(out AElement: IUIAutomationElement): HResult; stdcall;
    function CachedProviderDescription(out AText: PWideChar): HResult; stdcall;
  end;

  { The automation factory: declared up to CreateCacheRequest (slot 19);
    everything after it stays unused and undeclared. }
  IUIAutomation = interface(IUnknown)
    ['{30CBE57D-D9D0-452A-AB13-7AC5AC4825EE}']
    function CompareElements(const AElementA, AElementB: IUIAutomationElement;
      out AAreEqual: Integer): HResult; stdcall;
    function CompareRuntimeIds(AArrayA, AArrayB: Pointer;
      out AAreEqual: Integer): HResult; stdcall;
    function GetRootElement(out AElement: IUIAutomationElement): HResult; stdcall;
    function ElementFromHandle(AHandle: HWND;
      out AElement: IUIAutomationElement): HResult; stdcall;
    function ElementFromPoint(APoint: TPoint;
      out AElement: IUIAutomationElement): HResult; stdcall;
    function GetFocusedElement(
      out AElement: IUIAutomationElement): HResult; stdcall;
    function GetRootElementBuildCache(
      out AElement: IUIAutomationElement): HResult; stdcall;
    function ElementFromHandleBuildCache(AHandle: HWND;
      const ACache: IUIAutomationCacheRequest;
      out AElement: IUIAutomationElement): HResult; stdcall;
    function ElementFromPointBuildCache(APoint: TPoint;
      const ACache: IUIAutomationCacheRequest;
      out AElement: IUIAutomationElement): HResult; stdcall;
    function GetFocusedElementBuildCache(const ACache: IUIAutomationCacheRequest;
      out AElement: IUIAutomationElement): HResult; stdcall;
    function CreateTreeWalker(out AWalker: Pointer): HResult; stdcall;
    function ControlViewWalker(out AWalker: Pointer): HResult; stdcall;
    function ContentViewWalker(out AWalker: Pointer): HResult; stdcall;
    function RawViewWalker(out AWalker: Pointer): HResult; stdcall;
    function RawViewCondition(out ACondition: Pointer): HResult; stdcall;
    function ControlViewCondition(out ACondition: IUIAutomationCondition): HResult; stdcall;
    function ContentViewCondition(out ACondition: IUIAutomationCondition): HResult; stdcall;
    function CreateCacheRequest(out ACache: IUIAutomationCacheRequest): HResult; stdcall;
  end;

  { The live backend. Tree walks the bound target's windows topmost first and
    builds one cached subtree per window; Act re-finds the picked element in
    the last tree (FFLocate), then drives the pattern plan without the
    pointer. Elements of the last read stay in FStore for Act. }
  TFFWinAx = class(TInterfacedObject, IFFAccessibility)
  private
    FBackground: Boolean;
    FUia: IUIAutomation;
    FCache: IUIAutomationCacheRequest;
    { Live elements of the last read, indexed by TFFUiaElement.Handle. }
    FStore: TArray<IUIAutomationElement>;
    { The last read's pure elements, what Act walks with FFLocate. }
    FLast: TArray<TFFUiaElement>;
    function ReadElement(const AElement: IUIAutomationElement;
      AUnderPassword: Boolean; ADepth: Integer; out AOut: TFFUiaElement;
      out AErr: string): Boolean;
    function PatternsOf(const AElement: IUIAutomationElement): TFFPatterns;
    function MapRects(var AElement: TFFUiaElement; const ARegion: TFFRect4;
      const AFrame: TFFUInt2): Boolean;
  public
    constructor Create(ABackground: Boolean);
    function Tree(ATarget: TFFTargetBinding; const ARegion: TFFRect4;
      const AFrame: TFFUInt2; out ANodes: TArray<TFFAxNode>;
      out AErr: string): Boolean;
    function Act(ATarget: TFFTargetBinding; const AElement: TFFAxElement;
      const AAction: TFFAxAction; out AVia: string;
      out AErr: string): Boolean;
  end;

{ The backend factory. AErr is set when COM initialization or the UIA
  instance cannot be created; the returned interface is nil then. }
function FFMakeWinAx(ABackground: Boolean; out AErr: string): IFFAccessibility;

implementation

uses
  System.SysUtils;

{ One process-creation-time query per pid per enumeration pass: ax.rs
  memoizes inside one pass, FFStartTimeRaw does not memoize across passes
  (FFStartTimeRaw's own comment says why). Tree and Act each start from a
  clean list, so a pid that died mid-read is answered by its fresh instance. }
type
  TFFStartMemoEntry = record
    Pid: Cardinal;
    StartTime: UInt64;
    Found: Boolean;
  end;

var
  FFStartMemo: TArray<TFFStartMemoEntry>;

function FFStartTimeMemo(APid: Cardinal; out AStartTime: UInt64): Boolean;
var
  I: Integer;
begin
  for I := 0 to High(FFStartMemo) do
    if FFStartMemo[I].Pid = APid then
    begin
      AStartTime := FFStartMemo[I].StartTime;
      Result := FFStartMemo[I].Found;
      Exit;
    end;
  Result := FFStartTimeRaw(APid, AStartTime);
  I := Length(FFStartMemo);
  SetLength(FFStartMemo, I + 1);
  FFStartMemo[I].Pid := APid;
  FFStartMemo[I].StartTime := AStartTime;
  FFStartMemo[I].Found := Result;
end;

procedure FFStartMemoClear;
begin
  SetLength(FFStartMemo, 0);
end;

{ "uia: <what>: <error>" (ax.rs err()): the what, then the Win32 text of the
  HRESULT. }
function FFComErr(const AWhat: string; AHR: HResult): string;
var
  Buf: array[0..255] of WideChar;
  Len: DWORD;
begin
  Result := 'uia: ' + AWhat + ': ';
  Len := FormatMessage(FORMAT_MESSAGE_FROM_SYSTEM or FORMAT_MESSAGE_IGNORE_INSERTS,
    nil, AHR and $FFFF, LANG_NEUTRAL, @Buf, Length(Buf), nil);
  if Len = 0 then
    Result := Result + 'HRESULT ' + IntToHex(Cardinal(AHR), 8)
  else
    Result := Result + Trim(string(PWideChar(@Buf)));
end;

{ A BSTR for a SetValue call (ax.rs uses BSTR::from): SysAllocString so the
  callee may SysFreeString it; never nil, even for ''. }
function FFBstrFrom(const S: string): PWideChar;
begin
  Result := SysAllocString(PWideChar(S));
end;

{ A BSTR value from the UIA call as a Delphi string. Empty string out reads
  as ''; a nil pointer (failed or absent slot) reads as ''. }
function FFStrFromBStr(const AP: PWideChar): string;
begin
  if AP = nil then
    Result := ''
  else
    Result := PWideChar(AP);
end;

{ GetCurrentPatternAs into an IUnknown local: typed pattern variables cannot
  go into an out IUnknown formal (E2033), so the caller casts with `as`
  (QueryInterface on the interface's declared IID). nil wins when the
  element offers no such pattern (is_ok() parity). }
function FFQueryPattern(const AElement: IUIAutomationElement;
  APatternId: Integer; const AIID: TGUID): IUnknown;
var
  L: TGUID;
  U: IUnknown;
begin
  L := AIID;
  U := nil;
  if Failed(AElement.GetCurrentPatternAs(APatternId, @L, U)) then
    U := nil;
  Result := U;
end;

{ The six pattern probes of ax.rs::patterns: failures mean "not supported";
  LegacyIAccessible additionally needs a non-empty CurrentDefaultAction. }
function TFFWinAx.PatternsOf(const AElement: IUIAutomationElement): TFFPatterns;
var
  U: IUnknown;
  B: PWideChar;
  L: IUIAutomationLegacyIAccessiblePattern;
begin
  Result.Invoke := FFQueryPattern(AElement, FFInvokePatternId,
    IID_UIAutomationInvokePattern) <> nil;
  Result.Toggle := FFQueryPattern(AElement, FFTogglePatternId,
    IID_UIAutomationTogglePattern) <> nil;
  Result.SelectionItem := FFQueryPattern(AElement, FFSelectionItemPatternId,
    IID_UIAutomationSelectionItemPattern) <> nil;
  Result.ExpandCollapse := FFQueryPattern(AElement, FFExpandCollapsePatternId,
    IID_UIAutomationExpandCollapsePattern) <> nil;
  Result.Value := FFQueryPattern(AElement, FFValuePatternId,
    IID_UIAutomationValuePattern) <> nil;
  Result.DefaultAction := False;
  U := FFQueryPattern(AElement, FFLegacyIAccessiblePatternId,
    IID_UIAutomationLegacyIAccessiblePattern);
  if U <> nil then
  begin
    L := U as IUIAutomationLegacyIAccessiblePattern;
    if Succeeded(L.CurrentDefaultAction(B)) then
    begin
      Result.DefaultAction := Length(FFStrFromBStr(B)) > 0;
      SysFreeString(B);
    end;
  end;
end;

{ One live element to the pure struct (ax.rs::read): cached getters only;
  on a failed read the ax.rs unwrap_or defaults apply - control type 0
  (drops out of the control list), is_password True (treat as secret),
  enabled False, pid 0. The value is read only when FFReadsValue allows. }
function TFFWinAx.ReadElement(const AElement: IUIAutomationElement;
  AUnderPassword: Boolean; ADepth: Integer; out AOut: TFFUiaElement;
  out AErr: string): Boolean;
var
  L: IUIAutomationElementArray;
  R: TFFAxRect;
  B: PWideChar;
  V: PWideChar;
  U: IUnknown;
  VP: IUIAutomationValuePattern;
  Child: TFFUiaElement;
  Kids: TArray<TFFUiaElement>;
  Idx: Integer;
  N: Cardinal;
  Ctl: Integer;
  Pid: Integer;
begin
  AErr := '';
  AOut := Default(TFFUiaElement);
  AOut.Handle := Length(FStore);
  AOut.ControlType := 0;
  AOut.IsPassword := True; { unknown: treat as secret }
  AOut.IsEnabled := False;
  AOut.ProcessId := 0;

  R.Left := 0; R.Top := 0; R.Right := 0; R.Bottom := 0;
  if Succeeded(AElement.CachedBoundingRectangle(R)) then
  begin
    AOut.Rect[0] := R.Left;
    AOut.Rect[1] := R.Top;
    AOut.Rect[2] := R.Right - R.Left;
    AOut.Rect[3] := R.Bottom - R.Top;
  end;

  if Succeeded(AElement.CachedControlType(Ctl)) then
    AOut.ControlType := Ctl;

  if Succeeded(AElement.CachedIsPassword(Idx)) then
    AOut.IsPassword := Idx <> 0;

  if Succeeded(AElement.CachedIsEnabled(Idx)) then
    AOut.IsEnabled := Idx <> 0;

  if Succeeded(AElement.CachedProcessId(Pid)) then
    AOut.ProcessId := Pid;

  if Succeeded(AElement.CachedName(B)) then
  begin
    AOut.Name := FFStrFromBStr(B);
    SysFreeString(B);
  end;
  if Succeeded(AElement.CachedAutomationId(B)) then
  begin
    AOut.AutomationId := FFStrFromBStr(B);
    SysFreeString(B);
  end;
  if Succeeded(AElement.CachedHelpText(B)) then
  begin
    AOut.HelpText := FFStrFromBStr(B);
    SysFreeString(B);
  end;

  { The store slot the pure element's Handle names (ax.rs pushes after
    assigning handle: self.store.len()). }
  Idx := Length(FStore);
  SetLength(FStore, Idx + 1);
  FStore[Idx] := AElement;

  if FFReadsValue(AOut.ControlType, AOut.IsPassword, AUnderPassword) then
  begin
    U := FFQueryPattern(AElement, FFValuePatternId, IID_UIAutomationValuePattern);
    if U <> nil then
    begin
      VP := U as IUIAutomationValuePattern;
      V := nil;
      if Succeeded(VP.CurrentValue(V)) then
      begin
        AOut.HasValue := True;
        AOut.Value := FFClipValue(FFStrFromBStr(V));
        SysFreeString(V);
      end;
    end;
  end;

  if (ADepth < FFMaxAxDepth) and (Length(FStore) < FFMaxAxNodes) then
  begin
    L := nil;
    { Some providers answer success without filling the array (seen live).
      Length() on a nil interface would crash, so no children are read. }
    if Succeeded(AElement.GetCachedChildren(L)) and (L <> nil) then
    begin
      N := 0;
      L.Length(N); { failed read stays 0, as unwrap_or(0) }
      Idx := 0;
      while (Cardinal(Idx) < N) and (Length(FStore) < FFMaxAxNodes) do
      begin
        U := nil;
        if Succeeded(L.GetElement(Idx, U)) and (U <> nil) then
        begin
          Child := Default(TFFUiaElement);
          AErr := '';
          if not ReadElement(U as IUIAutomationElement,
              AUnderPassword or AOut.IsPassword, ADepth + 1, Child, AErr) then
            Exit(False);
          SetLength(Kids, Length(Kids) + 1);
          Kids[High(Kids)] := Child;
        end;
        Inc(Idx);
      end;
      if Length(Kids) > 0 then
        AOut.Children := Kids;
    end;
  end;
  Result := True;
end;

{ ax.rs map_rects: screen rect to the pixels of the frame showing ARegion. }
function TFFWinAx.MapRects(var AElement: TFFUiaElement; const ARegion: TFFRect4;
  const AFrame: TFFUInt2): Boolean;
var
  Scr: TFFRect4;
  I: Integer;
begin
  Scr[0] := AElement.Rect[0];
  Scr[1] := AElement.Rect[1];
  Scr[2] := AElement.Rect[2];
  Scr[3] := AElement.Rect[3];
  FFFrameRect(Scr, ARegion, AFrame, AElement.Rect);
  Result := True;
  for I := 0 to High(AElement.Children) do
    if not MapRects(AElement.Children[I], ARegion, AFrame) then
      Exit(False);
end;

function TFFWinAx.Tree(ATarget: TFFTargetBinding; const ARegion: TFFRect4;
  const AFrame: TFFUInt2; out ANodes: TArray<TFFAxNode>;
  out AErr: string): Boolean;
var
  Wins: TArray<TFFWindowEntry>;
  Order: TArray<TFFPaintEntry>;
  I: Integer;
  Owner: TFFOwner;
  Root: IUIAutomationElement;
  E: TFFUiaElement;
  Hr: HResult;
  StartTime: UInt64;
begin
  AErr := '';
  ANodes := nil;
  SetLength(FStore, 0);
  SetLength(FLast, 0);
  FFStartMemoClear;

  if (not FFStartTimeRaw(ATarget.Pid, StartTime))
    or (StartTime <> ATarget.StartTime) then
  begin
    AErr := 'uia: the target app exited';
    Exit(False);
  end;

  { Only the target's own top-level windows: no other process is read.
    Paint order, bottom first; iterate topmost first (ax.rs .rev()). }
  Wins := FFWindows;
  FFPaintOrder(Wins, ATarget, Order);
  for I := High(Order) downto 0 do
  begin
    { Re-check the owner here: a Store app frame belongs to the app's own
      process through its CoreWindow child; the owner may have moved since
      the list was taken. }
    Owner := FFOwnerOf(NativeInt(Order[I].Hwnd));
    if Owner.Pid <> ATarget.Pid then
      Continue; { changed owner between the list and the read }
    Hr := FUia.ElementFromHandleBuildCache(Owner.Hwnd, FCache, Root);
    if Failed(Hr) or (Root = nil) then
      Continue; { closed between the list and the read }
    if not ReadElement(Root, False, 0, E, AErr) then
      Exit(False);
    MapRects(E, ARegion, AFrame);
    SetLength(FLast, Length(FLast) + 1);
    FLast[High(FLast)] := E;
  end;

  { to_ax for every root (ax.rs passes the memoized start lookup). }
  SetLength(ANodes, Length(FLast));
  for I := 0 to High(FLast) do
    ANodes[I] := FFToAx(FLast[I], FFStartTimeMemo);
  Result := True;
end;

function TFFWinAx.Act(ATarget: TFFTargetBinding; const AElement: TFFAxElement;
  const AAction: TFFAxAction; out AVia: string; out AErr: string): Boolean;
var
  Found: TFFUiaElement;
  Live: IUIAutomationElement;
  U: IUnknown;
  Pat: IUIAutomationValuePattern;
  B: PWideChar;
  ReadOnly: Integer;
  Act: TFFUiaAct;
  Hr: HResult;
  HasCurrent: Boolean;
  CurrentValue: string;
begin
  AVia := '';
  AErr := '';
  HasCurrent := False;
  CurrentValue := '';
  FFStartMemoClear;

  if not FFLocate(FLast, AElement, FFStartTimeMemo, ATarget, Found) then
  begin
    AErr := 'stale_target';
    Exit(False);
  end;
  if (Found.Handle < 0) or (Found.Handle >= Length(FStore)) then
  begin
    AErr := 'stale_target';
    Exit(False);
  end;
  Live := FStore[Found.Handle];
  { Patterns re-queried at act time (ax.rs): the read may be older. }
  Found.Patterns := PatternsOf(Live);

  { The current text to append to (aakInsert, never a password field - plan
    act refuses those before anything is read or written). }
  if (AAction.Kind = aakInsert) and (not Found.IsPassword) then
  begin
    U := FFQueryPattern(Live, FFValuePatternId, IID_UIAutomationValuePattern);
    if U <> nil then
    begin
      Pat := U as IUIAutomationValuePattern;
      ReadOnly := 1; { call failure reads as read-only, ax.rs unwrap_or(true) }
      if Failed(Pat.CurrentIsReadOnly(ReadOnly)) or (ReadOnly <> 0) then
      begin
        AErr := 'bad_command: the field is read-only';
        Exit(False);
      end;
      B := nil;
      if Succeeded(Pat.CurrentValue(B)) then
      begin
        HasCurrent := True;
        CurrentValue := FFStrFromBStr(B);
        SysFreeString(B);
      end;
    end;
  end;

  if not FFPlanAct(Found, AAction, HasCurrent, CurrentValue, FBackground,
      Act, AErr) then
    Exit(False);

  { One action, chosen in FFPlanAct. A missing pattern here is a race with
    the re-query above; FFPatternMissing marks it as an internal error. }
  Hr := FFPatternMissingHr;
  case Act.Kind of
    uakInvoke:
      begin
        U := FFQueryPattern(Live, FFInvokePatternId, IID_UIAutomationInvokePattern);
        if U <> nil then
          Hr := (U as IUIAutomationInvokePattern).Invoke;
      end;
    uakToggle:
      begin
        U := FFQueryPattern(Live, FFTogglePatternId, IID_UIAutomationTogglePattern);
        if U <> nil then
          Hr := (U as IUIAutomationTogglePattern).Toggle;
      end;
    uakSelect:
      begin
        U := FFQueryPattern(Live, FFSelectionItemPatternId,
          IID_UIAutomationSelectionItemPattern);
        if U <> nil then
          Hr := (U as IUIAutomationSelectionItemPattern).Select;
      end;
    uakExpand:
      begin
        U := FFQueryPattern(Live, FFExpandCollapsePatternId,
          IID_UIAutomationExpandCollapsePattern);
        if U <> nil then
          Hr := (U as IUIAutomationExpandCollapsePattern).Expand;
      end;
    uakDefaultAction:
      begin
        U := FFQueryPattern(Live, FFLegacyIAccessiblePatternId,
          IID_UIAutomationLegacyIAccessiblePattern);
        if U <> nil then
          Hr := (U as IUIAutomationLegacyIAccessiblePattern).DoDefaultAction;
      end;
    uakFocus:
      Hr := Live.SetFocus;
    uakSetValue:
      begin
        U := FFQueryPattern(Live, FFValuePatternId, IID_UIAutomationValuePattern);
        if U <> nil then
        begin
          B := FFBstrFrom(Act.Value);
          if B <> nil then
          begin
            Hr := (U as IUIAutomationValuePattern).SetValue(B);
            SysFreeString(B);
          end;
        end;
      end;
  end;

  if Failed(Hr) then
  begin
    AErr := FFComErr('act', Hr);
    Exit(False);
  end;
  AVia := FFUiaActVia(Act);
  Result := True;
end;

constructor TFFWinAx.Create(ABackground: Boolean);
var
  U: IUnknown;
  Hr: HResult;
  I: Integer;
  Cond: IUIAutomationCondition;
begin
  inherited Create;
  FBackground := ABackground;
  U := nil;
  Hr := CoCreateInstance(CLSID_UIAutomation, nil, CLSCTX_INPROC_SERVER,
    IID_UIAutomationInterface, U);
  if Failed(Hr) or (U = nil) then
    raise Exception.Create(FFComErr('CUIAutomation', Hr));
  FUia := U as IUIAutomation;

  Hr := FUia.CreateCacheRequest(FCache);
  if Failed(Hr) or (FCache = nil) then
    raise Exception.Create(FFComErr('cache request', Hr));

  for I := 0 to High(FFCachedProperties) do
  begin
    Hr := FCache.AddProperty(FFCachedProperties[I]);
    if Failed(Hr) then
      raise Exception.Create(FFComErr('cache property', Hr));
  end;

  Hr := FCache.SetTreeScope(FFTreeScopeSubtree);
  if Failed(Hr) then
    raise Exception.Create(FFComErr('tree scope', Hr));

  Cond := nil;
  Hr := FUia.ControlViewCondition(Cond);
  if Failed(Hr) or (Cond = nil) then
    raise Exception.Create(FFComErr('control view', Hr));

  Hr := FCache.SetTreeFilter(Cond);
  if Failed(Hr) then
    raise Exception.Create(FFComErr('tree filter', Hr));
end;

function FFMakeWinAx(ABackground: Boolean; out AErr: string): IFFAccessibility;
var
  Ax: TFFWinAx;
begin
  AErr := '';
  Result := nil;
  { UIA needs COM on this thread; VCL does not initialize it. A repeat call
    after initialization returns S_FALSE, which is fine; an RPC_E_CHANGED_MODE
    still lets CoCreateInstance fail below with a proper message. }
  CoInitialize(nil);
  try
    Ax := TFFWinAx.Create(ABackground);
    Result := Ax;
  except
    on E: Exception do
      AErr := E.Message;
  end;
end;

end.