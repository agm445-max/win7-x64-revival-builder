#requires -Version 2.0
<#
.SYNOPSIS
    Instalador del ecosistema moderno en 4 niveles para Windows 7 SP1 x64.
.DESCRIPTION
    - Sin -AppId: recorre el catálogo config\compatible_apps.json y procesa los
      niveles 1 a 4 en orden. Sólo instala artefactos presentes (o descargables
      con URL HTTPS + SHA-256 válidos). Registra ausentes, omitidos y fallos.
    - Con -AppId: procesa una única aplicación (lo usa la tienda del panel).
    - Nivel 1: VC++ AIO, .NET 4.8 (+ paquete español), WMF 5.1, DirectX, VxKex-NEXT.
    - Nivel 2: LAV Filters y Mesa3D portable en C:\RevivalTools\Graphics.
    - Nivel 3: 7-Zip, Supermium/r3dfox, uBlock Origin/Memory Saver/BackgroundMode,
      plantillas PWA, SumatraPDF, MPC-HC y LibreOffice opcional.
    - Nivel 4: One-Core-API sólo con enableExperimentalOneCoreApi=true, payload
      y punto de restauración creado y verificado; si no, se aborta sin instalar.
    - Con -DryRun no ejecuta instaladores, no descarga, no escribe en registro,
      C:\RevivalTools ni Escritorio; sólo registra lo que haría.
    Códigos: 0 correcto (puede haber avisos); 1 alguna instalación solicitada
    falló o -AppId no está disponible; 2 requiere admin; 3 plataforma no
    soportada; 4 error fatal.
#>
[CmdletBinding()]
param(
    [switch]$DryRun,
    [switch]$Quiet,
    [string]$AppId = ''
)

$ErrorActionPreference = 'Stop'
$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $scriptDir 'lib\Revival.Common.ps1')
. (Join-Path $scriptDir 'lib\Revival.Hardware.ps1')
. (Join-Path $scriptDir 'lib\Revival.ModernApps.ps1')

$script:DryRun = [bool]$DryRun
$script:Quiet = [bool]$Quiet
$script:ExplicitAppId = -not (Test-RevivalStringEmpty $AppId)
$script:AppResults = @()
$script:HadFailure = $false
$script:HadIncomplete = $false
$script:HadWarning = $false
$script:DownloadedFiles = $null
$script:LastChromiumBrowserExe = ''
$script:LastChromiumUserData = ''
$script:PwaTemplatesCreated = $false
$script:Catalog = $null
$script:Settings = $null

function Add-AppResult {
    param(
        [string]$Id,
        [string]$Name,
        [int]$Level,
        [string]$State,
        [string]$Detail,
        [int]$ExitCode = 0
    )
    $script:AppResults += (New-Object PSObject -Property @{
        Id = $Id
        Name = $Name
        Level = $Level
        State = $State
        Detail = $Detail
        ExitCode = $ExitCode
    })
    $levelLog = 'INFO'
    if ($State -eq 'instalado' -or $State -eq 'ya instalado') { $levelLog = 'OK' }
    elseif ($State -eq 'no instalado') { $levelLog = 'ERROR' }
    elseif ($State -eq 'omitido' -or $State -eq 'ausente' -or $State -eq 'requiere intervención') { $levelLog = 'WARN' }
    Write-RevivalLog -Message ('[' + $State.ToUpperInvariant() + '] ' + $Name + ' (nivel ' + $Level + '): ' + $Detail) -Level $levelLog -Quiet:$script:Quiet
}

function New-HandlerResult {
    param([string]$State, [string]$Detail, [int]$ExitCode = 0, [bool]$RebootRequired = $false, [bool]$Warning = $false)
    return (New-Object PSObject -Property @{
        State = $State
        Detail = $Detail
        ExitCode = $ExitCode
        RebootRequired = $RebootRequired
        Warning = $Warning
    })
}

function Get-EffectivePayloadFiles {
    param([Parameter(Mandatory = $true)][object]$App)
    if ($null -ne $script:DownloadedFiles -and @($script:DownloadedFiles).Length -gt 0) {
        return @($script:DownloadedFiles)
    }
    return @(Get-RevivalAppPayloadFiles -App $App)
}

function Get-AppSuccessCodes {
    param([Parameter(Mandatory = $true)][object]$App)
    $codes = @()
    foreach ($c in @($App.successExitCodes)) {
        try { $codes += [int]$c } catch { }
    }
    if ($codes.Length -eq 0) { $codes = @(0, 3010, 1641) }
    return $codes
}

function Get-MsiexecPath {
    $p = Join-Path $env:SystemRoot 'System32\msiexec.exe'
    if (Test-Path -LiteralPath $p) { return $p }
    return 'msiexec.exe'
}

function Get-RevivalSevenZipPath {
    $candidates = @()
    if (-not (Test-RevivalStringEmpty $env:ProgramFiles)) { $candidates += (Join-Path $env:ProgramFiles '7-Zip\7z.exe') }
    if (-not (Test-RevivalStringEmpty ${env:ProgramFiles(x86)})) { $candidates += (Join-Path ${env:ProgramFiles(x86)} '7-Zip\7z.exe') }
    $candidates += (Join-Path (Get-RevivalToolsRoot) '7-Zip\7z.exe')
    foreach ($c in $candidates) {
        if (-not (Test-RevivalStringEmpty $c) -and (Test-Path -LiteralPath $c)) { return $c }
    }
    return ''
}

function Write-ProcessLogLines {
    param([object]$ProcessResult, [string]$Prefix = '')
    if ($null -eq $ProcessResult) { return }
    foreach ($line in @($ProcessResult.Output)) {
        if (-not (Test-RevivalStringEmpty $line)) { Write-RevivalLog -Message ('  ' + $Prefix + [string]$line) -Level 'DEBUG' -Quiet:$script:Quiet }
    }
    foreach ($line in @($ProcessResult.ErrorOutput)) {
        if (-not (Test-RevivalStringEmpty $line)) { Write-RevivalLog -Message ('  ' + $Prefix + '[stderr] ' + [string]$line) -Level 'WARN' -Quiet:$script:Quiet }
    }
}

function Invoke-InstallerProcess {
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [string]$Arguments = '',
        [int]$TimeoutSeconds = 1800,
        [int[]]$SuccessCodes = @(),
        [switch]$Visible,
        [string]$Label = ''
    )
    if (-not (Test-RevivalStringEmpty $Label)) {
        $argText = $Arguments
        if (Test-RevivalStringEmpty $argText) { $argText = '(sin argumentos)' }
        Write-RevivalLog -Message ('  Ejecutando ' + $Label + ': "' + $FilePath + '" ' + $argText) -Level 'INFO' -Quiet:$script:Quiet
    }
    $codes = $SuccessCodes
    if ($null -eq $codes -or @($codes).Length -eq 0) { $codes = @(0, 3010, 1641) }
    if ($Visible) {
        $r = Invoke-RevivalProcess -FilePath $FilePath -Arguments $Arguments -TimeoutSeconds $TimeoutSeconds -SuccessCodes $codes -Visible
    }
    else {
        $r = Invoke-RevivalProcess -FilePath $FilePath -Arguments $Arguments -TimeoutSeconds $TimeoutSeconds -SuccessCodes $codes
    }
    if ($null -ne $r) {
        Write-ProcessLogLines -ProcessResult $r -Prefix ('[' + $Label + '] ')
        if (-not $r.Success) {
            Write-RevivalLog -Message ('  ' + $Label + ' terminó con código ' + $r.ExitCode + '. ' + $r.Message) -Level 'WARN' -Quiet:$script:Quiet
        }
        else {
            Write-RevivalLog -Message ('  ' + $Label + ' terminó con código ' + $r.ExitCode + '.') -Level 'OK' -Quiet:$script:Quiet
        }
    }
    return $r
}

function Expand-WithSevenZip {
    param(
        [Parameter(Mandatory = $true)][string]$ArchivePath,
        [Parameter(Mandatory = $true)][string]$Destination,
        [int]$TimeoutSeconds = 900
    )
    if ($script:DryRun) {
        Write-RevivalLog -Message ('  [DryRun] Se extraería "' + $ArchivePath + '" en "' + $Destination + '" usando 7z.exe.') -Level 'INFO' -Quiet:$script:Quiet
        return (New-Object PSObject -Property @{ Success = $true; ExitCode = 0; Message = 'Simulado.'; TimedOut = $false })
    }
    $sevenZip = Get-RevivalSevenZipPath
    if (Test-RevivalStringEmpty $sevenZip) {
        return (New-Object PSObject -Property @{ Success = $false; ExitCode = 127; Message = 'No se encontró 7z.exe (C:\Program Files\7-Zip\7z.exe). Instale 7-Zip primero, incluya su payload en el nivel 3 o pre-extraiga el archivo manualmente.'; TimedOut = $false })
    }
    try {
        if (-not (Test-Path -LiteralPath $Destination)) { [void][System.IO.Directory]::CreateDirectory($Destination) }
        $argLine = 'x -o"' + $Destination + '" -y "' + $ArchivePath + '"'
        $r = Invoke-InstallerProcess -FilePath $sevenZip -Arguments $argLine -TimeoutSeconds $TimeoutSeconds -SuccessCodes @(0) -Label ('7z x ' + [System.IO.Path]::GetFileName($ArchivePath))
        return (New-Object PSObject -Property @{ Success = [bool]$r.Success; ExitCode = $r.ExitCode; Message = $r.Message; TimedOut = $r.TimedOut })
    }
    catch {
        return (New-Object PSObject -Property @{ Success = $false; ExitCode = -1; Message = $_.Exception.Message; TimedOut = $false })
    }
}

function Copy-RevivalDirectoryContents {
    param([string]$Source, [string]$Destination)
    if (-not (Test-Path -LiteralPath $Source)) { throw ('No existe la carpeta de origen: ' + $Source) }
    try { $srcFull = [System.IO.Path]::GetFullPath($Source).TrimEnd('\') } catch { $srcFull = $Source.TrimEnd('\') }
    $copied = 0
    $files = @(Get-ChildItem -LiteralPath $Source -Recurse -Force -ErrorAction Stop | Where-Object { -not $_.PSIsContainer })
    foreach ($file in $files) {
        $full = [System.IO.Path]::GetFullPath([string]$file.FullName)
        if ($full.Length -le $srcFull.Length) { continue }
        $rel = $full.Substring($srcFull.Length).TrimStart('\')
        $destFile = Join-Path $Destination $rel
        $parent = Split-Path -Parent $destFile
        if ($parent -and -not (Test-Path -LiteralPath $parent)) { [void][System.IO.Directory]::CreateDirectory($parent) }
        Copy-Item -LiteralPath $full -Destination $destFile -Force -ErrorAction Stop
        $copied++
    }
    return $copied
}

function Find-FileUnderRoot {
    param([string]$Root, [string]$Pattern, [switch]$DirectoriesOnly)
    if (Test-RevivalStringEmpty $Root -or -not (Test-Path -LiteralPath $Root)) { return $null }
    try {
        $items = @(Get-ChildItem -LiteralPath $Root -Recurse -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -like $Pattern })
        if ($DirectoriesOnly) {
            foreach ($it in $items) { if ($it.PSIsContainer) { return $it } }
        }
        else {
            foreach ($it in $items) { if (-not $it.PSIsContainer) { return $it } }
        }
    }
    catch { }
    return $null
}

function Install-GenericPackage {
    param([Parameter(Mandatory = $true)][object]$App, [Parameter(Mandatory = $true)][object]$PayloadFile, [int]$TimeoutSeconds = 1800)
    $file = [string]$PayloadFile.FullName
    $name = [string]$PayloadFile.Name
    $ext = [System.IO.Path]::GetExtension($name).ToLowerInvariant()
    $codes = @(Get-AppSuccessCodes -App $App)
    if ($script:DryRun) {
        if ($ext -eq '.msi') {
            return (New-HandlerResult -State 'simulado' -Detail ('Se instalaría ' + $name + ' con msiexec /i ... /qn /norestart (payload no ejecutado en -DryRun).'))
        }
        elseif ($ext -eq '.exe') {
            if (Test-RevivalStringEmpty $App.silentArgs) {
                return (New-HandlerResult -State 'requiere intervención' -Detail ('Se requiere intervención: ' + $name + ' no tiene argumentos silenciosos en el catálogo; en -DryRun no se ejecutó nada.') -Warning $true)
            }
            return (New-HandlerResult -State 'simulado' -Detail ('Se ejecutaría ' + $name + ' con argumentos: ' + $App.silentArgs + ' (no ejecutado en -DryRun).'))
        }
        return (New-HandlerResult -State 'requiere intervención' -Detail ('Extensión no soportada para instalación automática: ' + $ext + '; no se ejecutó nada.') -Warning $true)
    }
    if ($ext -eq '.msi') {
        $msiexec = Get-MsiexecPath
        $msiArgs = '/i "' + $file + '" /qn /norestart'
        $r = Invoke-InstallerProcess -FilePath $msiexec -Arguments $msiArgs -TimeoutSeconds $TimeoutSeconds -SuccessCodes $codes -Label ($App.id + ' MSI')
        if ($r.Success) {
            $pending = (Test-RevivalRebootPending) -or $r.RebootRequired
            return (New-HandlerResult -State 'instalado' -Detail ('MSI ' + $name + ' instalado con msiexec; código ' + $r.ExitCode + '.') -ExitCode $r.ExitCode -RebootRequired $pending)
        }
        return (New-HandlerResult -State 'no instalado' -Detail ('msiexec falló al instalar ' + $name + '; código ' + $r.ExitCode + '. ' + $r.Message) -ExitCode $r.ExitCode -Warning $true)
    }
    if ($ext -eq '.exe') {
        if (Test-RevivalStringEmpty $App.silentArgs) {
            return (New-HandlerResult -State 'requiere intervención' -Detail ('El catálogo no define argumentos silenciosos conocidos para ' + $name + '; no se ejecutó a ciegas. Instálelo manualmente o añada silentArgs al catálogo.') -Warning $true)
        }
        $r = Invoke-InstallerProcess -FilePath $file -Arguments ([string]$App.silentArgs) -TimeoutSeconds $TimeoutSeconds -SuccessCodes $codes -Label $App.id
        if ($r.Success) {
            $pending = (Test-RevivalRebootPending) -or $r.RebootRequired
            return (New-HandlerResult -State 'instalado' -Detail ($name + ' instalado con argumentos del catálogo [' + $App.silentArgs + ']; código ' + $r.ExitCode + '.') -ExitCode $r.ExitCode -RebootRequired $pending)
        }
        return (New-HandlerResult -State 'no instalado' -Detail ($name + ' falló con código ' + $r.ExitCode + '. ' + $r.Message) -ExitCode $r.ExitCode -Warning $true)
    }
    return (New-HandlerResult -State 'requiere intervención' -Detail ('Extensión no soportada para instalación automática: ' + $ext + '; no se ejecutó nada.') -Warning $true)
}

function Install-DotNet48App {
    param([Parameter(Mandatory = $true)][object]$App)
    $mainFiles = @()
    if ($null -ne $script:DownloadedFiles -and @($script:DownloadedFiles).Length -gt 0) {
        $mainFiles = @($script:DownloadedFiles)
    }
    else {
        $mainFiles = @(Get-RevivalAppPayloadFiles -App $App)
    }
    $langFiles = @(Get-RevivalAppLanguagePackFiles -App $App)
    $usedSpanishAsBase = $false
    if ($mainFiles.Length -eq 0 -and $langFiles.Length -gt 0) {
        $mainFiles = @($langFiles[0])
        $usedSpanishAsBase = $true
        if ($langFiles.Length -gt 1) { $langFiles = @($langFiles[1..($langFiles.Length - 1)]) } else { $langFiles = @() }
    }
    if ($mainFiles.Length -eq 0) {
        return (New-HandlerResult -State 'no instalado' -Detail 'No hay instalador base de .NET 4.8 para ejecutar.' -Warning $true)
    }
    $baseFile = $mainFiles[0]
    $baseArgs = [string]$App.silentArgs
    if (Test-RevivalStringEmpty $baseArgs) { $baseArgs = '/q /norestart' }
    $langArgs = [string]$App.languagePackArgs
    if (Test-RevivalStringEmpty $langArgs) { $langArgs = $baseArgs }
    $codes = @(Get-AppSuccessCodes -App $App)
    $remainingLang = @()
    foreach ($lf in $langFiles) {
        if ([string]$lf.FullName -ne [string]$baseFile.FullName) { $remainingLang += $lf }
    }
    if ($script:DryRun) {
        $detail = 'Se ejecutaría el instalador base ' + $baseFile.Name + ' con ' + $baseArgs
        if ($usedSpanishAsBase) { $detail += ' (se usa el instalador español disponible como base)' }
        if ($remainingLang.Length -gt 0) { $detail += '; después el paquete de idioma español ' + $remainingLang[0].Name + ' con ' + $langArgs }
        return (New-HandlerResult -State 'simulado' -Detail ($detail + '. No se ejecutó nada en -DryRun.'))
    }
    $baseRun = Invoke-InstallerProcess -FilePath ([string]$baseFile.FullName) -Arguments $baseArgs -TimeoutSeconds 1800 -SuccessCodes $codes -Label ('.NET 4.8 base')
    if (-not $baseRun.Success) {
        return (New-HandlerResult -State 'no instalado' -Detail ('El instalador base ' + $baseFile.Name + ' falló con código ' + $baseRun.ExitCode + '. No se continuó con el paquete de idioma.') -ExitCode $baseRun.ExitCode -Warning $true)
    }
    $detail = $baseFile.Name + ' instalado (código ' + $baseRun.ExitCode + ')'
    $warning = $false
    if ($remainingLang.Length -gt 0) {
        $langRun = Invoke-InstallerProcess -FilePath ([string]$remainingLang[0].FullName) -Arguments $langArgs -TimeoutSeconds 900 -SuccessCodes $codes -Label '.NET 4.8 paquete español'
        if ($langRun.Success) { $detail += '; paquete español ' + $remainingLang[0].Name + ' instalado (código ' + $langRun.ExitCode + ')' }
        else {
            $warning = $true
            $detail += '; ADVERTENCIA: el paquete de idioma español ' + $remainingLang[0].Name + ' falló con código ' + $langRun.ExitCode + ' (el runtime base sí se instaló)'
        }
    }
    else { $detail += '; no se encontró paquete de idioma español adicional' }
    # Rollup de seguridad final de .NET 4.8 (enero 2020, KB4532941) tras la base (seguridad-2026-12-18).
    $updateFiles = @()
    if (@($App.updatePatterns).Length -gt 0) {
        $updateFiles = @(Find-RevivalPayloadFiles -SearchRoot (Get-RevivalPayloadRoot) -Patterns @($App.updatePatterns) -ExcludePatterns @($App.excludePatterns))
    }
    foreach ($uf in $updateFiles) {
        $updRun = Invoke-InstallerProcess -FilePath ([string]$uf.FullName) -Arguments '/q /norestart' -TimeoutSeconds 1800 -SuccessCodes $codes -Label ('.NET 4.8 rollup ' + $uf.Name)
        if ($updRun.Success) { $detail += '; rollup ' + $uf.Name + ' aplicado (código ' + $updRun.ExitCode + ')' }
        else {
            $warning = $true
            $detail += '; ADVERTENCIA: el rollup ' + $uf.Name + ' falló con código ' + $updRun.ExitCode
        }
    }
    if ($updateFiles.Length -eq 0) { $detail += '; no se encontró rollup de seguridad de .NET 4.8 (ndp48-kb*-x64*.exe)' }
    $pending = (Test-RevivalRebootPending) -or $baseRun.RebootRequired
    if ($pending) { $detail += '; reinicio pendiente (no se reinicia automáticamente)' }
    return (New-HandlerResult -State 'instalado' -Detail ($detail + '.') -ExitCode $baseRun.ExitCode -RebootRequired $pending -Warning $warning)
}

function Install-Wmf51App {
    param([Parameter(Mandatory = $true)][object]$App)
    $files = @(Get-EffectivePayloadFiles -App $App)
    if ($files.Length -eq 0) { return (New-HandlerResult -State 'no instalado' -Detail 'No hay MSU de WMF 5.1 para instalar.' -Warning $true) }
    $msu = $files[0]
    if ($script:DryRun) {
        return (New-HandlerResult -State 'simulado' -Detail ('Se ejecutaría wusa.exe "' + $msu.FullName + '" /quiet /norestart; después quedaría anotado el reinicio pendiente para activar PowerShell 5.1. No se ejecutó en -DryRun.') -RebootRequired $true)
    }
    $wusa = Join-Path $env:SystemRoot 'System32\wusa.exe'
    if (-not (Test-Path -LiteralPath $wusa)) {
        return (New-HandlerResult -State 'no instalado' -Detail 'No se encontró wusa.exe en System32.' -Warning $true)
    }
    $codes = @(Get-AppSuccessCodes -App $App)
    $argLine = '"' + [string]$msu.FullName + '" /quiet /norestart'
    $r = Invoke-InstallerProcess -FilePath $wusa -Arguments $argLine -TimeoutSeconds 1800 -SuccessCodes $codes -Label 'WMF 5.1 KB3191566 x64 (wusa)'
    if (-not $r.Success) {
        return (New-HandlerResult -State 'no instalado' -Detail ('wusa.exe falló al instalar ' + $msu.Name + ' con código ' + $r.ExitCode + '.') -ExitCode $r.ExitCode -Warning $true)
    }
    $pending = $true
    $detail = 'WMF 5.1 (' + $msu.Name + ') instalado con wusa /quiet /norestart; código ' + $r.ExitCode + '. Reinicio pendiente para que Windows PowerShell 5.1 quede activo; no se reinicia automáticamente.'
    if ($r.ExitCode -eq 2359302) { $detail += ' El código 2359302 indica que el paquete ya estaba instalado.' }
    return (New-HandlerResult -State 'instalado' -Detail $detail -ExitCode $r.ExitCode -RebootRequired $pending)
}

function Install-DirectXApp {
    param([Parameter(Mandatory = $true)][object]$App)
    $files = @(Get-EffectivePayloadFiles -App $App)
    if ($files.Length -eq 0) { return (New-HandlerResult -State 'no instalado' -Detail 'No hay payload de DirectX End-User Runtime.' -Warning $true) }
    $payload = $files[0]
    $payloadPath = [string]$payload.FullName
    $payloadName = [string]$payload.Name
    $isDxSetup = ($payloadName -ieq 'DXSETUP.exe')
    if ($script:DryRun) {
        if ($isDxSetup) { return (New-HandlerResult -State 'simulado' -Detail ('Se ejecutaría DXSETUP.exe /silent directamente desde ' + $payloadPath + '. No se ejecutó en -DryRun.')) }
        return (New-HandlerResult -State 'simulado' -Detail ('Se extraería ' + $payloadName + ' con /Q /T:<carpeta temporal>, se localizaría DXSETUP.exe y se ejecutaría /silent. No se ejecutó en -DryRun.'))
    }
    $codes = @(Get-AppSuccessCodes -App $App)
    $dxSetupPath = ''
    $dxWorkDir = ''
    $tempDir = ''
    $extractExit = 0
    try {
        if ($isDxSetup) {
            $dxSetupPath = $payloadPath
            $dxWorkDir = Split-Path -Parent $payloadPath
        }
        else {
            $tempDir = Join-Path ([System.IO.Path]::GetTempPath()) ('Win7Revival_DirectX_' + [Guid]::NewGuid().ToString('N'))
            [void][System.IO.Directory]::CreateDirectory($tempDir)
            $extractArgs = '/Q /T:"' + $tempDir + '"'
            $extract = Invoke-InstallerProcess -FilePath $payloadPath -Arguments $extractArgs -TimeoutSeconds 600 -SuccessCodes @(0) -Label 'DirectX extracción'
            $extractExit = $extract.ExitCode
            if (-not $extract.Success) {
                return (New-HandlerResult -State 'no instalado' -Detail ('El redistribuible de DirectX ' + $payloadName + ' falló al extraerse con código ' + $extract.ExitCode + '.') -ExitCode $extract.ExitCode -Warning $true)
            }
            $foundSetup = Find-FileUnderRoot -Root $tempDir -Pattern 'DXSETUP.exe'
            if ($null -eq $foundSetup) {
                return (New-HandlerResult -State 'no instalado' -Detail ('Se extrajo ' + $payloadName + ' pero no se encontró DXSETUP.exe dentro de la carpeta temporal.') -ExitCode 1 -Warning $true)
            }
            $dxSetupPath = [string]$foundSetup.FullName
            $dxWorkDir = Split-Path -Parent $dxSetupPath
        }
        $setupArgs = [string]$App.silentArgs
        if (Test-RevivalStringEmpty $setupArgs) { $setupArgs = '/silent' }
        $setup = Invoke-RevivalProcess -FilePath $dxSetupPath -Arguments $setupArgs -TimeoutSeconds 900 -SuccessCodes $codes -WorkingDirectory $dxWorkDir
        Write-ProcessLogLines -ProcessResult $setup -Prefix '[DirectX DXSETUP] '
        if ($setup.Success) {
            $pending = (Test-RevivalRebootPending) -or $setup.RebootRequired
            return (New-HandlerResult -State 'instalado' -Detail ('DirectX End-User Runtime instalado con DXSETUP.exe ' + $setupArgs + '; código ' + $setup.ExitCode + '.') -ExitCode $setup.ExitCode -RebootRequired $pending)
        }
        return (New-HandlerResult -State 'no instalado' -Detail ('DXSETUP.exe falló con código ' + $setup.ExitCode + '. ' + $setup.Message) -ExitCode $setup.ExitCode -Warning $true)
    }
    catch {
        return (New-HandlerResult -State 'no instalado' -Detail ('Error al instalar DirectX: ' + $_.Exception.Message) -ExitCode 1 -Warning $true)
    }
    finally {
        if (-not (Test-RevivalStringEmpty $tempDir) -and (Test-Path -LiteralPath $tempDir)) {
            try { Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue } catch { }
        }
    }
}

function Test-VxKexInstalled {
    $paths = @()
    if (-not (Test-RevivalStringEmpty $env:ProgramFiles)) { $paths += (Join-Path $env:ProgramFiles 'VxKex') }
    if (-not (Test-RevivalStringEmpty ${env:ProgramFiles(x86)})) { $paths += (Join-Path ${env:ProgramFiles(x86)} 'VxKex') }
    foreach ($p in $paths) { if (Test-Path -LiteralPath $p) { return $true } }
    $uninstallRoots = @('SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall', 'SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall')
    foreach ($sub in $uninstallRoots) {
        $rootKey = $null
        try {
            $rootKey = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($sub, $false)
            if ($null -eq $rootKey) { continue }
            foreach ($name in $rootKey.GetSubKeyNames()) {
                $appKey = $null
                try {
                    $appKey = $rootKey.OpenSubKey($name, $false)
                    if ($null -ne $appKey) {
                        $display = [string]$appKey.GetValue('DisplayName')
                        if ($display -match '(?i)^VxKex') { return $true }
                    }
                }
                catch { }
                finally { if ($null -ne $appKey) { $appKey.Close() } }
            }
        }
        catch { }
        finally { if ($null -ne $rootKey) { $rootKey.Close() } }
    }
    return $false
}

function Install-VxKexApp {
    param([Parameter(Mandatory = $true)][object]$App)
    $files = @(Get-EffectivePayloadFiles -App $App)
    if ($files.Length -eq 0) { return (New-HandlerResult -State 'no instalado' -Detail 'No hay instalador de VxKex-NEXT.' -Warning $true) }
    $payload = $files[0]
    $ext = [System.IO.Path]::GetExtension([string]$payload.Name).ToLowerInvariant()
    if ($ext -ne '.exe') { return (New-HandlerResult -State 'requiere intervención' -Detail ('El payload de VxKex-NEXT no es un EXE instalable (' + $payload.Name + '); no se ejecutó nada.') -Warning $true) }
    $args = [string]$App.silentArgs
    if (Test-RevivalStringEmpty $args) { $args = '/SILENTUNATTEND' }
    if ($script:DryRun) {
        return (New-HandlerResult -State 'simulado' -Detail ('Se ejecutaría ' + $payload.Name + ' ' + $args + '; después la activación por programa se haría desde Propiedades > pestaña VxKex. No se ejecutó en -DryRun.'))
    }
    $codes = @(Get-AppSuccessCodes -App $App)
    $r = Invoke-InstallerProcess -FilePath ([string]$payload.FullName) -Arguments $args -TimeoutSeconds 900 -SuccessCodes $codes -Label 'VxKex-NEXT x64'
    if ($r.Success) {
        $pending = (Test-RevivalRebootPending) -or $r.RebootRequired
        return (New-HandlerResult -State 'instalado' -Detail ('VxKex-NEXT instalado con ' + $payload.Name + ' ' + $args + '; código ' + $r.ExitCode + '. La activación por programa es manual: Propiedades del .exe > pestaña VxKex > "Enable VxKex NEXT for this program".') -ExitCode $r.ExitCode -RebootRequired $pending)
    }
    if (Test-VxKexInstalled) {
        return (New-HandlerResult -State 'ya instalado' -Detail ('KexSetup devolvió código ' + $r.ExitCode + ' pero se detectó VxKex ya instalado; no se trata como fallo. Puede actualizar manualmente si la versión instalada es anterior.') -ExitCode $r.ExitCode)
    }
    return (New-HandlerResult -State 'no instalado' -Detail ('KexSetup falló con código ' + $r.ExitCode + '. ' + $r.Message) -ExitCode $r.ExitCode -Warning $true)
}

function Get-UBockPayload {
    $result = New-Object PSObject -Property @{
        Unpacked = @()
        Archives = @()
        Crx = @()
        Xpi = @()
    }
    $payloadRoot = Get-RevivalPayloadRoot
    if (-not (Test-Path -LiteralPath $payloadRoot)) { return $result }
    try {
        $items = @(Get-ChildItem -LiteralPath $payloadRoot -Recurse -Force -ErrorAction SilentlyContinue)
    }
    catch { return $result }
    $unpacked = @()
    $archives = @()
    $crx = @()
    $xpi = @()
    foreach ($it in $items) {
        if ($it.PSIsContainer) {
            if ($it.Name -match '(?i)ublock') {
                $manifest = Join-Path $it.FullName 'manifest.json'
                if (Test-Path -LiteralPath $manifest) { $unpacked += $it }
            }
        }
        else {
            $nm = [string]$it.Name
            if ($nm -match '(?i)ublock.*\.crx$') { $crx += $it }
            elseif ($nm -match '(?i)ublock.*\.(zip|7z)$') { $archives += $it }
            elseif ($nm -match '(?i)ublock.*\.xpi$') { $xpi += $it }
        }
    }
    $result.Unpacked = @($unpacked)
    $result.Archives = @($archives)
    $result.Crx = @($crx)
    $result.Xpi = @($xpi)
    return $result
}

function Write-TextNoBom {
    param([string]$Path, [string]$Text)
    $parent = Split-Path -Parent $Path
    if ($parent -and -not (Test-Path -LiteralPath $parent)) { [void][System.IO.Directory]::CreateDirectory($parent) }
    $enc = New-Object System.Text.UTF8Encoding -ArgumentList $false
    [System.IO.File]::WriteAllText($Path, $Text, $enc)
}

function Get-PublicDesktopPath {
    $desktop = ''
    try { $desktop = [Environment]::GetFolderPath('CommonDesktopDirectory') } catch { $desktop = '' }
    if (Test-RevivalStringEmpty $desktop) {
        try { $desktop = [Environment]::GetFolderPath('Desktop') } catch { $desktop = '' }
    }
    return $desktop
}

function Set-ChromiumRevivalConfiguration {
    param([Parameter(Mandatory = $true)][object]$App, [Parameter(Mandatory = $true)][string]$BrowserExe)
    $notes = @()
    $warnings = @()
    $profileRoot = Join-Path (Join-Path (Get-RevivalToolsRoot) 'Browser\Perfiles') ([string]$App.id)
    $extBase = Join-Path (Get-RevivalToolsRoot) 'Browser\Extensions'
    $extDir = Join-Path $extBase 'uBlock-Origin'
    $loadExtDir = ''
    $ub = Get-UBockPayload
    if ($script:DryRun) {
        $notes += 'se crearía el perfil dedicado ' + $profileRoot + ' con Default\Preferences (background_mode.enabled=false)'
        $notes += 'se escribirían políticas DWORD BackgroundModeEnabled=0, HighEfficiencyModeEnabled=1 y MemorySaverModeSavings=1 en HKLM\SOFTWARE\Policies\Supermium y ...\Chromium'
        if (@($ub.Unpacked).Length -gt 0) { $notes += 'uBlock Origin: se prepararía la extensión desempaquetada ' + $ub.Unpacked[0].FullName + ' en ' + $extDir + ' y se añadiría --load-extension' }
        elseif (@($ub.Archives).Length -gt 0) { $notes += 'uBlock Origin: se intentaría extraer ' + $ub.Archives[0].Name + ' a ' + $extDir + ' y se añadiría --load-extension si contiene manifest.json' }
        elseif (@($ub.Crx).Length -gt 0) { $notes += 'uBlock Origin: hay CRX (' + $ub.Crx[0].Name + '), pero la carga automática offline de CRX no está soportada; se copiaría para instalación manual, sin fingir que quedó instalado' }
        elseif (@($ub.Xpi).Length -gt 0) { $notes += 'uBlock Origin: sólo hay XPI, no aplicable a Chromium; no se cargaría' }
        else { $notes += 'uBlock Origin: no hay CRX/extensión en payloads; no se configura ni se simula su instalación' }
        return (New-Object PSObject -Property @{ UserDataDir = $profileRoot; ExtensionDir = ''; Notes = @($notes); Warnings = @($warnings) })
    }
    try {
        [void][System.IO.Directory]::CreateDirectory($profileRoot)
        [void][System.IO.Directory]::CreateDirectory((Join-Path $profileRoot 'Default'))
        [void][System.IO.Directory]::CreateDirectory($extBase)
    }
    catch { $warnings += ('No se pudo crear el perfil/carpetas de extensiones: ' + $_.Exception.Message) }
    $prefsPath = Join-Path (Join-Path $profileRoot 'Default') 'Preferences'
    if (-not (Test-Path -LiteralPath $prefsPath)) {
        try {
            $prefText = "{" + "`r`n" + '  "background_mode": { "enabled": false }' + "`r`n" + "}" + "`r`n"
            Write-TextNoBom -Path $prefsPath -Text $prefText
            $notes += 'Preferences inicial creado con background_mode.enabled=false (no se sobrescribirán preferencias de usuario existentes)'
        }
        catch { $warnings += ('No se pudo escribir Preferences: ' + $_.Exception.Message) }
    }
    else { $notes += 'Preferences existente conservado (no se sobrescribió)' }

    try {
        foreach ($polRoot in @('SOFTWARE\Policies\Supermium', 'SOFTWARE\Policies\Chromium')) {
            $key = [Microsoft.Win32.Registry]::LocalMachine.CreateSubKey($polRoot)
            if ($null -ne $key) {
                $key.SetValue('BackgroundModeEnabled', [int]0, [Microsoft.Win32.RegistryValueKind]::DWord)
                $key.SetValue('HighEfficiencyModeEnabled', [int]1, [Microsoft.Win32.RegistryValueKind]::DWord)
                $key.SetValue('MemorySaverModeSavings', [int]1, [Microsoft.Win32.RegistryValueKind]::DWord)
                $key.Close()
            }
        }
        $notes += 'políticas aplicadas en HKLM\SOFTWARE\Policies\Supermium y HKLM\SOFTWARE\Policies\Chromium (BackgroundModeEnabled=0, HighEfficiencyModeEnabled=1, MemorySaverModeSavings=1)'
    }
    catch { $warnings += ('No se pudieron escribir todas las políticas de Chromium: ' + $_.Exception.Message) }

    # uBlock Origin
    if (@($ub.Unpacked).Length -gt 0) {
        try {
            if (Test-Path -LiteralPath $extDir) { [void][System.IO.Directory]::Delete($extDir, $true) }
            [void][System.IO.Directory]::CreateDirectory($extDir)
            [void](Copy-RevivalDirectoryContents -Source ([string]$ub.Unpacked[0].FullName) -Destination $extDir)
            if (Test-Path -LiteralPath (Join-Path $extDir 'manifest.json')) {
                $loadExtDir = $extDir
                $notes += 'uBlock Origin: extensión desempaquetada preparada en ' + $extDir + '; el lanzador incluye --load-extension. La carga efectiva dentro del navegador no se verificó en esta ejecución'
            }
            else { $warnings += 'La extensión uBlock desempaquetada no contiene manifest.json en la raíz; no se añadió --load-extension.' }
        }
        catch { $warnings += ('No se pudo preparar la extensión uBlock Origin desempaquetada: ' + $_.Exception.Message) }
    }
    elseif (@($ub.Archives).Length -gt 0) {
        $archive = $ub.Archives[0]
        $tempExtract = Join-Path $extBase 'uBlock-Origin-extraido'
        $sevenZip = Get-RevivalSevenZipPath
        if (Test-RevivalStringEmpty $sevenZip) {
            $warnings += 'uBlock Origin: hay ' + $archive.Name + ' pero no se encontró 7z.exe; no se descomprimió ni se finge instalación. Instale 7-Zip o extraiga la extensión manualmente.'
        }
        else {
            try {
                if (Test-Path -LiteralPath $tempExtract) { [void][System.IO.Directory]::Delete($tempExtract, $true) }
                $ex = Expand-WithSevenZip -ArchivePath ([string]$archive.FullName) -Destination $tempExtract -TimeoutSeconds 300
                if ($ex.Success) {
                    $manifestItem = Find-FileUnderRoot -Root $tempExtract -Pattern 'manifest.json'
                    if ($null -ne $manifestItem) {
                        $srcDir = Split-Path -Parent ([string]$manifestItem.FullName)
                        if (Test-Path -LiteralPath $extDir) { [void][System.IO.Directory]::Delete($extDir, $true) }
                        [void][System.IO.Directory]::CreateDirectory($extDir)
                        [void](Copy-RevivalDirectoryContents -Source $srcDir -Destination $extDir)
                        $loadExtDir = $extDir
                        $notes += 'uBlock Origin: extensión extraída de ' + $archive.Name + ' y preparada en ' + $extDir + '; el lanzador incluye --load-extension. La carga efectiva no se verificó'
                    }
                    else { $warnings += ('uBlock Origin: ' + $archive.Name + ' no contiene manifest.json; no se añadió --load-extension.') }
                }
                else { $warnings += ('uBlock Origin: no se pudo extraer ' + $archive.Name + ': ' + $ex.Message) }
            }
            catch { $warnings += ('uBlock Origin: error al preparar la extensión: ' + $_.Exception.Message) }
        }
    }
    elseif (@($ub.Crx).Length -gt 0) {
        try {
            $crxDest = Join-Path $extBase 'uBlock-Origin.crx'
            Copy-Item -LiteralPath ([string]$ub.Crx[0].FullName) -Destination $crxDest -Force -ErrorAction Stop
            $guide = @(
                'uBlock Origin: el CRX se copió a ' + $crxDest + ', pero este ModPack no afirma haberlo instalado.',
                'La instalación offline automática de CRX no se considera soportada de forma fiable.',
                'Instalación manual sugerida: abra el navegador, vaya a chrome://extensions, active el modo desarrollador y arrastre el archivo .crx a la página; o instálelo desde la tienda oficial si tiene conexión.'
            ) -join "`r`n"
            Write-TextNoBom -Path (Join-Path $extBase 'LEEME_uBlock_Origin.txt') -Text ($guide + "`r`n")
            $notes += 'uBlock Origin: CRX copiado a ' + $crxDest + ' para instalación manual; NO se añadió --load-extension ni se afirma que esté activo'
        }
        catch { $warnings += ('uBlock Origin: no se pudo copiar el CRX: ' + $_.Exception.Message) }
    }
    elseif (@($ub.Xpi).Length -gt 0) {
        $warnings += 'uBlock Origin: sólo se encontró un XPI (para Gecko), no aplicable a Chromium; no se instaló.'
    }
    else {
        $notes += 'uBlock Origin no incluido en payloads; no se configuró ni se simuló su instalación'
    }
    return (New-Object PSObject -Property @{ UserDataDir = $profileRoot; ExtensionDir = $loadExtDir; Notes = @($notes); Warnings = @($warnings) })
}

function Set-GeckoRevivalConfiguration {
    param([Parameter(Mandatory = $true)][object]$App, [Parameter(Mandatory = $true)][string]$BrowserExe)
    $notes = @()
    $warnings = @()
    $profileRoot = Join-Path (Join-Path (Get-RevivalToolsRoot) 'Browser\Perfiles') ([string]$App.id)
    $extDir = Join-Path $profileRoot 'extensions'
    $ub = Get-UBockPayload
    if ($script:DryRun) {
        $notes += 'se crearía el perfil dedicado ' + $profileRoot + ' con user.js (browser.tabs.unloadOnLowMemory=true; Memory Saver de Gecko)'
        $notes += 'BackgroundModeEnabled no aplica a r3dfox (motor Gecko); no se escribirían políticas Chromium'
        if (@($ub.Xpi).Length -gt 0) { $notes += 'uBlock Origin: se copiaría el XPI ' + $ub.Xpi[0].Name + ' a ' + $extDir + '\uBlock0@raymondhill.net.xpi' }
        elseif (@($ub.Crx).Length -gt 0) { $notes += 'uBlock Origin: sólo hay CRX y r3dfox es Gecko; no se instalaría automáticamente' }
        else { $notes += 'uBlock Origin: no hay XPI en payloads; no se configura ni se simula su instalación' }
        return (New-Object PSObject -Property @{ UserDataDir = $profileRoot; ExtensionDir = ''; Engine = 'gecko'; Notes = @($notes); Warnings = @($warnings) })
    }
    try {
        [void][System.IO.Directory]::CreateDirectory($profileRoot)
        [void][System.IO.Directory]::CreateDirectory($extDir)
        $prefsPath = Join-Path $profileRoot 'user.js'
        $block = @(
            '// Win7 Revival begin - ajustes de memoria para r3dfox',
            'user_pref("browser.tabs.unloadOnLowMemory", true);',
            '// Win7 Revival end'
        ) -join "`r`n"
        if (Test-Path -LiteralPath $prefsPath) {
            $existing = [System.IO.File]::ReadAllText($prefsPath, [System.Text.Encoding]::UTF8)
            if ($existing -match 'Win7 Revival begin') { $notes += 'user.js ya contenía el bloque de Win7 Revival; no se duplicó' }
            else {
                [System.IO.File]::AppendAllText($prefsPath, ("`r`n" + $block + "`r`n"), [System.Text.Encoding]::UTF8)
                $notes += 'user.js ampliado con browser.tabs.unloadOnLowMemory=true (Memory Saver de Gecko)'
            }
        }
        else {
            Write-TextNoBom -Path $prefsPath -Text ($block + "`r`n")
            $notes += 'user.js creado con browser.tabs.unloadOnLowMemory=true (Memory Saver de Gecko)'
        }
        $notes += 'BackgroundModeEnabled no aplica a r3dfox por ser Gecko; no se escribieron políticas Chromium'
        if (@($ub.Xpi).Length -gt 0) {
            $destXpi = Join-Path $extDir 'uBlock0@raymondhill.net.xpi'
            Copy-Item -LiteralPath ([string]$ub.Xpi[0].FullName) -Destination $destXpi -Force -ErrorAction Stop
            $notes += 'uBlock Origin: XPI copiado como ' + $destXpi + ' en el perfil dedicado; la carga efectiva no se verificó dentro del navegador'
        }
        elseif (@($ub.Crx).Length -gt 0) { $warnings += 'uBlock Origin: sólo se encontró CRX, que no es instalable automáticamente en r3dfox (Gecko); no se finge instalación.' }
        else { $notes += 'uBlock Origin no incluido en payloads; no se configuró' }
    }
    catch { $warnings += ('Error al configurar el perfil de r3dfox: ' + $_.Exception.Message) }
    return (New-Object PSObject -Property @{ UserDataDir = $profileRoot; ExtensionDir = ''; Engine = 'gecko'; Notes = @($notes); Warnings = @($warnings) })
}

function New-BrowserLauncherShortcuts {
    param([object]$App, [string]$BrowserExe, [string]$UserDataDir, [string]$ExtensionDir, [string]$Engine)
    $notes = @()
    $argsLine = ''
    if ($Engine -eq 'chromium') {
        $argsLine = '--user-data-dir="' + $UserDataDir + '" --no-first-run --disable-background-mode --enable-features=HighEfficiencyModeAvailable'
        if (-not (Test-RevivalStringEmpty $ExtensionDir)) { $argsLine = $argsLine + ' --load-extension="' + $ExtensionDir + '"' }
    }
    else {
        $argsLine = '-profile "' + $UserDataDir + '"'
    }
    if ($script:DryRun) {
        $notes += 'se crearían accesos directos de lanzamiento con argumentos: ' + $argsLine
        return @($notes)
    }
    $safeName = 'Navegador - Perfil Revival'
    if ($App.id -eq 'supermium') { $safeName = 'Supermium' }
    elseif ($App.id -eq 'r3dfox') { $safeName = 'r3dfox' }
    $linksDir = Join-Path (Get-RevivalToolsRoot) 'Browser\Accesos'
    $paths = @((Join-Path $linksDir ($safeName + ' (Perfil Revival).lnk')))
    $desktop = Get-PublicDesktopPath
    if (-not (Test-RevivalStringEmpty $desktop)) { $paths += (Join-Path $desktop ($safeName + ' (Win7 Revival).lnk')) }
    foreach ($lnk in $paths) {
        $ok = New-RevivalShortcut -Path $lnk -TargetPath $BrowserExe -Arguments $argsLine -WorkingDirectory (Split-Path -Parent $BrowserExe) -Description ('Perfil Revival de ' + $App.name) -IconLocation ($BrowserExe + ',0')
        if ($ok) { $notes += ('acceso directo creado: ' + $lnk) } else { $notes += ('ADVERTENCIA: no se pudo crear el acceso directo ' + $lnk) }
    }
    return @($notes)
}

function Invoke-PwaTemplates {
    param([string]$BrowserExe = '', [string]$UserDataDir = '', [string]$Engine = '')
    $items = @(
        @{ Nombre = 'WhatsApp Web'; Url = 'https://web.whatsapp.com/' },
        @{ Nombre = 'Office Online'; Url = 'https://www.office.com/' },
        @{ Nombre = 'Spotify'; Url = 'https://open.spotify.com/' },
        @{ Nombre = 'Discord Web'; Url = 'https://discord.com/app' }
    )
    $toolsPwaDir = Join-Path (Get-RevivalToolsRoot) 'PWAs'
    $desktopBase = Get-PublicDesktopPath
    $desktopPwaDir = Join-Path $desktopBase 'Win7 Revival - PWAs'
    $hasBrowser = (-not (Test-RevivalStringEmpty $BrowserExe)) -and (Test-Path -LiteralPath $BrowserExe)
    if ($script:DryRun) {
        $notes = @()
        $notes += ('Se crearían plantillas .url en ' + $toolsPwaDir + ' para WhatsApp Web, Office Online, Spotify y Discord Web.')
        if ($hasBrowser) { $notes += ('Se crearían accesos .lnk en ' + $desktopPwaDir + ' apuntando a ' + $BrowserExe + ' con el perfil dedicado (' + $Engine + ').') }
        else { $notes += ('Sin navegador detectado: se copiarían .url a ' + $desktopPwaDir + ' en lugar de .lnk.') }
        Write-RevivalLog -Message ('[PWAs] ' + ($notes -join ' ')) -Level 'INFO' -Quiet:$script:Quiet
        return
    }
    try {
        [void][System.IO.Directory]::CreateDirectory($toolsPwaDir)
        if (-not (Test-RevivalStringEmpty $desktopBase)) { [void][System.IO.Directory]::CreateDirectory($desktopPwaDir) }
    }
    catch {
        Write-RevivalLog -Message ('[PWAs] No se pudieron crear las carpetas de plantillas PWA: ' + $_.Exception.Message) -Level 'WARN' -Quiet:$script:Quiet
        return
    }
    foreach ($item in $items) {
        $urlContent = "[InternetShortcut]`r`nURL=" + $item.Url + "`r`n"
        $urlToolsPath = Join-Path $toolsPwaDir ($item.Nombre + '.url')
        try { [System.IO.File]::WriteAllText($urlToolsPath, $urlContent, [System.Text.Encoding]::ASCII) } catch { Write-RevivalLog -Message ('[PWAs] No se pudo escribir ' + $urlToolsPath + ': ' + $_.Exception.Message) -Level 'WARN' -Quiet:$script:Quiet }
        $placed = $false
        if ($hasBrowser -and -not (Test-RevivalStringEmpty $desktopBase)) {
            $lnkPath = Join-Path $desktopPwaDir ($item.Nombre + '.lnk')
            $argsLine = ''
            if ($Engine -eq 'chromium') {
                $argsLine = '--app="' + $item.Url + '" --user-data-dir="' + $UserDataDir + '" --no-first-run --disable-background-mode'
            }
            else {
                $argsLine = '-profile "' + $UserDataDir + '" "' + $item.Url + '"'
            }
            $placed = New-RevivalShortcut -Path $lnkPath -TargetPath $BrowserExe -Arguments $argsLine -WorkingDirectory (Split-Path -Parent $BrowserExe) -Description ('Acceso ligero a ' + $item.Nombre) -IconLocation ($BrowserExe + ',0')
        }
        if (-not $placed -and -not (Test-RevivalStringEmpty $desktopBase)) {
            try { Copy-Item -LiteralPath $urlToolsPath -Destination (Join-Path $desktopPwaDir ($item.Nombre + '.url')) -Force -ErrorAction SilentlyContinue } catch { }
        }
    }
    $script:PwaTemplatesCreated = $true
    Write-RevivalLog -Message ('[PWAs] Plantillas creadas en ' + $toolsPwaDir + ' y ' + $desktopPwaDir + '. Las .url usan el navegador predeterminado; los .lnk de Chromium usan --app y el perfil dedicado (no son PWAs instalables con service worker propio).') -Level 'OK' -Quiet:$script:Quiet
}

function Find-BrowserExecutable {
    param([string]$AppId, [string]$SearchRoot = '')
    $names = @('supermium.exe', 'chrome.exe')
    if ($AppId -eq 'r3dfox') { $names = @('r3dfox.exe', 'firefox.exe') }
    $roots = @()
    if (-not (Test-RevivalStringEmpty $SearchRoot)) { $roots += $SearchRoot }
    $toolRoot = Join-Path (Get-RevivalToolsRoot) 'Browser'
    if ($AppId -eq 'supermium') {
        $roots += (Join-Path $toolRoot 'Supermium')
        if ($env:ProgramFiles) { $roots += (Join-Path $env:ProgramFiles 'Supermium') }
        if (${env:ProgramFiles(x86)}) { $roots += (Join-Path ${env:ProgramFiles(x86)} 'Supermium') }
        if ($env:LOCALAPPDATA) { $roots += (Join-Path $env:LOCALAPPDATA 'Supermium') }
    }
    else {
        $roots += (Join-Path $toolRoot 'r3dfox')
        if ($env:ProgramFiles) { $roots += (Join-Path $env:ProgramFiles 'r3dfox') }
        if (${env:ProgramFiles(x86)}) { $roots += (Join-Path ${env:ProgramFiles(x86)} 'r3dfox') }
        if ($env:LOCALAPPDATA) { $roots += (Join-Path $env:LOCALAPPDATA 'r3dfox') }
    }
    $candidates = @()
    foreach ($root in $roots) {
        if (Test-RevivalStringEmpty $root -or -not (Test-Path -LiteralPath $root)) { continue }
        try {
            $files = @(Get-ChildItem -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue | Where-Object { -not $_.PSIsContainer })
            foreach ($f in $files) {
                foreach ($n in $names) {
                    if ($f.Name -ieq $n) { $candidates += $f; break }
                }
            }
        }
        catch { }
    }
    $candidates = @($candidates | Sort-Object -Property FullName)
    foreach ($c in $candidates) {
        if ((Get-RevivalPEArchitecture -Path ([string]$c.FullName)) -eq 'x64') { return $c }
    }
    return $null
}

function Install-BrowserApp {
    param([Parameter(Mandatory = $true)][object]$App)
    $files = @(Get-EffectivePayloadFiles -App $App)
    if ($files.Length -eq 0) { return (New-HandlerResult -State 'no instalado' -Detail 'No hay archivo de navegador para instalar.' -Warning $true) }
    $payload = $files[0]
    $payloadPath = [string]$payload.FullName
    $payloadName = [string]$payload.Name
    $ext = [System.IO.Path]::GetExtension($payloadName).ToLowerInvariant()
    $engine = [string]$App.browserEngine
    if (Test-RevivalStringEmpty $engine) { if ($App.id -eq 'r3dfox') { $engine = 'gecko' } else { $engine = 'chromium' } }
    $browserDirName = 'r3dfox'
    if ($App.id -eq 'supermium') { $browserDirName = 'Supermium' }
    $browserDir = Join-Path (Join-Path (Get-RevivalToolsRoot) 'Browser') $browserDirName
    $installerSucceeded = $false
    $installerExit = 0
    $detailPrefix = ''

    if ($script:DryRun) {
        if ($ext -eq '.exe' -or $ext -eq '.msi') {
            if ($ext -eq '.exe' -and (Test-RevivalStringEmpty $App.silentArgs)) {
                $plan = 'se requiere intervención: ' + $payloadName + ' no tiene argumentos silenciosos en el catálogo y no se ejecutaría a ciegas'
            }
            elseif ($ext -eq '.exe') {
                $plan = 'se ejecutaría ' + $payloadName + ' con "' + $App.silentArgs + '"'
            }
            else { $plan = 'se instalaría ' + $payloadName + ' vía msiexec /qn /norestart' }
            Write-RevivalLog -Message ('  [DryRun] Navegador ' + $App.id + ': ' + $plan) -Level 'INFO' -Quiet:$script:Quiet
            return (New-HandlerResult -State 'simulado' -Detail ($plan + '; después se configuraría el perfil dedicado, las políticas/argumentos y las plantillas PWA. No se ejecutó nada en -DryRun.'))
        }
        elseif ($ext -eq '.zip' -or $ext -eq '.7z') {
            $plan = 'se extraería ' + $payloadName + ' en ' + $browserDir + ' con 7z.exe y se buscaría el ejecutable x64 para configurar el perfil'
            Write-RevivalLog -Message ('  [DryRun] Navegador ' + $App.id + ': ' + $plan) -Level 'INFO' -Quiet:$script:Quiet
            return (New-HandlerResult -State 'simulado' -Detail ($plan + '. No se ejecutó nada en -DryRun.'))
        }
        return (New-HandlerResult -State 'requiere intervención' -Detail ('Formato de navegador no soportado: ' + $ext + '; no se ejecutó nada.') -Warning $true)
    }

    if ($ext -eq '.zip' -or $ext -eq '.7z') {
        $beforeFiles = 0
        if (Test-Path -LiteralPath $browserDir) {
            try { $beforeFiles = @(Get-ChildItem -LiteralPath $browserDir -Recurse -Force -ErrorAction SilentlyContinue | Where-Object { -not $_.PSIsContainer }).Length } catch { $beforeFiles = 0 }
        }
        $ex = Expand-WithSevenZip -ArchivePath $payloadPath -Destination $browserDir -TimeoutSeconds 1200
        if (-not $ex.Success) {
            return (New-HandlerResult -State 'no instalado' -Detail ('No se pudo extraer el navegador portable ' + $payloadName + ': ' + $ex.Message) -ExitCode $ex.ExitCode -Warning $true)
        }
        $detailPrefix = 'Extraído ' + $payloadName + ' en ' + $browserDir + '. '
        $installerExit = 0
        $installerSucceeded = $true
    }
    elseif ($ext -eq '.exe') {
        if (Test-RevivalStringEmpty $App.silentArgs) {
            return (New-HandlerResult -State 'requiere intervención' -Detail ('El catálogo no define argumentos silenciosos conocidos para ' + $payloadName + '; no se ejecutó a ciegas.') -Warning $true)
        }
        $codes = @(Get-AppSuccessCodes -App $App)
        $r = Invoke-InstallerProcess -FilePath $payloadPath -Arguments ([string]$App.silentArgs) -TimeoutSeconds 1800 -SuccessCodes $codes -Label ($App.id + ' instalador')
        $installerExit = $r.ExitCode
        if (-not $r.Success) {
            return (New-HandlerResult -State 'no instalado' -Detail ($payloadName + ' falló con código ' + $r.ExitCode + '. ' + $r.Message) -ExitCode $r.ExitCode -Warning $true)
        }
        $detailPrefix = $payloadName + ' instalado con código ' + $r.ExitCode + '. '
        $installerSucceeded = $true
    }
    elseif ($ext -eq '.msi') {
        $msiexec = Get-MsiexecPath
        $r = Invoke-InstallerProcess -FilePath $msiexec -Arguments ('/i "' + $payloadPath + '" /qn /norestart') -TimeoutSeconds 1800 -SuccessCodes @(Get-AppSuccessCodes -App $App) -Label ($App.id + ' MSI')
        $installerExit = $r.ExitCode
        if (-not $r.Success) { return (New-HandlerResult -State 'no instalado' -Detail ('MSI del navegador falló con código ' + $r.ExitCode + '.') -ExitCode $r.ExitCode -Warning $true) }
        $detailPrefix = $payloadName + ' MSI instalado con código ' + $r.ExitCode + '. '
        $installerSucceeded = $true
    }
    else {
        return (New-HandlerResult -State 'requiere intervención' -Detail ('Formato de navegador no soportado: ' + $ext + '; no se ejecutó nada.') -Warning $true)
    }

    $browserExeItem = $null
    if ($installerSucceeded) { $browserExeItem = Find-BrowserExecutable -AppId ([string]$App.id) -SearchRoot $browserDir }
    if ($null -eq $browserExeItem) {
        return (New-HandlerResult -State 'instalado' -Detail ($detailPrefix + 'No se localizó el ejecutable x64 del navegador en ' + $browserDir + ' ni en rutas estándar; no se pudo configurar el perfil, las políticas ni los accesos directos. Verifique la instalación manualmente.') -ExitCode $installerExit -Warning $true)
    }
    $browserExe = [string]$browserExeItem.FullName
    $cfg = $null
    if ($engine -eq 'chromium') { $cfg = Set-ChromiumRevivalConfiguration -App $App -BrowserExe $browserExe }
    else { $cfg = Set-GeckoRevivalConfiguration -App $App -BrowserExe $browserExe }
    $cfgNotes = @($cfg.Notes)
    $cfgWarnings = @($cfg.Warnings)
    $linkNotes = @(New-BrowserLauncherShortcuts -App $App -BrowserExe $browserExe -UserDataDir ([string]$cfg.UserDataDir) -ExtensionDir ([string]$cfg.ExtensionDir) -Engine $engine)
    $cfgNotes += $linkNotes
    Invoke-PwaTemplates -BrowserExe $browserExe -UserDataDir ([string]$cfg.UserDataDir) -Engine $engine
    $script:PwaTemplatesCreated = $true
    if ($engine -eq 'chromium') {
        $script:LastChromiumBrowserExe = $browserExe
        $script:LastChromiumUserData = [string]$cfg.UserDataDir
    }
    $detail = $detailPrefix + 'Ejecutable: ' + $browserExe + '. ' + ($cfgNotes -join '; ')
    $warning = ($cfgWarnings.Length -gt 0)
    if ($cfgWarnings.Length -gt 0) { $detail = $detail + ' ADVERTENCIAS: ' + ($cfgWarnings -join ' | ') }
    $pending = (Test-RevivalRebootPending) -or ($installerExit -eq 3010 -or $installerExit -eq 1641)
    if ($pending) { $detail = $detail + ' Hay un reinicio pendiente. No se reinició el equipo.' }
    return (New-HandlerResult -State 'instalado' -Detail ($detail + '.') -ExitCode $installerExit -RebootRequired $pending -Warning $warning)
}

function Install-MesaApp {
    param([Parameter(Mandatory = $true)][object]$App)
    $files = @(Get-EffectivePayloadFiles -App $App)
    if ($files.Length -eq 0) { return (New-HandlerResult -State 'no instalado' -Detail 'No hay payload de Mesa3D.' -Warning $true) }
    $graphicsRoot = Join-Path (Get-RevivalToolsRoot) 'Graphics'
    $x64Dir = Join-Path $graphicsRoot 'x64'
    $x86Dir = Join-Path $graphicsRoot 'x86'
    $archives = @()
    $preDlls = @()
    foreach ($f in $files) {
        $lname = ([string]$f.Name).ToLowerInvariant()
        if ($lname.EndsWith('.zip') -or $lname.EndsWith('.7z')) { $archives += $f }
        elseif ($lname -eq 'opengl32.dll') { $preDlls += $f }
    }
    if ($script:DryRun) {
        return (New-HandlerResult -State 'simulado' -Detail ('Se buscarían opengl32.dll x64/x86 en payloads\apps\mesa3d (o se extraerían los archivos .zip/.7z con 7z.exe) y se copiarían las DLL de cada arquitectura a C:\RevivalTools\Graphics\x64 y x86. Nunca se sobrescribiría System32. Es opt-in por aplicación: el usuario debe usar esas DLL junto al programa. No se escribió nada en -DryRun.'))
    }
    $tempDirs = @()
    $handled = $false
    try {
        $sourceX64 = $null
        $sourceX86 = $null
        foreach ($dll in $preDlls) {
            $arch = Get-RevivalPEArchitecture -Path ([string]$dll.FullName)
            if ($arch -eq 'x64' -and $null -eq $sourceX64) { $sourceX64 = Split-Path -Parent ([string]$dll.FullName) }
            if ($arch -eq 'x86' -and $null -eq $sourceX86) { $sourceX86 = Split-Path -Parent ([string]$dll.FullName) }
        }
        if (($null -eq $sourceX64 -or $null -eq $sourceX86) -and $archives.Length -gt 0) {
            foreach ($archive in $archives) {
                if ($null -ne $sourceX64 -and $null -ne $sourceX86) { break }
                $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('Win7Revival_Mesa_' + [Guid]::NewGuid().ToString('N'))
                $tempDirs += $tmp
                $ex = Expand-WithSevenZip -ArchivePath ([string]$archive.FullName) -Destination $tmp -TimeoutSeconds 600
                if (-not $ex.Success) {
                    if ($null -eq $sourceX64) { return (New-HandlerResult -State 'no instalado' -Detail ('No se pudo extraer ' + $archive.Name + ': ' + $ex.Message) -ExitCode $ex.ExitCode -Warning $true) }
                    continue
                }
                $dlls = @(Get-ChildItem -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue | Where-Object { -not $_.PSIsContainer -and $_.Name -ieq 'opengl32.dll' })
                foreach ($dll in $dlls) {
                    $arch = Get-RevivalPEArchitecture -Path ([string]$dll.FullName)
                    if ($arch -eq 'x64' -and $null -eq $sourceX64) { $sourceX64 = Split-Path -Parent ([string]$dll.FullName) }
                    if ($arch -eq 'x86' -and $null -eq $sourceX86) { $sourceX86 = Split-Path -Parent ([string]$dll.FullName) }
                }
            }
        }
        if ($null -eq $sourceX64) {
            return (New-HandlerResult -State 'no instalado' -Detail 'No se encontró opengl32.dll con cabecera PE x64 en payloads\apps (ni en los archivos Mesa3D extraíbles). No se copió nada a System32.' -Warning $true)
        }
        $copiedX64 = 0
        $copiedX86 = 0
        if (-not (Test-Path -LiteralPath $x64Dir)) { [void][System.IO.Directory]::CreateDirectory($x64Dir) }
        $dlls64 = @(Get-ChildItem -LiteralPath $sourceX64 -Force -ErrorAction SilentlyContinue | Where-Object { -not $_.PSIsContainer -and $_.Name -like '*.dll' })
        foreach ($f in $dlls64) {
            Copy-Item -LiteralPath ([string]$f.FullName) -Destination (Join-Path $x64Dir ([string]$f.Name)) -Force -ErrorAction Stop
            $copiedX64++
        }
        if ($copiedX64 -eq 0 -or -not (Test-Path -LiteralPath (Join-Path $x64Dir 'opengl32.dll'))) {
            return (New-HandlerResult -State 'no instalado' -Detail 'No se pudo copiar opengl32.dll x64 a C:\RevivalTools\Graphics\x64.' -Warning $true)
        }
        if ($null -ne $sourceX86) {
            if (-not (Test-Path -LiteralPath $x86Dir)) { [void][System.IO.Directory]::CreateDirectory($x86Dir) }
            $dlls86 = @(Get-ChildItem -LiteralPath $sourceX86 -Force -ErrorAction SilentlyContinue | Where-Object { -not $_.PSIsContainer -and $_.Name -like '*.dll' })
            foreach ($f in $dlls86) {
                Copy-Item -LiteralPath ([string]$f.FullName) -Destination (Join-Path $x86Dir ([string]$f.Name)) -Force -ErrorAction Stop
                $copiedX86++
            }
        }
        $detail = 'Mesa3D copiado a C:\RevivalTools\Graphics\x64 (' + $copiedX64 + ' DLL, incluida opengl32.dll x64)'
        if ($copiedX86 -gt 0) { $detail += ' y C:\RevivalTools\Graphics\x86 (' + $copiedX86 + ' DLL)' } else { $detail += '; no se encontró variante x86 (opcional)' }
        $detail += '. No se tocó System32. Mesa3D es opt-in por aplicación: copie las DLL de C:\RevivalTools\Graphics\x64 junto al .exe que quiera ejecutar con OpenGL moderno o use un lanzador que las cargue desde esa carpeta. La compatibilidad efectiva depende de la GPU/driver y no se verificó aquí.'
        return (New-HandlerResult -State 'instalado' -Detail ($detail))
    }
    catch {
        return (New-HandlerResult -State 'no instalado' -Detail ('Error al preparar Mesa3D: ' + $_.Exception.Message) -Warning $true)
    }
    finally {
        foreach ($tmp in $tempDirs) {
            if (-not (Test-RevivalStringEmpty $tmp) -and (Test-Path -LiteralPath $tmp)) { try { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue } catch { } }
        }
    }
}

function Install-PortableUtility {
    param([Parameter(Mandatory = $true)][object]$App, [string]$PortableDirName, [string[]]$ExpectedNames)
    $files = @(Get-EffectivePayloadFiles -App $App)
    if ($files.Length -eq 0) { return (New-HandlerResult -State 'no instalado' -Detail ('No hay payload para ' + $App.name + '.') -Warning $true) }
    $payload = $files[0]
    $ext = [System.IO.Path]::GetExtension([string]$payload.Name).ToLowerInvariant()
    if ($ext -eq '.zip' -or $ext -eq '.7z') {
        $targetDir = Join-Path (Get-RevivalToolsRoot) $PortableDirName
        if ($script:DryRun) { return (New-HandlerResult -State 'simulado' -Detail ('Se extraería ' + $payload.Name + ' en ' + $targetDir + ' con 7z.exe. No se ejecutó en -DryRun.')) }
        $ex = Expand-WithSevenZip -ArchivePath ([string]$payload.FullName) -Destination $targetDir -TimeoutSeconds 600
        if (-not $ex.Success) { return (New-HandlerResult -State 'no instalado' -Detail ('No se pudo extraer ' + $payload.Name + ': ' + $ex.Message) -ExitCode $ex.ExitCode -Warning $true) }
        $found = $null
        foreach ($expected in $ExpectedNames) {
            $found = Find-FileUnderRoot -Root $targetDir -Pattern $expected
            if ($null -ne $found) { break }
        }
        if ($null -eq $found) { return (New-HandlerResult -State 'instalado' -Detail ('Extraído ' + $payload.Name + ' en ' + $targetDir + '; no se localizó automáticamente el ejecutable esperado (' + ($ExpectedNames -join ', ') + '). Revise la carpeta.') -Warning $true) }
        return (New-HandlerResult -State 'instalado' -Detail ('Portable ' + $payload.Name + ' extraído en ' + $targetDir + '; ejecutable: ' + $found.FullName + '. Sin instalador ni asociaciones automáticas.'))
    }
    $result = Install-GenericPackage -App $App -PayloadFile $payload -TimeoutSeconds 1200
    return $result
}

function Install-OneCoreApp {
    param([Parameter(Mandatory = $true)][object]$App)
    $files = @(Get-EffectivePayloadFiles -App $App)
    if ($files.Length -eq 0) { return (New-HandlerResult -State 'no instalado' -Detail 'No hay payload de One-Core-API.' -Warning $true) }
    if ($script:DryRun) {
        return (New-HandlerResult -State 'simulado' -Detail 'No se instaló nada en -DryRun. En ejecución real se exigiría primero crear y verificar un punto de restauración del sistema; si no se puede, se abortaría la rama sin instalar. Después se ejecutaría el instalador sólo si hay argumentos silenciosos explícitos o, en modo interactivo, se abriría el asistente; en modo silencioso se dejaría un lanzador guiado.' -RebootRequired $false)
    }
    $beforePoints = @()
    $beforeQueryOk = $false
    $getRp = Get-Command Get-ComputerRestorePoint -ErrorAction SilentlyContinue
    $checkpoint = Get-Command Checkpoint-Computer -ErrorAction SilentlyContinue
    if ($null -eq $getRp) {
        return (New-HandlerResult -State 'no instalado' -Detail 'Rama One-Core-API abortada: no está disponible Get-ComputerRestorePoint para verificar un punto de restauración. No se instaló nada.' -Warning $true)
    }
    try {
        $beforePoints = @(Get-ComputerRestorePoint -ErrorAction Stop)
        $beforeQueryOk = $true
    }
    catch {
        try { $beforePoints = @(Get-ComputerRestorePoint -ErrorAction SilentlyContinue); $beforeQueryOk = $true } catch { $beforeQueryOk = $false }
    }
    if (-not $beforeQueryOk) {
        return (New-HandlerResult -State 'no instalado' -Detail 'Rama One-Core-API abortada: no se pudo consultar el estado previo de puntos de restauración. No se instaló nada.' -Warning $true)
    }
    $beforeSeqs = @{}
    foreach ($p in $beforePoints) { if ($null -ne $p -and $null -ne $p.SequenceNumber) { $beforeSeqs[[string]$p.SequenceNumber] = $true } }
    $createdBy = ''
    if ($null -ne $checkpoint) {
        try {
            Checkpoint-Computer -Description 'Win7 Revival - antes de One-Core-API' -RestorePointType 'MODIFY_SETTINGS' -ErrorAction Stop
            $createdBy = 'Checkpoint-Computer'
        }
        catch {
            Write-RevivalLog -Message ('  Checkpoint-Computer falló: ' + $_.Exception.Message) -Level 'WARN' -Quiet:$script:Quiet
        }
    }
    if (Test-RevivalStringEmpty $createdBy) {
        try {
            $sr = Get-WmiObject -Namespace 'root\default' -Class SystemRestore -ErrorAction Stop
            $ret = $sr.CreateRestorePoint('Win7 Revival - antes de One-Core-API', 12, 0)
            if ($ret -eq 0) { $createdBy = 'WMI SystemRestore.CreateRestorePoint' }
            else { Write-RevivalLog -Message ('  WMI CreateRestorePoint devolvió ' + $ret + '.') -Level 'WARN' -Quiet:$script:Quiet }
        }
        catch { Write-RevivalLog -Message ('  WMI CreateRestorePoint falló: ' + $_.Exception.Message) -Level 'WARN' -Quiet:$script:Quiet }
    }
    $newPoint = $null
    if (-not (Test-RevivalStringEmpty $createdBy)) {
        for ($attempt = 0; $attempt -lt 3; $attempt++) {
            $afterPoints = @()
            try { $afterPoints = @(Get-ComputerRestorePoint -ErrorAction SilentlyContinue) } catch { $afterPoints = @() }
            foreach ($p in $afterPoints) {
                if ($null -eq $p -or $null -eq $p.SequenceNumber) { continue }
                if (-not $beforeSeqs.ContainsKey([string]$p.SequenceNumber)) { $newPoint = $p; break }
            }
            if ($null -ne $newPoint) { break }
            Start-Sleep -Seconds 2
        }
    }
    if ($null -eq $newPoint) {
        return (New-HandlerResult -State 'no instalado' -Detail 'Rama One-Core-API abortada: no se pudo crear y verificar un nuevo punto de restauración (la Protección del sistema puede estar desactivada o aplicarse el límite de un punto por día). No se instaló ningún archivo de One-Core-API.' -Warning $true)
    }
    $rpSeq = [string]$newPoint.SequenceNumber
    Write-RevivalLog -Message ('  Punto de restauración verificado: secuencia ' + $rpSeq + ' (' + $createdBy + ').') -Level 'OK' -Quiet:$script:Quiet

    $payload = $files[0]
    $ext = [System.IO.Path]::GetExtension([string]$payload.Name).ToLowerInvariant()
    $oneDir = Join-Path (Get-RevivalToolsRoot) 'OneCoreAPI'
    $installerPath = ''
    $installerExt = $ext
    if ($ext -eq '.zip' -or $ext -eq '.7z') {
        $extractDir = Join-Path $oneDir 'Package'
        $ex = Expand-WithSevenZip -ArchivePath ([string]$payload.FullName) -Destination $extractDir -TimeoutSeconds 900
        if (-not $ex.Success) {
            return (New-HandlerResult -State 'no instalado' -Detail ('Punto de restauración ' + $rpSeq + ' creado, pero no se pudo extraer el paquete One-Core-API: ' + $ex.Message + ' No se instaló nada.') -ExitCode $ex.ExitCode -Warning $true)
        }
        $inst = Find-FileUnderRoot -Root $extractDir -Pattern 'One-Core-API*Pack*.exe'
        if ($null -eq $inst) { $inst = Find-FileUnderRoot -Root $extractDir -Pattern 'One-Core-API*.exe' }
        if ($null -eq $inst) { $inst = Find-FileUnderRoot -Root $extractDir -Pattern 'One-Core-API*.msi' }
        if ($null -eq $inst) { $inst = Find-FileUnderRoot -Root $extractDir -Pattern 'OneCoreAPI*.exe' }
        if ($null -eq $inst) {
            return (New-HandlerResult -State 'no instalado' -Detail ('Punto de restauración ' + $rpSeq + ' creado y paquete extraído en ' + $extractDir + ', pero no se localizó un instalador One-Core-API-Pack.exe/.msi; no se ejecutó nada.') -Warning $true)
        }
        $installerPath = [string]$inst.FullName
        $installerExt = [System.IO.Path]::GetExtension($installerPath).ToLowerInvariant()
    }
    elseif ($ext -eq '.exe' -or $ext -eq '.msi') {
        $installerPath = [string]$payload.FullName
    }
    else {
        return (New-HandlerResult -State 'no instalado' -Detail ('Punto de restauración ' + $rpSeq + ' creado, pero el formato de payload One-Core-API no está soportado (' + $ext + '); no se ejecutó nada.') -Warning $true)
    }

    $silentArgs = [string]$App.silentArgs
    $codes = @(Get-AppSuccessCodes -App $App)
    if (-not (Test-RevivalStringEmpty $silentArgs)) {
        $run = $null
        if ($installerExt -eq '.msi') {
            $msiArgs = '/i "' + $installerPath + '" ' + $silentArgs
            $run = Invoke-InstallerProcess -FilePath (Get-MsiexecPath) -Arguments $msiArgs -TimeoutSeconds 1800 -SuccessCodes $codes -Label 'One-Core-API MSI'
        }
        else {
            $run = Invoke-InstallerProcess -FilePath $installerPath -Arguments $silentArgs -TimeoutSeconds 1800 -SuccessCodes $codes -Label 'One-Core-API'
        }
        if ($run.Success) {
            $pending = (Test-RevivalRebootPending) -or $run.RebootRequired
            return (New-HandlerResult -State 'instalado' -Detail ('Punto de restauración ' + $rpSeq + ' verificado. One-Core-API instalado con código ' + $run.ExitCode + '; rama experimental, revise el equipo tras reiniciar.') -ExitCode $run.ExitCode -RebootRequired $pending)
        }
        return (New-HandlerResult -State 'no instalado' -Detail ('Punto de restauración ' + $rpSeq + ' verificado, pero el instalador One-Core-API falló con código ' + $run.ExitCode + '.') -ExitCode $run.ExitCode -Warning $true)
    }

    if ($script:Quiet) {
        try {
            if (-not (Test-Path -LiteralPath $oneDir)) { [void][System.IO.Directory]::CreateDirectory($oneDir) }
            $staged = Join-Path $oneDir ('OneCoreAPI_Installer' + $installerExt)
            Copy-Item -LiteralPath $installerPath -Destination $staged -Force -ErrorAction Stop
            $launcher = Join-Path $oneDir 'Instalar_OneCoreAPI.cmd'
            $launchLines = @()
            $launchLines += '@echo off'
            $launchLines += 'setlocal'
            $launchLines += 'echo Instalador interactivo de One-Core-API (rama experimental Win7 Revival)'
            $launchLines += 'echo Se creo y verifico un punto de restauracion antes de este paso.'
            $launchLines += 'echo Siga el asistente. No se ejecuta ninguna instalacion silenciosa.'
            if ($installerExt -eq '.msi') {
                $launchLines += 'start "" msiexec.exe /i "%~dp0OneCoreAPI_Installer.msi"'
            }
            else {
                $launchLines += 'start "" "%~dp0OneCoreAPI_Installer.exe"'
            }
            $launchLines += 'pause'
            [System.IO.File]::WriteAllText($launcher, (($launchLines -join "`r`n") + "`r`n"), [System.Text.Encoding]::ASCII)
            return (New-HandlerResult -State 'requiere intervención' -Detail ('Punto de restauración ' + $rpSeq + ' creado y verificado. El paquete One-Core-API es un asistente interactivo sin argumentos silenciosos documentados; en modo -Quiet no se lanzó a ciegas. Se copió el instalador a ' + $staged + ' y se creó el lanzador guiado ' + $launcher + '.') -Warning $true)
        }
        catch {
            return (New-HandlerResult -State 'no instalado' -Detail ('Punto de restauración ' + $rpSeq + ' creado, pero no se pudo preparar el lanzador guiado de One-Core-API: ' + $_.Exception.Message) -Warning $true)
        }
    }
    # Modo no silencioso: asistente visible, después del punto de restauración verificado.
    Write-RevivalLog -Message '  One-Core-API no tiene argumentos silenciosos documentados en el catálogo; se abrirá su asistente interactivo visible. Complete el asistente para continuar.' -Level 'WARN' -Quiet:$script:Quiet
    $runInteractive = $null
    if ($installerExt -eq '.msi') {
        $runInteractive = Invoke-InstallerProcess -FilePath (Get-MsiexecPath) -Arguments ('/i "' + $installerPath + '"') -TimeoutSeconds 0 -SuccessCodes $codes -Visible -Label 'One-Core-API MSI interactivo'
    }
    else {
        $runInteractive = Invoke-InstallerProcess -FilePath $installerPath -Arguments '' -TimeoutSeconds 0 -SuccessCodes $codes -Visible -Label 'One-Core-API interactivo'
    }
    if ($runInteractive.Success) {
        $pending = (Test-RevivalRebootPending) -or $runInteractive.RebootRequired
        return (New-HandlerResult -State 'instalado' -Detail ('Punto de restauración ' + $rpSeq + ' verificado. Asistente One-Core-API finalizado con código ' + $runInteractive.ExitCode + '. Rama experimental: revise el equipo tras reiniciar.') -ExitCode $runInteractive.ExitCode -RebootRequired $pending)
    }
    return (New-HandlerResult -State 'no instalado' -Detail ('Punto de restauración ' + $rpSeq + ' verificado; el asistente One-Core-API terminó con código ' + $runInteractive.ExitCode + ' o fue cancelado.') -ExitCode $runInteractive.ExitCode -Warning $true)
}

# ======================================================================
# Inicio
# ======================================================================
$logFile = Initialize-RevivalLog -Name 'ModernEcosystem'
$platform = Get-RevivalPlatformInfo
$isAdmin = Test-RevivalAdministrator
$version = Get-RevivalModpackVersion
Write-RevivalLog -Message '============================================================' -Level 'STEP' -Quiet:$Quiet
Write-RevivalLog -Message ('Install-ModernEcosystem - ModPack Win7 x64 Revival v' + $version) -Level 'STEP' -Quiet:$Quiet
Write-RevivalLog -Message ('Plataforma: ' + $platform.Summary) -Quiet:$Quiet
if ($logFile) { Write-RevivalLog -Message ('Log: ' + $logFile) -Level 'DEBUG' -Quiet:$Quiet }

if ($DryRun) {
    Write-RevivalLog -Message 'MODO SIMULACIÓN (-DryRun): no se ejecutan instaladores, no se descargan archivos, no se escribe en registro, C:\RevivalTools ni Escritorio.' -Level 'WARN' -Quiet:$Quiet
    if (-not $platform.IsWin7Sp1X64) { Write-RevivalLog -Message 'La plataforma actual no es Windows 7 SP1 x64; la simulación continúa sólo con fines de prueba.' -Level 'WARN' -Quiet:$Quiet }
}
else {
    if (-not $isAdmin) {
        Write-RevivalLog -Message 'Se requieren permisos de Administrador para instalar el ecosistema moderno. Ejecute el ModPack desde Instalar_Win7_Revival_Mod.bat o eleve el Centro Win7 Revival.' -Level 'ERROR' -Quiet:$Quiet
        exit 2
    }
    if (-not $platform.IsWin7Sp1X64) {
        Write-RevivalLog -Message ('Install-ModernEcosystem está destinado a Windows 7 SP1 x64. Plataforma detectada: ' + $platform.Summary) -Level 'ERROR' -Quiet:$Quiet
        exit 3
    }
}

try {
    $catalog = Get-RevivalAppCatalog
    $script:Catalog = $catalog
    $settings = Get-RevivalSettings
    $script:Settings = $settings
    if (-not $catalog.Loaded) {
        Write-RevivalLog -Message ('No se pudo cargar el catálogo de aplicaciones: ' + $catalog.Error) -Level 'ERROR' -Quiet:$Quiet
        exit 4
    }
    Write-RevivalLog -Message ('Catálogo cargado: ' + @($catalog.Apps).Length + ' entradas desde ' + $catalog.Path + '.') -Quiet:$Quiet

    $allApps = @($catalog.Apps)
    $explicitApp = $null
    if ($script:ExplicitAppId) {
        $explicitApp = Get-RevivalAppById -Catalog $catalog -AppId $AppId
        if ($null -eq $explicitApp) {
            Write-RevivalLog -Message ('La aplicación solicitada no existe en el catálogo: ' + $AppId) -Level 'ERROR' -Quiet:$Quiet
            exit 1
        }
        Write-RevivalLog -Message ('Modo -AppId: sólo se procesará "' + $explicitApp.id + '" (' + $explicitApp.name + ').') -Quiet:$Quiet
    }

    # Selección de navegador: en ejecución completa se elige el predeterminado si tiene
    # payload; si no, la primera alternativa con payload; si ninguna, el predeterminado
    # se registra como ausente. En modo -AppId se procesa exactamente lo solicitado.
    $browserApps = @()
    foreach ($a in $allApps) { if ($a.alternativeGroup -eq 'browser') { $browserApps += $a } }
    $selectedBrowserId = ''
    if ($browserApps.Length -gt 0) {
        $preferredName = [string]$settings['defaultBrowser']
        $preferredApp = $null
        foreach ($b in $browserApps) {
            if ($b.id -ieq $preferredName -or $b.name -like ('*' + $preferredName + '*')) { $preferredApp = $b; break }
        }
        if ($null -eq $preferredApp) { $preferredApp = $browserApps[0] }
        $selectedBrowserId = [string]$preferredApp.id
        $prefFiles = @(Get-RevivalAppPayloadFiles -App $preferredApp)
        if ($prefFiles.Length -eq 0) {
            foreach ($b in $browserApps) {
                if ($b.id -eq $preferredApp.id) { continue }
                $altFiles = @(Get-RevivalAppPayloadFiles -App $b)
                if ($altFiles.Length -gt 0) { $selectedBrowserId = [string]$b.id; break }
            }
        }
        Write-RevivalLog -Message ('Selección de navegador para ejecución completa: ' + $selectedBrowserId + ' (defaultBrowser=' + $preferredName + ').') -Quiet:$Quiet
    }

    # Orden de procesamiento: niveles 1..4. 7-Zip (nivel 3) es una dependencia
    # de extraccion para Mesa3D (.7z, nivel 2) y navegadores portables (nivel 3),
    # por lo que se instala como bootstrap antes del nivel 1 si su payload esta
    # presente. El resto conserva estrictamente el orden de niveles.
    $orderedApps = @()
    if ($script:ExplicitAppId) {
        $orderedApps = @($explicitApp)
    }
    else {
        foreach ($a in $allApps) {
            if ($a.id -eq '7zip') { $orderedApps += $a; break }
        }
        for ($lvl = 1; $lvl -le 4; $lvl++) {
            $levelApps = @()
            foreach ($a in $allApps) { if ([int]$a.level -eq $lvl -and $a.id -ne '7zip') { $levelApps += $a } }
            $orderedApps += $levelApps
        }
    }

    foreach ($app in $orderedApps) {
        $script:DownloadedFiles = $null
        Write-RevivalLog -Message ('--- [' + $app.id + '] ' + $app.name + ' (nivel ' + $app.level + ') ---') -Level 'STEP' -Quiet:$Quiet

        if ($script:ExplicitAppId -eq $false -and $app.alternativeGroup -eq 'browser' -and $app.id -ne $selectedBrowserId) {
            Add-AppResult -Id ([string]$app.id) -Name ([string]$app.name) -Level ([int]$app.level) -State 'omitido' -Detail ('Alternativa de navegador no seleccionada; se procesó ' + $selectedBrowserId + '.')
            continue
        }

        if (-not (Test-RevivalAppConfigEnabled -App $app -Settings $settings)) {
            $opt = [string]$app.optionalByConfig
            $detail = 'Omitido por configuración: ' + $opt + ' no está activo en config\build.config.json.'
            if ($opt -eq 'enableExperimentalOneCoreApi') { $detail = 'Omitido: enableExperimentalOneCoreApi=false (rama experimental desactivada).' }
            Add-AppResult -Id ([string]$app.id) -Name ([string]$app.name) -Level ([int]$app.level) -State 'omitido' -Detail $detail
            if ($script:ExplicitAppId) { $script:HadFailure = $true }
            continue
        }

        $files = @(Get-RevivalAppPayloadFiles -App $app)
        if ($app.id -eq 'dotnet48') {
            $langExtra = @(Get-RevivalAppLanguagePackFiles -App $app)
            if ($files.Length -eq 0 -and $langExtra.Length -gt 0) { $files = @($langExtra[0]) }
            elseif ($langExtra.Length -gt 0 -and $files.Length -gt 0) { $files = @($files) + @($langExtra) }
        }

        if ($files.Length -eq 0) {
            $download = Get-RevivalAppDownloadPlan -App $app
            if ($download.CanDownload) {
                $fileName = [string]$app.downloadFileName
                if (Test-RevivalStringEmpty $fileName) {
                    try { $u = [System.Uri]$app.downloadUrl; $fileName = [System.IO.Path]::GetFileName($u.AbsolutePath) } catch { $fileName = '' }
                }
                if (Test-RevivalStringEmpty $fileName) { $fileName = ([string]$app.id) + '.bin' }
                $fileName = [regex]::Replace($fileName, '[^A-Za-z0-9._-]', '_')
                if ($script:DryRun) {
                    Add-AppResult -Id ([string]$app.id) -Name ([string]$app.name) -Level ([int]$app.level) -State 'simulado' -Detail ('No hay payload local; se descargaría ' + $fileName + ' desde ' + $app.downloadUrl + ' y se verificaría SHA-256 ' + $app.sha256 + ' antes de instalar. No se descargó nada en -DryRun.')
                    continue
                }
                $cacheDir = Join-Path (Get-RevivalToolsRoot) 'Cache\Downloads'
                try {
                    [void][System.IO.Directory]::CreateDirectory($cacheDir)
                    $dest = Join-Path $cacheDir $fileName
                    Write-RevivalLog -Message ('Descargando con verificación SHA-256: ' + $app.downloadUrl + ' -> ' + $dest) -Level 'INFO' -Quiet:$Quiet
                    $downloadedPath = Invoke-RevivalDownload -Uri $app.downloadUrl -Destination $dest -Sha256 $app.sha256
                    $fi = Get-Item -LiteralPath $downloadedPath
                    $script:DownloadedFiles = @((New-Object PSObject -Property @{ Name = $fi.Name; FullName = $fi.FullName; Length = $fi.Length; PatternIndex = 0; SearchRoot = $cacheDir }))
                    Write-RevivalLog -Message ('Descarga verificada correctamente: ' + $fi.Name) -Level 'OK' -Quiet:$Quiet
                }
                catch {
                    Add-AppResult -Id ([string]$app.id) -Name ([string]$app.name) -Level ([int]$app.level) -State 'no instalado' -Detail ('Falló la descarga verificada: ' + $_.Exception.Message) -ExitCode 1
                    $script:HadFailure = $true
                    continue
                }
            }
            else {
                $status = Get-RevivalAppUiStatus -App $app -Settings $settings
                Add-AppResult -Id ([string]$app.id) -Name ([string]$app.name) -Level ([int]$app.level) -State 'ausente' -Detail ($status.Text + ' ' + $status.Hint)
                if ($script:ExplicitAppId) { $script:HadFailure = $true }
                continue
            }
        }

        $handlerResult = $null
        try {
            $handlerType = [string]$app.installerType
            if ($handlerType -eq 'dotnet48') { $handlerResult = Install-DotNet48App -App $app }
            elseif ($handlerType -eq 'msu') { $handlerResult = Install-Wmf51App -App $app }
            elseif ($handlerType -eq 'directx') { $handlerResult = Install-DirectXApp -App $app }
            elseif ($handlerType -eq 'browser') { $handlerResult = Install-BrowserApp -App $app }
            elseif ($handlerType -eq 'mesa') { $handlerResult = Install-MesaApp -App $app }
            elseif ($handlerType -eq 'sumatra') { $handlerResult = Install-PortableUtility -App $app -PortableDirName 'SumatraPDF' -ExpectedNames @('SumatraPDF.exe', 'SumatraPDF*.exe') }
            elseif ($handlerType -eq 'mpchc') { $handlerResult = Install-PortableUtility -App $app -PortableDirName 'MPC-HC' -ExpectedNames @('mpc-hc64.exe', 'mpc-hc.exe', 'mpc-hc64_nvo.exe') }
            elseif ($handlerType -eq 'onecore') { $handlerResult = Install-OneCoreApp -App $app }
            elseif ($app.id -eq 'vxkex-next') { $handlerResult = Install-VxKexApp -App $app }
            elseif ($handlerType -eq 'guided') {
                $handlerResult = New-HandlerResult -State 'requiere intervención' -Detail ('La aplicación ' + $app.name + ' requiere instalación guiada; no se ejecutó en silencio.') -Warning $true
            }
            else {
                $payload = $null
                $candidates = @($files)
                if ($null -ne $script:DownloadedFiles -and @($script:DownloadedFiles).Length -gt 0) { $candidates = @($script:DownloadedFiles) }
                $payload = $candidates[0]
                $handlerResult = Install-GenericPackage -App $app -PayloadFile $payload -TimeoutSeconds 1800
            }
        }
        catch {
            $handlerResult = New-HandlerResult -State 'no instalado' -Detail ('Error no controlado durante la instalación: ' + $_.Exception.Message) -ExitCode 1 -Warning $true
        }

        if ($null -eq $handlerResult) {
            $handlerResult = New-HandlerResult -State 'no instalado' -Detail 'El manejador no devolvió resultado.' -ExitCode 1 -Warning $true
        }
        $state = [string]$handlerResult.State
        $detail = [string]$handlerResult.Detail
        $exitCode = [int]$handlerResult.ExitCode
        $rebootPending = [bool]$handlerResult.RebootRequired
        $warning = [bool]$handlerResult.Warning
        if ($rebootPending) {
            $detail = $detail + ' (Reinicio pendiente; el ModPack no reinicia automáticamente el equipo).'
        }
        if ($warning) { $script:HadWarning = $true }
        if ($state -eq 'no instalado') {
            $script:HadFailure = $true
        }
        elseif ($state -eq 'requiere intervención' -and $script:ExplicitAppId) {
            $script:HadFailure = $true
        }
        elseif ($state -eq 'requiere intervención') {
            $script:HadWarning = $true
        }
        if (-not $script:DryRun -and $state -eq 'ausente') { $script:HadIncomplete = $true }
        Add-AppResult -Id ([string]$app.id) -Name ([string]$app.name) -Level ([int]$app.level) -State $state -Detail $detail -ExitCode $exitCode
    }

    # Plantillas PWA: se generan siempre en una ejecución completa del nivel 3,
    # aunque no haya navegador moderno instalado (en ese caso sólo .url).
    if (-not $script:ExplicitAppId -and -not $script:PwaTemplatesCreated) {
        Invoke-PwaTemplates -BrowserExe '' -UserDataDir '' -Engine ''
    }

    $installedCount = 0
    $failedCount = 0
    $absentCount = 0
    $omittedCount = 0
    foreach ($r in $script:AppResults) {
        if ($r.State -eq 'instalado' -or $r.State -eq 'ya instalado') { $installedCount++ }
        elseif ($r.State -eq 'no instalado') { $failedCount++ }
        elseif ($r.State -eq 'ausente') { $absentCount++ }
        elseif ($r.State -eq 'omitido') { $omittedCount++ }
    }
    $pendingNow = Test-RevivalRebootPending
    $title = 'Resumen de Install-ModernEcosystem'
    if ($DryRun) { $title = 'Resumen SIMULADO de Install-ModernEcosystem' }
    Write-RevivalLog -Message ('========== ' + $title + ' ==========') -Level 'STEP' -Quiet:$Quiet
    foreach ($r in $script:AppResults) {
        Write-RevivalLog -Message ('  [' + $r.State.ToUpperInvariant() + '] ' + $r.Id + ': ' + $r.Detail) -Level 'INFO' -Quiet:$Quiet
    }
    Write-RevivalLog -Message ('Totales: instalados/ya instalados=' + $installedCount + '; no instalados=' + $failedCount + '; ausentes=' + $absentCount + '; omitidos=' + $omittedCount + '; reinicio pendiente=' + $pendingNow + '.') -Level 'STEP' -Quiet:$Quiet
    if ($pendingNow) {
        Write-RevivalLog -Message 'Hay un reinicio pendiente (p. ej. .NET Framework 4.8, WMF 5.1 o controladores). El ModPack NO reinició el equipo; reinicie manualmente cuando termine todo el proceso.' -Level 'WARN' -Quiet:$Quiet
    }
    if (-not $DryRun) {
        Write-RevivalLog -Message 'Recordatorio: la disponibilidad de uBlock Origin/Memory Saver/políticas depende de la versión del navegador y no se verificó abriéndolo. No se descargaron binarios sin SHA-256.' -Level 'INFO' -Quiet:$Quiet
    }
    if ($logFile) { Write-RevivalLog -Message ('Log: ' + $logFile) -Level 'INFO' -Quiet:$Quiet }
    if ($script:HadFailure) { exit 1 }
    if (-not $DryRun -and $script:HadIncomplete) {
        Write-RevivalLog -Message 'RESULTADO INCOMPLETO (código 5): faltan payloads de uno o más componentes esperados. No se declara instalado el ecosistema moderno completo.' -Level 'WARN' -Quiet:$Quiet
        exit 5
    }
    exit 0
}
catch {
    Write-RevivalLog -Message ('Install-ModernEcosystem: error fatal no controlado: ' + $_.Exception.Message) -Level 'ERROR' -Quiet:$Quiet
    if ($logFile) { Write-RevivalLog -Message ('Log: ' + $logFile) -Level 'ERROR' -Quiet:$Quiet }
    exit 4
}
