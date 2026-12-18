#requires -Version 3.0
<#
.SYNOPSIS
    FASE 6: construye el Artefacto 2 (ModPack) en output\Win7_x64_Revival_ModPack y su ZIP opcional.
.DESCRIPTION
    Copia la fuente real modpack\* a la raiz del paquete y superpone la configuracion de runtime:
      <raiz>\config\build.config.json       (preferencia: config\build.config.json del proyecto; si no, modpack\config)
      <raiz>\config\compatible_apps.json    (preferencia: modpack\config\compatible_apps.json, que es el catalogo de runtime
                                             con payloadPatterns/languagePackPatterns que consume el loader; si no existe,
                                             se usa config\compatible_apps.json como fallback con advertencia)
      <raiz>\config\services.profile.json   (config\services.profile.json del proyecto)
    Payloads:
      sources\apps\*                    -> <raiz>\payloads\apps\  (recursivo)
      sources\drivers\sdio_packs\*      -> <raiz>\payloads\SDIO\  (recursivo)
    Drivers (para Instalar-Drivers.cmd, que ya viene de modpack\ a la raiz del kit):
      sources\drivers\<categoria>\...   -> <raiz>\Drivers\<categoria>\...  (solo carpetas con .inf; solo
                                           .inf/.sys/.cat/.dll/.man; excluye sdio_packs y acpi)
    No copia sources\uefi ni sources\updates. No descarga nada ni inventa binarios.

    Evalua una lista minima esperada (VC++ AIO, .NET 4.8 + LP espanol, WMF 5.1 KB3191566 x64, DirectX, VxKex-NEXT x64,
    LAV Filters, Mesa3D, Supermium o r3dfox x64, uBlock Origin, 7-Zip x64, SumatraPDF x64, MPC-HC, Simplewall x64, SDIO x64).
    Para las apps presentes en el catalogo de runtime usa sus payloadPatterns/excludePatterns/languagePackPatterns con la
    misma semantica -like sobre el nombre de archivo que el loader; para uBlock Origin y SDIO (sin entrada en el catalogo)
    usa patrones builtin documentados en el manifiesto. Un payload ausente NO aborta la construccion del kit: queda
    registrado en payloadsMissing y el paquete NO se declara completo.

    Requiere el runtime minimo (lanzador .bat, Apply-ModPack.ps1, AdaptiveMemory.ps1, FirewallHardening.ps1,
    Install-ModernEcosystem.ps1, Install-DriversSDIO.ps1, Win7RevivalToolkit.ps1, lib\Revival.Common.ps1,
    lib\Revival.Hardware.ps1, lib\Revival.ModernApps.ps1 y config\compatible_apps.json). Si falta alguno se lanza un error
    claro antes de limpiar el destino; no se crean stubs.
    Valida la sintaxis PS 5.1 de TODOS los .ps1 copiados. Anade BOM UTF-8 solo a las COPIAS de scripts PowerShell sin BOM
    que contienen caracteres no ASCII (el original modpack\ no se modifica) y normaliza .bat/.cmd de salida a CRLF.
    Genera output\MODPACK_MANIFEST.json, output\MODPACK_REPORT.md, VERSION.txt dentro del kit y el ZIP opcional
    output\Win7_x64_Revival_ModPack.zip. Actualiza solo la entrada del ZIP ModPack en output\SHA256SUMS.txt (preserva
    otras lineas, p. ej. la ISO de la Fase 7). Si work\build_state.json existe, anade modpack a completedPhases y el
    objeto modpack de forma atomica; si no existe no es un error.
.PARAMETER OutputRoot
    Directorio de salida; por defecto <proyecto>\output. El destino es siempre <OutputRoot>\Win7_x64_Revival_ModPack.
.PARAMETER SkipZip
    No crea el ZIP. El kit se valida igualmente. Si se reconstruye el kit se elimina el ZIP anterior para no dejar una
    entrega obsoleta y se quita su linea de SHA256SUMS.txt.
.PARAMETER SkipHash
    Omite el SHA-256 por archivo del manifiesto (el hash del ZIP, si se crea, si se calcula).
.PARAMETER Force
    Permite limpiar un destino existente que no parezca una compilacion previa del ModPack. Un destino reconocido
    (contiene VERSION.txt o el lanzador) se puede reconstruir sin -Force.
.PARAMETER DryRun
    Igual que -WhatIf: valida fuentes y muestra el plan sin limpiar, copiar ni escribir artefactos.
.NOTES
    No requiere Administrador. Codigo de salida 0 si el kit se construyo (aunque falten payloads o el ZIP opcional falle);
    distinto de 0 si falla la copia/validacion del runtime, la configuracion obligatoria o la escritura del manifiesto.
    Un ZIP fallido es una advertencia: la carpeta del kit sigue siendo valida si el resto esta completo.
#>
[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Low')]
param(
    [string]$OutputRoot = '',
    [switch]$SkipZip,
    [switch]$SkipHash,
    [switch]$Force,
    [switch]$DryRun
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '00_common.ps1')

function Get-OptProp {
    param([object]$Object, [string]$Name, [object]$Default = $null)
    if ($null -eq $Object) { return $Default }
    if ($Object -is [System.Collections.IDictionary]) {
        if ($Object.Contains($Name)) { return $Object[$Name] }
        return $Default
    }
    $prop = $Object.PSObject.Properties[$Name]
    if ($null -ne $prop) { return $prop.Value }
    return $Default
}

function ConvertTo-RevivalBool {
    param([object]$Value)
    if ($null -eq $Value) { return $false }
    if ($Value -is [bool]) { return [bool]$Value }
    if ($Value -is [string]) { return ($Value -match '^(true|1|yes|si)$') }
    return [bool]$Value
}

function Write-Utf8File {
    param([string]$Path, [string]$Content, [switch]$WithBom)
    $parent = Split-Path -Parent $Path
    if ($parent -and -not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
    $enc = New-Object System.Text.UTF8Encoding($WithBom.IsPresent)
    [System.IO.File]::WriteAllText($Path, $Content, $enc)
}

function Write-JsonFile {
    param([string]$Path, [object]$Data)
    $json = $Data | ConvertTo-Json -Depth 14
    Write-Utf8File -Path $Path -Content ($json + [Environment]::NewLine)
}

function Write-JsonFileAtomic {
    param([string]$Path, [object]$Data)
    $parent = Split-Path -Parent $Path
    $tmp = Join-Path $parent ((Split-Path -Leaf $Path) + '.' + $PID + '.tmp')
    Write-JsonFile -Path $tmp -Data $Data
    try {
        if (Test-Path -LiteralPath $Path) { [System.IO.File]::Replace($tmp, $Path, $null) }
        else { Move-Item -LiteralPath $tmp -Destination $Path -Force }
    }
    catch {
        if (Test-Path -LiteralPath $tmp) { Move-Item -LiteralPath $tmp -Destination $Path -Force }
    }
    finally {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
    }
}

function Get-NormalizedDir {
    param([string]$Path)
    $full = [System.IO.Path]::GetFullPath($Path)
    $rootPath = [System.IO.Path]::GetPathRoot($full)
    if ($full.Length -gt $rootPath.Length) { $full = $full.TrimEnd('\', '/') }
    return $full
}

function Get-RelativePathFromRoot {
    param([string]$RootPath, [string]$Path)
    $r = [System.IO.Path]::GetFullPath($RootPath).TrimEnd('\', '/') + [System.IO.Path]::DirectorySeparatorChar
    $p = [System.IO.Path]::GetFullPath($Path)
    if ($p.StartsWith($r, [System.StringComparison]::OrdinalIgnoreCase)) { return $p.Substring($r.Length) }
    return $p
}

function Get-PathForReport {
    param([string]$RootPath, [string]$Path)
    $r = [System.IO.Path]::GetFullPath($RootPath).TrimEnd('\', '/') + [System.IO.Path]::DirectorySeparatorChar
    $p = [System.IO.Path]::GetFullPath($Path)
    if ($p.StartsWith($r, [System.StringComparison]::OrdinalIgnoreCase)) { return $p.Substring($r.Length) }
    return $p
}

function Format-MB {
    param([long]$Bytes)
    return [math]::Round(($Bytes / 1MB), 2)
}

function Test-PlaceholderFileName {
    param([string]$Name)
    if ([string]::IsNullOrWhiteSpace($Name)) { return $true }
    $n = $Name.ToLowerInvariant()
    return (@('.gitkeep', '.gitignore', '.ds_store', 'thumbs.db', 'desktop.ini') -contains $n)
}

function Test-PayloadPlaceholder {
    param([string]$RelPath, [string]$Name)
    if (Test-PlaceholderFileName -Name $Name) { return $true }
    if ($RelPath -notmatch '/' -and $Name -match '^(?i)(readme|leeme)(\..*)?$') { return $true }
    return $false
}

function Copy-RevivalTree {
    param(
        [Parameter(Mandatory = $true)][string]$SourceDir,
        [Parameter(Mandatory = $true)][string]$DestDir
    )
    $copied = New-Object System.Collections.Generic.List[string]
    if (-not (Test-Path -LiteralPath $SourceDir -PathType Container)) { return @() }
    if (-not (Test-Path -LiteralPath $DestDir -PathType Container)) { New-Item -ItemType Directory -Path $DestDir -Force | Out-Null }
    $stack = New-Object System.Collections.Stack
    $stack.Push('')
    while ($stack.Count -gt 0) {
        $rel = [string]$stack.Pop()
        $src = $SourceDir
        $dst = $DestDir
        if ($rel) { $src = Join-Path $SourceDir $rel; $dst = Join-Path $DestDir $rel }
        if (-not (Test-Path -LiteralPath $dst -PathType Container)) { New-Item -ItemType Directory -Path $dst -Force | Out-Null }
        $items = @(Get-ChildItem -LiteralPath $src -Force -ErrorAction Stop)
        foreach ($item in $items) {
            $itemRel = $item.Name
            if ($rel) { $itemRel = Join-Path $rel $item.Name }
            if ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
                Write-Log ('Se omite punto de reanalisis al copiar: ' + $itemRel) 'WARN'
                continue
            }
            $target = Join-Path $dst $item.Name
            if ($item.PSIsContainer) { $stack.Push($itemRel) }
            else {
                Copy-Item -LiteralPath $item.FullName -Destination $target -Force
                $copied.Add($itemRel)
            }
        }
    }
    return @($copied.ToArray())
}

function Remove-TreeForRebuild {
    param([string]$Dir)
    $full = [System.IO.Path]::GetFullPath($Dir)
    if (-not (Test-Path -LiteralPath $full)) { return }
    $item = Get-Item -LiteralPath $full -Force
    if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { throw ('Se rechaza limpiar un destino que es un punto de reanalisis: ' + $full) }
    try { Remove-Item -LiteralPath $full -Recurse -Force }
    catch {
        $files = @(Get-ChildItem -LiteralPath $full -Recurse -Force -File -ErrorAction SilentlyContinue)
        foreach ($f in $files) {
            try { $f.Attributes = ($f.Attributes -band (-bnot [System.IO.FileAttributes]::ReadOnly)) } catch { }
        }
        Remove-Item -LiteralPath $full -Recurse -Force
    }
}

function Get-PeMachineValue {
    param([string]$Path)
    $fs = $null
    $br = $null
    try {
        $fs = [System.IO.File]::Open($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        $br = New-Object System.IO.BinaryReader($fs)
        if ($fs.Length -lt 64) { return 0 }
        $fs.Position = 0
        if ($br.ReadUInt16() -ne 0x5A4D) { return 0 }
        $fs.Position = 0x3C
        $peOffset = [int]$br.ReadInt32()
        if ($peOffset -le 0 -or ($peOffset + 6) -gt $fs.Length) { return 0 }
        $fs.Position = $peOffset
        if ($br.ReadUInt32() -ne 0x00004550) { return 0 }
        return [int]$br.ReadUInt16()
    }
    catch { return 0 }
    finally { if ($br) { $br.Dispose() } elseif ($fs) { $fs.Dispose() } }
}

function Test-PeFileX64 {
    param([string]$Path)
    return ((Get-PeMachineValue -Path $Path) -eq 0x8664)
}

function Optimize-CopiedScriptEncoding {
    param([string]$Path)
    $bytes = [System.IO.File]::ReadAllBytes($Path)
    if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) { return [ordered]@{ changed = $false; action = 'utf8-bom-present'; encoding = 'utf-8-bom' } }
    if ($bytes.Length -ge 2 -and (($bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) -or ($bytes[0] -eq 0xFE -and $bytes[1] -eq 0xFF))) { return [ordered]@{ changed = $false; action = 'utf16-bom-present'; encoding = 'utf-16-bom' } }
    $strict = New-Object System.Text.UTF8Encoding($false, $true)
    $text = $null
    $wasAnsi = $false
    try { $text = $strict.GetString($bytes) }
    catch { $text = [System.Text.Encoding]::Default.GetString($bytes); $wasAnsi = $true }
    $hasNonAscii = $false
    foreach ($ch in $text.ToCharArray()) { if ([int]$ch -gt 127) { $hasNonAscii = $true; break } }
    if (-not $hasNonAscii) { return [ordered]@{ changed = $false; action = 'ascii-sin-cambios'; encoding = 'ascii' } }
    $payload = (New-Object System.Text.UTF8Encoding($false)).GetBytes($text)
    $all = New-Object byte[] ($payload.Length + 3)
    $all[0] = 0xEF; $all[1] = 0xBB; $all[2] = 0xBF
    [Array]::Copy($payload, 0, $all, 3, $payload.Length)
    [System.IO.File]::WriteAllBytes($Path, $all)
    $action = 'utf8-sin-bom-a-utf8-bom'
    if ($wasAnsi) { $action = 'ansi-a-utf8-bom' }
    return [ordered]@{ changed = $true; action = $action; encoding = 'utf-8-bom' }
}

function Normalize-CopiedBatchNewlines {
    param([string]$Path)
    $bytes = [System.IO.File]::ReadAllBytes($Path)
    if ($bytes.Length -ge 2 -and (($bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) -or ($bytes[0] -eq 0xFE -and $bytes[1] -eq 0xFF))) { return $false }
    $hasBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
    if ($hasBom) { $text = [System.Text.Encoding]::UTF8.GetString($bytes, 3, $bytes.Length - 3) }
    else {
        $wasAnsi = $false
        $strict = New-Object System.Text.UTF8Encoding($false, $true)
        try { $text = $strict.GetString($bytes) }
        catch { $text = [System.Text.Encoding]::Default.GetString($bytes); $wasAnsi = $true }
    }
    $normalized = [System.Text.RegularExpressions.Regex]::Replace($text, '\r\n|\r|\n', "`r`n")
    if ($normalized -ceq $text) { return $false }
    if ($hasBom) {
        $payload = (New-Object System.Text.UTF8Encoding($false)).GetBytes($normalized)
        $all = New-Object byte[] ($payload.Length + 3)
        $all[0] = 0xEF; $all[1] = 0xBB; $all[2] = 0xBF
        [Array]::Copy($payload, 0, $all, 3, $payload.Length)
        [System.IO.File]::WriteAllBytes($Path, $all)
    }
    else {
        $enc = if ($wasAnsi) { [System.Text.Encoding]::Default } else { New-Object System.Text.UTF8Encoding($false, $true) }
        [System.IO.File]::WriteAllBytes($Path, $enc.GetBytes($normalized))
    }
    return $true
}

function Find-CatalogAppById {
    param([object[]]$CatalogApps, [string]$Id)
    if ([string]::IsNullOrWhiteSpace($Id)) { return $null }
    foreach ($a in @($CatalogApps)) {
        if (([string](Get-OptProp $a 'id' '')) -ieq $Id) { return $a }
    }
    return $null
}

function Find-CatalogAppFuzzy {
    param([object[]]$CatalogApps, [string]$FuzzyRegex)
    if ([string]::IsNullOrWhiteSpace($FuzzyRegex)) { return $null }
    foreach ($a in @($CatalogApps)) {
        $hay = [string](Get-OptProp $a 'id' '') + ' ' + [string](Get-OptProp $a 'name' '')
        if ($hay -match $FuzzyRegex) { return $a }
    }
    return $null
}

function Get-CatalogMatchFiles {
    param([object]$AppEntry, [object[]]$Files, [ValidateSet('base', 'languagePack')][string]$Kind = 'base')
    if ($null -eq $AppEntry -or $null -eq $Files) { return @() }
    if ($Kind -eq 'languagePack') { $patterns = @(Get-OptProp $AppEntry 'languagePackPatterns' @()) }
    else { $patterns = @(Get-OptProp $AppEntry 'payloadPatterns' @()) }
    $excludes = @(Get-OptProp $AppEntry 'excludePatterns' @())
    if ($patterns.Count -eq 0) { return @() }
    $matched = New-Object System.Collections.Generic.List[object]
    foreach ($f in @($Files)) {
        $name = [string]$f.name
        $excluded = $false
        foreach ($ex in $excludes) {
            if (-not [string]::IsNullOrWhiteSpace([string]$ex) -and ($name -like [string]$ex)) { $excluded = $true; break }
        }
        if ($excluded) { continue }
        $hit = $false
        foreach ($p in $patterns) {
            if (-not [string]::IsNullOrWhiteSpace([string]$p) -and ($name -like [string]$p)) { $hit = $true; break }
        }
        if ($hit) { $matched.Add($f) }
    }
    return @($matched.ToArray())
}

function Get-BuiltinMatches {
    param([object]$Def, [object[]]$Files)
    $matched = New-Object System.Collections.Generic.List[object]
    $regexes = @($Def.builtin)
    foreach ($f in @($Files)) {
        $hit = $false
        foreach ($rx in $regexes) { if (([string]$f.rel) -match [string]$rx) { $hit = $true; break } }
        if (-not $hit) { continue }
        if ([bool]$Def.peX64) {
            if (([string]$f.name) -notmatch '\.exe$') { continue }
            if (-not (Test-PeFileX64 -Path ([string]$f.full))) { continue }
        }
        $matched.Add($f)
    }
    return @($matched.ToArray())
}

function Test-PayloadExpectation {
    param([object]$Def, [object[]]$CatalogApps, [object[]]$AppsFiles, [object[]]$SdioFiles)
    $files = $AppsFiles
    if ([string]$Def.scope -eq 'sdio') { $files = $SdioFiles }
    $result = [ordered]@{
        id = [string]$Def.id
        label = [string]$Def.label
        scope = [string]$Def.scope
        required = $true
        present = $false
        status = 'missing'
        matchedFiles = @()
        patternSource = 'builtin'
        patterns = @($Def.builtin)
        catalogAppId = ''
        alternatives = @()
        note = ''
    }
    $altIds = @(Get-OptProp $Def 'alternatives' @())
    if ($altIds.Count -gt 0) {
        $altResults = @()
        $allMatched = New-Object System.Collections.Generic.List[string]
        $anyFound = $false
        $catalogAltCount = 0
        $allPatterns = @()
        foreach ($altId in $altIds) {
            $altApp = Find-CatalogAppById -CatalogApps $CatalogApps -Id ([string]$altId)
            if ($null -ne $altApp) {
                $catalogAltCount++
                $m = @(Get-CatalogMatchFiles -AppEntry $altApp -Files $files -Kind 'base')
                if ([bool]$Def.peX64) { $m = @($m | Where-Object { ([string]$_.name) -match '\.exe$' -and (Test-PeFileX64 -Path ([string]$_.full)) }) }
                $isFound = ($m.Count -gt 0)
                if ($isFound) { $anyFound = $true }
                $mf = @($m | ForEach-Object { [string]$_.rel })
                foreach ($x in $mf) { if (-not $allMatched.Contains($x)) { $allMatched.Add($x) } }
                $allPatterns += @(Get-OptProp $altApp 'payloadPatterns' @())
                $altResults += [ordered]@{ appId = [string]$altId; present = $isFound; matchedFiles = @($mf); patternSource = ('catalog:' + [string]$altId + ':payloadPatterns') }
            }
            else {
                $altResults += [ordered]@{ appId = [string]$altId; present = $false; matchedFiles = @(); patternSource = 'catalog-ausente' }
            }
        }
        if ($catalogAltCount -gt 0) {
            $result['patternSource'] = 'catalog:alternatives'
            $result['patterns'] = @($allPatterns)
        }
        else {
            $bm = @(Get-BuiltinMatches -Def $Def -Files $files)
            foreach ($f in $bm) { if (-not $allMatched.Contains([string]$f.rel)) { $allMatched.Add([string]$f.rel) } }
            if ($bm.Count -gt 0) { $anyFound = $true }
            $result['patternSource'] = 'builtin'
            $result['patterns'] = @($Def.builtin)
        }
        $result['present'] = $anyFound
        $result['status'] = $(if ($anyFound) { 'found' } else { 'missing' })
        $result['matchedFiles'] = @($allMatched.ToArray())
        $result['alternatives'] = @($altResults)
        $result['note'] = 'Basta con que una de las alternativas (Supermium x64 o r3dfox x64) este presente.'
        return $result
    }

    $entry = $null
    if ($Def.catalogId) { $entry = Find-CatalogAppById -CatalogApps $CatalogApps -Id ([string]$Def.catalogId) }
    if ($null -eq $entry -and $Def.fuzzy) { $entry = Find-CatalogAppFuzzy -CatalogApps $CatalogApps -FuzzyRegex ([string]$Def.fuzzy) }
    if ($null -ne $entry) {
        $result['catalogAppId'] = [string](Get-OptProp $entry 'id' '')
        $kind = 'base'
        if ([string]$Def.kind -eq 'languagePack') { $kind = 'languagePack' }
        $kindKey = 'payloadPatterns'
        if ($kind -eq 'languagePack') { $kindKey = 'languagePackPatterns' }
        $pat = @(Get-OptProp $entry $kindKey @())
        if ($pat.Count -gt 0) {
            $m = @(Get-CatalogMatchFiles -AppEntry $entry -Files $files -Kind $kind)
            if ([bool]$Def.peX64) { $m = @($m | Where-Object { ([string]$_.name) -match '\.exe$' -and (Test-PeFileX64 -Path ([string]$_.full)) }) }
            $result['patternSource'] = 'catalog:' + [string]$entry.id + ':' + $kindKey
            $result['patterns'] = @($pat)
            $result['present'] = ($m.Count -gt 0)
            $result['status'] = $(if ($m.Count -gt 0) { 'found' } else { 'missing' })
            $result['matchedFiles'] = @($m | ForEach-Object { [string]$_.rel })
            if ($kind -eq 'languagePack') { $result['note'] = 'Patron languagePackPatterns del catalogo de runtime.' }
            else { $result['note'] = 'Patron payloadPatterns/excludePatterns del catalogo de runtime (misma semantica -like sobre el nombre de archivo).' }
            return $result
        }
        $result['note'] = 'La app existe en el catalogo pero sin ' + $kindKey + '; se aplica el patron builtin del empaquetador.'
    }
    $bm = @(Get-BuiltinMatches -Def $Def -Files $files)
    $result['patternSource'] = 'builtin'
    $result['patterns'] = @($Def.builtin)
    $result['present'] = ($bm.Count -gt 0)
    $result['status'] = $(if ($bm.Count -gt 0) { 'found' } else { 'missing' })
    $result['matchedFiles'] = @($bm | ForEach-Object { [string]$_.rel })
    if (-not $result['note']) { $result['note'] = 'Sin entrada aplicable en el catalogo de runtime; se aplica el patron builtin del empaquetador.' }
    return $result
}

function Get-PayloadInventory {
    param([string]$RootDir)
    $items = New-Object System.Collections.Generic.List[object]
    if (-not (Test-Path -LiteralPath $RootDir -PathType Container)) { return @() }
    $files = @(Get-ChildItem -LiteralPath $RootDir -Recurse -Force -File -ErrorAction SilentlyContinue | Sort-Object FullName)
    foreach ($f in $files) {
        $rel = (Get-RelativePathFromRoot -RootPath $RootDir -Path $f.FullName).Replace('\', '/')
        if (Test-PayloadPlaceholder -RelPath $rel -Name $f.Name) { continue }
        $items.Add([pscustomobject]@{ rel = $rel; name = $f.Name; full = $f.FullName; bytes = [int64]$f.Length })
    }
    return @($items.ToArray())
}

function Invoke-ModpackZipBuild {
    param([string]$TargetDir, [string]$ZipPath, [string]$SevenZip)
    $errors = New-Object System.Collections.Generic.List[string]
    if (Test-Path -LiteralPath $ZipPath) { Remove-Item -LiteralPath $ZipPath -Force }
    $method = ''
    $zipOk = $false

    if ($SevenZip -and (Test-Path -LiteralPath $SevenZip -PathType Leaf)) {
        Write-Log ('Creando ZIP con 7-Zip: ' + $SevenZip) 'INFO'
        Push-Location -LiteralPath $TargetDir
        try {
            $res = Invoke-NativeCommand -FilePath $SevenZip -Arguments @('a', '-tzip', '-mx=5', '-y', '-bso0', '-bsp0', $ZipPath, '*')
        }
        finally { Pop-Location }
        if ($res.ExitCode -eq 0 -and (Test-Path -LiteralPath $ZipPath -PathType Leaf)) { $method = '7z' }
        else {
            $tail = (@($res.Output | Select-Object -Last 6)) -join ' | '
            $errors.Add('7z fallo (codigo ' + $res.ExitCode + '): ' + $tail)
            if (Test-Path -LiteralPath $ZipPath) { Remove-Item -LiteralPath $ZipPath -Force -ErrorAction SilentlyContinue }
        }
    }
    else {
        $errors.Add('7z.exe no disponible en la ruta configurada ni en PATH; se intenta System.IO.Compression.ZipFile.')
    }

    if (-not $method) {
        try {
            Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction Stop
            Write-Log 'Creando ZIP con System.IO.Compression.ZipFile (IncludeBaseDirectory=false)...' 'INFO'
            [System.IO.Compression.ZipFile]::CreateFromDirectory($TargetDir, $ZipPath, [System.IO.Compression.CompressionLevel]::Optimal, $false)
            if (Test-Path -LiteralPath $ZipPath -PathType Leaf) { $method = 'System.IO.Compression.ZipFile' }
            else { $errors.Add('.NET ZipFile no genero el archivo ZIP.') }
        }
        catch {
            $errors.Add('.NET ZipFile fallo: ' + $_.Exception.Message)
            if (Test-Path -LiteralPath $ZipPath) { Remove-Item -LiteralPath $ZipPath -Force -ErrorAction SilentlyContinue }
        }
    }
    if (-not $method) { return [ordered]@{ success = $false; method = ''; entries = 0; verifiedOpen = $false; containsKeyRuntime = $false; errors = @($errors.ToArray()) } }

    # Verificacion: abrir el ZIP y comprobar entradas clave.
    $entries = 0
    $verified = $false
    $containsKey = $false
    try {
        Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction Stop
        $zip = [System.IO.Compression.ZipFile]::OpenRead($ZipPath)
        try {
            $names = New-Object System.Collections.Generic.List[string]
            foreach ($e in $zip.Entries) {
                $entries++
                $names.Add(($e.FullName.Replace('\', '/')))
            }
            $requiredEntries = @('Apply-ModPack.ps1', 'Instalar_Win7_Revival_Mod.bat', 'lib/Revival.Common.ps1', 'config/compatible_apps.json')
            $missingEntries = @()
            foreach ($req in $requiredEntries) {
                $found = $false
                foreach ($n in $names) { if ($n -ieq $req) { $found = $true; break } }
                if (-not $found) { $missingEntries += $req }
            }
            $containsKey = ($missingEntries.Count -eq 0)
            $verified = ($entries -gt 0)
            if (-not $verified) { $errors.Add('El ZIP se abrio pero no contiene entradas.') }
            if (-not $containsKey) { $errors.Add('Al ZIP le faltan entradas clave del runtime: ' + ($missingEntries -join ', ')) }
        }
        finally { $zip.Dispose() }
    }
    catch {
        $errors.Add('No se pudo abrir/verificar el ZIP con ZipFile.OpenRead: ' + $_.Exception.Message)
        $verified = $false
        $containsKey = $false
    }
    $zipOk = ($verified -and $containsKey -and $errors.Count -eq 0 -and (Test-Path -LiteralPath $ZipPath -PathType Leaf))
    if (-not $zipOk) {
        if (Test-Path -LiteralPath $ZipPath) { Remove-Item -LiteralPath $ZipPath -Force -ErrorAction SilentlyContinue }
        $method = ''
    }
    return [ordered]@{ success = $zipOk; method = $method; entries = $entries; verifiedOpen = $verified; containsKeyRuntime = $containsKey; errors = @($errors.ToArray()) }
}

function Update-Sha256SumsEntry {
    param([string]$ChecksumPath, [string]$FileName, [string]$Hash)
    $lines = New-Object System.Collections.Generic.List[string]
    if (Test-Path -LiteralPath $ChecksumPath -PathType Leaf) {
        foreach ($l in @(Get-Content -LiteralPath $ChecksumPath -ErrorAction Stop)) {
            $line = [string]$l
            $escaped = [regex]::Escape($FileName)
            if ($line -match ('\s\*?' + $escaped + '\s*$')) { continue }
            if (-not [string]::IsNullOrWhiteSpace($line)) { $lines.Add($line) }
        }
    }
    if ($Hash) { $lines.Add(($Hash + ' *' + $FileName)) }
    if ($lines.Count -eq 0) {
        if (Test-Path -LiteralPath $ChecksumPath -PathType Leaf) { Remove-Item -LiteralPath $ChecksumPath -Force }
        return
    }
    Write-Utf8File -Path $ChecksumPath -Content (($lines.ToArray() -join "`r`n") + $(if ($lines.Count -gt 0) { "`r`n" } else { '' }))
}

function Update-StateWithModpack {
    param([string]$StatePath, [object]$ModpackInfo)
    if (-not (Test-Path -LiteralPath $StatePath -PathType Leaf)) {
        Write-Log ('No existe ' + $StatePath + '; la Fase 6 no crea ni modifica state (ejecucion independiente).') 'INFO'
        return $false
    }
    try {
        $state = Read-RevivalJson -Path $StatePath
        $phases = @()
        $rawPhases = Get-OptProp $state 'completedPhases' $null
        if ($null -ne $rawPhases) { $phases = @($rawPhases | ForEach-Object { [string]$_ }) }
        if ($phases -notcontains 'modpack') { $phases += 'modpack' }
        $state | Add-Member -NotePropertyName completedPhases -NotePropertyValue @($phases) -Force
        $state | Add-Member -NotePropertyName modpack -NotePropertyValue ([pscustomobject]$ModpackInfo) -Force
        Write-JsonFileAtomic -Path $StatePath -Data $state
        Write-Log ('State actualizado atomicamente: completedPhases incluye modpack (' + ($phases -join ', ') + ').') 'OK'
        return $true
    }
    catch {
        Write-Log ('No se pudo actualizar work\build_state.json (la Fase 6 continua): ' + $_.Exception.Message) 'WARN'
        return $false
    }
}

# ---------------------------------------------------------------------------
# Inicio
# ---------------------------------------------------------------------------
$root = Get-RevivalRoot
$dryRun = ($DryRun.IsPresent -or [bool]$WhatIfPreference)
Initialize-RevivalLog -Name '06_build_modpack' | Out-Null
Write-SectionBanner 'FASE 6 - Construccion del ModPack (codigo/kit + payloads disponibles)'
$stage = 'inicio'

try {
    $modpackSource = Join-Path $root 'modpack'
    $appsSource = Join-Path $root 'sources\apps'
    $sdioSource = Join-Path $root 'sources\drivers\sdio_packs'
    $projectConfigDir = Join-Path $root 'config'

    if ([string]::IsNullOrWhiteSpace($OutputRoot)) { $outputRootFull = Get-NormalizedDir (Join-Path $root 'output') }
    else {
        if ([System.IO.Path]::IsPathRooted($OutputRoot)) { $outputRootFull = Get-NormalizedDir $OutputRoot }
        else { $outputRootFull = Get-NormalizedDir (Join-Path $root $OutputRoot) }
    }
    $targetDir = Join-Path $outputRootFull 'Win7_x64_Revival_ModPack'
    $targetDir = Get-NormalizedDir $targetDir
    $parentDir = Get-NormalizedDir ([System.IO.Path]::GetDirectoryName($targetDir))
    if (-not [string]::Equals($parentDir, $outputRootFull, [System.StringComparison]::OrdinalIgnoreCase)) { throw ('Ruta destino rechazada (no es hija directa de OutputRoot): ' + $targetDir) }
    if (-not [string]::Equals((Split-Path -Leaf $targetDir), 'Win7_x64_Revival_ModPack', [System.StringComparison]::OrdinalIgnoreCase)) { throw ('Ruta destino rechazada (nombre inesperado): ' + $targetDir) }

    $manifestPath = Join-Path $outputRootFull 'MODPACK_MANIFEST.json'
    $reportPath = Join-Path $outputRootFull 'MODPACK_REPORT.md'
    $checksumPath = Join-Path $outputRootFull 'SHA256SUMS.txt'
    $zipPath = Join-Path $outputRootFull 'Win7_x64_Revival_ModPack.zip'
    $statePath = Join-Path $root 'work\build_state.json'
    $outputFolderIsProjectOutput = [string]::Equals($outputRootFull, (Get-NormalizedDir (Join-Path $root 'output')), [System.StringComparison]::OrdinalIgnoreCase)

    # --- Preflight de fuente y runtime (antes de tocar el destino) -----------
    $stage = 'preflight'
    if (-not (Test-Path -LiteralPath $modpackSource -PathType Container)) { throw ('No existe la fuente del ModPack: ' + $modpackSource) }
    $runtimeRequired = @(
        'Instalar_Win7_Revival_Mod.bat',
        'Apply-ModPack.ps1',
        'AdaptiveMemory.ps1',
        'FirewallHardening.ps1',
        'Install-ModernEcosystem.ps1',
        'Install-DriversSDIO.ps1',
        'Win7RevivalToolkit.ps1',
        'lib\Revival.Common.ps1',
        'lib\Revival.Hardware.ps1',
        'lib\Revival.ModernApps.ps1'
    )
    $runtimeMissing = @()
    foreach ($rf in $runtimeRequired) {
        if (-not (Test-Path -LiteralPath (Join-Path $modpackSource $rf) -PathType Leaf)) { $runtimeMissing += $rf }
    }

    # Configuracion de runtime: seleccion documentada de cada archivo.
    $rootBuildConfig = Join-Path $projectConfigDir 'build.config.json'
    $mpBuildConfig = Join-Path $modpackSource 'config\build.config.json'
    $buildConfigSource = ''
    if (Test-Path -LiteralPath $rootBuildConfig -PathType Leaf) { $buildConfigSource = $rootBuildConfig }
    elseif (Test-Path -LiteralPath $mpBuildConfig -PathType Leaf) { $buildConfigSource = $mpBuildConfig }

    $mpCatalog = Join-Path $modpackSource 'config\compatible_apps.json'
    $rootCatalog = Join-Path $projectConfigDir 'compatible_apps.json'
    $catalogSource = ''
    $catalogSourceKind = ''
    if (Test-Path -LiteralPath $mpCatalog -PathType Leaf) { $catalogSource = $mpCatalog; $catalogSourceKind = 'modpack-runtime-catalog' }
    elseif (Test-Path -LiteralPath $rootCatalog -PathType Leaf) { $catalogSource = $rootCatalog; $catalogSourceKind = 'project-catalog-fallback' }
    $servicesSource = Join-Path $projectConfigDir 'services.profile.json'

    $configMissing = @()
    if (-not $buildConfigSource) { $configMissing += 'build.config.json (buscado en config\ del proyecto y modpack\config)' }
    if (-not $catalogSource) { $configMissing += 'compatible_apps.json (buscado en modpack\config y config\ del proyecto)' }
    if (-not (Test-Path -LiteralPath $servicesSource -PathType Leaf)) { $configMissing += 'services.profile.json (config\ del proyecto)' }

    $preflightErrors = New-Object System.Collections.Generic.List[string]
    if ($runtimeMissing.Count -gt 0) { $preflightErrors.Add('Runtime del ModPack incompleto en modpack\. Faltan: ' + ($runtimeMissing -join ', ') + '. No se construye una salida invalida ni se crean stubs.') }
    if ($configMissing.Count -gt 0) { $preflightErrors.Add('Configuracion obligatoria ausente: ' + ($configMissing -join '; ') + '.') }

    $cfg = $null
    $catalog = $null
    if (-not $preflightErrors.Contains('__none__') -and $buildConfigSource) {
        try { $cfg = Read-RevivalJson -Path $buildConfigSource } catch { $preflightErrors.Add('build.config.json invalido (' + $buildConfigSource + '): ' + $_.Exception.Message) }
    }
    $catalogApps = @()
    if ($catalogSource) {
        try {
            $catalog = Read-RevivalJson -Path $catalogSource
            $catalogApps = @(Get-OptProp $catalog 'apps' @())
        }
        catch { $preflightErrors.Add('compatible_apps.json invalido (' + $catalogSource + '): ' + $_.Exception.Message) }
    }
    if ($servicesSource -and (Test-Path -LiteralPath $servicesSource -PathType Leaf)) {
        try { [void](Read-RevivalJson -Path $servicesSource) } catch { $preflightErrors.Add('services.profile.json invalido: ' + $_.Exception.Message) }
    }

    if ($preflightErrors.Count -gt 0) {
        foreach ($pe in $preflightErrors) { Write-Log $pe 'ERROR' }
        throw ($preflightErrors -join ' ')
    }

    $projectName = [string](Get-OptProp $cfg 'projectName' 'Win7-x64-Revival')
    $projectVersion = [string](Get-OptProp $cfg 'version' '(desconocida)')
    $profile = [string](Get-OptProp $cfg 'profile' '(no declarado)')
    $architecture = [string](Get-OptProp $cfg 'architecture' '')
    if ($architecture -and $architecture -ne 'amd64') { Write-Log ('Aviso: build.config.json declara architecture=' + $architecture + ' (se esperaba amd64).') 'WARN' }

    # Configuracion efectiva que se copiara
    $configPlan = @(
        [ordered]@{ name = 'build.config.json'; source = $buildConfigSource; sourceKind = $(if ([string]::Equals($buildConfigSource, $rootBuildConfig, [System.StringComparison]::OrdinalIgnoreCase)) { 'project-config' } else { 'modpack-config' }) },
        [ordered]@{ name = 'compatible_apps.json'; source = $catalogSource; sourceKind = $catalogSourceKind },
        [ordered]@{ name = 'services.profile.json'; source = $servicesSource; sourceKind = 'project-config' }
    )

    $warnings = New-Object System.Collections.Generic.List[string]
    $rootCatalogExists = Test-Path -LiteralPath $rootCatalog -PathType Leaf
    if ($catalogSourceKind -ne 'modpack-runtime-catalog' -and $rootCatalogExists) {
        $warnings.Add('No existe modpack\config\compatible_apps.json; se usa config\compatible_apps.json como catalogo de runtime. Si ese catalogo no tiene payloadPatterns, la tienda/loader del ModPack podria no localizar payloads.')
    }
    if ($rootCatalogExists -and $catalogSourceKind -eq 'modpack-runtime-catalog') {
        $mpCatHash = Get-RevivalFileHash -Path $mpCatalog
        $rootCatHash = Get-RevivalFileHash -Path $rootCatalog
        if ($mpCatHash -ne $rootCatHash) {
            $warnings.Add('Se copia modpack\config\compatible_apps.json al ModPack (catalogo de runtime con payloadPatterns que usa el loader); config\compatible_apps.json del proyecto es el catalogo de investigacion y difiere. No se sobrescribe el catalogo de runtime con el de la raiz.')
        }
    }
    $catalogHasPatterns = $false
    foreach ($a in $catalogApps) { if (@(Get-OptProp $a 'payloadPatterns' @()).Count -gt 0) { $catalogHasPatterns = $true; break } }
    if ($catalogApps.Count -gt 0 -and -not $catalogHasPatterns) {
        $warnings.Add('El catalogo de runtime elegido no contiene payloadPatterns; la evaluacion de payloads usa patrones builtin del empaquetador.')
    }

    # --- Definicion de la lista minima esperada ------------------------------
    $expectedDefs = @(
        [ordered]@{ id = 'vcredist-aio'; label = 'VC++ AIO (2005-2022, x64 + x86)'; scope = 'apps'; catalogId = 'vcredist-aio'; kind = 'base'; fuzzy = 'vcredist|vc\+\+|visual.*c\+\+|vcpp|vc.?redis'; peX64 = $false; builtin = @('^(?=.*(aio|all.?in.?one)).*(vc|vcredist|visual|redist).*\.(exe|msi|zip|7z)$') }
        [ordered]@{ id = 'dotnet48'; label = '.NET Framework 4.8 - instalador offline'; scope = 'apps'; catalogId = 'dotnet48'; kind = 'base'; fuzzy = 'dotnet|netfx|ndp48|\.net.*4\.8|net48'; peX64 = $false; builtin = @('^(?!.*(lang|language|spanish|espa|\besn\b|esn)).*(ndp48|net48|dotnet48|netfx48|ndp-?48|net.?framework.?4\.?8|netfx.?4\.?8).*\.(exe|msi)$') }
        [ordered]@{ id = 'dotnet48-lp-es'; label = '.NET Framework 4.8 - Language Pack espanol (ESN)'; scope = 'apps'; catalogId = 'dotnet48'; kind = 'languagePack'; fuzzy = 'dotnet|netfx|ndp48|\.net.*4\.8|net48'; peX64 = $false; builtin = @('^(?=.*(ndp48|net48|dotnet48|netfx48|ndp-?48|net.?framework.?4\.?8|netfx.?4\.?8)).*(lang|language|spanish|espa|esn|es-?es|\blp\b).*\.(exe|msi|cab)$') }
        [ordered]@{ id = 'wmf51'; label = 'WMF 5.1 (KB3191566 x64)'; scope = 'apps'; catalogId = 'wmf51'; kind = 'base'; fuzzy = 'wmf|3191566|management.?framework'; peX64 = $false; builtin = @('^(?!.*(x86|win32|32.?bit|w2k8r2)).*(wmf.?5\.?1|kb3191566|windows.?management.?framework.?5).*\.(msu|exe|zip|cab)$') }
        [ordered]@{ id = 'directx'; label = 'DirectX End-User Runtime (junio 2010)'; scope = 'apps'; catalogId = 'directx-jun2010'; kind = 'base'; fuzzy = 'directx'; peX64 = $false; builtin = @('^(?=.*(directx|dxsetup|dxwebsetup|dxredist)).*\.(exe|msi|zip|7z|cab)$') }
        [ordered]@{ id = 'vxkex-next'; label = 'VxKex-NEXT x64'; scope = 'apps'; catalogId = 'vxkex-next'; kind = 'base'; fuzzy = 'vxkex'; peX64 = $false; builtin = @('^(?!.*(x86|win32|32.?bit|i386|debug|source)).*vxkex.*\.(exe|msi|zip|7z|rar)$') }
        [ordered]@{ id = 'lav-filters'; label = 'LAV Filters x64'; scope = 'apps'; catalogId = 'lav-filters'; kind = 'base'; fuzzy = 'lav.?filters'; peX64 = $false; builtin = @('^(?!.*(x86|win32|32.?bit)).*(lav.?filters|lavfilters|lav_splitter|lav_video|lav_audio|lavfilter).*\.(exe|msi|zip|7z|rar)$') }
        [ordered]@{ id = 'mesa3d'; label = 'Mesa3D portable (OpenGL moderno)'; scope = 'apps'; catalogId = 'mesa3d'; kind = 'base'; fuzzy = 'mesa3d|mesa'; peX64 = $false; builtin = @('^(?=.*(mesa3d|mesa.?for.?windows|mesa-?dist|mesalib|opengl32\.dll|libglapi|gallium)).*\.(7z|zip|exe|rar|dll)$') }
        [ordered]@{ id = 'browser'; label = 'Supermium x64 o r3dfox x64 (al menos uno)'; scope = 'apps'; catalogId = ''; kind = 'base'; fuzzy = ''; peX64 = $false; alternatives = @('supermium', 'r3dfox'); builtin = @('^(?!.*(win32|x86|32.?bit|i386|symbols|syms|source)).*(supermium|r3dfox).*\.(exe|msi|zip|7z|rar)$') }
        [ordered]@{ id = 'ublock-origin'; label = 'uBlock Origin (extension .crx/.xpi/.zip/.7z/.rar o manifiesto)'; scope = 'apps'; catalogId = ''; kind = 'base'; fuzzy = 'ublock|uablock|uborigin'; peX64 = $false; builtin = @('^(?=.*(ub(lock|o)([ _-]?origin)?))(.+\.(crx|xpi|zip|7z|rar)$|.*[\\/]manifest\.json$)') }
        [ordered]@{ id = '7zip'; label = '7-Zip x64'; scope = 'apps'; catalogId = '7zip'; kind = 'base'; fuzzy = '7zip|7-zip'; peX64 = $false; builtin = @('^(?!.*(win32|x86|32.?bit|arm64|armv))((?=.*(7-?zip|7z\d{2,4})).*\.(exe|msi|zip|7z)$|7z\.exe$)') }
        [ordered]@{ id = 'sumatrapdf'; label = 'SumatraPDF x64'; scope = 'apps'; catalogId = 'sumatrapdf'; kind = 'base'; fuzzy = 'sumatra'; peX64 = $false; builtin = @('^(?!.*(win32|x86|32.?bit|arm)).*sumatra.?pdf.*\.(exe|msi|zip|7z|rar)$') }
        [ordered]@{ id = 'mpc-hc'; label = 'MPC-HC x64'; scope = 'apps'; catalogId = 'mpc-hc'; kind = 'base'; fuzzy = 'mpc.?hc|mpc-hc'; peX64 = $false; builtin = @('^(?!.*(x86|win32|32.?bit|arm)).*(mpc.?hc|mpc-hc|media.?player.?classic).*\.(exe|msi|zip|7z|rar)$') }
        [ordered]@{ id = 'simplewall'; label = 'Simplewall x64'; scope = 'apps'; catalogId = 'simplewall'; kind = 'base'; fuzzy = 'simplewall'; peX64 = $false; builtin = @('^(?!.*(x86|win32|32.?bit|arm)).*simplewall.*\.(exe|msi|zip|7z|rar)$') }
        [ordered]@{ id = 'sdio-x64'; label = 'SDIO x64 (instalador PE x64; Snappy Driver Installer)'; scope = 'sdio'; catalogId = 'sdio'; kind = 'base'; fuzzy = 'sdio|snappy'; peX64 = $true; builtin = @('^(?!.*(x86|win32|32.?bit|i386)).*(^|[\\/])(sdio|snappydriverinstaller)[^\\/]*\.exe$') }
    )

    Write-Log ('Fuente modpack: ' + $modpackSource) 'INFO'
    Write-Log ('Runtime minimo presente: ' + $runtimeRequired.Count + '/' + $runtimeRequired.Count + ' archivos requeridos.') 'OK'
    Write-Log ('Catalogo de payloads: ' + $catalogSource + ' (' + $catalogApps.Count + ' apps, origen=' + $catalogSourceKind + ')') 'INFO'
    Write-Log ('Payloads fuente: apps=' + $(if (Test-Path -LiteralPath $appsSource -PathType Container) { 'presente' } else { 'ausente' }) + '; sdio_packs=' + $(if (Test-Path -LiteralPath $sdioSource -PathType Container) { 'presente' } else { 'ausente' })) 'INFO'

    # --- Dry run / WhatIf -----------------------------------------------------
    if ($dryRun) {
        Write-Log ('MODO DRY-RUN/WhatIf: no se limpiara, copiara ni escribira ningun artefacto.') 'WARN'
        Write-Log ('Destino que se recrearia: ' + $targetDir) 'INFO'
        Write-Log ('Configuracion: build.config.json <- ' + $buildConfigSource + '; compatible_apps.json <- ' + $catalogSource + '; services.profile.json <- ' + $servicesSource) 'INFO'
        Write-Log ('ZIP: ' + $(if ($SkipZip) { 'omitido por -SkipZip' } else { $zipPath })) 'INFO'
        Write-Log ('Payloads fuente apps: ' + @(Get-PayloadInventory -RootDir $appsSource).Count + ' archivos; sdio_packs: ' + @(Get-PayloadInventory -RootDir $sdioSource).Count + ' archivos.') 'INFO'
        return [pscustomobject]@{
            Success = $true
            DryRun = $true
            Status = 'dry-run'
            OutputRoot = $outputRootFull
            ModPackRoot = $targetDir
            ManifestPath = $manifestPath
            ReportPath = $reportPath
            ZipPath = $(if ($SkipZip) { $null } else { $zipPath })
            RuntimeRequired = $runtimeRequired.Count
            CatalogApps = $catalogApps.Count
            LogFile = (Get-RevivalLogFile)
        }
    }

    # --- Limpieza controlada solo del destino exacto --------------------------
    $stage = 'clean'
    if (Test-Path -LiteralPath $outputRootFull) {
        $oi = Get-Item -LiteralPath $outputRootFull -Force
        if (-not $oi.PSIsContainer) { throw ('OutputRoot existe y no es un directorio: ' + $outputRootFull) }
    }
    if (Test-Path -LiteralPath $targetDir) {
        $ti = Get-Item -LiteralPath $targetDir -Force
        if (-not $ti.PSIsContainer) { throw ('El destino existe y no es un directorio: ' + $targetDir) }
        $recognized = ((Test-Path -LiteralPath (Join-Path $targetDir 'VERSION.txt') -PathType Leaf) -or (Test-Path -LiteralPath (Join-Path $targetDir 'Instalar_Win7_Revival_Mod.bat') -PathType Leaf))
        if (-not $Force -and -not $recognized) {
            throw ('El destino existe y no parece una compilacion previa del ModPack: ' + $targetDir + '. Use -Force para recrearlo bajo su responsabilidad.')
        }
        Remove-TreeForRebuild -Dir $targetDir
        Write-Log ('Destino anterior eliminado (solo ' + $targetDir + ').') 'INFO'
    }
    if (-not (Test-Path -LiteralPath $outputRootFull -PathType Container)) { New-Item -ItemType Directory -Path $outputRootFull -Force | Out-Null }
    # Se eliminan manifiesto/ZIP previos para no dejar artefactos obsoletos si esta ejecucion falla o usa -SkipZip.
    if (Test-Path -LiteralPath $manifestPath) { Remove-Item -LiteralPath $manifestPath -Force }
    if (Test-Path -LiteralPath $zipPath) { Remove-Item -LiteralPath $zipPath -Force }
    New-Item -ItemType Directory -Path $targetDir -Force | Out-Null
    Write-Log ('Kit recreado en: ' + $targetDir) 'OK'

    # --- Copia de modpack\* a la raiz del kit --------------------------------
    $stage = 'copy-modpack'
    $copiedModpack = @(Copy-RevivalTree -SourceDir $modpackSource -DestDir $targetDir)
    Write-Log ('Copiados ' + $copiedModpack.Count + ' archivos desde modpack\ a la raiz del kit.') 'OK'

    # --- Copia de configuracion de runtime a <kit>\config ---------------------
    $stage = 'copy-config'
    $configDir = Join-Path $targetDir 'config'
    if (-not (Test-Path -LiteralPath $configDir -PathType Container)) { New-Item -ItemType Directory -Path $configDir -Force | Out-Null }
    $configResults = @()
    foreach ($cp in $configPlan) {
        $dest = Join-Path $configDir ([string]$cp['name'])
        Copy-Item -LiteralPath ([string]$cp['source']) -Destination $dest -Force
        $cfgBytes = [int64](Get-Item -LiteralPath $dest).Length
        $cfgSha = $null
        if (-not $SkipHash) { $cfgSha = Get-RevivalFileHash -Path $dest }
        $configResults += [ordered]@{
            name = [string]$cp['name']
            source = (Get-PathForReport -RootPath $root -Path ([string]$cp['source']))
            sourceKind = [string]$cp['sourceKind']
            bytes = $cfgBytes
            sha256 = $cfgSha
        }
        Write-Log ('Config runtime: config\' + [string]$cp['name'] + ' <- ' + [string]$cp['source']) 'INFO'
    }

    # --- Copia de payloads -----------------------------------------------------
    $stage = 'copy-payloads'
    $payloadAppsDest = Join-Path $targetDir 'payloads\apps'
    $payloadSdioDest = Join-Path $targetDir 'payloads\SDIO'
    if (-not (Test-Path -LiteralPath $payloadAppsDest -PathType Container)) { New-Item -ItemType Directory -Path $payloadAppsDest -Force | Out-Null }
    if (-not (Test-Path -LiteralPath $payloadSdioDest -PathType Container)) { New-Item -ItemType Directory -Path $payloadSdioDest -Force | Out-Null }
    $copiedApps = @()
    $copiedSdio = @()
    if (Test-Path -LiteralPath $appsSource -PathType Container) {
        $copiedApps = @(Copy-RevivalTree -SourceDir $appsSource -DestDir $payloadAppsDest)
        $inventoryAppsCheck = @(Get-PayloadInventory -RootDir $appsSource)
        Write-Log ('Payloads apps copiados: ' + $copiedApps.Count + ' archivo(s) desde sources\apps (' + $inventoryAppsCheck.Count + ' no-placeholder).') 'INFO'
        if ($inventoryAppsCheck.Count -eq 0) { Write-Log 'sources\apps esta vacio o solo contiene placeholders; el kit se construye sin binarios de apps.' 'WARN' }
    }
    else { Write-Log ('No existe ' + $appsSource + '; payloads\apps quedara vacio.') 'WARN'; $warnings.Add('No existe sources\apps; no se copiaron payloads de aplicaciones.') }
    $includeOfflineSdio = $true
    $modpackSettings = Get-OptProp $cfg 'modpack' $null
    if ($null -ne $modpackSettings) {
        $sdioSetting = Get-OptProp $modpackSettings 'includeOfflineSdioDriverPacks' $true
        $includeOfflineSdio = ConvertTo-RevivalBool -Value $sdioSetting
    }
    if (-not $includeOfflineSdio) {
        Write-Log 'cfg.modpack.includeOfflineSdioDriverPacks=false: no se copian indices ni DriverPacks offline a payloads\SDIO.' 'INFO'
        $warnings.Add('includeOfflineSdioDriverPacks=false: los DriverPacks offline no se incluyeron por configuracion; SDIO quedara ausente en el manifiesto.')
    }
    elseif (Test-Path -LiteralPath $sdioSource -PathType Container) {
        $copiedSdio = @(Copy-RevivalTree -SourceDir $sdioSource -DestDir $payloadSdioDest)
        $inventorySdioCheck = @(Get-PayloadInventory -RootDir $sdioSource)
        Write-Log ('Payloads SDIO copiados: ' + $copiedSdio.Count + ' archivo(s) desde sources\drivers\sdio_packs (' + $inventorySdioCheck.Count + ' no-placeholder).') 'INFO'
        if ($inventorySdioCheck.Count -eq 0) { Write-Log 'sources\drivers\sdio_packs esta vacio o solo contiene placeholders.' 'WARN' }
    }
    else { Write-Log ('No existe ' + $sdioSource + '; payloads\SDIO quedara vacio.') 'WARN'; $warnings.Add('No existe sources\drivers\sdio_packs; no se copiaron payloads SDIO.') }

    # --- Drivers para Instalar-Drivers.cmd (modpack-drivers-2026-12-18) -------
    # Copia sources\drivers\<categoria>\... a <kit>\Drivers\ solo con archivos de paquete de driver
    # (.inf/.sys/.cat/.dll/.man). Se excluyen sdio_packs (ya va en payloads\SDIO) y acpi (acpi.sys parcheado
    # no es un paquete INF instalable con pnputil). Solo se copian carpetas que contienen al menos un .inf.
    $stage = 'copy-drivers'
    $driversSource = Join-Path $root 'sources\drivers'
    $driversDest = Join-Path $targetDir 'Drivers'
    $driverExcludedCategories = @('sdio_packs', 'acpi')
    $driverExtensions = '^\.(inf|sys|cat|dll|man)$'
    $copiedDrivers = New-Object System.Collections.Generic.List[string]
    $driverInfCount = 0
    if (Test-Path -LiteralPath $driversSource -PathType Container) {
        $driverCategories = @(Get-ChildItem -LiteralPath $driversSource -Directory -Force -ErrorAction Stop | Where-Object { $driverExcludedCategories -notcontains $_.Name.ToLowerInvariant() })
        foreach ($cat in $driverCategories) {
            $infDirs = @(Get-ChildItem -LiteralPath $cat.FullName -Recurse -Force -File -Filter '*.inf' -ErrorAction Stop | ForEach-Object { $_.DirectoryName } | Sort-Object -Unique)
            foreach ($infDir in $infDirs) {
                # Recursivo: algunos INF (p. ej. AMD) declaran SourceDisksFiles.amd64 en una subcarpeta \x64.
                foreach ($df in @(Get-ChildItem -LiteralPath $infDir -Recurse -Force -File -ErrorAction Stop)) {
                    if ($df.Extension -notmatch $driverExtensions) { continue }
                    if ($df.Attributes -band [System.IO.FileAttributes]::ReparsePoint) { continue }
                    $relFile = Get-RelativePathFromRoot -RootPath $driversSource -Path $df.FullName
                    if ($copiedDrivers.Contains($relFile)) { continue }
                    $dstFile = Join-Path $driversDest $relFile
                    $dstParent = Split-Path -Parent $dstFile
                    if (-not (Test-Path -LiteralPath $dstParent -PathType Container)) { New-Item -ItemType Directory -Path $dstParent -Force | Out-Null }
                    Copy-Item -LiteralPath $df.FullName -Destination $dstFile -Force
                    $copiedDrivers.Add($relFile)
                    if ($df.Extension -ieq '.inf') { $driverInfCount++ }
                }
            }
        }
        Write-Log ('Drivers copiados a Drivers\: ' + $copiedDrivers.Count + ' archivo(s), ' + $driverInfCount + ' INF (excluidos: ' + ($driverExcludedCategories -join ', ') + ').') 'INFO'
        if ($driverInfCount -eq 0) { Write-Log 'sources\drivers no tiene paquetes .inf fuera de sdio_packs/acpi; Drivers\ queda vacio.' 'WARN'; $warnings.Add('No se encontraron drivers .inf en sources\drivers; Instalar-Drivers.cmd solo usara SDIO.') }
    }
    else { Write-Log ('No existe ' + $driversSource + '; Drivers\ quedara vacio.') 'WARN'; $warnings.Add('No existe sources\drivers; no se copiaron drivers para Instalar-Drivers.cmd.') }
    $installDriversCmdPresent = Test-Path -LiteralPath (Join-Path $targetDir 'Instalar-Drivers.cmd') -PathType Leaf
    if (-not $installDriversCmdPresent) { Write-Log 'Instalar-Drivers.cmd no esta en la raiz del kit (falta en modpack\).' 'WARN'; $warnings.Add('Falta Instalar-Drivers.cmd en la raiz del ModPack.') }

    # --- Normalizacion de las COPIAS para PowerShell 2.0 ---------------------
    $stage = 'encoding'
    $encodingActions = New-Object System.Collections.Generic.List[object]
    $encodingByRel = @{}
    $allCopied = @(Get-ChildItem -LiteralPath $targetDir -Recurse -Force -File -ErrorAction SilentlyContinue)
    $scriptFiles = @($allCopied | Where-Object { $_.Extension -match '^\.(ps1|psd1|psm1|psd1xml|ps1xml)$' } | Sort-Object FullName)
    foreach ($sf in $scriptFiles) {
        $rel = (Get-RelativePathFromRoot -RootPath $targetDir -Path $sf.FullName).Replace('\', '/')
        $encResult = Optimize-CopiedScriptEncoding -Path $sf.FullName
        $encResult['file'] = $rel
        $encodingActions.Add($encResult)
        $encodingByRel[$rel] = [string]$encResult['encoding']
        if ($encResult['changed']) { Write-Log ('BOM UTF-8 anadido a la COPIA de salida (PS2): ' + $rel + ' [' + [string]$encResult['action'] + ']') 'INFO' }
    }
    $crlfActions = New-Object System.Collections.Generic.List[string]
    $batchFiles = @($allCopied | Where-Object { $_.Extension -match '^\.(bat|cmd)$' } | Sort-Object FullName)
    foreach ($bf in $batchFiles) {
        if (Normalize-CopiedBatchNewlines -Path $bf.FullName) { $crlfActions.Add((Get-RelativePathFromRoot -RootPath $targetDir -Path $bf.FullName).Replace('\', '/')) }
    }
    Write-Log ('Scripts PowerShell revisados para BOM: ' + $scriptFiles.Count + ' (con BOM anadido: ' + @($encodingActions | Where-Object { $_['changed'] }).Count + '). .bat/.cmd normalizados a CRLF: ' + $crlfActions.Count + '.') 'INFO'

    # --- Verificacion del runtime en la COPIA ---------------------------------
    $stage = 'runtime-validation'
    $runtimeChecks = @()
    $runtimeMissingCopied = @()
    foreach ($rf in $runtimeRequired) {
        $destFile = Join-Path $targetDir $rf
        $exists = Test-Path -LiteralPath $destFile -PathType Leaf
        $runtimeChecks += [ordered]@{ file = ($rf.Replace('\', '/')); required = $true; present = $exists; role = 'runtime' }
        if (-not $exists) { $runtimeMissingCopied += $rf }
    }
    foreach ($cn in @('build.config.json', 'compatible_apps.json', 'services.profile.json')) {
        $destFile = Join-Path $configDir $cn
        $exists = Test-Path -LiteralPath $destFile -PathType Leaf
        $runtimeChecks += [ordered]@{ file = ('config/' + $cn); required = $true; present = $exists; role = 'config' }
        if (-not $exists) { $runtimeMissingCopied += ('config\' + $cn) }
    }
    $runtimeComplete = ($runtimeMissingCopied.Count -eq 0)
    $configComplete = $runtimeComplete

    # --- Validacion de sintaxis PS 5.1 de TODOS los .ps1 copiados -------------
    $syntaxErrors = New-Object System.Collections.Generic.List[object]
    $ps1Copied = @(Get-ChildItem -LiteralPath $targetDir -Recurse -Force -File -Filter '*.ps1' -ErrorAction SilentlyContinue | Sort-Object FullName)
    foreach ($pf in $ps1Copied) {
        $tokens = $null
        $parseErrors = $null
        try {
            [void][System.Management.Automation.Language.Parser]::ParseFile($pf.FullName, [ref]$tokens, [ref]$parseErrors)
            if ($parseErrors -and $parseErrors.Count -gt 0) {
                foreach ($pe in $parseErrors) {
                    $syntaxErrors.Add([ordered]@{ file = (Get-RelativePathFromRoot -RootPath $targetDir -Path $pf.FullName).Replace('\', '/'); line = [int]$pe.Extent.StartLineNumber; column = [int]$pe.Extent.StartColumnNumber; message = [string]$pe.Message })
                }
            }
        }
        catch {
            $syntaxErrors.Add([ordered]@{ file = (Get-RelativePathFromRoot -RootPath $targetDir -Path $pf.FullName).Replace('\', '/'); line = 0; column = 0; message = ('No se pudo analizar: ' + $_.Exception.Message) })
        }
    }
    $syntaxValid = ($syntaxErrors.Count -eq 0)
    if ($syntaxValid) { Write-Log ('Sintaxis PS 5.1 valida en ' + $ps1Copied.Count + ' script(s) .ps1 copiados.') 'OK' }
    else {
        foreach ($se in $syntaxErrors) { Write-Log ('ERROR de sintaxis PS 5.1 en ' + [string]$se['file'] + ':' + [string]$se['line'] + ' col ' + [string]$se['column'] + ': ' + [string]$se['message']) 'ERROR' }
    }

    # --- Evaluacion de payloads sobre el kit final ----------------------------
    $stage = 'payloads'
    $appsFiles = @(Get-PayloadInventory -RootDir $payloadAppsDest)
    $sdioFiles = @(Get-PayloadInventory -RootDir $payloadSdioDest)
    $payloadResults = @()
    $payloadsFound = @()
    $payloadsMissing = @()
    foreach ($def in $expectedDefs) {
        $res = Test-PayloadExpectation -Def $def -CatalogApps $catalogApps -AppsFiles $appsFiles -SdioFiles $sdioFiles
        $payloadResults += $res
        if ($res['present']) { $payloadsFound += [string]$res['id'] } else { $payloadsMissing += [string]$res['id'] }
    }
    $payloadsComplete = ($payloadsMissing.Count -eq 0)

    # Apps del catalogo no incluidas en la lista minima: se informa su presencia, no penalizan.
    $usedCatalogIds = @('vcredist-aio', 'dotnet48', 'wmf51', 'directx-jun2010', 'vxkex-next', 'lav-filters', 'mesa3d', 'supermium', 'r3dfox', '7zip', 'sumatrapdf', 'mpc-hc', 'simplewall', 'sdio')
    $optionalCatalog = @()
    foreach ($a in $catalogApps) {
        $aid = [string](Get-OptProp $a 'id' '')
        if (-not $aid) { continue }
        $isUsed = $false
        foreach ($u in $usedCatalogIds) { if ($u -ieq $aid) { $isUsed = $true; break } }
        if ($isUsed) { continue }
        $m = @(Get-CatalogMatchFiles -AppEntry $a -Files $appsFiles -Kind 'base')
        $optionalCatalog += [ordered]@{ id = $aid; label = [string](Get-OptProp $a 'name' $aid); present = ($m.Count -gt 0); optionalByConfig = [string](Get-OptProp $a 'optionalByConfig' ''); matchedFiles = @($m | ForEach-Object { [string]$_.rel }) }
    }
    Write-Log ('Payloads esperados encontrados: ' + $payloadsFound.Count + '/' + $payloadResults.Count + '. Ausentes: ' + $(if ($payloadsMissing.Count -gt 0) { ($payloadsMissing -join ', ') } else { '(ninguno)' })) $(if ($payloadsMissing.Count -gt 0) { 'WARN' } else { 'OK' })
    if ($payloadsMissing.Count -gt 0) { $warnings.Add('Faltan payloads esperados: ' + ($payloadsMissing -join ', ') + '. El paquete no debe presentarse como completo verificado.') }
    foreach ($pr in $payloadResults) {
        if (-not $pr['present'] -and ([string]$pr['id'] -eq 'ublock-origin' -or [string]$pr['id'] -eq 'sdio-x64')) {
            $warnings.Add('El payload "' + [string]$pr['id'] + '" no esta presente; el catalogo de runtime no tiene una entrada aplicable y se evaluo con patron builtin.')
        }
    }

    $coreValid = ($runtimeComplete -and $syntaxValid -and $configComplete)
    $kitComplete = ($coreValid -and $payloadsComplete)
    $zipRequested = (-not $SkipZip.IsPresent)
    $zipInfo = [ordered]@{ requested = $zipRequested; skipped = $false; path = $zipPath; created = $false; bytes = 0; sizeMB = 0; sha256 = $null; method = ''; entries = 0; verifiedOpen = $false; containsKeyRuntime = $false; error = '' }

    # --- VERSION.txt dentro del kit -------------------------------------------
    $stage = 'version'
    $kitStatusText = 'INCOMPLETO'
    if ($kitComplete) { $kitStatusText = 'COMPLETO (kit de codigo, configuracion y payloads esperados)' }
    elseif ($coreValid) { $kitStatusText = 'INCOMPLETO: faltan payloads (' + ($payloadsMissing -join ', ') + ')' }
    else { $kitStatusText = 'INVALIDO: runtime/sintaxis/configuracion incompletos' }
    $versionLines = @(
        ('{0} - ModPack' -f $projectName),
        ('Version: {0}' -f $projectVersion),
        ('Generado (UTC): {0}' -f (Get-RevivalUtcTimestamp)),
        ('Arquitectura: {0}' -f $(if ($architecture) { $architecture } else { 'amd64' })),
        ('Perfil: {0}' -f $profile),
        ('Estado del kit: {0}' -f $kitStatusText),
        ('Payloads esperados encontrados: {0}/{1}' -f $payloadsFound.Count, $payloadResults.Count),
        ('Payloads ausentes: {0}' -f $(if ($payloadsMissing.Count -gt 0) { $payloadsMissing -join ', ' } else { '(ninguno)' })),
        'Configuracion: config\build.config.json, config\compatible_apps.json, config\services.profile.json',
        'Ejecucion en Windows 7: doble clic en Instalar_Win7_Revival_Mod.bat',
        'Nota: este script no ha probado el ModPack en una VM; revisar MODPACK_REPORT.md y MODPACK_MANIFEST.json.'
    )
    Write-Utf8File -Path (Join-Path $targetDir 'VERSION.txt') -Content (($versionLines -join "`r`n") + "`r`n") -WithBom

    # --- Inventario final de archivos y hashes --------------------------------
    $stage = 'hash-files'
    $allFiles = @(Get-ChildItem -LiteralPath $targetDir -Recurse -Force -File -ErrorAction SilentlyContinue | Sort-Object FullName)
    $manifestFiles = @()
    $totalBytes = [int64]0
    $hashedCount = 0
    foreach ($f in $allFiles) {
        $rel = (Get-RelativePathFromRoot -RootPath $targetDir -Path $f.FullName).Replace('\', '/')
        $sha = $null
        if (-not $SkipHash) {
            $sha = Get-RevivalFileHash -Path $f.FullName
            $hashedCount++
            if (($hashedCount % 100) -eq 0) { Write-Log ('Hasheados ' + $hashedCount + '/' + $allFiles.Count + ' archivos...') 'DEBUG' }
        }
        $totalBytes += [int64]$f.Length
        $manifestFiles += [ordered]@{ path = $rel; bytes = [int64]$f.Length; sha256 = $sha }
    }
    $fileShaByRel = @{}
    foreach ($mf in $manifestFiles) { $fileShaByRel[[string]$mf['path']] = $mf['sha256'] }

    # Scripts del ModPack (raiz + lib) con hash de origen y de salida
    $modpackScripts = @()
    foreach ($mf in $manifestFiles) {
        $rel = [string]$mf['path']
        if ($rel -match '/' -and $rel -notlike 'lib/*') { continue }
        if ($rel -notmatch '\.(ps1|psd1|psm1|bat|cmd)$') { continue }
        $srcFile = Join-Path $modpackSource ($rel.Replace('/', '\'))
        $srcExists = Test-Path -LiteralPath $srcFile -PathType Leaf
        $srcSha = $null
        if ($srcExists -and -not $SkipHash) { $srcSha = Get-RevivalFileHash -Path $srcFile }
        $encName = ''
        if ($encodingByRel.ContainsKey($rel)) { $encName = [string]$encodingByRel[$rel] }
        $modpackScripts += [ordered]@{ path = $rel; bytes = [int64]$mf['bytes']; sha256 = $mf['sha256']; sourcePath = $(if ($srcExists) { Get-PathForReport -RootPath $root -Path $srcFile } else { '' }); sourceSha256 = $srcSha; encoding = $encName }
    }

    # --- ZIP opcional ----------------------------------------------------------
    $stage = 'zip'
    if (-not $coreValid) {
        $zipInfo['requested'] = $false
        $zipInfo['skipped'] = $true
        $zipInfo['error'] = 'No se genera ZIP: runtime/sintaxis/configuracion de la copia no son validos.'
    }
    elseif ($SkipZip) {
        $zipInfo['skipped'] = $true
        Write-Log 'ZIP omitido por -SkipZip; el kit queda solo como carpeta.' 'WARN'
    }
    else {
        $sevenZipCandidates = @()
        $cfgPaths = Get-OptProp $cfg 'paths' $null
        $cfg7z = [string](Get-OptProp $cfgPaths 'sevenZip' '')
        if ($cfg7z) { $sevenZipCandidates += $cfg7z }
        $cmd7z = Get-Command '7z.exe' -ErrorAction SilentlyContinue
        if ($cmd7z) { $sevenZipCandidates += $cmd7z.Source }
        $sevenZipCandidates += 'C:\Program Files\7-Zip\7z.exe'
        $sevenZipCandidates += 'C:\Program Files (x86)\7-Zip\7z.exe'
        $sevenZipExe = ''
        foreach ($z in $sevenZipCandidates) { if ($z -and (Test-Path -LiteralPath $z -PathType Leaf)) { $sevenZipExe = $z; break } }
        $zipRes = Invoke-ModpackZipBuild -TargetDir $targetDir -ZipPath $zipPath -SevenZip $sevenZipExe
        if ($zipRes['success']) {
            $zipFile = Get-Item -LiteralPath $zipPath
            $zipInfo['created'] = $true
            $zipInfo['bytes'] = [int64]$zipFile.Length
            $zipInfo['sizeMB'] = (Format-MB $zipFile.Length)
            $zipInfo['sha256'] = Get-RevivalFileHash -Path $zipPath
            $zipInfo['method'] = [string]$zipRes['method']
            $zipInfo['entries'] = [int]$zipRes['entries']
            $zipInfo['verifiedOpen'] = [bool]$zipRes['verifiedOpen']
            $zipInfo['containsKeyRuntime'] = [bool]$zipRes['containsKeyRuntime']
            Write-Log ('ZIP creado y abierto para verificacion: ' + $zipPath + ' (' + $zipInfo['sizeMB'] + ' MB, ' + $zipInfo['entries'] + ' entradas, metodo=' + $zipInfo['method'] + ', sha256=' + $zipInfo['sha256'] + ')') 'OK'
        }
        else {
            $zipInfo['error'] = (@($zipRes['errors']) -join ' || ')
            $msg = 'No se pudo crear/verificar el ZIP del ModPack (el ZIP es opcional; la carpeta del kit sigue siendo valida si el resto esta completo): ' + $zipInfo['error']
            Write-Log $msg 'WARN'
            $warnings.Add($msg)
        }
    }
    $zipSatisfied = ($SkipZip.IsPresent -or (-not $zipRequested) -or [bool]$zipInfo['created'])
    $packageComplete = ($kitComplete -and ($SkipZip.IsPresent -or (-not $zipRequested) -or [bool]$zipInfo['created']))
    $status = 'incomplete'
    if (-not ($runtimeComplete -and $syntaxValid)) { $status = 'invalid' }
    elseif (-not $kitComplete) { $status = 'incomplete' }
    elseif (-not $zipSatisfied) { $status = 'kit-only-zip-failed' }
    else { $status = 'complete' }

    # --- SHA256SUMS.txt: solo la entrada del ZIP ModPack ----------------------
    $stage = 'checksums'
    try {
        $zipEntryHash = $null
        if ($zipInfo['created']) { $zipEntryHash = [string]$zipInfo['sha256'] }
        Update-Sha256SumsEntry -ChecksumPath $checksumPath -FileName 'Win7_x64_Revival_ModPack.zip' -Hash $zipEntryHash
        if ($checksumPath -and (Test-Path -LiteralPath $checksumPath -PathType Leaf)) {
            Write-Log ('SHA256SUMS.txt actualizado (solo entrada Win7_x64_Revival_ModPack.zip; otras lineas preservadas).') 'INFO'
        }
    }
    catch { Write-Log ('No se pudo actualizar SHA256SUMS.txt: ' + $_.Exception.Message) 'WARN'; $warnings.Add('No se pudo actualizar SHA256SUMS.txt: ' + $_.Exception.Message) }

    # --- Manifiesto MODPACK_MANIFEST.json -------------------------------------
    $stage = 'manifest'
    $generatedAt = Get-RevivalUtcTimestamp
    $missingDetails = @($payloadResults | Where-Object { -not $_['present'] } | ForEach-Object { [ordered]@{ id = [string]$_['id']; label = [string]$_['label']; scope = [string]$_['scope']; patterns = @($_['patterns']); patternSource = [string]$_['patternSource']; note = [string]$_['note'] } })
    $manifest = [ordered]@{
        schemaVersion = 1
        generatedAt = $generatedAt
        generatedAtUtc = $generatedAt
        projectName = $projectName
        version = $projectVersion
        architecture = $(if ($architecture) { $architecture } else { 'amd64' })
        profile = $profile
        status = $status
        kitComplete = $kitComplete
        packageComplete = $packageComplete
        payloadsComplete = $payloadsComplete
        coreValid = $coreValid
        runtimeComplete = $runtimeComplete
        configComplete = $configComplete
        syntaxValid = $syntaxValid
        hashesSkipped = $SkipHash.IsPresent
        outputRoot = $outputRootFull
        modpackRoot = $targetDir
        isProjectOutput = $outputFolderIsProjectOutput
        source = [ordered]@{
            modpack = (Get-PathForReport -RootPath $root -Path $modpackSource)
            apps = (Get-PathForReport -RootPath $root -Path $appsSource)
            sdioPacks = (Get-PathForReport -RootPath $root -Path $sdioSource)
            appsPresent = (Test-Path -LiteralPath $appsSource -PathType Container)
            sdioPacksPresent = (Test-Path -LiteralPath $sdioSource -PathType Container)
        }
        counts = [ordered]@{
            files = $manifestFiles.Count
            bytes = $totalBytes
            sizeMB = (Format-MB $totalBytes)
            payloadFilesApps = $appsFiles.Count
            payloadFilesSdio = $sdioFiles.Count
            missingPayloads = $payloadsMissing.Count
            expectedPayloads = $payloadResults.Count
            modpackScripts = $modpackScripts.Count
        }
        hashes = [ordered]@{ algorithm = 'SHA256'; computed = (-not $SkipHash.IsPresent); filesHashed = $hashedCount; skipped = $SkipHash.IsPresent }
        runtime = [ordered]@{
            required = @($runtimeRequired)
            complete = $runtimeComplete
            missing = @($runtimeMissingCopied)
            checks = @($runtimeChecks)
            syntaxValid = $syntaxValid
            ps1FilesParsed = $ps1Copied.Count
            parser = ('PowerShell ' + $PSVersionTable.PSVersion.ToString())
            syntaxErrors = @($syntaxErrors.ToArray())
        }
        config = [ordered]@{
            directory = 'config'
            complete = $configComplete
            files = @($configResults)
            missing = @()
            compatibleAppsSourceKind = $catalogSourceKind
            note = 'compatible_apps.json se toma preferentemente de modpack\config (catalogo de runtime con payloadPatterns); build.config.json prefiere config\build.config.json del proyecto; services.profile.json viene de config\ del proyecto.'
        }
        payloads = [ordered]@{
            apps = [ordered]@{ destination = 'payloads/apps'; copiedFromSourcesCount = $copiedApps.Count; files = @($appsFiles | ForEach-Object { [string]$_.rel }) }
            sdio = [ordered]@{ destination = 'payloads/SDIO'; copiedFromSourcesCount = $copiedSdio.Count; files = @($sdioFiles | ForEach-Object { [string]$_.rel }) }
        }
        drivers = [ordered]@{
            destination = 'Drivers'
            source = 'sources/drivers (sin sdio_packs ni acpi)'
            extensions = '.inf .sys .cat .dll .man'
            infCount = $driverInfCount
            filesCount = $copiedDrivers.Count
            files = @($copiedDrivers.ToArray() | ForEach-Object { 'Drivers/' + $_.Replace('\', '/') })
            installer = 'Instalar-Drivers.cmd'
            installerPresent = [bool]$installDriversCmdPresent
        }
        payloadsExpected = @($payloadResults)
        payloadsFound = @($payloadsFound)
        payloadsMissing = @($payloadsMissing)
        payloadsMissingDetails = @($missingDetails)
        optionalCatalogPayloads = @($optionalCatalog)
        catalog = [ordered]@{ path = (Get-PathForReport -RootPath $root -Path $catalogSource); sourceKind = $catalogSourceKind; appsCount = $catalogApps.Count; hasPayloadPatterns = $catalogHasPatterns }
        files = @($manifestFiles)
        modpackScripts = @($modpackScripts)
        encodingNormalized = @($encodingActions.ToArray())
        crlfNormalized = @($crlfActions.ToArray())
        zip = $zipInfo
        warnings = @($warnings.ToArray())
        errors = @()
    }
    Write-JsonFile -Path $manifestPath -Data $manifest
    Write-Log ('MODPACK_MANIFEST.json escrito: ' + $manifestPath) 'OK'

    # --- MODPACK_REPORT.md -----------------------------------------------------
    $stage = 'report'
    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add('# Informe de empaquetado - ' + $projectName + ' ModPack')
    $lines.Add('')
    $lines.Add('- **Generado (UTC):** ' + $generatedAt)
    $lines.Add('- **Script:** Fase 6 (`scripts\06_build_modpack.ps1`)')
    $isCompleteLabel = 'COMPLETO'
    if ($status -eq 'complete') { $isCompleteLabel = 'COMPLETO (kit + payloads esperados' + $(if ($SkipZip.IsPresent) { '; sin ZIP por -SkipZip' } else { ' + ZIP' }) + ')' }
    elseif ($status -eq 'kit-only-zip-failed') { $isCompleteLabel = 'KIT COMPLETO, ZIP NO GENERADO (el ZIP es opcional)' }
    elseif ($status -eq 'incomplete') { $isCompleteLabel = '**INCOMPLETO** (faltan payloads o configuracion)' }
    else { $isCompleteLabel = '**INVALIDO** (runtime/sintaxis con errores)' }
    $lines.Add('- **Estado:** ' + $isCompleteLabel)
    $lines.Add('- **Proyecto/version:** ' + $projectName + ' ' + $projectVersion + ' | perfil `' + $profile + '` | arquitectura `' + $(if ($architecture) { $architecture } else { 'amd64' }) + '`')
    $lines.Add('- **Kit:** `' + $targetDir + '`')
    $lines.Add('- **ZIP:** ' + $(if ($zipInfo['created']) { '`' + $zipPath + '` (' + [string]$zipInfo['sizeMB'] + ' MB, ' + [string]$zipInfo['entries'] + ' entradas, SHA-256 `' + [string]$zipInfo['sha256'] + '`)' } elseif ($SkipZip.IsPresent) { 'no solicitado (-SkipZip)' } elseif ($zipInfo['error']) { 'no generado: ' + [string]$zipInfo['error'] } else { 'no generado' }) + '.')
    $lines.Add('- **Aviso de alcance:** este informe acredita empaquetado y validaciones estaticas; **no** es una prueba funcional en VM.')
    $lines.Add('')
    if (($payloadsMissing.Count -gt 0) -or (-not $syntaxValid) -or (-not $runtimeComplete)) {
        $lines.Add('> **ATENCION:** este paquete NO esta completo/verificado. ' + $(if ($payloadsMissing.Count -gt 0) { 'Payloads ausentes: ' + ($payloadsMissing -join ', ') + '. ' } else { '' }) + $(if (-not $syntaxValid) { 'Hay errores de sintaxis PS 5.1. ' } else { '' }) + 'No presentarlo como paquete completo.')
        $lines.Add('')
    }
    $lines.Add('## 1. Contenido copiado')
    $lines.Add('')
    $lines.Add('| Bloque | Origen | Destino en el kit | Archivos |')
    $lines.Add('| :--- | :--- | :--- | ---: |')
    $lines.Add('| Codigo y recursos ModPack | `modpack\*` | raiz del kit (incluye `lib\`, `config\*` de modpack, `payloads\*` si existen) | ' + $copiedModpack.Count + ' |')
    $lines.Add('| Config de runtime | ver tabla siguiente | `config\` | 3 |')
    $lines.Add('| Payloads apps | `sources\apps\*` | `payloads\apps\` | ' + $copiedApps.Count + ' |')
    $lines.Add('| Payloads SDIO | `sources\drivers\sdio_packs\*` | `payloads\SDIO\` | ' + $copiedSdio.Count + ' |')
    $lines.Add('| Drivers (Instalar-Drivers.cmd) | `sources\drivers\*` (sin sdio_packs/acpi; .inf/.sys/.cat/.dll/.man) | `Drivers\` | ' + $copiedDrivers.Count + ' (' + $driverInfCount + ' INF) |')
    $lines.Add('| Total en el kit (incluye VERSION.txt) | - | - | ' + $manifestFiles.Count + ' (' + (Format-MB $totalBytes) + ' MB) |')
    $lines.Add('')
    $lines.Add('No se copiaron `sources\updates` ni `sources\uefi`. Los drivers de `sources\drivers` (sin sdio_packs/acpi) van a `Drivers\` para `Instalar-Drivers.cmd`. No se descargo nada.')
    $lines.Add('')
    $lines.Add('### Configuracion de runtime')
    $lines.Add('')
    $lines.Add('| Archivo en `config\` | Origen | Tipo | Bytes | SHA-256 |')
    $lines.Add('| :--- | :--- | :--- | ---: | :--- |')
    foreach ($c in $configResults) {
        $lines.Add('| `' + [string]$c['name'] + '` | `' + [string]$c['source'] + '` | ' + [string]$c['sourceKind'] + ' | ' + [string]$c['bytes'] + ' | ' + $(if ($c['sha256']) { '`' + [string]$c['sha256'] + '`' } else { 'omitido' }) + ' |')
    }
    $lines.Add('')
    $lines.Add('El catalogo de runtime que consume el loader es `config\compatible_apps.json` dentro del kit; se prefirio la copia de `modpack\config\compatible_apps.json` (contiene `payloadPatterns`/`languagePackPatterns`). `config\compatible_apps.json` de la raiz del proyecto es el catalogo de investigacion y se conserva intacto.')
    $lines.Add('')
    $lines.Add('## 2. Runtime y validacion estatica')
    $lines.Add('')
    $lines.Add('| Archivo requerido | Presente |')
    $lines.Add('| :--- | :--- |')
    foreach ($rc in $runtimeChecks) { $lines.Add('| `' + [string]$rc['file'] + '` | ' + $(if ($rc['present']) { 'SI' } else { 'NO' }) + ' |') }
    $lines.Add('')
    $lines.Add('- **Sintaxis PS 5.1 (todos los .ps1 copiados):** ' + $(if ($syntaxValid) { 'OK (' + $ps1Copied.Count + ' scripts sin errores del parser ' + $PSVersionTable.PSVersion.ToString() + ')' } else { 'CON ERRORES (' + $syntaxErrors.Count + ')' }) + '.')
    foreach ($se in $syntaxErrors) { $lines.Add('  - `' + [string]$se['file'] + ':' + [string]$se['line'] + '` col ' + [string]$se['column'] + ': ' + [string]$se['message']) }
    $lines.Add('- **BOM UTF-8 en copias PowerShell:** se anadio BOM a ' + @($encodingActions | Where-Object { $_['changed'] }).Count + ' script(s) de salida; los originales de `modpack\` no se modificaron.')
    if (@($encodingActions | Where-Object { $_['changed'] }).Count -gt 0) {
        foreach ($ea in @($encodingActions | Where-Object { $_['changed'] })) { $lines.Add('  - `' + [string]$ea['file'] + '`: ' + [string]$ea['action']) }
    }
    $lines.Add('- **CRLF en .bat/.cmd de salida:** normalizados ' + $crlfActions.Count + ' archivo(s)' + $(if ($crlfActions.Count -gt 0) { ' (' + ($crlfActions -join ', ') + ')' } else { '' }) + '.')
    $lines.Add('- **Hashes:** ' + $(if ($SkipHash.IsPresent) { 'omitidos por -SkipHash (sha256=null en el manifiesto)' } else { 'SHA-256 calculado para ' + $hashedCount + ' archivos' }) + '.')
    $lines.Add('')
    $lines.Add('## 3. Payloads esperados')
    $lines.Add('')
    $lines.Add('Lista minima evaluada (' + $payloadResults.Count + '): encontrados **' + $payloadsFound.Count + '**, ausentes **' + $payloadsMissing.Count + '**. La presencia se evalua sobre `payloads\apps` y `payloads\SDIO` del kit final. Para apps del catalogo se usan sus `payloadPatterns`/`excludePatterns`/`languagePackPatterns` con la misma semantica del loader; si no hay entrada aplicable se usa el patron builtin (documentado en el manifiesto).')
    $lines.Add('')
    $lines.Add('| ID | Elemento esperado | Estado | Archivo(s) coincidente(s) | Origen del patron |')
    $lines.Add('| :--- | :--- | :--- | :--- | :--- |')
    foreach ($pr in $payloadResults) {
        $matched = (@($pr['matchedFiles']) -join ', ')
        if (-not $matched) { $matched = '-' }
        $lines.Add('| `' + [string]$pr['id'] + '` | ' + ([string]$pr['label']).Replace('|', '\|') + ' | ' + $(if ($pr['present']) { 'ENCONTRADO' } else { '**AUSENTE**' }) + ' | ' + $matched.Replace('|', '\|') + ' | ' + [string]$pr['patternSource'] + ' |')
    }
    $lines.Add('')
    if ($payloadsMissing.Count -gt 0) {
        $lines.Add('### Payloads ausentes (no presentar como paquete completo)')
        $lines.Add('')
        foreach ($pr in @($payloadResults | Where-Object { -not $_['present'] })) {
            $lines.Add('- **' + [string]$pr['id'] + '** (' + [string]$pr['label'] + '): sin archivo que cumpla los patrones. Origen: ' + [string]$pr['patternSource'] + '. ' + [string]$pr['note'])
            $lines.Add('  - Patrones: ' + ((@($pr['patterns']) | ForEach-Object { '`' + [string]$_ + '`' }) -join ', '))
        }
        $lines.Add('')
    }
    if ($optionalCatalog.Count -gt 0) {
        $lines.Add('### Apps opcionales del catalogo (no exigidas por la lista minima)')
        $lines.Add('')
        $optFound = @($optionalCatalog | Where-Object { $_['present'] } | ForEach-Object { [string]$_['id'] })
        $optMiss = @($optionalCatalog | Where-Object { -not $_['present'] } | ForEach-Object { [string]$_['id'] })
        $lines.Add('- Presentes: ' + $(if ($optFound.Count -gt 0) { $optFound -join ', ' } else { '(ninguna)' }) + '.')
        $lines.Add('- Ausentes: ' + $(if ($optMiss.Count -gt 0) { $optMiss -join ', ' } else { '(ninguna)' }) + '. No cuentan como faltantes obligatorios.')
        $lines.Add('')
    }
    $lines.Add('### Notas sobre patrones')
    $lines.Add('')
    $lines.Add('- El catalogo de runtime no contiene una entrada para **uBlock Origin**; se evalua con el patron builtin `' + (($expectedDefs | Where-Object { $_['id'] -eq 'ublock-origin' } | ForEach-Object { @($_['builtin']) -join ' | ' })) + '`. Si el archivo no esta en `sources\apps`, queda registrado como ausente.')
    $lines.Add('- **SDIO x64** se evalua sobre `sources\drivers\sdio_packs` con nombre de ejecutable SDIO/SnappyDriverInstaller y verificacion de cabecera PE x64 (Machine=0x8664); no existe entrada `sdio` en el catalogo de runtime.')
    $lines.Add('- La lista minima es la del contrato del proyecto (lead); las apps opcionales del catalogo (p. ej. LibreOffice, One-Core-API, 0patch) se informan aparte y no se cuentan como faltantes.')
    $lines.Add('')
    if ($warnings.Count -gt 0) {
        $lines.Add('## 4. Advertencias')
        $lines.Add('')
        foreach ($w in $warnings) { $lines.Add('- ' + [string]$w) }
        $lines.Add('')
    }
    $lines.Add('## 5. ZIP y sumas de verificacion')
    $lines.Add('')
    if ($zipInfo['created']) {
        $lines.Add('- ZIP creado con `' + [string]$zipInfo['method'] + '`: ' + [string]$zipInfo['sizeMB'] + ' MB, ' + [string]$zipInfo['entries'] + ' entradas; abierto y verificado con ZipFile.OpenRead (entradas clave del runtime: ' + $(if ($zipInfo['containsKeyRuntime']) { 'SI' } else { 'NO' }) + ').')
        $lines.Add('- SHA-256 ZIP: `' + [string]$zipInfo['sha256'] + '`')
        $lines.Add('- El ZIP contiene el contenido del kit en su raiz (IncludeBaseDirectory=false): extraiga dentro de una carpeta `Win7_x64_Revival_ModPack\` del USB.')
    }
    elseif ($SkipZip.IsPresent) { $lines.Add('- ZIP omitido por `-SkipZip`. Se elimino el ZIP anterior si existia para no dejar una entrega obsoleta.') }
    elseif ($zipInfo['error']) { $lines.Add('- ZIP no generado (advertencia, el ZIP es opcional): ' + [string]$zipInfo['error']) }
    $lines.Add('- `SHA256SUMS.txt`: se actualizo solo la linea de `Win7_x64_Revival_ModPack.zip` (si existe) preservando las demas (por ejemplo, la ISO).')
    $lines.Add('- Hashes por archivo, scripts de `modpack\` (origen y salida) y lista de archivos copiados: en `MODPACK_MANIFEST.json`.')
    $lines.Add('')
    $lines.Add('## 6. Limitaciones')
    $lines.Add('')
    $lines.Add('- No se ha ejecutado el ModPack en una VM ni en Windows 7 real; el empaquetado no acredita que las instalaciones silenciosas funcionen.')
    $lines.Add('- La clasificacion de payloads es por nombre/patron (y cabecera PE para SDIO); no valida la integridad ni la procedencia de cada binario. El SHA-256 del manifiesto sirve para verificar el copiado, no para autenticar al proveedor.')
    $lines.Add('- `work\build_state.json` solo se actualiza si existe y si el runtime y la sintaxis de la copia son validos (aunque falten payloads o el ZIP opcional).')
    $lines.Add('')
    Write-Utf8File -Path $reportPath -Content (($lines.ToArray() -join "`r`n") + "`r`n")
    Write-Log ('MODPACK_REPORT.md escrito: ' + $reportPath) 'OK'

    # --- State (atomico, solo si existe) --------------------------------------
    $stage = 'state'
    $stateUpdated = $false
    if ($coreValid) {
        $modpackState = [ordered]@{
            builtAt = $generatedAt
            manifestPath = $manifestPath
            reportPath = $reportPath
            root = $targetDir
            zipRequested = $zipRequested
            zipCreated = [bool]$zipInfo['created']
            zipPath = $zipPath
            zipSha256 = $(if ($zipInfo['created']) { [string]$zipInfo['sha256'] } else { $null })
            zipBytes = $(if ($zipInfo['created']) { [long]$zipInfo['bytes'] } else { 0 })
            status = $status
            kitComplete = $kitComplete
            payloadsComplete = $payloadsComplete
            packageComplete = $packageComplete
            payloadsFound = @($payloadsFound)
            payloadsMissing = @($payloadsMissing)
            filesCopied = $manifestFiles.Count
            bytesCopied = $totalBytes
        }
        $stateUpdated = Update-StateWithModpack -StatePath $statePath -ModpackInfo $modpackState
    }

    Write-SectionBanner ('FASE 6 finalizada - estado: ' + $status + ' | payloads ausentes: ' + $payloadsMissing.Count)
    if (-not $coreValid) {
        $errMsg = 'La copia del ModPack no supero la validacion: runtimeComplete=' + [string]$runtimeComplete + ' syntaxValid=' + [string]$syntaxValid + ' configComplete=' + [string]$configComplete + '. Consulte ' + $manifestPath + ' y ' + $reportPath
        Write-Log $errMsg 'ERROR'
        throw $errMsg
    }
    return [pscustomobject]@{
        Success = $true
        Status = $status
        KitComplete = $kitComplete
        PackageComplete = $packageComplete
        PayloadsComplete = $payloadsComplete
        PayloadsFound = @($payloadsFound)
        PayloadsMissing = @($payloadsMissing)
        OutputRoot = $outputRootFull
        ModPackRoot = $targetDir
        ManifestPath = $manifestPath
        ReportPath = $reportPath
        ZipPath = $(if ($zipInfo['created']) { $zipPath } else { $null })
        ZipCreated = [bool]$zipInfo['created']
        ZipSha256 = $(if ($zipInfo['created']) { [string]$zipInfo['sha256'] } else { $null })
        ZipBytes = $(if ($zipInfo['created']) { [long]$zipInfo['bytes'] } else { 0 })
        FilesCopied = $manifestFiles.Count
        BytesCopied = $totalBytes
        RuntimeComplete = $runtimeComplete
        SyntaxValid = $syntaxValid
        ConfigComplete = $configComplete
        Warnings = @($warnings.ToArray())
        StateUpdated = $stateUpdated
        LogFile = (Get-RevivalLogFile)
    }
}
catch {
    Write-Log ('ERROR en Fase 6 [' + $stage + ']: ' + $_.Exception.Message) 'ERROR'
    throw
}
