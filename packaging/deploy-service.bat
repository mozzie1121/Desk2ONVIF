@echo off
setlocal EnableExtensions

REM Media Relay one-step service deployment.
REM Must stay ASCII-only so cmd.exe parses it under any code page.
REM Double-clicking requests elevation, then calls deploy-service.ps1 next to it.

net session >nul 2>&1
if not "%errorlevel%"=="0" (
  set "MEDIARELAY_SELF=%~f0"
  powershell -NoProfile -ExecutionPolicy Bypass -Command "$q=[char]34; Start-Process -FilePath $env:ComSpec -Verb RunAs -ArgumentList @('/d','/c',($q+$env:MEDIARELAY_SELF+$q))"
  exit /b
)

set "PS64=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if exist "%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe" (
  set "PS64=%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe"
)

if not exist "%~dp0mediarelay.exe" (
  echo [ERROR] Copy deploy-service.bat and deploy-service.ps1 into the extracted package folder.
  echo         mediarelay.exe was not found next to this file.
  echo.
  pause
  exit /b 1
)

if not exist "%~dp0deploy-service.ps1" (
  echo [ERROR] deploy-service.ps1 is missing.
  echo.
  pause
  exit /b 1
)

echo.
echo Media Relay service deployment
echo Package: %~dp0
echo.

"%PS64%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0deploy-service.ps1" -SourceDir "%~dp0."
set "RC=%errorlevel%"

echo.
if not "%RC%"=="0" (
  echo [ERROR] Deployment failed. Review the message above before closing this window.
) else (
  echo [OK] Deployment completed.
)
echo.
pause
exit /b %RC%
