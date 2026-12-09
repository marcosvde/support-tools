@echo off
rem Installs EssilorLuxottica Support Tools for the current user (no administrator needed).
powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File "%~dp0Instalar.ps1" %*
if errorlevel 1 (echo. & pause)
