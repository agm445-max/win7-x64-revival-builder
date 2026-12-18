#requires -Version 5.1
<#
.SYNOPSIS
    Orquestador maestro de Win7-x64-Revival-Builder.
.DESCRIPTION
    Construye el Artefacto 1 (ISO Core) y/o el Artefacto 2 (ModPack) encadenando
    los scripts numerados. El estado de las imagenes vive en work\build_state.json
    y los montajes en work\mount_*.

    -Target All (predeterminado) construye Core y ModPack. El ModPack se empaqueta
    antes de compilar la ISO para incluirlo en BUILD_REPORT.md.
    -Target Core solo construye la ISO Core (requiere Administrador).
    -Target ModPack solo empaqueta el ModPack (no requiere Administrador).

    Los flags -SkipSimplix, -SkipMissingDrivers y -AllowIncomplete son SOLO para
    desarrollo/QA: permiten continuar con insumos ausentes y el reporte marca el
    artefacto como incompleto. Nunca se presentan como un Core parcheado final.
.EXAMPLE
    # Como Administrador, con todos los insumos en sources\:
    .\build.ps1 -Target All
.EXAMPLE
    # Empaquetar solo el ModPack (funciona sin elevacion; avisa de payloads ausentes):
    .\build.ps1 -Target ModPack
.EXAMPLE
    # Inspeccionar patrones de error de un esquema de QA sin lanzar VM:
    .\scripts\08_test_vm.ps1 -VmEngine auto -Scenario both -PrepareOnly
#>
[CmdletBinding()]
param(
    [ValidateSet('All', 'Core', 'ModPack')]
    [string]$Target = 'All',
    [ValidateSet('All', 'Prepare', 'Updates', 'Drivers', 'Optimize', 'Hardening')]
    [string]$From = 'All',
    [string]$SourceIso = '',
    [string]$OscdimgPath = '',
    [switch]$SkipUnattend,
    [switch]$IncludeLanInSetup,
    [switch]$SkipMissingDrivers,
    [switch]$SkipSimplix,
    [switch]$AllowIncomplete,
    [switch]$SkipZip,
    [switch]$SkipHashesInModPack,
    [switch]$RunQA,
    [switch]$HeadlessQA
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'scripts\00_common.ps1')

Initialize-RevivalLog -Name 'build' | Out-Null
$logFile = Get-RevivalLogFile
$root = $script:RevivalRoot
$startedAt = Get-Date
$result = [ordered]@{
    target = $Target
    startedAt = (Get-RevivalUtcTimestamp)
    host = [ordered]@{ user = [Security.Principal.WindowsIdentity]::GetCurrent().Name; isAdmin = (Test-IsAdministrator); powerShell = $PSVersionTable.PSVersion.ToString() }
    stages = New-Object System.Collections.Generic.List[object]
    coreOk = $false
    modpackOk = $false
    isoBuilt = $false
    qa = ''
    warnings = New-Object System.Collections.Generic.List[string]
}
$coreStarted = $false
$coreSucceeded = $false
$exitCode = 1

function Add-BuildStageResult {
    param([string]$Stage, [string]$Status, [string]$Detail = '', [double]$Seconds = 0)
    $result.stages.Add([ordered]@{ stage = $Stage; status = $Status; detail = $Detail; seconds = [math]::Round($Seconds, 2) })
}

function Invoke-RevivalStage {
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][string]$RelativeScript,
        [hashtable]$Parameters = @{}
    )
    $path = Join-Path $root $RelativeScript
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw ('No existe el script de fase: ' + $path) }
    Write-SectionBanner ('ETAPA ' + $Name + ' -> ' + $RelativeScript)
    $watch = [Diagnostics.Stopwatch]::StartNew()
    try {
        # Las fases pueden devolver objetos de resumen ademas de escribir logs.
        # Se descarta su salida de exito para que el valor de retorno de esta
        # funcion sea exclusivamente el booleano de exito/fallo.
        if ($Parameters.Count -gt 0) { $null = & $path @Parameters }
        else { $null = & $path }
        $watch.Stop()
        Add-BuildStageResult -Stage $Name -Status 'ok' -Seconds $watch.Elapsed.TotalSeconds
        Write-Log ('Etapa ' + $Name + ' finalizada en ' + [math]::Round($watch.Elapsed.TotalSeconds, 1) + ' s.') 'OK'
        return $true
    }
    catch {
        $watch.Stop()
        $msg = $_.Exception.Message
        Add-BuildStageResult -Stage $Name -Status 'error' -Detail $msg -Seconds $watch.Elapsed.TotalSeconds
        Write-Log ('Etapa ' + $Name + ' FALLO: ' + $msg) 'ERROR'
        return $false
    }
}

try {
    Write-SectionBanner ('WIN7-X64-REVIVAL-BUILDER ' + 'v1' + ' | Target=' + $Target + ' | From=' + $From)
    $cfg = Get-RevivalConfig
    Write-Log ('Proyecto: ' + $cfg.projectName + ' v' + $cfg.version + ' | Perfil: ' + $cfg.profile + ' | Edicion: ' + $cfg.targetEdition + ' | Arquitectura: ' + $cfg.architecture)
    Write-Log ('Host: ' + $result.host.user + ' | Admin: ' + $result.host.isAdmin + ' | PowerShell: ' + $result.host.powershell + ' | Log: ' + $logFile)

    # Validacion de configuracion (falla antes de tocar imagenes).
    foreach ($json in @('config\services.profile.json', 'config\features.remove.json', 'config\telemetry.blocklist.json', 'config\compatible_apps.json', 'config\checksums.manifest.json')) {
        [void](Read-RevivalJson -Path (Join-Path $root $json))
    }
    if ($cfg.architecture -ne 'amd64') { throw 'build.config.json debe usar architecture=amd64.' }
    $servicesConfig = Read-RevivalJson -Path (Join-Path $root 'config\services.profile.json')
    $profile = $servicesConfig.profiles.PSObject.Properties[$cfg.profile]
    if ($null -eq $profile) { throw ('El perfil "' + $cfg.profile + '" no existe en config\services.profile.json.') }
    if (-not ($PSVersionTable.PSVersion.Major -ge 5 -and $PSVersionTable.PSVersion.Minor -ge 1)) { throw 'El host de compilacion requiere Windows PowerShell 5.1 o superior.' }

    try {
        $integrity = Test-FileIntegrity
        if ($integrity.Entries -eq 0) {
            Write-Log 'checksums.manifest.json no declara paquetes externos; la verificacion de hashes de insumos esta pendiente. No se asume integridad.' 'WARN'
            $result.warnings.Add('Sin hashes de paquetes externos declarados en checksums.manifest.json.')
        }
        elseif (-not $integrity.AllValid) {
            $bad = @($integrity.Results | Where-Object { $_.Status -notin @('valid', 'optional-missing') } | ForEach-Object { $_.Path + ' (' + $_.Status + ')' })
            throw ('Integridad de insumos fallida: ' + ($bad -join '; '))
        }
        else { Write-Log ('Integridad SHA-256 verificada para ' + $integrity.Checked + ' archivo(s).') 'OK' }
    }
    catch { throw ('Preflight de integridad: ' + $_.Exception.Message) }

    $wantsCore = ($Target -eq 'All' -or $Target -eq 'Core')
    $wantsModpack = ($Target -eq 'All' -or $Target -eq 'ModPack')

    if ($From -ne 'All' -and (-not $wantsCore)) {
        Write-Log ('-From=' + $From + ' se ignora porque Target=' + $Target + ' no construye el Core.') 'WARN'
    }
    if ($SkipSimplix -or $SkipMissingDrivers -or $AllowIncomplete) {
        Write-Log 'MODO DESARROLLO/QA: hay omisiones solicitadas; el resultado no puede declararse como Core final completo.' 'WARN'
        $omit = @()
        if ($SkipSimplix) { $omit += '-SkipSimplix' }
        if ($SkipMissingDrivers) { $omit += '-SkipMissingDrivers' }
        if ($AllowIncomplete) { $omit += '-AllowIncomplete' }
        $result.warnings.Add('Ejecucion con omisiones de desarrollo: ' + ($omit -join ' '))
    }

    if ($wantsCore) {
        if (-not (Test-IsAdministrator)) { throw 'Target Core/All requiere ejecutar build.ps1 en Windows PowerShell como Administrador.' }
        $coreStarted = $true
        $order = @('Prepare', 'Updates', 'Drivers', 'Optimize', 'Hardening')
        $startIndex = 0
        if ($From -ne 'All') {
            $idx = [Array]::IndexOf($order, $From)
            if ($idx -lt 0) { $idx = 0 }
            $startIndex = $idx
            if ($From -ne 'Prepare') { Write-Log ('Reanudacion desde ' + $From + ': se omite la preparacion y se asume que los montajes/estado previos son validos.') 'WARN' }
        }
        $coreOk = $true
        for ($i = $startIndex; $i -lt $order.Count; $i++) {
            $stageName = $order[$i]
            $scriptRel = ''
            $stageParams = @{}
            switch ($stageName) {
                'Prepare' { $scriptRel = 'scripts\01_prepare_env.ps1'; if ($SourceIso) { $stageParams['SourceIso'] = $SourceIso }; if ($OscdimgPath) { $stageParams['OscdimgPath'] = $OscdimgPath }; if ($SkipUnattend) { $stageParams['SkipUnattend'] = $true } }
                'Updates' { $scriptRel = 'scripts\02_integrate_updates.ps1'; if ($SkipSimplix) { $stageParams['SkipSimplix'] = $true } }
                'Drivers' { $scriptRel = 'scripts\03_inject_drivers_boot.ps1'; if ($IncludeLanInSetup) { $stageParams['IncludeLanInSetup'] = $true }; if ($SkipMissingDrivers) { $stageParams['SkipMissingDrivers'] = $true }; if ($SkipMissingDrivers -or $AllowIncomplete) { $stageParams['AllowMissingNvmePackage'] = $true } }
                'Optimize' { $scriptRel = 'scripts\04_debloat_optimize.ps1' }
                'Hardening' { $scriptRel = 'scripts\05_security_hardening.ps1' }
            }
            if (-not (Invoke-RevivalStage -Name $stageName -RelativeScript $scriptRel -Parameters $stageParams)) { $coreOk = $false; break }
        }
        $result.coreOk = $coreOk
    }

    if ($wantsModpack) {
        $mpArgs = @{}
        if ($SkipZip) { $mpArgs['SkipZip'] = $true }
        if ($SkipHashesInModPack) { $mpArgs['SkipHash'] = $true }
        $result.modpackOk = Invoke-RevivalStage -Name 'ModPack' -RelativeScript 'scripts\06_build_modpack.ps1' -Parameters $mpArgs
    }

    if ($wantsCore -and $coreOk) {
        $isoArgs = @{}
        if ($OscdimgPath) { $isoArgs['OscdimgPath'] = $OscdimgPath }
        if ($AllowIncomplete) { $isoArgs['AllowIncomplete'] = $true }
        $result.isoBuilt = Invoke-RevivalStage -Name 'ISO' -RelativeScript 'scripts\07_build_iso.ps1' -Parameters $isoArgs
        $coreSucceeded = [bool]$result.isoBuilt
        $result.coreOk = $coreSucceeded
    }
    elseif ($wantsModpack -and -not $wantsCore) {
        $coreSucceeded = [bool]$result.modpackOk
    }
    else {
        Write-Log 'No se compila la ISO porque una fase Core anterior fallo. Se conservan los logs y work\ para diagnostico.' 'WARN'
        if ($result.modpackOk) { $coreSucceeded = $false }
    }

    if ($RunQA) {
        if (-not $result.isoBuilt) { Write-Log 'QA solicitado pero no hay ISO recien construida; se omite.' 'WARN'; $result.qa = 'skipped-no-iso' }
        else {
            try {
                $qaParams = @{ VmEngine = ([string]$cfg.vmEngine); Run = $true }
                if ($HeadlessQA) { $qaParams['Headless'] = $true }
                if (Invoke-RevivalStage -Name 'QA' -RelativeScript 'scripts\08_test_vm.ps1' -Parameters $qaParams) { $result.qa = 'completed-see-qa-report' }
                else { $result.qa = 'failed-see-log' }
            }
            catch { Write-Log ('QA no pudo ejecutarse: ' + $_.Exception.Message) 'WARN'; $result.qa = 'error' }
        }
    }

    $ok = $false
    if ($Target -eq 'ModPack') { $ok = [bool]$result.modpackOk }
    elseif ($Target -eq 'Core') { $ok = [bool]$result.isoBuilt }
    else { $ok = ([bool]$result.coreOk -and [bool]$result.modpackOk) }
    $exitCode = 1
    if ($ok) { $exitCode = 0 }
}
catch {
    Write-Log ('ERROR GENERAL: ' + $_.Exception.Message) 'ERROR'
    Add-BuildStageResult -Stage 'orquestador' -Status 'error' -Detail $_.Exception.Message
    $exitCode = 1
}
finally {
    if ($coreStarted -and -not $coreSucceeded -and (Test-IsAdministrator)) {
        Write-Log 'Limpiando montajes WIM pendientes en modo Discard...' 'WARN'
        try { Close-RevivalMountedImages }
        catch { Write-Log ('Limpieza final incompleta: ' + $_.Exception.Message) 'ERROR' }
    }
    $result.finishedAt = Get-RevivalUtcTimestamp
    $result.elapsedSeconds = [math]::Round(((Get-Date) - $startedAt).TotalSeconds, 1)
    $result.exitCode = $exitCode
    $result.stages = @($result.stages.ToArray())
    $result.warnings = @($result.warnings.ToArray())
    try {
        $summaryPath = Join-Path $root 'logs\last_build_summary.json'
        [System.IO.File]::WriteAllText($summaryPath, ($result | ConvertTo-Json -Depth 8), (New-Object System.Text.UTF8Encoding($false)))
    }
    catch { Write-Log ('No se pudo escribir el resumen del build: ' + $_.Exception.Message) 'WARN' }
    Write-SectionBanner ('RESULTADO FINAL: ' + $(if ($exitCode -eq 0) { 'COMPLETADO' } else { 'FALLIDO / INCOMPLETO' }) + ' | Target=' + $Target)
    foreach ($s in @($result.stages)) { Write-Log ('  ' + $s.stage + ': ' + $s.status + ' (' + $s.seconds + ' s) ' + $s.detail) $(if ($s.status -eq 'ok') { 'OK' } else { 'ERROR' }) }
    Write-Log ('Resumen JSON: ' + (Join-Path $root 'logs\last_build_summary.json'))
}
exit $exitCode
