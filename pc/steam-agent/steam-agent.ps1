# Steam-Agent: meldet den Zustand des Steam-Clients per MQTT an Home Assistant.
# Ersetzt schrittweise die Steam-Sensoren aus HASS.Agent (Schritt 5 im README).
# Nimmt ueber steam/agent/befehl die Befehle 'auftrag:<appids>' (11c1), 'bibliothek' (Schritt 5c),
# 'deinstallieren:<appid>' und 'herunterfahren', 'neustarten', 'sperren', 'ping' (Schritt 11a2) an.
# Laeuft dauerhaft im Hintergrund, gestartet von der geplanten Aufgabe "SteamAgent" bei der Anmeldung.
# Nur ASCII in dieser Datei (Windows PowerShell 5.1 liest .ps1 ohne BOM als ANSI).
$ErrorActionPreference = 'Stop'

$mqttClientId = ($env:COMPUTERNAME.ToLower() + '-steam-agent')
$stateTopic   = 'steam/agent/state'
$statusTopic  = 'steam/agent/status'   # online/offline, offline setzt der Broker ueber den Last Will
$befehlTopic  = 'steam/agent/befehl'   # Befehle von HA: auftrag, bibliothek, deinstallieren:<appid>
$telemetrieTopic = 'steam/agent/telemetrie'   # jeden Durchlauf: letzte Eingabe, Netzwerkdurchsatz (Schritt 11a1)
$telemetrieExpireSec = 90
$credFile     = Join-Path $env:LOCALAPPDATA 'SteamBibliothekReport\mqtt_credentials.txt'
$logFile      = Join-Path $PSScriptRoot 'steam-agent.log'
$reportScript = Join-Path $env:LOCALAPPDATA 'SteamBibliothekReport\report.ps1'
$installScript = Join-Path $env:LOCALAPPDATA 'SteamAuftrag\install.ps1'
$uninstallScript = Join-Path $env:LOCALAPPDATA 'SteamAuftrag\uninstall.ps1'
$intervalSec  = 20
# Erweiterungen (Schritt 11a3): lokale Datei neben dem Agenten, nicht im Repo, z. B.
# @{ Befehle = @{ esphome_update = 'C:\ESPHome\update.ps1' }
#    Belegt  = @{ esphome = @{ Prozesse = @('esphome','cc1plus','ninja'); NachlaufSek = 120 } } }
# Befehle: HA-Knopf -> 'ausfuehren:<name>' startet das Skript. Belegt: Belegt-Sensor je Eintrag
# (an, solange einer der Prozesse laeuft, plus Nachlauf), in HA mit Label "PC beschaeftigt" markieren.
$erweiterungenFile = Join-Path $PSScriptRoot 'erweiterungen.psd1'
$keepAliveSec = 60     # Broker trennt nach 1,5 x so viel Stille; der Agent pingt jeden Durchlauf
$refreshSec   = 300    # Stand auch ohne Aenderung regelmaessig senden
$expireSec    = 900    # HA setzt die Sensoren auf "nicht verfuegbar", wenn der Agent so lange schweigt
# Steam-Ordner fuer downloading\ gilt als aktiv, wenn dort in dieser Zeit geschrieben wurde
$downloadActiveSec = 180
# Nur echte "gerade aktiv"-Bits: 256 Update Running, 512 Paused, 1024 Started,
# 32768 Downloading, 65536 Staging, 131072 Committing (wie install.ps1)
$steamBusyBits = 231168

. (Join-Path $env:LOCALAPPDATA 'SteamBibliothekReport\mqtt_publish.ps1')
# MQTT-Adresse aus steam-engine.local.psd1 (Schritt 11d1)
$seCfg    = Get-SteamEngineConfig
$mqttHost = $seCfg.MqttHost
$mqttPort = $seCfg.MqttPort

function Write-Log($message) {
    "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  $message" | Add-Content -Path $logFile
    $item = Get-Item $logFile -ErrorAction SilentlyContinue
    if ($item -and $item.Length -gt 1MB) { Move-Item $logFile ($logFile + '.old') -Force }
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

# --- Telemetrie (Schritt 11a1, ersetzt die HASS.Agent-Sensoren idle_time und netzwerkdurchsatz) ---
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class SteamAgentInput {
    [StructLayout(LayoutKind.Sequential)]
    struct LASTINPUTINFO { public uint cbSize; public uint dwTime; }
    [DllImport("user32.dll")] static extern bool GetLastInputInfo(ref LASTINPUTINFO plii);
    // Millisekunden seit der letzten Tastatur-/Mauseingabe in dieser Sitzung
    public static uint IdleMilliseconds() {
        LASTINPUTINFO l = new LASTINPUTINFO();
        l.cbSize = (uint)Marshal.SizeOf(l);
        if (!GetLastInputInfo(ref l)) { return 0; }
        return unchecked((uint)Environment.TickCount - l.dwTime);
    }
}
'@

$script:netLast = $null

function Get-Telemetrie {
    $idleMs = [SteamAgentInput]::IdleMilliseconds()
    $zuletzt = (Get-Date).ToUniversalTime().AddMilliseconds(-[double]$idleMs)
    # Rechenrauschen glaetten: kleiner 3 s Unterschied = dieselbe Eingabe, sonst neuer Zustand in HA
    if ($script:lastZuletzt -and [math]::Abs(($zuletzt - $script:lastZuletzt).TotalSeconds) -lt 3) { $zuletzt = $script:lastZuletzt }
    $script:lastZuletzt = $zuletzt
    # Durchsatz am Adapter mit Standardroute (HASS.Agent mass fest 'Ethernet', der PC haengt aber am WLAN)
    $rate = $null
    try {
        $route = Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction Stop | Sort-Object { $_.RouteMetric + $_.InterfaceMetric } | Select-Object -First 1
        $st = Get-NetAdapterStatistics -Name $route.InterfaceAlias -ErrorAction Stop
        if ($st) {
            $bytes = [int64]$st.ReceivedBytes + [int64]$st.SentBytes
            $now = Get-Date
            if ($script:netLast -and $script:netLast.Name -eq $st.Name) {
                $dt = ($now - $script:netLast.Zeit).TotalSeconds
                if ($dt -gt 0.5) { $rate = [math]::Max(0, [math]::Round(($bytes - $script:netLast.Bytes) / $dt)) }
            }
            $script:netLast = @{ Bytes = $bytes; Zeit = $now; Name = $st.Name }
        }
    } catch { }
    return [ordered]@{
        zuletzt_aktiv = $zuletzt.ToString('yyyy-MM-ddTHH:mm:ss+00:00')
        netz_bytes_s  = $rate
        netz_adapter  = if ($script:netLast) { $script:netLast.Name } else { $null }
    }
}

function Get-Erweiterungen {
    $leer = @{ Befehle = @{}; Belegt = @{} }
    if (-not (Test-Path $erweiterungenFile)) { return $leer }
    try {
        $e = Import-PowerShellDataFile $erweiterungenFile
        if (-not $e.Befehle) { $e.Befehle = @{} }
        if (-not $e.Belegt) { $e.Belegt = @{} }
        return $e
    } catch {
        Write-Log "Warnung: $erweiterungenFile nicht lesbar: $($_.Exception.Message)"
        return $leer
    }
}

$script:belegtZuletzt = @{}

function Get-Belegt {
    # Je Belegt-Eintrag ON, solange einer der Prozesse laeuft, und noch NachlaufSek danach
    $r = [ordered]@{}
    foreach ($name in ($script:erweiterungen.Belegt.Keys | Sort-Object)) {
        $cfg = $script:erweiterungen.Belegt[$name]
        $nachlauf = if ($cfg.NachlaufSek) { [int]$cfg.NachlaufSek } else { 0 }
        if (Get-Process -Name @($cfg.Prozesse) -ErrorAction SilentlyContinue) { $script:belegtZuletzt[$name] = Get-Date }
        $an = $script:belegtZuletzt.ContainsKey($name) -and ((Get-Date) - $script:belegtZuletzt[$name]).TotalSeconds -lt [math]::Max($nachlauf, 1)
        $r[$name.ToLower()] = if ($an) { 'ON' } else { 'OFF' }
    }
    return $r
}

function Get-SteamState {
    $steamRoot = Get-SteamRoot
    $reg = Get-ItemProperty 'HKCU:\Software\Valve\Steam' -ErrorAction SilentlyContinue
    $runningAppId = if ($reg -and $reg.RunningAppID) { [int]$reg.RunningAppID } else { 0 }

    $laedtApps = New-Object System.Collections.ArrayList
    $manifestIds = New-Object System.Collections.ArrayList
    $bibliotheken = New-Object System.Collections.ArrayList
    $now = Get-Date
    $script:librariesOk = $true
    foreach ($lib in (Get-LibraryPaths $steamRoot)) {
        $apps = Join-Path $lib 'steamapps'
        if (-not (Test-Path $apps)) { $script:librariesOk = $false }
        # Freier Platz je Bibliothek (Schritt 8a), ganze GB, damit ein Download nicht jeden Durchlauf meldet
        try {
            $drive = [System.IO.DriveInfo]::new([System.IO.Path]::GetPathRoot($lib))
            [void]$bibliotheken.Add([ordered]@{
                pfad      = $lib
                laufwerk  = $drive.Name.TrimEnd('\')
                frei_gb   = [int][math]::Floor($drive.AvailableFreeSpace / 1GB)
                gesamt_gb = [int][math]::Round($drive.TotalSize / 1GB)
            })
        } catch { }
        foreach ($acf in (Get-ChildItem -Path $apps -Filter 'appmanifest_*.acf' -ErrorAction SilentlyContinue)) {
            $c = Get-Content $acf.FullName -Raw -ErrorAction SilentlyContinue
            if (-not $c) { continue }
            $flags = if ($c -match '"StateFlags"\s+"(\d+)"') { [int64]$matches[1] } else { 0 }
            $appId = if ($c -match '"appid"\s+"(\d+)"') { $matches[1] } else { $acf.BaseName -replace 'appmanifest_', '' }
            [void]$manifestIds.Add($appId)
            if (($flags -band $steamBusyBits) -ne 0 -and -not $laedtApps.Contains($appId)) { [void]$laedtApps.Add($appId) }
        }
        # Zusaetzlich: schreibt Steam gerade in downloading\<appid>? (Fortschritt im Manifest taugt nicht)
        $dl = Join-Path $apps 'downloading'
        foreach ($dir in (Get-ChildItem -Path $dl -Directory -ErrorAction SilentlyContinue)) {
            if ($dir.Name -notmatch '^\d+$') { continue }
            $recent = Get-ChildItem -Path $dir.FullName -Recurse -File -ErrorAction SilentlyContinue |
                Where-Object { ($now - $_.LastWriteTime).TotalSeconds -lt $downloadActiveSec } | Select-Object -First 1
            if ($recent -and -not $laedtApps.Contains($dir.Name)) { [void]$laedtApps.Add($dir.Name) }
        }
    }

    # Fuer die Erkennung von Deinstallationen in der Hauptschleife (nicht Teil der MQTT-Meldung)
    $script:manifestIds = @($manifestIds | Sort-Object -Unique)

    $laeuft = [bool](Get-Process steam -ErrorAction SilentlyContinue)
    return [ordered]@{
        steam_laeuft = if ($laeuft) { 'ON' } else { 'OFF' }
        steam_laedt  = if ($laedtApps.Count -gt 0) { 'ON' } else { 'OFF' }
        laedt_appids = @($laedtApps.ToArray())
        spiel_laeuft = if ($runningAppId -ne 0) { 'ON' } else { 'OFF' }
        spiel_appid  = $runningAppId
        # Groesster freie Platz ueber alle Bibliotheken, Einzelwerte in bibliotheken
        frei_gb      = if ($bibliotheken.Count -gt 0) { ($bibliotheken | ForEach-Object { $_.frei_gb } | Measure-Object -Maximum).Maximum } else { $null }
        bibliotheken = @($bibliotheken.ToArray())
        belegt       = Get-Belegt
    }
}

# --- Dauerhafte MQTT-Verbindung (Senden und Befehle empfangen) ---
# Hilfsfunktionen aus mqtt_publish.ps1. Zugangsdaten nie loggen oder in Fehlermeldungen packen.
$script:mqtt = $null
$script:mqttStream = $null
$script:lastRx = Get-Date

function Write-MqttPacket([byte]$header, [byte[]]$body) {
    $p = [System.Collections.Generic.List[byte]]::new()
    $p.Add($header)
    $p.AddRange((Get-MqttRemainingLengthBytes $body.Length))
    $p.AddRange($body)
    $b = $p.ToArray()
    $script:mqttStream.Write($b, 0, $b.Length)
}

function Read-MqttPacket {
    $h = (Read-MqttExactBytes $script:mqttStream 1)[0]
    $len = 0; $mult = 1
    do {
        $d = (Read-MqttExactBytes $script:mqttStream 1)[0]
        $len += ($d -band 0x7F) * $mult
        $mult *= 128
    } while (($d -band 0x80) -ne 0)
    $body = if ($len -gt 0) { Read-MqttExactBytes $script:mqttStream $len } else { [byte[]]@() }
    $script:lastRx = Get-Date
    return @{ Type = ($h -band 0xF0); Flags = ($h -band 0x0F); Body = $body }
}

function Close-Mqtt {
    if ($script:mqtt) { try { $script:mqtt.Close() } catch { } }
    $script:mqtt = $null
    $script:mqttStream = $null
}

function Connect-Mqtt {
    Close-Mqtt
    $client = [System.Net.Sockets.TcpClient]::new()
    if (-not $client.ConnectAsync($mqttHost, $mqttPort).Wait(10000)) {
        $client.Close()
        throw "Zeitueberschreitung beim Verbindungsaufbau zu ${mqttHost}:${mqttPort}."
    }
    $script:mqtt = $client
    $script:mqttStream = $client.GetStream()
    $script:mqttStream.ReadTimeout = 10000
    $script:mqttStream.WriteTimeout = 10000

    # CONNECT: Clean Session, Last Will 'offline' (retained, QoS 1), Benutzer + Passwort
    $body = [System.Collections.Generic.List[byte]]::new()
    $body.AddRange((Get-MqttStringBytes 'MQTT'))
    $body.Add(4)
    $body.Add([byte](0x02 -bor 0x04 -bor 0x08 -bor 0x20 -bor 0x80 -bor 0x40))
    $body.Add([byte](($keepAliveSec -shr 8) -band 0xFF))
    $body.Add([byte]($keepAliveSec -band 0xFF))
    $body.AddRange((Get-MqttStringBytes $mqttClientId))
    $body.AddRange((Get-MqttStringBytes $statusTopic))
    $body.AddRange((Get-MqttStringBytes 'offline'))
    $body.AddRange((Get-MqttStringBytes $creds.Username))
    $body.AddRange((Get-MqttStringBytes $creds.Password))
    Write-MqttPacket 0x10 $body.ToArray()
    $ack = Read-MqttPacket
    if ($ack.Type -ne 0x20 -or $ack.Body.Length -ne 2) { throw 'Unerwartete CONNACK-Antwort vom Broker.' }
    if ($ack.Body[1] -ne 0) { throw "MQTT-Verbindung vom Broker abgelehnt, Return Code $($ack.Body[1])." }

    # SUBSCRIBE auf das Befehls-Topic (QoS 1), SUBACK kommt in Wait-Befehle an
    $sub = [System.Collections.Generic.List[byte]]::new()
    $sub.Add(0); $sub.Add(1)
    $sub.AddRange((Get-MqttStringBytes $befehlTopic))
    $sub.Add(1)
    Write-MqttPacket 0x82 $sub.ToArray()

    Send-MqttText $statusTopic 'online' $true
}

function Send-MqttText($topic, [string]$text, [bool]$retain) {
    # QoS 0: die Verbindung selbst wird ueber PINGREQ/PINGRESP ueberwacht
    $body = [System.Collections.Generic.List[byte]]::new()
    $body.AddRange((Get-MqttStringBytes $topic))
    $body.AddRange([System.Text.Encoding]::UTF8.GetBytes($text))
    $header = 0x30
    if ($retain) { $header = $header -bor 0x01 }
    Write-MqttPacket ([byte]$header) $body.ToArray()
}

function Send-Mqtt($topic, $obj, [bool]$retain) {
    Send-MqttText $topic ($obj | ConvertTo-Json -Compress -Depth 6) $retain
}

function Invoke-Befehl([string]$befehl) {
    if ($befehl -match '^ausfuehren:([a-z0-9_]+)(?::([a-z0-9_.,=;-]+))?$') {
        # Nur Befehle aus erweiterungen.psd1 (Whitelist), nie beliebige Pfade aus MQTT. Optionales
        # Argument (Schritt 11c2, nur einfache Zeichen) geht als -Auftrag an das Skript.
        $name = $matches[1]
        $argument = $matches[2]
        $key = @($script:erweiterungen.Befehle.Keys | Where-Object { $_.ToLower() -eq $name }) | Select-Object -First 1
        if (-not $key) { Write-Log "Befehl ausfuehren:$name ist nicht in erweiterungen.psd1 eingetragen, ignoriert."; return }
        $skript = $script:erweiterungen.Befehle[$key]
        $zusatz = if ($argument) { ' -Auftrag "' + $argument + '"' } else { '' }
        Write-Log "Befehl ausfuehren:$name -> $skript$zusatz"
        Start-Process powershell.exe -WindowStyle Hidden `
            -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -File "' + $skript + '"' + $zusatz) | Out-Null
        return
    }
    if ($befehl -match '^auftrag:([0-9,]+)$') {
        # Schritt 11c1: App-IDs kommen mit dem Befehl, install.ps1 braucht kein HA-Token mehr.
        # Doppelstarts verhindert install.ps1 selbst (install.lock)
        $ids = $matches[1].Trim(',')
        Write-Log "Befehl auftrag: install.ps1 fuer $ids gestartet."
        Start-Process powershell.exe -WindowStyle Hidden `
            -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -File "' + $installScript + '" -AuftragIds ' + $ids) | Out-Null
        return
    }
    if ($befehl -match '^deinstallieren:(\d+)$') {
        # Pruefungen (laufendes Spiel, laufender Auftrag) macht uninstall.ps1 selbst
        $appId = $matches[1]
        Write-Log "Befehl deinstallieren: uninstall.ps1 fuer appid=$appId gestartet."
        Start-Process powershell.exe -WindowStyle Hidden `
            -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -File "' + $uninstallScript + '" -AppId ' + $appId) | Out-Null
        return
    }
    switch ($befehl) {
        'auftrag' {
            # Altes Format ohne App-IDs (vor Schritt 11c1); HA sendet jetzt auftrag:<ids>
            Write-Log 'Befehl auftrag ohne App-IDs ignoriert (erwartet auftrag:<appid>,...).'
        }
        'bibliothek' {
            if ($script:reportProc -and -not $script:reportProc.HasExited) {
                Write-Log 'Befehl bibliothek: Report laeuft schon.'
            } else {
                Write-Log 'Befehl bibliothek: report.ps1 gestartet.'
                $script:reportProc = Start-Process powershell.exe -WindowStyle Hidden -PassThru `
                    -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -File "' + $reportScript + '"')
            }
        }
        # PC-Befehle (Schritt 11a2, ersetzen die HASS.Agent-Befehle pc_shutdown/pc_restart/pc_lock).
        # Die Abschalt-Sperre (Steam laedt, Erweiterung belegt) prueft HA vorher in switch.buro_pc.
        'herunterfahren' {
            Write-Log 'Befehl herunterfahren: shutdown /s.'
            Start-Process shutdown.exe -ArgumentList '/s /t 10 /c "Steam Engine: PC wird heruntergefahren"' -WindowStyle Hidden
        }
        'neustarten' {
            Write-Log 'Befehl neustarten: shutdown /r.'
            Start-Process shutdown.exe -ArgumentList '/r /t 10 /c "Steam Engine: PC wird neu gestartet"' -WindowStyle Hidden
        }
        'sperren' {
            Write-Log 'Befehl sperren.'
            Start-Process rundll32.exe -ArgumentList 'user32.dll,LockWorkStation'
        }
        'ping' {
            # Nur zum Testen des Befehlswegs, tut nichts
            Write-Log 'Befehl ping empfangen.'
        }
        default {
            $kurz = if ($befehl.Length -gt 40) { $befehl.Substring(0, 40) } else { $befehl }
            Write-Log "Unbekannter Befehl ignoriert: '$kurz'"
        }
    }
}

function Wait-Befehle([int]$seconds) {
    # Ersetzt das Start-Sleep der Hauptschleife: wartet auf Befehle, haelt die Verbindung am Leben
    Write-MqttPacket 0xC0 ([byte[]]@())   # PINGREQ
    $deadline = (Get-Date).AddSeconds($seconds)
    while ((Get-Date) -lt $deadline) {
        if (-not $script:mqtt.Client.Poll(1000000, [System.Net.Sockets.SelectMode]::SelectRead)) { continue }
        if ($script:mqtt.Available -eq 0) { throw 'MQTT-Verbindung vom Broker getrennt.' }
        $pkt = Read-MqttPacket
        if ($pkt.Type -ne 0x30) { continue }   # SUBACK, PINGRESP, ... nur als Lebenszeichen
        $b = $pkt.Body
        $tlen = ([int]$b[0] -shl 8) -bor [int]$b[1]
        $topic = [System.Text.Encoding]::UTF8.GetString($b, 2, $tlen)
        $pos = 2 + $tlen
        $qos = ($pkt.Flags -shr 1) -band 3
        if ($qos -gt 0) {
            Write-MqttPacket 0x40 ([byte[]]@($b[$pos], $b[$pos + 1]))   # PUBACK
            $pos += 2
        }
        if ($topic -ne $befehlTopic) { continue }
        if (($pkt.Flags -band 0x01) -ne 0) {
            Write-Log 'Retained Befehl ignoriert (nur frische Befehle zaehlen).'
            continue
        }
        Invoke-Befehl ([System.Text.Encoding]::UTF8.GetString($b, $pos, $b.Length - $pos).Trim().ToLower())
    }
    if (((Get-Date) - $script:lastRx).TotalSeconds -gt ($seconds * 3)) {
        throw 'Keine Antwort vom MQTT-Broker.'
    }
}

function Send-Discovery {
    $device = [ordered]@{ identifiers = @('steam_pc'); name = 'Steam PC'; manufacturer = 'Eigenbau' }
    $sensors = @(
        @{ key = 'steam_laedt';  name = 'Steam laedt (Agent)';  icon = 'mdi:download';      cls = 'running'; attrs = '{{ {"appids": value_json.laedt_appids} | tojson }}' },
        @{ key = 'steam_laeuft'; name = 'Steam laeuft (Agent)'; icon = 'mdi:steam';         cls = 'running'; attrs = $null },
        @{ key = 'spiel_laeuft'; name = 'Spiel laeuft (Agent)'; icon = 'mdi:gamepad-variant'; cls = 'running'; attrs = '{{ {"appid": value_json.spiel_appid} | tojson }}' }
    )
    foreach ($s in $sensors) {
        $cfg = [ordered]@{
            name           = $s.name
            unique_id      = 'steam_agent_' + $s.key
            object_id      = 'steam_agent_' + $s.key
            state_topic    = $stateTopic
            value_template = '{{ value_json.' + $s.key + ' }}'
            payload_on     = 'ON'
            payload_off    = 'OFF'
            device_class   = $s.cls
            icon           = $s.icon
            expire_after   = $expireSec
            device         = $device
        }
        if ($s.attrs) {
            $cfg['json_attributes_topic'] = $stateTopic
            $cfg['json_attributes_template'] = $s.attrs
        }
        Send-Mqtt ('homeassistant/binary_sensor/steam_agent_' + $s.key + '/config') $cfg $true
    }
    # Schritt 12a: die frueheren Kompatibilitaets-Sensoren (steam_busy/prozessaktiv im HASS.Agent-Format)
    # sind entfernt. Leere retained Discovery loescht sie in HA, auch bei aelteren Installationen.
    foreach ($k in @('steam_busy', 'prozessaktiv')) {
        Send-MqttText ('homeassistant/sensor/steam_agent_compat_' + $k + '/config') '' $true
    }
    # Freier Platz (Schritt 8a): Zustand = groesster Wert, Liste je Bibliothek als Attribut
    $cfg = [ordered]@{
        name                     = 'Steam Bibliothek frei'
        unique_id                = 'steam_agent_bibliothek_frei'
        object_id                = 'steam_agent_bibliothek_frei'
        state_topic              = $stateTopic
        value_template           = '{{ value_json.frei_gb }}'
        unit_of_measurement      = 'GB'
        device_class             = 'data_size'
        state_class              = 'measurement'
        icon                     = 'mdi:harddisk'
        json_attributes_topic    = $stateTopic
        json_attributes_template = '{{ {"bibliotheken": value_json.bibliotheken} | tojson }}'
        expire_after             = $expireSec
        device                   = $device
    }
    Send-Mqtt 'homeassistant/sensor/steam_agent_bibliothek_frei/config' $cfg $true
    # Telemetrie (Schritt 11a1): jeden Durchlauf gesendet, deshalb kurzes expire_after
    $cfg = [ordered]@{
        name           = 'Zuletzt aktiv'
        unique_id      = 'steam_agent_zuletzt_aktiv'
        object_id      = 'steam_agent_zuletzt_aktiv'
        state_topic    = $telemetrieTopic
        value_template = '{{ value_json.zuletzt_aktiv }}'
        device_class   = 'timestamp'
        icon           = 'mdi:clock-time-three-outline'
        expire_after   = $telemetrieExpireSec
        device         = $device
    }
    Send-Mqtt 'homeassistant/sensor/steam_agent_zuletzt_aktiv/config' $cfg $true
    $cfg = [ordered]@{
        name                     = 'Netzwerkdurchsatz'
        unique_id                = 'steam_agent_netzwerk'
        object_id                = 'steam_agent_netzwerk'
        state_topic              = $telemetrieTopic
        value_template           = '{{ value_json.netz_bytes_s if value_json.netz_bytes_s is not none else 0 }}'
        unit_of_measurement      = 'B/s'
        device_class             = 'data_rate'
        state_class              = 'measurement'
        icon                     = 'mdi:lan-connect'
        json_attributes_topic    = $telemetrieTopic
        json_attributes_template = '{{ {"adapter": value_json.netz_adapter} | tojson }}'
        expire_after             = $telemetrieExpireSec
        device                   = $device
    }
    Send-Mqtt 'homeassistant/sensor/steam_agent_netzwerk/config' $cfg $true
    # PC-Knoepfe (Schritt 11a2): verfuegbar, solange der Agent online ist
    foreach ($k in @(
            @{ key = 'herunterfahren'; name = 'PC herunterfahren'; icon = 'mdi:power' },
            @{ key = 'neustarten';     name = 'PC neu starten';    icon = 'mdi:restart' },
            @{ key = 'sperren';        name = 'PC sperren';        icon = 'mdi:lock' })) {
        $cfg = [ordered]@{
            name                  = $k.name
            unique_id             = 'steam_agent_' + $k.key
            object_id             = 'steam_agent_' + $k.key
            command_topic         = $befehlTopic
            payload_press         = $k.key
            availability_topic    = $statusTopic
            payload_available     = 'online'
            payload_not_available = 'offline'
            icon                  = $k.icon
            device                = $device
        }
        Send-Mqtt ('homeassistant/button/steam_agent_' + $k.key + '/config') $cfg $true
    }
    # Agent erreichbar: online beim Verbinden, offline per Last Will (PC aus, Agent abgestuerzt)
    $cfg = [ordered]@{
        name         = 'Agent online'
        unique_id    = 'steam_agent_online'
        object_id    = 'steam_agent_online'
        state_topic  = $statusTopic
        payload_on   = 'online'
        payload_off  = 'offline'
        device_class = 'connectivity'
        icon         = 'mdi:lan-connect'
        device       = $device
    }
    Send-Mqtt 'homeassistant/binary_sensor/steam_agent_online/config' $cfg $true
    # Erweiterungen (Schritt 11a3): Knopf je Befehl, Belegt-Sensor je Eintrag
    foreach ($name in $script:erweiterungen.Befehle.Keys) {
        $n = $name.ToLower()
        $cfg = [ordered]@{
            name                  = 'Befehl ' + $n
            unique_id             = 'steam_agent_cmd_' + $n
            object_id             = 'steam_agent_cmd_' + $n
            command_topic         = $befehlTopic
            payload_press         = 'ausfuehren:' + $n
            availability_topic    = $statusTopic
            payload_available     = 'online'
            payload_not_available = 'offline'
            icon                  = 'mdi:play-box-outline'
            device                = $device
        }
        Send-Mqtt ('homeassistant/button/steam_agent_cmd_' + $n + '/config') $cfg $true
    }
    foreach ($name in $script:erweiterungen.Belegt.Keys) {
        $n = $name.ToLower()
        $cfg = [ordered]@{
            name           = 'Belegt ' + $n
            unique_id      = 'steam_agent_busy_' + $n
            object_id      = 'steam_agent_busy_' + $n
            state_topic    = $stateTopic
            value_template = '{{ value_json.belegt.' + $n + ' | default("OFF") }}'
            payload_on     = 'ON'
            payload_off    = 'OFF'
            device_class   = 'running'
            icon           = 'mdi:progress-wrench'
            expire_after   = $expireSec
            device         = $device
        }
        Send-Mqtt ('homeassistant/binary_sensor/steam_agent_busy_' + $n + '/config') $cfg $true
    }
}

# Nur eine Instanz pro Benutzer
$mutex = New-Object System.Threading.Mutex($false, 'Local\SteamAgentHA')
if (-not $mutex.WaitOne(0)) { exit 0 }

try {
    $creds = Get-MqttCredentials $credFile
    if ([string]::IsNullOrWhiteSpace($creds.Username) -or [string]::IsNullOrWhiteSpace($creds.Password)) {
        Write-Log "Abbruch: MQTT-Zugangsdaten fehlen in $credFile."
        exit 1
    }
    Write-Log "Start (PID $PID)."
    $script:erweiterungen = Get-Erweiterungen
    Write-Log ("Erweiterungen: Befehle [{0}], Belegt [{1}]" -f (@($script:erweiterungen.Befehle.Keys) -join ', '), (@($script:erweiterungen.Belegt.Keys) -join ', '))
    $discoverySent = $false
    $lastJson = ''
    $lastSent = [datetime]::MinValue
    $knownIds = $null
    $script:reportProc = $null
    while ($true) {
        try {
            if (-not $script:mqtt) { Connect-Mqtt; $discoverySent = $false }
            if (-not $discoverySent) { Send-Discovery; $discoverySent = $true }
            $state = Get-SteamState
            # Deinstallation (Manifest weg): Bibliothek sofort neu melden, sonst erst bei der naechsten
            # Anmeldung. Neue Installationen/Updates meldet HA selbst nach Download-Ende.
            if (-not $script:librariesOk) {
                $script:manifestIds = $knownIds   # Bibliothek gerade nicht lesbar: nichts folgern
            } elseif ($null -ne $knownIds) {
                $weg = @($knownIds | Where-Object { $script:manifestIds -notcontains $_ })
                if ($weg.Count -gt 0) {
                    if ($script:reportProc -and -not $script:reportProc.HasExited) {
                        $script:manifestIds = $knownIds   # laeuft noch, im naechsten Durchlauf erneut
                    } else {
                        Write-Log "Manifest entfernt (appid $($weg -join ', ')), Bibliotheks-Report gestartet."
                        $script:reportProc = Start-Process powershell.exe -WindowStyle Hidden -PassThru `
                            -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -File "' + $reportScript + '"')
                    }
                }
            }
            $knownIds = $script:manifestIds
            $json = $state | ConvertTo-Json -Compress -Depth 6
            if ($json -ne $lastJson -or ((Get-Date) - $lastSent).TotalSeconds -ge $refreshSec) {
                Send-Mqtt $stateTopic $state $true
                if ($json -ne $lastJson) { Write-Log "Stand: $json" }
                $lastJson = $json
                $lastSent = Get-Date
            }
            # Telemetrie jeden Durchlauf (nicht retained, nicht geloggt); HA nutzt den Zeitpunkt
            # zugleich als Lebenszeichen des PCs (switch.buro_pc)
            Send-Mqtt $telemetrieTopic (Get-Telemetrie) $false
            Wait-Befehle $intervalSec
        } catch {
            # Broker kurz weg o. ae.: Verbindung neu aufbauen, Discovery und Stand neu senden
            Write-Log "Warnung: $($_.Exception.Message)"
            Close-Mqtt
            $lastJson = ''
            Start-Sleep -Seconds $intervalSec
        }
    }
} finally {
    if ($script:mqtt) {
        # Sauber beendet: offline selbst melden (bei DISCONNECT schickt der Broker den Last Will nicht)
        try { Send-MqttText $statusTopic 'offline' $true; Write-MqttPacket 0xE0 ([byte[]]@()) } catch { }
        Close-Mqtt
    }
    $mutex.ReleaseMutex()
}
