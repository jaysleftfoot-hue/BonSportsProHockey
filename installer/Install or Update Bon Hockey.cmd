@echo off
setlocal
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0BonHockey.ps1" %*
set "result=%errorlevel%"
if /i "%~1" neq "-Play" pause
if /i "%~1" equ "-Play" if not "%result%"=="0" pause
exit /b %result%
