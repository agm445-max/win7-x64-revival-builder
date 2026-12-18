#requires -Version 5.1
<#
.SYNOPSIS
    FASE 5: hardening base offline de Windows 7 SP1 x64 en install.wim montado
    (SMBv1, LLMNR, RDP/Asistencia remota, AutoShareWks, UAC, ASLR, AutoRun).
.DESCRIPTION
    Script de HOST (Windows PowerShell 5.1+) para Win7-x64-Revival-Builder.
    Se ejecuta despues de 04_debloat_optimize.ps1, aunque tambien funciona si el
    estado solo tiene phase=prepared (Fase 4 omitida). Trabaja sobre:
      work\mount_install  (install.wim, indice 1)
    Carga SYSTEM y SOFTWARE en claves temporales W7R_05_* con Mount-OfflineHive.
    NO desmonta imagenes ni ejecuta Cleanup-Wim: solo descarga sus colmenas
    (siempre, exito o error, en finally). En exito las imagenes siguen montadas.

    Supuestos de registro offline:
      * ControlSet001 es el conjunto de control activo del WIM limpio.
        CurrentControlSet es un enlace volatil no resuelto de forma fiable offline;
        no se usa. El estado registra controlSet="ControlSet001".
      * Cada valor se escribe con Set-OfflineRegistryValue (reg.exe via common) y
        se RELEE con .NET (RegistryKey.OpenBaseKey, vista Registry64) para comprobar
        existencia, tipo y dato exacto. Si una escritura o verificacion falla se
        lanza error y no se actualiza build_state.json.
      * MoveImages se escribe como REG_DWORD 0xFFFFFFFF (4294967295). .NET lo lee
        como Int32 -1; la verificacion compara los bits sin signo (UInt32).
      * DependOnService se lee antes de tocar nada. Solo se quita la entrada
        MRxSmb10 (sin distinguir mayusculas) y se conservan las demas en su orden.
        Si la clave LanmanWorkstation no existe se registra WARN no fatal; si el
        valor existe pero no es REG_MULTI_SZ se lanza error para no corromperlo.
      * No se editan archivos ni binarios de TaskCache; las tareas programadas son
        competencia del ModPack en vivo (ver state.pendingOnlineHardening de Fase 4).
      * No se anaden mitigaciones no pedidas (SEHOP, SMB signing, etc.) para
        priorizar la compatibilidad de aplicaciones.

    Controles aplicados (todos verificados):
      SYSTEM\ControlSet001\Services\LanmanServer\Parameters:
          SMB1=0, AutoShareWks=0
      SYSTEM\ControlSet001\Services\mrxsmb10: Start=4
      SYSTEM\ControlSet001\Services\LanmanWorkstation\DependOnService:
          se elimina MRxSmb10 conservando el resto (REG_MULTI_SZ)
      SOFTWARE\Policies\Microsoft\Windows NT\DNSClient: EnableMulticast=0
      SYSTEM\ControlSet001\Services\Dnscache\Parameters: EnableMulticast=0
      SYSTEM\ControlSet001\Control\Terminal Server: fDenyTSConnections=1
      SYSTEM\ControlSet001\Control\Remote Assistance: fAllowToGetHelp=0
      SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System:
          EnableLUA=1, ConsentPromptBehaviorAdmin=5
      SYSTEM\ControlSet001\Control\Session Manager\Memory Management: MoveImages=0xFFFFFFFF
      SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Explorer: NoDriveTypeAutoRun=0xFF
#>
[CmdletBinding()]
param(
    [switch]$Force
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '00_common.ps1')

Initialize-RevivalLog -Name '05_security_hardening' | Out-Null
Write-SectionBanner 'FASE 5 - Hardening base offline (SMBv1, LLMNR, acceso remoto, UAC, ASLR, AutoRun)'

$script:W7RControlSet = 'ControlSet001'

# ---------------------------------------------------------------------------
# Estado de compilacion (merge por propiedades, escritura atomica tmp + Move)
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
# Registro offline: lectura con .NET, escritura por common, verificacion .NET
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

function Assert-W7RRegistryDword {
    <#
    .SYNOPSIS
        Relee con .NET un valor REG_DWORD recien escrito y lanza error si no existe,
        no es DWORD o su valor sin signo no coincide. Devuelve el valor UInt32 real.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$KeyPath,
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][uint32]$Expected
    )
    $where = $KeyPath + '\' + $Name
    $info = Get-W7RRegistryValue -KeyPath $KeyPath -Name $Name
    if (-not $info.KeyExists) { throw ('Verificacion fallida: no existe la clave ' + $KeyPath) }
    if (-not $info.ValueExists) { throw ('Verificacion fallida: no existe el valor ' + $where) }
    if ($info.Kind -ne 'DWord') {
        throw ('Verificacion fallida: ' + $where + ' no es REG_DWORD (tipo real: ' + $info.Kind + ').')
    }
    $actual = ConvertTo-W7RUInt32 -Value $info.Value
    if ($actual -ne $Expected) {
        throw ('Verificacion fallida: ' + $where + ' = ' + [string]$actual + '; se esperaba ' + [string]$Expected + '.')
    }
    return $actual
}

function Get-W7RHardeningRegistrySpecifications {
    $specs = @(
        # SMBv1: servidor no lo ofrece, cliente mrxsmb10 deshabilitado.
        [pscustomobject]@{ Id = 'LanmanServer.SMB1'; Hive = 'SYSTEM'; Key = 'ControlSet001\Services\LanmanServer\Parameters'; Name = 'SMB1'; Value = [uint32]0 }
        [pscustomobject]@{ Id = 'mrxsmb10.Start'; Hive = 'SYSTEM'; Key = 'ControlSet001\Services\mrxsmb10'; Name = 'Start'; Value = [uint32]4 }
        # LLMNR: politica oficial + parametro del servicio Dnscache.
        [pscustomobject]@{ Id = 'DNSClient.EnableMulticast'; Hive = 'SOFTWARE'; Key = 'Policies\Microsoft\Windows NT\DNSClient'; Name = 'EnableMulticast'; Value = [uint32]0 }
        [pscustomobject]@{ Id = 'Dnscache.EnableMulticast'; Hive = 'SYSTEM'; Key = 'ControlSet001\Services\Dnscache\Parameters'; Name = 'EnableMulticast'; Value = [uint32]0 }
        # Escritorio remoto y asistencia remota denegados.
        [pscustomobject]@{ Id = 'TerminalServer.fDenyTSConnections'; Hive = 'SYSTEM'; Key = 'ControlSet001\Control\Terminal Server'; Name = 'fDenyTSConnections'; Value = [uint32]1 }
        [pscustomobject]@{ Id = 'RemoteAssistance.fAllowToGetHelp'; Hive = 'SYSTEM'; Key = 'ControlSet001\Control\Remote Assistance'; Name = 'fAllowToGetHelp'; Value = [uint32]0 }
        # Recursos administrativos automaticos del servidor SMB desactivados.
        [pscustomobject]@{ Id = 'LanmanServer.AutoShareWks'; Hive = 'SYSTEM'; Key = 'ControlSet001\Services\LanmanServer\Parameters'; Name = 'AutoShareWks'; Value = [uint32]0 }
        # UAC activo (consentimiento para binarios que no son de Windows).
        [pscustomobject]@{ Id = 'System.EnableLUA'; Hive = 'SOFTWARE'; Key = 'Microsoft\Windows\CurrentVersion\Policies\System'; Name = 'EnableLUA'; Value = [uint32]1 }
        [pscustomobject]@{ Id = 'System.ConsentPromptBehaviorAdmin'; Hive = 'SOFTWARE'; Key = 'Microsoft\Windows\CurrentVersion\Policies\System'; Name = 'ConsentPromptBehaviorAdmin'; Value = [uint32]5 }
        # ASLR forzado (0xFFFFFFFF) y AutoRun bloqueado para todos los tipos de unidad (0xFF).
        [pscustomobject]@{ Id = 'MemoryManagement.MoveImages'; Hive = 'SYSTEM'; Key = 'ControlSet001\Control\Session Manager\Memory Management'; Name = 'MoveImages'; Value = [uint32]::MaxValue }
        [pscustomobject]@{ Id = 'Explorer.NoDriveTypeAutoRun'; Hive = 'SOFTWARE'; Key = 'Microsoft\Windows\CurrentVersion\Policies\Explorer'; Name = 'NoDriveTypeAutoRun'; Value = [uint32]255 }
        # --- Endurecimiento ampliado (seguridad-2026-12-18; ver docs\SEGURIDAD_Y_ACTUALIZACIONES_PLAN.md) ---
        # Credenciales: sin contrasenas en claro en memoria (WDigest), sin hashes LM, solo NTLMv2.
        [pscustomobject]@{ Id = 'WDigest.UseLogonCredential'; Hive = 'SYSTEM'; Key = 'ControlSet001\Control\SecurityProviders\WDigest'; Name = 'UseLogonCredential'; Value = [uint32]0 }
        [pscustomobject]@{ Id = 'Lsa.NoLMHash'; Hive = 'SYSTEM'; Key = 'ControlSet001\Control\Lsa'; Name = 'NoLMHash'; Value = [uint32]1 }
        [pscustomobject]@{ Id = 'Lsa.LmCompatibilityLevel'; Hive = 'SYSTEM'; Key = 'ControlSet001\Control\Lsa'; Name = 'LmCompatibilityLevel'; Value = [uint32]5 }
        # Sesiones nulas / enumeracion anonima de cuentas y recursos.
        [pscustomobject]@{ Id = 'Lsa.RestrictAnonymous'; Hive = 'SYSTEM'; Key = 'ControlSet001\Control\Lsa'; Name = 'RestrictAnonymous'; Value = [uint32]1 }
        [pscustomobject]@{ Id = 'Lsa.RestrictAnonymousSAM'; Hive = 'SYSTEM'; Key = 'ControlSet001\Control\Lsa'; Name = 'RestrictAnonymousSAM'; Value = [uint32]1 }
        # Firma SMB: obligatoria en el servidor local, habilitada (no obligatoria) en el cliente para no romper NAS antiguos.
        [pscustomobject]@{ Id = 'LanmanServer.RequireSecuritySignature'; Hive = 'SYSTEM'; Key = 'ControlSet001\Services\LanmanServer\Parameters'; Name = 'RequireSecuritySignature'; Value = [uint32]1 }
        [pscustomobject]@{ Id = 'LanmanWorkstation.EnableSecuritySignature'; Hive = 'SYSTEM'; Key = 'ControlSet001\Services\LanmanWorkstation\Parameters'; Name = 'EnableSecuritySignature'; Value = [uint32]1 }
        # Mitigaciones Spectre/Meltdown (requieren el rollup KB4534310 integrado en la Fase 2).
        [pscustomobject]@{ Id = 'MemoryManagement.FeatureSettingsOverride'; Hive = 'SYSTEM'; Key = 'ControlSet001\Control\Session Manager\Memory Management'; Name = 'FeatureSettingsOverride'; Value = [uint32]0 }
        [pscustomobject]@{ Id = 'MemoryManagement.FeatureSettingsOverrideMask'; Hive = 'SYSTEM'; Key = 'ControlSet001\Control\Session Manager\Memory Management'; Name = 'FeatureSettingsOverrideMask'; Value = [uint32]3 }
        # SEHOP y busqueda segura de DLL.
        [pscustomobject]@{ Id = 'Kernel.DisableExceptionChainValidation'; Hive = 'SYSTEM'; Key = 'ControlSet001\Control\Session Manager\kernel'; Name = 'DisableExceptionChainValidation'; Value = [uint32]0 }
        [pscustomobject]@{ Id = 'SessionManager.SafeDllSearchMode'; Hive = 'SYSTEM'; Key = 'ControlSet001\Control\Session Manager'; Name = 'SafeDllSearchMode'; Value = [uint32]1 }
        [pscustomobject]@{ Id = 'SessionManager.CWDIllegalInDllSearch'; Hive = 'SYSTEM'; Key = 'ControlSet001\Control\Session Manager'; Name = 'CWDIllegalInDllSearch'; Value = [uint32]::MaxValue }
        # SCHANNEL: cifrados debiles fuera (complementa TLS 1.2 de la Fase 2).
        [pscustomobject]@{ Id = 'Schannel.RC4-128'; Hive = 'SYSTEM'; Key = 'ControlSet001\Control\SecurityProviders\SCHANNEL\Ciphers\RC4 128/128'; Name = 'Enabled'; Value = [uint32]0 }
        [pscustomobject]@{ Id = 'Schannel.RC4-64'; Hive = 'SYSTEM'; Key = 'ControlSet001\Control\SecurityProviders\SCHANNEL\Ciphers\RC4 64/128'; Name = 'Enabled'; Value = [uint32]0 }
        [pscustomobject]@{ Id = 'Schannel.RC4-56'; Hive = 'SYSTEM'; Key = 'ControlSet001\Control\SecurityProviders\SCHANNEL\Ciphers\RC4 56/128'; Name = 'Enabled'; Value = [uint32]0 }
        [pscustomobject]@{ Id = 'Schannel.RC4-40'; Hive = 'SYSTEM'; Key = 'ControlSet001\Control\SecurityProviders\SCHANNEL\Ciphers\RC4 40/128'; Name = 'Enabled'; Value = [uint32]0 }
        [pscustomobject]@{ Id = 'Schannel.TripleDES'; Hive = 'SYSTEM'; Key = 'ControlSet001\Control\SecurityProviders\SCHANNEL\Ciphers\Triple DES 168'; Name = 'Enabled'; Value = [uint32]0 }
        [pscustomobject]@{ Id = 'Schannel.NULL'; Hive = 'SYSTEM'; Key = 'ControlSet001\Control\SecurityProviders\SCHANNEL\Ciphers\NULL'; Name = 'Enabled'; Value = [uint32]0 }
        # WPAD (descubrimiento automatico de proxy) desactivado.
        [pscustomobject]@{ Id = 'WinHttp.DisableWpad'; Hive = 'SOFTWARE'; Key = 'Microsoft\Windows\CurrentVersion\Internet Settings\WinHttp'; Name = 'DisableWpad'; Value = [uint32]1 }
        # PrintNightmare: solo administradores instalan drivers de impresora; Point and Print con advertencia y elevacion.
        [pscustomobject]@{ Id = 'PointAndPrint.RestrictDriverInstallationToAdministrators'; Hive = 'SOFTWARE'; Key = 'Policies\Microsoft\Windows NT\Printers\PointAndPrint'; Name = 'RestrictDriverInstallationToAdministrators'; Value = [uint32]1 }
        [pscustomobject]@{ Id = 'PointAndPrint.NoWarningNoElevationOnInstall'; Hive = 'SOFTWARE'; Key = 'Policies\Microsoft\Windows NT\Printers\PointAndPrint'; Name = 'NoWarningNoElevationOnInstall'; Value = [uint32]0 }
        [pscustomobject]@{ Id = 'PointAndPrint.UpdatePromptSettings'; Hive = 'SOFTWARE'; Key = 'Policies\Microsoft\Windows NT\Printers\PointAndPrint'; Name = 'UpdatePromptSettings'; Value = [uint32]0 }
        # Windows Script Host (wscript/cscript) apagado; el objeto COM WScript.Shell que usa el ModPack no se ve afectado.
        [pscustomobject]@{ Id = 'WSH.Enabled'; Hive = 'SOFTWARE'; Key = 'Microsoft\Windows Script Host\Settings'; Name = 'Enabled'; Value = [uint32]0 }
        # Registros de eventos de 32 MB para poder auditar incidentes.
        [pscustomobject]@{ Id = 'Eventlog.Security.MaxSize'; Hive = 'SYSTEM'; Key = 'ControlSet001\Services\Eventlog\Security'; Name = 'MaxSize'; Value = [uint32]33554432 }
        [pscustomobject]@{ Id = 'Eventlog.System.MaxSize'; Hive = 'SYSTEM'; Key = 'ControlSet001\Services\Eventlog\System'; Name = 'MaxSize'; Value = [uint32]33554432 }
        [pscustomobject]@{ Id = 'Eventlog.Application.MaxSize'; Hive = 'SYSTEM'; Key = 'ControlSet001\Services\Eventlog\Application'; Name = 'MaxSize'; Value = [uint32]33554432 }
    )
    return $specs
}

# ---------------------------------------------------------------------------
# Ejecucion de la fase
# ---------------------------------------------------------------------------
$failure = $null
$hardening = $null
$statePath = Join-Path $script:RevivalRoot 'work\build_state.json'

try {
    Assert-Administrator -Reason 'La Fase 5 carga y modifica colmenas de registro del WIM montado.'

    $state = Read-W7RBuildState -Path $statePath
    $completedBefore = @()
    if ($null -ne $state.completedPhases) { $completedBefore = @($state.completedPhases | ForEach-Object { [string]$_ }) }
    if (-not ($completedBefore -contains 'prepare')) {
        throw 'Estado inconsistente: completedPhases no contiene "prepare". Ejecute 01_prepare_env.ps1 antes de la Fase 5.'
    }
    $phase = ([string]$state.phase).ToLowerInvariant()
    if ($phase -eq 'optimized') {
        foreach ($requiredPhase in @('prepare', 'updates', 'drivers', 'optimize')) {
            if (-not ($completedBefore -contains $requiredPhase)) {
                throw ('Estado inconsistente para Fase 5: completedPhases no contiene "' + $requiredPhase + '". No se omite una fase obligatoria.')
            }
        }
    }
    elseif ($phase -eq 'hardened') {
        if (-not $Force) {
            throw 'La Fase 5 ya figura completada (phase=hardened). Use -Force para reejecutarla de forma idempotente.'
        }
        Write-Log 'Reejecucion solicitada con -Force sobre una fase ya endurecida (se conservan las claves previas del estado).' 'WARN'
    }
    else {
        throw ('Estado no apto para la Fase 5: phase="' + [string]$state.phase + '". Se esperaba "optimized" tras la Fase 4 (o "hardened" con -Force); no se permite omitir fases obligatorias.')
    }

    # --- Montaje y colmenas -------------------------------------------------
    $mountInstall = Join-Path $script:RevivalRoot 'work\mount_install'
    if (-not (Test-Path -LiteralPath $mountInstall -PathType Container)) {
        throw ('No existe el directorio de montaje de install.wim: ' + $mountInstall + '. Ejecute 01_prepare_env.ps1.')
    }
    $hiveFiles = @{
        SOFTWARE = Join-Path $mountInstall 'Windows\System32\config\SOFTWARE'
        SYSTEM   = Join-Path $mountInstall 'Windows\System32\config\SYSTEM'
    }
    foreach ($hiveName in @('SOFTWARE', 'SYSTEM')) {
        if (-not (Test-Path -LiteralPath $hiveFiles[$hiveName] -PathType Leaf)) {
            throw ('El montaje de install.wim no contiene la colmena esperada: ' + $hiveFiles[$hiveName] + '. Ejecute o repare 01_prepare_env.ps1.')
        }
    }
    Write-Log ('Montaje validado: ' + $mountInstall + ' (SOFTWARE y SYSTEM presentes).') 'OK'

    $specs = @(Get-W7RHardeningRegistrySpecifications)
    $applied = [ordered]@{}
    $warnings = New-Object System.Collections.Generic.List[string]

    # --- Colmenas offline ---------------------------------------------------
    $hiveSystem = Mount-OfflineHive -HiveFile $hiveFiles['SYSTEM'] -MountKey 'W7R_05_SYSTEM'
    $hiveSoftware = Mount-OfflineHive -HiveFile $hiveFiles['SOFTWARE'] -MountKey 'W7R_05_SOFTWARE'
    Write-Log ('Colmenas montadas: ' + $hiveSystem + ', ' + $hiveSoftware) 'INFO'

    # --- 1) Valores REG_DWORD (escritura + verificacion inmediata) ----------
    foreach ($spec in $specs) {
        $hiveRoot = $null
        switch ([string]$spec.Hive) {
            'SYSTEM'   { $hiveRoot = $hiveSystem }
            'SOFTWARE' { $hiveRoot = $hiveSoftware }
            default    { throw ('Colmena desconocida en la especificacion de hardening: ' + [string]$spec.Hive) }
        }
        $fullKey = $hiveRoot + '\' + [string]$spec.Key
        $expectedU = [uint32]$spec.Value
        Set-OfflineRegistryValue -KeyPath $fullKey -Name ([string]$spec.Name) -Type 'REG_DWORD' -Value $expectedU
        $actual = Assert-W7RRegistryDword -KeyPath $fullKey -Name ([string]$spec.Name) -Expected $expectedU
        $applied[[string]$spec.Id] = [ordered]@{
            hive     = [string]$spec.Hive
            key      = [string]$spec.Key
            name     = [string]$spec.Name
            type     = 'REG_DWORD'
            value    = $actual
            verified = $true
        }
        Write-Log ('Hardening verificado [' + [string]$spec.Hive + '] ' + [string]$spec.Key + '\' + [string]$spec.Name + ' = ' + [string]$actual + ' (REG_DWORD).') 'OK'
    }

    # --- 1b) Creditos en Propiedades del sistema (creditos-2026-12-18; REG_SZ, no es seguridad) ----
    $oemKey = $hiveSoftware + '\Microsoft\Windows\CurrentVersion\OEMInformation'
    $oemValues = [ordered]@{
        Manufacturer = 'Win7 Revival por Kevin Mejia (Sommeliere) - Brecilia Music Universe'
        SupportURL   = 'https://github.com/agm445-max/win7-x64-revival-builder'
    }
    foreach ($oemName in $oemValues.Keys) {
        $oemExpected = [string]$oemValues[$oemName]
        Set-OfflineRegistryValue -KeyPath $oemKey -Name $oemName -Type 'REG_SZ' -Value $oemExpected
        $oemInfo = Get-W7RRegistryValue -KeyPath $oemKey -Name $oemName
        if (-not $oemInfo.ValueExists -or [string]$oemInfo.Value -ne $oemExpected) { throw ('Verificacion fallida de OEMInformation\' + $oemName) }
        Write-Log ('Creditos verificados: OEMInformation\' + $oemName + ' = ' + $oemExpected) 'OK'
    }

    # --- 2) DependOnService de LanmanWorkstation (REG_MULTI_SZ) -------------
    $wsKey = $hiveSystem + '\' + $script:W7RControlSet + '\Services\LanmanWorkstation'
    $depName = 'DependOnService'
    $before = Get-W7RRegistryValue -KeyPath $wsKey -Name $depName
    if (-not $before.KeyExists) {
        $msg = 'La clave ' + $wsKey + ' no existe; no hay DependOnService que limpiar. WARN no fatal.'
        $warnings.Add($msg)
        Write-Log $msg 'WARN'
    }
    elseif (-not $before.ValueExists) {
        $msg = 'LanmanWorkstation no tiene el valor DependOnService; no hay dependencia MRxSmb10 que quitar. WARN no fatal.'
        $warnings.Add($msg)
        Write-Log $msg 'WARN'
    }
    else {
        if ($before.Kind -ne 'MultiString') {
            throw ('DependOnService no es REG_MULTI_SZ en ' + $wsKey + ' (tipo real: ' + $before.Kind + '). No se modifica a ciegas.')
        }
        $originalDeps = @($before.Value | ForEach-Object { [string]$_ })
        $removedDeps = @($originalDeps | Where-Object { $_ -match '^MRxSmb10$' })
        $expectedDeps = @($originalDeps | Where-Object { $_ -notmatch '^MRxSmb10$' })
        $changed = ($removedDeps.Count -gt 0)
        Write-Log ('DependOnService antes=[' + ($originalDeps -join ', ') + ']; esperado tras filtrar MRxSmb10=[' + ($expectedDeps -join ', ') + '].') 'INFO'
        $afterDeps = @()

        if ($expectedDeps.Count -gt 0) {
            if ($changed) {
                Set-OfflineRegistryValue -KeyPath $wsKey -Name $depName -Type 'REG_MULTI_SZ' -Value $expectedDeps
            }
            else {
                Write-Log 'DependOnService ya no contiene MRxSmb10; no se reescribe, solo se verifica.' 'INFO'
            }
            $after = Get-W7RRegistryValue -KeyPath $wsKey -Name $depName
            if (-not $after.KeyExists) { throw ('Verificacion fallida: desaparecio la clave ' + $wsKey + ' tras escribir DependOnService.') }
            if (-not $after.ValueExists) { throw ('Verificacion fallida: DependOnService no existe tras escribir en ' + $wsKey + '.') }
            if ($after.Kind -ne 'MultiString') {
                throw ('Verificacion fallida: DependOnService no quedo como REG_MULTI_SZ en ' + $wsKey + ' (tipo real: ' + $after.Kind + ').')
            }
            $afterDeps = @($after.Value | ForEach-Object { [string]$_ })
            $stillThere = @($afterDeps | Where-Object { $_ -match '^MRxSmb10$' })
            if ($stillThere.Count -gt 0) {
                throw ('Verificacion fallida: DependOnService aun contiene MRxSmb10 en ' + $wsKey + ': [' + ($afterDeps -join ', ') + '].')
            }
            if ($afterDeps.Count -ne $expectedDeps.Count) {
                throw ('Verificacion fallida: DependOnService tiene ' + $afterDeps.Count + ' entradas; se esperaban ' + $expectedDeps.Count + '. Real=[' + ($afterDeps -join ', ') + '].')
            }
            for ($idx = 0; $idx -lt $expectedDeps.Count; $idx++) {
                if ($afterDeps[$idx] -cne $expectedDeps[$idx]) {
                    throw ('Verificacion fallida: DependOnService[' + $idx + ']="' + $afterDeps[$idx] + '"; se esperaba "' + $expectedDeps[$idx] + '". No se perdio ninguna dependencia distinta de MRxSmb10.')
                }
            }
        }
        else {
            if ($changed) {
                # Solo quedaba MRxSmb10: eliminar el valor equivale a una lista vacia.
                Remove-OfflineRegistryValue -KeyPath $wsKey -Name $depName
                $after = Get-W7RRegistryValue -KeyPath $wsKey -Name $depName
                if ($after.ValueExists) {
                    throw ('No se pudo dejar DependOnService sin MRxSmb10 ni eliminar el valor vacio en ' + $wsKey + '.')
                }
                Write-Log 'DependOnService solo contenia MRxSmb10; se elimino el valor (lista vacia equivalente).' 'OK'
            }
            else {
                $after = Get-W7RRegistryValue -KeyPath $wsKey -Name $depName
                if ($after.ValueExists) {
                    if ($after.Kind -ne 'MultiString') {
                        throw ('Verificacion fallida: DependOnService no es REG_MULTI_SZ en ' + $wsKey + ' (tipo real: ' + $after.Kind + ').')
                    }
                    $left = @($after.Value | ForEach-Object { [string]$_ } | Where-Object { $_ -match '^MRxSmb10$' })
                    if ($left.Count -gt 0) { throw ('Verificacion fallida: DependOnService aun contiene MRxSmb10 en ' + $wsKey + '.') }
                }
            }
            $afterDeps = @()
        }

        $applied['LanmanWorkstation.DependOnService'] = [ordered]@{
            hive     = 'SYSTEM'
            key      = 'ControlSet001\Services\LanmanWorkstation'
            name     = 'DependOnService'
            type     = 'REG_MULTI_SZ'
            value    = @($afterDeps)
            removed  = @($removedDeps)
            changed  = [bool]$changed
            verified = $true
        }
        Write-Log ('DependOnService verificado (REG_MULTI_SZ) sin MRxSmb10: [' + ($afterDeps -join ', ') + ']. Otras dependencias conservadas.') 'OK'
    }

    # --- 3) Resumen en memoria ----------------------------------------------
    $hardening = [ordered]@{
        script          = '05_security_hardening.ps1'
        appliedAt       = Get-RevivalUtcTimestamp
        hostPowerShell  = $PSVersionTable.PSVersion.ToString()
        controlSet      = $script:W7RControlSet
        applied         = $applied
        warnings        = @($warnings.ToArray())
        verified        = $true
        imagesUnmounted = $false
    }

    # Descarga de colmenas antes de dar la fase por completada. Las imagenes
    # WIM (install/boot) NO se desmontan aqui.
    Dismount-AllOfflineHives
    Write-Log 'Colmenas offline descargadas. Las imagenes WIM permanecen montadas (no se ejecuto Unmount-Wim ni Cleanup-Wim).' 'OK'
}
catch {
    $failure = $_
    Write-Log ('ERROR en Fase 5: ' + $_.Exception.Message) 'ERROR'
}
finally {
    try { Dismount-AllOfflineHives }
    catch {
        Write-Log ('ERROR al descargar colmenas offline de Fase 5: ' + $_.Exception.Message) 'ERROR'
        if ($null -eq $failure) { $failure = $_ }
    }
}
if ($null -ne $failure) { throw $failure }
if ($null -eq $hardening) {
    throw 'ERROR interno: la Fase 5 termino sin resumen de hardening.'
}

# --- Actualizacion atomica del estado (solo tras exito y colmenas descargadas) ---
try {
    $state | Add-Member -MemberType NoteProperty -Name 'hardening' -Value $hardening -Force
    $state.phase = 'hardened'
    Add-W7RCompletedPhase -State $state -Phase 'hardening'
    Write-W7RBuildStateAtomic -State $state -Path $statePath
    $reloaded = Read-RevivalJson -Path $statePath
    $reloadedPhases = @($reloaded.completedPhases | ForEach-Object { [string]$_ })
    if ([string]$reloaded.phase -ne 'hardened' -or -not ($reloadedPhases -contains 'hardening')) {
        throw 'El build_state.json guardado no refleja phase=hardened y completedPhases+=hardening.'
    }
    Write-Log ('Estado actualizado atomicamente: ' + $statePath + ' (phase=hardened; completedPhases=' + ($reloadedPhases -join ', ') + ').') 'OK'
}
catch {
    Write-Log ('ERROR al actualizar build_state.json en Fase 5: ' + $_.Exception.Message) 'ERROR'
    throw
}

# --- Resumen ----------------------------------------------------------------
Write-Log ('FASE 5 completada: ' + $applied.Count + ' controles aplicados y verificados; verified=true; warnings=' + $warnings.Count + '.') 'OK'
Write-Log 'Hardening: SMBv1 servidor/cliente desactivado, MRxSmb10 fuera de DependOnService, LLMNR bloqueado, RDP y Asistencia remota denegados, AutoShareWks=0, UAC activo, MoveImages=0xFFFFFFFF, NoDriveTypeAutoRun=0xFF. Todo releido y verificado.' 'OK'
if ($warnings.Count -gt 0) {
    Write-Log ('Warnings de hardening (no fatales): ' + ($warnings.ToArray() -join ' | ')) 'WARN'
}
if ($state.PSObject.Properties.Name -contains 'pendingOnlineHardening' -and $null -ne $state.pendingOnlineHardening) {
    Write-Log 'state.pendingOnlineHardening se conserva intacto: las tareas programadas siguen pendientes de aplicacion en vivo.' 'INFO'
}
Write-Log 'Las imagenes montadas NO se desmontaron ni se ejecuto Cleanup-Wim.' 'INFO'

return [pscustomobject]@{
    Success          = $true
    Phase            = 'hardened'
    Applied          = $applied.Count
    Verified         = $true
    Warnings         = $warnings.Count
    StatePath        = $statePath
}
