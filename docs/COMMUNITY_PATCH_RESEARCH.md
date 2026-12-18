# Investigación de parches comunitarios para Windows 7 x64

> **Ámbito:** Win7-x64-Revival-Builder · **Fecha de consulta:** 18-12-2026 (America/Managua) · **Moneda:** Windows 7 SP1 x64 / Server 2008 R2 SP1 x64.
>
> Este documento es investigación documental, no una garantía de funcionamiento. Separa deliberadamente **hechos verificados** (con la URL y la fecha de consulta), **recomendaciones** y **riesgos**. Todo lo que no se pudo comprobar se marca como **[NO VERIFICADO]** y no debe presentarse como soportado.

## Cómo leer este documento

| Etiqueta | Significado |
|---|---|
| **Hecho verificado** | Dato leído directamente en la fuente oficial o en el release oficial durante la consulta del 18-12-2026. |
| **Recomendación** | Decisión de ingeniería propuesta por este proyecto; no es una afirmación de la fuente. |
| **Riesgo** | Posible efecto adverso documentado o deducido del mecanismo; exige prueba y copia de seguridad. |
| **NO VERIFICADO** | No se encontró respaldo en la documentación oficial consultada. No usarlo como si existiera. |

Las URLs se citan como enlaces Markdown; la lista consolidada está al final. La ausencia de una versión más reciente en la página oficial no demuestra que no exista: significa que **no se pudo verificar** el 18-12-2026.

## Resumen ejecutivo

- **Simplix UpdatePack7R2 26.1.15** es la versión que mostraba la web oficial el 18-12-2026. Sirve para integrar actualizaciones en `install.wim` o aplicarlas al sistema. Los flags de integración verificados son `/WimFile=`, `/Index=`, `/Index=*`, `/Boot=`, `/Optimize`, `/Optimize=esd` y `/NoUSB`. **`/NoEdge` no aparece en la documentación oficial: no está verificado y no debe usarse.** El enlace oficial de descarga es un pequeño descargador (`UpdatePack7R2 Downloader 1.5`), no el paquete completo; el tamaño/hash del paquete final no se verificaron.
- **0patch** mantiene microparches para Windows 7 SP1 x64. El plan **Free no cubre los parches legacy post-EOS**: solo ofrece parches 0day seleccionados, hasta 10 equipos y uso personal/educativo sin ánimo de lucro. La propia FAQ dice que no es adecuado para mantener Windows 7 seguro sin actualizaciones de Microsoft. Los parches post-EOS requieren **Professional/Enterprise** y un sistema con la línea base oficial actualizada (IE11 + rollups).
- **Legacy Update 1.14.1** funciona en Windows 7 SP1 y restaura el acceso a Windows Update, pero **no crea parches nuevos**: hace de proxy a los servidores de Microsoft. Su uso es opcional y depende de un servicio comunitario con certificados críticos que expiran en junio de 2027.
- **Hotfixes históricos:** KB2990941 + KB3087873 (NVMe), KB2732471-v2 (fiabilidad eMMC/SD), KB982018 (512e). **4Kn no es compatible con Windows 7** (sí desde Windows 8/Server 2012). No hay un hotfix universal de S3 ni de USB 3; GDI/DWM y sueño se cubren con rollups, no con parches sueltos.
- **Comunidad:** el sucesor de xHCI98 es **rdc-usb-windows v0.1.8.0 (16-12-2026)**, con drivers x64 **test-signed** (exige modo test-signing). OFA NVMe 1.5 (2016) es antiguo y su SVN original ya no resuelve; el espejo en GitHub es solo de consulta. **UefiSeven 1.30** es un shim Int10h para UEFI Clase 3, no un CSM completo. El parche ACPI de Rireki sustituye `acpi.sys` por un binario modificado sin trazabilidad criptográfica: no se recomienda por defecto.
- **Chromebooks:** MrChromebox y Chrultrabook declaran que **Windows 7 no está soportado**; CoolStar solo da soporte a Win8.1 o superior. La estrategia de drivers de dos capas se desarrolla en [DRIVER_COMPATIBILITY.md](DRIVER_COMPATIBILITY.md).

---

## 1. Simplix UpdatePack7R2

### 1.1 Ficha verificada

| Dato | Valor verificado (18-12-2026) |
|---|---|
| Fuente principal | Página oficial de Simplix: <https://blog.simplix.info/update7/> |
| Versión que muestra la página | **26.1.15**; la página la anuncia como «Версия 26.1.15» y explica que añade KB5073695-x64 con telemetría y comprobación de procesadores desactivadas (sustituye a KB5071501-x64). |
| Enlace oficial de descarga | <https://update7.simplix.info/UpdatePack7R2.exe> → redirige (HTTP 302) a <https://update7.simplix.info/UpdatePack7R2+.exe>. |
| Binario del enlace | 1.063.984 bytes; `Last-Modified: 2024-03-23`; metadatos leídos sin ejecutarlo: `FileVersion 1.5.0.0`, `FileDescription "UpdatePack7R2 1.5"`, `ProductName "UpdatePack7R2 Downloader 1.5"`. **Es un descargador**, no se verificó el paquete completo ni su SHA-256. |
| Sistemas objetivo | Windows 7 SP1 x86/x64 y Server 2008 R2 SP1 x64, cualquier edición, arquitectura e idioma (según la página). |
| Requisitos de la página | ≥ 10 GB libres en disco y, preferiblemente, ≥ 1 GB de RAM libre. |
| Registro de la instalación en sistema vivo | `%WinDir%\UpdatePack7.log`. |
| Efecto en la imagen | Aumenta el tamaño del WIM; las actualizaciones integradas se pueden desinstalar después de instalar el sistema. |

**Uso general (hecho verificado):** el paquete sirve tanto para integrar actualizaciones en distribuciones sin conexión como para aplicarlas a un Windows 7 ya instalado. Se puede arrastrar un ISO limpio sobre `UpdatePack7R2.exe` para obtener un ISO actualizado; la página no publica el SHA-256 del paquete.

**Descarga offline:** el enlace oficial es un descargador; para construir un medio offline hay que obtener primero el paquete completo que descargue y **verificarlo/archivarlo**. No se pudo verificar el tamaño ni el hash del paquete completo. **[NO VERIFICADO]** cualquier hash de UpdatePack7R2 que circule sin fuente oficial.

### 1.2 Flags: qué hace cada uno y cuáles están verificados

Todos los flags de esta tabla, salvo los marcados como no verificados, aparecen en la página oficial consultada.

| Flag | Semántica oficial (hecho verificado) | Recomendación / riesgo |
|---|---|---|
| `/WimFile=<ruta absoluta>` | Ruta del archivo WIM a integrar. Debe ser una ruta absoluta. | **Usar.** Verificar antes con `Dism /Get-WimInfo /WimFile:...`. No usar rutas relativas. |
| `/Index=<n>` | Índice de la edición dentro del WIM; hay que repetir la integración para cada índice. | **Usar** tras consultar los índices con DISM. |
| `/Index=*` | Integra secuencialmente todos los índices del WIM. | **Recomendado** si se quiere conservar un WIM multi-edición; probar el resultado. |
| `/Optimize` | Optimiza el tamaño del WIM después de integrar. | **Opcional recomendado.** Puede tardar; no interrumpir. |
| `/Optimize=esd` | Convierte el WIM a ESD tras la integración. | **Riesgo:** el formato ESD es propio de imágenes de Windows 8+; no se verificó que el setup de Windows 7 consuma un `install.esd`. No usar en el ISO de instalación sin probar el arranque; preferir `/Optimize`. |
| `/Boot=<ruta>` | Indica la ubicación de `boot.wim` para integrar soporte NVMe y USB3. | **Usar solo si se integra también el entorno de arranque.** La propia página indica que, al actualizar `boot.wim`, hay que copiar los archivos nuevos de `sources` según la instrucción de KB2990941. No se publica una línea de ejemplo con `/Boot=`; no inventar la sintaxis exacta sin probarla. |
| `/NoUSB` | Cancela la integración del driver USB3 universal de `daniel_k` (la página enlaza el hilo de MDL). | **Usar solo si hay conflicto con USB3** o se prefiere driver de fabricante. Riesgo inverso: si se cancela y la placa solo tiene USB3, el teclado/ratón pueden no funcionar en la instalación. Tener USB2/PS2 de respaldo. |
| `/S` | Instalación totalmente silenciosa, sin ventanas ni mensajes. Distingue mayúsculas/minúsculas. | **Úsese solo en sistema vivo**, no para integración. Ejemplo oficial: `UpdatePack7R2.exe /S`. |
| `/Silent` | Instalación pasiva: muestra progreso, pero es automática. | Alternativa a `/S` para sistema vivo. |
| `/Reboot` | Reinicia automáticamente si es necesario. | Solo con control del equipo; puede haber varias reiniciaciones. |
| `/Temp=<ruta>` | Directorio de trabajo temporal; debe existir. | Opcional, útil si el disco temporal está limitado. |
| `/NoSpace` | Omite la comprobación de espacio libre. | **No recomendado** por la propia documentación; riesgo de imagen corrupta o disco lleno. |
| `/FixOn` / `/FixOff` | Activa o desactiva la mitigación Meltdown/Spectre. Sin flag: desactivada en Win7, activada en Win2008R2. | Decisión de seguridad/rendimiento; documentar la elegida. No asumir que el valor por defecto es el mismo en cliente y servidor. |
| **`/NoEdge`** | **NO aparece en la página oficial consultada (0 coincidencias el 18-12-2026).** | **[NO VERIFICADO] No usar.** No hay evidencia de que el instalador lo reconozca. Además, `/NoUSB` no es un sinónimo: desactiva el driver USB3, no Edge. |
| `/IE11` | Antiguo flag de integración de Internet Explorer 11; la página actual ya no lo lista y el changelog 20.11.11 dice que se eliminó la compatibilidad con IE8–10 y la clave `/IE11`. | **Obsoleto.** La página actual indica que IE11 (KB2841134) se añade por sí solo. |
| `/NVMe` | No figura en la página oficial actual; sí aparece en espejos/foros de versiones antiguas. | **[NO VERIFICADO]** en 26.1.15. La vía documentada actualmente es `/Boot=` para `boot.wim`; no pasar `/NVMe` a ciegas. |

**Conclusión sobre `/NoEdge`:** no se encontró en la documentación oficial, en el historial de cambios visible ni en espejos independientes consultados. Se documenta aquí porque la especificación lo menciona, pero **no debe añadirse a los scripts como si estuviera soportado**. Si se necesita evitar componentes no deseados, la vía verificable es revisar la lista de «Обновления, нежелательные» (actualizaciones indeseadas) de la página oficial; no existe un flag oficial `/NoEdge` que este proyecto pueda recomendar.

### 1.3 Actualizaciones incluidas (según la tabla «Содержимое»)

La página oficial publica una tabla de KB por arquitectura y sistema. Muestra representativa verificada el 18-12-2026 (la lista completa y cambiante está en la fuente):

| Grupo | KB de ejemplo que aparecen en la página oficial |
|---|---|
| Base, servicing y conveniencia | KB2533552, KB2685811, KB2685813, KB3125574 (v4), KB3138612, KB3179573, KB4019990 |
| Plataforma / Internet Explorer | KB2670838, KB2729094, KB2841134 (Internet Explorer 11) y una clave de registro en lugar de MRT (KB890830) |
| SHA-2 y pila de servicio | KB4474419 (v3), KB4490628 |
| Actualizaciones posteriores al fin de soporte (x64) | KB5066150, KB5071810, KB5073695 (añadida en 26.1.15) |
| Actualizaciones posteriores al fin de soporte (solo x86 en la tabla) | KB5039339, KB5044011, KB5044356 |

Notas verificadas de la página:

- Se añade Internet Explorer 11 (KB2841134) y un ajuste de registro en lugar de MRT.
- El changelog indica que varias actualizaciones recientes se añaden «con desactivación de la telemetría y de la comprobación de procesadores» (por ejemplo KB5073695 en 26.1.15; KB5071501 en 25.12.10). Son paquetes recompilados/ajustados por Simplix, no necesariamente idénticos al paquete original de Microsoft.
- La página también indica que las actualizaciones ESU para Windows Embedded 7 y Server 2008 R2 son compatibles con los sistemas cliente, y que Windows Update puede ofrecer actualizaciones antiguas tras el fin de soporte.
- Las siguientes actualizaciones están **excluidas** por la página por considerarse indeseadas: KB971033 (activación), KB2952664, KB2977759, KB3021917, KB3035583 («Obtener Windows 10»), KB3068708, KB3075249, KB3080149, KB3081954, KB3123862, KB3139923, KB3150513, KB3161608, KB3163589, KB3172605, KB3173040, KB4493132 y KB4524752 (avisos de fin de soporte).
- El **changelog** documenta que en 20.11.11 se eliminó la compatibilidad con IE8–10 y el flag `/IE11`; en 24.7.10 se actualizó el driver USB3 universal. La página enlaza a UefiSeven para equipos UEFI nuevos.

### 1.4 Receta offline recomendada

**Recomendación (no ejecutada en esta investigación):**

1. Trabajar sobre una copia del ISO/WIM original; conservar el original y su hash. Montar o extraer `install.wim` y `boot.wim` en una ruta local con espacio suficiente (≥ 10 GB libres según la página).
2. Consultar los índices reales:
   ```bat
   Dism /Get-WimInfo /WimFile:D:\work\install.wim
   ```
3. Integrar en un índice concreto (ejemplo publicado por Simplix, con ruta absoluta):
   ```bat
   UpdatePack7R2.exe /WimFile=D:\work\install.wim /Index=1 /Optimize
   ```
   O en todos los índices:
   ```bat
   UpdatePack7R2.exe /WimFile=D:\work\install.wim /Index=* /Optimize
   ```
4. Para `boot.wim`, usar la integración con `/Boot=` y copiar después los archivos actualizados de `sources` al ISO siguiendo la instrucción de KB2990941 (así lo exige la página oficial). No se verificó una línea de comandos concreta con `/Boot=`.
5. **No pasar `/NoEdge`.** No usar `/NoSpace`. Usar `/NoUSB` solo si se necesita y se dispone de entrada USB2/PS2 de respaldo.
6. Montar el WIM resultante con DISM, comprobar que sigue siendo válido y que las ediciones esperadas están presentes; crear el ISO con una herramienta de arranque admitida; probar instalación limpia en VM (BIOS y UEFI) antes de hardware real.
7. Documentar versión del pack, fecha, hash del paquete completo, flags usados y resultado. El log de sistema vivo es `%WinDir%\UpdatePack7.log`.

### 1.5 Advertencias y riesgos

- **Riesgo de procedencia:** es un proyecto de terceros que redistribuye y modifica paquetes de Microsoft. No es una actualización oficial ni está respaldado por Microsoft. Verificar la firma del ejecutable descargado y conservar copia del paquete; no ejecutar descargas de espejos no oficiales.
- **Riesgo de línea base:** al instalar actualizaciones ESU/Embedded posteriores a 2023 en Windows 7 cliente, los módulos del sistema pueden no coincidir con los que 0patch tiene portados. Si se va a usar 0patch, seguir la línea base documentada por 0patch y probar la combinación; no asumir que «UpdatePack más reciente» equivale a «línea base soportada por 0patch».
- **Riesgo de imagen:** integrar en un WIM dividido, ESD o corrupto puede fallar; `/Optimize=esd` no está verificado para el setup de Win7. No interrumpir la integración. No usar `/NoSpace`.
- **Riesgo de drivers USB3:** el driver universal de `daniel_k` es de terceros y puede causar problemas en algunas placas (foros de espejos mencionan pantallazos azules; la página oficial solo dice que `/NoUSB` cancela su integración). Tener entrada alternativa y probar en hardware real.
- **Riesgo de antivirus:** la página recomienda retirar de la memoria (descargar) el monitor antivirus residente durante la aplicación; eso no significa desactivar protecciones sin aislamiento. Hacerlo en VM/equipo de pruebas sin datos.
- **Riesgo de activación/licencias:** el paquete no legaliza Windows; se sigue necesitando una licencia válida. Algunas actualizaciones de activación fueron excluidas por Simplix.
- **Riesgo de espacio/tiempo:** la instalación en sistema vivo es por etapas con reinicios; no hacerla en un equipo de producción sin ventana de mantenimiento y respaldo.

---

## 2. 0patch: microparches para Windows 7 x64

### 2.1 Hechos verificados

| Dato | Valor verificado (18-12-2026) |
|---|---|
| Sitio y precios | <https://0patch.com/pricing> |
| Soporte de sistema | Windows 7 SP1, 32 y 64 bits, **actualizado al menos hasta enero de 2020** (artículo de soporte actualizado el 17-10-2025). |
| Planes | **Free:** 0 €, hasta 10 equipos, uso personal, no lucrativo o educativo, solo parches 0day seleccionados. **Professional:** 24,95 € + impuestos por equipo y año, todos los parches; prueba gratuita disponible. **Enterprise:** 34,95 € + impuestos por equipo y año, gestión centralizada. |
| Cobertura | La página de precios incluye el bloque «Windows 7 post-EOS and post-ESU patches» para equipos sin ESU o con cualquier año completo de ESU. |
| Vigencia prevista | 0patch declara que planea mantener microparches para Windows 7/Server 2008 R2 **hasta enero de 2028**, y que lo ampliará mientras haya demanda (artículo actualizado el 17-04-2026). |
| Requisito para parches post-EOS | IE11 completamente actualizado; todas las actualizaciones oficiales hasta la línea base aplicable; cuenta 0patch Central; agente instalado y registrado; licencias PRO/Enterprise suficientes; conexión periódica al servidor. |
| Líneas base que enumera 0patch | Sin ESU: rollup de enero de 2020, KB4534310. ESU año 1: KB4598288 (enero de 2021). ESU años 1–2: KB5009610 (enero de 2022). ESU años 1–3: KB5022338 (enero de 2023). |
| Agente observado | El enlace oficial <https://dist.0patch.com/download/latestagent> responde HTTP 200 con `Content-Disposition: attachment; filename=0patchInstaller_22.11.11.10550.msi` (3.319.808 bytes). El nombre/versión puede cambiar en el canal «latest». |
| Instalación silenciosa | Ejemplo oficial: `msiexec /q /i 0patchInstaller.msi` (con argumentos opcionales `AccountKey=…`, `TargetDir=…`, proxy, etc.). El auto-registro con `AccountKey` corresponde a cuentas Enterprise; si no, registrar el agente en la consola con las credenciales de la cuenta. |

### 2.2 Qué incluye realmente el plan gratuito

La FAQ oficial «[Is 0patch FREE right for me?](https://support.0patch.com/hc/en-us/articles/360018692234-Is-0patch-FREE-right-for-me)» (actualizada el 06-06-2025) dice, en sustancia:

- 0patch FREE incluye **solo parches «0day»**, es decir, vulnerabilidades que el fabricante original todavía no ha corregido. Cuando el fabricante publica su arreglo, el parche deja de estar incluido en FREE.
- **No incluye** los parches legacy (fin de soporte) que 0patch emite para productos con soporte de seguridad adoptado; por tanto **no es adecuado para mantener Windows 7 seguro sin las actualizaciones de Microsoft**.
- Se permite en pruebas (máximo 60 días en entorno corporativo), uso personal no comercial y uso educativo sin ánimo de lucro, con un máximo de 10 dispositivos.

**Conclusión:** para Windows 7 x64 post-EOS, el plan Free **no** es una solución de parcheo continuado. Para recibir los micropatches de seguridad de Windows 7 hay que contratar Professional o Enterprise. La gratuidad de 0patch no debe presentarse al usuario como «Windows 7 parcheado gratis».

### 2.3 Cómo funciona y qué no cubre

**Hecho verificado:** 0patch aplica microparches en memoria sobre módulos ejecutables concretos (EXE/DLL), identificados por su hash criptográfico; no reemplaza los archivos del sistema como un rollup. Por eso exige líneas base muy concretas y le afectan los parches que cambian versiones de módulos (incluidos packs comunitarios que modifican archivos). El agente se registra en 0patch Central y sincroniza periódicamente para recibir nuevos microparches.

**Límites y riesgos:**

- No es un antimalware, un firewall ni un sustituto de actualizaciones de drivers o de firmware. Un fallo en un componente no adoptado por 0patch puede quedar sin cubrir.
- Requiere conexión periódica al servidor; en equipos aislados hay que planificar cómo se sincroniza el agente.
- El «hasta enero de 2028» es un plan declarado, no una garantía contractual perpetua; puede cambiar.
- Los precios y el nombre del archivo del agente pueden cambiar; el catálogo los registra como referencia del 18-12-2026.
- **[NO VERIFICADO]** el comportamiento exacto al combinar 0patch con UpdatePack7R2 26.1.15 u otros packs que modifican binarios. La documentación de 0patch enumera líneas base oficiales; si se usa un pack comunitario, hay que probar qué micropatches se aplican realmente en la consola.

### 2.4 Recomendación

1. Si el equipo debe seguir conectado a Internet con Windows 7, presupuestar **0patch Professional** por equipo/año; instalar el agente desde el MSI oficial, registrarlo y comprobar en la consola que los parches aparecen como aplicados.
2. Antes de instalar 0patch, dejar el sistema en una línea base reconocida (IE11 + rollup oficial que corresponda a su historial ESU). No mezclar a ciegas con actualizaciones ESU de 2024–2026 ni con parches ACPI no oficiales.
3. No usar el plan Free como justificación de seguridad para Windows 7; sirve como capa adicional temporal para 0day mientras el fabricante original aún no ha publicado el arreglo.
4. Aun con 0patch, tratar Windows 7 como sistema sin soporte: navegación con Supermium/r3dfox, firewall de salida (simplewall), copias de seguridad y principio de mínimo privilegio. Considerar migrar a un sistema soportado donde sea viable.

---

## 3. Legacy Update

### 3.1 Hechos verificados

| Dato | Valor verificado (18-12-2026) |
|---|---|
| Sitio | <https://legacyupdate.net/> |
| Versión visible en la portada | Legacy Update **1.14.1**; el enlace de instalación de la portada apunta a `LegacyUpdate-1.14.1.exe` en `content.legacyupdate.net`. |
| Qué es | Servicio comunitario, gratuito y no afiliado a Microsoft, que repara el acceso a Windows Update y a Internet para versiones antiguas de Windows. Hace de proxy al servicio oficial de Windows Update y restaura la web clásica de actualizaciones. |
| Compatibilidad con Windows 7 | Windows 7, Embedded 7, Thin PC, Server 2008 R2 y Home Server 2011, cualquier edición, **con SP1 y un conjunto de actualizaciones requeridas**; Legacy Update las instala si faltan. |
| Tiempo de primera búsqueda | La ayuda oficial avisa de **30–60 minutos** para la primera comprobación en Vista/7/8/8.1. |
| Problemas conocidos | Tener Office 2010 instalado puede hacer que la búsqueda nunca termine (hay un workaround comunitario). Los archivos de sistema modificados o servicios alterados pueden causar problemas; las actualizaciones pueden revertir archivos modificados. |
| Noticia 1.14 (11-10-2026) | La versión 1.14 amplía el proxy de Legacy Update para Windows 7 y posteriores; los certificados críticos para Windows Update en estas versiones **expiran en junio de 2027** y no hay solución oficial de Microsoft. |
| Fuente del proyecto | El código está en <https://github.com/LegacyUpdate/LegacyUpdate>. |

### 3.2 Qué no es

- **No es una fuente de parches nuevos.** Al hacer proxy a los servidores de Microsoft, solo puede ofrecer lo que Microsoft siga sirviendo para Windows 7. No sustituye a 0patch ni a ESU, ni convierte en soportado un Windows 7 sin soporte.
- **No es offline.** Requiere conexión a Internet y depende de un servicio comunitario y de certificados con vencimiento en junio de 2027.
- **[NO VERIFICADO]** que resuelva todos los errores de Windows Update en sistemas con packs comunitarios que modifican archivos; la propia documentación advierte de que los archivos modificados pueden revertirse.

### 3.3 Recomendación y riesgos

- **Recomendación:** usar UpdatePack7R2 offline como vía principal para dejar el sistema actualizado; plantear Legacy Update solo como herramienta opcional para recuperar Windows Update o instalar actualizaciones opcionales que falten en una instalación limpia. No incluirlo como dependencia obligatoria del build.
- **Riesgo:** servicio de terceros que modifica la configuración de Windows Update; hacer copia/instantánea antes. El vencimiento de certificados en junio de 2027 puede romper el acceso; no planificar a largo plazo sobre él.
- Si se usa, documentar la versión (1.14.1), la fecha y el resultado; no desatender la primera búsqueda de 30–60 minutos ni interrumpirla.

---

## 4. Hotfixes históricos fuera de los rollups

Windows 7 recibió hotfixes puntuales que no siempre estuvieron en Windows Update. Muchos acabaron incorporados a rollups mensuales o a las actualizaciones ESU. La siguiente tabla separa los que siguen siendo relevantes para hardware moderno de los que ya están absorbidos.

| Tema | Hotfix / KB | Qué resuelve (verificado) | Estado y recomendación |
|---|---|---|---|
| **NVMe** | **KB2990941** + **KB3087873** | KB2990941 añade soporte nativo de NVMe a Windows 7 SP1/Server 2008 R2 SP1; tras instalarlo puede aparecer `0x0000007E`, que corrige KB3087873. Para arrancar desde NVMe hay que integrar ambos en `boot.wim` e `install.wim`, usar UEFI + GPT y que el firmware permita arrancar desde NVMe. | **Relevante.** Es la vía oficial principal para NVMe en Win7. Probar en VM/hardware; no instalar solo KB2990941. La página de Simplix menciona KB2990941/KB3087873 y la integración en `boot.wim` vía `/Boot=`. |
| **eMMC / tarjetas SD** | **KB2732471-v2** (x64: `Windows6.1-KB2732471-v2-x64.msu`) | Actualización de fiabilidad para tarjetas SD y eMMC en Windows 7 x64; documentación de BSP de Kontron/Congatec la incluye antes del driver de I/O para evitar corrupción de datos. | **Relevante solo si se usa eMMC/SD.** No es un driver genérico de controladora eMMC: los release notes de Intel para Braswell Win7 indican que el driver eMMC no se expone públicamente. No asumir que instalar KB2732471-v2 hará aparecer un eMMC no detectado. La página corta `support.microsoft.com/help/2732471` devolvió 404 el 18-12-2026; el KB se verificó por documentación de BSP de terceros. |
| **Discos de formato avanzado 512e** | **KB982018**; SP1 lo incluye | Mejora la compatibilidad de Windows 7/Server 2008 R2 con discos Advanced Format (sector físico 4 KB, lógico 512 bytes). | **Ya cubierto por SP1/rollups.** Verificar el tipo de disco con `fsutil fsinfo ntfsinfo X:` (bytes por sector y por sector físico). No confundir 512e con 4Kn. |
| **4Kn y > 2 TB** | Sin hotfix oficial para 4Kn en Win7 | La política de Microsoft dice que **4Kn (sector lógico 4 KB y físico 4 KB) solo es compatible desde Windows 8/Server 2012**. Windows 7 SP1 admite 512e con KB982018/SP1. Los volúmenes de datos GPT pueden superar 2 TB si el sector lógico es de 512 bytes; un arranque MBR está limitado a 2 TiB y un arranque desde > 2 TB exige UEFI + GPT y controladora/firmware compatibles. | **No hay parche universal.** Comprar/probar discos 512e para Win7; no usar 4Kn como disco de sistema. No se localizó ningún hotfix oficial de Microsoft que añada 4Kn a Windows 7. |
| **S3 (suspender a RAM) y hibernación** | Lista histórica de Microsoft Learn (p. ej. KB2410477, KB2122063, KB2621491, KB2495523, KB2541014) | KB2410477: bloqueo al entrar/salir de S3; KB2122063: audio colgado tras S3; KB2621491: hub USB que deja de funcionar si se pulsa el ratón al entrar en suspensión; KB2495523/KB2541014: hibernación/volcado de memoria tras SP1 con miniport SCSI. | **Históricos y absorbidos por rollups.** No hay un hotfix único que haga fiable S3 en hardware moderno no soportado. Si S3 falla, revisar firmware (`powercfg /a`), driver de GPU/almacenamiento/red y configuración de energía; no añadir KB antiguos a un sistema ya actualizado. |
| **GDI / DWM** | Correcciones de Microsoft posteriores a SP1 (p. ej. fuga de memoria en `dwm.exe` y bloqueo con superficies de interoperabilidad D3D/GDI en varios monitores, artículo de soporte de 2020) | Son correcciones de errores entregadas como actualizaciones de Windows; las de 2020 se publicaron durante la etapa ESU. | **Ya cubiertas por rollups/ESU; no instalar DLL sueltas.** No se verificó que el paquete 26.1.15 incluya cada corrección GDI/DWM concreta; su lista pública no llega a ese detalle. Si hay un fallo gráfico, la causa habitual es el driver de GPU, no un parche GDI aislado. |
| **USB 3 / xHCI** | Sin pila xHCI genérica «in-box» en Windows 7 | Windows 7 no incluye una pila USB 3 propia; los equipos con xHCI dependen de firmware de arranque con soporte de teclado USB y de drivers del fabricante. Simplix integra por defecto el driver USB3 universal de `daniel_k` (se puede cancelar con `/NoUSB`). | **Usar primero driver firmado del fabricante** (Intel/Renesas/ASMedia/Etron/Fresco/VIA según placa). Los drivers comunitarios (rdc-usb-windows/xhci98) son alternativa experimental y test-signed en x64. Tener siempre un puerto USB2 o PS/2 de respaldo. |
| **Prerrequisitos de apps** | KB2533623, KB2670838 | VxKex NEXT recomienda SP1, KB2533623 (DllDirectories) y KB2670838 (Platform Update) para muchas aplicaciones modernas. | UpdatePack7R2 26.1.15 lista KB2670838 y KB3125574, pero **no** lista KB2533623 (0 coincidencias en la página oficial el 18-12-2026). Comprobar el estado real de ese requisito si una app falla. |

**Recomendación general:** no convertir el sistema en una colección de hotfixes sueltos. Partir de Windows 7 SP1 + UpdatePack7R2 26.1.15 (probado) y añadir solo los hotfixes de almacenamiento que el hardware concreto necesite. Cada KB extra debe justificarse por un hardware/síntoma concreto y probarse en VM.

---

## 5. Repositorios y comunidades

### 5.1 xHCI / USB 3: rdc-usb-windows (sucesor de xHCI98) y xHCI98

| Proyecto | Estado verificado el 18-12-2026 | Riesgos / uso |
|---|---|---|
| [Retro-Driver-Consortium/rdc-usb-windows](https://github.com/Retro-Driver-Consortium/rdc-usb-windows) | **v0.1.8.0, publicado el 16-12-2026**; GPL-2.0; el README se presenta como sucesor de xHCI98 y WINUSB. Da drivers de controladora USB para Win95–7 y Thunderbolt 3/USB4 para Win8–10. En 7 SP1 x64 usa `rdcuxhci.sys` y `rdcucm.sys`. | **x64 test-signed:** exige `bcdedit /set testsigning on` y reinicio (o F8 en cada arranque); el propio README lo indica. Pensado para arranque legacy/CSM; no es para UEFI puro. Proyecto con asistencia de IA y mantenido por una sola persona; probar en hardware concreto. |
| [yeokm1/xhci98](https://github.com/yeokm1/xhci98) | **v3.6.0.0, publicado el 20-11-2026**; GPL-2.0-or-later. Su README indica que el sucesor es rdc-usb-windows. Soporta Win7 x86/x64; en x64 los drivers son test-signed. | Predecesor; a efectos de nuevas integraciones, preferir rdc-usb-windows. No usar ambos a la vez. El README documenta limitaciones (p. ej. Code 52 si se desactiva test-signing). |
| `daniel_k` universal USB3 (integrado por Simplix) | Enlazado desde la página oficial de Simplix; se integra por defecto en el ISO al usar UpdatePack7R2 y se cancela con `/NoUSB`. | Terceros; puede causar conflictos en algunas placas según experiencias de foros. No es una pila oficial de Microsoft. |

**Idea clave:** Windows 7 no trae xHCI genérico. En un equipo con puertos solo USB3, la instalación puede quedar sin teclado/ratón si el firmware no emula USB en modo legacy. La estrategia segura es usar drivers firmados por el fabricante para el hardware concreto cuando existan; reservar rdc/xhci98 para equipos donde no haya alternativa y asumir el modo test-signing y la falta de garantía.

### 5.2 NVMe: OpenFabrics Alliance (OFA) y Microsoft

- **Hecho verificado:** OFA anunció la versión **1.5 de su driver NVMe para Windows el 9 de diciembre de 2016**, con soporte de 32 y 64 bits; el anuncio enlaza el repositorio SVN `https://svn.openfabrics.org/svnrepo/nvmewin/releases/revision_1.5`. El 18-12-2026 ese host **no resuelve por DNS**, por lo que el enlace original no es descargable.
- **Espejo de código:** [gigaherz/nvmewin](https://github.com/gigaherz/nvmewin) se describe como espejo del repositorio OFA; su último push visible es del 11-07-2017. Es fuente de consulta/compilación, no un binario firmado listo para producción.
- **Alternativa oficial actual:** KB2990941 + KB3087873 (ver sección 4); la página de NVM Express para Windows remite a KB2990941 para Windows 7. Para arrancar desde NVMe, el firmware debe aportar el módulo EFI de NVMe y el arranque debe ser UEFI + GPT; en modo legacy/MBR el disco NVMe no es arrancable en la práctica (hilo de Win-Raid).
- **Drivers de fabricante:** Win-Raid menciona un driver NVMe Phison 1.5.0.0 WHQL para Win7 como opción si el firmware/placa es compatible. **[NO VERIFICADO]** su disponibilidad, firma ni funcionamiento en este proyecto; no incluirlo en el catálogo sin descarga y comprobación propias. La regla es: usar el driver WHQL del fabricante del controlador si existe y está disponible; si no, los hotfixes de Microsoft.

### 5.3 UefiSeven

- **Hecho verificado:** [manatails/uefiseven](https://github.com/manatails/uefiseven), última release **1.30 (04-10-2021)**. Es un módulo EFI que instala un manejador mínimo de `Int10h` antes de que arranque Windows 7, para sistemas **UEFI Clase 3** sin soporte legacy; también incluye un hack para salida de pantalla en hardware que no soporta nativamente 1024×768. Sin él, Win7 puede congelarse en «Starting Windows» o fallar con `0xc000000d`.
- **Instalación (según README):** renombrar `bootx64.efi` del USB a `bootx64.original.efi` y copiar el `bootx64.efi` de UefiSeven; tras la primera fase, renombrar `bootmgfw.efi` del disco y copiar UefiSeven como `bootmgfw.efi` usando shell EFI. Configuración opcional vía `UefiSeven.ini`.
- **Riesgos/límites:** no es un CSM completo ni aporta drivers de GPU, almacenamiento, audio o red; solo cubre la inicialización gráfica basada en Int10h. Es un binario de arranque de terceros: Secure Boot debe estar desactivado y no hay firma Microsoft. Una actualización del boot manager puede reemplazar `bootmgfw.efi` y obligar a reaplicarlo. No se verificó su funcionamiento en Chromebooks con firmware MrChromebox; no asumirlo.
- **Recomendación:** solo para equipos UEFI Clase 3 con GPU que tenga soporte UEFI GOP y driver WDDM para Win7, como solución experimental con copia de la ESP y del firmware. Si la placa ofrece CSM/Legacy, usarlo en su lugar. No es la solución para Chromebooks (ver DRIVER_COMPATIBILITY.md).

### 5.4 ACPI: Rireki/Win7_ACPI_Patch

- **Hecho verificado:** [Rireki/Win7_ACPI_Patch](https://github.com/Rireki/Win7_ACPI_Patch), release **v1.0.0 (17-01-2023)**, 26 estrellas, sin licencia declarada. Es un conjunto de scripts batch para montar `install.wim` y sustituir su `acpi.sys` por un `acpi.sys` modificado de Windows 7 x64 «hecho por gente de un foro» para evitar el error `0x000000A5` («The BIOS in This System is Not Fully ACPI Compliant») en equipos muy modernos.
- **Riesgos:** el README exige ejecutar todo como administrador y **desactivar Windows Defender**; el binario modificado no va acompañado de código fuente, diff reproducible ni firma Microsoft; procede de un foro no identificado. Sustituir un componente crítico del kernel puede romper actualizaciones, suspensión, energía o el propio arranque; las actualizaciones oficiales pueden sobrescribirlo. No se auditó el binario.
- **Recomendación:** **no integrarlo por defecto** (el proyecto lo mantiene desactivado con `enableAcpiPatch=false`). Solo en un laboratorio aislado, con copia del WIM original, firmware actualizado y como último recurso si el error 0xA5 bloquea la instalación; valorar antes una placa/firmware compatible o virtualización. No desactivar Defender en un equipo de uso real.

### 5.5 MDL, Win-Raid y otros foros

- **My Digital Life (MDL):** el hilo [Windows 7 Hotfix repository](https://forums.mydigitallife.net/threads/windows-7-hotfix-repository.19461/) (568 páginas) recopila hotfixes y enlaces; parte del contenido exige iniciar sesión. La página oficial de Simplix enlaza el hilo de `daniel_k` sobre USB3. **Riesgo:** enlaces de terceros, binarios no verificados y contenido generado por usuarios; no ejecutar nada sin comprobar hash y firma.
- **Win-Raid:** el hilo [[Problem] Win7 installation onto NVMe SSD](https://winraid.level1techs.com/t/problem-win7-installation-onto-nvme-ssd/90980) recoge la recomendación de integrar los hotfixes NVMe de Microsoft en `boot.wim` e `install.wim` o usar un driver NVMe WHQL concreto, y la necesidad de UEFI + GPT para arrancar desde NVMe. Hilos de USB3 (Intel y AMD) remiten a drivers universales comunitarios y a drivers portados desde Windows 8; son discusiones técnicas, no soporte oficial.
- **Chrultrabook / MrChromebox / CoolStar:** documentan firmware y drivers para Chromebooks, pero **no Windows 7**. Se citan en [DRIVER_COMPATIBILITY.md](DRIVER_COMPATIBILITY.md).

---

## 6. Matriz de recomendaciones por escenario

| Escenario | Qué usar | Qué evitar |
|---|---|---|
| Dejar Windows 7 SP1 actualizado sin conexión | UpdatePack7R2 26.1.15 con `/WimFile=`, `/Index=` verificado por DISM, `/Optimize`; probar en VM. | `/NoEdge`, `/NoSpace`, `/Optimize=esd` sin probar; packs de espejos no oficiales; hotfixes sueltos innecesarios. |
| Instalación limpia con Windows Update | UpdatePack offline como base; Legacy Update 1.14.1 solo como opción para recuperar WU. | Confiar en Legacy Update como fuente de parches nuevos o como dependencia permanente (certificados expiran en junio de 2027). |
| Seguridad post-EOS con Internet | 0patch Professional (o Enterprise) con línea base oficial; hábitos de navegación seguros; firewall de salida. | 0patch Free para Windows 7 post-EOS; mezclar packs que alteran módulos sin comprobar la consola de 0patch. |
| Arranque en UEFI Clase 3 | UefiSeven 1.30 solo si hay CSM no disponible y GPU con GOP/WDDM; copias de seguridad. | Tratarlo como CSM completo; Secure Boot activado; Chromebooks con Win7. |
| NVMe en Win7 x64 | KB2990941 + KB3087873 en `boot.wim` e `install.wim`; UEFI + GPT; firmware con arranque NVMe. | OFA 1.5 como primera opción (host SVN caído, driver de 2016); driver de foro sin verificar firma. |
| USB3 sin driver firmado | Driver del fabricante; si no existe, rdc-usb-windows/xhci98 con test-signing y respaldo USB2/PS2. | Instalar drivers test-signed en producción sin asumir Code 52 / pérdida de arranque. |
| Error 0xA5 de ACPI en placa muy moderna | Investigar firmware/BIOS; probar en VM; ACPI patch de Rireki solo en laboratorio. | Desactivar Defender y sustituir `acpi.sys` en un equipo real sin auditoría. |
| Chromebook con Win7 | No hay soporte; usar VM o un Windows soportado por Chrultrabook (10/11). | Prometer que la estrategia de drivers lo hará funcionar; ver DRIVER_COMPATIBILITY.md. |

---

## 7. Apéndice: catálogo `config/compatible_apps.json`

El catálogo es un objeto raíz con `schemaVersion: 1`, `generatedAt` (ISO 8601) y `apps[]`. Cada entrada contiene exactamente los campos pedidos por el proyecto:

`id`, `nombre`, `categoria`, `descripcion`, `versionReferencia`, `compatibilidad` (`nativo` | `puente` | `requiere prerequisito`), `arquitecturas` (p. ej. `["x64"]`; se indica `x86` cuando el instalador o binario es x86 o combinado), `fuenteUrl`, `descargaUrl` (URL directa comprobada con HTTP 200 por HEAD el 18-12-2026), `nombreArchivo`, `sha256` (64 hex en minúsculas o `null`), `requiere` (ids del propio catálogo), `tipoInstalador` (`exe-msi-silencioso` | `msi-silencioso` | `portable` | `guia-manual` | `script-interno`), `argumentosSilenciosos` (cadena; vacía si no aplica), `verificado`, `notas`, `opcional`.

> **Relación con el catálogo de runtime del ModPack:** en este árbol de proyecto, el ModPack mantiene su propio catálogo operativo en `modpack\config\compatible_apps.json` (con `payloadPatterns`, `silentArgs`, etc., consumido por `scripts\06_build_modpack.ps1` y el loader). El presente `config\compatible_apps.json` es el catálogo de investigación documentado en esta sección. Los ids de las entradas compartidas se alinearon con el catálogo de runtime (`vcredist-aio`, `0patch-agent`, `vxkex-next`, `lav-filters`, etc.) para facilitar la reconciliación; los campos y la semántica de `verificado` son los de este documento.

**Significado de `verificado`:** `true` significa que el 18-12-2026 se comprobaron documentalmente la versión, la URL de origen, la URL directa de descarga y la declaración de compatibilidad con Windows 7 de ese elemento. **No significa que se haya ejecutado la aplicación en Windows 7 ni que el instalador silencioso se haya probado en una máquina real.** Las pruebas de ejecución corresponden a las fases de integración/pruebas del proyecto.

**Significado de `sha256: null`:** no se localizó un SHA-256 publicado por la fuente oficial para ese archivo exacto. No se rellena con un hash calculado localmente ni con valores de terceros. Los hashes presentes provienen del digest SHA-256 de la API de releases de GitHub (activos de GitHub), del archivo `.sha256` oficial de TDF (LibreOffice) o de las notas oficiales del release (VC++ AIO).

| id | Versión de referencia | Compatibilidad | Instalador | SHA-256 |
|---|---|---|---|---|
| `7zip` | 26.06 | nativo | msi-silencioso | sí (GitHub) |
| `dotnet48` | 4.8 offline ENU | nativo | exe-msi-silencioso | null |
| `wmf51` | 5.1 (KB3191566 x64) | nativo; requiere `dotnet48` | guia-manual | null |
| `vcredist-aio` | v0.107.0 | nativo | exe-msi-silencioso | sí (release oficial) |
| `supermium` | 150.7871.289 R3.50 | nativo | portable | sí (GitHub) |
| `r3dfox` | 153.7.0 | nativo | portable | sí (GitHub) |
| `vxkex-next` | 1.2.3.2466 | puente | exe-msi-silencioso | sí (GitHub) |
| `lav-filters` | 0.83 | nativo | exe-msi-silencioso | sí (GitHub) |
| `mpc-hc` | 2.8.7 | nativo | portable | sí (GitHub) |
| `simplewall` | 3.8.7 (última estable) | nativo | portable | sí (GitHub) |
| `0patch-agent` | Agent 22.11.11.10550 | requiere prerequisito | msi-silencioso | null |
| `sdio` | 2.0.9.894 | requiere prerequisito | portable | null |
| `sumatrapdf` | 3.6.1 | nativo | portable | null |
| `mesa3d` | 26.3.2 | requiere prerequisito | portable | sí (GitHub) |
| `libreoffice` | 25.2.7.2 | nativo (solo Win7 SP1) | msi-silencioso | sí (.sha256 oficial TDF) |

Notas de selección:

- **LibreOffice:** la wiki de TDF fija **25.2.7.2** como última versión soportada en Windows 7 SP1; la rama 26.2.x es para Windows 10/11. No ofrecer «la última» genérica a Windows 7. Windows 7 RTM (sin SP1) solo llega a 5.4.7.2 según la misma tabla.
- **Mesa3D:** la release 26.3.2 declara que el soporte de Windows 7/Server 2008 R2 sigue vigente «por ahora»; la regresión `CreateFile2` de 25.3.3 se corrigió en 25.3.4. En Windows 7 sin ICD Vulkan solo son viables las rutas por CPU (llvmpipe/softpipe; lavapipe para Vulkan); zink requiere ICD Vulkan; GLonD3D12/CLonD3D12 exigen Windows 10 19041+. No es un driver de GPU ni aporta Direct3D.
- **simplewall:** 3.8.7 es la última **estable** publicada; hay 3.9.x marcadas como pre-release que no se incluyen.
- **VC++ AIO:** en Windows 7 solo llega hasta la rama VC++ 2022; VC++ 2026 del paquete es para Windows 10/11.
- **VxKex NEXT:** el modificador `/SILENTUNATTEND` se verificó en el código fuente oficial del release (`KexSetup/cmdline.c`, etiqueta 1.2.3.2466). Durante la investigación, Windows Defender bloqueó la lectura del ejecutable oficial descargado con el mensaje de «virus o software potencialmente no deseado»; es el binario cuyo SHA-256 coincide con el digest oficial de GitHub, pero el bloqueo debe tenerse en cuenta antes de desplegarlo (no es un veredicto de seguridad y no se desactivó la protección).
- **Supermium / r3dfox:** se eligen builds x64 para Windows 7 y paquetes portables; no usar el setup de Supermium etiquetado `win10_11`.
- **0patch:** la URL `latestagent` es un canal móvil; el nombre del MSI y su versión pueden cambiar. El catálogo documenta la observada el 18-12-2026. El plan Free no cubre los parches legacy de Windows 7.

---

## 8. Fuentes consultadas (todas el 18-12-2026)

### Simplix

- [Simplix UpdatePack7R2 — página oficial](https://blog.simplix.info/update7/)
- [Enlace oficial de descarga (redirige al descargador)](https://update7.simplix.info/UpdatePack7R2.exe)

### 0patch

- [0patch — planes y precios](https://0patch.com/pricing)
- [¿Es 0patch FREE adecuado para mí?](https://support.0patch.com/hc/en-us/articles/360018692234-Is-0patch-FREE-right-for-me)
- [Sistemas operativos soportados por 0patch](https://support.0patch.com/hc/en-us/articles/360018881053-Which-operating-systems-are-currently-supported-by-0patch)
- [Qué hacer para recibir microparches post-EOS de Windows 7](https://support.0patch.com/hc/en-us/articles/360009446600-What-do-I-have-to-do-to-receive-post-EOS-Windows-7-and-Windows-Server-2008-R2-micropatches)
- [¿Hasta cuándo planean dar soporte a Windows 7?](https://support.0patch.com/hc/en-us/articles/360009437380-How-long-do-you-plan-to-provide-Windows-7-and-Windows-Server-2008-R2-Micropatches)
- [Instalación del agente 0patch (incluye instalación silenciosa)](https://support.0patch.com/hc/en-us/articles/22261004586514-Installing-0patch-Agent)
- [Canal oficial del agente (MSI)](https://dist.0patch.com/download/latestagent)

### Legacy Update

- [Legacy Update — portada](https://legacyupdate.net/)
- [Compatibilidad de Legacy Update](https://legacyupdate.net/help/compatibility)
- [Legacy Update 1.14 (11-10-2026)](https://legacyupdate.net/news/2026/10/11/legacy-update-1-14)
- [Código fuente en GitHub](https://github.com/LegacyUpdate/LegacyUpdate)

### Hotfixes y política de Microsoft

- [NVM Express — Windows Drivers (remite a KB2990941 para Windows 7)](https://nvmexpress.org/drivers/windowsdrivers)
- [Microsoft Learn — Política de soporte para discos de sector 4K (4Kn/512e), KB original 2510009](https://learn.microsoft.com/en-us/troubleshoot/windows-server/backup-and-storage/support-policy-4k-sector-hard-drives)
- [Microsoft Learn — Lista de hotfixes de sueño e hibernación para Windows 7 RTM (KB2410477, KB2122063, KB2621491, KB2495523/KB2541014, etc.)](https://learn.microsoft.com/en-us/archive/blogs/yongrhee/list-of-sleep-and-hibernate-related-hotfixes-post-rtm-for-windows-7-rtm)
- [Microsoft Learn — Introducción a HID over I2C (HIDI2C.sys es de Windows 8)](https://learn.microsoft.com/en-us/windows-hardware/drivers/hid/hid-over-i2c-guide)
- [Microsoft Support — bloqueo con superficies de interoperabilidad D3D y GDI en Windows 7/Server 2008 R2 (2020)](https://support.microsoft.com/es-es/servicing/os/windows/2020/04/windows-crashes-when-you-run-applications-that-use-the-d3d-and-gdi-interop-surfaces-on-a-computer-th)
- [Microsoft Support — KB2990941 (página localizada; la versión en inglés devolvió 404 el 18-12-2026)](https://support.microsoft.com/it-it/topic/aggiornamento-per-aggiungere-il-supporto-nativo-dei-driver-in-nvm-express-in-windows-7-e-windows-server-2008-r2-03cd423b-d42e-66c2-722b-019d16455a6b)
- [congatec — conga-MA3: nota sobre KB2732471-v2 para fiabilidad SD/eMMC](https://www.congatec.com/en/products/com-express-type-10/conga-ma3/)
- [Kontron — BSP KBox A-103, instrucciones de hotfix eMMC KB2732471-v2 (PDF)](https://www.kontron.com/download/download?filename=/downloads/board_support_packages/kbox/kbox-a-103/win7_64_bsp_kbox_a103_r10_readme.pdf&product=134155)
- [Intel — Release notes de drivers de I/O Win7 para Braswell (el driver eMMC no se expone públicamente; PDF alojado por Technexion)](https://download.technexion.com/development_resources/Intel/Driver/Braswell/Win7/release_notes_for_windows_7_io_for_intel_pentium_celeron_processor_n3000_family.pdf)

### Comunidad

- [rdc-usb-windows — sucesor de xHCI98 (v0.1.8.0)](https://github.com/Retro-Driver-Consortium/rdc-usb-windows)
- [yeokm1/xhci98 (v3.6.0.0)](https://github.com/yeokm1/xhci98)
- [Anuncio OFA NVMe Windows driver 1.5 (09-12-2016)](https://lists.openfabrics.org/pipermail/nvmewin/2016-December/001420.html)
- [gigaherz/nvmewin — espejo del driver NVMe de OpenFabrics](https://github.com/gigaherz/nvmewin)
- [manatails/uefiseven — release 1.30](https://github.com/manatails/uefiseven/releases/tag/1.30)
- [Rireki/Win7_ACPI_Patch — release v1.0.0](https://github.com/Rireki/Win7_ACPI_Patch/releases/tag/Release)
- [MDL — Windows 7 Hotfix repository](https://forums.mydigitallife.net/threads/windows-7-hotfix-repository.19461/)
- [Win-Raid — Win7 installation onto NVMe SSD](https://winraid.level1techs.com/t/problem-win7-installation-onto-nvme-ssd/90980)
- [Win-Raid — Win7 drivers for new AMD USB 3.x Controllers](https://winraid.level1techs.com/t/problem-win7-drivers-for-new-amd-usb-3-x-controllers/33603)
- [Win-Raid — Win7 drivers for new Intel USB 3.x Controllers](https://winraid.level1techs.com/t/problem-win7-drivers-for-new-intel-usb-3-x-controllers/33536)

### Catálogo de aplicaciones (fuentes por entrada)

- 7-Zip: <https://www.7-zip.org/> · <https://github.com/ip7z/7zip/releases/tag/26.06>
- .NET Framework 4.8: <https://support.microsoft.com/en-us/servicing/dotnetframework/2019/10/microsoft-net-framework-4-8-offline-installer-for-windows>
- WMF 5.1: <https://learn.microsoft.com/en-us/previous-versions/powershell/scripting/windows-powershell/wmf/setup/install-configure?view=powershell-5.0>
- VC++ AIO: <https://github.com/abbodi1406/vcredist/releases/tag/v0.107.0>
- Supermium: <https://www.supermium.net/> · <https://github.com/win32ss/supermium/releases/tag/v150-r350>
- r3dfox: <https://github.com/Eclipse-Community/r3dfox/releases/tag/v153.7.0-2-multi-XP>
- VxKex NEXT: <https://github.com/YuZhouRen86/VxKex-NEXT/releases/tag/1.2.3.2466>
- LAV Filters: <https://github.com/Nevcairiel/LAVFilters/releases/tag/0.83>
- MPC-HC: <https://github.com/clsid2/mpc-hc/releases/tag/2.8.7>
- simplewall: <https://github.com/henrypp/simplewall/releases/tag/v.3.8.7>
- SDIO: <https://www.glenn.delahoy.com/snappy-driver-installer-origin/> · <https://www.glenn.delahoy.com/downloads/sdio/changelog.txt>
- SumatraPDF: <https://www.sumatrapdfreader.org/free-pdf-reader>
- Mesa3D: <https://github.com/pal1000/mesa-dist-win/releases/tag/26.3.2> · <https://github.com/pal1000/mesa-dist-win/issues/233>
- LibreOffice: <https://wiki.documentfoundation.org/Documentation/System_Requirements> · <https://downloadarchive.documentfoundation.org/libreoffice/old/25.2.7.2/win/x86_64/>
