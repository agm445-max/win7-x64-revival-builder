#requires -Version 2.0
<#
.SYNOPSIS
    Verificador invitado de Win7-x64-Revival (compatible con PowerShell 2.0).
.DESCRIPTION
    Se ejecuta DENTRO del Windows 7 instalado, preferentemente como Administrador.
    Mide RAM usada tras una espera de reposo, comprueba configuracion del sistema y
    hace pruebas de humo de los componentes instalados. Escribe JSON que el runner
    scripts\08_test_vm.ps1 puede recuperar por VirtualBox guestcontrol.

    Un check vale $true solo si la prueba positiva se observa; $false si la prueba
    falla; $null significa NO MEDIDO (por ejemplo, la aplicacion no esta instalada).
    No se inventan PASS ni tiempos de arranque.

.PARAMETER OutputPath
    Ruta del JSON. Por defecto C:\RevivalQA\qa_guest.json.
.PARAMETER SampleSeconds
    Espera antes de medir RAM (por defecto 60). Use 0 solo en pruebas de diagnóstico.
.PARAMETER TlsProbeUrl
    Endpoint que exige TLS 1.2. Por defecto https://tls-v1-2.badssl.com:1012/
.EXAMPLE
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File Verify-Build.ps1
#>
[CmdletBinding()]
param(
    [string]$OutputPath = 'C:\RevivalQA\qa_guest.json',
    [int]$SampleSeconds = 60,
    [string]$TlsProbeUrl = 'https://tls-v1-2.badssl.com:1012/'
)

$ErrorActionPreference = 'Continue'
$script:Observations = @()
$script:Errors = @()
$script:StartTime = Get-Date
$script:OwnDirectory = Split-Path -Parent $MyInvocation.MyCommand.Path

function Add-Observation {
    param([string]$Text)
    $script:Observations += $Text
}

function Add-ErrorMessage {
    param([string]$Text)
    $script:Errors += $Text
    $script:Observations += ('ERROR: ' + $Text)
}

function Get-RegistryValueSafe {
    param([string]$Path, [string]$Name)
    try {
        $item = Get-ItemProperty -LiteralPath $Path -Name $Name -ErrorAction Stop
        return $item.$Name
    }
    catch { return $null }
}

function Get-UsedRamMB {
    try {
        $cs = Get-WmiObject -Class Win32_ComputerSystem -ErrorAction Stop
        $os = Get-WmiObject -Class Win32_OperatingSystem -ErrorAction Stop
        $total = [double]$cs.TotalPhysicalMemory
        $free = [double]$os.FreePhysicalMemory * 1024.0
        $used = ($total - $free) / 1MB
        if ($used -lt 0) { $used = 0 }
        return [int][math]::Round($used)
    }
    catch {
        Add-ErrorMessage ('No se pudo medir la RAM: ' + $_.Exception.Message)
        return $null
    }
}

function Get-LastBootDurationSeconds {
    <#
    .SYNOPSIS
        Lee la duracion del ultimo arranque registrada por Diagnostico de rendimiento.
    .DESCRIPTION
        Windows 7 registra el evento 100 en el canal operativo
        Microsoft-Windows-Diagnostics-Performance/Operational cuando el arranque
        termina. El campo BootTime esta en milisegundos. Si el canal no existe,
        no hay eventos, el proceso no es Administrador o el esquema cambia, se
        devuelve $null: nunca se sustituye por el tiempo de actividad del sistema.
    #>
    $wevtutil = Join-Path $env:SystemRoot 'System32\wevtutil.exe'
    if (-not (Test-Path -LiteralPath $wevtutil -PathType Leaf)) { return $null }
    $previous = $ErrorActionPreference
    $raw = @()
    $code = 1
    $ErrorActionPreference = 'Continue'
    try {
        $raw = & $wevtutil qe 'Microsoft-Windows-Diagnostics-Performance/Operational' '/q:*[System[(EventID=100)]]' '/c:1' '/rd:true' '/f:xml' 2>$null
        $code = $LASTEXITCODE
    }
    catch { $code = 1 }
    finally { $ErrorActionPreference = $previous }
    if ($code -ne 0) { return $null }
    $xmlText = (@($raw | ForEach-Object { if ($null -ne $_) { [string]$_ } }) -join [Environment]::NewLine).Trim()
    if (-not $xmlText) { return $null }
    try {
        $doc = New-Object System.Xml.XmlDocument
        $doc.XmlResolver = $null
        $doc.LoadXml($xmlText)
    }
    catch { return $null }
    foreach ($node in @($doc.SelectNodes('//*[local-name()="EventData"]/*[local-name()="Data"]'))) {
        $name = [string]$node.GetAttribute('Name')
        if ($name -eq 'BootTime') {
            $ms = 0.0
            if ([double]::TryParse([string]$node.InnerText, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$ms) -and $ms -gt 0) {
                return [math]::Round(($ms / 1000.0), 1)
            }
        }
    }
    return $null
}

function Test-WuauservDisabled {
    try {
        $regStart = Get-RegistryValueSafe -Path 'HKLM:\SYSTEM\CurrentControlSet\Services\wuauserv' -Name 'Start'
        $svc = Get-WmiObject -Class Win32_Service -Filter "Name='wuauserv'" -ErrorAction Stop
        if ($null -eq $svc) { Add-Observation 'wuauserv: servicio no encontrado.'; return $false }
        $mode = [string]$svc.StartMode
        $ok = (($null -ne $regStart) -and ([int]$regStart -eq 4) -and ($mode -match '^(Disabled|Deshabilitado|Desativado)$'))
        Add-Observation ('wuauserv: Start=' + [string]$regStart + ', StartMode=' + $mode + ', State=' + [string]$svc.State + '.')
        return $ok
    }
    catch {
        Add-ErrorMessage ('No se pudo comprobar wuauserv: ' + $_.Exception.Message)
        return $false
    }
}

function Test-Smb1Disabled {
    try {
        $base = 'HKLM:\SYSTEM\CurrentControlSet\Services'
        $smb1 = Get-RegistryValueSafe -Path ($base + '\LanmanServer\Parameters') -Name 'SMB1'
        $mrxStart = Get-RegistryValueSafe -Path ($base + '\mrxsmb10') -Name 'Start'
        $deps = Get-RegistryValueSafe -Path ($base + '\LanmanWorkstation') -Name 'DependOnService'
        $stillDepends = $false
        foreach ($d in @($deps)) { if ([string]$d -ieq 'MRxSmb10') { $stillDepends = $true } }
        $ok = (($null -ne $smb1) -and ([int]$smb1 -eq 0) -and ($null -ne $mrxStart) -and ([int]$mrxStart -eq 4) -and (-not $stillDepends))
        Add-Observation ('SMBv1: LanmanServer\Parameters\SMB1=' + [string]$smb1 + '; mrxsmb10\Start=' + [string]$mrxStart + '; LanmanWorkstation depende de MRxSmb10=' + [string]$stillDepends + '.')
        return $ok
    }
    catch {
        Add-ErrorMessage ('No se pudo comprobar SMBv1: ' + $_.Exception.Message)
        return $false
    }
}

function Test-Tls12Https {
    $configured = $false
    try {
        $tlsClient = Get-RegistryValueSafe -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\SecurityProviders\SCHANNEL\Protocols\TLS 1.2\Client' -Name 'Enabled'
        $winhttp = Get-RegistryValueSafe -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Internet Settings\WinHttp' -Name 'DefaultSecureProtocols'
        if (($null -ne $tlsClient) -and ([int]$tlsClient -eq 1) -and ($null -ne $winhttp) -and (([int]$winhttp -band 0x800) -ne 0)) { $configured = $true }
        Add-Observation ('TLS 1.2: registro Client Enabled=' + [string]$tlsClient + ', WinHTTP DefaultSecureProtocols=' + [string]$winhttp + ', configurado=' + [string]$configured + '.')
    }
    catch {
        Add-ErrorMessage ('No se pudo leer configuracion TLS: ' + $_.Exception.Message)
    }
    try {
        # WinHTTP nativo usa SChannel y DefaultSecureProtocols; el endpoint badssl:1012 solo acepta TLS 1.2.
        $req = New-Object -ComObject WinHttp.WinHttpRequest.5.1
        $req.SetTimeouts(5000, 5000, 10000, 15000)
        $req.Open('GET', $TlsProbeUrl, $false)
        $req.Send()
        $status = [int]$req.Status
        Add-Observation ('Sonda HTTPS TLS 1.2 (' + $TlsProbeUrl + '): HTTP ' + [string]$status + '.')
        return ($configured -and ($status -ge 200) -and ($status -lt 400))
    }
    catch {
        Add-Observation ('Sonda HTTPS TLS 1.2 fallo: ' + $_.Exception.Message)
        return $false
    }
}

function Find-FirstFile {
    param([string[]]$Roots, [string[]]$Names)
    foreach ($root in $Roots) {
        if (-not (Test-Path -LiteralPath $root -PathType Container)) { continue }
        foreach ($name in $Names) {
            $direct = Join-Path $root $name
            if (Test-Path -LiteralPath $direct -PathType Leaf) { return $direct }
        }
        try {
            foreach ($f in @(Get-ChildItem -LiteralPath $root -Recurse -ErrorAction SilentlyContinue | Where-Object { -not $_.PSIsContainer })) {
                foreach ($name in $Names) {
                    if ($f.Name -ieq $name) { return $f.FullName }
                }
            }
        }
        catch { }
    }
    return ''
}

function Test-ExecutableRuns {
    param([string]$FilePath, [string]$Arguments = '', [int]$ObserveSeconds = 10)
    if (-not $FilePath -or -not (Test-Path -LiteralPath $FilePath -PathType Leaf)) { return $null }
    $proc = $null
    try {
        if ($Arguments) { $proc = Start-Process -FilePath $FilePath -ArgumentList $Arguments -PassThru -ErrorAction Stop }
        else { $proc = Start-Process -FilePath $FilePath -PassThru -ErrorAction Stop }
        Start-Sleep -Seconds $ObserveSeconds
        $proc.Refresh()
        if ($proc.HasExited) {
            if ($proc.ExitCode -eq 0) {
                Add-Observation ('Prueba de humo: "' + [System.IO.Path]::GetFileName($FilePath) + '" termino con codigo 0 tras ' + [string]$ObserveSeconds + ' s.')
                return $true
            }
            Add-Observation ('Prueba de humo: "' + [System.IO.Path]::GetFileName($FilePath) + '" salio antes de tiempo con codigo ' + [string]$proc.ExitCode + '.')
            return $false
        }
        Add-Observation ('Prueba de humo: "' + [System.IO.Path]::GetFileName($FilePath) + '" sigue en ejecucion tras ' + [string]$ObserveSeconds + ' s; se cierra la instancia iniciada por el verificador.')
        & taskkill.exe /PID $proc.Id /T /F 2>&1 | Out-Null
        return $true
    }
    catch {
        Add-Observation ('Prueba de humo: no se pudo ejecutar "' + [string]$FilePath + '": ' + $_.Exception.Message)
        return $false
    }
}

function Test-Supermium {
    $roots = @(
        (Join-Path $env:ProgramFiles 'Supermium'),
        (Join-Path $env:ProgramFiles 'Supermium\Application'),
        (Join-Path ${env:ProgramFiles(x86)} 'Supermium'),
        'C:\RevivalTools\Supermium',
        'C:\RevivalTools\Apps\Supermium',
        (Join-Path $env:LOCALAPPDATA 'Supermium\Application'),
        (Join-Path $env:LOCALAPPDATA 'Supermium')
    )
    $exe = Find-FirstFile -Roots $roots -Names @('supermium.exe', 'chrome.exe')
    if (-not $exe) {
        Add-Observation 'Supermium: ejecutable no encontrado; check no medido (null).'
        return $null
    }
    $profileDir = Join-Path $env:TEMP ('Win7Revival_QA_Supermium_' + (Get-Date -Format 'yyyyMMdd_HHmmss'))
    $supermiumArgs = '--no-first-run --no-default-browser-check --disable-background-mode --user-data-dir="' + $profileDir + '" about:blank'
    Add-Observation ('Supermium: ejecutable localizado en ' + $exe + '.')
    return (Test-ExecutableRuns -FilePath $exe -Arguments $supermiumArgs -ObserveSeconds 12)
}

function Test-VxKex {
    $roots = @(
        'C:\Program Files\VxKex', 'C:\Program Files\VxKex NEXT', 'C:\Program Files\VxKex-NEXT',
        'C:\Program Files (x86)\VxKex', 'C:\RevivalTools\VxKex', 'C:\RevivalTools\VxKex-NEXT',
        'C:\RevivalTools\Apps\VxKex', 'C:\RevivalTools\Apps\VxKex-NEXT'
    )
    $exe = Find-FirstFile -Roots $roots -Names @('VxKex.exe', 'VxKexConfig.exe', 'VxKexNext.exe', 'VxKexNEXT.exe')
    if ($exe) {
        Add-Observation ('VxKex: ejecutable localizado en ' + $exe + '.')
        $smoke = Test-ExecutableRuns -FilePath $exe -Arguments '' -ObserveSeconds 8
        if ($null -ne $smoke) { return $smoke }
    }
    try {
        $drivers = @(Get-WmiObject -Class Win32_SystemDriver -ErrorAction Stop | Where-Object { $_.Name -match '^(VxKex|VXKEX|vxkex)' })
        if ($drivers.Count -gt 0) {
            foreach ($d in $drivers) { Add-Observation ('VxKex: driver ' + $d.Name + ' State=' + $d.State + ' StartMode=' + $d.StartMode + '.') }
            if (@($drivers | Where-Object { $_.State -eq 'Running' }).Count -gt 0) {
                Add-Observation 'VxKex: componente de kernel cargado y en ejecucion; no se hizo prueba de humo de GUI.'
                return $true
            }
            return $false
        }
    }
    catch { Add-Observation ('VxKex: no se pudo consultar drivers: ' + $_.Exception.Message) }
    Add-Observation 'VxKex-NEXT: no se encontro una instalacion reconocible; check no medido (null).'
    return $null
}

function Test-Toolkit {
    $roots = @('C:\RevivalTools', 'C:\ProgramData\Win7Revival', 'C:\Win7_x64_Revival_ModPack', $script:OwnDirectory)
    $scriptPath = Find-FirstFile -Roots $roots -Names @('Win7RevivalToolkit.ps1')
    if (-not $scriptPath) {
        Add-Observation 'Centro Win7 Revival: no se encontro Win7RevivalToolkit.ps1; check no medido (null).'
        return $null
    }
    $psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $arguments = '-NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "' + $scriptPath + '"'
    Add-Observation ('Centro Win7 Revival: script localizado en ' + $scriptPath + '.')
    return (Test-ExecutableRuns -FilePath $psExe -Arguments $arguments -ObserveSeconds 10)
}

try {
    $dir = Split-Path -Parent $OutputPath
    if (-not (Test-Path -LiteralPath $dir)) { [void](New-Item -ItemType Directory -Path $dir -Force -ErrorAction Stop) }

    $arch = [string]$env:PROCESSOR_ARCHITECTURE
    $archW6432 = [string]$env:PROCESSOR_ARCHITEW6432
    $is64 = ($arch -eq 'AMD64' -or $archW6432 -eq 'AMD64')
    $architecture = '32-bit'
    if ($is64) { $architecture = '64-bit' }
    Add-Observation ('Arquitectura del proceso: ' + $arch + '; PROCESSOR_ARCHITEW6432=' + $archW6432 + '; resultado=' + $architecture + '.')

    $osInfo = Get-WmiObject -Class Win32_OperatingSystem -ErrorAction SilentlyContinue
    if ($osInfo) { Add-Observation ('Sistema: ' + $osInfo.Caption + ' ' + $osInfo.Version + ' build ' + $osInfo.BuildNumber + '.') }
    $uptimeBefore = $null
    if ($osInfo) {
        try {
            $boot = [System.Management.ManagementDateTimeConverter]::ToDateTime($osInfo.LastBootUpTime)
            $uptimeBefore = ((Get-Date) - $boot).TotalSeconds
            Add-Observation ('Tiempo desde el ultimo arranque antes de la espera: ' + [math]::Round($uptimeBefore, 1) + ' s. No es una medicion exacta de la duracion del arranque.')
        } catch { }
    }
    Add-Observation ('Espera de reposo: ' + [string]$SampleSeconds + ' s antes de medir RAM.')
    if ($SampleSeconds -gt 0) { Start-Sleep -Seconds $SampleSeconds }
    $ramUsed = Get-UsedRamMB
    if ($ramUsed -ne $null) { Add-Observation ('RAM usada tras la espera: ' + [string]$ramUsed + ' MB.') }

    # Duracion real del ultimo arranque segun el registro de rendimiento; null si no se puede leer.
    $bootDuration = Get-LastBootDurationSeconds
    if ($null -eq $bootDuration) {
        Add-Observation 'Duracion del ultimo arranque: no disponible (canal de Diagnostico de rendimiento sin evento 100 legible o sin permisos); bootTimeSeconds=null.'
    }
    else {
        Add-Observation ('Duracion del ultimo arranque segun evento 100 de Diagnostico de rendimiento: ' + [string]$bootDuration + ' s.')
    }

    $checks = @{}
    $checks['wuauservDisabled'] = Test-WuauservDisabled
    $checks['smb1Disabled'] = Test-Smb1Disabled
    $checks['tls12Https'] = Test-Tls12Https
    $checks['supermiumRuns'] = Test-Supermium
    $checks['vxkexRuns'] = Test-VxKex
    $checks['toolkitRuns'] = Test-Toolkit

    $report = @{
        schemaVersion = 1
        generatedAt = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
        architecture = $architecture
        bootTimeSeconds = $bootDuration
        ramUsedMB60s = $ramUsed
        sampleSeconds = $SampleSeconds
        checks = $checks
        observations = @($script:Observations)
        errors = @($script:Errors)
    }
    Add-Type -AssemblyName System.Web.Extensions -ErrorAction SilentlyContinue
    $serializer = New-Object System.Web.Script.Serialization.JavaScriptSerializer
    $serializer.MaxJsonLength = 4194304
    $json = $serializer.Serialize($report)
    [System.IO.File]::WriteAllText($OutputPath, $json, (New-Object System.Text.UTF8Encoding($false)))
    Write-Host ('Informe QA escrito en ' + $OutputPath)
    exit 0
}
catch {
    $fallback = @{
        schemaVersion = 1
        generatedAt = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
        architecture = 'unknown'
        bootTimeSeconds = $null
        ramUsedMB60s = $null
        checks = @{ wuauservDisabled = $null; smb1Disabled = $null; tls12Https = $null; supermiumRuns = $null; vxkexRuns = $null; toolkitRuns = $null }
        observations = @($script:Observations)
        errors = @($script:Errors + ('Fallo fatal del verificador: ' + $_.Exception.Message))
    }
    try {
        $serializer = New-Object System.Web.Script.Serialization.JavaScriptSerializer
        $json = $serializer.Serialize($fallback)
        [System.IO.File]::WriteAllText($OutputPath, $json, (New-Object System.Text.UTF8Encoding($false)))
    }
    catch { }
    Write-Host ('Verify-Build fallo: ' + $_.Exception.Message)
    exit 1
}
