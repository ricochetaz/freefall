program FreefallGUI;

{ Stage-6 tray app entry: the popover form starts hidden; the tray icon click
  (TTrayIcon.OnClick) or its popup menu toggles it near the work-area bottom-
  right corner. All behaviour lives in the pure units (Settings/TaskBook/Buddy/
  Popover presenter); the form only lays them out. Built by buildgui.cmd into
  bin\FreefallGUI.exe. }

{$APPTYPE GUI}

uses
  Vcl.Forms,
  Freefall.UI.PopoverForm in '..\src\Freefall.UI.PopoverForm.pas';

var
  GUI: TFFPopoverForm;

begin
  Application.Initialize;
  Application.Title := 'Freefall';
  Application.MainFormOnTaskBar := False;
  Application.ShowMainForm := False;
  Application.CreateForm(TFFPopoverForm, GUI);
  Application.Run;
end.