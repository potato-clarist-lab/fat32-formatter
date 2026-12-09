@echo off
rem Runs scripts\<command>.ps1 without needing to change the PowerShell execution policy.
rem Usage: .\ai <command> [args]    e.g.  .\ai status   .\ai implement F001 TASK-001 -Implementer local
setlocal
set "AI_DIR=%~dp0"
set "AI_CMD=%~1"
if "%AI_CMD%"=="" (
  echo usage: .\ai ^<command^> [args]
  echo commands: new-feature new-task check pack-task implement run-task wait pack-review ship set-status status metrics selftest
  exit /b 1
)
if not exist "%AI_DIR%scripts\%AI_CMD%.ps1" (
  echo unknown command: %AI_CMD%
  exit /b 1
)
shift
set "AI_ARGS="
:collect
if "%~1"=="" goto run
set AI_ARGS=%AI_ARGS% %1
shift
goto collect
:run
powershell -NoProfile -ExecutionPolicy Bypass -File "%AI_DIR%scripts\%AI_CMD%.ps1" %AI_ARGS%
exit /b %ERRORLEVEL%
