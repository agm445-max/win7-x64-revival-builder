#requires -Version 2.0
<#
.SYNOPSIS
    Oferta opcional del ModPack tras el primer inicio de sesion (PowerShell 2.0).
.DESCRIPTION
    Busca Win7_x64_Revival_ModPack\Instalar_Win7_Revival_Mod.bat en unidades D: a Z:.
    Si lo encuentra, pregunta al usuario con un cuadro WinForms y solo entonces lo
    inicia con elevacion UAC. No instala ni descarga nada de forma silenciosa.
    Lo registra SetupComplete.cmd en RunOnce; si no hay ModPack, termina sin ruido.
#>

$ErrorActionPreference = 'Continue'
$logDir = Join-Path $env:ProgramData 'Win7Revival\Logs'
if (-not (Test-Path -LiteralPath $logDir)) {
    try { [void](New-Item -ItemType Directory -Path $logDir -Force) } catch { }
}
$logFile = Join-Path $logDir 'FirstLogon_ModPack.log'

function Write-OfferLog {
    param([string]$Message)
    try { Add-Content -LiteralPath $logFile -Value ('[{0}] {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message) -Encoding UTF8 } catch { }
}

try {
    $relative = 'Win7_x64_Revival_ModPack\Instalar_Win7_Revival_Mod.bat'
    $found = ''
    foreach ($drive in [System.IO.DriveInfo]::GetDrives()) {
        if (-not $drive.IsReady) { continue }
        $root = $drive.Name
        if ($root -notmatch '^[D-Za-z]:\\$') { continue }
        $candidate = Join-Path $root $relative
        if (Test-Path -LiteralPath $candidate -PathType Leaf) {
            $found = $candidate
            break
        }
    }
    if (-not $found) {
        Write-OfferLog 'No se encontro el ModPack en unidades D:-Z:. No se muestra ningun cuadro.'
        exit 0
    }
    Write-OfferLog ('ModPack detectado: ' + $found)
    Add-Type -AssemblyName System.Windows.Forms
    $title = 'Centro Win7 Revival - Paquete de mejoras'
    $message = "Se encontro el paquete de mejoras Win7 x64 Revival ModPack en:" + [Environment]::NewLine + [Environment]::NewLine + $found + [Environment]::NewLine + [Environment]::NewLine + "Desea aplicar ahora las mejoras opcionales? Se solicitara confirmacion de Administrador. Puede posponerlo y ejecutar Instalar_Win7_Revival_Mod.bat mas tarde."
    $answer = [System.Windows.Forms.MessageBox]::Show($message, $title, [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Question, [System.Windows.Forms.MessageBoxDefaultButton]::ButtonNo)
    if ($answer -eq [System.Windows.Forms.DialogResult]::Yes) {
        Write-OfferLog 'Usuario eligio Si. Solicitando elevacion UAC...'
        $proc = Start-Process -FilePath $found -Verb RunAs -PassThru -ErrorAction Stop
        Write-OfferLog ('Lanzador iniciado. PID=' + $proc.Id)
    }
    else {
        Write-OfferLog 'Usuario eligio No o cerro el cuadro. No se aplicaron cambios.'
    }
}
catch {
    Write-OfferLog ('ERROR en oferta ModPack: ' + $_.Exception.Message)
    try { [void][System.Windows.Forms.MessageBox]::Show(('No se pudo iniciar el ModPack: ' + $_.Exception.Message + '. Puede ejecutar manualmente Instalar_Win7_Revival_Mod.bat como Administrador.'), 'Centro Win7 Revival', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning) } catch { }
}
exit 0
