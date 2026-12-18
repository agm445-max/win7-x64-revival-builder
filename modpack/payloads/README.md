# Payloads del ModPack Win7 x64 Revival

Esta carpeta es el **staging** de binarios y paquetes que el builder copiará al
paquete final. El repositorio no incluye binarios de terceros ni instala nada por
sí mismo. Los scripts del ModPack buscan los archivos de forma recursiva por
nombre (patrones flexibles, sin distinguir mayúsculas) bajo:

- `payloads\apps\` → aplicaciones, runtimes, extensiones, portables.
- `payloads\SDIO\` → SDIO x64 + índices + DriverPacks offline.

El catálogo `config\compatible_apps.json` es la fuente autoritativa de patrones.
Los nombres siguientes son los esperados/orientativos; puede usar otros que
encajen con los patrones del catálogo. Todos los `sha256` del catálogo están en
`null`: por tanto **no se descarga automáticamente ningún binario**. Los enlaces
son referencias para descarga manual y verificación de procedencia por el usuario.

## Estructura recomendada

```text
payloads/
  README.md
  apps/
    vcredist\VisualCppRedist_AIO_x86_x64.exe
    dotnet\NDP48-x86-x64-AllOS-ENU.exe
    dotnet\NDP48-x86-x64-AllOS-ESN.exe       (paquete español opcional)
    wmf\Windows6.1-KB3191566-x64.msu
    directx\directx_Jun2010_redist.exe
       (o una carpeta con DXSETUP.exe y sus CAB)
    vxkex\KexSetup_Release_<versión>.exe
    lav\LAVFilters-<versión>-x64.exe
    mesa3d\x64\opengl32.dll                 (y DLL acompañantes)
    mesa3d\x86\opengl32.dll                 (opcional)
    browser\supermium_<versión>_64_setup.exe (o supermium_*_64_nonsetup.zip)
    browser\ublock\...                      (CRX, XPI, ZIP o carpeta manifest.json)
    pwa\                                   (no requiere payload; se generan accesos)
    sevenzip\7z<versión>-x64.exe           (o .msi)
    sumatra\SumatraPDF-<versión>-64-install.exe (o .zip portable x64)
    mpchc\MPC-HC.<versión>.x64.exe         (o .zip portable)
    libreoffice\LibreOffice_<versión>_Win_x86-64.msi (sólo si includeLibreOffice=true)
    onecore\One-Core-API-*.zip              (rama experimental; ver abajo)
    security\simplewall-<versión>-setup.exe
    security\0PatchInstaller_<versión>.msi
  SDIO/
    SDIO_x64_<versión>.exe                  (o SnappyDriverInstaller_x64.exe)
    indexes\...
    drivers\DP_*.7z                         (DriverPacks offline)
```

Los archivos pueden estar directamente en `payloads\apps` sin subcarpetas; el
motor busca recursivamente. `modpack\config\compatible_apps.json` se copia a la
raíz del ModPack en `config\compatible_apps.json`; `modpack\config\build.config.json`
es la copia de respaldo del builder (el builder debe preferir el de la raíz).

## Nivel 1 — Runtimes y APIs modernas

| App / id | Payload esperado (patrones flexibles) | Ejecución |
|---|---|---|
| `vcredist-aio` | `*Visual*C++*AIO*.exe`, `*VC*AIO*.exe`, `*VCRedist*AIO*.exe`, `*AIO*VC*.exe`, `*vcredist*all*.exe`, `*VisualCppRedist*.exe` | EXE con `/ai /gm2` (argumentos del catálogo; AIO de abbodi1406). Si usa otro AIO, sobrescriba `silentArgs` en el catálogo. |
| `dotnet48` | Base: `NDP48*x86*x64*AllOS*ENU*.exe`, `NDP48*ENU*.exe`, `*dotnet*48*offline*.exe`, `*NDP48*offline*ENU*.exe`. Español: `*NDP48*ESN*.exe`, `*NDP48*ES-ES*.exe`, `*NDP48*LanguagePack*ES*.exe`, `*NDP48*Spanish*.exe` | `/q /norestart`. Instala primero la base y luego el paquete español si existe. Si sólo aporta el instalador español ESN, se usa como base. No use el *web installer*. |
| `wmf51` | `Windows6.1-KB3191566-x64.msu`, `*KB3191566*x64*.msu` | `wusa.exe "<msu>" /quiet /norestart`. Se ejecuta después de .NET 4.8. Deja reinicio pendiente; el ModPack no reinicia. Se omite si `installWmf51=false`. |
| `directx-jun2010` | `directx_Jun2010_redist.exe`, `DXSETUP.exe`, `directx*redist*.exe`, `*directx*jun2010*.exe` | Si es el redistribuible autoextraíble: `/Q /T:"<temp>"` y luego `DXSETUP.exe /silent`. Si ya es `DXSETUP.exe`, se ejecuta directamente con su carpeta como directorio de trabajo. |
| `vxkex-next` | `KexSetup_Release*.exe`, `VxKex*NEXT*Setup*.exe`, `VxKex*NEXT*.exe`, `KexSetup*.exe` (se excluyen `*Debug*` y `*Source*`) | `KexSetup_Release*.exe /SILENTUNATTEND` (argumento real del instalador KexSetup). La activación es manual por programa. |

## Nivel 2 — Gráficos y multimedia

- **`lav-filters`**: `LAVFilters*x64*.exe` o `LAVFilters*.exe` (excluye x86). Inno Setup:
  `/SP- /VERYSILENT /SUPPRESSMSGBOXES /NORESTART`.
- **`mesa3d`**: preferible carpeta ya extraída:
  - `payloads\apps\mesa3d\x64\opengl32.dll` (+ `libgallium_wgl.dll`, `libglapi.dll`, `dxil.dll`, etc. si su build las trae).
  - `payloads\apps\mesa3d\x86\opengl32.dll` (opcional).
  - También se aceptan archivos cuyo nombre contenga `mesa3d` y terminen en `.zip` o `.7z`;
    la extracción automática requiere `7z.exe` disponible en el nivel 2 (el nivel 3
    instala 7-Zip después, por lo que para Mesa conviene pre-extraer o tener 7-Zip ya
    presente). El motor detecta cada `opengl32.dll` por su cabecera PE (`x64`/`x86`),
    copia las DLL de la misma carpeta de arquitectura a
    `C:\RevivalTools\Graphics\x64` y `...\x86`, y nunca toca `System32`.
  - **Es opt-in por aplicación**: para usar OpenGL moderno, copie esas DLL junto al
    ejecutable concreto o haga que su lanzador las cargue desde
    `C:\RevivalTools\Graphics\x64`. No es una sustitución global del driver.

## Nivel 3 — Navegador, PWAs y utilidades

El motor procesa **7-Zip primero dentro del nivel 3** para que `7z.exe` esté
disponible al extraer navegadores portables (aunque el catálogo lo liste después).

| App / id | Payload esperado | Notas |
|---|---|---|
| `7zip` | `7z*-x64.exe`, `7z*x64*.exe`, `7z*x64*.msi`, `7z*64*.msi`, `7z*64*.exe` | EXE `/S`; MSI `/qn /norestart`. Instala en `C:\Program Files\7-Zip\7z.exe`. |
| `supermium` | `supermium*64*setup*.exe`, `supermium*64*.exe`, `supermium*64*.zip` (excluye win10/11, x86, 32, symbols) | Instalador: `-y --silent --path=C:\RevivalTools\Browser\Supermium` (argumentos reales documentados por el release; el instalador exige `--system-level` o `--path=`). ZIP portable: se extrae con 7-Zip en esa carpeta. |
| `r3dfox` | `r3dfox*win64*portable*.7z`, `r3dfox*win64*.zip`, `r3dfox*win64*.exe` | Alternativa: sólo se usa si no hay payload de Supermium, salvo que se pida con `-AppId r3dfox`. Preferible `.7z` portable (requiere 7-Zip ya instalado). Instalador EXE con `/S` (suposición documentada para NSIS). |
| `sumatrapdf` | `SumatraPDF*64*install*.exe`, `SumatraPDF*64*.exe`, `SumatraPDF*64*.zip` | Instalador: `-install -silent -all-users` (argumentos oficiales). ZIP portable: se extrae a `C:\RevivalTools\SumatraPDF`; no registra asociaciones. |
| `mpc-hc` | `MPC-HC*x64*.exe`, `MPC-HC*64*.exe`, `MPC-HC*x64*.zip`, `MPC-HC*64*.zip` | Instalador Inno: `/SP- /VERYSILENT /SUPPRESSMSGBOXES /NORESTART`. ZIP portable a `C:\RevivalTools\MPC-HC`. |
| `libreoffice` | `LibreOffice*x64*.msi`, `LibreOffice*.msi` | **Sólo si** `includeLibreOffice=true`; `msiexec /i ... /qn /norestart`. |

### Configuración del navegador

**Supermium (Chromium)** — cuando se localiza su ejecutable x64:

- Perfil dedicado: `C:\RevivalTools\Browser\Perfiles\supermium\Default\Preferences`.
  Si no existe, se crea con `{"background_mode":{"enabled":false}}`; si ya existe,
  no se sobrescribe.
- Políticas DWORD en `HKLM\SOFTWARE\Policies\Supermium` y
  `HKLM\SOFTWARE\Policies\Chromium` (esta última usada por versiones anteriores
  de Supermium): `BackgroundModeEnabled=0`, `HighEfficiencyModeEnabled=1`,
  `MemorySaverModeSavings=1`.
- Argumentos del lanzador: `--user-data-dir="<perfil>" --no-first-run
  --disable-background-mode --enable-features=HighEfficiencyModeAvailable`.
  - La disponibilidad real de *Memory Saver* y de cada política depende de la
    versión de Supermium/Chromium; no se verifica abriendo el navegador.
- **uBlock Origin** (se busca recursivamente en `payloads\apps` archivos/carpetas
  cuyo nombre contenga `ublock`):
  - Carpeta desempaquetada con `manifest.json` o `.zip`/`.7z` con `manifest.json`:
    se prepara en `C:\RevivalTools\Browser\Extensions\uBlock-Origin` y se añade
    `--load-extension="..."` al lanzador. **La carga efectiva dentro del navegador
    no se puede confirmar sin abrirlo**; si la versión ignora el argumento, debe
    cargarse manualmente.
  - Sólo `.crx`: se copia a `C:\RevivalTools\Browser\Extensions\uBlock-Origin.crx`
    y se escribe `LEEME_uBlock_Origin.txt` con instrucciones manuales
    (`chrome://extensions`, modo desarrollador, arrastrar el CRX). **No se afirma
    que esté instalado ni se añade `--load-extension` para un CRX.**
  - Sólo `.xpi`: no aplica a Chromium.
  - Si no hay extensión en payloads, no se configura ni se simula su instalación.
- Accesos directos: `C:\RevivalTools\Browser\Accesos\Supermium (Perfil Revival).lnk`
  y `Supermium (Win7 Revival).lnk` en el Escritorio público, con el perfil y los
  argumentos anteriores.

**r3dfox (Gecko)** — alternativa cuando no hay Supermium:

- Perfil: `C:\RevivalTools\Browser\Perfiles\r3dfox\user.js` con
  `user_pref("browser.tabs.unloadOnLowMemory", true);` (descarga de pestañas
  inactivas de Gecko; *no es la misma función que Memory Saver de Chromium*).
- uBlock Origin: si hay un `.xpi` cuyo nombre contenga `ublock`, se copia como
  `extensions\uBlock0@raymondhill.net.xpi` dentro del perfil dedicado. La carga
  efectiva no se verifica hasta abrir el navegador.
- `BackgroundModeEnabled` es una política de Chromium; **no aplica a r3dfox** y no
  se escribe en su nombre. Un CRX no se instala automáticamente en Gecko.
- Accesos directos con `-profile "<perfil>"`.

**PWAs ligeras** — se generan al procesar el nivel 3 (y al instalar un navegador
con `-AppId`):

- `C:\RevivalTools\PWAs\WhatsApp Web.url`, `Office Online.url`, `Spotify.url`,
  `Discord Web.url` (URLs: `https://web.whatsapp.com/`, `https://www.office.com/`,
  `https://open.spotify.com/`, `https://discord.com/app`).
- `C:\Users\Public\Desktop\Win7 Revival - PWAs\` con `.lnk` de Chromium usando
  `--app="<url>" --user-data-dir="<perfil>" --no-first-run --disable-background-mode`
  (o `.lnk` de r3dfox con `-profile` y la URL). Si no hay navegador detectado, se
  copian los `.url` a esa carpeta. No son PWAs instalables con service worker
  propio: son accesos ligeros en ventana de aplicación.

## Nivel 4 — One-Core-API (experimental)

Sólo se procesa si `config\build.config.json` tiene
`"enableExperimentalOneCoreApi": true` **y** hay payload que encaje con
`One-Core-API-Pack.exe`, `One-Core-API*x64*.exe/.msi/.zip/.7z`, `OneCoreAPI*.exe`
(excluye x86/source/symbols/canary).

Antes de instalar o extraer nada:

1. Consulta los puntos de restauración existentes con `Get-ComputerRestorePoint`.
2. Intenta `Checkpoint-Computer -Description "Win7 Revival - antes de One-Core-API"
   -RestorePointType MODIFY_SETTINGS`; si falla, intenta
   `SystemRestore.CreateRestorePoint(...)` por WMI.
3. Verifica que aparezca un punto con `SequenceNumber` nuevo.
4. Si no se pudo crear **y verificar**, se aborta la rama sin instalar ni extraer
   el payload. En Windows 7 puede fallar si Protección del sistema está desactivada
   o si se aplica el límite de un punto por día.

Si el punto se crea y verifica:

- El paquete oficial `One-Core-API-Pack.exe` es un asistente interactivo; el
  catálogo no trae argumentos silenciosos inventados. Si se añaden `silentArgs`
  explícitos al catálogo, se ejecutan; si no:
  - En ejecución interactiva (por ejemplo Apply sin `-Quiet` o instalación desde
    la tienda), se abre el asistente visible y se espera a que el usuario lo
    complete.
  - Con `-Quiet` no se ejecuta a ciegas: se copia el instalador a
    `C:\RevivalTools\OneCoreAPI\OneCoreAPI_Installer.*` y se crea
    `Instalar_OneCoreAPI.cmd` como lanzador guiado, registrando que queda pendiente
    de intervención.
- Los archivos `.zip`/`.7z` se extraen con 7-Zip (el nivel 3 ya lo procesó antes)
  a `C:\RevivalTools\OneCoreAPI\Package` y se busca `One-Core-API*Pack*.exe`.

## SDIO — `payloads\SDIO`

- Copia completa (excepto `.gitkeep`/`Thumbs.db`) a `C:\RevivalTools\SDIO`,
  preservando la estructura relativa: ejecutable, `indexes\` y DriverPacks.
- El ejecutable se elige por patrones `SDIO*x64*.exe`, `SnappyDriverInstaller*x64*.exe`,
  `*SDIO*64*.exe`, `SDIO*.exe`, `SnappyDriverInstaller*.exe`, `*SDIO*.exe`
  (excluye `*uninstall*`, `*setup*`, `*installer*`). **Se valida la cabecera PE**
  (máquina `0x8664`) antes de aceptarlo; los binarios x86 o desconocidos se
  rechazan y se registran.
- Si no hay carpeta o no hay ejecutable x64 válido: no se copia nada, no se
  descarga nada, se avisa y el script termina con código **10**; Apply lo trata
  como payload opcional omitido y continúa.
- Con `-Launch` (o respondiendo Sí a la oferta interactiva) se abre SDIO para
  escanear GPU/Audio/Chipset/Wi-Fi/Chromebook. Algunos drivers pueden requerir
  conexión o instalación manual.

## Seguridad: cero descargas no verificadas

- Ningún script instala Simplewall, 0patch Agent ni otro binario "a ciegas": si no
  hay payload local, se avisa y se indica el enlace oficial para descarga manual.
- Simplewall sólo se instala en silencio si `enableSimplewall=true`, hay payload y
  el catálogo define argumentos conocidos (`/S`, NSIS). Sus filtros de controlador
  no se activan automáticamente.
- 0patch Agent nunca se instala en silencio: con payload se copia a
  `C:\RevivalTools\Security\0patch\0patch_Agent_Installer.*` y se crea
  `C:\RevivalTools\Security\Instalar_0patch_Agent.cmd`, que abre el asistente
  interactivo. No se verifica la firma del binario aportado.
- `Invoke-RevivalDownload` sólo acepta HTTPS con `sha256` de 64 hexadecimales
  válidos y comprueba la huella antes de mover el archivo. El catálogo actual no
  ofrece hashes, por lo que no se inicia ninguna descarga.
- No se incluyen binarios reales en este repositorio: la instalación real en
  Windows 7 no está verificada por estos scripts; sólo se probó sintaxis/parseo,
  helpers puros y simulaciones `-DryRun` en el host de desarrollo.
