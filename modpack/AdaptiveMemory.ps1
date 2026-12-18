#requires -Version 2.0
<#
.SYNOPSIS
    Ajuste adaptativo de memoria, almacenamiento y energía para Windows 7 SP1 x64.
.DESCRIPTION
    - Desactiva hibernación con powercfg -h off.
    - Calcula y aplica pagefile según RAM, tamaño del disco del sistema y espacio libre.
    - En SSD/eMMC/NVMe desactiva SysMain, la desfragmentación programada y confirma TRIM.
      En HDD no realiza esos ajustes. Si el tipo es Unknown, lo explica y no los aplica.
    - Con batería activa el plan Equilibrado; sin batería, Alto rendimiento.
    Todas las medidas son tolerantes a fallos: registran advertencias sin romper el proceso.
    Con -DryRun no ejecuta comandos que modifiquen el sistema ni escribe en WMI/registro.
#>
[CmdletBinding()]
param(
    [switch]$DryRun,
    [switch]$Quiet
)

$ErrorActionPreference = 'Stop'
$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $scriptDir 'lib\Revival.Common.ps1')
. (Join-Path $scriptDir 'lib\Revival.Hardware.ps1')

$script:Measures = @()

function Add-Measure {
    param([string]$Area, [string]$Status, [string]$Detail)
    $script:Measures += (New-Object PSObject -Property @{ Area = $Area; Status = $Status; Detail = $Detail })
    $level = 'INFO'
    switch ($Status) {
        'APLICADO' { $level = 'OK' }
        'VERIFICADO' { $level = 'OK' }
        'SIMULADO' { $level = 'INFO' }
        'OMITIDO' { $level = 'WARN' }
        'ADVERTENCIA' { $level = 'WARN' }
    }
    Write-RevivalLog -Message ('[' + $Status + '] ' + $Area + ': ' + $Detail) -Level $level -Quiet:$Quiet
}

function Get-SystemTool {
    param([string]$Name)
    $candidate = Join-Path $env:SystemRoot ('System32\' + $Name)
    if (Test-Path -LiteralPath $candidate) { return $candidate }
    $cmd = Get-Command $Name -ErrorAction SilentlyContinue
    if ($null -ne $cmd) { return [string]$cmd.Definition }
    return ''
}

function Get-HibernationDisabledState {
    $key = $null
    try {
        $key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey('SYSTEM\CurrentControlSet\Control\Power', $false)
        if ($null -ne $key) {
            $value = $key.GetValue('HibernateEnabled')
            if ($null -ne $value) { return ([int]$value -eq 0) }
        }
    }
    catch { }
    finally {
        if ($null -ne $key) { $key.Close() }
    }
    return $null
}

function Get-RegistryStartValue {
    param([string]$ServiceName)
    $key = $null
    try {
        $key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey(('SYSTEM\CurrentControlSet\Services\' + $ServiceName), $false)
        if ($null -ne $key) {
            $value = $key.GetValue('Start')
            if ($null -ne $value) { return [int]$value }
        }
    }
    catch { }
    finally {
        if ($null -ne $key) { $key.Close() }
    }
    return $null
}

function Get-TrimState {
    param([string]$FsutilPath)
    if (Test-RevivalStringEmpty $FsutilPath) { return 'Unknown' }
    $query = Invoke-RevivalProcess -FilePath $FsutilPath -Arguments 'behavior query DisableDeleteNotify' -TimeoutSeconds 30
    if (-not $query.Success) { return 'Unknown' }
    $all = @($query.Output) + @($query.ErrorOutput)
    foreach ($line in $all) {
        if ([string]$line -match '(?i)DisableDeleteNotify[^0-9]*([01])') {
            if ($Matches[1] -eq '0') { return 'Enabled' }
            return 'Disabled'
        }
    }
    return 'Unknown'
}

function Get-ActivePowerSchemeGuid {
    param([string]$PowerCfgPath)
    if (Test-RevivalStringEmpty $PowerCfgPath) { return '' }
    $r = Invoke-RevivalProcess -FilePath $PowerCfgPath -Arguments '/getactivescheme' -TimeoutSeconds 20
    if (-not $r.Success) { return '' }
    $text = (@($r.Output) + @($r.ErrorOutput)) -join ' '
    if ($text -match '(?i)([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})') {
        return $Matches[1].ToLowerInvariant()
    }
    return ''
}

$isAdmin = Test-RevivalAdministrator
$platform = Get-RevivalPlatformInfo
$logFile = Initialize-RevivalLog -Name 'AdaptiveMemory'
$version = Get-RevivalModpackVersion
Write-RevivalLog -Message '============================================================' -Level 'STEP' -Quiet:$Quiet
Write-RevivalLog -Message ('AdaptiveMemory - ModPack Win7 x64 Revival v' + $version) -Level 'STEP' -Quiet:$Quiet
Write-RevivalLog -Message ('Plataforma: ' + $platform.Summary) -Quiet:$Quiet
if ($logFile) { Write-RevivalLog -Message ('Log: ' + $logFile) -Level 'DEBUG' -Quiet:$Quiet }
if ($DryRun) {
    Write-RevivalLog -Message 'MODO SIMULACIÓN (-DryRun): no se modifica hibernación, pagefile, servicios, tareas, TRIM, registro ni planes de energía.' -Level 'WARN' -Quiet:$Quiet
    if (-not $platform.IsWin7Sp1X64) {
        Write-RevivalLog -Message 'La plataforma actual no es Windows 7 SP1 x64; la simulación continúa sólo con fines de prueba.' -Level 'WARN' -Quiet:$Quiet
    }
}
else {
    if (-not $isAdmin) {
        Write-RevivalLog -Message 'Se requieren permisos de Administrador para AdaptiveMemory. Ejecute el ModPack desde Instalar_Win7_Revival_Mod.bat.' -Level 'ERROR' -Quiet:$Quiet
        exit 2
    }
    if (-not $platform.IsWin7Sp1X64) {
        Write-RevivalLog -Message 'AdaptiveMemory está destinado a Windows 7 SP1 x64. Plataforma detectada: ' -Level 'ERROR' -Quiet:$Quiet
        exit 3
    }
}

try {
    $inventory = Get-RevivalSystemDiskInfo
    $memory = Get-RevivalMemoryInfo
    $battery = Get-RevivalBatteryInfo

    Write-RevivalLog -Message ('RAM detectada: ' + $memory.TotalPhysicalMB + ' MB (visible: ' + $memory.VisibleMB + ' MB; libre: ' + $memory.FreePhysicalMB + ' MB).') -Quiet:$Quiet
    Write-RevivalLog -Message ('Disco del sistema: ' + $inventory.SystemDrive + ' - ' + $inventory.DiskSizeGB + ' GB totales, ' + $inventory.FreeSpaceGB + ' GB libres (' + $inventory.DriveFileSystem + ').') -Quiet:$Quiet
    Write-RevivalLog -Message ('Asociación del disco del sistema: ' + $inventory.AssociationSource + '.') -Quiet:$Quiet
    if ($null -ne $inventory.SystemDisk) {
        Write-RevivalLog -Message ('Disco: ' + $inventory.SystemDisk.Model + ' | Interfaz: ' + $inventory.SystemDisk.InterfaceType + ' | Índice: ' + $inventory.SystemDisk.Index) -Quiet:$Quiet
    }
    Write-RevivalLog -Message ('Tipo de almacenamiento: ' + $inventory.Storage.Type + ' (fiable: ' + $inventory.Storage.Reliable + '; fuente: ' + $inventory.Storage.Source + '). ' + $inventory.Storage.Reason) -Quiet:$Quiet
    if ($inventory.Storage.Type -eq 'Unknown') {
        Write-RevivalLog -Message 'Tipo Unknown: no se desactivan SysMain/desfragmentación ni se fuerza TRIM, porque no hay una detección fiable en este Windows 7. Puede comprobarlo con las herramientas del fabricante o con MSFT_PhysicalDisk en un Windows más moderno.' -Level 'WARN' -Quiet:$Quiet
    }
    if (-not $inventory.PhysicalDiskWmiAvailable) {
        Write-RevivalLog -Message 'MSFT_PhysicalDisk no está disponible en este sistema (normal en Windows 7). Se usaron Win32_DiskDrive/Win32_ComputerSystem/Win32_OperatingSystem/Win32_LogicalDisk y las pistas explícitas del modelo.' -Quiet:$Quiet
    }

    # ------------------------------------------------------------------
    # 1. Hibernación
    # ------------------------------------------------------------------
    $powercfg = Get-SystemTool 'powercfg.exe'
    if (Test-RevivalStringEmpty $powercfg) {
        Add-Measure 'Hibernación' 'ADVERTENCIA' 'No se encontró powercfg.exe.'
    }
    elseif ($DryRun) {
        Add-Measure 'Hibernación' 'SIMULADO' 'Se ejecutaría: powercfg.exe -h off (libera hiberfil.sys; no se ejecutó en -DryRun).'
    }
    else {
        $hib = Invoke-RevivalProcess -FilePath $powercfg -Arguments '-h off' -TimeoutSeconds 60
        foreach ($line in @($hib.Output)) { Write-RevivalLog -Message ('  powercfg: ' + $line) -Level 'DEBUG' -Quiet:$Quiet }
        foreach ($line in @($hib.ErrorOutput)) { Write-RevivalLog -Message ('  powercfg (stderr): ' + $line) -Level 'WARN' -Quiet:$Quiet }
        if (-not $hib.Success) {
            Add-Measure 'Hibernación' 'ADVERTENCIA' ('powercfg -h off terminó con código ' + $hib.ExitCode + '. ' + $hib.Message)
        }
        else {
            $hibState = Get-HibernationDisabledState
            if ($hibState -eq $false) {
                Add-Measure 'Hibernación' 'ADVERTENCIA' 'powercfg -h off devolvió éxito, pero HibernateEnabled sigue activado en el registro; compruebe manualmente.'
            }
            elseif ($hibState -eq $true) {
                Add-Measure 'Hibernación' 'VERIFICADO' 'Hibernación desactivada con powercfg -h off (HibernateEnabled=0).'
            }
            else {
                Add-Measure 'Hibernación' 'APLICADO' 'powercfg -h off devolvió código 0; no se pudo leer HibernateEnabled para verificar en registro.'
            }
        }
    }

    # ------------------------------------------------------------------
    # 2. Pagefile
    # ------------------------------------------------------------------
    $pfPlan = Get-RevivalPageFilePlan -RamMB $memory.TotalPhysicalMB -DiskSizeGB $inventory.DiskSizeGB -FreeSpaceGB $inventory.FreeSpaceGB -StorageType $inventory.Storage.Type
    Write-RevivalLog -Message ('Plan de pagefile: perfil=' + $pfPlan.Profile + '; Inicial=' + $pfPlan.InitialMB + ' MB; Máximo=' + $pfPlan.MaximumMB + ' MB. ' + $pfPlan.Reason) -Quiet:$Quiet
    if (-not $pfPlan.Allowed) {
        Add-Measure 'Pagefile' 'OMITIDO' $pfPlan.SkipReason
    }
    elseif ($DryRun) {
        Add-Measure 'Pagefile' 'SIMULADO' ('Se desactivaría AutomaticManagedPagefile y se ajustaría ' + $inventory.SystemDrive + '\pagefile.sys a Inicial=' + $pfPlan.InitialMB + ' MB / Máximo=' + $pfPlan.MaximumMB + ' MB mediante Win32_PageFileSetting. ' + $pfPlan.Reason)
    }
    else {
        $pfErrors = @()
        $autoDisabled = $false
        $targetName = $inventory.SystemDrive + '\pagefile.sys'
        try {
            $cs = Get-WmiObject -Class Win32_ComputerSystem -ErrorAction Stop
            if ($null -ne $cs -and [bool]$cs.AutomaticManagedPagefile) {
                $cs.AutomaticManagedPagefile = $false
                [void]$cs.Put()
            }
            $csCheck = Get-WmiObject -Class Win32_ComputerSystem -ErrorAction Stop
            if ($null -ne $csCheck) {
                $autoDisabled = (-not [bool]$csCheck.AutomaticManagedPagefile)
                if (-not $autoDisabled) { $pfErrors += 'AutomaticManagedPagefile sigue activado tras Put().' }
            }
            else { $pfErrors += 'No se pudo releer Win32_ComputerSystem para verificar AutomaticManagedPagefile.' }
        }
        catch { $pfErrors += ('No se pudo desactivar AutomaticManagedPagefile: ' + $_.Exception.Message) }

        if ($autoDisabled) {
            try {
                $setting = $null
                $existing = @(Get-WmiObject -Class Win32_PageFileSetting -ErrorAction SilentlyContinue)
                foreach ($pf in $existing) {
                    if (([string]$pf.Name).ToLowerInvariant() -eq $targetName.ToLowerInvariant()) { $setting = $pf }
                }
                if ($null -ne $setting) {
                    $setting.InitialSize = [int]$pfPlan.InitialMB
                    $setting.MaximumSize = [int]$pfPlan.MaximumMB
                    [void]$setting.Put()
                }
                else {
                    $newArgs = @{
                        Name = $targetName
                        InitialSize = [int]$pfPlan.InitialMB
                        MaximumSize = [int]$pfPlan.MaximumMB
                    }
                    [void](Set-WmiInstance -Class Win32_PageFileSetting -Arguments $newArgs -ErrorAction Stop)
                }

                $verified = $false
                $found = $null
                $after = @(Get-WmiObject -Class Win32_PageFileSetting -ErrorAction SilentlyContinue)
                foreach ($pf in $after) {
                    if (([string]$pf.Name).ToLowerInvariant() -eq $targetName.ToLowerInvariant()) { $found = $pf }
                }
                if ($null -ne $found -and [int]$found.InitialSize -eq [int]$pfPlan.InitialMB -and [int]$found.MaximumSize -eq [int]$pfPlan.MaximumMB) {
                    $verified = $true
                }
                $allocated = ''
                try {
                    $usage = @(Get-WmiObject -Class Win32_PageFileUsage -ErrorAction SilentlyContinue)
                    foreach ($u in $usage) {
                        if (([string]$u.Name).ToLowerInvariant() -eq $targetName.ToLowerInvariant()) {
                            $allocated = ' Asignación actual según Win32_PageFileUsage: ' + $u.AllocatedBaseSize + ' MB (el nuevo tamaño puede aplicarse tras reiniciar).'
                        }
                    }
                }
                catch { }
                if ($verified) {
                    Add-Measure 'Pagefile' 'VERIFICADO' ('AutomaticManagedPagefile=false; ' + $targetName + ' configurado y verificado con Inicial=' + $pfPlan.InitialMB + ' MB / Máximo=' + $pfPlan.MaximumMB + ' MB. ' + $pfPlan.Reason + $allocated)
                }
                else {
                    Add-Measure 'Pagefile' 'ADVERTENCIA' ('Se intentó ajustar el pagefile, pero la verificación de Win32_PageFileSetting no coincide con lo solicitado (Inicial=' + $pfPlan.InitialMB + ', Máximo=' + $pfPlan.MaximumMB + '). Revise el valor actual; puede requerir reinicio. Errores: ' + ($pfErrors -join ' | '))
                }
            }
            catch {
                $pfErrors += ('Error al ajustar Win32_PageFileSetting: ' + $_.Exception.Message)
                Add-Measure 'Pagefile' 'ADVERTENCIA' ($pfErrors -join ' | ')
            }
        }
        else {
            Add-Measure 'Pagefile' 'ADVERTENCIA' ('No se aplicó el pagefile porque no se pudo desactivar AutomaticManagedPagefile. ' + ($pfErrors -join ' | '))
        }
    }

    # ------------------------------------------------------------------
    # 3. Optimización para SSD/eMMC/NVMe
    # ------------------------------------------------------------------
    $storageType = [string]$inventory.Storage.Type
    if (-not $inventory.Storage.ShouldOptimizeFlash) {
        $why = 'Tipo de almacenamiento ' + $storageType + ': no se aplican los ajustes reservados a SSD/eMMC/NVMe.'
        if ($storageType -eq 'HDD') { $why = 'HDD detectado: no se desactiva SysMain, no se desactiva la desfragmentación programada y no se fuerza TRIM, tal como exige el diseño.' }
        elseif ($storageType -eq 'Unknown') { $why = 'Almacenamiento Unknown: no se aplican SysMain/desfragmentación/TRIM porque no hay una detección fiable; consulte la explicación anterior.' }
        elseif ($storageType -eq 'USB' -or $storageType -eq 'SD') { $why = 'Tipo ' + $storageType + ': no se aplican los ajustes automáticos de SSD/eMMC/NVMe; no se fuerza TRIM en medios extraíbles.' }
        Add-Measure 'Optimización flash (SysMain/desfragmentación/TRIM)' 'OMITIDO' $why
    }
    else {
        $sc = Get-SystemTool 'sc.exe'
        $schtasks = Get-SystemTool 'schtasks.exe'
        $fsutil = Get-SystemTool 'fsutil.exe'

        # 3.a SysMain
        $sysmainService = $null
        try { $sysmainService = Get-Service -Name 'SysMain' -ErrorAction SilentlyContinue } catch { }
        if ($null -eq $sysmainService) {
            Add-Measure 'SysMain' 'ADVERTENCIA' 'El servicio SysMain no existe o no se puede consultar; no se modificó.'
        }
        elseif ($DryRun) {
            Add-Measure 'SysMain' 'SIMULADO' 'Se ejecutarían: sc.exe config SysMain start= disabled y sc.exe stop SysMain.'
        }
        else {
            if (Test-RevivalStringEmpty $sc) {
                Add-Measure 'SysMain' 'ADVERTENCIA' 'No se encontró sc.exe para configurar SysMain.'
            }
            else {
                $cfg = Invoke-RevivalProcess -FilePath $sc -Arguments 'config SysMain start= disabled' -TimeoutSeconds 30
                foreach ($line in @($cfg.Output)) { Write-RevivalLog -Message ('  sc config SysMain: ' + $line) -Level 'DEBUG' -Quiet:$Quiet }
                if (-not $cfg.Success) {
                    Add-Measure 'SysMain' 'ADVERTENCIA' ('sc.exe config SysMain start= disabled terminó con código ' + $cfg.ExitCode + '.')
                }
                else {
                    $stop = Invoke-RevivalProcess -FilePath $sc -Arguments 'stop SysMain' -TimeoutSeconds 45
                    $startValue = Get-RegistryStartValue -ServiceName 'SysMain'
                    $stateText = ''
                    try {
                        $svcNow = Get-Service -Name 'SysMain' -ErrorAction SilentlyContinue
                        if ($null -ne $svcNow) { $stateText = ' Estado actual: ' + [string]$svcNow.Status + '.' }
                    }
                    catch { }
                    if ($startValue -eq 4) {
                        $stopNote = ''
                        if (-not $stop.Success) { $stopNote = ' sc stop devolvió ' + $stop.ExitCode + ' (puede no estar en ejecución).' }
                        Add-Measure 'SysMain' 'VERIFICADO' ('SysMain deshabilitado (Start=4) en almacenamiento ' + $storageType + '.' + $stopNote + $stateText)
                    }
                    else {
                        Add-Measure 'SysMain' 'ADVERTENCIA' ('SysMain no quedó deshabilitado en el registro (Start=' + $startValue + ').')
                    }
                }
            }
        }

        # 3.b Desfragmentación programada
        if (Test-RevivalStringEmpty $schtasks) {
            Add-Measure 'Desfragmentación programada' 'ADVERTENCIA' 'No se encontró schtasks.exe; no se modificó la tarea.'
        }
        elseif ($DryRun) {
            Add-Measure 'Desfragmentación programada' 'SIMULADO' 'Se ejecutaría: schtasks.exe /Change /TN "\Microsoft\Windows\Defrag\ScheduledDefrag" /Disable.'
        }
        else {
            $taskArgs = '/Change /TN "\Microsoft\Windows\Defrag\ScheduledDefrag" /Disable'
            $task = Invoke-RevivalProcess -FilePath $schtasks -Arguments $taskArgs -TimeoutSeconds 30
            foreach ($line in @($task.Output)) { Write-RevivalLog -Message ('  schtasks: ' + $line) -Level 'DEBUG' -Quiet:$Quiet }
            foreach ($line in @($task.ErrorOutput)) { Write-RevivalLog -Message ('  schtasks (stderr): ' + $line) -Level 'WARN' -Quiet:$Quiet }
            if ($task.Success) {
                Add-Measure 'Desfragmentación programada' 'APLICADO' 'Tarea \Microsoft\Windows\Defrag\ScheduledDefrag deshabilitada con schtasks.'
            }
            else {
                Add-Measure 'Desfragmentación programada' 'ADVERTENCIA' ('No se pudo cambiar la tarea programada (código ' + $task.ExitCode + '). Puede no existir, tener otro nombre localizado o no estar accesible; no es un fallo fatal. En almacenamiento ' + $storageType + ' conviene comprobar que la desfragmentación programada está desactivada.')
            }
        }

        # 3.c TRIM
        if (Test-RevivalStringEmpty $fsutil) {
            Add-Measure 'TRIM (DisableDeleteNotify)' 'ADVERTENCIA' 'No se encontró fsutil.exe; no se pudo confirmar TRIM.'
        }
        elseif ($DryRun) {
            Add-Measure 'TRIM (DisableDeleteNotify)' 'SIMULADO' 'Se ejecutaría: fsutil.exe behavior set DisableDeleteNotify 0 y se consultaría behavior query DisableDeleteNotify.'
        }
        else {
            $trimBefore = Get-TrimState -FsutilPath $fsutil
            Write-RevivalLog -Message ('Estado TRIM antes del ajuste: ' + $trimBefore) -Quiet:$Quiet
            $trimSet = Invoke-RevivalProcess -FilePath $fsutil -Arguments 'behavior set DisableDeleteNotify 0' -TimeoutSeconds 30
            foreach ($line in @($trimSet.Output)) { Write-RevivalLog -Message ('  fsutil set: ' + $line) -Level 'DEBUG' -Quiet:$Quiet }
            if (-not $trimSet.Success) {
                Add-Measure 'TRIM (DisableDeleteNotify)' 'ADVERTENCIA' ('fsutil behavior set DisableDeleteNotify 0 terminó con código ' + $trimSet.ExitCode + '.')
            }
            else {
                $trimAfter = Get-TrimState -FsutilPath $fsutil
                if ($trimAfter -eq 'Enabled') {
                    Add-Measure 'TRIM (DisableDeleteNotify)' 'VERIFICADO' 'TRIM habilitado en NTFS: fsutil behavior query DisableDeleteNotify devuelve 0.'
                }
                elseif ($trimAfter -eq 'Disabled') {
                    Add-Measure 'TRIM (DisableDeleteNotify)' 'ADVERTENCIA' 'fsutil behavior query DisableDeleteNotify sigue devolviendo 1 (TRIM deshabilitado en NTFS).'
                }
                else {
                    Add-Measure 'TRIM (DisableDeleteNotify)' 'ADVERTENCIA' 'El comando fsutil behavior set devolvió éxito, pero no se pudo interpretar la consulta posterior; verifique manualmente "fsutil behavior query DisableDeleteNotify".'
                }
            }
        }
    }

    # ------------------------------------------------------------------
    # 4. Plan de energía
    # ------------------------------------------------------------------
    $balancedGuid = '381b4222-f694-41f0-9685-ff5bb260df2e'
    $highPerformanceGuid = '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c'
    $targetGuid = $highPerformanceGuid
    $targetName = 'Alto rendimiento'
    if ($battery.Present) {
        $targetGuid = $balancedGuid
        $targetName = 'Equilibrado'
        Write-RevivalLog -Message ('Batería detectada (' + $battery.Name + '; carga ' + $battery.EstimatedChargeRemaining + '%). Se elige el plan Equilibrado.') -Quiet:$Quiet
    }
    else {
        Write-RevivalLog -Message 'No se detectó batería en Win32_Battery. Se elige el plan Alto rendimiento.' -Quiet:$Quiet
    }
    if (Test-RevivalStringEmpty $powercfg) {
        Add-Measure 'Plan de energía' 'ADVERTENCIA' 'No se encontró powercfg.exe; no se pudo cambiar el plan.'
    }
    elseif ($DryRun) {
        Add-Measure 'Plan de energía' 'SIMULADO' ('Se ejecutaría: powercfg.exe /setactive ' + $targetGuid + ' (' + $targetName + ').')
    }
    else {
        $active = Invoke-RevivalProcess -FilePath $powercfg -Arguments ('/setactive ' + $targetGuid) -TimeoutSeconds 30
        $activeGuid = Get-ActivePowerSchemeGuid -PowerCfgPath $powercfg
        $chosenLabel = $targetName
        $chosenGuid = $targetGuid
        $fallbackUsed = $false
        if ((-not $active.Success -or ($activeGuid -ne '' -and $activeGuid -ne $targetGuid)) -and $targetGuid -eq $highPerformanceGuid) {
            $fallbackUsed = $true
            $fallback = Invoke-RevivalProcess -FilePath $powercfg -Arguments ('/setactive ' + $balancedGuid) -TimeoutSeconds 30
            $activeGuid = Get-ActivePowerSchemeGuid -PowerCfgPath $powercfg
            $chosenLabel = 'Equilibrado (respaldo)'
            $chosenGuid = $balancedGuid
        }
        if ($activeGuid -eq $chosenGuid) {
            if ($fallbackUsed) {
                Add-Measure 'Plan de energía' 'ADVERTENCIA' 'No se pudo activar Alto rendimiento; se activó y verificó el plan Equilibrado como respaldo.'
            }
            else {
                Add-Measure 'Plan de energía' 'VERIFICADO' ('Plan ' + $chosenLabel + ' activo (' + $chosenGuid + ') según powercfg /getactivescheme.')
            }
        }
        elseif ($activeGuid -eq '') {
            if ($active.Success) {
                Add-Measure 'Plan de energía' 'APLICADO' ('powercfg /setactive devolvió éxito para ' + $chosenLabel + ', pero no se pudo verificar el GUID activo.')
            }
            else {
                Add-Measure 'Plan de energía' 'ADVERTENCIA' ('No se pudo activar el plan ' + $chosenLabel + ' (código ' + $active.ExitCode + ').')
            }
        }
        else {
            Add-Measure 'Plan de energía' 'ADVERTENCIA' ('El plan activo verificado (' + $activeGuid + ') no coincide con el solicitado (' + $chosenGuid + ').')
        }
    }

    $resumen = New-Object System.Text.StringBuilder
    [void]$resumen.AppendLine('Resumen de medidas adaptativas:')
    foreach ($m in $script:Measures) {
        [void]$resumen.AppendLine('  [' + $m.Status + '] ' + $m.Area + ': ' + $m.Detail)
    }
    Write-RevivalLog -Message $resumen.ToString().TrimEnd() -Level 'STEP' -Quiet:$Quiet
    if ($logFile) { Write-RevivalLog -Message ('AdaptiveMemory finalizado. Log: ' + $logFile) -Level 'INFO' -Quiet:$Quiet }
    exit 0
}
catch {
    Write-RevivalLog -Message ('AdaptiveMemory: error fatal no controlado: ' + $_.Exception.Message) -Level 'ERROR' -Quiet:$Quiet
    if ($logFile) { Write-RevivalLog -Message ('Log: ' + $logFile) -Level 'ERROR' -Quiet:$Quiet }
    exit 4
}
