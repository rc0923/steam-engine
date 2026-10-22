<#
Entfernt die PC-Seite der Steam Engine (Schritt 11d2). Gegenstueck zu Install-SteamEngine.ps1.

  Nur anzeigen, was passieren wuerde:  powershell -ExecutionPolicy Bypass -File Uninstall-SteamEngine.ps1
  Wirklich entfernen:                   powershell -ExecutionPolicy Bypass -File Uninstall-SteamEngine.ps1 -Ja

Was es tut (mit -Ja):
  1. Raeumt in Home Assistant auf: leert die retained MQTT-Discovery des Agenten (Entities verschwinden)
     und die retained Zustaende (steam/agent/..., steam/installation, steam/bibliothek, steam/verlauf).
  2. Stoppt den Steam-Agenten und entfernt die geplanten Aufgaben SteamAgent und SteamBibliothekReport.
  3. Loescht SteamAgent, SteamAuftrag und SteamBibliothekReport unter %LOCALAPPDATA% (mit Zugangsdaten).
  4. Mit -SteamCmd zusaetzlich den SteamCMD-Ordner. Spiele und der Steam-Client bleiben unberuehrt.
Erweiterungen (ESPHome-Build, Backup) haben eigene Teile und werden hier nicht entfernt.
Nur ASCII in dieser Datei (Windows PowerShell 5.1 liest .ps1 ohne BOM als ANSI).
#>
param(
    [switch]$Ja,
    [switch]$SteamCmd
)
$ErrorActionPreference = 'Stop'

$L = $env:LOCALAPPDATA
$ordner = @((Join-Path $L 'SteamAgent'), (Join-Path $L 'SteamAuftrag'), (Join-Path $L 'SteamBibliothekReport'))
$aufgaben = @('SteamAgent', 'SteamBibliothekReport')
$publish = Join-Path $L 'SteamBibliothekReport\mqtt_publish.ps1'

function Info($text) { Write-Host "   $text" }
function Tue($text, [scriptblock]$aktion) {
    if ($Ja) { Info $text; & $aktion } else { Info "(wuerde) $text" }
}

# Discovery-Topics des Agenten (wie in steam-agent.ps1) und der Installation
$topics = @(
    'homeassistant/binary_sensor/steam_agent_steam_laedt/config',
    'homeassistant/binary_sensor/steam_agent_steam_laeuft/config',
    'homeassistant/binary_sensor/steam_agent_spiel_laeuft/config',
    'homeassistant/binary_sensor/steam_agent_online/config',
    'homeassistant/sensor/steam_agent_compat_steam_busy/config',
    'homeassistant/sensor/steam_agent_compat_prozessaktiv/config',
    'homeassistant/sensor/steam_agent_bibliothek_frei/config',
    'homeassistant/sensor/steam_agent_zuletzt_aktiv/config',
    'homeassistant/sensor/steam_agent_netzwerk/config',
    'homeassistant/button/steam_agent_herunterfahren/config',
    'homeassistant/button/steam_agent_neustarten/config',
    'homeassistant/button/steam_agent_sperren/config',
    'homeassistant/sensor/steam_installation_status/config',
    'steam/agent/state', 'steam/agent/status', 'steam/installation', 'steam/bibliothek', 'steam/verlauf')
$erw = Join-Path $L 'SteamAgent\erweiterungen.psd1'
if (Test-Path $erw) {
    $e = Import-PowerShellDataFile $erw
    foreach ($n in @($e.Befehle.Keys)) { $topics += 'homeassistant/button/steam_agent_cmd_' + $n.ToLower() + '/config' }
    foreach ($n in @($e.Belegt.Keys)) { $topics += 'homeassistant/binary_sensor/steam_agent_busy_' + $n.ToLower() + '/config' }
}

if (-not $Ja) { Write-Host 'Probelauf, es wird nichts geaendert. Mit -Ja wirklich entfernen.' -ForegroundColor Yellow }

Write-Host ''; Write-Host '== Home Assistant aufraeumen (MQTT)' -ForegroundColor Cyan
if (Test-Path $publish) {
    . $publish
    $cfg = Get-SteamEngineConfig
    $cred = Get-MqttCredentials (Join-Path $L 'SteamBibliothekReport\mqtt_credentials.txt')
    foreach ($t in $topics) {
        Tue "leere $t" {
            try {
                Publish-MqttRetained -BrokerHost $cfg.MqttHost -Port $cfg.MqttPort -ClientId ('steam-engine-uninstall-' + $env:COMPUTERNAME) `
                    -Username $cred.Username -Password $cred.Password -Topic $t -PayloadBytes ([byte[]]@()) -Qos 1 -Retain $true
            } catch { Write-Host "   Warnung: $t nicht geleert: $($_.Exception.Message)" -ForegroundColor Yellow }
        }
    }
} else {
    Info 'mqtt_publish.ps1 fehlt, Home Assistant muss von Hand aufgeraeumt werden (Geraet "Steam PC").'
}

Write-Host ''; Write-Host '== Agent und Aufgaben' -ForegroundColor Cyan
Tue 'Steam-Agent beenden' {
    Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object { $_.CommandLine -like '*steam-agent.ps1*' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
}
foreach ($a in $aufgaben) {
    if (Get-ScheduledTask -TaskName $a -ErrorAction SilentlyContinue) { Tue "Aufgabe $a entfernen" { Unregister-ScheduledTask -TaskName $a -Confirm:$false } }
    else { Info "Aufgabe $a gibt es nicht." }
}

Write-Host ''; Write-Host '== Dateien' -ForegroundColor Cyan
foreach ($o in $ordner) {
    if (Test-Path $o) { Tue "Ordner $o loeschen" { Remove-Item $o -Recurse -Force } } else { Info "$o gibt es nicht." }
}
if ($SteamCmd) {
    $dir = 'C:\SteamCMD'
    if (Test-Path $publish) { $dir = (Get-SteamEngineConfig).SteamCmdDir }
    if (Test-Path $dir) { Tue "SteamCMD-Ordner $dir loeschen" { Remove-Item $dir -Recurse -Force } }
} else {
    Info 'SteamCMD bleibt (mit -SteamCmd mitloeschen).'
}
Write-Host ''
if (-not $Ja) { Write-Host 'Probelauf beendet.' -ForegroundColor Yellow }
