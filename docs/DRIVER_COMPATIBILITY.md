# Compatibilidad de drivers y estrategia Core / ModPack SDIO

> **Ámbito:** Win7-x64-Revival-Builder · **Fecha de consulta:** 18-12-2026 (America/Managua) · **Objetivo:** Windows 7 SP1 x64 en PCs estándar y, de forma experimental y acotada, en Chromebooks con firmware alternativo.
>
> **Advertencia principal:** este documento no promete soporte universal. Windows 7 está fuera de soporte y los propios proyectos de Chromebooks declaran que **no soportan Windows 7**. La tabla por generación es una guía de riesgos y puntos de verificación; **no es una matriz de compatibilidad probada**. No se inventan IDs de hardware ni se afirma que un driver funcione sin validarlo en la placa concreta.

## 1. Resumen y veredicto

1. **PC estándar (no Chromebook):** la estrategia de dos capas es razonable. **Core** aporta solo lo necesario para instalar y arrancar (almacenamiento, chipset mínimo, entrada, actualizaciones offline); **ModPack SDIO** se aplica después, de forma opt-in, para dispositivos que sigan sin driver. Aun así, cada driver debe validarse en el equipo: no hay soporte universal.
2. **Chromebook con firmware MrChromebox UEFI Full ROM:** es un prerrequisito para poder plantearse siquiera el arranque, pero **no convierte a Windows 7 en soportado**. El firmware añade UEFI (sin CSM), actualiza el EC y elimina ChromeOS. Para Windows 7 haría falta además UefiSeven (shim Int10h) y drivers que, en su mayoría, no existen para Win7.
3. **Veredicto por generación (resumen):**
   - **Haswell y Broadwell:** único caso parcialmente plausible (SSD SATA AHCI + audio HDA), pero sin touchpad/gestos, sin fila superior de teclado garantizada y con Wi-Fi según placa. **Experimental, no soportado.**
   - **Bay Trail y Braswell:** el almacenamiento eMMC es el primer bloqueo; audio HDA posible; sin touchpad. **Experimental solo si se valida el eMMC de esa placa.**
   - **Skylake, Apollo Lake, Kaby Lake y Gemini Lake:** a los bloqueos de almacenamiento se suman el audio SST/SOF y el touchpad I2C-HID sin driver Win7; **no recomendado para Windows 7.**
4. Los drivers de CoolStar/Chrultrabook que habilitan audio y touchpad en Chromebooks **solo funcionan en Windows 8.1 o superior** (declaración de MrChromebox y del propio ecosistema). No hay una vía equivalente para Windows 7.
5. Si el objetivo es un Chromebook utilizable con Windows, la recomendación de los proyectos es **Windows 10/11 reciente** (Chrultrabook) o, si se necesita Win7, **virtualización**. Este proyecto puede documentar el caso experimental, pero no debe presentarlo como camino soportado.

## 2. Prerrequisito de firmware en Chromebooks: MrChromebox UEFI Full ROM

### 2.1 Qué es y por qué se exige

**Hechos verificados (documentación de MrChromebox.tech):**

- **(UEFI) Full ROM** es una imagen completa de firmware que sustituye el firmware de fábrica por una versión personalizada de coreboot + payload UEFI (edk2). Sustituye por completo el arranque de ChromeOS; añade soporte completo de virtualización (VT-x); incluye EC actualizado, con correcciones sobre todo relacionadas con el teclado; y convierte el dispositivo en un equipo x86_64 «tipo PC» (sin ChromeOS).
- **RW_LEGACY** no es equivalente: sustituye el payload de arranque legacy por edk2/SeaBIOS pero mantiene ChromeOS y el arranque verificado; no requiere desactivar la escritura protegida del firmware y no soporta NVRAM UEFI. Está pensado para arranque dual. **Para el escenario de este proyecto (Win7 como único sistema) la especificación exige Full ROM, no RW_LEGACY.**
- **Full ROM elimina la pantalla de modo desarrollador y la capacidad de ejecutar ChromeOS y su modo de recuperación**; implica un riesgo pequeño pero real de bloquear el dispositivo («brick»).
- El firmware se elige por **nombre de placa/HWID** (por ejemplo `PEPPY`, `LULU`, `LARS`), no por marca/modelo comercial. MrChromebox advierte expresamente: *«A device having firmware available (either RW_LEGACY or UEFI Full ROM) does not imply any level of functionality when running an OS other than ChromeOS»*. Es decir, **tener Full ROM no implica que Windows, y menos Win7, funcione**.
- El propio MrChromebox respondió en el foro (03-01-2025) a un usuario que quería Win7 en un Acer R11: *«there is no legacy BIOS support, nor Windows 7 support, for that or any ChromeOS device. If you need Win7, run it in a VM.»* Y en otro hilo (22-10-2025): *«coolstar's drivers only work on Win8.1+»*; para Win7 haría falta firmware tipo legacy propio y drivers propios de touchpad/EC.
- La documentación de Chrultrabook para instalar Windows dice: *«Do not use Windows 8 or older. Only recent Windows 10 and 11 builds are supported.»*

### 2.2 Riesgos del flasheo (no minimizar)

- **Brick:** si falla el flasheo o se elige una imagen incorrecta, el equipo puede no arrancar; la recuperación suele requerir hardware (programador CH341A, cable SuzyQ, desmontaje) y conocimientos técnicos. MrChromebox advierte de que no todas las placas se prueban antes de publicar y de que pequeñas diferencias de hardware pueden causar fallos.
- **Pérdida de ChromeOS y de la recuperación:** Full ROM elimina ChromeOS; no se puede volver sin un backup y un procedimiento de recuperación. Sin backup del firmware de fábrica, revertir es más difícil y se pueden perder VPD/HWID.
- **Escribir protección:** hay que desactivarla antes de flashear Full ROM (tornillo, jumper, desconexión de batería o `gsctool` según la placa). En placas Ti50 hay que aplicar `AllowUnverifiedRo=always` antes de flashear; la documentación lo detalla.
- **No interrumpir el primer arranque:** puede tardar hasta un minuto en encender pantalla; si a los 2 minutos no arranca, hard reset (Refresh+Power). Si hay error durante el flasheo, no apagar: restaurar el firmware de fábrica desde el backup.
- **Secure Boot / UEFI Clase 3:** el firmware de MrChromebox es UEFI sin CSM; Windows 7 no arranca de forma nativa en UEFI Clase 3 porque necesita Int10h en la inicialización gráfica. UefiSeven 1.30 (proyecto aparte, ver [COMMUNITY_PATCH_RESEARCH.md](COMMUNITY_PATCH_RESEARCH.md)) es un shim experimental para ese caso; **no se verificó su funcionamiento en Chromebooks** y no aporta drivers de almacenamiento, audio, Wi-Fi ni touchpad.
- **Requisito previo no negociable:** confirmar el nombre de placa y que MrChromebox ofrece **UEFI Full ROM** para esa placa concreta. Si solo hay RW_LEGACY, no es apta para este escenario.

### 2.3 Implicación para el builder

La capa **Core** de un build para Chromebook solo tiene sentido si:

1. la placa está soportada con UEFI Full ROM y se acepta el riesgo de flasheo;
2. existe un conjunto de drivers de arranque validado para esa placa (almacenamiento y entrada);
3. se ha probado el arranque de Win7 con UefiSeven y el resultado es aceptable;
4. el usuario acepta que audio interno, touchpad, Wi-Fi y teclas especiales pueden no funcionar.

Si alguna de esas condiciones falla, el builder debe **negarse a prometer** una instalación funcional y ofrecer VM o Windows soportado.

## 3. Estrategia de dos capas: Core vs ModPack SDIO

La idea es separar lo mínimo y determinista que debe estar en la imagen de instalación (Core) de los drivers y utilidades que se aplican después, de forma revisada y reversible (ModPack). Mezclar ambos produce imágenes gigantes, frágiles y difíciles de diagnosticar.

| Dimensión | **Capa Core** (imagen / WinPE / primer arranque) | **Capa ModPack SDIO** (post-instalación, opt-in) |
|---|---|---|
| Objetivo | Que el equipo arranque, vea el disco, acepte entrada y llegue a escritorio sin red. | Completar dispositivos que sigan sin driver y añadir utilidades opcionales. |
| Momento | Integración offline en `boot.wim` / `install.wim`; antes de OOBE. | Después de instalar y del primer arranque, desde el USB de ModPack o en línea. |
| Contenido típico | Windows 7 SP1 + UpdatePack7R2; hotfix NVMe/eMMC si aplica; driver de almacenamiento (AHCI/NVMe/SDHCI) y chipset mínimo; teclado/ratón USB/PS2; UefiSeven si es UEFI Clase 3; drivers de red solo si son imprescindibles. | SDIO 2.0.9.894 portable + paquetes de drivers offline; runtimes (VC++ AIO, .NET 4.8, WMF 5.1); navegador; 7-Zip; utilidades de `compatible_apps.json`. |
| Origen y confianza | Drivers firmados por el fabricante o Microsoft cuando existan; hotfixes oficiales de Microsoft; excepciones comunitarias documentadas y marcadas como experimentales. | Paquetes de SDIO (comunidad), con revisión por hardware ID; nunca instalar «todo» a ciegas. |
| Drivers de Chromebook | Solo el subconjunto validado de la placa (por ejemplo, almacenamiento y teclado básico). | SDIO **no** aporta los drivers específicos del EC, SST, I2C-HID o Wi-Fi de Chromebook que no existan para Win7. |
| Riesgo | Un driver equivocado impide arrancar. Máxima criticidad. | Un driver equivocado puede romper red, audio o arranque; se mitiga con punto de restauración, copia y aplicación selectiva. |
| Reversibilidad | Baja: hay que reconstruir/restaurar la imagen. | Alta: punto de restauración, exportación de drivers, desinstalación. |
| Pruebas mínimas | Arranque en VM (BIOS/UEFI) + hardware objetivo: disco, teclado, ratón, llegada a escritorio. | Comprobar Device Manager, red, audio, suspendido; registrar qué se instaló y poder revertir. |

### 3.1 Convención de staging del proyecto

El catálogo de drivers del proyecto (`scripts/00_research_and_catalog.ps1`) define estas carpetas para Chromebook:

- `sources\drivers\chromebook\boot\`: conjunto manual para WinPE/Setup (almacenamiento eMMC/SDHCI, teclado/EC y entrada básica).
- `sources\drivers\chromebook\system\`: conjunto manual para la imagen ya instalada (touchpad I2C, audio, Wi-Fi y resto).

**Hecho verificado en el propio script:** la clasificación `stagingArea` se hace solo por la ruta; el catálogo no valida firma, arquitectura ni compatibilidad de hardware, y `hardwareCompatibilityValidated` / `signatureValidated` son `false`. Por tanto, que un INF esté en `boot\` no significa que sea apto para WinPE. La validación corresponde a las fases de integración y pruebas.

### 3.2 SDIO: qué puede y qué no puede hacer

- **Qué es (verificado):** Snappy Driver Installer Origin (SDIO) es una herramienta portable y libre de Glenn Delahoy que instala y actualiza drivers buscando coincidencias por ID de hardware. La página oficial muestra la versión **2.0.9.894 (08-12-2026)** y declara soporte para Windows XP, Vista, 7, 8, 8.1, 10 y 11. El ZIP oficial no incluye los paquetes de drivers: se descargan o se aportan offline (torrent/HTTP).
- **Qué puede hacer en el ModPack:** detectar dispositivos sin driver en un PC estándar y proponer paquetes para audio, chipset, red, gráficos o periféricos; funcionar sin conexión si los paquetes se copiaron al USB.
- **Qué no puede hacer:** no es un driver universal ni un parche de compatibilidad; no crea drivers para el EC, el DSP SST, el touchpad I2C-HID o el Wi-Fi de un Chromebook si no existen para Win7 x64. Los paquetes de SDIO son contribuciones de la comunidad; la coincidencia por ID no garantiza que el driver resultante sea estable o específico de Windows 7.
- **Cómo usarlo con seguridad (recomendación):**
  1. Ejecutar solo tras el primer arranque correcto y con punto de restauración del sistema.
  2. Revisar la lista de dispositivos y drivers propuestos; instalar por categorías, no «todo».
  3. Evitar sobrescribir drivers de almacenamiento o red que ya funcionan; si se actualizan, tener un medio de arranque/recuperación.
  4. No aplicarlo dentro de WinPE ni integrarlo en `boot.wim`.
  5. Registrar versión del pack/Fecha y drivers aplicados. Si algo falla, revertir con el punto de restauración.
- **Riesgo:** un driver de almacenamiento incorrecto puede impedir el arranque; uno de red puede dejar el equipo sin conexión. SDIO es una herramienta de conveniencia, no una garantía. El propio proyecto del catálogo exige pruebas y no valida automáticamente los INF.

### 3.3 Regla de decisión para Chromebooks

Para un Chromebook, el **ModPack SDIO no es la vía para «arreglar» el hardware interno**. Solo puede aportar periféricos estándar (por ejemplo, un dongle USB, un SSD NVMe si se cambia el almacenamiento, etc.). El audio, touchpad, teclado especial y Wi-Fi integrados dependen de drivers específicos de la placa que, para las generaciones estudiadas, no existen para Windows 7. Por eso la tabla siguiente es, en la práctica, una lista de bloqueos a verificar antes de intentar nada.

## 4. Tabla por generación (Intel Chromebooks)

**Cómo leerla:**

- Las generaciones son las que agrupa el ecosistema Chrultrabook/CoolStar: Haswell, Broadwell, Bay Trail, Braswell, Skylake, Apollo Lake, Kaby Lake/Amber Lake y Gemini Lake.
- La columna de audio y la de soporte general reflejan el estado **documentado por CoolStar/Chrultrabook para Windows 10/11**, salvo que se indique otra cosa. **No son resultados de Windows 7.**
- «SDHCI PCI» significa que el kernel Linux enumera el controlador eMMC como un controlador SDHCI en modo PCI (IDs citados en §5.1). Windows 7 incluye soporte SDHCI para tarjetas, pero **no está verificado** que reconozca y use de forma fiable el eMMC de estas generaciones.
- «Sin driver Win7» para touchpad significa que no se encontró un driver comunitario para Win7: CoolStar solo declara Win8.1+, y Windows 7 no incluye HIDI2C.
- «Teclado básico» significa que se espera escritura por PS/2 a través del EC con el firmware Full ROM; no se verificó en Win7 ni se garantizan teclas multimedia, retroiluminación ni atajos.

| Generación (años aprox.) | Almacenamiento eMMC/SDHCI | Teclado / EC | Touchpad (I2C/SMBus) | Audio (SST/SOF) | Wi-Fi | Veredicto Win7 x64 |
|---|---|---|---|---|---|---|
| **Haswell** (2013–14). Placas: Peppy (Acer C720), Falco, Wolf, Leon. | **SSD M.2 SATA por AHCI** en los modelos citados (C720 usa SSD M.2 SATA de 16 GB o más). No es eMMC. El AHCI de Win7 es suficiente. | PS/2 vía EC; Full ROM incluye EC actualizado (correcciones de teclado). Fila superior: scancodes no estándar; en Windows requieren driver/remap de CoolStar (Win8.1+), no hay equivalente Win7 verificado. | Sin driver Win7. El C720 tiene tipo de trackpad seleccionable en Platform Setup del UEFI para Win10; en Win7 no hay driver CoolStar ni HIDI2C. Como mucho ratón PS/2 básico si el firmware lo expone (no verificado). | **HDA (Realtek)**, sin driver de pago en CoolStar para Win10/11. No es SST. Un driver HDA genérico de Realtek para Win7 podría dar sonido; no verificado placa por placa. | Varía por placa. Acer C720: **Qualcomm Atheros AR9462**; no se verificó un paquete oficial vigente para Win7. Otras placas pueden llevar Intel/Broadcom. | **Experimental; el candidato relativamente mejor** (SATA + HDA). Aun así: sin touchpad/gestos, audio no garantizado, Wi-Fi incierto, teclas especiales sin soporte. **No soportado.** |
| **Broadwell** (2014–15). Placas: Lulu (Dell Chromebook 13 7310), Samus (Pixel 2), Gandof, Yuna, Paine (Acer C740). | **SSD M.2 SATA por AHCI** (Dell 7310: M.2 SATA 2242; Acer C740: SSD de 16 GB o más). No es eMMC. | Igual que Haswell: PS/2 vía EC; fila superior y teclas de función dependen de drivers/remap que en Win7 no están disponibles. | Sin driver Win7 (misma situación que Haswell). | **HDA (Realtek)**, sin driver de pago en CoolStar para Win10/11. Sin SST. Posible audio con driver HDA genérico; no verificado en cada placa. | Intel Dual Band Wireless-AC 7260 en Dell Chromebook 13 7310 y Acer C740; Intel publica driver Win7 oficial para la familia 7260/7265. Verificar el módulo exacto. | **Experimental**, similar a Haswell. Sin touchpad/gestos; Wi-Fi probable si es Intel 7260 con driver oficial. **No soportado.** |
| **Bay Trail** (2014–15). Placas: Gnawty (Acer CB3-111), Quawks, Kip, Candy, Glimmer, Orco, etc. | **eMMC sobre SDHCI PCI** (IDs Linux `0x0f14` / `0x0f50`). Ejemplo: Acer CB3-111 con 16 GB eMMC. Win7 no trae driver eMMC validado para esta plataforma; KB2732471-v2 solo mejora fiabilidad, no sustituye al controlador. | PS/2 vía EC; escritura básica esperable con Full ROM; sin driver Win7 para teclas especiales/EC. | **I2C HID/SMBus; sin driver Win7.** Windows 7 no tiene HIDI2C (llegó con Windows 8) y CoolStar solo soporta Win8.1+. No asumir PS/2 básico. | **HDA**, sin driver de pago en CoolStar para Win10/11; no es SST. Posible audio con driver HDA de Realtek; no verificado. | Varía: Lenovo N20p usa Intel Dual Band Wireless-AC 7260 (driver Win7 oficial de Intel); otros equipos llevan Broadcom/Atheros. Comprobar el ID. | **Experimental solo si se valida el eMMC de esa placa.** Sin almacenamiento no hay instalación; audio posible; sin touchpad. **No soportado.** |
| **Braswell** (2015–17). Placas: Cyan (Acer R11), Edgar (Acer CB3-431), Banon, Kefka, Reks, Relm, Terra, Wizpig, Celes. | **eMMC sobre SDHCI PCI** (ID Linux `0x2294`). Ejemplos: Acer CB3-431 de 32 GB eMMC; Acer R11 con eMMC. Los release notes de Intel para I/O de Braswell en Win7 indican que el driver eMMC no se expone públicamente; hay ports comunitarios (p. ej. `Braswell_EMMC_driver_x64`) con resultados dispares en foros. | PS/2 vía EC; básico con Full ROM. Sin driver Win7 para teclas especiales/EC. | **I2C HID/SMBus; sin driver Win7.** Sin HIDI2C y sin CoolStar Win7. | **HDA**, sin driver de pago en CoolStar para Win10/11. Celes necesita un workaround de reloj de plataforma (`bcdedit /set {default} useplatformclock true`) en Win10/11; no verificado en Win7. | Intel Dual Band Wireless-AC 7265 en Acer CB3-431 (driver Win7 oficial de Intel); otros modelos varían. | **No recomendado.** El eMMC es el bloqueo principal; audio posible; sin touchpad. **No soportado.** |
| **Skylake** (2015–17). Placas: Lars (Acer C771), Cave (Asus C302), Chell, Asuka, Sentry, Caroline. | **eMMC sobre SDHCI PCI** (ID Linux `0x9d2b`). Ejemplo: Acer C771 con 32/64 GB eMMC. Sin driver Win7 validado para este eMMC; Intel dejó de soportar Win7 en estas plataformas. | PS/2 vía EC; básico con Full ROM. Sin driver Win7 para teclas especiales/EC. | **I2C HID; sin driver Win7.** Sin HIDI2C ni CoolStar Win7. | **SST AVS.** CoolStar lo marca como driver de pago en Win10/11 y solo funciona en Win8.1+. En Win7 no hay driver SST: **audio interno no disponible**; solo audio USB. | Intel Dual Band Wireless-AC 7265 en Acer C771 (driver Win7 oficial de Intel); otros modelos varían. | **No viable en Win7** más allá de un experimento: eMMC + audio SST + touchpad sin driver. **No soportado.** |
| **Apollo Lake** (2016–19). Placas: Astronaut (Acer C732), Blue, Bruce, Electro, Epaulette, Lava, Sand, Santa, Reef, Snappy, Pyro, Robo, etc. | **eMMC sobre SDHCI PCI** (ID Linux `0x5acc`); los diseños Apollo Lake suelen llevar 32 GB de eMMC (p. ej. Acer C732). Sin driver Win7 validado. Chrultrabook marca la tarjeta SD como «buggy» incluso en Win10/11. | PS/2 vía EC; básico con Full ROM. Sin driver Win7 para teclas especiales/EC. | **I2C HID; sin driver Win7.** | **SST: AVS o SOF** (CoolStar permite cualquiera de los dos en Win10/11, con driver de pago). En Win7 no hay SST; **sin audio interno**; solo USB. | Intel Dual Band Wireless-AC 7265 en Acer C732 (driver Win7 oficial de Intel); otros modelos varían. | **No viable.** Almacenamiento, audio y touchpad son bloqueos. **No soportado.** |
| **Kaby Lake / Amber Lake** (2017–19). Placas: Eve (Pixelbook), Atlas (Pixelbook Go), Akali, Bard, Ekko, Leona, Shyvana, Vayne, Nautilus, Soraka, Sona, Syndra. | **eMMC sobre SDHCI PCI** en la mayoría (mismo controlador SPT `0x9d2b` en Kaby Lake-U); ejemplo: Acer CB713 con 32/64 GB eMMC. Excepciones premium (Pixelbook/Atlas) con **NVMe**: exigirían KB2990941 + KB3087873 y UEFI, no probado aquí. | PS/2 vía EC; básico con Full ROM. Sin driver Win7 para teclas especiales/EC. | **I2C HID; sin driver Win7.** | **SST AVS** (driver de pago en Win10/11). Sin SST en Win7: **sin audio interno**; solo USB. | Acer CB713: Intel Dual Band Wireless-AC 7265 (driver Win7 oficial de Intel). Otros modelos pueden llevar 8265 o 9560; comprobar. El 9560 no figura en la matriz Win7 de Intel. | **No viable.** Que un modelo tenga NVMe no resuelve audio ni touchpad. **No soportado.** |
| **Gemini Lake** (2017–21). Placas: Blorb, Bobba, Droid, Glk, Sparky, Ampton, Apel, Nospike, Fleex, Grabbiter, Orbatrix, Bloog, Vorticon, etc. | **eMMC 5.1 sobre SDHCI PCI** (ID Linux `0x31cc`); ejemplo: Acer CB314 con 32/64 GB eMMC 5.1. Sin driver Win7 validado. | PS/2 vía EC; básico con Full ROM. Sin driver Win7 para teclas especiales/EC. | **I2C HID; sin driver Win7.** | **SST SOF** (solo SOF; driver de pago en Win10/11). Sin SOF en Win7: **sin audio interno**; solo USB. | Acer Chromebook 314 (CB314): **Intel Wireless-AC 9560**, que no está en la matriz Win7 de Intel (solo Win10/11). Otras placas varían; comprobar. | **No viable.** Almacenamiento, audio, touchpad y Wi-Fi moderno son bloqueos. **No soportado.** |

**Conclusión de la tabla:** incluso en el mejor caso (Haswell/Broadwell) no se puede hablar de «soporte»: es un experimento con SATA y HDA probablemente aprovechables, pero sin touchpad ni teclas especiales y con Wi-Fi condicionado. Desde Bay Trail el almacenamiento eMMC añade un riesgo alto; desde Skylake el audio SST y el touchpad I2C-HID cierran la puerta a un uso normal con Win7.

## 5. Evidencia técnica por bloque

### 5.1 Almacenamiento eMMC/SDHCI

- **Hecho verificado (Linux):** el kernel Linux declara controladores eMMC Intel integrados en `drivers/mmc/host/sdhci-pci.h` con estos IDs de dispositivo PCI: Bay Trail `0x0f14` y `0x0f50`; Braswell `0x2294`; Skylake/SPT `0x9d2b`; Apollo Lake `0x5acc`; Gemini Lake/GLK `0x31cc`. Son IDs de controladora del kernel Linux; **no son «IDs de hardware de Windows» inventados ni prueban que el driver de Win7 los soporte.**
- **Haswell y Broadwell:** los ejemplos citados usan SSD M.2 SATA por AHCI (Acer C720; Dell Chromebook 13 7310; Acer C740). Eso explica que sean los candidatos más plausibles para Win7: el driver AHCI de Microsoft suele funcionar sin añadir nada.
- **eMMC y Windows 7:** el kernel de Win7 tiene pila SD/SDHCI, pero el soporte de eMMC de alta velocidad y los detalles de cada SoC no están garantizados. KB2732471-v2 es una actualización de fiabilidad para tarjetas SD/eMMC en Win7 x64; no es un driver de controladora. Los release notes de Intel para Braswell Win7 señalan que el driver eMMC no se expone públicamente; los foros muestran intentos con drivers Braswell de otros OEM que a veces no detectan el disco. No hay base para prometer eMMC en Win7 en Bay Trail/Braswell/Skylake/Apollo/Gemini.
- **Riesgo:** probar con un WinPE que incluya el driver candidato; comprobar que ve el disco y que puede leer/escribir antes de instalar. Si no aparece el disco, no forzar un driver de otra plataforma.

### 5.2 Teclado y EC

- **Hecho verificado:** en ChromeOS, el teclado y el EC son específicos; MrChromebox indica que el firmware Full ROM incluye EC actualizado con correcciones, «mainly keyboard related». En Windows 10/11, CoolStar/Chrultrabook instalan drivers de teclado para mapear la fila superior; en Linux lo hace el driver `vivaldi`. El hilo de Chrultrabook sobre remapeo (Lars, Skylake, Windows 11) confirma que, por defecto, la fila superior actúa como teclas multimedia y hay que mantener Ctrl izquierdo para F1–F10.
- **En Win7:** no hay driver CoolStar de teclado (Win8.1+). Se espera que la escritura básica funcione por PS/2 a través del EC con Full ROM, pero no hay verificación en Win7 y las teclas multimedia, retroiluminación, brillo o funciones especiales pueden no funcionar o requerir remapeo manual. El control de ventiladores/retroiluminación de Chrultrabook Tools es para Windows 10/11.
- **Riesgo:** si el firmware no expone PS/2 o el EC no está actualizado, el teclado integrado puede no funcionar en Win7; tener teclado USB externo durante las pruebas.

### 5.3 Touchpad I2C/SMBus

- **Hecho verificado:** Microsoft introdujo HID over I2C en **Windows 8** con el driver `HIDI2C.sys`; Windows 7 no lo incluye. CoolStar ofrece drivers de touchpad para Chromebooks en Windows 10/11 (con algunos modelos con pago), y MrChromebox afirma expresamente que esos drivers **solo funcionan en Win8.1 o superior**.
- **Consecuencia:** en Win7 no hay una vía soportada para el touchpad I2C-HID de estas generaciones. Algunos touchpads antiguos podrían aparecer como dispositivo PS/2/SMBus básico si el firmware/EC lo emula, pero no se verificó y no se deben prometer gestos, scroll ni clic con dos dedos. Usar ratón USB externo.
- **[NO VERIFICADO]** que exista algún driver Win7 de terceros para touchpads de Chromebooks concretos; no se encontró ninguno en fuentes confiables consultadas.

### 5.4 Audio: HDA frente a SST/SOF

- **Hecho verificado (tabla de CoolStar y CoolStar.org):** Haswell, Broadwell, Bay Trail y Braswell aparecen sin driver de audio de pago para Windows 10/11; Skylake y Kaby Lake requieren driver **AVS** de pago; Apollo Lake admite **AVS o SOF**; Gemini Lake requiere **SOF**. La tabla de dispositivos de Chrultrabook (`devices.json`) marca «Audio driver is paid» de forma general desde Skylake en adelante (salvo Haswell/Broadwell/Baytrail/Braswell).
- **Interpretación técnica:** los cuatro primeros usan audio HDA (Realtek) que Windows 10/11 y, potencialmente, un driver HDA genérico de Realtek para Win7 podrían manejar; los posteriores usan Intel SST con DSP/firmware y códecs I2S, cuya pila de driver es de Windows 8.1/10/11. **No hay versión Win7 de los drivers SST de CoolStar** y no se encontró un driver genérico que los sustituya.
- **Riesgo/limitación:** incluso en HDA, la combinación exacta de códec y placa puede requerir ajustes; no se verificó audio Win7 en cada modelo. En Skylake y posteriores, el audio interno debe considerarse **no disponible** en Win7; usar audio USB.
- **Celes (Braswell):** Chrultrabook documenta un workaround de reloj de plataforma en Win10/11 (`bcdedit /set {default} useplatformclock true`) por congelaciones; no se verificó su efecto en Win7.

### 5.5 Wi-Fi

No se puede asignar un único chip a cada generación: el módulo depende del modelo y del lote. Lo que sí se puede verificar:

| Módulo / familia | Estado para Windows 7 | Evidencia / observaciones |
|---|---|---|
| **Intel Dual Band Wireless-AC 7260 y 7265** | **Sí**: Intel publica «Intel PROSet/Wireless Software and Drivers for Windows 7*» (para 7265, actualizado el 18-02-2020) y Bluetooth para Win7. | Página de descargas de Intel del 7265. Modelos citados: Dell 7310 y Acer C740 (7260), Lenovo N20p (7260), Acer CB3-431, C771, C732 y CB713 (7265). Verificar el ID exacto del adaptador antes de asumir el paquete. |
| **Intel Wireless-AC 9560** | **No figura en la matriz de Windows 7** de las notas de Intel: aparece en la columna de Windows 10/11. Intel indica que desde la versión 21.50.1 no habrá nuevos drivers para Windows 7/8.1. | Notas de release de Intel Wi-Fi 23.140.0; Acer CB314 con 9560. |
| **Intel CNVi (9560, Wi-Fi 6 AX200/AX201 y posteriores)** | Sin driver Win7 conocido; requieren Windows 10/11 y soporte de chipset/CNVi. | El 9560 ya aparece solo en Win10/11; no se debe prometer Wi-Fi 6 en Win7. |
| **Qualcomm Atheros AR9462** | No verificado. Acer C720 usa AR9462; existen drivers Atheros Win7 de terceros/OEM, pero no se localizó un paquete oficial vigente y firmado para Win7 en la investigación. | ArchWiki/Phoronix sobre C720. Comprobar OEM; no asumir. |
| **Broadcom / Marvell / Realtek** | Varía por chip y por placa. El módulo puede ser M.2 PCIe o SDIO; algunos tienen driver Win7 del OEM y otros solo Win8.1/10+. | No hay una regla por generación; inventariar con `lspci`/ID de hardware y buscar el driver del fabricante para ese ID y Win7 x64. |

**Recomendación:** para la capa Core no incluir Wi-Fi salvo que se conozca el módulo; llevar un dongle USB de red/hotspot para el primer arranque. Para el ModPack, usar el driver oficial del fabricante si existe; no forzar un INF de otro chip.

### 5.6 Gráficos y suspensión (mencionados en la configuración)

- **GPU:** Win7 necesita un driver WDDM del fabricante para el SoC/IGP; en Chromebooks con Haswell/Broadwell puede existir driver Intel para Win7, pero no se validó en estas placas. En Skylake+ los drivers Intel para Win7 no cubren oficialmente estas plataformas; la pantalla puede quedar en resolución básica. UefiSeven no aporta aceleración.
- **S3/suspensión:** no se validó en Chromebooks con Win7; los drivers de audio/red/GPU y el firmware pueden impedir S3. No prometer suspensión funcional.

## 6. Plan de validación por placa (antes de prometer nada)

**Recomendación operativa; ninguna de estas pruebas se ejecutó en esta investigación documental.**

1. **Identificar la placa:** en ChromeOS, el nombre de placa/HWID aparece en la pantalla de recuperación/desarrollo; también puede consultarse con `crossystem hwid`. Confirmar en la lista de MrChromebox que esa placa tiene **UEFI Full ROM**.
2. **Decidir y documentar el riesgo de firmware:** backup del firmware de fábrica, método de desactivación de write-protect, posibilidad de recuperación. Si no se puede recuperar un brick, no continuar.
3. **Inventariar hardware antes de borrar ChromeOS:** desde Linux en vivo o ChromeOS, guardar `lspci -nnk`, tipo de almacenamiento, IDs de audio, Wi-Fi y touchpad (I2C HID). Eso evita buscar drivers a ciegas y permite comprobar IDs reales, no supuestos.
4. **Preparar Core:** Win7 SP1 x64 + UpdatePack7R2 (probado en VM) + UefiSeven si es UEFI Clase 3 + driver de almacenamiento validado para esa placa + teclado/ratón USB de respaldo. Probar arranque en VM (UEFI) y luego en hardware con disco de prueba.
5. **Criterios de aceptación mínimos en hardware:** llega a escritorio sin BSOD; detecta y escribe en el disco; teclado integrado escribe; puntero utilizable (ratón USB cuenta); red disponible (aunque sea por dongle USB); sin errores críticos en Device Manager. Audio y touchpad se evalúan aparte y se documentan como «no soportado» si fallan.
6. **Solo entonces** aplicar ModPack SDIO de forma selectiva; registrar cambios y probar reinicio, red, audio y suspensión. Si el almacenamiento o la red dependen de un driver recién actualizado, tener medio de recuperación.
7. **Registrar la placa concreta:** nombre de placa, revisión, CPU, RAM, almacenamiento, Wi-Fi, BIOS/UEFI, versión de UefiSeven, drivers y resultado. No extrapolar de una placa a toda una generación.

## 7. Afirmaciones que este proyecto no debe hacer

- «UEFI Full ROM hace que Windows 7 funcione en Chromebooks». **Falso:** es necesario para un escenario limpio, no suficiente; los propios proyectos no soportan Win7.
- «SDIO instala todos los drivers que faltan». **Falso:** solo propone drivers de sus paquetes; no hay drivers Win7 para EC, SST, I2C-HID o Wi-Fi moderno de estas placas.
- «Todos los Chromebooks Haswell/Broadwell funcionan con Win7». **No verificado:** solo son el caso relativamente menos bloqueado; requieren validación por placa y asumir limitaciones.
- «Hay un driver genérico para el audio SST en Win7». **No encontrado.**
- «El touchpad I2C funciona con el driver de Windows 7». **Falso:** HIDI2C es de Windows 8; MrChromebox dice que los drivers CoolStar son Win8.1+.
- «Hay un hotfix oficial que hace compatible el eMMC o 4Kn con Win7». **No verificado / falso para 4Kn:** Microsoft solo soporta 4Kn desde Windows 8/Server 2012; para eMMC, KB2732471-v2 es fiabilidad, no un driver genérico.

## 8. Fuentes consultadas (18-12-2026)

### Firmware y ecosistema Chromebook

- [MrChromebox — Firmware Update Types (RW_LEGACY vs UEFI Full ROM; EC actualizado; riesgos)](https://docs.mrchromebox.tech/docs/firmware/types.html)
- [MrChromebox — Flashing MrChromebox Custom Firmware (brick, backup, write-protect, primer arranque)](https://docs.mrchromebox.tech/docs/firmware/flashing-firmware.html)
- [MrChromebox — Supported Devices (aviso: firmware disponible no implica funcionalidad fuera de ChromeOS)](https://docs.mrchromebox.tech/docs/supported-devices.html)
- [Chrultrabook Docs — Installing Windows («Do not use Windows 8 or older»), tabla de drivers de pago por generación](https://docs.chrultrabook.com/docs/installing/installing-windows.html)
- [Chrultrabook Docs — Post Install (workaround Celes, herramientas)](https://docs.chrultrabook.com/docs/installing/post-install.html)
- [Chrultrabook Docs — Device Support Status / devices.json (notas por plataforma: audio de pago, SD buggy en Apollo Lake, workaround Celes)](https://docs.chrultrabook.com/docs/devices.html)
- [CoolStar — Windows 10/11 on Chromebooks: tabla de dispositivos y audio](https://coolstar.org/chromebook/windows.html)
- [CoolStar — Windows for Chromebooks installation guide](https://coolstar.org/chromebook/windows-install.html)
- [Chrultrabook Forum — «I need to flash my BIOS again or enable legacy ROM» (MrChromebox: no Win7 support, 03-01-2025)](https://forum.chrultrabook.com/t/i-need-to-flash-my-bios-again-or-enable-legacy-rom/4431)
- [Chrultrabook Forum — Acer C720P y Win10 (MrChromebox: CoolStar solo Win8.1+, 22-10-2025)](https://forum.chrultrabook.com/t/acer-c720p-2625-win-10-touchpad-problem-click-works-but-tap-doesnt/4522/18)
- [Chrultrabook Forum — Acer C720: selección de tipo de trackpad en UEFI Platform Setup](https://forum.chrultrabook.com/t/acer-chromebook-c720-window-10/7966/3)
- [Chrultrabook Forum — Remapeo de fila superior del teclado en Windows (Lars, Skylake)](https://forum.chrultrabook.com/t/rebinding-chromebook-keyboard-driver-remap-function-keys-default-left-ctrl-right-ctrl-on-acer-chromebook-14-for-work-lars-windows-11/8838)
- [Chrultrabook Forum — Touchpad driver error Code 12 (RW_LEGACY no soportado para Windows)](https://forum.chrultrabook.com/t/touchpad-driver-error-code-12/3897/10)

### Controladoras, HID, audio y Wi-Fi

- [Linux — drivers/mmc/host/sdhci-pci.h (IDs PCI de eMMC Intel: Bay Trail, Braswell, SPT, Apollo Lake, Gemini Lake)](https://github.com/torvalds/linux/blob/master/drivers/mmc/host/sdhci-pci.h)
- [Microsoft Learn — Introduction to HID Over I2C (HIDI2C.sys es de Windows 8)](https://learn.microsoft.com/en-us/windows-hardware/drivers/hid/hid-over-i2c-guide)
- [Intel — Intel Dual Band Wireless-AC 7265: descargas para Windows 7 (drivers Wi-Fi y Bluetooth)](https://www.intel.com/content/www/us/en/products/sku/83635/intel-dual-band-wirelessac-7265/downloads.html)
- [Intel — Release Notes Wi-Fi 23.140.0 (Windows 7 sin nuevos drivers desde 21.50.1; 9560 solo Win10/11)](https://downloadmirror.intel.com/856918/ReleaseNotes_WiFi_23.140.0_IT.pdf)
- [Microsoft Q&A — ausencia de driver Intel SST para Windows 7 en portátiles Intel](https://learn.microsoft.com/en-us/answers/questions/2723177/missing-intel-realtek-sound-driver-for-windows-7-6)

### Evidencia de almacenamiento y Wi-Fi por modelo (especificaciones)

- [Dell Community — Chromebook 13 7310 usa SSD M.2 SATA 2242](https://www.dell.com/community/en/conversations/chromebook/chromebook-13-7310-ssd-upgrade/647f8ab9f4ccf8a8deaaf175)
- [Notebookcheck — Dell Chromebook 13-7310-9132 (Wi-Fi Intel Dual Band Wireless-AC 7260)](https://www.notebookcheck.com/Dell-Chromebook-13-7310-9132.190527.0.html)
- [AnandTech — Acer Chromebook 14 CB3-431 con 16/32 GB de eMMC](https://www.anandtech.com/print/10200/acer-unveils-new-chromebook-14-with-up-to-14hour-battery-life)
- [Notebookcheck — Acer Chromebook 14 CB3-431-C9WH (32 GB eMMC, Intel Dual Band Wireless-AC 7265)](https://www.notebookcheck.net/Acer-Chromebook-14-CB3-431-C9WH.189006.0.html)
- [CDW — Acer Chromebook 11 C771 (32 GB eMMC, Intel Dual Band Wireless-AC 7265)](https://www.cdw.com/product/acer-chromebook-11-c771t-56g3-11-6-core-i5-6200u-8-gb-ram-64-gb-em/4815588)
- [iFixit — Acer Chromebook 11 C732 Teardown (Intel Dual Band Wireless-AC 7265)](https://www.ifixit.com/Teardown/Acer+Chromebook+11+C732+Teardown/148451)
- [Acer Store — Chromebook 314 CB314-1H-C02A (Intel Wireless-AC 9560)](https://store.acer.com/en-us/acer-chromebook-314-cb314-1h-c02a)
- [Notebookcheck — Acer Chromebook 314 CB314-1H-C75Z (64 GB eMMC 5.1, Gemini Lake refresh)](https://www.notebookcheck.net/Acer-Chromebook-314-CB314-1H-C75Z.513588.0.html)
- [Notebookcheck — Acer Chromebook 13 CB713-1W-50YY (64 GB eMMC, Kaby Lake)](https://www.notebookcheck.net/Acer-Chromebook-13-CB713-1W-50YY.408751.0.html)
- [CDWG — Acer Chromebook 13 CB713-1W-36XR (Intel Dual Band Wireless-AC 7265, 32 GB)](https://www.cdwg.com/product/acer-chromebook-13-cb713-1w-36xr-13.5-core-i3-8130u-8-gb-ram-32-gb/5306448)
- [ArchWiki — Acer C720 Chromebook (Atheros AR9462; SSD M.2 SATA según el modelo)](https://wiki.archlinux.org/title/Acer_C720_Chromebook)
- [Notebookcheck — Lenovo N20p-59426642 (Intel Dual Band Wireless-AC 7260)](https://www.notebookcheck.se/Test-Lenovo-N20p-59426642-Dual-Mode-Chromebook-sammanfattning.125908.0.html)
- [Kakaku — Acer Chromebook CB3-111-H12M (16 GB eMMC)](https://kakaku.com/item/K0000766833/spec/)

### Almacenamiento: hotfixes y notas de plataforma

- [Microsoft Learn — Política de soporte de discos de sector 4K (4Kn desde Windows 8; 512e con KB982018/SP1)](https://learn.microsoft.com/en-us/troubleshoot/windows-server/backup-and-storage/support-policy-4k-sector-hard-drives)
- [NVM Express — Windows Drivers (KB2990941 para Windows 7)](https://nvmexpress.org/drivers/windowsdrivers)
- [congatec — conga-MA3: nota sobre KB2732471-v2 para SD/eMMC en Windows 7 x64](https://www.congatec.com/en/products/com-express-type-10/conga-ma3/)
- [Kontron — BSP KBox A-103: instrucciones de hotfix eMMC KB2732471-v2 (PDF)](https://www.kontron.com/download/download?filename=/downloads/board_support_packages/kbox/kbox-a-103/win7_64_bsp_kbox_a103_r10_readme.pdf&product=134155)
- [Intel — Release notes de drivers I/O Win7 para Braswell N3000 (el driver eMMC no se expone públicamente; PDF alojado por Technexion)](https://download.technexion.com/development_resources/Intel/Driver/Braswell/Win7/release_notes_for_windows_7_io_for_intel_pentium_celeron_processor_n3000_family.pdf)
- [sevenforums — Installing Windows 7 on Sandisk eMMC chip (experiencias con driver Braswell eMMC; resultados dispares)](https://www.sevenforums.com/threads/installing-windows-7-on-sandisk-emmc-chip.424925/)
- [Microsoft Learn — Lista de hotfixes de sueño/hibernación para Windows 7 RTM (referencia histórica de S3)](https://learn.microsoft.com/en-us/archive/blogs/yongrhee/list-of-sleep-and-hibernate-related-hotfixes-post-rtm-for-windows-7-rtm)

### Documentos relacionados del proyecto

- [COMMUNITY_PATCH_RESEARCH.md](COMMUNITY_PATCH_RESEARCH.md) — UpdatePack7R2, 0patch, Legacy Update, hotfixes, rdc-usb-windows/xhci98, UefiSeven, ACPI y catálogo de apps.
- [compatible_apps.json](../config/compatible_apps.json) — catálogo de aplicaciones con versiones, URLs y hashes verificados.
