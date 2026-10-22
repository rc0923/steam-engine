# Installs or updates Steam games with SteamCMD. Started by the Steam agent for the command
# install:<appid>,<appid>,... (see PROTOCOL.md) and reports its progress on steam/job.
# ASCII only in this file (Windows PowerShell 5.1 reads .ps1 without BOM as ANSI).
# Not -AppIds: a parameter and a later variable of the same name are the same variable in PowerShell.
param([string]$JobAppIds = '')
$ErrorActionPreference = 'Stop'

$loginFile     = Join-Path $PSScriptRoot 'steam_login.txt'
$logFile       = Join-Path $PSScriptRoot 'install.log'
$lockFile      = Join-Path $PSScriptRoot 'install.lock'
$reportScript  = Join-Path $env:LOCALAPPDATA 'SteamBibliothekReport\report.ps1'
# Test switch: this file next to the script pretends that much free space (in GB)
$spaceTestFile = Join-Path $PSScriptRoot 'space_test_free_gb.txt'
# Reserve for the space check: 10 % of the game size, at least 5 GB
$spaceReserveShare = 0.10
$spaceReserveMin   = 5GB

$mqttClientId       = ($env:COMPUTERNAME.ToLower() + '-steam-installation')
$mqttJobTopic       = 'steam/job'
$mqttDiscoveryTopic = 'homeassistant/sensor/steam_installation_status/config'
$mqttCredFile       = Join-Path $env:LOCALAPPDATA 'SteamBibliothekReport\mqtt_credentials.txt'
$mqttRetainedStates = @('done', 'done_with_errors')

. (Join-Path $env:LOCALAPPDATA 'SteamBibliothekReport\mqtt_publish.ps1')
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
    Write-Log "Warning: MQTT credentials missing or incomplete in $mqttCredFile - no state messages."
}

function Send-Discovery {
    if (-not $mqttReady) { return }
    try {
        $discovery = [ordered]@{
            name                  = 'Steam job'
            object_id             = 'steam_installation_status'
            unique_id             = 'steam_installation_status'
            state_topic           = $mqttJobTopic
            value_template        = '{{ value_json.state }}'
            json_attributes_topic = $mqttJobTopic
            icon                  = 'mdi:tray-arrow-down'
            device                = [ordered]@{
                identifiers  = @('steam_pc')
                name         = 'Steam PC'
                manufacturer = 'Steam Engine'
            }
        }
        $bytes = [System.Text.Encoding]::UTF8.GetBytes(($discovery | ConvertTo-Json -Depth 4))
        Publish-MqttRetained -BrokerHost $mqttHost -Port $mqttPort -ClientId $mqttClientId `
            -Username $mqttCreds.Username -Password $mqttCreds.Password -Topic $mqttDiscoveryTopic -PayloadBytes $bytes -Qos 1 -Retain $true
    } catch {
        # Only log the error message itself, never the CONNECT payload or credentials.
        Write-Log "Warning: MQTT discovery failed: $($_.Exception.Message)"
    }
}

function Send-JobState($state, $attrs) {
    if (-not $mqttReady) { return }
    try {
        $body = [ordered]@{ state = [string]$state }
        if ($attrs) {
            foreach ($key in $attrs.Keys) { $body[$key] = $attrs[$key] }
        }
        $bodyBytes = [System.Text.Encoding]::UTF8.GetBytes(($body | ConvertTo-Json -Compress -Depth 5))
        $retain = $mqttRetainedStates -contains $state
        Publish-MqttRetained -BrokerHost $mqttHost -Port $mqttPort -ClientId $mqttClientId `
            -Username $mqttCreds.Username -Password $mqttCreds.Password -Topic $mqttJobTopic -PayloadBytes $bodyBytes -Qos 1 -Retain $retain
    } catch {
        # Only log the error message itself, never the CONNECT payload or credentials.
        Write-Log "Warning: MQTT state update failed: $($_.Exception.Message)"
    }
}

function Get-DownloadPercent($realManifestPath, $nestedManifestPath) {
    # During a steamcmd run, steamcmd writes ONLY its nested manifest (<gameDir>\steamapps\...).
    # On updates the real library manifest keeps the old, finished state - preferring it froze the
    # progress and made the download look stuck. Downloads of the Steam client are skipped before
    # (by StateFlags), so the nested manifest comes first here.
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
    # steamcmd writes BytesDownloaded into the manifest only at the start (0 % for hours on big games).
    # Its own console log is live instead: a line every ~2 s like
    # "[2026-10-15 12:05:43]  Update state (0x61) downloading, progress: 13.91 (9437184 / 67863136)".
    # The redirected standard output is buffered and of no use.
    # Returns the last line since $since (local time) or $null.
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
            # keep these before the switch, switch -Regex overwrites $matches
            $done = [int64]$matches[3]
            $total = [int64]$matches[4]
            $phase = switch -Regex ($state) {
                'download'            { 'download'; break }
                'verif|validat'       { 'verify'; break }
                'commit'              { 'commit'; break }
                'reconfig|prealloc'   { 'prepare'; break }
                default               { $state }
            }
            return [pscustomobject]@{ Time = $ts; Phase = $phase; Done = $done; Total = $total }
        }
    }
    return $null
}

function Test-SteamSessionReplaced($since) {
    # steamcmd logs in with the same account. Sometimes (not always) Steam then throws the desktop
    # client out ("Session Replaced") and it does not reconnect by itself.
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

function Restart-SteamClient($reason) {
    # Restarts the desktop client. Needed after every steamcmd install (otherwise it keeps showing
    # 'Install' instead of 'Play') and after 'Session Replaced' (otherwise it stays logged off).
    # Never while a game runs and never by force.
    if (-not (Get-Process steam -ErrorAction SilentlyContinue)) {
        Write-Log "Steam client not running - no restart needed ($reason)."
        return
    }
    $reg = Get-ItemProperty 'HKCU:\Software\Valve\Steam' -ErrorAction SilentlyContinue
    if ($reg -and [int]$reg.RunningAppID -ne 0) {
        Write-Log "Steam client restart needed ($reason), but a game is running (appid=$($reg.RunningAppID)) - no restart. Please restart Steam by hand."
        return
    }
    $exe = if ($reg -and $reg.SteamExe) { $reg.SteamExe -replace '/', '\' } else { 'C:\Program Files (x86)\Steam\steam.exe' }
    Write-Log "Restarting the Steam client ($reason)."
    Start-Process -FilePath $exe -ArgumentList '-shutdown'
    for ($w = 0; $w -lt 60 -and (Get-Process steam -ErrorAction SilentlyContinue); $w++) { Start-Sleep -Seconds 1 }
    if (Get-Process steam -ErrorAction SilentlyContinue) {
        Write-Log "Warning: the Steam client did not exit within 60 s - no restart."
        return
    }
    Start-Sleep -Seconds 3
    Start-Process -FilePath $exe -ArgumentList '-silent'
    Write-Log "Steam client restarted."
}

function Get-AppStateFlags($manifestPath) {
    if (-not (Test-Path $manifestPath)) { return $null }
    $c = Get-Content $manifestPath -Raw -ErrorAction SilentlyContinue
    if (-not $c) { return $null }
    if ($c -match '"StateFlags"\s+"(\d+)"') { return [int]$matches[1] }
    return $null
}

function ConvertFrom-Vdf([string]$text) {
    # Minimal VDF reader (key/value in quotes, blocks in {}), returns hashtables
    $root = @{}
    $stack = New-Object System.Collections.Stack
    $cur = $root
    $key = $null
    foreach ($m in [regex]::Matches($text, '"((?:[^"\\]|\\.)*)"|\{|\}')) {
        if ($m.Value -eq '{') {
            $block = @{}
            if ($null -ne $key) { $cur[$key] = $block }
            $stack.Push($cur); $cur = $block; $key = $null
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

function Get-DepotSize($app, $installedDepots, [bool]$withDlc) {
    # Size of the installation: sum of manifests.public.size.
    # Installed depots (from the manifest) always count, so language and DLC fit on updates.
    # Otherwise only Windows depots without another language, DLC depots only with $withDlc
    # (anonymously the DLC ownership is not visible). $null = unknown.
    if (-not $app -or -not ($app['depots'] -is [hashtable])) { return $null }
    [int64]$sum = 0
    $found = $false
    foreach ($id in $app['depots'].Keys) {
        if ($id -notmatch '^\d+$') { continue }
        $d = $app['depots'][$id]
        if (-not ($d -is [hashtable])) { continue }
        if ($installedDepots -notcontains $id) {
            if ($d.ContainsKey('dlcappid') -and -not $withDlc) { continue }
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
    # Anonymous first (does not log the desktop client off), only without a result with the own account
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
            return [pscustomobject]@{ InstallDir = $installDir; App = $app; Login = $(if ($login -eq 'anonymous') { 'anonymous' } else { 'account' }) }
        }
    }
    return $null
}

function Get-FreeBytes {
    if (Test-Path $spaceTestFile) {
        $t = (Get-Content $spaceTestFile -Raw -ErrorAction SilentlyContinue)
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
        Write-Log "Skipped: an installation is running already (PID $lockPid)."
        exit 0
    } else {
        Write-Log "Old lock file without a running process found, removing it."
        Remove-Item $lockFile -Force -ErrorAction SilentlyContinue
    }
}
$PID | Out-File -FilePath $lockFile -Encoding ascii -Force

try {
    Send-Discovery

    if (-not (Test-Path $steamCmdExe)) {
        Write-Log "Stopped: steamcmd.exe not found ($steamCmdExe)."
        Send-JobState 'error' @{ reason = 'steamcmd.exe not found' }
        exit 1
    }
    if (-not (Test-Path $loginFile)) {
        Write-Log "Stopped: login file missing ($loginFile). The one-time interactive login has not been done yet."
        Send-JobState 'error' @{ reason = 'no SteamCMD login stored' }
        exit 1
    }
    $steamUser = (Get-Content $loginFile -Raw).Trim()
    if ([string]::IsNullOrWhiteSpace($steamUser)) {
        Write-Log "Stopped: login file is empty ($loginFile)."
        Send-JobState 'error' @{ reason = 'login file empty' }
        exit 1
    }

    $appIds = @($JobAppIds -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ -match '^\d+$' })
    if ($appIds.Count -eq 0) {
        Write-Log "No job: no app IDs given ('$JobAppIds')."
        exit 0
    }

    $jobStartTime = (Get-Date).AddSeconds(-5)
    Write-Log "Accepted: $($appIds.Count) game(s) ($($appIds -join ', '))."
    Send-JobState 'started' @{ appids = $appIds; count = $appIds.Count }

    $anyFailed = $false
    # Result per appid for the final message (the HA push names the games)
    $resOk = New-Object System.Collections.ArrayList
    $resFailed = New-Object System.Collections.ArrayList
    $resSkipped = New-Object System.Collections.ArrayList
    $resNoSpace = New-Object System.Collections.ArrayList
    # Games without a manifest before the run = first install (for the push text)
    $resNew = New-Object System.Collections.ArrayList
    # Only real "active right now" bits: 256 Update Running, 512 Update Paused, 1024 Update Started,
    # 32768 Downloading, 65536 Staging, 131072 Committing. Bit 4 ("Fully Installed") is set on every
    # normally installed game, so it must not count as busy.
    $steamBusyBits = 231168
    for ($i = 0; $i -lt $appIds.Count; $i++) {
        $appId = $appIds[$i]
        $position = $i + 1

        try {
            Write-Log "Finding install folder and size for appid=$appId ..."
            $appInfo = Get-AppInfo $appId $steamUser
            $installDir = if ($appInfo) { $appInfo.InstallDir } else { $null }
            if (-not $installDir) {
                $anyFailed = $true
                [void]$resFailed.Add([string]$appId)
                Write-Log "ERROR: appid=$appId - install folder unknown (app_info_print empty or no match)."
                Send-JobState 'error' @{ appid = $appId; position = $position; count = $appIds.Count; reason = 'install folder unknown' }
                continue
            }

            $realManifestPath = Join-Path $libraryManifestDir ("appmanifest_{0}.acf" -f $appId)
            $wasInstalled = Test-Path $realManifestPath
            $existingFlags = Get-AppStateFlags $realManifestPath
            if ($null -ne $existingFlags -and ($existingFlags -band $steamBusyBits) -ne 0) {
                [void]$resSkipped.Add([string]$appId)
                Write-Log "Skipped: appid=$appId is being handled by the Steam client already (StateFlags=$existingFlags)."
                Send-JobState 'skipped' @{ appid = $appId; position = $position; count = $appIds.Count; reason = 'the Steam client is handling this game already' }
                continue
            }

            # Space check: missing part of the game size plus a reserve.
            # A first install counts without DLC (minimum); only a sure lack of space blocks.
            $depots = Get-InstalledDepots $realManifestPath
            $sizeBytes = $null
            try { $sizeBytes = Get-DepotSize $appInfo.App $depots $false } catch { }
            if ($depots.Count -eq 0 -and $null -ne $sizeBytes) {
                $maxBytes = $null
                try { $maxBytes = Get-DepotSize $appInfo.App $depots $true } catch { }
                if ($maxBytes -gt $sizeBytes) { Write-Log ("First install appid={0}: with all DLC it would be {1:N1} GB." -f $appId, ($maxBytes / 1GB)) }
            }
            if ($null -eq $sizeBytes) {
                Write-Log "Warning: appid=$appId - size unknown (app_info_print $($appInfo.Login)), installing without a space check."
            } else {
                $total = [int64]$sizeBytes
                $missing = [math]::Max([int64]0, $total - (Get-InstalledSize $realManifestPath))
                $reserve = [math]::Max([int64]$spaceReserveMin, [int64]($total * $spaceReserveShare))
                $neededBytes = $missing + $reserve
                $freeBytes = Get-FreeBytes
                $test = if (Test-Path $spaceTestFile) { ' (TEST VALUE from space_test_free_gb.txt)' } else { '' }
                $drive = [System.IO.Path]::GetPathRoot($libraryRoot).TrimEnd('\')
                $neededGb = [math]::Round($neededBytes / 1GB, 1)
                $freeGb = [math]::Round($freeBytes / 1GB, 1)
                Write-Log ("Space appid={0}: game {1:N1} GB, missing {2:N1} GB + reserve {3:N1} GB = {4} GB, free on {5} {6} GB{7}." -f $appId, ($total / 1GB), ($missing / 1GB), ($reserve / 1GB), $neededGb, $drive, $freeGb, $test)
                if ($freeBytes -lt $neededBytes) {
                    $anyFailed = $true
                    [void]$resNoSpace.Add([ordered]@{ appid = [string]$appId; needed_gb = $neededGb; free_gb = $freeGb; drive = $drive })
                    Write-Log "Skipped: appid=$appId - not enough space."
                    Send-JobState 'skipped' @{ appid = $appId; position = $position; count = $appIds.Count; reason = 'not enough space'; needed_gb = $neededGb; free_gb = $freeGb; drive = $drive }
                    continue
                }
            }

            $gameDir = Join-Path $commonDir $installDir
            $nestedManifestPath = Join-Path $gameDir ("steamapps\appmanifest_{0}.acf" -f $appId)

            Write-Log "Installing appid=$appId (installdir='$installDir') to $gameDir ($position of $($appIds.Count)) ..."
            # percent = download progress only and never backwards, otherwise it drops to 0 in the
            # verify phase at the end and disturbs the progress pushes.
            $maxPct = [double](Get-DownloadPercent $realManifestPath $nestedManifestPath)
            Send-JobState 'downloading' @{ appid = $appId; position = $position; count = $appIds.Count; percent = $maxPct }

            $outFile = Join-Path $PSScriptRoot ("steamcmd_last_{0}.log" -f $appId)
            $errFile = Join-Path $PSScriptRoot ("steamcmd_last_{0}_stderr.log" -f $appId)
            $argString = '+force_install_dir "' + $gameDir + '" +login ' + $steamUser + ' +app_update ' + $appId + ' validate +quit'
            $runStart = (Get-Date).AddSeconds(-1)
            $proc = Start-Process -FilePath $steamCmdExe -ArgumentList $argString -NoNewWindow -PassThru `
                -RedirectStandardOutput $outFile -RedirectStandardError $errFile

            while (-not $proc.HasExited) {
                Start-Sleep -Seconds 10
                $attrs = [ordered]@{ appid = $appId; position = $position; count = $appIds.Count }
                $prog = Get-SteamCmdProgress $runStart
                if ($prog) {
                    if ($prog.Phase -eq 'download' -and $prog.Total -gt 0) {
                        # round down: 100 % is only reported as 'installed', not already in the verify phase
                        $pct = [math]::Floor(($prog.Done / $prog.Total) * 1000) / 10
                        if ($pct -gt $maxPct) { $maxPct = $pct }
                        $attrs['downloaded_gb'] = [math]::Round($prog.Done / 1GB, 2)
                        $attrs['total_gb'] = [math]::Round($prog.Total / 1GB, 2)
                    }
                    $attrs['phase'] = $prog.Phase
                    $attrs['phase_percent'] = if ($prog.Total -gt 0) { [math]::Round(($prog.Done / $prog.Total) * 100, 1) } else { 0 }
                    $attrs['updated'] = $prog.Time.ToString('s')
                } else {
                    $pct = [double](Get-DownloadPercent $realManifestPath $nestedManifestPath)
                    if ($pct -gt $maxPct) { $maxPct = $pct }
                }
                $attrs['percent'] = $maxPct
                Send-JobState 'downloading' $attrs
            }

            $output = Get-Content $outFile -Raw -ErrorAction SilentlyContinue
            $successPattern = [regex]::Escape("Success! App '$appId'")

            if ($output -match $successPattern -and (Test-Path $nestedManifestPath)) {
                Move-Item -Path $nestedManifestPath -Destination $realManifestPath -Force
                $nestedSteamapps = Join-Path $gameDir 'steamapps'
                Remove-Item $nestedSteamapps -Recurse -Force -ErrorAction SilentlyContinue
                [void]$resOk.Add([string]$appId)
                if (-not $wasInstalled) { [void]$resNew.Add([string]$appId) }
                Write-Log "OK: appid=$appId installed/updated, manifest moved to $realManifestPath."
                Send-JobState 'installed' @{ appid = $appId; position = $position; count = $appIds.Count; percent = 100 }
            } else {
                $anyFailed = $true
                [void]$resFailed.Add([string]$appId)
                $reason = if ($output -match 'FAILED.*') { $matches[0] } elseif ($output -match 'Login Failure.*') { $matches[0] } elseif ($output -match 'Error!.*') { $matches[0] } else { "no success line in the output, see $outFile" }
                Write-Log "ERROR: appid=$appId not installed cleanly - $reason"
                Send-JobState 'error' @{ appid = $appId; position = $position; count = $appIds.Count; reason = $reason }
            }
        } catch {
            $anyFailed = $true
            if (-not $resFailed.Contains([string]$appId)) { [void]$resFailed.Add([string]$appId) }
            Write-Log "ERROR: appid=$appId - unexpected exception: $($_.Exception.Message)"
            Send-JobState 'error' @{ appid = $appId; position = $position; count = $appIds.Count; reason = $_.Exception.Message }
        }

        if (Test-Path $reportScript) {
            try {
                & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $reportScript
                Write-Log "Library report updated after appid=$appId."
            } catch {
                Write-Log "Warning: library report after appid=$appId failed: $_"
            }
        }
    }

    try {
        $reasons = @()
        if ($resOk.Count -gt 0) { $reasons += 'installed/updated: ' + ($resOk -join ', ') }
        if (Test-SteamSessionReplaced $jobStartTime) { $reasons += 'logged off by steamcmd (Session Replaced)' }
        if ($reasons.Count -gt 0) { Restart-SteamClient ($reasons -join '; ') }
    } catch {
        Write-Log "Warning: check or restart of the Steam client failed: $($_.Exception.Message)"
    }

    $result = @{ count = $appIds.Count; ok = @($resOk.ToArray()); failed = @($resFailed.ToArray()); skipped = @($resSkipped.ToArray()); no_space = @($resNoSpace.ToArray()); new = @($resNew.ToArray()) }
    if ($anyFailed) {
        Send-JobState 'done_with_errors' $result
        exit 1
    } else {
        Send-JobState 'done' $result
        exit 0
    }
} finally {
    Remove-Item $lockFile -Force -ErrorAction SilentlyContinue
}
