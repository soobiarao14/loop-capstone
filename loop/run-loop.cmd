@echo off
setlocal
rem ------------------------------------------------------------------
rem  loop-capstone manual launcher
rem  Starts the loop once, immediately. Safe to run any time; the loop
rem  guards against overlapping heartbeat instances itself.
rem ------------------------------------------------------------------
cd /d "%~dp0.."
set "PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
"%PS%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0run-loop.ps1" %*
exit /b %ERRORLEVEL%