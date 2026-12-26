program FreefallTests;

{$APPTYPE CONSOLE}
{$STRONGLINKTYPES ON}

uses
  System.SysUtils,
  DUnitX.TestFramework,
  DUnitX.Loggers.Console,
  DUnitX.Loggers.XML.NUnit,
  Test.Types,
  Test.Audio,
  Test.Ink,
  Test.InkRender,
  Test.Json,
  Test.Media,
  Test.Lines,
  Test.Plan,
  Test.Session,
  Test.Privacy,
  Test.Uia,
  Test.Schema,
  Test.Envelope,
  Test.Transport,
  Test.Backend,
  Test.Background,
  Test.Runner,
  Test.Safety,
  Test.Client,
  Test.Settings,
  Test.Credentials,
  Test.BrainProcess,
  Test.BrainConfig,
  Test.ConfirmFlow,
  Test.Onboarding,
  Test.TaskBook,
  Test.Buddy,
  Test.Popover,
  Test.Bridge,
  Test.TalkGate;

var
  Runner: ITestRunner;
  Results: IRunResults;
  ConsoleLogger: ITestLogger;
  XmlLogger: ITestLogger;
begin
  System.ExitCode := 0;
  try
    TDUnitX.CheckCommandLine;
    TDUnitX.Options.ExitBehavior := TDUnitXExitBehavior.Continue;
    TDUnitX.RegisterTestFixture(TTypesTests);
    TDUnitX.RegisterTestFixture(TAudioTests);
    TDUnitX.RegisterTestFixture(TFFVoiceCaptureTests);
    TDUnitX.RegisterTestFixture(TFFVoicePlaybackTests);
    TDUnitX.RegisterTestFixture(TInkTests);
    TDUnitX.RegisterTestFixture(TInkRenderTests);
    TDUnitX.RegisterTestFixture(TJsonTests);
    TDUnitX.RegisterTestFixture(TMediaTests);
    TDUnitX.RegisterTestFixture(TLinesTests);
    TDUnitX.RegisterTestFixture(TPlanTests);
    TDUnitX.RegisterTestFixture(TSessionTests);
    TDUnitX.RegisterTestFixture(TPrivacyTests);
    TDUnitX.RegisterTestFixture(TUiaTests);
    TDUnitX.RegisterTestFixture(TSchemaTests);
    TDUnitX.RegisterTestFixture(TEnvelopeTests);
    TDUnitX.RegisterTestFixture(TTransportTests);
    TDUnitX.RegisterTestFixture(TBackendTests);
    TDUnitX.RegisterTestFixture(TBackgroundTests);
    TDUnitX.RegisterTestFixture(TRunnerTests);
  TDUnitX.RegisterTestFixture(TSafetyTests);
    TDUnitX.RegisterTestFixture(TClientTests);
    TDUnitX.RegisterTestFixture(TSettingsTests);
    TDUnitX.RegisterTestFixture(TCredentialTests);
    TDUnitX.RegisterTestFixture(TBrainProcessTests);
    TDUnitX.RegisterTestFixture(TBrainConfigTests);
    TDUnitX.RegisterTestFixture(TConfirmFlowTests);
    TDUnitX.RegisterTestFixture(TOnboardingTests);
    TDUnitX.RegisterTestFixture(TTaskBookTests);
    TDUnitX.RegisterTestFixture(TBuddyTests);
    TDUnitX.RegisterTestFixture(TPopoverTests);
    TDUnitX.RegisterTestFixture(TBridgeTests);
    TDUnitX.RegisterTestFixture(TFFTalkGateTests);
    Runner := TDUnitX.CreateRunner;
    Runner.UseRTTI := True;
    Runner.FailsOnNoAsserts := True;

    if TDUnitX.Options.ConsoleMode <> TDUnitXConsoleMode.Off then
    begin
      ConsoleLogger := TDUnitXConsoleLogger.Create(
        TDUnitX.Options.ConsoleMode = TDUnitXConsoleMode.Quiet);
      Runner.AddLogger(ConsoleLogger);
    end;

    if TDUnitX.Options.XMLOutputFile <> '' then
    begin
      XmlLogger := TDUnitXXMLNUnitFileLogger.Create(TDUnitX.Options.XMLOutputFile);
      Runner.AddLogger(XmlLogger);
    end;

    Results := Runner.Execute;

    if Results.TestCount = 0 then
    begin
      Writeln('No tests were executed.');
      System.ExitCode := 2;
    end
    else
    begin
      Writeln(Format('%d tests, %d failures, %d errors, %d ignored',
        [Results.TestCount, Results.FailureCount, Results.ErrorCount,
         Results.IgnoredCount]));
      if Results.AllPassed then
        System.ExitCode := 0
      else
        System.ExitCode := 1;
    end;
  except
    on E: Exception do
    begin
      Writeln('FATAL: ', E.ClassName, ': ', E.Message);
      System.ExitCode := 3;
    end;
  end;
end.