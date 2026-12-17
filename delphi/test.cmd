@echo off
rem Builds and runs the DUnitX suite (Win64).
setlocal EnableExtensions
cd /d "%~dp0"

set "PF86=%ProgramFiles(x86)%"
if not defined PF86 set "PF86=%ProgramFiles%"

set "RSVARS=%PF86%\Embarcadero\Studio\22.0\bin\rsvars.bat"
if not exist "%RSVARS%" goto norsvars

rem DUnitX ships as source with Delphi 11; point DUNITX at the folder that
rem contains DUnitX.TestFramework.pas.
if not defined DUNITX set "DUNITX=T:\GIT\ntbysrc_xe\Tools\CodeAnalyzer.SIM\DunitX"
if not exist "%DUNITX%\DUnitX.TestFramework.pas" goto nodunitx

call "%RSVARS%" >nul
if errorlevel 1 goto noenv

if not exist "bin\tests" mkdir "bin\tests"
if not exist "dcu\tests" mkdir "dcu\tests"

set "UNITPATH=src;test;%DUNITX%;%BDS%\lib\win64\release"

echo [test] compiling
dcc64 -B -Q -E"bin\tests" -NU"dcu\tests" -U"%UNITPATH%" -I"%UNITPATH%" -NS"System;Vcl;Winapi;System.Win;Xml" test\FreefallTests.dpr
if errorlevel 1 goto failed

echo [test] running
"bin\tests\FreefallTests.exe"
if errorlevel 1 goto failed

echo [test] PASSED
exit /b 0

:failed
echo [test] FAILED
exit /b 1

:norsvars
echo [test] rsvars.bat not found: "%RSVARS%"
echo [test] Delphi 11.3 ^(Studio\22.0^) is required.
exit /b 1

:nodunitx
echo [test] DUnitX sources not found in "%DUNITX%"
echo [test] Set DUNITX to the folder containing DUnitX.TestFramework.pas.
exit /b 1

:noenv
echo [test] failed to initialize the Delphi environment.
exit /b 1