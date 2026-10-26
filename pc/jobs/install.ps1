# Installs or updates Steam games. Started by the Steam agent for the command
# install:<appid>,<appid>,... (see PROTOCOL.md) and reports its progress on steam/job.
# Two methods, chosen by InstallMethod in settings.psd1 (no automatic switch between them):
#   client   (default) the Steam client does the work. A first install writes a minimal
#            appmanifest and restarts the client, an update is started with steam://validate/<appid>.
#   steamcmd SteamCMD with the stored login (steam_login.txt).
# ASCII only in this file (Windows PowerShell 5.1 reads .ps1 without BOM as ANSI).
# Not -AppIds: a parameter and a later variable of the same name are the same variable in PowerShell.
param([string]$JobAppIds = '')
$ErrorActionPreference = 'Stop'

$loginFile     = Join-Path $PSScriptRoot 'steam_login.txt'
$logFile       = Join-Path $PSScriptRoot 'install.log'
$lockFile      = Join-Path $PSScriptRoot 'install.lock'
$seRoot = Join-Path $env:LOCALAPPDATA 'SteamEngine'
$reportScript  = Join-Path $seRoot 'library\report.ps1'
# Test switch: this file next to the script pretends that much free space (in GB)
$spaceTestFile = Join-Path $PSScriptRoot 'space_test_free_gb.txt'
# Reserve for the space check: 10 % of the game size, at least 5 GB
$spaceReserveShare = 0.10
$spaceReserveMin   = 5GB

$mqttClientId       = ($env:COMPUTERNAME.ToLower() + '-steam-job')
$mqttJobTopic       = 'steam/job'
# Contains the frozen legacy unique ID of the job sensor (see Send-Discovery below)
$mqttDiscoveryTopic = 'homeassistant/sensor/steam_installation_status/config'
$mqttCredFile       = Join-Path $seRoot 'mqtt_credentials.txt'
$mqttRetainedStates = @('done', 'done_with_errors')

. (Join-Path $seRoot 'mqtt_publish.ps1')
$seCfg              = Get-SteamEngineConfig
$mqttHost           = $seCfg.MqttHost
$mqttPort           = $seCfg.MqttPort
$steamCmdExe        = Join-Path $seCfg.SteamCmdDir 'steamcmd.exe'
$steamCmdConsoleLog = Join-Path $seCfg.SteamCmdDir 'logs\console_log.txt'
$steamClientConnLog = Join-Path $seCfg.SteamRoot 'logs\connection_log.txt'
$steamContentLog    = Join-Path $seCfg.SteamRoot 'logs\content_log.txt'
$installMethod      = if ("$($seCfg.InstallMethod)" -eq 'steamcmd') { 'steamcmd' } else { 'client' }
# Client method: no sign of the game in the Steam log within this time = Steam will not install it
# (not owned, unknown, Steam offline). No progress at all for the idle time = give up.
$clientStartTimeout = 300
$clientIdleTimeout  = 3600
# An error Steam does not get past within this time ends the job (Steam retries by itself every ~30 s)
$clientRetryTimeout = 600
# Less than this written (or read while checking) since the last progress is no progress:
# idle Steam writes a few KB now and then
$clientProgressBytes = 32MB
# Manifests a job could not take back (see Add-PendingCleanup)
$pendingCleanupFile = Join-Path $PSScriptRoot 'pending_manifest_cleanup.txt'
$libraryRoot        = $seCfg.InstallLibrary
$mqttCreds = Get-MqttCredentials $mqttCredFile
$mqttReady = -not ([string]::IsNullOrWhiteSpace($mqttCreds.Username) -or [string]::IsNullOrWhiteSpace($mqttCreds.Password))

function Write-Log($message) {
    "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  $message" | Add-Content -Path $logFile
}

if (-not $mqttReady) {
    Write-Log "Warning: no state messages, MQTT login not usable: $($mqttCreds.Problem) ($mqttCredFile)."
}

function Send-Discovery {
    # The same config as in steam-agent.ps1. The unique ID is a frozen legacy ID and must never change:
    # a new one orphans the entity together with its history, area and labels. default_entity_id
    # (HA 2025.10 or newer) only names an entity new to Home Assistant.
    if (-not $mqttReady) { return }
    try {
        $discovery = [ordered]@{
            name                  = 'Steam job'
            default_entity_id     = 'sensor.steam_pc_install_status'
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
    $manifestPath = if (Test-Path -LiteralPath $nestedManifestPath) { $nestedManifestPath } else { $realManifestPath }
    if (-not (Test-Path -LiteralPath $manifestPath)) { return 0 }
    $c = Get-Content -LiteralPath $manifestPath -Raw -ErrorAction SilentlyContinue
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
    # "[YYYY-MM-DD hh:mm:ss]  Update state (0x61) downloading, progress: 13.91 (9437184 / 67863136)".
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
    if (-not (Test-Path -LiteralPath $manifestPath)) { return $null }
    $c = Get-Content -LiteralPath $manifestPath -Raw -ErrorAction SilentlyContinue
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
    if (-not (Test-Path -LiteralPath $manifestPath)) { return @() }
    try {
        $st = (ConvertFrom-Vdf (Get-Content -LiteralPath $manifestPath -Raw))['AppState']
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

function Test-DriveReady($path) {
    # A library on a drive that is not there (USB disk unplugged): DriveInfo would only give $null
    try { return ([System.IO.DriveInfo]::new([System.IO.Path]::GetPathRoot($path))).IsReady } catch { return $false }
}

function Get-FreeBytes($root) {
    if (Test-Path $spaceTestFile) {
        $t = (Get-Content $spaceTestFile -Raw -ErrorAction SilentlyContinue)
        if ($t -and $t.Trim() -match '^\d+$') { return [int64]$t.Trim() * 1GB }
    }
    return [System.IO.DriveInfo]::new([System.IO.Path]::GetPathRoot($root)).AvailableFreeSpace
}

function Get-InstalledSize($manifestPath) {
    if (-not (Test-Path -LiteralPath $manifestPath)) { return [int64]0 }
    $c = Get-Content -LiteralPath $manifestPath -Raw -ErrorAction SilentlyContinue
    if ($c -match '"SizeOnDisk"\s+"(\d+)"') { return [int64]$matches[1] }
    return [int64]0
}

# --- client method ------------------------------------------------------------------------

function ConvertTo-Hashtable($o) {
    # JSON objects from Invoke-RestMethod to hashtables (Get-DepotSize expects the VDF shape)
    if ($null -eq $o) { return $null }
    if ($o -is [System.Management.Automation.PSCustomObject]) {
        $h = @{}
        foreach ($p in $o.PSObject.Properties) { $h[$p.Name] = ConvertTo-Hashtable $p.Value }
        return $h
    }
    if ($o -is [array]) { return @($o | ForEach-Object { ConvertTo-Hashtable $_ }) }
    return [string]$o
}

function Get-AppInfoOnline($appId) {
    # Install folder, name and depots from api.steamcmd.net (the same source as the update check
    # of the integration). Steam does not fill in installdir by itself for a hand-made manifest.
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    for ($try = 1; $try -le 2; $try++) {
        try {
            $r = Invoke-RestMethod -Uri ("https://api.steamcmd.net/v1/info/{0}" -f $appId) -TimeoutSec 30 -UseBasicParsing
            $app = ConvertTo-Hashtable $r.data.$appId
            if ($app -is [hashtable] -and $app['config'] -is [hashtable] -and $app['config']['installdir']) {
                $name = if ($app['common'] -is [hashtable]) { $app['common']['name'] } else { $null }
                return [pscustomobject]@{ InstallDir = $app['config']['installdir']; Name = $name; App = $app; Login = 'online' }
            }
        } catch {
            Write-Log "Warning: api.steamcmd.net for appid=$appId failed (try $try): $($_.Exception.Message)"
        }
        if ($try -lt 2) { Start-Sleep -Seconds 5 }
    }
    return $null
}

function Get-SteamLibraryPaths {
    # Paths of all Steam libraries (Get-SteamLibraryInfo in mqtt_publish.ps1: no duplicates, UTF-8)
    return @(Get-SteamLibraryInfo $seCfg.SteamRoot | ForEach-Object { $_.Path })
}

function Get-SteamClientExe {
    $reg = Get-ItemProperty 'HKCU:\Software\Valve\Steam' -ErrorAction SilentlyContinue
    if ($reg -and $reg.SteamExe) { return ($reg.SteamExe -replace '/', '\') }
    return (Join-Path $seCfg.SteamRoot 'steam.exe')
}

function Get-RunningAppId {
    $reg = Get-ItemProperty 'HKCU:\Software\Valve\Steam' -ErrorAction SilentlyContinue
    if ($reg -and $reg.RunningAppID) { return [int]$reg.RunningAppID }
    return 0
}

# Set while this job has shut the client down and not started it again (see the finally block)
$script:steamStoppedByJob = $false
# Local time of the last client start by this job (to wait for its log-on before steam://validate)
$script:steamStartedByJob = $null

function Stop-SteamClientForJob {
    # $true when the client is not running (any more). Never by force.
    if (-not (Get-Process steam -ErrorAction SilentlyContinue)) { return $true }
    $script:steamStoppedByJob = $true
    Start-Process -FilePath (Get-SteamClientExe) -ArgumentList '-shutdown'
    for ($w = 0; $w -lt 90 -and (Get-Process steam -ErrorAction SilentlyContinue); $w++) { Start-Sleep -Seconds 1 }
    return -not (Get-Process steam -ErrorAction SilentlyContinue)
}

function Start-SteamClientForJob {
    Start-Process -FilePath (Get-SteamClientExe) -ArgumentList '-silent'
    $script:steamStoppedByJob = $false
    $script:steamStartedByJob = Get-Date
}

function Wait-SteamLoggedOn($since, $timeoutSec) {
    # The client is ready for steam:// commands once connection_log shows "[Logged On" after $since
    # (local time, like the log). The wait itself is timed with a stopwatch (daylight saving).
    $inv = [System.Globalization.CultureInfo]::InvariantCulture
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    while ($sw.Elapsed.TotalSeconds -lt $timeoutSec) {
        Start-Sleep -Seconds 3
        if (-not (Test-Path $steamClientConnLog)) { continue }
        try {
            $fs = [System.IO.File]::Open($steamClientConnLog, 'Open', 'Read', 'ReadWrite')
            try {
                $n = [int][Math]::Min(65536, $fs.Length)
                [void]$fs.Seek(-$n, 'End')
                $buf = New-Object byte[] $n
                [void]$fs.Read($buf, 0, $n)
            } finally { $fs.Close() }
        } catch { continue }
        foreach ($line in ([System.Text.Encoding]::UTF8.GetString($buf) -split "`n")) {
            if ($line -match '^\[(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d)\] \[Logged On') {
                if ([datetime]::ParseExact($matches[1], 'yyyy-MM-dd HH:mm:ss', $inv) -ge $since) { return $true }
            }
        }
    }
    return $false
}

function Read-NewLogLines($path, [ref]$offset) {
    # Complete lines appended to a Steam log since $offset (bytes). Moves $offset only past the last
    # complete line, so a line Steam is still writing comes whole with the next call.
    if (-not (Test-Path -LiteralPath $path)) { return @() }
    $text = ''
    try {
        $fs = [System.IO.File]::Open($path, 'Open', 'Read', 'ReadWrite')
        try {
            $len = $fs.Length
            # Steam started a new log file
            if ($len -lt $offset.Value) { $offset.Value = 0 }
            $count = [int][Math]::Min(16MB, $len - $offset.Value)
            if ($count -le 0) { return @() }
            [void]$fs.Seek($offset.Value, 'Begin')
            $buf = New-Object byte[] $count
            $n = $fs.Read($buf, 0, $count)
            if ($n -le 0) { return @() }
            $last = [Array]::LastIndexOf($buf, [byte]10, $n - 1)
            if ($last -lt 0) { return @() }
            $text = [System.Text.Encoding]::UTF8.GetString($buf, 0, $last + 1)
            $offset.Value += $last + 1
        } finally { $fs.Close() }
    } catch { return @() }
    return @($text -split "`r?`n" | Where-Object { $_ })
}

function Get-SteamIo {
    # Bytes written/read by steam.exe. Steam does not write the download progress anywhere
    # (the manifest stays at 0 until the end), but the bytes it writes match BytesToStage.
    $p = Get-CimInstance Win32_Process -Filter "Name='steam.exe'" -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $p) { return $null }
    return [pscustomobject]@{ ProcessId = [int]$p.ProcessId; Write = [int64]$p.WriteTransferCount; Read = [int64]$p.ReadTransferCount }
}

function Get-AcfNumber($manifestPath, $key) {
    if (-not (Test-Path -LiteralPath $manifestPath)) { return $null }
    $c = Get-Content -LiteralPath $manifestPath -Raw -ErrorAction SilentlyContinue
    if ($c -and $c -match ('"' + $key + '"\s+"(\d+)"')) { return [int64]$matches[1] }
    return $null
}

function Convert-ClientPhase([string]$flags) {
    # "Running Update,Downloading,Staging," etc. from content_log
    if ($flags -match 'Committing') { return 'commit' }
    if ($flags -match 'Verifying') { return 'verify' }
    if ($flags -match 'Downloading|Staging') { return 'download' }
    if ($flags -match 'Preallocating|Reconfiguring') { return 'prepare' }
    return $null
}

function Add-PendingCleanup($appId, $manifestPath) {
    # A manifest this script wrote but could not take back now (a game runs, Steam did not exit).
    # The next job removes it (Clear-PendingManifests), otherwise it would block the shutdown for ever.
    # UTF-8 without BOM: a library path can contain non-ASCII characters
    try { [System.IO.File]::AppendAllText($pendingCleanupFile, ("{0}|{1}`r`n" -f $appId, $manifestPath), (New-Object System.Text.UTF8Encoding $false)) } catch { }
}

function Save-PendingCleanup($entries) {
    if (@($entries).Count -eq 0) {
        Remove-Item $pendingCleanupFile -Force -ErrorAction SilentlyContinue
        return
    }
    try { [System.IO.File]::WriteAllLines($pendingCleanupFile, [string[]]@($entries), (New-Object System.Text.UTF8Encoding $false)) } catch { }
}

function Remove-ManifestFiles($manifestPath, $appId) {
    Remove-Item -LiteralPath $manifestPath -Force -ErrorAction SilentlyContinue
    $dl = [System.IO.Path]::Combine((Split-Path $manifestPath -Parent), 'downloading')
    Remove-Item -LiteralPath ([System.IO.Path]::Combine($dl, $appId)) -Recurse -Force -ErrorAction SilentlyContinue
    # the wildcard only in -Filter, the folder literal (a library path may contain [ ])
    Get-ChildItem -LiteralPath $dl -Filter ("state_{0}_*" -f $appId) -File -ErrorAction SilentlyContinue |
        ForEach-Object { Remove-Item -LiteralPath $_.FullName -Force -ErrorAction SilentlyContinue }
}

function Remove-ClientManifest($manifestPath, $appId, [bool]$steamRunning = $true) {
    # Takes back a manifest written by this script that Steam never installed, otherwise it hangs
    # as "update started" for ever (and the agent reports a download that blocks the shutdown).
    # Steam keeps a known manifest in memory and writes it again on exit, so it must be closed first.
    # Returns $true when removed; otherwise the next job removes it.
    $flags = Get-AppStateFlags $manifestPath
    if ($null -eq $flags -or ($flags -band 4) -ne 0) { return $true }
    if (-not $steamRunning -and -not (Get-Process steam -ErrorAction SilentlyContinue)) {
        Remove-ManifestFiles $manifestPath $appId
        Write-Log "Unused manifest of appid=$appId removed (Steam client not running)."
        return $true
    }
    if ((Get-RunningAppId) -ne 0) {
        Write-Log "Warning: appid=$appId - a game is running, the unused manifest stays until the next job ($manifestPath)."
        Add-PendingCleanup $appId $manifestPath
        return $false
    }
    if (-not (Stop-SteamClientForJob)) {
        Write-Log "Warning: appid=$appId - the Steam client did not exit, the unused manifest stays until the next job ($manifestPath)."
        Add-PendingCleanup $appId $manifestPath
        return $false
    }
    Remove-ManifestFiles $manifestPath $appId
    Start-Sleep -Seconds 2
    Start-SteamClientForJob
    Write-Log "Unused manifest of appid=$appId removed, Steam client started again."
    return $true
}

function Clear-PendingManifests {
    # Removes manifests left behind by an earlier job (see Add-PendingCleanup) while no game runs.
    # Only a manifest Steam never took on is touched: still at 1026 as written, nothing downloaded.
    # One that Steam has started to download in the meantime stays (Steam goes on with it).
    if (-not (Test-Path $pendingCleanupFile)) { return }
    $entries = @(Get-Content $pendingCleanupFile -Encoding UTF8 -ErrorAction SilentlyContinue | Where-Object { $_ -match '^\d+\|' })
    # Entries on a drive that is not there now stay for a later job
    $keep = @($entries | Where-Object { -not (Test-DriveReady ($_ -split '\|', 2)[1]) })
    $todo = @($entries | Where-Object {
        $parts = $_ -split '\|', 2
        (Test-DriveReady $parts[1]) -and
            (Get-AppStateFlags $parts[1]) -eq 1026 -and -not (Get-AcfNumber $parts[1] 'BytesToDownload') -and
            -not (Test-Path -LiteralPath ([System.IO.Path]::Combine((Split-Path $parts[1] -Parent), 'downloading', $parts[0])))
    })
    if ($todo.Count -eq 0) {
        Save-PendingCleanup $keep
        return
    }
    if ((Get-RunningAppId) -ne 0) {
        Write-Log "Left-behind manifests ($($todo.Count)) stay, a game is running."
        return
    }
    $wasRunning = [bool](Get-Process steam -ErrorAction SilentlyContinue)
    if (-not (Stop-SteamClientForJob)) {
        Write-Log "Left-behind manifests ($($todo.Count)) stay, the Steam client did not exit."
        return
    }
    foreach ($e in $todo) {
        $parts = $e -split '\|', 2
        Remove-ManifestFiles $parts[1] $parts[0]
        Write-Log "Left-behind manifest of appid=$($parts[0]) removed ($($parts[1]))."
    }
    Save-PendingCleanup $keep
    if ($wasRunning) {
        Start-Sleep -Seconds 2
        Start-SteamClientForJob
    }
}

function Invoke-ClientInstall($appId, $appName, $installDir, $manifestPath, [bool]$wasInstalled, $position, $count) {
    # Returns @{ Result = 'ok' | 'error' | 'game_running'; Reason = '...' }
    # Elapsed times use UTC (a local clock jumps at daylight saving); log times stay local.
    $running = Get-RunningAppId
    if ($running -eq [int]$appId) {
        return @{ Result = 'game_running'; Reason = 'the game is running' }
    }
    $logOffset = if (Test-Path $steamContentLog) { (Get-Item $steamContentLog).Length } else { [int64]0 }
    $triggerUtc = [DateTime]::UtcNow
    $triggerUnix = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $createdManifest = $false

    if (-not $wasInstalled) {
        # First install: Steam reads new manifests only when it starts
        if ($running -ne 0) {
            return @{ Result = 'game_running'; Reason = "a game is running (appid=$running), the Steam client cannot restart for a first install" }
        }
        # Steam only looks at registered libraries; check before the client is touched
        $steamapps = Split-Path $manifestPath -Parent
        $library = (Split-Path $steamapps -Parent).TrimEnd('\')
        if (-not (Test-Path -LiteralPath $steamapps) -or -not ((Get-SteamLibraryPaths) | Where-Object { $_ -ieq $library })) {
            return @{ Result = 'error'; Reason = "InstallLibrary '$library' is not a Steam library (see libraryfolders.vdf)" }
        }
        if (-not (Stop-SteamClientForJob)) {
            return @{ Result = 'error'; Reason = 'the Steam client did not exit' }
        }
        $owner = ''
        foreach ($m in @(Get-ChildItem -LiteralPath $steamapps -Filter 'appmanifest_*.acf' -ErrorAction SilentlyContinue)) {
            $mc = Get-Content -LiteralPath $m.FullName -Raw -ErrorAction SilentlyContinue
            if ($mc -match '"LastOwner"\s+"([1-9]\d+)"') { $owner = $matches[1]; break }
        }
        $lines = @('"AppState"', '{',
            ("`t`"appid`"`t`t`"{0}`"" -f $appId),
            "`t`"Universe`"`t`t`"1`"")
        if ($appName) { $lines += ("`t`"name`"`t`t`"{0}`"" -f ($appName -replace '"', '')) }
        # 1026 = Update Required + Update Started: Steam starts the download right away
        $lines += "`t`"StateFlags`"`t`t`"1026`""
        $lines += ("`t`"installdir`"`t`t`"{0}`"" -f $installDir)
        if ($owner) { $lines += ("`t`"LastOwner`"`t`t`"{0}`"" -f $owner) }
        $lines += "`t`"AutoUpdateBehavior`"`t`t`"0`""
        $lines += '}'
        try {
            [System.IO.File]::WriteAllText($manifestPath, (($lines -join "`n") + "`n"), (New-Object System.Text.UTF8Encoding $false))
        } catch {
            Start-SteamClientForJob
            return @{ Result = 'error'; Reason = "manifest not written: $($_.Exception.Message)" }
        }
        $createdManifest = $true
        Write-Log "Manifest written: $manifestPath (installdir='$installDir'), starting the Steam client."
        $logOffset = if (Test-Path $steamContentLog) { (Get-Item $steamContentLog).Length } else { [int64]0 }
        Start-Sleep -Seconds 2
        Start-SteamClientForJob
        # the start timeout counts from the client start, not from before the shutdown
        $triggerUtc = [DateTime]::UtcNow
    } else {
        # Update: steam://validate starts a pending update at once ("Priority First"), without a restart
        if (-not (Get-Process steam -ErrorAction SilentlyContinue)) { Start-SteamClientForJob }
        if ($script:steamStartedByJob -and ((Get-Date) - $script:steamStartedByJob).TotalSeconds -lt 300) {
            # the client was (re)started by this job just now: wait until it is logged on
            if (-not (Wait-SteamLoggedOn $script:steamStartedByJob.AddSeconds(-1) 180)) {
                return @{ Result = 'error'; Reason = 'the Steam client did not log on' }
            }
            Start-Sleep -Seconds 5
        }
        # The log is read from before the client start ($logOffset above): Steam may have begun the
        # update by itself right after starting. Only the start timeout counts from the validate.
        $triggerUtc = [DateTime]::UtcNow
        Start-Process ("steam://validate/{0}" -f $appId)
        Write-Log "Update of appid=$appId started with steam://validate."
    }

    $activity = $false; $started = $false; $finished = $null; $lastCancel = ''; $lastResult = ''
    $failSinceUtc = $null; $suspendLogged = $false
    $phase = 'prepare'; $dlTotal = [int64]0; $stTotal = [int64]0; $maxPct = 0.0; $verifyPct = 0.0
    $ioPid = $null; $baseW = [int64]0; $baseR = [int64]0; $accW = [int64]0; $accR = [int64]0; $lastW = [int64]0; $lastR = [int64]0
    $written = [int64]0; $readBytes = [int64]0; $lastWritten = [int64]0; $lastRead = [int64]0
    $lastActivityUtc = [DateTime]::UtcNow; $noSteamSinceUtc = $null; $revalidated = 0
    $sizeOnDisk = Get-InstalledSize $manifestPath
    $appPattern = '(?i)appid ' + $appId + '\b'
    # Steam is on it already (e.g. started the update by itself after the client start): no start timeout
    $flagsNow = Get-AppStateFlags $manifestPath
    if ($wasInstalled -and $null -ne $flagsNow -and ($flagsNow -band $steamBusyBits) -ne 0) { $activity = $true }

    while ($true) {
        Start-Sleep -Seconds 10
        $nowUtc = [DateTime]::UtcNow
        foreach ($line in (Read-NewLogLines $steamContentLog ([ref]$logOffset))) {
            if ($line -notmatch $appPattern) { continue }
            $activity = $true
            $lastActivityUtc = $nowUtc
            if ($line -match 'update started : download (\d+)/(\d+),.* stage (\d+)/(\d+)') {
                $started = $true
                $dlTotal = [int64]$matches[2]
                $stTotal = [int64]$matches[4]
                # count the writes from here
                $ioPid = $null
                $accW = [int64]0; $accR = [int64]0; $lastWritten = [int64]0; $lastRead = [int64]0
                $failSinceUtc = $null
                Write-Log ("appid={0}: Steam started the download ({1:N2} GB to download, {2:N2} GB to write)." -f $appId, ($dlTotal / 1GB), ($stTotal / 1GB))
            } elseif ($line -match 'App update changed : (.+)$') {
                $p = Convert-ClientPhase $matches[1]
                if ($p) {
                    $phase = $p
                    # Steam got going again after an error (its failing retries only log 'Reconfiguring')
                    if ($p -ne 'prepare') { $failSinceUtc = $null }
                }
            } elseif ($line -match 'update canceled : (.+)$') {
                $lastCancel = $matches[1].Trim()
            } elseif ($line -match 'scheduler finished : removed from schedule \(result ([^,)]+)') {
                $res = $matches[1].Trim()
                if ($res -eq 'No Error') {
                    $finished = $res
                } else {
                    # Steam retries by itself (~30 s); only an error it does not get past ends the job
                    $lastResult = $res
                    if (-not $failSinceUtc) {
                        $failSinceUtc = $nowUtc
                        Write-Log "appid=${appId}: Steam reports '$res' ($lastCancel), waiting for Steam to retry."
                    }
                }
            } elseif ($line -match 'staying in schedule \(result ([^,)]+)' -and -not $suspendLogged) {
                $suspendLogged = $true
                Write-Log "appid=${appId}: Steam keeps the update queued ($($matches[1].Trim()), $lastCancel)."
            }
        }

        $io = Get-SteamIo
        if ($io) {
            $noSteamSinceUtc = $null
            if (-not $ioPid) { $ioPid = $io.ProcessId; $baseW = $io.Write; $baseR = $io.Read }
            elseif ($ioPid -ne $io.ProcessId) {
                # the client restarted itself: keep what the old process did, the new one counts from 0
                $accW += $lastW - $baseW; $accR += $lastR - $baseR
                $ioPid = $io.ProcessId; $baseW = [int64]0; $baseR = [int64]0
            }
            $lastW = $io.Write; $lastR = $io.Read
            $written = $accW + $lastW - $baseW
            $readBytes = $accR + $lastR - $baseR
        } elseif (-not $noSteamSinceUtc) {
            $noSteamSinceUtc = $nowUtc
        }

        # Backstop for a missed end line: the manifest says installed and updated since the start
        if (-not $finished -and $activity) {
            $f = Get-AppStateFlags $manifestPath
            $updatedAt = Get-AcfNumber $manifestPath 'LastUpdated'
            if ($null -ne $f -and ($f -band 4) -ne 0 -and ($f -band 2) -eq 0 -and ($f -band $steamBusyBits) -eq 0 -and $updatedAt -ge $triggerUnix) {
                Write-Log "appid=${appId}: manifest shows the game installed (StateFlags=$f), no end line seen."
                $finished = 'No Error'
            }
        }

        if ($finished) {
            $flags = Get-AppStateFlags $manifestPath
            for ($w = 0; $w -lt 6 -and ($null -eq $flags -or ($flags -band 4) -eq 0); $w++) {
                Start-Sleep -Seconds 5
                $flags = Get-AppStateFlags $manifestPath
            }
            if ($null -ne $flags -and ($flags -band 4) -ne 0 -and ($flags -band 2) -eq 0) {
                return @{ Result = 'ok'; Reason = '' }
            }
            if ($null -ne $flags -and ($flags -band 2) -ne 0 -and $revalidated -lt 2) {
                # verified, but the update itself is still pending: ask once more
                $revalidated++
                $finished = $null
                Write-Log "appid=$appId still needs an update after the check (StateFlags=$flags), steam://validate again."
                Start-Process ("steam://validate/{0}" -f $appId)
                continue
            }
            return @{ Result = 'error'; Reason = "Steam finished, but the game is not installed (StateFlags=$flags)" }
        }

        if ($failSinceUtc -and ($nowUtc - $failSinceUtc).TotalSeconds -gt $clientRetryTimeout) {
            $reason = "Steam: $lastResult"
            if ($lastCancel) { $reason += " ($lastCancel)" }
            if ($createdManifest -and -not $started) {
                if (-not (Remove-ClientManifest $manifestPath $appId)) { $reason += '; manifest left behind, removed by the next job' }
            } elseif ($started) {
                # the partial download stays: Steam keeps it queued and goes on by itself
                $reason += '; Steam keeps the download queued'
            }
            return @{ Result = 'error'; Reason = $reason }
        }
        if (-not $activity -and ($nowUtc - $triggerUtc).TotalSeconds -gt $clientStartTimeout) {
            $reason = 'the Steam client did not start the download (game not owned, or Steam offline)'
            if ($createdManifest -and -not (Remove-ClientManifest $manifestPath $appId)) { $reason += '; manifest left behind, removed by the next job' }
            return @{ Result = 'error'; Reason = $reason }
        }
        if ($noSteamSinceUtc -and ($nowUtc - $noSteamSinceUtc).TotalSeconds -gt 120) {
            # a manifest Steam never touched is taken back (Steam is closed, so no restart)
            if ($createdManifest -and -not $activity) { [void](Remove-ClientManifest $manifestPath $appId $false) }
            return @{ Result = 'error'; Reason = 'the Steam client is not running' }
        }
        # Real progress only: idle Steam writes a few KB now and then, a download many MB, and a check
        # of the files (also a re-check after the download started) reads many MB
        if (($written - $lastWritten) -ge $clientProgressBytes) { $lastActivityUtc = $nowUtc; $lastWritten = $written }
        if (($readBytes - $lastRead) -ge $clientProgressBytes) { $lastActivityUtc = $nowUtc; $lastRead = $readBytes }
        if (($nowUtc - $lastActivityUtc).TotalSeconds -gt $clientIdleTimeout) {
            $reason = 'no progress for 60 minutes'
            if ($lastCancel) { $reason += " ($lastCancel)" }
            return @{ Result = 'error'; Reason = $reason }
        }

        $attrs = [ordered]@{ appid = $appId; position = $position; count = $count }
        if ($started -and $stTotal -gt 0) {
            # round down: 100 % is only reported as 'installed'
            $pct = [math]::Floor([math]::Min(0.999, $written / $stTotal) * 1000) / 10
            if ($pct -gt $maxPct) { $maxPct = $pct }
            $attrs['downloaded_gb'] = [math]::Round(($dlTotal * $maxPct / 100) / 1GB, 2)
            $attrs['total_gb'] = [math]::Round($dlTotal / 1GB, 2)
        }
        $attrs['phase'] = $phase
        if ($phase -eq 'download') {
            $attrs['phase_percent'] = $maxPct
        } elseif ($phase -eq 'verify' -and $sizeOnDisk -gt 0 -and -not $started) {
            # a check before the download reads the whole game
            $v = [math]::Floor([math]::Min(0.999, $readBytes / $sizeOnDisk) * 1000) / 10
            if ($v -gt $verifyPct) { $verifyPct = $v }
            $attrs['phase_percent'] = $verifyPct
        } else {
            $attrs['phase_percent'] = 0
        }
        $attrs['updated'] = $lastActivityUtc.ToLocalTime().ToString('s')
        $attrs['percent'] = $maxPct
        Send-JobState 'downloading' $attrs
    }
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

    $steamUser = ''
    if ($installMethod -eq 'steamcmd') {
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
    }

    $appIds = @($JobAppIds -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ -match '^\d+$' })
    if ($appIds.Count -eq 0) {
        Write-Log "No job: no app IDs given ('$JobAppIds')."
        exit 0
    }

    $jobStartTime = (Get-Date).AddSeconds(-5)
    Write-Log "Accepted: $($appIds.Count) game(s) ($($appIds -join ', ')), method $installMethod."
    Send-JobState 'started' @{ appids = $appIds; count = $appIds.Count }

    $anyFailed = $false
    # Result per appid for the final message (the HA push names the games)
    $resOk = New-Object System.Collections.ArrayList
    $resFailed = New-Object System.Collections.ArrayList
    $resSkipped = New-Object System.Collections.ArrayList
    $resNoSpace = New-Object System.Collections.ArrayList
    # Not started because a game was running (client method)
    $resGameRunning = New-Object System.Collections.ArrayList
    # Games without a manifest before the run = first install (for the push text)
    $resNew = New-Object System.Collections.ArrayList
    # Only real "active right now" bits: 256 Update Running, 512 Update Paused, 1024 Update Started,
    # 32768 Downloading, 65536 Staging, 131072 Committing. Bit 4 ("Fully Installed") is set on every
    # normally installed game, so it must not count as busy.
    $steamBusyBits = 231168
    if ($installMethod -eq 'client') { Clear-PendingManifests }
    for ($i = 0; $i -lt $appIds.Count; $i++) {
        $appId = $appIds[$i]
        $position = $i + 1

        try {
            # An installed game stays in its library; only a first install goes to InstallLibrary
            $gameLibrary = $libraryRoot
            # (Path.Combine and -LiteralPath: Join-Path throws for a missing drive, [ ] would be a wildcard)
            $libInfos = @(Get-SteamLibraryInfo $seCfg.SteamRoot)
            $offlineLibrary = $null
            $found = $false
            foreach ($li in $libInfos) {
                if ($li.Ready -and (Test-Path -LiteralPath ([System.IO.Path]::Combine($li.Path, 'steamapps', ("appmanifest_{0}.acf" -f $appId))))) {
                    $gameLibrary = $li.Path; $found = $true; break
                }
            }
            if (-not $found) {
                # Steam lists the game for a library whose drive is not there (USB disk unplugged):
                # no second install elsewhere
                foreach ($li in $libInfos) { if (-not $li.DriveReady -and $li.AppIds.Contains([string]$appId)) { $offlineLibrary = $li.Path; break } }
            }
            if ($offlineLibrary) {
                $anyFailed = $true
                [void]$resFailed.Add([string]$appId)
                $reason = "the drive of the library $offlineLibrary is not available"
                Write-Log "ERROR: appid=$appId - $reason (the game is installed there)."
                Send-JobState 'error' @{ appid = $appId; position = $position; count = $appIds.Count; reason = $reason }
                continue
            }
            $realManifestPath = [System.IO.Path]::Combine($gameLibrary, 'steamapps', ("appmanifest_{0}.acf" -f $appId))
            $wasInstalled = Test-Path -LiteralPath $realManifestPath

            Write-Log "Finding install folder and size for appid=$appId ..."
            $appInfo = if ($installMethod -eq 'steamcmd') { Get-AppInfo $appId $steamUser } else { Get-AppInfoOnline $appId }
            $installDir = if ($appInfo) { $appInfo.InstallDir } else { $null }
            if (-not $installDir) {
                $anyFailed = $true
                [void]$resFailed.Add([string]$appId)
                Write-Log "ERROR: appid=$appId - install folder unknown (app info empty or no match)."
                Send-JobState 'error' @{ appid = $appId; position = $position; count = $appIds.Count; reason = 'install folder unknown' }
                continue
            }
            $existingFlags = Get-AppStateFlags $realManifestPath
            if ($null -ne $existingFlags -and ($existingFlags -band $steamBusyBits) -ne 0) {
                [void]$resSkipped.Add([string]$appId)
                Write-Log "Skipped: appid=$appId is being handled by the Steam client already (StateFlags=$existingFlags)."
                Send-JobState 'skipped' @{ appid = $appId; position = $position; count = $appIds.Count; reason = 'the Steam client is handling this game already' }
                continue
            }

            if (-not (Test-DriveReady $gameLibrary)) {
                $anyFailed = $true
                [void]$resFailed.Add([string]$appId)
                $reason = "the drive of the library $gameLibrary is not available"
                Write-Log "ERROR: appid=$appId - $reason."
                Send-JobState 'error' @{ appid = $appId; position = $position; count = $appIds.Count; reason = $reason }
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
                $freeBytes = Get-FreeBytes $gameLibrary
                $test = if (Test-Path $spaceTestFile) { ' (TEST VALUE from space_test_free_gb.txt)' } else { '' }
                $drive = [System.IO.Path]::GetPathRoot($gameLibrary).TrimEnd('\')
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

            if ($installMethod -eq 'client') {
                Write-Log "Installing appid=$appId (installdir='$installDir') with the Steam client ($position of $($appIds.Count)) ..."
                Send-JobState 'downloading' @{ appid = $appId; position = $position; count = $appIds.Count; percent = 0; phase = 'prepare'; phase_percent = 0 }
                $r = Invoke-ClientInstall $appId $appInfo.Name $installDir $realManifestPath $wasInstalled $position $appIds.Count
                if ($r.Result -eq 'ok') {
                    [void]$resOk.Add([string]$appId)
                    if (-not $wasInstalled) { [void]$resNew.Add([string]$appId) }
                    Write-Log "OK: appid=$appId installed/updated by the Steam client."
                    Send-JobState 'installed' @{ appid = $appId; position = $position; count = $appIds.Count; percent = 100 }
                } elseif ($r.Result -eq 'game_running') {
                    $anyFailed = $true
                    [void]$resGameRunning.Add([string]$appId)
                    Write-Log "Skipped: appid=$appId - $($r.Reason)."
                    Send-JobState 'skipped' @{ appid = $appId; position = $position; count = $appIds.Count; reason = $r.Reason }
                } else {
                    $anyFailed = $true
                    [void]$resFailed.Add([string]$appId)
                    Write-Log "ERROR: appid=$appId - $($r.Reason)"
                    Send-JobState 'error' @{ appid = $appId; position = $position; count = $appIds.Count; reason = $r.Reason }
                }
            } else {
                $gameDir = Join-Path (Join-Path $gameLibrary 'steamapps\common') $installDir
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

                if ($output -match $successPattern -and (Test-Path -LiteralPath $nestedManifestPath)) {
                    Move-Item -LiteralPath $nestedManifestPath -Destination $realManifestPath -Force
                    $nestedSteamapps = Join-Path $gameDir 'steamapps'
                    Remove-Item -LiteralPath $nestedSteamapps -Recurse -Force -ErrorAction SilentlyContinue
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

    # Only SteamCMD needs the client restart (the client installed the games itself otherwise)
    if ($installMethod -eq 'steamcmd') {
        try {
            $reasons = @()
            if ($resOk.Count -gt 0) { $reasons += 'installed/updated: ' + ($resOk -join ', ') }
            if (Test-SteamSessionReplaced $jobStartTime) { $reasons += 'logged off by steamcmd (Session Replaced)' }
            if ($reasons.Count -gt 0) { Restart-SteamClient ($reasons -join '; ') }
        } catch {
            Write-Log "Warning: check or restart of the Steam client failed: $($_.Exception.Message)"
        }
    }

    $result = @{ count = $appIds.Count; ok = @($resOk.ToArray()); failed = @($resFailed.ToArray()); skipped = @($resSkipped.ToArray()); no_space = @($resNoSpace.ToArray()); game_running = @($resGameRunning.ToArray()); new = @($resNew.ToArray()) }
    if ($anyFailed) {
        Send-JobState 'done_with_errors' $result
        exit 1
    } else {
        Send-JobState 'done' $result
        exit 0
    }
} finally {
    # A client this job shut down is started again, also when it exited only after the wait
    if ($installMethod -eq 'client' -and $script:steamStoppedByJob) {
        for ($w = 0; $w -lt 60 -and (Get-Process steam -ErrorAction SilentlyContinue); $w++) { Start-Sleep -Seconds 1 }
        if (-not (Get-Process steam -ErrorAction SilentlyContinue)) {
            Write-Log "Steam client started again (it was shut down by this job)."
            Start-SteamClientForJob
        }
    }
    Remove-Item $lockFile -Force -ErrorAction SilentlyContinue
}
