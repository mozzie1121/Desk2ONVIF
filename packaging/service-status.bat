@echo off
REM =====================================================================
REM  Show the state of the Media Relay Windows service and keep the window
REM  open so the result can be read. ASCII-only, same reason as start.bat.
REM =====================================================================
chcp 65001 >nul
echo.
"%~dp0mediarelay.exe" --service status
echo.
echo --- sc query MediaRelayService ---
sc query MediaRelayService
echo.
echo Stop it with: service-stop.bat  (kill worker in Task Manager -> watchdog restarts it)
echo.
pause
