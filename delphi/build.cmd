@echo off
rem Builds FreefallConsole.exe (Win64) - the stage-0 CLI harness.
setlocal EnableExtensions
cd /d "%~dp0"

set "PF86=%ProgramFiles(x86)%"
if not defined PF86 set "PF86=%ProgramFiles%"

set "RSVARS=%PF86%\Embarcadero\Studio\22.0\bin\rsvars.bat"
if not exist "%RSVARS%" goto norsvars
call "%RSVARS%" >nul
if errorlevel 1 goto noenv

if not exist "bin" mkdir "bin"
if not exist "dcu\win64" mkdir "dcu\win64"

echo [build] compiling Win64
dcc64 -B -Q -E"bin" -NU"dcu\win64" -U"src;%BDS%\lib\win64\release" -I"src" -NS"System" harness\FreefallConsole.dpr
if errorlevel 1 goto failed

echo [build] OK
echo [build]   bin\FreefallConsole.exe
exit /b 0

:failed
echo [build] FAILED
exit /b 1

:norsvars
echo [build] rsvars.bat not found: "%RSVARS%"
echo [build] Delphi 11.3 ^(Studio\22.0^) is required.
exit /b 1

:noenv
echo [build] failed to initialize the Delphi environment.
exit /b 1