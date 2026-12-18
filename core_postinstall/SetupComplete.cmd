@echo off
rem ============================================================================
rem  Win7-x64-Revival-Builder - Core post-install (Win7 SP1 x64, SYSTEM)
rem  Se ejecuta automaticamente antes del primer inicio de sesion.
rem  NO usa PowerShell 3+ ni depende de Internet.
rem ============================================================================
setlocal EnableExtensions

set "REVIVAL_DIR=%~dp0"
set "REVIVAL_LOG_DIR=%ProgramData%\Win7Revival\Logs"
if not exist "%REVIVAL_LOG_DIR%" mkdir "%REVIVAL_LOG_DIR%" >nul 2>&1
set "REVIVAL_LOG=%REVIVAL_LOG_DIR%\SetupComplete.log"

call :log "INFO" "SetupComplete iniciado. Equipo=%COMPUTERNAME% Arquitectura=%PROCESSOR_ARCHITECTURE%"
if /I not "%PROCESSOR_ARCHITECTURE%"=="AMD64" call :log "WARN" "Se esperaba AMD64; el artefacto Core es exclusivamente x64."

rem ----------------------------------------------------------------------------
rem  1) Certificados raiz offline.
rem     Formato aceptado: certs\*.cer / *.crt / *.pem importables por certutil.
rem     Opcional: certs\authrootstl.cab + certs\updroots.exe (herramienta Microsoft
rem     aportada por el usuario). No se descarga nada durante el setup.
rem ----------------------------------------------------------------------------
set "CERTS=%REVIVAL_DIR%certs"
set /a CERT_OK=0
set /a CERT_FAIL=0

if not exist "%CERTS%" goto :certs_done

if exist "%CERTS%\updroots.exe" if exist "%CERTS%\authrootstl.cab" call :update_stl

for %%F in ("%CERTS%\*.cer" "%CERTS%\*.crt" "%CERTS%\*.pem") do call :import_cert "%%~fF"

:certs_done
if %CERT_OK% EQU 0 if %CERT_FAIL% EQU 0 call :log "WARN" "No hay certificados raiz offline en core_postinstall\certs. Las cadenas modernas pueden fallar hasta actualizar raices."
call :log "INFO" "Certificados raiz importados OK=%CERT_OK% FALLOS=%CERT_FAIL%"

rem ----------------------------------------------------------------------------
rem  2) Congelacion de tareas conocidas de telemetria/GWX/EOS tambien en el Core,
rem     sin depender de que se aplique el ModPack. Solo toca una lista cerrada.
rem ----------------------------------------------------------------------------
set "TASKS_PS=%REVIVAL_DIR%Disable-TelemetryTasks.ps1"
set "PS_EXE=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if not exist "%TASKS_PS%" goto :tasks_done
if not exist "%PS_EXE%" goto :tasks_done
call :log "INFO" "Revisando tareas programadas de telemetria/GWX/EOS..."
"%PS_EXE%" -NoProfile -ExecutionPolicy Bypass -File "%TASKS_PS%" >>"%REVIVAL_LOG%" 2>&1
if errorlevel 1 call :log "WARN" "El revisor de tareas devolvio error; se continua sin bloquear el inicio de sesion."
if not errorlevel 1 call :log "INFO" "Revisor de tareas finalizado (detalle en este log)."
:tasks_done

rem ----------------------------------------------------------------------------
rem  3) Oferta opcional del ModPack desde USB tras el primer inicio de sesion.
rem     Solo se registra una tarea RunOnce; no se instala nada de forma silenciosa
rem     y el usuario decide mediante un cuadro de dialogo Si/No.
rem ----------------------------------------------------------------------------
if /I "%REVIVAL_ENABLE_MODPACK_PROMPT%"=="0" goto :after_modpack
if not exist "%REVIVAL_DIR%Prompt-ModPack.cmd" goto :after_modpack
if not exist "%REVIVAL_DIR%Invoke-RevivalModPack.ps1" goto :after_modpack
reg add "HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\RunOnce" /v Win7RevivalModPackPrompt /t REG_SZ /d "\"%REVIVAL_DIR%Prompt-ModPack.cmd\"" /f >>"%REVIVAL_LOG%" 2>&1
if errorlevel 1 call :log "WARN" "No se pudo registrar la oferta RunOnce del ModPack."
if not errorlevel 1 call :log "INFO" "Oferta opcional de ModPack registrada para el primer inicio de sesion."

:after_modpack
call :log "INFO" "SetupComplete finalizado."
endlocal
exit /b 0

:import_cert
if not exist "%~1" goto :eof
certutil -addstore -f Root "%~1" >>"%REVIVAL_LOG%" 2>&1
if errorlevel 1 (
    set /a CERT_FAIL+=1
    call :log "WARN" "certutil no pudo importar %~nx1"
) else (
    set /a CERT_OK+=1
    call :log "OK" "Raiz importada: %~nx1"
)
goto :eof

:update_stl
set "STL_TMP=%TEMP%\Win7RevivalRoots"
if exist "%STL_TMP%" rd /s /q "%STL_TMP%" >nul 2>&1
mkdir "%STL_TMP%" >nul 2>&1
expand.exe -F:* "%CERTS%\authrootstl.cab" "%STL_TMP%" >>"%REVIVAL_LOG%" 2>&1
if errorlevel 1 (
    call :log "WARN" "No se pudo expandir authrootstl.cab."
    goto :eof
)
for %%S in ("%STL_TMP%\*.stl" "%STL_TMP%\*.sst") do call :run_updroots "%%~fS"
goto :eof

:run_updroots
if not exist "%~1" goto :eof
"%CERTS%\updroots.exe" "%~1" >>"%REVIVAL_LOG%" 2>&1
if errorlevel 1 (
    call :log "WARN" "updroots devolvio error al procesar %~nx1"
) else (
    set /a CERT_OK+=1
    call :log "OK" "Lista de confianza procesada: %~nx1"
)
goto :eof

:log
>>"%REVIVAL_LOG%" echo [%DATE% %TIME%] [%~1] %~2
goto :eof
