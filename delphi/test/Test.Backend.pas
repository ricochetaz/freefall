unit Test.Backend;

interface

uses
  DUnitX.TestFramework;

type
  [TestFixture]
  TBackendTests = class
  public
    [Test] procedure NoTargetBackendsAreUnowned;
    [Test] procedure TargetBackendsReportOwnerProbeWindow;
    [Test] procedure CaptureGrabReturnsFixtureAndCounts;
    [Test] procedure CaptureDisplaysAndBounds;
    [Test] procedure AxRecordsActionViaByKind;
    [Test] procedure InputPostsEventsInDriveMode;
    [Test] procedure InputDryRunMustRaise;
    [Test] procedure InputFailAfterCutsAndReleases;
  end;

implementation

uses
  System.SysUtils, System.Generics.Collections, Freefall.Protocol.Types,
  Freefall.Privacy, Freefall.Plan, Freefall.Backend, Freefall.Backend.Fakes;

function NoBinding: TFFTargetBinding;
begin
  Result.Pid := 0;
  Result.StartTime := 0;
end;

procedure TBackendTests.NoTargetBackendsAreUnowned;
var
  FB: TFFFakeBackends;
  Start: UInt64;
begin
  FB := FFMakeFakeBackends(False, NoBinding);
  Assert.IsFalse(FB.Capture.HasOwner);
  Assert.IsTrue(Length(FB.Capture.WindowList) = 0);
  Assert.IsFalse(FB.Probe.StartTime(4242, Start));
end;

procedure TBackendTests.TargetBackendsReportOwnerProbeWindow;
var
  FB: TFFFakeBackends;
  Target: TFFTargetBinding;
  Win: TFFWindowInfo;
  Start: UInt64;
begin
  Target.Pid := 4242;
  Target.StartTime := 777;
  FB := FFMakeFakeBackends(True, Target);

  Assert.IsTrue(FB.Capture.HasOwner);
  Assert.AreEqual(4242, Integer(FB.Capture.Owner.Pid));
  Assert.IsTrue(Length(FB.Capture.WindowList) = 1);
  Win := FB.Capture.WindowList[0];
  Assert.AreEqual(4242, Integer(Win.Owner.Pid));
  Assert.IsTrue(Win.OnScreen);

  Assert.IsTrue(FB.Probe.StartTime(4242, Start));
  Assert.IsTrue(Start = 777);
end;

procedure TBackendTests.CaptureGrabReturnsFixtureAndCounts;
var
  FB: TFFFakeBackends;
  Plan: TFFCapturePlan;
  Frame: TFFFrame;
  Err: string;
begin
  Plan.Region[0] := 0;
  Plan.Region[1] := 0;
  Plan.Region[2] := 1280;
  Plan.Region[3] := 800;
  FB := FFMakeFakeBackends(False, NoBinding);

  Assert.IsTrue(FB.Capture.Grab(1, Plan, Frame, Err));
  Assert.IsTrue(Length(Frame.Jpeg) = 19952);
  Assert.AreEqual(1280, Integer(Frame.Width));
  Assert.AreEqual(800, Integer(Frame.Height));
  Assert.AreEqual(1, FB.Capture.Grabs);

  Assert.IsTrue(FB.Capture.Grab(1, Plan, Frame, Err));
  Assert.AreEqual(2, FB.Capture.Grabs);
end;

procedure TBackendTests.CaptureDisplaysAndBounds;
var
  FB: TFFFakeBackends;
  Displays: TArray<TFFDisplayInfo>;
  Rect: TFFRect4;
begin
  FB := FFMakeFakeBackends(False, NoBinding);
  Displays := FB.Capture.Displays;
  Assert.IsTrue(Length(Displays) = 1);
  Assert.AreEqual(1, Integer(Displays[0].Id));
  Assert.IsTrue(Displays[0].WidthPt = 1280);
  Assert.IsTrue(Displays[0].HeightPt = 800);

  Assert.IsTrue(FB.Capture.DisplayBounds(1, Rect));
  Assert.IsTrue((Rect[0] = 0) and (Rect[1] = 0) and
    (Rect[2] = 1280) and (Rect[3] = 800));

  Assert.IsFalse(FB.Capture.DisplayBounds(99, Rect));
end;

procedure TBackendTests.AxRecordsActionViaByKind;
var
  FB: TFFFakeBackends;
  El: TFFAxElement;
  Act: TFFAxAction;
  Via: string;
  Err: string;
begin
  FB := FFMakeFakeBackends(False, NoBinding);
  El.HasTitle := True;
  El.Title := 'Save';

  Act.Kind := aakPress;
  Assert.IsTrue(FB.Ax.Act(NoBinding, El, Act, Via, Err));
  Assert.AreEqual('ax-press', Via);

  Act.Kind := aakFocus;
  Assert.IsTrue(FB.Ax.Act(NoBinding, El, Act, Via, Err));
  Assert.AreEqual('ax-focus', Via);

  Act.Kind := aakInsert;
  Act.Text := 'hello';
  Assert.IsTrue(FB.Ax.Act(NoBinding, El, Act, Via, Err));
  Assert.AreEqual('ax-insert', Via);

  Assert.IsTrue(FB.Ax.ActedList.Count = 3);
end;

procedure TBackendTests.InputPostsEventsInDriveMode;
var
  FB: TFFFakeBackends;
  Events: TArray<TFFPlannedEvent>;
  Via: string;
  Err: string;
begin
  SetLength(Events, 2);
  Events[0].Kind := pekKeyDown;
  Events[0].Key := 'ctrl';
  Events[1].Kind := pekMouseDown;
  Events[1].Button := bLeft;

  FB := FFMakeFakeBackends(False, NoBinding);
  Assert.IsTrue(FB.Input.Post(Events, fmDrive, False, NoBinding, Via, Err));
  Assert.AreEqual('hid-events', Via);
  Assert.IsTrue(FB.Input.Posted.Count = 2);
  Assert.IsFalse(FB.Input.Held.IsEmpty);
end;

procedure TBackendTests.InputDryRunMustRaise;
var
  FB: TFFFakeBackends;
  Events: TArray<TFFPlannedEvent>;
begin
  SetLength(Events, 1);
  Events[0].Kind := pekKeyDown;
  Events[0].Key := 'ctrl';

  FB := FFMakeFakeBackends(False, NoBinding);

  Assert.WillRaise(
    procedure
    var
      Via: string;
      Err: string;
    begin
      FB.Input.Post(Events, fmDryRun, False, NoBinding, Via, Err);
    end,
    Exception);
end;

procedure TBackendTests.InputFailAfterCutsAndReleases;
var
  FB: TFFFakeBackends;
  Events: TArray<TFFPlannedEvent>;
  Via: string;
  Err: string;
begin
  SetLength(Events, 3);
  Events[0].Kind := pekKeyDown;
  Events[0].Key := 'a';
  Events[1].Kind := pekKeyDown;
  Events[1].Key := 'b';
  Events[2].Kind := pekKeyDown;
  Events[2].Key := 'c';

  FB := FFMakeFakeBackends(False, NoBinding);
  FB.Input.FailAfter := 1;

  Assert.IsFalse(FB.Input.Post(Events, fmDrive, False, NoBinding, Via, Err));
  { one key posted, then a key-up release event was recorded }
  Assert.IsTrue(FB.Input.Posted.Count = 2);
  Assert.IsTrue(FB.Input.Held.IsEmpty);
end;

end.