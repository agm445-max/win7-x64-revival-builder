#requires -Version 2.0
<#
.SYNOPSIS
    Prepara SDIO x64 (Snappy Driver Installer Origin) y DriverPacks offline.
.DESCRIPTION
    Copia el contenido de payloads\SDIO a C:\RevivalTools\SDIO preservando
    subcarpetas (ejecutable, indexes y DriverPacks). No descarga nada.
    Detecta el ejecutable x64 por patrones y valida su cabecera PE x64.
    Sin -Launch sólo prepara y devuelve la ruta en el registro.
    Con -Launch abre SDIO para escanear GPU/Audio/Chipset/Wi-Fi/Chromebook.
    En modo interactivo (sin -Quiet ni -NoPrompt) ofrece abrirlo tras copiar.
    Códigos: 0 OK; 1 error; 2 requiere admin; 3 plataforma no soportada;
    4 error fatal; 10 payload SDIO ausente o sin ejecutable x64 válido.
#>
[CmdletBinding()]
param(
    [switch]$Launch,
    [switch]$Quiet,
    [switch]$DryRun,
    [switch]$NoPrompt
)

$ErrorActionPreference = 'Stop'
$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $scriptDir 'lib\Revival.Common.ps1')
. (Join-Path $scriptDir 'lib\Revival.ModernApps.ps1')

function Get-SDIOInventory {
    param([string]$SourceRoot)
    $inventory = New-Object PSObject -Property @{
        SourceExists = $false
        Files = @()
        TotalBytes = 0
        FileCount = 0
        DriverPackCount = 0
        IndexFileCount = 0
        Executable = $null
        ExecutableArch = ''
        ExecutableRelative = ''
        Rejected = @()
    }
    if (-not (Test-Path -LiteralPath $SourceRoot)) { return $inventory }
    $inventory.SourceExists = $true
    $allFiles = @(Get-ChildItem -LiteralPath $SourceRoot -Recurse -Force -ErrorAction SilentlyContinue | Where-Object { -not $_.PSIsContainer })
    $inventory.Files = @($allFiles)
    $total = 0.0
    $dp = 0
    $idx = 0
    foreach ($file in $allFiles) {
        if ($file.Name -eq '.gitkeep' -or $file.Name -eq 'Thumbs.db') { continue }
        $inventory.FileCount++
        $total += [double]$file.Length
        $lower = $file.Name.ToLowerInvariant()
        if ($lower.EndsWith('.7z') -or $lower.EndsWith('.zip') -or $lower.EndsWith('.rar') -or $file.FullName -match '(?i)\\drivers?\\') { $dp++ }
        if ($file.FullName -match '(?i)\\indexes?\\' -or $lower -like 'index*' -or $lower.EndsWith('.bin')) { $idx++ }
    }
    $inventory.TotalBytes = $total
    $inventory.DriverPackCount = $dp
    $inventory.IndexFileCount = $idx
    $patterns = @('SDIO*x64*.exe', 'SnappyDriverInstaller*x64*.exe', '*SDIO*64*.exe', 'SDIO*.exe', 'SnappyDriverInstaller*.exe', '*SDIO*.exe')
    $candidates = @(Find-RevivalPayloadFiles -SearchRoot $SourceRoot -Patterns $patterns -ExcludePatterns @('*uninstall*', '*setup*', '*installer*'))
    $sourceFull = [System.IO.Path]::GetFullPath($SourceRoot).TrimEnd('\')
    foreach ($candidate in $candidates) {
        $arch = Get-RevivalPEArchitecture -Path ([string]$candidate.FullName)
        $rel = ''
        $full = [System.IO.Path]::GetFullPath([string]$candidate.FullName)
        if ($full.Length -gt $sourceFull.Length) {
            $rel = $full.Substring($sourceFull.Length).TrimStart('\')
        }
        else { $rel = [string]$candidate.Name }
        if ($arch -eq 'x64') {
            if ($null -eq $inventory.Executable) {
                $inventory.Executable = $candidate
                $inventory.ExecutableArch = $arch
                $inventory.ExecutableRelative = $rel
            }
        }
        else {
            $inventory.Rejected += ([string]$candidate.Name + ' (' + $arch + ')')
        }
    }
    return $inventory
}

$logFile = Initialize-RevivalLog -Name 'Install-DriversSDIO'
$platform = Get-RevivalPlatformInfo
$isAdmin = Test-RevivalAdministrator
$version = Get-RevivalModpackVersion
$sourceRoot = Get-RevivalSdioRoot
$toolsRoot = Get-RevivalToolsRoot
$targetRoot = Join-Path $toolsRoot 'SDIO'
$targetExePath = ''

Write-RevivalLog -Message '============================================================' -Level 'STEP' -Quiet:$Quiet
Write-RevivalLog -Message ('Install-DriversSDIO - ModPack Win7 x64 Revival v' + $version) -Level 'STEP' -Quiet:$Quiet
Write-RevivalLog -Message ('Plataforma: ' + $platform.Summary) -Quiet:$Quiet
if ($logFile) { Write-RevivalLog -Message ('Log: ' + $logFile) -Level 'DEBUG' -Quiet:$Quiet }

if ($DryRun) {
    Write-RevivalLog -Message 'MODO SIMULACIÓN (-DryRun): no se crean carpetas, no se copian archivos y no se abre SDIO.' -Level 'WARN' -Quiet:$Quiet
    if (-not $platform.IsWin7Sp1X64) { Write-RevivalLog -Message 'La plataforma actual no es Windows 7 SP1 x64; la simulación continúa sólo con fines de prueba.' -Level 'WARN' -Quiet:$Quiet }
}
else {
    if (-not $isAdmin) {
        Write-RevivalLog -Message 'Se requieren permisos de Administrador para copiar SDIO en C:\RevivalTools\SDIO. Ejecute el ModPack desde Instalar_Win7_Revival_Mod.bat o eleve el Centro Win7 Revival.' -Level 'ERROR' -Quiet:$Quiet
        exit 2
    }
    if (-not $platform.IsWin7Sp1X64) {
        Write-RevivalLog -Message ('Install-DriversSDIO está destinado a Windows 7 SP1 x64. Plataforma detectada: ' + $platform.Summary) -Level 'ERROR' -Quiet:$Quiet
        exit 3
    }
}

try {
    $inventory = Get-SDIOInventory -SourceRoot $sourceRoot
    Write-RevivalLog -Message ('Origen de payloads SDIO: ' + $sourceRoot) -Quiet:$Quiet
    if (-not $inventory.SourceExists) {
        Write-RevivalLog -Message 'No existe la carpeta payloads\SDIO. SDIO y sus DriverPacks son un payload opcional: copie el ejecutable SDIO x64, la carpeta de índices y los DriverPacks offline en modpack\payloads\SDIO (o sources staging que el builder empaqueta en la raíz del ModPack).' -Level 'WARN' -Quiet:$Quiet
        Write-RevivalLog -Message 'No se descargó nada. Puede obtener SDIO y sus paquetes desde el proyecto Snappy Driver Installer Origin y colocarlos manualmente.' -Level 'WARN' -Quiet:$Quiet
        exit 10
    }

    $driverPackMB = 0.0
    foreach ($f in @($inventory.Files)) {
        $lname = $f.Name.ToLowerInvariant()
        if ($lname.EndsWith('.7z') -or $lname.EndsWith('.zip') -or $lname.EndsWith('.rar') -or $f.FullName -match '(?i)\\drivers?\\') { $driverPackMB += [double]$f.Length }
    }
    $driverPackMB = [Math]::Round($driverPackMB / 1MB, 1)
    $totalMB = [Math]::Round([double]$inventory.TotalBytes / 1MB, 1)
    Write-RevivalLog -Message ('Payload SDIO encontrado: ' + $inventory.FileCount + ' archivo(s), ' + $totalMB + ' MB; índices detectados: ' + $inventory.IndexFileCount + '; DriverPacks/archivos de drivers: ' + $inventory.DriverPackCount + ' (' + $driverPackMB + ' MB).') -Quiet:$Quiet
    foreach ($rejected in @($inventory.Rejected)) {
        Write-RevivalLog -Message ('Candidato SDIO descartado por no ser PE x64: ' + $rejected) -Level 'WARN' -Quiet:$Quiet
    }
    if ($null -eq $inventory.Executable) {
        Write-RevivalLog -Message 'No se encontró ningún ejecutable SDIO x64 válido en payloads\SDIO. Se esperaban nombres como SDIO_x64_*.exe o SnappyDriverInstaller_x64.exe con cabecera PE máquina 0x8664.' -Level 'WARN' -Quiet:$Quiet
        Write-RevivalLog -Message 'No se copió nada y SDIO no se abrió. Verifique que el payload sea la variante de 64 bits.' -Level 'WARN' -Quiet:$Quiet
        exit 10
    }

    $chosenRel = [string]$inventory.ExecutableRelative
    $targetExePath = Join-Path $targetRoot $chosenRel
    Write-RevivalLog -Message ('Ejecutable SDIO x64 detectado: ' + $inventory.Executable.Name + ' (' + $inventory.Executable.FullName + '); cabecera PE=' + $inventory.ExecutableArch + '.') -Quiet:$Quiet
    Write-RevivalLog -Message ('Destino de la copia: ' + $targetRoot + '; ruta de ejecutable preparada: ' + $targetExePath) -Quiet:$Quiet

    if ($DryRun) {
        Write-RevivalLog -Message ('Se copiarían ' + $inventory.FileCount + ' archivo(s) (' + $totalMB + ' MB), preservando índices y DriverPacks, en ' + $targetRoot + '.') -Level 'INFO' -Quiet:$Quiet
        if ($Launch) { Write-RevivalLog -Message ('Se abriría SDIO desde ' + $targetExePath + ' para escanear GPU/Audio/Chipset/Wi-Fi/Chromebook.') -Level 'INFO' -Quiet:$Quiet }
        else { Write-RevivalLog -Message 'No se solicitó -Launch; en ejecución real sólo se prepararía la copia.' -Level 'INFO' -Quiet:$Quiet }
        Write-RevivalLog -Message ('Simulación completada. Ruta que quedaría disponible: ' + $targetExePath) -Level 'STEP' -Quiet:$Quiet
        exit 0
    }

    # ------------------------------------------------------------------
    # Copia real preservando estructura
    # ------------------------------------------------------------------
    if (-not (Test-Path -LiteralPath $targetRoot)) {
        [void][System.IO.Directory]::CreateDirectory($targetRoot)
    }
    $sourceFull = [System.IO.Path]::GetFullPath($sourceRoot).TrimEnd('\')
    $copied = 0
    $copyErrors = 0
    foreach ($file in @($inventory.Files)) {
        if ($file.Name -eq '.gitkeep' -or $file.Name -eq 'Thumbs.db') { continue }
        try {
            $full = [System.IO.Path]::GetFullPath([string]$file.FullName)
            $rel = $full.Substring($sourceFull.Length).TrimStart('\')
            $destination = Join-Path $targetRoot $rel
            $parent = Split-Path -Parent $destination
            if ($parent -and -not (Test-Path -LiteralPath $parent)) { [void][System.IO.Directory]::CreateDirectory($parent) }
            Copy-Item -LiteralPath $full -Destination $destination -Force -ErrorAction Stop
            $copied++
        }
        catch {
            $copyErrors++
            Write-RevivalLog -Message ('No se pudo copiar ' + [string]$file.FullName + ': ' + $_.Exception.Message) -Level 'WARN' -Quiet:$Quiet
        }
    }
    Write-RevivalLog -Message ('Archivos copiados a C:\RevivalTools\SDIO: ' + $copied + ' de ' + $inventory.FileCount + '; errores de copia: ' + $copyErrors + '. Índices y DriverPacks se copiaron sin modificar.') -Quiet:$Quiet

    $exitCode = 0
    if ($copyErrors -gt 0) {
        Write-RevivalLog -Message 'La copia terminó con errores parciales; revise las advertencias anteriores.' -Level 'WARN' -Quiet:$Quiet
        $exitCode = 1
    }
    if (-not (Test-Path -LiteralPath $targetExePath)) {
        Write-RevivalLog -Message ('No se encontró el ejecutable SDIO copiado en ' + $targetExePath + '. No se abrirá SDIO.') -Level 'ERROR' -Quiet:$Quiet
        exit 1
    }
    $targetArch = Get-RevivalPEArchitecture -Path $targetExePath
    if ($targetArch -ne 'x64') {
        Write-RevivalLog -Message ('El ejecutable copiado en ' + $targetExePath + ' no pasó la verificación PE x64 (resultado: ' + $targetArch + '). No se abrirá.') -Level 'ERROR' -Quiet:$Quiet
        exit 1
    }

    # ------------------------------------------------------------------
    # Oferta interactiva / lanzamiento
    # ------------------------------------------------------------------
    $shouldLaunch = [bool]$Launch
    if (-not $shouldLaunch -and -not $Quiet -and -not $NoPrompt) {
        try {
            $answer = Read-Host '¿Desea abrir SDIO ahora para escanear GPU/Audio/Chipset/Wi-Fi/Chromebook? (S/N)'
            if ($null -ne $answer -and ([string]$answer).Trim() -match '(?i)^s') { $shouldLaunch = $true }
        }
        catch {
            Write-RevivalLog -Message 'No se pudo solicitar confirmación interactiva; SDIO queda preparado sin abrir.' -Level 'WARN' -Quiet:$Quiet
        }
    }
    if ($shouldLaunch) {
        try {
            Start-Process -FilePath $targetExePath -WorkingDirectory (Split-Path -Parent $targetExePath) -ErrorAction Stop
            Write-RevivalLog -Message 'SDIO se abrió. En SDIO seleccione el escaneo de GPU/Audio/Chipset/Wi-Fi/Chromebook y use los índices/DriverPacks offline de C:\RevivalTools\SDIO. Algunos controladores pueden requerir conexión o instalación manual.' -Level 'OK' -Quiet:$Quiet
        }
        catch {
            Write-RevivalLog -Message ('No se pudo abrir SDIO: ' + $_.Exception.Message) -Level 'ERROR' -Quiet:$Quiet
            exit 1
        }
    }
    else {
        Write-RevivalLog -Message ('SDIO preparado en ' + $targetExePath + '. No se abrió porque no se solicitó -Launch o la oferta no se aceptó.') -Level 'OK' -Quiet:$Quiet
    }
    Write-RevivalLog -Message ('Ruta de SDIO: ' + $targetExePath) -Level 'STEP' -Quiet:$Quiet
    if ($logFile) { Write-RevivalLog -Message ('Log: ' + $logFile) -Level 'INFO' -Quiet:$Quiet }
    exit $exitCode
}
catch {
    Write-RevivalLog -Message ('Install-DriversSDIO: error fatal no controlado: ' + $_.Exception.Message) -Level 'ERROR' -Quiet:$Quiet
    if ($logFile) { Write-RevivalLog -Message ('Log: ' + $logFile) -Level 'ERROR' -Quiet:$Quiet }
    exit 4
}
