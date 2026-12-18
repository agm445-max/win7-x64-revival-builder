#requires -Version 3.0
<#
.SYNOPSIS
    FASE 8: runner informativo de QA en VM (VirtualBox o QEMU) para la ISO Core y el ModPack.
.DESCRIPTION
    Genera SIEMPRE un informe JSON en -ReportDirectory\qa_report.json (por defecto C:\RevivalQA),
    incluso cuando el hipervisor o los insumos faltan: en ese caso los escenarios quedan "blocked"
    con errores concretos, nunca como aprobados.

    Modos:
      (sin -Run ni -PrepareOnly)  Comprobacion de viabilidad: valida ISO, ModPack, artefactos y detecta
                                  hipervisor. NO crea ni arranca ninguna VM. Estado "prepared" o "blocked".
      -PrepareOnly                Crea la(s) VM de prueba (disco virtual incluido) y las deja configuradas
                                  sin arrancar, para revision o arranque manual. Estado "prepared".
      -Run                        Ciclo real: crea la VM, la arranca con la ISO, observa, captura pantallas,
                                  intenta recuperar C:\RevivalQA\qa_guest.json por guestcontrol (solo
                                  VirtualBox, requiere Guest Additions + -GuestUser/-GuestPassword) y
                                  apaga la VM. Sin canal de invitado NO inventa metricas: los checks quedan
                                  null y el escenario termina "partial". Con -Cleanup elimina la VM creada
                                  por esta ejecucion al terminar; sin -Cleanup la conserva (apagada).
      -Run y -PrepareOnly son excluyentes: -PrepareOnly tiene prioridad de preparacion y no arranca.

    Escenarios: 2GB-Legacy-HDD (2 GB RAM, BIOS Legacy, disco SATA/HDD, NAT) y
                4GB-UEFI-NVMe (4 GB RAM, firmware UEFI, disco NVMe, NAT).

    Contrato del helper de invitado (lo aporta el lead; este script NO lo crea):
      - Debe existir en el invitado como C:\RevivalQA\Verify-Build.ps1 (PS 2.0 safe).
      - El host lo busca en core_postinstall\Verify-Build.ps1, modpack\Verify-Build.ps1,
        scripts\09_guest_verify.ps1 o scripts\Verify-Build.ps1 y, si hay guestcontrol con
        credenciales, lo copia a C:\RevivalQA\Verify-Build.ps1 antes de ejecutarlo.
      - Debe escribir C:\RevivalQA\qa_guest.json con esta forma minima:
          {
            "schemaVersion": 1,
            "generatedAt": "2026-01-01T00:00:00Z",
            "architecture": "64-bit",
            "bootTimeSeconds": 42.5 | null,
            "ramUsedMB60s": 812 | null,
            "checks": {
              "wuauservDisabled": true|false|null,
              "smb1Disabled": true|false|null,
              "tls12Https": true|false|null,
              "supermiumRuns": true|false|null,
              "vxkexRuns": true|false|null,
              "toolkitRuns": true|false|null
            },
            "observations": ["..."], "errors": ["..."]
          }
        El host solo acepta booleanos reales en checks; null significa "no medido". Un escenario
        pasa a "completed" solo si recupero el JSON, la arquitectura es 64-bit y los seis checks
        son booleanos (true o false). No existe un estado "PASS" fabricado: el runner no convierte
        metricas en un veredicto automatico de aprobacion.

    Codigo de salida: 0 cuando el informe qa_report.json se genero (aunque el estado global sea
    blocked o partial). Distinto de 0 solo ante argumentos invalidos o si no se pudo escribir el
    informe. El QA es informativo y no debe romper la compilacion.
.PARAMETER VmEngine
    auto (VirtualBox si esta disponible; si no QEMU), VirtualBox o QEMU.
.PARAMETER Scenario
    both, 2GB-Legacy-HDD o 4GB-UEFI-NVMe.
.PARAMETER ReportDirectory
    Directorio de informes y evidencias. Por defecto C:\RevivalQA. Si no se puede crear y se uso el
    valor por defecto, se usa work\qa como alternativa registrandolo en el informe.
.PARAMETER OutputRoot
    Raiz de artefactos de salida; por defecto <proyecto>\output.
.PARAMETER IsoPath
    ISO a probar; por defecto <OutputRoot>\Win7_x64_Revival_Core.iso.
.PARAMETER ModPackPath
    Carpeta o ZIP del ModPack; por defecto <OutputRoot>\Win7_x64_Revival_ModPack (o su .zip).
.PARAMETER PrepareOnly
    Crea las VMs y discos sin arrancarlas (VirtualBox: VBoxManage; QEMU: qemu-img). No requiere -Run.
.PARAMETER Run
    Ejecuta el ciclo real con arranque, observacion, capturas, intento de verificacion de invitado y apagado.
.PARAMETER Headless
    Arranque sin ventana (VirtualBox --type headless; QEMU -display none). Sin este switch se intenta GUI.
.PARAMETER Cleanup
    Elimina al final las VMs creadas por esta ejecucion (solo esas; nunca VMs ajenas). En -Run tambien
    se apagan; en -PrepareOnly/-Run con este switch se borran tras la preparacion/ejecucion.
.PARAMETER InstallTimeoutMinutes
    Espera maxima (minutos) cuando hay canal de invitado con credenciales (por defecto 60).
    Sin credenciales no se espera ese tiempo: se observa solo -BootObservationSeconds y se apaga.
.PARAMETER BootObservationSeconds
    Ventana de observacion por escenario cuando no hay canal de invitado (por defecto 120 s).
.PARAMETER ScreenshotIntervalSeconds
    Intervalo entre capturas (por defecto 60 s).
.PARAMETER MaxScreenshots
    Maximo de capturas por escenario (por defecto 30; 0 las desactiva).
.PARAMETER GuestWaitSeconds
    Intervalo entre intentos de guestcontrol (por defecto 20 s).
.PARAMETER GuestUser
    Usuario del invitado para VirtualBox guestcontrol (requiere Guest Additions y password).
.PARAMETER GuestPassword
    Password del invitado. Si se omite, se intenta leer REVIVAL_QA_GUEST_PASSWORD. Nunca se escribe en
    el informe ni en los logs.
.PARAMETER SkipHash
    Omite SHA-256 de ISO, artefactos install y ZIP del ModPack (el informe lo indica).
.NOTES
    No descarga hipervisores ni imagenes base. No modifica VMs existentes: los nombres son unicos
    (Win7Revival-QA-<escenario>-<fecha>-<pid>). Este runner no adjunta automaticamente el ModPack
    dentro de la VM; la aplicacion del ModPack en el invitado depende de que SetupComplete/FirstLogon
    o el operador lo ejecuten y de que Verify-Build.ps1 reporte los checks. Si no hay evidencia real,
    los campos quedan null.
#>
[CmdletBinding()]
param(
    [ValidateSet('auto', 'VirtualBox', 'QEMU')]
    [string]$VmEngine = 'auto',
    [ValidateSet('both', '2GB-Legacy-HDD', '4GB-UEFI-NVMe')]
    [string]$Scenario = 'both',
    [string]$ReportDirectory = 'C:\RevivalQA',
    [string]$OutputRoot = '',
    [string]$IsoPath = '',
    [string]$ModPackPath = '',
    [switch]$PrepareOnly,
    [switch]$Run,
    [switch]$Headless,
    [switch]$Cleanup,
    [ValidateRange(1, 1440)]
    [int]$InstallTimeoutMinutes = 60,
    [ValidateRange(0, 86400)]
    [int]$BootObservationSeconds = 120,
    [ValidateRange(1, 3600)]
    [int]$ScreenshotIntervalSeconds = 60,
    [ValidateRange(0, 500)]
    [int]$MaxScreenshots = 30,
    [ValidateRange(1, 600)]
    [int]$GuestWaitSeconds = 20,
    [string]$GuestUser = '',
    [string]$GuestPassword = '',
    [switch]$SkipHash
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '00_common.ps1')

$script:QaCheckNames = @('wuauservDisabled', 'smb1Disabled', 'tls12Https', 'supermiumRuns', 'vxkexRuns', 'toolkitRuns')
$script:Qa = $null
$script:QaReport = $null
$script:QaReportPath = $null
$script:QaQemuProcesses = @{}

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

function Write-JsonFileAtomic {
    param([string]$Path, [object]$Data)
    $parent = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
    $tmp = Join-Path $parent ((Split-Path -Leaf $Path) + '.' + $PID + '.tmp')
    $json = $Data | ConvertTo-Json -Depth 16
    Write-Utf8File -Path $tmp -Content ($json + [Environment]::NewLine)
    try {
        if (Test-Path -LiteralPath $Path) {
            try { [System.IO.File]::Replace($tmp, $Path, $null) }
            catch { Move-Item -LiteralPath $tmp -Destination $Path -Force }
        }
        else { Move-Item -LiteralPath $tmp -Destination $Path -Force }
    }
    finally {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
    }
}

function Get-RelativePathFromRoot {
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

function New-QaChecks {
    return [ordered]@{
        wuauservDisabled = $null
        smb1Disabled = $null
        tls12Https = $null
        supermiumRuns = $null
        vxkexRuns = $null
        toolkitRuns = $null
    }
}

function Get-QaScenarioSpecs {
    return @(
        [ordered]@{
            name = '2GB-Legacy-HDD'
            description = '2 GB de RAM, firmware Legacy BIOS, disco HDD sobre SATA/AHCI, red NAT'
            ramMB = 2048
            cpus = 2
            firmware = 'Legacy BIOS'
            firmwareVBox = 'bios'
            diskInterface = 'SATA'
            diskLabel = 'HDD (SATA/AHCI)'
            diskSizeGB = 40
        },
        [ordered]@{
            name = '4GB-UEFI-NVMe'
            description = '4 GB de RAM, firmware UEFI, disco NVMe, red NAT'
            ramMB = 4096
            cpus = 2
            firmware = 'UEFI'
            firmwareVBox = 'efi'
            diskInterface = 'NVMe'
            diskLabel = 'NVMe'
            diskSizeGB = 60
        }
    )
}

# ---------------------------------------------------------------------------
# Informe
# ---------------------------------------------------------------------------
function Update-QaSummary {
    if ($null -eq $script:QaReport) { return }
    $counts = [ordered]@{ total = 0; prepared = 0; running = 0; completed = 0; blocked = 0; partial = 0; skipped = 0; vmsCreated = 0; vmsStarted = 0; checksMeasured = 0; checksTrue = 0; checksFalse = 0; checksNull = 0 }
    $statuses = @()
    foreach ($sc in @($script:QaReport['scenarios'])) {
        $counts['total'] = [int]$counts['total'] + 1
        $st = [string]$sc['status']
        $statuses += $st
        if ($counts.Contains($st)) { $counts[$st] = [int]$counts[$st] + 1 }
        if ($sc['vm']['created']) { $counts['vmsCreated'] = [int]$counts['vmsCreated'] + 1 }
        if ($sc['vm']['started']) { $counts['vmsStarted'] = [int]$counts['vmsStarted'] + 1 }
        foreach ($n in $script:QaCheckNames) {
            $v = $sc['checks'][$n]
            if ($null -eq $v) { $counts['checksNull'] = [int]$counts['checksNull'] + 1 }
            elseif ([bool]$v) { $counts['checksMeasured'] = [int]$counts['checksMeasured'] + 1; $counts['checksTrue'] = [int]$counts['checksTrue'] + 1 }
            else { $counts['checksMeasured'] = [int]$counts['checksMeasured'] + 1; $counts['checksFalse'] = [int]$counts['checksFalse'] + 1 }
        }
    }
    $script:QaReport['summary'] = [ordered]@{
        counts = $counts
        total = [int]$counts['total']
        prepared = [int]$counts['prepared']
        running = [int]$counts['running']
        completed = [int]$counts['completed']
        blocked = [int]$counts['blocked']
        partial = [int]$counts['partial']
        skipped = [int]$counts['skipped']
        checksMeasured = [int]$counts['checksMeasured']
        checksTrue = [int]$counts['checksTrue']
        checksFalse = [int]$counts['checksFalse']
        checksNull = [int]$counts['checksNull']
        passClaimed = $false
        qaPassed = $false
    }
    $overall = 'blocked'
    if ($statuses.Count -gt 0) {
        $allCompleted = $true
        $allPrepared = $true
        $allBlocked = $true
        foreach ($s in $statuses) {
            if ($s -ne 'completed') { $allCompleted = $false }
            if ($s -ne 'prepared') { $allPrepared = $false }
            if ($s -ne 'blocked') { $allBlocked = $false }
        }
        if ($allCompleted) { $overall = 'completed' }
        elseif ($allPrepared) { $overall = 'prepared' }
        elseif ($allBlocked) { $overall = 'blocked' }
        else { $overall = 'partial' }
    }
    $script:QaReport['overallStatus'] = $overall
}

function Save-QaReport {
    if ($null -eq $script:QaReport -or -not $script:QaReportPath) { return }
    Update-QaSummary
    $script:QaReport['generatedAt'] = Get-RevivalUtcTimestamp
    try { Write-JsonFileAtomic -Path $script:QaReportPath -Data $script:QaReport }
    catch { Write-Log ('No se pudo escribir qa_report.json: ' + $_.Exception.Message) 'ERROR' }
}

# ---------------------------------------------------------------------------
# Deteccion de hipervisores
# ---------------------------------------------------------------------------
function Find-VBoxEngine {
    $searched = New-Object System.Collections.Generic.List[string]
    $candidates = New-Object System.Collections.Generic.List[string]
    $explicit = [Environment]::GetEnvironmentVariable('REVIVAL_VBOXMANAGE')
    if ($explicit) { $candidates.Add($explicit) }
    foreach ($n in @('VBOX_MSI_INSTALL_PATH', 'VBOX_INSTALL_PATH')) {
        $v = [Environment]::GetEnvironmentVariable($n)
        if ($v) { $candidates.Add((Join-Path $v 'VBoxManage.exe')) }
    }
    $cmd = Get-Command 'VBoxManage.exe' -ErrorAction SilentlyContinue
    if ($cmd) { $candidates.Add($cmd.Source) }
    $pf = [Environment]::GetEnvironmentVariable('ProgramFiles')
    $pf86 = [Environment]::GetEnvironmentVariable('ProgramFiles(x86)')
    if ($pf) { $candidates.Add((Join-Path $pf 'Oracle\VirtualBox\VBoxManage.exe')) }
    if ($pf86) { $candidates.Add((Join-Path $pf86 'Oracle\VirtualBox\VBoxManage.exe')) }
    $seen = @{}
    $found = ''
    foreach ($c in $candidates) {
        if ([string]::IsNullOrWhiteSpace($c)) { continue }
        try { $full = [System.IO.Path]::GetFullPath($c) } catch { continue }
        if ($seen.ContainsKey($full)) { continue }
        $seen[$full] = $true
        $searched.Add($full)
        if (Test-Path -LiteralPath $full -PathType Leaf) { $found = $full; break }
    }
    $obj = [ordered]@{ name = 'VirtualBox'; available = $false; path = $found; version = ''; majorVersion = 0; headlessPath = ''; candidates = @($searched.ToArray()); error = '' }
    if (-not $found) {
        $obj['error'] = 'No se encontro VBoxManage.exe (se busco en REVIVAL_VBOXMANAGE, VBOX_*_INSTALL_PATH, PATH y Oracle\VirtualBox).'
        return $obj
    }
    $res = Invoke-NativeCommand -FilePath $found -Arguments @('--version')
    if ($res.ExitCode -ne 0) {
        $obj['error'] = 'VBoxManage --version fallo (codigo ' + $res.ExitCode + '): ' + ((@($res.Output | Select-Object -Last 2)) -join ' | ')
        return $obj
    }
    $first = @($res.Output | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } | Select-Object -First 1)
    if ($first.Count -eq 0) { $obj['error'] = 'VBoxManage --version no devolvio version.'; return $obj }
    $version = ([string]$first[0]).Trim()
    $obj['version'] = $version
    $m = [regex]::Match($version, '^(\d+)\.')
    if ($m.Success) { $obj['majorVersion'] = [int]$m.Groups[1].Value }
    $hb = Join-Path (Split-Path -Parent $found) 'vboxheadless.exe'
    if (Test-Path -LiteralPath $hb -PathType Leaf) { $obj['headlessPath'] = $hb }
    $obj['available'] = $true
    return $obj
}

function Find-QemuEngine {
    $searched = New-Object System.Collections.Generic.List[string]
    $candidates = New-Object System.Collections.Generic.List[string]
    $qdir = [Environment]::GetEnvironmentVariable('QEMU_DIR')
    if ($qdir) { $candidates.Add((Join-Path $qdir 'qemu-system-x86_64.exe')) }
    $explicit = [Environment]::GetEnvironmentVariable('REVIVAL_QEMU')
    if ($explicit) { $candidates.Add($explicit) }
    $cmd = Get-Command 'qemu-system-x86_64.exe' -ErrorAction SilentlyContinue
    if ($cmd) { $candidates.Add($cmd.Source) }
    $pf = [Environment]::GetEnvironmentVariable('ProgramFiles')
    $pf86 = [Environment]::GetEnvironmentVariable('ProgramFiles(x86)')
    if ($pf) { $candidates.Add((Join-Path $pf 'qemu\qemu-system-x86_64.exe')) }
    if ($pf86) { $candidates.Add((Join-Path $pf86 'qemu\qemu-system-x86_64.exe')) }
    $candidates.Add('C:\qemu\qemu-system-x86_64.exe')
    $seen = @{}
    $found = ''
    foreach ($c in $candidates) {
        if ([string]::IsNullOrWhiteSpace($c)) { continue }
        try { $full = [System.IO.Path]::GetFullPath($c) } catch { continue }
        if ($seen.ContainsKey($full)) { continue }
        $seen[$full] = $true
        $searched.Add($full)
        if (Test-Path -LiteralPath $full -PathType Leaf) { $found = $full; break }
    }
    $obj = [ordered]@{ name = 'QEMU'; available = $false; path = $found; qemuImgPath = ''; version = ''; majorVersion = 0; qemuDir = ''; ovmfCode = ''; ovmfVars = ''; candidates = @($searched.ToArray()); error = '' }
    if (-not $found) {
        $obj['error'] = 'No se encontro qemu-system-x86_64.exe (se busco en QEMU_DIR, REVIVAL_QEMU, PATH, Program Files\qemu y C:\qemu).'
        return $obj
    }
    $obj['qemuDir'] = Split-Path -Parent $found
    $img = Join-Path $obj['qemuDir'] 'qemu-img.exe'
    if (-not (Test-Path -LiteralPath $img -PathType Leaf)) {
        $imgCmd = Get-Command 'qemu-img.exe' -ErrorAction SilentlyContinue
        if ($imgCmd) { $img = $imgCmd.Source }
    }
    if (-not (Test-Path -LiteralPath $img -PathType Leaf)) {
        $obj['error'] = 'Se encontro qemu-system-x86_64.exe pero falta qemu-img.exe; no se pueden crear discos qcow2.'
        return $obj
    }
    $obj['qemuImgPath'] = $img
    $res = Invoke-NativeCommand -FilePath $found -Arguments @('--version')
    if ($res.ExitCode -ne 0) {
        $obj['error'] = 'qemu-system-x86_64 --version fallo (codigo ' + $res.ExitCode + '): ' + ((@($res.Output | Select-Object -Last 2)) -join ' | ')
        return $obj
    }
    $first = @($res.Output | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } | Select-Object -First 1)
    if ($first.Count -eq 0) { $obj['error'] = 'qemu-system-x86_64 --version no devolvio version.'; return $obj }
    $version = ([string]$first[0]).Trim()
    $obj['version'] = $version
    $m = [regex]::Match($version, 'version\s+(\d+)\.')
    if ($m.Success) { $obj['majorVersion'] = [int]$m.Groups[1].Value }
    $share = Join-Path $obj['qemuDir'] 'share'
    if (Test-Path -LiteralPath $share -PathType Container) {
        $files = @(Get-ChildItem -LiteralPath $share -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $_.Extension -match '^\.(fd|bin)$' })
        foreach ($f in $files) {
            if (-not $obj['ovmfCode'] -and $f.Name -match '(?i)(ovmf|edk2).*x86_64.*code.*\.(fd|bin)$') { $obj['ovmfCode'] = $f.FullName }
        }
        if (-not $obj['ovmfCode']) {
            foreach ($f in $files) {
                if ($f.Name -match '(?i)^(ovmf.*\.(fd|bin)|edk2-x86_64-code\.fd)$') { $obj['ovmfCode'] = $f.FullName; break }
            }
        }
        foreach ($f in $files) {
            if (-not $obj['ovmfVars'] -and $f.Name -match '(?i)(ovmf|edk2).*x86_64.*vars.*\.(fd|bin)$') { $obj['ovmfVars'] = $f.FullName }
        }
    }
    $obj['available'] = $true
    return $obj
}

function Select-QaEngine {
    param([string]$Requested)
    $vb = Find-VBoxEngine
    $qm = Find-QemuEngine
    $selected = [ordered]@{ name = 'none'; available = $false; version = ''; path = ''; majorVersion = 0; error = '' }
    if ($Requested -eq 'VirtualBox') {
        $selected = $vb
    }
    elseif ($Requested -eq 'QEMU') {
        $selected = $qm
    }
    else {
        if ($vb['available']) { $selected = $vb }
        elseif ($qm['available']) { $selected = $qm }
        else { $selected['error'] = 'No hay hipervisor utilizable: ' + $vb['error'] + ' ' + $qm['error'] }
    }
    return [ordered]@{
        requested = $Requested
        detected = [string]$selected['name']
        name = [string]$selected['name']
        available = [bool]$selected['available']
        version = [string]$selected['version']
        path = [string]$selected['path']
        majorVersion = [int]$selected['majorVersion']
        error = [string]$selected['error']
        selected = $selected
        virtualBox = [ordered]@{ available = [bool]$vb['available']; path = [string]$vb['path']; version = [string]$vb['version']; candidates = @($vb['candidates']); error = [string]$vb['error'] }
        qemu = [ordered]@{ available = [bool]$qm['available']; path = [string]$qm['path']; qemuImgPath = [string]$qm['qemuImgPath']; version = [string]$qm['version']; ovmfCode = [string]$qm['ovmfCode']; ovmfVars = [string]$qm['ovmfVars']; candidates = @($qm['candidates']); error = [string]$qm['error'] }
    }
}

# ---------------------------------------------------------------------------
# VirtualBox
# ---------------------------------------------------------------------------
function Invoke-VBoxCommand {
    param([object]$Engine, [string[]]$Arguments, [string]$Context, [switch]$AllowFailure, [switch]$Sensitive)
    if (-not $Sensitive) { Write-Log ('VBoxManage ' + ($Arguments -join ' ')) 'DEBUG' }
    else { Write-Log ('VBoxManage (guestcontrol, credenciales ocultas): ' + $Context) 'DEBUG' }
    $res = Invoke-NativeCommand -FilePath ([string]$Engine['path']) -Arguments $Arguments
    foreach ($outLine in @($res.Output)) {
        $txt = [string]$outLine
        if ($Sensitive -and $txt -match '(?i)password') { continue }
        Write-Log ('VBox> ' + $txt) 'DEBUG'
    }
    if ($res.ExitCode -ne 0 -and -not $AllowFailure) {
        $tail = (@($res.Output | Select-Object -Last 6)) -join ' | '
        throw ('VBoxManage fallo en "' + $Context + '" (codigo ' + $res.ExitCode + '): ' + $tail)
    }
    return $res
}

function Get-VBoxVmState {
    param([object]$Scenario, [object]$Engine)
    $name = [string]$Scenario['vm']['name']
    $res = Invoke-VBoxCommand -Engine $Engine -Arguments @('showvminfo', $name, '--machinereadable') -Context 'showvminfo --machinereadable' -AllowFailure
    $state = ''
    if ($res.ExitCode -eq 0) {
        foreach ($line in @($res.Output)) {
            if ([string]$line -match '^VMState="?([^"]+)"?') { $state = [string]$Matches[1]; break }
        }
    }
    return [pscustomobject]@{ ExitCode = $res.ExitCode; State = $state; Output = $res.Output }
}

function Initialize-VBoxVm {
    param([object]$Scenario, [object]$Engine)
    $spec = $Scenario['specs']
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $name = 'Win7Revival-QA-' + [string]$Scenario['name'] + '-' + $stamp + '-' + $PID
    $base = Join-Path ([string]$script:Qa['reportDir']) 'vms'
    if (-not (Test-Path -LiteralPath $base -PathType Container)) { New-Item -ItemType Directory -Path $base -Force | Out-Null }
    $Scenario['vm']['name'] = $name
    $Scenario['vm']['baseFolder'] = $base
    $Scenario['vm']['configVerified'] = $false
    if ($spec['diskInterface'] -eq 'NVMe' -and [int]$Engine['majorVersion'] -lt 6 -and [int]$Engine['majorVersion'] -gt 0) {
        throw ('VirtualBox ' + [string]$Engine['version'] + ' no soporta controladora NVMe (se requiere VirtualBox 6.0 o superior).')
    }

    [void](Invoke-VBoxCommand -Engine $Engine -Arguments @('createvm', '--name', $name, '--ostype', 'Windows7_64', '--basefolder', $base, '--register') -Context 'createvm --ostype Windows7_64')
    $Scenario['vm']['created'] = $true
    Write-Log ('VM VirtualBox creada: ' + $name) 'INFO'

    [void](Invoke-VBoxCommand -Engine $Engine -Arguments @('modifyvm', $name, '--memory', [string]$spec['ramMB'], '--cpus', [string]$spec['cpus'], '--vram', '128', '--boot1', 'dvd', '--boot2', 'disk', '--boot3', 'none', '--boot4', 'none', '--nic1', 'nat') -Context 'modifyvm (RAM/CPU/VRAM/arranque/NAT)')
    $fwVBox = 'bios'
    if ([string]$spec['firmware'] -match 'UEFI') { $fwVBox = 'efi' }
    [void](Invoke-VBoxCommand -Engine $Engine -Arguments @('modifyvm', $name, '--firmware', $fwVBox) -Context ('modifyvm --firmware ' + $fwVBox))

    $diskPath = Join-Path (Join-Path $base $name) ($name + '.vdi')
    $Scenario['vm']['diskPath'] = $diskPath
    $sizeMB = [string]([int]$spec['diskSizeGB'] * 1024)
    $diskRes = Invoke-VBoxCommand -Engine $Engine -Arguments @('createmedium', 'disk', '--filename', $diskPath, '--size', $sizeMB, '--format', 'VDI', '--variant', 'Standard') -Context 'createmedium disk' -AllowFailure
    if ($diskRes.ExitCode -ne 0) {
        Write-Log 'createmedium disk no esta disponible; se intenta createhd (compatibilidad con versiones antiguas).' 'WARN'
        [void](Invoke-VBoxCommand -Engine $Engine -Arguments @('createhd', '--filename', $diskPath, '--size', $sizeMB, '--format', 'VDI') -Context 'createhd')
    }
    if (-not (Test-Path -LiteralPath $diskPath -PathType Leaf)) { throw ('VirtualBox no creo el disco virtual esperado: ' + $diskPath) }

    if ($spec['diskInterface'] -eq 'NVMe') {
        [void](Invoke-VBoxCommand -Engine $Engine -Arguments @('storagectl', $name, '--name', 'NVMe', '--add', 'nvme') -Context 'storagectl NVMe')
        [void](Invoke-VBoxCommand -Engine $Engine -Arguments @('storageattach', $name, '--storagectl', 'NVMe', '--port', '0', '--device', '0', '--type', 'hdd', '--medium', $diskPath) -Context 'storageattach disco NVMe')
        [void](Invoke-VBoxCommand -Engine $Engine -Arguments @('storagectl', $name, '--name', 'SATA-DVD', '--add', 'sata', '--controller', 'IntelAhci', '--portcount', '1', '--bootable', 'on') -Context 'storagectl SATA para DVD')
        [void](Invoke-VBoxCommand -Engine $Engine -Arguments @('storageattach', $name, '--storagectl', 'SATA-DVD', '--port', '0', '--device', '0', '--type', 'dvddrive', '--medium', [string]$script:Qa['isoPath']) -Context 'storageattach ISO (NVMe)')
    }
    else {
        [void](Invoke-VBoxCommand -Engine $Engine -Arguments @('storagectl', $name, '--name', 'SATA', '--add', 'sata', '--controller', 'IntelAhci', '--portcount', '2', '--bootable', 'on') -Context 'storagectl SATA')
        [void](Invoke-VBoxCommand -Engine $Engine -Arguments @('storageattach', $name, '--storagectl', 'SATA', '--port', '0', '--device', '0', '--type', 'hdd', '--medium', $diskPath) -Context 'storageattach HDD')
        [void](Invoke-VBoxCommand -Engine $Engine -Arguments @('storageattach', $name, '--storagectl', 'SATA', '--port', '1', '--device', '0', '--type', 'dvddrive', '--medium', [string]$script:Qa['isoPath']) -Context 'storageattach ISO')
    }

    $info = Invoke-VBoxCommand -Engine $Engine -Arguments @('showvminfo', $name, '--machinereadable') -Context 'showvminfo (verificacion de configuracion)' -AllowFailure
    $Scenario['vm']['configVerified'] = ($info.ExitCode -eq 0)
    if ($info.ExitCode -eq 0) {
        $vmFolder = Join-Path $base $name
        if (-not (Test-Path -LiteralPath $vmFolder)) { New-Item -ItemType Directory -Path $vmFolder -Force | Out-Null }
        $infoFile = Join-Path $vmFolder 'vminfo-prepared.txt'
        try { Write-Utf8File -Path $infoFile -Content ((@($info.Output)) -join "`r`n"); $Scenario['vm']['infoFile'] = $infoFile } catch { }
    }
    $Scenario['engine'] = [ordered]@{ name = 'VirtualBox'; version = [string]$Engine['version']; path = [string]$Engine['path'] }
    $Scenario['status'] = 'prepared'
    $Scenario['observations'] = @($Scenario['observations']) + ('VM VirtualBox creada y configurada (sin arrancar): ' + $name + ' | RAM=' + [string]$spec['ramMB'] + ' MB | CPUs=' + [string]$spec['cpus'] + ' | firmware=' + [string]$spec['firmware'] + ' | disco=' + [string]$spec['disk'] + ' | red=NAT')
}

function Remove-VBoxVm {
    param([object]$Scenario, [object]$Engine)
    if (-not $Scenario['vm']['created'] -or $Scenario['vm']['cleaned']) { return }
    $name = [string]$Scenario['vm']['name']
    $res = Invoke-VBoxCommand -Engine $Engine -Arguments @('unregistervm', $name, '--delete') -Context 'unregistervm --delete (solo VM propia)' -AllowFailure
    if ($res.ExitCode -eq 0) {
        $Scenario['vm']['cleaned'] = $true
        $Scenario['observations'] = @($Scenario['observations']) + ('VM propia eliminada con -Cleanup: ' + $name)
        Write-Log ('VM propia eliminada: ' + $name) 'INFO'
    }
    else {
        $msg = 'No se pudo eliminar la VM propia ' + $name + ': ' + ((@($res.Output | Select-Object -Last 3)) -join ' | ')
        Write-Log $msg 'WARN'
        $Scenario['errors'] = @($Scenario['errors']) + $msg
    }
}

function Stop-VBoxVm {
    param([object]$Scenario, [object]$Engine)
    if (-not $Scenario['vm']['started'] -or $Scenario['vm']['stopped']) { return }
    $name = [string]$Scenario['vm']['name']
    $st = Get-VBoxVmState -Scenario $Scenario -Engine $Engine
    $state = [string]$st.State
    if ($state -and $state -notmatch '^(poweroff|aborted|saved|gurumeditation)$') {
        Write-Log ('Apagando VM ' + $name + ' (estado ' + $state + ') con acpipowerbutton...') 'INFO'
        [void](Invoke-VBoxCommand -Engine $Engine -Arguments @('controlvm', $name, 'acpipowerbutton') -Context 'controlvm acpipowerbutton' -AllowFailure)
        $waitUntil = (Get-Date).AddSeconds(90)
        while ((Get-Date) -lt $waitUntil) {
            Start-Sleep -Seconds 3
            $st = Get-VBoxVmState -Scenario $Scenario -Engine $Engine
            $state = [string]$st.State
            if ($st.ExitCode -ne 0) { break }
            if ($state -match '^(poweroff|aborted|saved|gurumeditation)$') { break }
        }
        if ($state -notmatch '^(poweroff|aborted|saved|gurumeditation)$') {
            Write-Log ('La VM ' + $name + ' no se apago por ACPI; se ejecuta poweroff forzado solo sobre la VM propia.') 'WARN'
            [void](Invoke-VBoxCommand -Engine $Engine -Arguments @('controlvm', $name, 'poweroff') -Context 'controlvm poweroff (VM propia)' -AllowFailure)
            Start-Sleep -Seconds 2
            $st2 = Get-VBoxVmState -Scenario $Scenario -Engine $Engine
            if ($st2.State) { $state = [string]$st2.State }
        }
    }
    $Scenario['vm']['stopped'] = $true
    $Scenario['vm']['finishedAt'] = Get-RevivalUtcTimestamp
    $Scenario['vm']['finalState'] = $state
    $Scenario['observations'] = @($Scenario['observations']) + ('VM detenida; estado final=' + $state)
    if ($state -and $state -notmatch '^(poweroff|aborted|saved|gurumeditation)$') {
        $Scenario['errors'] = @($Scenario['errors']) + ('La VM propia no alcanzo estado apagado tras el intento de apagado (estado=' + $state + ').')
    }
}

function Import-GuestQaJson {
    param([object]$Scenario, [string]$Path)
    try { $data = Read-RevivalJson -Path $Path }
    catch {
        $Scenario['guest']['lastError'] = 'JSON de invitado invalido: ' + $_.Exception.Message
        return $false
    }
    $arch = [string](Get-OptProp $data 'architecture' '')
    $archValid = $false
    if ($arch -match '^(64-bit|x64|amd64|64.?bit)$') { $archValid = $true }
    if (-not $archValid) {
        $Scenario['errors'] = @($Scenario['errors']) + ('qa_guest.json no declara arquitectura de 64 bits valida: "' + $arch + '".')
    }
    $gChecks = Get-OptProp $data 'checks' $null
    if ($null -eq $gChecks) {
        $Scenario['guest']['lastError'] = 'qa_guest.json no contiene el objeto checks.'
        return $false
    }
    foreach ($n in $script:QaCheckNames) {
        $val = Get-OptProp $gChecks $n $null
        if ($null -eq $val) { $Scenario['checks'][$n] = $null }
        elseif ($val -is [bool]) { $Scenario['checks'][$n] = [bool]$val }
        else {
            $Scenario['observations'] = @($Scenario['observations']) + ('Valor no booleano para check.' + $n + ' en qa_guest.json; se trata como no medido (null).')
            $Scenario['checks'][$n] = $null
        }
    }
    $bootVal = Get-OptProp $data 'bootTimeSeconds' $null
    if ($null -ne $bootVal -and ($bootVal -is [int] -or $bootVal -is [long] -or $bootVal -is [double] -or $bootVal -is [decimal])) { $Scenario['bootTimeSeconds'] = [double]$bootVal }
    $ramVal = Get-OptProp $data 'ramUsedMB60s' $null
    if ($null -ne $ramVal -and ($ramVal -is [int] -or $ramVal -is [long] -or $ramVal -is [double] -or $ramVal -is [decimal])) { $Scenario['ramUsedMB60s'] = [double]$ramVal }
    $gObs = Get-OptProp $data 'observations' @()
    foreach ($o in @($gObs)) { $Scenario['observations'] = @($Scenario['observations']) + ('[invitado] ' + [string]$o) }
    $gErr = Get-OptProp $data 'errors' @()
    foreach ($e in @($gErr)) { $Scenario['errors'] = @($Scenario['errors']) + ('[invitado] ' + [string]$e) }
    $Scenario['guest']['archValid'] = $archValid
    $Scenario['guest']['retrieved'] = $true
    $Scenario['guest']['sourceJson'] = $Path
    $Scenario['guest']['data'] = $data
    $Scenario['guest']['lastError'] = ''
    $Scenario['observations'] = @($Scenario['observations']) + ('qa_guest.json recuperado y aceptado desde ' + $Path + ' (arquitectura=' + $arch + ').')
    Write-Log ('qa_guest.json recuperado para ' + [string]$Scenario['name'] + ': ' + $Path) 'OK'
    return $true
}

function Invoke-VBoxGuestVerification {
    param([object]$Scenario, [object]$Engine)
    $user = [string]$script:Qa['guestUser']
    $pass = [string]$script:Qa['guestPassword']
    if (-not $user -or -not $pass) { return $false }
    $Scenario['guest']['attempts'] = [int]$Scenario['guest']['attempts'] + 1
    $vmName = [string]$Scenario['vm']['name']
    $hostDir = Join-Path ([string]$script:Qa['reportDir']) 'guest'
    if (-not (Test-Path -LiteralPath $hostDir -PathType Container)) { New-Item -ItemType Directory -Path $hostDir -Force | Out-Null }
    $localJson = Join-Path $hostDir ([string]$Scenario['name'] + '_qa_guest.json')
    $guestJson = 'C:\RevivalQA\qa_guest.json'
    if (Test-Path -LiteralPath $localJson) { Remove-Item -LiteralPath $localJson -Force -ErrorAction SilentlyContinue }

    # 1) Si un FirstLogon/SetupComplete ya dejo qa_guest.json en el invitado, recuperarlo sin ejecutar nada.
    $cf = Invoke-VBoxCommand -Engine $Engine -Arguments @('guestcontrol', $vmName, 'copyfrom', $guestJson, $localJson, '--username', $user, '--password', $pass) -Context 'guestcontrol copyfrom qa_guest.json' -AllowFailure -Sensitive
    if ($cf.ExitCode -eq 0 -and (Test-Path -LiteralPath $localJson -PathType Leaf)) {
        if (Import-GuestQaJson -Scenario $Scenario -Path $localJson) { $Scenario['guest']['executed'] = $true; return $true }
    }

    # 2) Copiar el helper (si el host lo tiene) y ejecutarlo dentro del invitado.
    $helperHost = [string]$script:Qa['helperHost']
    $helperGuest = 'C:\RevivalQA\Verify-Build.ps1'
    if ($helperHost) {
        $ct = Invoke-VBoxCommand -Engine $Engine -Arguments @('guestcontrol', $vmName, 'copyto', $helperHost, $helperGuest, '--username', $user, '--password', $pass) -Context 'guestcontrol copyto Verify-Build.ps1' -AllowFailure -Sensitive
        if ($ct.ExitCode -ne 0) {
            $Scenario['guest']['lastError'] = 'No se pudo copiar Verify-Build.ps1 al invitado (posiblemente falten Guest Additions): ' + ((@($ct.Output | Select-Object -Last 2)) -join ' | ')
        }
    }
    $runArgs = @('guestcontrol', $vmName, 'run', '--exe', 'C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe', '--username', $user, '--password', $pass, '--wait-stdout', '--wait-stderr', '--timeout', '600000', '--', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $helperGuest)
    $rr = Invoke-VBoxCommand -Engine $Engine -Arguments $runArgs -Context 'guestcontrol run Verify-Build.ps1' -AllowFailure -Sensitive
    if ($rr.ExitCode -ne 0) {
        $Scenario['guest']['lastError'] = 'guestcontrol run fallo (sin Guest Additions activas, sin credenciales validas o helper ausente): ' + ((@($rr.Output | Select-Object -Last 3)) -join ' | ')
        return $false
    }
    $Scenario['guest']['executed'] = $true
    Start-Sleep -Seconds 2
    if (Test-Path -LiteralPath $localJson) { Remove-Item -LiteralPath $localJson -Force -ErrorAction SilentlyContinue }
    $cf2 = Invoke-VBoxCommand -Engine $Engine -Arguments @('guestcontrol', $vmName, 'copyfrom', $guestJson, $localJson, '--username', $user, '--password', $pass) -Context 'guestcontrol copyfrom qa_guest.json (post-ejecucion)' -AllowFailure -Sensitive
    if ($cf2.ExitCode -eq 0 -and (Test-Path -LiteralPath $localJson -PathType Leaf)) {
        if (Import-GuestQaJson -Scenario $Scenario -Path $localJson) { return $true }
    }
    else {
        $Scenario['guest']['lastError'] = 'El helper se ejecuto pero no se pudo recuperar qa_guest.json: ' + ((@($cf2.Output | Select-Object -Last 2)) -join ' | ')
    }
    return $false
}

function Test-GuestComplete {
    param([object]$Scenario)
    if (-not $Scenario['guest']['retrieved']) { return $false }
    if (-not $Scenario['guest']['archValid']) { return $false }
    foreach ($n in $script:QaCheckNames) {
        $v = $Scenario['checks'][$n]
        if (-not ($v -is [bool])) { return $false }
    }
    return $true
}

function Invoke-VBoxScenario {
    param([object]$Scenario, [object]$Engine)
    $vmName = ''
    try {
        Initialize-VBoxVm -Scenario $Scenario -Engine $Engine
        $vmName = [string]$Scenario['vm']['name']
        Save-QaReport
        if ([bool]$script:Qa['prepareOnly']) { return }

        $startType = 'gui'
        if ([bool]$script:Qa['headless']) { $startType = 'headless' }
        Write-Log ('Arrancando VM ' + $vmName + ' (tipo ' + $startType + ') con la ISO: ' + [string]$script:Qa['isoPath']) 'STEP'
        [void](Invoke-VBoxCommand -Engine $Engine -Arguments @('startvm', $vmName, '--type', $startType) -Context 'startvm')
        $Scenario['vm']['started'] = $true
        $Scenario['vm']['startedAt'] = Get-RevivalUtcTimestamp
        $Scenario['status'] = 'running'
        Write-Log ('VM arrancada: ' + $vmName) 'OK'
        Save-QaReport

        $startTime = Get-Date
        $useGuestChannel = ([string]$script:Qa['guestUser'] -ne '' -and [string]$script:Qa['guestPassword'] -ne '')
        if ($useGuestChannel) {
            $Scenario['observations'] = @($Scenario['observations']) + ('Canal de invitado solicitado (guestcontrol) con usuario "' + [string]$script:Qa['guestUser'] + '"; se esperara hasta ' + [string]$script:Qa['installTimeoutMinutes'] + ' min o hasta recuperar qa_guest.json. Requiere Guest Additions ya activas en el invitado.')
            $deadline = $startTime.AddMinutes([int]$script:Qa['installTimeoutMinutes'])
        }
        else {
            $Scenario['observations'] = @($Scenario['observations']) + ('Sin -GuestUser/-GuestPassword: no se intenta guestcontrol ni se puede medir el interior del invitado. Se observara ' + [string]$script:Qa['bootObservationSeconds'] + ' s y se apagara; los checks quedan null (sin PASS).')
            $deadline = $startTime.AddSeconds([int]$script:Qa['bootObservationSeconds'])
        }

        $lastShot = [datetime]::MinValue
        $lastGuestAttempt = [datetime]::MinValue
        $shotDir = Join-Path (Join-Path ([string]$script:Qa['reportDir']) 'screenshots') $vmName
        $shotErrorLogged = $false
        $timedOut = $true
        $exitedEarly = $false
        while ($true) {
            $now = Get-Date
            $st = Get-VBoxVmState -Scenario $Scenario -Engine $Engine
            if ($st.ExitCode -ne 0) {
                $Scenario['observations'] = @($Scenario['observations']) + 'showvminfo dejo de responder durante la observacion; la VM pudo haber sido eliminada externamente.'
                $exitedEarly = $true
                break
            }
            $vmState = [string]$st.State
            if ($vmState -match '^(poweroff|aborted|gurumeditation)$') {
                $Scenario['observations'] = @($Scenario['observations']) + ('La VM se detuvo por si sola durante la observacion (estado=' + $vmState + ', tras ' + [int]([math]::Round(((Get-Date) - $startTime).TotalSeconds)) + ' s). No implica exito ni fallo funcional.')
                $exitedEarly = $true
                break
            }
            $now = Get-Date
            if ($now -ge $deadline) { break }
            if ([int]$script:Qa['maxScreenshots'] -gt 0 -and (($now - $lastShot).TotalSeconds -ge [int]$script:Qa['screenshotIntervalSeconds'])) {
                if (-not (Test-Path -LiteralPath $shotDir -PathType Container)) { New-Item -ItemType Directory -Path $shotDir -Force | Out-Null }
                $idx = @($Scenario['screenshots']).Count + 1
                $shot = Join-Path $shotDir ('boot-{0:d3}.png' -f $idx)
                $shotRes = Invoke-VBoxCommand -Engine $Engine -Arguments @('controlvm', $vmName, 'screenshotpng', $shot) -Context 'controlvm screenshotpng' -AllowFailure
                if ($shotRes.ExitCode -eq 0 -and (Test-Path -LiteralPath $shot -PathType Leaf)) {
                    $Scenario['screenshots'] = @($Scenario['screenshots']) + [ordered]@{ file = $shot; bytes = [int64](Get-Item -LiteralPath $shot).Length; takenAt = Get-RevivalUtcTimestamp; elapsedSeconds = [int][math]::Round(((Get-Date) - $startTime).TotalSeconds) }
                    Write-Log ('Captura guardada: ' + $shot) 'DEBUG'
                }
                elseif (-not $shotErrorLogged) {
                    $shotErrorLogged = $true
                    $Scenario['observations'] = @($Scenario['observations']) + ('No se pudieron tomar capturas con VBoxManage screenshotpng: ' + ((@($shotRes.Output | Select-Object -Last 2)) -join ' | '))
                }
                $lastShot = Get-Date
            }
            if ($useGuestChannel -and ((Get-Date) - $lastGuestAttempt).TotalSeconds -ge [int]$script:Qa['guestWaitSeconds']) {
                $lastGuestAttempt = Get-Date
                $done = Invoke-VBoxGuestVerification -Scenario $Scenario -Engine $Engine
                if ($done) { $timedOut = $false; break }
                if ($Scenario['guest']['attempts'] -eq 1 -or ($Scenario['guest']['attempts'] % 5) -eq 0) {
                    Write-Log ('Intento guestcontrol #' + [string]$Scenario['guest']['attempts'] + ' sin resultado aun: ' + [string]$Scenario['guest']['lastError']) 'INFO'
                }
            }
            Start-Sleep -Seconds 2
        }
        $observedSeconds = [int][math]::Round(((Get-Date) - $startTime).TotalSeconds)
        $Scenario['observationSeconds'] = $observedSeconds
        if (-not $useGuestChannel) { $Scenario['observations'] = @($Scenario['observations']) + ('Ventana de observacion finalizada tras ' + $observedSeconds + ' s (sin canal de invitado; no se midieron checks).') }
        elseif ($timedOut) { $Scenario['observations'] = @($Scenario['observations']) + ('Tiempo maximo de espera de invitado agotado tras ' + $observedSeconds + ' s sin obtener qa_guest.json valido.') }
        if ($useGuestChannel -and $Scenario['guest']['lastError']) { $Scenario['observations'] = @($Scenario['observations']) + ('Ultimo error de guestcontrol: ' + [string]$Scenario['guest']['lastError']) }
    }
    catch {
        $msg = [string]$_.Exception.Message
        Write-Log ('ERROR en escenario VirtualBox ' + [string]$Scenario['name'] + ': ' + $msg) 'ERROR'
        $Scenario['errors'] = @($Scenario['errors']) + $msg
        if ($Scenario['vm']['started']) {
            $Scenario['status'] = 'partial'
            $Scenario['observations'] = @($Scenario['observations']) + ('El escenario termino con error tras arrancar la VM: ' + $msg)
        }
        else {
            $Scenario['status'] = 'blocked'
            $Scenario['observations'] = @($Scenario['observations']) + ('No se pudo preparar/arrancar la VM: ' + $msg)
            if ($Scenario['vm']['created']) {
                try { Remove-VBoxVm -Scenario $Scenario -Engine $Engine } catch { $Scenario['errors'] = @($Scenario['errors']) + ('No se pudo limpiar la VM no arrancada: ' + $_.Exception.Message) }
            }
        }
    }
    finally {
        if ($Scenario['vm']['started']) {
            try { Stop-VBoxVm -Scenario $Scenario -Engine $Engine } catch { $Scenario['errors'] = @($Scenario['errors']) + ('Error apagando la VM: ' + $_.Exception.Message) }
            if ($Scenario['vm']['started']) {
                $complete = Test-GuestComplete -Scenario $Scenario
                if ($complete) {
                    $Scenario['status'] = 'completed'
                    $Scenario['observations'] = @($Scenario['observations']) + 'Escenario completado: qa_guest.json valido con arquitectura 64-bit y los seis checks medidos (booleanos). Un check en false es un hallazgo real, no un fallo del runner.'
                }
                elseif ($Scenario['status'] -ne 'blocked') {
                    $Scenario['status'] = 'partial'
                    if (-not $Scenario['guest']['retrieved']) { $Scenario['observations'] = @($Scenario['observations']) + 'Estado partial: la VM se puede haber arrancado, pero no hay qa_guest.json valido; los checks no medidos permanecen null y NO se declara PASS.' }
                    else { $Scenario['observations'] = @($Scenario['observations']) + 'Estado partial: qa_guest.json recuperado pero incompleto (faltan checks booleanos o arquitectura valida).' }
                }
            }
        }
        if ([bool]$script:Qa['cleanup'] -and $Scenario['vm']['created']) {
            try { Remove-VBoxVm -Scenario $Scenario -Engine $Engine } catch { $Scenario['errors'] = @($Scenario['errors']) + ('Error eliminando VM propia: ' + $_.Exception.Message) }
        }
        if (-not $Scenario['vm']['finishedAt'] -and $Scenario['vm']['started']) { $Scenario['vm']['finishedAt'] = Get-RevivalUtcTimestamp }
        Save-QaReport
    }
}

# ---------------------------------------------------------------------------
# QEMU
# ---------------------------------------------------------------------------
function ConvertTo-QuotedProcessArgument {
    param([string]$Arg)
    if ($null -eq $Arg) { return '""' }
    if ($Arg -match '[\s"]') { return '"' + ($Arg -replace '"', '\"') + '"' }
    return $Arg
}

function Get-FreeLoopbackPort {
    $listener = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, 0)
    $listener.Start()
    $port = [int]$listener.LocalEndpoint.Port
    $listener.Stop()
    return $port
}

function Send-QemuHmpCommand {
    param([int]$Port, [string]$Command, [int]$ReadMs = 700)
    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $ar = $client.BeginConnect('127.0.0.1', $Port, $null, $null)
        if (-not $ar.AsyncWaitHandle.WaitOne(1500)) { return $false }
        $client.EndConnect($ar)
        $stream = $client.GetStream()
        $stream.ReadTimeout = 400
        $bytes = [System.Text.Encoding]::ASCII.GetBytes($Command + "`n")
        $stream.Write($bytes, 0, $bytes.Length)
        $stream.Flush()
        Start-Sleep -Milliseconds $ReadMs
        try {
            $buf = New-Object byte[] 4096
            while ($stream.DataAvailable) { [void]$stream.Read($buf, 0, $buf.Length) }
        }
        catch { }
        return $true
    }
    catch { return $false }
    finally { $client.Close() }
}

function Initialize-QemuVm {
    param([object]$Scenario, [object]$Engine)
    $spec = $Scenario['specs']
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $name = 'Win7Revival-QA-' + [string]$Scenario['name'] + '-' + $stamp + '-' + $PID
    $base = Join-Path ([string]$script:Qa['reportDir']) 'vms'
    $vmDir = Join-Path $base $name
    if (-not (Test-Path -LiteralPath $vmDir -PathType Container)) { New-Item -ItemType Directory -Path $vmDir -Force | Out-Null }
    $Scenario['vm']['name'] = $name
    $Scenario['vm']['baseFolder'] = $vmDir
    $diskPath = Join-Path $vmDir 'disk.qcow2'
    $Scenario['vm']['diskPath'] = $diskPath
    $diskRes = Invoke-NativeCommand -FilePath ([string]$Engine['qemuImgPath']) -Arguments @('create', '-f', 'qcow2', $diskPath, ([string][int]$spec['diskSizeGB'] + 'G'))
    if ($diskRes.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $diskPath -PathType Leaf)) {
        throw ('qemu-img create fallo (codigo ' + $diskRes.ExitCode + '): ' + ((@($diskRes.Output | Select-Object -Last 4)) -join ' | '))
    }
    $Scenario['vm']['created'] = $true

    $argsList = New-Object System.Collections.Generic.List[string]
    $argsList.Add('-name'); $argsList.Add($name)
    if ($spec['diskInterface'] -eq 'NVMe') { $argsList.Add('-machine'); $argsList.Add('q35') }
    else { $argsList.Add('-machine'); $argsList.Add('pc') }
    $argsList.Add('-m'); $argsList.Add([string]$spec['ramMB'])
    $argsList.Add('-smp'); $argsList.Add([string]$spec['cpus'])
    if ($spec['firmware'] -eq 'UEFI') {
        if (-not $Engine['ovmfCode']) { throw ('QEMU UEFI/NVMe: no se encontro firmware OVMF x86_64 en ' + (Join-Path ([string]$Engine['qemuDir']) 'share') + '. Instale un QEMU con OVMF o use VirtualBox 6+.') }
        if ($Engine['ovmfVars']) {
            $varsCopy = Join-Path $vmDir 'ovmf-vars.fd'
            Copy-Item -LiteralPath ([string]$Engine['ovmfVars']) -Destination $varsCopy -Force
            $argsList.Add('-drive'); $argsList.Add('if=pflash,format=raw,readonly=on,file=' + [string]$Engine['ovmfCode'])
            $argsList.Add('-drive'); $argsList.Add('if=pflash,format=raw,file=' + $varsCopy)
        }
        else {
            $argsList.Add('-bios'); $argsList.Add([string]$Engine['ovmfCode'])
        }
    }
    if ($spec['diskInterface'] -eq 'NVMe') {
        $argsList.Add('-drive'); $argsList.Add('id=nvmedisk,file=' + $diskPath + ',if=none,format=qcow2')
        $argsList.Add('-device'); $argsList.Add('nvme,drive=nvmedisk,serial=W7QA')
    }
    else {
        $argsList.Add('-drive'); $argsList.Add('file=' + $diskPath + ',format=qcow2,if=ide,media=disk,index=0')
    }
    $argsList.Add('-cdrom'); $argsList.Add([string]$script:Qa['isoPath'])
    $argsList.Add('-boot'); $argsList.Add('order=d,menu=on')
    $argsList.Add('-netdev'); $argsList.Add('user,id=net0')
    $argsList.Add('-device'); $argsList.Add('e1000,netdev=net0')
    $argsList.Add('-rtc'); $argsList.Add('base=localtime')
    $argsList.Add('-vga'); $argsList.Add('std')
    $monitorPort = Get-FreeLoopbackPort
    $argsList.Add('-monitor'); $argsList.Add('tcp:127.0.0.1:' + [string]$monitorPort + ',server,nowait')
    if ([bool]$script:Qa['headless']) { $argsList.Add('-display'); $argsList.Add('none') }
    $Scenario['vm']['monitorPort'] = $monitorPort
    $Scenario['vm']['qemuArgs'] = @($argsList.ToArray())
    $cmdText = (@($argsList.ToArray() | ForEach-Object { ConvertTo-QuotedProcessArgument -Arg ([string]$_) })) -join ' '
    $Scenario['vm']['commandLine'] = $cmdText
    try { Write-Utf8File -Path (Join-Path $vmDir 'qemu-commandline.txt') -Content ($cmdText + "`r`n") } catch { }
    $Scenario['engine'] = [ordered]@{ name = 'QEMU'; version = [string]$Engine['version']; path = [string]$Engine['path'] }
    $Scenario['vm']['configVerified'] = $true
    $Scenario['status'] = 'prepared'
    $Scenario['observations'] = @($Scenario['observations']) + ('VM QEMU preparada (sin arrancar): ' + $name + ' | RAM=' + [string]$spec['ramMB'] + ' MB | CPUs=' + [string]$spec['cpus'] + ' | firmware=' + [string]$spec['firmware'] + ' | disco=' + [string]$spec['disk'] + ' | red=NAT')
}

function Remove-QemuVmDir {
    param([object]$Scenario)
    if (-not $Scenario['vm']['created'] -or $Scenario['vm']['cleaned']) { return }
    $vmDir = [string]$Scenario['vm']['baseFolder']
    $vmsRoot = [System.IO.Path]::GetFullPath((Join-Path ([string]$script:Qa['reportDir']) 'vms')).TrimEnd('\') + '\'
    $full = [System.IO.Path]::GetFullPath($vmDir)
    if ($full.StartsWith($vmsRoot, [System.StringComparison]::OrdinalIgnoreCase) -and $full -ne $vmsRoot.TrimEnd('\')) {
        try {
            Remove-Item -LiteralPath $full -Recurse -Force
            $Scenario['vm']['cleaned'] = $true
            $Scenario['observations'] = @($Scenario['observations']) + ('Directorio de VM QEMU propia eliminado con -Cleanup: ' + $full)
        }
        catch { $Scenario['errors'] = @($Scenario['errors']) + ('No se pudo eliminar el directorio de VM QEMU propio: ' + $_.Exception.Message) }
    }
    else { $Scenario['errors'] = @($Scenario['errors']) + ('Se rechazo eliminar un directorio fuera de ' + $vmsRoot + ': ' + $full) }
}

function Stop-QemuProcess {
    param([object]$Scenario)
    $vmName = [string]$Scenario['vm']['name']
    $proc = $null
    if ($script:QaQemuProcesses.ContainsKey($vmName)) { $proc = $script:QaQemuProcesses[$vmName] }
    if ($null -eq $proc) { return }
    try {
        if (-not $proc.HasExited) {
            [void](Send-QemuHmpCommand -Port ([int]$Scenario['vm']['monitorPort']) -Command 'quit' -ReadMs 300)
            if (-not $proc.WaitForExit(12000)) {
                Write-Log ('QEMU no termino con el comando HMP quit; se detiene solo el proceso propio PID ' + [string]$proc.Id + '.') 'WARN'
                try { Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue } catch { }
                [void]$proc.WaitForExit(5000)
            }
        }
        $Scenario['vm']['stopped'] = $true
        $Scenario['vm']['finalState'] = $(if ($proc.HasExited) { 'exited (code ' + [string]$proc.ExitCode + ')' } else { 'unknown' })
    }
    catch { $Scenario['errors'] = @($Scenario['errors']) + ('No se pudo detener el proceso QEMU propio: ' + $_.Exception.Message) }
    finally { $script:QaQemuProcesses.Remove($vmName) }
}

function Invoke-QemuScenario {
    param([object]$Scenario, [object]$Engine)
    $proc = $null
    try {
        Initialize-QemuVm -Scenario $Scenario -Engine $Engine
        Save-QaReport
        if ([bool]$script:Qa['prepareOnly']) { return }
        $vmDir = [string]$Scenario['vm']['baseFolder']
        $outLog = Join-Path $vmDir 'qemu-stdout.log'
        $errLog = Join-Path $vmDir 'qemu-stderr.log'
        $argString = (@($Scenario['vm']['qemuArgs'] | ForEach-Object { ConvertTo-QuotedProcessArgument -Arg ([string]$_) })) -join ' '
        Write-Log ('Arrancando QEMU: ' + [string]$Engine['path'] + ' ' + $argString) 'STEP'
        $proc = Start-Process -FilePath ([string]$Engine['path']) -ArgumentList $argString -PassThru -RedirectStandardOutput $outLog -RedirectStandardError $errLog
        $script:QaQemuProcesses[[string]$Scenario['vm']['name']] = $proc
        $Scenario['vm']['processId'] = $proc.Id
        Start-Sleep -Seconds 3
        if ($proc.HasExited) {
            $errTail = ''
            if (Test-Path -LiteralPath $errLog) { $errTail = ((@(Get-Content -LiteralPath $errLog -ErrorAction SilentlyContinue | Select-Object -Last 5)) -join ' | ') }
            throw ('QEMU termino inmediatamente (codigo ' + [string]$proc.ExitCode + '). ' + $errTail)
        }
        $Scenario['vm']['started'] = $true
        $Scenario['vm']['startedAt'] = Get-RevivalUtcTimestamp
        $Scenario['status'] = 'running'
        Save-QaReport
        $startTime = Get-Date
        $deadline = $startTime.AddSeconds([int]$script:Qa['bootObservationSeconds'])
        $Scenario['observations'] = @($Scenario['observations']) + ('QEMU: sin canal de invitado automatico (no se usa guest agent). Se observara ' + [string]$script:Qa['bootObservationSeconds'] + ' s; los checks funcionales quedan null.')
        $lastShot = [datetime]::MinValue
        $shotDir = Join-Path (Join-Path ([string]$script:Qa['reportDir']) 'screenshots') ([string]$Scenario['vm']['name'])
        $shotError = ''
        while ((Get-Date) -lt $deadline) {
            if ($proc.HasExited) {
                $Scenario['observations'] = @($Scenario['observations']) + ('QEMU termino antes de agotar la observacion (codigo=' + [string]$proc.ExitCode + ', tras ' + [int]([math]::Round(((Get-Date) - $startTime).TotalSeconds)) + ' s).')
                break
            }
            if ([int]$script:Qa['maxScreenshots'] -gt 0 -and (((Get-Date) - $lastShot).TotalSeconds -ge [int]$script:Qa['screenshotIntervalSeconds'])) {
                if (-not (Test-Path -LiteralPath $shotDir -PathType Container)) { New-Item -ItemType Directory -Path $shotDir -Force | Out-Null }
                $idx = @($Scenario['screenshots']).Count + 1
                $shot = Join-Path $shotDir ('boot-{0:d3}.ppm' -f $idx)
                if (Test-Path -LiteralPath $shot) { Remove-Item -LiteralPath $shot -Force -ErrorAction SilentlyContinue }
                $hmpPath = $shot.Replace('\', '/')
                $sent = Send-QemuHmpCommand -Port ([int]$Scenario['vm']['monitorPort']) -Command ('screendump "' + $hmpPath + '"') -ReadMs 1200
                if ($sent -and (Test-Path -LiteralPath $shot -PathType Leaf)) {
                    $Scenario['screenshots'] = @($Scenario['screenshots']) + [ordered]@{ file = $shot; bytes = [int64](Get-Item -LiteralPath $shot).Length; takenAt = Get-RevivalUtcTimestamp; elapsedSeconds = [int][math]::Round(((Get-Date) - $startTime).TotalSeconds) }
                }
                elseif (-not $shotError) {
                    $shotError = 'No se pudo obtener captura QEMU via monitor HMP (screendump). Se registra una sola vez.'
                    $Scenario['observations'] = @($Scenario['observations']) + $shotError
                }
                $lastShot = Get-Date
            }
            Start-Sleep -Seconds 2
        }
        $Scenario['observationSeconds'] = [int][math]::Round(((Get-Date) - $startTime).TotalSeconds)
        $Scenario['observations'] = @($Scenario['observations']) + ('Ventana de observacion QEMU finalizada tras ' + [string]$Scenario['observationSeconds'] + ' s; no hay qa_guest.json porque no se implementa canal de invitado QEMU. Checks null.')
    }
    catch {
        $msg = [string]$_.Exception.Message
        Write-Log ('ERROR en escenario QEMU ' + [string]$Scenario['name'] + ': ' + $msg) 'ERROR'
        $Scenario['errors'] = @($Scenario['errors']) + $msg
        if ($Scenario['vm']['started']) { $Scenario['status'] = 'partial' } else { $Scenario['status'] = 'blocked' }
        $Scenario['observations'] = @($Scenario['observations']) + ('Error en escenario QEMU: ' + $msg)
        if (-not $Scenario['vm']['started'] -and $Scenario['vm']['created']) {
            try { Remove-QemuVmDir -Scenario $Scenario } catch { $Scenario['errors'] = @($Scenario['errors']) + ('No se pudo limpiar la VM QEMU no arrancada: ' + $_.Exception.Message) }
        }
    }
    finally {
        if ($Scenario['vm']['started']) {
            try { Stop-QemuProcess -Scenario $Scenario } catch { $Scenario['errors'] = @($Scenario['errors']) + ('Error apagando QEMU: ' + $_.Exception.Message) }
            if ($Scenario['status'] -ne 'blocked') { $Scenario['status'] = 'partial' }
            $Scenario['observations'] = @($Scenario['observations']) + 'Estado partial: QEMU se arranco y se observo, pero no hay mediciones de invitado (checks null). NO se declara PASS.'
        }
        if ([bool]$script:Qa['cleanup'] -and $Scenario['vm']['created']) {
            try { Remove-QemuVmDir -Scenario $Scenario } catch { $Scenario['errors'] = @($Scenario['errors']) + ('Error eliminando VM QEMU propia: ' + $_.Exception.Message) }
        }
        if ($Scenario['vm']['started']) { $Scenario['vm']['finishedAt'] = Get-RevivalUtcTimestamp }
        Save-QaReport
    }
}

# ---------------------------------------------------------------------------
# Inicio
# ---------------------------------------------------------------------------
$root = Get-RevivalRoot
Initialize-RevivalLog -Name '08_test_vm' | Out-Null
Write-SectionBanner 'FASE 8 - QA informativo en VM (VirtualBox / QEMU)'
$script:LogFile = Get-RevivalLogFile
$reportDirFallback = $false
$reportDirError = ''
$requestedReportDir = $ReportDirectory

try {
    if ($PrepareOnly.IsPresent -and $Run.IsPresent) {
        Write-Log '-PrepareOnly y -Run son excluyentes; se usa -PrepareOnly (no se arrancara ninguna VM).' 'WARN'
    }
    $mode = 'check'
    if ($Run.IsPresent) { $mode = 'run' }
    if ($PrepareOnly.IsPresent) { $mode = 'prepare' }
    $isRunMode = ($mode -eq 'run')

    if ([string]::IsNullOrWhiteSpace($GuestPassword)) {
        $envPass = [Environment]::GetEnvironmentVariable('REVIVAL_QA_GUEST_PASSWORD')
        if ($envPass) { $GuestPassword = $envPass }
    }
    else {
        # La password no se registra en ningun log; solo se usa en las llamadas guestcontrol.
        Write-Log 'Se recibio -GuestPassword; no se escribira en el informe ni en los logs.' 'DEBUG'
    }

    # --- Directorio de informes ---------------------------------------------
    $effectiveReportDir = [System.IO.Path]::GetFullPath($ReportDirectory)
    try {
        if (-not (Test-Path -LiteralPath $effectiveReportDir -PathType Container)) { New-Item -ItemType Directory -Path $effectiveReportDir -Force | Out-Null }
    }
    catch {
        $reportDirError = $_.Exception.Message
        if ([System.IO.Path]::GetFullPath($ReportDirectory) -eq [System.IO.Path]::GetFullPath('C:\RevivalQA')) {
            $fallback = Join-Path $root 'work\qa'
            if (-not (Test-Path -LiteralPath $fallback -PathType Container)) { New-Item -ItemType Directory -Path $fallback -Force | Out-Null }
            $effectiveReportDir = $fallback
            $reportDirFallback = $true
            Write-Log ('No se pudo crear C:\RevivalQA (' + $reportDirError + '); se usa ' + $fallback + ' como alternativa.') 'WARN'
        }
        else { throw ('No se pudo crear el directorio de informes "' + $ReportDirectory + '": ' + $reportDirError) }
    }
    $script:QaReportPath = Join-Path $effectiveReportDir 'qa_report.json'

    # --- Insumos --------------------------------------------------------------
    $outRootFull = Join-Path $root 'output'
    if (-not [string]::IsNullOrWhiteSpace($OutputRoot)) {
        if ([System.IO.Path]::IsPathRooted($OutputRoot)) { $outRootFull = [System.IO.Path]::GetFullPath($OutputRoot) }
        else { $outRootFull = [System.IO.Path]::GetFullPath((Join-Path $root $OutputRoot)) }
    }
    $isoFull = Join-Path $outRootFull 'Win7_x64_Revival_Core.iso'
    if (-not [string]::IsNullOrWhiteSpace($IsoPath)) {
        if ([System.IO.Path]::IsPathRooted($IsoPath)) { $isoFull = [System.IO.Path]::GetFullPath($IsoPath) }
        else { $isoFull = [System.IO.Path]::GetFullPath((Join-Path $root $IsoPath)) }
    }
    $modpackFull = Join-Path $outRootFull 'Win7_x64_Revival_ModPack'
    $modpackKind = ''
    if (-not [string]::IsNullOrWhiteSpace($ModPackPath)) {
        if ([System.IO.Path]::IsPathRooted($ModPackPath)) { $modpackFull = [System.IO.Path]::GetFullPath($ModPackPath) }
        else { $modpackFull = [System.IO.Path]::GetFullPath((Join-Path $root $ModPackPath)) }
    }
    $inputErrors = New-Object System.Collections.Generic.List[string]
    $globalObs = New-Object System.Collections.Generic.List[string]
    if ($reportDirFallback) { $globalObs.Add('Directorio de informes solicitado C:\RevivalQA no se pudo crear (' + $reportDirError + '); informe escrito en ' + $effectiveReportDir + '.') }
    if ($PrepareOnly.IsPresent -and $Run.IsPresent) { $globalObs.Add('Se pasaron -PrepareOnly y -Run; prevalece -PrepareOnly (no se arranco ninguna VM).') }

    $isoExists = Test-Path -LiteralPath $isoFull -PathType Leaf
    $isoBytes = $null
    $isoSha = $null
    if ($isoExists) {
        $isoBytes = [int64](Get-Item -LiteralPath $isoFull).Length
        if ($isoBytes -le 500MB) { $inputErrors.Add('La ISO es demasiado pequena (' + (Format-MB $isoBytes) + ' MB <= 500 MB) para ser el artefacto Core valido: ' + $isoFull) }
        if (-not $SkipHash) {
            Write-Log ('Calculando SHA-256 de la ISO (' + (Format-MB $isoBytes) + ' MB)...')
            $isoSha = Get-RevivalFileHash -Path $isoFull
        }
        else { $globalObs.Add('SHA-256 de la ISO omitido por -SkipHash.') }
    }
    else { $inputErrors.Add('No existe la ISO a probar: ' + $isoFull + ' (ejecute la Fase 7 o use -IsoPath).') }

    $modpackExists = $false
    $modpackBytes = $null
    $modpackSha = $null
    $modpackFiles = $null
    if (Test-Path -LiteralPath $modpackFull -PathType Container) {
        $modpackExists = $true; $modpackKind = 'folder'
        $mpFiles = @(Get-ChildItem -LiteralPath $modpackFull -Recurse -File -Force -ErrorAction SilentlyContinue)
        $modpackFiles = $mpFiles.Count
        $modpackBytes = [int64](($mpFiles | Measure-Object -Property Length -Sum).Sum)
    }
    elseif (Test-Path -LiteralPath $modpackFull -PathType Leaf) {
        $modpackExists = $true; $modpackKind = 'file'
        $modpackBytes = [int64](Get-Item -LiteralPath $modpackFull).Length
        if (-not $SkipHash) { $modpackSha = Get-RevivalFileHash -Path $modpackFull }
    }
    elseif ([string]::IsNullOrWhiteSpace($ModPackPath)) {
        $zipCandidate = Join-Path $outRootFull 'Win7_x64_Revival_ModPack.zip'
        if (Test-Path -LiteralPath $zipCandidate -PathType Leaf) {
            $modpackFull = $zipCandidate; $modpackExists = $true; $modpackKind = 'zip'; $modpackBytes = [int64](Get-Item -LiteralPath $modpackFull).Length
            if (-not $SkipHash) { $modpackSha = Get-RevivalFileHash -Path $modpackFull }
            $globalObs.Add('No existe la carpeta del ModPack; se usa el ZIP como insumo: ' + $modpackFull + '. El ZIP no se puede montar directamente en la VM; se requiere extraerlo dentro del invitado para aplicar el ModPack.')
        }
    }
    if (-not $modpackExists) { $inputErrors.Add('No se encontro el ModPack (carpeta o ZIP): ' + $modpackFull + '. El QA completo requiere ISO + ModPack.') }

    $manifestPath = Join-Path $outRootFull 'MODPACK_MANIFEST.json'
    $modpackManifestInfo = [ordered]@{ path = $manifestPath; present = $false; status = ''; packageComplete = $null; payloadsMissing = @(); error = '' }
    if (Test-Path -LiteralPath $manifestPath -PathType Leaf) {
        try {
            $mpMan = Read-RevivalJson -Path $manifestPath
            $modpackManifestInfo['present'] = $true
            $modpackManifestInfo['status'] = [string](Get-OptProp $mpMan 'status' '')
            $modpackManifestInfo['packageComplete'] = (ConvertTo-RevivalBool -Value (Get-OptProp $mpMan 'packageComplete' $false))
            $modpackManifestInfo['payloadsMissing'] = @(Get-OptProp $mpMan 'payloadsMissing' @())
            if (@($modpackManifestInfo['payloadsMissing']).Count -gt 0) { $globalObs.Add('MODPACK_MANIFEST.json declara payloads ausentes: ' + (@($modpackManifestInfo['payloadsMissing']) -join ', ') + '. No se debe presentar el ModPack como completo.') }
        }
        catch { $modpackManifestInfo['error'] = $_.Exception.Message; $globalObs.Add('MODPACK_MANIFEST.json no se pudo leer: ' + $_.Exception.Message) }
    }
    else { $globalObs.Add('No existe output\MODPACK_MANIFEST.json; no se dispone de resumen del empaquetado para el informe de QA.') }

    # Artefactos install reales en work\iso_extracted\sources (los que alimentaron la ISO)
    $installArtifacts = @()
    $sourcesDir = Join-Path $root 'work\iso_extracted\sources'
    $artifactFiles = @()
    if (Test-Path -LiteralPath $sourcesDir -PathType Container) {
        $wimInSources = Join-Path $sourcesDir 'install.wim'
        if (Test-Path -LiteralPath $wimInSources -PathType Leaf) { $artifactFiles += Get-Item -LiteralPath $wimInSources }
        $artifactFiles += @(Get-ChildItem -LiteralPath $sourcesDir -Filter 'install*.swm' -File -ErrorAction SilentlyContinue | Sort-Object Name)
    }
    foreach ($af in $artifactFiles) {
        $ah = $null
        if (-not $SkipHash) { $ah = Get-RevivalFileHash -Path $af.FullName }
        $installArtifacts += [ordered]@{ name = $af.Name; path = (Get-RelativePathFromRoot -RootPath $root -Path $af.FullName); bytes = [int64]$af.Length; sizeMB = (Format-MB $af.Length); sha256 = $ah; source = 'work\iso_extracted\sources' }
    }
    if ($installArtifacts.Count -eq 0) {
        $stateFile = Join-Path $root 'work\build_state.json'
        if (Test-Path -LiteralPath $stateFile -PathType Leaf) {
            try {
                $stBuild = Read-RevivalJson -Path $stateFile
                $isoState = Get-OptProp $stBuild 'iso' $null
                $stArts = @(Get-OptProp $isoState 'installArtifacts' @())
                foreach ($a in $stArts) {
                    $installArtifacts += [ordered]@{ name = [string](Get-OptProp $a 'name' ''); path = [string](Get-OptProp $a 'path' ''); bytes = [int64](Get-OptProp $a 'bytes' 0); sizeMB = [double](Get-OptProp $a 'sizeMB' 0); sha256 = [string](Get-OptProp $a 'sha256' ''); source = 'work\build_state.json (declarado)' }
                }
            }
            catch { }
        }
        if ($installArtifacts.Count -eq 0) { $globalObs.Add('No se pudieron leer artefactos install.wim/install*.swm reales en work\iso_extracted\sources ni en work\build_state.json; el informe no puede acreditar su tamano.') }
        else { $globalObs.Add('Los tamanos de install.wim/SWM provienen de work\build_state.json porque work\iso_extracted\sources no esta disponible; no se re-midieron en disco.') }
    }
    else { $globalObs.Add('Los tamanos de install.wim/SWM se midieron sobre los archivos reales de work\iso_extracted\sources (origen de la ISO).') }
    $globalObs.Add('La arquitectura esperada de ambos escenarios es 64-bit (x64/amd64). Que el invitado sea realmente 64-bit solo queda confirmado si qa_guest.json lo acredita; este informe no lo asume.')

    # Helper de invitado (lo aporta el lead)
    $helperCandidates = @(
        (Join-Path $root 'core_postinstall\Verify-Build.ps1'),
        (Join-Path $root 'modpack\Verify-Build.ps1'),
        (Join-Path $root 'scripts\09_guest_verify.ps1'),
        (Join-Path $root 'scripts\Verify-Build.ps1')
    )
    $helperHost = ''
    foreach ($hc in $helperCandidates) { if (Test-Path -LiteralPath $hc -PathType Leaf) { $helperHost = $hc; break } }
    if (-not $helperHost) { $globalObs.Add('No se encontro Verify-Build.ps1 en el host (core_postinstall\Verify-Build.ps1, modpack\Verify-Build.ps1, scripts\09_guest_verify.ps1, scripts\Verify-Build.ps1). El runner puede preparar/arrancar/observar VMs, pero no tiene helper para copiar al invitado; las metricas funcionales quedaran null salvo que ya exista C:\RevivalQA\qa_guest.json en el invitado.') }

    # --- Deteccion de motor ---------------------------------------------------
    $engineInfo = Select-QaEngine -Requested $VmEngine
    Write-Log ('Motor solicitado: ' + $VmEngine + ' | detectado: ' + [string]$engineInfo['detected'] + ' | disponible: ' + [string]$engineInfo['available'] + $(if ($engineInfo['available']) { ' | version: ' + [string]$engineInfo['version'] + ' | ruta: ' + [string]$engineInfo['path'] } else { ' | ' + [string]$engineInfo['error'] })) 'INFO'
    if (-not $engineInfo['available']) { Write-Log ('Hipervisor NO disponible: ' + [string]$engineInfo['error']) 'WARN' }
    if (-not $engineInfo['available']) { $inputErrors.Add('Hipervisor no disponible: ' + [string]$engineInfo['error']) }

    # --- Configuracion de sesion ---------------------------------------------
    $script:Qa = [ordered]@{
        root = $root
        reportDir = $effectiveReportDir
        isoPath = $isoFull
        modpackPath = $modpackFull
        headless = $Headless.IsPresent
        cleanup = $Cleanup.IsPresent
        prepareOnly = ($mode -eq 'prepare')
        installTimeoutMinutes = $InstallTimeoutMinutes
        bootObservationSeconds = $BootObservationSeconds
        screenshotIntervalSeconds = $ScreenshotIntervalSeconds
        maxScreenshots = $MaxScreenshots
        guestWaitSeconds = $GuestWaitSeconds
        guestUser = $GuestUser
        guestPassword = $GuestPassword
        helperHost = $helperHost
        helperGuestPath = 'C:\RevivalQA\Verify-Build.ps1'
        helperGuestOutputPath = 'C:\RevivalQA\qa_guest.json'
    }

    # --- Escenarios -----------------------------------------------------------
    $specs = @(Get-QaScenarioSpecs | Where-Object { $Scenario -eq 'both' -or ([string]$_['name']) -eq $Scenario })
    $scenarios = New-Object System.Collections.Generic.List[object]
    foreach ($spec in $specs) {
        $sc = [ordered]@{
            name = [string]$spec['name']
            description = [string]$spec['description']
            architecture = '64-bit'
            expectedArchitecture = '64-bit'
            specs = [ordered]@{ ramMB = [int]$spec['ramMB']; cpus = [int]$spec['cpus']; firmware = [string]$spec['firmware']; disk = [string]$spec['diskLabel']; diskInterface = [string]$spec['diskInterface']; diskSizeGB = [int]$spec['diskSizeGB']; network = 'NAT'; bootOrder = 'DVD primero, luego disco' }
            status = 'skipped'
            mode = $mode
            runRequested = $Run.IsPresent
            prepareOnly = $PrepareOnly.IsPresent
            engine = $null
            vm = [ordered]@{ name = ''; created = $false; started = $false; stopped = $false; cleaned = $false; configVerified = $null; baseFolder = ''; diskPath = ''; infoFile = ''; startedAt = $null; finishedAt = $null; finalState = ''; processId = $null; monitorPort = $null; commandLine = '' }
            observationSeconds = $null
            bootTimeSeconds = $null
            ramUsedMB60s = $null
            checks = (New-QaChecks)
            guest = [ordered]@{ helperPathInGuest = 'C:\RevivalQA\Verify-Build.ps1'; guestOutputPath = 'C:\RevivalQA\qa_guest.json'; retrieved = $false; executed = $false; attempts = 0; archValid = $false; lastError = ''; sourceJson = ''; data = $null }
            screenshots = @()
            observations = @()
            errors = @()
        }
        $scenarios.Add($sc)
    }

    $report = [ordered]@{
        schemaVersion = 1
        generatedAt = Get-RevivalUtcTimestamp
        tool = 'scripts\08_test_vm.ps1'
        mode = $mode
        modeDescription = $(if ($mode -eq 'run') { 'run: arranque y observacion real de VM' } elseif ($mode -eq 'prepare') { 'prepare: solo crea/configura VMs, sin arrancar' } else { 'check: solo viabilidad, sin crear ni arrancar VMs' })
        project = [ordered]@{ name = [string](Get-OptProp (Get-RevivalConfig) 'projectName' 'Win7-x64-Revival'); version = [string](Get-OptProp (Get-RevivalConfig) 'version' ''); root = $root }
        reportDirectory = [ordered]@{ requested = $requestedReportDir; effective = $effectiveReportDir; fallbackUsed = $reportDirFallback; fallbackReason = $reportDirError; reportPath = $script:QaReportPath }
        engine = $engineInfo
        inputs = [ordered]@{
            outputRoot = $outRootFull
            iso = [ordered]@{ path = $isoFull; present = $isoExists; bytes = $isoBytes; sizeMB = $(if ($isoBytes) { Format-MB $isoBytes } else { $null }); sha256 = $isoSha; hashComputed = (-not $SkipHash) }
            modpack = [ordered]@{ path = $modpackFull; present = $modpackExists; kind = $modpackKind; bytes = $modpackBytes; sizeMB = $(if ($modpackBytes) { Format-MB $modpackBytes } else { $null }); files = $modpackFiles; sha256 = $modpackSha; manifest = $modpackManifestInfo }
            installArtifacts = @($installArtifacts)
            guestHelper = [ordered]@{ hostPath = $helperHost; presentInHost = ($helperHost -ne ''); expectedGuestPath = 'C:\RevivalQA\Verify-Build.ps1'; expectedGuestOutputPath = 'C:\RevivalQA\qa_guest.json'; contractVersion = 1; contract = 'qa_guest.json: schemaVersion, generatedAt, architecture="64-bit", bootTimeSeconds|null, ramUsedMB60s|null, checks{wuauservDisabled,smb1Disabled,tls12Https,supermiumRuns,vxkexRuns,toolkitRuns}=true|false|null, observations[], errors[].' }
        }
        expectedArchitecture = '64-bit'
        scenarioSelection = $Scenario
        scenarios = @($scenarios.ToArray())
        summary = $null
        overallStatus = 'blocked'
        passClaimed = $false
        qaPassed = $false
        guestHelperContract = [ordered]@{ outputPath = 'C:\RevivalQA\qa_guest.json'; helperPath = 'C:\RevivalQA\Verify-Build.ps1'; checks = @($script:QaCheckNames); nullMeans = 'no medido'; completedRule = 'solo completed si arquitectura 64-bit y los seis checks son booleanos reales en qa_guest.json'; hostDoesNotFabricate = $true }
        observations = @($globalObs.ToArray())
        errors = @($inputErrors.ToArray())
        notes = @(
            'Este informe es informativo. El runner no declara PASS ni aprueba la build automaticamente; qaPassed/passClaimed son siempre false.',
            'Sin hipervisor o sin insumos completos los escenarios quedan blocked con errores explicitos.',
            'Sin Guest Additions + credenciales (VirtualBox guestcontrol) no se pueden medir checks dentro del invitado: quedan null y el estado es partial tras arrancar.',
            'El runner no adjunta el ModPack a la VM ni instala Guest Additions. La aplicacion del ModPack y la generacion de qa_guest.json dependen del flujo de instalacion/Verify-Build.ps1 provisto por el proyecto.',
            'Codigo de salida 0 si el informe se pudo escribir, aunque overallStatus sea blocked o partial.'
        )
        cleanup = [ordered]@{ requested = $Cleanup.IsPresent; cleanedVms = @() }
        log = [ordered]@{ sourceLog = $script:LogFile; copiedTo = '' }
    }
    $script:QaReport = $report

    # --- Procesar escenarios ---------------------------------------------------
    foreach ($sc in $scenarios) {
        Write-Log ('--- Escenario ' + [string]$sc['name'] + ' (' + $mode + ') ---') 'STEP'
        if (-not $engineInfo['available'] -or $inputErrors.Count -gt 0) {
            $sc['status'] = 'blocked'
            foreach ($ie in $inputErrors) { $sc['errors'] = @($sc['errors']) + $ie }
            $sc['observations'] = @($sc['observations']) + 'Escenario bloqueado antes de crear la VM: faltan insumos requeridos o hipervisor. No se creo ninguna VM.'
            Write-Log ('Escenario ' + [string]$sc['name'] + ' bloqueado: ' + (@($inputErrors) -join ' | ')) 'WARN'
            Save-QaReport
            continue
        }
        if ($mode -eq 'check') {
            $sc['status'] = 'prepared'
            $sc['observations'] = @($sc['observations']) + ('Modo comprobacion de viabilidad: insumos e hipervisor (' + [string]$engineInfo['detected'] + ' ' + [string]$engineInfo['version'] + ') disponibles. No se creo ni arranco la VM; use -PrepareOnly para crearla o -Run para ejecutarla.')
            Save-QaReport
            continue
        }
        try {
            if ([string]$engineInfo['detected'] -eq 'VirtualBox') { Invoke-VBoxScenario -Scenario $sc -Engine $engineInfo['selected'] }
            elseif ([string]$engineInfo['detected'] -eq 'QEMU') { Invoke-QemuScenario -Scenario $sc -Engine $engineInfo['selected'] }
            else { throw 'Motor detectado desconocido: ' + [string]$engineInfo['detected'] }
        }
        catch {
            $msg = [string]$_.Exception.Message
            Write-Log ('ERROR no controlado en escenario ' + [string]$sc['name'] + ': ' + $msg) 'ERROR'
            $sc['errors'] = @($sc['errors']) + $msg
            if ($sc['status'] -ne 'completed' -and $sc['status'] -ne 'partial' -and $sc['status'] -ne 'blocked') { $sc['status'] = $(if ($sc['vm']['started']) { 'partial' } else { 'blocked' }) }
        }
        finally { Save-QaReport }
    }

    # --- Cierre -----------------------------------------------------------------
    $cleaned = @()
    foreach ($sc in $scenarios) { if ($sc['vm']['cleaned']) { $cleaned += [string]$sc['vm']['name'] } }
    $report['cleanup']['cleanedVms'] = @($cleaned)
    # Copia del log al directorio de informes
    try {
        $logDir = Join-Path $effectiveReportDir 'logs'
        if (-not (Test-Path -LiteralPath $logDir -PathType Container)) { New-Item -ItemType Directory -Path $logDir -Force | Out-Null }
        if ($script:LogFile -and (Test-Path -LiteralPath $script:LogFile -PathType Leaf)) {
            $destLog = Join-Path $logDir (Split-Path -Leaf $script:LogFile)
            Copy-Item -LiteralPath $script:LogFile -Destination $destLog -Force
            $report['log']['copiedTo'] = $destLog
        }
    }
    catch { Write-Log ('No se pudo copiar el log al directorio de informes: ' + $_.Exception.Message) 'WARN' }
    Update-QaSummary
    Save-QaReport
    if (-not (Test-Path -LiteralPath $script:QaReportPath -PathType Leaf)) { throw ('No se pudo escribir el informe de QA: ' + $script:QaReportPath) }
    $overall = [string]$report['overallStatus']
    Write-SectionBanner ('FASE 8 finalizada - estado global: ' + $overall)
    Write-Log ('Informe QA: ' + $script:QaReportPath + ' | escenarios=' + [string]$report['summary']['total'] + ' | prepared=' + [string]$report['summary']['prepared'] + ' | blocked=' + [string]$report['summary']['blocked'] + ' | partial=' + [string]$report['summary']['partial'] + ' | completed=' + [string]$report['summary']['completed'] + ' | passClaimed=false') 'OK'

    return [pscustomobject]@{
        Success = $true
        Mode = $mode
        OverallStatus = $overall
        ReportPath = $script:QaReportPath
        Engine = [string]$engineInfo['detected']
        EngineVersion = [string]$engineInfo['version']
        EngineAvailable = [bool]$engineInfo['available']
        Scenarios = @($scenarios.ToArray() | ForEach-Object { [pscustomobject]@{ Name = [string]$_['name']; Status = [string]$_['status']; VmName = [string]$_['vm']['name']; VmCreated = [bool]$_['vm']['created']; VmStarted = [bool]$_['vm']['started']; Errors = @($_['errors']) } })
        Summary = $report['summary']
        PassClaimed = $false
        LogFile = $script:LogFile
        ReportDirectory = $effectiveReportDir
    }
}
catch {
    Write-Log ('ERROR en Fase 8: ' + $_.Exception.Message) 'ERROR'
    throw
}
