<#
.SYNOPSIS
    Genera y valida work\autounattend.xml para Win7-x64-Revival-Builder.

.DESCRIPTION
    Toma la plantilla unattend\autounattend.<modo>.xml, sustituye los marcadores
    LOCALE, INPUT_LOCALE y TIME_ZONE (los tres entre llaves dobles) y escribe el
    XML resultante en -OutputPath. Tambien valida la plantilla y la salida:
      - XML bien formado, sin DTD/entidades externas, raiz y namespace de Windows 7.
      - Todos los componentes amd64, publicKeyToken, language=neutral, versionScope=nonSxS.
      - Sin marcadores residuales, sin U+FFFD ni UTF-8 invalido, sin claves de producto.
      - AcceptEula=true, ProductKey/WillShowUI=OnError sin <Key>, OOBE/ProtectYourPC=3.
      - Locale, InputLocale y TimeZone inyectados en todos los puntos esperados.
      - Modo assisted: prohibido DiskConfiguration e ImageInstall.
      - Modo fullauto: DiskConfiguration con WillShowUI=Never, DiskID=0,
        WillWipeDisk=true, layout BIOS/MBR de una particion primaria activa NTFS C,
        e ImageInstall con /IMAGE/INDEX = 1, InstallTo Disco 0 / Particion 1.

    El script es autocontenido (no carga scripts del host), evita cmdlets JSON y
    variables automaticas de ruta introducidos en PowerShell 3+, y usa sintaxis
    compatible con Windows PowerShell 2.0 de Windows 7 SP1. La configuracion se
    lee con un analizador minimo de cadenas JSON de nivel raiz y expresiones
    regulares. No instala nada, no monta imagenes y no modifica la ISO ni el WIM.

.PARAMETER Locale
    Locale BCP47 del WIM (por ejemplo es-ES o en-US). Si se omite o queda vacio,
    se lee work\detected_locale.txt relativo a la raiz del proyecto (un nivel
    por encima de esta carpeta unattend). No se usa fallbackLocale de la config.

.PARAMETER Mode
    assisted (valor por defecto) o fullauto. Selecciona la plantilla
    unattend\autounattend.assisted.xml o unattend\autounattend.fullauto.xml.

.PARAMETER OutputPath
    Ruta del XML generado. Si se omite se usa work\autounattend.xml relativo a
    la raiz del proyecto. Las rutas relativas indicadas se resuelven respecto
    de la ubicacion actual de PowerShell. Se crea la carpeta padre si falta.

.PARAMETER ConfigPath
    Ruta de build.config.json. Si se omite se usa config\build.config.json
    relativo a la raiz del proyecto. Debe declarar en el nivel raiz:
    inputLocale = 080a:0000080a y timeZone = Central America Standard Time.

.PARAMETER ValidateOnly
    No genera ni escribe nada. Valida un XML existente en -OutputPath contra el
    modo y locale indicados. Si no se pasa -Locale, intenta detected_locale.txt.
    Es util para comprobar work\autounattend.xml o una salida de pruebas.

.EXAMPLE
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\unattend\validate_unattend.ps1 -Locale es-ES -Mode assisted -ConfigPath .\config\build.config.json -OutputPath .\work\autounattend.xml

.EXAMPLE
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\unattend\validate_unattend.ps1 -ValidateOnly -Locale en-US -Mode fullauto -OutputPath .\work\unattend_validation_test\en-US_fullauto.xml -ConfigPath .\config\build.config.json

.NOTES
    Codigo de salida: 0 si todo es correcto; 1 si hay cualquier error de
    validacion, configuracion, lectura o escritura. Los errores se muestran en
    rojo con el prefijo ERROR. Uso previsto desde scripts\01_prepare_env.ps1:
      & $validator -Locale $locale -Mode ([string]$cfg.unattendMode) -OutputPath $unattendOut -ConfigPath (Join-Path root 'config\build.config.json')
    La compatibilidad con PowerShell 2.0 es de diseno y sintaxis; la validacion
    de esquema oficial con WSIM y la instalacion real en VM no se ejecutan aqui.
#>

[CmdletBinding()]
param(
    [string]$Locale = '',
    [string]$Mode = 'assisted',
    [string]$OutputPath = '',
    [string]$ConfigPath = '',
    [switch]$ValidateOnly
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

# ---------------------------------------------------------------------------
# Constantes y estado
# ---------------------------------------------------------------------------
$script:UnattendNamespace = 'urn:schemas-microsoft-com:unattend'
$script:WcmNamespace = 'http://schemas.microsoft.com/WMIConfig/2002/State'
$script:ExpectedInputLocale = '080a:0000080a'
$script:ExpectedTimeZone = 'Central America Standard Time'
$script:Errors = New-Object System.Collections.ArrayList

# Ruta del script calculada con $MyInvocation.MyCommand.Path (compatible PowerShell 2.0).
# unattend\ -> raiz del proyecto (dos niveles con Split-Path -Parent).
$script:ScriptPath = $MyInvocation.MyCommand.Path
if ([string]::IsNullOrEmpty($script:ScriptPath)) { $script:ScriptPath = $MyInvocation.MyCommand.Definition }
$script:ScriptDir = Split-Path -Parent $script:ScriptPath
$script:ProjectRoot = Split-Path -Parent $script:ScriptDir

# ---------------------------------------------------------------------------
# Utilidades generales
# ---------------------------------------------------------------------------
function Test-IsBlank {
    param([string]$Value)
    if ($null -eq $Value) { return $true }
    if ($Value.Trim().Length -eq 0) { return $true }
    return $false
}

function Add-Error {
    param([string]$Message)
    [void]$script:Errors.Add($Message)
}

function ConvertTo-IntOrNull {
    param([string]$Value)
    if ($null -eq $Value) { return $null }
    $number = 0
    if ([int]::TryParse($Value.Trim(), [ref]$number)) { return $number }
    return $null
}

# Lee un archivo como UTF-8 estricto. Devuelve $null solo si no se pudo leer.
# Marca error si el archivo contiene U+FFFD (caracter de sustitucion corrupto).
function Read-Utf8Text {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$Label
    )
    $strictUtf8 = New-Object -TypeName System.Text.UTF8Encoding -ArgumentList @($false, $true)
    try {
        $text = [System.IO.File]::ReadAllText($Path, $strictUtf8)
    }
    catch {
        Add-Error ($Label + ': no se pudo leer como UTF-8 valido ("' + $Path + '"): ' + $_.Exception.Message)
        return $null
    }
    if ($null -eq $text) { return '' }
    if ($text.IndexOf([char]0xFFFD) -ge 0) {
        Add-Error ($Label + ': contiene caracteres de sustitucion corruptos (U+FFFD).')
    }
    return $text
}

# Comprueba el texto en bruto: caracteres corruptos, marcadores y claves de producto.
function Test-RawContent {
    param(
        [AllowEmptyString()][string]$Text,
        [Parameter(Mandatory = $true)][string]$Label,
        [switch]$AllowMarkers
    )
    if ($null -eq $Text) { return }
    # U+FFFD y el UTF-8 invalido ya los comprueba Read-Utf8Text al leer cada archivo.
    if (-not $AllowMarkers) {
        $markerMatch = [regex]::Match($Text, '\{\{[^{}]*\}\}')
        if ($markerMatch.Success) {
            Add-Error ($Label + ': quedan marcadores sin sustituir: ' + $markerMatch.Value)
        }
    }
    $keyMatches = [regex]::Matches($Text, '[A-Za-z0-9]{5}(?:-[A-Za-z0-9]{5}){4}')
    if ($keyMatches.Count -gt 0) {
        Add-Error ($Label + ': contiene un patron de clave de producto de 25 caracteres; no se permiten claves de licencia en plantillas ni salidas.')
    }
}

# Parsea un objeto JSON de nivel raiz para extraer solo sus propiedades de primer
# nivel (descarta el contenido de objetos/arrays anidados), sin cmdlets JSON de PS3+.
function Get-JsonRootText {
    param([string]$JsonText)
    $builder = New-Object System.Text.StringBuilder
    $depth = 0
    $inString = $false
    $escaped = $false
    $quoteChar = [char]34
    $backslashChar = [char]92
    $openBrace = [char]123
    $closeBrace = [char]125
    $openBracket = [char]91
    $closeBracket = [char]93
    foreach ($ch in $JsonText.ToCharArray()) {
        if ($inString) {
            if ($depth -eq 1) { [void]$builder.Append($ch) }
            if ($escaped) { $escaped = $false }
            elseif ($ch -eq $backslashChar) { $escaped = $true }
            elseif ($ch -eq $quoteChar) { $inString = $false }
            continue
        }
        if ($ch -eq $quoteChar) {
            $inString = $true
            if ($depth -eq 1) { [void]$builder.Append($ch) }
            continue
        }
        if ($ch -eq $openBrace -or $ch -eq $openBracket) {
            $depth = $depth + 1
            if ($depth -eq 1) { [void]$builder.Append($ch) }
            continue
        }
        if ($ch -eq $closeBrace -or $ch -eq $closeBracket) {
            $depth = $depth - 1
            if ($depth -eq 1) { [void]$builder.Append($ch) }
            continue
        }
        if ($depth -eq 1) { [void]$builder.Append($ch) }
    }
    return $builder.ToString()
}

# Desescapa una cadena JSON (comillas, barras, controles y \uXXXX).
function Convert-JsonEscapedText {
    param([AllowEmptyString()][string]$Escaped)
    if ($null -eq $Escaped) { return '' }
    $builder = New-Object System.Text.StringBuilder
    $backslashChar = [char]92
    $quoteChar = [char]34
    $slashChar = [char]47
    $i = 0
    while ($i -lt $Escaped.Length) {
        $ch = $Escaped[$i]
        if ($ch -ne $backslashChar) {
            [void]$builder.Append($ch)
            $i = $i + 1
            continue
        }
        if ($i + 1 -ge $Escaped.Length) { throw 'secuencia de escape incompleta' }
        $next = $Escaped[$i + 1]
        if ($next -ceq $quoteChar) { [void]$builder.Append($quoteChar); $i = $i + 2 }
        elseif ($next -ceq $backslashChar) { [void]$builder.Append($backslashChar); $i = $i + 2 }
        elseif ($next -ceq $slashChar) { [void]$builder.Append($slashChar); $i = $i + 2 }
        elseif ($next -ceq 'b') { [void]$builder.Append([char]8); $i = $i + 2 }
        elseif ($next -ceq 'f') { [void]$builder.Append([char]12); $i = $i + 2 }
        elseif ($next -ceq 'n') { [void]$builder.Append([char]10); $i = $i + 2 }
        elseif ($next -ceq 'r') { [void]$builder.Append([char]13); $i = $i + 2 }
        elseif ($next -ceq 't') { [void]$builder.Append([char]9); $i = $i + 2 }
        elseif ($next -ceq 'u') {
            if ($i + 5 -ge $Escaped.Length) { throw 'escape unicode incompleto' }
            $hex = $Escaped.Substring($i + 2, 4)
            if ($hex -notmatch '^[0-9A-Fa-f]{4}$') { throw 'escape unicode invalido' }
            [void]$builder.Append([char][Convert]::ToInt32($hex, 16))
            $i = $i + 6
        }
        else { throw ('secuencia de escape JSON no soportada: \' + $next) }
    }
    return $builder.ToString()
}

# Extrae una propiedad de cadena del texto JSON de nivel raiz. Devuelve $null si falta.
function Get-JsonStringSetting {
    param(
        [Parameter(Mandatory = $true)][string]$RootText,
        [Parameter(Mandatory = $true)][string]$Name
    )
    $pattern = '"' + [regex]::Escape($Name) + '"\s*:\s*"((?:[^"\\]|\\.)*)"'
    $match = [regex]::Match($RootText, $pattern)
    if (-not $match.Success) { return $null }
    return (Convert-JsonEscapedText -Escaped $match.Groups[1].Value)
}

# Carga XML desde una cadena prohibiendo DTD y resolutores externos.
function ConvertTo-UnattendXmlDocument {
    param(
        [Parameter(Mandatory = $true)][string]$XmlText,
        [Parameter(Mandatory = $true)][string]$Label
    )
    $readerSettings = New-Object System.Xml.XmlReaderSettings
    $readerSettings.ProhibitDtd = $true
    $readerSettings.XmlResolver = $null
    $readerSettings.CheckCharacters = $true
    $reader = $null
    $stringReader = $null
    try {
        $stringReader = New-Object -TypeName System.IO.StringReader -ArgumentList @($XmlText)
        $reader = [System.Xml.XmlReader]::Create($stringReader, $readerSettings)
        $doc = New-Object System.Xml.XmlDocument
        $doc.XmlResolver = $null
        $doc.PreserveWhitespace = $true
        $doc.Load($reader)
        return $doc
    }
    catch {
        Add-Error ($Label + ': XML mal formado o DTD prohibida: ' + $_.Exception.Message)
        return $null
    }
    finally {
        if ($null -ne $reader) { $reader.Close() }
        if ($null -ne $stringReader) { $stringReader.Close() }
    }
}

function Get-ComponentElement {
    param(
        [Parameter(Mandatory = $true)][System.Xml.XmlDocument]$Doc,
        [Parameter(Mandatory = $true)][System.Xml.XmlNamespaceManager]$Nsm,
        [Parameter(Mandatory = $true)][string]$PassName,
        [Parameter(Mandatory = $true)][string]$ComponentName
    )
    $xpath = "/u:unattend/u:settings[@pass='" + $PassName + "']/u:component[@name='" + $ComponentName + "']"
    return $Doc.SelectSingleNode($xpath, $Nsm)
}

# ---------------------------------------------------------------------------
# Validacion semantica del XML (requisitos de esquema y de modo)
# ---------------------------------------------------------------------------
function Test-UnattendSemantics {
    param(
        [Parameter(Mandatory = $true)][string]$XmlText,
        [Parameter(Mandatory = $true)][string]$Mode,
        [Parameter(Mandatory = $true)][string]$Locale,
        [Parameter(Mandatory = $true)][string]$InputLocale,
        [Parameter(Mandatory = $true)][string]$TimeZone,
        [Parameter(Mandatory = $true)][string]$Label
    )

    $doc = ConvertTo-UnattendXmlDocument -XmlText $XmlText -Label $Label
    if ($null -eq $doc) { return }

    # --- Raiz y namespace ---------------------------------------------------
    $root = $doc.DocumentElement
    if ($null -eq $root) { Add-Error ($Label + ': el documento no tiene elemento raiz.'); return }
    if ($root.LocalName -cne 'unattend') { Add-Error ($Label + ': la raiz debe ser <unattend>; se encontro <' + $root.LocalName + '>.'); return }
    if ($root.NamespaceURI -cne $script:UnattendNamespace) { Add-Error ($Label + ': namespace raiz incorrecto: "' + $root.NamespaceURI + '"; se esperaba "' + $script:UnattendNamespace + '".'); return }

    $nsm = New-Object System.Xml.XmlNamespaceManager($doc.NameTable)
    $nsm.AddNamespace('u', $script:UnattendNamespace)

    # Todos los elementos deben estar en el namespace de unattend.
    $allElements = $doc.SelectNodes('//*')
    foreach ($el in $allElements) {
        if ($el.NamespaceURI -cne $script:UnattendNamespace) {
            Add-Error ($Label + ': elemento fuera del namespace de unattend: <' + $el.Name + '> (' + $el.NamespaceURI + ').')
            break
        }
    }

    # --- settings y componentes ---------------------------------------------
    $settingsNodes = $doc.SelectNodes('/u:unattend/u:settings', $nsm)
    if ($settingsNodes.Count -eq 0) { Add-Error ($Label + ': no hay bloques <settings> bajo <unattend>.') }
    foreach ($settingsNode in $settingsNodes) {
        $passAttr = $settingsNode.GetAttribute('pass')
        if ([string]::IsNullOrEmpty($passAttr)) { Add-Error ($Label + ': hay un bloque <settings> sin atributo pass.') }
        if ($settingsNode.SelectNodes('u:component', $nsm).Count -eq 0) { Add-Error ($Label + ': el bloque settings pass="' + $passAttr + '" no contiene componentes.') }
    }

    $components = $doc.SelectNodes('/u:unattend/u:settings/u:component', $nsm)
    if ($components.Count -eq 0) { Add-Error ($Label + ': no hay componentes <component> en el answer file.') }
    $attributeChecks = @(
        @('processorArchitecture', 'amd64'),
        @('publicKeyToken', '31bf3856ad364e35'),
        @('language', 'neutral'),
        @('versionScope', 'nonSxS')
    )
    foreach ($component in $components) {
        $componentName = $component.GetAttribute('name')
        if ([string]::IsNullOrEmpty($componentName)) { $componentName = '(sin nombre)' }
        foreach ($check in $attributeChecks) {
            $actual = $component.GetAttribute($check[0])
            if ($actual -cne $check[1]) {
                Add-Error ($Label + ': el componente "' + $componentName + '" tiene ' + $check[0] + '="' + $actual + '"; se exige "' + $check[1] + '".')
            }
        }
    }

    $requiredComponents = @(
        @('windowsPE', 'Microsoft-Windows-International-Core-WinPE'),
        @('windowsPE', 'Microsoft-Windows-Setup'),
        @('oobeSystem', 'Microsoft-Windows-International-Core'),
        @('oobeSystem', 'Microsoft-Windows-Shell-Setup')
    )
    foreach ($required in $requiredComponents) {
        $found = Get-ComponentElement -Doc $doc -Nsm $nsm -PassName $required[0] -ComponentName $required[1]
        if ($null -eq $found) { Add-Error ($Label + ': falta el componente ' + $required[1] + ' en el pass ' + $required[0] + '.') }
    }

    # --- Idioma, teclado y zona horaria inyectados --------------------------
    $intlPe = Get-ComponentElement -Doc $doc -Nsm $nsm -PassName 'windowsPE' -ComponentName 'Microsoft-Windows-International-Core-WinPE'
    $intlOobe = Get-ComponentElement -Doc $doc -Nsm $nsm -PassName 'oobeSystem' -ComponentName 'Microsoft-Windows-International-Core'
    $intlComponents = @(
        @('Microsoft-Windows-International-Core-WinPE', $intlPe),
        @('Microsoft-Windows-International-Core', $intlOobe)
    )
    foreach ($intlEntry in $intlComponents) {
        if ($null -eq $intlEntry[1]) { continue }
        foreach ($elementName in @('InputLocale', 'SystemLocale', 'UILanguage', 'UserLocale')) {
            $elementNode = $intlEntry[1].SelectSingleNode(('u:' + $elementName), $nsm)
            if ($null -eq $elementNode) { Add-Error ($Label + ': ' + $intlEntry[0] + ' no contiene ' + $elementName + '.') }
        }
        if ($intlEntry[0] -eq 'Microsoft-Windows-International-Core-WinPE') {
            $setupUiNode = $intlEntry[1].SelectSingleNode('u:SetupUILanguage/u:UILanguage', $nsm)
            if ($null -eq $setupUiNode) { Add-Error ($Label + ': Microsoft-Windows-International-Core-WinPE no contiene SetupUILanguage/UILanguage.') }
        }
    }
    foreach ($localeElementName in @('UILanguage', 'SystemLocale', 'UserLocale')) {
        $localeNodes = $doc.SelectNodes(('//u:' + $localeElementName), $nsm)
        if ($localeNodes.Count -eq 0) { Add-Error ($Label + ': no hay ningun elemento ' + $localeElementName + ' con el locale inyectado "' + $Locale + '".'); continue }
        foreach ($localeNode in $localeNodes) {
            $actualLocale = $localeNode.InnerText.Trim()
            if ($actualLocale -cne $Locale) {
                Add-Error ($Label + ': ' + $localeElementName + ' contiene "' + $actualLocale + '"; se esperaba el locale inyectado "' + $Locale + '".')
                break
            }
        }
    }
    $inputNodes = $doc.SelectNodes('//u:InputLocale', $nsm)
    if ($inputNodes.Count -eq 0) { Add-Error ($Label + ': no hay ningun elemento InputLocale con "' + $InputLocale + '".') }
    else {
        foreach ($inputNode in $inputNodes) {
            $actualInput = $inputNode.InnerText.Trim()
            if ($actualInput -ne $InputLocale) {
                Add-Error ($Label + ': InputLocale contiene "' + $actualInput + '"; se esperaba "' + $InputLocale + '" (config inputLocale).')
                break
            }
        }
    }

    $setup = Get-ComponentElement -Doc $doc -Nsm $nsm -PassName 'windowsPE' -ComponentName 'Microsoft-Windows-Setup'
    $shell = Get-ComponentElement -Doc $doc -Nsm $nsm -PassName 'oobeSystem' -ComponentName 'Microsoft-Windows-Shell-Setup'
    if ($null -ne $shell) {
        $timeZoneNode = $shell.SelectSingleNode('u:TimeZone', $nsm)
        if ($null -eq $timeZoneNode) { Add-Error ($Label + ': Microsoft-Windows-Shell-Setup no contiene TimeZone.') }
        elseif ($timeZoneNode.InnerText.Trim() -ne $TimeZone) { Add-Error ($Label + ': TimeZone contiene "' + $timeZoneNode.InnerText.Trim() + '"; se esperaba "' + $TimeZone + '" (config timeZone).') }
    }

    # --- EULA, ProductKey y OOBE --------------------------------------------
    if ($null -ne $setup) {
        $acceptNode = $setup.SelectSingleNode('u:UserData/u:AcceptEula', $nsm)
        if ($null -eq $acceptNode) { Add-Error ($Label + ': falta Microsoft-Windows-Setup/UserData/AcceptEula.') }
        elseif ($acceptNode.InnerText.Trim() -cne 'true') { Add-Error ($Label + ': AcceptEula debe ser true; se encontro "' + $acceptNode.InnerText.Trim() + '".') }

        $productKeyNode = $setup.SelectSingleNode('u:UserData/u:ProductKey', $nsm)
        if ($null -eq $productKeyNode) {
            Add-Error ($Label + ': falta Microsoft-Windows-Setup/UserData/ProductKey con WillShowUI=OnError.')
        }
        else {
            $keyNodes = $productKeyNode.SelectNodes('u:Key', $nsm)
            if ($keyNodes.Count -gt 0) { Add-Error ($Label + ': ProductKey no debe contener <Key> ni claves de licencia; solo WillShowUI=OnError.') }
            $productKeyUi = $productKeyNode.SelectSingleNode('u:WillShowUI', $nsm)
            if ($null -eq $productKeyUi) { Add-Error ($Label + ': ProductKey debe definir WillShowUI=OnError.') }
            elseif ($productKeyUi.InnerText.Trim() -cne 'OnError') { Add-Error ($Label + ': ProductKey/WillShowUI es "' + $productKeyUi.InnerText.Trim() + '"; se exige OnError.') }
            $elementChildren = 0
            foreach ($childNode in $productKeyNode.ChildNodes) {
                if ($childNode.NodeType -eq [System.Xml.XmlNodeType]::Element) { $elementChildren = $elementChildren + 1 }
            }
            if ($elementChildren -ne 1) { Add-Error ($Label + ': ProductKey debe contener unicamente el elemento WillShowUI=OnError.') }
        }
    }
    if ($null -ne $shell) {
        $protectNode = $shell.SelectSingleNode('u:OOBE/u:ProtectYourPC', $nsm)
        if ($null -eq $protectNode) { Add-Error ($Label + ': falta Microsoft-Windows-Shell-Setup/OOBE/ProtectYourPC=3.') }
        elseif ($protectNode.InnerText.Trim() -cne '3') { Add-Error ($Label + ': ProtectYourPC es "' + $protectNode.InnerText.Trim() + '"; se exige 3 (sin Windows Update automatico en OOBE).') }
    }

    # --- Reglas por modo ----------------------------------------------------
    $diskConfigNodes = $doc.SelectNodes('//u:DiskConfiguration', $nsm)
    $imageInstallNodes = $doc.SelectNodes('//u:ImageInstall', $nsm)

    if ($Mode -eq 'assisted') {
        if ($diskConfigNodes.Count -gt 0) { Add-Error ($Label + ': el modo assisted NO debe contener DiskConfiguration (el particionado debe ser manual).') }
        if ($imageInstallNodes.Count -gt 0) { Add-Error ($Label + ': el modo assisted NO debe contener ImageInstall (debe detenerse en la seleccion de disco/particion).') }
        return
    }

    # --- fullauto -----------------------------------------------------------
    if ($null -eq $setup) { return }

    $diskConfig = $setup.SelectSingleNode('u:DiskConfiguration', $nsm)
    if ($null -eq $diskConfig) { Add-Error ($Label + ': fullauto requiere Microsoft-Windows-Setup/DiskConfiguration.') }
    else {
        if ($diskConfigNodes.Count -ne 1) { Add-Error ($Label + ': fullauto debe contener exactamente un DiskConfiguration; encontrados: ' + $diskConfigNodes.Count + '.') }
        $diskConfigUi = $diskConfig.SelectSingleNode('u:WillShowUI', $nsm)
        if ($null -eq $diskConfigUi) { Add-Error ($Label + ': DiskConfiguration debe definir WillShowUI=Never.') }
        elseif ($diskConfigUi.InnerText.Trim() -cne 'Never') { Add-Error ($Label + ': DiskConfiguration/WillShowUI es "' + $diskConfigUi.InnerText.Trim() + '"; fullauto exige Never.') }

        $disks = $diskConfig.SelectNodes('u:Disk', $nsm)
        $disk0 = $null
        foreach ($diskNode in $disks) {
            $diskIdNode = $diskNode.SelectSingleNode('u:DiskID', $nsm)
            if ($null -ne $diskIdNode -and $diskIdNode.InnerText.Trim() -ceq '0') { $disk0 = $diskNode; break }
        }
        if ($disks.Count -ne 1 -or $null -eq $disk0) {
            Add-Error ($Label + ': fullauto debe configurar exactamente un Disk con DiskID=0 (disco 0); se encontraron ' + $disks.Count + ' disco(s).')
        }
        if ($null -ne $disk0) {
            if ($disk0.GetAttribute('action', $script:WcmNamespace) -cne 'add') { Add-Error ($Label + ': Disk requiere wcm:action="add" en el namespace WCM.') }
            $wipeNode = $disk0.SelectSingleNode('u:WillWipeDisk', $nsm)
            if ($null -eq $wipeNode) { Add-Error ($Label + ': Disk 0 debe definir WillWipeDisk=true.') }
            elseif ($wipeNode.InnerText.Trim() -cne 'true') { Add-Error ($Label + ': Disk 0/WillWipeDisk es "' + $wipeNode.InnerText.Trim() + '"; fullauto exige true (borra el disco 0).') }

            $creates = $disk0.SelectNodes('u:CreatePartitions/u:CreatePartition', $nsm)
            $modifies = $disk0.SelectNodes('u:ModifyPartitions/u:ModifyPartition', $nsm)
            if ($creates.Count -eq 0) { Add-Error ($Label + ': Disk 0 no define CreatePartition (no hay particiones que crear).') }
            if ($modifies.Count -eq 0) { Add-Error ($Label + ': Disk 0 no define ModifyPartition (no se formatea ni marca la particion).') }

            $createdIds = @()
            foreach ($createNode in $creates) {
                if ($createNode.GetAttribute('action', $script:WcmNamespace) -cne 'add') { Add-Error ($Label + ': cada CreatePartition requiere wcm:action="add".') }
                $orderNode = $createNode.SelectSingleNode('u:Order', $nsm)
                $orderValue = $null
                if ($null -ne $orderNode) { $orderValue = ConvertTo-IntOrNull -Value $orderNode.InnerText }
                if ($null -eq $orderValue -or $orderValue -lt 1) { Add-Error ($Label + ': CreatePartition requiere Order entero >= 1.') }
                else { $createdIds += [int]$orderValue }
            }
            foreach ($modifyNode in $modifies) {
                if ($modifyNode.GetAttribute('action', $script:WcmNamespace) -cne 'add') { Add-Error ($Label + ': cada ModifyPartition requiere wcm:action="add".') }
                $partitionIdNode = $modifyNode.SelectSingleNode('u:PartitionID', $nsm)
                $partitionIdValue = $null
                if ($null -ne $partitionIdNode) { $partitionIdValue = ConvertTo-IntOrNull -Value $partitionIdNode.InnerText }
                if ($null -eq $partitionIdValue) { Add-Error ($Label + ': ModifyPartition requiere PartitionID entero.') }
                elseif ($createdIds -notcontains [int]$partitionIdValue) { Add-Error ($Label + ': ModifyPartition referencia PartitionID ' + $partitionIdValue + ' que no fue creado por CreatePartition.') }
            }

            # fullauto-uefi-2026-12-18: layout UEFI/GPT documentado (EFI 100 FAT32 + MSR 128 + Primary NTFS C).
            if ($Mode -eq 'fullauto-uefi') {
                $expectTypes = @('EFI', 'MSR', 'Primary')
                if ($creates.Count -ne 3) { Add-Error ($Label + ': layout UEFI/GPT exige 3 CreatePartition (EFI, MSR, Primary); encontradas: ' + $creates.Count + '.') }
                else {
                    for ($ci = 0; $ci -lt 3; $ci++) {
                        $cn = $creates[$ci]
                        $tn = $cn.SelectSingleNode('u:Type', $nsm); $on = $cn.SelectSingleNode('u:Order', $nsm)
                        if ($null -eq $tn -or $tn.InnerText.Trim() -cne $expectTypes[$ci]) { Add-Error ($Label + ': layout UEFI/GPT: CreatePartition ' + ($ci + 1) + ' debe ser ' + $expectTypes[$ci] + '.') }
                        if ($null -eq $on -or $on.InnerText.Trim() -cne [string]($ci + 1)) { Add-Error ($Label + ': layout UEFI/GPT: CreatePartition ' + ($ci + 1) + ' debe tener Order ' + ($ci + 1) + '.') }
                    }
                    $efiSize = $creates[0].SelectSingleNode('u:Size', $nsm)
                    if ($null -eq $efiSize -or (ConvertTo-IntOrNull -Value $efiSize.InnerText) -lt 100) { Add-Error ($Label + ': layout UEFI/GPT: la particion EFI debe medir al menos 100 MB.') }
                    $extendNode = $creates[2].SelectSingleNode('u:Extend', $nsm)
                    if ($null -eq $extendNode -or $extendNode.InnerText.Trim() -cne 'true') { Add-Error ($Label + ': layout UEFI/GPT: la particion Primary debe tener Extend=true.') }
                }
                $efiFat = $false; $winOk = $false
                foreach ($mn in $modifies) {
                    $partNode = $mn.SelectSingleNode('u:PartitionID', $nsm); $fmt = $mn.SelectSingleNode('u:Format', $nsm); $let = $mn.SelectSingleNode('u:Letter', $nsm)
                    if ($null -ne $partNode -and $partNode.InnerText.Trim() -ceq '1' -and $null -ne $fmt -and $fmt.InnerText.Trim() -ceq 'FAT32') { $efiFat = $true }
                    if ($null -ne $partNode -and $partNode.InnerText.Trim() -ceq '3' -and $null -ne $fmt -and $fmt.InnerText.Trim() -ceq 'NTFS' -and $null -ne $let -and $let.InnerText.Trim() -ceq 'C') { $winOk = $true }
                }
                if (-not $efiFat) { Add-Error ($Label + ': layout UEFI/GPT: la particion 1 (EFI) debe formatearse FAT32.') }
                if (-not $winOk) { Add-Error ($Label + ': layout UEFI/GPT: la particion 3 debe ser NTFS con letra C.') }
            }
            # Layout BIOS/MBR documentado en la plantilla:
            # una unica particion primaria, Extend=true, activa, NTFS, letra C.
            elseif ($creates.Count -ne 1) {
                Add-Error ($Label + ': el layout BIOS/MBR documentado exige exactamente una CreatePartition; encontradas: ' + $creates.Count + '.')
            }
            else {
                $createNode = $creates[0]
                $typeNode = $createNode.SelectSingleNode('u:Type', $nsm)
                $extendNode = $createNode.SelectSingleNode('u:Extend', $nsm)
                $createOrderNode = $createNode.SelectSingleNode('u:Order', $nsm)
                if ($null -eq $typeNode -or $typeNode.InnerText.Trim() -cne 'Primary') { Add-Error ($Label + ': layout BIOS/MBR: CreatePartition/Type debe ser Primary.') }
                if ($null -eq $extendNode -or $extendNode.InnerText.Trim() -cne 'true') { Add-Error ($Label + ': layout BIOS/MBR: CreatePartition/Extend debe ser true (una particion que ocupa el disco).') }
                if ($null -eq $createOrderNode -or $createOrderNode.InnerText.Trim() -cne '1') { Add-Error ($Label + ': layout BIOS/MBR: CreatePartition/Order debe ser 1.') }
            }
            if ($Mode -eq 'fullauto-uefi') { }
            elseif ($modifies.Count -ne 1) {
                Add-Error ($Label + ': el layout BIOS/MBR documentado exige exactamente una ModifyPartition; encontradas: ' + $modifies.Count + '.')
            }
            else {
                $modifyNode = $modifies[0]
                $modifyOrderNode = $modifyNode.SelectSingleNode('u:Order', $nsm)
                $modifyPartitionNode = $modifyNode.SelectSingleNode('u:PartitionID', $nsm)
                $formatNode = $modifyNode.SelectSingleNode('u:Format', $nsm)
                $letterNode = $modifyNode.SelectSingleNode('u:Letter', $nsm)
                $activeNode = $modifyNode.SelectSingleNode('u:Active', $nsm)
                if ($null -eq $modifyOrderNode -or $modifyOrderNode.InnerText.Trim() -cne '1') { Add-Error ($Label + ': layout BIOS/MBR: ModifyPartition/Order debe ser 1.') }
                if ($null -eq $modifyPartitionNode -or $modifyPartitionNode.InnerText.Trim() -cne '1') { Add-Error ($Label + ': layout BIOS/MBR: ModifyPartition/PartitionID debe ser 1.') }
                if ($null -eq $formatNode -or $formatNode.InnerText.Trim() -cne 'NTFS') { Add-Error ($Label + ': layout BIOS/MBR: ModifyPartition/Format debe ser NTFS.') }
                if ($null -eq $letterNode -or $letterNode.InnerText.Trim() -cne 'C') { Add-Error ($Label + ': layout BIOS/MBR: ModifyPartition/Letter debe ser C.') }
                if ($null -eq $activeNode -or $activeNode.InnerText.Trim() -cne 'true') { Add-Error ($Label + ': layout BIOS/MBR: ModifyPartition/Active debe ser true (particion de arranque).') }
            }
        }
    }

    $imageInstall = $setup.SelectSingleNode('u:ImageInstall', $nsm)
    if ($null -eq $imageInstall) { Add-Error ($Label + ': fullauto requiere Microsoft-Windows-Setup/ImageInstall.') }
    else {
        if ($imageInstallNodes.Count -ne 1) { Add-Error ($Label + ': fullauto debe contener exactamente un ImageInstall; encontrados: ' + $imageInstallNodes.Count + '.') }
        $osImages = $imageInstall.SelectNodes('u:OSImage', $nsm)
        if ($osImages.Count -eq 0) { Add-Error ($Label + ': ImageInstall no contiene OSImage.') }
        else {
            if ($osImages.Count -ne 1) { Add-Error ($Label + ': ImageInstall debe contener exactamente un OSImage; encontrados: ' + $osImages.Count + '.') }
            $osImage = $osImages[0]
            $metaDataNodes = $osImage.SelectNodes('u:InstallFrom/u:MetaData', $nsm)
            if ($metaDataNodes.Count -eq 0) { Add-Error ($Label + ': ImageInstall/OSImage/InstallFrom no contiene MetaData con /IMAGE/INDEX=1.') }
            else {
                $foundIndexOne = $false
                foreach ($metaNode in $metaDataNodes) {
                    if ($metaNode.GetAttribute('action', $script:WcmNamespace) -cne 'add') { Add-Error ($Label + ': MetaData requiere wcm:action="add" en el namespace WCM.') }
                    $keyNode = $metaNode.SelectSingleNode('u:Key', $nsm)
                    $valueNode = $metaNode.SelectSingleNode('u:Value', $nsm)
                    $keyText = ''
                    $valueText = ''
                    if ($null -ne $keyNode) { $keyText = $keyNode.InnerText.Trim() }
                    if ($null -ne $valueNode) { $valueText = $valueNode.InnerText.Trim() }
                    if ($keyText -ceq '/IMAGE/INDEX' -and $valueText -ceq '1') { $foundIndexOne = $true }
                    elseif ($keyText.Length -eq 0 -or $valueText.Length -eq 0) { Add-Error ($Label + ': MetaData de InstallFrom incompleto (requiere Key y Value).') }
                    else { Add-Error ($Label + ': InstallFrom/MetaData debe usar Key="/IMAGE/INDEX" y Value="1"; se encontro Key="' + $keyText + '" y Value="' + $valueText + '".') }
                }
                if (-not $foundIndexOne) { Add-Error ($Label + ': ImageInstall no identifica el indice 1 del WIM (/IMAGE/INDEX = 1).') }
            }
            $installToNode = $osImage.SelectSingleNode('u:InstallTo', $nsm)
            if ($null -eq $installToNode) { Add-Error ($Label + ': OSImage no define InstallTo.') }
            else {
                $installDiskNode = $installToNode.SelectSingleNode('u:DiskID', $nsm)
                $installPartNode = $installToNode.SelectSingleNode('u:PartitionID', $nsm)
                if ($null -eq $installDiskNode -or $installDiskNode.InnerText.Trim() -cne '0') { Add-Error ($Label + ': InstallTo/DiskID debe ser 0.') }
                $expectedInstallPart = '1'
                if ($Mode -eq 'fullauto-uefi') { $expectedInstallPart = '3' }
                if ($null -eq $installPartNode -or $installPartNode.InnerText.Trim() -cne $expectedInstallPart) { Add-Error ($Label + ': InstallTo/PartitionID debe ser ' + $expectedInstallPart + ' (particion Windows del disco 0 en modo ' + $Mode + ').') }
            }
            $availablePartNode = $osImage.SelectSingleNode('u:InstallToAvailablePartition', $nsm)
            if ($null -ne $availablePartNode -and $availablePartNode.InnerText.Trim() -cne 'false') { Add-Error ($Label + ': OSImage/InstallToAvailablePartition debe ser false cuando se usa InstallTo.') }
            $osImageUiNode = $osImage.SelectSingleNode('u:WillShowUI', $nsm)
            if ($null -ne $osImageUiNode) {
                $osImageUi = $osImageUiNode.InnerText.Trim()
                if ($osImageUi -cne 'OnError' -and $osImageUi -cne 'Never') { Add-Error ($Label + ': OSImage/WillShowUI debe ser OnError o Never; se encontro "' + $osImageUi + '".') }
            }
        }
    }
}

# ===========================================================================
# Programa principal (sin exit dentro de funciones)
# ===========================================================================

# --- 1. Modo ---------------------------------------------------------------
$modeValue = $Mode
if ($null -eq $modeValue) { $modeValue = '' }
$modeNormalized = $modeValue.Trim().ToLowerInvariant()
if ($modeNormalized -ne 'assisted' -and $modeNormalized -ne 'fullauto' -and $modeNormalized -ne 'fullauto-uefi') {
    Add-Error ('Modo no valido: "' + $modeValue + '". Valores permitidos: assisted (por defecto), fullauto (QA BIOS/MBR) o fullauto-uefi (QA UEFI/GPT).')
    $modeNormalized = ''
}

# --- 2. Rutas --------------------------------------------------------------
$resolvedOutput = ''
if (Test-IsBlank $OutputPath) {
    $resolvedOutput = Join-Path $script:ProjectRoot 'work\autounattend.xml'
}
else {
    try { $resolvedOutput = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputPath) }
    catch { Add-Error ('OutputPath no valido ("' + $OutputPath + '"): ' + $_.Exception.Message) }
}

$resolvedConfig = ''
if (Test-IsBlank $ConfigPath) {
    $resolvedConfig = Join-Path $script:ProjectRoot 'config\build.config.json'
}
else {
    try { $resolvedConfig = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ConfigPath) }
    catch { Add-Error ('ConfigPath no valido ("' + $ConfigPath + '"): ' + $_.Exception.Message) }
}

# --- 3. Configuracion (lectura JSON de nivel raiz con regex, sin cmdlets PS3+) ---
$configInputLocale = $null
$configTimeZone = $null
if (-not (Test-IsBlank $resolvedConfig)) {
    if (-not (Test-Path -LiteralPath $resolvedConfig -PathType Leaf)) {
        Add-Error ('No existe el archivo de configuracion: ' + $resolvedConfig)
    }
    else {
        $configText = Read-Utf8Text -Path $resolvedConfig -Label 'Config'
        if ($null -ne $configText) {
            $rootJsonText = Get-JsonRootText -JsonText $configText
            try { $configInputLocale = Get-JsonStringSetting -RootText $rootJsonText -Name 'inputLocale' }
            catch { Add-Error ('Config: valor invalido para "inputLocale": ' + $_.Exception.Message) }
            try { $configTimeZone = Get-JsonStringSetting -RootText $rootJsonText -Name 'timeZone' }
            catch { Add-Error ('Config: valor invalido para "timeZone": ' + $_.Exception.Message) }

            if ($null -eq $configInputLocale) { Add-Error 'Config: falta la propiedad raiz "inputLocale".' }
            elseif ($configInputLocale -ne $script:ExpectedInputLocale) { Add-Error ('Config: inputLocale es "' + $configInputLocale + '"; se esperaba "' + $script:ExpectedInputLocale + '".') }

            if ($null -eq $configTimeZone) { Add-Error 'Config: falta la propiedad raiz "timeZone".' }
            elseif ($configTimeZone -ne $script:ExpectedTimeZone) { Add-Error ('Config: timeZone es "' + $configTimeZone + '"; se esperaba "' + $script:ExpectedTimeZone + '".') }
        }
    }
}
$configOk = ((-not (Test-IsBlank $configInputLocale)) -and ($configInputLocale -ne $null) -and ($configInputLocale -eq $script:ExpectedInputLocale) -and ($null -ne $configTimeZone) -and ($configTimeZone -eq $script:ExpectedTimeZone))
$semanticInputLocale = $script:ExpectedInputLocale
$semanticTimeZone = $script:ExpectedTimeZone
if (-not (Test-IsBlank $configInputLocale)) { $semanticInputLocale = $configInputLocale }
if (-not (Test-IsBlank $configTimeZone)) { $semanticTimeZone = $configTimeZone }

# --- 4. Locale -------------------------------------------------------------
$effectiveLocale = ''
if (-not (Test-IsBlank $Locale)) {
    $effectiveLocale = $Locale.Trim()
}
else {
    $localeFile = Join-Path $script:ProjectRoot 'work\detected_locale.txt'
    if (Test-Path -LiteralPath $localeFile -PathType Leaf) {
        $localeText = Read-Utf8Text -Path $localeFile -Label 'Locale detectado'
        if ($null -ne $localeText) { $effectiveLocale = $localeText.Trim() }
        if (Test-IsBlank $effectiveLocale) { Add-Error ('El archivo de locale detectado esta vacio: ' + $localeFile) }
    }
    else {
        Add-Error ('No se recibio -Locale y no existe ' + $localeFile + '. Ejecute la Fase 1 o indique -Locale (por ejemplo es-ES).')
    }
}
$localeValid = $false
if (-not (Test-IsBlank $effectiveLocale)) {
    if ($effectiveLocale.Length -le 85 -and $effectiveLocale -cmatch '^[A-Za-z]{2,3}(-[A-Za-z0-9]{2,8})+$') { $localeValid = $true }
    else { Add-Error ('Locale con formato BCP47 no valido: "' + $effectiveLocale + '". Ejemplo esperado: es-ES o en-US.') }
}

# --- 5. Plantilla ----------------------------------------------------------
$templateName = ''
$templatePath = ''
$templateText = $null
if ($modeNormalized -ne '') {
    $templateName = 'autounattend.' + $modeNormalized + '.xml'
    $templatePath = Join-Path $script:ScriptDir $templateName
    if (Test-Path -LiteralPath $templatePath -PathType Leaf) {
        $templateText = Read-Utf8Text -Path $templatePath -Label ('Plantilla ' + $templateName)
        if ($null -ne $templateText) { Test-RawContent -Text $templateText -Label ('Plantilla ' + $templateName) -AllowMarkers }
    }
    else {
        # ValidateOnly puede validar una salida existente aunque falte la plantilla;
        # en generacion la plantilla es obligatoria.
        if (-not $ValidateOnly.IsPresent) { Add-Error ('No existe la plantilla: ' + $templatePath) }
    }
}

# --- 6A. ValidateOnly: validar salida existente sin escribir ----------------
if ($ValidateOnly.IsPresent) {
    if (-not (Test-IsBlank $resolvedOutput)) {
        if (-not (Test-Path -LiteralPath $resolvedOutput -PathType Leaf)) {
            Add-Error ('ValidateOnly: no existe la salida a validar: ' + $resolvedOutput)
        }
        else {
            $existingText = Read-Utf8Text -Path $resolvedOutput -Label 'Salida'
            if ($null -ne $existingText) {
                Test-RawContent -Text $existingText -Label 'Salida'
                if ($modeNormalized -ne '' -and $localeValid -and (-not (Test-IsBlank $semanticInputLocale)) -and (-not (Test-IsBlank $semanticTimeZone))) {
                    Test-UnattendSemantics -XmlText $existingText -Mode $modeNormalized -Locale $effectiveLocale -InputLocale $semanticInputLocale -TimeZone $semanticTimeZone -Label 'Salida'
                }
            }
        }
    }
}
# --- 6B. Generacion ---------------------------------------------------------
else {
    $canRender = (($modeNormalized -ne '') -and $localeValid -and ($null -ne $templateText) -and $configOk -and (-not (Test-IsBlank $resolvedOutput)))
    if ($canRender -and [string]::Equals($resolvedOutput, $templatePath, [System.StringComparison]::OrdinalIgnoreCase)) {
        Add-Error ('OutputPath no puede ser la misma ruta que la plantilla: ' + $templatePath)
        $canRender = $false
    }
    if ($canRender -and ($script:Errors.Count -eq 0)) {
        foreach ($marker in @('{{LOCALE}}', '{{INPUT_LOCALE}}', '{{TIME_ZONE}}')) {
            if ($templateText.IndexOf($marker) -lt 0) { Add-Error ('La plantilla ' + $templateName + ' no contiene el marcador obligatorio ' + $marker + '.') }
        }
        if ($script:Errors.Count -eq 0) {
            $rendered = $templateText.Replace('{{LOCALE}}', $effectiveLocale).Replace('{{INPUT_LOCALE}}', $configInputLocale).Replace('{{TIME_ZONE}}', $configTimeZone)
            Test-RawContent -Text $rendered -Label 'Salida generada'
            Test-UnattendSemantics -XmlText $rendered -Mode $modeNormalized -Locale $effectiveLocale -InputLocale $configInputLocale -TimeZone $configTimeZone -Label 'Salida generada'

            if ($script:Errors.Count -eq 0) {
                $parentDir = Split-Path -Parent $resolvedOutput
                if (-not (Test-IsBlank $parentDir)) {
                    if (Test-Path -LiteralPath $parentDir -PathType Leaf) {
                        Add-Error ('La carpeta padre de OutputPath es un archivo, no un directorio: ' + $parentDir)
                    }
                    elseif (-not (Test-Path -LiteralPath $parentDir -PathType Container)) {
                        try { New-Item -ItemType Directory -Path $parentDir -Force | Out-Null }
                        catch { Add-Error ('No se pudo crear la carpeta padre "' + $parentDir + '": ' + $_.Exception.Message) }
                    }
                }
            }
            if ($script:Errors.Count -eq 0) {
                try {
                    $utf8NoBom = New-Object -TypeName System.Text.UTF8Encoding -ArgumentList @($false)
                    [System.IO.File]::WriteAllText($resolvedOutput, $rendered, $utf8NoBom)
                }
                catch { Add-Error ('No se pudo escribir "' + $resolvedOutput + '": ' + $_.Exception.Message) }
            }
            if ($script:Errors.Count -eq 0) {
                # Releer y revalidar el archivo realmente escrito (UTF-8 estricto, sin BOM).
                $writtenText = Read-Utf8Text -Path $resolvedOutput -Label 'Salida escrita'
                if ($null -ne $writtenText) {
                    Test-RawContent -Text $writtenText -Label 'Salida escrita'
                    Test-UnattendSemantics -XmlText $writtenText -Mode $modeNormalized -Locale $effectiveLocale -InputLocale $configInputLocale -TimeZone $configTimeZone -Label 'Salida escrita'
                    if ($script:Errors.Count -eq 0 -and $writtenText -cne $rendered) { Add-Error ('El archivo escrito no coincide exactamente con el XML generado: ' + $resolvedOutput) }
                }
            }
        }
    }
}

# --- 7. Resultado y codigo de salida ---------------------------------------
if ($script:Errors.Count -gt 0) {
    Write-Host ''
    Write-Host ('ERROR: validacion de unattend fallida (' + $script:Errors.Count + ' error(es)).') -ForegroundColor Red
    foreach ($errorMessage in $script:Errors) {
        Write-Host ('  - ' + $errorMessage) -ForegroundColor Red
    }
    exit 1
}

if ($ValidateOnly.IsPresent) {
    Write-Host ('OK: unattend existente valido (modo ' + $modeNormalized + ', locale ' + $effectiveLocale + '): ' + $resolvedOutput) -ForegroundColor Green
}
else {
    Write-Host ('OK: unattend valido y generado (modo ' + $modeNormalized + ', locale ' + $effectiveLocale + '): ' + $resolvedOutput) -ForegroundColor Green
}
exit 0
