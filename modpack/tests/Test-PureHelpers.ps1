#requires -Version 2.0
<#
.SYNOPSIS
    Pruebas de host (Windows PowerShell 5.1) para helpers puros y operaciones
    inocuas del ModPack. No instala software ni modifica firewall, registro del
    sistema, servicios ni red. Los archivos temporales se crean dentro de
    modpack\tests\.tmp y se eliminan al finalizar.
#>
param()

$ErrorActionPreference = 'Stop'
$testsDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$modpackRoot = Split-Path -Parent $testsDir
. (Join-Path $modpackRoot 'lib\Revival.Common.ps1')
. (Join-Path $modpackRoot 'lib\Revival.Hardware.ps1')
. (Join-Path $modpackRoot 'lib\Revival.ModernApps.ps1')

$script:Passed = 0
$script:Failed = 0
$script:Failures = @()

function Assert-True {
    param([bool]$Condition, [string]$Name)
    if ($Condition) {
        $script:Passed++
        Write-Output ('PASS: ' + $Name)
    }
    else {
        $script:Failed++
        $script:Failures += $Name
        Write-Output ('FAIL: ' + $Name)
    }
}

function Assert-Equal {
    param([object]$Actual, [object]$Expected, [string]$Name)
    $ok = ($Actual -eq $Expected)
    if (-not $ok) {
        Assert-True $false ($Name + ' (esperado=' + [string]$Expected + '; actual=' + [string]$Actual + ')')
    }
    else {
        Assert-True $true $Name
    }
}

$tmpDir = Join-Path $testsDir '.tmp'
if (Test-Path -LiteralPath $tmpDir) { Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue }
[void][System.IO.Directory]::CreateDirectory($tmpDir)
$env:WIN7_REVIVAL_LOG_DIR = Join-Path $testsDir '.logs'

try {
    Write-Output ('Host PowerShell: ' + $PSVersionTable.PSVersion.ToString())
    Write-Output ('Raíz ModPack detectada: ' + (Get-RevivalRoot))
    Assert-Equal (Get-RevivalRoot) $modpackRoot 'Get-RevivalRoot apunta a la raíz del ModPack'

    # Configuración y catálogo
    $settings = Get-RevivalSettings
    Assert-Equal $settings['dnsProvider'] 'Quad9' 'Config default/actual: dnsProvider'
    Assert-Equal $settings['defaultBrowser'] 'Supermium' 'Config default/actual: defaultBrowser'
    Assert-Equal $settings['enableExperimentalOneCoreApi'] $false 'One-Core-API desactivado por defecto'
    Assert-Equal $settings['includeLibreOffice'] $false 'LibreOffice desactivado por defecto'
    $catalog = Get-RevivalAppCatalog
    Assert-True $catalog.Loaded ('Catálogo cargado sin error: ' + $catalog.Error)
    Assert-True (@($catalog.Apps).Length -ge 16) ('Catálogo contiene al menos 16 apps (' + @($catalog.Apps).Length + ')')
    $requiredIds = @('vcredist-aio', 'dotnet48', 'wmf51', 'directx-jun2010', 'vxkex-next', 'lav-filters', 'mesa3d', 'supermium', 'r3dfox', '7zip', 'sumatrapdf', 'mpc-hc', 'libreoffice', 'one-core-api', 'simplewall', '0patch-agent')
    foreach ($id in $requiredIds) {
        $a = Get-RevivalAppById -Catalog $catalog -AppId $id
        Assert-True ($null -ne $a) ('App en catálogo: ' + $id)
    }
    $swApp = Get-RevivalAppById -Catalog $catalog -AppId 'simplewall'
    Assert-Equal ([string]$swApp.silentArgs) '/S' 'Simplewall usa /S (NSIS) del catálogo'
    $vxkexApp = Get-RevivalAppById -Catalog $catalog -AppId 'vxkex-next'
    Assert-Equal ([string]$vxkexApp.silentArgs) '/SILENTUNATTEND' 'VxKex-NEXT usa /SILENTUNATTEND del instalador real'
    $msuApp = Get-RevivalAppById -Catalog $catalog -AppId 'wmf51'
    Assert-Equal ([string]$msuApp.installerType) 'msu' 'WMF 5.1 es MSU'
    $oneApp = Get-RevivalAppById -Catalog $catalog -AppId 'one-core-api'
    Assert-Equal ([string]$oneApp.optionalByConfig) 'enableExperimentalOneCoreApi' 'One-Core-API depende del flag experimental'

    # Planes de pagefile
    $p = Get-RevivalPageFilePlan -RamMB 2048 -DiskSizeGB 32 -FreeSpaceGB 10 -StorageType 'eMMC'
    Assert-True ($p.Allowed -and $p.InitialMB -eq 1024 -and $p.MaximumMB -eq 2048) 'Pagefile eMMC <=32 GB: 1024/2048'
    $p = Get-RevivalPageFilePlan -RamMB 4096 -DiskSizeGB 500 -FreeSpaceGB 100 -StorageType 'HDD'
    Assert-True ($p.Allowed -and $p.InitialMB -eq 2048 -and $p.MaximumMB -eq 4096) 'Pagefile HDD >32 GB con 4 GB RAM: 2048/4096'
    $p = Get-RevivalPageFilePlan -RamMB 2048 -DiskSizeGB 500 -FreeSpaceGB 100 -StorageType 'SSD'
    Assert-True ($p.Allowed -and $p.InitialMB -eq 2048 -and $p.MaximumMB -eq 4096) 'Pagefile SSD >32 GB con 2 GB RAM: 2048/4096'
    $p = Get-RevivalPageFilePlan -RamMB 8192 -DiskSizeGB 500 -FreeSpaceGB 100 -StorageType 'SSD'
    Assert-True ($p.Allowed -and $p.InitialMB -eq 2048 -and $p.MaximumMB -eq 4096) 'Pagefile >4-8 GB RAM: escalado conservador 2048/4096'
    $p = Get-RevivalPageFilePlan -RamMB 16384 -DiskSizeGB 500 -FreeSpaceGB 100 -StorageType 'NVMe'
    Assert-True ($p.Allowed -and $p.InitialMB -eq 4096 -and $p.MaximumMB -eq 6144) 'Pagefile 8-16 GB RAM: 4096/6144'
    $p = Get-RevivalPageFilePlan -RamMB 32768 -DiskSizeGB 500 -FreeSpaceGB 100 -StorageType 'NVMe'
    Assert-True ($p.Allowed -and $p.InitialMB -eq 4096 -and $p.MaximumMB -eq 8192) 'Pagefile >16 GB RAM: 4096/8192'
    $p = Get-RevivalPageFilePlan -RamMB 4096 -DiskSizeGB 32 -FreeSpaceGB 0.5 -StorageType 'eMMC'
    Assert-True ((-not $p.Allowed) -and $p.SkipReason -like '*Espacio libre insuficiente*') 'Pagefile no se aplica si el disco está demasiado lleno'
    $p = Get-RevivalPageFilePlan -RamMB 4096 -DiskSizeGB 500 -FreeSpaceGB 3 -StorageType 'SSD'
    Assert-True ($p.Allowed -and $p.InitialMB -eq 2048 -and $p.MaximumMB -eq 2816 -and $p.AdjustedForSpace) 'Pagefile reduce el máximo si el espacio libre es limitado'

    # Clasificación de almacenamiento (regla Unknown para SSD SATA sin pista)
    $c = Get-RevivalStorageClassification -Model 'WDC WD5000AAKX-00ERMA0' -InterfaceType 'IDE' -MediaType 'Fixed hard disk media' -PhysicalDiskAvailable $false
    Assert-Equal $c.Type 'Unknown' 'SSD/HDD SATA sin pista fiable devuelve Unknown'
    Assert-True ($c.Reason -like '*MSFT_PhysicalDisk*') 'Unknown explica la falta de MSFT_PhysicalDisk'
    Assert-True (-not $c.ShouldOptimizeFlash) 'Unknown no aplica optimizaciones flash'
    $c = Get-RevivalStorageClassification -Model 'Samsung SSD 860 EVO 500GB' -InterfaceType 'IDE' -MediaType 'Fixed hard disk media' -PhysicalDiskAvailable $false
    Assert-Equal $c.Type 'SSD' 'Modelo con SSD explícito se clasifica como SSD con pista de nombre'
    Assert-True ((-not $c.Reliable) -and $c.ShouldOptimizeFlash) 'SSD por nombre se marca no confirmado pero permite ajustes flash'
    $c = Get-RevivalStorageClassification -Model 'WDC WD10EZEX 7200 RPM' -InterfaceType 'IDE' -PhysicalDiskAvailable $false
    Assert-Equal $c.Type 'HDD' 'Modelo con RPM se clasifica como HDD'
    Assert-True (-not $c.ShouldOptimizeFlash) 'HDD no recibe optimizaciones flash'
    $c = Get-RevivalStorageClassification -Model 'Disco genérico' -InterfaceType 'IDE' -PhysicalDiskAvailable $true -PhysicalMediaType 4 -PhysicalBusType 11
    Assert-True ($c.Type -eq 'SSD' -and $c.Reliable -and $c.ShouldOptimizeFlash) 'MSFT_PhysicalDisk MediaType=4 confirma SSD'
    $c = Get-RevivalStorageClassification -Model 'Disco genérico' -InterfaceType 'IDE' -PhysicalDiskAvailable $true -PhysicalMediaType 3 -PhysicalBusType 11
    Assert-True ($c.Type -eq 'HDD' -and $c.Reliable -and (-not $c.ShouldOptimizeFlash)) 'MSFT_PhysicalDisk MediaType=3 confirma HDD'
    $c = Get-RevivalStorageClassification -Model 'Samsung MZVLB512 NVMe' -InterfaceType 'SCSI' -PhysicalDiskAvailable $false
    Assert-True ($c.Type -eq 'NVMe' -and $c.ShouldOptimizeFlash) 'Modelo NVMe se clasifica como NVMe'
    $c = Get-RevivalStorageClassification -Model 'eMMC 32GB' -InterfaceType 'SD' -PhysicalDiskAvailable $false
    Assert-Equal $c.Type 'eMMC' 'eMMC detectado por modelo/interfaz'
    $c = Get-RevivalStorageClassification -Model 'SDHC Card' -InterfaceType 'SD' -PhysicalDiskAvailable $false
    Assert-Equal $c.Type 'SD' 'Tarjeta SD detectada por interfaz'
    $c = Get-RevivalStorageClassification -Model 'USB Flash Drive' -InterfaceType 'USB' -PhysicalDiskAvailable $false
    Assert-Equal $c.Type 'USB' 'USB detectado por interfaz'

    # PE
    $peFile = Join-Path $tmpDir 'fake_x64.exe'
    $bytes = New-Object byte[] 256
    $bytes[0] = 0x4D; $bytes[1] = 0x5A
    [BitConverter]::GetBytes([int]0x80).CopyTo($bytes, 0x3C)
    [BitConverter]::GetBytes([uint32]0x00004550).CopyTo($bytes, 0x80)
    [BitConverter]::GetBytes([uint16]0x8664).CopyTo($bytes, 0x84)
    [System.IO.File]::WriteAllBytes($peFile, $bytes)
    Assert-Equal (Get-RevivalPEArchitecture -Path $peFile) 'x64' 'PE x64 detectado por cabecera'
    [BitConverter]::GetBytes([uint16]0x014C).CopyTo($bytes, 0x84)
    [System.IO.File]::WriteAllBytes($peFile, $bytes)
    Assert-Equal (Get-RevivalPEArchitecture -Path $peFile) 'x86' 'PE x86 detectado por cabecera'
    $notPe = Join-Path $tmpDir 'not_pe.txt'
    [System.IO.File]::WriteAllText($notPe, 'hola')
    Assert-Equal (Get-RevivalPEArchitecture -Path $notPe) 'Unknown' 'Archivo no PE devuelve Unknown'

    # SHA-256 vector conocido
    $abcFile = Join-Path $tmpDir 'abc.txt'
    [System.IO.File]::WriteAllText($abcFile, 'abc', [System.Text.Encoding]::ASCII)
    Assert-Equal (Get-RevivalFileSha256 -Path $abcFile) 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad' 'SHA-256 de "abc"'
    Assert-True (Test-RevivalSha256Hex -Value ('A' * 64)) 'SHA-256 hexadecimal de 64 caracteres aceptado'
    Assert-True (-not (Test-RevivalSha256Hex -Value 'abc')) 'SHA-256 inválido rechazado'

    # Descarga: rechazo antes de red si el hash es inválido o la URL no es HTTPS
    $downloadRejected = $false
    try { [void](Invoke-RevivalDownload -Uri 'http://example.invalid/x.exe' -Destination (Join-Path $tmpDir 'x.exe') -Sha256 ('a' * 64)) } catch { $downloadRejected = $true }
    Assert-True $downloadRejected 'Descarga rechazada si la URL no es HTTPS'
    $downloadRejected = $false
    try { [void](Invoke-RevivalDownload -Uri 'https://example.invalid/x.exe' -Destination (Join-Path $tmpDir 'x.exe') -Sha256 'no-es-hash') } catch { $downloadRejected = $true }
    Assert-True $downloadRejected 'Descarga rechazada si SHA-256 no es válido'

    # Estados de la tienda con app sintética
    $fake = New-Object PSObject -Property @{
        id = 'fake-app'; name = 'Fake'; level = 9; category = ''; description = ''
        visibleInStore = $true; installerType = 'exe'; silentArgs = ''; languagePackArgs = ''
        payloadPatterns = @('patron-que-no-existe-12345-*.exe'); languagePackPatterns = @(); excludePatterns = @()
        requiresReboot = $false; requiresAdmin = $true; alternativeGroup = ''; optionalByConfig = ''
        downloadUrl = ''; sha256 = ''; manualHint = ''; homepage = ''; successExitCodes = @()
        browserEngine = ''; downloadFileName = ''; raw = $null
    }
    $st = Get-RevivalAppUiStatus -App $fake -Settings $settings
    Assert-True ($st.State -eq 'absent' -and (-not $st.CanInstall)) 'Estado ausente sin payload ni URL'
    $fake.downloadUrl = 'https://example.invalid/x.exe'
    $st = Get-RevivalAppUiStatus -App $fake -Settings $settings
    Assert-True ($st.State -eq 'download-manual' -and (-not $st.CanInstall)) 'URL sin SHA-256 queda como descarga manual, no instalable'
    $fake.sha256 = ('b' * 64)
    $st = Get-RevivalAppUiStatus -App $fake -Settings $settings
    Assert-True ($st.State -eq 'download-verified' -and $st.CanInstall) 'URL HTTPS + SHA-256 válido queda como descarga verificable'
    $fake.optionalByConfig = 'enableExperimentalOneCoreApi'
    $st = Get-RevivalAppUiStatus -App $fake -Settings $settings
    Assert-Equal $st.State 'disabled' 'App con opción experimental desactivada queda disabled'

    # Proceso: captura de salida, códigos de éxito/reboot y timeout
    $psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $r = Invoke-RevivalProcess -FilePath $psExe -Arguments '-NoProfile -Command "Write-Output HOLA; exit 3010"' -TimeoutSeconds 20
    Assert-True ($r.Success -and $r.ExitCode -eq 3010 -and $r.RebootRequired -and (@($r.Output) -contains 'HOLA')) 'Proceso con código 3010 es éxito y marca reboot pendiente capturando salida'
    $r = Invoke-RevivalProcess -FilePath $psExe -Arguments '-NoProfile -Command "Write-Output ERROR; exit 7"' -TimeoutSeconds 20
    Assert-True ((-not $r.Success) -and $r.ExitCode -eq 7 -and (@($r.Output) -contains 'ERROR')) 'Código 7 no es éxito'
    $r = Invoke-RevivalProcess -FilePath $psExe -Arguments '-NoProfile -Command "Start-Sleep -Seconds 5"' -TimeoutSeconds 1
    Assert-True ($r.TimedOut -and $r.ExitCode -eq 124) 'Timeout de proceso se marca y termina el hijo'

    # Acceso directo .lnk y bit RunAsUser
    $lnk = Join-Path $tmpDir 'prueba.lnk'
    $ok = New-RevivalShortcut -Path $lnk -TargetPath $psExe -Arguments '-NoProfile -Command "exit 0"' -WorkingDirectory $tmpDir -Description 'Prueba' -IconLocation ($psExe + ',0') -RunAsAdmin
    Assert-True ($ok -and (Test-Path -LiteralPath $lnk) -and (Get-RevivalShortcutRunAsAdminFlag -Path $lnk)) 'New-RevivalShortcut crea .lnk y activa RunAsUser'
    $lnk2 = Join-Path $tmpDir 'prueba_normal.lnk'
    $ok = New-RevivalShortcut -Path $lnk2 -TargetPath $psExe -Arguments '' -WorkingDirectory $tmpDir -Description 'Prueba normal'
    Assert-True ($ok -and (-not (Get-RevivalShortcutRunAsAdminFlag -Path $lnk2))) 'Acceso directo normal no lleva RunAsUser'

    # Plataforma / reboot (sólo lectura)
    $plat = Get-RevivalPlatformInfo
    Assert-True ($plat -ne $null -and -not [string]::IsNullOrEmpty($plat.Summary)) 'Get-RevivalPlatformInfo devuelve resumen'
    $pending = Test-RevivalRebootPending
    Assert-True ($pending -is [bool]) 'Test-RevivalRebootPending devuelve booleano'
}
catch {
    $script:Failed++
    $script:Failures += ('Excepción no controlada: ' + $_.Exception.Message)
    Write-Output ('FAIL EXCEPCIÓN: ' + $_.Exception.Message)
    Write-Output $_.ScriptStackTrace
}
finally {
    if (Test-Path -LiteralPath $tmpDir) { try { Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue } catch { } }
}

Write-Output ''
Write-Output ('Resultado: ' + $script:Passed + ' PASS, ' + $script:Failed + ' FAIL.')
if ($script:Failed -gt 0) {
    foreach ($f in $script:Failures) { Write-Output ('  - ' + $f) }
    exit 1
}
exit 0
