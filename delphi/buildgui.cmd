@echo off
rem Builds FreefallGUI.exe (Win64) - the stage-6 tray/popover GUI app.
rem Builds to the same bin\ as the console harness.
setlocal EnableExtensions
cd /d "%~dp0"

set "PF86=%ProgramFiles(x86)%"
if not defined PF86 set "PF86=%ProgramFiles%"

set "RSVARS=%PF86%\Embarcadero\Studio\22.0\bin\rsvars.bat"
if not exist "%RSVARS%" goto norsvars
call "%RSVARS%" >nul
if errorlevel 1 goto noenv

if not exist "bin" mkdir "bin"
if not exist "dcu\win64gui" mkdir "dcu\win64gui"

echo [build-gui] compiling Win64
dcc64 -B -Q -E"bin" -NU"dcu\win64gui" -U"src;%BDS%\lib\win64\release" -I"src" -NS"System;Vcl;Winapi;System.Win;Xml" gui\FreefallGUI.dpr
if errorlevel 1 goto failed

echo [build-gui] OK
echo [build-gui]   bin\FreefallGUI.exe
exit /b 0

:failed
echo [build-gui] FAILED
exit /b 1

:norsvars
echo [build-gui] rsvars.bat not found: "%RSVARS%"
echo [build-gui] Delphi 11.3 ^(Studio\22.0^) is required.
exit /b 1

:noenv
echo [build-gui] failed to initialize the Delphi environment.
exit /b 1