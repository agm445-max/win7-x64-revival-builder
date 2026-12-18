# Artefacto 2 — Implementación del ModPack Win7 x64 Revival

Documento de integración y límites reales del paquete post-instalación
`Win7_x64_Revival_ModPack`. Fuente de verdad del código: `modpack\` (más este
documento). El ModPack se ejecuta en el Windows 7 SP1 x64 de destino **antes** de
instalar WMF 5.1, por lo que todo su PowerShell es compatible con Windows
PowerShell 2.0 sobre .NET 2.0/3.5.

## 1. Archivos entregados

| Archivo | Función |
|---|---|
| `modpack\Instalar_Win7_Revival_Mod.bat` | Lanzador 1-clic. Comprueba elevación con `WindowsPrincipal`; si falta, se relanza con UAC (`Start-Process -Verb RunAs -Wait`) y propaga el código de salida. Llama a `Apply-ModPack.ps1` con `%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe -NoProfile -ExecutionPolicy Bypass -File`. Acepta los mismos argumentos que Apply. `set REVIVAL_NO_PAUSE=1` evita la pausa final. |
| `modpack\Apply-ModPack.ps1` | Orquestador de la secuencia exacta (a)–(f), resumen, duración, errores no fatales y código de salida coherente. |
| `modpack\AdaptiveMemory.ps1` | Hibernación, pagefile adaptativo, optimización SSD/eMMC/NVMe y plan de energía. |
| `modpack\FirewallHardening.ps1` | Firewall, reglas explícitas, NetBIOS, DEP, DNS seguro, Simplewall opcional, lanzador guiado de 0patch y tareas de telemetría/GWX/EOS de la Fase 4. |
| `modpack\Install-ModernEcosystem.ps1` | Ecosistema moderno en 4 niveles; acepta `-AppId` para la tienda. |
| `modpack\Install-DriversSDIO.ps1` | Copia SDIO x64 + índices + DriverPacks offline y lanzamiento guiado. |
| `modpack\Win7RevivalToolkit.ps1` | Panel WinForms "Centro Win7 Revival" con 7 botones. |
| `modpack\lib\Revival.Common.ps1` | Utilidades PS2: raíz, logs, JSON (`JavaScriptSerializer`), elevación, plataforma, procesos, descarga HTTPS+SHA-256, SHA-256, PE, accesos directos `.lnk`, refresco de Explorer, working set. |
| `modpack\lib\Revival.Hardware.ps1` | Inventario WMI, clasificación de almacenamiento, plan de pagefile puro, batería, GUID de planes de energía. |
| `modpack\lib\Revival.ModernApps.ps1` | Lectura/normalización del catálogo, búsqueda recursiva de payloads, estados de tienda, plan de descarga. |
| `modpack\config\compatible_apps.json` | Catálogo de 16 aplicaciones (ids, niveles, patrones, argumentos, enlaces manuales, `sha256: null`). |
| `modpack\config\build.config.json` | Copia de respaldo del `config\build.config.json` actual para pruebas directas desde `modpack\`. |
| `modpack\payloads\README.md`, `apps\.gitkeep`, `SDIO\.gitkeep` | Staging documentado; no hay binarios reales incluidos. |
| `modpack\tests\Test-PureHelpers.ps1` | 67 pruebas de host (PS 5.1) sobre helpers puros y operaciones inocuas; no instala ni cambia el sistema. |

No se modificaron `scripts\`, `config\` de la raíz, `unattend\` ni otros archivos
fuera de `modpack\` y este documento. No se creó `Verify-Build.ps1`: no estaba en
el plan asignado a este subagente (paquete/lead coordinan el QA de invitado).

## 2. Empaquetado e integración

Contrato acordado con el agente de empaquetado (`06_build_modpack.ps1`):

```text
Win7_x64_Revival_ModPack\            (o salida equivalente)
  Instalar_Win7_Revival_Mod.bat
  Apply-ModPack.ps1
  AdaptiveMemory.ps1
  FirewallHardening.ps1
  Install-ModernEcosystem.ps1
  Install-DriversSDIO.ps1
  Win7RevivalToolkit.ps1
  lib\Revival.Common.ps1
  lib\Revival.Hardware.ps1
  lib\Revival.ModernApps.ps1
  config\build.config.json
  config\compatible_apps.json
  payloads\README.md
  payloads\apps\...
  payloads\SDIO\...
  VERSION.txt                         (opcional; el ModPack lo lee si existe)
```

- Los scripts resuelven su raíz con `Split-Path -Parent $MyInvocation.MyCommand.Path`
  y dot-sourcean `lib\...` junto a ellos; **no** debe quedar una carpeta `modpack\`
  extra dentro del paquete. Buscan `config\build.config.json` y
  `config\compatible_apps.json` en `<raíz>\config\`.
- **Copia fuente en el repositorio:** como el scope de este subagente no incluía
  `config\` de la raíz, las copias que entrego están en
  `modpack\config\build.config.json` y `modpack\config\compatible_apps.json`.
  El builder debe copiar `config\build.config.json` de la raíz si existe (o el de
  `modpack\config\` como respaldo) y copiar `modpack\config\compatible_apps.json`
  a `<raíz del paquete>\config\compatible_apps.json`. Sin ese catálogo la tienda y
  el nivel moderno no tienen aplicaciones; Apply avisa y continúa con el resto.
- Los payloads de `modpack\payloads\apps\` se copian a `<raíz>\payloads\apps\` y
  los de `modpack\payloads\SDIO\` a `<raíz>\payloads\SDIO\` (casing exacto; se
  admite cualquier subcarpeta dentro de `apps` y se preserva el árbol de `SDIO`).
- `VERSION.txt` es opcional. Si existe, la primera línea se usa como versión en
  logs y títulos; si falta se usa `1.0.0`.
- Directorios de destino en el Windows 7 de destino:
  - `C:\RevivalTools\SDIO\` — copia de SDIO, índices y DriverPacks.
  - `C:\RevivalTools\Graphics\x64\` y `...\x86\` — DLL portables de Mesa3D.
  - `C:\RevivalTools\Browser\` — perfiles, extensiones y accesos del navegador.
  - `C:\RevivalTools\PWAs\` y `C:\Users\Public\Desktop\Win7 Revival - PWAs\` — plantillas PWA.
  - `C:\RevivalTools\Security\` — lanzador guiado de 0patch Agent y copia del instalador.
  - `C:\RevivalTools\Backup\` — respaldo de asociaciones de archivos del usuario.
  - `C:\RevivalTools\Cache\Downloads\` — sólo si en el futuro el catálogo aporta URL HTTPS + SHA-256 válidos.
  - `C:\RevivalTools\OneCoreAPI\` — instalador/lanzador guiado de One-Core-API.
- Logs: se prefiere `<raíz>\logs\`. Si no es escribible (p. ej. USB de sólo
  lectura), se usa `%ProgramData%\Win7Revival\Logs`; último recurso
  `%TEMP%\Win7Revival\Logs`. Se crea la carpeta que corresponda. Para pruebas se
  puede forzar una carpeta escribible con la variable de entorno
  `WIN7_REVIVAL_LOG_DIR`.
- Los `.ps1` se entregan en UTF-8 con BOM y fin de línea CRLF para que
  Windows PowerShell 2.0 lea correctamente los caracteres españoles. El `.bat`
  es ASCII con CRLF.

## 3. Interfaz de línea de comandos y códigos de salida

### Apply-ModPack.ps1

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Apply-ModPack.ps1
    [-Quiet] [-DryRun] [-SkipNetwork] [-SkipModern] [-NoGui]
```

- `-Quiet`: suprime la salida de consola normal (los errores siguen mostrándose)
  y no abre el panel. Pasa `-Quiet` a las etapas hijas; en particular, Modern
  recibe `-Quiet` y no abrirá el asistente visible de One-Core-API (dejará
  lanzador guiado). SDIO no se abre.
- `-DryRun`: simula las etapas (hijos con `-DryRun`), no crea acceso directo, no
  escribe asociaciones ni abre panel. **Sigue exigiendo Administrador**; el .bat
  eleva UAC. Sólo con `-DryRun` se permite una plataforma distinta de Windows 7
  SP1 x64 para pruebas.
- `-SkipNetwork`: omite `FirewallHardening.ps1` (etapa b).
- `-SkipModern`: omite `Install-ModernEcosystem.ps1` (etapa c).
- `-NoGui`: crea el acceso directo pero no abre el panel; no implica `-Quiet`.
- No reinicia el equipo automáticamente.

Orden exacto ejecutado por Apply:

1. **(a)** `AdaptiveMemory.ps1` con `-DryRun` (si aplica) y `-Quiet`.
2. **(b)** `FirewallHardening.ps1` con `-DryRun` y `-Quiet`, salvo `-SkipNetwork`.
3. **(c)** `Install-ModernEcosystem.ps1` con `-DryRun`; `-Quiet` sólo si Apply es
   `-Quiet`. Sin AppId procesa todos los niveles.
4. **(d)** `Install-DriversSDIO.ps1 -Quiet -NoPrompt` (más `-DryRun` si aplica).
   Si la copia fue OK y no es `-Quiet`/`-DryRun`, Apply pregunta por consola si
   abrir SDIO para escanear; si se acepta, relanza
   `Install-DriversSDIO.ps1 -Launch -Quiet -NoPrompt`.
5. **(e)** Crea `Centro Win7 Revival.lnk` en el Escritorio del usuario actual,
   apuntando a `powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "<raíz>\Win7RevivalToolkit.ps1"`. Marca el bit
   `RunAsUser` (`0x2000`) de la cabecera `.lnk` y lo verifica. Si no es `-Quiet`,
   `-DryRun` ni `-NoGui`, abre el panel con `Start-Process` al terminar este paso.
6. **(f)** Ajusta asociaciones de `.vbs`, `.vbe`, `.js`, `.jse`, `.wsf`, `.wsh`
   para el usuario actual (ver sección 6).

Códigos de Apply: **0** todo correcto (puede haber avisos/omisiones opcionales,
payloads ausentes o SDIO ausente); **1** al menos una etapa/paso falló (se
registra y se continúa con las etapas restantes); **2** falta Administrador
(incluido `-DryRun` no elevado; no se realizan cambios); **3** plataforma no
soportada (fuera de `-DryRun`; no se realizan cambios); **4** error fatal
inesperado.

### Etapas hijas

| Script | Parámetros | Códigos |
|---|---|---|
| `AdaptiveMemory.ps1` | `[-DryRun] [-Quiet]` | 0 completado (con advertencias toleradas), 2 requiere admin, 3 plataforma, 4 fatal. |
| `FirewallHardening.ps1` | `[-DryRun] [-Quiet]` | 0 hardening aplicado o simulado; 1 fallos esenciales (firewall/reglas/NetBIOS/DEP/DNS); 2 admin; 3 plataforma; 4 fatal. Simplewall/0patch/tareas son opcionales: sus fallos no cambian el código. |
| `Install-ModernEcosystem.ps1` | `[-DryRun] [-Quiet] [-AppId <id>]` | 0 recorrido completo sin instalaciones fallidas (ausentes/omitidos no son fallo); 1 alguna instalación falló o `-AppId` no está disponible/omitido; 2 admin; 3 plataforma; 4 catálogo ilegible/error fatal. |
| `Install-DriversSDIO.ps1` | `[-DryRun] [-Quiet] [-Launch] [-NoPrompt]` | 0 preparado/abierto; 1 error de copia/lanzamiento; 2 admin; 3 plataforma; 4 fatal; **10** payload SDIO ausente o sin ejecutable x64 válido (Apply lo trata como OMITIDO y continúa). |

En modo real (sin `-DryRun`) las etapas que modifican sistema exigen
Administrador y Windows 7 SP1 x64; el `-DryRun` de cada etapa permite simular en
otro host. `-Quiet` suprime la consola normal, pero los errores se imprimen y
todo se escribe al log.

## 4. Comportamiento por componente

### 4.1 AdaptiveMemory.ps1

- **Detección:** `Win32_OperatingSystem`, `Win32_ComputerSystem`,
  `Win32_LogicalDisk`, `Win32_DiskDrive`, asociaciones WMI
  `Win32_LogicalDiskToPartition`/`Win32_DiskDriveToDiskPartition` y, si existe,
  `MSFT_PhysicalDisk` (namespace `root\Microsoft\Windows\Storage`; ausente en
  Windows 7). `Win32_Battery` para batería.
- **Clasificación (`Get-RevivalStorageClassification`, pura):** USB/SD/eMMC/NVMe
  por interfaz, PNP, modelo o bus; SSD/HDD confirmados por
  `MSFT_PhysicalDisk.MediaType` (4/3). En Windows 7, `Win32_DiskDrive.MediaType`
  suele ser "Fixed hard disk media" para ambos y **no se usa** para afirmar
  HDD/SSD. Sin MSFT ni pista explícita en el modelo → **`Unknown`** con
  explicación, y no se aplican SysMain/desfragmentación/TRIM. Las pistas por
  nombre (`SSD`, `Solid State`, `HDD`, `RPM`...) se marcan `Reliable=false`.
- **Hibernación:** `powercfg.exe -h off`; verifica `HibernateEnabled=0` en
  `HKLM\SYSTEM\CurrentControlSet\Control\Power` si está disponible.
- **Pagefile (`Get-RevivalPageFilePlan`, pura):**

  | Condición | Inicial | Máximo |
  |---|---|---|
  | Disco del sistema ≤ 32 GB (eMMC/SD/SSD pequeño/otro) | 1024 MB | 2048 MB |
  | Disco > 32 GB, RAM ≤ 4 GB | 2048 MB | 4096 MB |
  | Disco > 32 GB, RAM > 4 GB y ≤ 8 GB | 2048 MB | 4096 MB |
  | Disco > 32 GB, RAM > 8 GB y ≤ 16 GB | 4096 MB | 6144 MB |
  | Disco > 32 GB, RAM > 16 GB | 4096 MB | 8192 MB |

  - Si el espacio libre no cubre el inicial + 256 MB, **no se propone cambio**
    (`Allowed=false`, se omite con advertencia). Si el máximo no cabe, se reduce
    el máximo sin bajar del inicial.
  - Aplicación real: desactiva `Win32_ComputerSystem.AutomaticManagedPagefile`,
    crea o ajusta `Win32_PageFileSetting` para `<SystemDrive>\pagefile.sys` con
    `try/catch` y verifica los valores releídos. `Win32_PageFileUsage` puede
    mostrar todavía la asignación antigua hasta reiniciar; se registra.
- **SSD/eMMC/NVMe (clasificación fiable o pista explícita):** `sc.exe config
  SysMain start= disabled` y `sc.exe stop SysMain` (tolera código de parada no
  fatal); `schtasks.exe /Change /TN "\Microsoft\Windows\Defrag\ScheduledDefrag" /Disable`
  (tolera nombre no encontrado); `fsutil.exe behavior set DisableDeleteNotify 0`
  y consulta posterior para verificar TRIM. En HDD, USB, SD o `Unknown` no se
  ejecutan esos ajustes.
- **Energía:** con batería → plan Equilibrado
  `381b4222-f694-41f0-9685-ff5bb260df2e`; sin batería → Alto rendimiento
  `8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c`; `powercfg /setactive` y verificación
  con `/getactivescheme`. Si falla Alto rendimiento, intenta Equilibrado como
  respaldo y lo registra. Todo con advertencias; no rompe la etapa por un fallo
  aislado.

### 4.2 FirewallHardening.ps1

- Activa Firewall en todos los perfiles: `netsh advfirewall set allprofiles state
  on` y `... firewallpolicy blockinbound,allowoutbound`; muestra el estado.
- Crea **32 reglas explícitas** con prefijo `Win7Revival_Block_<In|Out>_<TCP|UDP>_<puerto>`
  para los puertos **135, 137, 138, 139, 445, 3389, 5985, 5986**, en entrada y
  salida (8 puertos × 2 protocolos × 2 direcciones). Antes de cada `add` ejecuta
  `delete rule name="..."` de esa regla concreta (se ignora si no existía), por
  lo que es idempotente y no duplica. `dir=in|out action=block protocol=TCP|UDP
  localport=<puerto> profile=any enable=yes`. Los fallos de creación son fallo
  esencial.
- **NetBIOS:** sobre cada adaptador `Win32_NetworkAdapterConfiguration` con
  `IPEnabled=TRUE` llama a `SetTcpipNetbios(2)`, interpreta `ReturnValue` (0/1
  aceptados) y comprueba `NetbiosOptions=2` en
  `HKLM\SYSTEM\CurrentControlSet\Services\NetBT\Parameters\Interfaces\Tcpip_<SettingID>`.
  Si no encuentra la clave para verificar, lo advierte; si encuentra un valor
  distinto de 2, lo marca como objetivo incumplido. El código 1 puede requerir
  reinicio y se anota.
- **DEP:** `bcdedit.exe /set {current} nx AlwaysOn`; intenta verificar con
  `/enum {current}` (campo `nx`).
- **DNS:** según `modpack.dnsProvider` de `config\build.config.json`:
  Quad9 (`9.9.9.9`, `149.112.112.112`) o Cloudflare (`1.1.1.2`, `1.0.0.2`); valor
  desconocido → aviso y Quad9. Aplica con `SetDNSServerSearchOrder([string[]]...)`
  a cada adaptador `IPEnabled`, acepta códigos 0/1, reintenta leer la lista para
  verificar y registra el resultado/reboot si el adaptador lo indica. Cambia la
  configuración a DNS estático en esos adaptadores.
- **Simplewall (opcional):** sólo si `modpack.enableSimplewall` es true. Busca la
  entrada `simplewall` del catálogo y un payload local. `.msi` con `msiexec /i ...
  /qn /norestart`; `.exe` sólo si el catálogo tiene `silentArgs` no vacío
  (`/S`, instalador NSIS documentado). Si no hay payload o argumentos conocidos,
  avisa y no instala. No activa los filtros del controlador de Simplewall; se
  activan desde su interfaz. Un fallo de Simplewall no es fallo esencial.
- **0patch Agent (opcional):** nunca instalación silenciosa. Si
  `modpack.enableZeroPatchOption` y hay payload local (`0patch*Agent*.msi/.exe`),
  copia el instalador (prefiere MSI) a
  `C:\RevivalTools\Security\0patch\0patch_Agent_Installer.<ext>` y crea
  `C:\RevivalTools\Security\Instalar_0patch_Agent.cmd`, que abre el asistente
  interactivo visible. No verifica la firma del binario; el usuario decide. Si no
  hay payload, no crea nada y deja el enlace oficial
  `https://0patch.com/download.htm`. El Centro ofrece abrir el lanzador tras el
  hardening.
- **Tareas de telemetría/GWX/EOS (Fase 4 offline):** función
  `Disable-RevivalTelemetryTasks`, PS2-safe. Sólo toca:
  - `\Microsoft\Windows\Setup\EOSNotify`, `EOSNotify2`, `SipNotify`.
  - Tareas existentes bajo `\Microsoft\Windows\Setup\gwx\*` y
    `\Microsoft\Windows\Setup\GWXTriggers\*`, enumeradas de forma read-only con
    `schtasks /Query /FO CSV /NH` y filtradas por esa ruta.
  - `\Microsoft\Windows\Application Experience\AitAgent`,
    `ProgramDataUpdater`, `Microsoft Compatibility Appraiser`.
  - `\Microsoft\Windows\Customer Experience Improvement Program\Consolidator`,
    `KernelCeipTask`, `UsbCeip`.
  - `\Microsoft\Windows\Autochk\Proxy`.
  - `\Microsoft\Windows\DiskDiagnostic\Microsoft-Windows-DiskDiagnosticDataCollector`.
  - `\Microsoft\Windows\Windows Error Reporting\QueueReporting`.

  Para cada ruta comprueba primero `/Query /TN "<ruta>"`; si existe ejecuta
  `/Change /TN "<ruta>" /DISABLE`; si no existe, no es error. Registra las
  deshabilitadas y no toca otras tareas. Con `-DryRun` sólo consulta `/Query` y
  registra las que se habrían deshabilitado, sin ejecutar `/Change`. Un fallo al
  deshabilitar una tarea existente es advertencia, no fallo esencial.
- Con `-DryRun` no se ejecuta ningún comando que modifique firewall, WMI, BCD,
  registro ni se crea `C:\RevivalTools`. Aun así consulta en modo lectura
  adaptadores y tareas para informar del plan. No promete seguridad absoluta ni
  reinicia.

### 4.3 Install-ModernEcosystem.ps1

- Carga `config\compatible_apps.json` (16 apps, incluidas 2 de seguridad ocultas
  en la tienda y 2 navegadores alternativos). Sin `-AppId` procesa niveles 1→4;
  dentro del nivel 3 coloca **7-Zip primero** para que `7z.exe` exista al extraer
  portables. Omite `r3dfox` si hay payload de Supermium (o el que indique
  `defaultBrowser`); si no hay Supermium usa r3dfox cuando tiene payload. Con
  `-AppId` procesa exactamente la app pedida (respetando igualmente los flags de
  configuración).
- Por app: comprueba si está habilitada por configuración (`optionalByConfig`),
  busca payloads con `Get-RevivalAppPayloadFiles` (recursivo, patrones `-like`),
  maneja `.NET 4.8` con sus patrones de paquete español, y si no hay archivos
  consulta el plan de descarga. Sólo con URL HTTPS **y** SHA-256 de 64
  hexadecimales haría `WebClient` + verificación SHA-256 antes de instalar; el
  catálogo actual tiene todos los `sha256` en `null`, por lo que muestra
  orientación manual y no descarga. Registra cada app como `instalado`,
  `ausente`, `omitido`, `no instalado`, `requiere intervención`, `ya instalado` o
  `simulado`.
- **Nivel 1:**
  - `vcredist-aio`: EXE con `/ai /gm2` (AIO de abbodi1406; argumento del catálogo).
  - `dotnet48`: base `/q /norestart`; después paquete español si existe
    (o usa el ESN como base si es el único). Un fallo del paquete de idioma es
    advertencia no fatal si la base se instaló.
  - `wmf51`: `wusa.exe "<msu>" /quiet /norestart`, sólo si `installWmf51=true`;
    después de .NET; éxito 0/3010/2359302; anota reinicio pendiente.
  - `directx-jun2010`: si es redistribuible, `/Q /T:"<temp>"` y busca
    `DXSETUP.exe`; ejecuta `/silent` con su carpeta como WorkingDirectory; limpia
    la carpeta temporal. Si el payload ya es `DXSETUP.exe`, lo usa directamente.
  - `vxkex-next`: `KexSetup_Release*.exe /SILENTUNATTEND` (argumento real leído
    del código de KexSetup). Si falla pero existe instalación previa en
    `Program Files\VxKex` o en Desinstalar programas, lo marca `ya instalado`.
- **Nivel 2:**
  - `lav-filters`: `/SP- /VERYSILENT /SUPPRESSMSGBOXES /NORESTART`.
  - `mesa3d`: ver `payloads\README.md`. Busca `opengl32.dll` pre-extraídos y
    clasifica por cabecera PE; si no hay x64 pre-extraído, intenta `.zip/.7z` con
    `7z.exe`. Copia las DLL de la carpeta de cada arquitectura a
    `C:\RevivalTools\Graphics\x64` y `...\x86`; nunca a `System32`. Opt-in por
    aplicación. Una extracción en nivel 2 requiere `7z.exe` ya disponible; el
    README recomienda pre-extraer Mesa o instalar 7-Zip antes.
- **Nivel 3:**
  - Navegadores: instalador EXE con `silentArgs` del catálogo (Supermium:
    `-y --silent --path=C:\RevivalTools\Browser\Supermium`; r3dfox: `/S` como
    suposición NSIS documentada) o extracción del ZIP/7z portable a
    `C:\RevivalTools\Browser\<Supermium|r3dfox>` con 7z. Localiza el ejecutable
    x64 por nombre y PE. Si no lo encuentra, lo indica y no finge configuración.
  - Configuración Supermium/Chromium: perfil dedicado
    `C:\RevivalTools\Browser\Perfiles\supermium`; `Default\Preferences` inicial
    `{"background_mode":{"enabled":false}}` si no existe; políticas DWORD
    `BackgroundModeEnabled=0`, `HighEfficiencyModeEnabled=1`,
    `MemorySaverModeSavings=1` en `HKLM\SOFTWARE\Policies\Supermium` y
    `...\Chromium` (compatibilidad con versiones antiguas); accesos directos con
    `--user-data-dir`, `--no-first-run`, `--disable-background-mode`,
    `--enable-features=HighEfficiencyModeAvailable`, y `--load-extension` sólo si
    uBlock se preparó desempaquetado. La efectividad de Memory Saver y la carga
    real de la extensión no se verifican abriendo el navegador.
  - uBlock Origin: carpeta con `manifest.json` o ZIP/7z → preparado en
    `C:\RevivalTools\Browser\Extensions\uBlock-Origin` + `--load-extension`;
    sólo CRX → copiado a `...\uBlock-Origin.crx` con `LEEME_uBlock_Origin.txt`
    para instalación manual, sin afirmar que esté activo; XPI no aplica a
    Chromium. Si no hay extensión, no se configura ni simula.
  - r3dfox/Gecko: `user.js` con `browser.tabs.unloadOnLowMemory=true`; XPI de
    uBlock copiado al perfil dedicado como `extensions\uBlock0@raymondhill.net.xpi`;
    `BackgroundModeEnabled` no aplica y no se escriben políticas Chromium; un CRX
    no se instala automáticamente. Lanzador con `-profile "<perfil>"`.
  - PWAs: se generan plantillas `.url` para WhatsApp Web, Office Online, Spotify
    y Discord Web en `C:\RevivalTools\PWAs`, y `.lnk` en
    `C:\Users\Public\Desktop\Win7 Revival - PWAs` (Chromium `--app=<url>` con
    perfil dedicado; Gecko con `-profile` + URL; si no hay navegador, copia
    `.url`). No son PWAs instalables con service worker propio.
  - `7zip`: EXE `/S` o MSI `/qn /norestart`.
  - `sumatrapdf`: instalador `-install -silent -all-users` o ZIP portable a
    `C:\RevivalTools\SumatraPDF`.
  - `mpc-hc`: instalador Inno `/SP- /VERYSILENT /SUPPRESSMSGBOXES /NORESTART` o
    ZIP portable a `C:\RevivalTools\MPC-HC`.
  - `libreoffice`: sólo con `includeLibreOffice=true` y MSI; `msiexec /i ... /qn
    /norestart`.
- **Nivel 4 — One-Core-API:** sólo con
  `enableExperimentalOneCoreApi=true` y payload. Antes de instalar/extraer:
  consulta `Get-ComputerRestorePoint`, intenta `Checkpoint-Computer ...
  -RestorePointType MODIFY_SETTINGS` y, si falla, WMI
  `SystemRestore.CreateRestorePoint(...)`; exige verificar un `SequenceNumber`
  nuevo. Si no se puede crear **y** verificar, aborta la rama sin instalar. En
  Windows 7 puede fallar si la Protección del sistema está desactivada o por el
  límite de un punto por día. Si el punto existe: con `silentArgs` explícitos en
  el catálogo ejecuta en silencio; si no los hay (caso actual), en modo
  interactivo abre el asistente visible de One-Core-API y espera; con `-Quiet`
  no lo lanza a ciegas, copia el instalador/lanzador guiado a
  `C:\RevivalTools\OneCoreAPI` y lo deja pendiente de intervención. Los ZIP/7z se
  extraen con 7z a `...\OneCoreAPI\Package` y se busca `One-Core-API*Pack*.exe`.
- Reboot pendiente: se comprueba registro (`CBS\RebootPending`,
  `WindowsUpdate\Auto Update\RebootRequired`, `PendingFileRenameOperations`) y
  códigos 3010/1641; se anota en el resultado. **Nunca reinicia.**
- `-DryRun`: no lanza instaladores, no extrae, no descarga, no escribe registro ni
  `C:\RevivalTools`; registra el plan y devuelve 0.

### 4.4 Install-DriversSDIO.ps1

- Origen `payloads\SDIO`; destino `C:\RevivalTools\SDIO`. Copia todos los
  archivos (excepto `.gitkeep`/`Thumbs.db`) preservando subcarpetas; informa
  archivos, MB, índices y DriverPacks. No modifica la ISO Core.
- Ejecutable: patrones `SDIO*x64*.exe`, `SnappyDriverInstaller*x64*.exe`,
  `*SDIO*64*.exe`, `SDIO*.exe`, `SnappyDriverInstaller*.exe`, `*SDIO*.exe`
  (excluye uninstall/setup/installer); **valida PE x64 (0x8664)** con
  `Get-RevivalPEArchitecture`. Si no hay payload/candidato x64 → código 10, sin
  copiar ni descargar. Tras copiar verifica de nuevo el PE del destino.
- `-Launch` abre SDIO con `Start-Process`; sin `-Launch`, en modo interactivo
  (sin `-Quiet`/`-NoPrompt`) ofrece abrirlo con `Read-Host` tras la copia. Apply
  ejecuta con `-Quiet -NoPrompt` y hace la oferta por su cuenta. El log devuelve
  la ruta preparada; los errores de copia/lanzamiento son código 1.
- DryRun no crea carpetas, no copia, no abre; si falta el payload devuelve 10.

### 4.5 Win7RevivalToolkit.ps1 — Centro Win7 Revival

- WinForms .NET 2.0, sin XAML ni módulos externos. Si el hilo no es STA, se
  relanza con `powershell.exe -STA -NoProfile -ExecutionPolicy Bypass -WindowStyle
  Hidden -File` y el proceso original sale. Ventana fija 760×574, estética sobria
  azul petróleo/gris claro, cabecera "Centro Win7 Revival", 7 botones numerados
  con texto y sugerencia, estado, botón Cerrar. Un `FormClosing` cancela el cierre
  sólo mientras hay un trabajo en curso; al terminar se cierra sin bloqueos y se
  puede reabrir. Todos los botones están envueltos en `try/catch` con MessageBox
  y registro; los trabajos largos usan un proceso hijo de Windows PowerShell
  oculto con bombeo `Application.DoEvents` y cursor de espera. Los botones que
  requieren elevación ofrecen reabrir el panel con UAC (`-Verb RunAs`).

Botones:

1. **SDIO:** eleva si hace falta, ejecuta `Install-DriversSDIO.ps1 -Launch
   -Quiet -NoPrompt` como hijo; explica código 0/10/otros.
2. **Tienda de Aplicaciones Modernas Compatibles:** eleva, carga el catálogo y
   muestra un `ListView` (nombre, nivel, estado) + detalle (descripción, estado,
   orientación, enlace, hash). "Instalar seleccionada" comprueba estado; si no
   hay payload ni descarga verificada, muestra explicación clara (sin fingir); si
   es instalable, ejecuta `Install-ModernEcosystem.ps1 -AppId "<id>"` como hijo
   sin congelar la UI y muestra el código. "Actualizar lista" recarga catálogo y
   estados. `request elevation` antes de abrir.
3. **VxKex:** busca `C:\Program Files\VxKex` (y x86), o ofrece instalar desde
   payload local con `-AppId vxkex-next`; si no hay, explica y da enlaces
   oficiales sin descargar. Abre `OpenFileDialog` de `.exe`, copia la ruta al
   portapapeles, abre la hoja real de **Propiedades** del ejecutable (verbo
   `Properties`) y muestra una guía: pestaña "VxKex" → casilla "Enable VxKex
   NEXT for this program" → aceptar y reiniciar el programa. No inventa GUI ni
   CLI de activación, no escribe claves IFEO a ciegas y no afirma que la casilla
   quedó marcada. Si no se pudo abrir Propiedades, indica hacerlo manualmente.
4. **Limpiar temporales y liberar RAM:** sólo la carpeta temporal del perfil
   actual (`%LOCALAPPDATA%\Temp`, con validación de que está bajo el perfil y no
   es System32/WinSxS/Windows); recorre sin seguir puntos de reanálisis
   (junctions/symlinks), borra archivos uno a uno omitiendo los bloqueados, y
   elimina subcarpetas vacías. No toca documentos ni otros perfiles. Ejecuta GC y
   `EmptyWorkingSet` sólo sobre el proceso del panel; el mensaje distingue MB
   liberados en disco, archivos omitidos y reducción del working set propio,
   aclarando que no libera la RAM de otros procesos ni garantiza que Windows no
   vuelva a paginar.
5. **Escudo de Seguridad:** eleva, ejecuta `FirewallHardening.ps1` como hijo;
   muestra resumen/código. Si existe el lanzador guiado de 0patch Agent, pregunta
   si abrirlo; si no, explica que no había payload y da el enlace oficial. No
   instala 0patch en silencio.
6. **Perfil Visual:** eleva; diálogo con valores actuales y dos opciones:
   - Máximo rendimiento: HKCU
     `Software\Microsoft\Windows\CurrentVersion\Explorer\VisualEffects\VisualFXSetting=2`;
     `sc.exe config UxSms start= demand` (Manual, Start=3).
   - Aero Clásico: `VisualFXSetting=3` (personalizado, coherente con la imagen
     base); `sc.exe config UxSms start= auto` (Automático, Start=2).
   Verifica el Start del servicio en registro; si falla, revierte HKCU y avisa.
   Explica que requiere cerrar sesión (no lo hace), que Aero depende de
   GPU/driver/tema y que se revierte abriendo de nuevo el botón y eligiendo el
   otro perfil. Sin admin no modifica nada (ofrece elevar antes de abrir).
7. **Diagnóstico:** WMI de OS, arquitectura, RAM, CPU, disco del sistema, todos
   los discos con tipo/fiabilidad, batería, servicios `wuauserv`/`SysMain`/`UxSms`/
   `Spooler`, versión actual de PowerShell, WMF/PowerShell 3+ en registro y .NET
   Framework 4.x (`Release`). Se muestra en un formulario con cuadro de texto
   monoespaciado, "Guardar copia..." y "Cerrar"; se guarda automáticamente en
   `<logs>\diagnostico_yyyyMMdd_HHmmss.txt` (UTF-8 con BOM) y se muestra la ruta.

## 5. Asociaciones de archivos a Notepad (etapa f)

Mecanismo por usuario, sin tocar HKLM:

1. Respaldo previo en `C:\RevivalTools\Backup\asociaciones_archivos_<fecha>.txt`
   con, para cada extensión, el valor anterior de
   `HKCU\Software\Classes\<ext>` y el `ProgId` anterior de
   `HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\FileExts\<ext>\UserChoice`.
   Si el respaldo no se puede escribir, **no se cambia ninguna asociación**.
2. Crea el ProgID `Win7Revival.ScriptText` en `HKCU\Software\Classes`:
   `DefaultIcon` = `notepad.exe,0`; `shell\open\command` = `"<SystemRoot>\System32\notepad.exe" "%1"`.
3. Para `.vbs`, `.vbe`, `.js`, `.jse`, `.wsf`, `.wsh`: establece el valor
   predeterminado de `HKCU\Software\Classes\<ext>` a `Win7Revival.ScriptText`,
   añade el ProgID a `OpenWithProgids` (si el sistema lo permite) y establece
   `UserChoice\ProgId` a `Win7Revival.ScriptText` (elimina un `Hash` previo si
   existe).
4. Verifica releyendo `Classes\<ext>` y `UserChoice\ProgId`; sólo cuenta como
   aplicada si ambos coinciden. Llama a `SHChangeNotify(SHCNE_ASSOCCHANGED)` para
   que Explorer refresque iconos. Si no se verifican las 6, la etapa queda como
   fallo parcial y se listan las extensiones problemáticas.

Limitaciones reales: afecta sólo al perfil del usuario actual (no a otros
usuarios ni a HKLM); Windows 8+ protege `UserChoice` con hash, por lo que allí
Explorer podría ignorarlo — el objetivo es Windows 7 SP1, donde no existe ese
hash; algunos instaladores/actualizaciones o "Abrir con" pueden reasociar; los
scripts siguen siendo ejecutables explícitamente con `wscript.exe`, `cscript.exe`
u otros hosts, por lo que esto **no es una frontera de seguridad** ni desinstala
Windows Script Host. Para revertir, use "Abrir con"/Propiedades o los valores
anotados en el respaldo. No se pudo probar la asociación real en un Windows 7
porque no hay VM de destino en este entorno.

## 6. Garantías Windows PowerShell 2.0 y validación estática

Reglas aplicadas a **todos** los `.ps1` de `modpack\` (incluidos libs y tests):

- Sin `Get-CimInstance`, `Invoke-WebRequest`, `Invoke-RestMethod`,
  `ConvertFrom-Json`, `ConvertTo-Json`, `$PSScriptRoot`, `::new()`,
  `[ordered]@{}`, `class`, `using namespace`, operadores ternarios, `??`,
  `Get-ChildItem -File/-Directory`, `Get-Content -Raw`, `Get-FileHash`,
  `Expand-Archive`, `Get-PhysicalDisk`, `Get-ScheduledTask`, `Get-Net*`,
  `Write-Information`, `[pscustomobject]` ni `[string]::IsNullOrWhiteSpace`.
- JSON con `System.Web.Script.Serialization.JavaScriptSerializer`
  (`MaxJsonLength=67108864`) tras `Add-Type -AssemblyName System.Web.Extensions`.
- Raíz con `Split-Path -Parent $MyInvocation.MyCommand.Path`, no `$PSScriptRoot`.
- Objetos con `New-Object PSObject -Property @{...}`; `Where-Object` con bloque
  `{ ... }`; arrays con `@(...)`; sin operadores `-in`/`-notin`; sin `-Raw`.
- WMI con `Get-WmiObject`; PE leído con `FileStream`/`BinaryReader`; SHA-256 con
  `SHA256Managed`; descargas con `WebClient` sólo HTTPS + hash verificado;
  P/Invoke con `Add-Type` sólo para `SHChangeNotify` y `EmptyWorkingSet`.
- `Start-Process -PassThru` con redirección temporal y `WaitForExit` para
  procesos (timeout opcional con `taskkill /T /F`); códigos de éxito 0/3010/1641
  (y listas específicas del catálogo, p. ej. 2359302 en WMF).
- Todos los `.ps1` se guardaron en UTF-8 con BOM y CRLF; el `.bat` en ASCII CRLF.

Validación ejecutada en el host de desarrollo (Windows 11, sin privilegios de
Administrador; no se modificaron registro, servicios ni red del host):

| Prueba | Resultado |
|---|---|
| Parseo de todos los `.ps1` con `[System.Management.Automation.Language.Parser]::ParseFile` bajo Windows PowerShell 5.1 | **0 errores de sintaxis** (9 scripts de runtime: 6 principales + 3 libs, más 1 de tests). |
| Análisis estático propio de patrones PS3+ (case-sensitive para `::new(` y nombres de cmdlets; se excluyen falsos positivos como `[Environment]::NewLine`/`NewGuid`) | **0 coincidencias** de los patrones prohibidos en `.ps1`. |
| `Test-PureHelpers.ps1` bajo Windows PowerShell 5.1 | **67 PASS, 0 FAIL** (catálogo/config, plan pagefile, clasificación Unknown/SSD/HDD/NVMe/eMMC/SD/USB, PE x64/x86/Unknown, SHA-256, rechazo de descargas inválidas, estados de tienda, proceso/códigos/timeout, `.lnk` con y sin `RunAsUser`). |
| `AdaptiveMemory.ps1 -DryRun -Quiet` (sin admin) | Exit **0**; log generó plan de hibernación, pagefile, SysMain, tarea de desfragmentación, TRIM y plan de energía; no ejecutó comandos de cambio. |
| `FirewallHardening.ps1 -DryRun -Quiet` (sin admin) | Exit **0**; 32 reglas planificadas, 2 adaptadores IPEnabled detectados en modo lectura, DNS Quad9/Cloudflare planificado, tareas de telemetría existentes enumeradas en modo lectura (5 encontradas en el host, 0 modificadas); `C:\RevivalTools` no existía antes ni después. |
| `Install-ModernEcosystem.ps1 -DryRun -Quiet` (sin admin) | Exit **0**; catálogo cargado (16 apps), ausencia de payloads registrada para 11 apps, `r3dfox` omitido como alternativa, LibreOffice/One-Core-API omitidos por configuración, PWAs planificadas. |
| `Install-DriversSDIO.ps1 -DryRun -Quiet` (sin admin, `payloads\SDIO` vacío) | Exit **10**; aviso de payload opcional ausente, sin copia ni descarga. |
| `Apply-ModPack.ps1 -DryRun -Quiet` (host sin admin) | Exit **2**; mensaje claro de permisos, log creado, sin cambios ni apertura de etapas. No se ejecutó Apply completo en modo elevado para no tocar el sistema del host. |
| Lanzador `.bat` | Revisado estáticamente y normalizado a CRLF ASCII; no se ejecutó en el host porque solicitaría UAC y lanzaría Apply real/elevado. Su comprobación de elevación usa la misma lógica `WindowsPrincipal` ya probada. |
| `C:\RevivalTools` en el host | No existía antes ni después de las pruebas `-DryRun`; no se instaló nada ni se tocó registro/servicios/red. Los logs de prueba se generaron bajo `modpack\tests\.logs` y se limpiaron. |

No se pudo probar en un Windows 7 SP1 x64 real ni con PowerShell 2.0 nativo: el
análisis es PS5.1 Parser + scanner de construcciones prohibidas + diseño sin APIs
PS3+, no una ejecución real en PS2. Tampoco hay VM Windows 7, binarios reales,
red o UAC disponibles en este host.

## 7. Limitaciones y advertencias honestas

- **Sin binarios reales ni VM Windows 7:** no se validó ninguna instalación real
  (VC++ AIO, .NET 4.8, WMF 5.1, DirectX, VxKex, LAV, Mesa, Supermium/r3dfox,
  Sumatra, MPC-HC, LibreOffice, One-Core-API, SDIO, Simplewall, 0patch). La
  sintaxis y la lógica están probadas; los códigos de salida reales de los
  instaladores y la UI final de terceros pueden variar según versión.
- **PS2:** no se ejecutó en Windows PowerShell 2.0. Se evitó sintaxis/API PS3+ y
  cmdlets enumerados, pero sólo una prueba en Windows 7 SP1 x64 real puede dar
  validación runtime definitiva.
- **Argumentos de instaladores:** los defaults documentados (VC AIO `/ai /gm2`,
  LAV Inno, MPC-HC Inno, 7-Zip `/S`, Supermium `-y --silent --path=...`, KexSetup
  `/SILENTUNATTEND`, Simplewall NSIS `/S`, Sumatra `-install -silent -all-users`,
  .NET `/q /norestart`) provienen de documentación/inspección de releases, pero
  pueden cambiar entre versiones; el catálogo permite sobrescribirlos. r3dfox
  EXE usa `/S` como suposición NSIS; por eso se recomienda el `.7z` portable.
- **Mesa3D:** la extracción automática de `.zip/.7z` en nivel 2 necesita
  `7z.exe` ya presente; por defecto el nivel 3 instala 7-Zip después. Se
  recomienda payload pre-extraído (`mesa3d\x64\opengl32.dll`, etc.) o instalar
  7-Zip antes. Copiar las DLL no garantiza que una aplicación concreta use OpenGL
  moderno: es opt-in por app y depende de GPU/driver.
- **uBlock Origin/Memory Saver/políticas:** no se abrió el navegador para
  verificar la carga real de la extensión ni que la versión de Supermium atienda
  todas las políticas/argumentos. Un CRX suelto no se instala automáticamente; se
  deja copiado con guía manual. r3dfox no soporta BackgroundModeEnabled (Gecko);
  su configuración es `user.js` + XPI opcional.
- **One-Core-API:** el punto de restauración se apoya en
  `Checkpoint-Computer`/`Get-ComputerRestorePoint` (y fallback WMI), no probado
  en un Windows 7 real. Si la Protección del sistema está desactivada o el límite
  diario bloquea la creación, la rama se aborta sin instalar (comportamiento
  deseado). El instalador interactivo visible sólo se abre en modo no silencioso;
  con `-Quiet` se deja lanzador guiado. No se ha validado que
  `Get-ComputerRestorePoint`/`Checkpoint-Computer` existan en todas las ediciones
  Windows 7 mínimas; si faltan, la rama se aborta sin instalar.
- **Asociaciones:** no probadas en Windows 7 real; mecanismo y limitaciones en la
  sección 5. En Windows 8+ la protección hash de UserChoice puede impedir el
  cambio. No es una medida de seguridad absoluta.
- **Firewall/DNS:** el hardening reduce exposición pero no hace seguro Windows 7
  ni sustituye actualizaciones/soporte. Cambiar DNS a estático puede afectar
  redes locales/VPN que requieran DNS propio; se registra por adaptador. Las
  reglas de salida bloquean también esos puertos en salida, además de la política
  `allowoutbound` por defecto. En equipos con adaptadores virtuales, VPN o
  túneles pueden aparecer códigos de retorno distintos; se registran sin ocultar.
- **Tareas GWX/EOS:** la lista y el filtro de rutas son los acordados con la Fase
  4; en Windows 7 español algunas tareas pueden no existir o tener otro nombre.
  Sólo se deshabilitan las que responden a `/Query` y coinciden con la lista; no
  se tocan otras. En el host de pruebas se enumeraron 5 tareas de la lista, pero
  no se ejecutó ningún `/Change`.
- **`-DryRun` de Apply:** exige Administrador por diseño, así que en este host
  sin elevación sólo se validó la negativa segura (código 2). La simulación
  completa de las etapas sí se validó por separado sin admin.
- **Panel WinForms:** revisado por parseo y diseño, no se hizo una prueba visual
  interactiva completa en Windows 7; no hay CUA/VM disponible para pulsar los 7
  botones. Los manejadores están aislados con try/catch y MessageBox. La
  apertura del panel desde Apply antes de la etapa (f) es intencional según la
  secuencia; si el usuario pulsa algo en el panel mientras Apply termina (f),
  podría haber solapamiento de acciones; el panel es independiente.
- **Empaquetado:** `modpack\config\*.json` son copias de staging; el builder debe
  colocarlas en `<raíz del paquete>\config\`. Si no copia
  `compatible_apps.json`, la tienda mostrará error de catálogo y el nivel moderno
  no tendrá apps, aunque Apply seguirá con las demás etapas y avisará.
- **Descargas automáticas:** el código soporta HTTPS+SHA-256, pero el catálogo
  actual tiene `sha256: null` en todas las entradas; por tanto no hay descargas
  automáticas. Los enlaces son de referencia manual.
