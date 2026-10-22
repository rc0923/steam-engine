$ErrorActionPreference = 'Stop'

$mqttTopic = 'steam/bibliothek'
$mqttClientId = ($env:COMPUTERNAME.ToLower() + '-steam-bibliothek')
$credFile = Join-Path $PSScriptRoot 'mqtt_credentials.txt'
$logFile = Join-Path $PSScriptRoot 'report.log'

function Write-Log($message) {
    "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  $message" | Add-Content -Path $logFile
}

. (Join-Path $PSScriptRoot 'mqtt_publish.ps1')
$seCfg = Get-SteamEngineConfig
$mqttHost = $seCfg.MqttHost
$mqttPort = $seCfg.MqttPort

$mqttCreds = Get-MqttCredentials $credFile
if ([string]::IsNullOrWhiteSpace($mqttCreds.Username) -or [string]::IsNullOrWhiteSpace($mqttCreds.Password)) {
    Write-Log "Abbruch: MQTT-Zugangsdaten fehlen/unvollstaendig in $credFile."
    exit 1
}

# Abgebrochenen Steam-Auftrag erkennen: Wurde der PC mitten in install.ps1 ausgeschaltet,
# bleiben install.lock und der (nicht-retained) HA-Status 'laedt' haengen - HA meldet dann
# beim naechsten Einschalten "Steam meldet sich nicht mehr" und blockiert die Abschaltautomatik
# (steam_laedt_wirklich) bis zu 6 h. Dieses Skript laeuft bei jeder Anmeldung und alle 30 min.
$installDir  = Join-Path $env:LOCALAPPDATA 'SteamAuftrag'
$installLock = Join-Path $installDir 'install.lock'
if (Test-Path $installLock) {
    try {
        function Test-InstallLaeuft {
            if (-not (Test-Path $installLock)) { return $true }  # Sperrdatei weg = install.ps1 normal beendet
            $lockPid = (Get-Content $installLock -Raw -ErrorAction SilentlyContinue)
            if ($lockPid) { $lockPid = $lockPid.Trim() }
            if ($lockPid -notmatch '^\d+$') { return $false }
            $p = Get-Process -Id ([int]$lockPid) -ErrorAction SilentlyContinue
            if (-not $p) { return $false }
            # Kommandozeile pruefen statt nur PID - nach einem Neustart kann die PID neu vergeben sein.
            # Ist sie nicht lesbar, reicht ein laufender PowerShell-Prozess mit dieser PID.
            $proc = Get-CimInstance Win32_Process -Filter ('ProcessId=' + $lockPid) -ErrorAction SilentlyContinue
            if ($proc -and $proc.CommandLine) { return [bool]($proc.CommandLine -match 'install\.ps1') }
            return ($p.ProcessName -eq 'powershell')
        }
        $stillRunning = Test-InstallLaeuft
        if (-not $stillRunning) {
            # Zweite Pruefung: Endet install.ps1 gerade normal, ist die Sperrdatei gleich weg.
            Start-Sleep -Seconds 15
            $stillRunning = Test-InstallLaeuft
            if ($stillRunning) {
                Write-Log 'Abbruch-Pruefung: install.ps1 schien beendet, war aber nur am Abschliessen (2. Pruefung ok) - kein Abbruch gemeldet.'
            }
        }
        if (-not $stillRunning) {
            $statusBody = [ordered]@{ status = 'abgebrochen'; grund = 'Auftrag wurde unterbrochen (PC aus oder Skript beendet). Auftrag erneut ausloesen.' }
            $statusBytes = [System.Text.Encoding]::UTF8.GetBytes(($statusBody | ConvertTo-Json -Compress))
            Publish-MqttRetained -BrokerHost $mqttHost -Port $mqttPort -ClientId ($env:COMPUTERNAME.ToLower() + '-steam-auftrag-check') `
                -Username $mqttCreds.Username -Password $mqttCreds.Password -Topic 'steam/installation' -PayloadBytes $statusBytes -Qos 1 -Retain $true
            Remove-Item $installLock -Force -ErrorAction SilentlyContinue
            "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  Abgebrochener Auftrag erkannt (Sperrdatei ohne laufendes install.ps1) - Status 'abgebrochen' gemeldet." | Add-Content -Path (Join-Path $installDir 'install.log')
            Write-Log "Abgebrochenen Steam-Auftrag erkannt und als 'abgebrochen' gemeldet."
        }
    } catch {
        Write-Log "Warnung: Pruefung auf abgebrochenen Steam-Auftrag fehlgeschlagen: $($_.Exception.Message)"
    }
}

# Apps, die zwar ein appmanifest besitzen, aber keine Spiele sind (nie in der Steam-Bibliotheks-UI gelistet).
$excludedAppIds = @('228980')  # Steamworks Common Redistributables

$steamRoot = $seCfg.SteamRoot
$libraryVdf = Join-Path $steamRoot 'steamapps\libraryfolders.vdf'

$libraryPaths = [System.Collections.Generic.List[string]]::new()
if (Test-Path $libraryVdf) {
    $vdfContent = Get-Content $libraryVdf -Raw -Encoding UTF8
    $pathMatches = [regex]::Matches($vdfContent, '"path"\s+"([^"]+)"')
    foreach ($pm in $pathMatches) {
        $libraryPaths.Add(($pm.Groups[1].Value -replace '\\\\', '\'))
    }
}
if (-not $libraryPaths.Contains($steamRoot)) {
    $libraryPaths.Add($steamRoot)
}

$games = @()
$lastUpdated = @{}

# Zuletzt gespielt (Schritt 8c, Vorschlag bei Platzmangel): steht zuverlaessig in localconfig.vdf
# des Steam-Kontos, im appmanifest oft nur 0. Mehrere Konten: der juengste Wert zaehlt.
$lastPlayed = @{}
foreach ($lc in (Get-ChildItem (Join-Path $steamRoot 'userdata\*\config\localconfig.vdf') -ErrorAction SilentlyContinue)) {
    try {
        $lcText = [System.IO.File]::ReadAllText($lc.FullName, [System.Text.Encoding]::UTF8)
        foreach ($m in [regex]::Matches($lcText, '"(\d+)"\s*\{[^{}]*?"LastPlayed"\s+"(\d+)"')) {
            $v = [int64]$m.Groups[2].Value
            if ($v -gt 0 -and (-not $lastPlayed.ContainsKey($m.Groups[1].Value) -or $lastPlayed[$m.Groups[1].Value] -lt $v)) {
                $lastPlayed[$m.Groups[1].Value] = $v
            }
        }
    } catch {
        Write-Log "Warnung: localconfig.vdf nicht lesbar ($($lc.FullName)): $($_.Exception.Message)"
    }
}
foreach ($libPath in $libraryPaths) {
    $appsDir = Join-Path $libPath 'steamapps'
    if (-not (Test-Path $appsDir)) { continue }
    $acfFiles = Get-ChildItem -Path $appsDir -Filter 'appmanifest_*.acf' -File -ErrorAction SilentlyContinue
    foreach ($acf in $acfFiles) {
        $c = Get-Content $acf.FullName -Raw -Encoding UTF8
        $appid = if ($c -match '"appid"\s+"(\d+)"') { $matches[1] } else { $null }
        if (-not $appid -or $excludedAppIds -contains $appid) { continue }
        $name = if ($c -match '"name"\s+"([^"]*)"') { $matches[1] } else { '' }
        $buildid = if ($c -match '"buildid"\s+"(\d+)"') { $matches[1] } else { '' }
        $sizeOnDisk = if ($c -match '"SizeOnDisk"\s+"(\d+)"') { [int64]$matches[1] } else { 0 }
        if ($c -match '"LastUpdated"\s+"(\d+)"' -and [int64]$matches[1] -gt 0) {
            $lastUpdated[[string]$appid] = [DateTimeOffset]::FromUnixTimeSeconds([int64]$matches[1]).LocalDateTime
        }
        $lp = if ($lastPlayed.ContainsKey([string]$appid)) { $lastPlayed[[string]$appid] } elseif ($c -match '"LastPlayed"\s+"(\d+)"') { [int64]$matches[1] } else { 0 }
        $games += [ordered]@{
            appid   = [string]$appid
            name    = $name
            buildid = [string]$buildid
            size_mb = [math]::Round($sizeOnDisk / 1MB)
            zuletzt_gespielt = if ($lp -gt 0) { [DateTimeOffset]::FromUnixTimeSeconds($lp).LocalDateTime.ToString('yyyy-MM-dd') } else { '' }
        }
    }
}

$games = @($games | Sort-Object { $_.name })

# --- Update-Verlauf ---
# Vergleicht die Build-IDs mit dem letzten Stand und protokolliert jede Aenderung in verlauf.jsonl
# (eine JSON-Zeile pro Ereignis). Die letzten Eintraege gehen retained an MQTT 'steam/verlauf'
# (HA: sensor.steam_verlauf). Quelle 'HA' = install.ps1 hat das Spiel innerhalb von 20 min
# erfolgreich installiert (OK-Zeile in install.log), sonst 'Steam' (Steam-Client selbst).
$verlaufTopic  = 'steam/verlauf'
$standFile     = Join-Path $PSScriptRoot 'verlauf_stand.json'
$verlaufFile   = Join-Path $PSScriptRoot 'verlauf.jsonl'
$verlaufAnzeige = 30
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)

function Get-HaOkZeiten {
    $map = @{}
    $installLogFile = Join-Path $installDir 'install.log'
    if (Test-Path $installLogFile) {
        foreach ($line in [System.IO.File]::ReadAllLines($installLogFile, [System.Text.Encoding]::UTF8)) {
            if ($line -match '^(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2})\s+OK: appid=(\d+) ') {
                $t = [datetime]::ParseExact($matches[1], 'yyyy-MM-dd HH:mm:ss', [System.Globalization.CultureInfo]::InvariantCulture)
                if (-not $map.ContainsKey($matches[2])) { $map[$matches[2]] = New-Object System.Collections.ArrayList }
                [void]$map[$matches[2]].Add($t)
            }
        }
    }
    return $map
}

function New-VerlaufEintrag($haOk, [datetime]$zeit, $appid, $name, $art, $alt, $neu) {
    $quelle = 'Steam'
    if ($art -ne 'entfernt' -and $haOk.ContainsKey($appid)) {
        foreach ($t in $haOk[$appid]) {
            if ([math]::Abs(($t - $zeit).TotalMinutes) -le 20) { $quelle = 'HA'; break }
        }
    }
    return [ordered]@{
        zeit   = $zeit.ToString('yyyy-MM-ddTHH:mm:sszzz')
        appid  = [string]$appid
        name   = $name
        art    = $art
        quelle = $quelle
        alt    = [string]$alt
        neu    = [string]$neu
    }
}

$verlaufNeu = $false
try {
    $haOk = Get-HaOkZeiten
    $jetzt = Get-Date
    $eintraege = New-Object System.Collections.ArrayList
    $stand = @{}
    $standDa = Test-Path $standFile
    $standZeit = $jetzt
    if ($standDa) {
        $standZeit = (Get-Item $standFile).LastWriteTime
        $raw = [System.IO.File]::ReadAllText($standFile, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
        foreach ($p in $raw.PSObject.Properties) { $stand[$p.Name] = $p.Value }
    }

    $aktuell = @{}
    foreach ($g in $games) { $aktuell[$g.appid] = $g }

    foreach ($g in $games) {
        if ([string]::IsNullOrEmpty($g.buildid) -or $g.buildid -eq '0') { continue }
        $zeit = $jetzt
        if ($lastUpdated.ContainsKey($g.appid)) { $zeit = $lastUpdated[$g.appid] }
        if (-not $standDa) {
            # Erstlauf: Verlauf aus LastUpdated der Manifeste rekonstruieren (alte Build-ID unbekannt).
            if ($lastUpdated.ContainsKey($g.appid)) {
                [void]$eintraege.Add((New-VerlaufEintrag $haOk $zeit $g.appid $g.name 'aktualisiert' '' $g.buildid))
            }
        } elseif (-not $stand.ContainsKey($g.appid)) {
            if ($zeit -lt $standZeit.AddMinutes(-5)) { $zeit = $jetzt }
            [void]$eintraege.Add((New-VerlaufEintrag $haOk $zeit $g.appid $g.name 'installiert' '' $g.buildid))
        } elseif ([string]$stand[$g.appid].buildid -ne $g.buildid) {
            if ($zeit -lt $standZeit.AddMinutes(-5)) { $zeit = $jetzt }
            [void]$eintraege.Add((New-VerlaufEintrag $haOk $zeit $g.appid $g.name 'aktualisiert' $stand[$g.appid].buildid $g.buildid))
        }
    }
    if ($standDa) {
        foreach ($id in @($stand.Keys)) {
            if (-not $aktuell.ContainsKey($id)) {
                [void]$eintraege.Add((New-VerlaufEintrag $haOk $jetzt $id $stand[$id].name 'entfernt' $stand[$id].buildid ''))
            }
        }
    }

    if ($eintraege.Count -gt 0) {
        $zeilen = @($eintraege | Sort-Object { $_.zeit } | ForEach-Object { ConvertTo-Json -InputObject $_ -Compress })
        [System.IO.File]::AppendAllText($verlaufFile, (($zeilen -join "`n") + "`n"), $utf8NoBom)
        $verlaufNeu = $true
        foreach ($e in $eintraege) { Write-Log "Verlauf: $($e.art) appid=$($e.appid) ($($e.quelle)) $($e.alt) -> $($e.neu)" }
    }

    # Neuen Stand schreiben; Spiele ohne gueltige Build-ID behalten ihren alten Stand.
    $neuerStand = [ordered]@{}
    foreach ($g in $games) {
        if ([string]::IsNullOrEmpty($g.buildid) -or $g.buildid -eq '0') {
            if ($stand.ContainsKey($g.appid)) { $neuerStand[$g.appid] = $stand[$g.appid] }
        } else {
            $neuerStand[$g.appid] = [ordered]@{ buildid = $g.buildid; name = $g.name }
        }
    }
    if (-not $standDa -or $eintraege.Count -gt 0) {
        [System.IO.File]::WriteAllText($standFile, (ConvertTo-Json -InputObject $neuerStand -Depth 4), $utf8NoBom)
    }
} catch {
    Write-Log "Warnung: Update-Verlauf fehlgeschlagen: $($_.Exception.Message)"
}

$payload = [ordered]@{
    anzahl = $games.Count
    games  = $games
}
$bodyText = $payload | ConvertTo-Json -Depth 6
$bodyBytes = [System.Text.Encoding]::UTF8.GetBytes($bodyText)

try {
    Publish-MqttRetained -BrokerHost $mqttHost -Port $mqttPort -ClientId $mqttClientId `
        -Username $mqttCreds.Username -Password $mqttCreds.Password -Topic $mqttTopic -PayloadBytes $bodyBytes -Qos 1 -Retain $true
    Write-Log "OK: $($games.Count) installierte Spiele per MQTT gemeldet (retained, Topic $mqttTopic)."
} catch {
    # Nur die Fehlermeldung selbst loggen (Rueckgabecode/generischer Text) - nie CONNECT-Payload
    # oder Zugangsdaten. Siehe Sicherheitshinweis in mqtt_publish.ps1.
    Write-Log "Fehler beim MQTT-Publish: $($_.Exception.Message)"
    exit 1
}

try {
    $alle = @()
    if (Test-Path $verlaufFile) {
        $alle = @([System.IO.File]::ReadAllLines($verlaufFile, [System.Text.Encoding]::UTF8) |
            Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json })
    }
    $letzte = @($alle | Sort-Object { $_.zeit } -Descending | Select-Object -First $verlaufAnzeige)
    $verlaufPayload = [ordered]@{
        letzte    = if ($letzte.Count -gt 0) { $letzte[0].zeit } else { $null }
        gesamt    = $alle.Count
        eintraege = $letzte
    }
    $verlaufBytes = [System.Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $verlaufPayload -Depth 5 -Compress))
    Publish-MqttRetained -BrokerHost $mqttHost -Port $mqttPort -ClientId ($mqttClientId + '-verlauf') `
        -Username $mqttCreds.Username -Password $mqttCreds.Password -Topic $verlaufTopic -PayloadBytes $verlaufBytes -Qos 1 -Retain $true
    if ($verlaufNeu) { Write-Log "OK: Update-Verlauf gemeldet ($($letzte.Count) von $($alle.Count) Eintraegen, Topic $verlaufTopic)." }
} catch {
    # Nur die Fehlermeldung selbst loggen (Rueckgabecode/generischer Text) - nie CONNECT-Payload
    # oder Zugangsdaten. Siehe Sicherheitshinweis in mqtt_publish.ps1.
    Write-Log "Fehler beim MQTT-Publish: $($_.Exception.Message)"
    exit 1
}
