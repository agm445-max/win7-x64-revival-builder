#requires -Version 5.1
<#
.SYNOPSIS
    Validacion estatica reproducible de Win7-x64-Revival-Builder.
.DESCRIPTION
    - Parsea todos los .ps1 con Windows PowerShell 5.1 Parser.ParseFile.
    - Parsea configuracion JSON y plantillas XML.
    - Aplica un lint de compatibilidad PowerShell 2.0 a los scripts que se copian
      al Windows 7 de destino.
    - Comprueba la estructura y los invariantes de configuracion.
    - Escribe logs\project_validation.json y devuelve codigo 0/1.
    No monta imagenes, no ejecuta instaladores y no modifica el registro/red.
#>
[CmdletBinding()]
param([switch]$NoReport)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$script:CheckResults = New-Object System.Collections.Generic.List[object]

function Add-CheckResult {
    param([string]$Group, [string]$Name, [bool]$Passed, [string]$Detail = '')
    $script:CheckResults.Add([pscustomobject]@{ group = $Group; name = $Name; passed = $Passed; detail = $Detail })
    if ($Passed) { Write-Host ('  OK   [' + $Group + '] ' + $Name) -ForegroundColor Green }
    else { Write-Host ('  FAIL [' + $Group + '] ' + $Name + ' :: ' + $Detail) -ForegroundColor Red }
}

function Get-ProjectFiles {
    param([string]$Pattern = '*')
    $skip = @('work', 'logs', 'output', 'sources', '.git')
    return @(Get-ChildItem -LiteralPath $root -Recurse -File -Filter $Pattern -ErrorAction Stop | Where-Object {
        $rel = $_.FullName.Substring($root.Length + 1)
        $first = ($rel -split '\\')[0]
        return ($skip -notcontains $first)
    })
}

Write-Host ('Validando proyecto: ' + $root) -ForegroundColor Cyan
Write-Host ('Parser: PowerShell ' + $PSVersionTable.PSVersion.ToString())

# 1) Sintaxis PowerShell.
Write-Host "`n[1] Sintaxis PowerShell 5.1" -ForegroundColor Cyan
$psFiles = @(Get-ProjectFiles -Pattern '*.ps1')
$syntaxErrors = 0
foreach ($file in $psFiles) {
    $tokens = $null
    $errors = $null
    [void][System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$tokens, [ref]$errors)
    if ($errors -and $errors.Count -gt 0) {
        $syntaxErrors++
        $first = $errors[0]
        Add-CheckResult -Group 'syntax' -Name ($file.FullName.Substring($root.Length + 1)) -Passed $false -Detail ('linea ' + $first.Extent.StartLineNumber + ': ' + $first.Message)
    }
}
Add-CheckResult -Group 'syntax' -Name ('Todos los .ps1 (' + $psFiles.Count + ')') -Passed ($syntaxErrors -eq 0) -Detail ($syntaxErrors.ToString() + ' archivo(s) con errores')

# 2) JSON.
Write-Host "`n[2] Configuracion JSON" -ForegroundColor Cyan
$jsonFiles = @(Get-ProjectFiles -Pattern '*.json')
$jsonErrors = 0
foreach ($file in $jsonFiles) {
    try {
        $raw = [System.IO.File]::ReadAllText($file.FullName, [System.Text.Encoding]::UTF8)
        [void]($raw | ConvertFrom-Json)
    }
    catch {
        $jsonErrors++
        Add-CheckResult -Group 'json' -Name ($file.FullName.Substring($root.Length + 1)) -Passed $false -Detail $_.Exception.Message
    }
}
Add-CheckResult -Group 'json' -Name ('Todos los JSON (' + $jsonFiles.Count + ')') -Passed ($jsonErrors -eq 0) -Detail ($jsonErrors.ToString() + ' invalido(s)')

# 3) XML.
Write-Host "`n[3] Plantillas XML" -ForegroundColor Cyan
$xmlFiles = @(Get-ProjectFiles -Pattern '*.xml')
$xmlErrors = 0
foreach ($file in $xmlFiles) {
    try {
        $doc = New-Object System.Xml.XmlDocument
        $doc.XmlResolver = $null
        $doc.Load($file.FullName)
        if ($doc.DocumentElement.Name -ne 'unattend') { throw 'La raiz XML no es <unattend>.' }
        if ($doc.DocumentElement.NamespaceURI -ne 'urn:schemas-microsoft-com:unattend') { throw 'Namespace unattend inesperado.' }
        $components = @($doc.SelectNodes('//*[local-name()="component"]'))
        if ($components.Count -eq 0) { throw 'No contiene componentes.' }
        foreach ($c in $components) { if ($c.GetAttribute('processorArchitecture') -ne 'amd64') { throw 'Componente no amd64.' } }
    }
    catch {
        $xmlErrors++
        Add-CheckResult -Group 'xml' -Name ($file.FullName.Substring($root.Length + 1)) -Passed $false -Detail $_.Exception.Message
    }
}
Add-CheckResult -Group 'xml' -Name ('Todos los XML (' + $xmlFiles.Count + ')') -Passed ($xmlErrors -eq 0) -Detail ($xmlErrors.ToString() + ' invalido(s)')

# 4) Lint PowerShell 2.0 para scripts de destino.
Write-Host "`n[4] Compatibilidad PowerShell 2.0 (scripts de destino)" -ForegroundColor Cyan
$targetFiles = New-Object System.Collections.Generic.List[string]
foreach ($file in @(Get-ProjectFiles -Pattern '*.ps1')) {
    $rel = $file.FullName.Substring($root.Length + 1)
    if ($rel -like 'modpack\*.ps1' -or $rel -like 'modpack\lib\*.ps1') { if ($rel -notlike 'modpack\tests\*') { $targetFiles.Add($file.FullName) } }
    elseif ($rel -eq 'core_postinstall\Verify-Build.ps1' -or $rel -eq 'core_postinstall\Invoke-RevivalModPack.ps1') { $targetFiles.Add($file.FullName) }
}
$bannedCommands = @(
    'Get-CimInstance', 'Invoke-WebRequest', 'Invoke-RestMethod', 'ConvertFrom-Json', 'ConvertTo-Json',
    'Get-FileHash', 'Expand-Archive', 'Compress-Archive', 'Get-PhysicalDisk', 'Get-ScheduledTask',
    'Get-NetFirewallRule', 'Get-NetIPAddress', 'Get-NetRoute', 'Get-NetAdapter', 'New-NetFirewallRule',
    'Get-Volume', 'Get-ComputerInfo', 'Write-Information', 'New-TemporaryFile', 'Get-ItemPropertyValue',
    'Set-ItemPropertyValue', 'Remove-ItemPropertyValue', 'Get-Content -Raw', 'Clear-RecycleBin'
)
$lintViolations = New-Object System.Collections.Generic.List[string]
foreach ($targetPath in $targetFiles) {
    $rel = $targetPath.Substring($root.Length + 1)
    $tokens = $null
    $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($targetPath, [ref]$tokens, [ref]$errors)
    if ($errors -and $errors.Count -gt 0) { $lintViolations.Add($rel + ': no parsea'); continue }
    # Tokens de variables y tipos.
    foreach ($tok in $tokens) {
        if ($tok.Kind -eq 'Variable' -and $tok.Name -ieq 'PSScriptRoot') { $lintViolations.Add($rel + ':' + $tok.Extent.StartLineNumber + ' variable $PSScriptRoot (PS3+)') }
    }
    # Comandos y miembros prohibidos mediante AST.
    $cmds = @($ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.CommandAst] }, $true))
    foreach ($cmd in $cmds) {
        $cmdName = $cmd.GetCommandName()
        if ($cmdName -and ($bannedCommands -contains $cmdName)) { $lintViolations.Add($rel + ':' + $cmd.Extent.StartLineNumber + ' cmdlet ' + $cmdName) }
        $elements = @($cmd.CommandElements | ForEach-Object { $_.Extent.Text })
        if ($cmdName -eq 'Get-ChildItem' -and (($elements -contains '-File') -or ($elements -contains '-Directory'))) { $lintViolations.Add($rel + ':' + $cmd.Extent.StartLineNumber + ' Get-ChildItem -File/-Directory (PS3+)') }
        if ($cmdName -eq 'Get-Content' -and ($elements -contains '-Raw')) { $lintViolations.Add($rel + ':' + $cmd.Extent.StartLineNumber + ' Get-Content -Raw (PS3+)') }
        if ($cmdName -eq 'Get-ChildItem' -and ($elements -contains '-Depth')) { $lintViolations.Add($rel + ':' + $cmd.Extent.StartLineNumber + ' Get-ChildItem -Depth (PS5+)') }
        if ($cmdName -eq 'ForEach-Object' -and (($elements -contains '-Parallel') -or ($elements -contains '-Begin'))) { $lintViolations.Add($rel + ':' + $cmd.Extent.StartLineNumber + ' ForEach-Object moderno (PS7+)') }
    }
    $members = @($ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.InvokeMemberExpressionAst] }, $true))
    foreach ($mem in $members) {
        if ($mem.Member.Extent.Text -eq 'new') { $lintViolations.Add($rel + ':' + $mem.Extent.StartLineNumber + ' ::new() (PS5+)') }
    }
    $types = @($ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.TypeExpressionAst] }, $true))
    foreach ($typeNode in $types) {
        if ($typeNode.TypeName.FullName -match '^ordered$') { $lintViolations.Add($rel + ':' + $typeNode.Extent.StartLineNumber + ' [ordered] (PS3+)') }
    }
    # BOM para archivos con caracteres no ASCII (PS2 interpreta sin BOM como ANSI).
    $bytes = [System.IO.File]::ReadAllBytes($targetPath)
    $hasBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
    $nonAscii = $false
    foreach ($b in $bytes) { if ($b -gt 127) { $nonAscii = $true; break } }
    if ($nonAscii -and -not $hasBom) { $lintViolations.Add($rel + ': contiene caracteres no ASCII sin BOM UTF-8 (PS2 los lee como ANSI)') }
}
if ($lintViolations.Count -eq 0) {
    Add-CheckResult -Group 'ps2' -Name ('Lint PS2/UTF-8 en ' + $targetFiles.Count + ' scripts de destino') -Passed $true -Detail 'Sin patrones PS3+ ni BOM faltante.'
}
else {
    Add-CheckResult -Group 'ps2' -Name ('Lint PS2/UTF-8 en ' + $targetFiles.Count + ' scripts de destino') -Passed $false -Detail ($lintViolations -join ' || ')
}

# 5) Invariantes de configuracion y estructura.
Write-Host "`n[5] Contratos de configuracion y estructura" -ForegroundColor Cyan
$requiredFiles = @(
    'build.ps1', 'PROGRESS.md', 'README.md', 'config\build.config.json', 'config\services.profile.json',
    'config\features.remove.json', 'config\telemetry.blocklist.json', 'config\compatible_apps.json', 'config\checksums.manifest.json',
    'scripts\00_common.ps1', 'scripts\00_research_and_catalog.ps1', 'scripts\01_prepare_env.ps1', 'scripts\02_integrate_updates.ps1',
    'scripts\03_inject_drivers_boot.ps1', 'scripts\04_debloat_optimize.ps1', 'scripts\05_security_hardening.ps1',
    'scripts\06_build_modpack.ps1', 'scripts\07_build_iso.ps1', 'scripts\08_test_vm.ps1',
    'unattend\autounattend.assisted.xml', 'unattend\autounattend.fullauto.xml', 'unattend\validate_unattend.ps1',
    'modpack\Instalar_Win7_Revival_Mod.bat', 'modpack\Apply-ModPack.ps1', 'modpack\AdaptiveMemory.ps1', 'modpack\FirewallHardening.ps1',
    'modpack\Install-ModernEcosystem.ps1', 'modpack\Install-DriversSDIO.ps1', 'modpack\Win7RevivalToolkit.ps1', 'modpack\Verify-Build.ps1',
    'core_postinstall\SetupComplete.cmd', 'core_postinstall\Verify-Build.ps1',
    'docs\COMMUNITY_PATCH_RESEARCH.md', 'docs\DRIVER_COMPATIBILITY.md', 'docs\TROUBLESHOOTING_MATRIX.md', 'docs\USER_GUIDE_ES.md',
    'docs\MODPACK_IMPLEMENTATION.md', 'docs\SOURCE_ISO_AUDIT.md', 'tools\Test-RevivalProject.ps1', 'LICENSE'
)
foreach ($rel in $requiredFiles) {
    $full = Join-Path $root $rel
    $ok = (Test-Path -LiteralPath $full -PathType Leaf)
    $len = 0
    if ($ok) { $len = (Get-Item -LiteralPath $full).Length }
    Add-CheckResult -Group 'estructura' -Name $rel -Passed ($ok -and $len -gt 20) -Detail $(if ($ok) { 'existe, ' + $len + ' bytes' } else { 'ausente' })
}
try {
    $cfg = [System.IO.File]::ReadAllText((Join-Path $root 'config\build.config.json')) | ConvertFrom-Json
    $svc = [System.IO.File]::ReadAllText((Join-Path $root 'config\services.profile.json')) | ConvertFrom-Json
    $feat = [System.IO.File]::ReadAllText((Join-Path $root 'config\features.remove.json')) | ConvertFrom-Json
    $tele = [System.IO.File]::ReadAllText((Join-Path $root 'config\telemetry.blocklist.json')) | ConvertFrom-Json
    $apps = [System.IO.File]::ReadAllText((Join-Path $root 'config\compatible_apps.json')) | ConvertFrom-Json
    # edicion-2026-12-18: Ultimate con paquete de idioma (decisión del responsable); un languagePack exige Ultimate/Enterprise (licencia de Microsoft).
    $edOk = @('Windows 7 PROFESSIONAL', 'Windows 7 ULTIMATE', 'Windows 7 ENTERPRISE') -contains [string]$cfg.targetEdition
    $lpProp = $cfg.PSObject.Properties['languagePack']
    if ($null -ne $lpProp -and -not [string]::IsNullOrWhiteSpace([string]$lpProp.Value)) { $edOk = $edOk -and ([string]$cfg.targetEdition -match '(?i)ULTIMATE|ENTERPRISE') }
    Add-CheckResult -Group 'contrato' -Name 'Arquitectura amd64 y edicion objetivo valida (languagePack solo Ultimate/Enterprise)' -Passed ($cfg.architecture -eq 'amd64' -and $edOk) -Detail ('architecture=' + $cfg.architecture + '; targetEdition=' + $cfg.targetEdition)
    Add-CheckResult -Group 'contrato' -Name 'Limite FAT32 configurado <= 3800 MB y split automatico' -Passed ($cfg.maxWimSizeMB -le 3800 -and $cfg.autoSplitWimIfNeeded -eq $true) -Detail ('maxWimSizeMB=' + $cfg.maxWimSizeMB)
    Add-CheckResult -Group 'contrato' -Name 'Perfil seleccionado existe y wuauserv=4 en ambos perfiles' -Passed (($svc.profiles.PSObject.Properties.Name -contains $cfg.profile) -and ($svc.profiles.'UltraLight-2GB'.wuauserv -eq 4) -and ($svc.profiles.'Balanced-4GB'.wuauserv -eq 4)) -Detail ('profile=' + $cfg.profile)
    $protectedCore = @('Printing-Foundation-Features', 'NetFx3', 'MMCSS', 'Audiosrv', 'WMI', 'Task Scheduler', 'MpsSvc', 'Cryptographic Services', 'DHCP', 'DNS Client', 'Plug and Play')
    $intersection = @($feat.features | Where-Object { $protectedCore -contains $_ })
    Add-CheckResult -Group 'contrato' -Name 'Features a retirar no incluyen componentes protegidos' -Passed ($intersection.Count -eq 0) -Detail ($intersection -join ', ')
    $needTele = @('KB2952664', 'KB3068708', 'KB3075249', 'KB3080149', 'KB3035583', 'KB2976978', 'KB3150513', 'KB4493132', 'KB4524752')
    $haveTele = @($tele.packages | ForEach-Object { $_.kb })
    $missingTele = @($needTele | Where-Object { $haveTele -notcontains $_ })
    Add-CheckResult -Group 'contrato' -Name 'Blocklist de telemetria/GWX/EOS completa (9 KBs)' -Passed ($missingTele.Count -eq 0) -Detail ('faltan: ' + ($missingTele -join ', '))
    $appsArray = @($apps.apps)
    $ids = @($appsArray | ForEach-Object { $_.id })
    $uniqueIds = @($ids | Sort-Object -Unique)
    $validApps = ($appsArray.Count -ge 10 -and $ids -notcontains $null -and $ids -notcontains '' -and $ids.Count -eq $uniqueIds.Count)
    Add-CheckResult -Group 'contrato' -Name 'Catalogo compatible_apps.json con ids unicos' -Passed $validApps -Detail ($appsArray.Count.ToString() + ' apps, ids unicos=' + $uniqueIds.Count)
}
catch { Add-CheckResult -Group 'contrato' -Name 'Lectura de invariantes' -Passed $false -Detail $_.Exception.Message }

$total = $script:CheckResults.Count
$failed = @($script:CheckResults | Where-Object { -not $_.passed })
$summary = [ordered]@{
    schemaVersion = 1
    generatedAt = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    root = $root
    parser = $PSVersionTable.PSVersion.ToString()
    totalChecks = $total
    failedChecks = $failed.Count
    success = ($failed.Count -eq 0)
    checks = @($script:CheckResults.ToArray())
}
if (-not $NoReport) {
    $logs = Join-Path $root 'logs'
    if (-not (Test-Path -LiteralPath $logs)) { New-Item -ItemType Directory -Path $logs -Force | Out-Null }
    [System.IO.File]::WriteAllText((Join-Path $logs 'project_validation.json'), ($summary | ConvertTo-Json -Depth 6), (New-Object System.Text.UTF8Encoding($false)))
}
Write-Host ("`nResultado: " + ($total - $failed.Count) + '/' + $total + ' comprobaciones correctas.') -ForegroundColor $(if ($failed.Count -eq 0) { 'Green' } else { 'Red' })
if ($failed.Count -eq 0) { exit 0 } else { exit 1 }
