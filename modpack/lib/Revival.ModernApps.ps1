#requires -Version 2.0
<#
.SYNOPSIS
    Catálogo de aplicaciones modernas y resolución de payloads del ModPack.
.DESCRIPTION
    Se carga después de Revival.Common.ps1. Proporciona lectura del catálogo
    config\compatible_apps.json, búsqueda recursiva de payloads por patrones
    flexibles, estado para la tienda y planes de descarga. No instala nada.
#>
param()

function ConvertTo-RevivalStringArray {
    param([object]$Value)
    $result = @()
    if ($null -eq $Value) { return @() }
    if ($Value -is [string]) {
        if (-not (Test-RevivalStringEmpty $Value)) { $result += [string]$Value }
        return $result
    }
    if ($Value -is [System.Collections.IEnumerable]) {
        foreach ($item in $Value) {
            if ($null -ne $item -and -not (Test-RevivalStringEmpty $item)) {
                $result += [string]$item
            }
        }
    }
    elseif ($null -ne $Value) {
        $text = [string]$Value
        if (-not (Test-RevivalStringEmpty $text)) { $result += $text }
    }
    return $result
}

function Get-RevivalCatalogPath {
    return (Join-Path (Get-RevivalRoot) 'config\compatible_apps.json')
}

function Get-RevivalPayloadRoot {
    return (Join-Path (Get-RevivalRoot) 'payloads\apps')
}

function Get-RevivalSdioRoot {
    return (Join-Path (Get-RevivalRoot) 'payloads\SDIO')
}

function Get-RevivalAppCatalog {
    param([string]$Path = '')
    if (Test-RevivalStringEmpty $Path) { $Path = Get-RevivalCatalogPath }
    $result = New-Object PSObject -Property @{
        Path = $Path
        Exists = $false
        Loaded = $false
        Error = ''
        Apps = @()
    }
    if (-not (Test-Path -LiteralPath $Path)) {
        $result.Error = 'No existe el catálogo de aplicaciones: ' + $Path
        return $result
    }
    $result.Exists = $true
    try {
        $raw = Read-RevivalJson -Path $Path
        $appsRaw = @(Get-RevivalJsonValue -InputObject $raw -Key 'apps' -Default @())
        $apps = @()
        foreach ($item in $appsRaw) {
            if ($null -eq $item) { continue }
            $id = [string](Get-RevivalJsonValue -InputObject $item -Key 'id' -Default '')
            if (Test-RevivalStringEmpty $id) { continue }
            $name = [string](Get-RevivalJsonValue -InputObject $item -Key 'name' -Default $id)
            $level = 0
            try { $level = [int](Get-RevivalJsonValue -InputObject $item -Key 'level' -Default 0) } catch { $level = 0 }
            $visibleRaw = Get-RevivalJsonValue -InputObject $item -Key 'visibleInStore' -Default $null
            $visible = $true
            if ($null -ne $visibleRaw) { $visible = [bool]$visibleRaw }
            $requiresRebootRaw = Get-RevivalJsonValue -InputObject $item -Key 'requiresReboot' -Default $false
            $requiresAdminRaw = Get-RevivalJsonValue -InputObject $item -Key 'requiresAdmin' -Default $true
            $patterns = @(ConvertTo-RevivalStringArray -Value (Get-RevivalJsonValue -InputObject $item -Key 'payloadPatterns' -Default @()))
            $packPatterns = @(ConvertTo-RevivalStringArray -Value (Get-RevivalJsonValue -InputObject $item -Key 'languagePackPatterns' -Default @()))
            $excludePatterns = @(ConvertTo-RevivalStringArray -Value (Get-RevivalJsonValue -InputObject $item -Key 'excludePatterns' -Default @()))
            $codes = @()
            $codesRaw = @(Get-RevivalJsonValue -InputObject $item -Key 'successExitCodes' -Default @())
            foreach ($c in $codesRaw) {
                try { $codes += [int]$c } catch { }
            }
            $app = New-Object PSObject -Property @{
                id = $id
                name = $name
                level = $level
                category = [string](Get-RevivalJsonValue -InputObject $item -Key 'category' -Default '')
                description = [string](Get-RevivalJsonValue -InputObject $item -Key 'description' -Default '')
                visibleInStore = $visible
                installerType = [string](Get-RevivalJsonValue -InputObject $item -Key 'installerType' -Default 'exe')
                silentArgs = [string](Get-RevivalJsonValue -InputObject $item -Key 'silentArgs' -Default '')
                languagePackArgs = [string](Get-RevivalJsonValue -InputObject $item -Key 'languagePackArgs' -Default '')
                payloadPatterns = @($patterns)
                languagePackPatterns = @($packPatterns)
                excludePatterns = @($excludePatterns)
                requiresReboot = [bool]$requiresRebootRaw
                requiresAdmin = [bool]$requiresAdminRaw
                alternativeGroup = [string](Get-RevivalJsonValue -InputObject $item -Key 'alternativeGroup' -Default '')
                optionalByConfig = [string](Get-RevivalJsonValue -InputObject $item -Key 'optionalByConfig' -Default '')
                downloadUrl = [string](Get-RevivalJsonValue -InputObject $item -Key 'downloadUrl' -Default '')
                sha256 = [string](Get-RevivalJsonValue -InputObject $item -Key 'sha256' -Default '')
                manualHint = [string](Get-RevivalJsonValue -InputObject $item -Key 'manualHint' -Default '')
                homepage = [string](Get-RevivalJsonValue -InputObject $item -Key 'homepage' -Default '')
                successExitCodes = @($codes)
                browserEngine = [string](Get-RevivalJsonValue -InputObject $item -Key 'browserEngine' -Default '')
                downloadFileName = [string](Get-RevivalJsonValue -InputObject $item -Key 'downloadFileName' -Default '')
                raw = $item
            }
            $apps += $app
        }
        $result.Apps = @($apps)
        $result.Loaded = $true
        return $result
    }
    catch {
        $result.Loaded = $false
        $result.Error = $_.Exception.Message
        return $result
    }
}

function Get-RevivalAppById {
    param(
        [Parameter(Mandatory = $true)][object]$Catalog,
        [Parameter(Mandatory = $true)][string]$AppId
    )
    foreach ($app in @($Catalog.Apps)) {
        if ([string]$app.id -ieq $AppId) { return $app }
    }
    return $null
}

function Find-RevivalPayloadFiles {
    param(
        [string]$SearchRoot = '',
        [string[]]$Patterns = @(),
        [string[]]$ExcludePatterns = @()
    )
    if (Test-RevivalStringEmpty $SearchRoot) { $SearchRoot = Get-RevivalPayloadRoot }
    if ($null -eq $Patterns -or $Patterns.Length -eq 0) { return @() }
    if (-not (Test-Path -LiteralPath $SearchRoot)) { return @() }
    $files = @()
    try {
        $files = @(Get-ChildItem -LiteralPath $SearchRoot -Recurse -Force -ErrorAction SilentlyContinue | Where-Object { -not $_.PSIsContainer })
    }
    catch { return @() }
    $candidates = @()
    $seen = @{}
    foreach ($file in $files) {
        $excluded = $false
        foreach ($ex in @($ExcludePatterns)) {
            if (-not (Test-RevivalStringEmpty $ex) -and ($file.Name -like $ex)) {
                $excluded = $true
                break
            }
        }
        if ($excluded) { continue }
        $patternIndex = -1
        for ($i = 0; $i -lt $Patterns.Length; $i++) {
            if (-not (Test-RevivalStringEmpty $Patterns[$i]) -and ($file.Name -like $Patterns[$i])) {
                $patternIndex = $i
                break
            }
        }
        if ($patternIndex -ge 0) {
            $key = $file.FullName.ToLowerInvariant()
            if (-not $seen.ContainsKey($key)) {
                $seen[$key] = $true
                $candidates += (New-Object PSObject -Property @{
                    Name = $file.Name
                    FullName = $file.FullName
                    Length = $file.Length
                    PatternIndex = $patternIndex
                    SearchRoot = $SearchRoot
                })
            }
        }
    }
    if ($candidates.Length -eq 0) { return @() }
    return @($candidates | Sort-Object -Property PatternIndex, Name)
}

function Get-RevivalAppPayloadFiles {
    param([Parameter(Mandatory = $true)][object]$App)
    return @(Find-RevivalPayloadFiles -SearchRoot (Get-RevivalPayloadRoot) -Patterns @($App.payloadPatterns) -ExcludePatterns @($App.excludePatterns))
}

function Get-RevivalAppLanguagePackFiles {
    param([Parameter(Mandatory = $true)][object]$App)
    if (@($App.languagePackPatterns).Length -eq 0) { return @() }
    return @(Find-RevivalPayloadFiles -SearchRoot (Get-RevivalPayloadRoot) -Patterns @($App.languagePackPatterns) -ExcludePatterns @($App.excludePatterns))
}

function Test-RevivalAppConfigEnabled {
    param(
        [Parameter(Mandatory = $true)][object]$App,
        [object]$Settings = $null
    )
    $option = [string]$App.optionalByConfig
    if (Test-RevivalStringEmpty $option) { return $true }
    if ($null -eq $Settings) { $Settings = Get-RevivalSettings }
    if ($Settings -is [System.Collections.IDictionary]) {
        if ($Settings.Contains($option)) { return ([bool]$Settings[$option]) }
        return $false
    }
    $prop = $Settings.PSObject.Properties[$option]
    if ($null -ne $prop) { return [bool]$prop.Value }
    return $false
}

function Get-RevivalAppDownloadPlan {
    param([Parameter(Mandatory = $true)][object]$App)
    $hasUrl = -not (Test-RevivalStringEmpty $App.downloadUrl)
    $https = $false
    if ($hasUrl) {
        try {
            $uri = [System.Uri]$App.downloadUrl
            $https = ($uri.Scheme -eq 'https')
        }
        catch { $https = $false }
    }
    $hasHash = Test-RevivalSha256Hex -Value $App.sha256
    if ($https -and $hasHash) {
        return (New-Object PSObject -Property @{
            CanDownload = $true
            Mode = 'verified'
            Message = 'Descarga HTTPS verificable disponible (SHA-256 informado en el catálogo).'
        })
    }
    if ($hasUrl) {
        return (New-Object PSObject -Property @{
            CanDownload = $false
            Mode = 'manual'
            Message = 'Hay enlace de descarga pero falta un SHA-256 válido; no se descarga automáticamente. Descárguelo manualmente y coloque el archivo en payloads\apps.'
        })
    }
    return (New-Object PSObject -Property @{
        CanDownload = $false
        Mode = 'none'
        Message = 'No hay payload local ni enlace de descarga en el catálogo.'
    })
}

function Get-RevivalAppUiStatus {
    <#
    .SYNOPSIS
        Estado legible de una app para la tienda y para el motor de instalación.
    #>
    param(
        [Parameter(Mandatory = $true)][object]$App,
        [object]$Settings = $null
    )
    if ($null -eq $Settings) { $Settings = Get-RevivalSettings }
    $enabled = Test-RevivalAppConfigEnabled -App $App -Settings $Settings
    $files = @(Get-RevivalAppPayloadFiles -App $App)
    $download = Get-RevivalAppDownloadPlan -App $App
    $state = 'absent'
    $text = ''
    $canInstall = $false
    $hint = ''
    if (-not $enabled) {
        $state = 'disabled'
        $opt = [string]$App.optionalByConfig
        if ($opt -eq 'enableExperimentalOneCoreApi') {
            $text = 'Omitida: rama experimental desactivada (enableExperimentalOneCoreApi=false).'
            $hint = 'Solo se instalará si el administrador cambia enableExperimentalOneCoreApi a true en config\build.config.json y existe un punto de restauración.'
        }
        else {
            $text = 'Omitida por configuración (' + $opt + ' desactivado).'
            $hint = 'Puede habilitarla en config\build.config.json antes de ejecutar el ModPack.'
        }
    }
    elseif ($files.Length -gt 0) {
        $state = 'present'
        $text = 'Payload presente (' + $files.Length + ' archivo(s)): ' + $files[0].Name
        $canInstall = $true
        $hint = 'Listo para instalar desde el payload local.'
    }
    elseif ($download.CanDownload) {
        $state = 'download-verified'
        $text = 'Sin payload local; descarga HTTPS con SHA-256 verificado disponible.'
        $canInstall = $true
        $hint = 'Al instalar se descargará el archivo y se comprobará su SHA-256 antes de ejecutarlo.'
    }
    elseif ($download.Mode -eq 'manual') {
        $state = 'download-manual'
        $text = 'Sin payload local; requiere descarga manual (el catálogo no tiene SHA-256 verificado).'
        $canInstall = $false
        $hint = 'Descargue el archivo manualmente desde el enlace del catálogo, verifique su procedencia y colóquelo en payloads\apps.'
    }
    else {
        $state = 'absent'
        $text = 'Sin payload incluido ni enlace de descarga.'
        $canInstall = $false
        $hint = 'No hay artefacto disponible; el ModPack no lo instalará ni inventará una descarga.'
    }
    if (-not (Test-RevivalStringEmpty $App.manualHint)) {
        if (-not (Test-RevivalStringEmpty $hint)) { $hint = $hint + ' ' + $App.manualHint } else { $hint = $App.manualHint }
    }
    return (New-Object PSObject -Property @{
        State = $state
        Text = $text
        Hint = $hint
        CanInstall = $canInstall
        Enabled = $enabled
        Files = @($files)
        Download = $download
    })
}

function Get-RevivalCatalogStats {
    param([Parameter(Mandatory = $true)][object]$Catalog)
    $total = 0
    $visible = 0
    foreach ($app in @($Catalog.Apps)) {
        $total++
        if ($app.visibleInStore) { $visible++ }
    }
    return (New-Object PSObject -Property @{
        Total = $total
        Visible = $visible
        Loaded = [bool]$Catalog.Loaded
        Error = [string]$Catalog.Error
    })
}
