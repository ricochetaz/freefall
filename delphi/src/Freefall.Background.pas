unit Freefall.Background;

{ Background mode message building, ported from clients/windows/src/
  background.rs. Pure: no Win32 calls, so every vector is testable headless.
  The messages go to window handles the real backend has checked belong to
  the bound target (the window under the point for mouse messages, the
  target's focused window for keys); the user's pointer never moves and
  nothing reaches the foreground app. Posted messages do not change the
  keyboard state, so shortcuts with modifiers are refused here: they need
  drive mode. }

interface

uses
  System.SysUtils, Freefall.Plan, Freefall.Keys;

const
  { The window messages posted in background mode, mirrors of background.rs. }
  FF_WM_KEYDOWN = $0100;
  FF_WM_KEYUP = $0101;
  FF_WM_CHAR = $0102;
  FF_WM_LBUTTONDOWN = $0201;
  FF_WM_LBUTTONUP = $0202;
  FF_WM_RBUTTONDOWN = $0204;
  FF_WM_RBUTTONUP = $0205;
  FF_WM_MBUTTONDOWN = $0207;
  FF_WM_MBUTTONUP = $0208;
  FF_WM_MOUSEWHEEL = $020A;
  FF_WM_MOUSEHWHEEL = $020E;
  FF_MK_LBUTTON = $0001;
  FF_MK_RBUTTON = $0002;
  FF_MK_MBUTTON = $0010;

type
  { One message to post. Mouse messages carry the global point; the backend
    finds the window under it, checks its owner and converts to client
    coordinates (wheel messages keep screen coordinates, as Windows does). }
  TFFMsgKind = (mkMouse, mkWheel, mkKey, mkChar, mkSleep);

  TFFMsg = record
    Kind: TFFMsgKind;
    MsgId: Cardinal;   { WM_* code for Mouse, Wheel and Key }
    X: Double;         { Mouse, Wheel: global point }
    Y: Double;
    WParam: Cardinal;  { Mouse: the button mask posted so far }
    Delta: Integer;    { Wheel: signed wheel delta, inside the i16 range }
    Vk: Word;          { Key: virtual code }
    Unit16: Word;      { Char: UTF-16 unit }
    Ms: UInt64;        { Sleep: milliseconds }
  end;

{ The messages for planned events. Mouse events need a point first (every
  planned click starts with a move); modifier keys are refused. }
function FFMessages(const AEvents: TArray<TFFPlannedEvent>;
  out AMessages: TArray<TFFMsg>; out AErr: string): Boolean;

{ lParam of a WM_KEYDOWN or WM_KEYUP: repeat count 1, the scan code, and
  for key up the previous-state and transition bits. }
function FFKeyLParam(AMsg: Cardinal; AScan: Cardinal; AExtended: Boolean): Integer;

{ lParam with a point: x in the low word, y in the high word, both signed. }
function FFPointLParam(AX: Integer; AY: Integer): Integer;

implementation

{ Rust compares the lowercased key name against the modifier list before
  resolving it; those names never reach virtual_key here. }
function FFIsModifierName(const AKey: string): Boolean;
var
  K: string;
begin
  K := LowerCase(AKey);
  Result := (K = 'cmd') or (K = 'win') or (K = 'rightcmd') or (K = 'shift') or
    (K = 'rightshift') or (K = 'control') or (K = 'ctrl') or
    (K = 'rightcontrol') or (K = 'option') or (K = 'alt') or
    (K = 'rightoption') or (K = 'fn');
end;

function FFMessages(const AEvents: TArray<TFFPlannedEvent>;
  out AMessages: TArray<TFFMsg>; out AErr: string): Boolean;

  procedure Push(var AList: TArray<TFFMsg>; const AMsg: TFFMsg);
  begin
    SetLength(AList, Length(AList) + 1);
    AList[High(AList)] := AMsg;
  end;

var
  List: TArray<TFFMsg>;
  M: TFFMsg;
  I, J, U, W: Integer;
  HasAt: Boolean;
  AtX, AtY: Double;
  Buttons: Cardinal;
  Dn, UpMsg, Mk, MsgId: Cardinal;
  Lines: Integer;
  Delta: Int64;
  Vk: TFFVk;
  Pieces: TArray<TFFTyped>;
  P: TFFTyped;
  S: string;
  Units: TArray<Word>;
begin
  AErr := '';
  SetLength(AMessages, 0);
  HasAt := False;
  AtX := 0;
  AtY := 0;
  Buttons := 0;
  for I := 0 to High(AEvents) do
  begin
    case AEvents[I].Kind of
      pekMouseMove:
        begin
          AtX := AEvents[I].X;
          AtY := AEvents[I].Y;
          HasAt := True;
        end;
      pekMouseDown, pekMouseUp:
        begin
          if not HasAt then
          begin
            AErr := 'bad_command: no point for the click';
            Exit(False);
          end;
          case AEvents[I].Button of
            bLeft:
              begin
                Dn := FF_WM_LBUTTONDOWN;
                UpMsg := FF_WM_LBUTTONUP;
                Mk := FF_MK_LBUTTON;
              end;
            bRight:
              begin
                Dn := FF_WM_RBUTTONDOWN;
                UpMsg := FF_WM_RBUTTONUP;
                Mk := FF_MK_RBUTTON;
              end;
          else
            begin
              Dn := FF_WM_MBUTTONDOWN;
              UpMsg := FF_WM_MBUTTONUP;
              Mk := FF_MK_MBUTTON;
            end;
          end;
          if AEvents[I].Kind = pekMouseDown then
          begin
            Buttons := Buttons or Mk;
            MsgId := Dn;
          end
          else
          begin
            Buttons := Buttons and not Mk;
            MsgId := UpMsg;
          end;
          M.Kind := mkMouse;
          M.MsgId := MsgId;
          M.X := AtX;
          M.Y := AtY;
          M.WParam := Buttons;
          Push(List, M);
        end;
      pekScroll:
        begin
          if not HasAt then
          begin
            AErr := 'bad_command: no point for the scroll';
            Exit(False);
          end;
          { Same signs as drive mode's records (keys.rs); wheel first, then
            the horizontal wheel for dx. }
          for W := 0 to 1 do
          begin
            if W = 0 then
            begin
              MsgId := FF_WM_MOUSEWHEEL;
              Lines := AEvents[I].DY;
            end
            else
            begin
              MsgId := FF_WM_MOUSEHWHEEL;
              Lines := -AEvents[I].DX;
            end;
            if Lines <> 0 then
            begin
              Delta := Int64(Lines) * FFWHEEL_DELTA;
              if (Delta < -32768) or (Delta > 32767) then
              begin
                AErr := 'scroll distance exceeds the Windows wheel range';
                Exit(False);
              end;
              M.Kind := mkWheel;
              M.MsgId := MsgId;
              M.X := AtX;
              M.Y := AtY;
              M.Delta := Integer(Delta);
              Push(List, M);
            end;
          end;
        end;
      pekKeyDown, pekKeyUp:
        begin
          if FFIsModifierName(AEvents[I].Key) then
          begin
            AErr := 'bad_command: shortcuts with modifiers need drive mode on Windows';
            Exit(False);
          end;
          if not FFVirtualKey(AEvents[I].Key, Vk, AErr) then
            Exit(False);
          if Vk.Kind = vkNeedsLayout then
          begin
            { A punctuation key in background: its character, typed. Only on
              the down; the up has nothing to post. }
            if AEvents[I].Kind = pekKeyDown then
            begin
              S := Vk.Ch;
              Units := FFUtf16Units(S);
              for U := 0 to High(Units) do
              begin
                M.Kind := mkChar;
                M.Unit16 := Units[U];
                Push(List, M);
              end;
            end;
          end
          else
          begin
            if AEvents[I].Kind = pekKeyDown then
              MsgId := FF_WM_KEYDOWN
            else
              MsgId := FF_WM_KEYUP;
            M.Kind := mkKey;
            M.MsgId := MsgId;
            M.Vk := Vk.Code;
            Push(List, M);
          end;
        end;
      pekUnicode:
        begin
          Pieces := FFTyped(AEvents[I].Text);
          for J := 0 to High(Pieces) do
          begin
            P := Pieces[J];
            if P.Kind = tkKey then
            begin
              M.Kind := mkKey;
              M.MsgId := FF_WM_KEYDOWN;
              M.Vk := P.Value;
              Push(List, M);
              M.MsgId := FF_WM_KEYUP;
              Push(List, M);
            end
            else
            begin
              M.Kind := mkChar;
              M.Unit16 := P.Value;
              Push(List, M);
            end;
          end;
        end;
      pekSleep:
        begin
          M.Kind := mkSleep;
          M.Ms := AEvents[I].Ms;
          Push(List, M);
        end;
    end;
  end;
  AMessages := List;
  Result := True;
end;

function FFKeyLParam(AMsg: Cardinal; AScan: Cardinal; AExtended: Boolean): Integer;
var
  L: Cardinal;
begin
  L := 1 or ((AScan and $FF) shl 16);
  if AExtended then
    L := L or Cardinal($01000000);
  if AMsg = FF_WM_KEYUP then
    L := L or Cardinal($C0000000);
  Result := Integer(L);
end;

function FFPointLParam(AX: Integer; AY: Integer): Integer;
begin
  Result := Integer((Cardinal(AY and $FFFF) shl 16) or Cardinal(AX and $FFFF));
end;

end.