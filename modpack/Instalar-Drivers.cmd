@echo off
rem ============================================================================
rem  Win7 Revival - Instalador de drivers de un clic (2026-12-18)
rem  1) Pide permisos de Administrador.
rem  2) Guarda un informe del hardware sin driver (antes y despues).
rem  3) Instala los drivers incluidos en la carpeta "Drivers" (USB 3, NVMe, red...)
rem     con pnputil: Windows solo aplica los que coinciden con el hardware real.
rem  4) Abre SDIO con sus paquetes offline para elegir por categoria (no instala todo a ciegas).
rem  5) Si hay internet, SDIO tambien puede descargar los drivers que falten desde su ventana.
rem ============================================================================
setlocal EnableExtensions EnableDelayedExpansion
net session >nul 2>&1
if errorlevel 1 (
  echo Pidiendo permisos de Administrador...
  powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
  exit /b
)
set "BASE=%~dp0"
set "LOGDIR=%ProgramData%\Win7Revival\Logs"
if not exist "%LOGDIR%" mkdir "%LOGDIR%" >nul 2>&1
set "LOG=%LOGDIR%\Instalar-Drivers.log"
echo ==== %date% %time% Inicio ==== >>"%LOG%"

echo.
echo  [1/4] Revisando hardware sin driver...
wmic path Win32_PnPEntity where "ConfigManagerErrorCode<>0" get Name,DeviceID /format:list >"%LOGDIR%\hardware-sin-driver-antes.txt" 2>nul
type "%LOGDIR%\hardware-sin-driver-antes.txt" | find /c "DeviceID=" > "%TEMP%\w7r_cnt.txt"
set /p FALTAN=<"%TEMP%\w7r_cnt.txt"
echo        Dispositivos sin driver: !FALTAN!
echo Dispositivos sin driver antes: !FALTAN! >>"%LOG%"

echo  [2/4] Instalando drivers incluidos (carpeta Drivers)...
set /a INST=0
if exist "%BASE%Drivers" (
  for /r "%BASE%Drivers" %%F in (*.inf) do (
    pnputil -i -a "%%~fF" >>"%LOG%" 2>&1
    set /a INST+=1
  )
)
echo        INF procesados: !INST!
echo INF procesados: !INST! >>"%LOG%"

echo  [3/4] Buscando SDIO para instalar el resto sin internet...
set "SDIO="
for %%D in ("C:\RevivalTools\SDIO" "%BASE%payloads\SDIO") do (
  if not defined SDIO for %%E in ("%%~D\SDIO_x64*.exe" "%%~D\SDIO_auto*.exe") do if exist "%%~E" set "SDIO=%%~E"
)
if defined SDIO (
  echo        SDIO encontrado: !SDIO!
  echo        Se abre SDIO: marque solo los drivers que falten o la categoria que necesite
  echo        (por ejemplo Video, Audio, Red) y pulse "Instalar". No marque "todo" a ciegas.
  pushd "!SDIO!\.."
  rem sdio-por-categorias-2026-12-18: DRIVER_COMPATIBILITY.md pide instalar por categorias, nunca todo a ciegas;
  rem por eso ya no se usa -autoinstall. -license acepta la licencia; se mantiene el punto de restauracion.
  start "" /wait "!SDIO!" -license
  popd
) else (
  echo        SDIO no encontrado. Ejecute primero el ModPack o Install-DriversSDIO.ps1.
  echo SDIO no encontrado >>"%LOG%"
)

echo  [4/4] Comprobando internet...
ping -n 1 -w 2000 1.1.1.1 >nul 2>&1
if errorlevel 1 (
  echo        Sin internet: cuando se conecte, vuelva a ejecutar este archivo.
) else (
  echo        Con internet: si aun falta algun driver, vuelva a abrir SDIO y use su boton para descargar
  echo        solo los paquetes de la categoria que necesite.
)
rem Equipos AMD: paquete oficial de chipset para Windows 7 (amd-chipset-2026-12-18).
for %%A in ("%BASE%payloads\apps\amd-chipset-win7\AMD_Chipset_Software_Win7_*.exe") do if exist "%%~A" (
  wmic cpu get Manufacturer | find /i "AMD" >nul && (
    echo        Equipo AMD detectado: se abre el instalador oficial de chipset AMD para Windows 7.
    start "" /wait "%%~A"
  )
)

wmic path Win32_PnPEntity where "ConfigManagerErrorCode<>0" get Name,DeviceID /format:list >"%LOGDIR%\hardware-sin-driver-despues.txt" 2>nul
type "%LOGDIR%\hardware-sin-driver-despues.txt" | find /c "DeviceID=" > "%TEMP%\w7r_cnt.txt"
set /p QUEDAN=<"%TEMP%\w7r_cnt.txt"
echo.
echo  Listo. Dispositivos sin driver: antes !FALTAN!, ahora !QUEDAN!.
echo  Informe: %LOGDIR%
echo Dispositivos sin driver despues: !QUEDAN! >>"%LOG%"
echo  Reinicie el equipo para terminar de aplicar los drivers.
pause
endlocal
