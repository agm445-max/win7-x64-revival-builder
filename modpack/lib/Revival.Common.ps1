#requires -Version 2.0
<#
.SYNOPSIS
    Utilidades comunes del ModPack Win7 x64 Revival (Windows PowerShell 2.0).
.DESCRIPTION
    Este archivo se carga mediante dot-sourcing desde los scripts del ModPack.
    No ejecuta acciones sobre el sistema al importarse. Proporciona:
      - localización de la raíz y de la carpeta de logs escribible;
      - registro con marca de tiempo;
      - lectura de JSON con JavaScriptSerializer (sin cmdlets de PowerShell 3+);
      - comprobación de elevación y de plataforma;
      - ejecución de procesos con timeout y captura de salida;
      - descarga HTTPS con verificación SHA-256 obligatoria;
      - huella SHA-256, cabecera PE, accesos directos y helpers nativos.
    Compatible con Windows PowerShell 2.0 sobre Windows 7 SP1 x64.
#>
param()

$script:RevivalLibDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$script:RevivalRoot = Split-Path -Parent $script:RevivalLibDir
$script:RevivalLogFile = $null
$script:RevivalLogDir = $null
$script:RevivalDefaultSuccessCodes = @(0, 3010, 1641)

function Get-RevivalRoot {
    return $script:RevivalRoot
}

function Get-RevivalLibDir {
    return $script:RevivalLibDir
}

function Get-RevivalToolsRoot {
    $driveRoot = [System.IO.Path]::GetPathRoot($env:SystemRoot)
    return (Join-Path $driveRoot 'RevivalTools')
}

function Get-RevivalModpackVersion {
    $versionFile = Join-Path $script:RevivalRoot 'VERSION.txt'
    if (Test-Path -LiteralPath $versionFile) {
        try {
            $line = [System.IO.File]::ReadAllLines($versionFile, [System.Text.Encoding]::UTF8)
            if ($line.Length -gt 0 -and $line[0].Trim().Length -gt 0) {
                return $line[0].Trim()
            }
        }
        catch { }
    }
    return '1.0.0'
}

function Test-RevivalStringEmpty {
    param([object]$Value)
    if ($null -eq $Value) { return $true }
    $text = [string]$Value
    return ($text.Trim().Length -eq 0)
}

function Get-RevivalOemEncoding {
    try {
        $codePage = [System.Globalization.CultureInfo]::CurrentCulture.TextInfo.OEMCodePage
        if ($codePage -gt 0) {
            return [System.Text.Encoding]::GetEncoding($codePage)
        }
    }
    catch { }
    return [System.Text.Encoding]::Default
}

function Test-RevivalDirectoryWritable {
    param([Parameter(Mandatory = $true)][string]$Directory)
    $probe = $null
    try {
        if (-not [System.IO.Directory]::Exists($Directory)) {
            [void][System.IO.Directory]::CreateDirectory($Directory)
        }
        $probe = Join-Path $Directory ('.revival_write_test_' + [Guid]::NewGuid().ToString('N') + '.tmp')
        $stream = [System.IO.File]::Open($probe, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
        $stream.Close()
        [System.IO.File]::Delete($probe)
        return $true
    }
    catch {
        if ($probe) {
            try { [System.IO.File]::Delete($probe) } catch { }
        }
        return $false
    }
}

function Resolve-RevivalLogDirectory {
    <#
    .SYNOPSIS
        Elige una carpeta de logs escribible: override de pruebas, logs del ModPack,
        %ProgramData%\Win7Revival\Logs o, como último recurso, %TEMP%\Win7Revival\Logs.
    #>
    $candidates = @()
    if (-not (Test-RevivalStringEmpty $env:WIN7_REVIVAL_LOG_DIR)) {
        $candidates += [string]$env:WIN7_REVIVAL_LOG_DIR
    }
    $candidates += (Join-Path $script:RevivalRoot 'logs')
    if (-not (Test-RevivalStringEmpty $env:ProgramData)) {
        $candidates += (Join-Path ([string]$env:ProgramData) 'Win7Revival\Logs')
    }
    elseif (-not (Test-RevivalStringEmpty $env:ALLUSERSPROFILE)) {
        $candidates += (Join-Path ([string]$env:ALLUSERSPROFILE) 'Win7Revival\Logs')
    }
    if (-not (Test-RevivalStringEmpty $env:TEMP)) {
        $candidates += (Join-Path ([string]$env:TEMP) 'Win7Revival\Logs')
    }
    foreach ($candidate in $candidates) {
        if (-not (Test-RevivalStringEmpty $candidate)) {
            if (Test-RevivalDirectoryWritable -Directory $candidate) {
                return $candidate
            }
        }
    }
    return $null
}

function Initialize-RevivalLog {
    param(
        [string]$Name = 'Apply',
        [string]$Directory = ''
    )
    $dir = $Directory
    if (Test-RevivalStringEmpty $dir) {
        $dir = Resolve-RevivalLogDirectory
    }
    elseif (-not (Test-RevivalDirectoryWritable -Directory $dir)) {
        $dir = Resolve-RevivalLogDirectory
    }
    if (Test-RevivalStringEmpty $dir) {
        $script:RevivalLogFile = $null
        return $null
    }
    $safeName = [regex]::Replace([string]$Name, '[^A-Za-z0-9_-]', '_')
    if (Test-RevivalStringEmpty $safeName) { $safeName = 'modpack' }
    $stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
    $file = Join-Path $dir ($safeName + '_' + $stamp + '.log')
    $suffix = 1
    while (Test-Path -LiteralPath $file) {
        $suffix++
        $file = Join-Path $dir ($safeName + '_' + $stamp + '_' + $suffix + '.log')
    }
    try {
        $header = '# Win7 Revival ModPack v' + (Get-RevivalModpackVersion) + ' | ' + $safeName + ' | inicio ' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + [Environment]::NewLine
        [System.IO.File]::AppendAllText($file, $header, [System.Text.Encoding]::UTF8)
        $script:RevivalLogFile = $file
        $script:RevivalLogDir = $dir
        return $file
    }
    catch {
        $script:RevivalLogFile = $null
        return $null
    }
}

function Get-RevivalLogFile {
    return $script:RevivalLogFile
}

function Get-RevivalLogDirectory {
    if ($script:RevivalLogDir) { return $script:RevivalLogDir }
    return (Resolve-RevivalLogDirectory)
}

function Write-RevivalLog {
    param(
        [Parameter(Mandatory = $true, Position = 0)]
        [AllowEmptyString()]
        [string]$Message,
        [ValidateSet('DEBUG', 'INFO', 'OK', 'WARN', 'ERROR', 'STEP')]
        [string]$Level = 'INFO',
        [switch]$Quiet
    )
    $label = $Level.ToUpperInvariant()
    $line = '[{0}] [{1}] {2}' -f (Get-Date -Format 'HH:mm:ss'), $label, $Message
    $show = $true
    if ($Quiet -and $label -ne 'ERROR') { $show = $false }
    if ($show) {
        $color = 'Gray'
        switch ($label) {
            'DEBUG' { $color = 'DarkGray' }
            'INFO'  { $color = 'Gray' }
            'OK'    { $color = 'Green' }
            'WARN'  { $color = 'Yellow' }
            'ERROR' { $color = 'Red' }
            'STEP'  { $color = 'Cyan' }
        }
        try { Write-Host $line -ForegroundColor $color } catch { }
    }
    if ($script:RevivalLogFile) {
        try {
            [System.IO.File]::AppendAllText($script:RevivalLogFile, $line + [Environment]::NewLine, [System.Text.Encoding]::UTF8)
        }
        catch {
            try { Write-Host ('No se pudo escribir el log: ' + $_.Exception.Message) -ForegroundColor Yellow } catch { }
        }
    }
}

function Get-RevivalTimestamp {
    return (Get-Date -Format 'yyyyMMdd_HHmmss')
}

function Get-RevivalJsonValue {
    param(
        [object]$InputObject,
        [Parameter(Mandatory = $true)][string]$Key,
        [object]$Default = $null
    )
    if ($null -eq $InputObject) { return $Default }
    if ($InputObject -is [System.Collections.IDictionary]) {
        try {
            $dictionary = [System.Collections.IDictionary]$InputObject
            foreach ($candidateKey in $dictionary.Keys) {
                if ([string]$candidateKey -eq $Key) {
                    $value = $dictionary[$candidateKey]
                    if ($null -ne $value) { return $value }
                    return $Default
                }
            }
        }
        catch { }
        return $Default
    }
    try {
        $property = $InputObject.PSObject.Properties[$Key]
        if ($null -ne $property) {
            $value = $property.Value
            if ($null -ne $value) { return $value }
        }
    }
    catch { }
    return $Default
}

function Read-RevivalJson {
    param([Parameter(Mandatory = $true)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) {
        throw ('No existe el archivo JSON: ' + $Path)
    }
    $raw = [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
    if (Test-RevivalStringEmpty $raw) {
        throw ('El archivo JSON está vacío: ' + $Path)
    }
    try {
        Add-Type -AssemblyName System.Web.Extensions -ErrorAction Stop
    }
    catch {
        throw ('No se pudo cargar System.Web.Extensions para leer JSON: ' + $_.Exception.Message)
    }
    try {
        $serializer = New-Object System.Web.Script.Serialization.JavaScriptSerializer
        $serializer.MaxJsonLength = 67108864
        $parsed = $serializer.DeserializeObject($raw)
        return $parsed
    }
    catch {
        throw ('JSON inválido en ' + $Path + ': ' + $_.Exception.Message)
    }
}

function Get-RevivalDefaultSettings {
    return @{
        autoDetectOnUsbAfterInstall = $true
        includeOfflineSdioDriverPacks = $true
        installWmf51 = $true
        enableSimplewall = $true
        enableZeroPatchOption = $true
        enableExperimentalOneCoreApi = $false
        dnsProvider = 'Quad9'
        defaultBrowser = 'Supermium'
        includeLibreOffice = $false
    }
}

function Get-RevivalSettings {
    <#
    .SYNOPSIS
        Devuelve los ajustes de modpack.* de config\build.config.json combinados con
        los valores por defecto documentados. Si el archivo falta o es inválido,
        devuelve los valores por defecto sin lanzar excepción.
    #>
    $settings = Get-RevivalDefaultSettings
    $configPath = Join-Path $script:RevivalRoot 'config\build.config.json'
    if (Test-Path -LiteralPath $configPath) {
        try {
            $cfg = Read-RevivalJson -Path $configPath
            $modpack = Get-RevivalJsonValue -InputObject $cfg -Key 'modpack' -Default $null
            if ($null -ne $modpack) {
                foreach ($key in @($settings.Keys)) {
                    $value = Get-RevivalJsonValue -InputObject $modpack -Key $key -Default $null
                    if ($null -ne $value) {
                        $settings[$key] = $value
                    }
                }
            }
        }
        catch { }
    }
    return $settings
}

function Test-RevivalAdministrator {
    try {
        $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
        $principal = New-Object Security.Principal.WindowsPrincipal($identity)
        return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    }
    catch {
        return $false
    }
}

function Get-RevivalPlatformInfo {
    $version = ''
    $build = ''
    $caption = 'Windows'
    $architecture = ''
    $servicePack = ''
    try {
        $os = Get-WmiObject -Class Win32_OperatingSystem -ErrorAction Stop
        if ($null -ne $os) {
            $version = [string]$os.Version
            $build = [string]$os.BuildNumber
            $caption = [string]$os.Caption
            $architecture = [string]$os.OSArchitecture
            $servicePack = [string]$os.CSDVersion
        }
    }
    catch { }
    if (Test-RevivalStringEmpty $version) {
        try { $version = [Environment]::OSVersion.Version.ToString() } catch { $version = '' }
    }
    if (Test-RevivalStringEmpty $architecture) {
        $architecture = [string]$env:PROCESSOR_ARCHITECTURE
        if ([string]$env:PROCESSOR_ARCHITEW6432 -eq 'AMD64') { $architecture = '64-bit' }
    }
    $is64 = ($architecture -match '64|AMD64')
    $isWin7 = ($version -eq '6.1' -or $version -like '6.1.*')
    $isSp1 = ($build -eq '7601') -or ($servicePack -match 'Service Pack 1') -or ($version -like '6.1.7601*')
    $summary = ($caption + ' ' + $version + ' (build ' + $build + ', ' + $architecture + ')').Trim()
    return (New-Object PSObject -Property @{
        Version = $version
        Build = $build
        Caption = $caption
        Architecture = $architecture
        ServicePack = $servicePack
        Is64Bit = $is64
        IsWin7 = $isWin7
        IsWin7Sp1X64 = ($isWin7 -and $isSp1 -and $is64)
        Summary = $summary
    })
}

function Test-RevivalRebootPending {
    $result = $false
    $lm = [Microsoft.Win32.Registry]::LocalMachine
    $checks = @(
        'SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending',
        'SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired'
    )
    foreach ($subKey in $checks) {
        $key = $null
        try {
            $key = $lm.OpenSubKey($subKey, $false)
            if ($null -ne $key) { $result = $true }
        }
        catch { }
        finally {
            if ($null -ne $key) { $key.Close() }
        }
    }
    $smKey = $null
    try {
        $smKey = $lm.OpenSubKey('SYSTEM\CurrentControlSet\Control\Session Manager', $false)
        if ($null -ne $smKey) {
            $rename = $smKey.GetValue('PendingFileRenameOperations')
            if ($null -ne $rename) {
                if ($rename -is [array]) {
                    if ($rename.Length -gt 0) { $result = $true }
                }
                elseif (-not (Test-RevivalStringEmpty $rename)) { $result = $true }
            }
            $rename2 = $smKey.GetValue('PendingFileRenameOperations2')
            if ($null -ne $rename2) {
                if ($rename2 -is [array]) {
                    if ($rename2.Length -gt 0) { $result = $true }
                }
                elseif (-not (Test-RevivalStringEmpty $rename2)) { $result = $true }
            }
        }
    }
    catch { }
    finally {
        if ($null -ne $smKey) { $smKey.Close() }
    }
    return $result
}

function Test-RevivalSuccessExitCode {
    param(
        [int]$ExitCode,
        [int[]]$SuccessCodes = @()
    )
    $codes = $SuccessCodes
    if ($null -eq $codes -or $codes.Length -eq 0) {
        $codes = $script:RevivalDefaultSuccessCodes
    }
    foreach ($code in $codes) {
        if ([int]$code -eq $ExitCode) { return $true }
    }
    return $false
}

function Invoke-RevivalProcess {
    <#
    .SYNOPSIS
        Ejecuta un proceso y espera su finalización. Los códigos 0, 3010 y 1641
        se consideran éxito salvo que SuccessCodes indique otra lista.
        Con -Visible no se redirige la salida ni se oculta la ventana (para
        asistentes interactivos); el timeout sigue vigente si se especifica.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [string]$Arguments = '',
        [int]$TimeoutSeconds = 0,
        [int[]]$SuccessCodes = @(),
        [string]$WorkingDirectory = '',
        [switch]$Visible
    )
    $result = New-Object PSObject -Property @{
        FilePath = $FilePath
        Arguments = $Arguments
        ExitCode = -1
        Output = @()
        ErrorOutput = @()
        TimedOut = $false
        Success = $false
        RebootRequired = $false
        Message = ''
    }
    if (Test-RevivalStringEmpty $FilePath) {
        $result.Message = 'Ruta de ejecutable vacía.'
        return $result
    }
    if (-not (Test-Path -LiteralPath $FilePath)) {
        $result.ExitCode = 127
        $result.Message = 'No se encontró el ejecutable: ' + $FilePath
        return $result
    }
    $stdoutFile = $null
    $stderrFile = $null
    $process = $null
    try {
        if ($Visible) {
            $startParams = @{
                FilePath = $FilePath
                PassThru = $true
                ErrorAction = 'Stop'
            }
            if (-not (Test-RevivalStringEmpty $Arguments)) { $startParams['ArgumentList'] = $Arguments }
            if (-not (Test-RevivalStringEmpty $WorkingDirectory)) { $startParams['WorkingDirectory'] = $WorkingDirectory }
            $process = Start-Process @startParams
        }
        else {
            $base = Join-Path ([System.IO.Path]::GetTempPath()) ('Win7Revival_' + [Guid]::NewGuid().ToString('N'))
            $stdoutFile = $base + '_out.tmp'
            $stderrFile = $base + '_err.tmp'
            $startParams = @{
                FilePath = $FilePath
                PassThru = $true
                RedirectStandardOutput = $stdoutFile
                RedirectStandardError = $stderrFile
                WindowStyle = 'Hidden'
                ErrorAction = 'Stop'
            }
            if (-not (Test-RevivalStringEmpty $Arguments)) { $startParams['ArgumentList'] = $Arguments }
            if (-not (Test-RevivalStringEmpty $WorkingDirectory)) { $startParams['WorkingDirectory'] = $WorkingDirectory }
            $process = Start-Process @startParams
        }
        if ($null -eq $process) {
            $result.Message = 'No se pudo iniciar el proceso.'
            return $result
        }
        try { $null = $process.Handle } catch { }
        $finished = $false
        if ($TimeoutSeconds -gt 0) {
            $finished = $process.WaitForExit($TimeoutSeconds * 1000)
        }
        else {
            $process.WaitForExit()
            $finished = $true
        }
        if (-not $finished) {
            $result.TimedOut = $true
            $result.Message = 'Tiempo de espera agotado tras ' + $TimeoutSeconds + ' segundos.'
            try {
                $kill = Start-Process -FilePath 'taskkill.exe' -ArgumentList ('/PID ' + $process.Id + ' /T /F') -PassThru -WindowStyle Hidden -ErrorAction SilentlyContinue
                if ($null -ne $kill) { [void]$kill.WaitForExit(5000) }
            }
            catch { }
            try { if (-not $process.HasExited) { $process.Kill() } } catch { }
            try { [void]$process.WaitForExit(3000) } catch { }
        }
        try { $process.Refresh() } catch { }
        try { $result.ExitCode = [int]$process.ExitCode } catch { $result.ExitCode = -1 }
        if ($result.TimedOut) {
            $result.ExitCode = 124
        }
        if ($stdoutFile -and (Test-Path -LiteralPath $stdoutFile)) {
            $lines = @()
            try { $lines = [System.IO.File]::ReadAllLines($stdoutFile, (Get-RevivalOemEncoding)) } catch { $lines = @() }
            $clean = @()
            foreach ($line in $lines) {
                if (-not (Test-RevivalStringEmpty $line)) { $clean += [string]$line }
            }
            $result.Output = @($clean)
        }
        if ($stderrFile -and (Test-Path -LiteralPath $stderrFile)) {
            $linesErr = @()
            try { $linesErr = [System.IO.File]::ReadAllLines($stderrFile, (Get-RevivalOemEncoding)) } catch { $linesErr = @() }
            $cleanErr = @()
            foreach ($line in $linesErr) {
                if (-not (Test-RevivalStringEmpty $line)) { $cleanErr += [string]$line }
            }
            $result.ErrorOutput = @($cleanErr)
        }
        $result.Success = Test-RevivalSuccessExitCode -ExitCode ([int]$result.ExitCode) -SuccessCodes $SuccessCodes
        if ($result.Success -and ([int]$result.ExitCode -eq 3010 -or [int]$result.ExitCode -eq 1641)) {
            $result.RebootRequired = $true
        }
        if (-not $result.Success -and (Test-RevivalStringEmpty $result.Message)) {
            $result.Message = 'El proceso terminó con código ' + $result.ExitCode + '.'
        }
    }
    catch {
        $result.Message = 'Error al ejecutar el proceso: ' + $_.Exception.Message
        $result.ExitCode = -1
    }
    finally {
        foreach ($tempFile in @($stdoutFile, $stderrFile)) {
            if ($tempFile -and (Test-Path -LiteralPath $tempFile)) {
                try { [System.IO.File]::Delete($tempFile) } catch { }
            }
        }
        if ($null -ne $process) {
            try { $process.Dispose() } catch { }
        }
    }
    return $result
}

function Get-RevivalFileSha256 {
    param([Parameter(Mandatory = $true)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) {
        throw ('No existe el archivo para calcular SHA-256: ' + $Path)
    }
    $sha = $null
    $stream = $null
    try {
        $sha = New-Object System.Security.Cryptography.SHA256Managed
        $stream = [System.IO.File]::Open($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        $hash = $sha.ComputeHash($stream)
        return ([BitConverter]::ToString($hash).Replace('-', '').ToLowerInvariant())
    }
    finally {
        if ($null -ne $stream) { $stream.Close() }
        if ($null -ne $sha) { $sha.Clear() }
    }
}

function Test-RevivalSha256Hex {
    param([object]$Value)
    if ($null -eq $Value) { return $false }
    return ([string]$Value -match '^[0-9a-fA-F]{64}$')
}

function Invoke-RevivalDownload {
    <#
    .SYNOPSIS
        Descarga un archivo sólo por HTTPS, exige un SHA-256 válido y verifica
        la huella antes de dejarlo en Destination. Devuelve la ruta final.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Uri,
        [Parameter(Mandatory = $true)][string]$Destination,
        [Parameter(Mandatory = $true)][string]$Sha256
    )
    if (-not (Test-RevivalSha256Hex -Value $Sha256)) {
        throw 'Se rechaza la descarga: el SHA-256 esperado no es un hexadecimal de 64 caracteres.'
    }
    $parsedUri = $null
    if (-not [System.Uri]::TryCreate($Uri, [System.UriKind]::Absolute, [ref]$parsedUri)) {
        throw 'Se rechaza la descarga: URL inválida.'
    }
    if ($parsedUri.Scheme -ne 'https') {
        throw 'Se rechaza la descarga: sólo se permiten URL HTTPS.'
    }
    $destDir = Split-Path -Parent $Destination
    if (-not (Test-RevivalStringEmpty $destDir) -and -not (Test-Path -LiteralPath $destDir)) {
        [void][System.IO.Directory]::CreateDirectory($destDir)
    }
    $partial = $Destination + '.part'
    if (Test-Path -LiteralPath $partial) { try { [System.IO.File]::Delete($partial) } catch { } }
    $client = $null
    try {
        # TLS 1.2 por número (3072) para no fallar al compilar en .NET 2.0/3.5.
        try { [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]3072 } catch { }
        $client = New-Object System.Net.WebClient
        try { $client.Headers.Add('User-Agent', 'Win7RevivalModPack/' + (Get-RevivalModpackVersion)) } catch { }
        $client.DownloadFile($Uri, $partial)
        $actual = Get-RevivalFileSha256 -Path $partial
        $expected = ([string]$Sha256).ToLowerInvariant()
        if ($actual -ne $expected) {
            throw ('SHA-256 no coincide. Esperado: ' + $expected + '; obtenido: ' + $actual)
        }
        if (Test-Path -LiteralPath $Destination) {
            try { [System.IO.File]::Delete($Destination) } catch { }
        }
        [System.IO.File]::Move($partial, $Destination)
        return $Destination
    }
    catch {
        if (Test-Path -LiteralPath $partial) { try { [System.IO.File]::Delete($partial) } catch { } }
        throw
    }
    finally {
        if ($null -ne $client) {
            try { $client.Dispose() } catch { }
        }
    }
}

function Get-RevivalPEArchitecture {
    <#
    .SYNOPSIS
        Devuelve 'x64', 'x86', 'ARM64', 'ARM' o 'Unknown' leyendo la cabecera PE.
    #>
    param([Parameter(Mandatory = $true)][string]$Path)
    $stream = $null
    $reader = $null
    try {
        if (-not [System.IO.File]::Exists($Path)) { return 'Unknown' }
        $stream = [System.IO.File]::Open($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        if ($stream.Length -lt 64) { return 'Unknown' }
        $reader = New-Object System.IO.BinaryReader($stream)
        $mz = $reader.ReadUInt16()
        if ($mz -ne 0x5A4D) { return 'Unknown' }
        $stream.Position = 0x3C
        $peOffset = [int]$reader.ReadInt32()
        if ($peOffset -lt 64 -or ($peOffset + 6) -gt $stream.Length) { return 'Unknown' }
        $stream.Position = $peOffset
        $signature = $reader.ReadUInt32()
        if ($signature -ne 0x00004550) { return 'Unknown' }
        $machine = $reader.ReadUInt16()
        switch ($machine) {
            0x8664 { return 'x64' }
            0x014C { return 'x86' }
            0xAA64 { return 'ARM64' }
            0x01C4 { return 'ARM' }
            default { return 'Unknown' }
        }
    }
    catch {
        return 'Unknown'
    }
    finally {
        if ($null -ne $reader) { try { $reader.Close() } catch { } }
        elseif ($null -ne $stream) { try { $stream.Close() } catch { } }
    }
}

function Invoke-RevivalShellRefresh {
    <#
    .SYNOPSIS
        Notifica a Explorer que las asociaciones de archivos cambiaron.
    #>
    try {
        if (-not ('Win7Revival.NativeShell' -as [type])) {
            Add-Type -Namespace 'Win7Revival' -Name 'NativeShell' -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("shell32.dll")]
public static extern void SHChangeNotify(int eventId, int flags, System.IntPtr item1, System.IntPtr item2);
'@
        }
        [Win7Revival.NativeShell]::SHChangeNotify(0x08000000, 0x0000, [IntPtr]::Zero, [IntPtr]::Zero)
        return $true
    }
    catch {
        return $false
    }
}

function Clear-RevivalWorkingSet {
    <#
    .SYNOPSIS
        Ejecuta GC y EmptyWorkingSet únicamente sobre el proceso actual.
        No libera memoria de otros procesos ni garantiza que Windows no vuelva
        a paginar esas páginas inmediatamente.
    #>
    $result = New-Object PSObject -Property @{
        Success = $false
        BeforeMB = 0.0
        AfterMB = 0.0
        FreedMB = 0.0
        Message = ''
    }
    try {
        if (-not ('Win7Revival.NativeMemory' -as [type])) {
            Add-Type -Namespace 'Win7Revival' -Name 'NativeMemory' -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("psapi.dll", SetLastError = true)]
public static extern bool EmptyWorkingSet(System.IntPtr hProcess);
'@
        }
        $proc = [System.Diagnostics.Process]::GetCurrentProcess()
        try { $proc.Refresh() } catch { }
        $before = [double]$proc.WorkingSet64
        [GC]::Collect()
        [GC]::WaitForPendingFinalizers()
        [GC]::Collect()
        $ok = [Win7Revival.NativeMemory]::EmptyWorkingSet($proc.Handle)
        try { $proc.Refresh() } catch { }
        $after = [double]$proc.WorkingSet64
        $result.Success = [bool]$ok
        $result.BeforeMB = [Math]::Round($before / 1MB, 2)
        $result.AfterMB = [Math]::Round($after / 1MB, 2)
        $freed = [Math]::Round(($before - $after) / 1MB, 2)
        if ($freed -lt 0) { $freed = 0.0 }
        $result.FreedMB = $freed
        if (-not $ok) { $result.Message = 'EmptyWorkingSet no pudo reducir el conjunto de trabajo.' }
    }
    catch {
        $result.Message = $_.Exception.Message
    }
    return $result
}

function New-RevivalShortcut {
    <#
    .SYNOPSIS
        Crea un acceso directo .lnk con WScript.Shell. Si -RunAsAdmin está
        presente, activa el bit RunAsUser (0x2000) de la cabecera ShellLink
        para que Windows solicite elevación UAC al abrirlo.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$TargetPath,
        [string]$Arguments = '',
        [string]$WorkingDirectory = '',
        [string]$Description = '',
        [string]$IconLocation = '',
        [switch]$RunAsAdmin
    )
    $shell = $null
    $shortcut = $null
    try {
        $parent = Split-Path -Parent $Path
        if (-not (Test-RevivalStringEmpty $parent) -and -not (Test-Path -LiteralPath $parent)) {
            [void][System.IO.Directory]::CreateDirectory($parent)
        }
        $shell = New-Object -ComObject WScript.Shell
        $shortcut = $shell.CreateShortcut($Path)
        $shortcut.TargetPath = $TargetPath
        if (-not (Test-RevivalStringEmpty $Arguments)) { $shortcut.Arguments = $Arguments }
        if (-not (Test-RevivalStringEmpty $WorkingDirectory)) { $shortcut.WorkingDirectory = $WorkingDirectory }
        if (-not (Test-RevivalStringEmpty $Description)) { $shortcut.Description = $Description }
        if (-not (Test-RevivalStringEmpty $IconLocation)) { $shortcut.IconLocation = $IconLocation }
        $shortcut.WindowStyle = 1
        $shortcut.Save()
        if ($RunAsAdmin) {
            try {
                $bytes = [System.IO.File]::ReadAllBytes($Path)
                if ($bytes.Length -ge 0x4C) {
                    $headerSize = [BitConverter]::ToUInt32($bytes, 0)
                    if ($headerSize -eq 0x4C) {
                        $flags = [BitConverter]::ToUInt32($bytes, 20)
                        $flags = $flags -bor 0x00002000
                        $flagBytes = [BitConverter]::GetBytes([uint32]$flags)
                        for ($i = 0; $i -lt 4; $i++) { $bytes[20 + $i] = $flagBytes[$i] }
                        [System.IO.File]::WriteAllBytes($Path, $bytes)
                    }
                }
            }
            catch { }
        }
        return (Test-Path -LiteralPath $Path)
    }
    catch {
        return $false
    }
    finally {
        if ($null -ne $shortcut) { try { [void][System.Runtime.InteropServices.Marshal]::FinalReleaseComObject($shortcut) } catch { } }
        if ($null -ne $shell) { try { [void][System.Runtime.InteropServices.Marshal]::FinalReleaseComObject($shell) } catch { } }
    }
}

function Get-RevivalShortcutRunAsAdminFlag {
    param([Parameter(Mandatory = $true)][string]$Path)
    try {
        $bytes = [System.IO.File]::ReadAllBytes($Path)
        if ($bytes.Length -lt 0x4C) { return $false }
        $flags = [BitConverter]::ToUInt32($bytes, 20)
        return (($flags -band 0x00002000) -ne 0)
    }
    catch {
        return $false
    }
}
