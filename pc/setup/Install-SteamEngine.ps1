<#
Richtet die PC-Seite der Steam Engine ein oder aktualisiert sie (Schritt 11d2).

  Einrichten (neuer PC):     powershell -ExecutionPolicy Bypass -File Install-SteamEngine.ps1
  Nur Skripte aktualisieren: powershell -ExecutionPolicy Bypass -File Install-SteamEngine.ps1 -Aktualisieren

Was es tut:
  1. Prueft Windows PowerShell 5.1 und den Steam-Client.
  2. Kopiert die Skripte aus diesem Repo nach %LOCALAPPDATA% (SteamAgent, SteamAuftrag, SteamBibliothekReport).
  3. Legt steam-engine.local.psd1 (MQTT-Adresse, Bibliothek, SteamCMD-Ordner) und mqtt_credentials.txt an,
     nur wenn sie fehlen oder -Neu angegeben ist. Passwoerter werden verdeckt abgefragt und nie ausgegeben.
  4. Laedt SteamCMD, falls es fehlt, und fuehrt durch den ersten Login (Steam Guard), schreibt steam_login.txt.
  5. Legt die geplanten Aufgaben SteamAgent und SteamBibliothekReport an (bei Anmeldung, ohne Fenster).
  6. Startet den Agenten neu.
Erweiterungen (ESPHome, Backup) bringen eigene Teile mit; ihre Eintraege in erweiterungen.psd1 bleiben erhalten.
Damit der PC nach dem Wecken ohne Anmeldung startet, braucht es Autologon (siehe Hinweis am Ende).
Nur ASCII in dieser Datei (Windows PowerShell 5.1 liest .ps1 ohne BOM als ANSI).
#>
param(
    [switch]$Aktualisieren,
    [switch]$Neu,
    [string]$MqttHost,
    [string]$InstallLibrary,
    [string]$SteamCmdDir = 'C:\SteamCMD'
)
$ErrorActionPreference = 'Stop'

$repoPc   = Split-Path $PSScriptRoot -Parent
$L        = $env:LOCALAPPDATA
$dirAgent = Join-Path $L 'SteamAgent'
$dirAuftr = Join-Path $L 'SteamAuftrag'
$dirRep   = Join-Path $L 'SteamBibliothekReport'
$cfgFile  = Join-Path $dirRep 'steam-engine.local.psd1'
$credFile = Join-Path $dirRep 'mqtt_credentials.txt'
$loginFile = Join-Path $dirAuftr 'steam_login.txt'

function Schritt($text) { Write-Host ''; Write-Host "== $text" -ForegroundColor Cyan }
function Info($text) { Write-Host "   $text" }
function Warnung($text) { Write-Host "   $text" -ForegroundColor Yellow }

function Read-Wert($frage, $standard) {
    $hinweis = if ($standard) { " [$standard]" } else { '' }
    $a = Read-Host ("   $frage$hinweis")
    if ([string]::IsNullOrWhiteSpace($a)) { return $standard }
    return $a.Trim()
}

function Read-Geheim($frage) {
    $s = Read-Host ("   $frage") -AsSecureString
    $b = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($s)
    try { return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($b) } finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($b) }
}

function Get-SteamBibliotheken($steamRoot) {
    $paths = @($steamRoot)
    $vdf = Join-Path $steamRoot 'steamapps\libraryfolders.vdf'
    if (Test-Path $vdf) {
        foreach ($m in [regex]::Matches((Get-Content $vdf -Raw), '"path"\s+"([^"]+)"')) { $paths += ($m.Groups[1].Value -replace '\\\\', '\') }
    }
    return @($paths | Sort-Object -Unique)
}

function Register-Aufgabe($name, $skript, $verzoegerung, $wiederholung, $zeitlimit) {
    $arg = '--headless powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "' + $skript + '"'
    $action = New-ScheduledTaskAction -Execute 'conhost.exe' -Argument $arg
    $trigger = New-ScheduledTaskTrigger -AtLogOn -User "$env:USERDOMAIN\$env:USERNAME"
    $trigger.Delay = $verzoegerung
    if ($wiederholung) {
        $rep = (New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval (New-TimeSpan -Minutes $wiederholung)).Repetition
        $trigger.Repetition = $rep
    }
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances IgnoreNew `
        -ExecutionTimeLimit ([System.Xml.XmlConvert]::ToTimeSpan($zeitlimit))
    $principal = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType Interactive -RunLevel Limited
    $vorhanden = Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue
    if ($vorhanden) {
        $sicherung = Join-Path $dirAgent 'task_backup'
        New-Item -ItemType Directory -Force $sicherung | Out-Null
        Export-ScheduledTask -TaskName $name | Set-Content (Join-Path $sicherung ("{0}_{1}.xml" -f $name, (Get-Date -Format 'yyyyMMdd_HHmmss'))) -Encoding Unicode
    }
    Register-ScheduledTask -TaskName $name -Action $action -Trigger $trigger -Settings $settings -Principal $principal -Force | Out-Null
    Info "Aufgabe $name angelegt$(if ($vorhanden) { ' (alte Definition in task_backup gesichert)' })."
}

# --- 1. Voraussetzungen -----------------------------------------------------------
Schritt 'Voraussetzungen'
if ($PSVersionTable.PSEdition -ne 'Desktop') { throw 'Bitte mit Windows PowerShell 5.1 starten (powershell.exe, nicht pwsh).' }
$reg = Get-ItemProperty 'HKCU:\Software\Valve\Steam' -ErrorAction SilentlyContinue
if (-not ($reg -and $reg.SteamPath)) { throw 'Steam-Client nicht gefunden. Bitte Steam installieren und einmal anmelden.' }
$steamRoot = $reg.SteamPath -replace '/', '\'
Info "Steam: $steamRoot"
foreach ($q in 'steam-agent\steam-agent.ps1', 'steam-auftrag\install.ps1', 'steam-auftrag\uninstall.ps1', 'steam-bibliothek-report\report.ps1', 'steam-bibliothek-report\mqtt_publish.ps1') {
    if (-not (Test-Path (Join-Path $repoPc $q))) { throw "Quelle fehlt: $(Join-Path $repoPc $q). Skript aus dem Repo-Ordner pc\setup starten." }
}

# --- 2. Skripte kopieren ------------------------------------------------------------
Schritt 'Skripte kopieren'
foreach ($d in $dirAgent, $dirAuftr, $dirRep) { New-Item -ItemType Directory -Force $d | Out-Null }
$kopien = @(
    @('steam-agent\steam-agent.ps1', $dirAgent),
    @('steam-auftrag\install.ps1', $dirAuftr),
    @('steam-auftrag\uninstall.ps1', $dirAuftr),
    @('steam-bibliothek-report\report.ps1', $dirRep),
    @('steam-bibliothek-report\mqtt_publish.ps1', $dirRep))
foreach ($k in $kopien) {
    $quelle = Join-Path $repoPc $k[0]
    $ziel = Join-Path $k[1] (Split-Path $quelle -Leaf)
    if ((Test-Path $ziel) -and ((Get-FileHash $quelle).Hash -eq (Get-FileHash $ziel).Hash)) { Info "$(Split-Path $ziel -Leaf): unveraendert"; continue }
    if (Test-Path $ziel) { Copy-Item $ziel ($ziel + '.bak_' + (Get-Date -Format 'yyyyMMdd_HHmmss')) }
    Copy-Item $quelle $ziel -Force
    Info "$(Split-Path $ziel -Leaf): aktualisiert"
}

if (-not $Aktualisieren) {
    # --- 3. Einstellungen und Zugangsdaten ------------------------------------------
    Schritt 'Einstellungen'
    if ((Test-Path $cfgFile) -and -not $Neu) {
        Info "steam-engine.local.psd1 vorhanden, bleibt (mit -Neu neu anlegen)."
    } else {
        $libs = Get-SteamBibliotheken $steamRoot
        Info 'Steam-Bibliotheken:'
        for ($i = 0; $i -lt $libs.Count; $i++) {
            $frei = [math]::Floor(([IO.DriveInfo]::new([IO.Path]::GetPathRoot($libs[$i]))).AvailableFreeSpace / 1GB)
            Info ("  [{0}] {1} ({2} GB frei)" -f ($i + 1), $libs[$i], $frei)
        }
        if (-not $MqttHost) { $MqttHost = Read-Wert 'Adresse des MQTT-Brokers (Home Assistant)' 'homeassistant.local' }
        if (-not $InstallLibrary) {
            $wahl = Read-Wert 'In welche Bibliothek soll installiert werden? Nummer' '1'
            $InstallLibrary = $libs[[int]$wahl - 1]
        }
        @(
            '# Lokale Einstellungen der Steam Engine, angelegt von Install-SteamEngine.ps1. Nicht ins Repo.',
            '@{',
            "    MqttHost       = '$MqttHost'",
            '    MqttPort       = 1883',
            "    SteamCmdDir    = '$SteamCmdDir'",
            "    InstallLibrary = '$InstallLibrary'",
            '}'
        ) | Set-Content $cfgFile -Encoding ascii
        Info "steam-engine.local.psd1 angelegt (MQTT $MqttHost, Bibliothek $InstallLibrary)."
    }

    Schritt 'MQTT-Zugang'
    if ((Test-Path $credFile) -and -not $Neu) {
        Info 'mqtt_credentials.txt vorhanden, bleibt.'
    } else {
        Info 'Benutzer des Mosquitto-Brokers in Home Assistant (Einstellungen > Personen > Benutzer oder Mosquitto-Login).'
        $u = Read-Wert 'MQTT-Benutzer' ''
        $pw = Read-Geheim 'MQTT-Passwort (wird nicht angezeigt)'
        @("username=$u", "password=$pw") | Set-Content $credFile -Encoding ascii
        $pw = $null
        Info 'mqtt_credentials.txt angelegt.'
    }

    # --- 4. SteamCMD ----------------------------------------------------------------
    Schritt 'SteamCMD'
    $steamCmdExe = Join-Path $SteamCmdDir 'steamcmd.exe'
    if (-not (Test-Path $steamCmdExe)) {
        if ($SteamCmdDir -match '[^\x00-\x7F]') { throw "SteamCMD-Ordner darf keine Umlaute enthalten ($SteamCmdDir)." }
        New-Item -ItemType Directory -Force $SteamCmdDir | Out-Null
        $zip = Join-Path $env:TEMP 'steamcmd.zip'
        Info 'Lade SteamCMD von Valve ...'
        Invoke-WebRequest -Uri 'https://steamcdn-a.akamaihd.net/client/installer/steamcmd.zip' -OutFile $zip -UseBasicParsing
        Expand-Archive $zip -DestinationPath $SteamCmdDir -Force
        Remove-Item $zip -Force
        Info "SteamCMD liegt in $SteamCmdDir."
    } else {
        Info "SteamCMD vorhanden ($steamCmdExe)."
    }
    if ((Test-Path $loginFile) -and -not $Neu) {
        Info 'steam_login.txt vorhanden, SteamCMD-Login bleibt.'
    } else {
        $steamUser = Read-Wert 'Steam-Kontoname fuer SteamCMD (derselbe wie im Steam-Client)' ''
        Info 'Gleich oeffnet sich SteamCMD: Passwort und Steam-Guard-Code eingeben, danach "quit" tippen.'
        Start-Process -FilePath $steamCmdExe -ArgumentList ('+login ' + $steamUser) -Wait
        Set-Content $loginFile $steamUser -Encoding ascii
        Info 'steam_login.txt angelegt.'
    }

    # --- 5. Geplante Aufgaben -------------------------------------------------------
    Schritt 'Geplante Aufgaben'
    Register-Aufgabe 'SteamAgent' (Join-Path $dirAgent 'steam-agent.ps1') 'PT1M' $null 'PT0S'
    Register-Aufgabe 'SteamBibliothekReport' (Join-Path $dirRep 'report.ps1') 'PT2M' 30 'PT5M'
}

# --- 6. Agent neu starten -------------------------------------------------------------
Schritt 'Steam-Agent neu starten'
Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object { $_.CommandLine -like '*steam-agent.ps1*' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
Start-Sleep 2
Start-ScheduledTask -TaskName 'SteamAgent'
Start-Sleep 10
$log = Join-Path $dirAgent 'steam-agent.log'
if (Test-Path $log) { Get-Content $log -Tail 2 | ForEach-Object { Info ($_.Substring(0, [Math]::Min(110, $_.Length))) } }

Schritt 'Fertig'
if (-not $Aktualisieren) {
    $w = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon' -ErrorAction SilentlyContinue
    if ($w.AutoAdminLogon -ne '1') {
        Warnung 'Autologon ist aus. Damit Home Assistant den PC wecken und Steam ohne Anmeldung arbeiten lassen kann,'
        Warnung 'Autologon einrichten, am besten mit "Autologon" von Sysinternals (speichert das Passwort verschluesselt):'
        Warnung 'https://learn.microsoft.com/sysinternals/downloads/autologon'
    }
    Info 'In Home Assistant: MQTT-Integration pruefen, die Steam-Engine-Pakete einspielen, danach erscheint das Geraet "Steam PC".'
}
