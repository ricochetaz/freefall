unit Freefall.Lines;

{ The command lines the brain sends in `computer.commands`, the same grammar
  as the Python and Swift parsers. A straight port of clients/core/src/lines.rs:

    move X Y            click X Y [left|right|middle] [xN]   double X Y
    drag X1 Y1 X2 Y2    scroll X Y DX DY                      type "text"
    press KEY[+KEY]     hold KEY | release KEY                wait MS
    press #N            type #N "text"                        focus #N
    open "App or folder"
    inspect/say/done/note/task/point ...  (no input: noop)

  The brain strips bullets, backticks and click(...) brackets, then sends most
  lines as the model wrote them: `hotkey ctrl+t`, `click 10, 20` and `type
  hello` arrive like that and must mean here what the brain checked. Element
  lines always arrive in the form above. Drawing lines are not implemented on
  Windows (no `draw` capability is sent), like the Rust client. }

interface

uses
  System.SysUtils, Freefall.Protocol.Types;

const
  FFMaxTypeChars = 2000;
  FFMaxWaitMs = 10000;
  FFMaxOpenChars = 200;

type
  TFFLineButton = (llbLeft, llbRight, llbMiddle);

  TFFLineKind = (
    lkMove, lkClick, lkDouble, lkDrag, lkScroll, lkType, lkPress, lkHold,
    lkRelease, lkWait, lkPressElement, lkTypeElement, lkFocusElement,
    lkOpen, lkNoInput);

  { One parsed line. Only the fields of the active Kind are meaningful:
    pointer kinds use X/Y (lkDrag: X/Y is the start, X2/Y2 the end); lkScroll
    adds DX/DY; lkClick adds Button/Clicks; lkPress Keys; lkHold/lkRelease
    Key; lkWait Ms; element kinds ElementId (lkTypeElement also Text);
    lkOpen Target; lkNoInput Verb. Mirrors the Rust Line enum. }
  TFFLine = record
    Kind: TFFLineKind;
    X: Integer;
    Y: Integer;
    X2: Integer;
    Y2: Integer;
    DX: Integer;
    DY: Integer;
    Button: TFFLineButton;
    Clicks: Integer;
    Keys: TFFStringArray;
    Key: string;
    Ms: UInt64;
    ElementId: Integer;
    Text: string;
    Target: string;
    Verb: string;
  end;

{ Parse one line. False + AErr carries the grammar error text (without the
  `bad_command: ` prefix the session adds). Mirrors lines::parse. }
function FFLineParse(const AText: string; out AErr: string;
  out ALine: TFFLine): Boolean;

{ Element lines: press #N / click #N / type #N "text" / focus #N. }
function FFLineIsElement(const ALine: TFFLine): Boolean;

{ The frame-pixel point a pointer line acts on (first point for drag).
  False for element, type, press, hold, release, wait, open and no-input
  lines. Mirrors lines::point. }
function FFLineHasPoint(const ALine: TFFLine; out APX: Integer;
  out APY: Integer): Boolean;

{ Lines that post input. `wait` and no-input lines post nothing.
  Mirrors lines::posts_input. }
function FFLinePostsInput(const ALine: TFFLine): Boolean;

implementation

{ ---- character helpers (the brain sends ASCII; ASCII range is enough) ---- }

function IsAsciiAlpha(C: Char): Boolean;
begin
  Result := (C >= 'A') and (C <= 'Z') or (C >= 'a') and (C <= 'z');
end;

function IsAsciiDigit(C: Char): Boolean;
begin
  Result := (C >= '0') and (C <= '9');
end;

function IsWordChar(C: Char): Boolean;
begin
  Result := IsAsciiAlpha(C) or IsAsciiDigit(C) or (C = '_');
end;

function IsSpaceChar(C: Char): Boolean;
begin
  Result := (C = ' ') or ((C >= #9) and (C <= #13));
end;

function IsControlChar(C: Char): Boolean;
begin
  Result := (Ord(C) < 32) or (Ord(C) = 127);
end;

function LowerCh(C: Char): Char;
begin
  if (C >= 'A') and (C <= 'Z') then
    Result := Char(Ord(C) + 32)
  else
    Result := C;
end;

function FFStrLower(const S: string): string;
var
  I: Integer;
begin
  SetLength(Result, Length(S));
  for I := 1 to Length(S) do
    Result[I] := LowerCh(S[I]);
end;

{ Rust's f64::round_ties_even on a value already range-checked. Notes:
  Int64(V) truncates toward zero; ties pick the even neighbour, for
  positive and negative values alike ("20.5" -> 20, "21.5" -> 22). }
function FFHalfEven(V: Double): Int64;
var
  VI: Int64;
  F: Double;
begin
  VI := Trunc(V);
  F := V - VI;
  if F > 0.5 then
    Result := VI + 1
  else if F < -0.5 then
    Result := VI - 1
  else if (F = 0.5) or (F = -0.5) then
  begin
    if (VI mod 2) = 0 then
      Result := VI
    else if F > 0 then
      Result := VI + 1
    else
      Result := VI - 1;
  end
  else
    Result := VI;
end;

{ A whole or decimal number in the i32 range, rounded half to even like the
  Python and Swift parsers. No exponents. Mirrors lines::int. }
function FFIntTok(const ATok: string; out AOut: Int64;
  out AErr: string): Boolean;
var
  U: string;
  Dot, I: Integer;
  WholeStr, DimStr: string;
  Whole: Int64;
  FracDigits: Int64;
  FracCount: Integer;
  Pow10: Double;
  Sign: Double;
  V: Double;
begin
  AErr := '';
  AOut := 0;
  if ATok = '' then
  begin
    AErr := 'missing number';
    Exit(False);
  end;
  Sign := 1.0;
  U := ATok;
  if U[1] = '-' then
  begin
    Sign := -1.0;
    Delete(U, 1, 1);
  end;
  if U = '' then
  begin
    AErr := 'not a number';
    Exit(False);
  end;
  Dot := Pos('.', U);
  if Dot > 0 then
  begin
    if Dot = Length(U) then
    begin
      AErr := 'not a number';
      Exit(False);
    end;
    WholeStr := Copy(U, 1, Dot - 1);
    DimStr := Copy(U, Dot + 1, MaxInt);
    if WholeStr = '' then
    begin
      AErr := 'not a number';
      Exit(False);
    end;
  end
  else
  begin
    WholeStr := U;
    DimStr := '';
  end;
  for I := 1 to Length(WholeStr) do
    if not IsAsciiDigit(WholeStr[I]) then
    begin
      AErr := 'not a number';
      Exit(False);
    end;
  for I := 1 to Length(DimStr) do
    if not IsAsciiDigit(DimStr[I]) then
    begin
      AErr := 'not a number';
      Exit(False);
    end;
  if Length(WholeStr) > 12 then
  begin
    AErr := 'number out of range';
    Exit(False);
  end;
  Whole := 0;
  for I := 1 to Length(WholeStr) do
    Whole := Whole * 10 + (Ord(WholeStr[I]) - Ord('0'));
  FracDigits := 0;
  FracCount := 0;
  for I := 1 to Length(DimStr) do
    if FracCount < 17 then
    begin
      FracDigits := FracDigits * 10 + (Ord(DimStr[I]) - Ord('0'));
      Inc(FracCount);
    end;
  Pow10 := 1.0;
  for I := 1 to FracCount do
    Pow10 := Pow10 * 10.0;
  V := Whole + FracDigits / Pow10;
  V := V * Sign;
  if (V < -2147483648.0) or (V > 2147483647.0) then
  begin
    AErr := 'number out of range';
    Exit(False);
  end;
  AOut := FFHalfEven(V);
  Result := True;
end;

function FFIsQuoted(const S: string): Boolean;
begin
  Result := (Length(S) >= 2) and (S[1] = S[Length(S)])
    and ((S[1] = '"') or (S[1] = ''''));
end;

{ The text of a line: quoted (`"` or `'`, with `\\ \" \' \n \t` escapes) or as
  written. An unknown escape stays as it is, so the client types exactly the
  text the brain checked. Mirrors lines::unquote. }
function FFUnquote(const S: string; out AOut: string;
  out AErr: string): Boolean;
var
  T, Inner: string;
  Quote: Char;
  I: Integer;
  Escaped, Closed: Boolean;
begin
  AErr := '';
  T := Trim(S);
  if T = '' then
  begin
    AOut := T;
    Exit(True);
  end;
  if (T[1] <> '"') and (T[1] <> '''') then
  begin
    AOut := T;
    Exit(True);
  end;
  Quote := T[1];
  Escaped := False;
  Closed := False;
  for I := 2 to Length(T) do
  begin
    if (not Escaped) and (T[I] = Quote) then
    begin
      Closed := True;
      Break;
    end;
    Escaped := (not Escaped) and (T[I] = '\');
  end;
  if not Closed then
  begin
    AErr := 'unterminated string';
    Exit(False);
  end;
  if not FFIsQuoted(T) then
  begin
    AOut := T;
    Exit(True);
  end;
  Inner := Copy(T, 2, Length(T) - 2);
  AOut := '';
  I := 1;
  while I <= Length(Inner) do
  begin
    if (Inner[I] = '\') and (I < Length(Inner)) then
    begin
      case Inner[I + 1] of
        'n': AOut := AOut + #10;
        't': AOut := AOut + #9;
        '"', '''', '\': AOut := AOut + Inner[I + 1];
      else
        AOut := AOut + '\' + Inner[I + 1];
      end;
      Inc(I, 2);
    end
    else
    begin
      AOut := AOut + Inner[I];
      Inc(I);
    end;
  end;
  Result := True;
end;

function FFTyped(const AText: string; out AErr: string): Boolean;
begin
  if AText = '' then
  begin
    AErr := 'type needs text';
    Exit(False);
  end;
  if Length(AText) > FFMaxTypeChars then
  begin
    AErr := 'text too long';
    Exit(False);
  end;
  Result := True;
end;

{ Arguments, separated by spaces or commas. Mirrors lines::tokens. }
function FFLineTokens(const ARest: string): TFFStringArray;
var
  I: Integer;
  Tok: string;
begin
  SetLength(Result, 0);
  Tok := '';
  for I := 1 to Length(ARest) + 1 do
  begin
    if (I <= Length(ARest)) and not IsSpaceChar(ARest[I])
      and (ARest[I] <> ',') then
      Tok := Tok + ARest[I]
    else
    begin
      if Tok <> '' then
      begin
        SetLength(Result, Length(Result) + 1);
        Result[High(Result)] := Tok;
      end;
      Tok := '';
    end;
  end;
end;

procedure FFSplitPlus(const AText: string; out AParts: TFFStringArray);
var
  Start, I: Integer;
begin
  SetLength(AParts, 0);
  Start := 1;
  for I := 1 to Length(AText) do
    if AText[I] = '+' then
    begin
      SetLength(AParts, Length(AParts) + 1);
      AParts[High(AParts)] := Copy(AText, Start, I - Start);
      Start := I + 1;
    end;
  SetLength(AParts, Length(AParts) + 1);
  AParts[High(AParts)] := Copy(AText, Start, Length(AText) - Start + 1);
end;

{ `cmd+shift+t`, `ctrl + t`, `cmd++` (cmd and "+"). Mirrors lines::combo. }
function FFCombo(const ARest: string; out AKeys: TFFStringArray;
  out AErr: string): Boolean;
var
  Parts: TFFStringArray;
  I: Integer;
  Text: string;
begin
  AErr := '';
  SetLength(AKeys, 0);
  if Pos('+', ARest) = 0 then
  begin
    Parts := FFLineTokens(ARest);
    if Length(Parts) = 0 then
    begin
      AErr := 'missing key';
      Exit(False);
    end;
    SetLength(AKeys, 1);
    AKeys[0] := FFStrLower(Parts[0]);
    Exit(True);
  end;
  Text := '';
  for I := 1 to Length(ARest) do
    if not IsSpaceChar(ARest[I]) then
      Text := Text + LowerCh(ARest[I]);
  FFSplitPlus(Text, Parts);
  if (Length(Text) >= 2) and (Text[Length(Text)] = '+')
    and (Text[Length(Text) - 1] = '+') then
  begin
    SetLength(Parts, Length(Parts) - 2);
    SetLength(Parts, Length(Parts) + 1);
    Parts[High(Parts)] := '+';
  end;
  for I := 0 to High(Parts) do
    if Parts[I] = '' then
    begin
      AErr := 'empty key in combo';
      Exit(False);
    end;
  AKeys := Parts;
  Result := True;
end;

{ Other names the brain accepts for a verb and sends on unchanged.
  Mirrors lines::canonical. }
function FFCanonicalVerb(const AWord: string): string;
begin
  if (AWord = 'doubleclick') or (AWord = 'double_click')
    or (AWord = 'dblclick') then
    Result := 'double'
  else if (AWord = 'rightclick') or (AWord = 'right_click') then
    Result := 'click'
  else if (AWord = 'mouse_move') or (AWord = 'hover') then
    Result := 'move'
  else if (AWord = 'key') or (AWord = 'hotkey') or (AWord = 'keypress') then
    Result := 'press'
  else if AWord = 'sleep' then
    Result := 'wait'
  else if AWord = 'finish' then
    Result := 'done'
  else if AWord = 'write' then
    Result := 'type'
  else
    Result := AWord;
end;

{ `#N` and what follows it. Mirrors lines::element_id. }
function FFElementId(const ARest: string; out AN: Integer;
  out ATail: string; out AErr: string): Boolean;
var
  Stop, I: Integer;
  Digits: string;
  Val: Int64;
  RawTail: string;
begin
  AErr := '';
  AN := 0;
  ATail := '';
  if (ARest = '') or (ARest[1] <> '#') then
  begin
    AErr := 'missing #N';
    Exit(False);
  end;
  Stop := 2;
  while (Stop <= Length(ARest)) and IsAsciiDigit(ARest[Stop]) do
    Inc(Stop);
  Digits := Copy(ARest, 2, Stop - 2);
  if Digits = '' then
  begin
    AErr := 'bad element id';
    Exit(False);
  end;
  Val := 0;
  for I := 1 to Length(Digits) do
  begin
    Val := Val * 10 + (Ord(Digits[I]) - Ord('0'));
    if Val > 4294967295 then
    begin
      AErr := 'bad element id';
      Exit(False);
    end;
  end;
  if (Val < 1) or (Val > 100000) then
  begin
    AErr := 'bad element id';
    Exit(False);
  end;
  RawTail := Copy(ARest, Stop, MaxInt);
  if (RawTail <> '') and IsWordChar(RawTail[1]) then
  begin
    AErr := 'bad element id';
    Exit(False);
  end;
  ATail := Trim(RawTail);
  AN := Integer(Val);
  Result := True;
end;

type
  { Cursor over the whitespace/comma tokens of one line. }
  TFFScan = record
    Toks: TFFStringArray;
    I: Integer;
  end;

function ScanTakeInt(var S: TFFScan; out AOut: Int64;
  out AErr: string): Boolean;
begin
  if S.I >= Length(S.Toks) then
  begin
    AErr := 'missing number';
    Exit(False);
  end;
  Result := FFIntTok(S.Toks[S.I], AOut, AErr);
  if Result then
    Inc(S.I);
end;

function ScanTakeKey(var S: TFFScan; out AKey: string;
  out AErr: string): Boolean;
begin
  if S.I >= Length(S.Toks) then
  begin
    AErr := 'missing key';
    Exit(False);
  end;
  AKey := FFStrLower(S.Toks[S.I]);
  Inc(S.I);
  Result := True;
end;

function FFLineParse(const AText: string; out AErr: string;
  out ALine: TFFLine): Boolean;
var
  Line, Word, Rest, Quoted, Verb, Key, Bout, T2, Tail: string;
  EndPos, I, T, N: Integer;
  Scan: TFFScan;
  V: Int64;
  Right: Boolean;
begin
  AErr := '';
  ALine := Default(TFFLine);
  Line := Trim(AText);
  if Line = '' then
  begin
    AErr := 'empty line';
    Exit(False);
  end;
  EndPos := 1;
  while (EndPos <= Length(Line)) and (IsAsciiAlpha(Line[EndPos])
    or (Line[EndPos] = '_')) do
    Inc(EndPos);
  Word := FFStrLower(Copy(Line, 1, EndPos - 1));
  Rest := Copy(Line, EndPos, MaxInt);
  if (Rest <> '') and IsWordChar(Rest[1]) then
  begin
    T := 1;
    while (T <= Length(Line)) and not IsSpaceChar(Line[T]) do
      Inc(T);
    AErr := 'unknown verb ' + Copy(Line, 1, T - 1);
    Exit(False);
  end;
  Right := (Word = 'rightclick') or (Word = 'right_click');
  Verb := FFCanonicalVerb(Word);
  Rest := Trim(Rest);
  if (Verb = 'focus') or (((Verb = 'press') or (Verb = 'click')
    or (Verb = 'type')) and (Rest <> '') and (Rest[1] = '#')) then
  begin
    if not FFElementId(Rest, N, Tail, AErr) then
      Exit(False);
    if Verb = 'type' then
    begin
      if not FFIsQuoted(Tail) then
      begin
        AErr := 'type #N needs quoted text';
        Exit(False);
      end;
      if not FFUnquote(Tail, T2, AErr) then
        Exit(False);
      if not FFTyped(T2, AErr) then
        Exit(False);
      ALine.Kind := lkTypeElement;
      ALine.ElementId := N;
      ALine.Text := T2;
      Exit(True);
    end;
    if Right or (Tail <> '') then
    begin
      AErr := Verb + ' #N takes no options';
      Exit(False);
    end;
    if Verb = 'focus' then
      ALine.Kind := lkFocusElement
    else
      ALine.Kind := lkPressElement;
    ALine.ElementId := N;
    Exit(True);
  end;
  if (Rest <> '') and (Rest[1] = ':') then
    Quoted := Copy(Rest, 2, MaxInt)
  else
    Quoted := Rest;
  Scan.Toks := FFLineTokens(Rest);
  Scan.I := 0;
  if Verb = 'move' then
    begin
        if not ScanTakeInt(Scan, V, AErr) then Exit(False);
        ALine.X := Integer(V);
        if not ScanTakeInt(Scan, V, AErr) then Exit(False);
        ALine.Y := Integer(V);
        ALine.Kind := lkMove;
      end
      else if Verb = 'click' then
        begin
        if not ScanTakeInt(Scan, V, AErr) then Exit(False);
        ALine.X := Integer(V);
        if not ScanTakeInt(Scan, V, AErr) then Exit(False);
        ALine.Y := Integer(V);
        if Right then
          ALine.Button := llbRight
        else
          ALine.Button := llbLeft;
        ALine.Clicks := 1;
        while Scan.I < Length(Scan.Toks) do
        begin
          T := Scan.I;
          Inc(Scan.I);
          Word := FFStrLower(Scan.Toks[T]);
          if Word = 'left' then
            ALine.Button := llbLeft
          else if Word = 'right' then
            ALine.Button := llbRight
          else if Word = 'middle' then
            ALine.Button := llbMiddle
          else if Word = 'x1' then
            ALine.Clicks := 1
          else if Word = 'x2' then
            ALine.Clicks := 2
          else if Word = 'x3' then
            ALine.Clicks := 3
          else
          begin
            AErr := 'unknown click option ' + Scan.Toks[T];
            Exit(False);
          end;
        end;
        ALine.Kind := lkClick;
      end
      else if Verb = 'double' then
        begin
        if not ScanTakeInt(Scan, V, AErr) then Exit(False);
        ALine.X := Integer(V);
        if not ScanTakeInt(Scan, V, AErr) then Exit(False);
        ALine.Y := Integer(V);
        ALine.Kind := lkDouble;
      end
      else if Verb = 'drag' then
        begin
        if not ScanTakeInt(Scan, V, AErr) then Exit(False);
        ALine.X := Integer(V);
        if not ScanTakeInt(Scan, V, AErr) then Exit(False);
        ALine.Y := Integer(V);
        if not ScanTakeInt(Scan, V, AErr) then Exit(False);
        ALine.X2 := Integer(V);
        if not ScanTakeInt(Scan, V, AErr) then Exit(False);
        ALine.Y2 := Integer(V);
        ALine.Kind := lkDrag;
      end
      else if Verb = 'scroll' then
        begin
        if not ScanTakeInt(Scan, V, AErr) then Exit(False);
        ALine.X := Integer(V);
        if not ScanTakeInt(Scan, V, AErr) then Exit(False);
        ALine.Y := Integer(V);
        if not ScanTakeInt(Scan, V, AErr) then Exit(False);
        ALine.DX := Integer(V);
        if not ScanTakeInt(Scan, V, AErr) then Exit(False);
        ALine.DY := Integer(V);
        ALine.Kind := lkScroll;
      end
      else if Verb = 'type' then
        begin
        if not FFUnquote(Quoted, T2, AErr) then Exit(False);
        if not FFTyped(T2, AErr) then Exit(False);
        ALine.Kind := lkType;
        ALine.Text := T2;
      end
      else if Verb = 'press' then
        begin
        if not FFCombo(Rest, ALine.Keys, AErr) then Exit(False);
        ALine.Kind := lkPress;
      end
      else if (Verb = 'hold') or (Verb = 'release') then
        begin
        if not ScanTakeKey(Scan, Key, AErr) then Exit(False);
        if Key = 'mouse' then
        begin
          if Scan.I < Length(Scan.Toks) then
          begin
            Bout := FFStrLower(Scan.Toks[Scan.I]);
            Inc(Scan.I);
          end
          else
            Bout := 'left';
          if (Bout <> 'left') and (Bout <> 'right') and (Bout <> 'middle') then
          begin
            AErr := 'unknown mouse button "' + Bout + '"';
            Exit(False);
          end;
          Key := 'mouse_' + Bout;
        end;
        ALine.Key := Key;
        if Verb = 'hold' then
          ALine.Kind := lkHold
        else
          ALine.Kind := lkRelease;
      end
      else if Verb = 'wait' then
        begin
        if not ScanTakeInt(Scan, V, AErr) then Exit(False);
        if (V >= 0) and (V <= FFMaxWaitMs) then
        begin
          ALine.Ms := UInt64(V);
          ALine.Kind := lkWait;
        end
        else
        begin
          AErr := 'wait out of range';
          Exit(False);
        end;
      end
      else if Verb = 'open' then
        begin
        if not FFUnquote(Quoted, T2, AErr) then Exit(False);
        if Trim(T2) = '' then
        begin
          AErr := 'open needs an app or folder name';
          Exit(False);
        end;
        if Length(T2) > FFMaxOpenChars then
        begin
          AErr := 'open needs an app or folder name';
          Exit(False);
        end;
        for I := 1 to Length(T2) do
          if IsControlChar(T2[I]) then
          begin
            AErr := 'open needs an app or folder name';
            Exit(False);
          end;
        ALine.Kind := lkOpen;
        ALine.Target := T2;
      end
      else if (Verb = 'inspect') or (Verb = 'say') or (Verb = 'done')
        or (Verb = 'note') or (Verb = 'task') or (Verb = 'point') then
        begin
        ALine.Kind := lkNoInput;
        ALine.Verb := Verb;
      end
      else
        begin
        if Verb = '' then
          AErr := 'empty line'
        else
          AErr := 'unknown verb ' + Verb;
        Exit(False);
      end;
  Result := True;
end;

function FFLineIsElement(const ALine: TFFLine): Boolean;
begin
  Result := ALine.Kind in [lkPressElement, lkTypeElement, lkFocusElement];
end;

function FFLineHasPoint(const ALine: TFFLine; out APX: Integer;
  out APY: Integer): Boolean;
begin
  case ALine.Kind of
    lkMove, lkClick, lkDouble, lkScroll:
      begin
        APX := ALine.X;
        APY := ALine.Y;
        Result := True;
      end;
    lkDrag:
      begin
        APX := ALine.X;
        APY := ALine.Y;
        Result := True;
      end;
  else
    Result := False;
  end;
end;

function FFLinePostsInput(const ALine: TFFLine): Boolean;
begin
  Result := not (ALine.Kind in [lkNoInput, lkWait]);
end;

end.