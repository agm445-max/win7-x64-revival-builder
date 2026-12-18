#requires -Version 2.0
<#
.SYNOPSIS
    Inventario de hardware, clasificación de almacenamiento y planes adaptativos.
.DESCRIPTION
    Utilidades PS 2.0 para AdaptiveMemory.ps1 y Win7RevivalToolkit.ps1.
    Las funciones Get-RevivalPageFilePlan y Get-RevivalStorageClassification
    son puras (no tocan hardware ni el sistema) y se pueden probar por separado.
    No se ejecutan acciones de escritura al importar este archivo.
#>
param()

$script:RevivalPowerBalancedGuid = '381b4222-f694-41f0-9685-ff5bb260df2e'
$script:RevivalPowerHighPerformanceGuid = '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c'
$script:RevivalPowerSaverGuid = 'a1841308-3541-4fab-bc81-f71556f20b4a'

function Get-RevivalStorageClassification {
    <#
    .SYNOPSIS
        Clasifica el almacenamiento sin afirmar más de lo que las pruebas permiten.
    .DESCRIPTION
        En Windows 7, Win32_DiskDrive suele informar "Fixed hard disk media"
        tanto para HDD como para SSD SATA. Por eso NO se usa ese texto para
        decidir HDD/SSD. Si no hay MSFT_PhysicalDisk (Windows 8+) ni una pista
        explícita en el modelo/PNPDeviceID, devuelve Type = Unknown y explica
        el motivo. Las pistas por nombre de modelo se marcan Reliable = $false.
    #>
    param(
        [string]$Model = '',
        [string]$InterfaceType = '',
        [string]$PNPDeviceID = '',
        [string]$MediaType = '',
        [int]$PhysicalMediaType = -1,
        [int]$PhysicalBusType = -1,
        [bool]$PhysicalDiskAvailable = $false
    )
    $modelText = ''
    if ($null -ne $Model) { $modelText = [string]$Model }
    $iface = ''
    if ($null -ne $InterfaceType) { $iface = [string]$InterfaceType }
    $pnp = ''
    if ($null -ne $PNPDeviceID) { $pnp = [string]$PNPDeviceID }

    $type = 'Unknown'
    $reliable = $false
    $reason = ''
    $source = ''

    if ($iface -match '^USB$' -or $pnp -match '^USBSTOR\\' -or $pnp -match '^USB\\') {
        $type = 'USB'; $reliable = $true; $source = 'Win32_DiskDrive'
        $reason = 'Interfaz o identificador PNP de dispositivo USB.'
    }
    elseif ($modelText -match '(?i)NVMe|NVM Express' -or $pnp -match '(?i)NVME|NVMEXPRESS' -or ($PhysicalDiskAvailable -and $PhysicalBusType -eq 17)) {
        $type = 'NVMe'; $reliable = $true
        if ($PhysicalDiskAvailable -and $PhysicalBusType -eq 17) { $source = 'MSFT_PhysicalDisk' } else { $source = 'Win32_DiskDrive' }
        $reason = 'Nombre, PNP o tipo de bus NVMe.'
    }
    elseif ($modelText -match '(?i)eMMC|\bMMC\b' -or $iface -match '^MMC$' -or $pnp -match '^MMC\\' -or ($PhysicalDiskAvailable -and $PhysicalBusType -eq 13)) {
        $type = 'eMMC'; $reliable = $true
        if ($PhysicalDiskAvailable -and $PhysicalBusType -eq 13) { $source = 'MSFT_PhysicalDisk' } else { $source = 'Win32_DiskDrive' }
        $reason = 'Almacenamiento MMC/eMMC identificado por interfaz, modelo, PNP o bus.'
    }
    elseif ($iface -match '^SD$' -or $pnp -match '^SD\\' -or ($PhysicalDiskAvailable -and $PhysicalBusType -eq 12)) {
        $type = 'SD'; $reliable = $true
        if ($PhysicalDiskAvailable -and $PhysicalBusType -eq 12) { $source = 'MSFT_PhysicalDisk' } else { $source = 'Win32_DiskDrive' }
        $reason = 'Tarjeta SD identificada por interfaz, PNP o bus.'
    }
    elseif ($PhysicalDiskAvailable -and $PhysicalBusType -eq 7) {
        $type = 'USB'; $reliable = $true; $source = 'MSFT_PhysicalDisk'
        $reason = 'Bus USB informado por MSFT_PhysicalDisk.'
    }
    elseif ($PhysicalDiskAvailable -and $PhysicalBusType -eq 12) {
        $type = 'SD'; $reliable = $true; $source = 'MSFT_PhysicalDisk'
        $reason = 'Bus SD informado por MSFT_PhysicalDisk.'
    }
    elseif ($PhysicalDiskAvailable -and $PhysicalBusType -eq 13) {
        $type = 'eMMC'; $reliable = $true; $source = 'MSFT_PhysicalDisk'
        $reason = 'Bus MMC informado por MSFT_PhysicalDisk.'
    }
    elseif ($PhysicalDiskAvailable -and $PhysicalMediaType -eq 4) {
        $type = 'SSD'; $reliable = $true; $source = 'MSFT_PhysicalDisk'
        $reason = 'MediaType = 4 (SSD) informado por MSFT_PhysicalDisk.'
    }
    elseif ($PhysicalDiskAvailable -and $PhysicalMediaType -eq 3) {
        $type = 'HDD'; $reliable = $true; $source = 'MSFT_PhysicalDisk'
        $reason = 'MediaType = 3 (HDD) informado por MSFT_PhysicalDisk.'
    }
    elseif ($modelText -match '(?i)\bSSD\b|Solid[- ]State|Flash\s*(Disk|Drive)') {
        $type = 'SSD'; $reliable = $false; $source = 'Nombre del modelo'
        $reason = 'El nombre del modelo contiene un indicio de SSD; Windows 7 no lo confirmó mediante MSFT_PhysicalDisk.'
    }
    elseif ($modelText -match '(?i)\bHDD\b|Hard Disk Drive|(?:5400|7200|10000|15000)\s*RPM|\bRPM\b|Rotational') {
        $type = 'HDD'; $reliable = $false; $source = 'Nombre del modelo'
        $reason = 'El nombre del modelo contiene un indicio de disco mecánico; Windows 7 no lo confirmó mediante MSFT_PhysicalDisk.'
    }
    else {
        $type = 'Unknown'; $reliable = $false
        $source = 'Sin pista fiable'
        if ($PhysicalDiskAvailable) {
            $reason = 'MSFT_PhysicalDisk no informó un MediaType/BusType concluyente y el modelo no contiene una pista explícita.'
        }
        else {
            $reason = 'Windows 7 no dispone de MSFT_PhysicalDisk y Win32_DiskDrive no distingue de forma fiable un SSD SATA de un HDD (MediaType suele ser "Fixed hard disk media"). El modelo no contiene una pista explícita; no se afirma el tipo.'
        }
    }

    $trim = ($type -eq 'SSD' -or $type -eq 'NVMe' -or $type -eq 'eMMC')
    $isFlash = ($trim -or $type -eq 'SD' -or $type -eq 'USB')
    return (New-Object PSObject -Property @{
        Type = $type
        Reliable = $reliable
        Source = $source
        Reason = $reason
        TrimApplicable = $trim
        ShouldOptimizeFlash = $trim
        IsFlashLike = $isFlash
        OriginalMediaType = $MediaType
        OriginalInterfaceType = $iface
    })
}

function Get-RevivalPhysicalDisks {
    try {
        $items = @(Get-WmiObject -Namespace 'root\Microsoft\Windows\Storage' -Class MSFT_PhysicalDisk -ErrorAction Stop)
        return (New-Object PSObject -Property @{
            Available = ($items.Length -gt 0)
            Items = @($items)
        })
    }
    catch {
        return (New-Object PSObject -Property @{
            Available = $false
            Items = @()
        })
    }
}

function Get-RevivalSystemDiskInfo {
    $os = $null
    try { $os = Get-WmiObject -Class Win32_OperatingSystem -ErrorAction Stop } catch { }
    $systemDrive = [string]$env:SystemDrive
    if ($null -ne $os -and -not (Test-RevivalStringEmpty $os.SystemDrive)) { $systemDrive = [string]$os.SystemDrive }
    if ($systemDrive.Length -eq 1) { $systemDrive = $systemDrive + ':' }

    $logical = $null
    try { $logical = Get-WmiObject -Class Win32_LogicalDisk -Filter ("DeviceID='" + $systemDrive + "'") -ErrorAction Stop } catch { }

    $wmiDisks = @()
    try { $wmiDisks = @(Get-WmiObject -Class Win32_DiskDrive -ErrorAction Stop) } catch { }
    $physical = Get-RevivalPhysicalDisks

    $disks = @()
    foreach ($disk in $wmiDisks) {
        $pd = $null
        foreach ($candidate in $physical.Items) {
            if ([string]$candidate.DeviceId -eq [string]$disk.Index) {
                $pd = $candidate
                break
            }
        }
        if ($null -eq $pd -and $physical.Available -and $physical.Items.Length -eq 1) {
            $pd = $physical.Items[0]
        }
        $pdFound = ($null -ne $pd)
        $pdMedia = -1
        $pdBus = -1
        if ($pdFound) {
            try { $pdMedia = [int]$pd.MediaType } catch { $pdMedia = -1 }
            try { $pdBus = [int]$pd.BusType } catch { $pdBus = -1 }
        }
        $sizeBytes = [double]0
        try { $sizeBytes = [double]$disk.Size } catch { $sizeBytes = 0 }
        $storage = Get-RevivalStorageClassification -Model ([string]$disk.Model) -InterfaceType ([string]$disk.InterfaceType) -PNPDeviceID ([string]$disk.PNPDeviceID) -MediaType ([string]$disk.MediaType) -PhysicalMediaType $pdMedia -PhysicalBusType $pdBus -PhysicalDiskAvailable $pdFound
        $disks += (New-Object PSObject -Property @{
            Index = [int]$disk.Index
            Model = [string]$disk.Model
            Caption = [string]$disk.Caption
            InterfaceType = [string]$disk.InterfaceType
            MediaType = [string]$disk.MediaType
            PNPDeviceID = [string]$disk.PNPDeviceID
            SizeBytes = $sizeBytes
            SizeGB = [Math]::Round($sizeBytes / 1GB, 2)
            PhysicalDiskFound = $pdFound
            PhysicalMediaType = $pdMedia
            PhysicalBusType = $pdBus
            Storage = $storage
        })
    }

    $systemDisk = $null
    $associationSource = 'Sin asociación'
    try {
        $partitions = @(Get-WmiObject -Query ("ASSOCIATORS OF {Win32_LogicalDisk.DeviceID='" + $systemDrive + "'} WHERE AssocClass=Win32_LogicalDiskToPartition") -ErrorAction Stop)
        foreach ($part in $partitions) {
            $partId = [string]$part.DeviceID
            if (Test-RevivalStringEmpty $partId) { continue }
            $partWql = $partId.Replace('\', '\\').Replace("'", "''")
            $assocDrives = @()
            try { $assocDrives = @(Get-WmiObject -Query ("ASSOCIATORS OF {Win32_DiskPartition.DeviceID='" + $partWql + "'} WHERE AssocClass=Win32_DiskDriveToDiskPartition") -ErrorAction Stop) } catch { }
            foreach ($ad in $assocDrives) {
                foreach ($d in $disks) {
                    # Comparar por índice y modelo/PNP para evitar falsos positivos.
                    if ($d.Index -eq [int]$ad.Index -and ($d.Model -eq [string]$ad.Model -or $d.PNPDeviceID -eq [string]$ad.PNPDeviceID)) {
                        $systemDisk = $d
                        $associationSource = 'WMI ASSOCIATORS (LogicalDisk -> Partition -> DiskDrive)'
                        break
                    }
                }
                if ($null -ne $systemDisk) { break }
            }
            if ($null -ne $systemDisk) { break }
        }
    }
    catch { }
    if ($null -eq $systemDisk -and $disks.Length -eq 1) {
        $systemDisk = $disks[0]
        $associationSource = 'Único disco físico presente en Win32_DiskDrive'
    }
    if ($null -eq $systemDisk -and $disks.Length -gt 1) {
        foreach ($d in $disks) {
            if ($d.Index -eq 0) { $systemDisk = $d; break }
        }
        if ($null -ne $systemDisk) { $associationSource = 'Fallback: disco índice 0 (asociación no concluyente)' }
    }
    if ($null -eq $systemDisk -and $disks.Length -gt 0) {
        $systemDisk = $disks[0]
        $associationSource = 'Fallback: primer disco (asociación no concluyente)'
    }

    $driveSizeBytes = 0.0
    $freeBytes = 0.0
    $fileSystem = ''
    if ($null -ne $logical) {
        try { $driveSizeBytes = [double]$logical.Size } catch { }
        try { $freeBytes = [double]$logical.FreeSpace } catch { }
        try { $fileSystem = [string]$logical.FileSystem } catch { }
    }
    $storageObj = $null
    if ($null -ne $systemDisk) {
        $storageObj = $systemDisk.Storage
    }
    else {
        $storageObj = Get-RevivalStorageClassification -Model '' -InterfaceType '' -PNPDeviceID '' -MediaType '' -PhysicalDiskAvailable $false
    }
    $diskSizeGB = 0.0
    if ($driveSizeBytes -gt 0) { $diskSizeGB = [Math]::Round($driveSizeBytes / 1GB, 2) }
    elseif ($null -ne $systemDisk) { $diskSizeGB = $systemDisk.SizeGB }
    $freeGB = 0.0
    if ($freeBytes -gt 0) { $freeGB = [Math]::Round($freeBytes / 1GB, 2) }

    return (New-Object PSObject -Property @{
        SystemDrive = $systemDrive
        DriveSizeBytes = $driveSizeBytes
        DriveFreeBytes = $freeBytes
        DriveFileSystem = $fileSystem
        DiskSizeGB = $diskSizeGB
        FreeSpaceGB = $freeGB
        SystemDisk = $systemDisk
        SystemDiskIndex = $(if ($null -ne $systemDisk) { $systemDisk.Index } else { -1 })
        AssociationSource = $associationSource
        Storage = $storageObj
        AllDisks = @($disks)
        PhysicalDiskWmiAvailable = [bool]$physical.Available
        WmiDiskDriveAvailable = ($disks.Length -gt 0)
    })
}

function Get-RevivalMemoryInfo {
    $totalPhysicalBytes = 0.0
    $visibleKB = 0.0
    $freeKB = 0.0
    $cs = $null
    $os = $null
    try { $cs = Get-WmiObject -Class Win32_ComputerSystem -ErrorAction Stop } catch { }
    try { $os = Get-WmiObject -Class Win32_OperatingSystem -ErrorAction Stop } catch { }
    if ($null -ne $cs) {
        try { $totalPhysicalBytes = [double]$cs.TotalPhysicalMemory } catch { }
    }
    if ($null -ne $os) {
        try { $visibleKB = [double]$os.TotalVisibleMemorySize } catch { }
        try { $freeKB = [double]$os.FreePhysicalMemory } catch { }
    }
    $totalMB = 0.0
    if ($totalPhysicalBytes -gt 0) { $totalMB = [Math]::Round($totalPhysicalBytes / 1MB, 0) }
    elseif ($visibleKB -gt 0) { $totalMB = [Math]::Round($visibleKB / 1024, 0) }
    $visibleMB = 0.0
    if ($visibleKB -gt 0) { $visibleMB = [Math]::Round($visibleKB / 1024, 0) }
    $freeMB = 0.0
    if ($freeKB -gt 0) { $freeMB = [Math]::Round($freeKB / 1024, 0) }
    return (New-Object PSObject -Property @{
        TotalPhysicalMB = $totalMB
        VisibleMB = $visibleMB
        FreePhysicalMB = $freeMB
        TotalPhysicalBytes = $totalPhysicalBytes
    })
}

function Get-RevivalBatteryInfo {
    $batteries = @()
    try { $batteries = @(Get-WmiObject -Class Win32_Battery -ErrorAction Stop) } catch { $batteries = @() }
    $present = ($batteries.Length -gt 0)
    $name = ''
    $status = ''
    $charge = $null
    if ($present) {
        $b = $batteries[0]
        try { $name = [string]$b.Name } catch { }
        try { $status = [string]$b.Status } catch { }
        try { $charge = $b.EstimatedChargeRemaining } catch { $charge = $null }
    }
    return (New-Object PSObject -Property @{
        Present = $present
        Count = $batteries.Length
        Name = $name
        Status = $status
        EstimatedChargeRemaining = $charge
        Devices = @($batteries)
    })
}

function Get-RevivalPageFilePlan {
    <#
    .SYNOPSIS
        Calcula el tamaño de pagefile (MB) según RAM, tamaño del disco del sistema
        y espacio libre. No aplica cambios; es una función pura y comprobable.
    .DESCRIPTION
        Tabla conservadora:
          - Disco del sistema <= 32 GB (eMMC/SD/SSD pequeño u otro): 1024 MB inicial, 2048 MB máximo.
          - Disco > 32 GB y RAM <= 8 GB: 2048 MB inicial, 4096 MB máximo.
          - Disco > 32 GB y RAM > 8 GB hasta 16 GB: 4096 MB inicial, 6144 MB máximo.
          - Disco > 32 GB y RAM > 16 GB: 4096 MB inicial, 8192 MB máximo.
        Si el espacio libre no cubre el tamaño inicial más 256 MB de margen, no se
        propone cambio (Allowed = $false). Si el máximo no cabe, se reduce el máximo
        sin bajar del inicial.
    #>
    param(
        [double]$RamMB = 0,
        [double]$DiskSizeGB = 0,
        [double]$FreeSpaceGB = 0,
        [string]$StorageType = 'Unknown'
    )
    $initial = 0
    $maximum = 0
    $profile = ''
    $reason = ''
    $allowed = $true
    $skipReason = ''
    $adjustedForSpace = $false

    if ($RamMB -le 0 -or $DiskSizeGB -le 0) {
        return (New-Object PSObject -Property @{
            InitialMB = 0
            MaximumMB = 0
            Profile = 'No calculable'
            Reason = 'RAM o tamaño de disco del sistema no disponibles.'
            Allowed = $false
            SkipReason = 'No se pudo determinar la RAM o el tamaño del disco del sistema.'
            AdjustedForSpace = $false
            RamMB = $RamMB
            DiskSizeGB = $DiskSizeGB
            FreeSpaceGB = $FreeSpaceGB
            StorageType = $StorageType
        })
    }

    if ($DiskSizeGB -le 32) {
        $initial = 1024
        $maximum = 2048
        $profile = 'Disco del sistema <= 32 GB (perfil compacto)'
        $reason = 'Se limita el pagefile a 1024-2048 MB para no consumir el almacenamiento eMMC/SD o un disco pequeño.'
    }
    elseif ($RamMB -le 8192) {
        $initial = 2048
        $maximum = 4096
        if ($RamMB -le 4096) {
            $profile = 'Disco > 32 GB con RAM de 2-4 GB'
            $reason = 'Perfil indicado para HDD/SSD > 32 GB con 2-4 GB de RAM: 2048 MB inicial y 4096 MB máximo; también se mantiene hasta 8 GB de RAM por ser conservador.'
        }
        else {
            $profile = 'Disco > 32 GB con RAM > 4 GB y <= 8 GB'
            $reason = 'Escalado conservador para más de 4 GB de RAM: se mantiene 2048 MB inicial y 4096 MB máximo.'
        }
    }
    elseif ($RamMB -le 16384) {
        $initial = 4096
        $maximum = 6144
        $profile = 'Disco > 32 GB con RAM > 8 GB y <= 16 GB'
        $reason = 'Escalado conservador para RAM superior a 8 GB: 4096 MB inicial y 6144 MB máximo.'
    }
    else {
        $initial = 4096
        $maximum = 8192
        $profile = 'Disco > 32 GB con RAM > 16 GB'
        $reason = 'Escalado conservador para RAM superior a 16 GB: 4096 MB inicial y 8192 MB máximo, sin igualar el tamaño de la RAM.'
    }

    $reserveMB = 256
    if ($FreeSpaceGB -gt 0) {
        $freeMB = $FreeSpaceGB * 1024
        if ($freeMB -lt ($initial + $reserveMB)) {
            $allowed = $false
            $skipReason = ('Espacio libre insuficiente en el disco del sistema: ' + [Math]::Round($freeMB, 0) + ' MB libres; se requieren al menos ' + ($initial + $reserveMB) + ' MB para aplicar ' + $initial + ' MB de pagefile con margen de seguridad. No se modifica el pagefile actual.')
        }
        elseif ($freeMB -lt ($maximum + $reserveMB)) {
            $maxFit = [int][Math]::Floor($freeMB - $reserveMB)
            if ($maxFit -lt $initial) { $maxFit = $initial }
            $maximum = $maxFit
            $adjustedForSpace = $true
            $reason = $reason + ' El máximo se ajustó a ' + $maximum + ' MB por el espacio libre disponible.'
        }
    }

    return (New-Object PSObject -Property @{
        InitialMB = [int]$initial
        MaximumMB = [int]$maximum
        Profile = $profile
        Reason = $reason
        Allowed = $allowed
        SkipReason = $skipReason
        AdjustedForSpace = $adjustedForSpace
        RamMB = $RamMB
        DiskSizeGB = $DiskSizeGB
        FreeSpaceGB = $FreeSpaceGB
        StorageType = $StorageType
    })
}
