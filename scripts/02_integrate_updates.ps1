#requires -Version 3.0
<#
.SYNOPSIS
    FASE 2: parcheado offline de boot.wim (indices 1 y 2) e install.wim (indice 1).
.DESCRIPTION
    Requiere Administrador, work\build_state.json en phase=prepared con prepare en
    completedPhases y los montajes work\mount_boot1, work\mount_boot2 y
    work\mount_install poblados. Lee config\build.config.json y
    config\telemetry.blocklist.json. No desmonta las imagenes en exito.

    Orden estricto:
      1. boot.wim:1 y boot.wim:2: KB4490628 (SSU) -> KB4474419 (SHA-2).
      2. install.wim:1: KB4490628 -> KB4474419 -> KB2999226 (UCRT) -> KB3140245 (TLS WinHTTP).
      3. UpdatePack7R2 offline: /WimFile=<install.wim> /Index=1 /Optimize /NoEdge.
      4. Hotfixes en sources\updates\hotfixes (MSU/CAB, orden natural, sin blocklist).
      5. Retiro y re-verificacion de paquetes de config\telemetry.blocklist.json.
      6. TLS 1.2 y criptografia fuerte en colmenas SYSTEM y SOFTWARE offline.
      7. Verificacion final y actualizacion atomica de work\build_state.json.

    Los MSU se extraen con expand.exe -F:* (fallback 7z.exe) bajo
    work\extract\updates\<KB>\ y se elige el CAB de carga, excluyendo WSUSSCAN.cab
    y metadata. Si hay varias variantes de un KB base se prefiere una firmada
    Microsoft valida; un unico candidato sin firma embebida confirmada se acepta
    con WARN y queda registrado. No se inventan hashes ni se descargan insumos.
    /NoEdge se conserva porque lo exige el contrato maestro, pero no figura en
    la documentacion oficial actual de Simplix: se registra WARN de que podria
    ser ignorado o no soportado por el binario/version real y de que debe
    verificarse si elimina Edge; el script no afirma que lo haga. Si el primer
    intento con /NoEdge devuelve un codigo no benigno, se realiza UN solo
    reintento sin /NoEdge (/WimFile= /Index=1 /Optimize) para no bloquear la
    integracion por una bandera no documentada. El reintento queda marcado en
    state.simplix.noEdgeFallbackUsed/noEdgeFallbackReason y warnings, conserva
    los logs de ambos intentos y tampoco garantiza la ausencia de Edge.

    Sin UpdatePack7R2 el script falla y no marca la fase. -SkipSimplix existe
    exclusivamente para pruebas/desarrollo: registra WARN, ejecuta el resto y
    guarda state.updatesComplete=false con warnings; NO declara la imagen
    parcheada de fabrica.
.PARAMETER SkipSimplix
    Solo pruebas/desarrollo: omite UpdatePack7R2 y marca updatesComplete=false.
.PARAMETER ForceReapply
    Reaplica paquetes aunque ya figuren instalados (no ignora deduplicacion
    dentro de esta ejecucion). Su uso es opcional.
.EXAMPLE
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\scripts\02_integrate_updates.ps1
.EXAMPLE
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\scripts\02_integrate_updates.ps1 -SkipSimplix
#>
[CmdletBinding()]
param(
    [switch]$SkipSimplix,
    [switch]$ForceReapply
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '00_common.ps1')

Initialize-RevivalLog -Name '02_integrate_updates' | Out-Null
Write-SectionBanner 'FASE 2 - Integracion offline de actualizaciones y TLS 1.2'

function Get-ObjectPropertyValue {
    param(
        [AllowNull()][object]$Object,
        [Parameter(Mandatory = $true)][string]$Name,
        [AllowNull()][object]$Default = $null
    )
    if ($null -eq $Object) { return $Default }
    $prop = $Object.PSObject.Properties[$Name]
    if ($null -eq $prop) { return $Default }
    return $prop.Value
}

function Set-ObjectJsonProperty {
    param(
        [Parameter(Mandatory = $true)][object]$Object,
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][AllowNull()][object]$Value
    )
    $prop = $Object.PSObject.Properties[$Name]
    if ($null -ne $prop) { $Object.$Name = $Value }
    else { $Object | Add-Member -MemberType NoteProperty -Name $Name -Value $Value -Force }
}

function Get-PathRelativeToRoot {
    param(
        [Parameter(Mandatory = $true)][string]$RootFull,
        [Parameter(Mandatory = $true)][string]$FullPath
    )
    $base = [System.IO.Path]::GetFullPath($RootFull).TrimEnd('\') + '\'
    $full = [System.IO.Path]::GetFullPath($FullPath)
    if ($full.StartsWith($base, [System.StringComparison]::OrdinalIgnoreCase)) {
        return $full.Substring($base.Length).Replace('/', '\')
    }
    return $full.Replace('/', '\')
}

function Get-KbFromUpdateFileName {
    param([AllowNull()][string]$Name)
    if ([string]::IsNullOrWhiteSpace($Name)) { return $null }
    $match = [regex]::Match($Name, '(?i)(?<![A-Za-z0-9])KB[ _-]?(\d+)(?![A-Za-z0-9])')
    if (-not $match.Success) { return $null }
    $digits = $match.Groups[1].Value.TrimStart('0')
    if ([string]::IsNullOrEmpty($digits)) { $digits = '0' }
    return ('KB' + $digits)
}

function Get-KbIdsFromText {
    param([AllowNull()][string]$Text)
    $found = New-Object System.Collections.Generic.List[string]
    if ([string]::IsNullOrEmpty($Text)) { return @() }
    foreach ($match in [regex]::Matches($Text, '(?i)(?<![A-Za-z0-9])KB[ _-]?(\d+)(?![A-Za-z0-9])')) {
        $digits = $match.Groups[1].Value.TrimStart('0')
        if ([string]::IsNullOrEmpty($digits)) { $digits = '0' }
        $kb = 'KB' + $digits
        if (-not $found.Contains($kb)) { $found.Add($kb) }
    }
    return @($found.ToArray())
}

function Read-UpdateBlocklist {
    param([Parameter(Mandatory = $true)][object]$Config, [Parameter(Mandatory = $true)][string]$ConfigPath)
    $map = @{}
    $packagesProp = $Config.PSObject.Properties['packages']
    if ($null -eq $packagesProp -or $null -eq $packagesProp.Value) {
        throw ('La blocklist no contiene la lista packages: ' + $ConfigPath)
    }
    foreach ($package in @($packagesProp.Value)) {
        if ($null -eq $package) { continue }
        $rawKb = [string](Get-ObjectPropertyValue -Object $package -Name 'kb' -Default '')
        $kb = Get-KbFromUpdateFileName -Name $rawKb
        if (-not $kb) { throw ('KB invalido en la blocklist (' + $ConfigPath + '): ' + $rawKb) }
        if (-not $map.ContainsKey($kb)) {
            $map[$kb] = [string](Get-ObjectPropertyValue -Object $package -Name 'motivo' -Default '')
        }
    }
    return $map
}

function Resolve-ExpandExecutable {
    $candidates = @(
        (Join-Path $env:SystemRoot 'System32\expand.exe'),
        (Join-Path $env:SystemRoot 'Sysnative\expand.exe')
    )
    foreach ($candidate in $candidates) {
        if ($candidate -and (Test-Path -LiteralPath $candidate -PathType Leaf)) { return $candidate }
    }
    $cmd = Get-Command 'expand.exe' -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    return ''
}

function Resolve-SevenZipExecutable {
    param([AllowNull()][object]$Config)
    $candidates = New-Object System.Collections.Generic.List[string]
    $paths = Get-ObjectPropertyValue -Object $Config -Name 'paths' -Default $null
    $configured = [string](Get-ObjectPropertyValue -Object $paths -Name 'sevenZip' -Default '')
    if (-not [string]::IsNullOrWhiteSpace($configured)) { $candidates.Add($configured) }
    $cmd = Get-Command '7z.exe' -ErrorAction SilentlyContinue
    if ($cmd) { $candidates.Add($cmd.Source) }
    $pf = $env:ProgramFiles
    if ($pf) { $candidates.Add((Join-Path $pf '7-Zip\7z.exe')) }
    $pf86 = [Environment]::GetEnvironmentVariable('ProgramFiles(x86)')
    if ($pf86) { $candidates.Add((Join-Path $pf86 '7-Zip\7z.exe')) }
    foreach ($candidate in $candidates) {
        if ($candidate -and (Test-Path -LiteralPath $candidate -PathType Leaf)) { return $candidate }
    }
    return ''
}

function Get-WindowsRegExecutable {
    $regExe = Join-Path $env:SystemRoot 'System32\reg.exe'
    if ($env:PROCESSOR_ARCHITECTURE -ne 'AMD64' -and (Test-Path -LiteralPath (Join-Path $env:SystemRoot 'Sysnative\reg.exe') -PathType Leaf)) {
        $regExe = Join-Path $env:SystemRoot 'Sysnative\reg.exe'
    }
    return $regExe
}

function Get-NaturalSortKey {
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string]$Text)
    $builder = New-Object System.Text.StringBuilder
    $index = 0
    while ($index -lt $Text.Length) {
        $character = $Text[$index]
        if ([char]::IsDigit($character)) {
            $end = $index
            while ($end -lt $Text.Length -and [char]::IsDigit($Text[$end])) { $end++ }
            [void]$builder.Append($Text.Substring($index, $end - $index).PadLeft(12, '0'))
            $index = $end
        }
        else {
            [void]$builder.Append([char]::ToLowerInvariant($character))
            $index++
        }
    }
    return $builder.ToString()
}

function Get-UpdateOriginFromName {
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][string]$Extension
    )
    if ($Extension -ieq '.exe' -and $Name -match '^UpdatePack7R2.*\.exe$') { return 'Simplix' }
    if ($Name -match '^(?i)(Windows6\.1|Windows7|IE11-Windows6\.1|WindowsServer2008R2)(?:[-_.]|$)') { return 'Microsoft' }
    return 'comunitario'
}

function Test-DismOutputIndicatesFailure {
    param([AllowEmptyCollection()][string[]]$Output = @())
    foreach ($item in @($Output)) {
        if ($null -eq $item) { continue }
        $line = [string]$item
        if ($line -match '(?i)\b(not applicable|no aplicable|no es aplicable|error|failed|failure|not found|no se pudo)\b') { return $true }
        if ($line -match '(?i)\bno se encontr(?:o|\u00f3)?\b') { return $true }
        if ($line -match '(?i)\b0x800f[0-9a-f]{4}\b') { return $true }
        if ($line -match '(?i)\b0x800700[0-9a-f]{2}\b') { return $true }
    }
    return $false
}

function Get-UpdateSignatureInfo {
    param([Parameter(Mandatory = $true)][string]$Path)
    $status = 'NoComprobada'
    $subject = ''
    $message = ''
    $isMicrosoft = $false
    try {
        $signature = Get-AuthenticodeSignature -LiteralPath $Path -ErrorAction Stop
        $status = [string]$signature.Status
        if ($null -ne $signature.SignerCertificate) {
            $subject = [string]$signature.SignerCertificate.Subject
        }
        if ($null -ne $signature.StatusMessage) { $message = [string]$signature.StatusMessage }
        if ($status -eq 'Valid' -and $subject) {
            if ($subject -match '(?i)(?:^|,\s*)O=Microsoft Corporation(?:,|$)' -or $subject -match '(?i)^CN=Microsoft (?:Corporation|Windows)(?:,|$)') {
                $isMicrosoft = $true
            }
        }
    }
    catch {
        $status = 'Error'
        $message = $_.Exception.Message
    }
    return [pscustomobject]@{
        Status = $status
        SignerSubject = $subject
        IsMicrosoft = $isMicrosoft
        Message = $message
    }
}

function Select-UpdatePackageVariant {
    param(
        [Parameter(Mandatory = $true)][string]$Kb,
        [Parameter(Mandatory = $true)][object[]]$Candidates,
        [Parameter(Mandatory = $true)][string]$RootFull
    )
    $evaluated = New-Object System.Collections.Generic.List[object]
    foreach ($file in @($Candidates)) {
        $name = $file.Name
        $extension = $file.Extension.ToLowerInvariant()
        $isX86 = ($name -match '(?i)(?:^|[-_.])x86(?:[-_.]|$)')
        $isX64 = ($name -match '(?i)(?:^|[-_.])(?:x64|amd64)(?:[-_.]|$)')
        $versionToken = 1
        $versionMatch = [regex]::Match($name, '(?i)(?:^|[-_.])v(\d+)(?:[-_.]|$)')
        if ($versionMatch.Success) {
            $parsedVersion = 0
            if ([int]::TryParse($versionMatch.Groups[1].Value, [ref]$parsedVersion)) { $versionToken = $parsedVersion }
        }
        $sig = Get-UpdateSignatureInfo -Path $file.FullName
        $evaluated.Add([pscustomobject]@{
            File = $file
            Name = $name
            RelativePath = (Get-PathRelativeToRoot -RootFull $RootFull -FullPath $file.FullName)
            Extension = $extension
            IsX86 = [bool]$isX86
            IsX64 = [bool]$isX64
            VersionToken = $versionToken
            SignatureStatus = $sig.Status
            SignerSubject = $sig.SignerSubject
            SignedByMicrosoft = [bool]$sig.IsMicrosoft
            SignatureMessage = $sig.Message
        })
    }

    $compatible = @($evaluated.ToArray() | Where-Object { -not $_.IsX86 })
    if ($compatible.Count -eq 0) {
        throw ('Todas las variantes encontradas para ' + $Kb + ' parecen x86 o no son utilizables; se requiere x64.')
    }
    $taggedX64 = @($compatible | Where-Object { $_.IsX64 })
    $pool = @($compatible)
    if ($taggedX64.Count -gt 0) { $pool = @($taggedX64) }

    $signed = @($pool | Where-Object { $_.SignedByMicrosoft })
    $warning = $null
    $reason = ''
    if ($signed.Count -gt 0) {
        $finalists = @($signed)
        $reason = 'firmada-Microsoft-valida'
    }
    elseif ($pool.Count -eq 1) {
        $finalists = @($pool)
        $reason = 'unico-candidato-sin-firma-Microsoft-confirmada'
        $warning = ('{0}: no se pudo confirmar una firma Authenticode Microsoft valida en el unico candidato ({1}; estado={2}; firmante={3}). Se usa por ser el unico candidato y se registra el WARN.' -f $Kb, $pool[0].RelativePath, $pool[0].SignatureStatus, $pool[0].SignerSubject)
    }
    else {
        $descriptions = @($pool | ForEach-Object {
            ('{0} [firma={1}; firmante={2}]' -f $_.RelativePath, $_.SignatureStatus, $_.SignerSubject)
        }) -join '; '
        throw ('{0} tiene varias variantes compatibles y ninguna con firma Microsoft valida: {1}' -f $Kb, $descriptions)
    }

    $ordered = @($finalists | Sort-Object `
        @{ Expression = { [int]$_.VersionToken }; Descending = $true }, `
        @{ Expression = { if ($_.Extension -eq '.msu') { 0 } else { 1 } }; Descending = $false }, `
        @{ Expression = { [string]$_.Name }; Descending = $false })
    $chosen = $ordered[0]
    return [pscustomobject]@{
        Kb = $Kb
        File = $chosen.File
        RelativePath = $chosen.RelativePath
        Extension = $chosen.Extension
        SignatureStatus = $chosen.SignatureStatus
        SignerSubject = $chosen.SignerSubject
        SignedByMicrosoft = $chosen.SignedByMicrosoft
        VersionToken = $chosen.VersionToken
        SelectionReason = $reason
        Warning = $warning
        CandidatesEvaluated = $evaluated.Count
        VariantsCompatible = $pool.Count
        SignedMicrosoftCandidates = $signed.Count
    }
}

function Select-SimplixPackage {
    param([Parameter(Mandatory = $true)][string]$UpdatesDirectory)
    if (-not (Test-Path -LiteralPath $UpdatesDirectory -PathType Container)) { return $null }
    $matches = @(Get-ChildItem -LiteralPath $UpdatesDirectory -Recurse -Force -File -ErrorAction SilentlyContinue |
        Where-Object { $_.Extension -ieq '.exe' -and $_.Name -match '^UpdatePack7R2.*\.exe$' })
    if ($matches.Count -eq 0) { return $null }
    $ordered = @($matches | Sort-Object `
        @{ Expression = { $_.LastWriteTimeUtc }; Descending = $true }, `
        @{ Expression = { [string]$_.Name }; Descending = $true })
    $chosen = $ordered[0]
    $version = ''
    try {
        $info = [System.Diagnostics.FileVersionInfo]::GetVersionInfo($chosen.FullName)
        if (-not [string]::IsNullOrWhiteSpace($info.FileVersion)) { $version = [string]$info.FileVersion }
        elseif (-not [string]::IsNullOrWhiteSpace($info.ProductVersion)) { $version = [string]$info.ProductVersion }
    }
    catch { }
    return [pscustomobject]@{
        File = $chosen
        Version = $version
        AllNames = @($ordered | ForEach-Object { [string]$_.Name })
    }
}

function Expand-MsuUpdatePackage {
    param(
        [Parameter(Mandatory = $true)][string]$MsuPath,
        [AllowNull()][string]$Kb,
        [Parameter(Mandatory = $true)][string]$ExtractRoot,
        [AllowNull()][string]$ExpandExe,
        [AllowNull()][string]$SevenZipExe
    )
    $folderName = $Kb
    if ([string]::IsNullOrWhiteSpace($folderName)) {
        $folderName = [System.IO.Path]::GetFileNameWithoutExtension($MsuPath) -replace '[^A-Za-z0-9_.-]', '_'
        if ([string]::IsNullOrWhiteSpace($folderName)) { $folderName = 'sin_kb' }
    }
    $extractRootFull = [System.IO.Path]::GetFullPath($ExtractRoot).TrimEnd('\') + '\'
    $destination = [System.IO.Path]::GetFullPath((Join-Path $extractRoot $folderName))
    if (-not $destination.StartsWith($extractRootFull, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw ('Ruta de extraccion rechazada por quedar fuera de work\extract\updates: ' + $destination)
    }
    if (Test-Path -LiteralPath $destination) { Remove-Item -LiteralPath $destination -Recurse -Force }
    New-Item -ItemType Directory -Path $destination -Force | Out-Null

    $errors = New-Object System.Collections.Generic.List[string]
    $usedTool = ''
    $success = $false

    if (-not [string]::IsNullOrWhiteSpace($ExpandExe)) {
        Write-Log ('Extrayendo MSU con expand.exe -F:*: "' + $MsuPath + '" -> "' + $destination + '"') 'INFO'
        $expandResult = Invoke-NativeCommand -FilePath $ExpandExe -Arguments @('-F:*', $MsuPath, $destination)
        if ($expandResult.ExitCode -eq 0) {
            $usedTool = $ExpandExe
            $success = $true
        }
        else {
            $reason = ('expand.exe codigo ' + $expandResult.ExitCode + ': ' + (@($expandResult.Output | Select-Object -Last 8) -join ' | '))
            $errors.Add($reason)
            Write-Log ('expand.exe no pudo extraer ' + $MsuPath + '; se intentara fallback 7z.exe. ' + $reason) 'WARN'
        }
    }
    else {
        $errors.Add('expand.exe no esta disponible.')
    }

    if (-not $success -and -not [string]::IsNullOrWhiteSpace($SevenZipExe)) {
        if (Test-Path -LiteralPath $destination) {
            Get-ChildItem -LiteralPath $destination -Force -ErrorAction SilentlyContinue | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
        }
        if (-not (Test-Path -LiteralPath $destination)) { New-Item -ItemType Directory -Path $destination -Force | Out-Null }
        Write-Log ('Extrayendo MSU con fallback 7-Zip: "' + $MsuPath + '" -> "' + $destination + '"') 'INFO'
        $sevenResult = Invoke-NativeCommand -FilePath $SevenZipExe -Arguments @('x', $MsuPath, ('-o' + $destination), '-y', '-bso0', '-bsp0')
        if ($sevenResult.ExitCode -eq 0) {
            $usedTool = $SevenZipExe
            $success = $true
        }
        else {
            $reason = ('7z.exe codigo ' + $sevenResult.ExitCode + ': ' + (@($sevenResult.Output | Select-Object -Last 8) -join ' | '))
            $errors.Add($reason)
            Write-Log ('7-Zip tampoco pudo extraer ' + $MsuPath + '. ' + $reason) 'ERROR'
        }
    }
    elseif (-not $success) {
        $errors.Add('7z.exe no esta disponible como fallback.')
    }

    if (-not $success) {
        throw ('No se pudo extraer el MSU "' + $MsuPath + '". Detalle: ' + (@($errors.ToArray()) -join ' || '))
    }

    $allCabs = @(Get-ChildItem -LiteralPath $destination -Recurse -Force -File -ErrorAction Stop | Where-Object { $_.Extension -ieq '.cab' })
    $excludedCabs = @($allCabs | Where-Object { $_.Name -match '(?i)wsusscan' -or $_.Name -match '(?i)metadata' })
    $eligibleCabs = @($allCabs | Where-Object { -not ($_.Name -match '(?i)wsusscan' -or $_.Name -match '(?i)metadata') })
    if ($eligibleCabs.Count -eq 0) {
        $foundNames = '(ninguno)'
        if ($allCabs.Count -gt 0) { $foundNames = (@($allCabs | ForEach-Object { $_.Name }) -join ', ') }
        throw ('El MSU extraido no contiene un CAB aplicable (se excluyen WSUSSCAN.cab y metadata). MSU: "' + $MsuPath + '"; directorio: "' + $destination + '"; CAB encontrados: ' + $foundNames)
    }

    $pool = @($eligibleCabs)
    if (-not [string]::IsNullOrWhiteSpace($Kb)) {
        $kbPattern = '(?i)(?<![A-Za-z0-9])' + [regex]::Escape($Kb) + '(?![A-Za-z0-9])'
        $kbCabs = @($eligibleCabs | Where-Object { $_.Name -match $kbPattern })
        if ($kbCabs.Count -gt 0) { $pool = @($kbCabs) }
    }
    $orderedCabs = @($pool | Sort-Object @{ Expression = { [int64]$_.Length }; Descending = $true }, @{ Expression = { [string]$_.Name }; Descending = $false })
    $selectedCab = $orderedCabs[0]
    $excludedNames = '(ninguno)'
    if ($excludedCabs.Count -gt 0) { $excludedNames = (@($excludedCabs | ForEach-Object { $_.Name }) -join ', ') }
    Write-Log ('MSU extraido con ' + [System.IO.Path]::GetFileName($usedTool) + '; CAB elegido: ' + $selectedCab.Name + ' (' + $selectedCab.Length + ' bytes). CAB excluidos: ' + $excludedNames) 'INFO'
    return [pscustomobject]@{
        CabPath = $selectedCab.FullName
        ExtractDirectory = $destination
        Tool = $usedTool
        ExcludedCabs = @($excludedCabs | ForEach-Object { [string]$_.Name })
    }
}

function Get-PreparedUpdateCab {
    param(
        [Parameter(Mandatory = $true)][object]$Variant,
        [Parameter(Mandatory = $true)][string]$RootFull,
        [Parameter(Mandatory = $true)][string]$ExtractRoot,
        [AllowNull()][string]$ExpandExe,
        [AllowNull()][string]$SevenZipExe,
        [Parameter(Mandatory = $true)][hashtable]$Cache
    )
    $kb = [string]$Variant.Kb
    $cacheKey = $kb
    if ([string]::IsNullOrWhiteSpace($cacheKey)) { $cacheKey = 'FILE:' + [string]$Variant.RelativePath.ToLowerInvariant() }
    if ($Cache.ContainsKey($cacheKey)) { return $Cache[$cacheKey] }

    $sourceFull = $Variant.File.FullName
    if ($Variant.Extension -eq '.cab') {
        $prepared = [pscustomobject]@{
            CabPath = $sourceFull
            CabRelativePath = (Get-PathRelativeToRoot -RootFull $RootFull -FullPath $sourceFull)
            ExtractDirectory = $null
            ExtractionTool = 'directo'
            ExcludedCabs = @()
        }
    }
    elseif ($Variant.Extension -eq '.msu') {
        $extraction = Expand-MsuUpdatePackage -MsuPath $sourceFull -Kb $kb -ExtractRoot $ExtractRoot -ExpandExe $ExpandExe -SevenZipExe $SevenZipExe
        $prepared = [pscustomobject]@{
            CabPath = $extraction.CabPath
            CabRelativePath = (Get-PathRelativeToRoot -RootFull $RootFull -FullPath $extraction.CabPath)
            ExtractDirectory = $extraction.ExtractDirectory
            ExtractionTool = $extraction.Tool
            ExcludedCabs = @($extraction.ExcludedCabs)
        }
    }
    else {
        throw ('Extension no soportada para actualizacion: ' + [string]$Variant.Extension + ' (' + $sourceFull + ')')
    }
    $Cache[$cacheKey] = $prepared
    return $prepared
}

function New-AppliedPackageRecord {
    param(
        [AllowNull()][string]$Kb,
        [Parameter(Mandatory = $true)][string]$SourceFile,
        [Parameter(Mandatory = $true)][string]$SourceRelativePath,
        [Parameter(Mandatory = $true)][string]$Sha256,
        [Parameter(Mandatory = $true)][string]$Role,
        [Parameter(Mandatory = $true)][string]$Origin,
        [AllowNull()][object]$Selection
    )
    return [pscustomobject][ordered]@{
        kb = $Kb
        sourceFile = $SourceFile
        sourceRelativePath = $SourceRelativePath
        sha256 = $Sha256
        role = $Role
        origin = $Origin
        cabRelativePath = $null
        imagesApplied = (New-Object System.Collections.Generic.List[string])
        imagesAlreadyPresent = (New-Object System.Collections.Generic.List[string])
        exitCodes = (New-Object System.Collections.Generic.List[int])
        selection = $Selection
    }
}

function Convert-PackageRecordForState {
    param([Parameter(Mandatory = $true)][object]$Record)
    return [ordered]@{
        kb = $Record.kb
        sourceFile = $Record.sourceFile
        sourceRelativePath = $Record.sourceRelativePath
        sha256 = $Record.sha256
        role = $Record.role
        origin = $Record.origin
        cabRelativePath = $Record.cabRelativePath
        imagesApplied = @($Record.imagesApplied.ToArray())
        imagesAlreadyPresent = @($Record.imagesAlreadyPresent.ToArray())
        exitCodes = @($Record.exitCodes.ToArray() | ForEach-Object { [int]$_ })
        selection = $Record.selection
    }
}

function Invoke-AddOfflinePackage {
    param(
        [Parameter(Mandatory = $true)][string]$ImagePath,
        [Parameter(Mandatory = $true)][string]$ImageLabel,
        [Parameter(Mandatory = $true)][string]$CabPath,
        [AllowNull()][string]$Kb
    )
    $arguments = @('/English', '/Add-Package', ('/Image:' + $ImagePath), ('/PackagePath:' + $CabPath))
    $result = Invoke-DismSafe -Arguments $arguments -MaxAttempts 3
    $outputFailure = Test-DismOutputIndicatesFailure -Output @($result.Output)
    if ((-not $result.Success) -or $outputFailure) {
        $reason = 'codigo ' + $result.ExitCode
        if ($result.Success -and $outputFailure) {
            $reason = 'codigo ' + $result.ExitCode + ' pero la salida contiene indicadores de fallo o no aplicable'
        }
        $tail = (@($result.Output | Select-Object -Last 15) -join [Environment]::NewLine)
        $message = ('DISM /Add-Package fallo para {0} en {1} ({2}). Intentos={3}. Salida: {4}' -f $Kb, $ImageLabel, $reason, $result.Attempts, $tail)
        Write-Log $message 'ERROR'
        throw $message
    }
    Write-Log ('DISM /Add-Package OK: {0} en {1}; codigo={2}; intentos={3}.' -f $Kb, $ImageLabel, $result.ExitCode, $result.Attempts) 'OK'
    return $result
}

function Get-DismPackageInventory {
    param(
        [Parameter(Mandatory = $true)][string]$ImagePath,
        [Parameter(Mandatory = $true)][string]$Label
    )
    Write-Log ('Inspeccionando paquetes instalados con DISM /English /Get-Packages /Image:' + $ImagePath + ' (' + $Label + ')...') 'INFO'
    $result = Invoke-DismSafe -Arguments @('/English', '/Get-Packages', ('/Image:' + $ImagePath)) -MaxAttempts 3
    if (-not $result.Success) {
        $tail = (@($result.Output | Select-Object -Last 15) -join [Environment]::NewLine)
        $message = ('DISM /Get-Packages fallo para {0} (codigo {1}, intentos={2}). Salida: {3}' -f $Label, $result.ExitCode, $result.Attempts, $tail)
        Write-Log $message 'ERROR'
        throw $message
    }
    $identities = New-Object System.Collections.Generic.List[string]
    foreach ($item in @($result.Output)) {
        if ($null -eq $item) { continue }
        $match = [regex]::Match([string]$item, '(?im)^\s*Package Identity\s*:\s*(\S.*?)\s*$')
        if ($match.Success) {
            $identity = $match.Groups[1].Value.Trim()
            if ($identity -and -not $identities.Contains($identity)) { $identities.Add($identity) }
        }
    }
    $accessor = 'identidades=' + $identities.Count
    Write-Log ('Inventario DISM {0}: {1} paquetes con Package Identity.' -f $Label, $identities.Count) 'INFO'
    return [pscustomobject]@{
        Label = $Label
        ImagePath = $ImagePath
        ExitCode = [int]$result.ExitCode
        Attempts = [int]$result.Attempts
        Identities = @($identities.ToArray())
        Output = @($result.Output)
    }
}

function Get-KbSetFromIdentities {
    param([AllowEmptyCollection()][object[]]$Identities = @())
    $set = @{}
    foreach ($identity in @($Identities)) {
        foreach ($kb in @(Get-KbIdsFromText -Text ([string]$identity))) { $set[$kb] = $true }
    }
    return $set
}

function Get-BlockedPackageMatches {
    param(
        [AllowEmptyCollection()][object[]]$Identities = @(),
        [Parameter(Mandatory = $true)][hashtable]$BlockedMap
    )
    $matches = New-Object System.Collections.Generic.List[object]
    foreach ($identity in @($Identities)) {
        $kbs = @(Get-KbIdsFromText -Text ([string]$identity))
        $hits = @($kbs | Where-Object { $BlockedMap.ContainsKey($_) })
        if ($hits.Count -gt 0) {
            $matches.Add([pscustomobject]@{
                PackageIdentity = [string]$identity
                MatchedKbs = @($hits)
                PrimaryKb = [string]$hits[0]
            })
        }
    }
    return @($matches.ToArray())
}

function Get-OfflineRegistryDword {
    param(
        [Parameter(Mandatory = $true)][string]$RegExe,
        [Parameter(Mandatory = $true)][string]$KeyPath,
        [Parameter(Mandatory = $true)][string]$Name
    )
    $result = Invoke-NativeCommand -FilePath $RegExe -Arguments @('query', $KeyPath, '/v', $Name)
    if ($result.ExitCode -ne 0) {
        throw ('reg query fallo para ' + $KeyPath + '\' + $Name + ': ' + (@($result.Output) -join ' | '))
    }
    $pattern = '^\s*' + [regex]::Escape($Name) + '\s+REG_DWORD\s+(.+?)\s*$'
    foreach ($line in @($result.Output)) {
        if ($null -eq $line) { continue }
        $match = [regex]::Match([string]$line, $pattern)
        if ($match.Success) {
            $raw = $match.Groups[1].Value.Trim()
            if ($raw -match '^0x([0-9A-Fa-f]+)$') { return [Convert]::ToUInt32($Matches[1], 16) }
            if ($raw -match '^\d+$') { return [Convert]::ToUInt32($raw, 10) }
            throw ('Valor REG_DWORD no interpretable en ' + $KeyPath + '\' + $Name + ': ' + $raw)
        }
    }
    throw ('No se encontro ' + $Name + ' como REG_DWORD en ' + $KeyPath + '. Salida: ' + (@($result.Output) -join ' | '))
}

function Test-OfflineRegistryKeyLoaded {
    param(
        [Parameter(Mandatory = $true)][string]$RegExe,
        [Parameter(Mandatory = $true)][string]$KeyFullName
    )
    $result = Invoke-NativeCommand -FilePath $RegExe -Arguments @('query', $KeyFullName)
    return ($result.ExitCode -eq 0)
}

function Set-RevivalTlsOffline {
    param(
        [Parameter(Mandatory = $true)][string]$MountInstall,
        [Parameter(Mandatory = $true)][string]$RegExe
    )
    $softwareHive = Join-Path $MountInstall 'Windows\System32\config\SOFTWARE'
    $systemHive = Join-Path $MountInstall 'Windows\System32\config\SYSTEM'
    if (-not (Test-Path -LiteralPath $softwareHive -PathType Leaf)) { throw ('No existe la colmena offline SOFTWARE: ' + $softwareHive) }
    if (-not (Test-Path -LiteralPath $systemHive -PathType Leaf)) { throw ('No existe la colmena offline SYSTEM: ' + $systemHive) }

    $suffix = ('{0}_{1}' -f $PID, (Get-Date -Format 'HHmmss'))
    $softwareKey = 'W7R_02_SOFTWARE_' + $suffix
    $systemKey = 'W7R_02_SYSTEM_' + $suffix
    $softwareRoot = 'HKLM\' + $softwareKey
    $systemRoot = 'HKLM\' + $systemKey

    $winHttp64 = 'Microsoft\Windows\CurrentVersion\Internet Settings\WinHttp'
    $winHttp86 = 'Wow6432Node\Microsoft\Windows\CurrentVersion\Internet Settings\WinHttp'
    $net64 = 'Microsoft\.NETFramework\v4.0.30319'
    $net86 = 'Wow6432Node\Microsoft\.NETFramework\v4.0.30319'

    $mountedKeys = New-Object System.Collections.Generic.List[string]
    $rows = New-Object System.Collections.Generic.List[object]
    $primaryError = $null
    try {
        [void](Mount-OfflineHive -HiveFile $softwareHive -MountKey $softwareKey)
        $mountedKeys.Add($softwareKey)
        [void](Mount-OfflineHive -HiveFile $systemHive -MountKey $systemKey)
        $mountedKeys.Add($systemKey)
        Write-Log ('Colmenas offline cargadas: HKLM\' + $softwareKey + ' (SOFTWARE) y HKLM\' + $systemKey + ' (SYSTEM).') 'INFO'

        $csNum = 1
        try {
            $curCs = Get-OfflineRegistryDword -RegExe $RegExe -KeyPath ($systemRoot + '\Select') -Name 'Current'
            if ($curCs -ge 1 -and $curCs -le 999) { $csNum = [int]$curCs }
        }
        catch {
            $csNum = 1
        }
        $controlSetName = 'ControlSet' + $csNum.ToString('000')
        Write-Log ('ControlSet offline resuelto para TLS/SCHANNEL: ' + $controlSetName) 'INFO'

        $protocolBase = $controlSetName + '\Control\SecurityProviders\SCHANNEL\Protocols'
        $definitions = @(
            [pscustomobject]@{ Hive = 'SYSTEM'; SubKey = ($protocolBase + '\SSL 2.0\Client'); Name = 'Enabled'; Value = 0 },
            [pscustomobject]@{ Hive = 'SYSTEM'; SubKey = ($protocolBase + '\SSL 2.0\Client'); Name = 'DisabledByDefault'; Value = 1 },
            [pscustomobject]@{ Hive = 'SYSTEM'; SubKey = ($protocolBase + '\SSL 3.0\Client'); Name = 'Enabled'; Value = 0 },
            [pscustomobject]@{ Hive = 'SYSTEM'; SubKey = ($protocolBase + '\SSL 3.0\Client'); Name = 'DisabledByDefault'; Value = 1 },
            [pscustomobject]@{ Hive = 'SYSTEM'; SubKey = ($protocolBase + '\TLS 1.0\Client'); Name = 'Enabled'; Value = 0 },
            [pscustomobject]@{ Hive = 'SYSTEM'; SubKey = ($protocolBase + '\TLS 1.0\Client'); Name = 'DisabledByDefault'; Value = 1 },
            [pscustomobject]@{ Hive = 'SYSTEM'; SubKey = ($protocolBase + '\TLS 1.2\Client'); Name = 'Enabled'; Value = 1 },
            [pscustomobject]@{ Hive = 'SYSTEM'; SubKey = ($protocolBase + '\TLS 1.2\Client'); Name = 'DisabledByDefault'; Value = 0 },
            [pscustomobject]@{ Hive = 'SYSTEM'; SubKey = ($protocolBase + '\TLS 1.2\Server'); Name = 'Enabled'; Value = 1 },
            [pscustomobject]@{ Hive = 'SYSTEM'; SubKey = ($protocolBase + '\TLS 1.2\Server'); Name = 'DisabledByDefault'; Value = 0 },
            [pscustomobject]@{ Hive = 'SOFTWARE'; SubKey = $winHttp64; Name = 'DefaultSecureProtocols'; Value = 0x00000A80 },
            [pscustomobject]@{ Hive = 'SOFTWARE'; SubKey = $winHttp86; Name = 'DefaultSecureProtocols'; Value = 0x00000A80 },
            [pscustomobject]@{ Hive = 'SOFTWARE'; SubKey = $net64; Name = 'SchUseStrongCrypto'; Value = 1 },
            [pscustomobject]@{ Hive = 'SOFTWARE'; SubKey = $net86; Name = 'SchUseStrongCrypto'; Value = 1 }
        )

        foreach ($definition in $definitions) {
            $root = $softwareRoot
            if ($definition.Hive -eq 'SYSTEM') { $root = $systemRoot }
            $fullKey = $root + '\' + $definition.SubKey
            [uint32]$expected = [uint32]$definition.Value
            Set-OfflineRegistryValue -KeyPath $fullKey -Name $definition.Name -Type 'REG_DWORD' -Value $expected
            $actual = Get-OfflineRegistryDword -RegExe $RegExe -KeyPath $fullKey -Name $definition.Name
            if ([uint32]$actual -ne $expected) {
                throw ('Verificacion TLS fallida en {0}\{1}\{2}: esperado={3} (0x{3:X8}), leido={4} (0x{4:X8}).' -f $definition.Hive, $definition.SubKey, $definition.Name, $expected, [uint32]$actual)
            }
            $rows.Add([ordered]@{
                hive = [string]$definition.Hive
                key = [string]$definition.SubKey
                name = [string]$definition.Name
                type = 'REG_DWORD'
                value = [int64]$expected
                valueHex = ('0x{0:X8}' -f $expected)
                verified = $true
            })
            Write-Log ('TLS OK [{0}] {1}\{2} = {3} (0x{3:X8}) releido con reg query.' -f $definition.Hive, $definition.SubKey, $definition.Name, $expected) 'INFO'
        }
    }
    catch {
        $primaryError = $_
        Write-Log ('ERROR configurando TLS offline: ' + $_.Exception.Message) 'ERROR'
    }
    finally {
        $cleanupErrors = New-Object System.Collections.Generic.List[string]
        for ($index = $mountedKeys.Count - 1; $index -ge 0; $index--) {
            $key = $mountedKeys[$index]
            try { [void](Dismount-OfflineHive -MountKey $key -MaxAttempts 4) }
            catch { $cleanupErrors.Add($_.Exception.Message) }
        }
        foreach ($key in @($softwareKey, $systemKey)) {
            $fullName = 'HKLM\' + $key
            try {
                if (Test-OfflineRegistryKeyLoaded -RegExe $RegExe -KeyFullName $fullName) {
                    $cleanupErrors.Add('La colmena temporal ' + $fullName + ' sigue cargada tras el desmontaje.')
                }
            }
            catch {
                $cleanupErrors.Add('No se pudo verificar el desmontaje de ' + $fullName + ': ' + $_.Exception.Message)
            }
        }
        if ($cleanupErrors.Count -gt 0) {
            $cleanupMessage = 'Error al descargar o verificar colmenas offline: ' + (@($cleanupErrors.ToArray()) -join ' || ')
            Write-Log $cleanupMessage 'ERROR'
            if ($null -eq $primaryError) {
                $primaryError = New-Object System.Exception($cleanupMessage)
            }
            else {
                $primaryError = New-Object System.Exception(($primaryError.Exception.Message + ' || ' + $cleanupMessage))
            }
        }
        else {
            Write-Log ('Colmenas offline descargadas y verificadas sin claves temporales cargadas: HKLM\' + $softwareKey + ', HKLM\' + $systemKey + '.') 'INFO'
        }
    }
    if ($null -ne $primaryError) { throw $primaryError }
    return @($rows.ToArray())
}

function Write-UpdateStateAtomic {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][object]$Data
    )
    $parent = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $parent -PathType Container)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    $tempPath = $Path + '.tmp'
    $json = $Data | ConvertTo-Json -Depth 20
    if ($null -eq $json) { throw ('No se pudo serializar el estado a JSON: ' + $Path) }
    # Validar el JSON antes de reemplazar el estado existente.
    $null = $json | ConvertFrom-Json
    try {
        [System.IO.File]::WriteAllText($tempPath, $json + [Environment]::NewLine, (New-Object System.Text.UTF8Encoding($false)))
        Move-Item -LiteralPath $tempPath -Destination $Path -Force
    }
    finally {
        if (Test-Path -LiteralPath $tempPath) { Remove-Item -LiteralPath $tempPath -Force -ErrorAction SilentlyContinue }
    }
}

function Write-CapturedOutputCapped {
    param(
        [AllowEmptyCollection()][string[]]$Lines = @(),
        [int]$Head = 40,
        [int]$Tail = 80,
        [string]$Prefix = 'Simplix> '
    )
    $array = @($Lines)
    if ($array.Count -le ($Head + $Tail)) {
        foreach ($line in $array) { Write-Log ($Prefix + [string]$line) 'INFO' }
        return
    }
    for ($index = 0; $index -lt $Head; $index++) { Write-Log ($Prefix + [string]$array[$index]) 'INFO' }
    Write-Log ('Simplix> ... ' + ($array.Count - $Head - $Tail) + ' lineas intermedias omitidas en consola/log principal; la salida completa esta en el log lateral.') 'INFO'
    for ($index = $array.Count - $Tail; $index -lt $array.Count; $index++) { Write-Log ($Prefix + [string]$array[$index]) 'INFO' }
}

$revivalRoot = Get-RevivalRoot
$workRoot = Join-Path $revivalRoot 'work'
$statePath = Join-Path $workRoot 'build_state.json'
$updatesDir = Join-Path $revivalRoot 'sources\updates'
$hotfixDir = Join-Path $updatesDir 'hotfixes'
$mountInstall = Join-Path $workRoot 'mount_install'
$mountBoot1 = Join-Path $workRoot 'mount_boot1'
$mountBoot2 = Join-Path $workRoot 'mount_boot2'
$extractRoot = Join-Path $workRoot 'extract\updates'
$warnings = New-Object System.Collections.Generic.List[string]
$overallFailure = $null
$summary = $null

try {
    Assert-Administrator -Reason 'La FASE 2 usa DISM sobre imagenes offline y carga colmenas del registro; se requieren privilegios elevados.'

    $buildConfigPath = Join-Path $revivalRoot 'config\build.config.json'
    $blocklistPath = Join-Path $revivalRoot 'config\telemetry.blocklist.json'
    $buildConfig = Read-RevivalJson -Path $buildConfigPath
    $blocklistConfig = Read-RevivalJson -Path $blocklistPath
    $architecture = [string](Get-ObjectPropertyValue -Object $buildConfig -Name 'architecture' -Default '')
    if ($architecture -ne 'amd64') {
        throw ('config\build.config.json debe declarar architecture=amd64; se leyo: ' + $architecture + ' (' + $buildConfigPath + ')')
    }
    # Fuente de actualizaciones (updatesource-2026-12-18): 'microsoft-rollup' usa solo paquetes oficiales firmados de Microsoft
    # (rollup final publico KB4534310 + SSU KB4536952 en sources\updates\hotfixes) y no ejecuta Simplix; 'simplix' conserva el flujo original.
    $updateSource = ([string](Get-ObjectPropertyValue -Object $buildConfig -Name 'updateSource' -Default 'simplix')).ToLowerInvariant()
    $rollupMode = ($updateSource -eq 'microsoft-rollup')
    if ($rollupMode) {
        $SkipSimplix = [switch]$true
        Write-Log 'updateSource=microsoft-rollup: no se usa UpdatePack7R2; la fase se declara completa solo si KB4536952 y KB4534310 quedan integrados.' 'INFO'
    }
    $blockedMap = Read-UpdateBlocklist -Config $blocklistConfig -ConfigPath $blocklistPath
    Write-Log ('Proyecto: ' + [string](Get-ObjectPropertyValue -Object $buildConfig -Name 'projectName' -Default '') + ' ' + [string](Get-ObjectPropertyValue -Object $buildConfig -Name 'version' -Default '') + '; arquitectura=amd64.')
    Write-Log ('Blocklist de telemetria cargada: ' + $blockedMap.Count + ' KB(s): ' + (@($blockedMap.Keys | Sort-Object) -join ', '))

    if (-not (Test-Path -LiteralPath $statePath -PathType Leaf)) {
        throw ('No existe work\build_state.json (' + $statePath + '). Ejecute primero scripts\01_prepare_env.ps1.')
    }
    $state = Read-RevivalJson -Path $statePath
    $currentPhase = [string](Get-ObjectPropertyValue -Object $state -Name 'phase' -Default '')
    $completedRaw = Get-ObjectPropertyValue -Object $state -Name 'completedPhases' -Default $null
    $existingPhases = @()
    if ($null -ne $completedRaw) { $existingPhases = @($completedRaw | ForEach-Object { [string]$_ }) }
    if ($currentPhase -ne 'prepared') {
        throw ('work\build_state.json no esta en phase=prepared (phase actual: "' + $currentPhase + '"; ruta: ' + $statePath + '). Ejecute la Fase 1 sobre un entorno limpio antes de integrar actualizaciones.')
    }
    if (@($existingPhases | Where-Object { $_ -ieq 'prepare' }).Count -eq 0) {
        throw ('work\build_state.json no contiene "prepare" en completedPhases (ruta: ' + $statePath + '). No se modifico el estado.')
    }

    $mountSpecs = @(
        [pscustomobject]@{ Label = 'mount_boot1 (boot.wim indice 1)'; Path = $mountBoot1 },
        [pscustomobject]@{ Label = 'mount_boot2 (boot.wim indice 2)'; Path = $mountBoot2 },
        [pscustomobject]@{ Label = 'mount_install (install.wim indice 1)'; Path = $mountInstall }
    )
    foreach ($mountSpec in $mountSpecs) {
        if (-not (Test-Path -LiteralPath $mountSpec.Path -PathType Container)) {
            throw ('No existe el directorio de montaje poblado ' + $mountSpec.Label + ': ' + $mountSpec.Path)
        }
        if (@(Get-ChildItem -LiteralPath $mountSpec.Path -Force -ErrorAction Stop).Count -eq 0) {
            throw ('El directorio de montaje esta vacio: ' + $mountSpec.Label + ' (' + $mountSpec.Path + '). Ejecute primero la Fase 1.')
        }
    }
    $softwareHivePath = Join-Path $mountInstall 'Windows\System32\config\SOFTWARE'
    $systemHivePath = Join-Path $mountInstall 'Windows\System32\config\SYSTEM'
    if (-not (Test-Path -LiteralPath $softwareHivePath -PathType Leaf)) {
        throw ('El montaje de install.wim no contiene la colmena SOFTWARE esperada: ' + $softwareHivePath)
    }
    if (-not (Test-Path -LiteralPath $systemHivePath -PathType Leaf)) {
        throw ('El montaje de install.wim no contiene la colmena SYSTEM esperada: ' + $systemHivePath)
    }
    Write-Log ('Montajes poblados verificados: ' + $mountBoot1 + ', ' + $mountBoot2 + ', ' + $mountInstall)

    $dismExe = Get-DismExecutable
    if ([string]::IsNullOrWhiteSpace($dismExe)) {
        throw 'No se encontro dism.exe ni en las rutas configuradas ni en System32.'
    }
    $regExe = Get-WindowsRegExecutable
    if (-not (Test-Path -LiteralPath $regExe -PathType Leaf)) {
        throw ('No se encontro reg.exe: ' + $regExe)
    }
    $expandExe = Resolve-ExpandExecutable
    $sevenZipExe = Resolve-SevenZipExecutable -Config $buildConfig
    Write-Log ('Herramientas: DISM=' + $dismExe + '; expand=' + $(if ($expandExe) { $expandExe } else { '(no disponible)' }) + '; 7z=' + $(if ($sevenZipExe) { $sevenZipExe } else { '(no disponible)' }) + '; reg=' + $regExe)

    $statePaths = Get-ObjectPropertyValue -Object $state -Name 'paths' -Default $null
    $installWim = [string](Get-ObjectPropertyValue -Object $statePaths -Name 'installWim' -Default '')
    if ([string]::IsNullOrWhiteSpace($installWim)) {
        $installWim = Join-Path $workRoot 'iso_extracted\sources\install.wim'
    }
    elseif (-not [System.IO.Path]::IsPathRooted($installWim)) {
        $installWim = Join-Path $revivalRoot $installWim
    }
    $installWim = [System.IO.Path]::GetFullPath($installWim)
    if (-not (Test-Path -LiteralPath $installWim -PathType Leaf)) {
        throw ('No existe install.wim para Simplix: ' + $installWim + '. Ruta esperada por defecto: ' + (Join-Path $workRoot 'iso_extracted\sources\install.wim'))
    }

    # ------------------------------------------------------------------
    # Preflight de fuentes y variantes antes de tocar cualquier imagen.
    # ------------------------------------------------------------------
    $sourceFiles = @()
    if (Test-Path -LiteralPath $updatesDir -PathType Container) {
        $sourceFiles = @(Get-ChildItem -LiteralPath $updatesDir -Recurse -Force -File -ErrorAction Stop)
    }
    $candidatesByKb = @{}
    foreach ($file in $sourceFiles) {
        $extension = $file.Extension.ToLowerInvariant()
        if ($extension -ne '.msu' -and $extension -ne '.cab') { continue }
        $kbFromName = Get-KbFromUpdateFileName -Name $file.Name
        if (-not $kbFromName) {
            Write-Log ('Archivo .msu/.cab sin KB reconocible en el nombre; no participa en requisitos base: ' + $file.FullName) 'WARN'
            continue
        }
        if (-not $candidatesByKb.ContainsKey($kbFromName)) {
            $candidatesByKb[$kbFromName] = New-Object System.Collections.Generic.List[object]
        }
        $candidatesByKb[$kbFromName].Add($file)
    }

    $baseKbOrder = @(
        [pscustomobject]@{ Kb = 'KB4490628'; Role = 'SSU (prerrequisito SHA-2 y drivers)'; Targets = 'boot.wim:1, boot.wim:2 e install.wim:1' },
        [pscustomobject]@{ Kb = 'KB4474419'; Role = 'SHA-2 Code Signing'; Targets = 'boot.wim:1, boot.wim:2 e install.wim:1' },
        [pscustomobject]@{ Kb = 'KB2999226'; Role = 'Universal CRT (UCRT)'; Targets = 'install.wim:1' },
        [pscustomobject]@{ Kb = 'KB3140245'; Role = 'TLS 1.1/1.2 WinHTTP'; Targets = 'install.wim:1' }
    )
    $selectedBase = @{}
    $preflightProblems = New-Object System.Collections.Generic.List[string]
    foreach ($spec in $baseKbOrder) {
        $kb = [string]$spec.Kb
        if ($blockedMap.ContainsKey($kb)) {
            $preflightProblems.Add(($kb + ' (' + $spec.Role + '): contradiccion de configuracion; el KB base figura en config\telemetry.blocklist.json.'))
            continue
        }
        $files = @()
        if ($candidatesByKb.ContainsKey($kb)) { $files = @($candidatesByKb[$kb].ToArray()) }
        if ($files.Count -eq 0) {
            $preflightProblems.Add(('{0} ({1}; requerido en {2}): no se encontro ningun .msu ni .cab con ese KB. Ruta esperada: {3}\**\Windows6.1-{0}-*.msu|.cab (se admite cualquier subcarpeta).' -f $kb, $spec.Role, $spec.Targets, $updatesDir))
            continue
        }
        try {
            $variant = Select-UpdatePackageVariant -Kb $kb -Candidates $files -RootFull $revivalRoot
        }
        catch {
            $preflightProblems.Add(('{0} ({1}): {2} Busqueda recursiva en: {3}' -f $kb, $spec.Role, $_.Exception.Message, $updatesDir))
            continue
        }
        $selectedBase[$kb] = [pscustomobject]@{
            Variant = $variant
            Role = [string]$spec.Role
            Sha256 = (Get-RevivalFileHash -Path $variant.File.FullName -Algorithm SHA256)
            Origin = (Get-UpdateOriginFromName -Name $variant.File.Name -Extension $variant.Extension)
        }
    }

    $simplixCandidate = Select-SimplixPackage -UpdatesDirectory $updatesDir
    if (-not $SkipSimplix -and $null -eq $simplixCandidate) {
        $preflightProblems.Add(('UpdatePack7R2 (paquete acumulado final Simplix para install.wim indice 1): no se encontro UpdatePack7R2*.exe. Ruta esperada: {0}\**\UpdatePack7R2*.exe. Sin UpdatePack7R2 la imagen no puede declararse parcheada de fabrica; use -SkipSimplix solo para pruebas/desarrollo.' -f $updatesDir))
    }
    if ($preflightProblems.Count -gt 0) {
        $problemText = (@($preflightProblems.ToArray() | ForEach-Object { '  - ' + $_ }) -join [Environment]::NewLine)
        $message = "No se puede continuar la FASE 2: faltan insumos obligatorios o hay variantes no validas. No se modifico ninguna imagen ni work\build_state.json.`n" + $problemText
        Write-Log $message 'ERROR'
        throw $message
    }

    $needsMsuExtraction = $false
    foreach ($entry in $selectedBase.Values) {
        if ($entry.Variant.Extension -eq '.msu') { $needsMsuExtraction = $true }
    }
    if ($needsMsuExtraction -and [string]::IsNullOrWhiteSpace($expandExe) -and [string]::IsNullOrWhiteSpace($sevenZipExe)) {
        throw 'Hay paquetes .msu seleccionados pero no se encontro expand.exe ni 7z.exe como fallback para extraerlos.'
    }

    $packageRecords = New-Object System.Collections.Generic.List[object]
    $packageIndex = @{}
    foreach ($spec in $baseKbOrder) {
        $entry = $selectedBase[[string]$spec.Kb]
        $variant = $entry.Variant
        if (-not [string]::IsNullOrWhiteSpace([string]$variant.Warning)) {
            $warnings.Add([string]$variant.Warning)
            Write-Log ([string]$variant.Warning) 'WARN'
        }
        $selection = [ordered]@{
            relativePath = [string]$variant.RelativePath
            signatureStatus = [string]$variant.SignatureStatus
            signerSubject = [string]$variant.SignerSubject
            signedByMicrosoft = [bool]$variant.SignedByMicrosoft
            selectionReason = [string]$variant.SelectionReason
            candidatesEvaluated = [int]$variant.CandidatesEvaluated
            variantsCompatible = [int]$variant.VariantsCompatible
            signedMicrosoftCandidates = [int]$variant.SignedMicrosoftCandidates
        }
        $record = New-AppliedPackageRecord -Kb ([string]$spec.Kb) -SourceFile $variant.File.FullName -SourceRelativePath ([string]$variant.RelativePath) -Sha256 ([string]$entry.Sha256) -Role ([string]$entry.Role) -Origin ([string]$entry.Origin) -Selection $selection
        $packageRecords.Add($record)
        $packageIndex[[string]$spec.Kb] = $record
        Write-Log ('KB base elegido: {0} | archivo={1} | sha256={2} | origen(nombre)={3} | firma={4} | firmante={5} | motivo={6} | candidatos={7}' -f $spec.Kb, $variant.RelativePath, $entry.Sha256, $entry.Origin, $variant.SignatureStatus, $variant.SignerSubject, $variant.SelectionReason, $variant.CandidatesEvaluated) 'INFO'
    }
    if ($null -ne $simplixCandidate -and @($simplixCandidate.AllNames).Count -gt 1) {
        $warn = ('Se encontraron varias versiones de UpdatePack7R2 ({0}); se eligio la mas reciente por fecha/nombre: {1}' -f (@($simplixCandidate.AllNames) -join ', '), $simplixCandidate.File.Name)
        $warnings.Add($warn)
        Write-Log $warn 'WARN'
    }

    # ------------------------------------------------------------------
    # Inventarios iniciales (incluye inspeccion previa de blocklist).
    # ------------------------------------------------------------------
    $boot1Inventory = Get-DismPackageInventory -ImagePath $mountBoot1 -Label 'boot.wim:1'
    $boot2Inventory = Get-DismPackageInventory -ImagePath $mountBoot2 -Label 'boot.wim:2'
    $installInventory = Get-DismPackageInventory -ImagePath $mountInstall -Label 'install.wim:1 (inicial)'
    $boot1Kbs = Get-KbSetFromIdentities -Identities $boot1Inventory.Identities
    $boot2Kbs = Get-KbSetFromIdentities -Identities $boot2Inventory.Identities
    $installKbs = Get-KbSetFromIdentities -Identities $installInventory.Identities
    Write-Log ('Inventario inicial: boot.wim:1={0} paquetes; boot.wim:2={1}; install.wim:1={2}.' -f @($boot1Inventory.Identities).Count, @($boot2Inventory.Identities).Count, @($installInventory.Identities).Count)
    $initialBlockedMatches = @(Get-BlockedPackageMatches -Identities $installInventory.Identities -BlockedMap $blockedMap)
    if ($initialBlockedMatches.Count -gt 0) {
        Write-Log ('Inspeccion previa de blocklist en install.wim: se detectaron ' + $initialBlockedMatches.Count + ' paquete(s) bloqueado(s) preexistente(s); se retiraran en el paso 5.') 'WARN'
    }
    else {
        Write-Log 'Inspeccion previa de blocklist en install.wim: sin coincidencias bloqueadas iniciales.' 'INFO'
    }

    # ------------------------------------------------------------------
    # Paso 0 (langpack-2026-12-18): paquete de idioma oficial ANTES de las
    # actualizaciones, para que SSU/rollup/hotfixes instalen tambien sus
    # recursos en ese idioma. Solo Ultimate/Enterprise (licencia de Microsoft).
    # ------------------------------------------------------------------
    $languagePackInfo = $null
    $lpLang = [string](Get-ObjectPropertyValue -Object $buildConfig -Name 'languagePack' -Default '')
    if (-not [string]::IsNullOrWhiteSpace($lpLang)) {
        Write-Log ('PASO 0 - Paquete de idioma ' + $lpLang + ' en install.wim:1 (antes de las actualizaciones).') 'STEP'
        # Edicion: primero la que registro la Fase 1 (metadatos del WIM exportado); si falta, DISM /Get-CurrentEdition.
        $edition = [string](Get-ObjectPropertyValue -Object $state -Name 'editionId' -Default '')
        if ([string]::IsNullOrWhiteSpace($edition)) {
            $edRes = Invoke-DismSafe -Arguments @('/English', ('/Image:' + $mountInstall), '/Get-CurrentEdition') -MaxAttempts 2
            $edLine = @($edRes.Output | Where-Object { [string]$_ -match '(?i)current edition(\s+is)?\s*:' }) | Select-Object -First 1
            if ($edLine) { $edition = (([string]$edLine) -split ':', 2)[1].Trim() }
        }
        $edition = $edition.Trim()
        if (@('Ultimate', 'Enterprise', 'UltimateN', 'EnterpriseN') -notcontains $edition) {
            throw ('languagePack=' + $lpLang + ' solo esta licenciado por Microsoft para Windows 7 Ultimate/Enterprise; la imagen montada es "' + $edition + '". Cambie targetEdition/sourceIso o quite languagePack.')
        }
        $lpCab = Join-Path $revivalRoot ('sources\langpacks\' + $lpLang + '\lp.cab')
        if (-not (Test-Path -LiteralPath $lpCab -PathType Leaf)) { throw ('Falta el paquete de idioma: ' + $lpCab + ' (extraiga lp.cab del KB2483139 oficial).') }
        $lpSig = Get-AuthenticodeSignature -FilePath $lpCab
        if ($lpSig.Status -ne 'Valid' -or [string]$lpSig.SignerCertificate.Subject -notmatch 'Microsoft Corporation') { throw ('lp.cab no tiene firma valida de Microsoft: ' + $lpSig.Status) }
        $null = Invoke-AddOfflinePackage -ImagePath $mountInstall -ImageLabel 'install.wim:1' -CabPath $lpCab -Kb ('LP-' + $lpLang)
        $inputLocale = [string](Get-ObjectPropertyValue -Object $buildConfig -Name 'inputLocale' -Default '')
        $intlArgs = New-Object System.Collections.ArrayList
        [void]$intlArgs.Add([string[]]@('/English', ('/Image:' + $mountInstall), ('/Set-AllIntl:' + $lpLang)))
        if ($inputLocale) { [void]$intlArgs.Add([string[]]@('/English', ('/Image:' + $mountInstall), ('/Set-InputLocale:' + $inputLocale))) }
        foreach ($ia in $intlArgs) {
            $ir = Invoke-DismSafe -Arguments $ia -MaxAttempts 2
            if (-not $ir.Success) { throw ('DISM fallo al fijar el idioma (' + ($ia -join ' ') + '): codigo ' + $ir.ExitCode) }
        }
        # Unattend: el OOBE pasa a lpLang; WinPE (boot.wim, sin ese idioma) se queda como estaba.
        $unattendPath = Join-Path $workRoot 'autounattend.xml'
        $unattendPatched = $false
        if (Test-Path -LiteralPath $unattendPath -PathType Leaf) {
            $ux = New-Object System.Xml.XmlDocument
            $ux.PreserveWhitespace = $true
            $ux.Load($unattendPath)
            $uns = New-Object System.Xml.XmlNamespaceManager($ux.NameTable)
            $uns.AddNamespace('u', 'urn:schemas-microsoft-com:unattend')
            foreach ($tag in @('UILanguage', 'SystemLocale', 'UserLocale')) {
                foreach ($n in @($ux.SelectNodes("//u:settings[@pass='oobeSystem']/u:component[@name='Microsoft-Windows-International-Core']/u:$tag", $uns))) { $n.InnerText = $lpLang; $unattendPatched = $true }
            }
            $ux.Save($unattendPath)
        }
        $languagePackInfo = [ordered]@{ language = $lpLang; edition = $edition; cab = (Get-PathRelativeToRoot -RootFull $revivalRoot -FullPath $lpCab); sha256 = (Get-RevivalFileHash -Path $lpCab -Algorithm SHA256); allIntl = $lpLang; inputLocale = $inputLocale; unattendOobePatched = $unattendPatched; appliedAt = Get-RevivalUtcTimestamp }
        Write-Log ('Paquete de idioma ' + $lpLang + ' integrado en ' + $edition + '; idioma predeterminado ' + $lpLang + '; OOBE del unattend en ' + $lpLang + ' = ' + $unattendPatched + '.') 'OK'
    }

    # ------------------------------------------------------------------
    # Paso 1 y 2: prerrequisitos base en orden estricto.
    # ------------------------------------------------------------------
    Write-Log 'PASO 1-2 - Aplicando KB4490628 (SSU) y KB4474419 (SHA-2) en boot.wim:1 y boot.wim:2, y cadena base en install.wim:1.' 'STEP'
    $applyTargets = @(
        [pscustomobject]@{ Kb = 'KB4490628'; Label = 'boot.wim:1'; Mount = $mountBoot1; Installed = $boot1Kbs },
        [pscustomobject]@{ Kb = 'KB4474419'; Label = 'boot.wim:1'; Mount = $mountBoot1; Installed = $boot1Kbs },
        [pscustomobject]@{ Kb = 'KB4490628'; Label = 'boot.wim:2'; Mount = $mountBoot2; Installed = $boot2Kbs },
        [pscustomobject]@{ Kb = 'KB4474419'; Label = 'boot.wim:2'; Mount = $mountBoot2; Installed = $boot2Kbs },
        [pscustomobject]@{ Kb = 'KB4490628'; Label = 'install.wim:1'; Mount = $mountInstall; Installed = $installKbs },
        [pscustomobject]@{ Kb = 'KB4474419'; Label = 'install.wim:1'; Mount = $mountInstall; Installed = $installKbs },
        [pscustomobject]@{ Kb = 'KB2999226'; Label = 'install.wim:1'; Mount = $mountInstall; Installed = $installKbs },
        [pscustomobject]@{ Kb = 'KB3140245'; Label = 'install.wim:1'; Mount = $mountInstall; Installed = $installKbs }
    )
    $integratedKbs = New-Object System.Collections.Generic.List[string]
    $integratedKbSeen = @{}
    $cabCache = @{}

    foreach ($target in $applyTargets) {
        $kb = [string]$target.Kb
        $entry = $selectedBase[$kb]
        $variant = $entry.Variant
        $record = $packageIndex[$kb]
        if (-not $ForceReapply -and $target.Installed.ContainsKey($kb)) {
            Write-Log ('{0} ya esta presente en {1}; no se reaplica (evita duplicado).' -f $kb, $target.Label) 'INFO'
            if (-not $record.imagesAlreadyPresent.Contains([string]$target.Label)) { $record.imagesAlreadyPresent.Add([string]$target.Label) }
            if (-not $integratedKbSeen.ContainsKey($kb)) {
                $integratedKbs.Add($kb)
                $integratedKbSeen[$kb] = $true
            }
            continue
        }
        $prepared = Get-PreparedUpdateCab -Variant $variant -RootFull $revivalRoot -ExtractRoot $extractRoot -ExpandExe $expandExe -SevenZipExe $sevenZipExe -Cache $cabCache
        $record.cabRelativePath = [string]$prepared.CabRelativePath
        Write-Log ('Aplicando {0} -> {1} | fuente={2} | sha256={3} | cab={4}' -f $kb, $target.Label, $variant.RelativePath, $entry.Sha256, $prepared.CabRelativePath) 'INFO'
        $addResult = Invoke-AddOfflinePackage -ImagePath ([string]$target.Mount) -ImageLabel ([string]$target.Label) -CabPath ([string]$prepared.CabPath) -Kb $kb
        $record.imagesApplied.Add([string]$target.Label)
        $record.exitCodes.Add([int]$addResult.ExitCode)
        $target.Installed[$kb] = $true
        if (-not $integratedKbSeen.ContainsKey($kb)) {
            $integratedKbs.Add($kb)
            $integratedKbSeen[$kb] = $true
        }
    }

    # ------------------------------------------------------------------
    # Paso 3: Simplix UpdatePack7R2 offline sobre install.wim indice 1.
    # ------------------------------------------------------------------
    Write-Log 'PASO 3 - UpdatePack7R2 offline (paquete acumulado final) sobre install.wim indice 1.' 'STEP'
    $simplixInfo = [ordered]@{
        available = ($null -ne $simplixCandidate)
        skipped = [bool]$SkipSimplix
        executed = $false
        name = $null
        sourceFile = $null
        relativePath = $null
        version = $null
        sha256 = $null
        flags = @()
        exitCode = $null
        wimVerified = $false
        rawOutputLog = $null
        initialAttemptOutputLog = $null
        fallbackOutputLog = $null
        noEdgeFallbackUsed = $false
        noEdgeFallbackReason = $null
        finishedAt = $null
        note = $null
    }
    if ($null -ne $simplixCandidate) {
        $simplixInfo.name = [string]$simplixCandidate.File.Name
        $simplixInfo.sourceFile = [string]$simplixCandidate.File.FullName
        $simplixInfo.relativePath = Get-PathRelativeToRoot -RootFull $revivalRoot -FullPath $simplixCandidate.File.FullName
        $simplixInfo.version = [string]$simplixCandidate.Version
        $simplixInfo.sha256 = Get-RevivalFileHash -Path $simplixCandidate.File.FullName -Algorithm SHA256
        Write-Log ('UpdatePack7R2 detectado: ' + $simplixInfo.name + ' | version=' + $(if ($simplixInfo.version) { $simplixInfo.version } else { '(sin version)' }) + ' | sha256=' + $simplixInfo.sha256) 'INFO'
    }
    if ($rollupMode) {
        $simplixInfo.note = 'No usado por diseno: updateSource=microsoft-rollup (solo paquetes oficiales firmados de Microsoft).'
        $simplixInfo.finishedAt = Get-RevivalUtcTimestamp
        Write-Log 'UpdatePack7R2 no se ejecuta: updateSource=microsoft-rollup.' 'INFO'
    }
    elseif ($SkipSimplix) {
        $skipWarning = 'MODO PRUEBAS/DESARROLLO: -SkipSimplix activo. NO se ejecuto UpdatePack7R2; la imagen NO puede declararse parcheada de fabrica y state.updatesComplete sera false.'
        $warnings.Add($skipWarning)
        $simplixInfo.note = 'Omitido explicitamente con -SkipSimplix (solo pruebas/desarrollo).'
        $simplixInfo.finishedAt = Get-RevivalUtcTimestamp
        Write-Log $skipWarning 'WARN'
    }
    else {
        $simplixArgs = @(('/WimFile=' + $installWim), '/Index=1', '/Optimize', '/NoEdge')
        $simplixInfo.flags = @($simplixArgs)
        $noEdgeWarning = 'LIMITACION /NoEdge: se conserva en la invocacion porque lo exige el contrato maestro, pero no aparece en la documentacion oficial actual de Simplix; podria ser ignorado o no soportado por el binario/version real. Debe verificarse con el UpdatePack7R2 concreto si elimina Edge; no se afirma que lo haga.'
        $warnings.Add($noEdgeWarning)
        $simplixInfo.note = $noEdgeWarning
        Write-Log $noEdgeWarning 'WARN'
        $simplixValidation = Invoke-DismSafe -Arguments @('/English', '/Get-MountedWimInfo') -MaxAttempts 2
        if (-not $simplixValidation.Success) {
            $tail = (@($simplixValidation.Output | Select-Object -Last 8) -join [Environment]::NewLine)
            throw ('No se pudo confirmar el montaje de install.wim antes de UpdatePack7R2 (codigo ' + $simplixValidation.ExitCode + '). Salida: ' + $tail)
        }
        Write-Log ('Desmontando ' + $mountInstall + ' con /Commit antes de UpdatePack7R2 para guardar las KBs base y liberar install.wim...') 'INFO'
        $unmountBefore = Invoke-DismSafe -Arguments @('/English', '/Unmount-Image', ('/MountDir:' + $mountInstall), '/Commit') -MaxAttempts 2
        if (-not $unmountBefore.Success) {
            $uTail = (@($unmountBefore.Output | Select-Object -Last 10) -join [Environment]::NewLine)
            throw ('No se pudo desmontar con /Commit install.wim antes de UpdatePack7R2 (codigo ' + $unmountBefore.ExitCode + '). Salida: ' + $uTail)
        }
        $simplixInfo.unmountedBeforeSimplix = $true
        Write-Log ('Ejecutando UpdatePack7R2 (puede tardar): "' + $simplixCandidate.File.FullName + '" ' + ($simplixArgs -join ' ')) 'INFO'
        $simplixResult = Invoke-NativeCommand -FilePath $simplixCandidate.File.FullName -Arguments $simplixArgs
        $simplixLines = @($simplixResult.Output | ForEach-Object { [string]$_ })
        $baseLogFile = Get-RevivalLogFile
        $simplixRawLog = $null
        if (-not [string]::IsNullOrWhiteSpace($baseLogFile)) {
            $simplixRawLog = $baseLogFile -replace '\.log$', '_simplix_salida.log'
            try {
                $logDirectory = Split-Path -Parent $simplixRawLog
                if (-not (Test-Path -LiteralPath $logDirectory -PathType Container)) { New-Item -ItemType Directory -Path $logDirectory -Force | Out-Null }
                [System.IO.File]::WriteAllLines($simplixRawLog, [string[]]$simplixLines, (New-Object System.Text.UTF8Encoding($false)))
                $simplixInfo.rawOutputLog = $simplixRawLog
            }
            catch {
                Write-Log ('No se pudo escribir el log lateral de salida de Simplix: ' + $_.Exception.Message) 'WARN'
            }
        }
        Write-CapturedOutputCapped -Lines @($simplixLines) -Head 40 -Tail 80 -Prefix 'Simplix> '
        if ($simplixResult.ExitCode -ne 0 -and $simplixResult.ExitCode -ne 3010) {
            # El contrato exige /NoEdge, pero la documentacion oficial vigente no lo
            # lista y podria ser rechazado por la version real. Se intenta primero
            # exactamente el contrato; solo ante un fallo se hace UN reintento sin
            # /NoEdge y se registra de forma explicita como degradacion de bandera.
            $firstExit = [int]$simplixResult.ExitCode
            $firstTail = (@($simplixLines | Select-Object -Last 12) -join ' | ')
            Write-Log ('UpdatePack7R2 fallo con /NoEdge (codigo ' + $firstExit + '): ' + $firstTail) 'WARN'
            $fallbackArgs = @(('/WimFile=' + $installWim), '/Index=1', '/Optimize')
            Write-Log ('Reintentando UpdatePack7R2 una sola vez SIN /NoEdge por posible incompatibilidad de bandera: ' + ($fallbackArgs -join ' ')) 'WARN'
            $fallbackResult = Invoke-NativeCommand -FilePath $simplixCandidate.File.FullName -Arguments $fallbackArgs
            $fallbackLines = @($fallbackResult.Output | ForEach-Object { [string]$_ })
            if (-not [string]::IsNullOrWhiteSpace($baseLogFile)) {
                $fallbackRawLog = $baseLogFile -replace '\.log$', '_simplix_reintento_sin_noedge.log'
                try {
                    [System.IO.File]::WriteAllLines($fallbackRawLog, [string[]]$fallbackLines, (New-Object System.Text.UTF8Encoding($false)))
                    $simplixInfo.fallbackOutputLog = $fallbackRawLog
                }
                catch { Write-Log ('No se pudo escribir el log del reintento Simplix: ' + $_.Exception.Message) 'WARN' }
            }
            Write-CapturedOutputCapped -Lines @($fallbackLines) -Head 40 -Tail 80 -Prefix 'Simplix/retry> '
            if ($fallbackResult.ExitCode -eq 0 -or $fallbackResult.ExitCode -eq 3010) {
                $fallbackWarning = 'SIMPLIX SIN /NoEdge: el primer intento con /NoEdge fallo (codigo ' + $firstExit + '); el reintento con /WimFile= /Index=1 /Optimize termino con codigo ' + [int]$fallbackResult.ExitCode + '. El UpdatePack se aplico, pero la omision de Edge no esta garantizada por bandera: revise el resultado real y la blocklist. Se conserva evidencia de ambos intentos.'
                $warnings.Add($fallbackWarning)
                $simplixInfo.noEdgeFallbackUsed = $true
                $simplixInfo.noEdgeFallbackReason = ('Primer intento /NoEdge exit=' + $firstExit + '. ' + $firstTail)
                $simplixInfo.flags = @($fallbackArgs)
                $simplixInfo.note = $fallbackWarning
                $simplixInfo.initialAttemptOutputLog = $simplixInfo.rawOutputLog
                if ($simplixInfo.fallbackOutputLog) { $simplixInfo.rawOutputLog = $simplixInfo.fallbackOutputLog }
                Write-Log $fallbackWarning 'WARN'
                $simplixResult = $fallbackResult
                $simplixLines = $fallbackLines
            }
            else {
                $secondTail = (@($fallbackLines | Select-Object -Last 25) -join [Environment]::NewLine)
                $message = ('UpdatePack7R2 fallo con /NoEdge (codigo {0}) y tambien en el reintento sin /NoEdge (codigo {1}). Archivo: "{2}". Ultimas lineas del reintento: {3}' -f $firstExit, $fallbackResult.ExitCode, $simplixCandidate.File.FullName, $secondTail)
                Write-Log $message 'ERROR'
                throw $message
            }
        }
        if ($simplixResult.ExitCode -ne 0 -and $simplixResult.ExitCode -ne 3010) {
            $tail = (@($simplixLines | Select-Object -Last 25) -join [Environment]::NewLine)
            $rawHint = ''
            if ($simplixInfo.rawOutputLog) { $rawHint = ' Salida completa: ' + $simplixInfo.rawOutputLog + '.' }
            $message = ('UpdatePack7R2 fallo con codigo {0} (solo 0 y 3010 son benignos). Archivo: "{1}".{2} Ultimas lineas: {3}' -f $simplixResult.ExitCode, $simplixCandidate.File.FullName, $rawHint, $tail)
            Write-Log $message 'ERROR'
            throw $message
        }
        $simplixInfo.executed = $true
        $simplixInfo.exitCode = [int]$simplixResult.ExitCode
        if ($simplixResult.ExitCode -eq 3010) {
            Write-Log 'UpdatePack7R2 devolvio 3010 (reinicio pendiente); se considera codigo benigno permitido para la integracion offline.' 'WARN'
        }
        if (-not (Test-Path -LiteralPath $installWim -PathType Leaf)) {
            throw ('UpdatePack7R2 termino pero el WIM ya no existe en la ruta esperada: ' + $installWim)
        }
        if (-not (Test-Path -LiteralPath $mountInstall -PathType Container)) {
            New-Item -ItemType Directory -Path $mountInstall -Force | Out-Null
        }
        Write-Log ('Remontando install.wim:1 en ' + $mountInstall + ' tras UpdatePack7R2...') 'INFO'
        $remountAfter = Invoke-DismSafe -Arguments @('/English', '/Mount-Image', ('/ImageFile:' + $installWim), '/Index:1', ('/MountDir:' + $mountInstall)) -MaxAttempts 2
        if (-not $remountAfter.Success) {
            $rTail = (@($remountAfter.Output | Select-Object -Last 10) -join [Environment]::NewLine)
            throw ('UpdatePack7R2 finalizo, pero fallo el remontaje de install.wim:1 en ' + $mountInstall + ' (codigo ' + $remountAfter.ExitCode + '). Salida: ' + $rTail)
        }
        $simplixInfo.remountedAfterSimplix = $true
        $mountedAfter = Invoke-DismSafe -Arguments @('/English', '/Get-MountedWimInfo') -MaxAttempts 2
        if (-not $mountedAfter.Success) {
            $tail = (@($mountedAfter.Output | Select-Object -Last 8) -join [Environment]::NewLine)
            throw ('UpdatePack7R2 termino pero DISM /Get-MountedWimInfo fallo (codigo ' + $mountedAfter.ExitCode + '). Salida: ' + $tail)
        }
        $mountedText = (@($mountedAfter.Output | ForEach-Object { [string]$_ }) -join "`n")
        $mountStillListed = $mountedText.IndexOf($mountInstall, [System.StringComparison]::OrdinalIgnoreCase) -ge 0
        $wimStillListed = $mountedText.IndexOf($installWim, [System.StringComparison]::OrdinalIgnoreCase) -ge 0
        if (-not $mountStillListed -or -not $wimStillListed) {
            throw ('UpdatePack7R2 termino pero install.wim no aparece montado en el directorio esperado. WIM: ' + $installWim + '; montaje: ' + $mountInstall + '. Revise DISM /Get-MountedWimInfo antes de continuar.')
        }
        if (-not (Test-Path -LiteralPath $softwareHivePath -PathType Leaf) -or -not (Test-Path -LiteralPath $systemHivePath -PathType Leaf)) {
            throw ('UpdatePack7R2 termino pero el montaje de install.wim ya no contiene las colmenas SOFTWARE/SYSTEM esperadas: ' + $mountInstall)
        }
        $simplixInfo.wimVerified = $true
        $simplixInfo.finishedAt = Get-RevivalUtcTimestamp
        Write-Log ('UpdatePack7R2 finalizo con codigo ' + $simplixResult.ExitCode + '; install.wim fue desmontado con /Commit, parcheado y remontado limpiamente en ' + $mountInstall + ' (verificado).') 'OK'
    }

    # ------------------------------------------------------------------
    # Paso 4: hotfixes en orden natural de nombre.
    # ------------------------------------------------------------------
    Write-Log 'PASO 4 - Hotfixes historicos/comunitarios de sources\updates\hotfixes sobre install.wim:1.' 'STEP'
    $installInventory = Get-DismPackageInventory -ImagePath $mountInstall -Label 'install.wim:1 (tras Simplix)'
    $installKbs = Get-KbSetFromIdentities -Identities $installInventory.Identities
    $blockedSourcesOmitted = New-Object System.Collections.Generic.List[object]
    $hotfixFiles = @()
    if (Test-Path -LiteralPath $hotfixDir -PathType Container) {
        $hotfixRaw = @(Get-ChildItem -LiteralPath $hotfixDir -Recurse -Force -File -ErrorAction Stop |
            Where-Object { $_.Extension -ieq '.msu' -or $_.Extension -ieq '.cab' })
        $hotfixFiles = @($hotfixRaw | Sort-Object `
            @{ Expression = { Get-NaturalSortKey -Text ([string]$_.Name) } }, `
            @{ Expression = { (Get-PathRelativeToRoot -RootFull $revivalRoot -FullPath $_.FullName).ToLowerInvariant() } })
    }
    if ($hotfixFiles.Count -eq 0) {
        Write-Log ('No hay hotfixes .msu/.cab en ' + $hotfixDir + '; directorio vacio o ausente es valido.') 'INFO'
    }
    else {
        Write-Log ('Hotfixes encontrados (orden natural): ' + (@($hotfixFiles | ForEach-Object { $_.Name }) -join ', ')) 'INFO'
    }
    foreach ($file in $hotfixFiles) {
        $relative = Get-PathRelativeToRoot -RootFull $revivalRoot -FullPath $file.FullName
        $hotfixKb = Get-KbFromUpdateFileName -Name $file.Name
        $hotfixExt = $file.Extension.ToLowerInvariant()
        if ($hotfixKb -and $blockedMap.ContainsKey($hotfixKb)) {
            $reason = [string]$blockedMap[$hotfixKb]
            Write-Log ('Hotfix OMITIDO por blocklist: ' + $hotfixKb + ' (' + $relative + '). Motivo: ' + $reason) 'WARN'
            $blockedSourcesOmitted.Add([ordered]@{ file = $relative; kb = $hotfixKb; reason = $reason })
            continue
        }
        if (-not $hotfixKb) {
            Write-Log ('Hotfix sin KB reconocible en el nombre; se aplicara una vez y se registrara kb=null: ' + $relative) 'WARN'
        }
        if ($hotfixKb -and $packageIndex.ContainsKey($hotfixKb)) {
            Write-Log ($hotfixKb + ' ya fue procesado/aplicado en esta fase; se omite duplicado ' + $relative + '.') 'INFO'
            continue
        }
        if ($hotfixKb -and -not $ForceReapply -and $installKbs.ContainsKey($hotfixKb)) {
            Write-Log ($hotfixKb + ' ya esta instalado en install.wim (imagen base o Simplix); no se reaplica ' + $relative + '.') 'INFO'
            $variantAlready = [pscustomobject]@{ Kb = $hotfixKb; File = $file; RelativePath = $relative; Extension = $hotfixExt; SignatureStatus = 'NoComprobada'; SignerSubject = ''; SignedByMicrosoft = $false; VersionToken = 0; SelectionReason = 'ya-presente'; Warning = $null }
            $alreadySha = Get-RevivalFileHash -Path $file.FullName -Algorithm SHA256
            $alreadyOrigin = Get-UpdateOriginFromName -Name $file.Name -Extension $hotfixExt
            $alreadyRecord = New-AppliedPackageRecord -Kb $hotfixKb -SourceFile $file.FullName -SourceRelativePath $relative -Sha256 $alreadySha -Role 'Hotfix comunitario/historico (install.wim:1)' -Origin $alreadyOrigin -Selection $null
            $alreadyRecord.imagesAlreadyPresent.Add('install.wim:1')
            $packageRecords.Add($alreadyRecord)
            $packageIndex[$hotfixKb] = $alreadyRecord
            if (-not $integratedKbSeen.ContainsKey($hotfixKb)) {
                $integratedKbs.Add($hotfixKb)
                $integratedKbSeen[$hotfixKb] = $true
            }
            continue
        }

        $variant = [pscustomobject]@{ Kb = $hotfixKb; File = $file; RelativePath = $relative; Extension = $hotfixExt; SignatureStatus = 'NoComprobada'; SignerSubject = ''; SignedByMicrosoft = $false; VersionToken = 0; SelectionReason = 'hotfix-directo'; Warning = $null }
        $sha = Get-RevivalFileHash -Path $file.FullName -Algorithm SHA256
        $origin = Get-UpdateOriginFromName -Name $file.Name -Extension $hotfixExt
        $record = New-AppliedPackageRecord -Kb $hotfixKb -SourceFile $file.FullName -SourceRelativePath $relative -Sha256 $sha -Role 'Hotfix comunitario/historico (install.wim:1)' -Origin $origin -Selection $null
        $packageRecords.Add($record)
        if ($hotfixKb) { $packageIndex[$hotfixKb] = $record }
        $prepared = Get-PreparedUpdateCab -Variant $variant -RootFull $revivalRoot -ExtractRoot $extractRoot -ExpandExe $expandExe -SevenZipExe $sevenZipExe -Cache $cabCache
        $record.cabRelativePath = [string]$prepared.CabRelativePath
        $labelKb = $hotfixKb
        if (-not $labelKb) { $labelKb = '(sin KB)' }
        Write-Log ('Aplicando hotfix {0} -> install.wim:1 | fuente={1} | sha256={2} | cab={3}' -f $labelKb, $relative, $sha, $prepared.CabRelativePath) 'INFO'
        $addResult = Invoke-AddOfflinePackage -ImagePath $mountInstall -ImageLabel 'install.wim:1' -CabPath ([string]$prepared.CabPath) -Kb $labelKb
        $record.imagesApplied.Add('install.wim:1')
        $record.exitCodes.Add([int]$addResult.ExitCode)
        if ($hotfixKb) {
            $installKbs[$hotfixKb] = $true
            if (-not $integratedKbSeen.ContainsKey($hotfixKb)) {
                $integratedKbs.Add($hotfixKb)
                $integratedKbSeen[$hotfixKb] = $true
            }
        }
    }

    # ------------------------------------------------------------------
    # Paso 5: blocklist, inspeccion antes y despues con DISM texto.
    # ------------------------------------------------------------------
    Write-Log 'PASO 5 - Verificando y retirando paquetes de la blocklist de telemetria/GWX/EOS en install.wim:1.' 'STEP'
    $beforeRemovalInventory = Get-DismPackageInventory -ImagePath $mountInstall -Label 'install.wim:1 (antes de retirar blocklist)'
    $blockedMatches = @(Get-BlockedPackageMatches -Identities $beforeRemovalInventory.Identities -BlockedMap $blockedMap)
    Write-Log ('Blocklist (antes): ' + @($beforeRemovalInventory.Identities).Count + ' paquetes inspeccionados; coincidencias bloqueadas: ' + $blockedMatches.Count + '.') 'INFO'
    $removedBlockedPackages = New-Object System.Collections.Generic.List[object]
    foreach ($blockedMatch in $blockedMatches) {
        $identity = [string]$blockedMatch.PackageIdentity
        Write-Log ('Retirando paquete bloqueado ' + $blockedMatch.PrimaryKb + ': /Remove-Package /PackageName:' + $identity) 'WARN'
        $removeResult = Invoke-DismSafe -Arguments @('/English', '/Remove-Package', ('/Image:' + $mountInstall), ('/PackageName:' + $identity)) -MaxAttempts 2
        $removeOutputFailure = Test-DismOutputIndicatesFailure -Output @($removeResult.Output)
        if ((-not $removeResult.Success) -or $removeOutputFailure) {
            $tail = (@($removeResult.Output | Select-Object -Last 15) -join [Environment]::NewLine)
            $message = ('No se pudo retirar el paquete bloqueado {0} (identidad {1}) de install.wim: codigo {2}, intentos={3}. Salida: {4}' -f $blockedMatch.PrimaryKb, $identity, $removeResult.ExitCode, $removeResult.Attempts, $tail)
            Write-Log $message 'ERROR'
            throw $message
        }
        $removedBlockedPackages.Add([ordered]@{
            kb = [string]$blockedMatch.PrimaryKb
            matchedKbs = @($blockedMatch.MatchedKbs)
            packageIdentity = $identity
            removed = $true
            exitCode = [int]$removeResult.ExitCode
            removedAt = Get-RevivalUtcTimestamp
        })
        Write-Log ('Paquete bloqueado retirado: ' + $identity + ' (codigo ' + $removeResult.ExitCode + ').') 'OK'
    }
    $afterRemovalInventory = Get-DismPackageInventory -ImagePath $mountInstall -Label 'install.wim:1 (despues de retirar blocklist)'
    $remainingBlocked = @(Get-BlockedPackageMatches -Identities $afterRemovalInventory.Identities -BlockedMap $blockedMap)
    if ($remainingBlocked.Count -gt 0) {
        $remainingText = (@($remainingBlocked | ForEach-Object { $_.PrimaryKb + '=' + $_.PackageIdentity }) -join '; ')
        $message = ('La blocklist sigue presente en install.wim despues de /Remove-Package: ' + $remainingText)
        Write-Log $message 'ERROR'
        throw $message
    }
    Write-Log ('Blocklist (despues): ' + @($afterRemovalInventory.Identities).Count + ' paquetes inspeccionados; 0 coincidencias bloqueadas. Retirados en esta fase: ' + $removedBlockedPackages.Count + '.') 'OK'

    # ------------------------------------------------------------------
    # Paso 6: TLS 1.2 offline en SYSTEM y SOFTWARE.
    # ------------------------------------------------------------------
    Write-Log 'PASO 6 - Configurando TLS 1.2 y criptografia fuerte en las colmenas offline SYSTEM y SOFTWARE.' 'STEP'
    $tlsRows = @(Set-RevivalTlsOffline -MountInstall $mountInstall -RegExe $regExe)
    if ($tlsRows.Count -ne 14) {
        throw ('Verificacion TLS incompleta: se esperaban 14 valores REG_DWORD y se verificaron ' + $tlsRows.Count + '.')
    }
    Write-Log ('TLS offline configurado y releido con reg query: ' + $tlsRows.Count + ' valores REG_DWORD; todas las colmenas temporales quedaron descargadas.') 'OK'

    # ------------------------------------------------------------------
    # Verificacion final y estado atomico.
    # ------------------------------------------------------------------
    $finalInstallKbs = Get-KbSetFromIdentities -Identities $afterRemovalInventory.Identities
    $requiredInstallKbs = @('KB4490628', 'KB4474419', 'KB2999226', 'KB3140245')
    $missingInstallKbs = @($requiredInstallKbs | Where-Object { -not $finalInstallKbs.ContainsKey($_) })
    if ($missingInstallKbs.Count -gt 0) {
        throw ('Verificacion final: DISM /Get-Packages de install.wim:1 no lista los KBs base esperados: ' + ($missingInstallKbs -join ', ') + '. No se declara completada la fase; revise el log DISM.')
    }
    Write-Log ('Verificacion final DISM install.wim:1: presentes los KBs base ' + ($requiredInstallKbs -join ', ') + '.') 'OK'

    $updatesComplete = (-not [bool]$SkipSimplix)
    if ($rollupMode) {
        $rollupMissing = @(@('KB4536952', 'KB4534310') | Where-Object { -not $installKbs.ContainsKey($_) })
        $updatesComplete = ($rollupMissing.Count -eq 0)
        if ($updatesComplete) { Write-Log 'updateSource=microsoft-rollup: SSU KB4536952 y rollup final KB4534310 integrados; actualizaciones publicas completas (hasta enero 2020).' 'OK' }
        else {
            $rollupWarning = 'updateSource=microsoft-rollup pero faltan en install.wim: ' + ($rollupMissing -join ', ') + ' (coloquelos en sources\updates\hotfixes con prefijos 01_/02_). updatesComplete=false.'
            $warnings.Add($rollupWarning)
            Write-Log $rollupWarning 'WARN'
        }
    }
    $phaseList = New-Object System.Collections.Generic.List[string]
    $phaseSeen = @{}
    foreach ($phaseName in @($existingPhases)) {
        if (-not $phaseSeen.ContainsKey($phaseName)) { $phaseList.Add($phaseName); $phaseSeen[$phaseName] = $true }
    }
    if (-not $phaseSeen.ContainsKey('updates')) { $phaseList.Add('updates'); $phaseSeen['updates'] = $true }

    $allIntegratedKbs = New-Object System.Collections.Generic.List[string]
    $allIntegratedSeen = @{}
    $existingIntegrated = Get-ObjectPropertyValue -Object $state -Name 'integratedKbs' -Default $null
    if ($null -ne $existingIntegrated) {
        foreach ($existingKb in @($existingIntegrated)) {
            if ($null -eq $existingKb) { continue }
            $existingKbText = [string]$existingKb
            if (-not [string]::IsNullOrWhiteSpace($existingKbText) -and -not $allIntegratedSeen.ContainsKey($existingKbText)) {
                $allIntegratedKbs.Add($existingKbText)
                $allIntegratedSeen[$existingKbText] = $true
            }
        }
    }
    foreach ($integratedKb in @($integratedKbs.ToArray())) {
        if (-not $allIntegratedSeen.ContainsKey($integratedKb)) {
            $allIntegratedKbs.Add($integratedKb)
            $allIntegratedSeen[$integratedKb] = $true
        }
    }

    $stateWarnings = New-Object System.Collections.Generic.List[string]
    $existingWarnings = Get-ObjectPropertyValue -Object $state -Name 'warnings' -Default $null
    if ($null -ne $existingWarnings) {
        foreach ($existingWarning in @($existingWarnings)) {
            if ($null -eq $existingWarning) { continue }
            $text = [string]$existingWarning
            if (-not [string]::IsNullOrWhiteSpace($text) -and -not $stateWarnings.Contains($text)) { $stateWarnings.Add($text) }
        }
    }
    foreach ($warning in @($warnings.ToArray())) {
        if (-not [string]::IsNullOrWhiteSpace($warning) -and -not $stateWarnings.Contains($warning)) { $stateWarnings.Add($warning) }
    }

    $publicPackages = New-Object System.Collections.Generic.List[object]
    foreach ($record in @($packageRecords.ToArray())) { $publicPackages.Add((Convert-PackageRecordForState -Record $record)) }
    $publicPackagesArray = @($publicPackages.ToArray())
    $tlsArray = @($tlsRows | ForEach-Object { $_ })
    $removedArray = @($removedBlockedPackages.ToArray())
    $warningsArray = @($stateWarnings.ToArray())
    $integratedArray = @($allIntegratedKbs.ToArray())
    $completedArray = @($phaseList.ToArray())
    $simplixPublic = [pscustomobject]$simplixInfo

    Set-ObjectJsonProperty -Object $state -Name 'phase' -Value 'updates-integrated'
    Set-ObjectJsonProperty -Object $state -Name 'completedPhases' -Value $completedArray
    Set-ObjectJsonProperty -Object $state -Name 'integratedKbs' -Value $integratedArray
    Set-ObjectJsonProperty -Object $state -Name 'updatePackages' -Value $publicPackagesArray
    Set-ObjectJsonProperty -Object $state -Name 'removedBlockedPackages' -Value $removedArray
    Set-ObjectJsonProperty -Object $state -Name 'blockedSourcesOmitted' -Value @($blockedSourcesOmitted.ToArray())
    Set-ObjectJsonProperty -Object $state -Name 'tlsSettings' -Value $tlsArray
    Set-ObjectJsonProperty -Object $state -Name 'simplix' -Value $simplixPublic
    Set-ObjectJsonProperty -Object $state -Name 'warnings' -Value $warningsArray
    Set-ObjectJsonProperty -Object $state -Name 'updatesComplete' -Value ([bool]$updatesComplete)
    if ($null -ne $languagePackInfo) { Set-ObjectJsonProperty -Object $state -Name 'languagePack' -Value $languagePackInfo } # langpack-2026-12-18
    Set-ObjectJsonProperty -Object $state -Name 'updatesIntegratedAt' -Value (Get-RevivalUtcTimestamp)
    Set-ObjectJsonProperty -Object $state -Name 'updatesSummary' -Value ([ordered]@{
        complete = [bool]$updatesComplete
        skippedSimplix = [bool]$SkipSimplix
        forceReapply = [bool]$ForceReapply
        packagesRecorded = $publicPackagesArray.Count
        integratedKbs = $integratedArray.Count
        removedBlockedPackages = $removedArray.Count
        tlsSettingsVerified = $tlsArray.Count
        warnings = $warningsArray.Count
    })

    Write-UpdateStateAtomic -Path $statePath -Data $state
    Write-Log ('Estado actualizado atomicamente: ' + $statePath) 'OK'
    Write-Log ('KBs registrados en state.integratedKbs (' + $integratedArray.Count + '): ' + ($integratedArray -join ', ')) 'OK'
    Write-Log ('Paquetes registrados en state.updatePackages: ' + $publicPackagesArray.Count + '; removidos de blocklist: ' + $removedArray.Count + '; valores TLS verificados: ' + $tlsArray.Count + '.') 'INFO'
    if ($updatesComplete) {
        Write-Log 'FASE 2 completada: actualizaciones base, UpdatePack7R2, hotfixes, blocklist y TLS offline aplicados y verificados; imagenes permanecen montadas.' 'OK'
    }
    else {
        Write-Log 'FASE 2 finalizada en modo DEGRADADO por -SkipSimplix: NO se declara la imagen parcheada de fabrica (updatesComplete=false). Imagenes permanecen montadas.' 'WARN'
    }

    $summary = [pscustomobject]@{
        Success = $true
        Phase = 'updates-integrated'
        UpdatesComplete = [bool]$updatesComplete
        Degraded = (-not [bool]$updatesComplete)
        SkipSimplix = [bool]$SkipSimplix
        StatePath = $statePath
        IntegratedKbs = $integratedArray
        Packages = $publicPackagesArray
        RemovedBlockedPackages = $removedArray
        TlsSettings = $tlsArray
        Simplix = $simplixPublic
        Warnings = $warningsArray
    }
}
catch {
    $overallFailure = $_
    Write-Log ('ERROR en Fase 2: ' + $_.Exception.Message) 'ERROR'
}
finally {
    try { Dismount-AllOfflineHives }
    catch {
        Write-Log ('Error en limpieza final de colmenas propias: ' + $_.Exception.Message) 'ERROR'
        if ($null -eq $overallFailure) { $overallFailure = $_ }
    }
}

if ($null -ne $overallFailure) { throw $overallFailure }
return $summary
