<#
Removes the PC side of Steam Engine. Counterpart of Install-SteamEngine.ps1.

  Only show what would happen:  powershell -ExecutionPolicy Bypass -File Uninstall-SteamEngine.ps1
  Really remove:                powershell -ExecutionPolicy Bypass -File Uninstall-SteamEngine.ps1 -Yes

What it does (with -Yes):
  1. Stops when a Steam job (install or uninstall of a game) runs right now; run it again afterwards.
  2. Removes the scheduled tasks "Steam Engine Agent" and "Steam Engine Lock" (and "Steam Engine
     Library" of 0.2 if still there) and stops the agent and the other scripts of Steam Engine that
     run from %LOCALAPPDATA%\SteamEngine (e.g. a library report). Windows autologon itself stays as
     it is (to turn it off: Set-Autologon.ps1 -State off, or Install.cmd -Update -Autologon off before
     uninstalling).
  3. Cleans up Home Assistant: clears the retained MQTT discovery of the agent and of its plugin
     entities (the entities disappear) and the retained states (steam/agent/..., steam/job,
     steam/library, steam/depots, steam/history). After step 2, so the agent cannot send them again.
  4. Deletes %LOCALAPPDATA%\SteamEngine (with the credentials).
Games, the Steam client and a SteamCMD folder of versions before 0.5 stay untouched (that folder,
C:\SteamCMD by default, can be deleted by hand). Plugins (e.g. a backup script) have their own parts
and are not removed here.
ASCII only in this file (Windows PowerShell 5.1 reads .ps1 without BOM as ANSI).
#>
param(
    [switch]$Yes
)
$ErrorActionPreference = 'Stop'

$root = Join-Path $env:LOCALAPPDATA 'SteamEngine'
$tasks = @('Steam Engine Agent', 'Steam Engine Lock', 'Steam Engine Library')
# The shared library of this package (the same version as this script), else the installed one
$publish = Join-Path (Split-Path $PSScriptRoot -Parent) 'common\mqtt_publish.ps1'
if (-not (Test-Path -LiteralPath $publish)) { $publish = Join-Path $root 'mqtt_publish.ps1' }

function Info($text) { Write-Host "   $text" }
function Warn($text) { Write-Host "   $text" -ForegroundColor Yellow }
function Invoke-Step($text, [scriptblock]$action) {
    if ($Yes) { Info $text; & $action } else { Info "(would) $text" }
}

if (-not $Yes) { Write-Host 'Dry run, nothing is changed. Use -Yes to really remove.' -ForegroundColor Yellow }

# --- 1. No Steam job may run (it would stay half done, maybe with the Steam client closed) -----------
# The job lock of install.ps1 and uninstall.ps1 (see mqtt_publish.ps1). Held until this script ends,
# so no job starts meanwhile.
$jobLock = New-Object System.Threading.Mutex($false, 'Local\SteamEngineJob')
$free = $false
try {
    $free = $jobLock.WaitOne(0)
} catch {
    # Abandoned: the last job was stopped without releasing it, none runs now
    $free = ($_.Exception -is [System.Threading.AbandonedMutexException] -or $_.Exception.InnerException -is [System.Threading.AbandonedMutexException])
}
if (-not $free) {
    Warn 'Steam Engine is installing or uninstalling a game right now. Run this again when it is done.'
    if ($Yes) { exit 1 }
}

# --- 2. Agent and tasks ------------------------------------------------------------------------------
Write-Host ''; Write-Host '== Agent and tasks' -ForegroundColor Cyan
foreach ($t in $tasks) {
    if (Get-ScheduledTask -TaskName $t -ErrorAction SilentlyContinue) { Invoke-Step "remove task $t" { Unregister-ScheduledTask -TaskName $t -Confirm:$false } }
    else { Info "There is no task $t." }
}
# Only the scripts of this Windows user (started from its own folder), not those of another user
$running = @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
    Where-Object { $_.CommandLine -and $_.CommandLine.IndexOf($root + '\', [StringComparison]::OrdinalIgnoreCase) -ge 0 })
if ($running.Count -gt 0) {
    Invoke-Step "stop the Steam agent and the other scripts of Steam Engine ($($running.Count) running)" {
        foreach ($p in $running) { Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue }
        # The broker sends the agent's last will (offline) when the connection drops; it is cleared below
        Start-Sleep -Seconds 3
    }
} else {
    Info 'The Steam agent does not run.'
}

# --- 3. Home Assistant (MQTT) --------------------------------------------------------------------
Write-Host ''; Write-Host '== Clean up Home Assistant (MQTT)' -ForegroundColor Cyan
$topics = @()
$cfg = $null
$cred = $null
try {
    . $publish
    if (-not (Get-Command Get-SteamEngineDiscovery -ErrorAction SilentlyContinue)) { throw "$publish is of an older version" }
    if ($SteamEngineNamesProblem) { throw $SteamEngineNamesProblem }
    $cfg = Get-SteamEngineConfig
    $cred = Get-MqttCredentials (Join-Path $root 'mqtt_credentials.txt')
    $topics = @(Get-SteamEngineDiscovery | ForEach-Object { $_.Topic })
    # Plugin entities: those in plugins.psd1 and those the agent announced (also of removed plugins)
    $pluginsFile = Join-Path $root 'agent\plugins.psd1'
    if (Test-Path -LiteralPath $pluginsFile) {
        try {
            $p = Import-PowerShellDataFile -LiteralPath $pluginsFile
            # A missing section would give one $null key
            if ($p.Commands -is [System.Collections.IDictionary]) { foreach ($n in @($p.Commands.Keys)) { $topics += Get-SteamEnginePluginTopic 'command' "$n" } }
            if ($p.Busy -is [System.Collections.IDictionary]) { foreach ($n in @($p.Busy.Keys)) { $topics += Get-SteamEnginePluginTopic 'busy' "$n" } }
        } catch {
            Warn "plugins.psd1 not readable ($($_.Exception.Message)); its entities are cleared only if the agent noted them."
        }
    }
    $announced = Read-SharedTextFile (Join-Path $root 'agent\announced_plugins.txt')
    if ($announced) { $topics += @($announced -split "`r?`n" | Where-Object { $_ -match '^homeassistant/' }) }
    $topics = @(@($topics) + @(Get-SteamEngineRetainedTopics) | Select-Object -Unique)
} catch {
    Warn "Home Assistant has to be cleaned up by hand (device ""Steam PC""): $($_.Exception.Message)"
    $topics = @()
}
if ($topics.Count -gt 0 -and $cred.Problem) {
    Warn "MQTT login not usable ($($cred.Problem)), Home Assistant has to be cleaned up by hand (device ""Steam PC"")."
    $topics = @()
}
foreach ($t in $topics) {
    Invoke-Step "clear $t" {
        try {
            Publish-MqttRetained -BrokerHost $cfg.MqttHost -Port $cfg.MqttPort -ClientId ('steam-engine-uninstall-' + $env:COMPUTERNAME) `
                -Username $cred.Username -Password $cred.Password -Topic $t -PayloadBytes ([byte[]]@()) -Qos 1 -Retain $true
        } catch { Warn "Warning: $t not cleared: $($_.Exception.Message)" }
    }
}

# --- 4. Files ------------------------------------------------------------------------------------
Write-Host ''; Write-Host '== Files' -ForegroundColor Cyan
if (Test-Path -LiteralPath $root) { Invoke-Step "delete folder $root" { Remove-Item -LiteralPath $root -Recurse -Force } } else { Info "There is no $root." }
Info 'Games and the Steam client stay. A SteamCMD folder of an older version (C:\SteamCMD) can be deleted by hand.'
if ($free) { try { $jobLock.ReleaseMutex() } catch { } }
Write-Host ''
if (-not $Yes) { Write-Host 'Dry run finished.' -ForegroundColor Yellow }
