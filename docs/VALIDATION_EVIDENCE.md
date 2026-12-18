# Evidencia de validación

**Fecha:** 2026-12-18 (America/Managua)  
**Host:** Windows 11 Pro 64-bit, Windows PowerShell 5.1.26100.10248, usuario sin token de Administrador.

Esta separación es deliberada: **lo que se ejecutó realmente** se distingue de las pruebas simuladas y de lo que queda pendiente en Windows 7. Los resultados de simulación prueban la lógica del código con dobles de prueba; no acreditan una instalación ni un arranque real.

## 0. Actualización 18-12-2026 (tarde)

| Prueba | Resultado |
| --- | --- |
| Compilación real como Administrador, `-Target Core` (09:42) | Todas las etapas `ok`; ISO de desarrollo de 3.1 GB, `install.wim` de 2.7 GB (apto FAT32). Sin pruebas en VM |
| Compilación real `-Target All` (12:22) | Fases 1–2 `ok`; Fase 3 abortó por categorías de drivers vacías (corregido luego con `optionalDriverCategories`); ModPack `ok` |
| Paquetes oficiales de Microsoft descargados del Catálogo (KB4536952, KB4534310, KB4019990, KB4532945, KB4532941) | Firma Authenticode válida de Microsoft y SHA-1 igual al nombre del archivo |
| `Test-RevivalProject.ps1` y `Test-PureHelpers.ps1` tras los cambios de seguridad, actualizaciones y créditos | **50/50** y **67/67** |
| Instalación en VM o hardware real | **Pendiente** (VM VMware preparada) |

## 1. Ejecutado por el líder sobre el proyecto real

| Prueba | Resultado | Evidencia |
| --- | --- | --- |
| Validación estática global con Windows PowerShell 5.1 | **50/50 PASS**, exit 0 | `logs\project_validation.json`, `logs\project_validation_console.txt` |
| Sintaxis PS 5.1 de todos los `.ps1` | 26 scripts, 0 errores de parseo | `logs\project_validation.json` |
| JSON y XML | 8 JSON válidos; 2 plantillas XML bien formadas, raíz/namespace `unattend` y componentes amd64 | `logs\project_validation.json` |
| Lint PowerShell 2.0 de destino | 12 scripts entre `modpack\*.ps1`, `modpack\lib\*.ps1`, verificador y oferta de first-logon; sin cmdlets PS3+, `$PSScriptRoot`, `[ordered]`, `::new`, etc.; UTF-8 con BOM | `logs\project_validation.json` |
| Invariantes de configuración | perfil existe, `wuauserv=4` en ambos perfiles, features protegidas fuera de la lista de retiro, 9 KBs de telemetría/GWX/EOS, catálogo con IDs únicos | `logs\project_validation.json` |
| Validador unattend | en-US y es-ES × assisted/fullauto: exit 0, XML sin marcadores; casos negativos del implementador: exit 1 | `work\unattend_lead_test\`, `work\unattend_validation_test\validation_evidence.txt` |
| Pruebas unitarias del ModPack | **67 PASS / 0 FAIL**, exit 0 | `logs\modpack_helper_tests.txt` |
| Empaquetado real del ModPack | `build.ps1 -Target ModPack` exit **0**; 19 archivos, kit 0.37 MB, ZIP 25 entradas, prueba 7-Zip correcta | `logs\build_20261218_021921.log`, `logs\last_build_summary.json`, `output\MODPACK_REPORT.md`, `output\MODPACK_MANIFEST.json` |
| Manifiesto del ModPack | `status=incomplete`, `runtimeComplete=true`, `configComplete=true`, `syntaxValid=true`, `payloadsComplete=false`, 0/15 payloads esperados, 15 ausentes listados | `output\MODPACK_MANIFEST.json` |
| SHA-256 del ZIP | `92b8cdd97d7593545bb8f2847c59de79bb824efc800c6a67fd5522af5c3073ba` (vigente al cierre; el ZIP contiene marca de tiempo y cambia al reconstruir) | `output\SHA256SUMS.txt` |
| Orquestador Core/All sin elevación | rechazo claro, exit 1, sin crear ISO | `logs\build_core_nonadmin_console.txt` |
| Fase 1 sin elevación | rechazo claro de Administrador, exit 1, sin montar ni modificar nada | log `logs\01_prepare_env_*.log` más reciente |
| QA sin hipervisor | exit 0 con informe; ambos escenarios `blocked`, `passClaimed=false`, checks `null`; no inventa PASS | `work\qa_selftest_lead\qa_report.json`, `logs\08_test_vm_*.log` |
| Verificador invitado ejecutado en el host (no es Win7) | exit 0, JSON válido con checks bool/null, RAM y observaciones legibles; `-SampleSeconds 0` | `work\qa_guest_host_selftest.json` |
| Auditoría de fuente | SHA-256 real de ISO (4.22 GiB); wimlib-imagex 1.14.5 lista arquitectura y ediciones reales; oscdimg/7z/PS versions registrados | `docs\SOURCE_ISO_AUDIT.md`, `logs\host_tools_and_wim_audit.txt` |

### Hallazgo corregido durante la integración

La primera ejecución real de `build.ps1 -Target ModPack` terminó la Fase 6 correctamente pero el orquestador devolvió error al formatear su resumen (`OrderedDictionary` no contiene `ToArray`). Se corrigió el bucle de impresión, se reconstruyó el kit y la ejecución final terminó con exit 0. Este defecto no habría sido detectado solo con el parseo y demuestra por qué se ejecutó el empaquetado real.

También se reconciliaron las precondiciones de estado entre fases: Fase 2 deja `updates-integrated`, Fase 3 esperaba inicialmente `prepared` y Fase 4 no aceptaba `drivers-injected`. Ahora 03 acepta `prepared`/`updates-integrated`, 04 acepta `prepared`/`updates-integrated`/`drivers-injected` y 05 acepta también `drivers-injected`. Sin esta revisión, un Core con todos los insumos se habría detenido entre 02→03→04 aunque cada script funcionara aisladamente.

En la revisión de seguimiento se añadió a Fase 2 un reintento defensivo único sin `/NoEdge` tras un fallo no benigno del primer intento (que sí usa `/NoEdge` como exige el contrato). Conserva los logs de ambos intentos y lo declara en `state.simplix` y `warnings`; no garantiza ausencia de Edge. Solo se validó sintaxis y flujo estático; el binario Simplix real no está disponible.

## 2. Pruebas simuladas reportadas por los implementadores

Los siguientes resultados se ejecutaron en el desarrollo con arneses aislados/dobles de DISM, registro o hipervisor; no son mediciones sobre Windows 7 real. Los conjuntos temporales se limpiaron después, por lo que se registran como evidencia de desarrollo, no como artefactos reproducibles completos.

- **Fase 2:** pruebas aisladas de normalización/límites de KB, selección de variantes, extracción MSU/CAB simulada, parser de `/Get-Packages`, las 14 claves TLS, descarga de colmenas en `finally` y escritura atómica.
- **Fase 3:** 63/63 unitarias, 253/253 E2E simulado, 46/46 políticas. Incluye reconstrucción FAT12 real de contenedores de prueba y verificación con 7-Zip, orden KB antes de drivers, reintentos `/ForceUnsigned` solo permitidos y rollback de temporales.
- **Fases 4 y 5:** 154 PASS / 0 FAIL en 10 escenarios de arnés simulado (estado, servicios, registro, blocklist, errores de DISM no fatales, descarga de colmenas). No tocaron el registro real.
- **ModPack:** scanner de patrones prohibidos 0 hallazgos; DryRun reales sin admin de AdaptiveMemory exit 0, FirewallHardening exit 0 (solo consultó; 32 reglas planificadas y 5 tareas existentes únicamente enumeradas), ModernEcosystem exit 0; SDIO exit 10 por ausencia de payload; Apply -DryRun sin admin exit 2. El BAT no se ejecutó para no desencadenar UAC.
- **Fase 6:** pruebas unitarias de BOM, CRLF, evaluación de payloads y checksums; E2E en proyecto sintético temporal (13/15 payloads de prueba, ZIP, reconstrucción con `-SkipZip`, DryRun) y limpieza posterior.
- **Fase 8:** sin hipervisor real instalado, VirtualBox/QEMU no se ejecutaron contra motores reales. Se ejercieron las ramas de creación/arranque/apagado con un `VBoxManage` falso temporal: estado `partial`, `passClaimed=false`, nunca PASS.

## 3. Lo que NO se ejecutó y no puede afirmarse

- No se montó ni modificó ningún WIM; no se aplicaron KBs, Simplix, drivers, UefiSeven ni hardening sobre una imagen real.
- No se generó `output\Win7_x64_Revival_Core.iso`; no hay `output\BUILD_REPORT.md` de Fase 7 porque esa fase no llegó a ejecutarse.
- No se instaló Windows 7 en VM ni hardware; no hay medición real de tiempo de arranque, RAM tras 60 s, TLS dentro de Win7, Supermium, VxKex, toolkit ni SDIO.
- Las pruebas de humo de `Verify-Build.ps1` en este host devuelven `false` para wuauserv/SMB/TLS porque el host Windows 11 no está endurecido con estas políticas; `null` para apps no instaladas. **No son resultados de QA de la ISO.**
- No se validaron los argumentos silenciosos de instaladores de terceros ni la activación OEM/SLIC en Setup real. `verificado=true` en el catálogo de investigación significa procedencia/URL/hash/declaración oficial comprobada documentalmente, no ejecución en Windows 7.

## 4. Cómo repetir

```powershell
cd D:\007-WINDOWS\Win7-x64-Revival-Builder

# Estático (no admin)
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tools\Test-RevivalProject.ps1
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\modpack\tests\Test-PureHelpers.ps1

# Kit ModPack (no admin); volverá a quedar incomplete mientras falten payloads
.\build.ps1 -Target ModPack

# QA de viabilidad sin VM (no admin); no debe declarar PASS
.\scripts\08_test_vm.ps1 -PrepareOnly -ReportDirectory .\work\qa_recheck

# Solo cuando se aporten una ISO oficial x64 limpia y todos los insumos,
# abrir Windows PowerShell COMO ADMINISTRADOR:
.\scripts\00_research_and_catalog.ps1
.\build.ps1 -Target Core -SourceIso .\sources\iso\win7_sp1_x64.iso
```
