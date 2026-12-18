#requires -Version 3.0
<#
.SYNOPSIS
    FASE 0: inventario reproducible de actualizaciones, drivers y fuentes del proyecto.
.DESCRIPTION
    Script de host (no requiere Administrador). Escanea sources\updates, sources\drivers,
    sources\uefi, sources\apps y sources\iso sin modificar los insumos. Genera:
      - patch_manifest.json
      - driver_catalog.json
      - app_inventory.json
      - source_inventory.json
      - summary.md
    Por defecto calcula SHA-256 de todos los archivos de parches, drivers, apps y UEFI.
    Los ISO solo se miden; use -HashIso para incorporar tambien su SHA-256.
    El origen Microsoft/Simplix/comunitario es una heuristica por nombre, no una
    validacion de firma ni de procedencia. Tampoco se afirma compatibilidad de hardware.

    -UpdateChecksumManifest anade o actualiza entradas en config\checksums.manifest.json
    para los archivos presentes en sources (nunca ISO), preservando pendingVerification.
    Sin este switch el manifiesto de checksums no se abre para escritura.
.PARAMETER RootDirectory
    Raiz del proyecto. Por defecto, la carpeta padre de scripts\.
.PARAMETER OutputDirectory
    Carpeta de salida. Por defecto: <RootDirectory>\work\catalog.
.PARAMETER UpdateChecksumManifest
    Actualiza atomicamente config\checksums.manifest.json con los hashes calculados.
.PARAMETER HashIso
    Calcula SHA-256 de los ISO. Por defecto solo registra su tamano.
.EXAMPLE
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\scripts\00_research_and_catalog.ps1
.EXAMPLE
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\scripts\00_research_and_catalog.ps1 -OutputDirectory .\work\catalog_selftest
#>
[CmdletBinding()]
param(
    [string]$RootDirectory = '',
    [string]$OutputDirectory = '',
    [switch]$UpdateChecksumManifest,
    [switch]$HashIso
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '00_common.ps1')

Initialize-RevivalLog -Name '00_research_catalog' | Out-Null
Write-SectionBanner 'FASE 0 - Catalogo de actualizaciones, drivers y fuentes'

function Get-CatalogRelativePath {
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

function Get-CatalogFiles {
    param([Parameter(Mandatory = $true)][string]$Directory)
    if (-not (Test-Path -LiteralPath $Directory -PathType Container)) { return @() }
    return @(Get-ChildItem -LiteralPath $Directory -Recurse -Force -File -ErrorAction Stop | Sort-Object -Property FullName)
}

function New-CatalogFileRecord {
    param(
        [Parameter(Mandatory = $true)][System.IO.FileInfo]$File,
        [Parameter(Mandatory = $true)][string]$RootFull,
        [switch]$NoHash
    )
    $sha256 = $null
    if (-not $NoHash) {
        $sha256 = Get-RevivalFileHash -Path $File.FullName -Algorithm SHA256
    }
    return [ordered]@{
        name = $File.Name
        relativePath = (Get-CatalogRelativePath -RootFull $RootFull -FullPath $File.FullName)
        extension = $File.Extension.ToLowerInvariant()
        bytes = [int64]$File.Length
        lastWriteTimeUtc = $File.LastWriteTimeUtc.ToString('yyyy-MM-ddTHH:mm:ssZ')
        sha256 = $sha256
        hashed = (-not $NoHash)
    }
}

function Get-CatalogKbFromName {
    param([Parameter(Mandatory = $true)][string]$Name)
    $match = [regex]::Match($Name, '(?i)(?<![A-Za-z0-9])KB[ _-]?(\d+)(?![A-Za-z0-9])')
    if (-not $match.Success) { return $null }
    $digits = $match.Groups[1].Value.TrimStart('0')
    if ([string]::IsNullOrEmpty($digits)) { $digits = '0' }
    return ('KB' + $digits)
}

function Get-CatalogOrigin {
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][string]$Extension
    )
    if ($Extension -ieq '.exe' -and $Name -match '^UpdatePack7R2.*\.exe$') { return 'Simplix' }
    if ($Name -match '^(?i)(Windows6\.1|Windows7|IE11-Windows6\.1|WindowsServer2008R2)(?:[-_.]|$)') { return 'Microsoft' }
    return 'comunitario'
}

function Get-CatalogBytesSum {
    param([AllowEmptyCollection()][object[]]$Files = @())
    [int64]$sum = 0
    foreach ($item in @($Files)) {
        if ($null -ne $item) { $sum += [int64]$item.bytes }
    }
    return $sum
}

function Write-CatalogTextAtomic {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Text
    )
    $parent = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $parent -PathType Container)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    $tmp = $Path + '.tmp'
    try {
        [System.IO.File]::WriteAllText($tmp, $Text, (New-Object System.Text.UTF8Encoding($false)))
        Move-Item -LiteralPath $tmp -Destination $Path -Force
    }
    finally {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
    }
}

function Write-CatalogJsonAtomic {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][object]$Data
    )
    $json = $Data | ConvertTo-Json -Depth 16
    if ($null -eq $json) { $json = 'null' }
    Write-CatalogTextAtomic -Path $Path -Text ($json + [Environment]::NewLine)
    return $Path
}

function Set-CatalogJsonProperty {
    param(
        [Parameter(Mandatory = $true)][object]$Object,
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][AllowNull()][object]$Value
    )
    $prop = $Object.PSObject.Properties[$Name]
    if ($null -ne $prop) { $Object.$Name = $Value }
    else { $Object | Add-Member -MemberType NoteProperty -Name $Name -Value $Value -Force }
}

function Update-CatalogChecksumManifest {
    param(
        [Parameter(Mandatory = $true)][string]$ManifestPath,
        [AllowEmptyCollection()][object[]]$Candidates = @(),
        [Parameter(Mandatory = $true)][string]$GeneratedAt
    )
    if (-not (Test-Path -LiteralPath $ManifestPath -PathType Leaf)) {
        throw ('No existe el manifiesto de checksums: ' + $ManifestPath)
    }
    $manifest = Read-RevivalJson -Path $ManifestPath
    $existing = @()
    $packagesProp = $manifest.PSObject.Properties['packages']
    if ($null -ne $packagesProp -and $null -ne $packagesProp.Value) { $existing = @($packagesProp.Value) }

    $byPath = @{}
    foreach ($candidate in @($Candidates)) {
        if ($null -eq $candidate) { continue }
        $key = ([string]$candidate.relativePath).Replace('/', '\').ToLowerInvariant()
        if (-not [string]::IsNullOrEmpty($key)) { $byPath[$key] = $candidate }
    }

    $updated = New-Object System.Collections.Generic.List[object]
    $seen = @{}
    foreach ($entry in $existing) {
        if ($null -eq $entry) { continue }
        $pathProp = $entry.PSObject.Properties['path']
        if ($null -eq $pathProp -or [string]::IsNullOrWhiteSpace([string]$pathProp.Value)) {
            $updated.Add($entry)
            continue
        }
        $key = ([string]$pathProp.Value).Replace('/', '\').ToLowerInvariant()
        if ($byPath.ContainsKey($key)) {
            Set-CatalogJsonProperty -Object $entry -Name 'sha256' -Value ([string]$byPath[$key].sha256)
        }
        $updated.Add($entry)
        $seen[$key] = $true
    }

    $orderedCandidates = @($Candidates | Where-Object { $null -ne $_ } | Sort-Object { ([string]$_.relativePath).ToLowerInvariant() })
    foreach ($candidate in $orderedCandidates) {
        $key = ([string]$candidate.relativePath).Replace('/', '\').ToLowerInvariant()
        if ($seen.ContainsKey($key)) { continue }
        $updated.Add([ordered]@{
            path = [string]$candidate.relativePath
            sha256 = [string]$candidate.sha256
            required = $false
            category = [string]$candidate.manifestCategory
            notes = [string]$candidate.manifestNotes
        })
        $seen[$key] = $true
    }

    Set-CatalogJsonProperty -Object $manifest -Name 'packages' -Value @($updated.ToArray())
    Set-CatalogJsonProperty -Object $manifest -Name 'generatedAt' -Value $GeneratedAt
    $json = $manifest | ConvertTo-Json -Depth 16
    Write-CatalogTextAtomic -Path $ManifestPath -Text ($json + [Environment]::NewLine)
}

$projectRoot = Split-Path -Parent $PSScriptRoot
if ([string]::IsNullOrWhiteSpace($RootDirectory)) {
    $RootDirectory = $projectRoot
}
elseif (-not [System.IO.Path]::IsPathRooted($RootDirectory)) {
    $RootDirectory = Join-Path $projectRoot $RootDirectory
}
$rootFull = [System.IO.Path]::GetFullPath($RootDirectory)

if ([string]::IsNullOrWhiteSpace($OutputDirectory)) {
    $OutputDirectory = Join-Path $rootFull 'work\catalog'
}
elseif (-not [System.IO.Path]::IsPathRooted($OutputDirectory)) {
    $OutputDirectory = Join-Path $rootFull $OutputDirectory
}
$outputFull = [System.IO.Path]::GetFullPath($OutputDirectory)

$driverCategoryNames = @('usb3', 'nvme', 'ahci', 'chromebook', 'lan', 'wifi', 'acpi', 'sdio_packs')
$generatedAt = Get-RevivalUtcTimestamp
$result = $null

try {
    if (-not (Test-Path -LiteralPath $rootFull -PathType Container)) {
        throw ('No existe el directorio raiz del proyecto: ' + $rootFull)
    }
    Ensure-RevivalDirectory -Path $outputFull | Out-Null

    Write-Log ('Raiz del proyecto: ' + $rootFull)
    Write-Log ('Directorio de salida: ' + $outputFull)

    # ------------------------------------------------------------------
    # 1. Actualizaciones
    # ------------------------------------------------------------------
    $updatesDir = Join-Path $rootFull 'sources\updates'
    $updatesExists = Test-Path -LiteralPath $updatesDir -PathType Container
    $updateFiles = New-Object System.Collections.Generic.List[object]
    foreach ($file in @(Get-CatalogFiles -Directory $updatesDir)) {
        $record = New-CatalogFileRecord -File $file -RootFull $rootFull
        $extension = [string]$record.extension
        $kb = $null
        if ($extension -ieq '.msu' -or $extension -ieq '.cab') {
            $kb = Get-CatalogKbFromName -Name $file.Name
        }
        $origin = Get-CatalogOrigin -Name $file.Name -Extension $extension
        $relativeLower = ([string]$record.relativePath).ToLowerInvariant()
        $isHotfix = $relativeLower.StartsWith('sources\updates\hotfixes\')
        $isCandidate = ($extension -ieq '.msu' -or $extension -ieq '.cab')
        $kind = 'otro'
        if ($origin -eq 'Simplix') { $kind = 'simplix' }
        elseif ($null -ne $kb) { $kind = 'kb' }
        $record['kb'] = $kb
        $record['origin'] = $origin
        $record['kind'] = $kind
        $record['isUpdatePackage'] = $isCandidate
        $record['isHotfix'] = $isHotfix
        $updateFiles.Add($record)
    }

    # updatesource-2026-12-18: con updateSource=microsoft-rollup Simplix no es obligatorio y lo son KB4536952 + KB4534310.
    $catalogUpdateSource = 'simplix'
    $catalogCfgPath = Join-Path $RootDirectory 'config\build.config.json'
    if (Test-Path -LiteralPath $catalogCfgPath -PathType Leaf) {
        try {
            $catalogCfg = (Get-Content -LiteralPath $catalogCfgPath -Raw -Encoding UTF8) | ConvertFrom-Json
            if ($catalogCfg.PSObject.Properties['updateSource'] -and $catalogCfg.updateSource) { $catalogUpdateSource = ([string]$catalogCfg.updateSource).ToLowerInvariant() }
        }
        catch { Write-Log ('No se pudo leer updateSource de build.config.json: ' + $_.Exception.Message) 'WARN' }
    }
    $rollupMode = ($catalogUpdateSource -eq 'microsoft-rollup')
    $requirementDefs = @(
        [ordered]@{ id = 'KB4536952'; type = 'kb'; required = $rollupMode; purpose = 'SSU enero 2020 previa al rollup final (sources\updates\hotfixes, prefijo 01_)' },
        [ordered]@{ id = 'KB4534310'; type = 'kb'; required = $rollupMode; purpose = 'Rollup mensual final publico de Windows 7 (enero 2020; sources\updates\hotfixes, prefijo 02_)' },
        [ordered]@{ id = 'KB4490628'; type = 'kb'; required = $true; purpose = 'SSU previa a SHA-2 y drivers; boot.wim indices 1 y 2 e install.wim' },
        [ordered]@{ id = 'KB4474419'; type = 'kb'; required = $true; purpose = 'Soporte SHA-2; boot.wim indices 1 y 2 e install.wim' },
        [ordered]@{ id = 'KB2999226'; type = 'kb'; required = $true; purpose = 'Universal CRT; install.wim' },
        [ordered]@{ id = 'KB3140245'; type = 'kb'; required = $true; purpose = 'TLS 1.1/1.2 en WinHTTP; install.wim' },
        [ordered]@{ id = 'KB3191566'; type = 'kb'; required = $true; purpose = 'Windows Management Framework 5.1; ecosistema posterior' },
        [ordered]@{ id = 'KB2990941'; type = 'kb'; required = $true; purpose = 'Soporte NVMe nativo; fase de drivers' },
        [ordered]@{ id = 'KB3087873'; type = 'kb'; required = $true; purpose = 'Soporte NVMe nativo; fase de drivers' },
        [ordered]@{ id = 'UpdatePack7R2'; type = 'simplix'; required = (-not $rollupMode); purpose = 'Paquete acumulado final Simplix; install.wim indice 1' },
        [ordered]@{ id = 'hotfixes'; type = 'hotfixGroup'; required = $false; purpose = 'Hotfixes historicos/comunitarios opcionales en sources\updates\hotfixes (MSU/CAB); un directorio vacio es valido' }
    )

    $requirements = New-Object System.Collections.Generic.List[object]
    $missingRequired = New-Object System.Collections.Generic.List[string]
    $missingOptional = New-Object System.Collections.Generic.List[string]
    foreach ($definition in $requirementDefs) {
        $id = [string]$definition.id
        $type = [string]$definition.type
        $matches = @()
        if ($type -eq 'kb') {
            $matches = @($updateFiles | Where-Object { $_.isUpdatePackage -and $_.kb -eq $id } | ForEach-Object { [string]$_.relativePath })
        }
        elseif ($type -eq 'simplix') {
            $matches = @($updateFiles | Where-Object { $_.extension -eq '.exe' -and $_.origin -eq 'Simplix' -and $_.name -match '^UpdatePack7R2.*\.exe$' } | ForEach-Object { [string]$_.relativePath })
        }
        elseif ($type -eq 'hotfixGroup') {
            $matches = @($updateFiles | Where-Object { $_.isHotfix -and $_.isUpdatePackage } | ForEach-Object { [string]$_.relativePath })
        }
        $present = ($matches.Count -gt 0)
        $status = 'missing'
        if ($present) { $status = 'present' }
        $isRequired = [bool]$definition.required
        if (-not $present) {
            if ($isRequired) { $missingRequired.Add($id) } else { $missingOptional.Add($id) }
        }
        $requirements.Add([ordered]@{
            id = $id
            name = $id
            type = $type
            required = $isRequired
            status = $status
            present = $present
            purpose = [string]$definition.purpose
            matches = @($matches)
        })
    }

    $uniqueKbs = @($updateFiles | Where-Object { $null -ne $_.kb } | ForEach-Object { [string]$_.kb } | Sort-Object -Unique)
    $updateSummary = [ordered]@{
        updatesDirectoryExists = $updatesExists
        totalFiles = $updateFiles.Count
        totalBytes = (Get-CatalogBytesSum -Files @($updateFiles.ToArray()))
        msuFiles = @($updateFiles | Where-Object { $_.extension -eq '.msu' }).Count
        cabFiles = @($updateFiles | Where-Object { $_.extension -eq '.cab' }).Count
        exeFiles = @($updateFiles | Where-Object { $_.extension -eq '.exe' }).Count
        otherFiles = @($updateFiles | Where-Object { $_.extension -ne '.msu' -and $_.extension -ne '.cab' -and $_.extension -ne '.exe' }).Count
        detectedKbFiles = @($updateFiles | Where-Object { $_.isUpdatePackage -and $null -ne $_.kb }).Count
        uniqueDetectedKbs = $uniqueKbs.Count
        hotfixFiles = @($updateFiles | Where-Object { $_.isHotfix -and $_.isUpdatePackage }).Count
        microsoftNamedFiles = @($updateFiles | Where-Object { $_.origin -eq 'Microsoft' }).Count
        simplixFiles = @($updateFiles | Where-Object { $_.origin -eq 'Simplix' }).Count
        communityFiles = @($updateFiles | Where-Object { $_.origin -eq 'comunitario' }).Count
        requiredPresent = @($requirements | Where-Object { $_.required -and $_.present }).Count
        requiredMissing = $missingRequired.Count
        optionalMissing = $missingOptional.Count
    }

    $patchManifest = [ordered]@{
        schemaVersion = 1
        generatedAt = $generatedAt
        rootDirectory = $rootFull
        sourcesDirectory = 'sources\updates'
        originDetection = 'heuristica-por-nombre; no valida firma Authenticode ni procedencia'
        files = @($updateFiles.ToArray())
        required = @($requirements.ToArray())
        missing = @($missingRequired.ToArray())
        missingRequired = @($missingRequired.ToArray())
        missingOptional = @($missingOptional.ToArray())
        summary = $updateSummary
        notes = @(
            'El origen Microsoft/Simplix/comunitario se infiere solo del nombre del archivo.',
            'Un KB solo cuenta como presente si el archivo es .msu o .cab; los README y otros archivos no satisfacen requisitos.',
            'El catalogo no descarga archivos, no elige variantes firmadas y no modifica sources\.'
        )
    }

    # ------------------------------------------------------------------
    # 2. Drivers por categoria
    # ------------------------------------------------------------------
    $categories = [ordered]@{}
    $driverWarnings = New-Object System.Collections.Generic.List[string]
    $totalDriverFiles = 0
    $totalDriverBytes = [int64]0
    $totalInf = 0
    $totalSys = 0
    $totalCat = 0
    $totalOther = 0

    foreach ($categoryName in $driverCategoryNames) {
        $categoryDir = Join-Path $rootFull ('sources\drivers\' + $categoryName)
        $categoryExists = Test-Path -LiteralPath $categoryDir -PathType Container
        $files = New-Object System.Collections.Generic.List[object]
        foreach ($file in @(Get-CatalogFiles -Directory $categoryDir)) {
            $record = New-CatalogFileRecord -File $file -RootFull $rootFull
            $extension = [string]$record.extension
            $kind = 'other'
            if ($extension -eq '.inf') { $kind = 'inf' }
            elseif ($extension -eq '.sys') { $kind = 'sys' }
            elseif ($extension -eq '.cat') { $kind = 'cat' }
            $record['kind'] = $kind
            if ($categoryName -eq 'chromebook') {
                $local = [string]$record.relativePath
                $prefix = 'sources\drivers\chromebook\'
                if ($local.StartsWith($prefix, [System.StringComparison]::OrdinalIgnoreCase)) {
                    $local = $local.Substring($prefix.Length)
                }
                $stagingArea = 'unclassified'
                if ($local -match '(?i)^boot(?:\\|$)') { $stagingArea = 'boot' }
                elseif ($local -match '(?i)^system(?:\\|$)') { $stagingArea = 'system' }
                $record['stagingArea'] = $stagingArea
            }
            $files.Add($record)
        }
        $fileArray = @($files.ToArray())
        $infFiles = @($fileArray | Where-Object { $_.kind -eq 'inf' })
        $sysFiles = @($fileArray | Where-Object { $_.kind -eq 'sys' })
        $catFiles = @($fileArray | Where-Object { $_.kind -eq 'cat' })
        $otherFiles = @($fileArray | Where-Object { $_.kind -eq 'other' })
        $bytes = Get-CatalogBytesSum -Files $fileArray

        $categoryRecord = [ordered]@{
            name = $categoryName
            relativePath = ('sources\drivers\' + $categoryName)
            exists = $categoryExists
            counts = [ordered]@{
                total = $fileArray.Count
                inf = $infFiles.Count
                sys = $sysFiles.Count
                cat = $catFiles.Count
                other = $otherFiles.Count
                bytes = $bytes
            }
            infFiles = @($infFiles | ForEach-Object { [string]$_.relativePath })
            sysFiles = @($sysFiles | ForEach-Object { [string]$_.relativePath })
            catFiles = @($catFiles | ForEach-Object { [string]$_.relativePath })
            files = $fileArray
        }

        if ($categoryName -eq 'chromebook') {
            $bootFiles = @($fileArray | Where-Object { $_.stagingArea -eq 'boot' })
            $systemFiles = @($fileArray | Where-Object { $_.stagingArea -eq 'system' })
            $unclassifiedFiles = @($fileArray | Where-Object { $_.stagingArea -eq 'unclassified' })
            $categoryRecord['staging'] = [ordered]@{
                boot = [ordered]@{
                    files = $bootFiles.Count
                    inf = @($bootFiles | Where-Object { $_.kind -eq 'inf' }).Count
                    bytes = (Get-CatalogBytesSum -Files $bootFiles)
                }
                system = [ordered]@{
                    files = $systemFiles.Count
                    inf = @($systemFiles | Where-Object { $_.kind -eq 'inf' }).Count
                    bytes = (Get-CatalogBytesSum -Files $systemFiles)
                }
                unclassified = [ordered]@{
                    files = $unclassifiedFiles.Count
                    inf = @($unclassifiedFiles | Where-Object { $_.kind -eq 'inf' }).Count
                    bytes = (Get-CatalogBytesSum -Files $unclassifiedFiles)
                }
            }
        }
        $categories[$categoryName] = $categoryRecord

        $totalDriverFiles += $fileArray.Count
        $totalDriverBytes += $bytes
        $totalInf += $infFiles.Count
        $totalSys += $sysFiles.Count
        $totalCat += $catFiles.Count
        $totalOther += $otherFiles.Count

        if ($infFiles.Count -gt 0) {
            $driverWarnings.Add(('Categoria {0}: contiene {1} INF. Solo se registra su existencia; no se valida firma, arquitectura ni compatibilidad de hardware.' -f $categoryName, $infFiles.Count))
        }
        if ($categoryName -eq 'chromebook' -and $infFiles.Count -gt 0) {
            $outsideCount = @($infFiles | Where-Object { $_.stagingArea -eq 'unclassified' }).Count
            $outsideText = ''
            if ($outsideCount -gt 0) {
                $outsideText = (' Hay {0} INF fuera de boot\ o system\; revise la convencion de staging.' -f $outsideCount)
            }
            $driverWarnings.Add(('Convencion staging Chromebook: se detectaron {0} INF; los drivers de arranque/almacenamiento deben revisarse en boot\ y el resto en system\. No se afirma compatibilidad ni firma.{1}' -f $infFiles.Count, $outsideText))
        }
    }

    $chromebookConvention = [ordered]@{
        boot = 'sources\drivers\chromebook\boot: conjunto manual para WinPE/Setup (almacenamiento eMMC/SDHCI, teclado/EC y entrada basica)'
        system = 'sources\drivers\chromebook\system: conjunto manual para la imagen instalada (touchpad I2C, audio, Wi-Fi y resto)'
        interpretation = 'Convencion documental de staging. Un archivo en boot\ o system\ solo se clasifica por su ruta; el catalogo no decide el staging real de la Fase 3 ni garantiza que un driver sea compatible o firmado.'
    }

    $driverCatalog = [ordered]@{
        schemaVersion = 1
        generatedAt = $generatedAt
        rootDirectory = $rootFull
        hashAlgorithm = 'SHA256'
        hashPolicy = 'SHA-256 completo de todos los archivos encontrados, incluidos INF/SYS/CAT.'
        categories = $categories
        chromebookStagingConvention = $chromebookConvention
        hardwareCompatibilityValidated = $false
        signatureValidated = $false
        warnings = @($driverWarnings.ToArray())
        summary = [ordered]@{
            totalFiles = $totalDriverFiles
            totalBytes = $totalDriverBytes
            infFiles = $totalInf
            sysFiles = $totalSys
            catFiles = $totalCat
            otherFiles = $totalOther
            categoriesWithInf = @($driverCategoryNames | Where-Object { $categoryName = $_; ($categories[$categoryName].counts.inf -gt 0) }).Count
        }
        notes = @(
            'La presencia de INF/SYS/CAT no demuestra compatibilidad de hardware, arquitectura x64 ni firma valida.',
            'La validacion de firma, arquitectura y compatibilidad corresponde a las fases de inyeccion y pruebas.',
            'Para Chromebook se documenta la convencion boot/system y se expone stagingArea por archivo; un INF fuera de esas carpetas queda como unclassified.'
        )
    }

    # ------------------------------------------------------------------
    # 3. Apps y UEFI
    # ------------------------------------------------------------------
    $appAreas = [ordered]@{}
    $allAppFiles = New-Object System.Collections.Generic.List[object]
    foreach ($areaName in @('apps', 'uefi')) {
        $areaDir = Join-Path $rootFull ('sources\' + $areaName)
        $areaExists = Test-Path -LiteralPath $areaDir -PathType Container
        $files = New-Object System.Collections.Generic.List[object]
        foreach ($file in @(Get-CatalogFiles -Directory $areaDir)) {
            $record = New-CatalogFileRecord -File $file -RootFull $rootFull
            $record['area'] = $areaName
            $files.Add($record)
            $allAppFiles.Add($record)
        }
        $fileArray = @($files.ToArray())
        $appAreas[$areaName] = [ordered]@{
            name = $areaName
            relativePath = ('sources\' + $areaName)
            exists = $areaExists
            fileCount = $fileArray.Count
            totalBytes = (Get-CatalogBytesSum -Files $fileArray)
            files = $fileArray
        }
    }
    $allAppArray = @($allAppFiles.ToArray())
    $appInventory = [ordered]@{
        schemaVersion = 1
        generatedAt = $generatedAt
        rootDirectory = $rootFull
        hashAlgorithm = 'SHA256'
        areas = $appAreas
        files = $allAppArray
        summary = [ordered]@{
            totalFiles = $allAppArray.Count
            totalBytes = (Get-CatalogBytesSum -Files $allAppArray)
            appsFiles = $appAreas['apps'].fileCount
            uefiFiles = $appAreas['uefi'].fileCount
        }
        notes = @('Solo se inventaria la presencia y el SHA-256 de los archivos; no se afirma compatibilidad, firma ni funcionamiento.')
    }

    # ------------------------------------------------------------------
    # 4. ISO
    # ------------------------------------------------------------------
    $isoDir = Join-Path $rootFull 'sources\iso'
    $isoDirExists = Test-Path -LiteralPath $isoDir -PathType Container
    $allIsoFiles = @(Get-CatalogFiles -Directory $isoDir)
    $rawIso = @($allIsoFiles | Where-Object { $_.Extension -ieq '.iso' })
    $isos = New-Object System.Collections.Generic.List[object]
    foreach ($file in $rawIso) {
        if ([bool]$HashIso) {
            $record = New-CatalogFileRecord -File $file -RootFull $rootFull
        }
        else {
            $record = New-CatalogFileRecord -File $file -RootFull $rootFull -NoHash
        }
        $isos.Add($record)
    }
    $isoArray = @($isos.ToArray())
    $sourceInventory = [ordered]@{
        schemaVersion = 1
        generatedAt = $generatedAt
        rootDirectory = $rootFull
        directory = 'sources\iso'
        hashIsoRequested = [bool]$HashIso
        architectureValidation = 'La arquitectura, edicion y build se validan con DISM /Get-WimInfo en la Fase 1; no se infieren del nombre del archivo.'
        hashPolicy = 'Por defecto solo se registra el tamano del ISO; use -HashIso para calcular SHA-256.'
        isos = $isoArray
        summary = [ordered]@{
            directoryExists = $isoDirExists
            isoCount = $isoArray.Count
            totalBytes = (Get-CatalogBytesSum -Files $isoArray)
            hashedCount = @($isoArray | Where-Object { $_.hashed }).Count
            ignoredNonIsoFiles = @($allIsoFiles | Where-Object { $_.Extension -ine '.iso' }).Count
        }
        notes = @(
            'No se modifica ni se valida oficialidad de la ISO en el catalogo.',
            'La validacion estricta de arquitectura x64 y edicion objetivo la realiza la Fase 1 con DISM.'
        )
    }

    # ------------------------------------------------------------------
    # 5. Escritura de manifiestos y resumen
    # ------------------------------------------------------------------
    $patchPath = Join-Path $outputFull 'patch_manifest.json'
    $driverPath = Join-Path $outputFull 'driver_catalog.json'
    $appPath = Join-Path $outputFull 'app_inventory.json'
    $sourcePath = Join-Path $outputFull 'source_inventory.json'
    $summaryPath = Join-Path $outputFull 'summary.md'

    Write-CatalogJsonAtomic -Path $patchPath -Data $patchManifest | Out-Null
    Write-CatalogJsonAtomic -Path $driverPath -Data $driverCatalog | Out-Null
    Write-CatalogJsonAtomic -Path $appPath -Data $appInventory | Out-Null
    Write-CatalogJsonAtomic -Path $sourcePath -Data $sourceInventory | Out-Null

    $manifestUpdated = $false
    if ([bool]$UpdateChecksumManifest) {
        $manifestCandidates = New-Object System.Collections.Generic.List[object]
        $baseNote = 'Hash calculado por 00_research_and_catalog.ps1; procedencia y firma no verificadas.'
        foreach ($item in @($updateFiles.ToArray())) {
            $manifestCandidates.Add([pscustomobject]@{
                relativePath = [string]$item.relativePath
                sha256 = [string]$item.sha256
                manifestCategory = 'updates'
                manifestNotes = $baseNote
            })
        }
        foreach ($categoryName in $driverCategoryNames) {
            foreach ($item in @($categories[$categoryName].files)) {
                $manifestCandidates.Add([pscustomobject]@{
                    relativePath = [string]$item.relativePath
                    sha256 = [string]$item.sha256
                    manifestCategory = ('driver:' + $categoryName)
                    manifestNotes = $baseNote
                })
            }
        }
        foreach ($item in $allAppArray) {
            $manifestCandidates.Add([pscustomobject]@{
                relativePath = [string]$item.relativePath
                sha256 = [string]$item.sha256
                manifestCategory = ('source:' + [string]$item.area)
                manifestNotes = $baseNote
            })
        }
        $manifestPath = Join-Path $rootFull 'config\checksums.manifest.json'
        Update-CatalogChecksumManifest -ManifestPath $manifestPath -Candidates @($manifestCandidates.ToArray()) -GeneratedAt $generatedAt
        $manifestUpdated = $true
        Write-Log ('Manifiesto de checksums actualizado atomicamente (sin ISO): ' + $manifestPath) 'OK'
    }

    $md = New-Object System.Collections.Generic.List[string]
    $md.Add('# Catalogo de insumos - Win7-x64-Revival-Builder')
    $md.Add('')
    $md.Add(('- Generado (UTC): `{0}`' -f $generatedAt))
    $md.Add(('- Raiz del proyecto: `{0}`' -f $rootFull))
    $md.Add(('- Directorio de salida: `{0}`' -f $outputFull))
    $md.Add('')
    $md.Add('## Resumen')
    $md.Add('')
    $md.Add(('- Actualizaciones: {0} archivo(s), {1} bytes; MSU: {2}, CAB: {3}, EXE: {4}, otros: {5}; KB unicos detectados: {6}; hotfixes MSU/CAB: {7}.' -f $updateSummary.totalFiles, $updateSummary.totalBytes, $updateSummary.msuFiles, $updateSummary.cabFiles, $updateSummary.exeFiles, $updateSummary.otherFiles, $updateSummary.uniqueDetectedKbs, $updateSummary.hotfixFiles))
    $md.Add(('- Drivers: {0} archivo(s), {1} bytes; INF: {2}, SYS: {3}, CAT: {4}, otros: {5}.' -f $totalDriverFiles, $totalDriverBytes, $totalInf, $totalSys, $totalCat, $totalOther))
    $md.Add(('- Apps: {0} archivo(s), {1} bytes. UEFI: {2} archivo(s), {3} bytes.' -f $appAreas['apps'].fileCount, $appAreas['apps'].totalBytes, $appAreas['uefi'].fileCount, $appAreas['uefi'].totalBytes))
    $md.Add(('- ISO: {0} archivo(s), {1} bytes; hashes calculados: {2} (use -HashIso para calcularlos).' -f $isoArray.Count, (Get-CatalogBytesSum -Files $isoArray), $sourceInventory.summary.hashedCount))
    $md.Add('')
    $md.Add('## Requisitos de parches')
    $md.Add('')
    $md.Add('| Requisito | Tipo | Obligatorio | Estado | Coincidencias |')
    $md.Add('| --- | --- | --- | --- | --- |')
    foreach ($req in $requirements) {
        $requiredText = 'no'
        if ($req.required) { $requiredText = 'si' }
        $matchText = '(ninguna)'
        if (@($req.matches).Count -gt 0) { $matchText = @($req.matches) -join ', ' }
        $md.Add(('| {0} | {1} | {2} | {3} | {4} |' -f $req.id, $req.type, $requiredText, $req.status, $matchText))
    }
    $md.Add('')
    if ($missingRequired.Count -gt 0) {
        $md.Add(('- Faltantes obligatorios: ' + ($missingRequired.ToArray() -join ', ')))
    }
    else {
        $md.Add('- Faltantes obligatorios: ninguno.')
    }
    if ($missingOptional.Count -gt 0) {
        $md.Add(('- Opcionales ausentes: ' + ($missingOptional.ToArray() -join ', ') + ' (el directorio de hotfixes vacio es valido).'))
    }
    else {
        $md.Add('- Opcionales ausentes: ninguno.')
    }
    $md.Add('')
    $md.Add('## Drivers por categoria')
    $md.Add('')
    $md.Add('| Categoria | Archivos | INF | SYS | CAT | Otros | Bytes |')
    $md.Add('| --- | ---: | ---: | ---: | ---: | ---: | ---: |')
    foreach ($categoryName in $driverCategoryNames) {
        $cat = $categories[$categoryName]
        $md.Add(('| {0} | {1} | {2} | {3} | {4} | {5} | {6} |' -f $categoryName, $cat.counts.total, $cat.counts.inf, $cat.counts.sys, $cat.counts.cat, $cat.counts.other, $cat.counts.bytes))
    }
    $md.Add('')
    $md.Add('## Convencion staging Chromebook')
    $md.Add('')
    $md.Add(('- `boot`: ' + $chromebookConvention.boot))
    $md.Add(('- `system`: ' + $chromebookConvention.system))
    $md.Add(('- Interpretacion: ' + $chromebookConvention.interpretation))
    $cbStaging = $categories['chromebook'].staging
    $md.Add(('- Archivos por area: boot={0} (INF={1}), system={2} (INF={3}), sin clasificar={4} (INF={5}).' -f $cbStaging.boot.files, $cbStaging.boot.inf, $cbStaging.system.files, $cbStaging.system.inf, $cbStaging.unclassified.files, $cbStaging.unclassified.inf))
    $md.Add('')
    $md.Add('## Advertencias')
    $md.Add('')
    if ($driverWarnings.Count -gt 0) {
        foreach ($warning in $driverWarnings) { $md.Add(('- ' + $warning)) }
    }
    else {
        $md.Add('- Sin advertencias de drivers.')
    }
    $md.Add('')
    $md.Add('## Notas y limitaciones')
    $md.Add('')
    $md.Add('- El origen Microsoft/Simplix/comunitario es una heuristica por nombre; no comprueba firma Authenticode ni procedencia oficial.')
    $md.Add('- Los hashes son SHA-256 calculados de los archivos locales; no se inventan valores ni se descargan insumos.')
    $md.Add('- Los archivos de sources no se modifican. La existencia de INF/SYS/CAT no demuestra compatibilidad de hardware ni firma.')
    $md.Add('- La arquitectura x64 de la ISO la determina DISM en la Fase 1, no el nombre del archivo.')
    $md.Add(('- Manifiesto de checksums: {0}.' -f $(if ($manifestUpdated) { 'actualizado en esta ejecucion' } else { 'no modificado (use -UpdateChecksumManifest para actualizarlo)' })))
    $md.Add('')
    $md.Add('## Artefactos')
    $md.Add('')
    $md.Add('- `patch_manifest.json`')
    $md.Add('- `driver_catalog.json`')
    $md.Add('- `app_inventory.json`')
    $md.Add('- `source_inventory.json`')
    $md.Add('- `summary.md`')
    Write-CatalogTextAtomic -Path $summaryPath -Text (($md.ToArray() -join [Environment]::NewLine) + [Environment]::NewLine)

    Write-Log ('Actualizaciones inventariadas: {0} archivo(s); KB unicos: {1}; hotfixes: {2}.' -f $updateSummary.totalFiles, $updateSummary.uniqueDetectedKbs, $updateSummary.hotfixFiles)
    Write-Log ('Drivers inventariados: {0} archivo(s), INF={1}, SYS={2}, CAT={3}.' -f $totalDriverFiles, $totalInf, $totalSys, $totalCat)
    Write-Log ('Apps/UEFI inventariados: {0} / {1} archivo(s). ISO inventariados: {2}.' -f $appAreas['apps'].fileCount, $appAreas['uefi'].fileCount, $isoArray.Count)
    if ($missingRequired.Count -gt 0) {
        Write-Log ('Faltantes obligatorios: ' + ($missingRequired.ToArray() -join ', ')) 'WARN'
    }
    else {
        Write-Log 'Todos los requisitos obligatorios de parches estan presentes.' 'OK'
    }
    if ($missingOptional.Count -gt 0) {
        Write-Log ('Opcionales ausentes: ' + ($missingOptional.ToArray() -join ', ')) 'INFO'
    }
    Write-Log ('Catalogo generado en: ' + $outputFull) 'OK'

    $outputs = @($patchPath, $driverPath, $appPath, $sourcePath, $summaryPath)
    $result = [pscustomobject]@{
        Success = $true
        RootDirectory = $rootFull
        OutputDirectory = $outputFull
        GeneratedAt = $generatedAt
        UpdateFiles = $updateSummary.totalFiles
        DriverFiles = $totalDriverFiles
        AppFiles = $appAreas['apps'].fileCount
        UefiFiles = $appAreas['uefi'].fileCount
        IsoFiles = $isoArray.Count
        MissingRequired = @($missingRequired.ToArray())
        MissingOptional = @($missingOptional.ToArray())
        ChecksumManifestUpdated = $manifestUpdated
        Outputs = $outputs
    }
}
catch {
    Write-Log ('ERROR en Fase 0 (catalogo): ' + $_.Exception.Message) 'ERROR'
    throw
}

return $result
