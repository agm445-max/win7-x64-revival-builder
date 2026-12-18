#requires -Version 3.0
<#
.SYNOPSIS
    FASE 1: valida el host y la ISO, detecta el idioma real del WIM y deja las imagenes montadas.
.DESCRIPTION
    - Comprueba elevacion, herramientas y espacio libre (minimo 30 GB).
    - Extrae la ISO a work\iso_extracted y rechaza ISO x86 o multiarquitectura.
    - Exporta unicamente la edicion objetivo, elimina ei.cfg y monta boot.wim (indices 1 y 2) e install.wim.
    - Detecta el idioma con DISM /Get-Intl y genera work\autounattend.xml.
    En caso de error descarta los montajes creados y ejecuta /Cleanup-Wim.
#>
[CmdletBinding()]
param(
    [string]$SourceIso = '',
    [string]$OscdimgPath = '',
    [switch]$SkipUnattend
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '00_common.ps1')

Initialize-RevivalLog -Name '01_prepare_env' | Out-Null
Write-SectionBanner 'FASE 1 - Preparacion del entorno, validacion x64 e idioma nativo'

function Write-JsonFile {
    param([string]$Path, [object]$Data)
    $parent = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
    $json = $Data | ConvertTo-Json -Depth 8
    [System.IO.File]::WriteAllText($Path, $json, (New-Object System.Text.UTF8Encoding($false)))
}

function Get-WimImageMetadata {
    param([Parameter(Mandatory = $true)][string]$WimFile)
    if (-not (Test-Path -LiteralPath $WimFile -PathType Leaf)) { throw ('No existe la imagen: ' + $WimFile) }
    $res = Invoke-DismSafe -Arguments @('/English', '/Get-WimInfo', ('/WimFile:' + $WimFile)) -MaxAttempts 2
    Assert-NativeSuccess -Result $res -Context ('Leer metadatos WIM ' + $WimFile)
    $images = New-Object System.Collections.Generic.List[object]
    $current = $null
    foreach ($line in $res.Output) {
        if ($line -match '^\s*(Index|\u00cdndice|Indice)\s*:\s*(\d+)\s*$') {
            if ($null -ne $current) { $images.Add($current) }
            $current = [ordered]@{ index = [int]$Matches[2]; name = ''; architecture = ''; version = ''; build = ''; editionId = ''; defaultLanguage = ''; raw = @() }
            continue
        }
        if ($null -eq $current) { continue }
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        if ($line -match '^\s*(Name|Nombre|Nome)\s*:\s*(.+?)\s*$') { $current.name = $Matches[2]; $current.raw += $line; continue }
        if ($line -match '^\s*(Architecture|Arquitectura)\s*:\s*(.+?)\s*$') { $current.architecture = $Matches[2]; $current.raw += $line; continue }
        if ($line -match '^\s*(Version|Versi.n)\s*:\s*([0-9.]+)\s*$') { $current.version = $Matches[2]; $current.raw += $line; continue }
        if ($line -match '^\s*(ServicePack Build|Service Pack Build|Compilaci.n del Service Pack|Build|Vers.o do Service Pack)\s*:\s*(\d+)\s*$') { $current.build = $Matches[2]; $current.raw += $line; continue }
        if ($line -match '^\s*(Edition ID|Edition|Id. de edici.n|ID da edi..o)\s*:\s*(.+?)\s*$') { $current.editionId = $Matches[2]; $current.raw += $line; continue }
        if ($line -match '^\s*(Default Language|Idioma predeterminado|Idioma padr.o|Langue par d.faut)\s*:\s*(.+?)\s*$') { $current.defaultLanguage = $Matches[2]; $current.raw += $line; continue }
    }
    if ($null -ne $current) { $images.Add($current) }
    $outImages = @()
    foreach ($img in $images) {
        # DISM /Get-WimInfo sin /Index solo lista Index/Name/Description/Size; consultar por indice para arquitectura/version reales.
        $idxRes = Invoke-DismSafe -Arguments @('/English', '/Get-WimInfo', ('/WimFile:' + $WimFile), ('/Index:' + $img.index)) -MaxAttempts 2
        if ($idxRes.ExitCode -eq 0) {
            $inLanguages = $false
            foreach ($line in $idxRes.Output) {
                if ([string]::IsNullOrWhiteSpace($line)) { $inLanguages = $false; continue }
                $img.raw += $line
                if ($line -match '^\s*(Name|Nombre|Nome)\s*:\s*(.+?)\s*$') { if ($Matches[2]) { $img.name = $Matches[2] }; $inLanguages = $false; continue }
                if ($line -match '^\s*(Architecture|Arquitectura)\s*:\s*(.+?)\s*$') { $img.architecture = $Matches[2]; $inLanguages = $false; continue }
                if ($line -match '^\s*(Version|Versi.n)\s*:\s*([0-9.]+)\s*$') { $img.version = $Matches[2]; $inLanguages = $false; continue }
                if ($line -match '^\s*(ServicePack Build|Service Pack Build|Compilaci.n del Service Pack|Build|Vers.o do Service Pack)\s*:\s*(\d+)\s*$') { $img.build = $Matches[2]; $inLanguages = $false; continue }
                if ($line -match '^\s*(Edition ID|Edition|Id. de edici.n|ID da edi..o)\s*:\s*(.+?)\s*$') { $img.editionId = $Matches[2]; $inLanguages = $false; continue }
                if ($line -match '^\s*(Default Language|Idioma predeterminado|Idioma padr.o|Langue par d.faut)\s*:\s*(.+?)\s*$') { $img.defaultLanguage = $Matches[2]; $inLanguages = $false; continue }
                if ($line -match '^\s*(Languages|Idiomas)\s*:') { $inLanguages = $true; continue }
                if ($inLanguages -and $line -match '^\s*([A-Za-z]{2,3}(?:-[A-Za-z0-9]{2,8})+)\s*\(Default\)\s*$') {
                    if (-not $img.defaultLanguage) { $img.defaultLanguage = $Matches[1] }
                }
            }
        }
        if ($img.architecture) {
            $archNorm = $img.architecture.Trim().ToLowerInvariant()
            if ($archNorm -eq 'amd64' -or $archNorm -eq 'x86_64') { $img.architecture = 'x64' }
        }
        if (-not $img.build) {
            if ($img.version -and $img.version -match '^6\.1\.(\d+)') { $img.build = $Matches[1] }
            else {
                foreach ($r in $img.raw) { if ($r -match '^\s*[^:]+:\s*7601\s*$') { $img.build = '7601' } }
            }
        }
        $outImages += [pscustomobject]$img
    }
    return [pscustomobject]@{ WimFile = $WimFile; Images = @($outImages); RawOutput = $res.Output }
}

function Resolve-RequiredTool {
    param([string]$Name, [string[]]$Candidates)
    foreach ($candidate in $Candidates) {
        if ($candidate -and (Test-Path -LiteralPath $candidate -PathType Leaf)) { return $candidate }
    }
    $cmd = Get-Command $Name -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    return ''
}

$statePath = Join-Path $script:RevivalRoot 'work\build_state.json'
$reportPath = Join-Path $script:RevivalRoot 'work\preflight_report.json'
$overallFailure = $null
$state = $null

try {
    $cfg = Get-RevivalConfig
    if ([string]$cfg.architecture -ne 'amd64') { throw ('La configuracion debe declarar architecture=amd64; se leyo: ' + $cfg.architecture) }
    if ($psversiontable.PSVersion.Major -lt 3) { throw 'El host requiere PowerShell 3.0 o superior para los scripts de compilacion.' }

    if ([string]::IsNullOrWhiteSpace($SourceIso)) {
        $SourceIso = [string]$cfg.paths.sourceIso
    }
    $sourcePath = Resolve-RevivalPath -Path $SourceIso
    if (-not (Test-Path -LiteralPath $sourcePath -PathType Leaf)) {
        throw ('No se encontro la ISO fuente: ' + $sourcePath + '. Coloque una ISO oficial limpia de Windows 7 SP1 x64 en sources\iso o use -SourceIso.')
    }
    $fi = Get-Item -LiteralPath $sourcePath
    if ($fi.Length -lt 1GB) { throw ('La ISO fuente es demasiado pequena para ser una imagen de Windows 7 x64 valida: ' + $fi.Length + ' bytes.') }
    Write-Log ('ISO fuente: ' + $sourcePath + ' (' + [math]::Round($fi.Length / 1GB, 2) + ' GB)')

    Assert-Administrator -Reason 'DISM necesita privilegios elevados para montar y modificar imagenes WIM.'
    if ($env:PROCESSOR_ARCHITECTURE -ne 'AMD64') { throw ('El host de compilacion debe ser Windows de 64 bits; se detecto: ' + $env:PROCESSOR_ARCHITECTURE) }

    # Espacio libre en el volumen que contiene work\.
    $rootDrive = [System.IO.DriveInfo]::new([System.IO.Path]::GetPathRoot($script:RevivalRoot))
    $freeGB = [math]::Round($rootDrive.AvailableFreeSpace / 1GB, 2)
    Write-Log ('Espacio libre en ' + $rootDrive.Name + ': ' + $freeGB + ' GB (minimo 30 GB)')
    if ($freeGB -lt 30) { throw ('Espacio insuficiente en ' + $rootDrive.Name + ': ' + $freeGB + ' GB libres; se requieren al menos 30 GB.') }

    $workRoot = Ensure-RevivalDirectory -Path (Join-Path $script:RevivalRoot 'work')
    $stateDir = Ensure-RevivalDirectory -Path (Join-Path $workRoot 'state')
    $exportDir = Ensure-RevivalDirectory -Path (Join-Path $workRoot 'export')
    $scratchDir = Ensure-RevivalDirectory -Path (Join-Path $workRoot 'scratch')

    # --- Herramientas -----------------------------------------------------
    $dismCandidates = @()
    if ($cfg.paths.PSObject.Properties.Name -contains 'adkDeploymentTools') { $dismCandidates += (Join-Path ([string]$cfg.paths.adkDeploymentTools) 'dism.exe') }
    $dismExe = Resolve-RequiredTool -Name 'dism.exe' -Candidates $dismCandidates
    if (-not $dismExe) { throw 'No se encontro dism.exe ni en Windows ADK ni en System32.' }
    Set-RevivalDismExecutable -Path $dismExe
    $isAdkDism = ($dismExe -like '*Assessment and Deployment Kit*')
    if ($isAdkDism) { Write-Log ('DISM de Windows ADK: ' + $dismExe) }
    else { Write-Log ('Windows ADK Deployment Tools no esta instalado en la ruta configurada; se usa DISM del sistema: ' + $dismExe) 'WARN' }

    $sevenZip = ''
    if ($cfg.paths.PSObject.Properties.Name -contains 'sevenZip') { $sevenZip = [string]$cfg.paths.sevenZip }
    if (-not ($sevenZip -and (Test-Path -LiteralPath $sevenZip -PathType Leaf))) {
        $cmd7z = Get-Command '7z.exe' -ErrorAction SilentlyContinue
        if ($cmd7z) { $sevenZip = $cmd7z.Source }
    }
    if (-not $sevenZip -or -not (Test-Path -LiteralPath $sevenZip -PathType Leaf)) {
        $alt7z = Resolve-RequiredTool -Name '7za.exe' -Candidates @('C:\Program Files\7-Zip\7z.exe', 'C:\Program Files (x86)\7-Zip\7z.exe')
        if ($alt7z -and (Test-Path -LiteralPath $alt7z -PathType Leaf)) { $sevenZip = $alt7z } else { throw 'No se encontro 7z.exe. Instale 7-Zip o corrija paths.sevenZip en build.config.json.' }
    }

    $oscCandidates = @()
    if (-not [string]::IsNullOrWhiteSpace($OscdimgPath)) { $oscCandidates += $OscdimgPath }
    if ($env:REVIVAL_OSCDIMG) { $oscCandidates += $env:REVIVAL_OSCDIMG }
    if ($cfg.paths.PSObject.Properties.Name -contains 'oscdimg' -and $cfg.paths.oscdimg) { $oscCandidates += [string]$cfg.paths.oscdimg }
    if ($cfg.paths.PSObject.Properties.Name -contains 'adkDeploymentTools') {
        $oscCandidates += (Join-Path ([string]$cfg.paths.adkDeploymentTools) 'Oscdimg\oscdimg.exe')
        $oscCandidates += (Join-Path ([string]$cfg.paths.adkDeploymentTools) 'oscdimg.exe')
    }
    $oscCandidates += (Join-Path $env:ProgramFiles 'Windows Kits\10\Assessment and Deployment Kit\Deployment Tools\amd64\Oscdimg\oscdimg.exe')
    $oscdimg = Resolve-RequiredTool -Name 'oscdimg.exe' -Candidates $oscCandidates
    if (-not $oscdimg) {
        Write-Log 'No se encontro oscdimg.exe. La Fase 1 puede continuar, pero la Fase 7 no podra compilar la ISO. Instale Windows ADK (Deployment Tools) o configure paths.oscdimg / REVIVAL_OSCDIMG.' 'WARN'
    }
    else {
        $sig = Get-AuthenticodeSignature -LiteralPath $oscdimg
        Write-Log ('oscdimg: ' + $oscdimg + ' | version ' + (Get-Item -LiteralPath $oscdimg).VersionInfo.FileVersion + ' | firma ' + $sig.Status + ' | ' + $sig.SignerCertificate.Subject)
        if ($sig.Status -ne 'Valid') { throw ('oscdimg.exe no tiene una firma Authenticode valida: ' + $oscdimg + ' (' + $sig.Status + ').') }
        if ($sig.SignerCertificate.Subject -notmatch 'Microsoft Corporation') { throw ('oscdimg.exe no esta firmado por Microsoft Corporation: ' + $oscdimg) }
    }
    $regExe = Join-Path $env:SystemRoot 'System32\reg.exe'
    if (-not (Test-Path -LiteralPath $regExe -PathType Leaf)) { throw 'No se encontro reg.exe del sistema.' }

    $tools = [ordered]@{
        dism = $dismExe
        dismFromAdk = $isAdkDism
        oscdimg = $oscdimg
        sevenZip = $sevenZip
        reg = $regExe
        powershellHost = $PSVersionTable.PSVersion.ToString()
    }
    Write-JsonFile -Path (Join-Path $stateDir 'tool_paths.json') -Data $tools

    # --- Extraccion limpia ------------------------------------------------
    $isoDir = Join-Path $workRoot 'iso_extracted'
    $mountBoot1 = Join-Path $workRoot 'mount_boot1'
    $mountBoot2 = Join-Path $workRoot 'mount_boot2'
    $mountInstall = Join-Path $workRoot 'mount_install'

    Write-Log 'Limpiando montajes previos y ejecutando DISM /Cleanup-Wim...' 'INFO'
    Close-RevivalMountedImages

    foreach ($dir in @($isoDir, $mountBoot1, $mountBoot2, $mountInstall)) {
        $full = [System.IO.Path]::GetFullPath($dir)
        if (-not $full.StartsWith([System.IO.Path]::GetFullPath($workRoot) + [System.IO.Path]::DirectorySeparatorChar, [System.StringComparison]::OrdinalIgnoreCase)) {
            throw ('Ruta temporal fuera de work\; se rechaza limpiar: ' + $full)
        }
        if (Test-Path -LiteralPath $full) { Remove-Item -LiteralPath $full -Recurse -Force }
    }
    New-Item -ItemType Directory -Path $isoDir, $mountBoot1, $mountBoot2, $mountInstall -Force | Out-Null
    foreach ($dir in @($mountBoot1, $mountBoot2, $mountInstall)) { if (@(Get-ChildItem -LiteralPath $dir -Force).Count -ne 0) { throw ('El directorio de montaje no esta vacio: ' + $dir) } }

    Write-Log 'Extrayendo la ISO fuente con 7-Zip (sin modificar el archivo original)...'
    $extractRes = Invoke-NativeCommand -FilePath $sevenZip -Arguments @('x', $sourcePath, ('-o' + $isoDir), '-y', '-bd', '-bso0', '-bsp0')
    if ($extractRes.ExitCode -ne 0) {
        foreach ($line in $extractRes.Output) { Write-Log ('7z> ' + $line) 'ERROR' }
        throw ('7-Zip no pudo extraer la ISO (codigo ' + $extractRes.ExitCode + ').')
    }
    foreach ($required in @('setup.exe', 'boot\etfsboot.com', 'efi\microsoft\boot\efisys.bin')) {
        if (-not (Test-Path -LiteralPath (Join-Path $isoDir $required))) { Write-Log ('Componente de arranque ausente en la ISO: ' + $required) 'WARN' }
    }

    $sourcesDir = Join-Path $isoDir 'sources'
    if (-not (Test-Path -LiteralPath $sourcesDir)) { throw 'La ISO extraida no contiene sources\. No parece un medio de instalacion de Windows 7.' }
    $installWimOriginal = Join-Path $sourcesDir 'install.wim'
    $installEsd = Join-Path $sourcesDir 'install.esd'
    $installSource = ''
    if (Test-Path -LiteralPath $installWimOriginal -PathType Leaf) { $installSource = $installWimOriginal }
    elseif (Test-Path -LiteralPath $installEsd -PathType Leaf) { $installSource = $installEsd }
    else { throw 'La ISO no contiene sources\install.wim ni sources\install.esd.' }
    $bootWimPath = Join-Path $sourcesDir 'boot.wim'
    if (-not (Test-Path -LiteralPath $bootWimPath -PathType Leaf)) { throw 'La ISO no contiene sources\boot.wim.' }

    # --- Validacion de arquitectura y edicion ------------------------------
    $disc = '-'
    try { $disc = [string](Get-Volume -DriveLetter ([System.IO.Path]::GetPathRoot($sourcePath).TrimEnd(':')) -ErrorAction SilentlyContinue).FileSystemLabel } catch { }
    $analysis = [ordered]@{
        schemaVersion = 1
        analyzedAt = Get-RevivalUtcTimestamp
        sourceIso = $sourcePath
        sourceBytes = $fi.Length
        sourceLastWriteTimeUtc = $fi.LastWriteTimeUtc.ToString('yyyy-MM-ddTHH:mm:ssZ')
        volumeLabel = $disc
        installImage = $installSource
        bootImage = $bootWimPath
        images = [ordered]@{}
        issues = @()
        passed = $false
    }
    $issues = New-Object System.Collections.Generic.List[string]
    $detected = @{}
    $wimFilesToInspect = @(
        [pscustomobject]@{ Key = 'install'; Path = $installSource; Kind = 'install' },
        [pscustomobject]@{ Key = 'boot'; Path = $bootWimPath; Kind = 'boot' }
    )
    # Cualquier otra imagen de arranque/instalacion de primer nivel se inspecciona tambien.
    foreach ($extra in @(Get-ChildItem -LiteralPath $isoDir -Directory -Force | Where-Object { $_.Name -ne 'sources' })) {
        foreach ($fileName in @('boot.wim', 'install.wim')) {
            $candidate = Join-Path $extra.FullName $fileName
            if (Test-Path -LiteralPath $candidate -PathType Leaf) {
                $wimFilesToInspect += [pscustomobject]@{ Key = ($extra.Name + '\' + $fileName); Path = $candidate; Kind = 'extra' }
            }
        }
    }
    foreach ($spec in $wimFilesToInspect) {
        Write-Log ('Inspeccionando ' + $spec.Path + ' ...')
        $meta = Get-WimImageMetadata -WimFile $spec.Path
        $detected[$spec.Key] = $meta
        $analysis.images[$spec.Key] = [ordered]@{
            file = $spec.Path
            images = @($meta.Images | ForEach-Object { [ordered]@{ index = $_.index; name = $_.name; architecture = $_.architecture; version = $_.version; build = $_.build; editionId = $_.editionId; defaultLanguage = $_.defaultLanguage } })
        }
        if ($spec.Kind -eq 'install' -or $spec.Kind -eq 'extra') {
            if ($meta.Images.Count -eq 0) { $issues.Add('No se pudieron leer imagenes en ' + $spec.Path) }
            foreach ($img in $meta.Images) {
                if ($img.architecture -ne 'x64') { $issues.Add('Arquitectura no x64 (' + $img.architecture + ') en ' + $spec.Key + ' indice ' + $img.index + ' "' + $img.name + '".') }
                if ($img.version -and $img.version -notmatch '^6\.1(\.|$)') { $issues.Add('Version distinta de Windows 7 (6.1) en ' + $spec.Key + ' indice ' + $img.index + ': ' + $img.version + '.') }
                # Windows 7 SP1 RTM tiene BUILD 7601 y SPBUILD 17514. DISM suele mostrar 7601;
                # algunas versiones de DISM/wimlib exponen 17514 para la misma imagen SP1. Solo se aceptan ambos.
                if ($img.build -and $img.build -ne '7601' -and $img.build -ne '17514') { $issues.Add('La imagen ' + $spec.Key + ' indice ' + $img.index + ' no es SP1 (se esperaba build 7601 SP1 y se leyo ' + $img.build + ').') }
            }
        }
        else {
            if ($meta.Images.Count -lt 2) { $issues.Add('boot.wim debe contener al menos los indices 1 (WinPE) y 2 (Setup); se encontraron ' + $meta.Images.Count + '.') }
            foreach ($img in $meta.Images) {
                if ($img.architecture -ne 'x64') { $issues.Add('boot.wim indice ' + $img.index + ' es ' + $img.architecture + ', no x64; se rechaza una ISO de arranque x86/mixta.') }
            }
        }
    }
    foreach ($key in $detected.Keys) {
        if ($key -ne 'install' -and $key -ne 'boot') {
            foreach ($img in $detected[$key].Images) {
                if ($img.architecture -eq 'x86' -or $img.architecture -eq 'x64') {
                    $issues.Add('La ISO contiene una segunda arquitectura/arbol no estandar (' + $key + '). Se requiere una ISO oficial limpia exclusivamente x64.')
                }
            }
        }
    }
    if ($issues.Count -eq 0) {
        $targetNorm = ([string]$cfg.targetEdition).ToLowerInvariant()
        $chosen = $null
        foreach ($img in $detected['install'].Images) {
            if (($img.name.ToLowerInvariant()) -eq $targetNorm) { $chosen = $img; break }
        }
        if ($null -eq $chosen) {
            $issues.Add('No se encontro la edicion objetivo "' + $cfg.targetEdition + '". Ediciones disponibles: ' + ((@($detected['install'].Images | ForEach-Object { $_.name })) -join ', '))
        }
    }
    $analysis.issues = @($issues.ToArray())
    if ($issues.Count -gt 0) {
        Write-JsonFile -Path $reportPath -Data $analysis
        Write-JsonFile -Path (Join-Path $workRoot 'source_analysis.json') -Data $analysis
        foreach ($issue in $issues) { Write-Log ('VALIDACION: ' + $issue) 'ERROR' }
        throw ('La ISO fuente no cumple el contrato de arquitectura/edicion. Consulte ' + $reportPath)
    }
    $targetImage = $chosen
    Write-Log ('ISO x64 SP1 validada. Edicion: ' + $targetImage.name + ' | indice fuente: ' + $targetImage.index + ' | build ' + $targetImage.build) 'OK'

    # --- Exportar solo la edicion elegida ----------------------------------
    $exportedWim = Join-Path $exportDir 'install.selected.wim'
    if (Test-Path -LiteralPath $exportedWim) { Remove-Item -LiteralPath $exportedWim -Force }
    Write-Log ('Exportando indice ' + $targetImage.index + ' con compresion maxima. Esto puede tardar varios minutos...')
    $exportRes = Invoke-DismSafe -Arguments @('/English', '/Export-Image', ('/SourceImageFile:' + $installSource), ('/SourceIndex:' + $targetImage.index), ('/DestinationImageFile:' + $exportedWim), '/Compress:max') -MaxAttempts 2
    Assert-NativeSuccess -Result $exportRes -Context 'Exportar la edicion objetivo'
    if (-not (Test-Path -LiteralPath $exportedWim -PathType Leaf)) { throw 'DISM no genero el WIM exportado.' }
    $exportCheck = Get-WimImageMetadata -WimFile $exportedWim
    if ($exportCheck.Images.Count -ne 1 -or $exportCheck.Images[0].architecture -ne 'x64') { throw 'El WIM exportado no contiene exactamente una imagen x64.' }
    if ($exportCheck.Images[0].name -ne $targetImage.name) { throw 'El nombre de la edicion cambio durante la exportacion.' }

    $installWim = Join-Path $sourcesDir 'install.wim'
    if (Test-Path -LiteralPath $installWim) { Remove-Item -LiteralPath $installWim -Force }
    Move-Item -LiteralPath $exportedWim -Destination $installWim
    if (Test-Path -LiteralPath $installEsd) { Remove-Item -LiteralPath $installEsd -Force }
    foreach ($ei in @(Get-ChildItem -LiteralPath $sourcesDir -Filter 'ei.cfg' -Force -File)) { Remove-Item -LiteralPath $ei.FullName -Force; Write-Log ('Eliminado del medio extraido: ' + $ei.Name) }
    Write-Log ('install.wim contiene solo "' + $targetImage.name + '" (indice 1, x64).') 'OK'

    # --- Montar install.wim y detectar idioma -------------------------------
    Write-Log 'Montando install.wim indice 1 para detectar el idioma nativo...'
    $mountInstallRes = Invoke-DismSafe -Arguments @('/English', '/Mount-Wim', ('/WimFile:' + $installWim), '/Index:1', ('/MountDir:' + $mountInstall), ('/ScratchDir:' + $scratchDir)) -MaxAttempts 2
    Assert-NativeSuccess -Result $mountInstallRes -Context 'Montar install.wim'
    if (-not (Test-Path -LiteralPath (Join-Path $mountInstall 'Windows\System32\config\SOFTWARE'))) { throw 'El montaje de install.wim no contiene Windows\System32\config\SOFTWARE.' }

    $locale = ''
    if ([bool]$cfg.autoDetectWimLocale) {
        Write-Log 'Ejecutando DISM /Get-Intl sobre el sistema montado...'
        $intlRes = Invoke-DismSafe -Arguments @('/English', '/Get-Intl', ('/Image:' + $mountInstall)) -MaxAttempts 2
        Assert-NativeSuccess -Result $intlRes -Context 'Leer Get-Intl'
        $intlText = ($intlRes.Output -join [Environment]::NewLine)
        [System.IO.File]::WriteAllText((Join-Path $workRoot 'intl_report.txt'), $intlText, (New-Object System.Text.UTF8Encoding($false)))
        foreach ($line in $intlRes.Output) {
            if ($line -match '^\s*(Default Language|Idioma predeterminado|Default UI Language|Idioma de interfaz predeterminado)\s*:\s*([A-Za-z]{2,3}(?:-[A-Za-z0-9]{2,8})+)\s*$') { $locale = $Matches[2]; break }
        }
        if (-not $locale) {
            foreach ($line in $intlRes.Output) {
                if ($line -match ':\s*([A-Za-z]{2,3}-[A-Za-z]{2,4}(?:-[A-Za-z0-9]+)?)\s*$' -and $line -notmatch '\\|http') { $locale = $Matches[1]; break }
            }
        }
        if (-not $locale) { throw 'No se pudo interpretar el idioma predeterminado de /Get-Intl. Revise work\intl_report.txt.' }
        Write-Log ('Idioma nativo del WIM detectado: ' + $locale) 'OK'
    }
    else {
        $locale = [string]$cfg.fallbackLocale
        Write-Log ('autoDetectWimLocale=false; se usa fallbackLocale: ' + $locale) 'WARN'
    }
    if ($locale -notmatch '^[A-Za-z]{2,3}(-[A-Za-z0-9]{2,8})+$') { throw ('Locale detectado con formato invalido: ' + $locale) }
    [System.IO.File]::WriteAllText((Join-Path $workRoot 'detected_locale.txt'), $locale, (New-Object System.Text.UTF8Encoding($false)))

    # --- Generar autounattend.xml con el locale real ------------------------
    if (-not $SkipUnattend) {
        $validator = Join-Path $script:RevivalRoot 'unattend\validate_unattend.ps1'
        if (-not (Test-Path -LiteralPath $validator -PathType Leaf)) { throw 'No existe unattend\validate_unattend.ps1.' }
        $unattendOut = Join-Path $workRoot 'autounattend.xml'
        Write-Log ('Generando autounattend.xml (modo ' + $cfg.unattendMode + ', locale ' + $locale + ')...')
        & $validator -Locale $locale -Mode ([string]$cfg.unattendMode) -OutputPath $unattendOut -ConfigPath (Join-Path $script:RevivalRoot 'config\build.config.json')
        if (-not $LASTEXITCODE -or $LASTEXITCODE -ne 0) {
            if ($LASTEXITCODE -ne 0) { throw ('validate_unattend.ps1 termino con codigo ' + $LASTEXITCODE + '.') }
        }
        $generated = Join-Path $script:RevivalRoot 'unattend\autounattend.xml'
        if (-not (Test-Path -LiteralPath $unattendOut) -and (Test-Path -LiteralPath $generated)) { Copy-Item -LiteralPath $generated -Destination $unattendOut -Force }
        if (-not (Test-Path -LiteralPath $unattendOut)) { throw 'El validador no genero work\autounattend.xml.' }
        $rawGenerated = [System.IO.File]::ReadAllText($unattendOut)
        if ($rawGenerated -match '\{\{[A-Z_]+\}\}') { throw 'autounattend.xml generado aun contiene marcadores sin sustituir.' }
        Write-Log ('autounattend.xml generado: ' + $unattendOut) 'OK'
    }

    # --- Montar boot.wim indices 1 y 2 -------------------------------------
    Write-Log 'Montando boot.wim indice 1 (WinPE) en work\mount_boot1...'
    $mb1 = Invoke-DismSafe -Arguments @('/English', '/Mount-Wim', ('/WimFile:' + $bootWimPath), '/Index:1', ('/MountDir:' + $mountBoot1), ('/ScratchDir:' + $scratchDir)) -MaxAttempts 2
    Assert-NativeSuccess -Result $mb1 -Context 'Montar boot.wim indice 1'
    Write-Log 'Montando boot.wim indice 2 (Setup) en work\mount_boot2...'
    $mb2 = Invoke-DismSafe -Arguments @('/English', '/Mount-Wim', ('/WimFile:' + $bootWimPath), '/Index:2', ('/MountDir:' + $mountBoot2), ('/ScratchDir:' + $scratchDir)) -MaxAttempts 2
    Assert-NativeSuccess -Result $mb2 -Context 'Montar boot.wim indice 2'
    if (@(Get-ChildItem -LiteralPath $mountBoot1 -Force).Count -eq 0) { throw 'mount_boot1 quedo vacio tras el montaje.' }
    if (@(Get-ChildItem -LiteralPath $mountBoot2 -Force).Count -eq 0) { throw 'mount_boot2 quedo vacio tras el montaje.' }

    $state = [ordered]@{
        schemaVersion = 1
        projectName = [string]$cfg.projectName
        version = [string]$cfg.version
        phase = 'prepared'
        preparedAt = Get-RevivalUtcTimestamp
        sourceIso = $sourcePath
        sourceIsoBytes = $fi.Length
        sourceIndex = [int]$targetImage.index
        editionName = [string]$exportCheck.Images[0].name
        editionId = [string]$exportCheck.Images[0].editionId
        locale = [string]$locale
        profile = [string]$cfg.profile
        architecture = 'amd64'
        build = '7601'
        tools = $tools
        paths = [ordered]@{
            work = $workRoot
            isoExtracted = $isoDir
            installWim = $installWim
            bootWim = $bootWimPath
            mountInstall = $mountInstall
            mountBoot1 = $mountBoot1
            mountBoot2 = $mountBoot2
            detectedLocale = (Join-Path $workRoot 'detected_locale.txt')
            unattend = (Join-Path $workRoot 'autounattend.xml')
        }
        integratedKbs = @()
        integratedDrivers = @()
        completedPhases = @('prepare')
    }
    Write-JsonFile -Path $statePath -Data $state

    $analysis.passed = $true
    $analysis.validatedAt = Get-RevivalUtcTimestamp
    $analysis.selectedEdition = $targetImage.name
    $analysis.selectedIndex = $targetImage.index
    $analysis.locale = $locale
    Write-JsonFile -Path $reportPath -Data $analysis
    Write-JsonFile -Path (Join-Path $workRoot 'source_analysis.json') -Data $analysis

    Write-Log ('FASE 1 completada: imagenes montadas en ' + $mountInstall + ', ' + $mountBoot1 + ' y ' + $mountBoot2) 'OK'
    Write-Log ('Idioma guardado en work\detected_locale.txt: ' + $locale) 'OK'
    return [pscustomobject]@{ Success = $true; SourceIso = $sourcePath; Edition = $targetImage.name; Locale = $locale; StatePath = $statePath }
}
catch {
    $overallFailure = $_
    Write-Log ('ERROR en Fase 1: ' + $_.Exception.Message) 'ERROR'
}
finally {
    if ($overallFailure -and (Test-IsAdministrator)) {
        try { Close-RevivalMountedImages }
        catch { Write-Log ('No se pudo limpiar por completo tras el error: ' + $_.Exception.Message) 'ERROR' }
    }
}
if ($overallFailure) { throw $overallFailure }
