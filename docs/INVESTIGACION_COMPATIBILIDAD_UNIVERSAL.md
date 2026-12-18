# Investigación ampliada: Windows 7 x64 Revival en "cualquier computadora" (2026-12-18, v2)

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

> Enfoque pedido por el responsable del proyecto: **cómo sí hacerlo**. Cada problema trae la causa, las soluciones ordenadas
> (A = principal, B = alternativa, C = último recurso), cómo se integra en este proyecto, el riesgo y cómo
> comprobarlo. Las fuentes están al final; las afirmaciones de foros se marcan como tales.

---

## 0. Resumen ejecutivo

La ISO actual (output, 09:54) ya resuelve: arranque BIOS + UEFI (UefiSeven), install.wim apto FAT32,
instalación asistida, TLS 1.2, certificados raíz y ModPack (SDIO, VxKex, navegador moderno, etc.).
Lo que le falta para ser universal se reparte en **8 frentes**:

| # | Frente | Síntoma si falta | ¿Se resuelve en la ISO? |
| :- | :--- | :--- | :--- |
| 1 | USB 3.x (xHCI) | Sin teclado/mouse en el instalador | Sí: drivers en boot.wim + install.wim |
| 2 | NVMe / Intel VMD | "No se encontraron discos" | Sí: KB2990941 + driver VMD/RST o desactivar VMD |
| 3 | Firmas de drivers modificados | Driver "no firmado" rechazado | Sí: modo de prueba (testsigning) en el BCD de la ISO |
| 4 | UEFI sin CSM | Cuelgue en el logo | Parcial: UefiSeven ya está; CSMWrap como plan B |
| 5 | ACPI de firmware moderno | Pantalla azul 0xA5 / 0x7E | Parcial: parche ACPI opcional |
| 6 | Gráficos | Pantalla a baja resolución, sin aceleración | Post-instalación (SDIO / paquetes por marca) |
| 7 | Red, Wi-Fi, audio, chipset | Sin internet / sin sonido | Post-instalación (SDIO ya incluido) |
| 8 | Chromebooks | Firmware cerrado, periféricos propietarios | Con firmware alternativo + periféricos USB |

**Además existe una "llave maestra" (sección 9): instalar con WinNTSetup desde un Windows PE moderno**,
que salta casi todos los problemas del instalador de Windows 7 (USB 3, NVMe, VMD) porque el PE moderno sí
ve el hardware, y luego inyecta los drivers en el Windows 7 recién aplicado.

---

## 1. USB 3.0 / 3.1 / 3.2 (prioridad máxima)

**Causa.** Windows 7 no incluye driver xHCI. En equipos sin puertos USB 2.0 el instalador queda sin teclado ni mouse.

**A. Drivers oficiales por fabricante de controlador** (equipos 2011–2016):
- Intel 7/8/9-series (Ivy Bridge a Broadwell): *Intel USB 3.0 eXtensible Host Controller Driver* (ramas 1.0.x, 4.0.x, 5.0.4.43v2).
- AMD (chipsets A-series/FX y Ryzen 1.ª gen): driver USB 3.0 de AMD (incluido en los paquetes de chipset de la época; los fabricantes de placas lo publican).
- ASMedia (ASM1042/1142/2142), Renesas/NEC (µPD720200/720201/720202), VIA (VL80x), Fresco Logic: drivers propios del fabricante, recopilados en los hilos de WinRAID.

**B. Driver xHCI genérico "backport" de Windows 8 (daniel_k)** (equipos 2016 en adelante: Intel 100-series+, Ryzen):
- Es el stack USB de Microsoft (Win8) portado a Win7; reconoce casi cualquier controlador xHCI estándar.
- Está **modificado y sin firma de Microsoft** → requiere la sección 3 (testsigning).
- Reportes de foro: en algunas placas congela el arranque del instalador; en otras funciona el 3.0 pero no el 2.0 tras instalar. Hay que probarlo por plataforma.

**C. Paquetes "Win7 USB patcher" de fabricantes de placas** (Gigabyte *Windows USB Installation Tool*, ASRock *Win 7 USB Patcher*, Intel *Windows 7 USB 3.0 Creator Utility*): hacen lo mismo que la integración de este proyecto, solo sirven como referencia de qué drivers usan.

**Último recurso físico:** teclado/mouse PS/2, un hub USB 2.0 no ayuda (el controlador sigue siendo xHCI), o usar la "llave maestra" (sección 9).

**En el proyecto.**
- Carpetas: `sources\drivers\usb3\intel\`, `\amd\`, `\asmedia\`, `\renesas\`, `\generic-xhci\` (solo .inf/.sys/.cat).
- La Fase 3 los integra con `DISM /Add-Driver /Recurse` en **boot.wim índice 1 y 2 e install.wim**.
- Compilar **sin** `-SkipMissingDrivers`.

**Comprobación en VMware.** Cambiar la VM de prueba a "USB 3.1" (xHCI) y quitar la compatibilidad USB 2.0: si teclado y mouse funcionan en el instalador, el driver está bien integrado.

---

## 2. Discos NVMe, Intel VMD/RST y RAID

**Causa.** Windows 7 SP1 no trae driver NVMe. Además muchas laptops Intel 11.ª gen+ esconden el NVMe detrás de **Intel VMD** (Volume Management Device) y entonces ni siquiera el driver NVMe lo ve.

**A. KB2990941 (NVMe nativo de Microsoft) + KB3087873 (corrige BSOD 0x7E).**
- KB3087873 **ya está integrada**. Falta **KB2990941**: Microsoft la retiró, pero **Lenovo, HP y Dell la siguen publicando** (paquetes de soporte con el .msu oficial firmado). Descargar de ahí y verificar SHA-256.
- Integrar en **boot.wim (1 y 2) e install.wim**.
- Limitación: en Win7 no se puede actualizar el firmware del SSD.

**B. Drivers NVMe de fabricante** (Samsung 2.x/3.x, Intel SSD, OFA NVMe genérico): sirven si KB2990941 da problemas. No mezclar Samsung 1.4.7.6 con KB2990941 (Dell lo advierte).

**C. Intel VMD activo** (síntoma: el instalador no ve discos aun con NVMe integrado):
- Opción 1 (simple): en el BIOS desactivar **VMD** o poner el modo de almacenamiento en **AHCI**.
- Opción 2: integrar el driver **Intel RST/VMD** de una rama que tenga INF para Win7 (las ramas 15.x/16.x tienen variantes con soporte 7; las de 18+ no). Probar por modelo.

**SATA/AHCI:** Windows 7 ya trae `msahci`; para controladoras Intel RST en modo RAID integrar el driver RST.

**En el proyecto.** `sources\updates\` (KB2990941), `sources\drivers\nvme\`, `sources\drivers\ahci\` (RST/VMD).
**Comprobación.** En VMware agregar un disco **NVMe** a la VM: el instalador debe listarlo.

---

## 3. Drivers modificados sin firma: modo de prueba en la ISO

**Causa.** Windows 7 x64 exige firma en drivers de modo kernel; los backports de la comunidad no la tienen.

**A. Activar `testsigning` en el arranque del instalador y del sistema instalado.**
- En la ISO: `bcdedit /store <iso>\boot\bcd /set {default} testsigning on` y lo mismo en `efi\microsoft\boot\bcd`.
- En el sistema instalado: `bcdedit /set testsigning on` desde SetupComplete (o en el BCD offline si se prepara el disco).
- Consecuencia visible: marca de agua "Modo de prueba" en el escritorio (se puede ocultar con herramientas de la comunidad, opcional).

**B. Firmar los drivers con un certificado de prueba propio** (makecert/signtool del WDK) e importarlo en las raíces del sistema: elimina avisos de "editor desconocido" pero sigue necesitando testsigning en x64.

**C. `nointegritychecks`**: no funciona en Win7 x64 con Secure Boot y se considera obsoleto; no usar.

**En el proyecto (IMPLEMENTADO 2026-12-18).** Opción de config `"allowTestSignedDrivers": false` por defecto; al activarla, la Fase 3/7 modifica ambos BCD de la ISO y SetupComplete lo deja activo. **Solo activarla si se incluye el xHCI genérico u otro driver modificado.**

---

## 4. UEFI moderno sin CSM (UEFI Class 3)

**Causa.** Windows 7 usa llamadas de video BIOS (INT 10h). Los equipos "solo UEFI" no las ofrecen → cuelgue en el logo.

**A. Activar CSM / Legacy en el firmware** (la opción más fiable; Microsoft recomienda CSM para Win7). Muchos equipos lo tienen escondido en "Boot", "Advanced", "Launch CSM" o "Legacy Support".

**B. UefiSeven (ya integrado en la ISO)**: emula INT 10h en UEFI. Si falla con "Failed to lock address" o cuelgue, ajustar `UefiSeven.ini` (modo verbose para diagnosticar, forzar resolución) o probar la variante de la comunidad.

**C. CSMWrap (2025, código abierto)**: aplicación EFI que **reinyecta un CSM (SeaBIOS) en firmwares solo UEFI**; se copia como `EFI\BOOT\BOOTX64.EFI`. Su autor reporta funcionamiento en OVMF y algunos Alder Lake-N/S; otros usuarios discuten que no arranca en todos. Es la vía para equipos que **no tienen CSM**: con CSMWrap el equipo arranca la ISO **en modo BIOS**, donde Win7 es estable.
- Integración propuesta: preparar una **USB de arranque alternativa** (o carpeta `efi\csmwrap\` en la ISO con entrada de menú) en vez de reemplazar UefiSeven, para elegir según el equipo.

**D. Deshabilitar `vga.sys`/usar arranque con video básico** (reportado en foros como paso intermedio para pasar el logo).

**E. FlashBoot Pro**: parche comercial de bootmgfw/ntoskrnl. Descartado por la política de cero pagos; se documenta solo como referencia.

**Secure Boot** siempre desactivado. **TPM** no afecta a Win7.

**Comprobación.** VM de prueba #2 en VMware con `firmware = "efi"` (UefiSeven) y, aparte, OVMF en QEMU sin CSM para CSMWrap.

---

## 5. ACPI y procesadores modernos

**Síntomas.** BSOD **0xA5** (ACPI_BIOS_ERROR) al iniciar el instalador; **0x7E/0x7B** en plataformas 300-series+; cuelgues con núcleos híbridos (Alder Lake+).

**A. Actualizar el BIOS del equipo** y, si existe, elegir "ACPI 2.0/legacy OS" o "Other OS".
**B. acpi.sys parcheado de la comunidad** (añade los métodos ACPI 2.0+ que faltan en Win7). El proyecto ya tiene `enableAcpiPatch` (hoy `false`): activarlo crea una variante "moderna" de la ISO. Requiere testsigning (sección 3).
**C. Núcleos híbridos (Intel 12.ª gen+):** desactivar los **E-cores** en el BIOS o limitar a P-cores; Win7 no entiende el planificador híbrido.
**D. Plataformas AMD Ryzen:** método AnandTech: instalar en otro equipo con drivers AMD, ejecutar **sysprep /generalize** y mover el disco (sirve también para pruebas de laboratorio).

---

## 6. Gráficos

- Sin driver, Win7 usa VGA estándar (funciona, sin aceleración ni altas resoluciones en algunos equipos).
- **Intel:** soporte Win7 hasta **10.ª gen** (driver de la rama 15.68). **11.ª gen+ (Iris Xe, Arc): no existe driver Win7** ni modificado conocido → usar VGA estándar o una tarjeta dedicada.
- **NVIDIA:** drivers Win7 hasta las series **RTX 30** (rama 47x, con parches de seguridad publicados hasta 2024 según NVIDIA; verificar la última versión).
- **AMD:** Adrenalin para Win7 hasta **RX 6000 / APU Vega** (ramas 2021–2022; verificar).
- **Workaround para equipos sin driver:** pantalla con driver VGA + escritorio remoto (RDP) desde otra máquina si se necesita más resolución; o tarjeta dedicada compatible.

**En el proyecto.** No integrar en la ISO (son 500 MB–1 GB cada uno). El **ModPack con SDIO** los instala tras el primer arranque. Para equipos sin internet, SDIO ya lleva paquetes offline.

---

## 7. Red, Wi-Fi, audio y chipset

- **Ethernet Intel I219/I225/I226:** los INF de Win7 dejaron de listar los IDs nuevos; existe el truco documentado de usar el driver de **Windows Server 2008 R2** (mismo núcleo que Win7) o INF modificados (requiere testsigning).
- **Realtek LAN/Wi-Fi y audio HD:** Realtek mantuvo drivers Win7 hasta tarde; SDIO los trae.
- **Wi-Fi Intel AX200/AX210+:** sin driver Win7 → usar adaptador USB Wi-Fi compatible o cable.
- **Ruta de emergencia de red:** VMware y la mayoría de PCs antiguos funcionan con Intel e1000 (incluido en Win7).

**En el proyecto.** SDIO en el ModPack (ya incluido, 192 archivos). Opcional: integrar en install.wim solo LAN Intel/Realtek para garantizar internet tras instalar.

---

## 8. Chromebooks — cómo sí hacerlo

La documentación de MrChromebox no da soporte a Windows 7 y los drivers de CoolStar son para Win10/11. **Pero hay caminos reales según el modelo:**

### 8.1 Chromebooks con modo Legacy BIOS (RW_LEGACY / SeaBIOS) — la vía más viable
- Modelos **Haswell/Broadwell 2013–2016** (p. ej. **Acer C720/C740**, HP Chromebook 14, Dell Chromebook 11, Toshiba CB30/CB35, Chromebox CN60/CN62) traen **SeaBIOS** o se les puede instalar el **RW_LEGACY** con el script de MrChromebox.
- Con SeaBIOS el equipo arranca la ISO **en modo BIOS**, el modo más estable de Win7.
- Muchos de estos modelos usan **SSD M.2 SATA** (no eMMC): Win7 los ve con su driver AHCI.
- Lo que no funciona de fábrica en Win7: teclado interno (en algunos modelos), touchpad (Cypress/Elan I2C), gestión de energía. **Workaround: teclado y mouse USB** (en estos modelos los puertos USB 2.0/3.0 son Intel, cubiertos por la sección 1).
- Audio y video: reportes de foro indican que se logra con drivers Intel HD de la época.

### 8.2 Chromebooks modernos con firmware UEFI Full ROM de MrChromebox
- Requiere quitar el **write-protect** (tornillo o batería según modelo) y flashear el **UEFI Full ROM**; anula la garantía.
- Arrancar Win7 en UEFI con UefiSeven, o mejor convertirlo a arranque BIOS con **CSMWrap** (sección 4.C).
- Almacenamiento **eMMC** (Bay Trail, Braswell, Gemini Lake…): Win7 no tiene driver eMMC genérico. Soluciones: (a) instalar en **SSD USB o tarjeta SD externa** y arrancar desde ahí (requiere driver USB 3, sección 1), (b) drivers eMMC de placas industriales con Bay Trail (p. ej. DFI publica procedimiento Win7 + eMMC) adaptados al modelo, (c) reemplazar el almacenamiento si el modelo tiene M.2.
- Periféricos internos: igual que 8.1 → USB externo.

### 8.3 Si el modelo no permite nada de lo anterior
- Instalar Linux en el Chromebook (o usar el contenedor Linux de ChromeOS si el modelo tiene KVM) y correr **Windows 7 en máquina virtual** con esta misma ISO (QEMU/VirtualBox). Funciona completo porque la VM ofrece hardware que Win7 conoce.

**Comprobación.** Mantener una tabla de modelos probados en `docs\` (modelo, firmware, modo de arranque, qué funciona).

---

## 9. "Llave maestra": instalar con WinNTSetup desde un Windows PE moderno

Para equipos donde el instalador de Windows 7 no ve teclado, discos o arranca mal:
1. Arrancar un **Windows PE de Windows 10/11** (trae USB 3, NVMe y VMD de fábrica).
2. Con **WinNTSetup** (gratuito) aplicar `sources\install.wim` de esta ISO a la partición destino, elegir BIOS o UEFI, y **agregar la carpeta de drivers** (USB 3, NVMe, VMD, red) y opcionalmente testsigning.
3. Reiniciar directo en Windows 7, ya con los drivers inyectados.

Ventaja: evita el instalador de Win7 en el hardware moderno. **Propuesta para el proyecto:** documentarlo como "Modo de instalación avanzada" y publicar en `output\` una carpeta `Drivers_Win7_Universal\` lista para apuntarla desde WinNTSetup.

---

## 10. Actualizaciones y seguridad

- Falta el **UpdatePack7R2 de Simplix** (el sitio solo publica un descargador). Sin él, el sistema queda con 5 KBs y Windows Update deshabilitado por diseño.
- Opcional: **Legacy Update** (restaura Windows Update en Win7) si se decide no deshabilitarlo.
- El ModPack ya trae navegador moderno (Supermium), VxKex (API de Win8/10 para programas nuevos) y firewall reforzado.

---

## 11. Plan de trabajo propuesto (orden)

1. Conseguir **KB2990941** (Lenovo/HP/Dell) → `sources\updates\`.
2. Conseguir **UpdatePack7R2** de Simplix → `sources\updates\`.
3. Reunir drivers USB 3 (Intel oficial, AMD, ASMedia, Renesas) → `sources\drivers\usb3\...`.
4. Reunir NVMe/RST-VMD → `sources\drivers\nvme\`, `\ahci\`.
5. Compilar **variante "Estándar"** (solo drivers firmados) sin `-SkipSimplix -SkipMissingDrivers -AllowIncomplete`.
6. Implementar `allowTestSignedDrivers` y compilar **variante "Moderna"** (xHCI genérico + ACPI parcheado + testsigning).
7. Pruebas en VMware: BIOS + USB 2.0 (hecha la VM), BIOS + USB 3.1, UEFI + NVMe, UEFI sin CSM (QEMU/OVMF).
8. Preparar la **USB alternativa con CSMWrap** y la carpeta de drivers para **WinNTSetup**.
9. Pruebas en hardware real: un equipo Intel 6.ª–10.ª gen, uno Ryzen, uno Intel 12.ª gen+ y un Chromebook con SeaBIOS (Acer C720 o similar).

---

## Fuentes

- [WinRAID — drivers Win7 USB 3.0/3.1 para chipsets Intel nuevos](https://winraid.level1techs.com/t/solution-win7-drivers-for-usb-3-0-3-1-controllers-of-new-intel-chipset-systems/33536?page=14)
- [WinRAID — mejores drivers genéricos USB 3 para Win7](https://winraid.level1techs.com/t/find-the-best-win7-generic-drivers-for-usb-3-0-3-1-controllers/34155)
- [WinRAID — drivers USB 3 para chipsets AMD modernos](https://winraid.level1techs.com/t/offer-win7-8-1-drivers-for-usb-3-x-controllers-of-modern-amd-chipsets/33603?page=28)
- [Microsoft KB2990941](https://support.microsoft.com/kb/2990941)
- [Dell 000143402 — NVMe con KB2990941/KB3087873](https://www.dell.com/support/kbdoc/en-ae/000143402/nvme-solid-state-drive-configuration-requirements-for-microsoft-hotfixs-kb2990941-kb3087873)
- [HP SoftPaq sp75656](https://ftp.hp.com/pub/softpaq/sp75501-76000/sp75656.html)
- [Lenovo — hotfix NVMe para Windows 7](https://support.lenovo.com/us/en/downloads/ds121505-microsoft-hotfix-for-installing-windows-7-on-nvme-thinkcentre)
- [CSMWrap (GitHub)](https://github.com/FlyGoat/csmwrap) · [OSnews sobre CSMWrap](https://www.osnews.com/story/144596/cwmwrap-make-uefi-only-systems-boot-bios-based-operating-systems/) · [MSFN — debate CSMWrap](https://msfn.org/board/topic/186793-csmwrap-boot-csm-on-uefi-only-systems/page/8)
- [Guía Windows 7 EFI (UefiSeven)](https://github.com/vinaypundith/windows_7_efi_guide) · [WinRAID — Windows 7 sin CSM](https://winraid.level1techs.com/t/windows-7-without-csm/37832) · [WinRAID — Win7 x64 en Acer Spin 5 (UEFI)](https://winraid.level1techs.com/t6470f52-GUIDE-How-to-install-Windows-x-on-Acer-Spin-laptop-guide-can-be-adapted-to-more-UEFI-class-machines.html)
- [Microsoft — FAQ de arranque (CSM/Int10)](https://learn.microsoft.com/en-us/windows-hardware/drivers/bringup/frequently-asked-questions)
- [Appuals — error 0xA5 en Windows 7](https://appuals.com/0x000000a5-windows-7)
- [AnandTech — Ryzen con Windows 7 x64 (método sysprep)](https://www.anandtech.com/show/11182)
- [WinRAID — Win7 con X570 + Ryzen 5000](https://winraid.level1techs.com/t/problem-win7-x64-install-with-x570-chipset-ryzen-5000-ser-cpu/36103?page=3)
- [Microsoft Community — Windows 7 en hardware nuevo (12.ª gen+)](https://techcommunity.microsoft.com/discussions/windowsinsiderprogram/how-can-i-install-windows-7-on-new-pc-with-modern-hardware/4405563)
- [Intel — gráficos 11.ª a 14.ª gen (solo Win10/11)](https://www.intel.com/content/www/us/en/download/864990/intel-11th-14th-gen-processor-graphics.html?wapkw=driver)
- [MrChromebox FAQ](https://docs.mrchromebox.tech/docs/faq.html) · [Arch Wiki — Acer C720](https://wiki.archlinux.org/title/Acer_C720) · [Chromium — Acer C720/C740](https://www.chromium.org/chromium-os/developer-library/reference/development/developer-information-for-chrome-os-devices/acer-c720-chromebook/)
- [CoolStar — Windows en Chromebooks](https://coolstar.org/chromebook/windows-install.html) · [Techist — Windows en Acer C720](https://www.techist.com/forums/f84/stupid-idea-windows-acer-c720-chromebook-273589/)
- [MSFN — Windows 7 y unidades eMMC](https://msfn.org/board/topic/182562-research-windows-7-and-emmc-drives/page/4) · [DFI BT551 — Win7 en eMMC](https://www.manualslib.com/manual/1094911/Dfi-Bt551.html?page=54)

---

## 12. Prioridad del proyecto: equipos con 4–8 GB de RAM soldada (BIOS, viejos y actuales)

Público objetivo principal: laptops y mini-PC con RAM soldada que no se puede ampliar. Windows 7 con el perfil
`Balanced-4GB` de este proyecto usa ~1 GB en reposo, frente a 2.5–4 GB de Windows 10/11: es exactamente el caso de uso ideal.

| Tipo de equipo con RAM soldada | Obstáculo típico | Solución (secciones) |
| :--- | :--- | :--- |
| Ultrabooks Intel 4.ª–8.ª gen (2014–2018) | USB 3, a veces NVMe | 1 + 2 (variante Estándar) |
| Laptops de gama baja Intel Celeron/Pentium N (Bay Trail, Braswell, Apollo/Gemini Lake, Jasper Lake) | **eMMC** de 32/64 GB, UEFI sin CSM, USB 3 | 1 + 3 + 4 + **12.1** |
| Laptops Intel 10.ª–13.ª gen / Ryzen con 8 GB soldados | NVMe + VMD, UEFI sin CSM, sin gráficos Win7 (11.ª gen+) | 1 + 2.C + 3 + 4 + 5 + 9 |
| Chromebooks (casi todos tienen RAM soldada) | Firmware, eMMC, periféricos | 8 + 12.1 |

### 12.1 Almacenamiento eMMC (el gran tema de los equipos baratos)
- Windows 7 no arranca de eMMC de forma nativa (Windows 8 añadió ese soporte).
- **A.** Backport del stack SD/eMMC de Windows 8 (`sdbus.sys`/`sdstor.sys`) — investigado en MSFN; requiere modificaciones y testsigning; **línea de investigación activa del proyecto**.
- **B.** Instalar Windows 7 en **SSD USB externo o tarjeta SD** y arrancar desde ahí (con driver USB 3 integrado y, si hace falta, WinNTSetup — sección 9). Para equipos de 32 GB de eMMC además libera el almacenamiento interno.
- **C.** Drivers eMMC de placas industriales con el mismo SoC (p. ej. DFI para Bay Trail) adaptados por ID de hardware.
- **D.** Si el equipo tiene ranura M.2 SATA libre (algunos Gemini Lake la traen), poner un SSD SATA: Win7 lo ve sin drivers.

### 12.2 Ajustes recomendados para 4 GB
- Mantener `Balanced-4GB` (SysMain manual, WSearch deshabilitado, efectos visuales moderados).
- Archivo de paginación fijo 2–4 GB; en eMMC/SD lentos, considerar **ReadyBoost** con una USB rápida.
- ModPack: navegador Supermium con uBlock (ya incluido) — es lo que más RAM ahorra en el uso diario.
