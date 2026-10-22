param([Parameter(Mandatory = $true)][string]$AppId)
# Deinstalliert ein Steam-Spiel aus der Bibliothek des Steam-Clients.
# Ohne SteamCMD: dessen app_uninstall kennt die Bibliotheken des Clients nicht ("Not installed", getestet 2026-10-20).
# Gestartet vom Steam-Agenten (Befehl 'deinstallieren:<appid>'). Das Ergebnis geht per MQTT (Topic
# steam/deinstallation, Schritt 11c1, vorher HA-Ereignis per REST) an Home Assistant; die Bibliothek meldet
# danach der Agent (Manifest weg -> report.ps1).
# Nur ASCII in dieser Datei (Windows PowerShell 5.1 liest .ps1 ohne BOM als ANSI).
$ErrorActionPreference = 'Stop'

$logFile     = Join-Path $PSScriptRoot 'uninstall.log'
$installLock = Join-Path $PSScriptRoot 'install.lock'
$mqttClientId = ($env:COMPUTERNAME.ToLower() + '-steam-deinstallation')
$mqttTopic    = 'steam/deinstallation'
$mqttCredFile = Join-Path $env:LOCALAPPDATA 'SteamBibliothekReport\mqtt_credentials.txt'
. (Join-Path $env:LOCALAPPDATA 'SteamBibliothekReport\mqtt_publish.ps1')
$seCfg    = Get-SteamEngineConfig
$mqttHost = $seCfg.MqttHost
$mqttPort = $seCfg.MqttPort
# Nur echte "gerade aktiv"-Bits (wie install.ps1 und steam-agent.ps1)
$steamBusyBits = 231168

function Write-Log($message) {
    "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  $message" | Add-Content -Path $logFile
}

function Send-Ergebnis($ergebnis, $name, $grund, $freiGb) {
    try {
        $creds = Get-MqttCredentials $mqttCredFile
        $body = [ordered]@{ appid = $AppId; name = $name; ergebnis = $ergebnis; grund = $grund; frei_gb = $freiGb }
        $bytes = [System.Text.Encoding]::UTF8.GetBytes(($body | ConvertTo-Json -Compress))
        Publish-MqttRetained -BrokerHost $mqttHost -Port $mqttPort -ClientId $mqttClientId `
            -Username $creds.Username -Password $creds.Password -Topic $mqttTopic -PayloadBytes $bytes -Qos 1 -Retain $false
    } catch {
        Write-Log "Warnung: Ergebnis konnte nicht an HA gemeldet werden: $($_.Exception.Message)"
    }
}

function Stop-Mit($grund, $name) {
    Write-Log "FEHLER: appid=$AppId - $grund"
    Send-Ergebnis 'fehler' $name $grund $null
    exit 1
}

function Get-SteamRoot {
    $reg = Get-ItemProperty 'HKCU:\Software\Valve\Steam' -ErrorAction SilentlyContinue
    if ($reg -and $reg.SteamPath) { return ($reg.SteamPath -replace '/', '\') }
    return 'C:\Program Files (x86)\Steam'
}

function Get-LibraryPaths($steamRoot) {
    $vdf = Join-Path $steamRoot 'steamapps\libraryfolders.vdf'
    $paths = @($steamRoot)
    if (Test-Path $vdf) {
        $c = Get-Content $vdf -Raw -ErrorAction SilentlyContinue
        foreach ($m in [regex]::Matches($c, '"path"\s+"([^"]+)"')) {
            $paths += ($m.Groups[1].Value -replace '\\\\', '\')
        }
    }
    return @($paths | Sort-Object -Unique)
}

if ($AppId -notmatch '^\d+$') { Stop-Mit 'ungueltige appid' $null }
Write-Log "Deinstallation angefordert: appid=$AppId"

if (Test-Path $installLock) {
    $lockPid = (Get-Content $installLock -Raw -ErrorAction SilentlyContinue).Trim()
    if ($lockPid -match '^\d+$' -and (Get-Process -Id ([int]$lockPid) -ErrorAction SilentlyContinue)) {
        Stop-Mit 'es laeuft gerade ein Steam-Auftrag' $null
    }
}

$steamRoot = Get-SteamRoot
$manifest = $null
foreach ($lib in (Get-LibraryPaths $steamRoot)) {
    $p = Join-Path $lib ("steamapps\appmanifest_{0}.acf" -f $AppId)
    if (Test-Path $p) { $manifest = $p; $libRoot = $lib; break }
}
if (-not $manifest) { Stop-Mit 'nicht installiert' $null }

$c = Get-Content $manifest -Raw
$name       = if ($c -match '"name"\s+"([^"]*)"') { $matches[1] } else { $AppId }
$installDir = if ($c -match '"installdir"\s+"([^"]*)"') { $matches[1] } else { '' }
$flags      = if ($c -match '"StateFlags"\s+"(\d+)"') { [int64]$matches[1] } else { 0 }
$sizeGb     = if ($c -match '"SizeOnDisk"\s+"(\d+)"') { [math]::Round([int64]$matches[1] / 1GB, 1) } else { $null }

if (($flags -band $steamBusyBits) -ne 0) { Stop-Mit "Steam bearbeitet das Spiel gerade (StateFlags=$flags)" $name }
# installdir kommt aus dem Manifest; nur ein einfacher Ordnername darf geloescht werden
if ([string]::IsNullOrWhiteSpace($installDir) -or $installDir -match '[\\/:]' -or $installDir -match '^\.+$') {
    Stop-Mit "unerwarteter Installationsordner '$installDir'" $name
}
$apps    = Join-Path $libRoot 'steamapps'
$gameDir = Join-Path $apps ('common\' + $installDir)

$reg = Get-ItemProperty 'HKCU:\Software\Valve\Steam' -ErrorAction SilentlyContinue
if ($reg -and [int]$reg.RunningAppID -ne 0) {
    Stop-Mit "es laeuft gerade ein Spiel (appid=$($reg.RunningAppID))" $name
}

# Steam-Client beenden, sonst haelt er das Spiel im Speicher fuer installiert. Danach wieder starten.
$exe = if ($reg -and $reg.SteamExe) { $reg.SteamExe -replace '/', '\' } else { Join-Path $steamRoot 'steam.exe' }
$steamLief = [bool](Get-Process steam -ErrorAction SilentlyContinue)
if ($steamLief) {
    Write-Log 'Beende Steam-Client.'
    Start-Process -FilePath $exe -ArgumentList '-shutdown'
    for ($w = 0; $w -lt 60 -and (Get-Process steam -ErrorAction SilentlyContinue); $w++) { Start-Sleep -Seconds 1 }
    if (Get-Process steam -ErrorAction SilentlyContinue) { Stop-Mit 'Steam-Client hat sich nach 60 s nicht beendet' $name }
    Start-Sleep -Seconds 3
}

$fehler = $null
try {
    # Erst die Spieldateien, dann das Manifest: bleibt etwas haengen, sieht Steam das Spiel nicht als weg an
    if (Test-Path $gameDir) { Remove-Item -LiteralPath $gameDir -Recurse -Force }
    Remove-Item -LiteralPath $manifest -Force
    foreach ($rest in @(
            (Join-Path $apps "downloading\$AppId"),
            (Join-Path $apps "shadercache\$AppId"),
            (Join-Path $apps "workshop\content\$AppId"),
            (Join-Path $apps "workshop\appworkshop_$AppId.acf"))) {
        if (Test-Path -LiteralPath $rest) { Remove-Item -LiteralPath $rest -Recurse -Force -ErrorAction SilentlyContinue }
    }
} catch {
    $fehler = $_.Exception.Message
}

if ($steamLief) {
    Start-Process -FilePath $exe -ArgumentList '-silent'
    Write-Log 'Steam-Client neu gestartet.'
}

$freiGb = $null
try { $freiGb = [math]::Round((Get-PSDrive ($libRoot.Substring(0, 1))).Free / 1GB, 1) } catch { }

if ($fehler) {
    Stop-Mit "Loeschen fehlgeschlagen: $fehler" $name
}
Write-Log "OK: appid=$AppId ($name) deinstalliert aus $gameDir (ca. $sizeGb GB), frei auf dem Laufwerk: $freiGb GB."
Send-Ergebnis 'ok' $name $null $freiGb
exit 0
