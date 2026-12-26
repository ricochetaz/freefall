unit Freefall.UI.Confirm;

{ The confirmation state machine for the desktop UI, mirroring the Swift client
  (BuddyModel.Confirm + ClientSession.confirmWait): brain sends confirm.request
  (confirm_id, summary, countdown_s); the pill counts down; the user answers
  with confirm.reply (confirm_id, approved). Pure logic only, no Win32 and no
  clock of its own: every call takes the current time. A headless client never
  shows a pill and answers via TFFConfirmPolicy (Freefall.Safety), so nothing
  here depends on that unit; the interactive client mode (cpPrompt) parks one
  request in this flow inside TFFClient, and the desktop pill rides the same
  semantics (hover pause, settle window, expiry as denial).

  Semantics ported one for one:
  - the countdown is clamped up to FFConfirmMinTotalS;
  - hovering the pill pauses the countdown (BuddyModel.hoverConfirm);
  - an approval inside the first FFConfirmApproveSettleS after the pill
    appeared is ignored: an input already on its way cannot be the user's
    (BuddyModel.answerConfirm); a denial always counts;
  - when the countdown reaches zero the confirm expires and is answered "no"
    (the plan: таймаут = отказ);
  - a new request replaces the pending one (where a pill can show only one);
  - FFConfirmWait picks the shorter of the brain's countdown and the
    Settings cap, falling back when a value is missing or nonsense. }

interface

uses
  System.Types;

const
  { Approvals arriving sooner than this after the pill appeared are ignored. }
  FFConfirmApproveSettleS = 0.5;

  { The wait used when the brain's countdown or the Settings cap is missing
    or nonsense (ClientSession.confirmWait default). }
  FFConfirmWaitDefaultCapS = 10.0;

  { The floor the brain's countdown is clamped to (BuddyModel.requestConfirm). }
  FFConfirmMinTotalS = 1.0;

  { Gap kept between the confirm pill and the work-area edge when it is moved
    out from under a shell window (Start/search) that covers its usual spot. }
  FFPillMargin = 12;

type
  { What one call resolved, or refused to resolve, the pending confirm. The
    caller replies to the brain: cfeApproved -> approved=true; cfeDenied and
    cfeExpired -> approved=false; cfeNone/cfeSettleIgnored -> nothing sent. }
  TFFConfirmEvent = (
    cfeNone,           { nothing pending, or the countdown is not over yet }
    cfeApproved,       { the user said yes in time; reply approved=true }
    cfeDenied,         { the user said no; reply approved=false }
    cfeExpired,        { the countdown ran out; reply approved=false }
    cfeSettleIgnored); { a too-fresh approval was refused; pill stays pending }

  { One pending confirmation at a time. Time is seconds passed by the caller;
    the unit keeps no clock of its own. After a resolution the id and summary
    stay readable (for logs) while Pending turns false. }
  TFFConfirmFlow = class
  strict private
    FPending: Boolean;
    FId: string;
    FSummary: string;
    FTotal: Double;
    FStart: Double;
    FPausedFor: Double;
    FHoverStart: Double;
    FHovering: Boolean;
  public
    constructor Create;
    function Pending: Boolean;
    function ConfirmId: string;
    function SummaryText: string;
    { Start a new confirmation, replacing any pending one (the replaced id
      gets no reply from here; the session logs and the brain times it out).
      A non-finite or tiny countdown is clamped to FFConfirmMinTotalS. }
    procedure Request(const AId, ASummary: string; ACountdownS, ANow: Double);
    { Seconds left right now; 0 when nothing is pending. Hover time does not
      count against the countdown. }
    function Remaining(ANow: Double): Double;
    { Mouse enters or leaves the pill: the countdown pauses while inside. }
    procedure Hover(Inside: Boolean; ANow: Double);
    function Hovering: Boolean;
    { The user's answer. A denial always counts; an approval inside the first
      FFConfirmApproveSettleS returns cfeSettleIgnored and keeps the pill. }
    function Answer(AApproved: Boolean; ANow: Double): TFFConfirmEvent;
    { Call on every UI tick: when the countdown reaches zero the confirmation
      expires as a denial; otherwise cfeNone. }
    function PollDue(ANow: Double): TFFConfirmEvent;
  end;

{ The wait a confirmation gets: the shorter of the brain's countdown and the
  Settings cap; a missing or nonsense value falls back (the cap itself falls
  back to FFConfirmWaitDefaultCapS). Mirrors ClientSession.confirmWait. }
function FFConfirmWait(ARequestedS, ALimitS: Double): Double;

{ Top-left screen spot for the confirm pill: the first work-area corner in
  order top-left, top-right, bottom-left, bottom-right whose FFPillMargin-
  inset pill rectangle does not overlap any blocker; when every corner is
  covered the bottom-right one is returned. A non-activating topmost window
  still paints above the Start/search scrim, but the shell flyout is drawn in
  a higher band than any app window, so the pill must step out from under it
  to stay readable and answerable. Pure geometry: the caller passes the work
  area (Screen.WorkAreaRect) and the covering rectangle (the foreground
  window's). }
function FFPillCorner(const AWork: TRect; APillW, APillH: Integer;
  const ABlockers: array of TRect): TPoint;

implementation

function FFIsFinite(AValue: Double): Boolean;
var
  Bits: UInt64;
begin
  { NaN and +/-Inf all carry exponent 0x7FF, so finiteness is an integer
    read of the bit pattern: no floating point comparison ever evaluates
    against a non-finite value. }
  Move(AValue, Bits, SizeOf(Bits));
  Result := ((Bits shr 52) and $7FF) <> $7FF;
end;

function FFConfirmWait(ARequestedS, ALimitS: Double): Double;
var
  Cap, Asked: Double;
begin
  Cap := FFConfirmWaitDefaultCapS;
  if FFIsFinite(ALimitS) then
    if ALimitS > 0.0 then
      Cap := ALimitS;
  Asked := Cap;
  if FFIsFinite(ARequestedS) then
    if ARequestedS > 0.0 then
      Asked := ARequestedS;
  if Asked < Cap then
    Result := Asked
  else
    Result := Cap;
end;

function FFPillCorner(const AWork: TRect; APillW, APillH: Integer;
  const ABlockers: array of TRect): TPoint;

  function Clear(AX, AY: Integer): Boolean;
  var
    Pill, Hit: TRect;
    I: Integer;
  begin
    Pill := Rect(AX, AY, AX + APillW, AY + APillH);
    for I := 0 to High(ABlockers) do
      if IntersectRect(Hit, Pill, ABlockers[I]) then
        Exit(False);
    Result := True;
  end;

var
  X, Y: Integer;
begin
  X := AWork.Left + FFPillMargin;
  Y := AWork.Top + FFPillMargin;
  if Clear(X, Y) then
    Exit(Point(X, Y));
  X := AWork.Right - FFPillMargin - APillW;
  Y := AWork.Top + FFPillMargin;
  if Clear(X, Y) then
    Exit(Point(X, Y));
  X := AWork.Left + FFPillMargin;
  Y := AWork.Bottom - FFPillMargin - APillH;
  if Clear(X, Y) then
    Exit(Point(X, Y));
  { Every corner is covered (or the work area is tiny): the bottom-right one,
    the popover's home, is as good a guess as any. }
  Result := Point(AWork.Right - FFPillMargin - APillW,
    AWork.Bottom - FFPillMargin - APillH);
end;

constructor TFFConfirmFlow.Create;
begin
  inherited Create;
  FPending := False;
  FId := '';
  FSummary := '';
  FTotal := 0.0;
  FStart := 0.0;
  FPausedFor := 0.0;
  FHoverStart := -1.0;
  FHovering := False;
end;

function TFFConfirmFlow.Pending: Boolean;
begin
  Result := FPending;
end;

function TFFConfirmFlow.ConfirmId: string;
begin
  Result := FId;
end;

function TFFConfirmFlow.SummaryText: string;
begin
  Result := FSummary;
end;

procedure TFFConfirmFlow.Request(const AId, ASummary: string;
  ACountdownS, ANow: Double);
begin
  FPending := True;
  FId := AId;
  FSummary := ASummary;
  if FFIsFinite(ACountdownS) then
    if ACountdownS > FFConfirmMinTotalS then
      FTotal := ACountdownS
    else
      FTotal := FFConfirmMinTotalS
  else
    FTotal := FFConfirmMinTotalS;
  FStart := ANow;
  FPausedFor := 0.0;
  FHovering := False;
  FHoverStart := -1.0;
end;

function TFFConfirmFlow.Remaining(ANow: Double): Double;
var
  Paused: Double;
begin
  if not FPending then
    Exit(0.0);
  Paused := FPausedFor;
  if FHovering then
    Paused := Paused + (ANow - FHoverStart);
  Result := FTotal - (ANow - FStart - Paused);
  if Result < 0.0 then
    Result := 0.0;
end;

procedure TFFConfirmFlow.Hover(Inside: Boolean; ANow: Double);
begin
  if not FPending then
    Exit;
  if Inside and not FHovering then
  begin
    FHovering := True;
    FHoverStart := ANow;
  end
  else if not Inside and FHovering then
  begin
    FPausedFor := FPausedFor + (ANow - FHoverStart);
    FHovering := False;
    FHoverStart := -1.0;
  end;
end;

function TFFConfirmFlow.Hovering: Boolean;
begin
  Result := FHovering and FPending;
end;

function TFFConfirmFlow.Answer(AApproved: Boolean; ANow: Double): TFFConfirmEvent;
begin
  if not FPending then
    Exit(cfeNone);
  if AApproved and ((ANow - FStart) < FFConfirmApproveSettleS) then
    Exit(cfeSettleIgnored);
  FPending := False;
  if AApproved then
    Result := cfeApproved
  else
    Result := cfeDenied;
end;

function TFFConfirmFlow.PollDue(ANow: Double): TFFConfirmEvent;
begin
  if not FPending then
    Exit(cfeNone);
  if Remaining(ANow) > 0.0 then
    Exit(cfeNone);
  FPending := False;
  Result := cfeExpired;
end;

end.