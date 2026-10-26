param([Parameter(Mandatory = $true)][string]$AppId)
# Uninstalls a Steam game from the libraries of the Steam client.
# Without SteamCMD: its app_uninstall does not know the client's libraries ("Not installed").
# Started by the Steam agent (command uninstall:<appid>). The result goes to Home Assistant over MQTT
# (topic steam/uninstall, see PROTOCOL.md) with a reason code on errors; afterwards it sends the library at
# once (report.ps1), so the game disappears from the lists in HA.
# ASCII only in this file (Windows PowerShell 5.1 reads .ps1 without BOM as ANSI).
$ErrorActionPreference = 'Stop'

$logFile      = Join-Path $PSScriptRoot 'uninstall.log'
$installLock  = Join-Path $PSScriptRoot 'install.lock'
$mqttClientId = ($env:COMPUTERNAME.ToLower() + '-steam-deinstallation')
$mqttTopic    = 'steam/uninstall'
$seRoot = Join-Path $env:LOCALAPPDATA 'SteamEngine'
$mqttCredFile = Join-Path $seRoot 'mqtt_credentials.txt'
$reportScript = Join-Path $seRoot 'library\report.ps1'
. (Join-Path $seRoot 'mqtt_publish.ps1')
$seCfg    = Get-SteamEngineConfig
$mqttHost = $seCfg.MqttHost
$mqttPort = $seCfg.MqttPort
# Only real "active right now" bits (like install.ps1 and steam-agent.ps1)
$steamBusyBits = 231168

function Write-Log($message) {
    "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  $message" | Add-Content -Path $logFile
}

function Send-Result($result, $name, $reason, $freeGb) {
    try {
        $creds = Get-MqttCredentials $mqttCredFile
        if ($creds.Problem) {
            Write-Log "Warning: could not report the result to HA, MQTT login not usable: $($creds.Problem)"
            return
        }
        $body = [ordered]@{ appid = $AppId; name = $name; result = $result; reason = $reason; free_gb = $freeGb }
        $bytes = [System.Text.Encoding]::UTF8.GetBytes(($body | ConvertTo-Json -Compress))
        Publish-MqttRetained -BrokerHost $mqttHost -Port $mqttPort -ClientId $mqttClientId `
            -Username $creds.Username -Password $creds.Password -Topic $mqttTopic -PayloadBytes $bytes -Qos 1 -Retain $false
    } catch {
        Write-Log "Warning: could not report the result to HA: $($_.Exception.Message)"
    }
}

# Reason codes (texts in HA): invalid_appid, job_running, not_installed, drive_unavailable,
# library_unreadable, steam_busy, unexpected_folder, game_running, steam_did_not_exit, delete_failed
function Stop-With($code, $name, $detail) {
    Write-Log "ERROR: appid=$AppId - $code$(if ($detail) { " ($detail)" })"
    Send-Result 'error' $name $code $null
    exit 1
}

function Get-SteamRoot {
    $reg = Get-ItemProperty 'HKCU:\Software\Valve\Steam' -ErrorAction SilentlyContinue
    if ($reg -and $reg.SteamPath) { return ($reg.SteamPath -replace '/', '\') }
    return 'C:\Program Files (x86)\Steam'
}


if ($AppId -notmatch '^\d+$') { Stop-With 'invalid_appid' $null }
Write-Log "Uninstall requested: appid=$AppId"

if (Test-Path $installLock) {
    $lockPid = (Get-Content $installLock -Raw -ErrorAction SilentlyContinue).Trim()
    if ($lockPid -match '^\d+$' -and (Get-Process -Id ([int]$lockPid) -ErrorAction SilentlyContinue)) {
        Stop-With 'job_running' $null
    }
}

$steamRoot = Get-SteamRoot
$manifest = $null
# Get-SteamLibraryInfo (mqtt_publish.ps1): libraries without duplicates, Ready = drive there.
# Path.Combine and -LiteralPath: Join-Path throws for a missing drive, [ ] would be a wildcard.
try { $libInfos = @(Get-SteamLibraryInfo $steamRoot) } catch { Stop-With 'library_unreadable' $null $_.Exception.Message }
foreach ($li in $libInfos) {
    if (-not $li.Ready) { continue }
    $p = [System.IO.Path]::Combine($li.Path, 'steamapps', ("appmanifest_{0}.acf" -f $AppId))
    if (Test-Path -LiteralPath $p) { $manifest = $p; $libRoot = $li.Path; break }
}
if (-not $manifest) {
    $offline = @($libInfos | Where-Object { -not $_.DriveReady -and $_.AppIds.Contains([string]$AppId) })
    if ($offline.Count -gt 0) { Stop-With 'drive_unavailable' $null $offline[0].Path }
    Stop-With 'not_installed' $null
}

# UTF-8: Steam writes the manifest without BOM (name and installdir can have non-ASCII characters)
$c = Get-Content -LiteralPath $manifest -Raw -Encoding UTF8
$name       = if ($c -match '"name"\s+"([^"]*)"') { $matches[1] } else { $AppId }
$installDir = if ($c -match '"installdir"\s+"([^"]*)"') { $matches[1] } else { '' }
$flags      = if ($c -match '"StateFlags"\s+"(\d+)"') { [int64]$matches[1] } else { 0 }
$sizeGb     = if ($c -match '"SizeOnDisk"\s+"(\d+)"') { [math]::Round([int64]$matches[1] / 1GB, 1) } else { $null }

if (($flags -band $steamBusyBits) -ne 0) { Stop-With 'steam_busy' $name "StateFlags=$flags" }
# installdir comes from the manifest; only a plain folder name may be deleted
if ([string]::IsNullOrWhiteSpace($installDir) -or $installDir -match '[\\/:]' -or $installDir -match '^\.+$') {
    Stop-With 'unexpected_folder' $name "'$installDir'"
}
$apps    = [System.IO.Path]::Combine($libRoot, 'steamapps')
$gameDir = [System.IO.Path]::Combine($apps, 'common', $installDir)

$reg = Get-ItemProperty 'HKCU:\Software\Valve\Steam' -ErrorAction SilentlyContinue
if ($reg -and [int]$reg.RunningAppID -ne 0) {
    Stop-With 'game_running' $name "appid=$($reg.RunningAppID)"
}

# Stop the Steam client, otherwise it keeps the game as installed in memory. Start it again afterwards.
$exe = if ($reg -and $reg.SteamExe) { $reg.SteamExe -replace '/', '\' } else { Join-Path $steamRoot 'steam.exe' }
$steamWasRunning = [bool](Get-Process steam -ErrorAction SilentlyContinue)
if ($steamWasRunning) {
    Write-Log 'Stopping the Steam client.'
    Start-Process -FilePath $exe -ArgumentList '-shutdown'
    for ($w = 0; $w -lt 60 -and (Get-Process steam -ErrorAction SilentlyContinue); $w++) { Start-Sleep -Seconds 1 }
    if (Get-Process steam -ErrorAction SilentlyContinue) { Stop-With 'steam_did_not_exit' $name 'within 60 s' }
    Start-Sleep -Seconds 3
}

$failure = $null
try {
    # Game files first, then the manifest: if something stays behind, Steam does not see the game as gone
    # -LiteralPath: with [ ] in the path, Test-Path would miss the folder and only the manifest would go
    if (Test-Path -LiteralPath $gameDir) { Remove-Item -LiteralPath $gameDir -Recurse -Force }
    Remove-Item -LiteralPath $manifest -Force
    foreach ($rest in @(
            [System.IO.Path]::Combine($apps, 'downloading', $AppId),
            [System.IO.Path]::Combine($apps, 'shadercache', $AppId),
            [System.IO.Path]::Combine($apps, 'workshop', 'content', $AppId),
            [System.IO.Path]::Combine($apps, 'workshop', "appworkshop_$AppId.acf"))) {
        if (Test-Path -LiteralPath $rest) { Remove-Item -LiteralPath $rest -Recurse -Force -ErrorAction SilentlyContinue }
    }
} catch {
    $failure = $_.Exception.Message
}

if ($steamWasRunning) {
    Start-Process -FilePath $exe -ArgumentList '-silent'
    Write-Log 'Steam client started again.'
}

$freeGb = $null
try { $freeGb = [math]::Round((Get-PSDrive ($libRoot.Substring(0, 1))).Free / 1GB, 1) } catch { }

if ($failure) {
    Stop-With 'delete_failed' $name $failure
}
Write-Log "OK: appid=$AppId ($name) uninstalled from $gameDir (about $sizeGb GB), free on the drive: $freeGb GB."
Send-Result 'ok' $name $null $freeGb
# Send the library at once; otherwise the agent notices the missing manifest only in its next round
if (Test-Path $reportScript) {
    try { & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $reportScript } catch { Write-Log "Warning: library report failed: $_" }
}
exit 0
