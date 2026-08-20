@echo off
setlocal
rem ------------------------------------------------------------------
rem  loop-capstone production heartbeat
rem  The entry point used by Windows Task Scheduler and by manual daily
rem  runs. Forces the REAL GitHub connector mode ('gh'). It can never be
rem  switched to the test double from here.
rem ------------------------------------------------------------------
cd /d "%~dp0.."
set "LOOP_CONNECTOR_MODE=gh"
set "PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
"%PS%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0run-loop.ps1" -ConnectorMode gh -Label heartbeat %*
exit /b %ERRORLEVEL%