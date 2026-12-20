unit Freefall.Privacy;

{ What a client may capture and read: the process binding, the window list,
  the capture plan and one accessibility node, plus the process-probe seam.
  Stage 2 adds the plan (plan_capture), the private-display pick and the
  frame guard (FrameGuard); the element-table filter came with stage 0.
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
    counts the target's windows in the frame. Owner is the bound instance a
    Private frame is attributed to (HasOwner False on a full-screen frame):
    the capture backend picks its windows by Owner.Pid and stamps the frame
    with Owner so the FrameGuard can check it. }
  TFFCapturePlan = record
    Region: TFFRect4;
    HasKeep: Boolean;
    Keep: TArray<TFFRect4>;
    HasWindows: Boolean;
    Windows: Cardinal;
    HasOwner: Boolean;
    Owner: TFFTargetBinding;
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

  { Checks every frame before it is sent. In Private scope (HasTarget) the
    first frame from another process, or any frame after the target exited or
    its pid was reused, latches the guard: capture stops for good. Mirrors
    privacy::FrameGuard. }
  TFFFrameGuard = class
  private
    FHasBinding: Boolean;
    FBinding: TFFTargetBinding;
    FTripped: Boolean;
    FReason: string;
  public
    constructor Create(AHasBinding: Boolean;
      const ABinding: TFFTargetBinding);
    { True once a bad frame latched the stop; never resets within a session. }
    property Tripped: Boolean read FTripped;
    { Why it tripped ('' while clean). }
    property Reason: string read FReason;
    { owner is what the capture backend says the frame came from (HasOwner
      False on a full-screen frame). True = send it. }
    function Allow(AHasOwner: Boolean; const AOwner: TFFTargetBinding;
      const AProbe: IFFProcessProbe): Boolean;
  end;

const
  { Hard cap of the numbered element table; beyond it the table is truncated. }
  FFMaxElements = 150;
  { Points of breathing room around the target's window union in Private mode. }
  FFCropPaddingPt = 8.0;

{ Build the numbered element table of the bound target: enabled controls,
  then disabled ones, then text and images, each in reading order; at most
  FFMaxElements (ATruncated when more). Nodes of other processes, secure
  fields and their subtrees, and nodes whose centre is outside the frame are
  dropped. Mirrors privacy::element_table. }
procedure FFElementTable(const ARoots: TArray<TFFAxNode>;
  const ABinding: TFFTargetBinding; const AFrame: TFFUInt2;
  out ARows: TArray<TFFAxElement>; out ATruncated: Boolean);

{ Decide what one frame may show (privacy::plan_capture). Without a target
  the whole display is the region. With one, only the target's visible windows
  survive; the region is their union plus FFCropPaddingPt clipped to the
  display, and Keep lists what may stay visible. False + ARefusal
  ('NoTargetWindow') when the target has no on-screen window in the display. }
function FFPlanCapture(AHasTarget: Boolean; const ABinding: TFFTargetBinding;
  const ABounds: TFFRect4; const AWindows: TArray<TFFWindowInfo>;
  out APlan: TFFCapturePlan; out ARefusal: string): Boolean;

{ Windows lists windows topmost first. For the first visible window of this
  app instance, pick the display showing the largest part of it; on equal
  areas the earlier display wins (privacy::private_display). False when none
  of the target's windows touches any display. }
function FFPrivateDisplay(const ABinding: TFFTargetBinding;
  const ADisplays: TArray<TFFDisplayInfo>;
  const AWindows: TArray<TFFWindowInfo>; out ADisplayId: Cardinal): Boolean;

{ client.state.frontmost_app: the bound target's name when its instance is
  frontmost, else no name. Another app's name never leaves the client.
  AHasFrontmost/AFrontmost is the frontmost window's owner binding (absent when
  the frontmost owner is unknown); AHasTarget/ABinding/AName describe the
  Private capture scope (AHasTarget False means full screen, which never names
  a frontmost app). Returns True and sets AWireName only when the frontmost
  owner is exactly the bound instance. Mirrors privacy::frontmost_for_wire. }
function FFFrontmostForWire(const AHasFrontmost: Boolean;
  const AFrontmost: TFFTargetBinding; const AHasTarget: Boolean;
  const ABinding: TFFTargetBinding; const AName: string;
  out AWireName: string): Boolean;

implementation

const
  FFControlRoles: array[0..12] of string = (
    'button', 'field', 'link', 'tab', 'menuitem', 'cell', 'row', 'checkbox',
    'radio', 'combobox', 'slider', 'document', 'terminal');
  FFContentRoles: array[0..1] of string = ('text', 'image');

type
  { One accepted node with its sort group (0 enabled control, 1 disabled
    control, 2 content) and the two sort keys (rect top, rect left). }
  TFFFoundNode = record
    Group: Integer;
    Top: Int64;
    Left: Int64;
    Node: TFFAxNode;
  end;

function SameRoleList(const List: array of string; const ARole: string): Boolean;
var
  I: Integer;
begin
  for I := 0 to High(List) do
    if List[I] = ARole then
      Exit(True);
  Result := False;
end;

{ 0 = enabled control, 1 = disabled control, 2 = content, -1 = not listed. }
function FFElementGroup(const ANode: TFFAxNode): Integer;
begin
  if SameRoleList(FFControlRoles, ANode.Role) then
  begin
    if ANode.Enabled then
      Result := 0
    else
      Result := 1;
  end
  else if SameRoleList(FFContentRoles, ANode.Role) then
    Result := 2
  else
    Result := -1;
end;

procedure FFWalkNode(const ANode: TFFAxNode; const ABinding: TFFTargetBinding;
  const AFrame: TFFUInt2; var AFound: TArray<TFFFoundNode>);
var
  CX, CY: Int64;
  Item: TFFFoundNode;
  I: Integer;
begin
  if ANode.Secure then
    Exit; { the whole subtree }
  if not ANode.HasOwner or (ANode.Owner.Pid <> ABinding.Pid)
    or (ANode.Owner.StartTime <> ABinding.StartTime) then
    Exit; { the whole subtree }
  CX := ANode.Rect[0] + ANode.Rect[2] div 2;
  CY := ANode.Rect[1] + ANode.Rect[3] div 2;
  if (CX >= 0) and (CY >= 0) and (CX < Int64(AFrame[0]))
    and (CY < Int64(AFrame[1])) then
  begin
    Item.Group := FFElementGroup(ANode);
    if Item.Group >= 0 then
    begin
      Item.Top := ANode.Rect[1];
      Item.Left := ANode.Rect[0];
      Item.Node := ANode;
      SetLength(AFound, Length(AFound) + 1);
      AFound[High(AFound)] := Item;
    end;
  end;
  for I := 0 to High(ANode.Children) do
    FFWalkNode(ANode.Children[I], ABinding, AFrame, AFound);
end;

procedure FFElementTable(const ARoots: TArray<TFFAxNode>;
  const ABinding: TFFTargetBinding; const AFrame: TFFUInt2;
  out ARows: TArray<TFFAxElement>; out ATruncated: Boolean);
var
  Found: TArray<TFFFoundNode>;
  I, J, Limit: Integer;
  Item: TFFFoundNode;
  Row: TFFAxElement;
begin
  ARows := nil;
  ATruncated := False;
  SetLength(Found, 0);
  for I := 0 to High(ARoots) do
    FFWalkNode(ARoots[I], ABinding, AFrame, Found);

  { Stable sort by (group, rect top, rect left), Rust sort_by_key order. }
  for I := 1 to High(Found) do
  begin
    Item := Found[I];
    J := I - 1;
    while (J >= 0) and
      ((Found[J].Group > Item.Group)
        or ((Found[J].Group = Item.Group) and (Found[J].Top > Item.Top))
        or ((Found[J].Group = Item.Group) and (Found[J].Top = Item.Top)
          and (Found[J].Left > Item.Left))) do
    begin
      Found[J + 1] := Found[J];
      Dec(J);
    end;
    Found[J + 1] := Item;
  end;

  ATruncated := Length(Found) > FFMaxElements;
  if ATruncated then
    Limit := FFMaxElements
  else
    Limit := Length(Found);
  SetLength(ARows, Limit);
  for I := 0 to Limit - 1 do
  begin
    Row := Default(TFFAxElement);
    { Enabled carries the real state: true unless the node is disabled below.
      The wire field (HasEnabled) still appears only for disabled rows. }
    Row.Enabled := True;
    Row.HasN := True;
    Row.N := Cardinal(I + 1);
    Row.Role := Found[I].Node.Role;
    if Found[I].Node.Title <> '' then
    begin
      Row.HasTitle := True;
      Row.Title := Found[I].Node.Title;
    end;
    if Found[I].Node.LabelName <> '' then
    begin
      Row.HasLabel := True;
      Row.LabelName := Found[I].Node.LabelName;
    end;
    if Found[I].Node.Placeholder <> '' then
    begin
      Row.HasPlaceholder := True;
      Row.Placeholder := Found[I].Node.Placeholder;
    end;
    if Found[I].Node.Id <> '' then
    begin
      Row.HasId := True;
      Row.Id := Found[I].Node.Id;
    end;
    if Found[I].Node.Value <> '' then
    begin
      Row.HasValue := True;
      Row.Value := Found[I].Node.Value;
    end;
    if not Found[I].Node.Enabled then
    begin
      Row.HasEnabled := True;
      Row.Enabled := False;
    end;
    Row.X := Found[I].Node.Rect[0];
    Row.Y := Found[I].Node.Rect[1];
    Row.W := Found[I].Node.Rect[2];
    Row.H := Found[I].Node.Rect[3];
    ARows[I] := Row;
  end;
end;

constructor TFFFrameGuard.Create(AHasBinding: Boolean;
  const ABinding: TFFTargetBinding);
begin
  inherited Create;
  FHasBinding := AHasBinding;
  FBinding := ABinding;
  FTripped := False;
  FReason := '';
end;

function TFFFrameGuard.Allow(AHasOwner: Boolean;
  const AOwner: TFFTargetBinding; const AProbe: IFFProcessProbe): Boolean;
var
  StartTime: UInt64;
begin
  if FTripped then
    Exit(False);
  if not FHasBinding then
    Exit(True);
  if (not AHasOwner) or (AOwner.Pid <> FBinding.Pid)
    or (AOwner.StartTime <> FBinding.StartTime) then
  begin
    FReason := 'frame not from the bound target';
    FTripped := True;
    Exit(False);
  end;
  if not AProbe.StartTime(FBinding.Pid, StartTime)
    or (StartTime <> FBinding.StartTime) then
  begin
    FReason := 'target exited or its pid was reused';
    FTripped := True;
    Exit(False);
  end;
  Exit(True);
end;

{ Intersection of two rects; False when they do not overlap. }
function FFRectIntersect(const A, B: TFFRect4; out R: TFFRect4): Boolean;
var
  X1, Y1, X2, Y2: Double;
begin
  if A[0] > B[0] then
    X1 := A[0]
  else
    X1 := B[0];
  if A[1] > B[1] then
    Y1 := A[1]
  else
    Y1 := B[1];
  if (A[0] + A[2]) < (B[0] + B[2]) then
    X2 := A[0] + A[2]
  else
    X2 := B[0] + B[2];
  if (A[1] + A[3]) < (B[1] + B[3]) then
    Y2 := A[1] + A[3]
  else
    Y2 := B[1] + B[3];
  if (X2 > X1) and (Y2 > Y1) then
  begin
    R[0] := X1;
    R[1] := Y1;
    R[2] := X2 - X1;
    R[3] := Y2 - Y1;
    Exit(True);
  end;
  Exit(False);
end;

function FFPlanCapture(AHasTarget: Boolean; const ABinding: TFFTargetBinding;
  const ABounds: TFFRect4; const AWindows: TArray<TFFWindowInfo>;
  out APlan: TFFCapturePlan; out ARefusal: string): Boolean;
var
  I: Integer;
  X1, Y1, X2, Y2: Double;
  Kept, Padded: TFFRect4;
  Win: TFFWindowInfo;
  Mine: TArray<TFFRect4>;
begin
  ARefusal := '';
  APlan := Default(TFFCapturePlan);
  if not AHasTarget then
  begin
    APlan.Region := ABounds;
    Exit(True);
  end;

  SetLength(Mine, 0);
  for I := 0 to High(AWindows) do
  begin
    Win := AWindows[I];
    if (not Win.OnScreen) or (Win.Rect[2] <= 0.0) or (Win.Rect[3] <= 0.0)
      or (Win.Owner.Pid <> ABinding.Pid)
      or (Win.Owner.StartTime <> ABinding.StartTime) then
      Continue;
    if FFRectIntersect(Win.Rect, ABounds, Kept) then
    begin
      SetLength(Mine, Length(Mine) + 1);
      Mine[High(Mine)] := Kept;
    end;
  end;
  if Length(Mine) = 0 then
  begin
    ARefusal := 'NoTargetWindow';
    Exit(False);
  end;

  X1 := Mine[0][0];
  Y1 := Mine[0][1];
  X2 := Mine[0][0] + Mine[0][2];
  Y2 := Mine[0][1] + Mine[0][3];
  for I := 1 to High(Mine) do
  begin
    if Mine[I][0] < X1 then
      X1 := Mine[I][0];
    if Mine[I][1] < Y1 then
      Y1 := Mine[I][1];
    if Mine[I][0] + Mine[I][2] > X2 then
      X2 := Mine[I][0] + Mine[I][2];
    if Mine[I][1] + Mine[I][3] > Y2 then
      Y2 := Mine[I][1] + Mine[I][3];
  end;
  Padded[0] := X1 - FFCropPaddingPt;
  Padded[1] := Y1 - FFCropPaddingPt;
  Padded[2] := (X2 - X1) + 2.0 * FFCropPaddingPt;
  Padded[3] := (Y2 - Y1) + 2.0 * FFCropPaddingPt;
  if not FFRectIntersect(Padded, ABounds, Kept) then
  begin
    ARefusal := 'NoTargetWindow';
    Exit(False);
  end;

  APlan.Region := Kept;
  APlan.HasKeep := True;
  APlan.Keep := Mine;
  APlan.HasWindows := True;
  APlan.Windows := Cardinal(Length(Mine));
  APlan.HasOwner := True;
  APlan.Owner := ABinding;
  Exit(True);
end;

function FFPrivateDisplay(const ABinding: TFFTargetBinding;
  const ADisplays: TArray<TFFDisplayInfo>;
  const AWindows: TArray<TFFWindowInfo>; out ADisplayId: Cardinal): Boolean;
var
  I, J: Integer;
  Best: Cardinal;
  Found: Boolean;
  Area: Double;
  Win: TFFWindowInfo;
  Dr, Inter: TFFRect4;
begin
  ADisplayId := 0;
  for I := 0 to High(AWindows) do
  begin
    Win := AWindows[I];
    if (not Win.OnScreen) or (Win.Owner.Pid <> ABinding.Pid)
      or (Win.Owner.StartTime <> ABinding.StartTime) then
      Continue;
    Best := 0;
    Found := False;
    Area := 0.0;
    for J := 0 to High(ADisplays) do
    begin
      Dr[0] := ADisplays[J].Origin[0];
      Dr[1] := ADisplays[J].Origin[1];
      Dr[2] := ADisplays[J].WidthPt;
      Dr[3] := ADisplays[J].HeightPt;
      if FFRectIntersect(Win.Rect, Dr, Inter)
        and (Inter[2] * Inter[3] > Area) then
      begin
        Area := Inter[2] * Inter[3];
        Best := ADisplays[J].Id;
        Found := True;
      end;
    end;
    if Found then
    begin
      ADisplayId := Best;
      Exit(True);
    end;
  end;
  Exit(False);
end;

function FFFrontmostForWire(const AHasFrontmost: Boolean;
  const AFrontmost: TFFTargetBinding; const AHasTarget: Boolean;
  const ABinding: TFFTargetBinding; const AName: string;
  out AWireName: string): Boolean;
begin
  AWireName := '';
  Result := False;
  if not AHasTarget then
    Exit; { full screen never names a frontmost app }
  if not AHasFrontmost then
    Exit;
  if (AFrontmost.Pid <> ABinding.Pid)
    or (AFrontmost.StartTime <> ABinding.StartTime) then
    Exit; { a different instance is frontmost; its name never leaves }
  AWireName := AName;
  Result := True;
end;

end.