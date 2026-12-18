#requires -Version 3.0
<#
.SYNOPSIS
    FASE 7: confirma los montajes, exporta install.wim, protege el limite FAT32 y compila la ISO Core.
.DESCRIPTION
    Requiere privilegios de Administrador y un work\build_state.json generado por las fases previas.
    Orden de operaciones:
      1. Preflight sin efectos destructivos (autounattend, core_postinstall, oscdimg, montajes).
      2. Copia autounattend.xml a la raiz del medio y core_postinstall\* a Windows\Setup\Scripts.
      3. Desmonta los tres WIM con /Commit (una sola vez; un fallo no se oculta ni se reintenta con /Discard).
      4. Exporta install.wim con /Compress:max, lo reemplaza y, si supera maxWimSizeMB, lo divide con /Split-Image.
      5. Compila la ISO dual BIOS+UEFI con oscdimg, genera SHA256SUMS.txt y BUILD_REPORT.md y actualiza el state.
    Si state.updatesComplete no existe o es false se aborta salvo -AllowIncomplete; en ese caso el reporte
    marca explicitamente el artefacto como de DESARROLLO / NO COMPLETO.
    No ejecuta pruebas en VM. Un resultado tecnico correcto no equivale a un QA funcional aprobado.
.PARAMETER AllowIncomplete
    Permite continuar aunque state.updatesComplete no sea true. Marca el reporte como artefacto de desarrollo.
.PARAMETER AllowOversizeWim
    Si autoSplitWimIfNeeded es false, permite conservar un install.wim mayor que maxWimSizeMB (no FAT32 friendly).
.PARAMETER SkipHashSource
    Omite el SHA-256 de la ISO fuente (los hashes de ISO/ZIP/WIM de salida siempre se calculan).
.PARAMETER KeepExport
    Conserva work\export\install.final.wim despues de copiarlo a sources\install.wim.
.PARAMETER OscdimgPath
    Ruta explicita a oscdimg.exe; si se omite se usa state.tools.oscdimg, REVIVAL_OSCDIMG y config.paths.oscdimg.
.NOTES
    Codigo de salida: 0 si la ISO se compilo; distinto de 0 si fallo cualquier paso obligatorio.
    Un fallo del ZIP del ModPack es una advertencia para la Fase 7 (el ZIP es opcional), no un error fatal.
#>
[CmdletBinding()]
param(
    [switch]$AllowIncomplete,
    [switch]$AllowOversizeWim,
    [switch]$SkipHashSource,
    [switch]$KeepExport,
    [string]$OscdimgPath = ''
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '00_common.ps1')

function Get-OptProp {
    param([object]$Object, [string]$Name, [object]$Default = $null)
    if ($null -eq $Object) { return $Default }
    if ($Object -is [System.Collections.IDictionary]) {
        if ($Object.Contains($Name)) { return $Object[$Name] }
        return $Default
    }
    $prop = $Object.PSObject.Properties[$Name]
    if ($null -ne $prop) { return $prop.Value }
    return $Default
}

function ConvertTo-RevivalBool {
    param([object]$Value)
    if ($null -eq $Value) { return $false }
    if ($Value -is [bool]) { return [bool]$Value }
    if ($Value -is [string]) { return ($Value -match '^(true|1|yes|si)$') }
    return [bool]$Value
}

function Write-Utf8File {
    param([string]$Path, [string]$Content, [switch]$WithBom)
    $parent = Split-Path -Parent $Path
    if ($parent -and -not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
    $enc = New-Object System.Text.UTF8Encoding($WithBom.IsPresent)
    [System.IO.File]::WriteAllText($Path, $Content, $enc)
}

function Write-JsonFile {
    param([string]$Path, [object]$Data)
    $json = $Data | ConvertTo-Json -Depth 14
    Write-Utf8File -Path $Path -Content ($json + [Environment]::NewLine)
}

function Write-JsonFileAtomic {
    param([string]$Path, [object]$Data)
    $parent = Split-Path -Parent $Path
    $tmp = Join-Path $parent ((Split-Path -Leaf $Path) + '.' + $PID + '.tmp')
    Write-JsonFile -Path $tmp -Data $Data
    try {
        if (Test-Path -LiteralPath $Path) {
            [System.IO.File]::Replace($tmp, $Path, $null)
        }
        else {
            Move-Item -LiteralPath $tmp -Destination $Path -Force
        }
    }
    catch {
        if (Test-Path -LiteralPath $tmp) { Move-Item -LiteralPath $tmp -Destination $Path -Force }
    }
    finally {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
    }
}

function Get-RelativePathFromRoot {
    param([string]$RootPath, [string]$Path)
    $r = [System.IO.Path]::GetFullPath($RootPath).TrimEnd('\', '/') + [System.IO.Path]::DirectorySeparatorChar
    $p = [System.IO.Path]::GetFullPath($Path)
    if ($p.StartsWith($r, [System.StringComparison]::OrdinalIgnoreCase)) { return $p.Substring($r.Length) }
    return $p
}

function Format-MB {
    param([long]$Bytes)
    return [math]::Round(($Bytes / 1MB), 2)
}

function Format-RevivalValue {
    param([object]$Value, [int]$Depth = 0)
    if ($null -eq $Value) { return '(null)' }
    if ($Depth -gt 4) { return '(...)' }
    if ($Value -is [string]) { return $Value }
    if ($Value -is [bool]) { if ($Value) { return 'true' } else { return 'false' } }
    if ($Value -is [ValueType]) { return [string]$Value }
    if ($Value -is [System.Collections.IDictionary]) {
        $parts = @()
        foreach ($k in @($Value.Keys)) {
            $parts += ('{0}={1}' -f [string]$k, (Format-RevivalValue -Value $Value[$k] -Depth ($Depth + 1)))
        }
        return ($parts -join '; ')
    }
    if ($Value -is [System.Collections.IEnumerable]) {
        $items = @()
        foreach ($item in $Value) { $items += (Format-RevivalValue -Value $item -Depth ($Depth + 1)) }
        return ($items -join '; ')
    }
    $names = @($Value.PSObject.Properties | Where-Object { $_.MemberType -eq 'NoteProperty' -or $_.MemberType -eq 'Property' } | ForEach-Object { $_.Name })
    if ($names.Count -eq 0) { return [string]$Value }
    $parts = @()
    foreach ($n in $names) { $parts += ('{0}={1}' -f $n, (Format-RevivalValue -Value $Value.$n -Depth ($Depth + 1))) }
    return ($parts -join '; ')
}

function Copy-RevivalDirectoryContents {
    param(
        [Parameter(Mandatory = $true)][string]$SourceDir,
        [Parameter(Mandatory = $true)][string]$DestDir,
        [string]$RelativeBase = ''
    )
    $copied = New-Object System.Collections.Generic.List[string]
    if (-not (Test-Path -LiteralPath $DestDir)) { New-Item -ItemType Directory -Path $DestDir -Force | Out-Null }
    $items = @(Get-ChildItem -LiteralPath $SourceDir -Force -ErrorAction Stop)
    foreach ($item in $items) {
        $rel = $item.Name
        if ($RelativeBase) { $rel = Join-Path $RelativeBase $item.Name }
        if ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
            Write-Log ('Se omite punto de reanalisis en core_postinstall: ' + $rel) 'WARN'
            continue
        }
        $dest = Join-Path $DestDir $item.Name
        if ($item.PSIsContainer) {
            if (-not (Test-Path -LiteralPath $dest)) { New-Item -ItemType Directory -Path $dest -Force | Out-Null }
            $copied.AddRange([string[]]@(Copy-RevivalDirectoryContents -SourceDir $item.FullName -DestDir $dest -RelativeBase $rel))
        }
        else {
            Copy-Item -LiteralPath $item.FullName -Destination $dest -Force
            $copied.Add($rel)
        }
    }
    return @($copied.ToArray())
}

function Convert-TextFileToCrlf {
    param([string]$Path)
    $bytes = [System.IO.File]::ReadAllBytes($Path)
    $hasBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
    $hasUtf16 = ($bytes.Length -ge 2 -and (($bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) -or ($bytes[0] -eq 0xFE -and $bytes[1] -eq 0xFF)))
    if ($hasUtf16) { return $false }
    if ($hasBom) {
        $text = [System.Text.Encoding]::UTF8.GetString($bytes, 3, $bytes.Length - 3)
    }
    else {
        $strict = New-Object System.Text.UTF8Encoding($false, $true)
        try { $text = $strict.GetString($bytes) }
        catch { $text = [System.Text.Encoding]::Default.GetString($bytes); $hasBom = $false }
    }
    $normalized = [System.Text.RegularExpressions.Regex]::Replace($text, '\r\n|\r|\n', "`r`n")
    if ($normalized -ceq $text) { return $false }
    $enc = New-Object System.Text.UTF8Encoding($hasBom)
    $payload = $enc.GetBytes($normalized)
    if ($hasBom) {
        $prefix = [byte[]]@(0xEF, 0xBB, 0xBF)
        $all = New-Object byte[] ($prefix.Length + $payload.Length)
        [Array]::Copy($prefix, 0, $all, 0, $prefix.Length)
        [Array]::Copy($payload, 0, $all, $prefix.Length, $payload.Length)
        [System.IO.File]::WriteAllBytes($Path, $all)
    }
    else {
        [System.IO.File]::WriteAllBytes($Path, $payload)
    }
    return $true
}

function Resolve-OscdimgExecutable {
    param([string]$ExplicitPath, [object]$State, [object]$Config, [string]$RootPath)
    $candidates = New-Object System.Collections.Generic.List[string]
    if (-not [string]::IsNullOrWhiteSpace($ExplicitPath)) { $candidates.Add($ExplicitPath) }
    $stateTools = Get-OptProp $State 'tools' $null
    $fromState = [string](Get-OptProp $stateTools 'oscdimg' '')
    if (-not [string]::IsNullOrWhiteSpace($fromState)) { $candidates.Add($fromState) }
    if (-not [string]::IsNullOrWhiteSpace($env:REVIVAL_OSCDIMG)) { $candidates.Add($env:REVIVAL_OSCDIMG) }
    $cfgPaths = Get-OptProp $Config 'paths' $null
    $fromCfg = [string](Get-OptProp $cfgPaths 'oscdimg' '')
    if (-not [string]::IsNullOrWhiteSpace($fromCfg)) { $candidates.Add($fromCfg) }
    $adk = [string](Get-OptProp $cfgPaths 'adkDeploymentTools' '')
    if (-not [string]::IsNullOrWhiteSpace($adk)) {
        $candidates.Add((Join-Path $adk 'Oscdimg\oscdimg.exe'))
        $candidates.Add((Join-Path $adk 'oscdimg.exe'))
    }
    $candidates.Add((Join-Path $env:ProgramFiles 'Windows Kits\10\Assessment and Deployment Kit\Deployment Tools\amd64\Oscdimg\oscdimg.exe'))
    foreach ($candidate in $candidates) {
        if ([string]::IsNullOrWhiteSpace($candidate)) { continue }
        $full = $candidate
        if (-not [System.IO.Path]::IsPathRooted($full)) { $full = Join-Path $RootPath $full }
        try { $full = [System.IO.Path]::GetFullPath($full) } catch { continue }
        if (Test-Path -LiteralPath $full -PathType Leaf) { return $full }
    }
    $cmd = Get-Command 'oscdimg.exe' -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    return ''
}

# ---------------------------------------------------------------------------
# Inicio
# ---------------------------------------------------------------------------
$root = Get-RevivalRoot
Initialize-RevivalLog -Name '07_build_iso' | Out-Null
Write-SectionBanner 'FASE 7 - Compilacion de la ISO Core x64 (BIOS + UEFI) y cierre del reporte'
$stage = 'inicio'

try {
    Assert-Administrator -Reason 'La Fase 7 confirma montajes WIM con DISM y compila la ISO; ejecute PowerShell como Administrador.'
    $cfg = Get-RevivalConfig
    if ([string](Get-OptProp $cfg 'architecture' '') -ne 'amd64') { throw ('La configuracion debe declarar architecture=amd64; se leyo: ' + [string](Get-OptProp $cfg 'architecture' '(ausente)')) }

    $workRoot = Join-Path $root 'work'
    $statePath = Join-Path $workRoot 'build_state.json'
    if (-not (Test-Path -LiteralPath $statePath -PathType Leaf)) {
        throw ('No existe ' + $statePath + '. Ejecute las fases previas (01_prepare_env y las fases 02-05) antes de compilar la ISO.')
    }
    $state = Read-RevivalJson -Path $statePath
    $statePaths = Get-OptProp $state 'paths' $null
    $isoDir = [string](Get-OptProp $statePaths 'isoExtracted' (Join-Path $workRoot 'iso_extracted'))
    $mountInstall = [string](Get-OptProp $statePaths 'mountInstall' (Join-Path $workRoot 'mount_install'))
    $mountBoot1 = [string](Get-OptProp $statePaths 'mountBoot1' (Join-Path $workRoot 'mount_boot1'))
    $mountBoot2 = [string](Get-OptProp $statePaths 'mountBoot2' (Join-Path $workRoot 'mount_boot2'))
    $installWim = [string](Get-OptProp $statePaths 'installWim' (Join-Path $isoDir 'sources\install.wim'))
    $bootWim = [string](Get-OptProp $statePaths 'bootWim' (Join-Path $isoDir 'sources\boot.wim'))
    $sourcesDir = Join-Path $isoDir 'sources'
    $outputDir = Join-Path $root 'output'
    $outputIso = Join-Path $outputDir 'Win7_x64_Revival_Core.iso'
    $reportPath = Join-Path $outputDir 'BUILD_REPORT.md'
    $checksumPath = Join-Path $outputDir 'SHA256SUMS.txt'
    $modpackZip = Join-Path $outputDir 'Win7_x64_Revival_ModPack.zip'
    $modpackManifestPath = Join-Path $outputDir 'MODPACK_MANIFEST.json'

    $completedPhasesBefore = @()
    $rawPhases = Get-OptProp $state 'completedPhases' $null
    if ($null -ne $rawPhases) { $completedPhasesBefore = @($rawPhases | ForEach-Object { [string]$_ }) }
    $phaseBefore = [string](Get-OptProp $state 'phase' '')
    $missingMandatory = @()
    foreach ($requiredPhase in @('prepare', 'updates', 'drivers', 'optimize', 'hardening')) {
        if (-not (($completedPhasesBefore | ForEach-Object { [string]$_ }) -contains $requiredPhase)) { $missingMandatory += $requiredPhase }
    }
    if ($missingMandatory.Count -gt 0 -or $phaseBefore -ne 'hardened') {
        throw ('No se compila la ISO Core: faltan fases obligatorias o el estado no es final. phase actual="' + $phaseBefore + '"; completedPhases=[' + ($completedPhasesBefore -join ', ') + ']; faltan=[' + ($missingMandatory -join ', ') + ']. Ejecute el flujo completo 01->02->03->04->05; -AllowIncomplete no autoriza omitir fases, solo documenta resultados degradados.')
    }

    # --- Estado de actualizaciones: no se asume completo --------------------
    $updatesProp = $state.PSObject.Properties['updatesComplete']
    $updatesDeclared = ($null -ne $updatesProp)
    $updatesComplete = $false
    if ($updatesDeclared) { $updatesComplete = ConvertTo-RevivalBool -Value $updatesProp.Value }
    $incompleteReasons = New-Object System.Collections.Generic.List[string]
    if (-not $updatesDeclared) {
        $incompleteReasons.Add('state.updatesComplete no existe; no se puede confirmar que las actualizaciones se aplicaran completas.')
    }
    elseif (-not $updatesComplete) {
        $incompleteReasons.Add('state.updatesComplete es false; las actualizaciones no se aplicaron completas (p. ej. -SkipSimplix u otro fallo).')
    }
    if ($incompleteReasons.Count -gt 0 -and -not $AllowIncomplete) {
        throw ('No se permite compilar el artefacto final: ' + ($incompleteReasons -join ' ') + ' Ejecute las actualizaciones correctamente o repita con -AllowIncomplete para generar un artefacto de desarrollo/QA marcado como NO COMPLETO.')
    }
    $qaIncomplete = ($AllowIncomplete.IsPresent -or -not $updatesComplete)
    if ($qaIncomplete) {
        Write-Log ('Artefacto de desarrollo/NO completo: ' + ($incompleteReasons -join ' ')) 'WARN'
    }

    $preflightChecks = New-Object System.Collections.Generic.List[object]
    function Add-Check {
        param([string]$Name, [string]$Result, [string]$Detail = '')
        $preflightChecks.Add([ordered]@{ check = $Name; result = $Result; detail = $Detail })
    }

    # --- Preflight 1: montajes y archivos base -------------------------------
    $stage = 'preflight'
    Write-Log 'Comprobando montajes WIM y archivos base...' 'STEP'
    $mountMap = [ordered]@{ install = $mountInstall; boot1 = $mountBoot1; boot2 = $mountBoot2 }
    foreach ($key in @($mountMap.Keys)) {
        $dir = [string]$mountMap[$key]
        if (-not (Test-Path -LiteralPath $dir -PathType Container)) { throw ('No existe el directorio de montaje ' + $key + ': ' + $dir + '. Ejecute 01_prepare_env.ps1 y las fases previas.') }
        $childCount = @(Get-ChildItem -LiteralPath $dir -Force -ErrorAction SilentlyContinue).Count
        if ($childCount -eq 0) { throw ('El directorio de montaje ' + $key + ' esta vacio: ' + $dir + '. El WIM no parece montado; ejecute 01_prepare_env.ps1.') }
        Add-Check ('Montaje ' + $key) 'OK' ($dir + ' (' + $childCount + ' entradas)')
    }
    foreach ($requiredPath in @($installWim, $bootWim)) {
        if (-not (Test-Path -LiteralPath $requiredPath -PathType Leaf)) { throw ('No existe la imagen WIM esperada: ' + $requiredPath) }
    }
    if (-not (Test-Path -LiteralPath $isoDir -PathType Container)) { throw ('No existe el medio extraido: ' + $isoDir) }
    if (-not (Test-Path -LiteralPath $sourcesDir -PathType Container)) { throw ('No existe ' + $sourcesDir) }
    $dismExe = Get-DismExecutable
    if (-not $dismExe) { throw 'No se encontro dism.exe para exportar y dividir la imagen.' }
    Write-Log ('DISM: ' + $dismExe) 'INFO'

    # --- Preflight 2: autounattend ------------------------------------------
    $unattendSrc = Join-Path $workRoot 'autounattend.xml'
    if (-not (Test-Path -LiteralPath $unattendSrc -PathType Leaf)) { throw ('No existe ' + $unattendSrc + '. La Fase 1 debe generar autounattend.xml (no use -SkipUnattend).') }
    $unattendText = [System.IO.File]::ReadAllText($unattendSrc)
    if ($unattendText -notmatch '<unattend') { throw ('El archivo ' + $unattendSrc + ' no parece un autounattend.xml valido.') }
    if ($unattendText -match '\{\{[A-Z_]+\}\}') { throw ('El autounattend.xml aun contiene marcadores {{...}} sin sustituir: ' + $unattendSrc) }
    $unattendDst = Join-Path $isoDir 'autounattend.xml'
    Copy-Item -LiteralPath $unattendSrc -Destination $unattendDst -Force
    if (-not (Test-Path -LiteralPath $unattendDst -PathType Leaf)) { throw ('No se pudo copiar autounattend.xml a la raiz del medio: ' + $unattendDst) }
    Add-Check 'autounattend.xml' 'OK' ('work\autounattend.xml -> raiz del medio (modo ' + [string](Get-OptProp $cfg 'unattendMode' '(no declarado)') + ')')
    Write-Log ('autounattend.xml copiado a la raiz del medio: ' + $unattendDst) 'OK'

    # --- Preflight 3: core_postinstall -> Windows\Setup\Scripts --------------
    $coreDir = Join-Path $root 'core_postinstall'
    $setupSrc = Join-Path $coreDir 'SetupComplete.cmd'
    if (-not (Test-Path -LiteralPath $coreDir -PathType Container)) { throw ('No existe el directorio ' + $coreDir + ' con SetupComplete.cmd.') }
    if (-not (Test-Path -LiteralPath $setupSrc -PathType Leaf)) { throw ('No existe ' + $setupSrc + '. No se inventa un SetupComplete.cmd sustituto.') }
    if ((Get-Item -LiteralPath $setupSrc).Length -le 0) { throw ('El archivo ' + $setupSrc + ' esta vacio.') }
    $scriptsDir = Join-Path $mountInstall 'Windows\Setup\Scripts'
    if (-not (Test-Path -LiteralPath $scriptsDir -PathType Container)) { New-Item -ItemType Directory -Path $scriptsDir -Force | Out-Null }
    $existingSetup = Join-Path $scriptsDir 'SetupComplete.cmd'
    $setupBackup = ''
    if (Test-Path -LiteralPath $existingSetup -PathType Leaf) {
        $srcHash = Get-RevivalFileHash -Path $setupSrc
        $existingHash = Get-RevivalFileHash -Path $existingSetup
        if ($existingHash -ne $srcHash) {
            $backupDir = Join-Path $workRoot 'backups\core_postinstall'
            if (-not (Test-Path -LiteralPath $backupDir)) { New-Item -ItemType Directory -Path $backupDir -Force | Out-Null }
            $candidate = Join-Path $backupDir 'SetupComplete.cmd'
            if (Test-Path -LiteralPath $candidate) {
                $candidate = Join-Path $backupDir ('SetupComplete.' + (Get-RevivalTimestamp) + '.' + $PID + '.bak.cmd')
            }
            Copy-Item -LiteralPath $existingSetup -Destination $candidate -Force
            $setupBackup = $candidate
            Write-Log ('SetupComplete.cmd preexistente respaldado en: ' + $candidate) 'INFO'
        }
        else {
            Write-Log 'SetupComplete.cmd del montaje ya coincide con core_postinstall; no se crea otro respaldo.' 'INFO'
        }
    }
    $copiedCore = @(Copy-RevivalDirectoryContents -SourceDir $coreDir -DestDir $scriptsDir)
    # cfg.modpack.autoDetectOnUsbAfterInstall controla la oferta RunOnce del ModPack.
    # Los scripts de certificados, tareas y verificacion siempre se copian; si la
    # deteccion esta desactivada se retiran del montaje los dos unicos archivos que
    # participan en la oferta y SetupComplete.cmd no registra nada.
    $promptAutoDetect = $true
    $modpackCfg = Get-OptProp $cfg 'modpack' $null
    if ($null -ne $modpackCfg) {
        $autoProp = Get-OptProp $modpackCfg 'autoDetectOnUsbAfterInstall' $true
        $promptAutoDetect = ConvertTo-RevivalBool -Value $autoProp
    }
    $promptFiles = @('Invoke-RevivalModPack.ps1', 'Prompt-ModPack.cmd')
    if (-not $promptAutoDetect) {
        foreach ($promptFile in $promptFiles) {
            $promptTarget = Join-Path $scriptsDir $promptFile
            if (Test-Path -LiteralPath $promptTarget -PathType Leaf) { Remove-Item -LiteralPath $promptTarget -Force }
        }
        $copiedCore = @($copiedCore | Where-Object { $promptFiles -notcontains $_ })
        Write-Log 'cfg.modpack.autoDetectOnUsbAfterInstall=false: no se instala la oferta RunOnce del ModPack en el Core.' 'INFO'
    }
    $crlfNormalized = New-Object System.Collections.Generic.List[string]
    foreach ($rel in $copiedCore) {
        if ($rel -match '\.(cmd|bat)$') {
            $destFile = Join-Path $scriptsDir $rel
            if (Convert-TextFileToCrlf -Path $destFile) { $crlfNormalized.Add($rel) }
        }
    }
    $injectedSetup = Join-Path $scriptsDir 'SetupComplete.cmd'
    if (-not (Test-Path -LiteralPath $injectedSetup -PathType Leaf)) { throw ('No se pudo copiar SetupComplete.cmd al montaje: ' + $injectedSetup) }
    Add-Check 'core_postinstall' 'OK' ($copiedCore.Count.ToString() + ' archivo(s) -> Windows\Setup\Scripts; oferta ModPack autoDetect=' + [string]$promptAutoDetect + '; CRLF normalizado en ' + $crlfNormalized.Count.ToString() + ' script(s) .cmd/.bat' + $(if ($setupBackup) { '; respaldo: ' + $setupBackup } else { '' }))
    Write-Log ('core_postinstall copiado al montaje de install.wim (' + $copiedCore.Count + ' archivos): ' + ($copiedCore -join ', ')) 'OK'

    # --- Preflight 4: oscdimg y archivos de arranque -------------------------
    $oscdimg = Resolve-OscdimgExecutable -ExplicitPath $OscdimgPath -State $state -Config $cfg -RootPath $root
    if (-not $oscdimg) { throw 'No se encontro oscdimg.exe. Configure paths.oscdimg / state.tools.oscdimg / REVIVAL_OSCDIMG o pase -OscdimgPath.' }
    $sig = Get-AuthenticodeSignature -LiteralPath $oscdimg
    if ($sig.Status -ne 'Valid') { throw ('oscdimg.exe no tiene firma Authenticode valida: ' + $oscdimg + ' (' + $sig.Status + ').') }
    if ($null -eq $sig.SignerCertificate -or $sig.SignerCertificate.Subject -notmatch 'Microsoft Corporation') {
        throw ('oscdimg.exe no esta firmado por Microsoft Corporation: ' + $oscdimg)
    }
    $oscVersion = [string](Get-Item -LiteralPath $oscdimg).VersionInfo.FileVersion
    $etfsboot = Join-Path $isoDir 'boot\etfsboot.com'
    $efisys = Join-Path $isoDir 'efi\microsoft\boot\efisys.bin'
    foreach ($bootFile in @($etfsboot, $efisys)) {
        if (-not (Test-Path -LiteralPath $bootFile -PathType Leaf)) { throw ('Falta un archivo de arranque para la ISO dual BIOS+UEFI: ' + $bootFile) }
    }
    Add-Check 'oscdimg.exe' 'OK' ($oscdimg + ' | version ' + $oscVersion + ' | firma ' + $sig.Status + ' | ' + $sig.SignerCertificate.Subject)
    Add-Check 'Archivos de arranque' 'OK' 'boot\etfsboot.com y efi\microsoft\boot\efisys.bin presentes'
    Write-Log ('oscdimg: ' + $oscdimg + ' (version ' + $oscVersion + ', firma valida de Microsoft)') 'OK'

    # --- testsigning-2026-12-18: drivers de la comunidad sin firma (variante "Moderna") ----------------------
    # Con allowTestSignedDrivers=true se activa el modo de prueba de firmas en:
    #   1) el BCD del medio (boot\bcd para BIOS y efi\microsoft\boot\bcd para UEFI) -> el instalador carga xHCI/NVMe modificados;
    #   2) la plantilla BCD de install.wim (Windows\System32\config\BCD-Template) -> el sistema instalado arranca con ellos.
    # Por defecto (false) no se toca nada y la ISO queda solo con drivers firmados (variante "Estandar").
    $testSigning = ConvertTo-RevivalBool -Value (Get-OptProp $cfg 'allowTestSignedDrivers' $false)
    if ($testSigning) {
        $bcdeditExe = Join-Path $env:SystemRoot 'System32\bcdedit.exe'
        $bcdTargets = @(
            @{ Store = (Join-Path $isoDir 'boot\bcd'); Id = '{default}'; Label = 'BCD BIOS del medio' },
            @{ Store = (Join-Path $isoDir 'efi\microsoft\boot\bcd'); Id = '{default}'; Label = 'BCD UEFI del medio' },
            @{ Store = (Join-Path $mountInstall 'Windows\System32\config\BCD-Template'); Id = '{bootloadersettings}'; Label = 'Plantilla BCD de install.wim' }
        )
        foreach ($t in $bcdTargets) {
            if (-not (Test-Path -LiteralPath $t.Store -PathType Leaf)) { throw ('allowTestSignedDrivers=true pero no existe ' + $t.Label + ': ' + $t.Store) }
            $bres = Invoke-NativeCommand -FilePath $bcdeditExe -Arguments @('/store', $t.Store, '/set', $t.Id, 'testsigning', 'on')
            if ($bres.ExitCode -ne 0) { throw ('bcdedit no pudo activar testsigning en ' + $t.Label + ': ' + ($bres.Output -join ' | ')) }
            Write-Log ('testsigning activado en ' + $t.Label + ' (' + $t.Id + ').') 'OK'
        }
        Add-Check 'Modo de prueba de firmas' 'OK' 'testsigning on en boot\bcd, efi\microsoft\boot\bcd y BCD-Template de install.wim (allowTestSignedDrivers=true)'
    }
    else {
        # Proteccion: la Fase 3 pudo inyectar drivers con /ForceUnsigned (usb3/nvme/chromebook). Sin testsigning Windows
        # los bloquea al arrancar (sin teclado o INACCESSIBLE_BOOT_DEVICE), asi que no se compila una ISO inservible.
        $stateJson = [System.IO.File]::ReadAllText($statePath)
        if ($stateJson -match '"forcedUnsigned"\s*:\s*true') {
            throw 'Hay drivers inyectados con /ForceUnsigned pero allowTestSignedDrivers=false. Active "allowTestSignedDrivers": true en config\build.config.json (variante Moderna) o retire esos drivers de sources\drivers.'
        }
        Add-Check 'Modo de prueba de firmas' 'OK' 'No aplicado (allowTestSignedDrivers=false): solo drivers firmados'
    }

    $maxWimSizeMB = [int](Get-OptProp $cfg 'maxWimSizeMB' 3800)
    if ($maxWimSizeMB -lt 1 -or $maxWimSizeMB -gt 4095) { throw ('maxWimSizeMB=' + $maxWimSizeMB + ' no es valido; debe estar entre 1 y 4095 para proteger FAT32.') }
    $autoSplit = ConvertTo-RevivalBool -Value (Get-OptProp $cfg 'autoSplitWimIfNeeded' $false)
    if (-not (Test-Path -LiteralPath $outputDir)) { New-Item -ItemType Directory -Path $outputDir -Force | Out-Null }
    $freeGB = [math]::Round((New-Object System.IO.DriveInfo([System.IO.Path]::GetPathRoot($outputDir))).AvailableFreeSpace / 1GB, 2)
    if ($freeGB -lt 6) { Write-Log ('Espacio libre bajo en ' + [System.IO.Path]::GetPathRoot($outputDir) + ': ' + $freeGB + ' GB; la exportacion y la ISO pueden necesitar mas de 6 GB.') 'WARN' }
    Write-Log ('Preflight completado. Espacio libre en salida: ' + $freeGB + ' GB.') 'OK'

    # --- Confirmar montajes (una sola vez) ----------------------------------
    $stage = 'commit'
    Write-Log 'Desmontando y confirmando los tres montajes WIM con /Commit...' 'STEP'
    $commitFailed = $false
    try {
        Close-RevivalMountedImages -Commit
    }
    catch {
        $commitFailed = $true
        Write-Log ('Fallo al confirmar/desmontar imagenes: ' + $_.Exception.Message) 'ERROR'
        throw ('No se pudo completar /Commit de los tres montajes. No se reintenta con /Discard ni se marca la fase: los cambios ya confirmados en los WIM permanecen en disco. Detalle: ' + $_.Exception.Message)
    }
    if (-not $commitFailed) {
        Add-Check 'Desmontaje /Commit' 'OK' 'mount_install, mount_boot1 y mount_boot2 confirmados; /Cleanup-Wim ejecutado por Close-RevivalMountedImages'
        Write-Log 'Montajes confirmados y desmontados correctamente.' 'OK'
    }

    # --- Exportar install.wim final -----------------------------------------
    $stage = 'export'
    $exportDir = Join-Path $workRoot 'export'
    if (-not (Test-Path -LiteralPath $exportDir)) { New-Item -ItemType Directory -Path $exportDir -Force | Out-Null }
    $finalWim = Join-Path $exportDir 'install.final.wim'
    if (Test-Path -LiteralPath $finalWim) { Remove-Item -LiteralPath $finalWim -Force }
    Write-Log 'Exportando install.wim con /Compress:max (puede tardar varios minutos)...' 'STEP'
    $exportResult = Invoke-DismSafe -Arguments @('/English', '/Export-Image', ('/SourceImageFile:' + $installWim), '/SourceIndex:1', ('/DestinationImageFile:' + $finalWim), '/Compress:max') -MaxAttempts 1
    Assert-NativeSuccess -Result $exportResult -Context 'Exportar install.wim final'
    if (-not (Test-Path -LiteralPath $finalWim -PathType Leaf)) { throw ('DISM termino pero no genero ' + $finalWim) }
    $exportLen = (Get-Item -LiteralPath $finalWim).Length
    if ($exportLen -le 0) { throw ('El WIM exportado esta vacio: ' + $finalWim) }
    Write-Log ('WIM exportado: ' + (Format-MB $exportLen) + ' MB (work\export\install.final.wim)') 'OK'

    if (-not (Test-Path -LiteralPath $installWim -PathType Leaf)) { throw ('El install.wim original desaparecio antes de reemplazarlo: ' + $installWim) }
    if ($KeepExport) {
        Copy-Item -LiteralPath $finalWim -Destination $installWim -Force
        Write-Log ('install.wim reemplazado por copia del exportado; se conserva ' + $finalWim + ' por -KeepExport.') 'INFO'
    }
    else {
        Remove-Item -LiteralPath $installWim -Force
        Move-Item -LiteralPath $finalWim -Destination $installWim -Force
        Write-Log 'work\iso_extracted\sources\install.wim reemplazado por el WIM exportado final.' 'INFO'
    }
    Add-Check 'Exportacion install.wim' 'OK' ('/Compress:max; ' + (Format-MB $exportLen) + ' MB; indice 1')

    # --- Limite FAT32: conservar WIM o dividir en SWM ------------------------
    $stage = 'fat32'
    $finalWimLen = (Get-Item -LiteralPath $installWim).Length
    $limitBytes = [int64]$maxWimSizeMB * 1MB
    $fat32HardLimitBytes = [int64]4095 * 1MB
    $wimMode = 'wim'
    $splitInfo = 'No fue necesario dividir: install.wim (' + (Format-MB $finalWimLen) + ' MB) <= maxWimSizeMB (' + $maxWimSizeMB + ' MB).'
    if ($finalWimLen -gt $limitBytes) {
        if ($autoSplit) {
            Write-Log ('install.wim (' + (Format-MB $finalWimLen) + ' MB) supera maxWimSizeMB=' + $maxWimSizeMB + '; dividiendo con DISM /Split-Image...') 'WARN'
            foreach ($oldSwm in @(Get-ChildItem -LiteralPath $sourcesDir -Filter 'install*.swm' -File -ErrorAction SilentlyContinue)) { Remove-Item -LiteralPath $oldSwm.FullName -Force }
            $swmBase = Join-Path $sourcesDir 'install.swm'
            $splitResult = Invoke-DismSafe -Arguments @('/English', '/Split-Image', ('/ImageFile:' + $installWim), ('/SWMFile:' + $swmBase), ('/FileSize:' + $maxWimSizeMB)) -MaxAttempts 1
            if (-not $splitResult.Success) {
                foreach ($partial in @(Get-ChildItem -LiteralPath $sourcesDir -Filter 'install*.swm' -File -ErrorAction SilentlyContinue)) { Remove-Item -LiteralPath $partial.FullName -Force -ErrorAction SilentlyContinue }
                Assert-NativeSuccess -Result $splitResult -Context 'Dividir install.wim en SWM'
            }
            $swmFiles = @(Get-ChildItem -LiteralPath $sourcesDir -Filter 'install*.swm' -File | Sort-Object Name)
            if ($swmFiles.Count -eq 0) {
                throw 'DISM /Split-Image termino con exito pero no genero install*.swm; se conserva el estado del install.wim para diagnostico.'
            }
            $badSwm = @($swmFiles | Where-Object { $_.Length -le 0 -or $_.Length -gt $fat32HardLimitBytes })
            if ($badSwm.Count -gt 0) {
                foreach ($s in $swmFiles) { Remove-Item -LiteralPath $s.FullName -Force -ErrorAction SilentlyContinue }
                throw ('DISM genero SWM que superan el limite FAT32 de 4095 MB (' + (($badSwm | ForEach-Object { $_.Name + '=' + (Format-MB $_.Length) + ' MB' }) -join ', ') + '). install.wim original conservado; no se compila ISO incompatible con FAT32.')
            }
            foreach ($s in $swmFiles) { if ($s.Length -gt $limitBytes) { Write-Log ('SWM ' + $s.Name + ' = ' + (Format-MB $s.Length) + ' MB; ligeramente por encima de maxWimSizeMB pero por debajo de 4095 MB.') 'WARN' } }
            Remove-Item -LiteralPath $installWim -Force
            if (-not (Test-Path -LiteralPath $installWim)) { throw 'install.wim se elimino tras dividir, pero no se pudo verificar su ausencia.' }
            $wimMode = 'swm'
            $splitInfo = 'install.wim dividido en ' + $swmFiles.Count + ' SWM con /FileSize:' + $maxWimSizeMB + '; install.wim original eliminado.'
            Add-Check 'Division FAT32 (SWM)' 'OK' $splitInfo
            Write-Log $splitInfo 'OK'
        }
        elseif ($AllowOversizeWim) {
            $wimMode = 'wim-oversize'
            $splitInfo = 'install.wim (' + (Format-MB $finalWimLen) + ' MB) supera maxWimSizeMB=' + $maxWimSizeMB + '; autoSplitWimIfNeeded=false y se paso -AllowOversizeWim. NO es FAT32 friendly.'
            Add-Check 'Limite FAT32' 'WARN' $splitInfo
            Write-Log $splitInfo 'WARN'
        }
        else {
            throw ('install.wim final (' + (Format-MB $finalWimLen) + ' MB) supera maxWimSizeMB=' + $maxWimSizeMB + ' y autoSplitWimIfNeeded=false. Active autoSplitWimIfNeeded, reduzca la imagen o use -AllowOversizeWim para generar un artefacto NO apto para FAT32.')
        }
    }
    else {
        Add-Check 'Limite FAT32 (WIM unico)' 'OK' $splitInfo
    }

    $artifactItemList = @()
    if ($wimMode -eq 'swm') {
        $artifactItemList = @(Get-ChildItem -LiteralPath $sourcesDir -Filter 'install*.swm' -File | Sort-Object Name)
    }
    else {
        $artifactItemList = @(Get-Item -LiteralPath $installWim)
    }
    if ($artifactItemList.Count -eq 0) { throw 'No se encontraron artefactos install.wim/install*.swm tras la fase FAT32.' }
    $installArtifacts = @()
    foreach ($fi in $artifactItemList) {
        $installArtifacts += [ordered]@{
            name = $fi.Name
            path = (Get-RelativePathFromRoot -RootPath $root -Path $fi.FullName)
            bytes = [int64]$fi.Length
            sizeMB = (Format-MB $fi.Length)
            sha256 = (Get-RevivalFileHash -Path $fi.FullName)
        }
    }
    $maxArtifactBytes = ($artifactItemList | Measure-Object -Property Length -Maximum).Maximum
    $fat32Friendly = $false
    if ($wimMode -eq 'swm') { $fat32Friendly = ($maxArtifactBytes -le $fat32HardLimitBytes) }
    elseif ($wimMode -eq 'wim') { $fat32Friendly = ($finalWimLen -le $limitBytes) }
    else { $fat32Friendly = $false }

    # --- Compilar ISO con oscdimg --------------------------------------------
    $stage = 'iso'
    Write-Log 'Compilando ISO dual BIOS+UEFI con oscdimg (puede tardar varios minutos)...' 'STEP'
    if (Test-Path -LiteralPath $outputIso) { Remove-Item -LiteralPath $outputIso -Force }
    $bootData = '-bootdata:2#p0,e,b' + $etfsboot + '#pEF,e,b' + $efisys
    $isoArgs = @('-m', '-o', '-u2', '-udfver102', '-lWIN7_X64_REVIVAL', $bootData, $isoDir, $outputIso)
    Write-Log ('oscdimg ' + ($isoArgs -join ' ')) 'DEBUG'
    $isoResult = Invoke-NativeCommand -FilePath $oscdimg -Arguments $isoArgs
    foreach ($line in $isoResult.Output) { Write-Log ('oscdimg> ' + $line) 'DEBUG' }
    if ($isoResult.ExitCode -ne 0) {
        if (Test-Path -LiteralPath $outputIso) { Remove-Item -LiteralPath $outputIso -Force -ErrorAction SilentlyContinue }
        $tail = (@($isoResult.Output | Select-Object -Last 10)) -join [Environment]::NewLine
        throw ('oscdimg fallo con codigo ' + $isoResult.ExitCode + '. ' + $tail)
    }
    if (-not (Test-Path -LiteralPath $outputIso -PathType Leaf)) { throw ('oscdimg termino con codigo 0 pero no existe ' + $outputIso) }
    $isoFile = Get-Item -LiteralPath $outputIso
    if ($isoFile.Length -le 500MB) {
        $badLen = $isoFile.Length
        Remove-Item -LiteralPath $outputIso -Force -ErrorAction SilentlyContinue
        throw ('La ISO generada es demasiado pequena (' + (Format-MB $badLen) + ' MB <= 500 MB); se rechaza como artefacto valido y se elimino la salida parcial.')
    }
    Add-Check 'Compilacion ISO (oscdimg)' 'OK' ('ExitCode 0; ' + (Format-MB $isoFile.Length) + ' MB; ' + $isoFile.FullName)
    Write-Log ('ISO compilada: ' + $outputIso + ' (' + (Format-MB $isoFile.Length) + ' MB)') 'OK'
    $isoHash = Get-RevivalFileHash -Path $outputIso
    Write-Log ('SHA-256 ISO: ' + $isoHash) 'OK'

    # --- Hashes adicionales ---------------------------------------------------
    $stage = 'hashes'
    $sourceIso = [string](Get-OptProp $state 'sourceIso' '')
    $sourceIsoBytes = $null
    $sourceIsoSha = $null
    if ($sourceIso -and (Test-Path -LiteralPath $sourceIso -PathType Leaf)) {
        $sourceIsoBytes = (Get-Item -LiteralPath $sourceIso).Length
        if (-not $SkipHashSource) {
            Write-Log ('Calculando SHA-256 de la ISO fuente (' + (Format-MB $sourceIsoBytes) + ' MB)...')
            $sourceIsoSha = Get-RevivalFileHash -Path $sourceIso
            Write-Log ('SHA-256 ISO fuente: ' + $sourceIsoSha) 'OK'
        }
        else { Write-Log 'SHA-256 de la ISO fuente omitido por -SkipHashSource.' 'WARN' }
    }
    else { Write-Log ('No se encontro la ISO fuente declarada en state.sourceIso: ' + $sourceIso) 'WARN' }

    $modpackZipExists = Test-Path -LiteralPath $modpackZip -PathType Leaf
    $modpackZipBytes = $null
    $modpackZipSha = $null
    if ($modpackZipExists) {
        $modpackZipBytes = (Get-Item -LiteralPath $modpackZip).Length
        $modpackZipSha = Get-RevivalFileHash -Path $modpackZip
    }
    $manifest = $null
    $manifestAvailable = $false
    if (Test-Path -LiteralPath $modpackManifestPath -PathType Leaf) {
        try { $manifest = Read-RevivalJson -Path $modpackManifestPath; $manifestAvailable = $true }
        catch { Write-Log ('MODPACK_MANIFEST.json no se pudo leer: ' + $_.Exception.Message) 'WARN' }
    }

    # --- SHA256SUMS.txt -------------------------------------------------------
    $checksumLines = New-Object System.Collections.Generic.List[string]
    $checksumLines.Add(($isoHash + ' *Win7_x64_Revival_Core.iso'))
    if ($modpackZipExists) { $checksumLines.Add(($modpackZipSha + ' *Win7_x64_Revival_ModPack.zip')) }
    Write-Utf8File -Path $checksumPath -Content (($checksumLines.ToArray() -join "`r`n") + "`r`n")
    Add-Check 'SHA256SUMS.txt' 'OK' ($checksumLines.Count.ToString() + ' entrega(s): ISO' + $(if ($modpackZipExists) { ' + ZIP ModPack' } else { ' (sin ZIP ModPack)' }))

    # --- BUILD_REPORT.md ------------------------------------------------------
    $stage = 'report'
    $builtAt = Get-RevivalUtcTimestamp
    $stateWarnings = @(Get-OptProp $state 'warnings' @())
    $stateIntegratedKbs = @(Get-OptProp $state 'integratedKbs' @())
    $stateIntegratedDrivers = @(Get-OptProp $state 'integratedDrivers' @())
    $uefiSevenVal = Get-OptProp $state 'uefiSeven' $null
    if ($null -eq $uefiSevenVal) { $uefiSevenVal = Get-OptProp $state 'uefi7' $null }
    $blocklistKbs = @()
    $blocklistPath = Join-Path $root 'config\telemetry.blocklist.json'
    if (Test-Path -LiteralPath $blocklistPath -PathType Leaf) {
        try {
            $bl = Read-RevivalJson -Path $blocklistPath
            $blocklistKbs = @(Get-OptProp $bl 'packages' @())
        }
        catch { Write-Log ('No se pudo leer la blocklist: ' + $_.Exception.Message) 'WARN' }
    }

    $projectName = [string](Get-OptProp $cfg 'projectName' 'Win7-x64-Revival')
    $projectVersion = [string](Get-OptProp $cfg 'version' '(desconocida)')
    $profile = [string](Get-OptProp $state 'profile' (Get-OptProp $cfg 'profile' '(no declarado)'))
    $editionName = [string](Get-OptProp $state 'editionName' '(no declarado)')
    $editionId = [string](Get-OptProp $state 'editionId' '(no declarado)')
    $locale = [string](Get-OptProp $state 'locale' '(no declarado)')
    $stateArch = [string](Get-OptProp $state 'architecture' '(no declarado)')

    $modpackZipMissingWarning = $false
    $modpackWarnings = New-Object System.Collections.Generic.List[string]
    if (-not $manifestAvailable) {
        $modpackWarnings.Add('No existe output\MODPACK_MANIFEST.json: el resumen del ModPack queda pendiente (ejecute la Fase 6).')
    }
    else {
        $mpMissing = @(Get-OptProp $manifest 'payloadsMissing' @())
        $mpStatus = [string](Get-OptProp $manifest 'status' '(no declarado)')
        if ($mpMissing.Count -gt 0) { $modpackWarnings.Add('MODPACK_MANIFEST.json declara payloads ausentes: ' + ($mpMissing -join ', ')) }
        if (-not (ConvertTo-RevivalBool -Value (Get-OptProp $manifest 'packageComplete' $false))) { $modpackWarnings.Add('MODPACK_MANIFEST.json indica packageComplete=false (estado: ' + $mpStatus + ').') }
        $mZip = Get-OptProp $manifest 'zip' $null
        $mZipSha = [string](Get-OptProp $mZip 'sha256' '')
        if ($modpackZipExists -and $mZipSha -and ($mZipSha -ne $modpackZipSha)) { $modpackWarnings.Add('El SHA-256 del ZIP ModPack actual no coincide con MODPACK_MANIFEST.json; el ZIP puede ser de otra compilacion.') }
        if (-not $modpackZipExists) { $modpackWarnings.Add('No existe output\Win7_x64_Revival_ModPack.zip; el ModPack solo podria estar como carpeta o pendiente.') }
    }

    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add('# Informe de compilacion - ' + $projectName + ' ' + $projectVersion)
    $lines.Add('')
    $lines.Add('- **Generado (UTC):** ' + $builtAt)
    $lines.Add('- **Fase:** 7 - Compilacion de ISO Core (`scripts\07_build_iso.ps1`)')
    if ($qaIncomplete) {
        $lines.Add('- **Estado del artefacto:** **ARTEFACTO DE DESARROLLO / NO COMPLETO** (se uso -AllowIncomplete o el estado declara actualizaciones incompletas).')
    }
    else {
        $lines.Add('- **Estado del artefacto:** compilacion tecnica completada segun el estado de las fases previas. **No implica QA funcional aprobado en VM.**')
    }
    $lines.Add('- **Arquitectura:** `' + $stateArch + '` (x64/amd64; objetivo obligatorio del proyecto).')
    $lines.Add('- **Perfil:** `' + $profile + '`')
    $lines.Add('')
    $lines.Add('## 1. Resumen del medio')
    $lines.Add('')
    $lines.Add('| Campo | Valor |')
    $lines.Add('| :--- | :--- |')
    $lines.Add('| Edicion real (state) | ' + $editionName + ' (`' + $editionId + '`) |')
    $lines.Add('| Idioma nativo detectado | `' + $locale + '` |')
    $lines.Add('| Modo de respuesta | `' + [string](Get-OptProp $cfg 'unattendMode' '(no declarado)') + '` |')
    $lines.Add('| ISO fuente | `' + $sourceIso + '` |')
    if ($sourceIsoBytes) { $lines.Add('| Tamano ISO fuente | ' + (Format-MB $sourceIsoBytes) + ' MB |') }
    if ($sourceIsoSha) { $lines.Add('| SHA-256 ISO fuente | `' + $sourceIsoSha + '` |') }
    elseif ($SkipHashSource) { $lines.Add('| SHA-256 ISO fuente | No calculado (-SkipHashSource). |')
    } else { $lines.Add('| SHA-256 ISO fuente | No disponible (archivo ausente). |') }
    $lines.Add('| Fases completadas antes de esta (state) | ' + $(if ($completedPhasesBefore.Count -gt 0) { ($completedPhasesBefore -join ', ') } else { '(ninguna declarada)' }) + ' |')
    $lines.Add('| ISO generada | `' + $outputIso + '` |')
    $lines.Add('| Tamano ISO | ' + (Format-MB $isoFile.Length) + ' MB (' + $isoFile.Length + ' bytes) |')
    $lines.Add('| SHA-256 ISO | `' + $isoHash + '` |')
    $lines.Add('')
    $lines.Add('## 2. Imagen install final y proteccion FAT32')
    $lines.Add('')
    $lines.Add('La exportacion final se hizo con DISM `/Export-Image ... /Compress:max` sobre el indice 1. La sustitucion en `work\iso_extracted\sources\` se realizo antes de compilar la ISO.')
    $lines.Add('')
    $lines.Add('| Artefacto final | Bytes | MB | SHA-256 |')
    $lines.Add('| :--- | ---: | ---: | :--- |')
    foreach ($a in $installArtifacts) {
        $lines.Add('| `' + $a.name + '` | ' + $a.bytes + ' | ' + $a.sizeMB + ' | `' + $a.sha256 + '` |')
    }
    $totalArtifactBytes = [int64](($artifactItemList | Measure-Object -Property Length -Sum).Sum)
    $lines.Add('')
    $lines.Add('- **Modo final:** `' + $wimMode + '` (' + $(if ($wimMode -eq 'swm') { 'install.wim dividido en SWM' } elseif ($wimMode -eq 'wim') { 'install.wim unico' } else { 'install.wim unico sobredimensionado' }) + ').')
    $lines.Add('- **Tamano total install final:** ' + (Format-MB $totalArtifactBytes) + ' MB.')
    $lines.Add('- **FAT32 friendly:** ' + $(if ($fat32Friendly) { 'SI' } else { 'NO' }) + '. Limite configurado `maxWimSizeMB=' + $maxWimSizeMB + '`; limite duro aplicado a cada SWM: 4095 MB.')
    $lines.Add('- **Detalle:** ' + $splitInfo)
    $lines.Add('- **Nota tecnica:** la division SWM es la via exigida para mantener el limite FAT32; Windows Setup debe leer `install.swm`/`install2.swm`... desde `sources\`. Si el firmware/medio no soporta SWM, este artefacto no es apto para ese flujo.')
    $lines.Add('')
    $lines.Add('## 3. Integracion declarada en work\build_state.json')
    $lines.Add('')
    $lines.Add('### Actualizaciones / KBs')
    if ($stateIntegratedKbs.Count -gt 0) {
        $lines.Add('')
        foreach ($kb in $stateIntegratedKbs) { $lines.Add('- ' + (Format-RevivalValue -Value $kb)) }
    }
    else { $lines.Add(''); $lines.Add('No hay entradas en `integratedKbs` (ausente o vacio). No se afirma que haya KBs aplicadas.') }
    $simplixState = Get-OptProp $state 'simplix' $null
    if ($null -ne $simplixState) {
        $lines.Add('')
        $lines.Add('- **UpdatePack Simplix (state.simplix):** ' + (Format-RevivalValue -Value $simplixState))
    }
    $removedBlocked = @(Get-OptProp $state 'removedBlockedPackages' @())
    if ($removedBlocked.Count -gt 0) {
        $lines.Add('')
        $lines.Add('- **Paquetes bloqueados retirados (' + $removedBlocked.Count + '):** ' + ((@($removedBlocked | ForEach-Object { Format-RevivalValue -Value $_ })) -join '; '))
    }
    $tlsState = Get-OptProp $state 'tlsSettings' $null
    if ($null -ne $tlsState) {
        $lines.Add('')
        $lines.Add('- **TLS (state.tlsSettings):** ' + (Format-RevivalValue -Value $tlsState))
    }
    $lines.Add('')
    $lines.Add('### Drivers integrados')
    if ($stateIntegratedDrivers.Count -gt 0) {
        $lines.Add('')
        foreach ($drv in $stateIntegratedDrivers) { $lines.Add('- ' + (Format-RevivalValue -Value $drv)) }
    }
    else { $lines.Add(''); $lines.Add('No hay entradas en `integratedDrivers` (ausente o vacio).') }
    $lines.Add('')
    $lines.Add('### UefiSeven')
    $lines.Add('')
    if ($null -ne $uefiSevenVal) { $lines.Add('- Valor en state: ' + (Format-RevivalValue -Value $uefiSevenVal)) }
    elseif (ConvertTo-RevivalBool -Value (Get-OptProp $cfg 'enableUefiSeven' $false)) { $lines.Add('- `enableUefiSeven=true` en config; el state no declara el detalle de la inyeccion.') }
    else { $lines.Add('- No declarado en state.') }
    $lines.Add('')
    $lines.Add('### Servicios, perfil y hardening')
    $lines.Add('')
    $lines.Add('- Perfil declarado: `' + $profile + '` (mapa de referencia en `config\services.profile.json`).')
    $optimizationState = Get-OptProp $state 'optimization' $null
    $serviceState = $null
    if ($null -ne $optimizationState) { $serviceState = Get-OptProp $optimizationState 'services' $null }
    if ($null -eq $serviceState) { $serviceState = Get-OptProp $state 'services' $null }
    if ($null -eq $serviceState) { $serviceState = Get-OptProp $state 'serviceChanges' $null }
    if ($null -eq $serviceState) { $serviceState = Get-OptProp $state 'servicesApplied' $null }
    if ($null -ne $serviceState) {
        $servApplied = Get-OptProp $serviceState 'applied' $null
        $servAppliedKeys = @()
        if ($servApplied -is [System.Collections.IDictionary]) { $servAppliedKeys = @($servApplied.Keys | ForEach-Object { [string]$_ }) }
        elseif ($null -ne $servApplied) { $servAppliedKeys = @($servApplied | ForEach-Object { [string]$_ }) }
        $servMissing = @(Get-OptProp $serviceState 'missing' @())
        $lines.Add('- Servicios (state.optimization.services): perfil=' + [string](Get-OptProp $serviceState 'profile' $profile) + '; wuauserv=' + [string](Get-OptProp $serviceState 'wuauserv' '(no declarado)') + '; wuauservVerified=' + [string](Get-OptProp $serviceState 'wuauservVerified' $null) + '; verified=' + [string](Get-OptProp $serviceState 'verified' $null))
        if ($servAppliedKeys.Count -gt 0) { $lines.Add('- Servicios ajustados (' + $servAppliedKeys.Count + '): ' + ($servAppliedKeys -join ', ')) }
        if ($servMissing.Count -gt 0) { $lines.Add('- Servicios no encontrados en la imagen (' + $servMissing.Count + '): ' + ($servMissing -join ', ')) }
    }
    else { $lines.Add('- El state no incluye un campo de servicios reconocible (`optimization.services`/`services`); consulte `work\build_state.json` y el log de la Fase 4.') }
    if ($null -ne $optimizationState) {
        $optFeatures = Get-OptProp $optimizationState 'features' $null
        if ($null -ne $optFeatures) {
            $featRemoved = @(Get-OptProp $optFeatures 'removed' @())
            $featFailed = @(Get-OptProp $optFeatures 'failed' @())
            $featNotPresent = @(Get-OptProp $optFeatures 'notPresent' @())
            $lines.Add('- Caracteristicas retiradas (' + $featRemoved.Count + '): ' + $(if ($featRemoved.Count -gt 0) { ($featRemoved -join ', ') } else { '(ninguna)' }))
            if ($featFailed.Count -gt 0) { $lines.Add('- Caracteristicas con fallo al retirar (' + $featFailed.Count + '): ' + (($featFailed | ForEach-Object { Format-RevivalValue -Value $_ }) -join '; ')) }
            if ($featNotPresent.Count -gt 0) { $lines.Add('- Caracteristicas no presentes en la edicion (' + $featNotPresent.Count + '): ' + ($featNotPresent -join ', ')) }
        }
        $optSettings = Get-OptProp $optimizationState 'settings' $null
        if ($optSettings -is [System.Collections.IDictionary]) { $lines.Add('- Ajustes de optimizacion registrados (' + @($optSettings.Keys).Count + '): ' + ((@($optSettings.Keys | ForEach-Object { [string]$_ })) -join ', ')) }
        $pendingOnline = Get-OptProp $state 'pendingOnlineHardening' $null
        if ($null -ne $pendingOnline) { $lines.Add('- Hardening online pendiente (state.pendingOnlineHardening.status): ' + [string](Get-OptProp $pendingOnline 'status' '(no declarado)') + '.') }
    }
    $hardeningState = Get-OptProp $state 'hardening' $null
    if ($null -eq $hardeningState) { $hardeningState = Get-OptProp $state 'hardeningSummary' $null }
    if ($null -ne $hardeningState) {
        $hApplied = Get-OptProp $hardeningState 'applied' $null
        $hKeys = @()
        if ($hApplied -is [System.Collections.IDictionary]) { $hKeys = @($hApplied.Keys | ForEach-Object { [string]$_ }) }
        # reportfix-2026-12-18: el state leido de JSON trae 'applied' como PSCustomObject (antes salia "controles declarados=0").
        elseif ($null -ne $hApplied) { $hKeys = @($hApplied.PSObject.Properties | ForEach-Object { [string]$_.Name }) }
        $lines.Add('- Hardening (state.hardening): verified=' + [string](Get-OptProp $hardeningState 'verified' $null) + '; controles declarados=' + $hKeys.Count + '.')
        if ($hKeys.Count -gt 0) { $lines.Add('- Controles de hardening: ' + ($hKeys -join ', ')) }
        $hWarnings = @(Get-OptProp $hardeningState 'warnings' @())
        if ($hWarnings.Count -gt 0) { $lines.Add('- Advertencias de hardening (' + $hWarnings.Count + '): ' + (($hWarnings | ForEach-Object { Format-RevivalValue -Value $_ }) -join '; ')) }
        $lines.Add('- El detalle completo de hardening esta en `work\build_state.json` (hardening.applied); este informe no re-verifica el registro offline.')
    }
    else { $lines.Add('- El state no incluye un campo de hardening reconocible (`hardening`/`hardeningSummary`); consulte `work\build_state.json` y el log de la Fase 5.') }
    $lines.Add('')
    $lines.Add('### Blocklist de telemetria (config\telemetry.blocklist.json)')
    if ($blocklistKbs.Count -gt 0) {
        $lines.Add('')
        foreach ($p in $blocklistKbs) {
            $kb = [string](Get-OptProp $p 'kb' '')
            $motivo = [string](Get-OptProp $p 'motivo' '')
            $lines.Add('- `' + $kb + '` - ' + $motivo)
        }
        $lines.Add('')
        $lines.Add('La blocklist es la lista de exclusiones configurada; este informe no verifico por si mismo que cada KB este ausente del WIM.')
    }
    else { $lines.Add(''); $lines.Add('No se pudo leer la blocklist configurada.') }
    $lines.Add('')
    $lines.Add('## 4. ModPack (Artefacto 2)')
    $lines.Add('')
    if (-not $manifestAvailable) {
        $lines.Add('- **Pendiente:** no existe `output\MODPACK_MANIFEST.json`; no se dispone de resumen del ModPack en esta compilacion.')
    }
    else {
        $mpZipObj = Get-OptProp $manifest 'zip' $null
        $mpCounts = Get-OptProp $manifest 'counts' $null
        $mpFound = @(Get-OptProp $manifest 'payloadsFound' @())
        $mpMissing = @(Get-OptProp $manifest 'payloadsMissing' @())
        $mpExpected = @(Get-OptProp $manifest 'payloadsExpected' @())
        $lines.Add('- **Estado del manifiesto:** `' + [string](Get-OptProp $manifest 'status' '(no declarado)') + '` (packageComplete=' + ([string](ConvertTo-RevivalBool -Value (Get-OptProp $manifest 'packageComplete' $false))) + ').')
        $lines.Add('- **Fecha del manifiesto (UTC):** ' + [string](Get-OptProp $manifest 'generatedAtUtc' ([string](Get-OptProp $manifest 'generatedAt' '(no declarado)'))))
        if ($null -ne $mpCounts) { $lines.Add('- **Conteo de archivos:** ' + (Format-RevivalValue -Value $mpCounts)) }
        $lines.Add('- **Payloads encontrados (' + $mpFound.Count + '):** ' + $(if ($mpFound.Count -gt 0) { ($mpFound -join ', ') } else { '(ninguno)' }))
        $lines.Add('- **Payloads ausentes (' + $mpMissing.Count + '):** ' + $(if ($mpMissing.Count -gt 0) { ($mpMissing -join ', ') } else { '(ninguno)' }))
        if ($mpExpected.Count -gt 0) { $lines.Add('- **Payloads esperados evaluados:** ' + $mpExpected.Count) }
        $lines.Add('- **ZIP:** ' + $(if ($modpackZipExists) { 'presente; ' + (Format-MB $modpackZipBytes) + ' MB; SHA-256 `' + $modpackZipSha + '`' } else { 'ausente' }) + '.')
        if ($null -ne $mpZipObj) {
            $lines.Add(('- **ZIP segun manifiesto:** requested=' + [string](Get-OptProp $mpZipObj 'requested' $null) + '; created=' + [string](Get-OptProp $mpZipObj 'created' $null) + '; verifiedOpen=' + [string](Get-OptProp $mpZipObj 'verifiedOpen' $null) + '; error=' + [string](Get-OptProp $mpZipObj 'error' '')).TrimEnd())
        }
        if ($mpMissing.Count -gt 0) { $lines.Add('- **Aviso:** el ModPack no esta completo; no debe presentarse como paquete verificado con todos sus payloads.') }
    }
    $lines.Add('')
    $lines.Add('## 5. Validaciones tecnicas ejecutadas en esta fase')
    $lines.Add('')
    $lines.Add('| Comprobacion | Resultado | Detalle |')
    $lines.Add('| :--- | :--- | :--- |')
    foreach ($c in $preflightChecks) {
        $detail = ([string]$c.detail).Replace('|', '\|').Replace("`r", ' ').Replace("`n", ' ')
        $lines.Add('| ' + [string]$c.check + ' | ' + [string]$c.result + ' | ' + $detail + ' |')
    }
    $lines.Add('| Firma Microsoft de oscdimg | OK | ' + ($sig.SignerCertificate.Subject).Replace('|', '\|') + ' |') 
    $lines.Add('')
    $lines.Add('## 6. Advertencias y limites reales')
    $lines.Add('')
    if ($qaIncomplete) {
        foreach ($r in $incompleteReasons) { $lines.Add('- **Artefacto NO completo:** ' + $r) }
        if ($AllowIncomplete) { $lines.Add('- Se paso `-AllowIncomplete`: el artefacto es de desarrollo/QA y no debe publicarse como compilacion final completa.') }
    }
    if ($updatesComplete -and -not $AllowIncomplete) { $lines.Add('- `state.updatesComplete=true`; el estado declara actualizaciones completas. Esta fase no re-audita el contenido del WIM.') }
    if ($AllowOversizeWim) { $lines.Add('- Se paso `-AllowOversizeWim`: puede existir un WIM mayor que el limite configurado y no ser FAT32 friendly.') }
    if ($SkipHashSource) { $lines.Add('- `-SkipHashSource`: no se calculo el SHA-256 de la ISO fuente.') }
    if ($stateWarnings.Count -gt 0) {
        $lines.Add('- Advertencias registradas en `work\build_state.json` (' + $stateWarnings.Count + '):')
        foreach ($w in $stateWarnings) { $lines.Add('  - ' + (Format-RevivalValue -Value $w)) }
    }
    else { $lines.Add('- `work\build_state.json` no contiene advertencias en `warnings` (o el campo no existe).') }
    foreach ($mw in $modpackWarnings) { $lines.Add('- ModPack: ' + $mw) }
    $lines.Add('- **QA en VM:** esta fase **no ha ejecutado** la ISO ni el ModPack en una VM. No hay evidencia de prueba funcional en VM producida por este script; un resultado correcto aqui solo acredita compilacion y comprobaciones tecnicas de los artefactos. Los resultados funcionales, si existen, deben consultarse en el informe de la Fase 8 y no se presuponen aprobados.')
    $lines.Add('- **Alcance del estado:** la lista de KBs, drivers, servicios y hardening proviene de lo declarado en `work\build_state.json` por las fases 02-05; esta fase no re-verifica cada cambio dentro del WIM.')
    $lines.Add('- `work\` no se elimina; los montajes se confirmaron y desmontaron con `/Commit` antes de exportar.')
    $lines.Add('')
    $lines.Add('## 7. Hashes SHA-256 de artefactos')
    $lines.Add('')
    $lines.Add('| Archivo | Rol | Bytes | SHA-256 |')
    $lines.Add('| :--- | :--- | ---: | :--- |')
    $lines.Add('| `output\Win7_x64_Revival_Core.iso` | Entrega principal | ' + $isoFile.Length + ' | `' + $isoHash + '` |')
    foreach ($a in $installArtifacts) {
        $lines.Add('| `' + $a.path + '` | Imagen install final | ' + $a.bytes + ' | `' + $a.sha256 + '` |')
    }
    if ($modpackZipExists) { $lines.Add('| `output\Win7_x64_Revival_ModPack.zip` | ModPack (entrega opcional) | ' + $modpackZipBytes + ' | `' + $modpackZipSha + '` |') }
    if (Test-Path -LiteralPath $modpackManifestPath -PathType Leaf) { $mfBytes = (Get-Item -LiteralPath $modpackManifestPath).Length; $mfSha = Get-RevivalFileHash -Path $modpackManifestPath; $lines.Add('| `output\MODPACK_MANIFEST.json` | Manifiesto ModPack | ' + $mfBytes + ' | `' + $mfSha + '` |') }
    if ($sourceIsoSha) { $lines.Add('| `' + $sourceIso + '` | ISO fuente | ' + $sourceIsoBytes + ' | `' + $sourceIsoSha + '` |') }
    $lines.Add('')
    $lines.Add('`output\SHA256SUMS.txt` contiene las entregas de `output\` (ISO y, si existe, ZIP del ModPack) en formato `hash *archivo`.')
    $lines.Add('')
    $lines.Add('## 8. Resultado')
    $lines.Add('')
    $lines.Add('- ISO Core generada y verificada tecnicamente por esta fase (archivo existente > 500 MB y oscdimg con salida 0): **SI**')
    $lines.Add('- FAT32 friendly: **' + $(if ($fat32Friendly) { 'SI' } else { 'NO' }) + '**')
    $lines.Add('- QA funcional en VM: **NO EJECUTADO EN ESTA FASE / NO ACREDITADO POR ESTE INFORME**')
    if ($qaIncomplete) { $lines.Add('- Veredicto: **ARTEFACTO DE DESARROLLO / NO COMPLETO**.') } else { $lines.Add('- Veredicto: **COMPILACION TECNICA COMPLETADA - PENDIENTE DE QA FUNCIONAL EN VM**.') }
    $lines.Add('')
    Write-Utf8File -Path $reportPath -Content (($lines.ToArray() -join "`r`n") + "`r`n")
    Add-Check 'BUILD_REPORT.md' 'OK' $reportPath
    Write-Log ('BUILD_REPORT.md generado: ' + $reportPath) 'OK'

    # --- Actualizar state atomicamente ---------------------------------------
    $stage = 'state'
    $stateFresh = Read-RevivalJson -Path $statePath
    $phases = @()
    $rawFresh = Get-OptProp $stateFresh 'completedPhases' $null
    if ($null -ne $rawFresh) { $phases = @($rawFresh | ForEach-Object { [string]$_ }) }
    if ($phases -notcontains 'iso') { $phases += 'iso' }
    $isoInfo = [ordered]@{
        builtAt = $builtAt
        outputIso = $outputIso
        isoBytes = [int64]$isoFile.Length
        isoSha256 = $isoHash
        wimMode = $wimMode
        fat32Friendly = $fat32Friendly
        maxWimSizeMB = $maxWimSizeMB
        installArtifacts = @($installArtifacts)
        sourceIso = $sourceIso
        sourceIsoBytes = $sourceIsoBytes
        sourceIsoSha256 = $sourceIsoSha
        modpackZipExists = $modpackZipExists
        modpackZipBytes = $modpackZipBytes
        modpackZipSha256 = $modpackZipSha
        buildReport = $reportPath
        checksums = $checksumPath
        updatesComplete = $updatesComplete
        qaIncomplete = $qaIncomplete
        allowIncomplete = $AllowIncomplete.IsPresent
        allowOversizeWim = $AllowOversizeWim.IsPresent
    }
    $stateFresh | Add-Member -NotePropertyName completedPhases -NotePropertyValue @($phases) -Force
    $stateFresh | Add-Member -NotePropertyName phase -NotePropertyValue 'iso-built' -Force
    $stateFresh | Add-Member -NotePropertyName buildReport -NotePropertyValue $reportPath -Force
    $stateFresh | Add-Member -NotePropertyName iso -NotePropertyValue ([pscustomobject]$isoInfo) -Force
    Write-JsonFileAtomic -Path $statePath -Data $stateFresh
    Write-Log ('State actualizado atomicamente: phase=iso-built, completedPhases incluye iso (' + ($phases -join ', ') + ').') 'OK'

    Write-SectionBanner ('FASE 7 completada: ' + $outputIso)
    if ($qaIncomplete) { Write-Log 'RECORDATORIO: artefacto de desarrollo/NO completo (-AllowIncomplete).' 'WARN' }
    return [pscustomobject]@{
        Success = $true
        Phase = 'iso-built'
        Incomplete = $qaIncomplete
        OutputIso = $outputIso
        IsoBytes = [int64]$isoFile.Length
        IsoSizeMB = (Format-MB $isoFile.Length)
        IsoSha256 = $isoHash
        WimMode = $wimMode
        Fat32Friendly = $fat32Friendly
        InstallArtifacts = @($installArtifacts)
        SourceIsoSha256 = $sourceIsoSha
        ModPackZipExists = $modpackZipExists
        ModPackZipSha256 = $modpackZipSha
        BuildReport = $reportPath
        Checksums = $checksumPath
        StatePath = $statePath
        LogFile = (Get-RevivalLogFile)
    }
}
catch {
    Write-Log ('ERROR en Fase 7 [' + $stage + ']: ' + $_.Exception.Message) 'ERROR'
    # diag-2026-12-18: registrar la linea exacta del fallo para poder corregirlo
    try { Write-Log ('Linea del fallo: ' + $_.InvocationInfo.ScriptLineNumber + ' -> ' + ([string]$_.InvocationInfo.Line).Trim()) 'ERROR' } catch {}
    throw
}
