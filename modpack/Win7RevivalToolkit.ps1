#requires -Version 2.0
<#
.SYNOPSIS
    Centro Win7 Revival: panel WinForms en español con 7 herramientas.
.DESCRIPTION
    100% Windows PowerShell 2.0 / .NET 2.0 (WinForms). No usa XAML ni módulos
    externos. Se relanza con -STA si el hilo actual no es STA. Los botones que
    requieren administrador piden reabrir el panel elevado (UAC) si hace falta.
    Los trabajos largos se ejecutan en un proceso hijo de Windows PowerShell
    mientras el panel bombea mensajes con Application.DoEvents.
#>
param()

$ErrorActionPreference = 'Stop'
$script:ScriptPath = $MyInvocation.MyCommand.Path
$script:ScriptDir = Split-Path -Parent $script:ScriptPath
. (Join-Path $script:ScriptDir 'lib\Revival.Common.ps1')
. (Join-Path $script:ScriptDir 'lib\Revival.Hardware.ps1')
. (Join-Path $script:ScriptDir 'lib\Revival.ModernApps.ps1')

# ----------------------------------------------------------------------
# Relanzar con -STA si el hilo actual no es STA
# ----------------------------------------------------------------------
$currentApartment = [System.Threading.Thread]::CurrentThread.GetApartmentState()
if ($currentApartment -ne [System.Threading.ApartmentState]::STA) {
    $psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $argLine = '-NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "' + $script:ScriptPath + '"'
    try {
        Start-Process -FilePath $psExe -ArgumentList $argLine -WorkingDirectory $script:ScriptDir -ErrorAction Stop | Out-Null
        exit 0
    }
    catch {
        try { [System.Windows.Forms.MessageBox]::Show('No se pudo relanzar el Centro en modo STA: ' + $_.Exception.Message, 'Centro Win7 Revival') | Out-Null } catch { }
        exit 1
    }
}

try {
    Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
    Add-Type -AssemblyName System.Drawing -ErrorAction Stop
}
catch {
    Write-Host ('No se pudieron cargar las bibliotecas WinForms: ' + $_.Exception.Message) -ForegroundColor Red
    exit 1
}

$logFile = Initialize-RevivalLog -Name 'Toolkit'
$script:ToolkitLogFile = $logFile
$script:Version = Get-RevivalModpackVersion
$script:Busy = $false
$script:ActionButtons = @()
$script:StatusLabel = $null
$script:MainForm = $null
$script:CatalogForm = $null
$script:CatalogList = $null
$script:CatalogDetail = $null
$script:CatalogInstallButton = $null
$script:Catalog = $null
$script:CatalogSettings = $null
$script:DiagForm = $null
$script:DiagText = $null
$script:DiagPath = ''

$script:ToolkitEs = [System.Globalization.CultureInfo]::GetCultureInfo('es-ES')

function Show-ToolkitInfo {
    param([string]$Message, [string]$Title = 'Centro Win7 Revival', [string]$Icon = 'Information')
    $iconValue = [System.Windows.Forms.MessageBoxIcon]::Information
    if ($Icon -eq 'Warning') { $iconValue = [System.Windows.Forms.MessageBoxIcon]::Warning }
    elseif ($Icon -eq 'Error') { $iconValue = [System.Windows.Forms.MessageBoxIcon]::Error }
    [void][System.Windows.Forms.MessageBox]::Show($Message, $Title, [System.Windows.Forms.MessageBoxButtons]::OK, $iconValue)
}

function Show-ToolkitQuestion {
    param([string]$Message, [string]$Title = 'Centro Win7 Revival')
    $result = [System.Windows.Forms.MessageBox]::Show($Message, $Title, [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Question)
    return ($result -eq [System.Windows.Forms.DialogResult]::Yes)
}

function Set-ToolkitBusy {
    param([bool]$Busy, [string]$Status = '')
    $script:Busy = $Busy
    foreach ($b in $script:ActionButtons) {
        if ($null -ne $b) { $b.Enabled = (-not $Busy) }
    }
    if ($null -ne $script:StatusLabel -and -not (Test-RevivalStringEmpty $Status)) { $script:StatusLabel.Text = $Status }
    try {
        if ($Busy) { $script:MainForm.Cursor = [System.Windows.Forms.Cursors]::WaitCursor }
        else { $script:MainForm.Cursor = [System.Windows.Forms.Cursors]::Default }
    }
    catch { }
    try { [System.Windows.Forms.Application]::DoEvents() } catch { }
}

function Get-ToolkitPsExe {
    return (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe')
}

function Invoke-ToolkitChildScript {
    <#
    .SYNOPSIS
        Ejecuta un script hijo con Windows PowerShell, bombea la cola de
        mensajes de WinForms mientras espera y devuelve el código de salida.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$ScriptName,
        [string]$Arguments = '',
        [string]$Status = 'Ejecutando...'
    )
    $scriptPath = Join-Path $script:ScriptDir $ScriptName
    if (-not (Test-Path -LiteralPath $scriptPath)) {
        throw ('No se encontró el script necesario: ' + $scriptPath)
    }
    Set-ToolkitBusy -Busy $true -Status $Status
    $proc = $null
    try {
        $argLine = '-NoProfile -ExecutionPolicy Bypass -File "' + $scriptPath + '"'
        if (-not (Test-RevivalStringEmpty $Arguments)) { $argLine = $argLine + ' ' + $Arguments }
        $proc = Start-Process -FilePath (Get-ToolkitPsExe) -ArgumentList $argLine -PassThru -WindowStyle Hidden -WorkingDirectory $script:ScriptDir -ErrorAction Stop
        if ($null -eq $proc) { throw 'No se pudo iniciar el proceso hijo de PowerShell.' }
        try { $null = $proc.Handle } catch { }
        while (-not $proc.HasExited) {
            [System.Windows.Forms.Application]::DoEvents()
            Start-Sleep -Milliseconds 120
        }
        try { $proc.Refresh() } catch { }
        $code = [int]$proc.ExitCode
        return $code
    }
    finally {
        if ($null -ne $proc) {
            try { $proc.Dispose() } catch { }
        }
        Set-ToolkitBusy -Busy $false -Status 'Listo.'
    }
}

function Request-ToolkitElevation {
    if (Test-RevivalAdministrator) { return $true }
    $answer = Show-ToolkitQuestion -Title 'Permisos de administrador' -Message ("Esta acción requiere permisos de Administrador." + [Environment]::NewLine + [Environment]::NewLine + "¿Desea reabrir el Centro Win7 Revival con permisos elevados (UAC)? La ventana actual se cerrará si acepta.")
    if (-not $answer) { return $false }
    try {
        $argLine = '-NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "' + $script:ScriptPath + '"'
        Start-Process -FilePath (Get-ToolkitPsExe) -ArgumentList $argLine -WorkingDirectory $script:ScriptDir -Verb 'RunAs' -ErrorAction Stop | Out-Null
        if ($null -ne $script:MainForm) { $script:MainForm.Close() }
        return $true
    }
    catch {
        Show-ToolkitInfo -Title 'Elevación cancelada' -Icon 'Warning' -Message ('No se pudo iniciar el Centro con permisos elevados: ' + $_.Exception.Message)
        return $false
    }
}

# ----------------------------------------------------------------------
# Botón 1: SDIO
# ----------------------------------------------------------------------
function Start-ToolkitSdio {
    if (-not (Request-ToolkitElevation)) { return }
    # instalar-drivers-2026-12-18: si existe el instalador de un clic, se prepara SDIO sin abrirlo y se ejecuta
    # Instalar-Drivers.cmd (drivers incluidos + SDIO automatico + SDIO en linea si hay internet).
    $oneClick = Join-Path $script:ScriptDir 'Instalar-Drivers.cmd'
    if (Test-Path -LiteralPath $oneClick -PathType Leaf) {
        try {
            $prep = Invoke-ToolkitChildScript -ScriptName 'Install-DriversSDIO.ps1' -Arguments '-Quiet -NoPrompt' -Status 'Preparando SDIO y DriverPacks...'
            if ($prep -ne 0 -and $prep -ne 10) { Write-RevivalLog -Message ('Install-DriversSDIO.ps1 devolvio ' + $prep + '; se continua con los drivers incluidos.') -Level 'WARN' }
            Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\cmd.exe') -ArgumentList ('/c "' + $oneClick + '"') -WorkingDirectory $script:ScriptDir -ErrorAction Stop | Out-Null
            Show-ToolkitInfo -Title 'Instalar drivers' -Message ("Se abrio el instalador automatico de drivers." + [Environment]::NewLine + "Instala los drivers incluidos, luego SDIO sin internet y, si hay conexion, abre SDIO para descargar lo que falte." + [Environment]::NewLine + [Environment]::NewLine + "Informe en C:\ProgramData\Win7Revival\Logs.")
            return
        }
        catch {
            Write-RevivalLog -Message ('Instalar-Drivers.cmd: error: ' + $_.Exception.Message + '; se usa el flujo SDIO clasico.') -Level 'WARN'
        }
    }
    try {
        $code = Invoke-ToolkitChildScript -ScriptName 'Install-DriversSDIO.ps1' -Arguments '-Launch -Quiet -NoPrompt' -Status 'Preparando SDIO y DriverPacks...'
        if ($code -eq 0) {
            Show-ToolkitInfo -Title 'SDIO' -Message ("SDIO se está abriendo." + [Environment]::NewLine + "Seleccione el escaneo de GPU, Audio, Chipset, Wi-Fi o Chromebook. Los índices y DriverPacks offline están en C:\RevivalTools\SDIO." + [Environment]::NewLine + [Environment]::NewLine + "Algunos controladores pueden requerir conexión o instalación manual. Consulte el registro para más detalle.")
        }
        elseif ($code -eq 10) {
            Show-ToolkitInfo -Title 'SDIO no incluido' -Icon 'Warning' -Message ("No se encontró un ejecutable SDIO x64 válido en payloads\SDIO." + [Environment]::NewLine + [Environment]::NewLine + "SDIO y sus DriverPacks son un payload opcional. Coloque SDIO x64 (por ejemplo SDIO_x64_*.exe), la carpeta de índices y los DriverPacks offline en la raíz del ModPack, dentro de payloads\SDIO. No se descargó nada.")
        }
        else {
            Show-ToolkitInfo -Title 'SDIO' -Icon 'Warning' -Message ('No se pudo preparar o abrir SDIO (código ' + $code + '). Revise el registro en ' + (Get-RevivalLogDirectory) + '.')
        }
    }
    catch {
        Write-RevivalLog -Message ('Botón SDIO: error: ' + $_.Exception.Message) -Level 'ERROR'
        Show-ToolkitInfo -Title 'SDIO' -Icon 'Error' -Message ('Error al invocar SDIO: ' + $_.Exception.Message)
    }
}

# ----------------------------------------------------------------------
# Botón 2: Tienda de aplicaciones modernas
# ----------------------------------------------------------------------
function Get-ToolkitAppDetailText {
    param([object]$App, [object]$Status)
    $lines = @()
    $lines += $App.name + '  (nivel ' + $App.level + ')'
    $lines += 'ID: ' + $App.id
    if (-not (Test-RevivalStringEmpty $App.category)) { $lines += 'Categoría: ' + $App.category }
    $lines += ''
    if (-not (Test-RevivalStringEmpty $App.description)) { $lines += $App.description; $lines += '' }
    $lines += 'Estado: ' + $Status.Text
    if (-not (Test-RevivalStringEmpty $Status.Hint)) { $lines += 'Orientación: ' + $Status.Hint }
    if (-not (Test-RevivalStringEmpty $App.silentArgs) -and $App.installerType -ne 'browser' -and $App.installerType -ne 'mesa' -and $App.installerType -ne 'onecore') { $lines += 'Argumentos silenciosos: ' + $App.silentArgs }
    if (-not (Test-RevivalStringEmpty $App.downloadUrl)) { $lines += 'Enlace de referencia: ' + $App.downloadUrl }
    if (-not (Test-RevivalStringEmpty $App.sha256)) { $lines += 'SHA-256 en catálogo: ' + $App.sha256 } else { $lines += 'SHA-256 en catálogo: no informado (no se descarga automáticamente).' }
    if ($App.requiresReboot) { $lines += 'Puede requerir reinicio.' }
    return ($lines -join [Environment]::NewLine)
}

function Update-ToolkitCatalogDetail {
    if ($null -eq $script:CatalogList -or $null -eq $script:CatalogDetail) { return }
    if ($script:CatalogList.SelectedItems.Count -eq 0) {
        $script:CatalogDetail.Text = 'Seleccione una aplicación para ver su descripción y estado.'
        return
    }
    $id = [string]$script:CatalogList.SelectedItems[0].Tag
    $app = Get-RevivalAppById -Catalog $script:Catalog -AppId $id
    if ($null -eq $app) { $script:CatalogDetail.Text = ''; return }
    $status = Get-RevivalAppUiStatus -App $app -Settings $script:CatalogSettings
    $script:CatalogDetail.Text = Get-ToolkitAppDetailText -App $app -Status $status
}

function Update-ToolkitCatalogList {
    if ($null -eq $script:CatalogList) { return }
    $script:Catalog = Get-RevivalAppCatalog
    $script:CatalogSettings = Get-RevivalSettings
    $script:CatalogList.BeginUpdate()
    try {
        $script:CatalogList.Items.Clear()
        if (-not $script:Catalog.Loaded) {
            $item = New-Object System.Windows.Forms.ListViewItem('No se pudo cargar el catálogo: ' + $script:Catalog.Error)
            [void]$script:CatalogList.Items.Add($item)
            return
        }
        foreach ($app in @($script:Catalog.Apps)) {
            if (-not $app.visibleInStore) { continue }
            $status = Get-RevivalAppUiStatus -App $app -Settings $script:CatalogSettings
            $item = New-Object System.Windows.Forms.ListViewItem([string]$app.name)
            [void]$item.SubItems.Add('Nivel ' + $app.level)
            [void]$item.SubItems.Add([string]$status.Text)
            $item.Tag = [string]$app.id
            [void]$script:CatalogList.Items.Add($item)
        }
    }
    finally {
        $script:CatalogList.EndUpdate()
    }
    if ($script:CatalogList.Items.Count -gt 0) { $script:CatalogList.Items[0].Selected = $true }
    Update-ToolkitCatalogDetail
}

function Start-ToolkitCatalogInstall {
    try {
        if ($null -eq $script:CatalogList -or $script:CatalogList.SelectedItems.Count -eq 0) {
            Show-ToolkitInfo -Title 'Tienda' -Icon 'Warning' -Message 'Seleccione una aplicación de la lista.'
            return
        }
        $id = [string]$script:CatalogList.SelectedItems[0].Tag
        $app = Get-RevivalAppById -Catalog $script:Catalog -AppId $id
        if ($null -eq $app) { return }
        $settings = Get-RevivalSettings
        $status = Get-RevivalAppUiStatus -App $app -Settings $settings
        if (-not $status.Enabled) {
            Show-ToolkitInfo -Title ('No disponible: ' + $app.name) -Icon 'Warning' -Message ($status.Text + [Environment]::NewLine + [Environment]::NewLine + $status.Hint)
            return
        }
        if (-not $status.CanInstall) {
            $msg = $status.Text + [Environment]::NewLine + [Environment]::NewLine + $status.Hint
            if (-not (Test-RevivalStringEmpty $app.downloadUrl)) { $msg = $msg + [Environment]::NewLine + [Environment]::NewLine + 'Enlace de descarga manual: ' + $app.downloadUrl }
            Show-ToolkitInfo -Title ('No se puede instalar automáticamente: ' + $app.name) -Icon 'Warning' -Message $msg
            return
        }
        if (-not (Request-ToolkitElevation)) { return }
        $confirm = Show-ToolkitQuestion -Title 'Instalar aplicación' -Message ('¿Instalar ahora "' + $app.name + '"?' + [Environment]::NewLine + [Environment]::NewLine + 'Se usará el payload local o la descarga HTTPS verificada por SHA-256 si el catálogo la ofrece. La instalación puede tardar; el panel seguirá respondiendo. Revise el registro al terminar.')
        if (-not $confirm) { return }
        if ($null -ne $script:CatalogInstallButton) { $script:CatalogInstallButton.Enabled = $false }
        try {
            $code = Invoke-ToolkitChildScript -ScriptName 'Install-ModernEcosystem.ps1' -Arguments ('-AppId "' + $id + '"') -Status ('Instalando ' + $app.name + '...')
        }
        finally {
            if ($null -ne $script:CatalogInstallButton) { $script:CatalogInstallButton.Enabled = $true }
        }
        if ($code -eq 0) {
            Show-ToolkitInfo -Title 'Instalación finalizada' -Message ('El proceso de "' + $app.name + '" terminó correctamente (código 0).' + [Environment]::NewLine + [Environment]::NewLine + 'Si la app requiere configuración manual o reinicio, el detalle está en el registro: ' + (Get-RevivalLogDirectory))
        }
        elseif ($code -eq 2) {
            Show-ToolkitInfo -Title 'Permisos' -Icon 'Warning' -Message 'La instalación requiere permisos de administrador.'
        }
        elseif ($code -eq 3) {
            Show-ToolkitInfo -Title 'Plataforma' -Icon 'Warning' -Message 'La instalación está destinada a Windows 7 SP1 x64; este equipo no coincide.'
        }
        else {
            Show-ToolkitInfo -Title 'Instalación no completada' -Icon 'Warning' -Message ('No se pudo completar "' + $app.name + '" (código ' + $code + '). Revise el motivo en el registro: ' + (Get-RevivalLogDirectory))
        }
        Update-ToolkitCatalogList
    }
    catch {
        Write-RevivalLog -Message ('Tienda: error: ' + $_.Exception.Message) -Level 'ERROR'
        Show-ToolkitInfo -Title 'Tienda' -Icon 'Error' -Message ('Error en la instalación: ' + $_.Exception.Message)
    }
}

function Show-ToolkitCatalog {
    if (-not (Request-ToolkitElevation)) { return }
    $form = New-Object System.Windows.Forms.Form
    $form.Text = 'Tienda de Aplicaciones Modernas Compatibles - Centro Win7 Revival'
    $form.ClientSize = New-Object System.Drawing.Size(820, 600)
    $form.StartPosition = 'CenterParent'
    $form.FormBorderStyle = 'FixedDialog'
    $form.MaximizeBox = $false
    $form.MinimizeBox = $false
    $form.BackColor = [System.Drawing.Color]::FromArgb(244, 246, 248)
    $form.Font = New-Object System.Drawing.Font('Segoe UI', 9.0)
    $script:CatalogForm = $form

    $intro = New-Object System.Windows.Forms.Label
    $intro.Text = 'Catálogo de runtimes, navegadores y utilidades compatibles. Sólo se instalan artefactos presentes en payloads\apps o descargas HTTPS con SHA-256 verificado; el resto muestra orientación de descarga manual.'
    $intro.Location = New-Object System.Drawing.Point(16, 12)
    $intro.Size = New-Object System.Drawing.Size(788, 44)
    $form.Controls.Add($intro)

    $list = New-Object System.Windows.Forms.ListView
    $list.Location = New-Object System.Drawing.Point(16, 62)
    $list.Size = New-Object System.Drawing.Size(788, 210)
    $list.View = [System.Windows.Forms.View]::Details
    $list.FullRowSelect = $true
    $list.GridLines = $true
    $list.HideSelection = $false
    $list.MultiSelect = $false
    [void]$list.Columns.Add('Aplicación', 340)
    [void]$list.Columns.Add('Nivel', 64)
    [void]$list.Columns.Add('Estado del payload', 360)
    $script:CatalogList = $list
    $form.Controls.Add($list)

    $detail = New-Object System.Windows.Forms.TextBox
    $detail.Location = New-Object System.Drawing.Point(16, 282)
    $detail.Size = New-Object System.Drawing.Size(788, 244)
    $detail.Multiline = $true
    $detail.ReadOnly = $true
    $detail.ScrollBars = [System.Windows.Forms.ScrollBars]::Vertical
    $detail.BackColor = [System.Drawing.Color]::White
    $detail.Font = New-Object System.Drawing.Font('Segoe UI', 9.0)
    $script:CatalogDetail = $detail
    $form.Controls.Add($detail)

    $installBtn = New-Object System.Windows.Forms.Button
    $installBtn.Text = 'Instalar seleccionada'
    $installBtn.Location = New-Object System.Drawing.Point(16, 542)
    $installBtn.Size = New-Object System.Drawing.Size(180, 36)
    $installBtn.BackColor = [System.Drawing.Color]::FromArgb(21, 50, 74)
    $installBtn.ForeColor = [System.Drawing.Color]::White
    $installBtn.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $installBtn.FlatAppearance.BorderSize = 0
    $installBtn.Font = New-Object System.Drawing.Font('Segoe UI', 9.5, [System.Drawing.FontStyle]::Bold)
    $script:CatalogInstallButton = $installBtn
    $form.Controls.Add($installBtn)

    $refreshBtn = New-Object System.Windows.Forms.Button
    $refreshBtn.Text = 'Actualizar lista'
    $refreshBtn.Location = New-Object System.Drawing.Point(208, 542)
    $refreshBtn.Size = New-Object System.Drawing.Size(150, 36)
    $refreshBtn.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $refreshBtn.BackColor = [System.Drawing.Color]::White
    $form.Controls.Add($refreshBtn)

    $closeBtn = New-Object System.Windows.Forms.Button
    $closeBtn.Text = 'Cerrar'
    $closeBtn.Location = New-Object System.Drawing.Point(704, 542)
    $closeBtn.Size = New-Object System.Drawing.Size(100, 36)
    $closeBtn.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $closeBtn.BackColor = [System.Drawing.Color]::White
    $form.Controls.Add($closeBtn)
    $form.CancelButton = $closeBtn

    $list.Add_SelectedIndexChanged({ Update-ToolkitCatalogDetail })
    $installBtn.Add_Click({ Start-ToolkitCatalogInstall })
    $refreshBtn.Add_Click({ Update-ToolkitCatalogList })
    $closeBtn.Add_Click({ $script:CatalogForm.Close() })

    Update-ToolkitCatalogList
    [void]$form.ShowDialog($script:MainForm)
    $script:CatalogForm = $null
    $script:CatalogList = $null
    $script:CatalogDetail = $null
    $script:CatalogInstallButton = $null
}

function Start-ToolkitCatalog {
    try { Show-ToolkitCatalog }
    catch {
        Write-RevivalLog -Message ('Tienda: error al abrir: ' + $_.Exception.Message) -Level 'ERROR'
        Show-ToolkitInfo -Title 'Tienda' -Icon 'Error' -Message ('No se pudo abrir la tienda: ' + $_.Exception.Message)
    }
}

# ----------------------------------------------------------------------
# Botón 3: VxKex-NEXT
# ----------------------------------------------------------------------
function Test-ToolkitVxKexInstalled {
    $paths = @()
    if (-not (Test-RevivalStringEmpty $env:ProgramFiles)) { $paths += (Join-Path $env:ProgramFiles 'VxKex') }
    if (-not (Test-RevivalStringEmpty ${env:ProgramFiles(x86)})) { $paths += (Join-Path ${env:ProgramFiles(x86)} 'VxKex') }
    foreach ($p in $paths) { if (Test-Path -LiteralPath $p) { return $true } }
    return $false
}

function Start-ToolkitVxKex {
    try {
        $installed = Test-ToolkitVxKexInstalled
        $catalog = Get-RevivalAppCatalog
        $app = $null
        if ($catalog.Loaded) { $app = Get-RevivalAppById -Catalog $catalog -AppId 'vxkex-next' }
        if (-not $installed) {
            $payloadStatus = $null
            if ($null -ne $app) { $payloadStatus = Get-RevivalAppUiStatus -App $app }
            if ($null -ne $payloadStatus -and $payloadStatus.CanInstall) {
                $answer = Show-ToolkitQuestion -Title 'VxKex-NEXT' -Message ('VxKex-NEXT no parece estar instalado.' + [Environment]::NewLine + [Environment]::NewLine + '¿Instalarlo ahora desde el payload local con /SILENTUNATTEND? Después podrá activarlo por programa desde Propiedades > pestaña VxKex. El navegador u otro programa se cierra y vuelve a abrir manualmente tras activarlo.')
                if ($answer) {
                    if (-not (Request-ToolkitElevation)) { return }
                    $code = Invoke-ToolkitChildScript -ScriptName 'Install-ModernEcosystem.ps1' -Arguments '-AppId "vxkex-next"' -Status 'Instalando VxKex-NEXT...'
                    if ($code -eq 0) {
                        $installed = Test-ToolkitVxKexInstalled
                        if ($installed) { Show-ToolkitInfo -Title 'VxKex-NEXT' -Message 'VxKex-NEXT se instaló correctamente. Ahora seleccione el programa .exe que desea ejecutar con compatibilidad moderna.' }
                        else { Show-ToolkitInfo -Title 'VxKex-NEXT' -Icon 'Warning' -Message 'El instalador terminó con código 0, pero no se pudo confirmar la carpeta C:\Program Files\VxKex. Revise el registro antes de continuar; se abrirá el selector de todas formas.' }
                    }
                    else {
                        Show-ToolkitInfo -Title 'VxKex-NEXT' -Icon 'Warning' -Message ('No se pudo instalar VxKex-NEXT (código ' + $code + '). Revise el registro en ' + (Get-RevivalLogDirectory) + '.')
                        return
                    }
                }
                else { return }
            }
            else {
                $hint = ''
                if ($null -ne $app) { $hint = $app.manualHint }
                $msg = 'No se encontró VxKex-NEXT instalado ni un payload local válido para instalarlo. Este ModPack no descarga binarios sin SHA-256 verificado.' + [Environment]::NewLine + [Environment]::NewLine + $hint + [Environment]::NewLine + [Environment]::NewLine + 'Proyecto oficial: https://github.com/YuZhouRen86/VxKex-NEXT/releases'
                if ($null -ne $app -and -not (Test-RevivalStringEmpty $app.downloadUrl)) { $msg = $msg + [Environment]::NewLine + 'Enlace: ' + $app.downloadUrl }
                Show-ToolkitInfo -Title 'VxKex-NEXT no disponible' -Icon 'Warning' -Message $msg
                return
            }
        }
        $dialog = New-Object System.Windows.Forms.OpenFileDialog
        $dialog.Title = 'Seleccione el programa .exe para usar con VxKex-NEXT'
        $dialog.Filter = 'Programas (*.exe)|*.exe'
        $dialog.CheckFileExists = $true
        $dialog.Multiselect = $false
        $dialog.RestoreDirectory = $true
        if ($dialog.ShowDialog($script:MainForm) -ne [System.Windows.Forms.DialogResult]::OK) { return }
        $selectedExe = [string]$dialog.FileName
        try { [System.Windows.Forms.Clipboard]::SetText($selectedExe) } catch { }
        $opened = $false
        try {
            Start-Process -FilePath $selectedExe -Verb 'Properties' -ErrorAction Stop | Out-Null
            $opened = $true
        }
        catch { $opened = $false }
        $guide = @()
        $guide += 'Programa seleccionado:'
        $guide += $selectedExe
        $guide += ''
        if ($opened) { $guide += 'Se abrió la hoja de Propiedades de ese ejecutable (la ruta también quedó en el portapapeles).' }
        else { $guide += 'No se pudo abrir automáticamente Propiedades. La ruta quedó en el portapapeles: haga clic derecho en el .exe > Propiedades.' }
        $guide += ''
        $guide += 'Pasos para activar VxKex-NEXT (interfaz real del proyecto):'
        $guide += '1. En Propiedades, abra la pestaña "VxKex".'
        $guide += '2. Marque la casilla "Enable VxKex NEXT for this program" (o el texto equivalente en español de su versión).'
        $guide += '3. Acepte y vuelva a iniciar el programa manualmente.'
        $guide += ''
        $guide += 'El Centro NO marca la casilla por usted ni puede confirmar si quedó activada: esta utilidad no ha verificado la interfaz de su versión de VxKex y no escribe a ciegas las claves IFEO del registro. Si la pestaña VxKex no aparece, confirme que VxKex-NEXT esté instalado y vuelva a abrir Propiedades.'
        $guide += ''
        $guide += 'Nota del proyecto: algunos programas (p. ej. navegadores Chromium o IDEs JetBrains) pueden fallar al habilitar VxKex junto a 0patch Agent. Consulte la Application Compatibility List.docx de la carpeta de instalación de VxKex.'
        if (-not $installed) { $guide += [Environment]::NewLine + 'Aviso: no se confirmó la instalación de VxKex-NEXT en las rutas estándar; la pestaña podría no existir todavía.' }
        Show-ToolkitInfo -Title 'Activar VxKex-NEXT en un programa' -Message ($guide -join [Environment]::NewLine)
    }
    catch {
        Write-RevivalLog -Message ('Botón VxKex: error: ' + $_.Exception.Message) -Level 'ERROR'
        Show-ToolkitInfo -Title 'VxKex-NEXT' -Icon 'Error' -Message ('Error en el asistente de VxKex: ' + $_.Exception.Message)
    }
}

# ----------------------------------------------------------------------
# Botón 4: Limpieza de temporales del perfil y working set propio
# ----------------------------------------------------------------------
function Invoke-ToolkitCleanup {
    Set-ToolkitBusy -Busy $true -Status 'Limpiando temporales del usuario y liberando memoria de trabajo...'
    $deletedFiles = 0
    $skippedFiles = 0
    $freedBytes = 0.0
    $tempRoot = ''
    try {
        $localAppData = [Environment]::GetFolderPath('LocalApplicationData')
        $userProfile = [Environment]::GetFolderPath('UserProfile')
        $candidate = ''
        if (-not (Test-RevivalStringEmpty $localAppData)) { $candidate = Join-Path $localAppData 'Temp' }
        if (Test-RevivalStringEmpty $candidate -or -not (Test-Path -LiteralPath $candidate)) { $candidate = [System.IO.Path]::GetTempPath() }
        $tempRoot = [System.IO.Path]::GetFullPath($candidate).TrimEnd('\')
        $profileRoot = [System.IO.Path]::GetFullPath($userProfile).TrimEnd('\')
        $allowed = $true
        if (Test-RevivalStringEmpty $tempRoot -or -not (Test-Path -LiteralPath $tempRoot)) { $allowed = $false }
        if ($allowed -and -not $tempRoot.StartsWith($profileRoot + '\', [System.StringComparison]::OrdinalIgnoreCase)) { $allowed = $false }
        if ($allowed -and (Split-Path -Leaf $tempRoot) -ine 'Temp') { $allowed = $false }
        if ($allowed -and ($tempRoot -match '(?i)\\(System32|WinSxS|Windows)(\\|$)')) { $allowed = $false }
        if (-not $allowed) {
            throw ('La carpeta temporal del usuario no superó la comprobación de seguridad: ' + $tempRoot)
        }

        $pendingDirs = New-Object System.Collections.ArrayList
        $stack = New-Object System.Collections.ArrayList
        [void]$stack.Add($tempRoot)
        while ($stack.Count -gt 0) {
            $dir = [string]$stack[$stack.Count - 1]
            $stack.RemoveAt($stack.Count - 1)
            try {
                $attrs = [System.IO.File]::GetAttributes($dir)
                if (($attrs -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
                if ([string]$dir -ine $tempRoot) { [void]$pendingDirs.Add($dir) }
                $files = @([System.IO.Directory]::GetFiles($dir))
                foreach ($file in $files) {
                    try {
                        $info = New-Object System.IO.FileInfo($file)
                        $len = [double]$info.Length
                        [System.IO.File]::Delete($file)
                        $deletedFiles++
                        $freedBytes += $len
                    }
                    catch { $skippedFiles++ }
                }
                $subDirs = @([System.IO.Directory]::GetDirectories($dir))
                foreach ($sub in $subDirs) {
                    try {
                        $sattrs = [System.IO.File]::GetAttributes($sub)
                        if (($sattrs -band [System.IO.FileAttributes]::ReparsePoint) -eq 0) { [void]$stack.Add($sub) }
                    }
                    catch { }
                }
            }
            catch {
                $skippedFiles++
            }
        }
        # Borrar subcarpetas vacías de más profunda a menos profunda; nunca la raíz Temp.
        $sortedDirs = @($pendingDirs | Sort-Object -Property Length -Descending)
        foreach ($d in $sortedDirs) {
            try { [System.IO.Directory]::Delete($d, $false) } catch { }
        }
    }
    catch {
        Write-RevivalLog -Message ('Limpieza: error: ' + $_.Exception.Message) -Level 'ERROR'
        Set-ToolkitBusy -Busy $false -Status 'Listo.'
        Show-ToolkitInfo -Title 'Limpieza de temporales' -Icon 'Error' -Message ('No se realizó la limpieza por una comprobación de seguridad: ' + $_.Exception.Message)
        return
    }

    $freedMB = [Math]::Round($freedBytes / 1MB, 2)
    $trim = Clear-RevivalWorkingSet
    $ramText = ''
    if ($trim.Success) {
        $ramText = 'Memoria de trabajo de este panel: ' + $trim.BeforeMB + ' MB -> ' + $trim.AfterMB + ' MB (reducción aproximada de ' + $trim.FreedMB + ' MB).'
    }
    else {
        $ramText = 'No se pudo reducir el conjunto de trabajo de este panel' + $(if (-not (Test-RevivalStringEmpty $trim.Message)) { ': ' + $trim.Message } else { '.' })
    }
    $summary = @()
    $summary += 'Limpieza de temporales del usuario finalizada.'
    $summary += ''
    $summary += 'Carpeta revisada: ' + $tempRoot
    $summary += 'Archivos eliminados: ' + $deletedFiles + ' (' + $freedMB + ' MB liberados aproximadamente).'
    $summary += 'Archivos omitidos por estar en uso, ser recientes o no tener permiso: ' + $skippedFiles + '.'
    $summary += 'Sólo se borraron archivos de la carpeta temporal del perfil actual; no se tocaron System32, WinSxS, documentos del usuario ni otros perfiles. Los archivos en uso se omitieron sin forzar su cierre.'
    $summary += ''
    $summary += $ramText
    $summary += 'Se ejecutó GC y EmptyWorkingSet únicamente sobre el proceso de este panel. Esto reduce su propio conjunto de trabajo; no libera la RAM de otros procesos ni garantiza que Windows no vuelva a paginar esas páginas. El sistema puede mostrar la memoria en caché como disponible.'
    $summary += ''
    $summary += 'Registro: ' + (Get-RevivalLogDirectory)
    Write-RevivalLog -Message ('Limpieza: eliminados=' + $deletedFiles + '; omitidos=' + $skippedFiles + '; MB=' + $freedMB + '; working set previo=' + $trim.BeforeMB + '; posterior=' + $trim.AfterMB + '; reducción=' + $trim.FreedMB + '.') -Level 'OK'
    Set-ToolkitBusy -Busy $false -Status 'Listo.'
    Show-ToolkitInfo -Title 'Limpieza de temporales y memoria' -Message ($summary -join [Environment]::NewLine)
}

function Start-ToolkitCleanup {
    try { Invoke-ToolkitCleanup }
    catch {
        Set-ToolkitBusy -Busy $false -Status 'Listo.'
        Write-RevivalLog -Message ('Botón limpieza: error: ' + $_.Exception.Message) -Level 'ERROR'
        Show-ToolkitInfo -Title 'Limpieza' -Icon 'Error' -Message ('Error durante la limpieza: ' + $_.Exception.Message)
    }
}

# ----------------------------------------------------------------------
# Botón 5: Escudo de seguridad
# ----------------------------------------------------------------------
function Start-ToolkitSecurity {
    try {
        if (-not (Request-ToolkitElevation)) { return }
        $code = Invoke-ToolkitChildScript -ScriptName 'FirewallHardening.ps1' -Arguments '' -Status 'Aplicando Firewall, reglas, NetBIOS, DEP, DNS y tareas de telemetría...'
        $launcherPath = Join-Path (Get-RevivalToolsRoot) 'Security\Instalar_0patch_Agent.cmd'
        $summary = @()
        if ($code -eq 0) { $summary += 'Hardening de red y sistema completado (código 0).' }
        elseif ($code -eq 1) { $summary += 'Hardening completado con fallos esenciales (código 1). Revise el resumen del registro antes de dar por buena la configuración.' }
        elseif ($code -eq 2) { $summary += 'Se requieren permisos de administrador (código 2).' }
        elseif ($code -eq 3) { $summary += 'La plataforma no es Windows 7 SP1 x64 (código 3).' }
        else { $summary += 'El hardening no terminó correctamente (código ' + $code + ').' }
        $summary += ''
        $summary += 'Se aplicó: Firewall activado (blockinbound,allowoutbound), bloqueo explícito TCP/UDP de 135,137,138,139,445,3389,5985,5986, NetBIOS sobre TCP/IP desactivado, DEP AlwaysOn, DNS seguro según configuración y deshabilitación de tareas de telemetría/GWX/EOS existentes.'
        $summary += 'Detalle y resultado por adaptador en el registro: ' + (Get-RevivalLogDirectory)
        $summary += ''
        if (Test-Path -LiteralPath $launcherPath) {
            $summary += '0patch Agent: hay un lanzador guiado preparado. No se instaló en silencio. Se abrirá el asistente si lo acepta; revise el origen del payload antes de instalar.'
        }
        else {
            $summary += '0patch Agent: no hay payload/lanzador preparado; no se instaló nada. Puede descargarlo manualmente desde https://0patch.com/download.htm y ejecutar su asistente. Tampoco se descargó Simplewall si no estaba en payloads.'
        }
        $summary += ''
        $summary += 'Nota honesta: este escudo reduce exposición y aplica controles, pero Windows 7 sigue sin soporte oficial y ninguna configuración ofrece seguridad absoluta.'
        Show-ToolkitInfo -Title 'Escudo de seguridad' -Message ($summary -join [Environment]::NewLine) -Icon $(if ($code -eq 0) { 'Information' } else { 'Warning' })
        if (Test-Path -LiteralPath $launcherPath) {
            $openNow = Show-ToolkitQuestion -Title '0patch Agent' -Message ('¿Desea abrir ahora el lanzador guiado de 0patch Agent?' + [Environment]::NewLine + [Environment]::NewLine + 'Se abrirá el asistente interactivo; no se instala de forma silenciosa. Deberá seguir los pasos y crear su cuenta si corresponde.')
            if ($openNow) {
                try { Start-Process -FilePath $launcherPath -ErrorAction Stop | Out-Null }
                catch { Show-ToolkitInfo -Title '0patch Agent' -Icon 'Warning' -Message ('No se pudo abrir el lanzador: ' + $_.Exception.Message + [Environment]::NewLine + 'Puede ejecutarlo manualmente: ' + $launcherPath) }
            }
        }
    }
    catch {
        Write-RevivalLog -Message ('Botón seguridad: error: ' + $_.Exception.Message) -Level 'ERROR'
        Show-ToolkitInfo -Title 'Escudo de seguridad' -Icon 'Error' -Message ('Error al ejecutar el hardening: ' + $_.Exception.Message)
    }
}

# ----------------------------------------------------------------------
# Botón 6: Perfil visual
# ----------------------------------------------------------------------
function Get-ToolkitVisualFxSetting {
    $key = $null
    try {
        $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Software\Microsoft\Windows\CurrentVersion\Explorer\VisualEffects', $false)
        if ($null -ne $key) {
            $v = $key.GetValue('VisualFXSetting')
            if ($null -ne $v) { return [int]$v }
        }
    }
    catch { }
    finally { if ($null -ne $key) { $key.Close() } }
    return 0
}

function Get-ToolkitUxSmsStart {
    $key = $null
    try {
        $key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey('SYSTEM\CurrentControlSet\Services\UxSms', $false)
        if ($null -ne $key) {
            $v = $key.GetValue('Start')
            if ($null -ne $v) { return [int]$v }
        }
    }
    catch { }
    finally { if ($null -ne $key) { $key.Close() } }
    return -1
}

function Set-ToolkitVisualProfile {
    param([string]$Profile)
    if (-not (Test-RevivalAdministrator)) { return (New-Object PSObject -Property @{ Success = $false; Message = 'Se requieren permisos de administrador para cambiar el inicio del servicio UxSms.' }) }
    $previousFx = Get-ToolkitVisualFxSetting
    $desiredFx = 2
    $desiredStartText = 'demand'
    $desiredStartValue = 3
    $desiredLabel = 'Máximo rendimiento'
    if ($Profile -eq 'Aero') {
        $desiredFx = 3
        $desiredStartText = 'auto'
        $desiredStartValue = 2
        $desiredLabel = 'Aero Clásico'
    }
    $key = $null
    try {
        $key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey('Software\Microsoft\Windows\CurrentVersion\Explorer\VisualEffects')
        if ($null -eq $key) { throw 'No se pudo abrir la clave HKCU de efectos visuales.' }
        $key.SetValue('VisualFXSetting', [int]$desiredFx, [Microsoft.Win32.RegistryValueKind]::DWord)
    }
    catch {
        return (New-Object PSObject -Property @{ Success = $false; Message = ('No se pudo escribir VisualFXSetting en HKCU: ' + $_.Exception.Message) })
    }
    finally { if ($null -ne $key) { $key.Close() } }
    $sc = Join-Path $env:SystemRoot 'System32\sc.exe'
    $r = Invoke-RevivalProcess -FilePath $sc -Arguments ('config UxSms start= ' + $desiredStartText) -TimeoutSeconds 30
    $nowStart = Get-ToolkitUxSmsStart
    if (-not $r.Success -or $nowStart -ne $desiredStartValue) {
        # Revertir HKCU para no dejar una combinación incoherente.
        try {
            $rk = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Software\Microsoft\Windows\CurrentVersion\Explorer\VisualEffects', $true)
            if ($null -ne $rk) { $rk.SetValue('VisualFXSetting', [int]$previousFx, [Microsoft.Win32.RegistryValueKind]::DWord); $rk.Close() }
        }
        catch { }
        $msg = 'No se pudo cambiar el inicio del servicio UxSms a ' + $desiredLabel + ' (sc.exe código ' + $r.ExitCode + '; Start actual=' + $nowStart + '). Se revirtió VisualFXSetting a su valor anterior (' + $previousFx + ').'
        Write-RevivalLog -Message ('Perfil visual: ' + $msg) -Level 'WARN'
        return (New-Object PSObject -Property @{ Success = $false; Message = $msg })
    }
    $msg = 'Perfil "' + $desiredLabel + '" aplicado: HKCU VisualFXSetting=' + $desiredFx + ' y UxSms Start=' + $nowStart + '. Cierre sesión y vuelva a iniciarla para ver los cambios. No se cerró la sesión automáticamente. Para revertir, abra de nuevo este botón y elija el otro perfil.'
    Write-RevivalLog -Message ('Perfil visual: ' + $msg) -Level 'OK'
    return (New-Object PSObject -Property @{ Success = $true; Message = $msg })
}

function Show-ToolkitVisualDialog {
    $form = New-Object System.Windows.Forms.Form
    $form.Text = 'Cambiar Perfil Visual - Centro Win7 Revival'
    $form.ClientSize = New-Object System.Drawing.Size(560, 350)
    $form.StartPosition = 'CenterParent'
    $form.FormBorderStyle = 'FixedDialog'
    $form.MaximizeBox = $false
    $form.MinimizeBox = $false
    $form.BackColor = [System.Drawing.Color]::FromArgb(244, 246, 248)
    $form.Font = New-Object System.Drawing.Font('Segoe UI', 9.5)
    $script:VisualForm = $form

    $currentFx = Get-ToolkitVisualFxSetting
    $currentStart = Get-ToolkitUxSmsStart
    $currentText = 'Valores actuales: VisualFXSetting=' + $currentFx + '; inicio de UxSms=' + $currentStart + ' (2=Automático, 3=Manual, 4=Deshabilitado).'
    $lbl = New-Object System.Windows.Forms.Label
    $lbl.Text = $currentText
    $lbl.Location = New-Object System.Drawing.Point(18, 16)
    $lbl.Size = New-Object System.Drawing.Size(524, 36)
    $form.Controls.Add($lbl)

    $radioPerf = New-Object System.Windows.Forms.RadioButton
    $radioPerf.Text = 'Máximo rendimiento  (VisualFXSetting = 2; UxSms = Manual)'
    $radioPerf.Location = New-Object System.Drawing.Point(22, 62)
    $radioPerf.Size = New-Object System.Drawing.Size(510, 26)
    $form.Controls.Add($radioPerf)
    $script:VisualRadioPerf = $radioPerf

    $radioAero = New-Object System.Windows.Forms.RadioButton
    $radioAero.Text = 'Aero Clásico  (VisualFXSetting = 3; UxSms = Automático)'
    $radioAero.Location = New-Object System.Drawing.Point(22, 94)
    $radioAero.Size = New-Object System.Drawing.Size(510, 26)
    $form.Controls.Add($radioAero)
    $script:VisualRadioAero = $radioAero
    if ($currentFx -eq 2) { $radioPerf.Checked = $true } else { $radioAero.Checked = $true }

    $explain = New-Object System.Windows.Forms.TextBox
    $explain.Multiline = $true
    $explain.ReadOnly = $true
    $explain.ScrollBars = [System.Windows.Forms.ScrollBars]::Vertical
    $explain.BackColor = [System.Drawing.Color]::White
    $explain.Location = New-Object System.Drawing.Point(18, 132)
    $explain.Size = New-Object System.Drawing.Size(524, 142)
    $explain.Text = @(
        'Máximo rendimiento: desactiva animaciones/efectos (VisualFXSetting=2) y deja UxSms en inicio Manual, por lo que el Administrador de ventanas (DWM/Aero) no se inicia automáticamente al entrar.',
        '',
        'Aero Clásico: efectos personalizados (VisualFXSetting=3, mantiene ClearType y arrastre de ventanas) y UxSms en inicio Automático. No garantiza composición Aero si la GPU, el driver o el tema no lo permiten.',
        '',
        'El cambio se aplica al CERRAR SESIÓN y volver a entrar; este panel no cierra sesión ni reinicia. Para revertir, abra de nuevo este botón y seleccione el otro perfil.'
    ) -join [Environment]::NewLine
    $form.Controls.Add($explain)

    $applyBtn = New-Object System.Windows.Forms.Button
    $applyBtn.Text = 'Aplicar perfil'
    $applyBtn.Location = New-Object System.Drawing.Point(18, 294)
    $applyBtn.Size = New-Object System.Drawing.Size(150, 36)
    $applyBtn.BackColor = [System.Drawing.Color]::FromArgb(21, 50, 74)
    $applyBtn.ForeColor = [System.Drawing.Color]::White
    $applyBtn.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $form.Controls.Add($applyBtn)

    $cancelBtn = New-Object System.Windows.Forms.Button
    $cancelBtn.Text = 'Cancelar'
    $cancelBtn.Location = New-Object System.Drawing.Point(442, 294)
    $cancelBtn.Size = New-Object System.Drawing.Size(100, 36)
    $cancelBtn.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $cancelBtn.BackColor = [System.Drawing.Color]::White
    $form.Controls.Add($cancelBtn)
    $form.CancelButton = $cancelBtn

    $applyBtn.Add_Click({
        try {
            $profile = 'Performance'
            if ($script:VisualRadioAero.Checked) { $profile = 'Aero' }
            $r = Set-ToolkitVisualProfile -Profile $profile
            Show-ToolkitInfo -Title 'Perfil visual' -Icon $(if ($r.Success) { 'Information' } else { 'Warning' }) -Message $r.Message
            if ($r.Success) { $script:VisualForm.Close() }
        }
        catch { Show-ToolkitInfo -Title 'Perfil visual' -Icon 'Error' -Message ('Error al cambiar el perfil visual: ' + $_.Exception.Message) }
    })
    $cancelBtn.Add_Click({ $script:VisualForm.Close() })
    [void]$form.ShowDialog($script:MainForm)
    $script:VisualForm = $null
    $script:VisualRadioPerf = $null
    $script:VisualRadioAero = $null
}

function Start-ToolkitVisual {
    try {
        if (-not (Request-ToolkitElevation)) { return }
        Show-ToolkitVisualDialog
    }
    catch {
        Write-RevivalLog -Message ('Botón perfil visual: error: ' + $_.Exception.Message) -Level 'ERROR'
        Show-ToolkitInfo -Title 'Perfil visual' -Icon 'Error' -Message ('Error al abrir el perfil visual: ' + $_.Exception.Message)
    }
}

# ----------------------------------------------------------------------
# Botón 7: Diagnóstico del equipo
# ----------------------------------------------------------------------
function Get-ToolkitNetFrameworkText {
    $key = $null
    try {
        $key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey('SOFTWARE\Microsoft\NET Framework Setup\NDP\v4\Full', $false)
        if ($null -eq $key) { return 'No se encontró la clave NDP\v4\Full (probablemente .NET Framework 4.x no instalado).' }
        $release = $key.GetValue('Release')
        if ($null -eq $release) { return 'Clave NDP\v4\Full presente sin valor Release.' }
        $r = [int]$release
        $label = 'Release ' + $r
        if ($r -ge 533320) { $label = '4.8.1 o posterior' }
        elseif ($r -ge 528040) { $label = '4.8' }
        elseif ($r -ge 461808) { $label = '4.7.2' }
        elseif ($r -ge 461308) { $label = '4.7.1' }
        elseif ($r -ge 460798) { $label = '4.7' }
        elseif ($r -ge 394802) { $label = '4.6.2' }
        elseif ($r -ge 394254) { $label = '4.6.1' }
        elseif ($r -ge 393295) { $label = '4.6' }
        elseif ($r -ge 379893) { $label = '4.5.2' }
        elseif ($r -ge 378675) { $label = '4.5.1' }
        elseif ($r -ge 378389) { $label = '4.5' }
        else { $label = 'versión anterior a 4.5 (Release=' + $r + ')' }
        return ('.NET Framework ' + $label + ' (Release=' + $r + ').')
    }
    catch { return ('No se pudo leer .NET Framework: ' + $_.Exception.Message) }
    finally { if ($null -ne $key) { $key.Close() } }
}

function Get-ToolkitDiagnosticsText {
    $lines = @()
    $now = Get-Date
    $lines += 'DIAGNÓSTICO DEL EQUIPO - CENTRO WIN7 REVIVAL'
    $lines += 'Generado: ' + $now.ToString('yyyy-MM-dd HH:mm:ss') + ' | ModPack v' + $script:Version
    $lines += 'Equipo: ' + $env:COMPUTERNAME + ' | Usuario: ' + $env:USERNAME + ' | Administrador: ' + (Test-RevivalAdministrator)
    $lines += ''
    $os = $null
    try { $os = Get-WmiObject -Class Win32_OperatingSystem -ErrorAction Stop } catch { }
    $cs = $null
    try { $cs = Get-WmiObject -Class Win32_ComputerSystem -ErrorAction Stop } catch { }
    $lines += '[Sistema operativo]'
    if ($null -ne $os) {
        $lines += '  ' + [string]$os.Caption + ' | Versión ' + [string]$os.Version + ' | Build ' + [string]$os.BuildNumber + ' | ' + [string]$os.OSArchitecture + ' | ' + [string]$os.CSDVersion
        $lines += '  Sistema instalado en: ' + [string]$os.SystemDrive + ' | Último arranque: ' + [string]$os.LastBootUpTime
    }
    else { $lines += '  WMI Win32_OperatingSystem no disponible.' }
    if ($null -ne $cs) {
        $lines += '  Fabricante: ' + [string]$cs.Manufacturer + ' | Modelo: ' + [string]$cs.Model
    }
    $lines += ''
    $lines += '[Memoria RAM y CPU]'
    $mem = Get-RevivalMemoryInfo
    $lines += '  RAM total física: ' + $mem.TotalPhysicalMB + ' MB | Visible: ' + $mem.VisibleMB + ' MB | Libre: ' + $mem.FreePhysicalMB + ' MB'
    try {
        $cpus = @(Get-WmiObject -Class Win32_Processor -ErrorAction SilentlyContinue)
        if ($cpus.Length -eq 0) { $lines += '  CPU: no detectada por WMI.' }
        foreach ($cpu in $cpus) {
            $cores = ''
            if ($null -ne $cpu.NumberOfCores) { $cores = ' | Núcleos físicos: ' + [string]$cpu.NumberOfCores }
            $lines += '  CPU: ' + ([string]$cpu.Name).Trim() + ' | Lógicos: ' + [string]$cpu.NumberOfLogicalProcessors + $cores
        }
    }
    catch { $lines += '  CPU: error WMI: ' + $_.Exception.Message }
    $lines += ''
    $lines += '[Almacenamiento]'
    $diskInfo = Get-RevivalSystemDiskInfo
    $lines += '  Disco del sistema (' + $diskInfo.SystemDrive + '): ' + $diskInfo.DiskSizeGB + ' GB totales | ' + $diskInfo.FreeSpaceGB + ' GB libres | ' + $diskInfo.DriveFileSystem
    $lines += '  Tipo detectado: ' + $diskInfo.Storage.Type + ' | Fiable: ' + $diskInfo.Storage.Reliable + ' | Fuente: ' + $diskInfo.Storage.Source
    $lines += '  Explicación: ' + $diskInfo.Storage.Reason
    $lines += '  Asociación: ' + $diskInfo.AssociationSource + ' | MSFT_PhysicalDisk disponible: ' + $diskInfo.PhysicalDiskWmiAvailable
    if ($null -ne $diskInfo.SystemDisk) {
        $lines += '  Modelo: ' + $diskInfo.SystemDisk.Model + ' | Interfaz: ' + $diskInfo.SystemDisk.InterfaceType + ' | Índice: ' + $diskInfo.SystemDisk.Index
    }
    foreach ($d in @($diskInfo.AllDisks)) {
        $lines += '  Disco #' + $d.Index + ': ' + $d.Model + ' | ' + $d.SizeGB + ' GB | Interfaz ' + $d.InterfaceType + ' | Tipo ' + $d.Storage.Type + ' (fiable=' + $d.Storage.Reliable + ')'
    }
    $lines += ''
    $lines += '[Batería]'
    $bat = Get-RevivalBatteryInfo
    if ($bat.Present) {
        $lines += '  Presente: ' + $bat.Name + ' | Estado: ' + $bat.Status + ' | Carga: ' + $bat.EstimatedChargeRemaining + '%'
        $lines += '  Plan de energía recomendado por AdaptiveMemory: Equilibrado.'
    }
    else {
        $lines += '  No se detectó batería en Win32_Battery.'
        $lines += '  Plan de energía recomendado por AdaptiveMemory: Alto rendimiento.'
    }
    $lines += ''
    $lines += '[Servicios]'
    foreach ($svcName in @('wuauserv', 'SysMain', 'UxSms', 'Spooler')) {
        $svc = $null
        try { $svc = Get-WmiObject -Class Win32_Service -Filter ("Name='" + $svcName + "'") -ErrorAction SilentlyContinue } catch { }
        if ($null -ne $svc) {
            $lines += '  ' + $svcName + ': Estado=' + [string]$svc.State + ' | Inicio=' + [string]$svc.StartMode + ' | PID=' + [string]$svc.ProcessId
        }
        else { $lines += '  ' + $svcName + ': no encontrado o no accesible por WMI.' }
    }
    $lines += ''
    $lines += '[PowerShell / WMF y .NET Framework]'
    $lines += '  Windows PowerShell que ejecuta este diagnóstico: ' + $PSVersionTable.PSVersion.ToString()
    try {
        $psEngine = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey('SOFTWARE\Microsoft\PowerShell\3\PowerShellEngine', $false)
        if ($null -ne $psEngine) {
            $lines += '  WMF/PowerShell 3+ presente en registro: PowerShell ' + [string]$psEngine.GetValue('PowerShellVersion')
            $psEngine.Close()
        }
        else { $lines += '  WMF 3+/5.1 no detectado en registro (puede estar sólo PowerShell 2.0).' }
    }
    catch { $lines += '  No se pudo leer la versión de WMF en registro.' }
    $lines += '  ' + (Get-ToolkitNetFrameworkText)
    $lines += ''
    $lines += '[Registro y soporte]'
    $lines += '  Carpeta de logs del ModPack: ' + (Get-RevivalLogDirectory)
    $lines += '  Nota: este diagnóstico es informativo y no modifica el sistema.'
    return ((@($lines)) -join [Environment]::NewLine)
}

function Show-ToolkitDiagnostics {
    try {
        $text = Get-ToolkitDiagnosticsText
        $stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
        $logDir = Get-RevivalLogDirectory
        if (Test-RevivalStringEmpty $logDir) { $logDir = Join-Path ([System.IO.Path]::GetTempPath()) 'Win7Revival\Logs' }
        if (-not (Test-Path -LiteralPath $logDir)) { [void][System.IO.Directory]::CreateDirectory($logDir) }
        $script:DiagPath = Join-Path $logDir ('diagnostico_' + $stamp + '.txt')
        try {
            [System.IO.File]::WriteAllText($script:DiagPath, $text + [Environment]::NewLine, [System.Text.Encoding]::UTF8)
        }
        catch {
            $script:DiagPath = Join-Path ([System.IO.Path]::GetTempPath()) ('diagnostico_' + $stamp + '.txt')
            [System.IO.File]::WriteAllText($script:DiagPath, $text + [Environment]::NewLine, [System.Text.Encoding]::UTF8)
        }
        Write-RevivalLog -Message ('Diagnóstico guardado en ' + $script:DiagPath) -Level 'OK'

        $form = New-Object System.Windows.Forms.Form
        $form.Text = 'Diagnóstico del Equipo - Centro Win7 Revival'
        $form.ClientSize = New-Object System.Drawing.Size(860, 620)
        $form.StartPosition = 'CenterParent'
        $form.BackColor = [System.Drawing.Color]::FromArgb(244, 246, 248)
        $form.Font = New-Object System.Drawing.Font('Segoe UI', 9.0)
        $script:DiagForm = $form

        $lbl = New-Object System.Windows.Forms.Label
        $lbl.Text = 'Diagnóstico guardado automáticamente en: ' + $script:DiagPath
        $lbl.Location = New-Object System.Drawing.Point(16, 12)
        $lbl.Size = New-Object System.Drawing.Size(828, 32)
        $form.Controls.Add($lbl)

        $box = New-Object System.Windows.Forms.TextBox
        $box.Multiline = $true
        $box.ReadOnly = $true
        $box.ScrollBars = [System.Windows.Forms.ScrollBars]::Both
        $box.WordWrap = $false
        $box.Font = New-Object System.Drawing.Font('Consolas', 9.0)
        $box.Location = New-Object System.Drawing.Point(16, 50)
        $box.Size = New-Object System.Drawing.Size(828, 508)
        $box.Text = $text
        $box.BackColor = [System.Drawing.Color]::White
        $script:DiagText = $box
        $form.Controls.Add($box)

        $saveBtn = New-Object System.Windows.Forms.Button
        $saveBtn.Text = 'Guardar copia...'
        $saveBtn.Location = New-Object System.Drawing.Point(16, 570)
        $saveBtn.Size = New-Object System.Drawing.Size(140, 36)
        $saveBtn.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
        $saveBtn.BackColor = [System.Drawing.Color]::White
        $form.Controls.Add($saveBtn)

        $closeBtn = New-Object System.Windows.Forms.Button
        $closeBtn.Text = 'Cerrar'
        $closeBtn.Location = New-Object System.Drawing.Point(744, 570)
        $closeBtn.Size = New-Object System.Drawing.Size(100, 36)
        $closeBtn.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
        $closeBtn.BackColor = [System.Drawing.Color]::White
        $form.Controls.Add($closeBtn)
        $form.CancelButton = $closeBtn

        $saveBtn.Add_Click({
            try {
                $dlg = New-Object System.Windows.Forms.SaveFileDialog
                $dlg.Title = 'Guardar diagnóstico'
                $dlg.Filter = 'Archivo de texto (*.txt)|*.txt'
                $dlg.FileName = 'diagnostico_win7_revival.txt'
                if ($dlg.ShowDialog($script:DiagForm) -eq [System.Windows.Forms.DialogResult]::OK) {
                    [System.IO.File]::WriteAllText($dlg.FileName, $script:DiagText.Text + [Environment]::NewLine, [System.Text.Encoding]::UTF8)
                    Show-ToolkitInfo -Title 'Diagnóstico' -Message ('Copia guardada en: ' + $dlg.FileName)
                }
            }
            catch { Show-ToolkitInfo -Title 'Diagnóstico' -Icon 'Warning' -Message ('No se pudo guardar la copia: ' + $_.Exception.Message) }
        })
        $closeBtn.Add_Click({ $script:DiagForm.Close() })
        [void]$form.ShowDialog($script:MainForm)
        $script:DiagForm = $null
        $script:DiagText = $null
    }
    catch {
        Write-RevivalLog -Message ('Botón diagnóstico: error: ' + $_.Exception.Message) -Level 'ERROR'
        Show-ToolkitInfo -Title 'Diagnóstico' -Icon 'Error' -Message ('No se pudo generar el diagnóstico: ' + $_.Exception.Message)
    }
}

# ----------------------------------------------------------------------
# Despachador de botones y ventana principal
# ----------------------------------------------------------------------
function Invoke-ToolkitButton {
    param([int]$Index)
    if ($script:Busy) { return }
    try {
        switch ($Index) {
            1 { Start-ToolkitSdio }
            2 { Start-ToolkitCatalog }
            3 { Start-ToolkitVxKex }
            4 { Start-ToolkitCleanup }
            5 { Start-ToolkitSecurity }
            6 { Start-ToolkitVisual }
            7 { Show-ToolkitDiagnostics }
            default { }
        }
    }
    catch {
        Write-RevivalLog -Message ('Botón ' + $Index + ': error no controlado: ' + $_.Exception.Message) -Level 'ERROR'
        Show-ToolkitInfo -Title 'Centro Win7 Revival' -Icon 'Error' -Message ('Error inesperado en la herramienta ' + $Index + ': ' + $_.Exception.Message)
    }
    finally {
        if (-not $script:Busy) {
            try { $script:StatusLabel.Text = 'Listo.' } catch { }
        }
    }
}

try {
    [System.Windows.Forms.Application]::EnableVisualStyles()
    [System.Windows.Forms.Application]::SetCompatibleTextRenderingDefault($false)

    $form = New-Object System.Windows.Forms.Form
    $form.Text = 'Centro Win7 Revival'
    $form.ClientSize = New-Object System.Drawing.Size(760, 598)
    $form.StartPosition = 'CenterScreen'
    $form.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::FixedSingle
    $form.MaximizeBox = $false
    $form.BackColor = [System.Drawing.Color]::FromArgb(244, 246, 248)
    $form.Font = New-Object System.Drawing.Font('Segoe UI', 9.5)
    $script:MainForm = $form

    $header = New-Object System.Windows.Forms.Panel
    $header.Location = New-Object System.Drawing.Point(0, 0)
    $header.Size = New-Object System.Drawing.Size(760, 92)
    $header.BackColor = [System.Drawing.Color]::FromArgb(21, 50, 74)
    $form.Controls.Add($header)

    $title = New-Object System.Windows.Forms.Label
    $title.Text = 'Centro Win7 Revival'
    $title.Font = New-Object System.Drawing.Font('Segoe UI', 19.0, [System.Drawing.FontStyle]::Bold)
    $title.ForeColor = [System.Drawing.Color]::White
    $title.BackColor = [System.Drawing.Color]::Transparent
    $title.Location = New-Object System.Drawing.Point(22, 14)
    $title.Size = New-Object System.Drawing.Size(560, 38)
    $header.Controls.Add($title)

    $subtitle = New-Object System.Windows.Forms.Label
    $subtitle.Text = 'Mantenimiento, aplicaciones modernas y seguridad para Windows 7 SP1 x64'
    $subtitle.Font = New-Object System.Drawing.Font('Segoe UI', 9.5)
    $subtitle.ForeColor = [System.Drawing.Color]::FromArgb(214, 226, 236)
    $subtitle.BackColor = [System.Drawing.Color]::Transparent
    $subtitle.Location = New-Object System.Drawing.Point(25, 54)
    $subtitle.Size = New-Object System.Drawing.Size(560, 22)
    $header.Controls.Add($subtitle)

    $adminText = 'Sesión: Administrador'
    if (-not (Test-RevivalAdministrator)) { $adminText = 'Sesión: Usuario estándar' }
    $adminLabel = New-Object System.Windows.Forms.Label
    $adminLabel.Text = $adminText + '  |  v' + $script:Version
    $adminLabel.Font = New-Object System.Drawing.Font('Segoe UI', 8.5)
    $adminLabel.ForeColor = [System.Drawing.Color]::FromArgb(190, 208, 222)
    $adminLabel.BackColor = [System.Drawing.Color]::Transparent
    $adminLabel.TextAlign = [System.Drawing.ContentAlignment]::MiddleRight
    $adminLabel.Location = New-Object System.Drawing.Point(480, 30)
    $adminLabel.Size = New-Object System.Drawing.Size(258, 24)
    $header.Controls.Add($adminLabel)

    $labels = @(
        '1.  Instalar / Actualizar Drivers de mi PC o Chromebook (SDIO)',
        '2.  Tienda de Aplicaciones Modernas Compatibles',
        '3.  Activar Compatibilidad Moderna en un Programa (VxKex)',
        '4.  Limpiar Archivos Temporales y Liberar RAM',
        '5.  Escudo de Seguridad (Firewall, DNS y 0patch)',
        '6.  Cambiar Perfil Visual (Máximo Rendimiento vs. Aero Clásico)',
        '7.  Ver Diagnóstico del Equipo'
    )
    $hints = @(
        'Copia SDIO x64, índices y DriverPacks offline y ofrece escanear drivers.',
        'Catálogo local: instala en un clic las apps con payload presente.',
        'Abre Propiedades del .exe en la pestaña VxKex y guía la activación manual.',
        'Borra sólo temporales del usuario y reduce el working set de este panel.',
        'Firewall, reglas, NetBIOS, DEP, DNS seguro y tareas de telemetría/GWX/EOS.',
        'Elige máximo rendimiento o Aero clásico; requiere cerrar sesión para verlo.',
        'Resumen WMI del equipo; se guarda en logs\diagnostico_*.txt.'
    )
    for ($i = 0; $i -lt $labels.Length; $i++) {
        $btn = New-Object System.Windows.Forms.Button
        $btn.Text = $labels[$i]
        $btn.Tag = [int]($i + 1)
        $btn.Location = New-Object System.Drawing.Point(24, 108 + ($i * 56))
        $btn.Size = New-Object System.Drawing.Size(712, 38)
        $btn.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
        $btn.Padding = New-Object System.Windows.Forms.Padding(14, 0, 10, 0)
        $btn.BackColor = [System.Drawing.Color]::White
        $btn.ForeColor = [System.Drawing.Color]::FromArgb(28, 43, 56)
        $btn.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
        $btn.FlatAppearance.BorderColor = [System.Drawing.Color]::FromArgb(205, 214, 222)
        $btn.FlatAppearance.BorderSize = 1
        $btn.FlatAppearance.MouseOverBackColor = [System.Drawing.Color]::FromArgb(232, 240, 247)
        $btn.Font = New-Object System.Drawing.Font('Segoe UI', 10.0)
        $btn.Cursor = [System.Windows.Forms.Cursors]::Hand
        $btn.Add_Click({ Invoke-ToolkitButton -Index ([int]$this.Tag) })
        $form.Controls.Add($btn)
        $script:ActionButtons += $btn

        $hint = New-Object System.Windows.Forms.Label
        $hint.Text = $hints[$i]
        $hint.ForeColor = [System.Drawing.Color]::FromArgb(95, 108, 120)
        $hint.Font = New-Object System.Drawing.Font('Segoe UI', 7.8)
        $hint.BackColor = [System.Drawing.Color]::Transparent
        $hint.Location = New-Object System.Drawing.Point(40, 147 + ($i * 56))
        $hint.Size = New-Object System.Drawing.Size(690, 15)
        $form.Controls.Add($hint)
    }

    $script:StatusLabel = New-Object System.Windows.Forms.Label
    $script:StatusLabel.Text = 'Listo.'
    $script:StatusLabel.ForeColor = [System.Drawing.Color]::FromArgb(56, 72, 88)
    $script:StatusLabel.Font = New-Object System.Drawing.Font('Segoe UI', 8.5)
    $script:StatusLabel.Location = New-Object System.Drawing.Point(24, 510)
    $script:StatusLabel.Size = New-Object System.Drawing.Size(560, 22)
    $form.Controls.Add($script:StatusLabel)

    $footer = New-Object System.Windows.Forms.Label
    $footer.Text = 'Los cambios de sistema requieren administrador. Ninguna herramienta reinicia ni cierra sesión automáticamente.'
    $footer.ForeColor = [System.Drawing.Color]::FromArgb(110, 122, 134)
    $footer.Font = New-Object System.Drawing.Font('Segoe UI', 7.8)
    $footer.Location = New-Object System.Drawing.Point(24, 536)
    $footer.Size = New-Object System.Drawing.Size(600, 16)
    $form.Controls.Add($footer)

    # creditos-2026-12-18: autoría del proyecto
    $credits = New-Object System.Windows.Forms.Label
    $credits.Text = 'Win7 Revival por Kevin Mejia (Sommeliere) · Brecilia Music Universe  —  github.com/agm445-max/win7-x64-revival-builder'
    $credits.ForeColor = [System.Drawing.Color]::FromArgb(21, 50, 74)
    $credits.Font = New-Object System.Drawing.Font('Segoe UI', 8.0, [System.Drawing.FontStyle]::Bold)
    $credits.Location = New-Object System.Drawing.Point(24, 562)
    $credits.Size = New-Object System.Drawing.Size(712, 18)
    $form.Controls.Add($credits)

    $closeMain = New-Object System.Windows.Forms.Button
    $closeMain.Text = 'Cerrar'
    $closeMain.Location = New-Object System.Drawing.Point(642, 512)
    $closeMain.Size = New-Object System.Drawing.Size(94, 34)
    $closeMain.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $closeMain.BackColor = [System.Drawing.Color]::White
    $closeMain.FlatAppearance.BorderColor = [System.Drawing.Color]::FromArgb(190, 201, 212)
    $closeMain.Add_Click({ $script:MainForm.Close() })
    $form.Controls.Add($closeMain)
    $form.CancelButton = $closeMain

    $form.Add_FormClosing({
        param($sender, $eventArgs)
        if ($script:Busy) { $eventArgs.Cancel = $true }
    })

    $script:StatusLabel.Text = 'Listo. Seleccione una herramienta.'
    [void]$form.ShowDialog()
    exit 0
}
catch {
    Write-RevivalLog -Message ('Centro Win7 Revival: error fatal: ' + $_.Exception.Message) -Level 'ERROR'
    try { Show-ToolkitInfo -Title 'Centro Win7 Revival' -Icon 'Error' -Message ('No se pudo iniciar o mantener el panel: ' + $_.Exception.Message + [Environment]::NewLine + 'Log: ' + $script:ToolkitLogFile) } catch { }
    exit 1
}
