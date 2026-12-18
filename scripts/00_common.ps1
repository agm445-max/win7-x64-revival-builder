#requires -Version 2.0
<#
.SYNOPSIS
    Funciones comunes del host de compilacion Win7-x64-Revival-Builder.
.DESCRIPTION
    Logging dual, comprobacion de elevacion, ejecucion nativa, DISM con reintentos,
    carga/descarga segura de colmenas offline y verificacion de integridad SHA-256.
    Se usa mediante dot-sourcing. No ejecuta acciones al importarse.
    Los scripts que se copian al Windows 7 de destino NO dependen de este archivo.
#>
param()

Set-StrictMode -Version 2.0

$script:RevivalRoot = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$script:RevivalLogFile = $null
$script:RevivalMountedHives = @{}
$script:RevivalDismExe = $null
$script:RevivalDismLog = $null
$script:RevivalRetryExitCodes = @(11, 50, -2147024864, -2147024863)

function Get-RevivalRoot {
    return $script:RevivalRoot
}

function Get-RevivalTimestamp {
    return (Get-Date -Format 'yyyyMMdd_HHmmss')
}

function Get-RevivalUtcTimestamp {
    return (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
}

function Initialize-RevivalLog {
    [CmdletBinding()]
    param(
        [ValidatePattern('^[A-Za-z0-9_-]+$')]
        [string]$Name = 'build',
        [string]$Directory = ''
    )
    if ([string]::IsNullOrWhiteSpace($Directory)) {
        $Directory = Join-Path $script:RevivalRoot 'logs'
    }
    if (-not (Test-Path -LiteralPath $Directory)) {
        New-Item -ItemType Directory -Path $Directory -Force | Out-Null
    }
    $stamp = Get-RevivalTimestamp
    $script:RevivalLogFile = Join-Path $Directory ($Name + '_' + $stamp + '.log')
    Add-Content -LiteralPath $script:RevivalLogFile -Value ("# Win7-x64-Revival-Builder {0} - inicio {1}" -f $Name, (Get-RevivalUtcTimestamp)) -Encoding UTF8
    $script:RevivalDismLog = Join-Path $Directory ($Name + '_' + $stamp + '_dism.log')
    return $script:RevivalLogFile
}

function Get-RevivalLogFile {
    return $script:RevivalLogFile
}

function Write-Log {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true, Position = 0)]
        [AllowEmptyString()]
        [string]$Message,
        [ValidateSet('DEBUG', 'INFO', 'OK', 'WARN', 'ERROR', 'STEP')]
        [Parameter(Position = 1)]
        [string]$Level = 'INFO'
    )
    $stamp = Get-Date -Format 'HH:mm:ss'
    $label = $Level.ToUpperInvariant()
    $line = '[{0}] [{1}] {2}' -f $stamp, $label, $Message
    $color = 'Gray'
    switch ($Level) {
        'DEBUG' { $color = 'DarkGray' }
        'INFO'  { $color = 'Gray' }
        'OK'    { $color = 'Green' }
        'WARN'  { $color = 'Yellow' }
        'ERROR' { $color = 'Red' }
        'STEP'  { $color = 'Cyan' }
    }
    if ($Level -ne 'DEBUG') {
        Write-Host $line -ForegroundColor $color
    }
    elseif ($script:RevivalLogFile) {
        Write-Host $line -ForegroundColor $color
    }
    if ($script:RevivalLogFile) {
        try {
            Add-Content -LiteralPath $script:RevivalLogFile -Value $line -Encoding UTF8
        }
        catch {
            Write-Host ('No se pudo escribir el log: ' + $_.Exception.Message) -ForegroundColor Yellow
        }
    }
}

function Write-SectionBanner {
    param([Parameter(Mandatory = $true)][string]$Title)
    $rule = ('=' * 72)
    Write-Log $rule 'STEP'
    Write-Log $Title 'STEP'
    Write-Log $rule 'STEP'
}

function Test-IsAdministrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Assert-Administrator {
    param([string]$Reason = 'La operacion solicita privilegios elevados.')
    if (-not (Test-IsAdministrator)) {
        $msg = 'Se requieren privilegios de Administrador. ' + $Reason + ' Ejecute PowerShell como Administrador.'
        Write-Log $msg 'ERROR'
        throw $msg
    }
}

function Resolve-RevivalPath {
    param([Parameter(Mandatory = $true)][string]$Path)
    if ([System.IO.Path]::IsPathRooted($Path)) {
        return [System.IO.Path]::GetFullPath($Path)
    }
    return [System.IO.Path]::GetFullPath((Join-Path $script:RevivalRoot $Path))
}

function Ensure-RevivalDirectory {
    param([Parameter(Mandatory = $true)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) {
        New-Item -ItemType Directory -Path $Path -Force | Out-Null
    }
    return $Path
}

function Read-RevivalJson {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) {
        throw ('No existe el archivo JSON: ' + $Path)
    }
    $raw = [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
    if ([string]::IsNullOrWhiteSpace($raw)) {
        throw ('El archivo JSON esta vacio: ' + $Path)
    }
    try {
        return ($raw | ConvertFrom-Json)
    }
    catch {
        throw ('JSON invalido en ' + $Path + ': ' + $_.Exception.Message)
    }
}

function Get-RevivalConfig {
    $path = Join-Path $script:RevivalRoot 'config\build.config.json'
    return (Read-RevivalJson -Path $path)
}

function Invoke-NativeCommand {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [string[]]$Arguments = @()
    )
    if (-not (Test-Path -LiteralPath $FilePath)) {
        return [pscustomobject]@{ ExitCode = 127; Output = @('No se encontro el ejecutable: ' + $FilePath); FilePath = $FilePath }
    }
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $lines = New-Object System.Collections.Generic.List[string]
    $exitCode = 1
    try {
        $raw = & $FilePath @Arguments 2>&1
        $exitCode = $LASTEXITCODE
        if ($null -eq $exitCode) { $exitCode = 0 }
        foreach ($item in @($raw)) {
            if ($null -ne $item) {
                $lines.Add([string]$item)
            }
        }
    }
    catch {
        $lines.Add('ERROR al iniciar proceso: ' + $_.Exception.Message)
        $exitCode = 1
    }
    finally {
        $ErrorActionPreference = $previous
    }
    return [pscustomobject]@{ ExitCode = [int]$exitCode; Output = @($lines.ToArray()); FilePath = $FilePath }
}

function Get-DismExecutable {
    if ($script:RevivalDismExe -and (Test-Path -LiteralPath $script:RevivalDismExe)) {
        return $script:RevivalDismExe
    }
    $candidates = @()
    try {
        $cfg = Get-RevivalConfig
        if ($cfg.paths.adkDeploymentTools) {
            $candidates += (Join-Path $cfg.paths.adkDeploymentTools 'dism.exe')
        }
    }
    catch { }
    $candidates += @(
        (Join-Path $env:SystemRoot 'System32\Dism.exe'),
        (Join-Path $env:SystemRoot 'Sysnative\Dism.exe')
    )
    foreach ($candidate in $candidates) {
        if ($candidate -and (Test-Path -LiteralPath $candidate)) {
            return $candidate
        }
    }
    $cmd = Get-Command 'dism.exe' -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    return ''
}

function Set-RevivalDismExecutable {
    param([Parameter(Mandatory = $true)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { throw ('dism.exe no existe: ' + $Path) }
    $script:RevivalDismExe = $Path
}

function Invoke-DismSafe {
    <#
    .SYNOPSIS
        Ejecuta DISM con log, captura de salida y reintentos acotados ante fallos transitorios.
    .OUTPUTS
        PSCustomObject con ExitCode, Output, Attempts, Success, Arguments.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string[]]$Arguments,
        [ValidateRange(1, 8)][int]$MaxAttempts = 3,
        [int]$RetryDelaySeconds = 2
    )
    $exe = Get-DismExecutable
    if (-not $exe) {
        return [pscustomobject]@{ ExitCode = 127; Output = @('No se encontro dism.exe'); Attempts = 0; Success = $false; Arguments = $Arguments }
    }
    $attempt = 0
    $result = $null
    while ($attempt -lt $MaxAttempts) {
        $attempt++
        Write-Log ('DISM (' + $exe + '): ' + ($Arguments -join ' ')) 'DEBUG'
        $result = Invoke-NativeCommand -FilePath $exe -Arguments $Arguments
        foreach ($line in $result.Output) {
            if (-not [string]::IsNullOrWhiteSpace($line)) {
                Write-Log ('DISM> ' + $line) 'DEBUG'
            }
        }
        if ($script:RevivalDismLog) {
            $header = '# {0} intento={1} exit={2} args={3}' -f (Get-RevivalUtcTimestamp), $attempt, $result.ExitCode, ($Arguments -join ' ')
            try {
                Add-Content -LiteralPath $script:RevivalDismLog -Value @($header, ($result.Output -join [Environment]::NewLine), '') -Encoding UTF8
            }
            catch { }
        }
        $success = ($result.ExitCode -eq 0 -or $result.ExitCode -eq 3010)
        if ($success) {
            return [pscustomobject]@{ ExitCode = $result.ExitCode; Output = $result.Output; Attempts = $attempt; Success = $true; Arguments = $Arguments }
        }
        $retryable = $false
        foreach ($code in $script:RevivalRetryExitCodes) {
            if ($result.ExitCode -eq $code) { $retryable = $true; break }
        }
        Write-Log ('DISM fallo con codigo ' + $result.ExitCode + ' (intento ' + $attempt + '/' + $MaxAttempts + ')') 'WARN'
        if (-not $retryable -or $attempt -ge $MaxAttempts) { break }
        Start-Sleep -Seconds ($RetryDelaySeconds * $attempt)
    }
    return [pscustomobject]@{ ExitCode = $result.ExitCode; Output = $result.Output; Attempts = $attempt; Success = $false; Arguments = $Arguments }
}

function Assert-NativeSuccess {
    param(
        [Parameter(Mandatory = $true)][object]$Result,
        [Parameter(Mandatory = $true)][string]$Context
    )
    if (-not $Result.Success) {
        $tail = ''
        if ($Result.Output) {
            $tail = (($Result.Output | Select-Object -Last 12) -join [Environment]::NewLine)
        }
        $msg = ('{0}: fallo (codigo {1}, intento {2}). {3}' -f $Context, $Result.ExitCode, $Result.Attempts, $tail)
        Write-Log $msg 'ERROR'
        throw $msg
    }
}

function Invoke-ExeChecked {
    <#
    .SYNOPSIS
        Ejecuta un ejecutable externo, registra su salida y lanza error si el codigo no es 0.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [string[]]$Arguments = @(),
        [Parameter(Mandatory = $true)][string]$Context
    )
    Write-Log ($Context + ': ' + $FilePath + ' ' + ($Arguments -join ' ')) 'DEBUG'
    $res = Invoke-NativeCommand -FilePath $FilePath -Arguments $Arguments
    foreach ($line in $res.Output) { Write-Log ('  > ' + $line) 'DEBUG' }
    if ($res.ExitCode -ne 0) {
        $tail = (@($res.Output | Select-Object -Last 12)) -join [Environment]::NewLine
        $msg = ('{0}: fallo el proceso {1} con codigo {2}. {3}' -f $Context, $FilePath, $res.ExitCode, $tail)
        Write-Log $msg 'ERROR'
        throw $msg
    }
    return $res
}

function Get-RevivalFileHash {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [ValidateSet('SHA256', 'SHA1', 'MD5')][string]$Algorithm = 'SHA256'
    )
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw ('No existe el archivo para hashear: ' + $Path) }
    $sha = [System.Security.Cryptography.HashAlgorithm]::Create($Algorithm)
    $stream = $null
    try {
        $stream = [System.IO.File]::OpenRead($Path)
        $bytes = $sha.ComputeHash($stream)
        return ([BitConverter]::ToString($bytes).Replace('-', '').ToLowerInvariant())
    }
    finally {
        if ($stream) { $stream.Dispose() }
        if ($sha) { $sha.Clear() }
    }
}

function Get-RevivalDirectorySizeMB {
    param([Parameter(Mandatory = $true)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return 0 }
    $item = Get-Item -LiteralPath $Path
    if (-not $item.PSIsContainer) { return [math]::Round(($item.Length / 1MB), 2) }
    $sum = (Get-ChildItem -LiteralPath $Path -Recurse -Force -File -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum
    if ($null -eq $sum) { return 0 }
    return [math]::Round(($sum / 1MB), 2)
}

function Test-FileIntegrity {
    <#
    .SYNOPSIS
        Verifica SHA-256 de los insumos declarados en config\checksums.manifest.json.
    .DESCRIPTION
        Cada entrada de packages puede tener: path (relativo a la raiz o absoluto), sha256,
        required (bool, por defecto true), category y notes. Un archivo opcional ausente se
        informa como 'optional-missing'. Un hash distinto es siempre fallo.
    #>
    [CmdletBinding()]
    param(
        [string]$ManifestPath = '',
        [string]$RootPath = ''
    )
    if ([string]::IsNullOrWhiteSpace($ManifestPath)) { $ManifestPath = Join-Path $script:RevivalRoot 'config\checksums.manifest.json' }
    if ([string]::IsNullOrWhiteSpace($RootPath)) { $RootPath = $script:RevivalRoot }
    if (-not (Test-Path -LiteralPath $ManifestPath)) { throw ('No existe el manifiesto: ' + $ManifestPath) }
    $manifest = Read-RevivalJson -Path $ManifestPath
    $results = New-Object System.Collections.Generic.List[object]
    $allValid = $true
    $checked = 0
    $entries = @()
    if ($manifest.PSObject.Properties.Name -contains 'packages' -and $manifest.packages) { $entries = @($manifest.packages) }
    foreach ($entry in $entries) {
        $relative = [string]$entry.path
        $expected = ([string]$entry.sha256).ToLowerInvariant()
        $required = $true
        if ($entry.PSObject.Properties.Name -contains 'required' -and $null -ne $entry.required) { $required = [bool]$entry.required }
        $full = $relative
        if (-not [System.IO.Path]::IsPathRooted($full)) { $full = Join-Path $RootPath $full }
        $full = [System.IO.Path]::GetFullPath($full)
        $status = 'unchecked'
        $actual = ''
        if (-not (Test-Path -LiteralPath $full -PathType Leaf)) {
            if ($required) { $status = 'missing'; $allValid = $false }
            else { $status = 'optional-missing' }
        }
        elseif (-not ($expected -match '^[a-f0-9]{64}$')) {
            $status = 'invalid-expected-hash'; $allValid = $false
        }
        else {
            $actual = Get-RevivalFileHash -Path $full -Algorithm SHA256
            $checked++
            if ($actual -eq $expected) { $status = 'valid' }
            else { $status = 'mismatch'; $allValid = $false }
            if ($status -eq 'mismatch') { Write-Log ('Hash distinto para ' + $relative + ': esperado=' + $expected + ', actual=' + $actual) 'ERROR' }
        }
        $results.Add([pscustomobject]@{ Path = $relative; FullPath = $full; Expected = $expected; Actual = $actual; Status = $status; Required = $required })
    }
    return [pscustomobject]@{ ManifestPath = $ManifestPath; AllValid = $allValid; Entries = $entries.Count; Checked = $checked; Results = @($results.ToArray()) }
}

function Mount-OfflineHive {
    <#
    .SYNOPSIS
        Carga una colmena de registro offline bajo HKLM\\<MountKey> mediante reg.exe.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$HiveFile,
        [Parameter(Mandatory = $true)][ValidatePattern('^[A-Za-z0-9_]+$')][string]$MountKey
    )
    if (-not (Test-Path -LiteralPath $HiveFile -PathType Leaf)) { throw ('No existe la colmena offline: ' + $HiveFile) }
    if ($script:RevivalMountedHives.ContainsKey($MountKey)) { throw ('La colmena ya esta cargada por esta sesion: HKLM\' + $MountKey) }
    if ($MountKey -match '^(SYSTEM|SOFTWARE|SECURITY|SAM|SOFTWARE\\Policies)$') { throw ('MountKey no puede coincidir con una raiz real: ' + $MountKey) }
    $providerPath = 'Registry::HKEY_LOCAL_MACHINE\' + $MountKey
    if (Test-Path -LiteralPath $providerPath) { throw ('Ya existe HKLM\' + $MountKey + '; use una clave temporal que no estuviera cargada.') }
    $regArguments = @('load', ('HKLM\' + $MountKey), $HiveFile)
    if ($env:PROCESSOR_ARCHITECTURE -ne 'AMD64' -and (Test-Path -LiteralPath (Join-Path $env:SystemRoot 'Sysnative\reg.exe'))) {
        $regExe = Join-Path $env:SystemRoot 'Sysnative\reg.exe'
    }
    else { $regExe = Join-Path $env:SystemRoot 'System32\reg.exe' }
    $res = Invoke-NativeCommand -FilePath $regExe -Arguments $regArguments
    if ($res.ExitCode -ne 0) {
        throw ('reg load fallo para ' + $HiveFile + ': ' + ($res.Output -join ' | '))
    }
    $script:RevivalMountedHives[$MountKey] = $HiveFile
    Write-Log ('Colmena cargada: HKLM\' + $MountKey + ' <- ' + $HiveFile) 'DEBUG'
    return ('HKLM\' + $MountKey)
}

function Dismount-OfflineHive {
    <#
    .SYNOPSIS
        Descarga una colmena gestionada por Mount-OfflineHive, forzando GC antes de reg unload.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$MountKey,
        [ValidateRange(1, 8)][int]$MaxAttempts = 4
    )
    if (-not $script:RevivalMountedHives.ContainsKey($MountKey)) {
        Write-Log ('La colmena HKLM\' + $MountKey + ' no estaba registrada; no se descarga.') 'DEBUG'
        return $false
    }
    $regExe = Join-Path $env:SystemRoot 'System32\reg.exe'
    if ($env:PROCESSOR_ARCHITECTURE -ne 'AMD64' -and (Test-Path -LiteralPath (Join-Path $env:SystemRoot 'Sysnative\reg.exe'))) { $regExe = Join-Path $env:SystemRoot 'Sysnative\reg.exe' }
    for ($i = 1; $i -le $MaxAttempts; $i++) {
        [GC]::Collect()
        [GC]::WaitForPendingFinalizers()
        [GC]::Collect()
        Start-Sleep -Milliseconds (250 * $i)
        $res = Invoke-NativeCommand -FilePath $regExe -Arguments @('unload', ('HKLM\' + $MountKey))
        if ($res.ExitCode -eq 0) {
            $script:RevivalMountedHives.Remove($MountKey)
            Write-Log ('Colmena descargada: HKLM\' + $MountKey + ' (intento ' + $i + ')') 'DEBUG'
            return $true
        }
        Write-Log ('reg unload fallo para HKLM\' + $MountKey + ' (intento ' + $i + '/' + $MaxAttempts + '): ' + ($res.Output -join ' | ')) 'WARN'
    }
    $msg = 'No se pudo descargar la colmena HKLM\' + $MountKey + '. Cierre procesos que inspeccionen el registro y ejecute reg unload manualmente; no desmonte la imagen hasta lograrlo.'
    Write-Log $msg 'ERROR'
    throw $msg
}

function Dismount-AllOfflineHives {
    $keys = @($script:RevivalMountedHives.Keys)
    $failed = @()
    foreach ($key in $keys) {
        try { [void](Dismount-OfflineHive -MountKey $key) }
        catch { $failed += $key; Write-Log $_.Exception.Message 'ERROR' }
    }
    if ($failed.Count -gt 0) { throw ('Quedaron colmenas sin descargar: ' + ($failed -join ', ')) }
}

function Set-OfflineRegistryValue {
    <#
    .SYNOPSIS
        Escribe un valor en una colmena cargada usando reg.exe add (sin depender de providers PS).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$KeyPath,
        [Parameter(Mandatory = $true)][string]$Name,
        [ValidateSet('REG_SZ', 'REG_EXPAND_SZ', 'REG_DWORD', 'REG_QWORD', 'REG_MULTI_SZ', 'REG_BINARY')]
        [string]$Type = 'REG_DWORD',
        [Parameter(Mandatory = $true)][AllowEmptyString()][object]$Value
    )
    $regExe = Join-Path $env:SystemRoot 'System32\reg.exe'
    if ($env:PROCESSOR_ARCHITECTURE -ne 'AMD64' -and (Test-Path -LiteralPath (Join-Path $env:SystemRoot 'Sysnative\reg.exe'))) { $regExe = Join-Path $env:SystemRoot 'Sysnative\reg.exe' }
    $data = ''
    if ($Type -eq 'REG_DWORD') {
        if ($Value -is [string] -and $Value -match '^0x[0-9A-Fa-f]+$') { $data = [Convert]::ToUInt32($Value.Substring(2), 16).ToString() }
        else { $data = [Convert]::ToUInt32($Value).ToString() }
    }
    elseif ($Type -eq 'REG_QWORD') {
        if ($Value -is [string] -and $Value -match '^0x[0-9A-Fa-f]+$') { $data = [Convert]::ToUInt64($Value.Substring(2), 16).ToString() }
        else { $data = [Convert]::ToUInt64($Value).ToString() }
    }
    elseif ($Type -eq 'REG_MULTI_SZ') {
        $data = (@($Value) -join '\0')
    }
    else { $data = [string]$Value }
    $args = @('add', $KeyPath, '/v', $Name, '/t', $Type, '/d', $data, '/f')
    $res = Invoke-NativeCommand -FilePath $regExe -Arguments $args
    if ($res.ExitCode -ne 0 -and (($res.Output -join ' ') -match 'Access is denied|Acceso denegado')) {
        # Claves de servicios protegidas por TrustedInstaller en la colmena offline: tomar propiedad y conceder control total a Administradores y reintentar una vez.
        Write-Log ('Acceso denegado en ' + $KeyPath + '; se toma propiedad de la clave offline y se reintenta.') 'WARN'
        Grant-OfflineRegistryKeyAccess -KeyPath $KeyPath
        $res = Invoke-NativeCommand -FilePath $regExe -Arguments $args
    }
    if ($res.ExitCode -ne 0) {
        throw ('reg add fallo en ' + $KeyPath + '\' + $Name + ': ' + ($res.Output -join ' | '))
    }
}

function Enable-RevivalPrivilege {
    param([Parameter(Mandatory = $true)][string[]]$Privilege)
    if (-not ('Win7Revival.TokenPriv' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace Win7Revival {
    public static class TokenPriv {
        [StructLayout(LayoutKind.Sequential, Pack = 1)]
        struct TokPriv1Luid { public int Count; public long Luid; public int Attr; }
        [DllImport("advapi32.dll", ExactSpelling = true, SetLastError = true)]
        static extern bool AdjustTokenPrivileges(IntPtr htok, bool disall, ref TokPriv1Luid newst, int len, IntPtr prev, IntPtr relen);
        [DllImport("advapi32.dll", ExactSpelling = true, SetLastError = true)]
        static extern bool OpenProcessToken(IntPtr h, int acc, ref IntPtr phtok);
        [DllImport("advapi32.dll", SetLastError = true)]
        static extern bool LookupPrivilegeValue(string host, string name, ref long pluid);
        [DllImport("kernel32.dll", ExactSpelling = true)]
        static extern IntPtr GetCurrentProcess();
        public static bool Enable(string priv) {
            IntPtr htok = IntPtr.Zero;
            if (!OpenProcessToken(GetCurrentProcess(), 0x28, ref htok)) return false;
            TokPriv1Luid tp; tp.Count = 1; tp.Luid = 0; tp.Attr = 2;
            if (!LookupPrivilegeValue(null, priv, ref tp.Luid)) return false;
            return AdjustTokenPrivileges(htok, false, ref tp, 0, IntPtr.Zero, IntPtr.Zero);
        }
    }
}
'@
    }
    foreach ($p in $Privilege) { [void][Win7Revival.TokenPriv]::Enable($p) }
}

function Grant-OfflineRegistryKeyAccess {
    <#
    .SYNOPSIS
        Toma propiedad de una clave de una colmena offline cargada (HKLM\<MountKey>\...) y concede FullControl a Administradores.
    #>
    param([Parameter(Mandatory = $true)][string]$KeyPath)
    if ($KeyPath -notmatch '^HKLM\\(.+)$') { throw ('Ruta de clave offline no valida para conceder acceso: ' + $KeyPath) }
    $sub = $Matches[1]
    Enable-RevivalPrivilege -Privilege @('SeTakeOwnershipPrivilege', 'SeRestorePrivilege', 'SeBackupPrivilege')
    $admins = New-Object System.Security.Principal.SecurityIdentifier([System.Security.Principal.WellKnownSidType]::BuiltinAdministratorsSid, $null)
    $hklm = [Microsoft.Win32.Registry]::LocalMachine
    $check = [Microsoft.Win32.RegistryKeyPermissionCheck]::ReadWriteSubTree
    $rk = $hklm.OpenSubKey($sub, $check, [System.Security.AccessControl.RegistryRights]::TakeOwnership)
    if ($null -eq $rk) { throw ('No se pudo abrir la clave offline para tomar propiedad: ' + $KeyPath) }
    try {
        $acl = $rk.GetAccessControl([System.Security.AccessControl.AccessControlSections]::None)
        $acl.SetOwner($admins)
        $rk.SetAccessControl($acl)
    }
    finally { $rk.Close() }
    $rk = $hklm.OpenSubKey($sub, $check, [System.Security.AccessControl.RegistryRights]::ChangePermissions)
    if ($null -eq $rk) { throw ('No se pudo abrir la clave offline para cambiar permisos: ' + $KeyPath) }
    try {
        $acl = $rk.GetAccessControl()
        $rule = New-Object System.Security.AccessControl.RegistryAccessRule($admins, [System.Security.AccessControl.RegistryRights]::FullControl, [System.Security.AccessControl.InheritanceFlags]::ContainerInherit, [System.Security.AccessControl.PropagationFlags]::None, [System.Security.AccessControl.AccessControlType]::Allow)
        $acl.AddAccessRule($rule)
        $rk.SetAccessControl($acl)
    }
    finally { $rk.Close() }
    Write-Log ('Propiedad y FullControl concedidos a Administradores en ' + $KeyPath) 'DEBUG'
}

function Remove-OfflineRegistryValue {
    param(
        [Parameter(Mandatory = $true)][string]$KeyPath,
        [Parameter(Mandatory = $true)][string]$Name
    )
    $regExe = Join-Path $env:SystemRoot 'System32\reg.exe'
    $res = Invoke-NativeCommand -FilePath $regExe -Arguments @('delete', $KeyPath, '/v', $Name, '/f')
    if ($res.ExitCode -ne 0) { Write-Log ('reg delete omitido en ' + $KeyPath + '\' + $Name + ' (codigo ' + $res.ExitCode + ')') 'DEBUG' }
}

function Get-RevivalMountDirectories {
    return @(
        (Join-Path $script:RevivalRoot 'work\mount_boot1'),
        (Join-Path $script:RevivalRoot 'work\mount_boot2'),
        (Join-Path $script:RevivalRoot 'work\mount_install')
    )
}

function Close-RevivalMountedImages {
    <#
    .SYNOPSIS
        Desmonta las imagenes de trabajo. Con -Discard descarta cambios; con -Commit los guarda.
        Solo actua sobre los directorios fijos bajo work\ y siempre termina con /Cleanup-Wim.
    #>
    [CmdletBinding()]
    param([switch]$Commit)
    $mode = '/Discard'
    if ($Commit) { $mode = '/Commit' }
    $errors = @()
    $activeMounts = @{}
    $mountQueryOk = $false
    $q = Invoke-DismSafe -Arguments @('/English', '/Get-MountedWimInfo') -MaxAttempts 1
    if ($q.Success) {
        $mountQueryOk = $true
        foreach ($line in $q.Output) {
            if ($line -match '^\s*(Mount Dir|Directorio de montaje)\s*:\s*(.+?)\s*$') {
                $mPath = [System.IO.Path]::GetFullPath($Matches[2]).TrimEnd('\').ToLowerInvariant()
                $activeMounts[$mPath] = $true
            }
        }
    }
    foreach ($dir in (Get-RevivalMountDirectories)) {
        if (Test-Path -LiteralPath $dir) {
            $normDir = [System.IO.Path]::GetFullPath($dir).TrimEnd('\').ToLowerInvariant()
            if ($mountQueryOk -and -not $activeMounts.ContainsKey($normDir)) {
                Write-Log ('Directorio de montaje ya inactivo (no montado en DISM): ' + $dir) 'DEBUG'
                continue
            }
            $res = Invoke-DismSafe -Arguments @('/English', '/Unmount-Wim', ('/MountDir:' + $dir), $mode) -MaxAttempts 1
            if (-not $res.Success) {
                $isDirEmpty = (@(Get-ChildItem -LiteralPath $dir -Force -ErrorAction SilentlyContinue).Count -eq 0)
                if ((($res.Output -join ' ') -match 'not mounted|no est. montada|not found|no se encontr') -or ($res.ExitCode -eq 50 -and $isDirEmpty)) {
                    Write-Log ('Directorio de montaje ya inactivo: ' + $dir) 'DEBUG'
                }
                else {
                    $errors += ('No se pudo desmontar ' + $dir + ' (' + $mode + '): codigo ' + $res.ExitCode + ' ' + (($res.Output | Select-Object -Last 4) -join ' | '))
                }
            }
            else {
                Write-Log ('Imagen desmontada (' + $mode + '): ' + $dir) 'DEBUG'
            }
        }
    }
    $clean = Invoke-DismSafe -Arguments @('/English', '/Cleanup-Wim') -MaxAttempts 1
    if (-not $clean.Success) {
        $errors += ('DISM /Cleanup-Wim fallo: codigo ' + $clean.ExitCode + ' ' + (($clean.Output | Select-Object -Last 4) -join ' | '))
    }
    if ($errors.Count -gt 0) {
        $msg = ($errors -join ' || ')
        Write-Log $msg 'ERROR'
        throw $msg
    }
}
