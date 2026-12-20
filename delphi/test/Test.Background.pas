unit Test.Background;

{ Headless vectors for Freefall.Background (ported from clients/windows/src/
  background.rs). FFMessages is pure, so every message vector is checked here
  without any window or Win32 call. }

interface

uses
  DUnitX.TestFramework;

type
  [TestFixture]
  TBackgroundTests = class
  public
    [Test] procedure ClickIsDownAndUpAtThePlannedPoint;
    [Test] procedure TextIsCharsAndNamedKeysAreKeyMessages;
    [Test] procedure ModifierShortcutsAreRefusedInBackground;
    [Test] procedure WheelDeltasMatchTheWindowsWheel;
    [Test] procedure LParamsPackLikeWin32;
    [Test] procedure UnicodeNewlinesAndTabsEmitKeyMessages;
  end;

implementation

uses
  System.SysUtils, Freefall.Plan, Freefall.Keys, Freefall.Background;

{ A neutral planned event; callers set only the fields the kind needs. }
function MkEv(const AKind: TFFPlannedEventKind): TFFPlannedEvent;
begin
  Result.Kind := AKind;
  Result.X := 0;
  Result.Y := 0;
  Result.Button := bLeft;
  Result.DX := 0;
  Result.DY := 0;
  Result.Key := '';
  Result.Text := '';
  Result.Ms := 0;
end;

procedure TBackgroundTests.ClickIsDownAndUpAtThePlannedPoint;
var
  Evs: TArray<TFFPlannedEvent>;
  E: TFFPlannedEvent;
  Msgs: TArray<TFFMsg>;
  Err: string;
begin
  SetLength(Evs, 3);
  E := MkEv(pekMouseMove); E.X := 120.5; E.Y := 40.5; Evs[0] := E;
  E := MkEv(pekMouseDown); Evs[1] := E;
  E := MkEv(pekMouseUp); Evs[2] := E;
  Assert.IsTrue(FFMessages(Evs, Msgs, Err));
  Assert.IsTrue(Length(Msgs) = 2);
  Assert.IsTrue(Msgs[0].Kind = mkMouse);
  Assert.IsTrue(Msgs[0].MsgId = FF_WM_LBUTTONDOWN);
  Assert.IsTrue(Msgs[0].X = 120.5);
  Assert.IsTrue(Msgs[0].Y = 40.5);
  Assert.IsTrue(Msgs[0].WParam = FF_MK_LBUTTON);
  Assert.IsTrue(Msgs[1].Kind = mkMouse);
  Assert.IsTrue(Msgs[1].MsgId = FF_WM_LBUTTONUP);
  Assert.IsTrue(Msgs[1].X = 120.5);
  Assert.IsTrue(Msgs[1].Y = 40.5);
  Assert.IsTrue(Msgs[1].WParam = 0);

  { A click with no preceding move has no point: refused. }
  SetLength(Evs, 1);
  E := MkEv(pekMouseDown); Evs[0] := E;
  Assert.IsFalse(FFMessages(Evs, Msgs, Err));
  Assert.IsTrue(Pos('no point', Err) > 0);
end;

procedure TBackgroundTests.TextIsCharsAndNamedKeysAreKeyMessages;
var
  Evs: TArray<TFFPlannedEvent>;
  E: TFFPlannedEvent;
  Msgs: TArray<TFFMsg>;
  Err: string;
  S: string;
begin
  { U+00E9 followed by U+1F600 (a grinning face): three UTF-16 units, so the
    unicode event yields three char messages. Built from code units so the
    vector does not depend on the source file's encoding. }
  S := WideChar($00E9);
  S := S + WideChar($D83D) + WideChar($DE00);

  SetLength(Evs, 5);
  E := MkEv(pekUnicode); E.Text := S; Evs[0] := E;
  E := MkEv(pekKeyDown); E.Key := 'return'; Evs[1] := E;
  E := MkEv(pekKeyUp); E.Key := 'return'; Evs[2] := E;
  E := MkEv(pekKeyDown); E.Key := ';'; Evs[3] := E;
  E := MkEv(pekKeyUp); E.Key := ';'; Evs[4] := E;

  Assert.IsTrue(FFMessages(Evs, Msgs, Err));
  Assert.IsTrue(Length(Msgs) = 6);
  Assert.IsTrue(Msgs[3].Kind = mkKey);
  Assert.IsTrue(Msgs[3].MsgId = FF_WM_KEYDOWN);
  Assert.IsTrue(Msgs[3].Vk = FFVK_RETURN);
  Assert.IsTrue(Msgs[5].Kind = mkChar);
  Assert.IsTrue(Msgs[5].Unit16 = $3B); { ';' }
end;

procedure TBackgroundTests.ModifierShortcutsAreRefusedInBackground;
var
  Evs: TArray<TFFPlannedEvent>;
  E: TFFPlannedEvent;
  Msgs: TArray<TFFMsg>;
  Err: string;
begin
  SetLength(Evs, 2);
  E := MkEv(pekKeyDown); E.Key := 'control'; Evs[0] := E;
  E := MkEv(pekKeyDown); E.Key := 's'; Evs[1] := E;
  Assert.IsFalse(FFMessages(Evs, Msgs, Err));
  Assert.IsTrue(Pos('drive mode', Err) > 0);
end;

procedure TBackgroundTests.WheelDeltasMatchTheWindowsWheel;
var
  Evs: TArray<TFFPlannedEvent>;
  E: TFFPlannedEvent;
  Msgs: TArray<TFFMsg>;
  Err: string;
begin
  SetLength(Evs, 2);
  E := MkEv(pekMouseMove); E.X := 1; E.Y := 2; Evs[0] := E;
  E := MkEv(pekScroll); E.DX := 1; E.DY := -2; Evs[1] := E;
  Assert.IsTrue(FFMessages(Evs, Msgs, Err));
  Assert.IsTrue(Length(Msgs) = 2);
  Assert.IsTrue(Msgs[0].Kind = mkWheel);
  Assert.IsTrue(Msgs[0].MsgId = FF_WM_MOUSEWHEEL);
  Assert.IsTrue(Msgs[0].X = 1);
  Assert.IsTrue(Msgs[0].Y = 2);
  Assert.IsTrue(Msgs[0].Delta = -240);
  Assert.IsTrue(Msgs[1].Kind = mkWheel);
  Assert.IsTrue(Msgs[1].MsgId = FF_WM_MOUSEHWHEEL);
  Assert.IsTrue(Msgs[1].X = 1);
  Assert.IsTrue(Msgs[1].Y = 2);
  Assert.IsTrue(Msgs[1].Delta = -120);
end;

procedure TBackgroundTests.LParamsPackLikeWin32;
var
  L: Cardinal;
begin
  L := Cardinal(FFPointLParam(10, 20));
  Assert.IsTrue(L = $0014000A);
  L := Cardinal(FFPointLParam(-1, 0));
  Assert.IsTrue(L = $0000FFFF);
  L := Cardinal(FFKeyLParam(FF_WM_KEYDOWN, $1C, False));
  Assert.IsTrue(L = $001C0001);
  L := Cardinal(FFKeyLParam(FF_WM_KEYUP, $1C, False));
  Assert.IsTrue(L = $C01C0001);
end;

procedure TBackgroundTests.UnicodeNewlinesAndTabsEmitKeyMessages;
var
  Evs: TArray<TFFPlannedEvent>;
  E: TFFPlannedEvent;
  Msgs: TArray<TFFMsg>;
  Err: string;
begin
  SetLength(Evs, 1);
  E := MkEv(pekUnicode); E.Text := 'a' + #13 + #10 + 'b' + #9 + 'c'; Evs[0] := E;
  Assert.IsTrue(FFMessages(Evs, Msgs, Err));
  Assert.IsTrue(Length(Msgs) = 7);
  Assert.IsTrue(Msgs[0].Kind = mkChar);
  Assert.IsTrue(Msgs[0].Unit16 = $61); { 'a' }
  Assert.IsTrue(Msgs[1].Kind = mkKey);
  Assert.IsTrue(Msgs[1].MsgId = FF_WM_KEYDOWN);
  Assert.IsTrue(Msgs[1].Vk = FFVK_RETURN);
  Assert.IsTrue(Msgs[2].Kind = mkKey);
  Assert.IsTrue(Msgs[2].MsgId = FF_WM_KEYUP);
  Assert.IsTrue(Msgs[2].Vk = FFVK_RETURN);
  Assert.IsTrue(Msgs[3].Kind = mkChar);
  Assert.IsTrue(Msgs[3].Unit16 = $62); { 'b' }
  Assert.IsTrue(Msgs[4].Kind = mkKey);
  Assert.IsTrue(Msgs[4].MsgId = FF_WM_KEYDOWN);
  Assert.IsTrue(Msgs[4].Vk = FFVK_TAB);
  Assert.IsTrue(Msgs[5].Kind = mkKey);
  Assert.IsTrue(Msgs[5].MsgId = FF_WM_KEYUP);
  Assert.IsTrue(Msgs[5].Vk = FFVK_TAB);
  Assert.IsTrue(Msgs[6].Kind = mkChar);
  Assert.IsTrue(Msgs[6].Unit16 = $63); { 'c' }
end;

end.