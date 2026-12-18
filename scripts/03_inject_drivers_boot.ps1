#requires -Version 3.0
<#
.SYNOPSIS
    FASE 3: integra KB de NVMe, drivers x64 y UEFI Seven en las imagenes montadas.

.DESCRIPTION
    Se ejecuta en el host (Windows PowerShell 3.0 o superior; probado con 5.1)
    como Administrador, despues de 01_prepare_env.ps1. Requiere que
    work\build_state.json tenga phase='prepared' o 'updates-integrated' y que los montajes
    work\mount_boot1 (boot.wim indice 1), work\mount_boot2 (indice 2) y
    work\mount_install (install.wim indice 1) sigan montados. NO desmonta las
    imagenes al terminar correctamente; las fases posteriores las usan.
    Tampoco ejecuta Windows Update ni descarga archivos.

    Orden de trabajo:
      1. Inventario y validacion completos ANTES de modificar imagenes.
      2. Integra KB2990941 y KB3087873 (x64) en boot2 e install.
      3. Inyecta drivers por INF con DISM /Add-Driver.
      4. Aplica el acpi.sys parchado solo si enableAcpiPatch=true.
      5. Integra UefiSeven (arbol ISO y contenedores El Torito efisys*.bin).
      6. Guarda work\build_state.json de forma atomica (tmp + Move-Item).

    Paquetes NVMe:
      Busca .msu/.cab recursivamente en sources\updates y en las rutas extra de
      -NvmePackage. Exige que el NOMBRE del archivo contenga el KB y un token
      x64/amd64 y no contenga tokens x86/i386/ia64/arm/arm64/wow64. Por eso no
      se aceptan paquetes sin arquitectura explicita en el nombre. Un .msu se
      extrae con expand.exe -F:* a work\extract\<KB>\<guid> (si expand falla y
      hay 7-Zip se intenta 7z) y se aplica el .cab interior. Si hay varios
      paquetes x64 distintos para el mismo KB se aborta por ambiguedad; copias
      identicas (mismo SHA-256) se deduplican.

    Politica de drivers (sources\drivers\<categoria>, recursivo, solo .inf):
      - usb3, nvme, ahci : boot1, boot2 e install.
      - chromebook      : install recibe TODOS los INF x64 de la categoria;
                          boot1/boot2 SOLO los esenciales de arranque (eMMC/SDHCI/EC).
      - lan             : install siempre; boot2 solo con -IncludeLanInSetup; nunca boot1.
      - wifi            : solo install; nunca boot1/boot2.
      - acpi            : no es INF; solo si enableAcpiPatch=true. Requiere
                          sources\drivers\acpi\acpi.sys PE AMD64 (machine 0x8664).
                          Respalda el original en work\backups\acpi\acpi.sys y
                          reemplaza Windows\System32\drivers\acpi.sys del install.
                          No se toca DriverStore. No se inventa ni parchea nada.
      - chromebook/oculta/otras categorias no se tocan.

    Convencion de staging para chromebook (recomendada):
      sources\drivers\chromebook\boot\    esenciales para WinPE/Setup (eMMC, SDHCI, EC)
      sources\drivers\chromebook\system\  resto (touchpad, audio, wifi, etc.)
      Si chromebook\boot existe, boot1/boot2 reciben SOLO los INF bajo boot y
      install recibe TODOS los INF de chromebook (boot + system + resto raiz).
      Si chromebook\boot no existe, se usa un filtro conservador por nombre/ruta
      (tokens emmc, sdhci, sdhc, mmc, ec, cros_ec, chromeos_ec, coolstar_ec) para
      elegir los esenciales de boot; install sigue recibiendo todo. Con
      enableChromebookDrivers=true se exige al menos un esencial de boot; si no
      hay, se aborta salvo -SkipMissingDrivers (que lo registra como advertencia).

    Categorias obligatorias:
      usb3, nvme, ahci, lan y wifi siempre; chromebook si enableChromebookDrivers;
      acpi si enableAcpiPatch; UEFI si enableUefiSeven. Si una categoria de
      drivers requerida no existe o no contiene INF x64 compatibles, se aborta
      antes de modificar imagenes con el inventario de faltantes. Solo el switch
      explicito -SkipMissingDrivers permite omitir ese componente; la omision se
      registra en el log y en state.driverInjection.skipped/warnings. Dicho
      switch tambien permite omitir el parche ACPI ausente (con advertencia)
      pero NUNCA relaja KBs NVMe ni UEFI Seven.

    Firmas:
      Siempre se intenta primero /Add-Driver firmado. Solo si DISM falla por
      firma/catalogo se reintenta con /ForceUnsigned, y solo en usb3, nvme o
      chromebook (backports comunitarios / CoolStar). lan, wifi y ahci nunca se
      fuerzan. Un fallo ajeno a firma no se reintenta con /ForceUnsigned.

    UEFI Seven:
      Busca en sources\uefi: UefiSeven.efi (alternativas: UefiSeven_x64.efi,
      UefiSeven-x64.efi, Uefi7.efi; por ultimo UefiSeven*.efi) y UefiSeven.ini
      (alternativas: UefiSeven_x64.ini, UefiSeven-x64.ini, Uefi7.ini; por
      ultimo UefiSeven*.ini). Exige PE AMD64 para el .efi. Respalda
      efi\boot\bootx64.efi en efi\boot\bootx64.original.efi (y copia ese
      original en work\backups\uefi\bootx64.original.efi), instala UefiSeven.efi
      como efi\boot\bootx64.efi y copia el INI ajustado como
      efi\boot\UefiSeven.ini. El INI conserva comentarios y claves; se fuerzan
      a 1 TANTO 'skiperrors' (clave que lee UefiSeven) COMO 'skip_errors'
      (alias solicitado), dentro de [config].
      Para cada efi\microsoft\boot\efisys*.bin existente (efisys.bin y, si
      existe, efisys_noprompt.bin) se respalda en
      work\backups\uefi\<nombre>.original.bin, se extrae el original con 7-Zip
      (dependencia ya usada por la Fase 1), se sustituye \EFI\BOOT\BOOTX64.EFI
      por UefiSeven.efi, se conserva el original como \EFI\BOOT\BOOTX64.original.efi
      (UefiSeven lo encadena), se agrega \EFI\BOOT\UefiSeven.ini y se reconstruye
      una imagen FAT12 valida de 1.44 MB (o 2.88 MB si no cabe) mediante codigo
      PowerShell gestionado. La nueva imagen se prueba y extrae con 7-Zip para
      verificar los tres archivos antes de reemplazar el .bin de forma atomica.
      No se montan discos ni se cambian etiquetas de volumen. Si 7-Zip no esta,
      falta un archivo o la verificacion falla, se aborta claramente sin dejar
      una integracion falsa. La operacion es reversible restaurando los backups.

    Estado (work\build_state.json, actualizacion atomica; se preservan campos):
      - integratedKbs: array; las entradas propias son objetos y se preservan
        las cadenas previas que otras fases (p. ej. 02) hayan dejado:
          { kb, architecture, source, sha256, packageType, cabFile, cabSha256,
            targets { boot2|install: { status, exitCode, attempts, detail,
            integratedAt } }, result, integratedAt, updatedAt }
      - integratedDrivers: array unico por INF, con resultados por imagen
          { relativePath, category, architecture, results {
              boot1|boot2|install: { status, target, mountDir, detail, exitCode,
              attempts, forcedUnsigned, signedAttemptExitCode, error, appliedAt }
            }, result, updatedAt }
      - uefiSeven: { enabled, status, appliedAt, sourceEfi, sourceIni,
          sourceEfiSha256, sourceIniSha256, adjustedIniSha256, isoRoot, bootEfi,
          bootEfiOriginalOnIso, bootEfiOriginalBackup, bootEfiOriginalSha256,
          bootEfiReplaced, iniPath, containers [ { relativePath, backup, status,
          originalSha256 (del contenedor .bin original), originalBootx64Sha256
          (del BOOTX64.EFI extraido), newSha256 (del contenedor reconstruido),
          originalBytes, newBytes, geometry, verifiedWith7z, appliedAt } ],
          warnings, method }
      - acpiPatch: { enabled, status, source, sourceSha256, target,
          originalSha256, backup, appliedAt, driverStoreUpdated, reason }
      - kbIntegration / driverInjection: resumen de opciones, omitidos y avisos.
      - completedPhases agrega 'drivers'; phase='drivers-injected'.
      Todas las rutas relativas usan '/' y son relativas a la raiz del proyecto.
      Si falla a mitad de recorrido, los avances ya aplicados se guardan con
      phase aun 'prepared' y sin 'drivers' en completedPhases; el log indica el
      error y se puede reintentar sin duplicar registros.

.PARAMETER IncludeLanInSetup
    Inyecta tambien los drivers LAN en boot.wim indice 2 (Setup). Nunca en boot1.

.PARAMETER SkipMissingDrivers
    Permite continuar si falta una categoria de drivers requerida, si chromebook
    no tiene esenciales de boot o si falta el acpi.sys fuente con parche ACPI
    activado. Cada omision queda como WARN en log y en el estado. No afecta KBs
    NVMe ni UEFI Seven. Por defecto estricto.

.PARAMETER AllowMissingNvmePackage
    Permite continuar si falta KB2990941 y/o KB3087873, dejando advertencia
    explicita; el driver NVMe podria no ser funcional sin ellas. Por defecto
    faltar cualquiera de los dos aborta antes de modificar imagenes.

.PARAMETER NvmePackage
    Ruta(s) opcional(es) (archivo .msu/.cab o carpeta) que se anaden a la
    busqueda de KB2990941/KB3087873 ademas de sources\updates. Las rutas
    relativas se resuelven desde la raiz del proyecto.

.EXAMPLE
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\scripts\03_inject_drivers_boot.ps1
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\scripts\03_inject_drivers_boot.ps1 -IncludeLanInSetup
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\scripts\03_inject_drivers_boot.ps1 -NvmePackage .\sources\updates\hotfixes
#>
[CmdletBinding()]
param(
    [switch]$IncludeLanInSetup,
    [switch]$SkipMissingDrivers,
    [switch]$AllowMissingNvmePackage,
    [string[]]$NvmePackage = @()
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '00_common.ps1')
Initialize-RevivalLog -Name '03_inject_drivers_boot' | Out-Null
Write-SectionBanner 'FASE 3 - KB NVMe, drivers x64, ACPI y UEFI Seven'

$script:TempDirectories = New-Object System.Collections.Generic.List[string]
$script:TempFiles = New-Object System.Collections.Generic.List[string]
$script:ExtractRoot = ''

# ============================================================================
# Utilidades generales, estado y rutas
# ============================================================================

function Get-PropValue {
    param(
        [object]$Object,
        [string]$Name,
        [object]$Default = $null
    )
    if ($null -eq $Object) { return $Default }
    if ($Object -is [System.Collections.IDictionary]) {
        if ($Object.Contains($Name)) {
            $value = $Object[$Name]
            if ($null -ne $value) { return $value }
        }
        return $Default
    }
    $prop = $Object.PSObject.Properties[$Name]
    if ($null -ne $prop -and $null -ne $prop.Value) { return $prop.Value }
    return $Default
}

function ConvertTo-StateNode {
    param([object]$Value)
    if ($null -eq $Value) { return $null }
    if ($Value -is [System.Collections.IDictionary]) {
        $dict = [ordered]@{}
        foreach ($key in @($Value.Keys)) {
            $dict[[string]$key] = ConvertTo-StateNode -Value $Value[$key]
        }
        return $dict
    }
    if ($Value -is [pscustomobject]) {
        $dict = [ordered]@{}
        foreach ($prop in $Value.PSObject.Properties) {
            $dict[$prop.Name] = ConvertTo-StateNode -Value $prop.Value
        }
        return $dict
    }
    if (($Value -is [System.Collections.IEnumerable]) -and ($Value -isnot [string]) -and ($Value -isnot [byte[]])) {
        $list = New-Object System.Collections.Generic.List[object]
        foreach ($item in $Value) {
            $list.Add((ConvertTo-StateNode -Value $item))
        }
        return ,$list.ToArray()
    }
    return $Value
}

function Get-StateList {
    param(
        [Parameter(Mandatory = $true)][object]$State,
        [Parameter(Mandatory = $true)][string]$Key
    )
    $list = New-Object System.Collections.Generic.List[object]
    $raw = $null
    if ($State -is [System.Collections.IDictionary] -and $State.Contains($Key)) { $raw = $State[$Key] }
    if ($null -ne $raw) {
        foreach ($item in @($raw)) {
            if ($null -ne $item) { $list.Add($item) }
        }
    }
    return $list.ToArray()
}

function Save-BuildStateAtomic {
    param(
        [Parameter(Mandatory = $true)][object]$State,
        [Parameter(Mandatory = $true)][string]$Path
    )
    $dir = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $dir -PathType Container)) { throw ('No existe el directorio del estado: ' + $dir) }
    $json = (ConvertTo-Json -InputObject $State -Depth 20) + [Environment]::NewLine
    $tmp = Join-Path $dir ('.build_state.' + [Guid]::NewGuid().ToString('N') + '.tmp')
    try {
        $enc = New-Object System.Text.UTF8Encoding($false)
        [System.IO.File]::WriteAllText($tmp, $json, $enc)
        Move-Item -LiteralPath $tmp -Destination $Path -Force
    }
    finally {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
    }
}

function Trim-FullPath {
    param([Parameter(Mandatory = $true)][string]$Path)
    return [System.IO.Path]::GetFullPath($Path).TrimEnd([char[]]@('\', '/'))
}

function Test-PathWithin {
    param(
        [Parameter(Mandatory = $true)][string]$Child,
        [Parameter(Mandatory = $true)][string]$Parent
    )
    $p = Trim-FullPath -Path $Parent
    $c = Trim-FullPath -Path $Child
    if ($c.Equals($p, [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
    return $c.StartsWith(($p + [System.IO.Path]::DirectorySeparatorChar), [System.StringComparison]::OrdinalIgnoreCase)
}

function Get-RelativePathFromRoot {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$Root
    )
    $r = Trim-FullPath -Path $Root
    $p = Trim-FullPath -Path $Path
    if ($p.Equals($r, [System.StringComparison]::OrdinalIgnoreCase)) { return '.' }
    if (-not $p.StartsWith(($r + [System.IO.Path]::DirectorySeparatorChar), [System.StringComparison]::OrdinalIgnoreCase)) {
        throw ('La ruta no esta bajo la raiz del proyecto: ' + $p)
    }
    return $p.Substring($r.Length + 1).Replace('\', '/')
}

function Get-RevivalBytesSha256 {
    param([Parameter(Mandatory = $true)][byte[]]$Bytes)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $hash = $sha.ComputeHash($Bytes)
        return ([BitConverter]::ToString($hash).Replace('-', '').ToLowerInvariant())
    }
    finally { $sha.Clear() }
}

function Test-CabinetHeader {
    param([Parameter(Mandatory = $true)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $false }
    $fs = $null
    try {
        $fs = [System.IO.File]::OpenRead($Path)
        if ($fs.Length -lt 4) { return $false }
        $buf = New-Object byte[] 4
        $read = $fs.Read($buf, 0, 4)
        if ($read -ne 4) { return $false }
        return ($buf[0] -eq 0x4D -and $buf[1] -eq 0x53 -and $buf[2] -eq 0x43 -and $buf[3] -eq 0x46)
    }
    finally {
        if ($null -ne $fs) { $fs.Dispose() }
    }
}

function Test-PeAmd64 {
    <# Verifica MZ, PE\0\0, machine 0x8664 y optional header PE32+ (0x20B). #>
    param([Parameter(Mandatory = $true)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $false }
    $fs = $null
    try {
        $fs = [System.IO.File]::OpenRead($Path)
        if ($fs.Length -lt 0x40) { return $false }
        $br = New-Object System.IO.BinaryReader($fs)
        try {
            if ($br.ReadUInt16() -ne 0x5A4D) { return $false }
            $fs.Position = 0x3C
            $lfanew = [long]$br.ReadUInt32()
            if (($lfanew -lt 0x40) -or (($lfanew + 28) -gt $fs.Length)) { return $false }
            $fs.Position = $lfanew
            if ($br.ReadUInt32() -ne 0x00004550) { return $false }
            $machine = $br.ReadUInt16()
            if ($machine -ne 0x8664) { return $false }
            [void]$br.ReadUInt16()   # NumberOfSections
            [void]$br.ReadUInt32()   # TimeDateStamp
            [void]$br.ReadUInt32()   # PointerToSymbolTable
            [void]$br.ReadUInt32()   # NumberOfSymbols
            [void]$br.ReadUInt16()   # SizeOfOptionalHeader
            [void]$br.ReadUInt16()   # Characteristics
            $optMagic = $br.ReadUInt16()
            if ($optMagic -ne 0x20B) { return $false }
            return $true
        }
        finally { $br.Dispose() }
    }
    catch { return $false }
    finally { if ($null -ne $fs) { $fs.Dispose() } }
}

function Copy-FileVerified {
    param(
        [Parameter(Mandatory = $true)][string]$Source,
        [Parameter(Mandatory = $true)][string]$Destination
    )
    $parent = Split-Path -Parent $Destination
    if ($parent -and -not (Test-Path -LiteralPath $parent -PathType Container)) {
        [void](New-Item -ItemType Directory -Path $parent -Force)
    }
    if (Test-Path -LiteralPath $Destination -PathType Leaf) {
        $fi = Get-Item -LiteralPath $Destination -Force
        if ($fi.IsReadOnly) { $fi.IsReadOnly = $false }
    }
    [System.IO.File]::Copy($Source, $Destination, $true)
    $srcHash = Get-RevivalFileHash -Path $Source -Algorithm SHA256
    $dstHash = Get-RevivalFileHash -Path $Destination -Algorithm SHA256
    if ($srcHash -ne $dstHash) {
        throw ('La copia verificada no coincide con el origen: ' + $Destination)
    }
}

function Replace-FileAtomicallyFromPath {
    param(
        [Parameter(Mandatory = $true)][string]$SourcePath,
        [Parameter(Mandatory = $true)][string]$DestinationPath
    )
    $dir = Split-Path -Parent $DestinationPath
    if (-not (Test-Path -LiteralPath $dir -PathType Container)) { throw ('No existe el directorio destino: ' + $dir) }
    $tmp = Join-Path $dir ('.' + [System.IO.Path]::GetFileName($DestinationPath) + '.' + [Guid]::NewGuid().ToString('N') + '.tmp')
    $script:TempFiles.Add([System.IO.Path]::GetFullPath($tmp))
    try {
        [System.IO.File]::Copy($SourcePath, $tmp, $true)
        if (Test-Path -LiteralPath $DestinationPath -PathType Leaf) {
            $fi = Get-Item -LiteralPath $DestinationPath -Force
            if ($fi.IsReadOnly) { $fi.IsReadOnly = $false }
        }
        Move-Item -LiteralPath $tmp -Destination $DestinationPath -Force
    }
    finally {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
    }
}

function Write-BytesAtomically {
    param(
        [Parameter(Mandatory = $true)][byte[]]$Bytes,
        [Parameter(Mandatory = $true)][string]$DestinationPath
    )
    $dir = Split-Path -Parent $DestinationPath
    if (-not (Test-Path -LiteralPath $dir -PathType Container)) {
        [void](New-Item -ItemType Directory -Path $dir -Force)
    }
    $tmp = Join-Path $dir ('.' + [System.IO.Path]::GetFileName($DestinationPath) + '.' + [Guid]::NewGuid().ToString('N') + '.tmp')
    $script:TempFiles.Add([System.IO.Path]::GetFullPath($tmp))
    try {
        [System.IO.File]::WriteAllBytes($tmp, $Bytes)
        if (Test-Path -LiteralPath $DestinationPath -PathType Leaf) {
            $fi = Get-Item -LiteralPath $DestinationPath -Force
            if ($fi.IsReadOnly) { $fi.IsReadOnly = $false }
        }
        Move-Item -LiteralPath $tmp -Destination $DestinationPath -Force
    }
    finally {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
    }
}

function New-TrackedTempDirectory {
    param(
        [Parameter(Mandatory = $true)][string]$ParentPath,
        [Parameter(Mandatory = $true)][string]$Prefix
    )
    if (-not (Test-Path -LiteralPath $ParentPath -PathType Container)) {
        [void](New-Item -ItemType Directory -Path $ParentPath -Force)
    }
    $safe = [regex]::Replace($Prefix, '[^A-Za-z0-9_-]', '_')
    if ($safe.Length -gt 32) { $safe = $safe.Substring(0, 32) }
    $dir = Join-Path $ParentPath ($safe + '_' + [Guid]::NewGuid().ToString('N'))
    [void](New-Item -ItemType Directory -Path $dir -Force)
    $full = Trim-FullPath -Path $dir
    $script:TempDirectories.Add($full)
    return $full
}

function Remove-TrackedTemps {
    if ($script:ExtractRoot) {
        for ($i = $script:TempDirectories.Count - 1; $i -ge 0; $i--) {
            $dir = $script:TempDirectories[$i]
            try {
                if ((Test-Path -LiteralPath $dir) -and (Test-PathWithin -Child $dir -Parent $script:ExtractRoot) -and ($dir -ine (Trim-FullPath -Path $script:ExtractRoot))) {
                    Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction Stop
                }
            }
            catch { Write-Log ('No se pudo limpiar el temporal ' + $dir + ': ' + $_.Exception.Message) 'WARN' }
        }
    }
    foreach ($file in @($script:TempFiles.ToArray())) {
        try {
            if ($file -and (Test-Path -LiteralPath $file -PathType Leaf)) { Remove-Item -LiteralPath $file -Force -ErrorAction Stop }
        }
        catch { Write-Log ('No se pudo limpiar el temporal ' + $file + ': ' + $_.Exception.Message) 'WARN' }
    }
}

function Format-InventoryItem {
    param([object]$Item)
    $s = [string](Get-PropValue $Item 'Component' '?') + ' | ' + [string](Get-PropValue $Item 'Path' '(sin ruta)') + ' | ' + [string](Get-PropValue $Item 'Reason' '')
    $details = Get-PropValue $Item 'Details' $null
    if ($null -ne $details) {
        foreach ($d in @($details)) { $s += [Environment]::NewLine + '    - ' + [string]$d }
    }
    return $s
}

function Resolve-SevenZipPath {
    param([object]$Config)
    $paths = Get-PropValue $Config 'paths' $null
    $configured = [string](Get-PropValue $paths 'sevenZip' '')
    $candidates = New-Object System.Collections.Generic.List[string]
    if (-not [string]::IsNullOrWhiteSpace($configured)) { $candidates.Add($configured) }
    $candidates.Add('C:\Program Files\7-Zip\7z.exe')
    $candidates.Add('C:\Program Files (x86)\7-Zip\7z.exe')
    foreach ($c in $candidates) {
        if ($c -and (Test-Path -LiteralPath $c -PathType Leaf)) { return (Trim-FullPath -Path $c) }
    }
    foreach ($name in @('7z.exe', '7za.exe')) {
        $cmd = Get-Command $name -ErrorAction SilentlyContinue
        if ($cmd) { return $cmd.Source }
    }
    return ''
}

function Resolve-ExpandPath {
    $candidates = @(
        (Join-Path $env:SystemRoot 'System32\expand.exe'),
        (Join-Path $env:SystemRoot 'Sysnative\expand.exe')
    )
    foreach ($c in $candidates) {
        if ($c -and (Test-Path -LiteralPath $c -PathType Leaf)) { return $c }
    }
    $cmd = Get-Command 'expand.exe' -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    return ''
}

function Find-FileByRelativePath {
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)][string]$RelativePath
    )
    $rootFull = Trim-FullPath -Path $Root
    $expected = $RelativePath.Replace('\', '/').Trim('/').ToLowerInvariant()
    foreach ($f in @(Get-ChildItem -LiteralPath $rootFull -Recurse -File -Force -ErrorAction SilentlyContinue)) {
        $rel = $f.FullName.Substring($rootFull.Length).TrimStart([char[]]@('\', '/')).Replace('\', '/')
        if ($rel.ToLowerInvariant() -eq $expected) { return $f }
    }
    return $null
}

# ============================================================================
# UEFI Seven: INI, fuentes y contenedor FAT12
# ============================================================================

function Find-UefiSourceFile {
    param(
        [string]$Directory,
        [string[]]$Names,
        [string]$FallbackPattern
    )
    if (-not (Test-Path -LiteralPath $Directory -PathType Container)) { return '' }
    foreach ($n in $Names) {
        $p = Join-Path $Directory $n
        if (Test-Path -LiteralPath $p -PathType Leaf) { return (Trim-FullPath -Path $p) }
    }
    if ($FallbackPattern) {
        $matches = @(Get-ChildItem -LiteralPath $Directory -File -Filter $FallbackPattern -ErrorAction SilentlyContinue | Sort-Object Name)
        if ($matches.Count -gt 0) { return (Trim-FullPath -Path $matches[0].FullName) }
    }
    return ''
}

function Set-UefiSevenIniSkipErrors {
    <#
    Conserva comentarios y el resto de lineas. Dentro de [config] fuerza a 1
    'skiperrors' (lo que lee UefiSeven) y 'skip_errors' (alias). Si faltan las
    claves las agrega al final de [config]; si no hay [config], lo agrega al INI.
    #>
    param([AllowNull()][AllowEmptyString()][string]$Text)
    if ($null -eq $Text) { $Text = '' }
    $trimmed = $Text -replace '(\r\n|\n|\r)+$', ''
    $lines = New-Object System.Collections.Generic.List[string]
    if ($trimmed.Length -gt 0) {
        foreach ($l in ($trimmed -split '\r\n|\n|\r')) { $lines.Add($l) }
    }

    $configStart = -1
    $configEnd = -1
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^\s*\[([^\]]+)\]\s*$') {
            $sec = $Matches[1].Trim().ToLowerInvariant()
            if ($sec -eq 'config') {
                $configStart = $i
                $configEnd = $lines.Count
            }
            elseif ($configStart -ge 0 -and $i -gt $configStart) {
                $configEnd = $i
                break
            }
        }
    }

    if ($configStart -lt 0) {
        if ($lines.Count -gt 0) { $lines.Add('') }
        $lines.Add('[config]')
        $lines.Add('skiperrors=1')
        $lines.Add('skip_errors=1')
        return (($lines.ToArray() -join "`r`n") + "`r`n")
    }

    $seen = @{ 'skiperrors' = $false; 'skip_errors' = $false }
    $pattern = '^(\s*(skip_errors|skiperrors)\s*=\s*)([^;\r\n]*?)(\s*)(;.*)?$'
    for ($i = $configStart + 1; $i -lt $configEnd; $i++) {
        $m = [regex]::Match($lines[$i], $pattern, [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
        if ($m.Success) {
            $key = $m.Groups[2].Value.ToLowerInvariant()
            $newLine = $m.Groups[1].Value + '1' + $m.Groups[4].Value + $m.Groups[5].Value
            $lines[$i] = $newLine
            if ($seen.ContainsKey($key)) { $seen[$key] = $true }
        }
    }
    $insertAt = $configEnd
    foreach ($key in @('skiperrors', 'skip_errors')) {
        if (-not $seen[$key]) {
            $lines.Insert($insertAt, ($key + '=1'))
            $insertAt++
        }
    }
    return (($lines.ToArray() -join "`r`n") + "`r`n")
}

function Get-FatShortNameBytes {
    param([Parameter(Mandatory = $true)][string]$ShortName)
    $parts = $ShortName.Split('.')
    $base = $parts[0]
    $ext = ''
    if ($parts.Count -gt 1) { $ext = $parts[1] }
    $s = ($base.PadRight(8, ' ').Substring(0, 8)) + ($ext.PadRight(3, ' ').Substring(0, 3))
    $bytes = New-Object byte[] 11
    for ($i = 0; $i -lt 11; $i++) { $bytes[$i] = [byte][char]$s[$i] }
    return ,$bytes
}

function Get-FatShortLeafName {
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][hashtable]$Used
    )
    $dot = $Name.LastIndexOf('.')
    if ($dot -gt 0) {
        $baseRaw = $Name.Substring(0, $dot)
        $extRaw = $Name.Substring($dot + 1)
    }
    else {
        $baseRaw = $Name
        $extRaw = ''
    }
    $cleanBase = ([regex]::Replace($baseRaw.ToUpperInvariant(), '[^A-Z0-9_]', '_')).Trim('_')
    if ([string]::IsNullOrEmpty($cleanBase)) { $cleanBase = 'FILE' }
    $cleanExt = ([regex]::Replace($extRaw.ToUpperInvariant(), '[^A-Z0-9_]', '')).Trim('_')
    if ($cleanExt.Length -gt 3) { $cleanExt = $cleanExt.Substring(0, 3) }
    for ($n = 1; $n -le 999999; $n++) {
        $suffix = '~' + $n
        $prefixLen = 8 - $suffix.Length
        if ($prefixLen -lt 1) { break }
        $basePart = $cleanBase
        if ($basePart.Length -gt $prefixLen) { $basePart = $basePart.Substring(0, $prefixLen) }
        $cand = $basePart + $suffix
        if ($cleanExt.Length -gt 0) { $cand = $cand + '.' + $cleanExt }
        if (-not $Used.ContainsKey($cand)) {
            $Used[$cand] = $true
            return $cand
        }
    }
    throw ('No se pudo generar un nombre corto 8.3 unico para: ' + $Name)
}

function Initialize-FatDirectoryNames {
    param(
        [object]$Node,
        [bool]$IsRoot
    )
    $used = @{}
    foreach ($child in $Node.Children) {
        $u = $child.Name.ToUpperInvariant()
        if ($u -cmatch '^[A-Z0-9_~-]{1,8}(\.[A-Z0-9_~-]{1,3})?$') {
            if (-not $used.ContainsKey($u)) {
                $used[$u] = $true
                $child.ShortName = $u
                $child.NeedLfn = $false
            }
        }
    }
    foreach ($child in $Node.Children) {
        if (-not $child.NeedLfn -and $child.ShortName) { continue }
        $child.ShortName = Get-FatShortLeafName -Name $child.Name -Used $used
        $child.NeedLfn = $true
    }
    foreach ($child in $Node.Children) {
        if ($child.NeedLfn) {
            $child.LfnCount = [int][math]::Ceiling($child.Name.Length / 13.0)
        }
        else { $child.LfnCount = 0 }
        if ($child.IsDirectory) { Initialize-FatDirectoryNames -Node $child -IsRoot $false }
    }
    $count = 0
    if ($IsRoot) { $count = 1 } else { $count = 2 }
    foreach ($child in $Node.Children) { $count += 1 + $child.LfnCount }
    $Node.EntryCount = $count
}

function Read-FatTreeNode {
    param(
        [Parameter(Mandatory = $true)][string]$DirectoryPath,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$NodeName
    )
    $node = New-Object psobject -Property @{
        Name = $NodeName
        FullName = $DirectoryPath
        IsDirectory = $true
        Size = [long]0
        Bytes = $null
        Children = (New-Object System.Collections.ArrayList)
        ShortName = ''
        NeedLfn = $false
        LfnCount = 0
        EntryCount = 0
        ClusterCount = 0
        StartCluster = 0
    }
    $items = @(Get-ChildItem -LiteralPath $DirectoryPath -Force | Sort-Object @{ Expression = { if ($_.PSIsContainer) { 0 } else { 1 } } }, Name)
    foreach ($item in $items) {
        if ($item.PSIsContainer) {
            $child = Read-FatTreeNode -DirectoryPath $item.FullName -NodeName $item.Name
            [void]$node.Children.Add($child)
        }
        else {
            if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
                throw ('El arbol staging contiene un archivo reparseado no soportado: ' + $item.FullName)
            }
            $bytes = [System.IO.File]::ReadAllBytes($item.FullName)
            $child = New-Object psobject -Property @{
                Name = $item.Name
                FullName = $item.FullName
                IsDirectory = $false
                Size = [long]$bytes.Length
                Bytes = $bytes
                Children = (New-Object System.Collections.ArrayList)
                ShortName = ''
                NeedLfn = $false
                LfnCount = 0
                EntryCount = 0
                ClusterCount = 0
                StartCluster = 0
            }
            [void]$node.Children.Add($child)
        }
    }
    return $node
}

function Get-FatRequiredClusters {
    param(
        [object]$Node,
        [int]$ClusterSize
    )
    $total = 0
    foreach ($child in $Node.Children) {
        if ($child.IsDirectory) {
            $dc = [int][math]::Ceiling(($child.EntryCount * 32.0) / $ClusterSize)
            if ($dc -lt 1) { $dc = 1 }
            $total += $dc
            $total += Get-FatRequiredClusters -Node $child -ClusterSize $ClusterSize
        }
        else {
            if ($child.Size -gt 0) {
                $total += [int][math]::Ceiling([double]$child.Size / [double]$ClusterSize)
            }
        }
    }
    return $total
}

function Set-FatUInt16 {
    param([byte[]]$Bytes, [int]$Offset, [int]$Value)
    $Bytes[$Offset] = [byte]($Value -band 0xFF)
    $Bytes[$Offset + 1] = [byte](($Value -shr 8) -band 0xFF)
}

function Set-FatUInt32 {
    param([byte[]]$Bytes, [int]$Offset, [long]$Value)
    $Bytes[$Offset] = [byte]($Value -band 0xFF)
    $Bytes[$Offset + 1] = [byte](($Value -shr 8) -band 0xFF)
    $Bytes[$Offset + 2] = [byte](($Value -shr 16) -band 0xFF)
    $Bytes[$Offset + 3] = [byte](($Value -shr 24) -band 0xFF)
}

function Set-Fat12Entry {
    param(
        [byte[]]$Fat,
        [int]$Index,
        [int]$Value
    )
    $offset = $Index + [int][math]::Floor($Index / 2)
    $v = $Value -band 0xFFF
    if (($Index % 2) -eq 0) {
        $Fat[$offset] = [byte]($v -band 0xFF)
        $Fat[$offset + 1] = [byte](($Fat[$offset + 1] -band 0xF0) -bor (($v -shr 8) -band 0x0F))
    }
    else {
        $Fat[$offset] = [byte](($Fat[$offset] -band 0x0F) -bor (($v -band 0x0F) -shl 4))
        $Fat[$offset + 1] = [byte](($v -shr 4) -band 0xFF)
    }
}

function Get-FatLfnChecksum {
    param([byte[]]$ShortName11)
    $sum = 0
    for ($i = 0; $i -lt 11; $i++) {
        $sum = (($sum -band 1) * 128) + ($sum -shr 1) + [int]$ShortName11[$i]
        $sum = $sum -band 0xFF
    }
    return $sum
}

function New-FatLfnEntries {
    param(
        [Parameter(Mandatory = $true)][string]$LongName,
        [Parameter(Mandatory = $true)][byte[]]$ShortName11
    )
    $len = $LongName.Length
    $count = [int][math]::Ceiling($len / 13.0)
    $crc = Get-FatLfnChecksum -ShortName11 $ShortName11
    $out = New-Object byte[] ($count * 32)
    $physical = 0
    for ($ord = $count; $ord -ge 1; $ord--) {
        $off = $physical * 32
        $seq = $ord
        if ($ord -eq $count) { $seq = $seq -bor 0x40 }
        $out[$off] = [byte]$seq
        for ($c = 0; $c -lt 13; $c++) {
            $charIndex = (($ord - 1) * 13) + $c
            $val = 0
            if ($charIndex -lt $len) { $val = [int][char]$LongName[$charIndex] }
            elseif ($charIndex -eq $len) { $val = 0 }
            else { $val = 0xFFFF }
            $pos = 0
            if ($c -lt 5) { $pos = 1 + ($c * 2) }
            elseif ($c -lt 11) { $pos = 14 + (($c - 5) * 2) }
            else { $pos = 28 + (($c - 11) * 2) }
            $out[$off + $pos] = [byte]($val -band 0xFF)
            $out[$off + $pos + 1] = [byte](($val -shr 8) -band 0xFF)
        }
        $out[$off + 11] = 0x0F
        $out[$off + 12] = 0
        $out[$off + 13] = [byte]$crc
        $physical++
    }
    return ,$out
}

function New-FatShortEntryBytes {
    param(
        [Parameter(Mandatory = $true)][byte[]]$Name11,
        [int]$Attr = 0x20,
        [int]$Cluster = 0,
        [long]$Size = 0,
        [int]$DosTime = 0,
        [int]$DosDate = 0
    )
    $e = New-Object byte[] 32
    [Array]::Copy($Name11, 0, $e, 0, 11)
    $e[11] = [byte]$Attr
    $e[12] = 0
    $e[13] = 0
    Set-FatUInt16 -Bytes $e -Offset 14 -Value $DosTime
    Set-FatUInt16 -Bytes $e -Offset 16 -Value $DosDate
    Set-FatUInt16 -Bytes $e -Offset 18 -Value $DosDate
    Set-FatUInt16 -Bytes $e -Offset 20 -Value (($Cluster -shr 16) -band 0xFFFF)
    Set-FatUInt16 -Bytes $e -Offset 22 -Value $DosTime
    Set-FatUInt16 -Bytes $e -Offset 24 -Value $DosDate
    Set-FatUInt16 -Bytes $e -Offset 26 -Value ($Cluster -band 0xFFFF)
    Set-FatUInt32 -Bytes $e -Offset 28 -Value $Size
    return ,$e
}

function New-FatDotEntry {
    param(
        [bool]$IsDotDot,
        [int]$Cluster,
        [int]$DosTime,
        [int]$DosDate
    )
    $name = New-Object byte[] 11
    for ($i = 0; $i -lt 11; $i++) { $name[$i] = 0x20 }
    $name[0] = 0x2E
    if ($IsDotDot) { $name[1] = 0x2E }
    return ,(New-FatShortEntryBytes -Name11 $name -Attr 0x10 -Cluster $Cluster -Size 0 -DosTime $DosTime -DosDate $DosDate)
}

function Get-FatDirectoryEntryBytes {
    param(
        [object]$Node,
        [bool]$IsRoot,
        [int]$ParentCluster,
        [int]$DosTime,
        [int]$DosDate
    )
    $ms = New-Object System.IO.MemoryStream
    try {
        if ($IsRoot) {
            $label = New-Object byte[] 11
            $labelText = 'EFISYS     '
            for ($i = 0; $i -lt 11; $i++) { $label[$i] = [byte][char]$labelText[$i] }
            $lbl = New-FatShortEntryBytes -Name11 $label -Attr 0x08 -Cluster 0 -Size 0 -DosTime $DosTime -DosDate $DosDate
            $ms.Write($lbl, 0, $lbl.Length)
        }
        else {
            $dot = New-FatDotEntry -IsDotDot $false -Cluster $Node.StartCluster -DosTime $DosTime -DosDate $DosDate
            $ms.Write($dot, 0, $dot.Length)
            $dotdot = New-FatDotEntry -IsDotDot $true -Cluster $ParentCluster -DosTime $DosTime -DosDate $DosDate
            $ms.Write($dotdot, 0, $dotdot.Length)
        }
        foreach ($child in $Node.Children) {
            $short11 = Get-FatShortNameBytes -ShortName $child.ShortName
            if ($child.NeedLfn) {
                $lfn = New-FatLfnEntries -LongName $child.Name -ShortName11 $short11
                $ms.Write($lfn, 0, $lfn.Length)
            }
            $attr = 0x20
            if ($child.IsDirectory) { $attr = 0x10 }
            $entry = New-FatShortEntryBytes -Name11 $short11 -Attr $attr -Cluster $child.StartCluster -Size ([long]$child.Size) -DosTime $DosTime -DosDate $DosDate
            $ms.Write($entry, 0, $entry.Length)
        }
        return ,$ms.ToArray()
    }
    finally { $ms.Dispose() }
}

function Set-FatDirectoryClusters {
    param(
        [object]$Node,
        [int]$ClusterSize,
        [hashtable]$Alloc
    )
    foreach ($child in $Node.Children) {
        if ($child.IsDirectory) {
            $c = [int][math]::Ceiling(($child.EntryCount * 32.0) / $ClusterSize)
            if ($c -lt 1) { $c = 1 }
            $child.ClusterCount = $c
            $child.StartCluster = [int]$Alloc['Next']
            $Alloc['Next'] = [int]$Alloc['Next'] + $c
            Set-FatDirectoryClusters -Node $child -ClusterSize $ClusterSize -Alloc $Alloc
        }
    }
}

function Set-FatFileClusters {
    param(
        [object]$Node,
        [int]$ClusterSize,
        [hashtable]$Alloc
    )
    foreach ($child in $Node.Children) {
        if ($child.IsDirectory) {
            Set-FatFileClusters -Node $child -ClusterSize $ClusterSize -Alloc $Alloc
        }
        else {
            $c = 0
            if ($child.Size -gt 0) {
                $c = [int][math]::Ceiling([double]$child.Size / [double]$ClusterSize)
                if ($c -lt 1) { $c = 1 }
            }
            $child.ClusterCount = $c
            if ($c -gt 0) {
                $child.StartCluster = [int]$Alloc['Next']
                $Alloc['Next'] = [int]$Alloc['Next'] + $c
            }
            else { $child.StartCluster = 0 }
        }
    }
}

function Set-FatChainsForNode {
    param(
        [object]$Node,
        [byte[]]$Fat
    )
    foreach ($child in $Node.Children) {
        if ($child.ClusterCount -gt 0) {
            for ($i = 0; $i -lt $child.ClusterCount; $i++) {
                $cluster = [int]$child.StartCluster + $i
                $value = 0xFFF
                if ($i -lt ($child.ClusterCount - 1)) { $value = $cluster + 1 }
                Set-Fat12Entry -Fat $Fat -Index $cluster -Value $value
            }
        }
        if ($child.IsDirectory) { Set-FatChainsForNode -Node $child -Fat $Fat }
    }
}

function Write-FatDirectoryData {
    param(
        [object]$Node,
        [bool]$IsRoot,
        [int]$ParentCluster,
        [byte[]]$Image,
        [int]$FirstRootDirSector,
        [int]$FirstDataSector,
        [int]$BytesPerSector,
        [int]$ClusterSize,
        [int]$RootDirBytes,
        [int]$RootEntryCapacityBytes,
        [int]$DosTime,
        [int]$DosDate
    )
    $bytes = Get-FatDirectoryEntryBytes -Node $Node -IsRoot $IsRoot -ParentCluster $ParentCluster -DosTime $DosTime -DosDate $DosDate
    if ($IsRoot) {
        if ($bytes.Length -gt $RootEntryCapacityBytes) {
            throw ('El directorio raiz FAT excede su capacidad (' + $bytes.Length + ' > ' + $RootEntryCapacityBytes + ').')
        }
        $offset = $FirstRootDirSector * $BytesPerSector
        [Array]::Copy($bytes, 0, $Image, $offset, $bytes.Length)
    }
    else {
        $capacity = $Node.ClusterCount * $ClusterSize
        if ($bytes.Length -gt $capacity) { throw 'Los bytes de directorio FAT exceden su cadena de clusters.' }
        $offset = ($FirstDataSector * $BytesPerSector) + (($Node.StartCluster - 2) * $ClusterSize)
        [Array]::Copy($bytes, 0, $Image, $offset, $bytes.Length)
    }
    foreach ($child in $Node.Children) {
        if ($child.IsDirectory) {
            $childParent = 0
            if (-not $IsRoot) { $childParent = [int]$Node.StartCluster }
            Write-FatDirectoryData -Node $child -IsRoot $false -ParentCluster $childParent -Image $Image -FirstRootDirSector $FirstRootDirSector -FirstDataSector $FirstDataSector -BytesPerSector $BytesPerSector -ClusterSize $ClusterSize -RootDirBytes $RootDirBytes -RootEntryCapacityBytes $RootEntryCapacityBytes -DosTime $DosTime -DosDate $DosDate
        }
        else {
            if ($child.Size -gt 0) {
                $offset = ($FirstDataSector * $BytesPerSector) + (($child.StartCluster - 2) * $ClusterSize)
                [Array]::Copy($child.Bytes, 0, $Image, $offset, $child.Bytes.Length)
            }
        }
    }
}

function New-Fat12Image {
    <#
    Construye una imagen FAT12 completa a partir de un directorio staging.
    Usa geometria estandar de disquete 1.44 MB y, si el contenido no cabe, 2.88 MB.
    Devuelve un objeto con Geometry, Bytes, Files, Directories y NewImageSha256.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$SourceDirectory,
        [Parameter(Mandatory = $true)][string]$DestinationPath
    )
    $src = Trim-FullPath -Path $SourceDirectory
    if (-not (Test-Path -LiteralPath $src -PathType Container)) { throw ('No existe el directorio staging FAT: ' + $src) }
    $rootNode = Read-FatTreeNode -DirectoryPath $src -NodeName ''
    Initialize-FatDirectoryNames -Node $rootNode -IsRoot $true

    $fileCount = 0
    $dirCount = 0
    $stack = New-Object System.Collections.Stack
    $stack.Push($rootNode)
    while ($stack.Count -gt 0) {
        $n = $stack.Pop()
        foreach ($c in $n.Children) {
            if ($c.IsDirectory) { $dirCount++; $stack.Push($c) } else { $fileCount++ }
        }
    }

    $geometries = @(
        [ordered]@{ Name = 'FAT12-1.44MB'; BytesPerSector = 512; SectorsPerCluster = 1; ReservedSectors = 1; NumberOfFats = 2; RootEntryCount = 224; TotalSectors = 2880; Media = 0xF0; FatSizeSectors = 9; SectorsPerTrack = 18; NumberOfHeads = 2 },
        [ordered]@{ Name = 'FAT12-2.88MB'; BytesPerSector = 512; SectorsPerCluster = 2; ReservedSectors = 1; NumberOfFats = 2; RootEntryCount = 240; TotalSectors = 5760; Media = 0xF0; FatSizeSectors = 9; SectorsPerTrack = 36; NumberOfHeads = 2 }
    )
    $chosen = $null
    foreach ($g in $geometries) {
        $rootDirSectors = [int][math]::Ceiling(($g.RootEntryCount * 32.0) / $g.BytesPerSector)
        $firstRoot = [int]$g.ReservedSectors + ([int]$g.NumberOfFats * [int]$g.FatSizeSectors)
        $firstData = $firstRoot + $rootDirSectors
        $dataSectors = [int]$g.TotalSectors - $firstData
        $clusterCount = [int][math]::Floor($dataSectors / [int]$g.SectorsPerCluster)
        $clusterSize = [int]$g.BytesPerSector * [int]$g.SectorsPerCluster
        $required = Get-FatRequiredClusters -Node $rootNode -ClusterSize $clusterSize
        $fatCapacityEntries = [int][math]::Floor(([int]$g.FatSizeSectors * [int]$g.BytesPerSector * 2) / 3)
        if (($rootNode.EntryCount -le [int]$g.RootEntryCount) -and ($required -le $clusterCount) -and (($clusterCount + 2) -le $fatCapacityEntries) -and ($clusterCount -lt 4085)) {
            $chosen = [ordered]@{
                Name = $g.Name
                BytesPerSector = [int]$g.BytesPerSector
                SectorsPerCluster = [int]$g.SectorsPerCluster
                ReservedSectors = [int]$g.ReservedSectors
                NumberOfFats = [int]$g.NumberOfFats
                RootEntryCount = [int]$g.RootEntryCount
                TotalSectors = [int]$g.TotalSectors
                Media = [int]$g.Media
                FatSizeSectors = [int]$g.FatSizeSectors
                SectorsPerTrack = [int]$g.SectorsPerTrack
                NumberOfHeads = [int]$g.NumberOfHeads
                RootDirSectors = $rootDirSectors
                FirstRootDirSector = $firstRoot
                FirstDataSector = $firstData
                DataClusterCount = $clusterCount
                ClusterSize = $clusterSize
                RequiredClusters = $required
            }
            break
        }
    }
    if ($null -eq $chosen) {
        throw ('El contenido extraido no cabe en una imagen FAT12 de 1.44 MB ni 2.88 MB (requiere ' + $fileCount + ' archivos).')
    }
    $alloc = @{ Next = 2 }
    Set-FatDirectoryClusters -Node $rootNode -ClusterSize $chosen.ClusterSize -Alloc $alloc
    Set-FatFileClusters -Node $rootNode -ClusterSize $chosen.ClusterSize -Alloc $alloc
    $usedClusters = [int]$alloc['Next'] - 2
    if ($usedClusters -gt $chosen.DataClusterCount) {
        throw ('Asignacion FAT excede clusters disponibles (' + $usedClusters + ' > ' + $chosen.DataClusterCount + ').')
    }

    $totalBytes = $chosen.TotalSectors * $chosen.BytesPerSector
    $image = New-Object byte[] $totalBytes

    # Sector de arranque / BPB FAT12.
    $bs = New-Object byte[] 512
    $bs[0] = 0xEB
    $bs[1] = 0x3C
    $bs[2] = 0x90
    $oem = 'MSWIN4.1'
    for ($i = 0; $i -lt 8; $i++) { $bs[3 + $i] = [byte][char]$oem[$i] }
    Set-FatUInt16 -Bytes $bs -Offset 11 -Value $chosen.BytesPerSector
    $bs[13] = [byte]$chosen.SectorsPerCluster
    Set-FatUInt16 -Bytes $bs -Offset 14 -Value $chosen.ReservedSectors
    $bs[16] = [byte]$chosen.NumberOfFats
    Set-FatUInt16 -Bytes $bs -Offset 17 -Value $chosen.RootEntryCount
    Set-FatUInt16 -Bytes $bs -Offset 19 -Value $chosen.TotalSectors
    $bs[21] = [byte]$chosen.Media
    Set-FatUInt16 -Bytes $bs -Offset 22 -Value $chosen.FatSizeSectors
    Set-FatUInt16 -Bytes $bs -Offset 24 -Value $chosen.SectorsPerTrack
    Set-FatUInt16 -Bytes $bs -Offset 26 -Value $chosen.NumberOfHeads
    Set-FatUInt32 -Bytes $bs -Offset 28 -Value 0
    Set-FatUInt32 -Bytes $bs -Offset 32 -Value 0
    $bs[36] = 0x00
    $bs[37] = 0x00
    $bs[38] = 0x29
    Set-FatUInt32 -Bytes $bs -Offset 39 -Value 0x55454649
    $volLab = 'EFISYS     '
    for ($i = 0; $i -lt 11; $i++) { $bs[43 + $i] = [byte][char]$volLab[$i] }
    $fsType = 'FAT12   '
    for ($i = 0; $i -lt 8; $i++) { $bs[54 + $i] = [byte][char]$fsType[$i] }
    $bs[510] = 0x55
    $bs[511] = 0xAA
    [Array]::Copy($bs, 0, $image, 0, 512)

    $fatBytes = New-Object byte[] ($chosen.FatSizeSectors * $chosen.BytesPerSector)
    $fat0 = 0xF00 -bor [int]$chosen.Media
    Set-Fat12Entry -Fat $fatBytes -Index 0 -Value $fat0
    Set-Fat12Entry -Fat $fatBytes -Index 1 -Value 0xFFF
    Set-FatChainsForNode -Node $rootNode -Fat $fatBytes
    for ($f = 0; $f -lt $chosen.NumberOfFats; $f++) {
        $off = ($chosen.ReservedSectors + ($f * $chosen.FatSizeSectors)) * $chosen.BytesPerSector
        [Array]::Copy($fatBytes, 0, $image, $off, $fatBytes.Length)
    }

    $now = Get-Date
    $dosTime = (($now.Hour -band 0x1F) -shl 11) -bor (($now.Minute -band 0x3F) -shl 5) -bor (([int]($now.Second / 2)) -band 0x1F)
    $dosDate = (((($now.Year - 1980) -band 0x7F) -shl 9) -bor (($now.Month -band 0x0F) -shl 5) -bor ($now.Day -band 0x1F))
    $rootDirBytes = $chosen.RootDirSectors * $chosen.BytesPerSector
    $rootCapacityBytes = $chosen.RootEntryCount * 32
    Write-FatDirectoryData -Node $rootNode -IsRoot $true -ParentCluster 0 -Image $image -FirstRootDirSector $chosen.FirstRootDirSector -FirstDataSector $chosen.FirstDataSector -BytesPerSector $chosen.BytesPerSector -ClusterSize $chosen.ClusterSize -RootDirBytes $rootDirBytes -RootEntryCapacityBytes $rootCapacityBytes -DosTime $dosTime -DosDate $dosDate

    $destDir = Split-Path -Parent $DestinationPath
    if ($destDir -and -not (Test-Path -LiteralPath $destDir -PathType Container)) {
        [void](New-Item -ItemType Directory -Path $destDir -Force)
    }
    [System.IO.File]::WriteAllBytes($DestinationPath, $image)
    $sha = Get-RevivalFileHash -Path $DestinationPath -Algorithm SHA256
    return [pscustomobject]@{
        Geometry = $chosen.Name
        Bytes = $totalBytes
        Files = $fileCount
        Directories = $dirCount
        UsedClusters = $usedClusters
        NewImageSha256 = $sha
    }
}

# ============================================================================
# Inventario de KBs NVMe, drivers y estado
# ============================================================================

function Get-KbTokenRegex {
    param([string]$Kb)
    return ('(?i)(?<![A-Za-z0-9])' + [regex]::Escape($Kb) + '(?![0-9])')
}
function Test-X64NameToken {
    param([string]$Name)
    return ($Name -match '(?i)(^|[^A-Za-z0-9])(x64|amd64)([^A-Za-z0-9]|$)')
}
function Test-NonX64NameToken {
    param([string]$Name)
    return ($Name -match '(?i)(^|[^A-Za-z0-9])(x86|i386|ia64|arm|arm64|aarch64|wow64)([^A-Za-z0-9]|$)')
}

function Get-KbPackageCandidates {
    param(
        [Parameter(Mandatory = $true)][string]$Kb,
        [string[]]$SearchRoots = @(),
        [string[]]$ExplicitFiles = @(),
        [Parameter(Mandatory = $true)][string]$Root
    )
    $files = New-Object System.Collections.Generic.List[string]
    $seen = @{}
    foreach ($rootDir in @($SearchRoots)) {
        if ([string]::IsNullOrWhiteSpace($rootDir)) { continue }
        if (-not (Test-Path -LiteralPath $rootDir -PathType Container)) { continue }
        foreach ($f in @(Get-ChildItem -LiteralPath $rootDir -Recurse -File -Force -ErrorAction SilentlyContinue)) {
            if ($f.Extension -ine '.msu' -and $f.Extension -ine '.cab') { continue }
            $full = Trim-FullPath -Path $f.FullName
            $k = $full.ToLowerInvariant()
            if (-not $seen.ContainsKey($k)) { $seen[$k] = $true; $files.Add($full) }
        }
    }
    foreach ($ef in @($ExplicitFiles)) {
        if ([string]::IsNullOrWhiteSpace($ef)) { continue }
        if (-not (Test-Path -LiteralPath $ef -PathType Leaf)) { continue }
        $full = Trim-FullPath -Path $ef
        $k = $full.ToLowerInvariant()
        if (-not $seen.ContainsKey($k)) { $seen[$k] = $true; $files.Add($full) }
    }
    $kbRegex = Get-KbTokenRegex -Kb $Kb
    $candidates = New-Object System.Collections.Generic.List[object]
    $ignored = New-Object System.Collections.Generic.List[object]
    foreach ($file in @($files.ToArray() | Sort-Object)) {
        $name = [System.IO.Path]::GetFileName($file)
        if ($name -notmatch $kbRegex) { continue }
        if (Test-NonX64NameToken -Name $name) {
            $ignored.Add([ordered]@{ path = (Get-RelativePathFromRoot -Path $file -Root $Root); reason = 'el nombre contiene un token de arquitectura no x64' })
            continue
        }
        if (-not (Test-X64NameToken -Name $name)) {
            $ignored.Add([ordered]@{ path = (Get-RelativePathFromRoot -Path $file -Root $Root); reason = 'el nombre no contiene token x64/amd64' })
            continue
        }
        $fi = Get-Item -LiteralPath $file -Force
        $candidates.Add([ordered]@{
            PackageFile = $file
            RelativePath = (Get-RelativePathFromRoot -Path $file -Root $Root)
            FileName = $name
            Extension = $fi.Extension.ToLowerInvariant()
            Bytes = [long]$fi.Length
            Sha256 = ''
        })
    }
    return [pscustomobject]@{ Candidates = @($candidates.ToArray()); Ignored = @($ignored.ToArray()) }
}

function Test-RelativePathNonX64 {
    param([string]$RelativePath)
    foreach ($segment in ($RelativePath -split '[\\/]')) {
        if ($segment -match '(?i)^(x86|i386|ia64|arm|arm64|aarch64|win32|wow64)$') { return $true }
    }
    return $false
}

function Test-InfLikelyX64 {
    param([Parameter(Mandatory = $true)][string]$Path)
    try {
        $text = [System.IO.File]::ReadAllText($Path)
    }
    catch {
        return $false
    }
    if ($text -match '(?i)(NTamd64|NTx64|\bamd64\b)') { return $true }
    if ($text -match '(?i)NT(x86|ia64|arm|arm64)\b') { return $false }
    return $true
}

function Get-DriverSourceInfs {
    param(
        [Parameter(Mandatory = $true)][string]$CategoryRoot,
        [Parameter(Mandatory = $true)][string]$Category,
        [Parameter(Mandatory = $true)][string]$Root
    )
    $result = New-Object System.Collections.Generic.List[object]
    if (-not (Test-Path -LiteralPath $CategoryRoot -PathType Container)) { return }
    $catFull = Trim-FullPath -Path $CategoryRoot
    $seen = @{}
    $files = @(Get-ChildItem -LiteralPath $catFull -Recurse -File -Force -ErrorAction SilentlyContinue | Where-Object { $_.Extension -ieq '.inf' } | Sort-Object FullName)
    foreach ($f in $files) {
        $full = Trim-FullPath -Path $f.FullName
        $key = $full.ToLowerInvariant()
        if ($seen.ContainsKey($key)) { continue }
        $seen[$key] = $true
        $relCat = $full.Substring($catFull.Length).TrimStart([char[]]@('\', '/')).Replace('\', '/')
        $relRoot = Get-RelativePathFromRoot -Path $full -Root $Root
        if (Test-RelativePathNonX64 -RelativePath $relCat) {
            Write-Log ('[drivers] INF omitido por ruta no-x64: ' + $relRoot) 'INFO'
            continue
        }
        if (-not (Test-InfLikelyX64 -Path $full)) {
            Write-Log ('[drivers] INF omitido por arquitectura incompatible con x64: ' + $relRoot) 'WARN'
            continue
        }
        $result.Add([ordered]@{
            fullPath = $full
            relativePath = $relRoot
            relativeToCategory = $relCat
            category = $Category
            fileName = $f.Name
        })
    }
    return $result.ToArray()
}

function Test-ChromebookBootInfPath {
    param([Parameter(Mandatory = $true)][string]$RelativeToCategory)
    $r = $RelativeToCategory.Replace('\', '/').ToLowerInvariant()
    return ($r -match '(^|[\\/_\-. ])(emmc|sdhci|sdhc|mmc|ec|cros_ec|chromeos_ec|coolstar_ec)([\\/_\-.0-9]|$)') -or ($r -match '(coolstar|chromeos|cros|chromebook)[_\-. ]?ec([\\/_\-.0-9]|$)')
}

function Add-InfPlanEntry {
    param(
        [hashtable]$Map,
        [object]$Order,
        [object]$Inf,
        [string]$Target,
        [bool]$ForceAllowed
    )
    $key = ([string]$Inf.relativePath).ToLowerInvariant()
    if (-not $Map.ContainsKey($key)) {
        $rec = [ordered]@{
            inf = $Inf
            category = [string]$Inf.category
            forceAllowed = [bool]$ForceAllowed
            targets = (New-Object System.Collections.Generic.List[string])
        }
        $Map[$key] = $rec
        [void]$Order.Add($key)
    }
    elseif ($ForceAllowed) {
        $Map[$key].forceAllowed = $true
    }
    if (-not $Map[$key].targets.Contains($Target)) { [void]$Map[$key].targets.Add($Target) }
}

function Find-KbRecordIndex {
    param([object[]]$Records, [string]$Kb)
    for ($i = 0; $i -lt @($Records).Count; $i++) {
        $entry = @($Records)[$i]
        $id = ''
        if ($entry -is [string]) { $id = $entry }
        elseif ($entry -is [System.Collections.IDictionary]) { $id = [string](Get-PropValue $entry 'kb' '') }
        else { $id = [string](Get-PropValue $entry 'kb' '') }
        if ($id -ieq $Kb) { return $i }
    }
    return -1
}

function Test-KbRecordedForTarget {
    param([object]$Entry, [string]$Target)
    if ($null -eq $Entry) { return $false }
    # Fase 2 guarda integratedKbs como cadenas globales (p. ej. si el KB llego
    # como hotfix solo para install). Una cadena NO acredita que el destino
    # concreto boot2/install lo tenga: sin targets por imagen se devuelve false.
    if ($Entry -is [string]) { return $false }
    $targets = Get-PropValue $Entry 'targets' $null
    if ($null -eq $targets) { return $false }
    if ($targets -is [System.Collections.IDictionary]) {
        $t = Get-PropValue $targets $Target $null
        if ($null -eq $t) { return $false }
        if ($t -is [string]) { return ($t -ieq 'success') }
        $status = [string](Get-PropValue $t 'status' '')
        return ($status -ieq 'success')
    }
    foreach ($x in @($targets)) {
        if (([string]$x) -ieq $Target) { return $true }
    }
    return $false
}

function Get-KbInstalledInMountedImage {
    <#
    .SYNOPSIS
        Comprueba con DISM /Get-Packages si un KB figura realmente en la imagen montada.
    .OUTPUTS
        $true = paquete presente; $false = consulta correcta sin paquete;
        $null = no se pudo consultar (no se asume nada).
    #>
    param([string]$MountDir, [string]$Kb)
    $res = Invoke-DismSafe -Arguments @('/English', ('/Image:' + $MountDir), '/Get-Packages') -MaxAttempts 2
    if (-not $res.Success) {
        Write-Log ('No se pudo consultar /Get-Packages en ' + $MountDir + ' para verificar ' + $Kb + ' (codigo ' + $res.ExitCode + '). No se asumira que este aplicado.') 'WARN'
        return $null
    }
    $text = (@($res.Output | ForEach-Object { [string]$_ }) -join "`n")
    if ($text -match ('(?i)(?:^|[^A-Z0-9])' + [regex]::Escape($Kb) + '(?!\d)')) { return $true }
    return $false
}

function Set-KbTargetSuccess {
    param(
        [object]$State,
        [string]$Kb,
        [object]$Plan,
        [string]$Target,
        [int]$ExitCode,
        [int]$Attempts,
        [string]$Detail
    )
    $list = New-Object System.Collections.Generic.List[object]
    foreach ($x in @(Get-StateList -State $State -Key 'integratedKbs')) { $list.Add($x) }
    $idx = Find-KbRecordIndex -Records $list.ToArray() -Kb $Kb
    $rec = $null
    if ($idx -ge 0 -and $list[$idx] -is [System.Collections.IDictionary]) {
        $rec = $list[$idx]
    }
    else {
        $pkg = $Plan.Package
        $rec = [ordered]@{
            kb = $Kb
            architecture = 'x64'
            source = [string]$pkg.RelativePath
            sha256 = [string]$pkg.Sha256
            packageType = [string]$pkg.Extension
            cabFile = [string]$pkg.CabName
            cabSha256 = [string]$pkg.CabSha256
            targets = [ordered]@{}
            result = 'pending'
            updatedAt = ''
        }
        if ($idx -ge 0) { $list[$idx] = $rec } else { $list.Add($rec); $idx = $list.Count - 1 }
    }
    $targets = Get-PropValue $rec 'targets' $null
    if (-not ($targets -is [System.Collections.IDictionary])) { $targets = [ordered]@{} }
    $targets[$Target] = [ordered]@{
        status = 'success'
        exitCode = $ExitCode
        attempts = $Attempts
        detail = $Detail
        integratedAt = (Get-RevivalUtcTimestamp)
    }
    $rec['targets'] = $targets
    if ((Test-KbRecordedForTarget -Entry $rec -Target 'boot2') -and (Test-KbRecordedForTarget -Entry $rec -Target 'install')) {
        $rec['result'] = 'success'
        $rec['integratedAt'] = (Get-RevivalUtcTimestamp)
    }
    else { $rec['result'] = 'partial' }
    $rec['updatedAt'] = (Get-RevivalUtcTimestamp)
    $list[$idx] = $rec
    $State['integratedKbs'] = @($list.ToArray())
}

function Find-DriverRecordIndex {
    param([object[]]$Records, [string]$RelativePath)
    $arr = @($Records)
    for ($i = 0; $i -lt $arr.Count; $i++) {
        $entry = $arr[$i]
        if ($entry -is [System.Collections.IDictionary]) {
            $rp = [string](Get-PropValue $entry 'relativePath' '')
            if ($rp -ieq $RelativePath) { return $i }
        }
    }
    return -1
}

function Get-DriverTargetStatus {
    param([object]$Record, [string]$Target)
    if ($null -eq $Record) { return '' }
    $results = Get-PropValue $Record 'results' $null
    if (-not ($results -is [System.Collections.IDictionary])) { return '' }
    $t = Get-PropValue $results $Target $null
    if ($null -eq $t) { return '' }
    return [string](Get-PropValue $t 'status' '')
}

function Set-DriverTargetResult {
    param(
        [object]$State,
        [object]$Inf,
        [string]$Target,
        [object]$StatusObject
    )
    $list = New-Object System.Collections.Generic.List[object]
    foreach ($x in @(Get-StateList -State $State -Key 'integratedDrivers')) { $list.Add($x) }
    $idx = Find-DriverRecordIndex -Records $list.ToArray() -RelativePath ([string]$Inf.relativePath)
    $rec = $null
    if ($idx -ge 0) { $rec = $list[$idx] }
    else {
        $rec = [ordered]@{
            relativePath = [string]$Inf.relativePath
            category = [string]$Inf.category
            architecture = 'x64'
            results = [ordered]@{}
            result = 'pending'
            updatedAt = ''
        }
        $list.Add($rec)
        $idx = $list.Count - 1
    }
    $results = Get-PropValue $rec 'results' $null
    if (-not ($results -is [System.Collections.IDictionary])) { $results = [ordered]@{} }
    $results[$Target] = $StatusObject
    $rec['results'] = $results
    $allSuccess = $true
    foreach ($k in @($results.Keys)) {
        $st = [string](Get-PropValue $results[$k] 'status' '')
        if ($st -ne 'success') { $allSuccess = $false; break }
    }
    if ($allSuccess) { $rec['result'] = 'success' } else { $rec['result'] = 'partial' }
    $rec['updatedAt'] = (Get-RevivalUtcTimestamp)
    $list[$idx] = $rec
    $State['integratedDrivers'] = @($list.ToArray())
}

function Test-DismSignatureFailure {
    param([object]$Result)
    if ($null -eq $Result) { return $false }
    $text = ''
    if ($Result.Output) { $text = (@($Result.Output) -join "`n") }
    $pattern = '(?i)(not digitally signed|is not signed|driver signature|digital signature|certificate|signature verification|signature is|invalid signature|hash for the file is not present|catalog file|0x800f024[0-9a-f]|0x800f022[0-9a-f]|0xe000024[0-9a-f])'
    if ($text -match $pattern) { return $true }
    $sigCodes = @(-2146500249, -2146500213, -2146500203, -2146500222, -536870347)
    foreach ($c in $sigCodes) { if ([int]$Result.ExitCode -eq $c) { return $true } }
    return $false
}

function Get-MountedWimEntries {
    $res = Invoke-DismSafe -Arguments @('/English', '/Get-MountedWimInfo') -MaxAttempts 1
    if (-not $res.Success) {
        $tail = (@($res.Output | Select-Object -Last 8) -join ' | ')
        throw ('No se pudo consultar DISM /Get-MountedWimInfo (codigo ' + $res.ExitCode + '): ' + $tail)
    }
    $entries = New-Object System.Collections.Generic.List[object]
    $cur = $null
    foreach ($line in @($res.Output)) {
        if ($line -match '^\s*(Mount Dir|Directorio de montaje)\s*:\s*(.+?)\s*$') {
            if ($null -ne $cur) { $entries.Add($cur) }
            $cur = [ordered]@{ mountDir = $Matches[2]; imageFile = ''; imageIndex = -1; status = '' }
            continue
        }
        if ($null -eq $cur) { continue }
        if ($line -match '^\s*(Image File|Archivo de imagen)\s*:\s*(.+?)\s*$') { $cur.imageFile = $Matches[2]; continue }
        if ($line -match '^\s*(Image Index|Indice de imagen|\u00cdndice de imagen)\s*:\s*(\d+)\s*$') { $cur.imageIndex = [int]$Matches[2]; continue }
        if ($line -match '^\s*(Status|Estado)\s*:\s*(.+?)\s*$') { $cur.status = $Matches[2]; continue }
    }
    if ($null -ne $cur) { $entries.Add($cur) }
    return ,$entries.ToArray()
}

function Assert-MountedImage {
    param(
        [object[]]$Entries,
        [string]$TargetLabel,
        [string]$MountDir,
        [int]$ExpectedIndex,
        [string]$ExpectedWim,
        [string[]]$DismOutput
    )
    $md = Trim-FullPath -Path $MountDir
    $found = $null
    foreach ($e in @($Entries)) {
        if ((Trim-FullPath -Path ([string]$e['mountDir'])) -ieq $md) { $found = $e; break }
    }
    if ($null -eq $found) {
        throw ('DISM no informa una imagen montada en ' + $mountDir + ' (' + $TargetLabel + '). Verifique que la Fase 1 siga activa y no ejecute /Cleanup-Wim.')
    }
    if ([int]$found['imageIndex'] -ne $ExpectedIndex) {
        throw ('El montaje ' + $mountDir + ' (' + $TargetLabel + ') corresponde al indice ' + $found['imageIndex'] + ', se esperaba ' + $ExpectedIndex + '.')
    }
    if ($ExpectedWim) {
        $ew = Trim-FullPath -Path $ExpectedWim
        $actualWim = [string]$found['imageFile']
        if ([string]::IsNullOrWhiteSpace($actualWim)) {
            throw ('DISM no informo el WIM montado en ' + $mountDir + ' (' + $TargetLabel + ').')
        }
        if ((Trim-FullPath -Path $actualWim) -ine $ew) {
            throw ('El montaje ' + $MountDir + ' (' + $TargetLabel + ') usa ' + $actualWim + ', se esperaba ' + $ew + '.')
        }
    }
}

# ============================================================================
# Flujo principal
# ============================================================================

$overallFailure = $null
$resultSummary = $null
$state = $null
$statePath = ''
$root = ''

try {
    Assert-Administrator -Reason 'La Fase 3 modifica imagenes WIM montadas y necesita permisos elevados.'
    $root = Get-RevivalRoot
    $workRoot = Join-Path $root 'work'
    $statePath = Join-Path $workRoot 'build_state.json'
    $extractRoot = [System.IO.Path]::GetFullPath((Join-Path $workRoot 'extract'))
    $script:ExtractRoot = $extractRoot

    $cfg = Get-RevivalConfig
    if (-not (Test-Path -LiteralPath $statePath -PathType Leaf)) {
        throw ('No existe work\build_state.json: ' + $statePath + '. Ejecute primero la Fase 1.')
    }
    $stateRaw = Read-RevivalJson -Path $statePath
    $state = ConvertTo-StateNode -Value $stateRaw

    # --- Validacion de estado, configuracion y montajes ---------------------
    $phaseNow = [string](Get-PropValue $state 'phase' '')
    # Encadenado estricto: 01 deja 'prepared' y 02 deja 'updates-integrated'.
    # La Fase 3 solo puede ejecutarse sobre el resultado de Fase 2.
    if ($phaseNow -eq 'drivers-injected') {
        throw ('La Fase 3 ya fue completada: state.phase=''drivers-injected''. No se vuelve a ejecutar; las fases posteriores deben continuar desde aqui.')
    }
    $doneBefore = @(Get-PropValue $state 'completedPhases' @())
    if ($phaseNow -ne 'updates-integrated' -or @($doneBefore | Where-Object { [string]$_ -eq 'updates' }).Count -eq 0) {
        throw ('Estado incompatible para la Fase 3: se esperaba phase=''updates-integrated'' con la Fase 2 completada y se encontro phase=''' + $phaseNow + '''. Ejecute 01_prepare_env.ps1 y 02_integrate_updates.ps1; no se omite el parchado obligatorio.')
    }
    $cfgArch = [string](Get-PropValue $cfg 'architecture' '')
    if ($cfgArch -ine 'amd64') { throw ('config.architecture debe ser amd64 para la Fase 3; se leyo: ' + $cfgArch) }
    $stateArch = [string](Get-PropValue $state 'architecture' '')
    if ($stateArch -ine 'amd64') { throw ('state.architecture debe ser amd64 para la Fase 3; se leyo: ' + $stateArch) }

    $enableChromebook = [bool](Get-PropValue $cfg 'enableChromebookDrivers' $false)
    $enableAcpi = [bool](Get-PropValue $cfg 'enableAcpiPatch' $false)
    $enableUefi = [bool](Get-PropValue $cfg 'enableUefiSeven' $false)

    $updatesRoot = Join-Path $root 'sources\updates'
    $driversRoot = Join-Path $root 'sources\drivers'
    $uefiRoot = Join-Path $root 'sources\uefi'
    $expectedBoot1 = Join-Path $workRoot 'mount_boot1'
    $expectedBoot2 = Join-Path $workRoot 'mount_boot2'
    $expectedInstall = Join-Path $workRoot 'mount_install'
    $statePaths = Get-PropValue $state 'paths' $null

    $pathChecks = @(
        [pscustomobject]@{ Key = 'mountBoot1'; Expected = $expectedBoot1 },
        [pscustomobject]@{ Key = 'mountBoot2'; Expected = $expectedBoot2 },
        [pscustomobject]@{ Key = 'mountInstall'; Expected = $expectedInstall }
    )
    foreach ($pc in $pathChecks) {
        $sv = [string](Get-PropValue $statePaths $pc.Key '')
        if (-not [string]::IsNullOrWhiteSpace($sv)) {
            $actual = Trim-FullPath -Path $sv
            $expected = Trim-FullPath -Path $pc.Expected
            if ($actual -ine $expected) {
                throw ('state.paths.' + $pc.Key + ' no coincide con la ruta fija de la Fase 3. Estado: ' + $actual + '; esperado: ' + $expected)
            }
        }
    }

    $isoValue = [string](Get-PropValue $statePaths 'isoExtracted' '')
    if (-not [string]::IsNullOrWhiteSpace($isoValue)) { $isoDir = Trim-FullPath -Path $isoValue }
    else { $isoDir = [System.IO.Path]::GetFullPath((Join-Path $workRoot 'iso_extracted')) }
    if (-not (Test-Path -LiteralPath $isoDir -PathType Container)) { throw ('No existe el directorio del medio extraido: ' + $isoDir) }
    if (-not (Test-PathWithin -Child $isoDir -Parent $root)) { throw ('isoExtracted esta fuera de la raiz del proyecto: ' + $isoDir) }

    $mountBoot1 = $expectedBoot1
    $mountBoot2 = $expectedBoot2
    $mountInstall = $expectedInstall
    $mountChecks = @(
        [pscustomobject]@{ Label = 'boot1'; MountDir = $mountBoot1; Index = 1; Sentinel = 'Windows\System32\config\SYSTEM' },
        [pscustomobject]@{ Label = 'boot2'; MountDir = $mountBoot2; Index = 2; Sentinel = 'Windows\System32\config\SYSTEM' },
        [pscustomobject]@{ Label = 'install'; MountDir = $mountInstall; Index = 1; Sentinel = 'Windows\System32\config\SOFTWARE' }
    )
    foreach ($mc in $mountChecks) {
        if (-not (Test-Path -LiteralPath $mc.MountDir -PathType Container)) {
            throw ('No existe el montaje ' + $mc.Label + ': ' + $mc.MountDir + '. Ejecute la Fase 1 y no desmonte las imagenes antes de la Fase 3.')
        }
        if (@(Get-ChildItem -LiteralPath $mc.MountDir -Force -ErrorAction SilentlyContinue).Count -eq 0) {
            throw ('El montaje ' + $mc.Label + ' esta vacio: ' + $mc.MountDir + '.')
        }
        if (-not (Test-Path -LiteralPath (Join-Path $mc.MountDir $mc.Sentinel) -PathType Leaf)) {
            throw ('El montaje ' + $mc.Label + ' no parece una imagen Windows valida: falta ' + $mc.Sentinel + ' en ' + $mc.MountDir)
        }
    }

    $dismExe = Get-DismExecutable
    if (-not $dismExe) { throw 'No se encontro dism.exe ni en la ruta ADK configurada ni en System32.' }
    Set-RevivalDismExecutable -Path $dismExe
    Write-Log ('DISM: ' + $dismExe) 'INFO'
    $mountedEntries = Get-MountedWimEntries
    $bootWimExpected = [string](Get-PropValue $statePaths 'bootWim' '')
    $installWimExpected = [string](Get-PropValue $statePaths 'installWim' '')
    Assert-MountedImage -Entries $mountedEntries -TargetLabel 'boot1' -MountDir $mountBoot1 -ExpectedIndex 1 -ExpectedWim $bootWimExpected -DismOutput @()
    Assert-MountedImage -Entries $mountedEntries -TargetLabel 'boot2' -MountDir $mountBoot2 -ExpectedIndex 2 -ExpectedWim $bootWimExpected -DismOutput @()
    Assert-MountedImage -Entries $mountedEntries -TargetLabel 'install' -MountDir $mountInstall -ExpectedIndex 1 -ExpectedWim $installWimExpected -DismOutput @()
    Write-Log 'Montajes verificados: boot1 (indice 1), boot2 (indice 2) e install (indice 1).' 'OK'
    Write-Log ('Estado leido: phase=' + $phaseNow + ', locale=' + [string](Get-PropValue $state 'locale' '') + ', edicion=' + [string](Get-PropValue $state 'editionName' '')) 'INFO'
    Write-Log ('Opciones: IncludeLanInSetup=' + [bool]$IncludeLanInSetup + ', SkipMissingDrivers=' + [bool]$SkipMissingDrivers + ', AllowMissingNvmePackage=' + [bool]$AllowMissingNvmePackage) 'INFO'

    $sevenZip = Resolve-SevenZipPath -Config $cfg
    $expandExe = Resolve-ExpandPath
    if ($sevenZip) { Write-Log ('7-Zip: ' + $sevenZip) 'DEBUG' } else { Write-Log '7-Zip no esta disponible en la ruta configurada, PATH ni ubicaciones estandar.' 'WARN' }
    if ($expandExe) { Write-Log ('expand.exe: ' + $expandExe) 'DEBUG' } else { Write-Log 'expand.exe no esta disponible.' 'WARN' }

    $missingDrivers = New-Object System.Collections.Generic.List[object]
    $missingKbs = New-Object System.Collections.Generic.List[object]
    $fatalProblems = New-Object System.Collections.Generic.List[object]

    # --- Rutas extra de paquetes NVMe ---------------------------------------
    $extraKbRoots = New-Object System.Collections.Generic.List[string]
    $extraKbFiles = New-Object System.Collections.Generic.List[string]
    foreach ($np in @($NvmePackage)) {
        if ([string]::IsNullOrWhiteSpace($np)) { continue }
        $npFull = ''
        try { $npFull = Resolve-RevivalPath -Path $np }
        catch {
            $fatalProblems.Add([ordered]@{ Component = 'KB NVMe'; Path = $np; Reason = ('ruta de -NvmePackage invalida: ' + $_.Exception.Message) })
            continue
        }
        if (-not (Test-Path -LiteralPath $npFull)) {
            $fatalProblems.Add([ordered]@{ Component = 'KB NVMe'; Path = $npFull; Reason = 'la ruta indicada en -NvmePackage no existe.' })
            continue
        }
        $item = Get-Item -LiteralPath $npFull -Force
        if ($item.PSIsContainer) { $extraKbRoots.Add($npFull) }
        else {
            if ($item.Extension -ine '.msu' -and $item.Extension -ine '.cab') {
                $fatalProblems.Add([ordered]@{ Component = 'KB NVMe'; Path = $npFull; Reason = '-NvmePackage debe ser un archivo .msu/.cab o una carpeta.' })
            }
            else { $extraKbFiles.Add($npFull) }
        }
    }
    $kbSearchRoots = New-Object System.Collections.Generic.List[string]
    $kbSearchRoots.Add($updatesRoot)
    foreach ($r in $extraKbRoots.ToArray()) { $kbSearchRoots.Add($r) }

    # --- Inventario de KBs NVMe ---------------------------------------------
    $requiredKbs = @('KB2990941', 'KB3087873')
    $kbPlans = New-Object System.Collections.Generic.List[object]
    $kbRecordsExisting = @(Get-StateList -State $state -Key 'integratedKbs')
    Write-Log ('Inventariando KB NVMe en sources\updates y rutas extra...') 'STEP'
    foreach ($kb in $requiredKbs) {
        $idx = Find-KbRecordIndex -Records $kbRecordsExisting -Kb $kb
        $entry = $null
        if ($idx -ge 0) { $entry = $kbRecordsExisting[$idx] }
        $bootDone = $false
        $installDone = $false
        if ($null -ne $entry) {
            $bootDone = Test-KbRecordedForTarget -Entry $entry -Target 'boot2'
            $installDone = Test-KbRecordedForTarget -Entry $entry -Target 'install'
        }
        # El estado puede ser legado (cadenas de Fase 2) o no coincidir con el WIM.
        # Solo se omite un destino si el paquete se observa de verdad en esa imagen.
        if ($bootDone) {
            $actualBoot = Get-KbInstalledInMountedImage -MountDir $mountBoot2 -Kb $kb
            if ($actualBoot -ne $true) {
                Write-Log ('KB ' + $kb + ': el estado lo daba por integrado en boot2 pero la consulta real no lo confirma; se aplicara en boot2.') 'WARN'
                $bootDone = $false
            }
        }
        if ($installDone) {
            $actualInstall = Get-KbInstalledInMountedImage -MountDir $mountInstall -Kb $kb
            if ($actualInstall -ne $true) {
                Write-Log ('KB ' + $kb + ': el estado lo daba por integrado en install pero la consulta real no lo confirma; se aplicara en install.') 'WARN'
                $installDone = $false
            }
        }
        if ($bootDone -and $installDone) {
            $kbPlans.Add([ordered]@{ Kb = $kb; AlreadyIntegrated = $true; Missing = $false; BootDone = $bootDone; InstallDone = $installDone; Package = $null })
            Write-Log ('KB ' + $kb + ': ya figura integrado para boot2 e install en el estado; se omite.') 'OK'
            continue
        }
        $search = Get-KbPackageCandidates -Kb $kb -SearchRoots @($kbSearchRoots.ToArray()) -ExplicitFiles @($extraKbFiles.ToArray()) -Root $root
        $ignored = @($search.Ignored)
        $candidates = @($search.Candidates)
        foreach ($ig in $ignored) { Write-Log ('KB ' + $kb + ': candidato ignorado ' + $ig.path + ' (' + $ig.reason + ')') 'INFO' }
        if ($candidates.Count -eq 0) {
            $details = New-Object System.Collections.Generic.List[string]
            if ($ignored.Count -gt 0) {
                foreach ($ig in $ignored) { $details.Add(('ignorado: ' + $ig.path + ' -> ' + $ig.reason)) }
            }
            else { $details.Add('No hay archivos .msu/.cab con el KB en las rutas de busqueda.') }
            $missingKbs.Add([ordered]@{
                Component = ('KB ' + $kb)
                Path = ($kbSearchRoots.ToArray() -join '; ')
                Reason = 'No se encontro paquete x64 valido (.msu/.cab) para integrar.'
                Details = @($details.ToArray())
            })
            $kbPlans.Add([ordered]@{ Kb = $kb; AlreadyIntegrated = $false; Missing = $true; BootDone = $bootDone; InstallDone = $installDone; Package = $null })
            continue
        }
        foreach ($c in $candidates) { $c.Sha256 = Get-RevivalFileHash -Path $c.PackageFile -Algorithm SHA256 }
        $distinct = @($candidates | Sort-Object Sha256 -Unique)
        if ($distinct.Count -gt 1) {
            $details = New-Object System.Collections.Generic.List[string]
            foreach ($c in @($candidates | Sort-Object RelativePath)) { $details.Add($c.RelativePath + ' (sha256 ' + $c.Sha256 + ')') }
            $fatalProblems.Add([ordered]@{
                Component = ('KB ' + $kb)
                Path = ($kbSearchRoots.ToArray() -join '; ')
                Reason = 'Hay varios paquetes x64 distintos para el mismo KB; indique la ruta correcta con -NvmePackage y retire la ambigua.'
                Details = @($details.ToArray())
            })
            $kbPlans.Add([ordered]@{ Kb = $kb; AlreadyIntegrated = $false; Missing = $false; Ambiguous = $true; BootDone = $bootDone; InstallDone = $installDone; Package = $null })
            continue
        }
        $selected = @($candidates | Sort-Object RelativePath)[0]
        if (-not (Test-CabinetHeader -Path $selected.PackageFile)) {
            $fatalProblems.Add([ordered]@{ Component = ('KB ' + $kb); Path = $selected.RelativePath; Reason = 'El archivo no tiene cabecera de contenedor CAB/MSU valida (MSCF).' })
            $kbPlans.Add([ordered]@{ Kb = $kb; AlreadyIntegrated = $false; Missing = $false; Invalid = $true; BootDone = $bootDone; InstallDone = $installDone; Package = $selected })
            continue
        }
        $plan = [ordered]@{
            Kb = $kb
            AlreadyIntegrated = $false
            Missing = $false
            Ambiguous = $false
            Invalid = $false
            BootDone = $bootDone
            InstallDone = $installDone
            Package = $selected
            CabPath = ''
            CabName = ''
            CabSha256 = ''
            ExtractDir = ''
        }
        $kbPlans.Add($plan)
        Write-Log ('KB ' + $kb + ': seleccionado ' + $selected.RelativePath + ' (' + $selected.Bytes + ' bytes, sha256 ' + $selected.Sha256 + ')') 'OK'
    }

    # --- Inventario de drivers por categoria --------------------------------
    Write-Log 'Inventariando drivers en sources\drivers...' 'STEP'
    $infPlanMap = @{}
    $infOrder = New-Object System.Collections.Generic.List[string]
    $driverPlans = New-Object System.Collections.Generic.List[object]

    $baseCategories = @('usb3', 'nvme', 'ahci', 'lan', 'wifi')
    # optionalcats-2026-12-18: categorias que pueden faltar sin abortar ni requerir -SkipMissingDrivers
    # (NVMe lo cubre KB2990941 nativo, AHCI lo trae Win7 (msahci), LAN/Wi-Fi los instala SDIO del ModPack).
    $optionalDriverCategories = @(@(Get-PropValue $cfg 'optionalDriverCategories' @()) | ForEach-Object { ([string]$_).ToLowerInvariant() })
    foreach ($cat in $baseCategories) {
        $catRoot = Join-Path $driversRoot $cat
        $infs = @(Get-DriverSourceInfs -CategoryRoot $catRoot -Category $cat -Root $root)
        $plan = [ordered]@{
            Category = $cat
            Root = $catRoot
            RelativeRoot = ('sources/drivers/' + $cat)
            AllInfs = $infs
            BootInfs = @()
            Convention = 'categoria completa'
            MissingAll = $false
            MissingBoot = $false
            ForceAllowed = $false
            BootTargets = @()
        }
        if ($infs.Count -eq 0 -and ($optionalDriverCategories -contains $cat)) {
            $plan['MissingAll'] = $true
            $driverPlans.Add($plan)
            Write-Log ('Categoria ' + $cat + ': sin INF x64; es opcional por config (optionalDriverCategories), se continua sin ella.') 'INFO'
            continue
        }
        if ($infs.Count -eq 0) {
            $plan['MissingAll'] = $true
            $missingDrivers.Add([ordered]@{
                Component = ('drivers/' + $cat)
                Path = ('sources/drivers/' + $cat)
                Reason = 'La categoria requerida no existe o no contiene ningun .inf x64 compatible.'
            })
            $driverPlans.Add($plan)
            Write-Log ('Categoria ' + $cat + ': SIN INF x64 compatibles.') 'WARN'
            continue
        }
        switch ($cat) {
            'usb3' {
                $plan['ForceAllowed'] = $true
                $plan['BootInfs'] = $infs
                $plan['BootTargets'] = @('boot1', 'boot2')
                foreach ($inf in $infs) {
                    Add-InfPlanEntry -Map $infPlanMap -Order $infOrder -Inf $inf -Target 'boot1' -ForceAllowed $true
                    Add-InfPlanEntry -Map $infPlanMap -Order $infOrder -Inf $inf -Target 'boot2' -ForceAllowed $true
                    Add-InfPlanEntry -Map $infPlanMap -Order $infOrder -Inf $inf -Target 'install' -ForceAllowed $true
                }
            }
            'nvme' {
                $plan['ForceAllowed'] = $true
                $plan['BootInfs'] = $infs
                $plan['BootTargets'] = @('boot1', 'boot2')
                foreach ($inf in $infs) {
                    Add-InfPlanEntry -Map $infPlanMap -Order $infOrder -Inf $inf -Target 'boot1' -ForceAllowed $true
                    Add-InfPlanEntry -Map $infPlanMap -Order $infOrder -Inf $inf -Target 'boot2' -ForceAllowed $true
                    Add-InfPlanEntry -Map $infPlanMap -Order $infOrder -Inf $inf -Target 'install' -ForceAllowed $true
                }
            }
            'ahci' {
                $plan['BootInfs'] = $infs
                $plan['BootTargets'] = @('boot1', 'boot2')
                foreach ($inf in $infs) {
                    Add-InfPlanEntry -Map $infPlanMap -Order $infOrder -Inf $inf -Target 'boot1' -ForceAllowed $false
                    Add-InfPlanEntry -Map $infPlanMap -Order $infOrder -Inf $inf -Target 'boot2' -ForceAllowed $false
                    Add-InfPlanEntry -Map $infPlanMap -Order $infOrder -Inf $inf -Target 'install' -ForceAllowed $false
                }
            }
            'lan' {
                foreach ($inf in $infs) {
                    Add-InfPlanEntry -Map $infPlanMap -Order $infOrder -Inf $inf -Target 'install' -ForceAllowed $false
                    if ([bool]$IncludeLanInSetup) {
                        Add-InfPlanEntry -Map $infPlanMap -Order $infOrder -Inf $inf -Target 'boot2' -ForceAllowed $false
                    }
                }
                if ([bool]$IncludeLanInSetup) {
                    $plan['BootInfs'] = $infs
                    $plan['BootTargets'] = @('boot2')
                }
            }
            'wifi' {
                foreach ($inf in $infs) {
                    Add-InfPlanEntry -Map $infPlanMap -Order $infOrder -Inf $inf -Target 'install' -ForceAllowed $false
                }
            }
        }
        $driverPlans.Add($plan)
        $targetsText = $cat + ' segun politica'
        if (@('usb3', 'nvme', 'ahci') -contains $cat) { $targetsText = 'boot1,boot2,install' }
        Write-Log ('Categoria ' + $cat + ': ' + $infs.Count + ' INF x64; destinos=' + $targetsText) 'INFO'
    }

    if ($enableChromebook) {
        $cat = 'chromebook'
        $catRoot = Join-Path $driversRoot $cat
        $allInfs = @(Get-DriverSourceInfs -CategoryRoot $catRoot -Category $cat -Root $root)
        $bootDir = Join-Path $catRoot 'boot'
        $systemDir = Join-Path $catRoot 'system'
        $hasBootDir = Test-Path -LiteralPath $bootDir -PathType Container
        $hasSystemDir = Test-Path -LiteralPath $systemDir -PathType Container
        $bootInfs = @()
        $convention = ''
        if ($allInfs.Count -gt 0) {
            if ($hasBootDir) {
                $convention = 'subcarpetas: boot1/boot2 solo chromebook/boot; install todo chromebook (boot+system+resto)'
                $bootInfs = @($allInfs | Where-Object { $_.relativeToCategory -match '^(?i:boot)(/|$)' })
            }
            else {
                $convention = 'plana (sin carpeta boot): boot1/boot2 por filtro conservador emmc/sdhci/ec; install todo chromebook'
                $bootInfs = @($allInfs | Where-Object { Test-ChromebookBootInfPath -RelativeToCategory $_.relativeToCategory })
            }
        }
        $plan = [ordered]@{
            Category = $cat
            Root = $catRoot
            RelativeRoot = ('sources/drivers/' + $cat)
            AllInfs = $allInfs
            BootInfs = $bootInfs
            Convention = $convention
            MissingAll = $false
            MissingBoot = $false
            ForceAllowed = $true
            BootTargets = @('boot1', 'boot2')
            HasBootDir = $hasBootDir
            HasSystemDir = $hasSystemDir
        }
        if ($allInfs.Count -eq 0) {
            $plan['MissingAll'] = $true
            $missingDrivers.Add([ordered]@{
                Component = 'drivers/chromebook'
                Path = 'sources/drivers/chromebook'
                Reason = 'enableChromebookDrivers=true pero la categoria no existe o no contiene ningun .inf x64 compatible.'
            })
        }
        else {
            foreach ($inf in $allInfs) {
                Add-InfPlanEntry -Map $infPlanMap -Order $infOrder -Inf $inf -Target 'install' -ForceAllowed $true
            }
            if ($bootInfs.Count -eq 0) {
                $plan['MissingBoot'] = $true
                $reason = 'Sin esenciales de arranque eMMC/SDHCI/EC. '
                if ($hasBootDir) { $reason += 'chromebook\boot existe pero no contiene .inf x64.' }
                else { $reason += 'No existe chromebook\boot y el filtro conservador no encontro coincidencias.' }
                $details = New-Object System.Collections.Generic.List[string]
                $details.Add('Cree sources\drivers\chromebook\boot con los INF esenciales o use -SkipMissingDrivers asumiendo la advertencia.')
                $missingDrivers.Add([ordered]@{
                    Component = 'drivers/chromebook/boot'
                    Path = 'sources/drivers/chromebook/boot (o filtro emmc/sdhci/ec)'
                    Reason = $reason
                    Details = @($details.ToArray())
                })
            }
            else {
                foreach ($inf in $bootInfs) {
                    Add-InfPlanEntry -Map $infPlanMap -Order $infOrder -Inf $inf -Target 'boot1' -ForceAllowed $true
                    Add-InfPlanEntry -Map $infPlanMap -Order $infOrder -Inf $inf -Target 'boot2' -ForceAllowed $true
                }
            }
        }
        $driverPlans.Add($plan)
        Write-Log ('Categoria chromebook: ' + $allInfs.Count + ' INF x64 total; ' + $bootInfs.Count + ' esenciales de boot. Convencion: ' + $convention) 'INFO'
    }
    else {
        Write-Log 'enableChromebookDrivers=false: sources\drivers\chromebook no se exige ni se inyecta.' 'INFO'
    }

    # --- Inventario ACPI -----------------------------------------------------
    $acpiPlan = [ordered]@{
        Enabled = [bool]$enableAcpi
        SourcePath = [System.IO.Path]::GetFullPath((Join-Path $driversRoot 'acpi\acpi.sys'))
        SourceRel = 'sources/drivers/acpi/acpi.sys'
        TargetPath = [System.IO.Path]::GetFullPath((Join-Path $mountInstall 'Windows\System32\drivers\acpi.sys'))
        TargetRel = 'work/mount_install/Windows/System32/drivers/acpi.sys'
        BackupPath = [System.IO.Path]::GetFullPath((Join-Path $workRoot 'backups\acpi\acpi.sys'))
        BackupRel = 'work/backups/acpi/acpi.sys'
        Missing = $false
    }
    if ($enableAcpi) {
        if (-not (Test-Path -LiteralPath $acpiPlan.SourcePath -PathType Leaf)) {
            $acpiPlan['Missing'] = $true
            $missingDrivers.Add([ordered]@{
                Component = 'acpi/acpi.sys'
                Path = $acpiPlan.SourceRel
                Reason = 'enableAcpiPatch=true pero falta el acpi.sys x64 parchado aportado por el usuario.'
            })
        }
        elseif (-not (Test-PeAmd64 -Path $acpiPlan.SourcePath)) {
            $fatalProblems.Add([ordered]@{
                Component = 'acpi/acpi.sys'
                Path = $acpiPlan.SourceRel
                Reason = 'El acpi.sys aportado no tiene cabecera PE AMD64 valida (machine 0x8664 / PE32+). No se aplica ningun parche.'
            })
        }
        elseif (-not (Test-Path -LiteralPath $acpiPlan.TargetPath -PathType Leaf)) {
            $fatalProblems.Add([ordered]@{
                Component = 'acpi/acpi.sys'
                Path = $acpiPlan.TargetRel
                Reason = 'No existe el acpi.sys original en el install montado; no se puede respaldar ni reemplazar.'
            })
        }
        else {
            Write-Log 'ACPI: parche habilitado; fuente PE AMD64 y acpi.sys original presentes.' 'OK'
        }
    }
    else {
        Write-Log 'enableAcpiPatch=false: no se toca ACPI (ni el directorio sources\drivers\acpi).' 'INFO'
    }

    # --- Inventario UEFI Seven ----------------------------------------------
    $uefiPlan = [ordered]@{
        Enabled = [bool]$enableUefi
        SourceEfiPath = ''
        SourceIniPath = ''
        SourceEfiRel = ''
        SourceIniRel = ''
        SourceEfiSha = ''
        SourceIniSha = ''
        AdjustedIniText = ''
        AdjustedIniBytes = $null
        AdjustedIniSha = ''
        IsoRoot = $isoDir
        BootDir = [System.IO.Path]::GetFullPath((Join-Path $isoDir 'efi\boot'))
        BootEfi = [System.IO.Path]::GetFullPath((Join-Path $isoDir 'efi\boot\bootx64.efi'))
        BootEfiRel = ''
        BootOriginalOnIso = [System.IO.Path]::GetFullPath((Join-Path $isoDir 'efi\boot\bootx64.original.efi'))
        BootOriginalOnIsoRel = ''
        BootBackupWork = [System.IO.Path]::GetFullPath((Join-Path $workRoot 'backups\uefi\bootx64.original.efi'))
        BootBackupWorkRel = ''
        IniTarget = [System.IO.Path]::GetFullPath((Join-Path $isoDir 'efi\boot\UefiSeven.ini'))
        IniTargetRel = ''
        Containers = (New-Object System.Collections.Generic.List[object])
        Warnings = (New-Object System.Collections.Generic.List[string])
    }
    if ($enableUefi) {
        $uefiPlan['SourceEfiPath'] = Find-UefiSourceFile -Directory $uefiRoot -Names @('UefiSeven.efi', 'UefiSeven_x64.efi', 'UefiSeven-x64.efi', 'Uefi7.efi') -FallbackPattern 'UefiSeven*.efi'
        $uefiPlan['SourceIniPath'] = Find-UefiSourceFile -Directory $uefiRoot -Names @('UefiSeven.ini', 'UefiSeven_x64.ini', 'UefiSeven-x64.ini', 'Uefi7.ini') -FallbackPattern 'UefiSeven*.ini'
        $efiSource = [string]$uefiPlan['SourceEfiPath']
        $iniSource = [string]$uefiPlan['SourceIniPath']
        $uefiSourcesOk = $true
        if (-not $efiSource) {
            $uefiSourcesOk = $false
            $fatalProblems.Add([ordered]@{
                Component = 'UEFI Seven'
                Path = 'sources/uefi/UefiSeven.efi'
                Reason = 'enableUefiSeven=true pero falta el .efi. Nombres aceptados: UefiSeven.efi, UefiSeven_x64.efi, UefiSeven-x64.efi, Uefi7.efi o UefiSeven*.efi.'
            })
        }
        elseif (-not (Test-PeAmd64 -Path $efiSource)) {
            $uefiSourcesOk = $false
            $fatalProblems.Add([ordered]@{ Component = 'UEFI Seven'; Path = 'sources/uefi'; Reason = 'El UefiSeven.efi encontrado no tiene cabecera PE AMD64 valida (machine 0x8664 / PE32+).' })
        }
        if (-not $iniSource) {
            $uefiSourcesOk = $false
            $fatalProblems.Add([ordered]@{
                Component = 'UEFI Seven'
                Path = 'sources/uefi/UefiSeven.ini'
                Reason = 'enableUefiSeven=true pero falta el INI. Nombres aceptados: UefiSeven.ini, UefiSeven_x64.ini, UefiSeven-x64.ini, Uefi7.ini o UefiSeven*.ini.'
            })
        }
        if ($efiSource -and $iniSource -and $uefiSourcesOk) {
            try {
                $iniRaw = [System.IO.File]::ReadAllText($iniSource, [System.Text.Encoding]::UTF8)
                $iniAdjusted = Set-UefiSevenIniSkipErrors -Text $iniRaw
                $iniBytes = (New-Object System.Text.UTF8Encoding($false)).GetBytes($iniAdjusted)
                $uefiPlan['AdjustedIniText'] = $iniAdjusted
                $uefiPlan['AdjustedIniBytes'] = $iniBytes
                $uefiPlan['AdjustedIniSha'] = Get-RevivalBytesSha256 -Bytes $iniBytes
                $uefiPlan['SourceEfiRel'] = Get-RelativePathFromRoot -Path $efiSource -Root $root
                $uefiPlan['SourceIniRel'] = Get-RelativePathFromRoot -Path $iniSource -Root $root
                $uefiPlan['SourceEfiSha'] = Get-RevivalFileHash -Path $efiSource -Algorithm SHA256
                $uefiPlan['SourceIniSha'] = Get-RevivalFileHash -Path $iniSource -Algorithm SHA256
                $uefiPlan['BootEfiRel'] = Get-RelativePathFromRoot -Path $uefiPlan['BootEfi'] -Root $root
                $uefiPlan['BootOriginalOnIsoRel'] = Get-RelativePathFromRoot -Path $uefiPlan['BootOriginalOnIso'] -Root $root
                $uefiPlan['BootBackupWorkRel'] = Get-RelativePathFromRoot -Path $uefiPlan['BootBackupWork'] -Root $root
                $uefiPlan['IniTargetRel'] = Get-RelativePathFromRoot -Path $uefiPlan['IniTarget'] -Root $root
            }
            catch {
                $fatalProblems.Add([ordered]@{ Component = 'UEFI Seven'; Path = 'sources/uefi/UefiSeven.ini'; Reason = ('No se pudo leer/ajustar el INI: ' + $_.Exception.Message) })
            }
        }
        if ((Test-Path -LiteralPath $uefiPlan['BootDir']) -and -not (Test-Path -LiteralPath $uefiPlan['BootDir'] -PathType Container)) {
            $fatalProblems.Add([ordered]@{ Component = 'UEFI Seven'; Path = $uefiPlan['BootEfiRel']; Reason = 'efi\boot existe pero no es un directorio.' })
        }
        $msBootDir = Join-Path $isoDir 'efi\microsoft\boot'
        $containerFiles = @()
        if (Test-Path -LiteralPath $msBootDir -PathType Container) {
            $containerFiles = @(Get-ChildItem -LiteralPath $msBootDir -File -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '^(?i:efisys).*\.bin$' } | Sort-Object Name)
        }
        if ($containerFiles.Count -gt 0 -and -not $sevenZip) {
            $fatalProblems.Add([ordered]@{
                Component = 'UEFI Seven / efisys.bin'
                Path = 'efi/microsoft/boot'
                Reason = 'Se requiere 7z.exe para extraer el contenedor FAT original y verificar la reconstruccion; no esta disponible. No se modificara el arranque UEFI sin actualizar realmente efisys.bin.'
            })
        }
        foreach ($cf in $containerFiles) {
            $base = [System.IO.Path]::GetFileNameWithoutExtension($cf.Name)
            $backupName = $base + '.original.bin'
            $backupFull = [System.IO.Path]::GetFullPath((Join-Path $workRoot ('backups\uefi\' + $backupName)))
            $cp = [ordered]@{
                Name = $cf.Name
                NameSafe = [regex]::Replace($cf.Name, '[^A-Za-z0-9_-]', '_')
                TargetPath = Trim-FullPath -Path $cf.FullName
                TargetRel = Get-RelativePathFromRoot -Path $cf.FullName -Root $root
                BackupPath = $backupFull
                BackupRel = ''
                UseSourcePath = ''
                UseSourceIsBackup = $false
                StagingDir = ''
                OriginalExtractedPath = ''
                OriginalExtractedSha = ''
                SourceFileSha = ''
                OriginalBytes = [long]$cf.Length
            }
            try { $cp['BackupRel'] = Get-RelativePathFromRoot -Path $backupFull -Root $root } catch { }
            $uefiPlan['Containers'].Add($cp)
        }
        Write-Log ('UEFI Seven: efi=' + [string]$uefiPlan['SourceEfiPath'] + '; ini=' + [string]$uefiPlan['SourceIniPath'] + '; contenedores=' + $containerFiles.Count) 'INFO'
    }
    else {
        Write-Log 'enableUefiSeven=false: no se toca efi\boot ni efisys*.bin.' 'INFO'
    }

    # --- Evaluacion del inventario ------------------------------------------
    $mustAbort = $false
    if ($fatalProblems.Count -gt 0) { $mustAbort = $true }
    if ($missingKbs.Count -gt 0 -and -not [bool]$AllowMissingNvmePackage) { $mustAbort = $true }
    if ($missingDrivers.Count -gt 0 -and -not [bool]$SkipMissingDrivers) { $mustAbort = $true }
    if ($mustAbort) {
        $inventoryText = New-Object System.Text.StringBuilder
        [void]$inventoryText.AppendLine('Inventario de Fase 3 incompleto o invalido. No se modifico ninguna imagen.')
        foreach ($x in @($fatalProblems.ToArray())) {
            $line = '[FATAL] ' + (Format-InventoryItem -Item $x)
            Write-Log $line 'ERROR'
            [void]$inventoryText.AppendLine($line)
        }
        foreach ($x in @($missingKbs.ToArray())) {
            $line = '[FALTA KB] ' + (Format-InventoryItem -Item $x)
            Write-Log $line 'ERROR'
            [void]$inventoryText.AppendLine($line)
        }
        foreach ($x in @($missingDrivers.ToArray())) {
            $line = '[FALTA DRIVER/COMPONENTE] ' + (Format-InventoryItem -Item $x)
            Write-Log $line 'ERROR'
            [void]$inventoryText.AppendLine($line)
        }
        if ($missingKbs.Count -gt 0) {
            [void]$inventoryText.AppendLine('Sugerencia KB: coloque los .msu/.cab x64 oficiales en sources\updates (recursivo) o indique -NvmePackage. Solo -AllowMissingNvmePackage permite continuar sin ellos.')
        }
        if ($missingDrivers.Count -gt 0) {
            [void]$inventoryText.AppendLine('Sugerencia drivers: complete sources\drivers\<categoria> (o chromebook\boot) o use -SkipMissingDrivers de forma explicita.')
        }
        throw $inventoryText.ToString().TrimEnd()
    }

    # --- Avisos y omisiones permitidos explicitamente -----------------------
    $skippedDriverItems = New-Object System.Collections.Generic.List[object]
    $driverWarnings = New-Object System.Collections.Generic.List[string]
    $kbSkipped = New-Object System.Collections.Generic.List[object]
    $kbWarnings = New-Object System.Collections.Generic.List[string]
    foreach ($x in @($missingDrivers.ToArray())) {
        $skippedDriverItems.Add($x)
        $msg = 'OMITIDO por -SkipMissingDrivers: ' + (Format-InventoryItem -Item $x)
        $driverWarnings.Add($msg)
        Write-Log $msg 'WARN'
    }
    foreach ($x in @($missingKbs.ToArray())) {
        $kbSkipped.Add($x)
        $msg = 'OMITIDO por -AllowMissingNvmePackage: ' + (Format-InventoryItem -Item $x) + ' El soporte NVMe podria no funcionar sin este KB.'
        $kbWarnings.Add($msg)
        Write-Log $msg 'WARN'
    }

    # --- Preflight de herramientas y extraccion segura de MSU --------------
    $anyMsu = $false
    foreach ($plan in $kbPlans) {
        if ($plan.AlreadyIntegrated -or $plan.Missing -or $plan.Ambiguous -or $plan.Invalid) { continue }
        if ([string]$plan.Package.Extension -eq '.msu') { $anyMsu = $true }
    }
    if ($anyMsu -and -not $expandExe -and -not $sevenZip) {
        throw 'Se requiere expand.exe (o 7z.exe como alternativa) para extraer los .msu NVMe a work\extract; no hay ninguna herramienta disponible. No se modifico ninguna imagen.'
    }

    foreach ($plan in $kbPlans) {
        if ($plan.AlreadyIntegrated -or $plan.Missing -or $plan.Ambiguous -or $plan.Invalid) { continue }
        $pkg = $plan.Package
        $kb = [string]$plan.Kb
        $cabPath = ''
        $extractDirUsed = ''
        if ($pkg.Extension -eq '.msu') {
            $kbExtractBase = Join-Path $extractRoot $kb
            [void](Ensure-RevivalDirectory -Path $kbExtractBase)
            $expanded = $false
            if ($expandExe) {
                $msuDir = New-TrackedTempDirectory -ParentPath $kbExtractBase -Prefix 'msu_expand'
                Write-Log ('Extrayendo ' + $pkg.RelativePath + ' con expand.exe -> ' + $msuDir) 'INFO'
                $expRes = Invoke-NativeCommand -FilePath $expandExe -Arguments @('-F:*', $pkg.PackageFile, $msuDir)
                foreach ($ln in @($expRes.Output)) { if (-not [string]::IsNullOrWhiteSpace($ln)) { Write-Log ('expand> ' + $ln) 'DEBUG' } }
                if ($expRes.ExitCode -eq 0) { $extractDirUsed = $msuDir; $expanded = $true }
                else { Write-Log ('expand.exe fallo con codigo ' + $expRes.ExitCode + ' para ' + $pkg.RelativePath + '.') 'WARN' }
            }
            if (-not $expanded) {
                if (-not $sevenZip) { throw ('No se pudo extraer el .msu ' + $pkg.RelativePath + ': expand.exe fallo y 7z.exe no esta disponible. No se modifico ninguna imagen.') }
                $msuDir7 = New-TrackedTempDirectory -ParentPath $kbExtractBase -Prefix 'msu_7z'
                Write-Log ('Extrayendo ' + $pkg.RelativePath + ' con 7-Zip -> ' + $msuDir7) 'INFO'
                $res7 = Invoke-NativeCommand -FilePath $sevenZip -Arguments @('x', $pkg.PackageFile, ('-o' + $msuDir7), '-y', '-bd', '-bso0', '-bsp0')
                foreach ($ln in @($res7.Output)) { if (-not [string]::IsNullOrWhiteSpace($ln)) { Write-Log ('7z> ' + $ln) 'DEBUG' } }
                if ($res7.ExitCode -ne 0) {
                    throw ('No se pudo extraer el .msu ' + $pkg.RelativePath + ' con expand.exe ni con 7-Zip (codigo ' + $res7.ExitCode + '). No se modifico ninguna imagen.')
                }
                $extractDirUsed = $msuDir7
            }
            $kbRegex = Get-KbTokenRegex -Kb $kb
            $allCabs = @(Get-ChildItem -LiteralPath $extractDirUsed -Recurse -File -Force -ErrorAction SilentlyContinue | Where-Object { $_.Extension -ieq '.cab' })
            $kbCabs = @($allCabs | Where-Object { $_.Name -match $kbRegex -and $_.Name -notmatch '(?i)WSUSSCAN' })
            if ($kbCabs.Count -eq 0) {
                $names = (@($allCabs | ForEach-Object { $_.Name }) -join ', ')
                throw ('El .msu ' + $pkg.RelativePath + ' no contiene un .cab interior con el KB ' + $kb + '. CAB extraidos: ' + $names)
            }
            if ($kbCabs.Count -gt 1) {
                $x64Cabs = @($kbCabs | Where-Object { (Test-X64NameToken -Name $_.Name) -and -not (Test-NonX64NameToken -Name $_.Name) })
                if ($x64Cabs.Count -eq 1) { $cabPath = $x64Cabs[0].FullName }
                else {
                    $names = (@($kbCabs | ForEach-Object { $_.Name }) -join ', ')
                    throw ('Ambiguedad dentro del .msu ' + $pkg.RelativePath + ': varios .cab con ' + $kb + ' (' + $names + ').')
                }
            }
            else { $cabPath = $kbCabs[0].FullName }
        }
        else {
            $cabPath = $pkg.PackageFile
        }
        if (-not (Test-CabinetHeader -Path $cabPath)) {
            throw ('El .cab a aplicar para ' + $kb + ' no tiene cabecera CAB valida (MSCF): ' + $cabPath)
        }
        if (-not $cabPath) { throw ('No se pudo determinar el .cab de ' + $kb + '.') }
        $cabInfo = Get-Item -LiteralPath $cabPath -Force
        $plan['CabPath'] = $cabPath
        $plan['CabName'] = $cabInfo.Name
        $plan['CabSha256'] = Get-RevivalFileHash -Path $cabPath -Algorithm SHA256
        $plan['ExtractDir'] = $extractDirUsed
        $pkg.CabName = $cabInfo.Name
        $pkg.CabSha256 = $plan['CabSha256']
        Write-Log ('KB ' + $kb + ': cab a aplicar ' + $cabInfo.Name + ' sha256 ' + $plan['CabSha256']) 'OK'
    }

    # --- Preflight UEFI: extraer contenedores originales y validar ---------
    $uefiContainerStates = New-Object System.Collections.Generic.List[object]
    if ($enableUefi) {
        foreach ($cp in @($uefiPlan['Containers'].ToArray())) {
            $backupExists = Test-Path -LiteralPath $cp.BackupPath -PathType Leaf
            if ($backupExists) {
                $cp['UseSourcePath'] = $cp.BackupPath
                $cp['UseSourceIsBackup'] = $true
            }
            else {
                $cp['UseSourcePath'] = $cp.TargetPath
                $cp['UseSourceIsBackup'] = $false
            }
            $useSource = $cp.UseSourcePath
            $cp['SourceFileSha'] = Get-RevivalFileHash -Path $useSource -Algorithm SHA256
            $uefiTempBase = Join-Path $extractRoot 'uefi'
            [void](Ensure-RevivalDirectory -Path $uefiTempBase)
            $stagingDir = New-TrackedTempDirectory -ParentPath $uefiTempBase -Prefix ('orig_' + $cp.NameSafe)
            $exRes = Invoke-NativeCommand -FilePath $sevenZip -Arguments @('x', $useSource, ('-o' + $stagingDir), '-y', '-bd', '-bso0', '-bsp0')
            if ($exRes.ExitCode -ne 0) {
                $tail = (@($exRes.Output | Select-Object -Last 8) -join ' | ')
                throw ('7-Zip no pudo extraer el contenedor FAT ' + $cp.TargetRel + ' desde ' + $cp.UseSourcePath + ' (codigo ' + $exRes.ExitCode + '): ' + $tail + ' No se modifico el arranque UEFI.')
            }
            $origBoot = Find-FileByRelativePath -Root $stagingDir -RelativePath 'EFI/BOOT/BOOTX64.EFI'
            if ($null -eq $origBoot) {
                throw ('El contenedor ' + $cp.TargetRel + ' no contiene \\EFI\\BOOT\\BOOTX64.EFI; no se puede reconstruir el arranque UEFI con seguridad. No se modifico el arranque.')
            }
            $origHash = Get-RevivalFileHash -Path $origBoot.FullName -Algorithm SHA256
            if ($origHash -eq $uefiPlan.SourceEfiSha) {
                throw ('El contenedor ' + $cp.TargetRel + ' ya contiene UefiSeven como BOOTX64.EFI pero no existe el respaldo original ' + $cp.BackupRel + '. No se puede garantizar el encadenado ni la reversion; reponga el efisys.bin original o su backup antes de reintentar.')
            }
            $cp['StagingDir'] = $stagingDir
            $cp['OriginalExtractedPath'] = Trim-FullPath -Path $origBoot.FullName
            $cp['OriginalExtractedSha'] = $origHash
            $uefiContainerStates.Add([ordered]@{
                relativePath = [string]$cp.TargetRel
                backup = [string]$cp.BackupRel
                status = 'pending'
                originalSha256 = [string]$cp.SourceFileSha
                originalBootx64Sha256 = $origHash
                originalBytes = [long]$cp.OriginalBytes
                newSha256 = ''
                newBytes = 0
                geometry = ''
                verifiedWith7z = $false
                appliedAt = ''
            })
            Write-Log ('UEFI contenedor ' + $cp.TargetRel + ': original extraido con ' + $origBoot.Name + ' (sha256 ' + $origHash + ').') 'OK'
        }
    }

    # --- Inicializacion de resumenes de estado ------------------------------
    $stagingConventionText = 'chromebook: sources/drivers/chromebook/boot = esenciales solo boot1/boot2; sources/drivers/chromebook/system = resto solo install; install recibe todo chromebook. Sin carpeta boot: filtro conservador emmc/sdhci/sdhc/mmc/ec en nombres/rutas para boot.'
    $kbIntegrationState = [ordered]@{
        allowMissingNvmePackage = [bool]$AllowMissingNvmePackage
        extraSearchPaths = @($NvmePackage)
        skipped = @($kbSkipped.ToArray())
        warnings = @($kbWarnings.ToArray())
        completedAt = ''
    }
    $state['kbIntegration'] = $kbIntegrationState

    $driverPlanState = New-Object System.Collections.Generic.List[object]
    foreach ($dp in $driverPlans) {
        $driverPlanState.Add([ordered]@{
            category = [string]$dp.Category
            source = [string]$dp.RelativeRoot
            convention = [string]$dp.Convention
            infCount = @($dp.AllInfs).Count
            bootInfCount = @($dp.BootInfs).Count
            forceUnsignedAllowed = [bool]$dp.ForceAllowed
            missingAll = [bool]$dp.MissingAll
            missingBoot = [bool]$dp.MissingBoot
        })
    }
    $driverInjectionState = [ordered]@{
        includeLanInSetup = [bool]$IncludeLanInSetup
        skipMissingDrivers = [bool]$SkipMissingDrivers
        stagingConvention = $stagingConventionText
        categories = @($driverPlanState.ToArray())
        skipped = @($skippedDriverItems.ToArray())
        warnings = @($driverWarnings.ToArray())
        completedAt = ''
    }
    $state['driverInjection'] = $driverInjectionState

    if (-not $enableAcpi) {
        $state['acpiPatch'] = [ordered]@{ enabled = $false; status = 'disabled'; reason = 'enableAcpiPatch=false'; driverStoreUpdated = $false }
    }
    elseif ($acpiPlan.Missing) {
        $state['acpiPatch'] = [ordered]@{ enabled = $true; status = 'skipped-missing'; source = $acpiPlan.SourceRel; target = $acpiPlan.TargetRel; backup = $acpiPlan.BackupRel; reason = 'Falta sources/drivers/acpi/acpi.sys y se uso -SkipMissingDrivers.'; driverStoreUpdated = $false }
    }
    else {
        $state['acpiPatch'] = [ordered]@{
            enabled = $true
            status = 'pending'
            source = $acpiPlan.SourceRel
            target = $acpiPlan.TargetRel
            backup = $acpiPlan.BackupRel
            driverStoreUpdated = $false
        }
    }

    if (-not $enableUefi) {
        $state['uefiSeven'] = [ordered]@{ enabled = $false; status = 'disabled'; reason = 'enableUefiSeven=false' }
    }
    else {
        $state['uefiSeven'] = [ordered]@{
            enabled = $true
            status = 'pending'
            appliedAt = ''
            sourceEfi = [string]$uefiPlan.SourceEfiRel
            sourceIni = [string]$uefiPlan.SourceIniRel
            sourceEfiSha256 = [string]$uefiPlan.SourceEfiSha
            sourceIniSha256 = [string]$uefiPlan.SourceIniSha
            adjustedIniSha256 = [string]$uefiPlan.AdjustedIniSha
            isoRoot = Get-RelativePathFromRoot -Path $isoDir -Root $root
            bootEfi = [string]$uefiPlan.BootEfiRel
            bootEfiOriginalOnIso = [string]$uefiPlan.BootOriginalOnIsoRel
            bootEfiOriginalBackup = [string]$uefiPlan.BootBackupWorkRel
            bootEfiOriginalSha256 = ''
            bootEfiReplaced = $false
            iniPath = [string]$uefiPlan.IniTargetRel
            containers = @($uefiContainerStates.ToArray())
            warnings = @($uefiPlan.Warnings.ToArray())
            method = 'Reconstruccion FAT12 gestionada en PowerShell (1.44MB o 2.88MB) + extraccion/verificacion con 7-Zip; sin montar discos ni cambiar etiquetas'
        }
    }

    # --- 1) Integrar KB NVMe en boot2 e install -----------------------------
    Write-SectionBanner 'Integrando actualizaciones NVMe (KB2990941, KB3087873)'
    foreach ($plan in $kbPlans) {
        $kb = [string]$plan.Kb
        if ($plan.AlreadyIntegrated) { continue }
        if ($plan.Missing) {
            Write-Log ('KB ' + $kb + ': omitido (faltante permitido explicitamente por -AllowMissingNvmePackage).') 'WARN'
            continue
        }
        $pkg = $plan.Package
        foreach ($target in @('boot2', 'install')) {
            $mnt = $mountInstall
            if ($target -eq 'boot2') { $mnt = $mountBoot2 }
            $existing = @(Get-StateList -State $state -Key 'integratedKbs')
            $idx = Find-KbRecordIndex -Records $existing -Kb $kb
            $entry = $null
            if ($idx -ge 0) { $entry = $existing[$idx] }
            if ($null -ne $entry -and (Test-KbRecordedForTarget -Entry $entry -Target $target)) {
                $actualForTarget = Get-KbInstalledInMountedImage -MountDir $mnt -Kb $kb
                if ($actualForTarget -eq $true) {
                    Write-Log ('KB ' + $kb + ': ' + $target + ' ya estaba registrado y DISM confirma el paquete; se omite.') 'INFO'
                    continue
                }
                Write-Log ('KB ' + $kb + ': ' + $target + ' estaba registrado en estado pero DISM no confirma el paquete; se vuelve a aplicar.') 'WARN'
            }
            Write-Log ('Integrando ' + $kb + ' en ' + $target + ' (' + $pkg.CabName + ')...') 'STEP'
            $res = Invoke-DismSafe -Arguments @('/English', ('/Image:' + $mnt), '/Add-Package', ('/PackagePath:' + [string]$plan.CabPath)) -MaxAttempts 3
            if (-not $res.Success) {
                $tail = (@($res.Output | Select-Object -Last 15) -join [Environment]::NewLine)
                $msg = ('No se pudo integrar ' + $kb + ' en ' + $target + ' con DISM /Add-Package (codigo ' + $res.ExitCode + ', intentos ' + $res.Attempts + '). ' + $tail)
                Write-Log $msg 'ERROR'
                throw $msg
            }
            $detail = 'added'
            if ((@($res.Output) -join "`n") -match '(?i)already (installed|present|exists)|ya (esta|fue) instalad') { $detail = 'already-present' }
            Set-KbTargetSuccess -State $state -Kb $kb -Plan $plan -Target $target -ExitCode ([int]$res.ExitCode) -Attempts ([int]$res.Attempts) -Detail $detail
            Save-BuildStateAtomic -State $state -Path $statePath
            Write-Log ('KB ' + $kb + ' integrado en ' + $target + ' (exit=' + $res.ExitCode + ', intentos=' + $res.Attempts + ', detalle=' + $detail + ').') 'OK'
        }
    }

    # --- 2) Inyeccion de drivers por INF ------------------------------------
    Write-SectionBanner 'Inyectando drivers x64 en boot1, boot2 e install'
    $driverAppliedThisRun = 0
    $driverSkippedExisting = 0
    foreach ($key in @($infOrder.ToArray())) {
        $entry = $infPlanMap[$key]
        $inf = $entry.inf
        $cat = [string]$entry.category
        foreach ($target in @($entry.targets.ToArray())) {
            $mnt = ''
            if ($target -eq 'boot1') { $mnt = $mountBoot1 }
            elseif ($target -eq 'boot2') { $mnt = $mountBoot2 }
            elseif ($target -eq 'install') { $mnt = $mountInstall }
            else { throw ('Destino de inyeccion desconocido: ' + $target) }
            $existing = @(Get-StateList -State $state -Key 'integratedDrivers')
            $idx = Find-DriverRecordIndex -Records $existing -RelativePath ([string]$inf.relativePath)
            if ($idx -ge 0 -and (Get-DriverTargetStatus -Record $existing[$idx] -Target $target) -eq 'success') {
                Write-Log ('INF ya registrado en ' + $target + '; se omite: ' + $inf.relativePath) 'INFO'
                $driverSkippedExisting++
                continue
            }
            Write-Log ('[' + $cat + '] -> ' + $target + ': ' + $inf.relativePath) 'STEP'
            $baseArgs = @('/English', ('/Image:' + $mnt), '/Add-Driver', ('/Driver:' + [string]$inf.fullPath))
            $res = Invoke-DismSafe -Arguments $baseArgs -MaxAttempts 3
            $forced = $false
            $signedExit = $null
            $totalAttempts = [int]$res.Attempts
            $detail = 'added'
            if (-not $res.Success) {
                $signedExit = [int]$res.ExitCode
                if ([bool]$entry.forceAllowed -and (Test-DismSignatureFailure -Result $res)) {
                    Write-Log ('Fallo de firma/catalogo al inyectar ' + $inf.relativePath + ' en ' + $target + ' (codigo ' + $res.ExitCode + '). Reintentando con /ForceUnsigned; categoria habilitada: ' + $cat + '.') 'WARN'
                    $forceArgs = $baseArgs + @('/ForceUnsigned')
                    $res2 = Invoke-DismSafe -Arguments $forceArgs -MaxAttempts 3
                    $totalAttempts += [int]$res2.Attempts
                    if ($res2.Success) {
                        $res = $res2
                        $forced = $true
                        $detail = 'forced-unsigned'
                    }
                    else {
                        $res = $res2
                        $detail = 'failed'
                    }
                }
                else {
                    if (-not [bool]$entry.forceAllowed) {
                        Write-Log ('El fallo de ' + $inf.relativePath + ' en ' + $target + ' no se reintenta con /ForceUnsigned: la categoria ' + $cat + ' no lo permite.') 'WARN'
                    }
                    elseif (-not (Test-DismSignatureFailure -Result $res)) {
                        Write-Log ('El fallo de ' + $inf.relativePath + ' en ' + $target + ' no es de firma/catalogo; no se usa /ForceUnsigned.') 'INFO'
                    }
                    $detail = 'failed'
                }
            }
            else {
                if ((@($res.Output) -join "`n") -match '(?i)already (installed|present|exists)|ya (esta|fue) instalad') { $detail = 'already-present' }
            }

            if (-not $res.Success) {
                $tail = (@($res.Output | Select-Object -Last 15) -join [Environment]::NewLine)
                $statusObj = [ordered]@{
                    status = 'failed'
                    target = $target
                    mountDir = (Get-RelativePathFromRoot -Path $mnt -Root $root)
                    detail = 'failed'
                    exitCode = [int]$res.ExitCode
                    attempts = $totalAttempts
                    forcedUnsigned = $forced
                    signedAttemptExitCode = $signedExit
                    error = $tail
                    appliedAt = (Get-RevivalUtcTimestamp)
                }
                Set-DriverTargetResult -State $state -Inf $inf -Target $target -StatusObject $statusObj
                Save-BuildStateAtomic -State $state -Path $statePath
                $msg = ('No se pudo inyectar ' + $inf.relativePath + ' en ' + $target + ' (codigo ' + $res.ExitCode + ', intentos ' + $totalAttempts + ', forzado=' + $forced + '). ' + $tail)
                Write-Log $msg 'ERROR'
                throw $msg
            }
            if ($forced) { $detail = 'forced-unsigned' }
            else { $detail = $detail }
            $statusObj = [ordered]@{
                status = 'success'
                target = $target
                mountDir = (Get-RelativePathFromRoot -Path $mnt -Root $root)
                detail = $detail
                exitCode = [int]$res.ExitCode
                attempts = $totalAttempts
                forcedUnsigned = $forced
                signedAttemptExitCode = $signedExit
                error = ''
                appliedAt = (Get-RevivalUtcTimestamp)
            }
            Set-DriverTargetResult -State $state -Inf $inf -Target $target -StatusObject $statusObj
            Save-BuildStateAtomic -State $state -Path $statePath
            $driverAppliedThisRun++
            if ($forced) { Write-Log ('INF inyectado con /ForceUnsigned en ' + $target + ': ' + $inf.relativePath + ' (exit=' + $res.ExitCode + ').') 'WARN' }
            else { Write-Log ('INF inyectado en ' + $target + ': ' + $inf.relativePath + ' (exit=' + $res.ExitCode + ', detalle=' + $detail + ').') 'OK' }
        }
    }
    Write-Log ('Drivers: ' + $driverAppliedThisRun + ' aplicaciones realizadas en esta ejecucion; ' + $driverSkippedExisting + ' ya registradas se omitieron.') 'INFO'

    # --- 3) Parche ACPI -----------------------------------------------------
    Write-SectionBanner 'Parche ACPI (solo si enableAcpiPatch=true)'
    if (-not $enableAcpi) {
        Write-Log 'ACPI omitido: enableAcpiPatch=false. No se modifica acpi.sys.' 'INFO'
    }
    elseif ($acpiPlan.Missing) {
        Write-Log 'ACPI omitido: falta sources\drivers\acpi\acpi.sys y se paso -SkipMissingDrivers. Se registra advertencia en el estado.' 'WARN'
    }
    else {
        $backupParent = Split-Path -Parent $acpiPlan.BackupPath
        [void](Ensure-RevivalDirectory -Path $backupParent)
        $srcHash = Get-RevivalFileHash -Path $acpiPlan.SourcePath -Algorithm SHA256
        $curHash = Get-RevivalFileHash -Path $acpiPlan.TargetPath -Algorithm SHA256
        $backupExists = Test-Path -LiteralPath $acpiPlan.BackupPath -PathType Leaf
        if (-not $backupExists) {
            if ($curHash -eq $srcHash) {
                throw ('ACPI: ' + $acpiPlan.TargetRel + ' ya coincide con el fuente parchado pero falta el respaldo original ' + $acpiPlan.BackupRel + '. No se puede garantizar reversion; reponga el original o su backup.')
            }
            Copy-Item -LiteralPath $acpiPlan.TargetPath -Destination $acpiPlan.BackupPath -Force
            $origHash = Get-RevivalFileHash -Path $acpiPlan.BackupPath -Algorithm SHA256
            if ($origHash -ne $curHash) { throw 'ACPI: el respaldo de acpi.sys no coincide con el original copiado.' }
            Write-Log ('ACPI: original respaldado en ' + $acpiPlan.BackupRel + ' (sha256 ' + $origHash + ').') 'OK'
        }
        else {
            $origHash = Get-RevivalFileHash -Path $acpiPlan.BackupPath -Algorithm SHA256
            if ($origHash -eq $srcHash) {
                throw ('ACPI: el respaldo ' + $acpiPlan.BackupRel + ' coincide con el fuente parchado; no parece el original. Se aborta para no perder reversibilidad.')
            }
            Write-Log ('ACPI: respaldo existente reutilizado: ' + $acpiPlan.BackupRel) 'INFO'
        }
        if ($curHash -eq $srcHash) {
            Write-Log 'ACPI: acpi.sys montado ya coincide con el fuente parchado; no se recopia (idempotencia).' 'INFO'
        }
        else {
            Copy-FileVerified -Source $acpiPlan.SourcePath -Destination $acpiPlan.TargetPath
            $newHash = Get-RevivalFileHash -Path $acpiPlan.TargetPath -Algorithm SHA256
            if ($newHash -ne $srcHash) { throw 'ACPI: acpi.sys copiado no coincide con el fuente parchado.' }
            Write-Log ('ACPI: acpi.sys parchado aplicado en ' + $acpiPlan.TargetRel + ' (sha256 ' + $srcHash + '). DriverStore no modificado.') 'OK'
        }
        $state['acpiPatch'] = [ordered]@{
            enabled = $true
            status = 'applied'
            source = [string]$acpiPlan.SourceRel
            sourceSha256 = $srcHash
            target = [string]$acpiPlan.TargetRel
            originalSha256 = $origHash
            backup = [string]$acpiPlan.BackupRel
            appliedAt = (Get-RevivalUtcTimestamp)
            driverStoreUpdated = $false
        }
        Save-BuildStateAtomic -State $state -Path $statePath
    }

    # --- 4) UEFI Seven ------------------------------------------------------
    Write-SectionBanner 'UefiSeven (arbol EFI y contenedores El Torito efisys*.bin)'
    if (-not $enableUefi) {
        Write-Log 'UEFI Seven omitido: enableUefiSeven=false. No se modifica efi\boot ni efisys*.bin.' 'INFO'
    }
    else {
        $uefiBackupDir = Join-Path $workRoot 'backups\uefi'
        [void](Ensure-RevivalDirectory -Path $uefiBackupDir)
        [void](Ensure-RevivalDirectory -Path ([string]$uefiPlan.BootDir))
        $uefiState = $state['uefiSeven']
        $sourceEfiPath = [string]$uefiPlan.SourceEfiPath
        $sourceEfiHash = [string]$uefiPlan.SourceEfiSha
        $iniBytes = [byte[]]$uefiPlan.AdjustedIniBytes
        $iniSha = [string]$uefiPlan.AdjustedIniSha
        $bootEfi = [string]$uefiPlan.BootEfi
        $backupOnIso = [string]$uefiPlan.BootOriginalOnIso
        $backupWork = [string]$uefiPlan.BootBackupWork
        $bootEfiActuallyExisted = Test-Path -LiteralPath $bootEfi -PathType Leaf
        $bootOriginalHash = ''

        if ($bootEfiActuallyExisted -or (Test-Path -LiteralPath $backupOnIso -PathType Leaf) -or (Test-Path -LiteralPath $backupWork -PathType Leaf)) {
            if (-not (Test-Path -LiteralPath $backupOnIso -PathType Leaf)) {
                $curBootHash = ''
                if (Test-Path -LiteralPath $bootEfi -PathType Leaf) { $curBootHash = Get-RevivalFileHash -Path $bootEfi -Algorithm SHA256 }
                if ($curBootHash -eq $sourceEfiHash) {
                    if (Test-Path -LiteralPath $backupWork -PathType Leaf) {
                        Copy-Item -LiteralPath $backupWork -Destination $backupOnIso -Force
                    }
                    else {
                        throw ('UEFI Seven: ' + $uefiPlan.BootEfiRel + ' ya es UefiSeven pero falta ' + $uefiPlan.BootOriginalOnIsoRel + ' para respaldar/encadenar y no hay respaldo en ' + $uefiPlan.BootBackupWorkRel + '. Reponga el original antes de reintentar.')
                    }
                }
                else {
                    if (-not (Test-Path -LiteralPath $bootEfi -PathType Leaf)) { throw 'UEFI Seven: no se puede crear el respaldo del bootx64.efi original porque no existe.' }
                    Copy-Item -LiteralPath $bootEfi -Destination $backupOnIso -Force
                }
            }
            $bootOriginalHash = Get-RevivalFileHash -Path $backupOnIso -Algorithm SHA256
            if (-not (Test-Path -LiteralPath $backupWork -PathType Leaf)) {
                Copy-Item -LiteralPath $backupOnIso -Destination $backupWork -Force
            }
            Write-Log ('UEFI Seven: respaldo del bootx64.efi original en ' + $uefiPlan.BootOriginalOnIsoRel + ' y ' + $uefiPlan.BootBackupWorkRel + ' (sha256 ' + $bootOriginalHash + ').') 'OK'
        }
        else {
            $uefiPlan.Warnings.Add('No existia efi\boot\bootx64.efi original; se instalo UefiSeven sin respaldo de arranque externo. Los contenedores efisys.bin conservan su bootx64.original.efi interno.')
            Write-Log 'UEFI Seven: no existia efi\boot\bootx64.efi original; no se crea respaldo externo. Se registra advertencia.' 'WARN'
        }

        Copy-FileVerified -Source $sourceEfiPath -Destination $bootEfi
        $installedHash = Get-RevivalFileHash -Path $bootEfi -Algorithm SHA256
        if ($installedHash -ne $sourceEfiHash) { throw 'UEFI Seven: efi\boot\bootx64.efi instalado no coincide con el UefiSeven.efi fuente.' }
        Write-BytesAtomically -Bytes $iniBytes -DestinationPath ([string]$uefiPlan.IniTarget)
        $iniInstalledHash = Get-RevivalFileHash -Path ([string]$uefiPlan.IniTarget) -Algorithm SHA256
        if ($iniInstalledHash -ne $iniSha) { throw 'UEFI Seven: el INI instalado en efi\boot no coincide con el INI ajustado.' }
        Write-Log ('UEFI Seven: ' + $uefiPlan.BootEfiRel + ' <- ' + $uefiPlan.SourceEfiRel + '; INI ajustado en ' + $uefiPlan.IniTargetRel + ' (skiperrors=1, skip_errors=1).') 'OK'

        $uefiState['bootEfiReplaced'] = $true
        $uefiState['bootEfiOriginalSha256'] = $bootOriginalHash
        $uefiState['status'] = 'in-progress'
        $uefiState['containers'] = @($uefiContainerStates.ToArray())
        $uefiState['warnings'] = @($uefiPlan.Warnings.ToArray())
        Save-BuildStateAtomic -State $state -Path $statePath

        $cpIndex = 0
        foreach ($cp in @($uefiPlan.Containers.ToArray())) {
            $targetPath = [string]$cp.TargetPath
            if (-not (Test-Path -LiteralPath $cp.BackupPath -PathType Leaf)) {
                Copy-Item -LiteralPath ([string]$cp.UseSourcePath) -Destination ([string]$cp.BackupPath) -Force
                $bkHash = Get-RevivalFileHash -Path ([string]$cp.BackupPath) -Algorithm SHA256
                if ($bkHash -ne [string]$cp.SourceFileSha) {
                    throw ('UEFI Seven: el respaldo ' + $cp.BackupRel + ' no coincide con el contenedor original.')
                }
                Write-Log ('UEFI contenedor: original respaldado en ' + $cp.BackupRel + ' (sha256 ' + $bkHash + ').') 'OK'
            }
            $stagingDir = [string]$cp.StagingDir
            $stBoot = [string]$cp.OriginalExtractedPath
            if (-not (Test-Path -LiteralPath $stBoot -PathType Leaf)) {
                throw ('UEFI Seven: falta el bootx64.efi original extraido en staging para ' + $cp.TargetRel + '; no se puede reconstruir.')
            }
            $stBootDir = Split-Path -Parent $stBoot
            $stOriginal = Join-Path $stBootDir 'bootx64.original.efi'
            [System.IO.File]::Copy($stBoot, $stOriginal, $true)
            [System.IO.File]::Copy($sourceEfiPath, $stBoot, $true)
            [System.IO.File]::WriteAllBytes((Join-Path $stBootDir 'UefiSeven.ini'), $iniBytes)

            $buildDir = New-TrackedTempDirectory -ParentPath (Join-Path $extractRoot 'uefi') -Prefix ('build_' + [string]$cp.NameSafe)
            $newBin = Join-Path $buildDir ([string]$cp.Name)
            Write-Log ('Reconstruyendo contenedor FAT ' + $cp.TargetRel + ' con UefiSeven + bootx64.original.efi + UefiSeven.ini...') 'STEP'
            $buildInfo = New-Fat12Image -SourceDirectory $stagingDir -DestinationPath $newBin
            $newSha = [string]$buildInfo.NewImageSha256

            $testRes = Invoke-NativeCommand -FilePath $sevenZip -Arguments @('t', $newBin, '-bd', '-bso0', '-bsp0')
            if ($testRes.ExitCode -ne 0) {
                $tail = (@($testRes.Output | Select-Object -Last 10) -join ' | ')
                throw ('UEFI Seven: la imagen FAT12 reconstruida no paso 7z t para ' + $cp.TargetRel + ' (codigo ' + $testRes.ExitCode + '): ' + $tail)
            }
            $verifyDir = New-TrackedTempDirectory -ParentPath (Join-Path $extractRoot 'uefi') -Prefix ('verify_' + [string]$cp.NameSafe)
            $xRes = Invoke-NativeCommand -FilePath $sevenZip -Arguments @('x', $newBin, ('-o' + $verifyDir), '-y', '-bd', '-bso0', '-bsp0')
            if ($xRes.ExitCode -ne 0) {
                $tail = (@($xRes.Output | Select-Object -Last 10) -join ' | ')
                throw ('UEFI Seven: 7-Zip no pudo extraer la imagen reconstruida para verificacion (' + $cp.TargetRel + ', codigo ' + $xRes.ExitCode + '): ' + $tail)
            }
            $vBoot = Find-FileByRelativePath -Root $verifyDir -RelativePath 'EFI/BOOT/BOOTX64.EFI'
            $vOrig = Find-FileByRelativePath -Root $verifyDir -RelativePath 'EFI/BOOT/bootx64.original.efi'
            $vIni = Find-FileByRelativePath -Root $verifyDir -RelativePath 'EFI/BOOT/UefiSeven.ini'
            if ($null -eq $vBoot -or $null -eq $vOrig -or $null -eq $vIni) {
                throw ('UEFI Seven: la verificacion de ' + $cp.TargetRel + ' no encontro los tres archivos esperados dentro del FAT reconstruido.')
            }
            $vBootHash = Get-RevivalFileHash -Path $vBoot.FullName -Algorithm SHA256
            $vOrigHash = Get-RevivalFileHash -Path $vOrig.FullName -Algorithm SHA256
            $vIniHash = Get-RevivalFileHash -Path $vIni.FullName -Algorithm SHA256
            if ($vBootHash -ne $sourceEfiHash) { throw ('UEFI Seven: BOOTX64.EFI dentro del contenedor reconstruido no coincide con UefiSeven.efi (' + $cp.TargetRel + ').') }
            if ($vOrigHash -ne [string]$cp.OriginalExtractedSha) { throw ('UEFI Seven: bootx64.original.efi dentro del contenedor reconstruido no coincide con el original (' + $cp.TargetRel + ').') }
            if ($vIniHash -ne $iniSha) { throw ('UEFI Seven: UefiSeven.ini dentro del contenedor reconstruido no coincide con el INI ajustado (' + $cp.TargetRel + ').') }

            Replace-FileAtomicallyFromPath -SourcePath $newBin -DestinationPath $targetPath
            $replacedHash = Get-RevivalFileHash -Path $targetPath -Algorithm SHA256
            if ($replacedHash -ne $newSha) { throw ('UEFI Seven: ' + $cp.TargetRel + ' reemplazado no coincide con la imagen reconstruida verificada.') }

            $st = $uefiContainerStates[$cpIndex]
            $st['status'] = 'applied'
            $st['newSha256'] = $newSha
            $st['newBytes'] = [long]$buildInfo.Bytes
            $st['geometry'] = [string]$buildInfo.Geometry
            $st['verifiedWith7z'] = $true
            $st['appliedAt'] = (Get-RevivalUtcTimestamp)
            $uefiState['containers'] = @($uefiContainerStates.ToArray())
            Save-BuildStateAtomic -State $state -Path $statePath
            Write-Log ('UEFI contenedor actualizado y verificado: ' + $cp.TargetRel + ' (' + $buildInfo.Geometry + ', ' + $buildInfo.Bytes + ' bytes, sha256 ' + $newSha + ').') 'OK'
            $cpIndex++
        }
        $uefiState['status'] = 'applied'
        $uefiState['appliedAt'] = (Get-RevivalUtcTimestamp)
        $uefiState['containers'] = @($uefiContainerStates.ToArray())
        $uefiState['warnings'] = @($uefiPlan.Warnings.ToArray())
        Save-BuildStateAtomic -State $state -Path $statePath
        Write-Log ('UEFI Seven aplicado: ' + $uefiContainerStates.Count + ' contenedor(es) El Torito actualizados y verificados; arbol EFI actualizado.') 'OK'
    }

    # --- 5) Cierre de estado ------------------------------------------------
    Write-SectionBanner 'Guardando estado final de la Fase 3'
    # Si una ejecucion anterior dejo registros fallidos/parciales de un INF que
    # el usuario retiro de sources antes de reintentar, no deben quedar en el
    # estado final como si fueran parte de la integracion completada.
    $driverRecordsNow = @(Get-StateList -State $state -Key 'integratedDrivers')
    $driverRecordsClean = New-Object System.Collections.Generic.List[object]
    $droppedIncomplete = 0
    foreach ($dr in $driverRecordsNow) {
        if ($dr -is [System.Collections.IDictionary]) {
            $drResult = [string](Get-PropValue $dr 'result' '')
            if ($drResult -eq 'success') { $driverRecordsClean.Add($dr) }
            else {
                $droppedIncomplete++
                Write-Log ('Se descarta del estado final el registro no completado de ' + [string](Get-PropValue $dr 'relativePath' '?') + ' (result=' + $drResult + '); no forma parte de la integracion exitosa.') 'WARN'
            }
        }
        else { $driverRecordsClean.Add($dr) }
    }
    if ($droppedIncomplete -gt 0) {
        $state['integratedDrivers'] = @($driverRecordsClean.ToArray())
    }
    $completed = @(Get-StateList -State $state -Key 'completedPhases')
    $completedNew = New-Object System.Collections.Generic.List[string]
    foreach ($p in $completed) {
        $ps = [string]$p
        if ($ps -and -not ($completedNew -contains $ps)) { $completedNew.Add($ps) }
    }
    if (-not ($completedNew -contains 'drivers')) { $completedNew.Add('drivers') }
    $state['completedPhases'] = @($completedNew.ToArray())
    $state['phase'] = 'drivers-injected'
    $state['driversInjectedAt'] = (Get-RevivalUtcTimestamp)
    $finishTs = Get-RevivalUtcTimestamp
    $kbIntegrationState['completedAt'] = $finishTs
    $driverInjectionState['completedAt'] = $finishTs
    $state['kbIntegration'] = $kbIntegrationState
    $state['driverInjection'] = $driverInjectionState
    Save-BuildStateAtomic -State $state -Path $statePath

    $finalKbs = @(Get-StateList -State $state -Key 'integratedKbs')
    $finalDrivers = @(Get-StateList -State $state -Key 'integratedDrivers')
    $kbIds = New-Object System.Collections.Generic.List[string]
    foreach ($k in $finalKbs) {
        if ($k -is [string]) { $kbIds.Add($k) }
        else {
            $id = [string](Get-PropValue $k 'kb' '')
            if ($id) { $kbIds.Add($id) }
        }
    }
    $uefiStatus = [string](Get-PropValue $state['uefiSeven'] 'status' '')
    $acpiStatus = [string](Get-PropValue $state['acpiPatch'] 'status' '')
    Write-Log ('FASE 3 completada. phase=drivers-injected; completedPhases=' + ((@($completedNew.ToArray())) -join ', ')) 'OK'
    Write-Log ('KBs registrados: ' + ($kbIds.ToArray() -join ', ') + '; INF registrados: ' + $finalDrivers.Count + '; UEFI Seven: ' + $uefiStatus + '; ACPI: ' + $acpiStatus) 'OK'
    if ($driverWarnings.Count -gt 0) { Write-Log ('Avisos de drivers/ACPI (' + $driverWarnings.Count + '): consulte state.driverInjection.warnings.') 'WARN' }
    if ($kbWarnings.Count -gt 0) { Write-Log ('Avisos NVMe (' + $kbWarnings.Count + '): consulte state.kbIntegration.warnings.') 'WARN' }
    Write-Log ('Estado final guardado en ' + $statePath) 'OK'
    Write-Log ('Log: ' + (Get-RevivalLogFile)) 'INFO'

    $resultSummary = [pscustomobject]@{
        Success = $true
        StatePath = $statePath
        LogFile = (Get-RevivalLogFile)
        Phase = 'drivers-injected'
        IntegratedKbs = @($kbIds.ToArray())
        IntegratedDriversCount = $finalDrivers.Count
        UefiSevenStatus = $uefiStatus
        AcpiPatchStatus = $acpiStatus
        DriverWarnings = @($driverWarnings.ToArray())
        KbWarnings = @($kbWarnings.ToArray())
    }
}
catch {
    $overallFailure = $_
    try { Write-Log ('ERROR en Fase 3: ' + $_.Exception.Message) 'ERROR' } catch { }
}
finally {
    try { Remove-TrackedTemps } catch { Write-Log ('No se pudieron limpiar todos los temporales: ' + $_.Exception.Message) 'WARN' }
}

if ($overallFailure) { throw $overallFailure }
$resultSummary
