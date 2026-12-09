@echo off
setlocal
set "StartupPowerShell=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if exist "%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe" set "StartupPowerShell=%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe"
"%StartupPowerShell%" -NoProfile -STA -NoExit -File "%~dp0Diagnose-Startup.ps1"
endlocal
