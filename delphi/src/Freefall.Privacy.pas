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

const
  { Hard cap of the numbered element table; beyond it the table is truncated. }
  FFMaxElements = 150;

{ Build the numbered element table of the bound target: enabled controls,
  then disabled ones, then text and images, each in reading order; at most
  FFMaxElements (ATruncated when more). Nodes of other processes, secure
  fields and their subtrees, and nodes whose centre is outside the frame are
  dropped. Mirrors privacy::element_table. }
procedure FFElementTable(const ARoots: TArray<TFFAxNode>;
  const ABinding: TFFTargetBinding; const AFrame: TFFUInt2;
  out ARows: TArray<TFFAxElement>; out ATruncated: Boolean);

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

end.