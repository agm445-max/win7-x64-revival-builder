# Guía de usuario — Win7 x64 Revival

Esta guía explica cómo usar la ISO y el ModPack que **tú mismo** construyes con este kit. El repositorio no publica una ISO ni binarios de terceros: el constructor arma la imagen con tu ISO de Windows 7 SP1 x64 y con descargas oficiales verificadas por SHA-256 (ver [README](../README.md) y [Estado y avances](../PROGRESS.md)).

**Proyecto comunitario, gratis y "tal cual".** Se ofrece sin garantía de ningún tipo; los autores no se hacen responsables por daños, pérdida de datos ni fallas derivadas de su uso. Todo el código es abierto: puedes revisarlo y analizar cualquier archivo con tu antivirus o VirusTotal antes de usarlo.

> **Aviso importante.** Windows 7 SP1 está fuera de soporte desde 2020. Las actualizaciones offline, el hardening y los micropatches reducen exposición, pero no convierten el sistema en seguro ni garantizan compatibilidad universal. Mantén copias de seguridad y no uses este proyecto como único sistema para datos importantes.

## 1. Antes de empezar

Reúne:

- El archivo `Win7_x64_Revival_Core.iso` y su fila en `SHA256SUMS.txt` (cuando exista la compilación real).
- Una memoria USB de al menos 8 GB (se recomienda 16 GB).
- El paquete `Win7_x64_Revival_ModPack` (carpeta o ZIP) en otra carpeta de la misma USB o en otro medio.
- Una copia de seguridad verificada de los datos del equipo. Instalar o reparticionar un sistema puede borrarlos de forma irreversible.
- Una licencia válida de **Windows 7 Ultimate**. Win7 Revival se construye como **Windows 7 Ultimate SP1 x64 en español** (Microsoft solo licencia el paquete de idioma español para Ultimate y Enterprise). No hay cracks, activadores ni claves incluidas. La instalación no pide clave; después activa con tu clave de Ultimate desde *Propiedades del sistema* o ejecutando `slui 3`. **Las claves de Home o Professional (por ejemplo, la etiqueta de muchas laptops) no activan Ultimate.** La activación telefónica de Microsoft ya no es fiable; usa la activación por Internet.

Verifica la integridad en PowerShell:

```powershell
Get-FileHash .\Win7_x64_Revival_Core.iso -Algorithm SHA256
# Compara el resultado con output\SHA256SUMS.txt.
```

Si la ISO no procede de una compilación propia con todos los insumos, **no la uses**: este repositorio no publica una ISO terminada, y el constructor rechaza medios mixtos x86/x64 o modificados por terceros.

## 2. Crear la USB de arranque con Rufus (FAT32)

1. Conecta la USB y abre **Rufus**. Confirma dos veces que has elegido la unidad correcta: todo su contenido se borrará.
2. En *Elección de arranque* selecciona `Win7_x64_Revival_Core.iso` en modo Imagen ISO.
3. En *Esquema de partición y sistema destino*:
   - Equipos **UEFI** (incluidos firmware UEFI de Chromebook, si la placa lo permite): **GPT** y sistema destino **UEFI (no CSM)**.
   - Equipos **BIOS Legacy**: **MBR** y sistema destino BIOS.
4. Selecciona sistema de archivos **FAT32**. El builder mantiene `install.wim` por debajo de 3800 MB o lo divide automáticamente en `install*.swm`, de modo que no hace falta NTFS por el límite de 4 GB por archivo.
5. Inicia la grabación y espera a que Rufus confirme que la unidad está lista. Expulsa con "Quitar hardware con seguridad".

Windows 7 no arranca con Secure Boot activo. En equipos UEFI modernos entra en el firmware y desactiva Secure Boot; si existe CSM/Legacy, habilitarlo puede facilitar el arranque. UefiSeven solo ayuda cuando el sistema UEFI Class 3 no ofrece CSM y esté realmente integrado en la ISO; su funcionamiento depende del firmware y debe probarse en tu modelo. No existe garantía universal.

## 3. Preparar el firmware del equipo

- Guarda una copia de la configuración actual del firmware o anota los cambios para poder revertirlos.
- **Almacenamiento:** selecciona **AHCI** para SATA. Si el equipo usa RAID/RST o Intel VMD y no puedes cambiar a AHCI sin perder acceso al sistema existente, detente y documenta el controlador exacto; añadir los drivers adecuados o cambiar el modo correctamente evita un BSOD por `INACCESSIBLE_BOOT_DEVICE`.
- **Arranque:** elige el dispositivo USB en modo UEFI o Legacy según corresponda. En algunas marcas hay que habilitar "USB Boot", "Legacy USB" o desactivar "Fast Boot".
- **Orden de arranque:** deja temporalmente la USB primero; después podrás devolver el disco interno como primera opción.
- **Chromebooks:** esta ruta es experimental y no es un procedimiento estándar. Requiere un Intel/AMD x86_64 compatible con firmware alternativo **MrChromebox Full ROM UEFI** para tu modelo exacto. El firmware stock de Google no arranca Windows desde USB. Consulta la matriz de [DRIVER_COMPATIBILITY.md](DRIVER_COMPATIBILITY.md): el propio proyecto MrChromebox no declara soporte de Windows 7 y los drivers comunitarios CoolStar están orientados a Windows 8.1 o superior. Las generaciones más nuevas carecen de soporte fiable para eMMC, teclado EC, touchpad I2C, audio SST/SOF o Wi-Fi. No hay garantía de sistema utilizable, y un firmware incorrecto puede inutilizar el equipo. No se automatiza el flasheo de firmware.

## 4. Instalar Windows 7 Revival Core

1. Arranca desde la USB. Si el equipo no muestra el menú de arranque, consulta su tecla de firmware (F2, F10, F12, Esc, etc.).
2. Elige idioma y teclado: la plantilla asistida está generada con el **locale real del WIM**. Si ves un error de configuración de idioma, no continúes: revisa que la ISO generada corresponde al WIM y que `work\detected_locale.txt` coincide con el idioma instalado.
3. Acepta la licencia. Setup está configurado para no pedir la clave y no buscar actualizaciones en el OOBE (`ProtectYourPC=3`). La pantalla de selección de disco **se detiene para que elijas tú**.
4. Selecciona el disco o crea las particiones destino. Comprueba tamaños y letras antes de confirmar: reparticionar borra datos. La plantilla **fullauto** solo es para QA en una máquina virtual desechable; borra el disco 0 automáticamente y no debe llegar a hardware real.
5. Espera a que termine la copia, los reinicios y la preparación del sistema. No apagues el equipo durante la instalación.
5b. Al final Windows te pide **nombre de usuario y nombre del equipo** (elígelos tú) y una **contraseña opcional** (puedes dejarla en blanco). Esa cuenta es de **administrador**. Si aparece la pantalla de clave de producto, pulsa **Omitir** y activa después.
6. Antes del primer inicio de sesión, `SetupComplete.cmd` importa los certificados raíz offline disponibles e intenta registrar la oferta del ModPack. El registro está en `%ProgramData%\Win7Revival\Logs\SetupComplete.log`. Si no se aportaron certificados, verás una advertencia: importa tus raíces verificadas antes de depender de HTTPS.
7. Inicia sesión con tu cuenta. Si el ModPack está en una unidad D:–Z:, aparecerá un cuadro en español preguntando si deseas aplicar las mejoras. Pulsa **No** si prefieres revisar antes o hacerlo manualmente. No se instala nada sin tu consentimiento.

## 4b. Modo de instalación avanzada (WinNTSetup) — para equipos donde el instalador no ve teclado o disco

Úsalo si el instalador de Windows 7 se queda sin teclado/mouse (USB 3), no encuentra el disco (NVMe o Intel VMD) o se cuelga en hardware muy nuevo.

1. Arranca un **Windows PE de Windows 10/11** (por ejemplo, el instalador de Windows 10 con *Shift+F10*, o un PE de rescate). Ese entorno sí reconoce USB 3, NVMe y VMD.
2. Abre **WinNTSetup** (gratuito) y elige como origen `sources\install.wim` de tu ISO Win7 Revival.
3. Elige la partición de arranque y la de destino (BIOS/MBR o UEFI/GPT según tu equipo).
4. En *Drivers*, apunta a la carpeta **`Drivers`** del ModPack (USB 3 Intel, AMD, Renesas y Fresco); agrega ahí los drivers de tu equipo si los tienes (NVMe, VMD/RST, red).
5. Aplica y reinicia: el equipo arranca directo en Windows 7 con los drivers ya inyectados, y sigues en el paso 5b de la sección anterior.

Este método no lo automatiza el proyecto y depende de una herramienta de terceros; úsalo solo si el instalador normal falla.

## 4c. Equipos UEFI sin modo Legacy/CSM (CSMWrap) — alternativa a UefiSeven

Si el equipo es "solo UEFI" (no tiene CSM/Legacy) y Windows 7 se queda en el logo aun con UefiSeven, prueba **CSMWrap** (código abierto, licencia LGPL-2.1): añade un modo BIOS al firmware para que Windows 7 arranque como en un equipo antiguo.

1. Crea la USB con Rufus en modo **MBR + BIOS (o UEFI-CSM)**, sistema de archivos **FAT32**.
2. En la USB crea la carpeta `EFI\BOOT\` y copia ahí `payloads\apps\csmwrap\csmwrapx64.efi` del ModPack con el nombre **`BOOTX64.EFI`** (reemplaza el que haya).
3. Arranca la USB en modo UEFI con Secure Boot desactivado: CSMWrap carga y continúa el arranque en modo BIOS.
4. Instala como en modo BIOS (disco MBR).

Funciona en muchos equipos pero no en todos; si falla, usa el modo de instalación avanzada (4b).

## 5. Aplicar Win7_x64_Revival_ModPack

El ModPack es independiente de la ISO. Al construirlo con todos los insumos lleva los instaladores en `payloads\apps`, SDIO en `payloads\SDIO`, la carpeta `Drivers\` y el instalador de drivers de un clic `Instalar-Drivers.cmd`. Si falta algún instalador, el ModPack lo avisa y continúa con el resto; nunca simula una instalación.

Cuando el paquete esté completo:

1. Copia `Win7_x64_Revival_ModPack` en el equipo instalado (por ejemplo, `C:\Win7_x64_Revival_ModPack`) o déjalo en la USB.
2. Haz doble clic en `Instalar_Win7_Revival_Mod.bat`. El lanzador solicita elevación UAC; acepta solo si confías en el origen del paquete.
3. El orquestador aplica, en orden: memoria/almacenamiento/energía → firewall, DNS, DEP y asociaciones seguras → ecosistema moderno → preparación de SDIO → acceso directo al panel. Algunas instalaciones (por ejemplo .NET Framework 4.8 y WMF 5.1) pueden requerir **reiniciar**. No se fuerza un reinicio automático. Si te lo pide, reinicia y vuelve a ejecutar el lanzador para completar las etapas restantes; revisa la bitácora.
4. Los logs quedan en la carpeta de logs del ModPack y/o `%ProgramData%\Win7Revival\Logs`. Si una app no está en `payloads`, el instalador debe informar "ausente" y continuar con el resto, no simular éxito.

### Qué hace cada bloque

- **AdaptiveMemory.ps1:** desactiva hibernación; ajusta el archivo de paginación según RAM/disco (en eMMC pequeño, 1024–2048 MB; en HDD/SSD con 2–4 GB RAM, 2048–4096 MB); en SSD/NVMe/eMMC desactiva SysMain y la desfragmentación programada y confirma TRIM; en HDD no desactiva la desfragmentación. Detecta batería para elegir el plan de energía. La detección de tipo de disco SATA sin pistas fiables puede quedar como desconocida y se registra.
- **FirewallHardening.ps1:** habilita el firewall, bloquea los puertos peligrosos listados en la especificación, desactiva NetBIOS sobre TCP/IP, activa DEP estricto, configura DNS Quad9 o Cloudflare según la configuración, deshabilita de forma segura las tareas presentes de telemetría/GWX/EOS y permite instalar Simplewall solo si su payload está presente. El instalador guiado de 0patch es opcional y no se ejecuta a ciegas.
- **Install-ModernEcosystem.ps1:** 
  - Nivel 1: Visual C++ AIO, .NET Framework 4.8 con paquete español si está, WMF 5.1 KB3191566, DirectX End-User Runtime y VxKex-NEXT x64.
  - Nivel 2: LAV Filters y Mesa3D portable en `C:\RevivalTools\Graphics\` (no reemplaza las DLL del sistema; se usa por aplicación).
  - Nivel 3: Supermium x64 (o r3dfox x64 como alternativa), uBlock Origin cuando el CRX e instalación soportada estén presentes, Memory Saver/BackgroundMode desactivado, plantillas de accesos PWA, 7-Zip, SumatraPDF y MPC-HC. LibreOffice solo si se activa en la configuración y está el payload.
  - Nivel 4: One-Core-API solo si se habilita explícitamente y se puede crear un punto de restauración; si no, esa rama no se instala.
- **Install-DriversSDIO.ps1:** copia SDIO x64, índices y DriverPacks offline a `C:\RevivalTools\SDIO\` y ofrece el escaneo guiado para GPU, audio, chipset, Wi-Fi y dispositivos Chromebook. Requiere que el payload SDIO esté presente.

## 6. Centro Win7 Revival

El acceso directo del escritorio abre un panel WinForms en español (PowerShell 2.0, `-STA`). Sus siete funciones son:

1. **Instalar / Actualizar Drivers de mi PC o Chromebook (SDIO)** — prepara/abre SDIO para escanear.
2. **Tienda de Aplicaciones Modernas Compatibles** — muestra `compatible_apps.json`; instala en un clic solo lo que esté disponible y verificado. Las descargas sin hash verificado no se ejecutan silenciosamente: se ofrece la fuente oficial.
3. **Activar Compatibilidad Moderna en un Programa (VxKex)** — busca VxKex-NEXT, abre su herramienta o guía para seleccionar el programa; no finge haber aplicado una capa si no está instalada.
4. **Limpiar Archivos Temporales y Liberar RAM** — elimina solo temporales del perfil actual, omite archivos en uso y muestra cuánto liberó realmente.
5. **Escudo de Seguridad (Firewall, DNS y 0patch)** — ejecuta el hardening de red y ofrece el instalador guiado de 0patch si está presente.
6. **Cambiar Perfil Visual (Máximo Rendimiento vs. Aero Clásico)** — ajusta efectos visuales y el servicio de composición; requiere cerrar sesión para notar el cambio. Anota el ajuste anterior si quieres revertir.
7. **Ver Diagnóstico del Equipo** — muestra sistema, arquitectura, memoria, CPU, discos, batería, almacenamiento y servicios clave, y guarda un diagnóstico en texto.

Los botones que requieren cambios del sistema pueden pedir UAC. Si un requisito falta, el panel debe mostrar un mensaje comprensible en lugar de cerrarse.

## 7. Después de instalar

- Conecta la red y comprueba que Internet funciona. El servicio Windows Update permanece deshabilitado por diseño: no lo reactives esperando parches oficiales, porque Windows 7 está fuera de soporte. La imagen ya trae integrado el último paquete acumulado público de Microsoft (enero 2020). Para vulnerabilidades posteriores existe **0patch** (servicio de terceros; la versión completa es de pago por equipo). El ModPack trae su instalador oficial firmado y deja un lanzador guiado en `C:\RevivalTools\Security`; no se instala solo. Nota: 0patch pide para Windows 7 las actualizaciones de enero 2020 (ya integradas) e Internet Explorer 11 para los parches de IE; como esta imagen retira Internet Explorer, esos parches de IE no aplican.
- **Red al terminar la instalación:** la ISO ya trae drivers oficiales firmados de red Intel (I217/I218, I219, I210/I211) y Realtek (8111/8168), así que la mayoría de equipos con cable tienen internet desde el primer inicio.
- Internet Explorer viene retirado: usa Supermium (incluido en el ModPack).
- **Drivers:** ejecuta `Instalar-Drivers.cmd` del ModPack. Instala solo los drivers firmados que coinciden con tu hardware, abre SDIO para que elijas **por categoría** lo que falte (no marques todo a ciegas) y, en equipos **AMD**, abre el instalador oficial de chipset AMD para Windows 7 (2.17.25.506).
- Comprueba antivirus/EDR y los servicios que necesitas. El perfil `UltraLight-2GB` desactiva Aero; `Balanced-4GB` lo conserva. Si un programa antiguo necesita SMBv1, impresoras de red antiguas o compartir archivos, valora el riesgo antes de revertir el hardening.
- Ejecuta como Administrador `Verify-Build.ps1` si deseas un diagnóstico de la instalación. Escribe `C:\RevivalQA\qa_guest.json` con checks verdaderos, falsos o `null` (no medido).
- Para diagnosticar problemas, consulta [TROUBLESHOOTING_MATRIX.md](TROUBLESHOOTING_MATRIX.md) y los logs de `output\`, `logs\` y `%ProgramData%\Win7Revival\Logs`.

## 8. Qué hacer si algo falla

- **No arranca la USB:** prueba primero el otro modo de firmware (UEFI/Legacy), conserva Secure Boot desactivado y verifica que Rufus usó GPT para UEFI o MBR para BIOS. En Chromebook, no sigas si el firmware no es compatible.
- **Error de configuración de idioma:** no coincide el locale del WIM con la plantilla. Usa la ISO que produjo el builder con `work\detected_locale.txt` correcto.
- **Mouse/teclado o disco invisible en Setup:** faltan drivers xHCI/eMMC/NVMe en `boot.wim`; comprueba que esos binarios se aportaron y que la Fase 2 aplicó SHA-2 en ambos índices antes de los drivers.
- **El ModPack no instala un componente:** confirma que el archivo está en `payloads\apps` con el nombre/patrón reconocido, revisa el manifiesto y la salida del instalador. No lo fuerces con una descarga sin hash.
- **La apps moderna sigue fallando:** VxKex-NEXT y Mesa3D son capas parciales, no un port completo de Windows 10/11. Algunas aplicaciones o controladores no funcionarán en Windows 7 aunque se instalen.
