@echo off
setlocal
chcp 65001 >nul
set "SCRIPT=%~dp0Compresor_Portable.ps1"
if not exist "%SCRIPT%" (
 echo ERROR: Falta Compresor_Portable.ps1 junto al BAT.
 pause
 exit /b 1
)
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT%" %*
echo.
pause
