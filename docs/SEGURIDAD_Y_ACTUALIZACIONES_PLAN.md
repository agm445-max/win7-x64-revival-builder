# Plan de seguridad máxima y actualizaciones (2026-12-18)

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
> 9. `docs/SEGURIDAD_Y_ACTUALIZACIONES_PLAN.md` — plan de seguridad máxima, actualizaciones y licencia (este archivo).
>
> Si agregas una nota nueva, agrégala a esta lista **en todos** estos archivos.

Pedido del responsable del proyecto (2026-12-18): quitar todo lo de activación, integrar **todas** las actualizaciones y dejar el sistema
lo más seguro posible antes de publicarlo en GitHub.

**Estado 2026-12-18 12:45 — implementado en código, NO compilado (regla del responsable):** sección 2 (rollups oficiales de Microsoft,
`updateSource=microsoft-rollup`, rollup .NET 4.8 en el ModPack) y de la sección 3 todo lo que se aplica offline: WDigest, hashes,
Spectre/Meltdown, PrintNightmare, SEHOP/DLL, cifrados débiles, firma SMB, sesiones nulas, WPAD, SSDP/UPnP/iphlpsvc, DiagTrack,
WSH, logs de 32 MB e IE retirado. **Pendiente:** cuenta estándar, SRP, bloqueo de cuenta/Invitado (van en vivo, ModPack), antivirus y cifrado (opcionales). Detalle en PROGRESS.md.

---

## 1. Activación y licencia — decisión

- ✅ **La ISO no lleva activador.** Se eliminó `$OEM$` (scripts y certificados OEM de la ISO de terceros) al normalizar la fuente; ningún script del proyecto toca la licencia.
- ✅ **La instalación no se bloquea por la clave** (`ProductKey/WillShowUI=OnError`, sin clave).
- **No se va a desactivar ni puentear el sistema de licencias** (servicio `sppsvc`, `slui`, avisos de "copia no genuina", periodo de gracia). Eso es evadir la licencia y deja el proyecto fuera de GitHub y del uso legal. Tampoco se publica ninguna clave.
- **Los servidores no están "muertos" para claves legítimas:** respuestas de Microsoft Q&A de 2025 indican que una clave retail/OEM válida de la edición correcta todavía activa en línea o con `slui 3`; el portal nuevo `aka.ms/aoh` no sirve para Win7 y la activación telefónica es poco fiable. Equipos con licencia OEM en el BIOS (SLIC) se activan solos con la edición correspondiente.
- Para el usuario final: la guía debe decir "instala sin clave; activa con la clave de tu equipo (etiqueta COA) desde Propiedades del sistema o `slui 3`".

## 2. Actualizaciones — qué es "todas" de forma legal y segura

| Grupo | Hasta | Cómo | Estado |
| :--- | :--- | :--- | :--- |
| Base (SSU, SHA-2, UCRT, TLS 1.2, NVMe) | 2019 | 6 KB oficiales ya en `sources\updates\` | ✅ integradas (falta recompilar con KB2990941) |
| **Último rollup mensual público** (todas las correcciones acumuladas de Windows hasta enero 2020) | 14-ene-2020 | KB4534310 + su SSU (KB4536952) desde el Catálogo de Microsoft | ⏳ descargar e integrar |
| IE11 acumulativo final y .NET 4.8 rollup final | ene-2020 | KB4534251 (IE11), rollup .NET de ene-2020 | ⏳ verificar KB exactos en el Catálogo |
| Retiro de Flash | 2020 | KB4577586 (eliminación de Adobe Flash) | ⏳ |
| **ESU** (feb-2020 → ene-2023) | 2023 | Solo con licencia ESU pagada (MAK). Microsoft ya no la vende para Win7 | ❌ no integrable legalmente |
| Vulnerabilidades 2020–2026 | hoy | **0patch Pro** (micropatches en memoria; el blog de 0patch lista Win7 "sin ESU" como cubierto en mayo 2026) — de pago por equipo | Opción en el ModPack (ya previsto) |

**Sobre Simplix UpdatePack7R2:** incluye las ESU instalándolas sin licencia, modifica telemetría y comprobación de procesador, y su
historial menciona soporte para el activador "ODIN". Por licencia y por cadena de suministro (binario cerrado de un tercero que
parchea el sistema) **no se recomienda para la versión pública**. Alternativa: integrar los rollups oficiales de Microsoft (firmados,
verificables con SHA-256) + 0patch para lo posterior. Si el responsable decide usar Simplix en una compilación privada, documentar que esa
ISO no se publica.

## 3. Endurecimiento adicional (además de lo que ya hace la Fase 5 y el ModPack)

Ya hecho: SMBv1 off, LLMNR off, RDP/Asistencia remota off, AutoRun off, UAC activo, ASLR forzado, TLS 1.2 y SSL/TLS1.0 off,
firewall entrante bloqueado, NetBIOS off, DNS Quad9, DEP AlwaysOn, scripts .vbs/.js asociados al Bloc de notas, WU off.

Propuesto (P = prioridad 1 alta … 3 baja; todo aplicable offline en `install.wim` o en el ModPack, compatible PS 2.0):

| P | Medida | Cómo | Por qué |
| :- | :--- | :--- | :--- |
| 1 | **Cuenta diaria estándar (no administrador)** | OOBE crea usuario estándar + admin separado con contraseña; o el Toolkit lo ofrece | Bloquea la mayoría del malware que necesita privilegios |
| 1 | **Restricción de software (SRP, disponible en Pro)** | Bloquear ejecución en `%TEMP%`, `%APPDATA%`, `%LOCALAPPDATA%`, `Descargas`; lista blanca de `Windows` y `Program Files` | Corta la ejecución de descargas y adjuntos |
| 1 | **Navegador moderno como único** | Quitar IE11 de las características (`Internet-Explorer-Optional-amd64`) tras confirmar que no rompe nada; Supermium + uBlock | IE11 es el mayor vector sin parches |
| 1 | **0patch Pro** | Ya previsto en el ModPack como opción guiada | Cubre vulnerabilidades 2020–2026 |
| 1 | **WDigest y hashes** | `UseLogonCredential=0`, `NoLMHash=1`, `LmCompatibilityLevel=5` | Evita robo de contraseñas en memoria/red |
| 1 | **Mitigaciones Spectre/Meltdown** | `FeatureSettingsOverride=0`, `FeatureSettingsOverrideMask=3` (requiere el rollup) | Activa las mitigaciones de CPU |
| 2 | **PrintNightmare** | `RestrictDriverInstallationToAdministrators=1`, Point and Print sin elevación silenciosa | Spooler queda en automático en Balanced-4GB |
| 2 | **SEHOP y carga segura de DLL** | `DisableExceptionChainValidation=0`, `CWDIllegalInDllSearch=0xFFFFFFFF`, `SafeDllSearchMode=1` | Mitiga exploits clásicos |
| 2 | **Cifrados débiles** | Desactivar RC4, 3DES, NULL y hashes MD5 en SCHANNEL | Complementa TLS 1.2 |
| 2 | **Firma SMB y sesiones nulas** | `RequireSecuritySignature=1`, `RestrictAnonymous=1`, `RestrictAnonymousSAM=1` | Red local más segura |
| 2 | **Servicios de red innecesarios** | WPAD (`WinHttpAutoProxySvc` manual + `DisableWpad`), SSDP, UPnP, Teredo/6to4/ISATAP off | Menos superficie expuesta |
| 2 | **Windows Script Host apagado** | `HKLM\Software\Microsoft\Windows Script Host\Settings\Enabled=0` | Más fuerte que solo reasociar |
| 2 | **Bloqueo de cuenta y contraseñas** | Umbral 10 intentos, Invitado deshabilitado | Fuerza bruta local |
| 3 | **Registro de auditoría** | Inicio de sesión, cambios de cuenta, logs de 32 MB | Saber qué pasó |
| 3 | **Antivirus** | MSE ya no recibe firmas fiables; Bitdefender anuncia soporte Win7 con fechas contradictorias (ene-2026 / ene-2027) → solo mencionar, no integrar | Las capas anteriores importan más |
| 3 | **Cifrado de disco** | BitLocker no existe en Pro; VeraCrypt (verificar última versión que soporta Win7) | Robo del equipo |

Cada medida debe: (a) leerse de vuelta y verificarse como hace la Fase 5, (b) poder desactivarse por config, (c) probarse en la VM
antes de declararla buena (algunas, como SRP e IE11, pueden romper programas).

## 4. Orden de trabajo propuesto

1. Descargar del **Catálogo de Microsoft** los rollups finales públicos (sección 2), verificar firma y SHA-256 → `sources\updates\`.
2. Integrarlos en la Fase 2 (después de las 4 KB base) y recompilar como Administrador.
3. Implementar las medidas P1 de la sección 3 (Fase 5 offline + ModPack), luego P2.
4. Probar en la VM (Tarea 5) y anotar resultados.
5. Publicar en GitHub **solo el código** (sin ISO, WIM, KB, drivers, instaladores, `work\`, `output\`, `logs\`).

## Fuentes

- [0patch blog (mayo 2026)](https://blog.0patch.com/) · [BetaNews — 0patch y Windows 7](https://betanews.com/article/windows-7-updates-0patch)
- [Softpedia — Simplix UpdatePack7R2 changelog](https://www.softpedia.com/progChangelog/Simplix-UpdatePack-7-2008-R2-Changelog-260465.html)
- [Microsoft Q&A — activación de Windows 7](https://learn.microsoft.com/en-gb/answers/questions/5547244/windows-activation) · [Tom's Hardware — fin de la activación telefónica](https://www.tomshardware.com/software/windows/microsoft-silently-kills-windows-and-office-phone-activation-and-forces-online-activation-with-a-microsoft-account-windows-users-are-now-herded-into-an-online-only-portal-for-activation)
- [Microsoft — Windows 7 fin de soporte](https://support.microsoft.com/en-us/windows/windows-7-support-ended-on-january-14-2020-b75d4580-2cc7-895a-2c9c-1466d9a53962) · [Bitdefender — soporte Windows 7](https://www.bitdefender.com/consumer/support/answer/32549/)
