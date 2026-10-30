<#
Removes the PC side of Steam Engine. Counterpart of Install-SteamEngine.ps1.

  Only show what would happen:  powershell -ExecutionPolicy Bypass -File Uninstall-SteamEngine.ps1
  Really remove:                powershell -ExecutionPolicy Bypass -File Uninstall-SteamEngine.ps1 -Yes

What it does (with -Yes):
  1. Cleans up Home Assistant: clears the retained MQTT discovery of the agent (the entities disappear)
     and the retained states (steam/agent/..., steam/job, steam/library, steam/depots, steam/history).
  2. Stops the Steam agent and removes the scheduled tasks "Steam Engine Agent" and "Steam Engine Lock"
     (and "Steam Engine Library" of 0.2 if still there). Windows autologon itself stays as it is
     (to turn it off: Set-Autologon.ps1 -State off, or Install.cmd -Autologon off before uninstalling).
  3. Deletes %LOCALAPPDATA%\SteamEngine (with the credentials).
  4. With -SteamCmd also the SteamCMD folder. Games and the Steam client stay untouched.
Plugins (e.g. a backup script) have their own parts and are not removed here.
ASCII only in this file (Windows PowerShell 5.1 reads .ps1 without BOM as ANSI).
#>
param(
    [switch]$Yes,
    [switch]$SteamCmd
)
$ErrorActionPreference = 'Stop'

$L = $env:LOCALAPPDATA
$root = Join-Path $L 'SteamEngine'
$folders = @($root)
$tasks = @('Steam Engine Agent', 'Steam Engine Lock', 'Steam Engine Library')
$publish = Join-Path $root 'mqtt_publish.ps1'

function Info($text) { Write-Host "   $text" }
function Invoke-Step($text, [scriptblock]$action) {
    if ($Yes) { Info $text; & $action } else { Info "(would) $text" }
}

# Discovery topics of the agent (as in steam-agent.ps1) and the states. The topics contain the
# discovery unique IDs, which are frozen legacy IDs (see Send-Discovery in steam-agent.ps1).
$topics = @(
    'homeassistant/binary_sensor/steam_agent_steam_laedt/config',
    'homeassistant/binary_sensor/steam_agent_steam_laeuft/config',
    'homeassistant/binary_sensor/steam_agent_spiel_laeuft/config',
    'homeassistant/binary_sensor/steam_agent_online/config',
    'homeassistant/sensor/steam_agent_bibliothek_frei/config',
    'homeassistant/sensor/steam_agent_zuletzt_aktiv/config',
    'homeassistant/sensor/steam_agent_netzwerk/config',
    'homeassistant/sensor/steam_bibliothek/config',
    'homeassistant/sensor/steam_verlauf/config',
    'homeassistant/button/steam_agent_herunterfahren/config',
    'homeassistant/button/steam_agent_neustarten/config',
    'homeassistant/button/steam_agent_sperren/config',
    'homeassistant/sensor/steam_installation_status/config',
    'steam/agent/state', 'steam/agent/status', 'steam/job', 'steam/library', 'steam/depots', 'steam/history')
$pluginsFile = Join-Path $root 'agent\plugins.psd1'
if (Test-Path $pluginsFile) {
    $p = Import-PowerShellDataFile $pluginsFile
    # A missing section would give one $null key
    if ($p.Commands) { foreach ($n in @($p.Commands.Keys)) { $topics += 'homeassistant/button/steam_agent_cmd_' + $n.ToLower() + '/config' } }
    if ($p.Busy) { foreach ($n in @($p.Busy.Keys)) { $topics += 'homeassistant/binary_sensor/steam_agent_busy_' + $n.ToLower() + '/config' } }
}

if (-not $Yes) { Write-Host 'Dry run, nothing is changed. Use -Yes to really remove.' -ForegroundColor Yellow }

Write-Host ''; Write-Host '== Clean up Home Assistant (MQTT)' -ForegroundColor Cyan
if (Test-Path $publish) {
    . $publish
    $cfg = Get-SteamEngineConfig
    $cred = Get-MqttCredentials (Join-Path $root 'mqtt_credentials.txt')
    if ($cred.Problem) {
        Write-Host "   Warning: MQTT login not usable ($($cred.Problem)), Home Assistant has to be cleaned up by hand (device ""Steam PC"")." -ForegroundColor Yellow
        $topics = @()
    }
    foreach ($t in $topics) {
        Invoke-Step "clear $t" {
            try {
                Publish-MqttRetained -BrokerHost $cfg.MqttHost -Port $cfg.MqttPort -ClientId ('steam-engine-uninstall-' + $env:COMPUTERNAME) `
                    -Username $cred.Username -Password $cred.Password -Topic $t -PayloadBytes ([byte[]]@()) -Qos 1 -Retain $true
            } catch { Write-Host "   Warning: $t not cleared: $($_.Exception.Message)" -ForegroundColor Yellow }
        }
    }
} else {
    Info 'mqtt_publish.ps1 missing, Home Assistant has to be cleaned up by hand (device "Steam PC").'
}

Write-Host ''; Write-Host '== Agent and tasks' -ForegroundColor Cyan
Invoke-Step 'stop the Steam agent' {
    # Only the agent of this Windows user (started from its own folder), not one of another user
    $agentScript = Join-Path $root 'agent\steam-agent.ps1'
    Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
        Where-Object { $_.CommandLine -and $_.CommandLine.IndexOf($agentScript, [StringComparison]::OrdinalIgnoreCase) -ge 0 } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
}
foreach ($t in $tasks) {
    if (Get-ScheduledTask -TaskName $t -ErrorAction SilentlyContinue) { Invoke-Step "remove task $t" { Unregister-ScheduledTask -TaskName $t -Confirm:$false } }
    else { Info "There is no task $t." }
}

Write-Host ''; Write-Host '== Files' -ForegroundColor Cyan
foreach ($f in $folders) {
    if (Test-Path $f) { Invoke-Step "delete folder $f" { Remove-Item $f -Recurse -Force } } else { Info "There is no $f." }
}
if ($SteamCmd) {
    $dir = 'C:\SteamCMD'
    if (Test-Path $publish) { $dir = (Get-SteamEngineConfig).SteamCmdDir }
    if (Test-Path $dir) { Invoke-Step "delete the SteamCMD folder $dir" { Remove-Item $dir -Recurse -Force } }
} else {
    Info 'SteamCMD stays (use -SteamCmd to delete it too).'
}
Write-Host ''
if (-not $Yes) { Write-Host 'Dry run finished.' -ForegroundColor Yellow }
