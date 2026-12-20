unit Freefall.Keys;

{ Key names to Windows virtual-key codes, and planned events to SendInput
  records. Pure: no Win32 calls, so it is tested on any OS. Ported from
  clients/windows/src/keys.rs, which itself ports the Windows half of the
  Python original (MIT, aievolutionpl/Voice-control-agent fork of Freefall):
  the virtual-key table, extended keys, side-specific modifiers, the 65536-unit
  absolute pointer mapping, Unicode typing as UTF-16 units with the #939
  per-character pacing, the wheel range check, the drive engine and the
  typing watch.

  Win32 constants live in Winapi.Windows; this unit keeps FF-prefixed copies
  with the same numeric values so both units can be used together. }

interface

uses
  System.SysUtils, Freefall.Plan;

const
  { SendInput keyboard flags - same values as KEYEVENTF_* of Winapi.Windows. }
  FFKEY_EXTENDED = $0001;
  FFKEY_UP = $0002;
  FFKEY_UNICODE = $0004;

  FFVK_TAB = $09;
  FFVK_RETURN = $0D;

  { SendInput mouse flags - same values as MOUSEEVENTF_* of Winapi.Windows. }
  FFMOUSE_MOVE = $0001;
  FFMOUSE_WHEEL = $0800;
  FFMOUSE_HWHEEL = $1000;
  FFMOUSE_VIRTUALDESK = $4000;
  FFMOUSE_ABSOLUTE = $8000;

  { Wheel delta per notch, as Windows defines it. }
  FFWHEEL_DELTA = 120;

  { Drive mode types one character per SendInput call with this pause between
    characters (Rust issue #939): bursts dropped characters in Windows 11
    Notepad while single characters were exact. The brain refuses a Windows
    Drive type line over 1,000 characters, so a line takes at most about
    15 s, inside its 30 s wait for the command. }
  FFTypeGapMs: UInt64 = 15;

  { Left and right Shift, Ctrl, Alt and the Windows key: input must not start
    while the user holds one, or plain input would become a different
    shortcut. Side-specific, so a key the agent itself holds (left Ctrl for
    `hold control`) is told apart from the other side. }
  FFModifierVks: array[0..7] of Word =
    ($00A0, $00A1, $00A2, $00A3, $00A4, $00A5, $005B, $005C);

  { The virtual keys of the extended keys, for messages built from a code. }
  FFExtendedVks: array[0..15] of Word =
    ($0021, $0022, $0023, $0024, $0025, $0026, $0027, $0028, $002E, $005B,
     $005C, $00A3, $00A5, $00AD, $00AE, $00AF);

  { What the caller reports for the user-input count when the low-level
    input hooks are lost: u64::MAX, which stops any typing at once. }
  FFHooksLostCount: UInt64 = $FFFFFFFFFFFFFFFF;

type
  { A key name resolves to either a plain virtual code or a punctuation key
    whose code depends on the target window's keyboard layout. }
  TFFVkKind = (vkCode, vkNeedsLayout);

  TFFVk = record
    Kind: TFFVkKind;
    Code: Word;   { the virtual code for a plain key }
    Ch: WideChar; { the punctuation character needing a layout }
  end;

  { One piece of typed text: a virtual key, or a UTF-16 unit. }
  TFFTypedKind = (tkKey, tkUnit);

  TFFTyped = record
    Kind: TFFTypedKind;
    Value: Word;
  end;

  { One SendInput INPUT record before it becomes the Win32 struct; mirrors
    the Rust Record enum Mouse (dx, dy, data, flags), Key (vk, scan, flags)
    and Sleep (ms) variants. }
  TFFRecordKind = (rkMouse, rkKey, rkSleep);

  TFFRecord = record
    Kind: TFFRecordKind;
    Dx: Integer;      { mouse }
    Dy: Integer;      { mouse }
    Data: Integer;    { mouse wheel delta }
    Flags: Cardinal;  { mouse flags or key flags }
    Vk: Word;         { key virtual code }
    Scan: Word;       { key scan code or UTF-16 unit }
    Ms: UInt64;       { sleep milliseconds }
  end;

  { The virtual desktop: [x, y, width, height] in physical pixels, as
    SM_X/YVIRTUALSCREEN and SM_CX/CYVIRTUALSCREEN report it. }
  TFFVirtualScreen = array[0..3] of Integer;

  { Callback seams so the engines test headless, like the Rust closures. }
  TFFLayoutFn = reference to function(ACh: WideChar): Integer;
  TFFSendFn = reference to function(const ARecords: TArray<TFFRecord>): Integer;
  TFFSleepFn = reference to procedure(AMs: UInt64);
  TFFPauseFn = reference to function(AMs: UInt64; const AHeld: TFFHeld): string;
  TFFUserInputFn = reference to function: UInt64;
  TFFModifiersFn = reference to function(const AHeld: TFFHeld): string;
  TFFFrontFn = reference to function: NativeInt;
  TFFOnTargetFn = reference to function(AWindow: NativeInt): Boolean;
  TFFPointOnTargetFn = reference to function(APointX: Double; APointY: Double): Boolean;
  TFFIsDownFn = reference to function(AVk: Word): Boolean;

{ 'return' -> 0x0D, 'a' -> 0x41, '7' -> 0x37, ';' -> NeedsLayout(';'), 'F12'
  -> 0x7B; 'f13' and multi-char names are refused with 'unsupported Windows
  key: K'. Mirrors keys::virtual_key. }
function FFVirtualKey(const AKey: string; out AVk: TFFVk;
  out AErr: string): Boolean;

{ True for the extended keys (arrows, Home/End, PageUp/Down, Del, Win/Cmd,
  right Ctrl/Alt, volume keys). Mirrors keys::is_extended. }
function FFIsExtended(const AKey: string): Boolean;

{ A global pixel to SendInput's 0..65535 absolute space over the virtual
  desktop, aiming inside the target pixel. Out of range: 'pointer outside
  the addressable Windows desktop'. Mirrors keys::absolute. }
function FFAbsolute(APoint: Double; AOrigin: Integer; ASize: Integer;
  out AValue: Integer; out AErr: string): Boolean;

{ The UTF-16 units of a string. Mirrors keys::utf16_units. }
function FFUtf16Units(const AText: string): TArray<Word>;

{ Typed text as Windows should receive it: line breaks as VK_RETURN (CRLF is
  one) and tabs as VK_TAB, every other character as its UTF-16 units,
  surrogate pairs included. Mirrors keys::typed. }
function FFTyped(const AText: string): TArray<TFFTyped>;

{ Drive mode types one character per SendInput call with FFTypeGapMs between
  characters: each Unicode event becomes one event per character with a gap
  flag between them, so drive can sleep and re-check between characters. A
  character is never split; CRLF stays one Return. Mirrors keys::pace_typing. }
procedure FFPaceTyping(const AEvents: TFFPlannedEventList;
  out APaced: TFFPlannedEventList; out AGaps: TArray<Boolean>);

{ The virtual keys the agent holds now (only keys with a plain code; layout
  keys and mouse buttons are left out). Mirrors keys::held_vks. }
function FFHeldVks(const AHeld: TFFHeld): TArray<Word>;

{ Drive never starts while the user holds Shift, Ctrl, Alt or Win: plain
  agent input would combine with it into another shortcut. AAagentHolds are
  the agent's own held vkeys and are left out. Mirrors keys::modifier_guard. }
function FFModifierGuard(const AIsDown: TFFIsDownFn; const AAagentHolds: TArray<Word>;
  out AErr: string): Boolean;

{ Private mode in drive: every point the pointer moves to, presses or
  scrolls at must be on the bound app's own window, and keys go out only
  while that app is in front. Checked for the whole batch before anything
  is sent; releasing is always allowed. Mirrors keys::require_on_target. }
function FFRequireOnTarget(const AEvents: TFFPlannedEventList; ACursorX: Double;
  ACursorY: Double; const AOnTarget: TFFPointOnTargetFn; AKeysOnTarget: Boolean;
  out AErr: string): Boolean;

{ Planned events to SendInput records. A nil layout refuses a punctuation
  key the target's layout would resolve; the real backend passes
  VkKeyScanExW. Mirrors keys::records / keys::records_with. }
function FFRecords(const AEvents: TFFPlannedEventList; const AScreen: TFFVirtualScreen;
  const ALayout: TFFLayoutFn; out ARecords: TArray<TFFRecord>;
  out AErr: string): Boolean;

{ Records that let go of everything AHeld holds. Mirrors keys::release_records. }
function FFReleaseRecords(const AHeld: TFFHeld; const AScreen: TFFVirtualScreen;
  const ALayout: TFFLayoutFn; out ARecords: TArray<TFFRecord>): Boolean;

{ Records a stop lets go with: a held button moves back to where it went
  down first. Mirrors keys::let_go_records. }
function FFLetGoRecords(const AHeld: TFFHeld; const AScreen: TFFVirtualScreen;
  const ALayout: TFFLayoutFn; out ARecords: TArray<TFFRecord>): Boolean;

{ Drive mode, pure. Plans every event's records first (an unknown key refuses
  the whole batch before anything is sent), then sends them in SendInput
  batches split at sleeps. ASend returns how many records Windows accepted.
  AHeld follows each event whose records all went out. When Windows cuts a
  batch short (UIPI, a secure desktop), everything held is let go - including
  a key left down mid-event - and an error is returned. Typed text goes one
  character per call; each pause goes through APause, which sleeps and then
  checks that typing may go on; when it says no, everything held is released
  and the error is returned. Mirrors keys::drive. }
function FFDrive(const AEvents: TFFPlannedEventList; const AScreen: TFFVirtualScreen;
  const ALayout: TFFLayoutFn; const AHeld: TFFHeld; const ASend: TFFSendFn;
  const ASleep: TFFSleepFn; const APause: TFFPauseFn; out AErr: string): Boolean;

{ Checks between typed characters (#939): the user-input count the hooks saw
  (any change stops; FFHooksLostCount is the lost-hooks report), the held
  modifiers for what the agent itself holds, the window in front and whether
  it is the bound app (private mode). Mirrors keys::TypingWatch. }
type
  TFFTypingWatch = class
  private
    FUserInput: TFFUserInputFn;
    FModifiers: TFFModifiersFn;
    FFront: TFFFrontFn;
    FOnTarget: TFFOnTargetFn;
    FInputAtStart: UInt64;
    FHasWindow: Boolean;
    FWindow: NativeInt;
  public
    constructor Create(const AUserInput: TFFUserInputFn;
      const AModifiers: TFFModifiersFn; const AFront: TFFFrontFn;
      const AOnTarget: TFFOnTargetFn);
    { Ok while typing may go on; the error string is non-empty when it may
      not. The window in front is taken at the first check, after the
      line's first character, so a click earlier in the same batch may
      still bring a window forward. }
    function Check(const AHeld: TFFHeld; out AErr: string): Boolean;
  end;

implementation

uses
  Freefall.Protocol.Types;

function FFFloor(V: Double): Integer;
var
  T: Integer;
begin
  T := Trunc(V);
  if T > V then
    Dec(T);
  Result := T;
end;

{ Rust's Debug form of a char: quoted (';'), with ' and \ escaped. }
function FFCharDebug(ACh: WideChar): string;
var
  Q: string;
  Inner: string;
begin
  Q := '''';
  if ACh = Q[1] then
    Inner := '\' + Q
  else if ACh = '\' then
    Inner := '\\'
  else
    Inner := ACh;
  Result := Q + Inner + Q;
end;

function FFNamedVk(const AK: string; out AVk: Word): Boolean;
begin
  Result := True;
  if SameText(AK, 'delete') or SameText(AK, 'backspace') then
    AVk := $08
  else if SameText(AK, 'tab') then
    AVk := $09
  else if SameText(AK, 'return') or SameText(AK, 'enter') then
    AVk := $0D
  else if SameText(AK, 'capslock') then
    AVk := $14
  else if SameText(AK, 'escape') or SameText(AK, 'esc') then
    AVk := $1B
  else if SameText(AK, 'space') then
    AVk := $20
  else if SameText(AK, 'pageup') then
    AVk := $21
  else if SameText(AK, 'pagedown') then
    AVk := $22
  else if SameText(AK, 'end') then
    AVk := $23
  else if SameText(AK, 'home') then
    AVk := $24
  else if SameText(AK, 'left') then
    AVk := $25
  else if SameText(AK, 'up') then
    AVk := $26
  else if SameText(AK, 'right') then
    AVk := $27
  else if SameText(AK, 'down') then
    AVk := $28
  else if SameText(AK, 'forwarddelete') then
    AVk := $2E
  else if SameText(AK, 'help') then
    AVk := $2F
  else if SameText(AK, 'cmd') or SameText(AK, 'win') then
    AVk := $5B
  else if SameText(AK, 'rightcmd') then
    AVk := $5C
  else if SameText(AK, 'shift') then
    AVk := $A0
  else if SameText(AK, 'rightshift') then
    AVk := $A1
  else if SameText(AK, 'control') or SameText(AK, 'ctrl') then
    AVk := $A2
  else if SameText(AK, 'rightcontrol') then
    AVk := $A3
  else if SameText(AK, 'option') or SameText(AK, 'alt') then
    AVk := $A4
  else if SameText(AK, 'rightoption') then
    AVk := $A5
  else if SameText(AK, 'mute') then
    AVk := $AD
  else if SameText(AK, 'volumedown') then
    AVk := $AE
  else if SameText(AK, 'volumeup') then
    AVk := $AF
  else
  begin
    Result := False;
    Exit;
  end;
end;

function FFVirtualKey(const AKey: string; out AVk: TFFVk;
  out AErr: string): Boolean;
var
  K: string;
  N: Integer;
  C: WideChar;
begin
  Result := False;
  AErr := '';
  AVk.Kind := vkCode;
  AVk.Code := 0;
  AVk.Ch := #0;
  K := LowerCase(AKey);
  if FFNamedVk(K, AVk.Code) then
    Exit(True);
  if (Length(K) >= 2) and (K[1] = 'f') then
  begin
    if TryStrToInt(Copy(K, 2, MaxInt), N) and (N >= 1) and (N <= 12) then
    begin
      AVk.Code := Word($70 + N - 1);
      Exit(True);
    end;
  end;
  if Length(K) = 1 then
  begin
    C := K[1];
    if (C >= 'a') and (C <= 'z') then
    begin
      AVk.Code := Word(Ord(C) - 32);
      Exit(True);
    end;
    if ((C >= 'A') and (C <= 'Z')) or ((C >= '0') and (C <= '9')) then
    begin
      AVk.Code := Word(Ord(C));
      Exit(True);
    end;
    AVk.Kind := vkNeedsLayout;
    AVk.Ch := C;
    Exit(True);
  end;
  AErr := 'unsupported Windows key: ' + AKey;
end;

function FFIsExtended(const AKey: string): Boolean;
var
  K: string;
begin
  K := LowerCase(AKey);
  Result := False;
  if (K = 'pageup') or (K = 'pagedown') or (K = 'end') or (K = 'home') or
     (K = 'left') or (K = 'up') or (K = 'right') or (K = 'down') or
     (K = 'forwarddelete') or (K = 'cmd') or (K = 'win') or (K = 'rightcmd') or
     (K = 'rightcontrol') or (K = 'rightoption') or (K = 'mute') or
     (K = 'volumedown') or (K = 'volumeup') then
    Result := True;
end;

function FFAbsolute(APoint: Double; AOrigin: Integer; ASize: Integer;
  out AValue: Integer; out AErr: string): Boolean;
var
  Pixel: Int64;
  P: Double;
  T: Integer;
begin
  Result := False;
  Pixel := Int64(FFFloor(APoint)) - Int64(AOrigin);
  if (ASize <= 0) or (ASize > 65536) or (Pixel < 0) or (Pixel >= Int64(ASize)) then
  begin
    AErr := 'pointer outside the addressable Windows desktop';
    Exit;
  end;
  P := (Double(Pixel) + 0.5) * 65536.0 / Double(ASize) - 0.5;
  T := Trunc(P);
  if Double(T) < P then
    Inc(T);
  AValue := T;
  Result := True;
end;

function FFUtf16Units(const AText: string): TArray<Word>;
var
  I: Integer;
begin
  SetLength(Result, Length(AText));
  for I := 1 to Length(AText) do
    Result[I - 1] := Word(AText[I]);
end;

function FFTyped(const AText: string): TArray<TFFTyped>;
var
  S: string;
  I, Idx: Integer;
begin
  S := StringReplace(AText, #13#10, #13, [rfReplaceAll]);
  SetLength(Result, Length(S));
  Idx := 0;
  for I := 1 to Length(S) do
  begin
    if (S[I] = #10) or (S[I] = #13) then
    begin
      Result[Idx].Kind := tkKey;
      Result[Idx].Value := FFVK_RETURN;
    end
    else if S[I] = #9 then
    begin
      Result[Idx].Kind := tkKey;
      Result[Idx].Value := FFVK_TAB;
    end
    else
    begin
      Result[Idx].Kind := tkUnit;
      Result[Idx].Value := Word(S[I]);
    end;
    Inc(Idx);
  end;
  SetLength(Result, Idx);
end;

{ The UTF-16 width of the character at AIdx: a surrogate pair is one
  character, never split. }
function FFCharLenAt(const S: string; AIdx: Integer): Integer;
var
  HI: WideChar;
begin
  HI := S[AIdx];
  if (Word(HI) and $FC00) = $D800 then
    if (AIdx < Length(S)) and ((Word(S[AIdx + 1]) and $FC00) = $DC00) then
      Exit(2);
  Result := 1;
end;

procedure FFAddPaced(var APaced: TFFPlannedEventList; var AGaps: TArray<Boolean>;
  const AEvent: TFFPlannedEvent; AGap: Boolean);
begin
  SetLength(APaced, Length(APaced) + 1);
  APaced[High(APaced)] := AEvent;
  SetLength(AGaps, Length(AGaps) + 1);
  AGaps[High(AGaps)] := AGap;
end;

procedure FFPaceTyping(const AEvents: TFFPlannedEventList;
  out APaced: TFFPlannedEventList; out AGaps: TArray<Boolean>);
var
  I, J, Start, Len: Integer;
  E: TFFPlannedEvent;
  S: string;
begin
  SetLength(APaced, 0);
  SetLength(AGaps, 0);
  for I := 0 to High(AEvents) do
  begin
    if AEvents[I].Kind <> pekUnicode then
    begin
      FFAddPaced(APaced, AGaps, AEvents[I], False);
      Continue;
    end;
    S := StringReplace(AEvents[I].Text, #13#10, #13, [rfReplaceAll]);
    Start := 1;
    J := 0;
    while Start <= Length(S) do
    begin
      Len := FFCharLenAt(S, Start);
      if J > 0 then
      begin
        E.Kind := pekSleep;
        E.Ms := FFTypeGapMs;
        FFAddPaced(APaced, AGaps, E, True);
      end;
      E.Kind := pekUnicode;
      E.Text := Copy(S, Start, Len);
      FFAddPaced(APaced, AGaps, E, False);
      Inc(Start, Len);
      Inc(J);
    end;
  end;
end;

function FFButtonMask(AButton: TFFButton; AUp: Boolean): Cardinal;
begin
  case AButton of
    bLeft:
      if AUp then Result := $0004 else Result := $0002;
    bRight:
      if AUp then Result := $0010 else Result := $0008;
  else
    if AUp then Result := $0040 else Result := $0020;
  end;
end;

{ A VkKeyScanExW result for ACh (low byte the virtual key, high byte the
  shift state; -1 when the layout has no key for it) to a virtual key. Keys
  needing Shift, Ctrl or Alt on this layout are refused: the plan presses
  exactly the keys it names. Mirrors keys::layout_vk. }
function FFLayoutVk(const ACh: WideChar; AScan: Integer; out AVk: Word;
  out AErr: string): Boolean;
var
  Shift: Integer;
begin
  Result := False;
  AErr := '';
  AVk := 0;
  if AScan = -1 then
  begin
    AErr := 'key ' + FFCharDebug(ACh) + ' is not on the target''s keyboard layout';
    Exit;
  end;
  AVk := Word(AScan and $FF);
  Shift := (AScan shr 8) and $FF;
  if (Shift and $07) <> 0 then
  begin
    AErr := 'key ' + FFCharDebug(ACh) + ' needs a modifier on the target''s keyboard layout; use type "' + ACh + '"';
    Exit;
  end;
  Result := True;
end;

function FFHeldVks(const AHeld: TFFHeld): TArray<Word>;
var
  Keys: TFFStringArray;
  I: Integer;
  Vk: TFFVk;
  Err: string;
begin
  Keys := AHeld.Keys;
  SetLength(Result, 0);
  for I := 0 to High(Keys) do
    if FFVirtualKey(Keys[I], Vk, Err) and (Vk.Kind = vkCode) then
    begin
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := Vk.Code;
    end;
end;

function FFModifierGuard(const AIsDown: TFFIsDownFn; const AAagentHolds: TArray<Word>;
  out AErr: string): Boolean;
var
  I, J: Integer;
  Held: Boolean;
begin
  Result := True;
  AErr := '';
  for I := 0 to High(FFModifierVks) do
  begin
    Held := False;
    for J := 0 to High(AAagentHolds) do
      if AAagentHolds[J] = FFModifierVks[I] then
      begin
        Held := True;
        Break;
      end;
    if (not Held) and AIsDown(FFModifierVks[I]) then
    begin
      AErr := 'bad_command: release Shift, Ctrl, Alt and Win before Freefall types';
      Exit(False);
    end;
  end;
end;

function FFRequireOnTarget(const AEvents: TFFPlannedEventList; ACursorX: Double;
  ACursorY: Double; const AOnTarget: TFFPointOnTargetFn; AKeysOnTarget: Boolean;
  out AErr: string): Boolean;
var
  AtX, AtY: Double;
  I: Integer;
begin
  Result := True;
  AErr := '';
  AtX := ACursorX;
  AtY := ACursorY;
  for I := 0 to High(AEvents) do
  begin
    case AEvents[I].Kind of
      pekMouseMove:
        begin
          AtX := AEvents[I].X;
          AtY := AEvents[I].Y;
          if not AOnTarget(AtX, AtY) then
          begin
            AErr := 'off_target_window';
            Exit(False);
          end;
        end;
      pekMouseDown, pekScroll:
        if not AOnTarget(AtX, AtY) then
        begin
          AErr := 'off_target_window';
          Exit(False);
        end;
      pekKeyDown, pekUnicode:
        if not AKeysOnTarget then
        begin
          AErr := 'off_target_window: the target app is not in front';
          Exit(False);
        end;
    end;
  end;
end;

function FFRecords(const AEvents: TFFPlannedEventList; const AScreen: TFFVirtualScreen;
  const ALayout: TFFLayoutFn; out ARecords: TArray<TFFRecord>;
  out AErr: string): Boolean;
var
  I, K, M: Integer;
  Ev: TFFPlannedEvent;
  R: TFFRecord;
  Vk: TFFVk;
  Scan: Integer;
  Pieces: TArray<TFFTyped>;
  P: TFFTyped;

  procedure PushRec;
  begin
    SetLength(ARecords, Length(ARecords) + 1);
    ARecords[High(ARecords)] := R;
  end;

begin
  AErr := '';
  SetLength(ARecords, 0);
  for I := 0 to High(AEvents) do
  begin
    Ev := AEvents[I];
    FillChar(R, SizeOf(R), 0);
    case Ev.Kind of
      pekMouseMove:
        begin
          if not FFAbsolute(Ev.X, AScreen[0], AScreen[2], K, AErr) then
            Exit(False);
          if not FFAbsolute(Ev.Y, AScreen[1], AScreen[3], M, AErr) then
            Exit(False);
          R.Kind := rkMouse;
          R.Dx := K;
          R.Dy := M;
          R.Flags := FFMOUSE_MOVE or FFMOUSE_ABSOLUTE or FFMOUSE_VIRTUALDESK;
          PushRec;
        end;
      pekMouseDown:
        begin
          R.Kind := rkMouse;
          R.Flags := FFButtonMask(Ev.Button, False);
          PushRec;
        end;
      pekMouseUp:
        begin
          R.Kind := rkMouse;
          R.Flags := FFButtonMask(Ev.Button, True);
          PushRec;
        end;
      pekScroll:
        begin
          { Positive wheel deltas scroll up or right; the value stays inside
            the signed 16-bit wheel range. A huge distance is refused, not
            overflowing. }
          K := Abs(Ev.DX);
          M := Abs(Ev.DY);
          if M > K then
            K := M;
          if Int64(K) * FFWHEEL_DELTA > 32767 then
          begin
            AErr := 'scroll distance exceeds the Windows wheel range';
            Exit(False);
          end;
          if Ev.DY <> 0 then
          begin
            R.Kind := rkMouse;
            R.Data := Ev.DY * FFWHEEL_DELTA;
            R.Flags := FFMOUSE_WHEEL;
            PushRec;
          end;
          if Ev.DX <> 0 then
          begin
            R.Kind := rkMouse;
            R.Data := -Ev.DX * FFWHEEL_DELTA;
            R.Flags := FFMOUSE_HWHEEL;
            PushRec;
          end;
        end;
      pekKeyDown, pekKeyUp:
        begin
          if not FFVirtualKey(Ev.Key, Vk, AErr) then
            Exit(False);
          R.Kind := rkKey;
          if Vk.Kind = vkCode then
            R.Vk := Vk.Code
          else
          begin
            Scan := -1;
            if Assigned(ALayout) then
              Scan := ALayout(Vk.Ch);
            if Scan = -1 then
            begin
              AErr := 'key ' + FFCharDebug(Vk.Ch) +
                ' needs the target''s keyboard layout';
              Exit(False);
            end;
            if not FFLayoutVk(Vk.Ch, Scan, R.Vk, AErr) then
              Exit(False);
          end;
          R.Scan := 0;
          if FFIsExtended(Ev.Key) then
            R.Flags := FFKEY_EXTENDED;
          if Ev.Kind = pekKeyUp then
            R.Flags := R.Flags or FFKEY_UP;
          PushRec;
        end;
      pekUnicode:
        begin
          { UTF-16 units straight to the window: the clipboard and the user's
            layout stay untouched; surrogate pairs included. Line breaks and
            tabs go as Return and Tab keys. }
          Pieces := FFTyped(Ev.Text);
          for K := 0 to High(Pieces) do
          begin
            P := Pieces[K];
            R.Kind := rkKey;
            if P.Kind = tkKey then
            begin
              R.Vk := P.Value;
              R.Scan := 0;
              R.Flags := 0;
              PushRec;
              R.Flags := FFKEY_UP;
              PushRec;
            end
            else
            begin
              R.Vk := 0;
              R.Scan := P.Value;
              R.Flags := FFKEY_UNICODE;
              PushRec;
              R.Flags := FFKEY_UNICODE or FFKEY_UP;
              PushRec;
            end;
          end;
        end;
      pekSleep:
        begin
          R.Kind := rkSleep;
          R.Ms := Ev.Ms;
          PushRec;
        end;
    end;
  end;
  Result := True;
end;

procedure FFAppendRecs(var ADst: TArray<TFFRecord>; const ASrc: TArray<TFFRecord>);
var
  Base, I: Integer;
begin
  Base := Length(ADst);
  SetLength(ADst, Base + Length(ASrc));
  for I := 0 to High(ASrc) do
    ADst[Base + I] := ASrc[I];
end;

{ Records for each event, skipping one that cannot be planned (a Rust
  records_each filter_map(ok)). }
function FFRecordsEach(const AEvents: TFFPlannedEventList;
  const AScreen: TFFVirtualScreen; const ALayout: TFFLayoutFn;
  out ARecords: TArray<TFFRecord>): Boolean;
var
  One: TFFPlannedEventList;
  Chunk: TArray<TFFRecord>;
  Err: string;
  I: Integer;
begin
  SetLength(ARecords, 0);
  SetLength(One, 1);
  for I := 0 to High(AEvents) do
  begin
    One[0] := AEvents[I];
    if FFRecords(One, AScreen, ALayout, Chunk, Err) then
      FFAppendRecs(ARecords, Chunk);
  end;
  Result := True;
end;

function FFReleaseRecords(const AHeld: TFFHeld; const AScreen: TFFVirtualScreen;
  const ALayout: TFFLayoutFn; out ARecords: TArray<TFFRecord>): Boolean;
begin
  Result := FFRecordsEach(AHeld.ReleaseEvents, AScreen, ALayout, ARecords);
end;

function FFLetGoRecords(const AHeld: TFFHeld; const AScreen: TFFVirtualScreen;
  const ALayout: TFFLayoutFn; out ARecords: TArray<TFFRecord>): Boolean;
begin
  Result := FFRecordsEach(AHeld.LetGoEvents, AScreen, ALayout, ARecords);
end;

{ Key-up and button-up records for what a cut-short prefix left down, in
  reverse order. Mirrors keys::ups_for. }
function FFUpsForRecords(const APrefix: TArray<TFFRecord>): TArray<TFFRecord>;
const
  DnFlags: array[0..2] of Cardinal = ($0002, $0008, $0020);
  UpFlags: array[0..2] of Cardinal = ($0004, $0010, $0040);
var
  Down: TArray<TFFRecord>;
  R, U: TFFRecord;
  I, J, K, Drop: Integer;
begin
  SetLength(Down, 0);
  for I := 0 to High(APrefix) do
  begin
    R := APrefix[I];
    case R.Kind of
      rkKey:
        if (R.Flags and FFKEY_UP) = 0 then
        begin
          SetLength(Down, Length(Down) + 1);
          Down[High(Down)] := R;
        end
        else
          for J := Length(Down) - 1 downto 0 do
            if (Down[J].Vk = R.Vk) and (Down[J].Scan = R.Scan) then
            begin
              for K := J to Length(Down) - 2 do
                Down[K] := Down[K + 1];
              SetLength(Down, Length(Down) - 1);
              Break;
            end;
      rkMouse:
        for K := 0 to 2 do
        begin
          if (R.Flags and DnFlags[K]) <> 0 then
          begin
            U.Kind := rkMouse;
            U.Dx := 0;
            U.Dy := 0;
            U.Data := 0;
            U.Flags := UpFlags[K];
            SetLength(Down, Length(Down) + 1);
            Down[High(Down)] := U;
          end;
          if (R.Flags and UpFlags[K]) <> 0 then
            for J := Length(Down) - 1 downto 0 do
              if (Down[J].Kind = rkMouse) and (Down[J].Flags = UpFlags[K]) then
              begin
                for Drop := J to Length(Down) - 2 do
                  Down[Drop] := Down[Drop + 1];
                SetLength(Down, Length(Down) - 1);
                Break;
              end;
        end;
    end;
  end;
  SetLength(Result, Length(Down));
  for I := 0 to High(Down) do
  begin
    Result[I] := Down[Length(Down) - 1 - I];
    if Result[I].Kind = rkKey then
      Result[I].Flags := Result[I].Flags or FFKEY_UP;
  end;
end;

function FFDrive(const AEvents: TFFPlannedEventList; const AScreen: TFFVirtualScreen;
  const ALayout: TFFLayoutFn; const AHeld: TFFHeld; const ASend: TFFSendFn;
  const ASleep: TFFSleepFn; const APause: TFFPauseFn; out AErr: string): Boolean;
var
  Paced: TFFPlannedEventList;
  Gaps: TArray<Boolean>;
  PerEvent: TArray<TArray<TFFRecord>>;
  One: TFFPlannedEventList;
  I, BatchEnd, Left, Sent, N, K, J: Integer;
  Batch: TArray<TFFRecord>;
  Prefix: TArray<TFFRecord>;
  Dangling: TArray<TFFRecord>;
  Release: TArray<TFFRecord>;
  Extra: TArray<TFFRecord>;
  Err: string;
begin
  Result := False;
  AErr := '';
  FFPaceTyping(AEvents, Paced, Gaps);
  SetLength(PerEvent, Length(Paced));
  SetLength(One, 1);
  for I := 0 to High(Paced) do
  begin
    One[0] := Paced[I];
    if not FFRecords(One, AScreen, ALayout, PerEvent[I], Err) then
    begin
      AErr := Err;
      Exit;
    end;
  end;
  I := 0;
  while I < Length(Paced) do
  begin
    if Paced[I].Kind = pekSleep then
    begin
      if Gaps[I] then
      begin
        Err := APause(Paced[I].Ms, AHeld);
        if Err <> '' then
        begin
          FFReleaseRecords(AHeld, AScreen, ALayout, Release);
          AHeld.Clear;
          if Length(Release) > 0 then
            ASend(Release);
          AErr := Err;
          Exit;
        end;
      end
      else
        ASleep(Paced[I].Ms);
      Inc(I);
      Continue;
    end;
    BatchEnd := I;
    while (BatchEnd < Length(Paced)) and (Paced[BatchEnd].Kind <> pekSleep) do
      Inc(BatchEnd);
    SetLength(Batch, 0);
    for K := I to BatchEnd - 1 do
      for N := 0 to High(PerEvent[K]) do
      begin
        SetLength(Batch, Length(Batch) + 1);
        Batch[High(Batch)] := PerEvent[K][N];
      end;
    if Length(Batch) > 0 then
      Sent := ASend(Batch)
    else
      Sent := 0;
    if Sent > Length(Batch) then
      Sent := Length(Batch);
    Left := Sent;
    SetLength(Dangling, 0);
    SetLength(Prefix, 0);
    for K := I to BatchEnd - 1 do
    begin
      N := Length(PerEvent[K]);
      if Left >= N then
      begin
        AHeld.Apply(Paced[K]);
        Dec(Left, N);
      end
      else
      begin
        SetLength(Prefix, Left);
        for J := 0 to Left - 1 do
          Prefix[J] := PerEvent[K][J];
        Dangling := FFUpsForRecords(Prefix);
        Break;
      end;
    end;
    if Sent < Length(Batch) then
    begin
      Release := Dangling;
      FFReleaseRecords(AHeld, AScreen, ALayout, Extra);
      FFAppendRecs(Release, Extra);
      AHeld.Clear;
      if Length(Release) > 0 then
        ASend(Release);
      AErr := 'input: SendInput was blocked part way (UIPI or a secure desktop); held keys released';
      Exit;
    end;
    I := BatchEnd;
  end;
  Result := True;
end;

{ TFFTypingWatch }

constructor TFFTypingWatch.Create(const AUserInput: TFFUserInputFn;
  const AModifiers: TFFModifiersFn; const AFront: TFFFrontFn;
  const AOnTarget: TFFOnTargetFn);
begin
  FUserInput := AUserInput;
  FModifiers := AModifiers;
  FFront := AFront;
  FOnTarget := AOnTarget;
  FInputAtStart := FUserInput();
  FHasWindow := False;
  FWindow := 0;
end;

function TFFTypingWatch.Check(const AHeld: TFFHeld; out AErr: string): Boolean;
var
  Input: UInt64;
  Now: NativeInt;
begin
  Result := True;
  AErr := '';
  Input := FUserInput();
  if Input = FFHooksLostCount then
  begin
    AErr := 'interrupted: the input hooks are lost';
    Exit(False);
  end;
  if Input <> FInputAtStart then
  begin
    AErr := 'interrupted: user input while typing';
    Exit(False);
  end;
  AErr := FModifiers(AHeld);
  if AErr <> '' then
    Exit(False);
  Now := FFront();
  if not FOnTarget(Now) then
  begin
    AErr := 'off_target_window: the target app is no longer in front';
    Exit(False);
  end;
  if not FHasWindow then
  begin
    FHasWindow := True;
    FWindow := Now;
  end
  else if FWindow <> Now then
  begin
    AErr := 'off_target_window: another window came to the front while typing';
    Exit(False);
  end;
end;

end.