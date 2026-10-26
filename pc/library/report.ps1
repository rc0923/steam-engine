# Library report: sends the installed depots per game (steam/depots), the installed Steam games
# (steam/library) and the update history (steam/history) to Home Assistant, all retained (see
# PROTOCOL.md). Also notices a Steam job that was interrupted and reports it as 'aborted' on
# steam/job. Started by the agent (a minute after its start, every 30 minutes, when a manifest is
# gone, on its command 'library'), by install.ps1 after each game of a job and by uninstall.ps1 after
# an uninstall; one run at a time (mutex below).
# ASCII only in this file (Windows PowerShell 5.1 reads .ps1 without BOM as ANSI).
$ErrorActionPreference = 'Stop'

$mqttTopic = 'steam/library'
$mqttClientId = ($env:COMPUTERNAME.ToLower() + '-steam-bibliothek')
$seRoot = Join-Path $env:LOCALAPPDATA 'SteamEngine'
$credFile = Join-Path $seRoot 'mqtt_credentials.txt'
$logFile = Join-Path $PSScriptRoot 'report.log'

function Write-Log($message) {
    "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  $message" | Add-Content -Path $logFile
}

# One report at a time: install.ps1 and uninstall.ps1 run it after a game, the agent on its timer and
# on HA's command, often in the same second. Two at once added history entries twice and shared the
# MQTT client IDs. The second one waits here and then reads what the first one wrote. The mutex is
# released when the process ends.
$reportMutex = New-Object System.Threading.Mutex($false, 'Local\SteamEngineReport')
$owned = $false
try {
    $owned = $reportMutex.WaitOne(120000)
} catch {
    # Abandoned: the last report was stopped (the agent stops one that hangs); the mutex is ours now
    if ($_.Exception -is [System.Threading.AbandonedMutexException] -or $_.Exception.InnerException -is [System.Threading.AbandonedMutexException]) { $owned = $true } else { throw }
}
if (-not $owned) {
    Write-Log 'Stopped: another library report still runs after 2 minutes.'
    exit 1
}

. (Join-Path $seRoot 'mqtt_publish.ps1')
$seCfg = Get-SteamEngineConfig
$mqttHost = $seCfg.MqttHost
$mqttPort = $seCfg.MqttPort

$mqttCreds = Get-MqttCredentials $credFile
if ([string]::IsNullOrWhiteSpace($mqttCreds.Username) -or [string]::IsNullOrWhiteSpace($mqttCreds.Password)) {
    Write-Log "Stopped: MQTT login not usable: $($mqttCreds.Problem) ($credFile)."
    exit 1
}

# Notice an interrupted Steam job: when the PC was switched off in the middle of install.ps1,
# install.lock and the (not retained) state 'downloading' stay behind - HA would then report a stuck
# download and keep the PC on for up to 6 h.
$installDir  = Join-Path $seRoot 'jobs'
$installLock = Join-Path $installDir 'install.lock'
if (Test-Path $installLock) {
    try {
        function Test-InstallRunning {
            if (-not (Test-Path $installLock)) { return $true }  # lock file gone = install.ps1 finished normally
            $lockPid = (Get-Content $installLock -Raw -ErrorAction SilentlyContinue)
            if ($lockPid) { $lockPid = $lockPid.Trim() }
            if ($lockPid -notmatch '^\d+$') { return $false }
            $p = Get-Process -Id ([int]$lockPid) -ErrorAction SilentlyContinue
            if (-not $p) { return $false }
            # Check the command line, not only the PID - after a restart the PID may belong to another process.
            # If it is not readable, a running PowerShell process with this PID is enough.
            $proc = Get-CimInstance Win32_Process -Filter ('ProcessId=' + $lockPid) -ErrorAction SilentlyContinue
            if ($proc -and $proc.CommandLine) { return [bool]($proc.CommandLine -match 'install\.ps1') }
            return ($p.ProcessName -eq 'powershell')
        }
        $stillRunning = Test-InstallRunning
        if (-not $stillRunning) {
            # Second check: if install.ps1 is just finishing normally, the lock file is gone in a moment.
            Start-Sleep -Seconds 15
            $stillRunning = Test-InstallRunning
            if ($stillRunning) {
                Write-Log 'Abort check: install.ps1 looked finished but was only completing (2nd check ok) - no abort reported.'
            }
        }
        if (-not $stillRunning) {
            $stateBody = [ordered]@{ state = 'aborted'; reason = 'The job was interrupted (PC off or script stopped). Start it again.' }
            $stateBytes = [System.Text.Encoding]::UTF8.GetBytes(($stateBody | ConvertTo-Json -Compress))
            Publish-MqttRetained -BrokerHost $mqttHost -Port $mqttPort -ClientId ($env:COMPUTERNAME.ToLower() + '-steam-auftrag-check') `
                -Username $mqttCreds.Username -Password $mqttCreds.Password -Topic 'steam/job' -PayloadBytes $stateBytes -Qos 1 -Retain $true
            Remove-Item $installLock -Force -ErrorAction SilentlyContinue
            "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  Interrupted job found (lock file without a running install.ps1) - state 'aborted' sent." | Add-Content -Path (Join-Path $installDir 'install.log')
            Write-Log "Interrupted Steam job found and reported as 'aborted'."
        }
    } catch {
        Write-Log "Warning: check for an interrupted Steam job failed: $($_.Exception.Message)"
    }
}

# Apps that have an appmanifest but are no games (never listed in the Steam library)
$excludedAppIds = @('228980')  # Steamworks Common Redistributables

$steamRoot = $seCfg.SteamRoot
# Libraries without duplicates (the main folder is in the registry and in the vdf, in other case)
$libraries = @(Get-SteamLibraryInfo $steamRoot)
# Games on a library that is not there right now (USB disk unplugged): listed with their last known
# data from this cache and not reported as removed, so they do not look uninstalled in HA
$cacheFile = Join-Path $PSScriptRoot 'library_cache.json'
$unavailableIds = New-Object System.Collections.ArrayList
$depotsByApp = [ordered]@{}

$games = @()
$lastUpdated = @{}

# Last played (for the deletion suggestions when space runs out): reliable in the Steam account's
# localconfig.vdf, in the appmanifest often only 0. Several accounts: the latest value counts.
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
        Write-Log "Warning: localconfig.vdf not readable ($($lc.FullName)): $($_.Exception.Message)"
    }
}
foreach ($lib in $libraries) {
    $acfFiles = $null
    if ($lib.Ready) {
        # -File throws for a drive that went away just now: then like an unplugged one
        try {
            $acfFiles = @(Get-ChildItem -LiteralPath ([System.IO.Path]::Combine($lib.Path, 'steamapps')) -Filter 'appmanifest_*.acf' -File -ErrorAction SilentlyContinue)
        } catch { $acfFiles = $null }
    }
    if ($null -eq $acfFiles) {
        if ($lib.Ready -or -not $lib.DriveReady) {
            # Drive not there (USB disk unplugged): the games stay with their last known state
            foreach ($id in $lib.AppIds) { if (-not $unavailableIds.Contains([string]$id)) { [void]$unavailableIds.Add([string]$id) } }
            Write-Log "Library not available right now: $($lib.Path) ($($lib.AppIds.Count) games keep their last known state)."
        } else {
            # Drive there, library folder gone (deleted): its games are gone too
            Write-Log "Library folder missing: $($lib.Path) (still listed by Steam, games counted as removed)."
        }
        continue
    }
    foreach ($acf in $acfFiles) {
        $c = Get-Content -LiteralPath $acf.FullName -Raw -Encoding UTF8
        $appid = if ($c -match '"appid"\s+"(\d+)"') { $matches[1] } else { $null }
        if (-not $appid -or $excludedAppIds -contains $appid) { continue }
        $name = if ($c -match '"name"\s+"([^"]*)"') { $matches[1] } else { '' }
        $buildid = if ($c -match '"buildid"\s+"(\d+)"') { $matches[1] } else { '' }
        $sizeOnDisk = if ($c -match '"SizeOnDisk"\s+"(\d+)"') { [int64]$matches[1] } else { 0 }
        if ($c -match '"LastUpdated"\s+"(\d+)"' -and [int64]$matches[1] -gt 0) {
            $lastUpdated[[string]$appid] = [DateTimeOffset]::FromUnixTimeSeconds([int64]$matches[1]).LocalDateTime
        }
        $lp = if ($lastPlayed.ContainsKey([string]$appid)) { $lastPlayed[[string]$appid] } elseif ($c -match '"LastPlayed"\s+"(\d+)"') { [int64]$matches[1] } else { 0 }
        # Installed depots with their manifest IDs ("InstalledDepots" { "<depot>" { "manifest" "<id>" ... } }):
        # HA compares them with the public ones, an update of one depot can keep the build ID.
        # Sent on their own topic (steam/depots), not in the library sensor's attributes.
        # Only the InstalledDepots block: "StagedDepots" (an update half done) has the same shape
        # with the new IDs and would hide the update
        $depots = [ordered]@{}
        $im = [regex]::Match($c, '"InstalledDepots"\s*\{((?:[^{}]|\{[^{}]*\})*)\}')
        if ($im.Success) {
            foreach ($dm in [regex]::Matches($im.Groups[1].Value, '"(\d+)"\s*\{\s*"manifest"\s+"(\d+)"')) { $depots[$dm.Groups[1].Value] = $dm.Groups[2].Value }
        }
        # the first manifest of a game wins, like for the library entry (a stale copy elsewhere)
        if (-not $depotsByApp.Contains([string]$appid)) { $depotsByApp[[string]$appid] = $depots }
        $games += [ordered]@{
            appid       = [string]$appid
            name        = $name
            buildid     = [string]$buildid
            size_mb     = [math]::Round($sizeOnDisk / 1MB)
            last_played = if ($lp -gt 0) { [DateTimeOffset]::FromUnixTimeSeconds($lp).LocalDateTime.ToString('yyyy-MM-dd') } else { '' }
        }
    }
}

# One entry per game, also if a folder is reachable under two names
$games = @($games | Group-Object { $_.appid } | ForEach-Object { $_.Group[0] })

# Games of an unavailable library: last known data from the cache
$cache = @{}
if (Test-Path $cacheFile) {
    try {
        $raw = [System.IO.File]::ReadAllText($cacheFile, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
        foreach ($g in @($raw)) {
            $cache[[string]$g.appid] = [ordered]@{
                appid = [string]$g.appid; name = [string]$g.name; buildid = [string]$g.buildid
                size_mb = $g.size_mb; last_played = [string]$g.last_played
            }
        }
    } catch {
        Write-Log "Warning: library cache not readable: $($_.Exception.Message)"
    }
}
$present = @{}
foreach ($g in $games) { $present[$g.appid] = $true }
foreach ($id in $unavailableIds) {
    if (-not $present.ContainsKey($id) -and $cache.ContainsKey($id) -and $excludedAppIds -notcontains $id) {
        # marked, so HA leaves it out of update checks and deletion suggestions until the drive is back
        $entry = $cache[$id]
        $entry['unavailable'] = $true
        $games += $entry
        $present[$id] = $true
    }
}

$games = @($games | Sort-Object { $_.name })
try {
    [System.IO.File]::WriteAllText($cacheFile, (ConvertTo-Json -InputObject @($games) -Depth 4), (New-Object System.Text.UTF8Encoding $false))
} catch {
    Write-Log "Warning: library cache not written: $($_.Exception.Message)"
}

# --- Update history ---
# Compares the build IDs with the last known state and writes every change to history.jsonl
# (one JSON line per event). The latest entries go retained to steam/history. Source 'ha' = install.ps1
# installed the game successfully within 20 min (OK line in install.log), otherwise 'steam' (the client).
$historyTopic  = 'steam/history'
$stateFile     = Join-Path $PSScriptRoot 'history_state.json'
$historyFile   = Join-Path $PSScriptRoot 'history.jsonl'
$historyShown  = 30
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)

# Files of 0.1 with German names: rename once (old lines are translated when read, see below)
foreach ($pair in @(@('verlauf_stand.json', $stateFile), @('verlauf.jsonl', $historyFile))) {
    $old = Join-Path $PSScriptRoot $pair[0]
    if ((Test-Path $old) -and -not (Test-Path $pair[1])) { Move-Item $old $pair[1] }
}

function Get-HaOkTimes {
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

function New-HistoryEntry($haOk, [datetime]$time, $appid, $name, $kind, $oldBuild, $newBuild) {
    $source = 'steam'
    if ($kind -ne 'removed' -and $haOk.ContainsKey($appid)) {
        foreach ($t in $haOk[$appid]) {
            if ([math]::Abs(($t - $time).TotalMinutes) -le 20) { $source = 'ha'; break }
        }
    }
    return [ordered]@{
        time      = $time.ToString('yyyy-MM-ddTHH:mm:sszzz')
        appid     = [string]$appid
        name      = $name
        kind      = $kind
        source    = $source
        old_build = [string]$oldBuild
        new_build = [string]$newBuild
    }
}

function ConvertTo-HistoryEntry($line) {
    # A line of history.jsonl; lines written by 0.1 have German keys and values
    $e = $line | ConvertFrom-Json
    if ($null -eq $e.zeit) { return $e }
    $kinds = @{ installiert = 'installed'; aktualisiert = 'updated'; entfernt = 'removed' }
    $kind = if ($kinds.ContainsKey([string]$e.art)) { $kinds[[string]$e.art] } else { [string]$e.art }
    return [pscustomobject][ordered]@{
        time      = $e.zeit
        appid     = $e.appid
        name      = $e.name
        kind      = $kind
        source    = ([string]$e.quelle).ToLower()
        old_build = $e.alt
        new_build = $e.neu
    }
}

$historyChanged = $false
try {
    $haOk = Get-HaOkTimes
    $now = Get-Date
    $entries = New-Object System.Collections.ArrayList
    $known = @{}
    $knownExists = Test-Path $stateFile
    $knownTime = $now
    if ($knownExists) {
        $knownTime = (Get-Item $stateFile).LastWriteTime
        $raw = [System.IO.File]::ReadAllText($stateFile, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
        foreach ($p in $raw.PSObject.Properties) { $known[$p.Name] = $p.Value }
    }

    $current = @{}
    foreach ($g in $games) { $current[$g.appid] = $g }

    foreach ($g in $games) {
        if ([string]::IsNullOrEmpty($g.buildid) -or $g.buildid -eq '0') { continue }
        $time = $now
        if ($lastUpdated.ContainsKey($g.appid)) { $time = $lastUpdated[$g.appid] }
        if (-not $knownExists) {
            # First run: rebuild the history from LastUpdated of the manifests (old build ID unknown).
            if ($lastUpdated.ContainsKey($g.appid)) {
                [void]$entries.Add((New-HistoryEntry $haOk $time $g.appid $g.name 'updated' '' $g.buildid))
            }
        } elseif (-not $known.ContainsKey($g.appid)) {
            if ($time -lt $knownTime.AddMinutes(-5)) { $time = $now }
            [void]$entries.Add((New-HistoryEntry $haOk $time $g.appid $g.name 'installed' '' $g.buildid))
        } elseif ([string]$known[$g.appid].buildid -ne $g.buildid) {
            if ($time -lt $knownTime.AddMinutes(-5)) { $time = $now }
            [void]$entries.Add((New-HistoryEntry $haOk $time $g.appid $g.name 'updated' $known[$g.appid].buildid $g.buildid))
        }
    }
    if ($knownExists) {
        foreach ($id in @($known.Keys)) {
            # A game on a library that is not there right now is not removed
            if (-not $current.ContainsKey($id) -and -not $unavailableIds.Contains([string]$id)) {
                [void]$entries.Add((New-HistoryEntry $haOk $now $id $known[$id].name 'removed' $known[$id].buildid ''))
            }
        }
    }

    if ($entries.Count -gt 0) {
        $lines = @($entries | Sort-Object { $_.time } | ForEach-Object { ConvertTo-Json -InputObject $_ -Compress })
        [System.IO.File]::AppendAllText($historyFile, (($lines -join "`n") + "`n"), $utf8NoBom)
        $historyChanged = $true
        foreach ($e in $entries) { Write-Log "History: $($e.kind) appid=$($e.appid) ($($e.source)) $($e.old_build) -> $($e.new_build)" }
    }

    # Write the new state; games without a valid build ID keep their old state.
    $newKnown = [ordered]@{}
    foreach ($g in $games) {
        if ([string]::IsNullOrEmpty($g.buildid) -or $g.buildid -eq '0') {
            if ($known.ContainsKey($g.appid)) { $newKnown[$g.appid] = $known[$g.appid] }
        } else {
            $newKnown[$g.appid] = [ordered]@{ buildid = $g.buildid; name = $g.name }
        }
    }
    foreach ($id in $unavailableIds) {
        if (-not $newKnown.Contains($id) -and $known.ContainsKey($id)) { $newKnown[$id] = $known[$id] }
    }
    if (-not $knownExists -or $entries.Count -gt 0) {
        [System.IO.File]::WriteAllText($stateFile, (ConvertTo-Json -InputObject $newKnown -Depth 4), $utf8NoBom)
    }
} catch {
    Write-Log "Warning: update history failed: $($_.Exception.Message)"
}

$payload = [ordered]@{
    count = $games.Count
    games = $games
}
$bodyText = $payload | ConvertTo-Json -Depth 6
$bodyBytes = [System.Text.Encoding]::UTF8.GetBytes($bodyText)

try {
    # The depots first: HA checks for updates as soon as the library changes, and must then
    # already compare with the depots after the download
    $depotBytes = [System.Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $depotsByApp -Depth 4 -Compress))
    Publish-MqttRetained -BrokerHost $mqttHost -Port $mqttPort -ClientId ($mqttClientId + '-depots') `
        -Username $mqttCreds.Username -Password $mqttCreds.Password -Topic 'steam/depots' -PayloadBytes $depotBytes -Qos 1 -Retain $true
    Publish-MqttRetained -BrokerHost $mqttHost -Port $mqttPort -ClientId $mqttClientId `
        -Username $mqttCreds.Username -Password $mqttCreds.Password -Topic $mqttTopic -PayloadBytes $bodyBytes -Qos 1 -Retain $true
    Write-Log "OK: $($games.Count) installed games sent over MQTT (retained, topic $mqttTopic)."
} catch {
    # Only log the error message itself (return code or generic text) - never the CONNECT payload
    # or credentials. See the security note in mqtt_publish.ps1.
    Write-Log "MQTT publish failed: $($_.Exception.Message)"
    exit 1
}

try {
    $all = @()
    if (Test-Path $historyFile) {
        $all = @([System.IO.File]::ReadAllLines($historyFile, [System.Text.Encoding]::UTF8) |
            Where-Object { $_.Trim() } | ForEach-Object { ConvertTo-HistoryEntry $_ })
    }
    $latest = @($all | Sort-Object { $_.time } -Descending | Select-Object -First $historyShown)
    $historyPayload = [ordered]@{
        latest  = if ($latest.Count -gt 0) { $latest[0].time } else { $null }
        total   = $all.Count
        entries = $latest
    }
    $historyBytes = [System.Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $historyPayload -Depth 5 -Compress))
    Publish-MqttRetained -BrokerHost $mqttHost -Port $mqttPort -ClientId ($mqttClientId + '-verlauf') `
        -Username $mqttCreds.Username -Password $mqttCreds.Password -Topic $historyTopic -PayloadBytes $historyBytes -Qos 1 -Retain $true
    if ($historyChanged) { Write-Log "OK: update history sent ($($latest.Count) of $($all.Count) entries, topic $historyTopic)." }
} catch {
    # Only log the error message itself (return code or generic text) - never the CONNECT payload
    # or credentials. See the security note in mqtt_publish.ps1.
    Write-Log "MQTT publish failed: $($_.Exception.Message)"
    exit 1
}
