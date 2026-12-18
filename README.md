# Win7-x64-Revival-Builder

> **LECTURA OBLIGATORIA PARA CUALQUIER AGENTE O PERSONA (2026-12-18).** Este proyecto tiene varias notas y bitácoras que se complementan.
> Si lees una, **debes leer todas las demás** antes de cambiar nada:
> 1. `PROGRESS.md` — bitácora principal y sección **HANDOFF** (estado y cambios por fecha).
> 2. `HANDOFF_AUDITORIA_2026-12-18.md` — auditoría y checkpoints (P0/P1/P2) del agente anterior.
> 3. `docs/PROXIMOS_PASOS_AGENTE.md` — tareas ordenadas para el siguiente agente (cuáles están hechas).
> 4. `docs/INVESTIGACION_COMPATIBILIDAD_UNIVERSAL.md` — investigación de compatibilidad universal (USB 3, NVMe, UEFI, Chromebooks, RAM soldada).
> 5. `README.md` — descripción general y uso del builder.
> 6. Resto de `docs/`: `DRIVER_COMPATIBILITY.md`, `COMMUNITY_PATCH_RESEARCH.md`, `MODPACK_IMPLEMENTATION.md`, `TROUBLESHOOTING_MATRIX.md`, `VALIDATION_EVIDENCE.md`, `SOURCE_ISO_AUDIT.md`, `USER_GUIDE_ES.md`.
> 7. Resultados de la última compilación: `output/BUILD_REPORT.md`, `output/DELIVERY_STATUS.md`, `output/MODPACK_REPORT.md`, `logs/last_build_summary.json`.
> 8. Instrucciones originales del proyecto: `D:/007-WINDOWS/win7_x64_revival_master_prompt.md`.
> 9. `docs/SEGURIDAD_Y_ACTUALIZACIONES_PLAN.md` — plan de seguridad máxima, actualizaciones y licencia.
>
> Si agregas una nota nueva, agrégala a esta lista **en todos** estos archivos.
>
> *Repositorio público:* las bitácoras internas (1, 2, 3 y `SOURCE_ISO_AUDIT.md`), los resultados de compilación (7) y el prompt original (8) se conservan solo en el equipo de desarrollo y no se publican.

**Creado por Kevin Mejia (Sommeliere) · [Brecilia Music Universe](https://brecilia.com).** Proyecto comunitario para darle una segunda vida a las computadoras de poca memoria.

Kit modular, auditable y de código abierto para construir dos artefactos complementarios a partir de una ISO oficial limpia de Windows 7 SP1 x64:

1. **Artefacto 1 — ISO Core liviana** (`Win7_x64_Revival_Core.iso`): imagen x64 parcheada de fábrica, con prerrequisitos SHA-2/TLS/NVMe, drivers esenciales, Optimización Base, hardening offline y arranque dual BIOS/UEFI + UEFI Class 3 mediante UefiSeven. Se controla que `install.wim` no supere 3800 MB o se divide automáticamente en `.swm` para FAT32.
2. **Artefacto 2 — Win7_x64_Revival_ModPack**: paquete posterior a la instalación con ajuste adaptativo de memoria, hardening de red, runtimes, aplicaciones puente, SDIO y el panel WinForms **Centro Win7 Revival**.

> **Estado (18-12-2026, 13:00).** Código validado estáticamente (50/50 y 67/67). Insumos completos en el equipo de desarrollo (ISO x64 Professional normalizada, 7 KB base + rollup final público de enero 2020, drivers USB 3 firmados, UefiSeven, 16 apps, SDIO). Existe una ISO de desarrollo anterior (09:42) y un ModPack; ambos son **anteriores** a los últimos cambios de seguridad/actualizaciones. Por decisión del responsable **no se compila de nuevo hasta cerrar todo lo que va dentro de la ISO**. Sin pruebas en VM todavía. Consulte [Estado y avances](PROGRESS.md), [Próximos pasos](docs/PROXIMOS_PASOS_AGENTE.md) y [Seguridad y actualizaciones](docs/SEGURIDAD_Y_ACTUALIZACIONES_PLAN.md).

## Lo que este proyecto no hace

- No incluye ni enlaza cracks, activadores, claves genéricas ni herramientas de evasión de licencias. La activación válida (clave propia de Windows 7 Ultimate) es responsabilidad del usuario.
- No distribuye binarios de Microsoft, Simplix, CoolStar, UefiSeven, Supermium, VxKex-NEXT, SDIO ni de otros terceros. Los insumos los aporta el usuario en `sources\`.
- No se ha probado todavía una instalación real en VM ni en hardware físico. Las mitigaciones están codificadas, pero Windows 7 está fuera de soporte; ninguna configuración lo convierte en un sistema seguro o universalmente compatible.
- No es un producto oficial de Microsoft, Google, MrChromebox ni de los proyectos comunitarios mencionados.

## Requisitos del host de compilación

- Windows 10/11 x64 con **Windows PowerShell 5.1** para el orquestador y las fases de imagen.
- **Administrador** para montar/modificar WIM con DISM (las fases 1–5 y 7). La Fase 6 (ModPack) funciona sin elevación.
- **7-Zip** (`7z.exe`), **DISM** (preferiblemente Windows ADK Deployment Tools) y **oscdimg.exe** firmado por Microsoft. El valor de `paths.oscdimg` en `config\build.config.json` apunta al binario firmado disponible en este equipo (MiniTool Partition Wizard 12, versión 2.55); se verificó su firma, **no** que compile la ISO final. En otro equipo instale Windows ADK y ajuste las rutas o use `-OscdimgPath`.
- Al menos **30 GB libres** en el volumen del proyecto. Para la extracción, exportación y montaje reales conviene más espacio.
- Para QA: VirtualBox o QEMU (opcionales). La medición interior necesita Guest Additions y credenciales; sin ello el QA queda `partial` o `blocked`, nunca aprobado.

## Inicio rápido

Todos los comandos se ejecutan desde la raíz del proyecto:

```powershell
# 1) Inventariar insumos y ver qué falta (no requiere administrador).
.\scripts\00_research_and_catalog.ps1

# 2) Empaquetar SOLO el ModPack (funciona sin elevación).
.\scripts\06_build_modpack.ps1
# o bien usando el orquestador:
.\build.ps1 -Target ModPack

# 3) Validación estática completa del proyecto.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tools\Test-RevivalProject.ps1

# 4) Construir la ISO Core con todos los insumos, en PowerShell como Administrador.
.\build.ps1 -Target Core -SourceIso .\sources\iso\win7_sp1_x64.iso

# 5) Construir ambos artefactos.
.\build.ps1 -Target All
```

Las rutas de la ISO y de las herramientas también pueden indicarse con `-SourceIso` / `-OscdimgPath`. `-Target ModPack` no requiere elevación; `-Target Core` y `-Target All` sí.

### Orquestación

`build.ps1` ejecuta y registra cada etapa:

`01_prepare_env` → `02_integrate_updates` → `03_inject_drivers_boot` → `04_debloat_optimize` → `05_security_hardening` → `06_build_modpack` → `07_build_iso` → (opcional `-RunQA`) `08_test_vm`.

En `-Target All`, el ModPack se empaqueta después del hardening y antes de compilar la ISO para que `BUILD_REPORT.md` incluya su inventario. Si una etapa Core falla, no se compila la ISO; el ModPack independiente aún puede completarse. Al fallar una etapa Core se descartan los montajes pendientes y se ejecuta `DISM /Cleanup-Wim`. Cada ejecución deja logs con marca de tiempo, `logs\last_build_summary.json` y, cuando corresponde, `work\build_state.json`.

### Opciones de desarrollo

`-SkipSimplix`, `-SkipMissingDrivers` y `-AllowIncomplete` permiten generar artefactos de diagnóstico con insumos ausentes. El estado y el reporte los marcan como **incompletos**; nunca deben presentarse como la ISO parcheada final. `-SkipZip` omite el ZIP del ModPack. `-RunQA` solo tiene sentido con la ISO recién construida.

## Estructura

```text
Win7-x64-Revival-Builder/
├── build.ps1                       Orquestador maestro
├── PROGRESS.md / README.md
├── config/                         Configuración, perfiles, catálogo y hashes
├── scripts/                        00–08: fases de compilación y QA
├── unattend/                       Plantillas asistida/fullauto y validador de locale
├── modpack/                        Fuente PS 2.0 del Artefacto 2
├── core_postinstall/               SetupComplete, certificados y verificador invitado
├── docs/                           Investigación, compatibilidad, guía y matriz de errores
├── tools/                          Pruebas estáticas del proyecto
├── sources/                        Insumos aportados por el usuario (no versionados)
├── work/                           Extracción, estado, montajes y catálogos (temporal)
├── logs/                           Logs timestamped y validaciones
└── output/                         Artefactos construidos y reportes
```

Los scripts destino de `modpack\`, más `core_postinstall\Verify-Build.ps1` e `Invoke-RevivalModPack.ps1`, se escriben para **Windows PowerShell 2.0** de Windows 7 SP1 x64. No usan `Get-CimInstance`, `Invoke-WebRequest`, `ConvertFrom-Json`, `$PSScriptRoot` ni otras APIs PS3+. El validador lo comprueba con AST y BOM UTF-8.

## Insumos que debe aportar el usuario

- `sources\iso\`: ISO limpia de Windows 7 SP1 x64 con la edición objetivo (predeterminada: **Ultimate**, en un solo índice).
- `sources\langpacks\es-ES\lp.cab`: paquete de idioma español oficial (KB2483139 x64, extraído del instalador de Microsoft). Se integra antes de las actualizaciones; solo para Ultimate/Enterprise.
- `sources\updates\`: KB4490628, KB4474419, KB2999226, KB3140245, KB3191566, KB2990941 y KB3087873 en variantes x64. Con `"updateSource": "microsoft-rollup"` (predeterminado) se usan además, desde el Catálogo de Microsoft, en `hotfixes\` y con prefijo de orden: `01_` KB4536952 (SSU), `02_` KB4534310 (rollup final público, enero 2020), `03_` KB4019990, `04_` KB4532945 (.NET 3.5.1). `UpdatePack7R2*.exe` solo hace falta con `"updateSource": "simplix"` (no recomendado: instala ESU sin licencia).
- `sources\apps\`: además, `ndp48-kb4532941-x64*.exe` (rollup final de .NET 4.8) que el ModPack aplica tras instalar .NET 4.8.
- `sources\drivers\`: `usb3`, `nvme`, `ahci`, `chromebook`, `lan`, `wifi`; `sdio_packs` para el ModPack; `acpi` solo si se habilita el parche experimental. Para Chromebook se recomienda la convención `chromebook\boot` (eMMC/EC para WinPE) y `chromebook\system` (resto para el sistema).
- `sources\uefi\`: UefiSeven y configuración; ver limitaciones en el reporte de la Fase 3.
- `sources\apps\`: runtimes y aplicaciones; el empaquetador los lleva a `payloads\apps` del ModPack.
- `core_postinstall\certs\`: raíces de confianza verificadas (ver `LEEME.txt`).

No se han inventado hashes: `config\checksums.manifest.json` está vacío de paquetes hasta que se aporten binarios y se calcule su SHA-256. `scripts\00_research_and_catalog.ps1 -UpdateChecksumManifest` puede añadir los presentes.

## Documentación

- [Evidencia de validación y límites](docs/VALIDATION_EVIDENCE.md)
- [Seguridad, actualizaciones y licencia](docs/SEGURIDAD_Y_ACTUALIZACIONES_PLAN.md)
- [Investigación de compatibilidad universal](docs/INVESTIGACION_COMPATIBILIDAD_UNIVERSAL.md)
- [Investigación de proyectos post-EOL](docs/COMMUNITY_PATCH_RESEARCH.md)
- [Compatibilidad de drivers y Chromebooks](docs/DRIVER_COMPATIBILITY.md)
- [Guía de usuario en español](docs/USER_GUIDE_ES.md)
- [Matriz de errores conocidos y mitigaciones](docs/TROUBLESHOOTING_MATRIX.md)
- [Implementación del ModPack](docs/MODPACK_IMPLEMENTATION.md)
- Inventario de insumos: `work/catalog/summary.md` (lo genera `scripts\00_research_and_catalog.ps1` en tu equipo)

## Aviso

Proyecto comunitario, gratuito y ofrecido "tal cual", sin garantía de ningún tipo. Los autores no se hacen responsables por daños, pérdida de datos ni fallas derivadas de su uso. Todo el código es abierto: revísalo y analiza cualquier archivo con tu antivirus o VirusTotal antes de usarlo. Windows es marca de Microsoft; este proyecto no está afiliado a Microsoft.

## Verificación y límites

`tools\Test-RevivalProject.ps1` valida sintaxis PS 5.1, JSON, XML, invariantes de configuración y compatibilidad PS 2.0 de los scripts destino. Los resultados de la última ejecución están en `logs\project_validation.json`. Las fases offline incluyen sus propias pruebas aisladas/arneses simulados; que esas pruebas pasen **no equivale** a haber instalado Windows 7. Las pruebas reales de imagen y VM solo pueden realizarse con elevación y todos los insumos, y deben registrarse en `output\BUILD_REPORT.md` y `C:\RevivalQA\qa_report.json`.

## Licencia

Librería de scripts original bajo licencia [MIT](LICENSE). Los binarios de terceros que el usuario aporte conservan sus licencias y condiciones; no se redistribuyen aquí.
