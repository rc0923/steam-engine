# Schritt 11c1: die App-IDs kommen vom Steam-Agenten (Befehl 'auftrag:<appid>,<appid>,...'),
# nicht mehr per REST aus input_text.steam_auftrag; kein HA-Token mehr noetig. Das Zuruecksetzen
# von input_text.steam_auftrag erledigt HA selbst, sobald der Status fertig meldet.
param([string]$AuftragIds = '')
$ErrorActionPreference = 'Stop'

$loginFile      = Join-Path $PSScriptRoot 'steam_login.txt'
$logFile        = Join-Path $PSScriptRoot 'install.log'
$lockFile       = Join-Path $PSScriptRoot 'install.lock'
$reportScript   = Join-Path $env:LOCALAPPDATA 'SteamBibliothekReport\report.ps1'
$speicherTestFile = Join-Path $PSScriptRoot 'speicher_test_frei_gb.txt'
# Puffer fuer die Platzpruefung: 10 % der Spielgroesse, mindestens 5 GB
$speicherPufferAnteil = 0.10
$speicherPufferMin    = 5GB

$mqttClientId       = ($env:COMPUTERNAME.ToLower() + '-steam-installation')
$mqttStatusTopic    = 'steam/installation'
$mqttDiscoveryTopic = 'homeassistant/sensor/steam_installation_status/config'
$mqttCredFile       = Join-Path $env:LOCALAPPDATA 'SteamBibliothekReport\mqtt_credentials.txt'
$mqttRetainedStates = @('fertig', 'fertig_mit_fehlern')

. (Join-Path $env:LOCALAPPDATA 'SteamBibliothekReport\mqtt_publish.ps1')
# Adressen und Pfade aus steam-engine.local.psd1 (Schritt 11d1, vorher fest eingetragen)
$seCfg              = Get-SteamEngineConfig
$mqttHost           = $seCfg.MqttHost
$mqttPort           = $seCfg.MqttPort
$steamCmdExe        = Join-Path $seCfg.SteamCmdDir 'steamcmd.exe'
$steamCmdConsoleLog = Join-Path $seCfg.SteamCmdDir 'logs\console_log.txt'
$steamClientConnLog = Join-Path $seCfg.SteamRoot 'logs\connection_log.txt'
$libraryRoot        = $seCfg.InstallLibrary
$commonDir          = Join-Path $libraryRoot 'steamapps\common'
$libraryManifestDir = Join-Path $libraryRoot 'steamapps'
$mqttCreds = Get-MqttCredentials $mqttCredFile
$mqttReady = -not ([string]::IsNullOrWhiteSpace($mqttCreds.Username) -or [string]::IsNullOrWhiteSpace($mqttCreds.Password))

function Write-Log($message) {
    "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  $message" | Add-Content -Path $logFile
}

if (-not $mqttReady) {
    Write-Log "Warnung: MQTT-Zugangsdaten fehlen/unvollstaendig in $mqttCredFile - Status-Meldungen werden uebersprungen."
}

function Send-Discovery {
    if (-not $mqttReady) { return }
    try {
        $discovery = [ordered]@{
            name                  = 'Steam Installation'
            object_id             = 'steam_installation_status'
            unique_id             = 'steam_installation_status'
            state_topic           = $mqttStatusTopic
            value_template        = '{{ value_json.status }}'
            json_attributes_topic = $mqttStatusTopic
            icon                  = 'mdi:tray-arrow-down'
            device                = [ordered]@{
                identifiers  = @('steam_pc')
                name         = 'Steam PC'
                manufacturer = 'Eigenbau'
            }
        }
        $bytes = [System.Text.Encoding]::UTF8.GetBytes(($discovery | ConvertTo-Json -Depth 4))
        Publish-MqttRetained -BrokerHost $mqttHost -Port $mqttPort -ClientId $mqttClientId `
            -Username $mqttCreds.Username -Password $mqttCreds.Password -Topic $mqttDiscoveryTopic -PayloadBytes $bytes -Qos 1 -Retain $true
    } catch {
        # Nur die Fehlermeldung selbst loggen, nie CONNECT-Payload oder Zugangsdaten.
        Write-Log "Warnung: MQTT-Discovery fehlgeschlagen: $($_.Exception.Message)"
    }
}

function Send-Status($state, $attrs) {
    if (-not $mqttReady) { return }
    try {
        $body = [ordered]@{ status = [string]$state }
        if ($attrs) {
            foreach ($key in $attrs.Keys) { $body[$key] = $attrs[$key] }
        }
        $bodyBytes = [System.Text.Encoding]::UTF8.GetBytes(($body | ConvertTo-Json -Compress -Depth 5))
        $retain = $mqttRetainedStates -contains $state
        Publish-MqttRetained -BrokerHost $mqttHost -Port $mqttPort -ClientId $mqttClientId `
            -Username $mqttCreds.Username -Password $mqttCreds.Password -Topic $mqttStatusTopic -PayloadBytes $bodyBytes -Qos 1 -Retain $retain
    } catch {
        # Nur die Fehlermeldung selbst loggen, nie CONNECT-Payload oder Zugangsdaten.
        Write-Log "Warnung: MQTT-Status-Update fehlgeschlagen: $($_.Exception.Message)"
    }
}

function Get-DownloadPercent($realManifestPath, $nestedManifestPath) {
    # Waehrend eines steamcmd-Laufs schreibt steamcmd NUR sein verschachteltes Manifest
    # (<gameDir>\steamapps\...). Das echte Bibliotheks-Manifest bleibt bei Updates auf dem
    # alten, fertigen Stand stehen - wurde es bevorzugt, fror der Fortschritt ein und
    # automation.steam_download_haengt meldete faelschlich "haengt seit X Minuten".
    # GUI-Client-Downloads werden vorher per StateFlags uebersprungen, daher hier nested zuerst.
    $manifestPath = if (Test-Path $nestedManifestPath) { $nestedManifestPath } else { $realManifestPath }
    if (-not (Test-Path $manifestPath)) { return 0 }
    $c = Get-Content $manifestPath -Raw -ErrorAction SilentlyContinue
    if (-not $c) { return 0 }
    $toDl = if ($c -match '"BytesToDownload"\s+"(\d+)"') { [int64]$matches[1] } else { 0 }
    $dl   = if ($c -match '"BytesDownloaded"\s+"(\d+)"') { [int64]$matches[1] } else { 0 }
    $toSt = if ($c -match '"BytesToStage"\s+"(\d+)"') { [int64]$matches[1] } else { 0 }
    $st   = if ($c -match '"BytesStaged"\s+"(\d+)"') { [int64]$matches[1] } else { 0 }
    if ($toDl -gt 0) { return [math]::Round(($dl / $toDl) * 100, 1) }
    if ($toSt -gt 0) { return [math]::Round(($st / $toSt) * 100, 1) }
    return 0
}

function Get-SteamCmdProgress($since) {
    # steamcmd schreibt BytesDownloaded ins Manifest nur am Anfang (bei BF6 4 h lang 0 %).
    # Live ist dagegen das eigene Konsolenlog: alle ~2 s eine Zeile
    # "[2026-10-15 12:05:43]  Update state (0x61) downloading, progress: 13.91 (9437184 / 67863136)".
    # Die umgeleitete Standardausgabe taugt nicht, sie ist gepuffert.
    # Liefert die letzte Zeile ab $since (Ortszeit) oder $null.
    if (-not (Test-Path $steamCmdConsoleLog)) { return $null }
    try {
        $fs = [System.IO.File]::Open($steamCmdConsoleLog, 'Open', 'Read', 'ReadWrite')
        try {
            $n = [int][Math]::Min(16384, $fs.Length)
            [void]$fs.Seek(-$n, 'End')
            $buf = New-Object byte[] $n
            [void]$fs.Read($buf, 0, $n)
        } finally { $fs.Close() }
    } catch { return $null }
    $lines = [System.Text.Encoding]::UTF8.GetString($buf) -split "`n"
    $inv = [System.Globalization.CultureInfo]::InvariantCulture
    for ($k = $lines.Count - 1; $k -ge 0; $k--) {
        if ($lines[$k] -match '^\[(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d)\]\s+Update state \(0x[0-9a-fA-F]+\) ([^,]+), progress: [\d.]+ \((\d+) / (\d+)\)') {
            $ts = [datetime]::ParseExact($matches[1], 'yyyy-MM-dd HH:mm:ss', $inv)
            if ($ts -lt $since) { return $null }
            $state = $matches[2].Trim()
            # vor dem switch sichern, switch -Regex ueberschreibt $matches
            $done = [int64]$matches[3]
            $total = [int64]$matches[4]
            $phase = switch -Regex ($state) {
                'download'            { 'laden'; break }
                'verif|validat'       { 'pruefen'; break }
                'commit'              { 'uebernehmen'; break }
                'reconfig|prealloc'   { 'vorbereiten'; break }
                default               { $state }
            }
            return [pscustomobject]@{ Zeit = $ts; Phase = $phase; Done = $done; Total = $total }
        }
    }
    return $null
}

function Test-SteamSessionReplaced($since) {
    # steamcmd meldet sich mit demselben Konto an. Manchmal (nicht immer) wirft Steam dabei den
    # Desktop-Client raus ("Session Replaced") und der verbindet sich nicht von selbst neu.
    if (-not (Test-Path $steamClientConnLog)) { return $false }
    try {
        $fs = [System.IO.File]::Open($steamClientConnLog, 'Open', 'Read', 'ReadWrite')
        try {
            $n = [int][Math]::Min(65536, $fs.Length)
            [void]$fs.Seek(-$n, 'End')
            $buf = New-Object byte[] $n
            [void]$fs.Read($buf, 0, $n)
        } finally { $fs.Close() }
    } catch { return $false }
    $inv = [System.Globalization.CultureInfo]::InvariantCulture
    foreach ($line in ([System.Text.Encoding]::UTF8.GetString($buf) -split "`n")) {
        if ($line -match "^\[(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d)\].*RecvMsgClientLoggedOff\('Session Replaced'\)") {
            if ([datetime]::ParseExact($matches[1], 'yyyy-MM-dd HH:mm:ss', $inv) -ge $since) { return $true }
        }
    }
    return $false
}

function Restart-SteamClient($grund) {
    # Startet den Desktop-Client neu. Noetig nach jeder steamcmd-Installation (sonst zeigt die
    # Oberflaeche weiter 'Installieren' statt 'Spielen') und nach 'Session Replaced' (sonst bleibt
    # er abgemeldet). Nie waehrend ein Spiel laeuft und nie mit Gewalt.
    if (-not (Get-Process steam -ErrorAction SilentlyContinue)) {
        Write-Log "Steam-Client laeuft nicht - kein Neustart noetig ($grund)."
        return
    }
    $reg = Get-ItemProperty 'HKCU:\Software\Valve\Steam' -ErrorAction SilentlyContinue
    if ($reg -and [int]$reg.RunningAppID -ne 0) {
        Write-Log "Steam-Client-Neustart noetig ($grund), es laeuft aber ein Spiel (appid=$($reg.RunningAppID)) - kein Neustart. Steam bitte von Hand neu starten."
        return
    }
    $exe = if ($reg -and $reg.SteamExe) { $reg.SteamExe -replace '/', '\' } else { 'C:\Program Files (x86)\Steam\steam.exe' }
    Write-Log "Starte Steam-Client neu ($grund)."
    Start-Process -FilePath $exe -ArgumentList '-shutdown'
    for ($w = 0; $w -lt 60 -and (Get-Process steam -ErrorAction SilentlyContinue); $w++) { Start-Sleep -Seconds 1 }
    if (Get-Process steam -ErrorAction SilentlyContinue) {
        Write-Log "Warnung: Steam-Client hat sich nach 60 s nicht beendet - kein Neustart."
        return
    }
    Start-Sleep -Seconds 3
    Start-Process -FilePath $exe -ArgumentList '-silent'
    Write-Log "Steam-Client neu gestartet."
}

function Get-AppStateFlags($manifestPath) {
    if (-not (Test-Path $manifestPath)) { return $null }
    $c = Get-Content $manifestPath -Raw -ErrorAction SilentlyContinue
    if (-not $c) { return $null }
    if ($c -match '"StateFlags"\s+"(\d+)"') { return [int]$matches[1] }
    return $null
}

function ConvertFrom-Vdf([string]$text) {
    # Minimaler VDF-Leser (Schluessel/Wert in Anfuehrungszeichen, Bloecke in {}), liefert Hashtables
    $root = @{}
    $stack = New-Object System.Collections.Stack
    $cur = $root
    $key = $null
    foreach ($m in [regex]::Matches($text, '"((?:[^"\\]|\\.)*)"|\{|\}')) {
        if ($m.Value -eq '{') {
            $neu = @{}
            if ($null -ne $key) { $cur[$key] = $neu }
            $stack.Push($cur); $cur = $neu; $key = $null
        } elseif ($m.Value -eq '}') {
            if ($stack.Count -eq 0) { break }
            $cur = $stack.Pop(); $key = $null
        } elseif ($null -eq $key) {
            $key = $m.Groups[1].Value
        } else {
            $cur[$key] = $m.Groups[1].Value; $key = $null
        }
    }
    return $root
}

function Get-DepotSize($app, $installedDepots, [bool]$mitDlc) {
    # Groesse der Installation (Schritt 8b): Summe manifests.public.size.
    # Installierte Depots (aus dem Manifest) zaehlen immer, so passen Sprache und DLC bei Updates.
    # Sonst nur Windows-Depots ohne fremde Sprache, DLC-Depots nur mit $mitDlc
    # (anonym ist der DLC-Besitz nicht sichtbar). $null = unbekannt.
    if (-not $app -or -not ($app['depots'] -is [hashtable])) { return $null }
    [int64]$sum = 0
    $found = $false
    foreach ($id in $app['depots'].Keys) {
        if ($id -notmatch '^\d+$') { continue }
        $d = $app['depots'][$id]
        if (-not ($d -is [hashtable])) { continue }
        if ($installedDepots -notcontains $id) {
            if ($d.ContainsKey('dlcappid') -and -not $mitDlc) { continue }
            $cfg = $d['config']
            if ($cfg -is [hashtable]) {
                if ($cfg['oslist'] -and ($cfg['oslist'] -split ',') -notcontains 'windows') { continue }
                if ($cfg['language'] -and $cfg['language'] -ne 'english') { continue }
                if ($cfg['lowviolence'] -eq '1') { continue }
            }
        }
        $pub = if ($d['manifests'] -is [hashtable]) { $d['manifests']['public'] } else { $null }
        if ($pub -is [hashtable] -and $pub['size'] -match '^\d+$') {
            $sum += [int64]$pub['size']
            $found = $true
        }
    }
    if ($found) { return $sum }
    return $null
}

function Get-InstalledDepots($manifestPath) {
    if (-not (Test-Path $manifestPath)) { return @() }
    try {
        $st = (ConvertFrom-Vdf (Get-Content $manifestPath -Raw))['AppState']
        if ($st -is [hashtable] -and $st['InstalledDepots'] -is [hashtable]) { return @($st['InstalledDepots'].Keys) }
    } catch { }
    return @()
}

function Get-AppInfo($appId, $steamUser) {
    # Erst anonym (meldet den Desktop-Client nicht ab), nur ohne Treffer mit dem eigenen Konto
    foreach ($login in @('anonymous', $steamUser)) {
        $tmpOut = Join-Path $PSScriptRoot ("appinfo_{0}.log" -f $appId)
        $argString = '+login ' + $login + ' +app_info_print ' + $appId + ' +quit'
        Start-Process -FilePath $steamCmdExe -ArgumentList $argString -NoNewWindow -Wait -RedirectStandardOutput $tmpOut -RedirectStandardError ($tmpOut + '.err') | Out-Null
        $c = Get-Content $tmpOut -Raw -ErrorAction SilentlyContinue
        Remove-Item $tmpOut, ($tmpOut + '.err') -Force -ErrorAction SilentlyContinue
        if ($c -and $c -match '"installdir"\s+"([^"]+)"') {
            $installDir = $matches[1]
            $app = $null
            $start = $c.IndexOf('"' + $appId + '"')
            if ($start -ge 0) {
                try { $app = (ConvertFrom-Vdf $c.Substring($start))[[string]$appId] } catch { }
            }
            return [pscustomobject]@{ InstallDir = $installDir; App = $app; Login = $(if ($login -eq 'anonymous') { 'anonym' } else { 'Konto' }) }
        }
    }
    return $null
}

function Get-FreeBytes {
    # Testschalter: speicher_test_frei_gb.txt neben dem Skript taeuscht so viel freien Platz vor
    if (Test-Path $speicherTestFile) {
        $t = (Get-Content $speicherTestFile -Raw -ErrorAction SilentlyContinue)
        if ($t -and $t.Trim() -match '^\d+$') { return [int64]$t.Trim() * 1GB }
    }
    return [System.IO.DriveInfo]::new([System.IO.Path]::GetPathRoot($libraryRoot)).AvailableFreeSpace
}

function Get-InstalledSize($manifestPath) {
    if (-not (Test-Path $manifestPath)) { return [int64]0 }
    $c = Get-Content $manifestPath -Raw -ErrorAction SilentlyContinue
    if ($c -match '"SizeOnDisk"\s+"(\d+)"') { return [int64]$matches[1] }
    return [int64]0
}

if (Test-Path $lockFile) {
    $lockPid = (Get-Content $lockFile -Raw -ErrorAction SilentlyContinue).Trim()
    $stillRunning = $false
    if ($lockPid -match '^\d+$') {
        $stillRunning = [bool](Get-Process -Id ([int]$lockPid) -ErrorAction SilentlyContinue)
    }
    if ($stillRunning) {
        Write-Log "Uebersprungen: es laeuft bereits eine Installation (PID $lockPid)."
        exit 0
    } else {
        Write-Log "Alte Sperrdatei ohne laufenden Prozess gefunden, wird entfernt."
        Remove-Item $lockFile -Force -ErrorAction SilentlyContinue
    }
}
$PID | Out-File -FilePath $lockFile -Encoding ascii -Force

try {
    Send-Discovery

    if (-not (Test-Path $steamCmdExe)) {
        Write-Log "Abbruch: steamcmd.exe nicht gefunden ($steamCmdExe)."
        Send-Status 'fehler' @{ grund = 'steamcmd.exe nicht gefunden' }
        exit 1
    }
    if (-not (Test-Path $loginFile)) {
        Write-Log "Abbruch: Login-Datei fehlt ($loginFile). Einmaliger interaktiver Login noch nicht durchgefuehrt."
        Send-Status 'fehler' @{ grund = 'kein SteamCMD-Login hinterlegt' }
        exit 1
    }
    $steamUser = (Get-Content $loginFile -Raw).Trim()
    if ([string]::IsNullOrWhiteSpace($steamUser)) {
        Write-Log "Abbruch: Login-Datei ist leer ($loginFile)."
        Send-Status 'fehler' @{ grund = 'Login-Datei leer' }
        exit 1
    }

    $appIds = @($AuftragIds -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ -match '^\d+$' })
    if ($appIds.Count -eq 0) {
        Write-Log "Kein Auftrag: keine App-IDs uebergeben ('$AuftragIds')."
        exit 0
    }

    $auftragStart = (Get-Date).AddSeconds(-5)
    Write-Log "Angenommen: $($appIds.Count) Auftrag/Auftraege ($($appIds -join ', '))."
    Send-Status 'gestartet' @{ auftraege = $appIds; anzahl = $appIds.Count }

    $anyFailed = $false
    # Ergebnis je appid fuer die Abschlussmeldung (HA-Push "fertig" nennt die Spiele).
    $resOk = New-Object System.Collections.ArrayList
    $resFehler = New-Object System.Collections.ArrayList
    $resUebersprungen = New-Object System.Collections.ArrayList
    $resKeinPlatz = New-Object System.Collections.ArrayList
    # Spiele ohne Manifest vor dem Lauf = Neuinstallation (fuer den Push-Text, statt aus dem Verlauf zu raten)
    $resNeu = New-Object System.Collections.ArrayList
    # Nur echte "gerade aktiv"-Bits: 256=Update Running, 512=Update Paused, 1024=Update
    # Started, 32768=Downloading, 65536=Staging, 131072=Committing. Die alte Maske 0x40E
    # (Bits 2/4/8/1024) enthielt Bit 4 ("Fully Installed") - das steht bei JEDEM normal
    # installierten Spiel, auch im Leerlauf (empirisch bestaetigt: alle 15 Spiele in dieser
    # Bibliothek zeigen StateFlags 4 oder 6 im Ruhezustand). Dadurch hat dieser Check bisher
    # JEDES bereits installierte Spiel faelschlich als "schon aktiv" uebersprungen - die
    # automatisierte Update-Pipeline hat nie ein Bestandsspiel wirklich aktualisiert.
    $steamBusyBits = 231168  # 256+512+1024+32768+65536+131072
    for ($i = 0; $i -lt $appIds.Count; $i++) {
        $appId = $appIds[$i]
        $position = $i + 1

        try {
            Write-Log "Ermittle Installationsordner und Groesse fuer appid=$appId ..."
            $appInfo = Get-AppInfo $appId $steamUser
            $installDir = if ($appInfo) { $appInfo.InstallDir } else { $null }
            if (-not $installDir) {
                $anyFailed = $true
                [void]$resFehler.Add([string]$appId)
                Write-Log "FEHLER: appid=$appId - konnte installdir nicht ermitteln (app_info_print leer/ohne Treffer)."
                Send-Status 'fehler' @{ appid = $appId; position = $position; anzahl = $appIds.Count; grund = 'installdir nicht ermittelbar' }
                continue
            }

            $realManifestPath = Join-Path $libraryManifestDir ("appmanifest_{0}.acf" -f $appId)
            $warInstalliert = Test-Path $realManifestPath
            $existingFlags = Get-AppStateFlags $realManifestPath
            if ($null -ne $existingFlags -and ($existingFlags -band $steamBusyBits) -ne 0) {
                [void]$resUebersprungen.Add([string]$appId)
                Write-Log "Uebersprungen: appid=$appId wird bereits vom Steam-Client bearbeitet (StateFlags=$existingFlags)."
                Send-Status 'uebersprungen' @{ appid = $appId; position = $position; anzahl = $appIds.Count; grund = 'Steam-Client bearbeitet dieses Spiel bereits' }
                continue
            }

            # Platzpruefung (Schritt 8b): fehlender Teil der Spielgroesse plus Puffer.
            # Neuinstallation ohne DLC (Mindestwert), nur sicherer Platzmangel blockiert.
            $depots = Get-InstalledDepots $realManifestPath
            $sizeBytes = $null
            try { $sizeBytes = Get-DepotSize $appInfo.App $depots $false } catch { }
            if ($depots.Count -eq 0 -and $null -ne $sizeBytes) {
                $maxBytes = $null
                try { $maxBytes = Get-DepotSize $appInfo.App $depots $true } catch { }
                if ($maxBytes -gt $sizeBytes) { Write-Log ("Neuinstallation appid={0}: mit allen DLC waeren es {1:N1} GB." -f $appId, ($maxBytes / 1GB)) }
            }
            if ($null -eq $sizeBytes) {
                Write-Log "Warnung: appid=$appId - Groesse unbekannt (app_info_print $($appInfo.Login)), Installation ohne Platzpruefung."
            } else {
                $total = [int64]$sizeBytes
                $fehlt = [math]::Max([int64]0, $total - (Get-InstalledSize $realManifestPath))
                $puffer = [math]::Max([int64]$speicherPufferMin, [int64]($total * $speicherPufferAnteil))
                $brauchtBytes = $fehlt + $puffer
                $freiBytes = Get-FreeBytes
                $test = if (Test-Path $speicherTestFile) { ' (TESTWERT aus speicher_test_frei_gb.txt)' } else { '' }
                $laufwerk = [System.IO.Path]::GetPathRoot($libraryRoot).TrimEnd('\')
                $brauchtGb = [math]::Round($brauchtBytes / 1GB, 1)
                $freiGb = [math]::Round($freiBytes / 1GB, 1)
                Write-Log ("Platz appid={0}: Spiel {1:N1} GB, fehlt {2:N1} GB + Puffer {3:N1} GB = {4} GB, frei auf {5} {6} GB{7}." -f $appId, ($total / 1GB), ($fehlt / 1GB), ($puffer / 1GB), $brauchtGb, $laufwerk, $freiGb, $test)
                if ($freiBytes -lt $brauchtBytes) {
                    $anyFailed = $true
                    [void]$resKeinPlatz.Add([ordered]@{ appid = [string]$appId; benoetigt_gb = $brauchtGb; frei_gb = $freiGb; laufwerk = $laufwerk })
                    Write-Log "Uebersprungen: appid=$appId - zu wenig Speicher."
                    Send-Status 'uebersprungen' @{ appid = $appId; position = $position; anzahl = $appIds.Count; grund = 'zu wenig Speicher'; benoetigt_gb = $brauchtGb; frei_gb = $freiGb; laufwerk = $laufwerk }
                    continue
                }
            }

            $gameDir = Join-Path $commonDir $installDir
            $nestedManifestPath = Join-Path $gameDir ("steamapps\appmanifest_{0}.acf" -f $appId)

            Write-Log "Starte Installation appid=$appId (installdir='$installDir') nach $gameDir ($position von $($appIds.Count)) ..."
            # prozent = nur Download-Fortschritt und nie rueckwaerts, sonst springt er in der
            # Pruefphase am Ende wieder auf 0 und stoert die Meilenstein-Pushes.
            $maxPct = [double](Get-DownloadPercent $realManifestPath $nestedManifestPath)
            Send-Status 'laedt' @{ appid = $appId; position = $position; anzahl = $appIds.Count; prozent = $maxPct }

            $outFile = Join-Path $PSScriptRoot ("steamcmd_last_{0}.log" -f $appId)
            $errFile = Join-Path $PSScriptRoot ("steamcmd_last_{0}_stderr.log" -f $appId)
            $argString = '+force_install_dir "' + $gameDir + '" +login ' + $steamUser + ' +app_update ' + $appId + ' validate +quit'
            $jobStart = (Get-Date).AddSeconds(-1)
            $proc = Start-Process -FilePath $steamCmdExe -ArgumentList $argString -NoNewWindow -PassThru `
                -RedirectStandardOutput $outFile -RedirectStandardError $errFile

            while (-not $proc.HasExited) {
                Start-Sleep -Seconds 10
                $attrs = [ordered]@{ appid = $appId; position = $position; anzahl = $appIds.Count }
                $prog = Get-SteamCmdProgress $jobStart
                if ($prog) {
                    if ($prog.Phase -eq 'laden' -and $prog.Total -gt 0) {
                        # abrunden: 100 % meldet erst 'installiert', nicht schon die Pruefphase
                        $pct = [math]::Floor(($prog.Done / $prog.Total) * 1000) / 10
                        if ($pct -gt $maxPct) { $maxPct = $pct }
                        $attrs['geladen_gb'] = [math]::Round($prog.Done / 1GB, 2)
                        $attrs['gesamt_gb'] = [math]::Round($prog.Total / 1GB, 2)
                    }
                    $attrs['phase'] = $prog.Phase
                    $attrs['phase_prozent'] = if ($prog.Total -gt 0) { [math]::Round(($prog.Done / $prog.Total) * 100, 1) } else { 0 }
                    $attrs['stand'] = $prog.Zeit.ToString('s')
                } else {
                    $pct = [double](Get-DownloadPercent $realManifestPath $nestedManifestPath)
                    if ($pct -gt $maxPct) { $maxPct = $pct }
                }
                $attrs['prozent'] = $maxPct
                Send-Status 'laedt' $attrs
            }

            $output = Get-Content $outFile -Raw -ErrorAction SilentlyContinue
            $successPattern = [regex]::Escape("Success! App '$appId'")

            if ($output -match $successPattern -and (Test-Path $nestedManifestPath)) {
                Move-Item -Path $nestedManifestPath -Destination $realManifestPath -Force
                $nestedSteamapps = Join-Path $gameDir 'steamapps'
                Remove-Item $nestedSteamapps -Recurse -Force -ErrorAction SilentlyContinue
                [void]$resOk.Add([string]$appId)
                if (-not $warInstalliert) { [void]$resNeu.Add([string]$appId) }
                Write-Log "OK: appid=$appId installiert/aktualisiert, Manifest nach $realManifestPath verschoben."
                Send-Status 'installiert' @{ appid = $appId; position = $position; anzahl = $appIds.Count; prozent = 100 }
            } else {
                $anyFailed = $true
                [void]$resFehler.Add([string]$appId)
                $reason = if ($output -match 'FAILED.*') { $matches[0] } elseif ($output -match 'Login Failure.*') { $matches[0] } elseif ($output -match 'Error!.*') { $matches[0] } else { "kein Erfolgsvermerk im Output, siehe $outFile" }
                Write-Log "FEHLER: appid=$appId nicht sauber installiert - $reason"
                Send-Status 'fehler' @{ appid = $appId; position = $position; anzahl = $appIds.Count; grund = $reason }
            }
        } catch {
            $anyFailed = $true
            if (-not $resFehler.Contains([string]$appId)) { [void]$resFehler.Add([string]$appId) }
            Write-Log "FEHLER: appid=$appId - unerwartete Ausnahme: $($_.Exception.Message)"
            Send-Status 'fehler' @{ appid = $appId; position = $position; anzahl = $appIds.Count; grund = $_.Exception.Message }
        }

        if (Test-Path $reportScript) {
            try {
                & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $reportScript
                Write-Log "Bibliotheks-Report nach Paket appid=$appId aktualisiert."
            } catch {
                Write-Log "Warnung: Bibliotheks-Report-Update nach Paket appid=$appId fehlgeschlagen: $_"
            }
        }
    }

    try {
        $gruende = @()
        if ($resOk.Count -gt 0) { $gruende += 'neu installiert/aktualisiert: ' + ($resOk -join ', ') }
        if (Test-SteamSessionReplaced $auftragStart) { $gruende += 'von steamcmd abgemeldet (Session Replaced)' }
        if ($gruende.Count -gt 0) { Restart-SteamClient ($gruende -join '; ') }
    } catch {
        Write-Log "Warnung: Pruefung/Neustart des Steam-Clients fehlgeschlagen: $($_.Exception.Message)"
    }

    $ergebnis = @{ anzahl = $appIds.Count; ok = @($resOk.ToArray()); fehler = @($resFehler.ToArray()); uebersprungen = @($resUebersprungen.ToArray()); kein_platz = @($resKeinPlatz.ToArray()); neu = @($resNeu.ToArray()) }
    if ($anyFailed) {
        Send-Status 'fertig_mit_fehlern' $ergebnis
        exit 1
    } else {
        Send-Status 'fertig' $ergebnis
        exit 0
    }
} finally {
    Remove-Item $lockFile -Force -ErrorAction SilentlyContinue
}
