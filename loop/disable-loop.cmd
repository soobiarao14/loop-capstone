@echo off
setlocal
rem ------------------------------------------------------------------
rem  loop-capstone emergency stop
rem  Disables the heartbeat: writes loop/.disabled (the loop refuses to
rem  run while it exists) and disables the registered scheduled task.
rem  Re-enable with: loop\setup-task-scheduler.ps1 -Enable
rem ------------------------------------------------------------------
set "PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
"%PS%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0setup-task-scheduler.ps1" -Disable
exit /b %ERRORLEVEL%