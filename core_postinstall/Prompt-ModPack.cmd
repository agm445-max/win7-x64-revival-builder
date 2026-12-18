@echo off
rem RunOnce de una sola vez: oculta la consola mientras el cuadro Si/No esta visible.
setlocal
start "" /B powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "%~dp0Invoke-RevivalModPack.ps1"
endlocal
exit /b 0
