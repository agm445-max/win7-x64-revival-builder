#requires -Version 2.0
<#
.SYNOPSIS
    Hardening de red y sistema en vivo para Windows 7 SP1 x64.
.DESCRIPTION
    - Habilita el Firewall de Windows en todos los perfiles con política
      blockinbound,allowoutbound.
    - Crea reglas explícitas, idempotentes y con prefijo Win7Revival_Block_
      para TCP y UDP en los puertos 135,137,138,139,445,3389,5985,5986,
      en entrada y salida.
    - Desactiva NetBIOS sobre TCP/IP (SetTcpipNetbios(2)) en adaptadores IPEnabled
      y comprueba el resultado en el registro.
    - Activa DEP estricto con bcdedit /set {current} nx AlwaysOn.
    - Aplica DNS seguro (Quad9 o Cloudflare) a los adaptadores IPEnabled.
    - Instala Simplewall de forma opcional sólo si enableSimplewall=true, hay
      payload y el catálogo define argumentos silenciosos conocidos.
    - Prepara un lanzador guiado de 0patch Agent si hay payload; nunca lo
      instala en silencio ni descarga binarios sin SHA-256 verificado.
    - Con -DryRun no modifica firewall, WMI, BCD, registro ni crea archivos en
      C:\RevivalTools. No promete seguridad absoluta.
#>
[CmdletBinding()]
param(
    [switch]$DryRun,
    [switch]$Quiet
)

$ErrorActionPreference = 'Stop'
$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $scriptDir 'lib\Revival.Common.ps1')
. (Join-Path $scriptDir 'lib\Revival.ModernApps.ps1')

$script:CoreFailures = 0
$script:Results = @()

function Add-FwResult {
    param([string]$Area, [string]$Status, [string]$Detail, [bool]$EssentialFailure = $false)
    $script:Results += (New-Object PSObject -Property @{ Area = $Area; Status = $Status; Detail = $Detail })
    if ($EssentialFailure) { $script:CoreFailures++ }
    $level = 'INFO'
    switch ($Status) {
        'APLICADO' { $level = 'OK' }
        'VERIFICADO' { $level = 'OK' }
        'OBJETIVO INCUMPLIDO' { $level = 'ERROR' }
        'ADVERTENCIA' { $level = 'WARN' }
        'OMITIDO' { $level = 'WARN' }
        'GUÍA LISTA' { $level = 'OK' }
        'SIMULADO' { $level = 'INFO' }
    }
    Write-RevivalLog -Message ('[' + $Status + '] ' + $Area + ': ' + $Detail) -Level $level -Quiet:$Quiet
}

function Get-SystemToolPath {
    param([string]$Name)
    $candidate = Join-Path $env:SystemRoot ('System32\' + $Name)
    if (Test-Path -LiteralPath $candidate) { return $candidate }
    $cmd = Get-Command $Name -ErrorAction SilentlyContinue
    if ($null -ne $cmd) { return [string]$cmd.Definition }
    return ''
}

function Invoke-Netsh {
    param([string]$ArgumentLine, [int]$TimeoutSeconds = 45)
    $netshPath = Get-SystemToolPath -Name 'netsh.exe'
    if (Test-RevivalStringEmpty $netshPath) {
        return (New-Object PSObject -Property @{ Success = $false; ExitCode = 127; Output = @('No se encontró netsh.exe'); ErrorOutput = @(); TimedOut = $false; Message = 'netsh.exe no disponible.' })
    }
    return (Invoke-RevivalProcess -FilePath $netshPath -Arguments $ArgumentLine -TimeoutSeconds $TimeoutSeconds)
}

function Write-ProcessTrace {
    param([object]$Result, [string]$Prefix)
    if ($null -eq $Result) { return }
    foreach ($line in @($Result.Output)) { if (-not (Test-RevivalStringEmpty $line)) { Write-RevivalLog -Message ('  ' + $Prefix + ': ' + $line) -Level 'DEBUG' -Quiet:$Quiet } }
    foreach ($line in @($Result.ErrorOutput)) { if (-not (Test-RevivalStringEmpty $line)) { Write-RevivalLog -Message ('  ' + $Prefix + ' (stderr): ' + $line) -Level 'WARN' -Quiet:$Quiet } }
}

function Get-NetbiosOptionsFromRegistry {
    param([string]$SettingId)
    $baseKey = $null
    $subKey = $null
    try {
        $baseKey = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey('SYSTEM\CurrentControlSet\Services\NetBT\Parameters\Interfaces', $false)
        if ($null -eq $baseKey) { return $null }
        $subName = 'Tcpip_' + $SettingId
        $subKey = $baseKey.OpenSubKey($subName, $false)
        if ($null -eq $subKey) {
            foreach ($candidate in $baseKey.GetSubKeyNames()) {
                if ($candidate.ToLowerInvariant() -eq $subName.ToLowerInvariant()) {
                    $subKey = $baseKey.OpenSubKey($candidate, $false)
                    break
                }
            }
        }
        if ($null -eq $subKey) { return $null }
        $value = $subKey.GetValue('NetbiosOptions')
        if ($null -eq $value) { return $null }
        return [int]$value
    }
    catch { return $null }
    finally {
        if ($null -ne $subKey) { $subKey.Close() }
        if ($null -ne $baseKey) { $baseKey.Close() }
    }
}

function Get-ZeroPatchLauncherPath {
    return (Join-Path (Get-RevivalToolsRoot) 'Security\Instalar_0patch_Agent.cmd')
}

function Invoke-SchtasksTool {
    param([string]$SchTasksPath, [string]$ArgumentLine, [int]$TimeoutSeconds = 25)
    if (Test-RevivalStringEmpty $SchTasksPath) {
        return (New-Object PSObject -Property @{ Success = $false; ExitCode = 127; Output = @(); ErrorOutput = @(); TimedOut = $false; Message = 'schtasks.exe no disponible.' })
    }
    return (Invoke-RevivalProcess -FilePath $SchTasksPath -Arguments $ArgumentLine -TimeoutSeconds $TimeoutSeconds)
}

function Disable-RevivalTelemetryTasks {
    <#
    .SYNOPSIS
        Deshabilita sólo las tareas de telemetría/GWX/EOS solicitadas por la Fase 4
        offline, y sólo si existen. Con -DryRun no ejecuta /Change ni /DISABLE.
        Nunca lanza excepción por tareas ausentes o por schtasks no disponible.
    #>
    param(
        [string]$SchTasksPath,
        [switch]$DryRun,
        [switch]$LogQuiet
    )
    $result = New-Object PSObject -Property @{
        Available = $false
        Found = @()
        Disabled = @()
        WouldDisable = @()
        Failed = @()
        Message = ''
    }
    if (Test-RevivalStringEmpty $SchTasksPath) {
        $result.Message = 'No se encontró schtasks.exe; no se revisaron las tareas.'
        return $result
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
    $foundList = @()
    $failedList = @()
    $changedList = @()
    $wouldList = @()

    # Descubrimiento de tareas GWX/EOS bajo \Microsoft\Windows\Setup\ (sin tocar otras rutas).
    $csv = Invoke-SchtasksTool -SchTasksPath $SchTasksPath -ArgumentLine '/Query /FO CSV /NH' -TimeoutSeconds 35
    if ($csv.Success) {
        foreach ($line in @($csv.Output)) {
            $taskName = ''
            if ([string]$line -match '^"([^"]+)"') { $taskName = $Matches[1] }
            elseif ([string]$line -match '^([^,]+),') { $taskName = $Matches[1].Trim('"') }
            if (-not (Test-RevivalStringEmpty $taskName) -and $taskName -match '(?i)^\\Microsoft\\Windows\\Setup\\(gwx|GWXTriggers)\\') {
                $foundList += $taskName
            }
        }
    }
    else {
        Write-RevivalLog -Message ('  schtasks /Query /FO CSV no devolvió una lista completa (código ' + $csv.ExitCode + '); se continuará con las rutas conocidas y las que existan.' ) -Level 'DEBUG' -Quiet:$LogQuiet
    }

    foreach ($task in $staticTasks) { $foundList += $task }

    $unique = @()
    $seen = @{}
    foreach ($task in $foundList) {
        $key = ([string]$task).ToLowerInvariant()
        if (-not $seen.ContainsKey($key)) {
            $seen[$key] = $true
            $unique += [string]$task
        }
    }

    foreach ($task in $unique) {
        $escapedTask = ([string]$task).Replace('"', '""')
        $query = Invoke-SchtasksTool -SchTasksPath $SchTasksPath -ArgumentLine ('/Query /TN "' + $escapedTask + '"') -TimeoutSeconds 20
        if (-not $query.Success) {
            # La tarea no existe (o no es accesible): no es un error y no se toca.
            continue
        }
        $result.Found += [string]$task
        if ($DryRun) {
            $wouldList += [string]$task
            Write-RevivalLog -Message ('  [DryRun] Se deshabilitaría tarea existente: ' + $task) -Level 'INFO' -Quiet:$LogQuiet
            continue
        }
        $change = Invoke-SchtasksTool -SchTasksPath $SchTasksPath -ArgumentLine ('/Change /TN "' + $escapedTask + '" /DISABLE') -TimeoutSeconds 20
        if ($change.Success) {
            $changedList += [string]$task
            Write-RevivalLog -Message ('  Tarea deshabilitada: ' + $task) -Level 'OK' -Quiet:$LogQuiet
        }
        else {
            $failedList += ([string]$task + ' (código ' + $change.ExitCode + ')')
            Write-RevivalLog -Message ('  No se pudo deshabilitar la tarea existente ' + $task + ' (código ' + $change.ExitCode + '); se continúa sin fallar la etapa.') -Level 'WARN' -Quiet:$LogQuiet
        }
    }
    $result.Available = $true
    $result.Disabled = @($changedList)
    $result.WouldDisable = @($wouldList)
    $result.Failed = @($failedList)
    if ($DryRun) { $result.Message = 'Simulación: tareas existentes encontradas=' + @($result.Found).Length + '; se habrían deshabilitado=' + @($wouldList).Length + '.' }
    else { $result.Message = 'Tareas existentes encontradas=' + @($result.Found).Length + '; deshabilitadas=' + @($changedList).Length + '; fallidas=' + @($failedList).Length + '.' }
    return $result
}

$settings = Get-RevivalSettings
$isAdmin = Test-RevivalAdministrator
$platform = Get-RevivalPlatformInfo
$logFile = Initialize-RevivalLog -Name 'FirewallHardening'
$version = Get-RevivalModpackVersion
Write-RevivalLog -Message '============================================================' -Level 'STEP' -Quiet:$Quiet
Write-RevivalLog -Message ('FirewallHardening - ModPack Win7 x64 Revival v' + $version) -Level 'STEP' -Quiet:$Quiet
Write-RevivalLog -Message ('Plataforma: ' + $platform.Summary) -Quiet:$Quiet
if ($logFile) { Write-RevivalLog -Message ('Log: ' + $logFile) -Level 'DEBUG' -Quiet:$Quiet }

$dnsProvider = [string]$settings['dnsProvider']
$dnsServers = @('9.9.9.9', '149.112.112.112')
$dnsLabel = 'Quad9'
if ($dnsProvider -ieq 'Cloudflare') {
    $dnsServers = @('1.1.1.2', '1.0.0.2')
    $dnsLabel = 'Cloudflare'
}
elseif ($dnsProvider -ne 'Quad9') {
    Write-RevivalLog -Message ('Valor dnsProvider no reconocido ("' + $dnsProvider + '"); se usará Quad9 por defecto.') -Level 'WARN' -Quiet:$Quiet
    $dnsLabel = 'Quad9'
}
$blockedPorts = @(135, 137, 138, 139, 445, 3389, 5985, 5986)
$protocols = @('TCP', 'UDP')
$directions = @('in', 'out')
$blockedNetBiosValue = 2
$deferredHints = @()

if ($DryRun) {
    Write-RevivalLog -Message 'MODO SIMULACIÓN (-DryRun): no se ejecutan comandos netsh de modificación, bcdedit /set, SetTcpipNetbios, SetDNSServerSearchOrder ni instaladores; no se crean carpetas en C:\RevivalTools.' -Level 'WARN' -Quiet:$Quiet
    if (-not $platform.IsWin7Sp1X64) { Write-RevivalLog -Message 'La plataforma actual no es Windows 7 SP1 x64; la simulación continúa sólo con fines de prueba.' -Level 'WARN' -Quiet:$Quiet }
    Add-FwResult 'Firewall de Windows' 'SIMULADO' 'Se ejecutaría: netsh advfirewall set allprofiles state on; netsh advfirewall set allprofiles firewallpolicy blockinbound,allowoutbound.'
    $ruleCount = 0
    foreach ($dir in $directions) {
        foreach ($proto in $protocols) {
            foreach ($port in $blockedPorts) {
                $ruleName = 'Win7Revival_Block_' + $dir + '_' + $proto + '_' + $port
                $ruleCount++
            }
        }
    }
    Add-FwResult 'Reglas de bloqueo' 'SIMULADO' ('Se eliminarían por nombre (si existieran) y se crearían ' + $ruleCount + ' reglas de entrada y salida para TCP/UDP en los puertos ' + ($blockedPorts -join ', ') + ', con prefijo Win7Revival_Block_.')
    $dryAdapters = @()
    try { $dryAdapters = @(Get-WmiObject -Class Win32_NetworkAdapterConfiguration -Filter 'IPEnabled=TRUE' -ErrorAction SilentlyContinue) } catch { $dryAdapters = @() }
    Add-FwResult 'NetBIOS sobre TCP/IP' 'SIMULADO' ('Se llamaría a SetTcpipNetbios(2) en ' + $dryAdapters.Length + ' adaptador(es) IPEnabled y se comprobaría NetbiosOptions en el registro.')
    Add-FwResult 'DEP estricto' 'SIMULADO' 'Se ejecutaría: bcdedit.exe /set {current} nx AlwaysOn.'
    Add-FwResult 'DNS seguro' 'SIMULADO' ('Se aplicarían los servidores ' + ($dnsServers -join ' y ') + ' (' + $dnsLabel + ') con SetDNSServerSearchOrder en los adaptadores IPEnabled (' + $dryAdapters.Length + ' detectado(s) para el plan).')
    foreach ($dryAdapter in $dryAdapters) {
        Write-RevivalLog -Message ('  Adaptador IPEnabled: ' + [string]$dryAdapter.Description + ' | SettingID: ' + [string]$dryAdapter.SettingID) -Quiet:$Quiet
    }

    $catalogDry = Get-RevivalAppCatalog
    if ([bool]$settings['enableSimplewall']) {
        $swApp = Get-RevivalAppById -Catalog $catalogDry -AppId 'simplewall'
        if ($null -eq $swApp) {
            Add-FwResult 'Simplewall (opcional)' 'ADVERTENCIA' 'No se pudo cargar la entrada simplewall del catálogo; no se simula una instalación.'
        }
        else {
            $swStatus = Get-RevivalAppUiStatus -App $swApp -Settings $settings
            if ($swStatus.Files.Length -gt 0) {
                Add-FwResult 'Simplewall (opcional)' 'SIMULADO' ('Se instalaría ' + $swStatus.Files[0].Name + ' de forma silenciosa usando los argumentos documentados del catálogo (' + $swApp.silentArgs + ').')
            }
            else {
                Add-FwResult 'Simplewall (opcional)' 'OMITIDO' ('Habilitado en configuración pero sin payload local: ' + $swStatus.Hint)
            }
        }
    }
    else {
        Add-FwResult 'Simplewall (opcional)' 'OMITIDO' 'enableSimplewall=false en la configuración.'
    }

    $zpAppDry = $null
    if ($catalogDry.Loaded) { $zpAppDry = Get-RevivalAppById -Catalog $catalogDry -AppId '0patch-agent' }
    if ([bool]$settings['enableZeroPatchOption']) {
        $zpFilesDry = @()
        if ($null -ne $zpAppDry) { $zpFilesDry = @(Get-RevivalAppPayloadFiles -App $zpAppDry) }
        if ($zpFilesDry.Length -gt 0) {
            Add-FwResult '0patch Agent (opcional)' 'SIMULADO' ('Se copiaría ' + $zpFilesDry[0].Name + ' y se crearía el lanzador guiado ' + (Get-ZeroPatchLauncherPath) + '; no se instalaría en silencio.')
        }
        else {
            Add-FwResult '0patch Agent (opcional)' 'OMITIDO' 'Sin payload local; no se instalaría nada. Puede descargarlo manualmente desde https://0patch.com/download.htm.'
        }
    }
    else {
        Add-FwResult '0patch Agent (opcional)' 'OMITIDO' 'enableZeroPatchOption=false en la configuración.'
    }
    $schDryPath = Get-SystemToolPath -Name 'schtasks.exe'
    $taskDry = Disable-RevivalTelemetryTasks -SchTasksPath $schDryPath -DryRun -LogQuiet:$Quiet
    if ($taskDry.Available) {
        Add-FwResult 'Tareas de telemetría/GWX/EOS' 'SIMULADO' ('Se consultarían y, si existieran, se deshabilitarían sólo tareas de telemetría/GWX/EOS de la lista de la Fase 4 mediante schtasks /Change /TN ... /DISABLE. ' + $taskDry.Message)
    }
    else {
        Add-FwResult 'Tareas de telemetría/GWX/EOS' 'ADVERTENCIA' ('No se pudo consultar schtasks para la simulación: ' + $taskDry.Message)
    }
    Write-RevivalLog -Message 'Simulación de FirewallHardening completada sin cambios en el sistema.' -Level 'STEP' -Quiet:$Quiet
    exit 0
}

if (-not $isAdmin) {
    Write-RevivalLog -Message 'Se requieren permisos de Administrador para FirewallHardening. Ejecute el ModPack desde Instalar_Win7_Revival_Mod.bat o eleve el Centro Win7 Revival.' -Level 'ERROR' -Quiet:$Quiet
    exit 2
}
if (-not $platform.IsWin7Sp1X64) {
    Write-RevivalLog -Message ('FirewallHardening está destinado a Windows 7 SP1 x64. Plataforma detectada: ' + $platform.Summary) -Level 'ERROR' -Quiet:$Quiet
    exit 3
}

try {
    # ------------------------------------------------------------------
    # 1. Firewall de Windows: activar y política predeterminada
    # ------------------------------------------------------------------
    $r1 = Invoke-Netsh -ArgumentLine 'advfirewall set allprofiles state on'
    Write-ProcessTrace -Result $r1 -Prefix 'netsh state on'
    $r2 = Invoke-Netsh -ArgumentLine 'advfirewall set allprofiles firewallpolicy blockinbound,allowoutbound'
    Write-ProcessTrace -Result $r2 -Prefix 'netsh firewallpolicy'
    if ($r1.Success -and $r2.Success) {
        Add-FwResult 'Firewall de Windows' 'APLICADO' 'Todos los perfiles activados con política blockinbound,allowoutbound.'
        $show = Invoke-Netsh -ArgumentLine 'advfirewall show allprofiles' -TimeoutSeconds 30
        Write-ProcessTrace -Result $show -Prefix 'netsh show allprofiles'
    }
    else {
        $detail = 'No se pudo confirmar la activación completa: state exit=' + $r1.ExitCode + '; firewallpolicy exit=' + $r2.ExitCode + '.'
        Add-FwResult 'Firewall de Windows' 'OBJETIVO INCUMPLIDO' $detail $true
    }

    # ------------------------------------------------------------------
    # 2. Reglas explícitas inbound/outbound para los puertos indicados
    # ------------------------------------------------------------------
    $rulesOk = 0
    $rulesFail = 0
    foreach ($dir in $directions) {
        foreach ($proto in $protocols) {
            foreach ($port in $blockedPorts) {
                $ruleName = 'Win7Revival_Block_' + $dir + '_' + $proto + '_' + $port
                # Idempotencia: borrar la regla previa con el mismo nombre (si no existe, netsh devuelve error y se ignora).
                $del = Invoke-Netsh -ArgumentLine ('advfirewall firewall delete rule name="' + $ruleName + '"') -TimeoutSeconds 30
                if (-not $del.Success) { Write-RevivalLog -Message ('  Regla previa no encontrada o no eliminada: ' + $ruleName + ' (código ' + $del.ExitCode + ').') -Level 'DEBUG' -Quiet:$Quiet }
                # Entrante: el puerto bloqueado es el destino local (localport).
                # Saliente: una conexion del cliente usa un puerto origen efimero;
                # el puerto del servicio bloqueado (445, 3389, etc.) es el destino
                # remoto, por lo que debe filtrarse con remoteport.
                $portSelector = 'localport=' + $port
                if ($dir -eq 'out') { $portSelector = 'remoteport=' + $port }
                $addLine = 'advfirewall firewall add rule name="' + $ruleName + '" dir=' + $dir + ' action=block protocol=' + $proto + ' ' + $portSelector + ' profile=any enable=yes'
                $add = Invoke-Netsh -ArgumentLine $addLine -TimeoutSeconds 30
                if ($add.Success) {
                    $rulesOk++
                }
                else {
                    $rulesFail++
                    Write-ProcessTrace -Result $add -Prefix ('netsh add ' + $ruleName)
                    Write-RevivalLog -Message ('No se pudo crear la regla ' + $ruleName + ' (código ' + $add.ExitCode + ').') -Level 'ERROR' -Quiet:$Quiet
                }
            }
        }
    }
    if ($rulesFail -eq 0 -and $rulesOk -eq 32) {
        Add-FwResult 'Reglas de bloqueo' 'APLICADO' '32 reglas creadas (8 puertos x 2 protocolos x entrada/salida) con prefijo Win7Revival_Block_.'
    }
    else {
        Add-FwResult 'Reglas de bloqueo' 'OBJETIVO INCUMPLIDO' ('Reglas creadas: ' + $rulesOk + ' de 32; fallidas: ' + $rulesFail + '.') $true
    }

    # ------------------------------------------------------------------
    # 3. NetBIOS sobre TCP/IP
    # ------------------------------------------------------------------
    $adapters = @()
    try { $adapters = @(Get-WmiObject -Class Win32_NetworkAdapterConfiguration -Filter 'IPEnabled=TRUE' -ErrorAction Stop) } catch {
        Add-FwResult 'NetBIOS sobre TCP/IP' 'ADVERTENCIA' ('No se pudieron enumerar adaptadores IPEnabled: ' + $_.Exception.Message)
    }
    if ($adapters.Length -eq 0) {
        Add-FwResult 'NetBIOS sobre TCP/IP' 'ADVERTENCIA' 'No se encontraron adaptadores con IPEnabled=TRUE; no se llamó a SetTcpipNetbios.'
    }
    else {
        $nbOk = 0
        $nbFail = 0
        foreach ($adapter in $adapters) {
            $desc = [string]$adapter.Description
            $settingId = [string]$adapter.SettingID
            try {
                $raw = $adapter.SetTcpipNetbios($blockedNetBiosValue)
                $rv = $raw
                if ($null -ne $raw -and $null -ne $raw.PSObject.Properties['ReturnValue']) { $rv = $raw.ReturnValue }
                $rvInt = -1
                try { $rvInt = [int]$rv } catch { $rvInt = -1 }
                if ($rvInt -eq 0 -or $rvInt -eq 1) {
                    $regVal = Get-NetbiosOptionsFromRegistry -SettingId $settingId
                    if ($regVal -eq 2) {
                        $nbOk++
                        Add-FwResult ('NetBIOS [' + $desc + ']') 'VERIFICADO' ('SetTcpipNetbios(2) devolvió ' + $rvInt + '; NetbiosOptions=2 verificado en el registro.') 
                    }
                    elseif ($null -eq $regVal) {
                        $nbOk++
                        Add-FwResult ('NetBIOS [' + $desc + ']') 'ADVERTENCIA' ('SetTcpipNetbios(2) devolvió ' + $rvInt + ', pero no se encontró NetbiosOptions en el registro para verificar; puede requerir reinicio o revisión manual.')
                    }
                    else {
                        $nbFail++
                        Add-FwResult ('NetBIOS [' + $desc + ']') 'OBJETIVO INCUMPLIDO' ('SetTcpipNetbios devolvió ' + $rvInt + ', pero NetbiosOptions=' + $regVal + ' (se esperaba 2).') $true
                    }
                    if ($rvInt -eq 1) { $deferredHints += 'NetBIOS: el adaptador ' + $desc + ' indicó que puede requerir reinicio para aplicar el cambio.' }
                }
                else {
                    $nbFail++
                    Add-FwResult ('NetBIOS [' + $desc + ']') 'OBJETIVO INCUMPLIDO' ('SetTcpipNetbios(2) devolvió un código no exitoso: ' + $rvInt + '.') $true
                }
            }
            catch {
                $nbFail++
                Add-FwResult ('NetBIOS [' + $desc + ']') 'OBJETIVO INCUMPLIDO' ('Error al llamar a SetTcpipNetbios: ' + $_.Exception.Message) $true
            }
        }
        Write-RevivalLog -Message ('NetBIOS: adaptadores correctos=' + $nbOk + ', con fallo=' + $nbFail + '.') -Quiet:$Quiet
    }

    # ------------------------------------------------------------------
    # 4. DEP estricto
    # ------------------------------------------------------------------
    $bcdeditPath = Get-SystemToolPath -Name 'bcdedit.exe'
    if (Test-RevivalStringEmpty $bcdeditPath) {
        Add-FwResult 'DEP estricto' 'OBJETIVO INCUMPLIDO' 'No se encontró bcdedit.exe.' $true
    }
    else {
        $depSet = Invoke-RevivalProcess -FilePath $bcdeditPath -Arguments '/set {current} nx AlwaysOn' -TimeoutSeconds 30
        Write-ProcessTrace -Result $depSet -Prefix 'bcdedit /set'
        if (-not $depSet.Success) {
            Add-FwResult 'DEP estricto' 'OBJETIVO INCUMPLIDO' ('bcdedit /set {current} nx AlwaysOn terminó con código ' + $depSet.ExitCode + '.') $true
        }
        else {
            $depVerify = Invoke-RevivalProcess -FilePath $bcdeditPath -Arguments '/enum {current}' -TimeoutSeconds 30
            $depText = (@($depVerify.Output) + @($depVerify.ErrorOutput)) -join [Environment]::NewLine
            $depParsed = ''
            if ($depText -match '(?im)^\s*nx\s+([^\r\n]+)') { $depParsed = $Matches[1].Trim() }
            if ($depParsed -ne '' -and $depParsed -notmatch '^AlwaysOn') {
                Add-FwResult 'DEP estricto' 'OBJETIVO INCUMPLIDO' ('bcdedit devolvió éxito, pero /enum {current} muestra nx=' + $depParsed + ' en lugar de AlwaysOn.') $true
            }
            elseif ($depParsed -match '^AlwaysOn') {
                Add-FwResult 'DEP estricto' 'VERIFICADO' 'bcdedit /set {current} nx AlwaysOn aplicado y verificado con /enum {current}.'
            }
            else {
                Add-FwResult 'DEP estricto' 'APLICADO' 'bcdedit /set {current} nx AlwaysOn devolvió código 0; no se pudo interpretar nx en /enum {current} para una segunda verificación. Se aplicará en el próximo arranque.'
            }
        }
    }

    # ------------------------------------------------------------------
    # 5. DNS seguro
    # ------------------------------------------------------------------
    if ($adapters.Length -eq 0) {
        Add-FwResult 'DNS seguro' 'ADVERTENCIA' 'No hay adaptadores IPEnabled; no se aplicó DNS.'
    }
    else {
        foreach ($adapter in $adapters) {
            $desc = [string]$adapter.Description
            $settingId = [string]$adapter.SettingID
            try {
                $rawDns = $adapter.SetDNSServerSearchOrder([string[]]$dnsServers)
                $rvDns = $rawDns
                if ($null -ne $rawDns -and $null -ne $rawDns.PSObject.Properties['ReturnValue']) { $rvDns = $rawDns.ReturnValue }
                $rvDnsInt = -1
                try { $rvDnsInt = [int]$rvDns } catch { $rvDnsInt = -1 }
                if ($rvDnsInt -eq 0 -or $rvDnsInt -eq 1) {
                    $verifiedDns = $false
                    try {
                        $nowAdapters = @(Get-WmiObject -Class Win32_NetworkAdapterConfiguration -Filter 'IPEnabled=TRUE' -ErrorAction SilentlyContinue)
                        foreach ($now in $nowAdapters) {
                            if ([string]$now.SettingID -eq $settingId) {
                                $actualDns = @($now.DNSServerSearchOrder)
                                if ($actualDns.Length -eq $dnsServers.Length) {
                                    $allMatch = $true
                                    for ($i = 0; $i -lt $dnsServers.Length; $i++) {
                                        if ([string]$actualDns[$i] -ne [string]$dnsServers[$i]) { $allMatch = $false }
                                    }
                                    if ($allMatch) { $verifiedDns = $true }
                                }
                            }
                        }
                    }
                    catch { }
                    if ($verifiedDns) {
                        Add-FwResult ('DNS [' + $desc + ']') 'VERIFICADO' ('DNS ' + $dnsLabel + ' aplicado y verificado: ' + ($dnsServers -join ', ') + '.')
                    }
                    else {
                        Add-FwResult ('DNS [' + $desc + ']') 'APLICADO' ('SetDNSServerSearchOrder devolvió ' + $rvDnsInt + ' para ' + $dnsLabel + ' (' + ($dnsServers -join ', ') + '); no se pudo releer la lista para verificar en el acto (puede requerir refrescar el adaptador o reiniciar).')
                    }
                    if ($rvDnsInt -eq 1) { $deferredHints += 'DNS: el adaptador ' + $desc + ' indicó que puede requerir reinicio para aplicar los servidores DNS.' }
                }
                else {
                    Add-FwResult ('DNS [' + $desc + ']') 'OBJETIVO INCUMPLIDO' ('SetDNSServerSearchOrder devolvió un código no exitoso: ' + $rvDnsInt + '.') $true
                }
            }
            catch {
                Add-FwResult ('DNS [' + $desc + ']') 'OBJETIVO INCUMPLIDO' ('Error al aplicar DNS: ' + $_.Exception.Message) $true
            }
        }
    }

    # ------------------------------------------------------------------
    # 6. Simplewall opcional
    # ------------------------------------------------------------------
    $catalog = Get-RevivalAppCatalog
    if ([bool]$settings['enableSimplewall']) {
        $swApp = $null
        if ($catalog.Loaded) { $swApp = Get-RevivalAppById -Catalog $catalog -AppId 'simplewall' }
        if ($null -eq $swApp) {
            Add-FwResult 'Simplewall (opcional)' 'ADVERTENCIA' ('No se pudo localizar la entrada simplewall en el catálogo: ' + $catalog.Error)
        }
        else {
            $swStatus = Get-RevivalAppUiStatus -App $swApp -Settings $settings
            if ($swStatus.Files.Length -eq 0) {
                Add-FwResult 'Simplewall (opcional)' 'OMITIDO' ('enableSimplewall=true pero no hay payload local. ' + $swStatus.Hint)
            }
            else {
                $swFile = [string]$swStatus.Files[0].FullName
                $swName = [string]$swStatus.Files[0].Name
                $swInstalled = $false
                $swSuccessCodes = @($swApp.successExitCodes)
                if ($swSuccessCodes.Length -eq 0) { $swSuccessCodes = @(0, 3010, 1641) }
                if ($swFile.ToLowerInvariant().EndsWith('.msi')) {
                    $msiexec = Get-SystemToolPath -Name 'msiexec.exe'
                    $swArgs = '/i "' + $swFile + '" /qn /norestart'
                    $swRun = Invoke-RevivalProcess -FilePath $msiexec -Arguments $swArgs -TimeoutSeconds 900 -SuccessCodes $swSuccessCodes
                    Write-ProcessTrace -Result $swRun -Prefix 'simplewall.msi'
                    $swInstalled = $swRun.Success
                    if (-not $swInstalled) { Add-FwResult 'Simplewall (opcional)' 'ADVERTENCIA' ('La instalación MSI de ' + $swName + ' falló con código ' + $swRun.ExitCode + '. No es un fallo fatal del hardening principal.') }
                }
                elseif (-not (Test-RevivalStringEmpty $swApp.silentArgs)) {
                    $swRun = Invoke-RevivalProcess -FilePath $swFile -Arguments ([string]$swApp.silentArgs) -TimeoutSeconds 900 -SuccessCodes $swSuccessCodes
                    Write-ProcessTrace -Result $swRun -Prefix 'simplewall.exe'
                    $swInstalled = $swRun.Success
                    if (-not $swInstalled) { Add-FwResult 'Simplewall (opcional)' 'ADVERTENCIA' ('La instalación silenciosa de ' + $swName + ' falló con código ' + $swRun.ExitCode + '. No es un fallo fatal del hardening principal.') }
                }
                else {
                    Add-FwResult 'Simplewall (opcional)' 'OMITIDO' ('El catálogo no define argumentos silenciosos conocidos para ' + $swName + '; no se ejecutó a ciegas.')
                }
                if ($swInstalled) {
                    Add-FwResult 'Simplewall (opcional)' 'APLICADO' ('Simplewall instalado con ' + $swName + ' (argumentos documentados: ' + $swApp.silentArgs + '). Los filtros del controlador se activan desde la interfaz de Simplewall; no se activaron automáticamente.')
                }
            }
        }
    }
    else {
        Add-FwResult 'Simplewall (opcional)' 'OMITIDO' 'enableSimplewall=false en la configuración.'
    }

    # ------------------------------------------------------------------
    # 7. 0patch Agent: lanzador guiado, nunca instalación silenciosa
    # ------------------------------------------------------------------
    if ([bool]$settings['enableZeroPatchOption']) {
        $zpApp = $null
        if ($catalog.Loaded) { $zpApp = Get-RevivalAppById -Catalog $catalog -AppId '0patch-agent' }
        if ($null -eq $zpApp) {
            Add-FwResult '0patch Agent (opcional)' 'ADVERTENCIA' ('No se pudo localizar la entrada 0patch-agent en el catálogo: ' + $catalog.Error)
        }
        else {
            $zpFiles = @(Get-RevivalAppPayloadFiles -App $zpApp)
            if ($zpFiles.Length -eq 0) {
                Add-FwResult '0patch Agent (opcional)' 'OMITIDO' 'No hay payload local de 0patch Agent; no se instaló nada. Descárguelo manualmente desde el sitio oficial https://0patch.com/download.htm y ejecute su asistente.'
            }
            else {
                $chosen = $zpFiles[0]
                foreach ($candidate in $zpFiles) {
                    if ($candidate.Name.ToLowerInvariant().EndsWith('.msi')) { $chosen = $candidate; break }
                }
                $ext = [System.IO.Path]::GetExtension([string]$chosen.Name).ToLowerInvariant()
                if ($ext -ne '.msi' -and $ext -ne '.exe') {
                    Add-FwResult '0patch Agent (opcional)' 'ADVERTENCIA' ('El payload ' + $chosen.Name + ' no es un instalador MSI/EXE reconocido; no se preparó lanzador.')
                }
                else {
                    $securityDir = Join-Path (Get-RevivalToolsRoot) 'Security'
                    $zpDir = Join-Path $securityDir '0patch'
                    try {
                        if (-not (Test-Path -LiteralPath $zpDir)) { [void][System.IO.Directory]::CreateDirectory($zpDir) }
                        $copiedName = '0patch_Agent_Installer' + $ext
                        $copiedPath = Join-Path $zpDir $copiedName
                        Copy-Item -LiteralPath ([string]$chosen.FullName) -Destination $copiedPath -Force
                        $launcherPath = Get-ZeroPatchLauncherPath
                        $lines = @()
                        $lines += '@echo off'
                        $lines += 'setlocal'
                        $lines += 'title Instalador guiado de 0patch Agent'
                        $lines += 'echo ============================================================'
                        $lines += 'echo  Instalador guiado de 0patch Agent - Win7 Revival'
                        $lines += 'echo ============================================================'
                        $lines += 'echo.'
                        $lines += 'echo Se abrira el asistente interactivo del instalador oficial.'
                        $lines += 'echo No se realiza ninguna instalacion silenciosa ni desatendida.'
                        $lines += 'echo Siga las instrucciones del asistente y acepte solo lo que desee.'
                        $lines += 'echo Si desea una cuenta 0patch, creela en https://0patch.com/'
                        $lines += 'echo.'
                        $lines += 'if not exist "%~dp00patch" goto :missing'
                        $lines += 'echo Abriendo el asistente de 0patch Agent...'
                        if ($ext -eq '.msi') {
                            $lines += 'start "" msiexec.exe /i "%~dp00patch\0patch_Agent_Installer.msi"'
                        }
                        else {
                            $lines += 'start "" "%~dp00patch\0patch_Agent_Installer.exe"'
                        }
                        $lines += 'echo.'
                        $lines += 'echo Si el asistente no aparece, ejecute manualmente el instalador:'
                        $lines += ('echo   ' + $copiedPath)
                        $lines += 'echo.'
                        $lines += 'pause'
                        $lines += 'exit /b 0'
                        $lines += ':missing'
                        $lines += 'echo ERROR: no se encuentra el instalador copiado en la carpeta 0patch.'
                        $lines += 'pause'
                        $lines += 'exit /b 1'
                        [System.IO.File]::WriteAllText($launcherPath, (($lines -join "`r`n") + "`r`n"), [System.Text.Encoding]::ASCII)
                        Add-FwResult '0patch Agent (opcional)' 'GUÍA LISTA' ('Instalador ' + $chosen.Name + ' copiado a ' + $copiedPath + '. Lanzador guiado creado en ' + $launcherPath + '. No se instaló en silencio; el usuario debe seguirlo y crear su cuenta si corresponde. Este ModPack no verificó la firma del binario aportado en el payload.')
                    }
                    catch {
                        Add-FwResult '0patch Agent (opcional)' 'ADVERTENCIA' ('No se pudo preparar el lanzador guiado de 0patch: ' + $_.Exception.Message)
                    }
                }
            }
        }
    }
    else {
        Add-FwResult '0patch Agent (opcional)' 'OMITIDO' 'enableZeroPatchOption=false en la configuración.'
    }

    # ------------------------------------------------------------------
    # 8. Tareas de telemetría/GWX/EOS pendientes de la Fase 4 offline
    # ------------------------------------------------------------------
    $schTasksPath = Get-SystemToolPath -Name 'schtasks.exe'
    $taskResult = Disable-RevivalTelemetryTasks -SchTasksPath $schTasksPath -LogQuiet:$Quiet
    if (-not $taskResult.Available) {
        Add-FwResult 'Tareas de telemetría/GWX/EOS' 'ADVERTENCIA' $taskResult.Message
    }
    elseif (@($taskResult.Failed).Length -gt 0) {
        Add-FwResult 'Tareas de telemetría/GWX/EOS' 'ADVERTENCIA' ($taskResult.Message + ' Revisar: ' + (@($taskResult.Failed) -join '; '))
    }
    else {
        $detailTasks = 'No había tareas de la lista presentes en este equipo.'
        if (@($taskResult.Disabled).Length -gt 0) { $detailTasks = 'Deshabilitadas: ' + (@($taskResult.Disabled) -join '; ') + '.' }
        Add-FwResult 'Tareas de telemetría/GWX/EOS' 'APLICADO' ($taskResult.Message + ' ' + $detailTasks + ' No se tocaron otras tareas.')
    }

    Write-RevivalLog -Message ('Resultado de FirewallHardening: ' + $script:Results.Length + ' medida(s); fallos esenciales=' + $script:CoreFailures + '.') -Level 'STEP' -Quiet:$Quiet
    Write-RevivalLog -Message 'Nota: este hardening reduce exposición (SMB/NetBIOS/RDP/WinRM y DNS configurado), pero no convierte Windows 7 en un sistema soportado ni ofrece seguridad absoluta. No se reinició el equipo.' -Level 'INFO' -Quiet:$Quiet
    if ($deferredHints.Length -gt 0) {
        foreach ($hint in $deferredHints) { Write-RevivalLog -Message ('Pendiente posible: ' + $hint) -Level 'WARN' -Quiet:$Quiet }
    }
    if (-not (Test-RevivalStringEmpty $logFile)) { Write-RevivalLog -Message ('Log: ' + $logFile) -Level 'INFO' -Quiet:$Quiet }
    if ($script:CoreFailures -gt 0) { exit 1 }
    exit 0
}
catch {
    Write-RevivalLog -Message ('FirewallHardening: error fatal no controlado: ' + $_.Exception.Message) -Level 'ERROR' -Quiet:$Quiet
    if (-not (Test-RevivalStringEmpty $logFile)) { Write-RevivalLog -Message ('Log: ' + $logFile) -Level 'ERROR' -Quiet:$Quiet }
    exit 4
}
