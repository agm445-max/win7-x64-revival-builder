#requires -Version 2.0
<#
.SYNOPSIS
    Orquestador del ModPack Win7 x64 Revival.
.DESCRIPTION
    Secuencia exacta:
      (a) AdaptiveMemory.ps1
      (b) FirewallHardening.ps1                 [se omite con -SkipNetwork]
      (c) Install-ModernEcosystem.ps1            [se omite con -SkipModern]
      (d) Install-DriversSDIO.ps1 (copia base; ofrece abrir SDIO para escanear)
      (e) acceso directo "Centro Win7 Revival.lnk" y apertura opcional del panel
      (f) asociación de .vbs/.vbe/.js/.jse/.wsf/.wsh a Notepad.exe por usuario
    Las etapas hijas se ejecutan con Windows PowerShell en procesos separados;
    los errores de una etapa se registran y no impiden continuar con las demás.
    No reinicia el equipo.
    Códigos de salida: 0 todo correcto (puede haber avisos/omisiones opcionales);
    1 al menos una etapa o paso falló; 2 requiere Administrador; 3 plataforma
    distinta de Windows 7 SP1 x64; 4 error fatal de inicialización/inesperado.
    -DryRun simula las etapas sin cambiar el sistema, pero sigue exigiendo
    Administrador (el lanzador .bat eleva UAC). Para simular en un equipo no
    objetivo se permite la plataforma distinta sólo con -DryRun.
#>
[CmdletBinding()]
param(
    [switch]$Quiet,
    [switch]$DryRun,
    [switch]$SkipNetwork,
    [switch]$SkipModern,
    [switch]$NoGui
)

$ErrorActionPreference = 'Stop'
$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $scriptDir 'lib\Revival.Common.ps1')
. (Join-Path $scriptDir 'lib\Revival.ModernApps.ps1')

$script:Stages = @()
$script:HadFailure = $false
$script:HadIncomplete = $false
$script:ApplyQuiet = [bool]$Quiet
$script:ApplyDryRun = [bool]$DryRun
$script:ApplyNoGui = [bool]$NoGui
$script:ApplyRoot = $scriptDir
$script:PowerShellExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'

function Add-ApplyStage {
    param(
        [string]$Name,
        [string]$State,
        [int]$ExitCode = 0,
        [double]$Seconds = 0,
        [string]$Detail = ''
    )
    $script:Stages += (New-Object PSObject -Property @{
        Name = $Name
        State = $State
        ExitCode = $ExitCode
        Seconds = $Seconds
        Detail = $Detail
    })
    $level = 'INFO'
    if ($State -eq 'OK') { $level = 'OK' }
    elseif ($State -eq 'FALLO') { $level = 'ERROR' }
    elseif ($State -eq 'OMITIDO' -or $State -eq 'ADVERTENCIA') { $level = 'WARN' }
    Write-RevivalLog -Message ('[' + $State + '] ' + $Name + ' (' + $Seconds + ' s; código ' + $ExitCode + '): ' + $Detail) -Level $level -Quiet:$script:ApplyQuiet
}

function Write-ChildOutputToLog {
    param([object]$Result, [string]$Prefix)
    if ($null -eq $Result) { return }
    foreach ($line in @($Result.Output)) {
        if (-not (Test-RevivalStringEmpty $line)) { Write-RevivalLog -Message ('  ' + $Prefix + ' ' + [string]$line) -Level 'DEBUG' -Quiet:$script:ApplyQuiet }
    }
    foreach ($line in @($Result.ErrorOutput)) {
        if (-not (Test-RevivalStringEmpty $line)) { Write-RevivalLog -Message ('  ' + $Prefix + ' [stderr] ' + [string]$line) -Level 'WARN' -Quiet:$script:ApplyQuiet }
    }
}

function Invoke-ApplyStage {
    param(
        [string]$Name,
        [string]$ScriptName,
        [string[]]$ScriptArguments = @(),
        [int]$TimeoutSeconds = 1800
    )
    $scriptPath = Join-Path $script:ApplyRoot $ScriptName
    Write-RevivalLog -Message ('--- Etapa: ' + $Name + ' (' + $ScriptName + ') ---') -Level 'STEP' -Quiet:$script:ApplyQuiet
    $stopwatch = New-Object System.Diagnostics.Stopwatch
    $stopwatch.Start()
    if (-not (Test-Path -LiteralPath $scriptPath)) {
        $stopwatch.Stop()
        $secs = [Math]::Round($stopwatch.Elapsed.TotalSeconds, 1)
        Add-ApplyStage -Name $Name -State 'FALLO' -ExitCode 127 -Seconds $secs -Detail ('No se encontró el script ' + $scriptPath)
        $script:HadFailure = $true
        return
    }
    $argLine = '-NoProfile -ExecutionPolicy Bypass -File "' + $scriptPath + '"'
    foreach ($argValue in @($ScriptArguments)) {
        if (-not (Test-RevivalStringEmpty $argValue)) { $argLine = $argLine + ' ' + [string]$argValue }
    }
    $result = Invoke-RevivalProcess -FilePath $script:PowerShellExe -Arguments $argLine -TimeoutSeconds $TimeoutSeconds
    $stopwatch.Stop()
    $secs = [Math]::Round($stopwatch.Elapsed.TotalSeconds, 1)
    Write-ChildOutputToLog -Result $result -Prefix ('[' + $ScriptName + ']')
    $exitCode = [int]$result.ExitCode
    $state = 'FALLO'
    $detail = ''
    if ($result.TimedOut) {
        $state = 'FALLO'
        $detail = ('Tiempo de espera agotado tras ' + $TimeoutSeconds + ' s; se intentó cerrar el proceso hijo. Revise el log de la etapa.')
    }
    elseif ($exitCode -eq 0) {
        if ($script:ApplyDryRun) { $state = 'SIMULADO' } else { $state = 'OK' }
        $detail = 'Etapa finalizada correctamente. Los detalles están en el log específico de la etapa.'
    }
    elseif ($ScriptName -eq 'Install-DriversSDIO.ps1' -and $exitCode -eq 10) {
        $state = 'OMITIDO'
        $detail = 'Payload SDIO x64 no incluido o sin ejecutable válido; se continúa. Copie SDIO x64, índices y DriverPacks offline en payloads\SDIO si desea usar el escaneo de controladores.'
        if (-not $script:ApplyDryRun) { $script:HadIncomplete = $true }
    }
    elseif ($exitCode -eq 5) {
        $state = 'INCOMPLETO'
        $script:HadIncomplete = $true
        $detail = 'La etapa terminó con código 5: faltan componentes esperados. El ModPack continúa, pero el resultado global es INCOMPLETO.'
    }
    elseif ($exitCode -eq 2) {
        $detail = 'La etapa indicó que faltan permisos de Administrador (código 2).'
    }
    elseif ($exitCode -eq 3) {
        $detail = 'La etapa indicó una plataforma distinta de Windows 7 SP1 x64 (código 3).'
    }
    else {
        $detail = ('La etapa terminó con código ' + $exitCode + '. Revise el log específico de la etapa en la carpeta de logs.')
    }
    Add-ApplyStage -Name $Name -State $state -ExitCode $exitCode -Seconds $secs -Detail $detail
    if ($state -eq 'FALLO') { $script:HadFailure = $true }
}

function Get-HkcuValue {
    param([string]$SubKey, [string]$ValueName)
    $key = $null
    try {
        $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($SubKey, $false)
        if ($null -ne $key) {
            $v = $key.GetValue($ValueName)
            if ($null -ne $v) { return [string]$v }
        }
    }
    catch { }
    finally { if ($null -ne $key) { $key.Close() } }
    return ''
}

function Set-ApplyFileAssociations {
    param([switch]$Simulate)
    $extensions = @('.vbs', '.vbe', '.js', '.jse', '.wsf', '.wsh')
    $progId = 'Win7Revival.ScriptText'
    $mechanism = 'Se crea el ProgID por usuario HKCU\Software\Classes\Win7Revival.ScriptText con comando de apertura Notepad.exe "%1", se establece como valor predeterminado de HKCU\Software\Classes\<ext> y como ProgId de HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\FileExts\<ext>\UserChoice en el perfil actual. No se modifica HKLM ni se desinstala Windows Script Host. Limitaciones: afecta sólo al doble clic del usuario actual; wscript/cscript y otros hosts pueden seguir ejecutando scripts explícitamente; algunas apps o actualizaciones pueden reasociar extensiones; en Windows 8+ UserChoice está protegido por hash y Explorer podría ignorar el cambio (el objetivo es Windows 7 SP1). Es una medida de comodidad/endurecimiento parcial, no una frontera de seguridad absoluta.'
    if ($Simulate) {
        Write-RevivalLog -Message ('[DryRun] Asociaciones de archivos: se respaldarían los valores actuales de ' + ($extensions -join ', ') + ' y se aplicarían a Notepad.exe mediante ' + $progId + '. No se escribió en el registro.') -Level 'INFO' -Quiet:$script:ApplyQuiet
        return (New-Object PSObject -Property @{ State = 'SIMULADO'; Detail = ('Se simularía: ' + $mechanism) })
    }
    $notepad = Join-Path $env:SystemRoot 'System32\notepad.exe'
    if (-not (Test-Path -LiteralPath $notepad)) {
        return (New-Object PSObject -Property @{ State = 'FALLO'; Detail = 'No se encontró notepad.exe; no se cambiaron las asociaciones.' })
    }
    # 1. Respaldo legible antes de tocar nada.
    $backupDir = Join-Path (Get-RevivalToolsRoot) 'Backup'
    $backupPath = Join-Path $backupDir ('asociaciones_archivos_' + (Get-Date -Format 'yyyyMMdd_HHmmss') + '.txt')
    try {
        if (-not (Test-Path -LiteralPath $backupDir)) { [void][System.IO.Directory]::CreateDirectory($backupDir) }
        $backupLines = @()
        $backupLines += 'Respaldo de asociaciones de archivos del usuario - Win7 Revival ModPack'
        $backupLines += 'Fecha: ' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
        $backupLines += 'Formato: EXTENSION | valor anterior HKCU\Software\Classes\<ext> | ProgId anterior UserChoice'
        foreach ($ext in $extensions) {
            $oldClass = Get-HkcuValue -SubKey ('Software\Classes\' + $ext) -ValueName ''
            $oldChoice = Get-HkcuValue -SubKey ('Software\Microsoft\Windows\CurrentVersion\Explorer\FileExts\' + $ext + '\UserChoice') -ValueName 'ProgId'
            $backupLines += ($ext + ' | ' + $oldClass + ' | ' + $oldChoice)
        }
        [System.IO.File]::WriteAllText($backupPath, (($backupLines -join "`r`n") + "`r`n"), [System.Text.Encoding]::UTF8)
        Write-RevivalLog -Message ('Respaldo de asociaciones guardado en ' + $backupPath) -Level 'INFO' -Quiet:$script:ApplyQuiet
    }
    catch {
        return (New-Object PSObject -Property @{ State = 'FALLO'; Detail = ('No se modificaron las asociaciones porque no se pudo escribir el respaldo en ' + $backupPath + ': ' + $_.Exception.Message) })
    }

    # 2. ProgID por usuario con Notepad como visor de texto (no ejecuta el script).
    try {
        $base = 'Software\Classes\' + $progId
        $k = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($base)
        $k.SetValue('', 'Script de Windows (abrir como texto)', [Microsoft.Win32.RegistryValueKind]::String)
        $k.Close()
        $k = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($base + '\DefaultIcon')
        $k.SetValue('', ($notepad + ',0'), [Microsoft.Win32.RegistryValueKind]::String)
        $k.Close()
        $k = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($base + '\shell\open\command')
        $k.SetValue('', ('"' + $notepad + '" "%1"'), [Microsoft.Win32.RegistryValueKind]::String)
        $k.Close()
    }
    catch {
        return (New-Object PSObject -Property @{ State = 'FALLO'; Detail = ('No se pudo crear el ProgID ' + $progId + ': ' + $_.Exception.Message + '. No se cambiaron extensiones.') })
    }

    # 3. Aplicar y verificar cada extensión.
    $verified = 0
    $failedExts = @()
    foreach ($ext in $extensions) {
        try {
            $k = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey('Software\Classes\' + $ext)
            $k.SetValue('', $progId, [Microsoft.Win32.RegistryValueKind]::String)
            $k.Close()
            try {
                $owp = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey('Software\Classes\' + $ext + '\OpenWithProgids')
                $owp.SetValue($progId, [byte[]]@(), [Microsoft.Win32.RegistryValueKind]::None)
                $owp.Close()
            }
            catch { }
            $uc = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey('Software\Microsoft\Windows\CurrentVersion\Explorer\FileExts\' + $ext + '\UserChoice')
            $uc.SetValue('ProgId', $progId, [Microsoft.Win32.RegistryValueKind]::String)
            try { $uc.DeleteValue('Hash', $false) } catch { }
            $uc.Close()
            $afterClass = Get-HkcuValue -SubKey ('Software\Classes\' + $ext) -ValueName ''
            $afterChoice = Get-HkcuValue -SubKey ('Software\Microsoft\Windows\CurrentVersion\Explorer\FileExts\' + $ext + '\UserChoice') -ValueName 'ProgId'
            if ($afterClass -eq $progId -and $afterChoice -eq $progId) { $verified++ }
            else { $failedExts += ($ext + ' (Classes="' + $afterClass + '", UserChoice="' + $afterChoice + '")') }
        }
        catch {
            $failedExts += ($ext + ' (' + $_.Exception.Message + ')')
        }
    }
    $refreshOk = Invoke-RevivalShellRefresh
    if ($verified -eq $extensions.Length) {
        return (New-Object PSObject -Property @{ State = 'OK'; Detail = ('Asociaciones verificadas para ' + $verified + ' de ' + $extensions.Length + ' extensiones (' + ($extensions -join ', ') + '): doble clic abre Notepad.exe en el perfil actual. Respaldo: ' + $backupPath + '. ' + $mechanism) })
    }
    return (New-Object PSObject -Property @{ State = 'FALLO'; Detail = ('Sólo ' + $verified + ' de ' + $extensions.Length + ' asociaciones quedaron verificadas. Fallos: ' + ($failedExts -join '; ') + '. Respaldo: ' + $backupPath + '. ' + $mechanism) })
}

# ======================================================================
# Inicialización
# ======================================================================
$totalWatch = New-Object System.Diagnostics.Stopwatch
$totalWatch.Start()
$logFile = Initialize-RevivalLog -Name 'Apply-ModPack'
$platform = Get-RevivalPlatformInfo
$isAdmin = Test-RevivalAdministrator
$version = Get-RevivalModpackVersion
Write-RevivalLog -Message '============================================================' -Level 'STEP' -Quiet:$Quiet
Write-RevivalLog -Message ('Apply-ModPack - Win7 x64 Revival Builder v' + $version) -Level 'STEP' -Quiet:$Quiet
Write-RevivalLog -Message ('Inicio: ' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + ' | Raíz: ' + $script:ApplyRoot) -Quiet:$Quiet
Write-RevivalLog -Message ('Plataforma: ' + $platform.Summary) -Quiet:$Quiet
if ($logFile) { Write-RevivalLog -Message ('Log principal: ' + $logFile) -Level 'DEBUG' -Quiet:$Quiet }

if (-not $isAdmin) {
    Write-RevivalLog -Message 'Se requieren permisos de Administrador para ejecutar Apply-ModPack.ps1. Use Instalar_Win7_Revival_Mod.bat (solicita UAC) o abra PowerShell como Administrador. No se realizó ningún cambio.' -Level 'ERROR' -Quiet:$Quiet
    exit 2
}
if (-not $DryRun -and -not $platform.IsWin7Sp1X64) {
    Write-RevivalLog -Message ('Este ModPack está destinado a Windows 7 SP1 x64. Plataforma detectada: ' + $platform.Summary + '. No se realizó ningún cambio.') -Level 'ERROR' -Quiet:$Quiet
    exit 3
}
if ($DryRun) {
    Write-RevivalLog -Message 'MODO SIMULACIÓN (-DryRun): las etapas se ejecutarán con -DryRun y no deben modificar el sistema. El acceso directo y las asociaciones de archivos sólo se simulan. No se abrirá el panel.' -Level 'WARN' -Quiet:$Quiet
    if (-not $platform.IsWin7Sp1X64) { Write-RevivalLog -Message 'La plataforma actual no es Windows 7 SP1 x64; la simulación continúa sólo con fines de prueba.' -Level 'WARN' -Quiet:$Quiet }
}
if ($SkipNetwork) { Write-RevivalLog -Message 'Opción -SkipNetwork: se omite FirewallHardening.ps1.' -Level 'WARN' -Quiet:$Quiet }
if ($SkipModern) { Write-RevivalLog -Message 'Opción -SkipModern: se omite Install-ModernEcosystem.ps1.' -Level 'WARN' -Quiet:$Quiet }
if ($NoGui) { Write-RevivalLog -Message 'Opción -NoGui: no se abrirá el Centro Win7 Revival al finalizar (el acceso directo sí se crea en ejecución real).' -Quiet:$Quiet }

try {
    # Configuración: si falta o es inválida se usan los defaults documentados.
    $configPath = Join-Path $script:ApplyRoot 'config\build.config.json'
    if (-not (Test-Path -LiteralPath $configPath)) {
        Write-RevivalLog -Message ('No existe config\build.config.json; se usarán los valores por defecto documentados (Quad9, Supermium, Simplewall activado, One-Core-API desactivado, LibreOffice desactivado, WMF activado).') -Level 'WARN' -Quiet:$Quiet
    }
    else {
        try {
            $null = Read-RevivalJson -Path $configPath
            Write-RevivalLog -Message ('Configuración leída de ' + $configPath + '.') -Quiet:$Quiet
        }
        catch {
            Write-RevivalLog -Message ('config\build.config.json no se pudo leer (' + $_.Exception.Message + '); se usarán los valores por defecto documentados.') -Level 'WARN' -Quiet:$Quiet
        }
    }
    $settings = Get-RevivalSettings
    Write-RevivalLog -Message ('Ajustes del ModPack: dnsProvider=' + [string]$settings['dnsProvider'] + '; defaultBrowser=' + [string]$settings['defaultBrowser'] + '; enableSimplewall=' + [string]$settings['enableSimplewall'] + '; enableZeroPatchOption=' + [string]$settings['enableZeroPatchOption'] + '; enableExperimentalOneCoreApi=' + [string]$settings['enableExperimentalOneCoreApi'] + '; includeLibreOffice=' + [string]$settings['includeLibreOffice'] + '; installWmf51=' + [string]$settings['installWmf51'] + '.') -Quiet:$Quiet
    if (-not (Test-Path -LiteralPath (Join-Path $script:ApplyRoot 'config\compatible_apps.json'))) {
        Write-RevivalLog -Message 'No existe config\compatible_apps.json; la tienda y la instalación de ecosistema moderno no tendrán catálogo. El resto de etapas continúa.' -Level 'WARN' -Quiet:$Quiet
    }

    # ------------------------------------------------------------------
    # (a) AdaptiveMemory
    # ------------------------------------------------------------------
    $adaptiveArgs = @()
    if ($DryRun) { $adaptiveArgs += '-DryRun' }
    $adaptiveArgs += '-Quiet'
    Invoke-ApplyStage -Name 'A. Memoria y almacenamiento adaptativos' -ScriptName 'AdaptiveMemory.ps1' -ScriptArguments $adaptiveArgs -TimeoutSeconds 900

    # ------------------------------------------------------------------
    # (b) FirewallHardening
    # ------------------------------------------------------------------
    if ($SkipNetwork) {
        Add-ApplyStage -Name 'B. Hardening de red y sistema' -State 'OMITIDO' -ExitCode 0 -Seconds 0 -Detail 'Omitido por -SkipNetwork.'
    }
    else {
        $firewallArgs = @()
        if ($DryRun) { $firewallArgs += '-DryRun' }
        $firewallArgs += '-Quiet'
        Invoke-ApplyStage -Name 'B. Hardening de red y sistema' -ScriptName 'FirewallHardening.ps1' -ScriptArguments $firewallArgs -TimeoutSeconds 1200
    }

    # ------------------------------------------------------------------
    # (c) Install-ModernEcosystem
    # ------------------------------------------------------------------
    if ($SkipModern) {
        Add-ApplyStage -Name 'C. Ecosistema moderno (4 niveles)' -State 'OMITIDO' -ExitCode 0 -Seconds 0 -Detail 'Omitido por -SkipModern.'
    }
    else {
        $modernArgs = @()
        if ($DryRun) { $modernArgs += '-DryRun' }
        if ($Quiet) { $modernArgs += '-Quiet' }
        Invoke-ApplyStage -Name 'C. Ecosistema moderno (4 niveles)' -ScriptName 'Install-ModernEcosystem.ps1' -ScriptArguments $modernArgs -TimeoutSeconds 10800
    }

    # ------------------------------------------------------------------
    # (d) Install-DriversSDIO (copia base; ofrecer escaneo)
    # ------------------------------------------------------------------
    $sdioArgs = @()
    if ($DryRun) { $sdioArgs += '-DryRun' }
    $sdioArgs += '-Quiet'
    $sdioArgs += '-NoPrompt'
    Invoke-ApplyStage -Name 'D. Preparación de SDIO y DriverPacks' -ScriptName 'Install-DriversSDIO.ps1' -ScriptArguments $sdioArgs -TimeoutSeconds 2400
    $sdioRecord = $null
    if ($script:Stages.Length -gt 0) { $sdioRecord = $script:Stages[$script:Stages.Length - 1] }
    if ($null -ne $sdioRecord -and $sdioRecord.State -eq 'OK') {
        if ($DryRun) {
            if ($sdioRecord.Detail -notmatch 'Se ofrecería') { $sdioRecord.Detail = $sdioRecord.Detail + ' En ejecución interactiva se ofrecería abrir SDIO para escanear GPU/Audio/Chipset/Wi-Fi/Chromebook; en -DryRun no se ofreció ni se abrió.' }
            Write-RevivalLog -Message 'SDIO preparado (simulado). En ejecución real se ofrecería abrirlo para escanear; con -DryRun no se abre.' -Quiet:$Quiet
        }
        elseif ($Quiet) {
            Write-RevivalLog -Message 'SDIO preparado sin abrir (modo -Quiet). El Centro Win7 Revival permite abrirlo después.' -Quiet:$Quiet
        }
        else {
            $openSdio = $false
            try {
                $answer = Read-Host 'SDIO ya está copiado en C:\RevivalTools\SDIO. ¿Desea abrirlo ahora para escanear GPU/Audio/Chipset/Wi-Fi/Chromebook? (S/N)'
                if ($null -ne $answer -and ([string]$answer).Trim() -match '(?i)^s') { $openSdio = $true }
            }
            catch {
                Write-RevivalLog -Message 'No se pudo pedir confirmación para abrir SDIO; queda preparado sin abrir.' -Level 'WARN' -Quiet:$Quiet
            }
            if ($openSdio) {
                $launchArgLine = '-NoProfile -ExecutionPolicy Bypass -File "' + (Join-Path $script:ApplyRoot 'Install-DriversSDIO.ps1') + '" -Launch -Quiet -NoPrompt'
                $launchRes = Invoke-RevivalProcess -FilePath $script:PowerShellExe -Arguments $launchArgLine -TimeoutSeconds 180
                Write-ChildOutputToLog -Result $launchRes -Prefix '[SDIO -Launch]'
                if ($launchRes.Success) {
                    $sdioRecord.Detail = $sdioRecord.Detail + ' SDIO se abrió para escaneo de controladores.'
                    Write-RevivalLog -Message 'SDIO abierto. Seleccione el escaneo de GPU/Audio/Chipset/Wi-Fi/Chromebook; los índices y DriverPacks offline están en C:\RevivalTools\SDIO.' -Level 'OK' -Quiet:$Quiet
                }
                else {
                    $sdioRecord.Detail = $sdioRecord.Detail + ' No se pudo abrir SDIO (código ' + $launchRes.ExitCode + '); la copia base sí se preparó.'
                    Write-RevivalLog -Message ('No se pudo abrir SDIO (código ' + $launchRes.ExitCode + '). La copia base permanece en C:\RevivalTools\SDIO.') -Level 'WARN' -Quiet:$Quiet
                }
            }
            else {
                Write-RevivalLog -Message 'No se abrió SDIO; queda preparado en C:\RevivalTools\SDIO para usarlo desde el Centro Win7 Revival.' -Quiet:$Quiet
            }
        }
    }

    # ------------------------------------------------------------------
    # (e) Acceso directo en el Escritorio y apertura opcional del panel
    # ------------------------------------------------------------------
    $shortcutName = 'Centro Win7 Revival.lnk'
    $desktop = ''
    try { $desktop = [Environment]::GetFolderPath('Desktop') } catch { $desktop = '' }
    if (Test-RevivalStringEmpty $desktop) {
        if (-not (Test-RevivalStringEmpty $env:USERPROFILE)) { $desktop = Join-Path $env:USERPROFILE 'Desktop' }
    }
    $shortcutPath = ''
    if (-not (Test-RevivalStringEmpty $desktop)) { $shortcutPath = Join-Path $desktop $shortcutName }
    $toolkitPath = Join-Path $script:ApplyRoot 'Win7RevivalToolkit.ps1'
    $panelArgs = '-NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "' + $toolkitPath + '"'
    if ($DryRun) {
        $shortcutDetail = 'Se crearía "' + $shortcutPath + '" apuntando a Windows PowerShell con -STA y Win7RevivalToolkit.ps1, marcado para solicitar elevación UAC (RunAsUser). '
        if ($NoGui -or $Quiet) { $shortcutDetail += 'No se abriría el panel por -NoGui/-Quiet.' } else { $shortcutDetail += 'Después se abriría el panel (no se hace en -DryRun).' }
        Add-ApplyStage -Name 'E. Acceso directo Centro Win7 Revival' -State 'SIMULADO' -ExitCode 0 -Seconds 0 -Detail $shortcutDetail
        Write-RevivalLog -Message ('[DryRun] Acceso directo que se crearía: ' + $shortcutPath) -Quiet:$Quiet
    }
    elseif (Test-RevivalStringEmpty $shortcutPath) {
        Add-ApplyStage -Name 'E. Acceso directo Centro Win7 Revival' -State 'FALLO' -ExitCode 1 -Seconds 0 -Detail 'No se pudo determinar la carpeta Escritorio del usuario; no se creó el acceso directo.'
        $script:HadFailure = $true
    }
    else {
        $swShortcut = New-Object System.Diagnostics.Stopwatch
        $swShortcut.Start()
        $created = New-RevivalShortcut -Path $shortcutPath -TargetPath $script:PowerShellExe -Arguments $panelArgs -WorkingDirectory $script:ApplyRoot -Description 'Centro Win7 Revival - herramientas del ModPack' -IconLocation ($script:PowerShellExe + ',0') -RunAsAdmin
        $swShortcut.Stop()
        $flagOk = $false
        if ($created) { $flagOk = Get-RevivalShortcutRunAsAdminFlag -Path $shortcutPath }
        if ($created) {
            $shortcutDetail = 'Acceso directo creado en ' + $shortcutPath + '. '
            if ($flagOk) { $shortcutDetail += 'Marca RunAsUser (UAC) verificada en la cabecera .lnk.' } else { $shortcutDetail += 'ADVERTENCIA: no se pudo confirmar la marca RunAsUser; el acceso directo funciona pero podría no pedir elevación automáticamente.' }
            Add-ApplyStage -Name 'E. Acceso directo Centro Win7 Revival' -State 'OK' -ExitCode 0 -Seconds ([Math]::Round($swShortcut.Elapsed.TotalSeconds, 1)) -Detail $shortcutDetail
            Write-RevivalLog -Message $shortcutDetail -Level 'OK' -Quiet:$Quiet
            if (-not $NoGui -and -not $Quiet) {
                try {
                    Start-Process -FilePath $script:PowerShellExe -ArgumentList $panelArgs -WorkingDirectory $script:ApplyRoot -ErrorAction Stop | Out-Null
                    Write-RevivalLog -Message 'Centro Win7 Revival abierto en una ventana independiente. La etapa F continúa en este proceso.' -Level 'OK' -Quiet:$Quiet
                }
                catch {
                    Write-RevivalLog -Message ('No se pudo abrir automáticamente el panel: ' + $_.Exception.Message + '. Puede abrirlo con el acceso directo del Escritorio o ejecutar Win7RevivalToolkit.ps1 -STA.') -Level 'WARN' -Quiet:$Quiet
                }
            }
        }
        else {
            Add-ApplyStage -Name 'E. Acceso directo Centro Win7 Revival' -State 'FALLO' -ExitCode 1 -Seconds ([Math]::Round($swShortcut.Elapsed.TotalSeconds, 1)) -Detail ('No se pudo crear el acceso directo en ' + $shortcutPath + '.')
            $script:HadFailure = $true
        }
    }

    # ------------------------------------------------------------------
    # (f) Asociaciones de scripts a Notepad.exe por usuario
    # ------------------------------------------------------------------
    $assocResult = $null
    try {
        $assocResult = Set-ApplyFileAssociations -Simulate:$DryRun
    }
    catch {
        $assocResult = New-Object PSObject -Property @{ State = 'FALLO'; Detail = ('Error no controlado al ajustar asociaciones: ' + $_.Exception.Message) }
    }
    if ($null -eq $assocResult) { $assocResult = New-Object PSObject -Property @{ State = 'FALLO'; Detail = 'Sin resultado de asociaciones.' } }
    Add-ApplyStage -Name 'F. Asociaciones .vbs/.vbe/.js/.jse/.wsf/.wsh -> Notepad' -State ([string]$assocResult.State) -ExitCode $(if ($assocResult.State -eq 'FALLO') { 1 } else { 0 }) -Seconds 0 -Detail ([string]$assocResult.Detail)
    if ($assocResult.State -eq 'FALLO') { $script:HadFailure = $true }

    # ------------------------------------------------------------------
    # Resumen final
    # ------------------------------------------------------------------
    $totalWatch.Stop()
    $totalSeconds = [Math]::Round($totalWatch.Elapsed.TotalSeconds, 1)
    Write-RevivalLog -Message ('========== Resumen Apply-ModPack' + $(if ($DryRun) { ' (SIMULADO)' } else { '' }) + ' ==========') -Level 'STEP' -Quiet:$Quiet
    foreach ($stage in $script:Stages) {
        Write-RevivalLog -Message ('  [' + $stage.State + '] ' + $stage.Name + ' | ' + $stage.Seconds + ' s | código ' + $stage.ExitCode + ' | ' + $stage.Detail) -Level $(if ($stage.State -eq 'FALLO') { 'ERROR' } elseif ($stage.State -eq 'OK' -or $stage.State -eq 'SIMULADO') { 'INFO' } else { 'WARN' }) -Quiet:$Quiet
    }
    $pending = $false
    try { $pending = Test-RevivalRebootPending } catch { $pending = $false }
    $summaryText = 'Fin: ' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + ' | Duración total: ' + $totalSeconds + ' s | Fallos=' + $script:HadFailure + ' | Incompleto=' + $script:HadIncomplete + ' | Reinicio pendiente detectado=' + $pending + ' | No se reinició el equipo.'
    Write-RevivalLog -Message $summaryText -Level 'STEP' -Quiet:$Quiet
    if ($pending) {
        Write-RevivalLog -Message 'Hay un reinicio pendiente (p. ej. .NET 4.8, WMF 5.1 o drivers). Reinicie manualmente cuando termine de usar el equipo; el ModPack no reinicia automáticamente.' -Level 'WARN' -Quiet:$Quiet
    }
    if ($logFile) { Write-RevivalLog -Message ('Log principal: ' + $logFile) -Level 'INFO' -Quiet:$Quiet }
    $logDir = Get-RevivalLogDirectory
    if (-not (Test-RevivalStringEmpty $logDir)) { Write-RevivalLog -Message ('Carpeta de logs (incluye logs de cada etapa): ' + $logDir) -Level 'INFO' -Quiet:$Quiet }
    if ($script:HadFailure) { exit 1 }
    if (-not $DryRun -and $script:HadIncomplete) {
        Write-RevivalLog -Message 'RESULTADO INCOMPLETO (código 5): el ModPack terminó sin algunos componentes esperados. Revise las etapas OMITIDO/INCOMPLETO y aporte los payloads que faltan.' -Level 'WARN' -Quiet:$Quiet
        exit 5
    }
    exit 0
}
catch {
    try { $totalWatch.Stop() } catch { }
    Write-RevivalLog -Message ('Apply-ModPack: error fatal no controlado: ' + $_.Exception.Message) -Level 'ERROR' -Quiet:$Quiet
    if ($logFile) { Write-RevivalLog -Message ('Log principal: ' + $logFile) -Level 'ERROR' -Quiet:$Quiet }
    exit 4
}
