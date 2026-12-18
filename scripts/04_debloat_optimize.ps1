#requires -Version 5.1
<#
.SYNOPSIS
    FASE 4: recorte quirurgico de caracteristicas opcionales, desactivacion de
    Windows Update, politicas EOS/telemetria y optimizacion visual/NTFS/servicios.
.DESCRIPTION
    Script de HOST (Windows PowerShell 5.1+) para el proyecto Win7-x64-Revival-Builder.
    Se ejecuta despues de 01_prepare_env.ps1 y antes de 05_security_hardening.ps1.
    Trabaja sobre los montajes que dejo Fase 1:
      work\mount_install  (install.wim, indice 1)
    NO desmonta imagenes ni ejecuta Cleanup-Wim. Carga las colmenas SYSTEM, SOFTWARE
    y DEFAULT con Mount-OfflineHive en claves temporales W7R_04_* y LAS DESCARGA
    SIEMPRE (exito o error) en finally. En exito las imagenes WIM siguen montadas.

    Supuestos de registro offline:
      * ControlSet001 es el conjunto de control activo del WIM limpio. CurrentControlSet
        es un enlace volatil que no se resuelve de forma fiable offline; no se usa.
      * Los ajustes de HKCU para usuarios nuevos se escriben en la colmena DEFAULT.
      * TaskCache es un binario del registro de tareas; no se edita a ciegas offline.
        Las tareas de telemetria/actualizacion NO se deshabilitan en Fase 4: se deja
        un inventario honesto en state.pendingOnlineHardening para que el ModPack
        las deshabilite en vivo, comprobando antes que existan.

    Politicas de Windows Update/EOS aplicadas:
      * HKLM\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU:
            NoAutoUpdate=1 (DWORD), AUOptions=1 (DWORD).
      * HKLM\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate:
            DisableWindowsUpdateAccess=1, DisableOSUpgrade=1 y DiscontinueEOS=1.
            DisableOSUpgrade es la politica documentada para no ofrecer la mejora
            a Windows 10. DiscontinueEOS se escribe tambien aqui como espejo de
            politica de WindowsUpdate.
      * Ruta REAL donde EOSNotify (KB4493132 / KB4524752) guarda la opt-out:
            HKCU\Software\Microsoft\Windows\CurrentVersion\EOSNotify\DiscontinueEOS=1
            y Discontinue=1. Para cubrir a los usuarios nuevos se escribe en DEFAULT;
            ademas se escribe la variante de maquina
            HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\EOSNotify (mismos valores),
            usada por la comunidad para desactivar el aviso a todos los usuarios.
            No es una politica de WindowsUpdate: es el almacen real de EOSNotify.
      * HKLM\SOFTWARE\Policies\Microsoft\Windows\Gwx\DisableGwx=1 (GWX, KB3184143)
        y HKLM\SOFTWARE\Policies\Microsoft\SQMClient\Windows\CEIPEnable=0 (CEIP).
      * MenuShowDelay: el valor efectivo de Windows es
            HKCU\Control Panel\Desktop\MenuShowDelay (REG_SZ "100").
        Se escribe alli y tambien en Explorer\Advanced\MenuShowDelay como espejo
        de la especificacion. AutoEndTasks va en Control Panel\Desktop (REG_SZ).
        VisualFXSetting=3 va en Explorer\VisualEffects (DWORD).

    El retiro de caracteristicas es best-effort y se registra:
      removed / alreadyRemoved / notPresent / failed / warnings.
      Un nombre no reconocido o un fallo de DISM al retirar una caracteristica se
      registra como WARN no fatal (la disponibilidad varia segun edicion). Un
      conflicto entre features y protected, un fallo de colmena/escritura o que
      wuauserv no quede verificado con Start=4 SI son fatales. No se desinstalan
      paquetes ni se tocan componentes protegidos.
#>
[CmdletBinding()]
param(
    [switch]$SkipFeatures,
    [switch]$Force
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '00_common.ps1')

Initialize-RevivalLog -Name '04_debloat_optimize' | Out-Null
Write-SectionBanner 'FASE 4 - Recorte quirurgico, Windows Update y optimizacion base'

$script:W7RCoreProtected = @(
    'Printing-Foundation-Features',
    'NetFx3',
    'MMCSS',
    'Audiosrv',
    'WMI',
    'Task Scheduler',
    'MpsSvc',
    'Cryptographic Services',
    'DHCP',
    'DNS Client',
    'Plug and Play'
)
$script:W7RControlSet = 'ControlSet001'

# ---------------------------------------------------------------------------
# Estado de compilacion (lectura tolerante, merge por propiedades, escritura atomica)
# ---------------------------------------------------------------------------
function Read-W7RBuildState {
    param([Parameter(Mandatory = $true)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw ('No existe el estado de compilacion: ' + $Path + '. Ejecute primero 01_prepare_env.ps1.')
    }
    try {
        $st = Read-RevivalJson -Path $Path
    }
    catch {
        throw ('No se pudo leer work\build_state.json: ' + $_.Exception.Message)
    }
    if ($null -eq $st -or $st -isnot [System.Management.Automation.PSCustomObject]) {
        throw 'build_state.json no contiene un objeto JSON valido.'
    }
    foreach ($required in @('phase', 'completedPhases')) {
        if (-not ($st.PSObject.Properties.Name -contains $required)) {
            throw ('Estado de compilacion invalido: falta la propiedad "' + $required + '".')
        }
    }
    return $st
}

function Add-W7RCompletedPhase {
    param(
        [Parameter(Mandatory = $true)][object]$State,
        [Parameter(Mandatory = $true)][string]$Phase
    )
    $result = New-Object System.Collections.Generic.List[string]
    $existing = @()
    if ($State.PSObject.Properties.Name -contains 'completedPhases' -and $null -ne $State.completedPhases) {
        $existing = @($State.completedPhases)
    }
    foreach ($item in $existing) {
        $result.Add([string]$item)
    }
    if (-not ($result -contains $Phase)) {
        $result.Add($Phase)
    }
    $State | Add-Member -MemberType NoteProperty -Name 'completedPhases' -Value @($result.ToArray()) -Force
}

function Write-W7RBuildStateAtomic {
    param(
        [Parameter(Mandatory = $true)][object]$State,
        [Parameter(Mandatory = $true)][string]$Path
    )
    $dir = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $dir -PathType Container)) {
        throw ('No existe el directorio del estado: ' + $dir)
    }
    $json = ConvertTo-Json -InputObject $State -Depth 16
    if ([string]::IsNullOrWhiteSpace($json)) {
        throw 'ConvertTo-Json devolvio una cadena vacia para build_state.json.'
    }
    $tmp = Join-Path $dir ('build_state.json.tmp.' + $PID + '.' + ([Guid]::NewGuid()).ToString('N'))
    try {
        [System.IO.File]::WriteAllText($tmp, ($json + [Environment]::NewLine), (New-Object System.Text.UTF8Encoding($false)))
        Move-Item -LiteralPath $tmp -Destination $Path -Force -ErrorAction Stop
    }
    catch {
        if (Test-Path -LiteralPath $tmp) {
            try { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue } catch { }
        }
        throw ('No se pudo guardar build_state.json de forma atomica en ' + $Path + ': ' + $_.Exception.Message)
    }
}

# ---------------------------------------------------------------------------
# Lectura de registro offline con .NET (solo lectura; las escrituras van por
# Set-OfflineRegistryValue de 00_common.ps1 que usa reg.exe).
# ---------------------------------------------------------------------------
function ConvertTo-W7RLocalMachineSubKey {
    param([Parameter(Mandatory = $true)][string]$KeyPath)
    if ($KeyPath -match '^HKLM\\(.+)$') { return $Matches[1] }
    if ($KeyPath -match '^HKEY_LOCAL_MACHINE\\(.+)$') { return $Matches[1] }
    throw ('Ruta de registro no soportada para lectura (solo HKLM): ' + $KeyPath)
}

function Get-W7RRegistryValue {
    <#
    .SYNOPSIS
        Lee una clave/valor de HKLM (vista 64 bits) y devuelve KeyExists, ValueExists, Kind y Value.
        No expande variables de entorno. Para REG_DWORD, Value es Int32 (p.ej. 0xFFFFFFFF -> -1).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$KeyPath,
        [Parameter(Mandatory = $true)][string]$Name
    )
    $subKey = ConvertTo-W7RLocalMachineSubKey -KeyPath $KeyPath
    $base = $null
    $key = $null
    try {
        $base = [Microsoft.Win32.RegistryKey]::OpenBaseKey(
            [Microsoft.Win32.RegistryHive]::LocalMachine,
            [Microsoft.Win32.RegistryView]::Registry64)
        $key = $base.OpenSubKey($subKey, $false)
        if ($null -eq $key) {
            return [pscustomobject]@{ KeyExists = $false; ValueExists = $false; Kind = ''; Value = $null }
        }
        $actualName = $null
        foreach ($candidate in @($key.GetValueNames())) {
            if ([string]::Equals([string]$candidate, $Name, [System.StringComparison]::OrdinalIgnoreCase)) {
                $actualName = [string]$candidate
                break
            }
        }
        if ($null -eq $actualName) {
            return [pscustomobject]@{ KeyExists = $true; ValueExists = $false; Kind = ''; Value = $null }
        }
        $kind = [string]$key.GetValueKind($actualName)
        $value = $key.GetValue($actualName, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
        return [pscustomobject]@{ KeyExists = $true; ValueExists = $true; Kind = $kind; Value = $value }
    }
    finally {
        if ($null -ne $key) { $key.Dispose() }
        if ($null -ne $base) { $base.Dispose() }
    }
}

function ConvertTo-W7RUInt32 {
    param([Parameter(Mandatory = $true)][AllowNull()][object]$Value)
    if ($null -eq $Value) { throw 'No se puede convertir un valor nulo a DWORD.' }
    $bytes = [System.BitConverter]::GetBytes([int]$Value)
    return [System.BitConverter]::ToUInt32($bytes, 0)
}

function Assert-W7RRegistrySetting {
    <#
    .SYNOPSIS
        Relee con .NET un valor recien escrito y lanza error si no existe, cambio de tipo
        o no coincide. Devuelve el valor real verificado (UInt32 para DWORD, String para SZ).
    #>
    param(
        [Parameter(Mandatory = $true)][string]$KeyPath,
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][ValidateSet('REG_DWORD', 'REG_SZ')][string]$Type,
        [Parameter(Mandatory = $true)][object]$Expected
    )
    $where = $KeyPath + '\' + $Name
    $info = Get-W7RRegistryValue -KeyPath $KeyPath -Name $Name
    if (-not $info.KeyExists) { throw ('Verificacion fallida: no existe la clave ' + $KeyPath) }
    if (-not $info.ValueExists) { throw ('Verificacion fallida: no existe el valor ' + $where) }
    if ($Type -eq 'REG_DWORD') {
        if ($info.Kind -ne 'DWord') {
            throw ('Verificacion fallida: ' + $where + ' no es REG_DWORD (tipo real: ' + $info.Kind + ').')
        }
        $actual = ConvertTo-W7RUInt32 -Value $info.Value
        $expectedU = [uint32]$Expected
        if ($actual -ne $expectedU) {
            throw ('Verificacion fallida: ' + $where + ' = ' + [string]$actual + '; se esperaba ' + [string]$expectedU + '.')
        }
        return $actual
    }
    if ($info.Kind -ne 'String') {
        throw ('Verificacion fallida: ' + $where + ' no es REG_SZ (tipo real: ' + $info.Kind + ').')
    }
    $actualS = [string]$info.Value
    if ($actualS -cne [string]$Expected) {
        throw ('Verificacion fallida: ' + $where + ' = "' + $actualS + '"; se esperaba "' + [string]$Expected + '".')
    }
    return $actualS
}

# ---------------------------------------------------------------------------
# DISM: nombres con espacios, inventario y estados
# ---------------------------------------------------------------------------
function Format-W7RFeatureArgument {
    param([Parameter(Mandatory = $true)][string]$FeatureName)
    if ($FeatureName -match '\s') {
        return ('/FeatureName:"' + $FeatureName + '"')
    }
    return ('/FeatureName:' + $FeatureName)
}

function ConvertFrom-W7RFeatureTable {
    <#
    .SYNOPSIS
        Convierte la salida de "DISM /Get-Features /Format:Table" en una tabla hash
        indice=nombre en minusculas -> objeto {Name; State}. Devuelve @{} si no reconoce filas.
    #>
    param([AllowNull()][string[]]$Lines)
    $map = @{}
    foreach ($line in @($Lines)) {
        if ($null -eq $line) { continue }
        $text = [string]$line
        if ($text -notmatch '\|') { continue }
        if ($text -match '^\s*(.+?)\s*\|\s*(.+?)\s*$') {
            $name = $Matches[1].Trim()
            $state = $Matches[2].Trim()
            if ([string]::IsNullOrWhiteSpace($name) -or [string]::IsNullOrWhiteSpace($state)) { continue }
            if ($name -match '^-+$' -or $state -match '^-+$') { continue }
            if ($name -match '^(?i)feature name$' -or $state -match '^(?i)state$') { continue }
            $map[$name.ToLowerInvariant()] = [pscustomobject]@{ Name = $name; State = $state }
        }
    }
    return $map
}

function Test-W7RFeaturePayloadRemoved {
    param([AllowNull()][string]$State)
    if ([string]::IsNullOrWhiteSpace($State)) { return $false }
    $norm = ($State -replace '\s', '').ToLowerInvariant()
    return ($norm -eq 'disabledwithpayloadremoved' -or $norm -eq 'removed' -or $norm -eq 'notpresent')
}

function Get-W7RFeatureInfoState {
    param([AllowNull()][string[]]$Lines)
    foreach ($line in @($Lines)) {
        if ($null -eq $line) { continue }
        if ([string]$line -match '^\s*State\s*:\s*(.+?)\s*$') {
            return $Matches[1].Trim()
        }
    }
    return ''
}

# ---------------------------------------------------------------------------
# Especificaciones puras de politicas/ajustes y del inventario online pendiente
# ---------------------------------------------------------------------------
function Get-W7RPhase4RegistrySpecifications {
    $specs = @(
        # Windows Update: politicas documentadas (HKLM\SOFTWARE\Policies\...)
        [pscustomobject]@{ Id = 'wu-policy-no-auto-update'; Hive = 'SOFTWARE'; Key = 'Policies\Microsoft\Windows\WindowsUpdate\AU'; Name = 'NoAutoUpdate'; Type = 'REG_DWORD'; Value = 1 }
        [pscustomobject]@{ Id = 'wu-policy-au-options'; Hive = 'SOFTWARE'; Key = 'Policies\Microsoft\Windows\WindowsUpdate\AU'; Name = 'AUOptions'; Type = 'REG_DWORD'; Value = 1 }
        [pscustomobject]@{ Id = 'wu-policy-disable-access'; Hive = 'SOFTWARE'; Key = 'Policies\Microsoft\Windows\WindowsUpdate'; Name = 'DisableWindowsUpdateAccess'; Type = 'REG_DWORD'; Value = 1 }
        [pscustomobject]@{ Id = 'wu-policy-disable-os-upgrade'; Hive = 'SOFTWARE'; Key = 'Policies\Microsoft\Windows\WindowsUpdate'; Name = 'DisableOSUpgrade'; Type = 'REG_DWORD'; Value = 1 }
        [pscustomobject]@{ Id = 'wu-policy-discontinue-eos-mirror'; Hive = 'SOFTWARE'; Key = 'Policies\Microsoft\Windows\WindowsUpdate'; Name = 'DiscontinueEOS'; Type = 'REG_DWORD'; Value = 1 }
        [pscustomobject]@{ Id = 'gwx-policy-disable'; Hive = 'SOFTWARE'; Key = 'Policies\Microsoft\Windows\Gwx'; Name = 'DisableGwx'; Type = 'REG_DWORD'; Value = 1 }
        [pscustomobject]@{ Id = 'ceip-policy-disable'; Hive = 'SOFTWARE'; Key = 'Policies\Microsoft\SQMClient\Windows'; Name = 'CEIPEnable'; Type = 'REG_DWORD'; Value = 0 }
        # EOSNotify: almacen real de la opt-out (maquina y perfil por defecto)
        [pscustomobject]@{ Id = 'eos-machine-discontinue-eos'; Hive = 'SOFTWARE'; Key = 'Microsoft\Windows\CurrentVersion\EOSNotify'; Name = 'DiscontinueEOS'; Type = 'REG_DWORD'; Value = 1 }
        [pscustomobject]@{ Id = 'eos-machine-discontinue'; Hive = 'SOFTWARE'; Key = 'Microsoft\Windows\CurrentVersion\EOSNotify'; Name = 'Discontinue'; Type = 'REG_DWORD'; Value = 1 }
        [pscustomobject]@{ Id = 'eos-default-discontinue-eos'; Hive = 'DEFAULT'; Key = 'Software\Microsoft\Windows\CurrentVersion\EOSNotify'; Name = 'DiscontinueEOS'; Type = 'REG_DWORD'; Value = 1 }
        [pscustomobject]@{ Id = 'eos-default-discontinue'; Hive = 'DEFAULT'; Key = 'Software\Microsoft\Windows\CurrentVersion\EOSNotify'; Name = 'Discontinue'; Type = 'REG_DWORD'; Value = 1 }
        # Visual para usuarios nuevos (colmena DEFAULT)
        [pscustomobject]@{ Id = 'visual-visualfxsetting'; Hive = 'DEFAULT'; Key = 'Software\Microsoft\Windows\CurrentVersion\Explorer\VisualEffects'; Name = 'VisualFXSetting'; Type = 'REG_DWORD'; Value = 3 }
        [pscustomobject]@{ Id = 'visual-menushowdelay'; Hive = 'DEFAULT'; Key = 'Control Panel\Desktop'; Name = 'MenuShowDelay'; Type = 'REG_SZ'; Value = '100' }
        [pscustomobject]@{ Id = 'visual-menushowdelay-mirror'; Hive = 'DEFAULT'; Key = 'Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'; Name = 'MenuShowDelay'; Type = 'REG_SZ'; Value = '100' }
        [pscustomobject]@{ Id = 'visual-autoendtasks'; Hive = 'DEFAULT'; Key = 'Control Panel\Desktop'; Name = 'AutoEndTasks'; Type = 'REG_SZ'; Value = '1' }
        # NTFS y gestion de memoria (colmena SYSTEM, ControlSet001)
        [pscustomobject]@{ Id = 'ntfs-disable-last-access-update'; Hive = 'SYSTEM'; Key = 'ControlSet001\Control\FileSystem'; Name = 'NtfsDisableLastAccessUpdate'; Type = 'REG_DWORD'; Value = 1 }
        [pscustomobject]@{ Id = 'ntfs-disable-8dot3-name-creation'; Hive = 'SYSTEM'; Key = 'ControlSet001\Control\FileSystem'; Name = 'NtfsDisable8dot3NameCreation'; Type = 'REG_DWORD'; Value = 1 }
        [pscustomobject]@{ Id = 'memory-large-system-cache'; Hive = 'SYSTEM'; Key = 'ControlSet001\Control\Session Manager\Memory Management'; Name = 'LargeSystemCache'; Type = 'REG_DWORD'; Value = 0 }
        [pscustomobject]@{ Id = 'memory-disable-paging-executive'; Hive = 'SYSTEM'; Key = 'ControlSet001\Control\Session Manager\Memory Management'; Name = 'DisablePagingExecutive'; Type = 'REG_DWORD'; Value = 0 }
    )
    return $specs
}

function Get-W7RPendingOnlineTaskInventory {
    <#
    .SYNOPSIS
        Inventario para deshabilitar EN VIVO (ModPack). No se aplica offline.
        Los patrones con '*' requieren enumerar tareas cuyo TaskPath coincida.
    #>
    return @(
        [ordered]@{ path = '\Microsoft\Windows\Setup\EOSNotify'; match = 'exact'; category = 'eos'; evidence = 'EOSNotify, KB4493132/KB4524752' }
        [ordered]@{ path = '\Microsoft\Windows\Setup\EOSNotify2'; match = 'exact'; category = 'eos'; evidence = 'EOSNotify, KB4493132/KB4524752' }
        [ordered]@{ path = '\Microsoft\Windows\Setup\SipNotify'; match = 'exact'; category = 'eos'; evidence = 'Aviso de soporte KB4524752 (SipNotify); verificar existencia en vivo' }
        [ordered]@{ path = '\Microsoft\Windows\Setup\gwx\*'; match = 'wildcard'; category = 'gwx'; evidence = 'Tareas GWX de oferta a Windows 10 (KB3035583); enumerar en vivo' }
        [ordered]@{ path = '\Microsoft\Windows\Setup\GWXTriggers\*'; match = 'wildcard'; category = 'gwx'; evidence = 'Disparadores GWX de oferta a Windows 10; enumerar en vivo' }
        [ordered]@{ path = '\Microsoft\Windows\Application Experience\AitAgent'; match = 'exact'; category = 'telemetry'; evidence = 'Application Impact Telemetry Agent de Windows 7' }
        [ordered]@{ path = '\Microsoft\Windows\Application Experience\ProgramDataUpdater'; match = 'exact'; category = 'telemetry'; evidence = 'Recoleccion de datos de Compatibilidad de programas' }
        [ordered]@{ path = '\Microsoft\Windows\Application Experience\Microsoft Compatibility Appraiser'; match = 'exact'; category = 'telemetry'; evidence = 'Evaluador de compatibilidad (KB2952664)' }
        [ordered]@{ path = '\Microsoft\Windows\Customer Experience Improvement Program\Consolidator'; match = 'exact'; category = 'telemetry'; evidence = 'CEIP de Windows 7' }
        [ordered]@{ path = '\Microsoft\Windows\Customer Experience Improvement Program\KernelCeipTask'; match = 'exact'; category = 'telemetry'; evidence = 'CEIP de Windows 7' }
        [ordered]@{ path = '\Microsoft\Windows\Customer Experience Improvement Program\UsbCeip'; match = 'exact'; category = 'telemetry'; evidence = 'CEIP de Windows 7' }
        [ordered]@{ path = '\Microsoft\Windows\Autochk\Proxy'; match = 'exact'; category = 'telemetry'; evidence = 'Proxy de CEIP de Windows 7' }
        [ordered]@{ path = '\Microsoft\Windows\DiskDiagnostic\Microsoft-Windows-DiskDiagnosticDataCollector'; match = 'exact'; category = 'telemetry'; evidence = 'Recolector de diagnostico de disco de Windows 7' }
        [ordered]@{ path = '\Microsoft\Windows\Windows Error Reporting\QueueReporting'; match = 'exact'; category = 'telemetry'; evidence = 'Informe de errores en cola (WerSvc queda deshabilitado en Fase 4)' }
    )
}

# ---------------------------------------------------------------------------
# Ejecucion de la fase
# ---------------------------------------------------------------------------
$failure = $null
$optimization = $null
$pendingOnlineHardening = $null
$statePath = Join-Path $script:RevivalRoot 'work\build_state.json'

try {
    Assert-Administrator -Reason 'La Fase 4 carga y modifica colmenas de registro del WIM montado.'

    $state = Read-W7RBuildState -Path $statePath
    $completedBefore = @()
    if ($null -ne $state.completedPhases) { $completedBefore = @($state.completedPhases | ForEach-Object { [string]$_ }) }
    if (-not ($completedBefore -contains 'prepare')) {
        throw 'Estado inconsistente: completedPhases no contiene "prepare". Ejecute 01_prepare_env.ps1 antes de la Fase 4.'
    }
    $phase = ([string]$state.phase).ToLowerInvariant()
    if ($phase -eq 'optimized') {
        if (-not $Force) {
            throw 'La Fase 4 ya figura completada (phase=optimized). Use -Force para reejecutarla de forma idempotente.'
        }
        Write-Log 'Reejecucion solicitada con -Force sobre una fase ya optimizada (se conservan las claves previas del estado).' 'WARN'
    }
    elseif ($phase -ne 'drivers-injected') {
        throw ('Estado no apto para la Fase 4: phase="' + [string]$state.phase + '". Se esperaba "drivers-injected" tras la Fase 3; no se permite omitir updates o drivers para declarar un Core final. "optimized" solo con -Force.')
    }
    foreach ($requiredPhase in @('prepare', 'updates', 'drivers')) {
        if (-not ($completedBefore -contains $requiredPhase)) {
            throw ('Estado inconsistente para Fase 4: completedPhases no contiene "' + $requiredPhase + '". No se omite una fase obligatoria.')
        }
    }

    # --- Montaje y colmenas -------------------------------------------------
    $mountInstall = Join-Path $script:RevivalRoot 'work\mount_install'
    if (-not (Test-Path -LiteralPath $mountInstall -PathType Container)) {
        throw ('No existe el directorio de montaje de install.wim: ' + $mountInstall + '. Ejecute 01_prepare_env.ps1.')
    }
    $hiveFiles = @{
        SOFTWARE = Join-Path $mountInstall 'Windows\System32\config\SOFTWARE'
        SYSTEM   = Join-Path $mountInstall 'Windows\System32\config\SYSTEM'
        DEFAULT  = Join-Path $mountInstall 'Windows\System32\config\DEFAULT'
    }
    foreach ($hiveName in @('SOFTWARE', 'SYSTEM', 'DEFAULT')) {
        if (-not (Test-Path -LiteralPath $hiveFiles[$hiveName] -PathType Leaf)) {
            throw ('El montaje de install.wim no contiene la colmena esperada: ' + $hiveFiles[$hiveName] + '. Ejecute o repare 01_prepare_env.ps1.')
        }
    }
    Write-Log ('Montaje validado: ' + $mountInstall + ' (SOFTWARE, SYSTEM y DEFAULT presentes).') 'OK'

    # --- Configuracion ------------------------------------------------------
    $configDir = Join-Path $script:RevivalRoot 'config'
    $buildCfg = Read-RevivalJson -Path (Join-Path $configDir 'build.config.json')
    $featuresCfg = Read-RevivalJson -Path (Join-Path $configDir 'features.remove.json')
    $servicesCfg = Read-RevivalJson -Path (Join-Path $configDir 'services.profile.json')
    $telemetryCfg = Read-RevivalJson -Path (Join-Path $configDir 'telemetry.blocklist.json')

    # Perfil de servicios
    if (-not ($buildCfg.PSObject.Properties.Name -contains 'profile')) {
        throw 'build.config.json no define la propiedad "profile".'
    }
    $profileRequested = ([string]$buildCfg.profile).Trim()
    if ([string]::IsNullOrWhiteSpace($profileRequested)) {
        throw 'build.config.json tiene "profile" vacio.'
    }
    if (-not ($servicesCfg.PSObject.Properties.Name -contains 'profiles') -or $null -eq $servicesCfg.profiles) {
        throw 'services.profile.json no contiene el objeto "profiles".'
    }
    $profileProperty = $null
    foreach ($candidateProfile in $servicesCfg.profiles.PSObject.Properties) {
        if ($candidateProfile.Name -ieq $profileRequested) { $profileProperty = $candidateProfile; break }
    }
    if ($null -eq $profileProperty) {
        $availableProfiles = @($servicesCfg.profiles.PSObject.Properties | ForEach-Object { $_.Name }) -join ', '
        throw ('El perfil "' + $profileRequested + '" no existe en services.profile.json. Perfiles disponibles: ' + $availableProfiles)
    }
    $profileName = [string]$profileProperty.Name
    $profileDef = $profileProperty.Value
    if ($null -eq $profileDef) { throw ('El perfil "' + $profileName + '" esta vacio en services.profile.json.') }

    $serviceStarts = [ordered]@{}
    $seenServices = @{}
    $wuDeclared = $null
    foreach ($prop in $profileDef.PSObject.Properties) {
        $svcName = [string]$prop.Name
        if ($svcName -notmatch '^[A-Za-z0-9_.$-]+$') {
            throw ('Nombre de servicio invalido en services.profile.json, perfil "' + $profileName + '": "' + $svcName + '"')
        }
        $startVal = 0
        if (-not [int]::TryParse([string]$prop.Value, [ref]$startVal) -or $startVal -lt 2 -or $startVal -gt 4) {
            throw ('Modo de inicio invalido para "' + $svcName + '" en el perfil "' + $profileName + '": "' + [string]$prop.Value + '". Se esperaba 2, 3 o 4.')
        }
        if ($svcName -ieq 'wuauserv') { $wuDeclared = $startVal; continue }
        $svcLookup = $svcName.ToLowerInvariant()
        if ($seenServices.ContainsKey($svcLookup)) { continue }
        $seenServices[$svcLookup] = $true
        $serviceStarts[$svcName] = [int]$startVal
    }
    if ($null -eq $wuDeclared) {
        Write-Log ('El perfil "' + $profileName + '" no declara wuauserv; se fuerza Start=4 por desactivacion permanente de Windows Update.') 'WARN'
    }
    elseif ($wuDeclared -ne 4) {
        Write-Log ('El perfil "' + $profileName + '" declara wuauserv=' + [string]$wuDeclared + '; se fuerza a 4 por desactivacion permanente de Windows Update.') 'WARN'
    }
    # wuauserv siempre primero y siempre en 4; el resto conserva el orden del perfil.
    $orderedStarts = [ordered]@{ wuauserv = 4 }
    foreach ($svcName in @($serviceStarts.Keys)) { $orderedStarts[$svcName] = $serviceStarts[$svcName] }
    $serviceStarts = $orderedStarts
    if ($state.PSObject.Properties.Name -contains 'profile' -and -not [string]::IsNullOrWhiteSpace([string]$state.profile) -and ([string]$state.profile -ne $profileName)) {
        Write-Log ('Aviso: state.profile="' + [string]$state.profile + '" difiere de build.config.json profile="' + $profileName + '"; esta fase usa el de la configuracion.') 'WARN'
    }

    # Caracteristicas y lista protegida (config + nucleo de seguridad)
    if (-not ($featuresCfg.PSObject.Properties.Name -contains 'features') -or -not ($featuresCfg.PSObject.Properties.Name -contains 'protected')) {
        throw 'features.remove.json debe contener las listas "features" y "protected".'
    }
    $features = New-Object System.Collections.Generic.List[string]
    $seenFeatures = @{}
    foreach ($rawFeature in @($featuresCfg.features)) {
        if ($null -eq $rawFeature) { continue }
        $feature = ([string]$rawFeature).Trim()
        if ([string]::IsNullOrWhiteSpace($feature)) {
            throw 'features.remove.json contiene un nombre de caracteristica vacio.'
        }
        if ($feature -notmatch '^[A-Za-z0-9][A-Za-z0-9 ._+\-]*$') {
            throw ('Nombre de caracteristica invalido en features.remove.json: "' + $feature + '"')
        }
        $lookup = $feature.ToLowerInvariant()
        if (-not $seenFeatures.ContainsKey($lookup)) {
            $seenFeatures[$lookup] = $true
            $features.Add($feature)
        }
    }
    $protected = New-Object System.Collections.Generic.List[string]
    $seenProtected = @{}
    foreach ($rawProtected in @($featuresCfg.protected)) {
        if ($null -eq $rawProtected) { continue }
        $prot = ([string]$rawProtected).Trim()
        if ([string]::IsNullOrWhiteSpace($prot)) { continue }
        $lookup = $prot.ToLowerInvariant()
        if (-not $seenProtected.ContainsKey($lookup)) {
            $seenProtected[$lookup] = $true
            $protected.Add($prot)
        }
    }
    foreach ($coreProtected in $script:W7RCoreProtected) {
        $lookup = $coreProtected.ToLowerInvariant()
        if (-not $seenProtected.ContainsKey($lookup)) {
            $seenProtected[$lookup] = $true
            $protected.Add($coreProtected)
        }
    }
    $conflicts = @()
    foreach ($feature in $features) {
        if ($seenProtected.ContainsKey($feature.ToLowerInvariant())) { $conflicts += $feature }
    }
    if ($conflicts.Count -gt 0) {
        throw ('CONFLICTO DE PROTECCION en features.remove.json: se intenta retirar una caracteristica protegida: ' + ($conflicts -join ', ') + '. No se ejecuto ningun cambio DISM.')
    }
    Write-Log ('Caracteristicas solicitadas: ' + $features.Count + '; protegidas config+nucleo: ' + $protected.Count + '. Sin conflictos; no se modificara ninguna protegida.') 'OK'

    # Blocklist de telemetria (se registra para auditoria y para el ModPack)
    if (-not ($telemetryCfg.PSObject.Properties.Name -contains 'packages') -or $null -eq $telemetryCfg.packages) {
        throw 'telemetry.blocklist.json no contiene la lista "packages".'
    }
    $telemetryKbs = New-Object System.Collections.Generic.List[string]
    $seenKbs = @{}
    foreach ($pkg in @($telemetryCfg.packages)) {
        if ($null -eq $pkg) { continue }
        if (-not ($pkg.PSObject.Properties.Name -contains 'kb')) {
            Write-Log 'Entrada de telemetria sin campo kb; se omite.' 'WARN'
            continue
        }
        $kb = ([string]$pkg.kb).Trim()
        if ([string]::IsNullOrWhiteSpace($kb)) {
            Write-Log 'Entrada de telemetria con kb vacio; se omite.' 'WARN'
            continue
        }
        $kbLookup = $kb.ToUpperInvariant()
        if (-not $seenKbs.ContainsKey($kbLookup)) {
            $seenKbs[$kbLookup] = $true
            $telemetryKbs.Add($kb)
        }
    }
    if ($telemetryKbs.Count -eq 0) { Write-Log 'telemetry.blocklist.json no aporta ninguna KB; se continua.' 'WARN' }
    else { Write-Log ('Blocklist de telemetria cargada: ' + $telemetryKbs.Count + ' KB (no se desinstalan paquetes en Fase 4).') 'INFO' }

    $settingsSpecs = @(Get-W7RPhase4RegistrySpecifications)

    # --- 1) Caracteristicas DISM (antes de cargar colmenas) -----------------
    $featureRemoved = New-Object System.Collections.Generic.List[string]
    $featureAlreadyRemoved = New-Object System.Collections.Generic.List[string]
    $featureNotPresent = New-Object System.Collections.Generic.List[string]
    $featureFailed = New-Object System.Collections.Generic.List[string]
    $featureWarnings = New-Object System.Collections.Generic.List[string]

    if ($SkipFeatures) {
        Write-Log 'Retiro de caracteristicas omitido por -SkipFeatures. Se continua con servicios, politicas y ajustes.' 'WARN'
    }
    else {
        Write-Log 'Consultando disponibilidad de caracteristicas en install.wim (DISM /Get-Features /Format:Table)...'
        $inventoryRes = Invoke-DismSafe -Arguments @('/English', ('/Image:' + $mountInstall), '/Get-Features', '/Format:Table') -MaxAttempts 2
        $inventory = $null
        $useInventory = $false
        if ($inventoryRes.Success) {
            $inventory = ConvertFrom-W7RFeatureTable -Lines @($inventoryRes.Output)
            if ($inventory.Count -gt 0) {
                $useInventory = $true
                Write-Log ('DISM enumero ' + $inventory.Count + ' caracteristicas disponibles en la imagen.') 'INFO'
            }
            else {
                Write-Log 'DISM /Get-Features no devolvio una tabla reconocible; se consultara /Get-FeatureInfo por caracteristica.' 'WARN'
            }
        }
        else {
            Write-Log ('DISM /Get-Features fallo (codigo ' + [string]$inventoryRes.ExitCode + '); se usara /Get-FeatureInfo por caracteristica.') 'WARN'
        }

        foreach ($feature in $features) {
            $nameForDism = $feature
            $stateText = ''
            $recognized = $false
            if ($useInventory) {
                $lookup = $feature.ToLowerInvariant()
                if ($inventory.ContainsKey($lookup)) {
                    $recognized = $true
                    $nameForDism = [string]$inventory[$lookup].Name
                    $stateText = [string]$inventory[$lookup].State
                }
            }
            else {
                $infoArg = Format-W7RFeatureArgument -FeatureName $feature
                $infoRes = Invoke-DismSafe -Arguments @('/English', ('/Image:' + $mountInstall), '/Get-FeatureInfo', $infoArg) -MaxAttempts 2
                if ($infoRes.Success) {
                    $recognized = $true
                    $stateText = Get-W7RFeatureInfoState -Lines @($infoRes.Output)
                    if ([string]::IsNullOrWhiteSpace($stateText)) { $stateText = 'Unknown' }
                }
            }
            if (-not $recognized) {
                $featureNotPresent.Add($feature)
                $msg = 'Caracteristica no disponible o no reconocida por DISM: "' + $feature + '". Se registra WARN y no es fatal.'
                $featureWarnings.Add($msg)
                Write-Log $msg 'WARN'
                continue
            }
            if (Test-W7RFeaturePayloadRemoved -State $stateText) {
                $featureAlreadyRemoved.Add($feature)
                Write-Log ('Caracteristica ya ausente o sin payload: "' + $nameForDism + '" (estado ' + $stateText + ').') 'INFO'
                continue
            }
            $featureArg = Format-W7RFeatureArgument -FeatureName $nameForDism
            Write-Log ('Retirando caracteristica "' + $nameForDism + '" (estado actual: ' + $stateText + ')...') 'INFO'
            $removeRes = Invoke-DismSafe -Arguments @('/English', ('/Image:' + $mountInstall), '/Disable-Feature', $featureArg, '/Remove', '/NoRestart') -MaxAttempts 2
            if (-not $removeRes.Success -and [string]$removeRes.ExitCode -eq '87') {
                # dism-win7-2026-12-18: las imagenes de Windows 7 no admiten /Remove (codigo 87); se deshabilita sin retirar el payload.
                Write-Log ('La imagen Windows 7 no admite /Remove para "' + $nameForDism + '"; se reintenta solo deshabilitando.') 'INFO'
                $removeRes = Invoke-DismSafe -Arguments @('/English', ('/Image:' + $mountInstall), '/Disable-Feature', $featureArg, '/NoRestart') -MaxAttempts 2
            }
            if ($removeRes.Success) {
                $featureRemoved.Add($feature)
                Write-Log ('Caracteristica deshabilitada y sin payload: "' + $nameForDism + '" (salida DISM ' + [string]$removeRes.ExitCode + ').') 'OK'
            }
            else {
                $outputText = (@($removeRes.Output) -join ' ')
                if ($outputText -match '(?i)not present|not found|does not exist|unknown|no such|not installed|0x800f080c') {
                    $featureNotPresent.Add($feature)
                    $msg = 'DISM no reconocio o declaro ausente la caracteristica "' + $nameForDism + '" al retirarla (codigo ' + [string]$removeRes.ExitCode + '). WARN no fatal.'
                }
                else {
                    $featureFailed.Add($feature)
                    $msg = 'DISM no pudo retirar la caracteristica "' + $nameForDism + '" (codigo ' + [string]$removeRes.ExitCode + '). WARN no fatal; queda registrada en failed.'
                }
                $featureWarnings.Add($msg)
                Write-Log $msg 'WARN'
            }
        }
        Write-Log ('Resumen DISM: retiradas=' + $featureRemoved.Count + ', yaAusentes=' + $featureAlreadyRemoved.Count + ', noPresentes=' + $featureNotPresent.Count + ', fallidas=' + $featureFailed.Count + '.') 'INFO'
    }

    # --- 2) Colmenas offline ------------------------------------------------
    $hiveSystem = Mount-OfflineHive -HiveFile $hiveFiles['SYSTEM'] -MountKey 'W7R_04_SYSTEM'
    $hiveSoftware = Mount-OfflineHive -HiveFile $hiveFiles['SOFTWARE'] -MountKey 'W7R_04_SOFTWARE'
    $hiveDefault = Mount-OfflineHive -HiveFile $hiveFiles['DEFAULT'] -MountKey 'W7R_04_DEFAULT'
    Write-Log ('Colmenas montadas: ' + $hiveSystem + ', ' + $hiveSoftware + ', ' + $hiveDefault) 'INFO'

    # --- 3) Servicios (SYSTEM\ControlSet001\Services\<svc>\Start) ----------
    $appliedServices = [ordered]@{}
    $missingServices = New-Object System.Collections.Generic.List[string]
    $wuauservVerified = $false
    foreach ($svcName in @($serviceStarts.Keys)) {
        $startValue = [int]$serviceStarts[$svcName]
        $svcKey = $hiveSystem + '\' + $script:W7RControlSet + '\Services\' + $svcName
        $isWu = ($svcName -ieq 'wuauserv')
        $probe = Get-W7RRegistryValue -KeyPath $svcKey -Name 'Start'
        if (-not $probe.KeyExists) {
            if ($isWu) {
                throw ('No existe la clave del servicio wuauserv en ' + $svcKey + '; no se puede garantizar wuauserv=4.')
            }
            $missingServices.Add($svcName)
            Write-Log ('Servicio no presente en la imagen: ' + $svcName + '. Se omite con WARN no fatal.') 'WARN'
            continue
        }
        Set-OfflineRegistryValue -KeyPath $svcKey -Name 'Start' -Type 'REG_DWORD' -Value $startValue
        $actualStart = Assert-W7RRegistrySetting -KeyPath $svcKey -Name 'Start' -Type 'REG_DWORD' -Expected ([uint32]$startValue)
        $appliedServices[$svcName] = [int]$actualStart
        if ($isWu) {
            if ([int]$actualStart -ne 4) { throw ('wuauserv no quedo en Start=4 tras la verificacion (valor real ' + [string]$actualStart + ').') }
            $wuauservVerified = $true
        }
        Write-Log ('Servicio ' + $svcName + ': Start=' + [string]$actualStart + ' (verificado).') 'OK'
    }
    if (-not $wuauservVerified -or -not $appliedServices.Contains('wuauserv') -or [int]$appliedServices['wuauserv'] -ne 4) {
        throw 'wuauserv no quedo aplicado y verificado con Start=4; se aborta la Fase 4.'
    }

    # --- 4) Politicas, EOS, visual, NTFS y memoria --------------------------
    $appliedSettings = [ordered]@{}
    foreach ($spec in $settingsSpecs) {
        $hiveRoot = $null
        switch ([string]$spec.Hive) {
            'SOFTWARE' { $hiveRoot = $hiveSoftware }
            'SYSTEM'   { $hiveRoot = $hiveSystem }
            'DEFAULT'  { $hiveRoot = $hiveDefault }
            default    { throw ('Colmena desconocida en la especificacion de ajuste: ' + [string]$spec.Hive) }
        }
        $fullKey = $hiveRoot + '\' + [string]$spec.Key
        Set-OfflineRegistryValue -KeyPath $fullKey -Name ([string]$spec.Name) -Type ([string]$spec.Type) -Value $spec.Value
        $actual = Assert-W7RRegistrySetting -KeyPath $fullKey -Name ([string]$spec.Name) -Type ([string]$spec.Type) -Expected $spec.Value
        $appliedSettings[[string]$spec.Id] = [ordered]@{
            hive     = [string]$spec.Hive
            key      = [string]$spec.Key
            name     = [string]$spec.Name
            type     = [string]$spec.Type
            value    = $actual
            verified = $true
        }
        Write-Log ('Ajuste verificado [' + [string]$spec.Hive + '] ' + [string]$spec.Key + '\' + [string]$spec.Name + ' = ' + [string]$actual + ' (' + [string]$spec.Type + ').') 'OK'
    }

    # --- 5) Inventario pendiente para aplicacion en vivo --------------------
    $taskInventory = @(Get-W7RPendingOnlineTaskInventory)
    $pendingOnlineHardening = [ordered]@{
        status                      = 'pending-online'
        createdAt                   = Get-RevivalUtcTimestamp
        createdBy                   = '04_debloat_optimize.ps1'
        taskCacheModifiedOffline    = $false
        tasksDisabledOffline        = $false
        verifyExistenceBeforeDisable = $true
        note                        = 'Las tareas programadas NO se deshabilitan offline: TaskCache es binario y no se edita a ciegas. Este inventario debe aplicarse en vivo (ModPack); las tareas ausentes se ignoran.'
        scheduledTasks              = $taskInventory
        blocklistKbs                = @($telemetryKbs.ToArray())
    }

    $optimization = [ordered]@{
        script          = '04_debloat_optimize.ps1'
        appliedAt       = Get-RevivalUtcTimestamp
        hostPowerShell  = $PSVersionTable.PSVersion.ToString()
        profile         = $profileName
        controlSet      = $script:W7RControlSet
        features        = [ordered]@{
            skipped        = [bool]$SkipFeatures
            requested      = @($features.ToArray())
            protected      = @($protected.ToArray())
            removed        = @($featureRemoved.ToArray())
            alreadyRemoved = @($featureAlreadyRemoved.ToArray())
            notPresent     = @($featureNotPresent.ToArray())
            failed         = @($featureFailed.ToArray())
            warnings       = @($featureWarnings.ToArray())
        }
        services        = [ordered]@{
            profile           = $profileName
            controlSet        = $script:W7RControlSet
            applied           = $appliedServices
            missing           = @($missingServices.ToArray())
            wuauserv          = 4
            wuauservVerified  = $true
            verified          = $true
        }
        settings        = $appliedSettings
        telemetry       = [ordered]@{
            blocklistSource          = 'config\telemetry.blocklist.json'
            blocklistKbs             = @($telemetryKbs.ToArray())
            blocklistKbCount         = $telemetryKbs.Count
            packagesRemovedOffline   = $false
            tasksDisabledOffline     = $false
            note                     = 'Las KB de telemetria/GWX/EOS de la blocklist no se desinstalan en Fase 4; el bloqueo de actualizaciones es por servicio y politicas. Las tareas programadas quedan pendientes en vivo.'
        }
        imagesUnmounted = $false
    }

    # Descarga de colmenas antes de dar la fase por completada. Las imagenes
    # WIM (install/boot) NO se desmontan aqui.
    Dismount-AllOfflineHives
    Write-Log 'Colmenas offline descargadas. Las imagenes WIM permanecen montadas (no se ejecuto Unmount-Wim ni Cleanup-Wim).' 'OK'
}
catch {
    $failure = $_
    Write-Log ('ERROR en Fase 4: ' + $_.Exception.Message) 'ERROR'
}
finally {
    try { Dismount-AllOfflineHives }
    catch {
        Write-Log ('ERROR al descargar colmenas offline de Fase 4: ' + $_.Exception.Message) 'ERROR'
        if ($null -eq $failure) { $failure = $_ }
    }
}
if ($null -ne $failure) { throw $failure }
if ($null -eq $optimization -or $null -eq $pendingOnlineHardening) {
    throw 'ERROR interno: la Fase 4 termino sin resumen de optimizacion.'
}

# --- Actualizacion atomica del estado (solo tras exito y colmenas descargadas) ---
try {
    $state | Add-Member -MemberType NoteProperty -Name 'optimization' -Value $optimization -Force
    $state | Add-Member -MemberType NoteProperty -Name 'pendingOnlineHardening' -Value $pendingOnlineHardening -Force
    $state.phase = 'optimized'
    Add-W7RCompletedPhase -State $state -Phase 'optimize'
    Write-W7RBuildStateAtomic -State $state -Path $statePath
    $reloaded = Read-RevivalJson -Path $statePath
    $reloadedPhases = @($reloaded.completedPhases | ForEach-Object { [string]$_ })
    if ([string]$reloaded.phase -ne 'optimized' -or -not ($reloadedPhases -contains 'optimize')) {
        throw 'El build_state.json guardado no refleja phase=optimized y completedPhases+=optimize.'
    }
    Write-Log ('Estado actualizado atomicamente: ' + $statePath + ' (phase=optimized; completedPhases=' + ($reloadedPhases -join ', ') + ').') 'OK'
}
catch {
    Write-Log ('ERROR al actualizar build_state.json en Fase 4: ' + $_.Exception.Message) 'ERROR'
    throw
}

# --- Resumen ----------------------------------------------------------------
Write-Log ('FASE 4 completada: perfil=' + $profileName + '; servicios aplicados=' + $appliedServices.Count + ' (ausentes=' + $missingServices.Count + '); caracteristicas retiradas=' + $featureRemoved.Count + ' (yaAusentes=' + $featureAlreadyRemoved.Count + ', noPresentes=' + $featureNotPresent.Count + ', fallidas=' + $featureFailed.Count + '); ajustes verificados=' + $appliedSettings.Count + '; wuauserv=4 verificado.') 'OK'
if ($featureFailed.Count -gt 0) {
    Write-Log ('Caracteristicas presentes que DISM no pudo retirar (WARN no fatal): ' + ($featureFailed.ToArray() -join ', ')) 'WARN'
}
if ($featureNotPresent.Count -gt 0) {
    Write-Log ('Caracteristicas no presentes/no reconocidas por esta edicion (WARN no fatal): ' + ($featureNotPresent.ToArray() -join ', ')) 'WARN'
}
if ($missingServices.Count -gt 0) {
    Write-Log ('Servicios no presentes en la imagen, omitidos (WARN no fatal): ' + ($missingServices.ToArray() -join ', ')) 'WARN'
}
Write-Log ('Pendiente EN VIVO (no aplicado offline): ' + $taskInventory.Count + ' tareas programadas de telemetria/actualizacion en state.pendingOnlineHardening.scheduledTasks; TaskCache no se edito.') 'INFO'
Write-Log 'Las imagenes montadas NO se desmontaron ni se ejecuto Cleanup-Wim.' 'INFO'

return [pscustomobject]@{
    Success          = $true
    Phase            = 'optimized'
    Profile          = $profileName
    ServicesApplied  = $appliedServices.Count
    ServicesMissing  = $missingServices.Count
    FeaturesRemoved  = $featureRemoved.Count
    FeaturesFailed   = $featureFailed.Count
    FeaturesSkipped  = [bool]$SkipFeatures
    SettingsVerified = $appliedSettings.Count
    WuauservStart    = 4
    PendingOnlineTasks = $taskInventory.Count
    StatePath        = $statePath
}
