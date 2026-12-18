#requires -Version 2.0
<#
.SYNOPSIS
    Deshabilita en vivo las tareas conocidas de telemetria/GWX/EOS (PowerShell 2.0).
.DESCRIPTION
    Lo invoca SetupComplete.cmd como SYSTEM antes del primer inicio de sesion, de
    modo que el Core congele tambien estas tareas aunque el ModPack nunca se aplique.
    Solo consulta/cambia tareas de una lista cerrada y GWX/GWXTriggers bajo la
    carpeta Setup de Microsoft. Las ausentes se ignoran; nunca toca otras tareas.
    schtasks.exe forma parte de Windows 7; no se modifica TaskCache a mano.
#>

$ErrorActionPreference = 'Continue'
$schtasks = Join-Path $env:SystemRoot 'System32\schtasks.exe'
$failed = 0
$disabled = 0
$alreadyDisabledOrUnchanged = 0
$found = 0

if (-not (Test-Path -LiteralPath $schtasks -PathType Leaf)) {
    Write-Output 'WARN: no se encontro schtasks.exe; no se revisaron tareas.'
    exit 0
}

function Invoke-Schtasks {
    param([string[]]$Arguments)
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $lines = @()
    $code = 1
    try {
        $raw = & $schtasks @Arguments 2>&1
        $code = $LASTEXITCODE
        foreach ($item in @($raw)) { if ($null -ne $item) { $lines += [string]$item } }
    }
    catch {
        $lines += $_.Exception.Message
        $code = 1
    }
    finally { $ErrorActionPreference = $previous }
    return (New-Object PSObject -Property @{ ExitCode = [int]$code; Output = @($lines); Success = ([int]$code -eq 0) })
}

$staticTasks = @(
    '\Microsoft\Windows\Setup\EOSNotify',
    '\Microsoft\Windows\Setup\EOSNotify2',
    '\Microsoft\Windows\Setup\SipNotify',
    '\Microsoft\Windows\Application Experience\AitAgent',
    '\Microsoft\Windows\Application Experience\ProgramDataUpdater',
    '\Microsoft\Windows\Application Experience\Microsoft Compatibility Appraiser',
    '\Microsoft\Windows\Customer Experience Improvement Program\Consolidator',
    '\Microsoft\Windows\Customer Experience Improvement Program\KernelCeipTask',
    '\Microsoft\Windows\Customer Experience Improvement Program\UsbCeip',
    '\Microsoft\Windows\Autochk\Proxy',
    '\Microsoft\Windows\DiskDiagnostic\Microsoft-Windows-DiskDiagnosticDataCollector',
    '\Microsoft\Windows\Windows Error Reporting\QueueReporting'
)

$candidates = @()
$listing = Invoke-Schtasks -Arguments @('/Query', '/FO', 'CSV', '/NH')
if ($listing.Success) {
    foreach ($line in @($listing.Output)) {
        $taskName = ''
        if ([string]$line -match '^"([^"]+)"') { $taskName = $Matches[1] }
        elseif ([string]$line -match '^([^,]+),') { $taskName = $Matches[1].Trim('"') }
        if ($taskName -and $taskName -match '(?i)^\\Microsoft\\Windows\\Setup\\(gwx|GWXTriggers)\\') {
            $candidates += $taskName
        }
    }
}
else {
    Write-Output ('WARN: schtasks /Query devolvio codigo ' + [string]$listing.ExitCode + '; se probaran solo las rutas conocidas.')
}
foreach ($t in $staticTasks) { $candidates += $t }

$seen = @{}
foreach ($task in $candidates) {
    $key = ([string]$task).ToLowerInvariant()
    if ($seen.ContainsKey($key)) { continue }
    $seen[$key] = $true

    $query = Invoke-Schtasks -Arguments @('/Query', '/TN', [string]$task)
    if (-not $query.Success) { continue }
    $found++
    $change = Invoke-Schtasks -Arguments @('/Change', '/TN', [string]$task, '/DISABLE')
    if ($change.Success) {
        $disabled++
        Write-Output ('OK: tarea deshabilitada: ' + [string]$task)
    }
    elseif (($change.Output -join ' ') -match '(?i)already|ya est.|j. desabilitada') {
        $alreadyDisabledOrUnchanged++
        Write-Output ('INFO: tarea ya deshabilitada: ' + [string]$task)
    }
    else {
        $failed++
        Write-Output ('WARN: no se pudo deshabilitar ' + [string]$task + ' (codigo ' + [string]$change.ExitCode + '): ' + (($change.Output | Select-Object -Last 2) -join ' | '))
    }
}

Write-Output ('Resumen tareas telemetria/GWX/EOS: encontradas=' + [string]$found + '; deshabilitadas=' + [string]$disabled + '; fallidas=' + [string]$failed + '; ya deshabilitadas=' + [string]$alreadyDisabledOrUnchanged + '.')
exit 0
