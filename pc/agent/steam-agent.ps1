# Steam agent: reports the state of the Steam client and the PC to Home Assistant over MQTT and takes
# commands from it (see PROTOCOL.md): install:<appids>, uninstall:<appid>, launch:<appid>, library,
# shutdown, restart, lock, ping and run:<plugin>[:<arg>].
# Runs in the background, started by the scheduled task "Steam Engine Agent" at logon. Also starts the
# library report (library\report.ps1) regularly.
# Lives in %LOCALAPPDATA%\SteamEngine\agent (see pc/setup/Install-SteamEngine.ps1).
# ASCII only in this file (Windows PowerShell 5.1 reads .ps1 without BOM as ANSI).
$ErrorActionPreference = 'Stop'

$mqttClientId     = ($env:COMPUTERNAME.ToLower() + '-steam-agent')
$stateTopic       = 'steam/agent/state'
$statusTopic      = 'steam/agent/status'      # online/offline; the broker sets offline by the last will
$commandTopic     = 'steam/agent/command'
$telemetryTopic   = 'steam/agent/telemetry'   # every round: last input, network rate
$libraryTopic     = 'steam/library'           # sent by report.ps1, announced here
$historyTopic     = 'steam/history'           # sent by report.ps1, announced here
$jobTopic         = 'steam/job'               # sent by install.ps1 and report.ps1, announced here
$telemetryExpireSec = 90
$seRoot = Join-Path $env:LOCALAPPDATA 'SteamEngine'
$credFile        = Join-Path $seRoot 'mqtt_credentials.txt'
$logFile         = Join-Path $PSScriptRoot 'steam-agent.log'
$reportScript    = Join-Path $seRoot 'library\report.ps1'
$installScript   = Join-Path $seRoot 'jobs\install.ps1'
$uninstallScript = Join-Path $seRoot 'jobs\uninstall.ps1'
# Manifests install.ps1 could not take back yet (see Add-PendingCleanup there)
$pendingCleanupFile = Join-Path $seRoot 'jobs\pending_manifest_cleanup.txt'
$intervalSec     = 20
# Library report: a minute after the agent's start, then every 30 minutes; one still running after
# 5 minutes hangs and is stopped (checked every round)
$reportFirstSec  = 60
$reportEverySec  = 1800
$reportMaxSec    = 300
# Plugins: a local file next to the agent, not in the repository, e.g.
# @{ Commands = @{ my_backup = 'C:\Scripts\backup.ps1' }
#    Busy     = @{ my_backup = @{ Processes = @('robocopy'); AfterSec = 60 } } }
# Commands: a button in HA sends 'run:<name>' and starts the script. Busy: a sensor per entry, on while
# one of the processes runs (plus AfterSec); give it the label "PC busy" in HA.
$pluginsFile = Join-Path $PSScriptRoot 'plugins.psd1'
$keepAliveSec = 60     # the broker disconnects after 1.5 x this much silence; the agent pings every round
$refreshSec   = 300    # send the state regularly even without a change
$expireSec    = 900    # HA marks the sensors unavailable when the agent is silent this long
# A game folder in downloading\ counts as active when Steam wrote to it within this time
$downloadActiveSec = 180
# Only real "active right now" bits: 256 Update Running, 512 Paused, 1024 Started,
# 32768 Downloading, 65536 Staging, 131072 Committing (like install.ps1)
$steamBusyBits = 231168

. (Join-Path $seRoot 'mqtt_publish.ps1')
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


# --- Telemetry: last input and network rate ---
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class SteamAgentInput {
    [StructLayout(LayoutKind.Sequential)]
    struct LASTINPUTINFO { public uint cbSize; public uint dwTime; }
    [DllImport("user32.dll")] static extern bool GetLastInputInfo(ref LASTINPUTINFO plii);
    // Milliseconds since the last keyboard or mouse input in this session
    public static uint IdleMilliseconds() {
        LASTINPUTINFO l = new LASTINPUTINFO();
        l.cbSize = (uint)Marshal.SizeOf(l);
        if (!GetLastInputInfo(ref l)) { return 0; }
        return unchecked((uint)Environment.TickCount - l.dwTime);
    }
}
'@

$script:netLast = $null

function Get-Telemetry {
    $idleMs = [SteamAgentInput]::IdleMilliseconds()
    $lastInput = (Get-Date).ToUniversalTime().AddMilliseconds(-[double]$idleMs)
    # Smooth out rounding noise: less than 3 s apart = the same input, otherwise a new state in HA
    if ($script:lastInput -and [math]::Abs(($lastInput - $script:lastInput).TotalSeconds) -lt 3) { $lastInput = $script:lastInput }
    $script:lastInput = $lastInput
    # Rate at the adapter with the default route (Wi-Fi or Ethernet, whatever the PC uses)
    $rate = $null
    try {
        $route = Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction Stop | Sort-Object { $_.RouteMetric + $_.InterfaceMetric } | Select-Object -First 1
        $st = Get-NetAdapterStatistics -Name $route.InterfaceAlias -ErrorAction Stop
        if ($st) {
            $bytes = [int64]$st.ReceivedBytes + [int64]$st.SentBytes
            $now = Get-Date
            if ($script:netLast -and $script:netLast.Name -eq $st.Name) {
                $dt = ($now - $script:netLast.Time).TotalSeconds
                if ($dt -gt 0.5) { $rate = [math]::Max(0, [math]::Round(($bytes - $script:netLast.Bytes) / $dt)) }
            }
            $script:netLast = @{ Bytes = $bytes; Time = $now; Name = $st.Name }
        }
    } catch { }
    return [ordered]@{
        last_input      = $lastInput.ToString('yyyy-MM-ddTHH:mm:ss+00:00')
        network_bytes_s = $rate
        network_adapter = if ($script:netLast) { $script:netLast.Name } else { $null }
    }
}

function Get-Plugins {
    $empty = @{ Commands = @{}; Busy = @{} }
    try {
        if (Test-Path $pluginsFile) {
            $p = Import-PowerShellDataFile $pluginsFile
            $result = @{ Commands = $p.Commands; Busy = @{} }
            if ($p.Busy) {
                foreach ($k in $p.Busy.Keys) { $result.Busy[$k] = @{ Processes = $p.Busy[$k].Processes; AfterSec = $p.Busy[$k].AfterSec } }
            }
        } else {
            return $empty
        }
        if (-not $result.Commands) { $result.Commands = @{} }
        return $result
    } catch {
        Write-Log "Warning: plugin file not readable: $($_.Exception.Message)"
        return $empty
    }
}

$script:busySeen = @{}

function Get-Busy {
    # Per Busy entry ON while one of the processes runs, and AfterSec longer
    $r = [ordered]@{}
    foreach ($name in ($script:plugins.Busy.Keys | Sort-Object)) {
        $cfg = $script:plugins.Busy[$name]
        $after = if ($cfg.AfterSec) { [int]$cfg.AfterSec } else { 0 }
        if (Get-Process -Name @($cfg.Processes) -ErrorAction SilentlyContinue) { $script:busySeen[$name] = Get-Date }
        $on = $script:busySeen.ContainsKey($name) -and ((Get-Date) - $script:busySeen[$name]).TotalSeconds -lt [math]::Max($after, 1)
        $r[$name.ToLower()] = if ($on) { 'ON' } else { 'OFF' }
    }
    return $r
}

function Get-SteamState {
    $steamRoot = Get-SteamRoot
    $reg = Get-ItemProperty 'HKCU:\Software\Valve\Steam' -ErrorAction SilentlyContinue
    $runningAppId = if ($reg -and $reg.RunningAppID) { [int]$reg.RunningAppID } else { 0 }

    $downloadingApps = New-Object System.Collections.ArrayList
    # For noticing uninstalls in the main loop: the manifests per library that could be read
    $manifestIdsByLib = @{}
    $libraries = New-Object System.Collections.ArrayList
    $now = Get-Date
    $pendingIds = @(Get-Content $pendingCleanupFile -ErrorAction SilentlyContinue | ForEach-Object { ($_ -split '\|', 2)[0] })
    # Get-SteamLibraryInfo (mqtt_publish.ps1): no duplicates, Ready = drive there and steamapps readable.
    # It throws while libraryfolders.vdf is not readable (Steam writing it): then the last list is used,
    # so the state still goes out (an error here would drop the MQTT connection)
    try {
        $libInfos = @(Get-SteamLibraryInfo $steamRoot)
        $script:lastLibInfos = $libInfos
    } catch {
        Write-Log "Warning: $($_.Exception.Message) - using the last known libraries."
        $libInfos = if ($script:lastLibInfos) { $script:lastLibInfos } else { @() }
    }
    foreach ($libInfo in $libInfos) {
        $lib = $libInfo.Path
        # A library that is not there (USB disk unplugged) is left out of the report: DriveInfo would
        # only give empty values, and Get-ChildItem -Directory throws for a missing drive
        if (-not $libInfo.Ready) { continue }
        try {
            # Free space per library in whole GB, so a download does not report every round
            try {
                $drive = [System.IO.DriveInfo]::new([System.IO.Path]::GetPathRoot($lib))
                [void]$libraries.Add([ordered]@{
                    path     = $lib
                    drive    = $drive.Name.TrimEnd('\')
                    free_gb  = [int][math]::Floor($drive.AvailableFreeSpace / 1GB)
                    total_gb = [int][math]::Round($drive.TotalSize / 1GB)
                })
            } catch { }
            # -LiteralPath: a library path with [ ] is no wildcard
            $apps = [System.IO.Path]::Combine($lib, 'steamapps')
            $ids = New-Object System.Collections.ArrayList
            foreach ($acf in (Get-ChildItem -LiteralPath $apps -Filter 'appmanifest_*.acf' -ErrorAction SilentlyContinue)) {
                $c = Get-Content -LiteralPath $acf.FullName -Raw -ErrorAction SilentlyContinue
                if (-not $c) { continue }
                $flags = if ($c -match '"StateFlags"\s+"(\d+)"') { [int64]$matches[1] } else { 0 }
                $appId = if ($c -match '"appid"\s+"(\d+)"') { $matches[1] } else { $acf.BaseName -replace 'appmanifest_', '' }
                [void]$ids.Add($appId)
                # A manifest install.ps1 wrote but could not take back yet (pending_manifest_cleanup.txt)
                # is no download as long as Steam never took it on (still 1026, nothing downloaded)
                $leftOver = $pendingIds -contains $appId -and $flags -eq 1026 -and $c -notmatch '"BytesToDownload"\s+"[1-9]' -and
                    -not (Test-Path -LiteralPath ([System.IO.Path]::Combine($apps, 'downloading', $appId)))
                if (($flags -band $steamBusyBits) -ne 0 -and -not $leftOver -and -not $downloadingApps.Contains($appId)) { [void]$downloadingApps.Add($appId) }
            }
            $manifestIdsByLib[$lib] = @($ids | Sort-Object -Unique)
            # Also: is Steam writing to downloading\<appid> right now? (the manifest progress is not reliable)
            $dl = [System.IO.Path]::Combine($apps, 'downloading')
            foreach ($dir in (Get-ChildItem -LiteralPath $dl -Directory -ErrorAction SilentlyContinue)) {
                if ($dir.Name -notmatch '^\d+$') { continue }
                $recent = Get-ChildItem -LiteralPath $dir.FullName -Recurse -File -ErrorAction SilentlyContinue |
                    Where-Object { ($now - $_.LastWriteTime).TotalSeconds -lt $downloadActiveSec } | Select-Object -First 1
                if ($recent -and -not $downloadingApps.Contains($dir.Name)) { [void]$downloadingApps.Add($dir.Name) }
            }
        } catch {
            # The drive went away while it was read: no list for this library this round (no conclusion)
            [void]$manifestIdsByLib.Remove($lib)
        }
    }

    # For noticing uninstalls in the main loop (not part of the MQTT message)
    $script:manifestIdsByLib = $manifestIdsByLib

    $running = [bool](Get-Process steam -ErrorAction SilentlyContinue)
    return [ordered]@{
        steam_running      = if ($running) { 'ON' } else { 'OFF' }
        steam_downloading  = if ($downloadingApps.Count -gt 0) { 'ON' } else { 'OFF' }
        downloading_appids = @($downloadingApps.ToArray())
        game_running       = if ($runningAppId -ne 0) { 'ON' } else { 'OFF' }
        game_appid         = $runningAppId
        # Most free space of all libraries, the single values in libraries
        free_gb            = if ($libraries.Count -gt 0) { ($libraries | ForEach-Object { $_.free_gb } | Measure-Object -Maximum).Maximum } else { $null }
        libraries          = @($libraries.ToArray())
        busy               = Get-Busy
    }
}

# --- Permanent MQTT connection (send, and receive commands) ---
# Helpers from mqtt_publish.ps1. Never log credentials or put them into error messages.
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
        throw "Timeout connecting to ${mqttHost}:${mqttPort}."
    }
    $script:mqtt = $client
    $script:mqttStream = $client.GetStream()
    $script:mqttStream.ReadTimeout = 10000
    $script:mqttStream.WriteTimeout = 10000

    # CONNECT: clean session, last will 'offline' (retained, QoS 1), user and password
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
    if ($ack.Type -ne 0x20 -or $ack.Body.Length -ne 2) { throw 'Unexpected CONNACK from the broker.' }
    if ($ack.Body[1] -ne 0) { throw "MQTT connection refused by the broker, return code $($ack.Body[1])." }

    # SUBSCRIBE to the command topics (QoS 1); the SUBACK arrives in Wait-Commands
    $sub = [System.Collections.Generic.List[byte]]::new()
    $sub.Add(0); $sub.Add(1)
    $sub.AddRange((Get-MqttStringBytes $commandTopic))
    $sub.Add(1)
    Write-MqttPacket 0x82 $sub.ToArray()

    Send-MqttText $statusTopic 'online' $true
}

function Send-MqttText($topic, [string]$text, [bool]$retain) {
    # QoS 0: the connection itself is watched by PINGREQ/PINGRESP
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

function Start-Script([string]$path, [string]$arguments) {
    Start-Process powershell.exe -WindowStyle Hidden -PassThru `
        -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -File "' + $path + '"' + $arguments)
}

# Stops a report that runs longer than $reportMaxSec (it hangs); called every round
function Stop-HungReport {
    if ($script:reportProc -and -not $script:reportProc.HasExited -and ([datetime]::UtcNow - $script:reportStarted).TotalSeconds -ge $reportMaxSec) {
        Write-Log "Library report still running after $reportMaxSec s, stopped."
        try { $script:reportProc.Kill(); [void]$script:reportProc.WaitForExit(5000) } catch { }
    }
}

# Starts report.ps1 unless it runs already: 'started', 'running' or 'failed'
# (UTC: the change from summer time must not move the next report by an hour)
function Start-Report {
    Stop-HungReport
    if ($script:reportProc -and -not $script:reportProc.HasExited) { return 'running' }
    $script:reportStarted = [datetime]::UtcNow
    $script:nextReport = $script:reportStarted.AddSeconds($reportEverySec)
    if (-not (Test-Path -LiteralPath $reportScript)) {
        # powershell.exe would start and end at once without a trace
        $script:reportProc = $null
        Write-Log "Warning: library report not started, $reportScript is missing."
        return 'failed'
    }
    try {
        $script:reportProc = Start-Script $reportScript ''
        return 'started'
    } catch {
        # Not into the main loop: that would take it for a broken MQTT connection
        $script:reportProc = $null
        Write-Log "Warning: library report not started: $($_.Exception.Message)"
        return 'failed'
    }
}

function Invoke-AgentCommand([string]$command) {
    if ($command -match '^run:([a-z0-9_]+)(?::([a-z0-9_.,=;-]+))?$') {
        # Only commands from the plugin file (allow list), never any path from MQTT. The optional
        # argument (simple characters only) goes to the script as -Job.
        $name = $matches[1]
        $argument = $matches[2]
        $key = @($script:plugins.Commands.Keys | Where-Object { $_.ToLower() -eq $name }) | Select-Object -First 1
        if (-not $key) { Write-Log "Command run:$name is not in the plugin file, ignored."; return }
        $scriptPath = $script:plugins.Commands[$key]
        $extra = if ($argument) { ' -Job "' + $argument + '"' } else { '' }
        Write-Log "Command run:$name -> $scriptPath$extra"
        Start-Script $scriptPath $extra | Out-Null
        return
    }
    if ($command -match '^install:([0-9,]+)$') {
        # install.ps1 prevents a second run by itself (install.lock)
        $ids = $matches[1].Trim(',')
        Write-Log "Command install: install.ps1 started for $ids."
        Start-Script $installScript (' -JobAppIds ' + $ids) | Out-Null
        return
    }
    if ($command -match '^uninstall:(\d+)$') {
        # uninstall.ps1 checks by itself for a running game or job
        $appId = $matches[1]
        Write-Log "Command uninstall: uninstall.ps1 started for appid=$appId."
        Start-Script $uninstallScript (' -AppId ' + $appId) | Out-Null
        return
    }
    if ($command -match '^launch:(\d+)$') {
        # Steam starts the game, and itself first if it does not run; HA sends this only while no
        # game runs. A locked screen stays locked (the game runs behind it, e.g. for Steam Remote Play).
        $appId = $matches[1]
        Write-Log "Command launch: steam://rungameid/$appId."
        Start-Process ('steam://rungameid/' + $appId)
        return
    }
    switch ($command) {
        'library' {
            $r = Start-Report
            if ($r -eq 'started') { Write-Log 'Command library: report.ps1 started.' }
            elseif ($r -eq 'running') { Write-Log 'Command library: report is running already.' }
        }
        # The shutdown lock (Steam downloading, plugin busy) is checked by HA before it sends this.
        'shutdown' {
            Write-Log 'Command shutdown: shutdown /s.'
            Start-Process shutdown.exe -ArgumentList '/s /t 10 /c "Steam Engine: shutting down the PC"' -WindowStyle Hidden
        }
        'restart' {
            Write-Log 'Command restart: shutdown /r.'
            Start-Process shutdown.exe -ArgumentList '/r /t 10 /c "Steam Engine: restarting the PC"' -WindowStyle Hidden
        }
        'lock' {
            Write-Log 'Command lock.'
            Start-Process rundll32.exe -ArgumentList 'user32.dll,LockWorkStation'
        }
        'ping' {
            # Only to test the command path, does nothing
            Write-Log 'Command ping received.'
        }
        default {
            $short = if ($command.Length -gt 40) { $command.Substring(0, 40) } else { $command }
            Write-Log "Unknown command ignored: '$short'"
        }
    }
}

function Wait-Commands([int]$seconds) {
    # Replaces a sleep in the main loop: waits for commands and keeps the connection alive
    Write-MqttPacket 0xC0 ([byte[]]@())   # PINGREQ
    $deadline = (Get-Date).AddSeconds($seconds)
    while ((Get-Date) -lt $deadline) {
        if (-not $script:mqtt.Client.Poll(1000000, [System.Net.Sockets.SelectMode]::SelectRead)) { continue }
        if ($script:mqtt.Available -eq 0) { throw 'MQTT connection closed by the broker.' }
        $pkt = Read-MqttPacket
        if ($pkt.Type -ne 0x30) { continue }   # SUBACK, PINGRESP, ... only count as a sign of life
        $b = $pkt.Body
        $tlen = ([int]$b[0] -shl 8) -bor [int]$b[1]
        $topic = [System.Text.Encoding]::UTF8.GetString($b, 2, $tlen)
        $pos = 2 + $tlen
        $qos = ($pkt.Flags -shr 1) -band 3
        if ($qos -gt 0) {
            Write-MqttPacket 0x40 ([byte[]]@($b[$pos], $b[$pos + 1]))   # PUBACK
            $pos += 2
        }
        if ($topic -ne $commandTopic) { continue }
        if (($pkt.Flags -band 0x01) -ne 0) {
            Write-Log 'Retained command ignored (only fresh commands count).'
            continue
        }
        Invoke-AgentCommand ([System.Text.Encoding]::UTF8.GetString($b, $pos, $b.Length - $pos).Trim().ToLower())
    }
    if (((Get-Date) - $script:lastRx).TotalSeconds -gt ($seconds * 3)) {
        throw 'No answer from the MQTT broker.'
    }
}

function Send-Discovery {
    # The unique IDs (and with them the discovery topics) are frozen legacy IDs and must never change:
    # Home Assistant knows each entity by its unique ID, a new one orphans the entity together with its
    # history, area and labels. The integration finds the entities by these IDs (agent_entities.py).
    # default_entity_id (HA 2025.10 or newer) only names entities new to Home Assistant; existing ones
    # keep their entity ID.
    $device = [ordered]@{ identifiers = @('steam_pc'); name = 'Steam PC'; manufacturer = 'Steam Engine' }
    # key: the state field, also the end of the default entity ID (binary_sensor.steam_pc_<key>)
    $sensors = @(
        @{ uid = 'steam_laedt';  key = 'steam_downloading'; name = 'Steam downloading'; icon = 'mdi:download';        attrs = '{{ {"appids": value_json.downloading_appids} | tojson }}' },
        @{ uid = 'steam_laeuft'; key = 'steam_running';     name = 'Steam running';     icon = 'mdi:steam';           attrs = $null },
        @{ uid = 'spiel_laeuft'; key = 'game_running';      name = 'Game running';      icon = 'mdi:gamepad-variant'; attrs = '{{ {"appid": value_json.game_appid} | tojson }}' }
    )
    foreach ($s in $sensors) {
        $cfg = [ordered]@{
            name              = $s.name
            unique_id         = 'steam_agent_' + $s.uid
            default_entity_id = 'binary_sensor.steam_pc_' + $s.key
            state_topic       = $stateTopic
            value_template    = '{{ value_json.' + $s.key + ' }}'
            payload_on        = 'ON'
            payload_off       = 'OFF'
            device_class      = 'running'
            icon              = $s.icon
            expire_after      = $expireSec
            device            = $device
        }
        if ($s.attrs) {
            $cfg['json_attributes_topic'] = $stateTopic
            $cfg['json_attributes_template'] = $s.attrs
        }
        Send-Mqtt ('homeassistant/binary_sensor/steam_agent_' + $s.uid + '/config') $cfg $true
    }
    # Free space: the state is the largest value, the list per library is an attribute
    $cfg = [ordered]@{
        name                     = 'Steam library free space'
        unique_id                = 'steam_agent_bibliothek_frei'
        default_entity_id        = 'sensor.steam_pc_library_free'
        state_topic              = $stateTopic
        value_template           = '{{ value_json.free_gb }}'
        unit_of_measurement      = 'GB'
        device_class             = 'data_size'
        state_class              = 'measurement'
        icon                     = 'mdi:harddisk'
        json_attributes_topic    = $stateTopic
        json_attributes_template = '{{ {"libraries": value_json.libraries} | tojson }}'
        expire_after             = $expireSec
        device                   = $device
    }
    Send-Mqtt 'homeassistant/sensor/steam_agent_bibliothek_frei/config' $cfg $true
    # Telemetry is sent every round, hence the short expire_after
    $cfg = [ordered]@{
        name              = 'Last input'
        unique_id         = 'steam_agent_zuletzt_aktiv'
        default_entity_id = 'sensor.steam_pc_last_input'
        state_topic       = $telemetryTopic
        value_template    = '{{ value_json.last_input }}'
        device_class      = 'timestamp'
        icon              = 'mdi:clock-time-three-outline'
        expire_after      = $telemetryExpireSec
        device            = $device
    }
    Send-Mqtt 'homeassistant/sensor/steam_agent_zuletzt_aktiv/config' $cfg $true
    $cfg = [ordered]@{
        name                     = 'Network throughput'
        unique_id                = 'steam_agent_netzwerk'
        default_entity_id        = 'sensor.steam_pc_network'
        state_topic              = $telemetryTopic
        value_template           = '{{ value_json.network_bytes_s if value_json.network_bytes_s is not none else 0 }}'
        unit_of_measurement      = 'B/s'
        device_class             = 'data_rate'
        state_class              = 'measurement'
        icon                     = 'mdi:lan-connect'
        json_attributes_topic    = $telemetryTopic
        json_attributes_template = '{{ {"adapter": value_json.network_adapter} | tojson }}'
        expire_after             = $telemetryExpireSec
        device                   = $device
    }
    Send-Mqtt 'homeassistant/sensor/steam_agent_netzwerk/config' $cfg $true
    # Library and history from report.ps1 (retained), which only sends the states
    $cfg = [ordered]@{
        name                     = 'Steam library'
        unique_id                = 'steam_bibliothek'
        default_entity_id        = 'sensor.steam_pc_library'
        state_topic              = $libraryTopic
        value_template           = '{{ value_json.count }}'
        unit_of_measurement      = 'games'
        icon                     = 'mdi:steam'
        json_attributes_topic    = $libraryTopic
        json_attributes_template = '{{ {"count": value_json.count, "games": value_json.games} | tojson }}'
        device                   = $device
    }
    Send-Mqtt 'homeassistant/sensor/steam_bibliothek/config' $cfg $true
    $cfg = [ordered]@{
        name                     = 'Update history'
        unique_id                = 'steam_verlauf'
        default_entity_id        = 'sensor.steam_pc_history'
        state_topic              = $historyTopic
        value_template           = '{{ value_json.latest }}'
        device_class             = 'timestamp'
        icon                     = 'mdi:history'
        json_attributes_topic    = $historyTopic
        json_attributes_template = '{{ {"total": value_json.total, "entries": value_json.entries} | tojson }}'
        device                   = $device
    }
    Send-Mqtt 'homeassistant/sensor/steam_verlauf/config' $cfg $true
    # Job state from install.ps1 (which announces it too); here so it follows a new topic at once
    $cfg = [ordered]@{
        name                  = 'Steam job'
        unique_id             = 'steam_installation_status'
        default_entity_id     = 'sensor.steam_pc_install_status'
        state_topic           = $jobTopic
        value_template        = '{{ value_json.state }}'
        json_attributes_topic = $jobTopic
        icon                  = 'mdi:tray-arrow-down'
        device                = $device
    }
    Send-Mqtt 'homeassistant/sensor/steam_installation_status/config' $cfg $true
    # PC buttons, available while the agent is online (key: the command, also the end of the default
    # entity ID button.steam_pc_<key>)
    foreach ($k in @(
            @{ uid = 'herunterfahren'; key = 'shutdown'; name = 'Shut down PC'; icon = 'mdi:power' },
            @{ uid = 'neustarten';     key = 'restart';  name = 'Restart PC';   icon = 'mdi:restart' },
            @{ uid = 'sperren';        key = 'lock';     name = 'Lock PC';      icon = 'mdi:lock' })) {
        $cfg = [ordered]@{
            name                  = $k.name
            unique_id             = 'steam_agent_' + $k.uid
            default_entity_id     = 'button.steam_pc_' + $k.key
            command_topic         = $commandTopic
            payload_press         = $k.key
            availability_topic    = $statusTopic
            payload_available     = 'online'
            payload_not_available = 'offline'
            icon                  = $k.icon
            device                = $device
        }
        Send-Mqtt ('homeassistant/button/steam_agent_' + $k.uid + '/config') $cfg $true
    }
    # Agent reachable: online on connect, offline by the last will (PC off, agent crashed)
    $cfg = [ordered]@{
        name              = 'Agent online'
        unique_id         = 'steam_agent_online'
        default_entity_id = 'binary_sensor.steam_pc_agent_online'
        state_topic       = $statusTopic
        payload_on        = 'online'
        payload_off       = 'offline'
        device_class      = 'connectivity'
        icon              = 'mdi:lan-connect'
        device            = $device
    }
    Send-Mqtt 'homeassistant/binary_sensor/steam_agent_online/config' $cfg $true
    # Plugins: a button per command, a busy sensor per entry
    foreach ($name in $script:plugins.Commands.Keys) {
        $n = $name.ToLower()
        $cfg = [ordered]@{
            name                  = 'Run ' + $n
            unique_id             = 'steam_agent_cmd_' + $n
            default_entity_id     = 'button.steam_pc_run_' + $n
            command_topic         = $commandTopic
            payload_press         = 'run:' + $n
            availability_topic    = $statusTopic
            payload_available     = 'online'
            payload_not_available = 'offline'
            icon                  = 'mdi:play-box-outline'
            device                = $device
        }
        Send-Mqtt ('homeassistant/button/steam_agent_cmd_' + $n + '/config') $cfg $true
    }
    foreach ($name in $script:plugins.Busy.Keys) {
        $n = $name.ToLower()
        $cfg = [ordered]@{
            name              = 'Busy ' + $n
            unique_id         = 'steam_agent_busy_' + $n
            default_entity_id = 'binary_sensor.steam_pc_busy_' + $n
            state_topic       = $stateTopic
            value_template    = '{{ value_json.busy.' + $n + ' | default("OFF") }}'
            payload_on        = 'ON'
            payload_off       = 'OFF'
            device_class      = 'running'
            icon              = 'mdi:progress-wrench'
            expire_after      = $expireSec
            device            = $device
        }
        Send-Mqtt ('homeassistant/binary_sensor/steam_agent_busy_' + $n + '/config') $cfg $true
    }
}

# One instance per user
$mutex = New-Object System.Threading.Mutex($false, 'Local\SteamAgentHA')
if (-not $mutex.WaitOne(0)) { exit 0 }

try {
    $creds = Get-MqttCredentials $credFile
    if ([string]::IsNullOrWhiteSpace($creds.Username) -or [string]::IsNullOrWhiteSpace($creds.Password)) {
        Write-Log "Stopped: MQTT login not usable: $($creds.Problem) ($credFile)."
        exit 1
    }
    Write-Log "Start (PID $PID)."
    $script:plugins = Get-Plugins
    Write-Log ("Plugins: commands [{0}], busy [{1}]" -f (@($script:plugins.Commands.Keys) -join ', '), (@($script:plugins.Busy.Keys) -join ', '))
    $discoverySent = $false
    $lastJson = ''
    $lastSent = [datetime]::MinValue
    $knownByLib = $null
    $script:reportProc = $null
    $script:reportStarted = [datetime]::MinValue
    $script:nextReport = [datetime]::UtcNow.AddSeconds($reportFirstSec)
    while ($true) {
        try {
            if (-not $script:mqtt) { Connect-Mqtt; $discoverySent = $false }
            if (-not $discoverySent) { Send-Discovery; $discoverySent = $true }
            $state = Get-SteamState
            # Uninstall (manifest gone): send the library at once, otherwise only with the next regular
            # report. HA asks for the library itself after a download. Compared per library: a library
            # that cannot be read right now (USB disk unplugged) keeps its last list and allows no conclusion.
            $byLib = $script:manifestIdsByLib
            if ($null -ne $knownByLib) {
                foreach ($lib in @($knownByLib.Keys)) { if (-not $byLib.ContainsKey($lib)) { $byLib[$lib] = $knownByLib[$lib] } }
                $gone = @(foreach ($lib in @($knownByLib.Keys)) { $knownByLib[$lib] | Where-Object { $byLib[$lib] -notcontains $_ } })
                if ($gone.Count -gt 0) {
                    $r = Start-Report
                    if ($r -eq 'running') {
                        $byLib = $knownByLib   # still running, try again next round
                    } elseif ($r -eq 'started') {
                        Write-Log "Manifest removed (appid $($gone -join ', ')), library report started."
                    }
                }
            }
            $knownByLib = $byLib
            # Regular report (sizes, last played, updates Steam made by itself); while one runs, next round
            Stop-HungReport
            if ([datetime]::UtcNow -ge $script:nextReport) { [void](Start-Report) }
            $json = $state | ConvertTo-Json -Compress -Depth 6
            if ($json -ne $lastJson -or ((Get-Date) - $lastSent).TotalSeconds -ge $refreshSec) {
                Send-Mqtt $stateTopic $state $true
                if ($json -ne $lastJson) { Write-Log "State: $json" }
                $lastJson = $json
                $lastSent = Get-Date
            }
            # Telemetry every round (not retained, not logged); HA also takes it as the PC's sign of life
            Send-Mqtt $telemetryTopic (Get-Telemetry) $false
            Wait-Commands $intervalSec
        } catch {
            # Broker gone for a moment or similar: connect again, send discovery and state again
            Write-Log "Warning: $($_.Exception.Message)"
            Close-Mqtt
            $lastJson = ''
            Start-Sleep -Seconds $intervalSec
        }
    }
} finally {
    if ($script:mqtt) {
        # Stopped cleanly: report offline ourselves (on DISCONNECT the broker does not send the last will)
        try { Send-MqttText $statusTopic 'offline' $true; Write-MqttPacket 0xE0 ([byte[]]@()) } catch { }
        Close-Mqtt
    }
    $mutex.ReleaseMutex()
}
