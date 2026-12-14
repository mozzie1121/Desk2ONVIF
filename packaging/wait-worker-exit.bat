@echo off
REM =====================================================================
REM  Wait (bounded) for the Session-1 worker to finish after
REM  "mediarelay.exe --service uninstall".
REM
REM  Why this exists: the uninstaller deletes {app} right after
REM  [UninstallRun]. "mediarelay.exe --service uninstall" waits for the
REM  SCM service to stop, but the worker it launched into the logged-in
REM  user's session finishes a moment later. If the uninstaller runs while
REM  it is still alive, Windows refuses to delete the running exe and its
REM  open log file, leaving a half-removed install directory.
REM
REM  Bounded at 30 seconds. If the worker from THIS install directory is
REM  still alive, terminate only that executable path so Inno can remove
REM  the files. Another Media Relay copy on the machine is left alone.
REM  ASCII-only, same reason as start.bat.
REM =====================================================================
setlocal
for /L %%i in (1,1,30) do (
    tasklist /FI "IMAGENAME eq mediarelay.exe" /NH 2>nul | find /I "mediarelay.exe" >nul
    if errorlevel 1 goto done
    ping -n 2 127.0.0.1 >nul
)
set "MEDIARELAY_EXE=%~dp0mediarelay.exe"
powershell -NoProfile -ExecutionPolicy Bypass -Command "$exe=[IO.Path]::GetFullPath($env:MEDIARELAY_EXE); Get-Process -Name mediarelay -ErrorAction SilentlyContinue | Where-Object { try { [IO.Path]::GetFullPath($_.Path).Equals($exe,[StringComparison]::OrdinalIgnoreCase) } catch { $false } } | Stop-Process -Force -ErrorAction SilentlyContinue"
:done
exit /b 0
