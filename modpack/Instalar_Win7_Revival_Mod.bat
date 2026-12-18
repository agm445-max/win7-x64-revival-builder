@echo off
setlocal EnableExtensions
title Instalador ModPack Win7 x64 Revival

rem ============================================================
rem  Lanzador 1-clic del ModPack Win7 x64 Revival.
rem  Comprueba elevacion (WindowsPrincipal) y solicita UAC si falta.
rem  Usa Windows PowerShell 2.0+ de Windows 7; no requiere WMF 5.1.
rem  Para automatizacion: set REVIVAL_NO_PAUSE=1 antes de invocarlo.
rem ============================================================

set "MODPACK_DIR=%~dp0"
set "PS_EXE=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
set "APPLY=%MODPACK_DIR%Apply-ModPack.ps1"

if not exist "%PS_EXE%" (
    echo ERROR: no se encontro Windows PowerShell en:
    echo   %PS_EXE%
    echo Este ModPack esta destinado a Windows 7 SP1 x64 con Windows PowerShell 2.0.
    if not defined REVIVAL_NO_PAUSE pause
    exit /b 1
)
if not exist "%APPLY%" (
    echo ERROR: no se encontro Apply-ModPack.ps1 junto a este lanzador:
    echo   %APPLY%
    if not defined REVIVAL_NO_PAUSE pause
    exit /b 1
)

rem --- Comprobar si ya somos Administrador (sin depender de servicios de red) ---
"%PS_EXE%" -NoProfile -ExecutionPolicy Bypass -Command "$id=[Security.Principal.WindowsIdentity]::GetCurrent(); $p=New-Object Security.Principal.WindowsPrincipal($id); if (-not $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { exit 1 } else { exit 0 }" >nul 2>&1
if errorlevel 1 goto :elevate
goto :run

:elevate
echo Se requieren permisos de Administrador para el ModPack.
echo Solicitando elevacion UAC; acepte el aviso de Windows para continuar...
set "REVIVAL_BAT=%~f0"
set "REVIVAL_BAT_ARGS=%*"
"%PS_EXE%" -NoProfile -ExecutionPolicy Bypass -Command "try { $arg = $env:REVIVAL_BAT_ARGS; if ([string]::IsNullOrEmpty($arg)) { $p = Start-Process -FilePath $env:REVIVAL_BAT -Verb RunAs -PassThru -Wait -ErrorAction Stop } else { $p = Start-Process -FilePath $env:REVIVAL_BAT -ArgumentList $arg -Verb RunAs -PassThru -Wait -ErrorAction Stop }; if ($null -eq $p) { exit 1 }; exit $p.ExitCode } catch { Write-Output ('No se pudo elevar: ' + $_.Exception.Message); exit 1 }"
set "ELEV_RC=%ERRORLEVEL%"
if not "%ELEV_RC%"=="0" (
    echo.
    echo No se pudo completar la elevacion UAC o el proceso elevado devolvio codigo %ELEV_RC%.
    echo Puede ejecutar este archivo con clic derecho ^> Ejecutar como administrador.
    if not defined REVIVAL_NO_PAUSE pause
)
exit /b %ELEV_RC%

:run
rem --- Ejecutar el orquestador con los argumentos recibidos (-Quiet, -DryRun, -SkipNetwork, -SkipModern, -NoGui) ---
"%PS_EXE%" -NoProfile -ExecutionPolicy Bypass -File "%APPLY%" %*
set "RC=%ERRORLEVEL%"
echo.
if "%RC%"=="0" echo El ModPack termino correctamente ^(codigo 0^). Puede haber avisos u omisiones opcionales en los logs.
if "%RC%"=="1" echo El ModPack termino con fallos o advertencias importantes ^(codigo 1^). Revise el resumen y los logs.
if "%RC%"=="2" echo El ModPack requiere permisos de Administrador ^(codigo 2^).
if "%RC%"=="3" echo El ModPack requiere Windows 7 SP1 x64 ^(codigo 3^).
if "%RC%"=="4" echo El ModPack sufrio un error fatal ^(codigo 4^). Revise el log principal.
echo No se reinicia el equipo automaticamente.
if not defined REVIVAL_NO_PAUSE pause
exit /b %RC%
