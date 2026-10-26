<#
Sets up the PC side of Steam Engine or updates it.

  Set up (new PC):       powershell -ExecutionPolicy Bypass -File Install-SteamEngine.ps1
  Update scripts only:   powershell -ExecutionPolicy Bypass -File Install-SteamEngine.ps1 -Update
  New MQTT login:        powershell -ExecutionPolicy Bypass -File Install-SteamEngine.ps1 -Update -MqttLogin
  Lock after autologon:  powershell -ExecutionPolicy Bypass -File Install-SteamEngine.ps1 -Update -LockAtLogon on
                         (-LockAtLogon off removes it again)

Layout on the PC (%LOCALAPPDATA%\SteamEngine):
  settings.psd1, mqtt_credentials.txt, mqtt_publish.ps1   shared (the MQTT password encrypted)
  agent\    steam-agent.ps1, plugins.psd1                  scheduled task "Steam Engine Agent"
            lock-at-logon.ps1                              scheduled task "Steam Engine Lock" (optional)
  jobs\     install.ps1, uninstall.ps1, steam_login.txt
  library\  report.ps1, update history                     started by the agent every 30 minutes

What it does:
  1. Checks for Windows PowerShell 5.1 and the Steam client.
  2. Moves an installation of version 0.1 (folders SteamAgent, SteamAuftrag, SteamBibliothekReport,
     tasks SteamAgent and SteamBibliothekReport, erweiterungen.psd1) to the layout above.
  3. Copies the scripts from this repository.
  4. Creates settings.psd1 (MQTT address, library, install method) and mqtt_credentials.txt, only if
     they are missing or -New is given (the MQTT login also with -MqttLogin). Passwords are asked for
     hidden and never printed. The MQTT password is stored encrypted with DPAPI, readable only for
     this Windows user on this PC; a password in plain text (older versions, or written by hand) is
     encrypted on every run, also with -Update.
  5. Only with -InstallMethod steamcmd (or InstallMethod = 'steamcmd' in settings.psd1): downloads
     SteamCMD if it is missing and guides through the first login (Steam Guard). The default method
     'client' lets the Steam client install the games and needs neither.
  6. Creates the scheduled task "Steam Engine Agent" (at logon, without a window) if it is missing or
     on a new setup, and removes the task "Steam Engine Library" of 0.2 (the agent starts the library
     report itself now). With -LockAtLogon on the task "Steam Engine Lock": it locks the screen right
     after an autologon at the PC itself (Steam and the agent keep running), so a woken PC does not
     stand open; -LockAtLogon off removes it.
  7. Restarts the agent; it sends the library about a minute later.
  8. Clears the retained messages of the old German topics (version 0.1).
Plugins (ESPHome, backup) bring their own parts; their entries in agent\plugins.psd1 stay.
For the PC to start without anyone logging in after a wake-up, it needs autologon (see the note at the end).
The switches of 0.1 still work: -Aktualisieren = -Update, -Neu = -New.
ASCII only in this file (Windows PowerShell 5.1 reads .ps1 without BOM as ANSI).
#>
param(
    [Alias('Aktualisieren')][switch]$Update,
    [Alias('Neu')][switch]$New,
    [switch]$MqttLogin,
    [ValidateSet('on', 'off')][string]$LockAtLogon,
    [string]$MqttHost,
    [string]$InstallLibrary,
    [ValidateSet('client', 'steamcmd')][string]$InstallMethod = 'client',
    [string]$SteamCmdDir = 'C:\SteamCMD'
)
$ErrorActionPreference = 'Stop'

$repoPc     = Split-Path $PSScriptRoot -Parent
$root       = Join-Path $env:LOCALAPPDATA 'SteamEngine'
$dirAgent   = Join-Path $root 'agent'
$dirJobs    = Join-Path $root 'jobs'
$dirLibrary = Join-Path $root 'library'
$cfgFile    = Join-Path $root 'settings.psd1'
$credFile   = Join-Path $root 'mqtt_credentials.txt'
$loginFile  = Join-Path $dirJobs 'steam_login.txt'
$taskAgent   = 'Steam Engine Agent'
$taskLibrary = 'Steam Engine Library'   # until 0.2; removed in step 6, the agent starts the report
$taskLock    = 'Steam Engine Lock'
# Version 0.1: folders, tasks and retained topics with German names
$oldAgent   = Join-Path $env:LOCALAPPDATA 'SteamAgent'
$oldJobs    = Join-Path $env:LOCALAPPDATA 'SteamAuftrag'
$oldReport  = Join-Path $env:LOCALAPPDATA 'SteamBibliothekReport'
$oldTasks   = @('SteamAgent', 'SteamBibliothekReport')
$oldTopics  = @('steam/installation', 'steam/bibliothek', 'steam/verlauf')

function Step($text) { Write-Host ''; Write-Host "== $text" -ForegroundColor Cyan }
function Info($text) { Write-Host "   $text" }
function Warn($text) { Write-Host "   $text" -ForegroundColor Yellow }

function Read-Value($question, $default) {
    $hint = if ($default) { " [$default]" } else { '' }
    $a = Read-Host ("   $question$hint")
    if ([string]::IsNullOrWhiteSpace($a)) { return $default }
    return $a.Trim()
}

function Read-Secret($question) {
    $s = Read-Host ("   $question") -AsSecureString
    $b = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($s)
    try { return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($b) } finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($b) }
}

function Get-SteamLibraries($steamRoot) {
    $paths = @($steamRoot)
    $vdf = Join-Path $steamRoot 'steamapps\libraryfolders.vdf'
    if (Test-Path $vdf) {
        # UTF-8 without BOM (PS 5.1 would read ANSI and garble non-ASCII paths)
        foreach ($m in [regex]::Matches((Get-Content $vdf -Raw -Encoding UTF8), '"path"\s+"([^"]+)"')) { $paths += ($m.Groups[1].Value -replace '\\\\', '\') }
    }
    # without a trailing backslash; Sort-Object -Unique ignores case
    return @($paths | ForEach-Object { $_.TrimEnd('\') } | Sort-Object -Unique)
}

function Save-TaskDefinition($name) {
    if (-not (Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue)) { return $false }
    $backup = Join-Path $dirAgent 'task_backup'
    New-Item -ItemType Directory -Force $backup | Out-Null
    Export-ScheduledTask -TaskName $name | Set-Content (Join-Path $backup ("{0}_{1}.xml" -f ($name -replace ' ', '_'), (Get-Date -Format 'yyyyMMdd_HHmmss'))) -Encoding Unicode
    return $true
}

function Register-Task($name, $script, $delay, $timeLimit) {
    $arg = '--headless powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "' + $script + '"'
    $action = New-ScheduledTaskAction -Execute 'conhost.exe' -Argument $arg
    $trigger = New-ScheduledTaskTrigger -AtLogOn -User "$env:USERDOMAIN\$env:USERNAME"
    $trigger.Delay = $delay
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances IgnoreNew `
        -ExecutionTimeLimit ([System.Xml.XmlConvert]::ToTimeSpan($timeLimit))
    $principal = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType Interactive -RunLevel Limited
    $existing = Save-TaskDefinition $name
    Register-ScheduledTask -TaskName $name -Action $action -Trigger $trigger -Settings $settings -Principal $principal -Force | Out-Null
    Info "Task $name created$(if ($existing) { ' (old definition saved in agent\task_backup)' })."
}

function Stop-Agent {
    Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object { $_.CommandLine -like '*steam-agent.ps1*' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
}

# --- 1. Requirements ------------------------------------------------------------------
Step 'Requirements'
if ($PSVersionTable.PSEdition -ne 'Desktop') { throw 'Please run with Windows PowerShell 5.1 (powershell.exe, not pwsh).' }
$reg = Get-ItemProperty 'HKCU:\Software\Valve\Steam' -ErrorAction SilentlyContinue
if (-not ($reg -and $reg.SteamPath)) { throw 'Steam client not found. Please install Steam and log in once.' }
$steamRoot = $reg.SteamPath -replace '/', '\'
Info "Steam: $steamRoot"
# The shared file first: the other scripts use its functions (a script started in between must find them)
$copies = @(
    @('common\mqtt_publish.ps1', $root),
    @('agent\steam-agent.ps1', $dirAgent),
    @('agent\lock-at-logon.ps1', $dirAgent),
    @('jobs\install.ps1', $dirJobs),
    @('jobs\uninstall.ps1', $dirJobs),
    @('library\report.ps1', $dirLibrary))
foreach ($c in $copies) {
    if (-not (Test-Path (Join-Path $repoPc $c[0]))) { throw "Source missing: $(Join-Path $repoPc $c[0]). Start the script from the repository folder pc\setup." }
}

# --- 2. Move an installation of 0.1 ---------------------------------------------------------
$moved = $false
if ((Test-Path $oldAgent) -or (Test-Path $oldJobs) -or (Test-Path $oldReport)) {
    Step 'Move the installation of version 0.1'
    $lock = Join-Path $oldJobs 'install.lock'
    if (Test-Path $lock) {
        $lockPid = (Get-Content $lock -Raw).Trim()
        if ($lockPid -match '^\d+$' -and (Get-Process -Id ([int]$lockPid) -ErrorAction SilentlyContinue)) {
            throw 'A Steam job is running (install.lock). Please try again when it is done.'
        }
    }
    foreach ($pair in @(@($oldAgent, $dirAgent), @($oldJobs, $dirJobs), @($oldReport, $dirLibrary))) {
        if ((Test-Path $pair[0]) -and (Test-Path $pair[1])) { throw "Both $($pair[0]) and $($pair[1]) exist; please merge them by hand." }
    }
    foreach ($t in $oldTasks) { Stop-ScheduledTask -TaskName $t -ErrorAction SilentlyContinue }
    Stop-Agent
    Start-Sleep 2
    New-Item -ItemType Directory -Force $root | Out-Null
    foreach ($pair in @(@($oldAgent, $dirAgent), @($oldJobs, $dirJobs), @($oldReport, $dirLibrary))) {
        if (-not (Test-Path $pair[0])) { continue }
        Move-Item $pair[0] $pair[1]
        Info "$($pair[0]) -> $($pair[1])"
    }
    # After the move, so the backup lands in the moved agent folder
    foreach ($t in $oldTasks) {
        if (Save-TaskDefinition $t) { Unregister-ScheduledTask -TaskName $t -Confirm:$false; Info "Old task $t removed (definition saved)." }
    }
    # Shared files from the old report folder to the root
    foreach ($pair in @(@('steam-engine.local.psd1', 'settings.psd1'), @('mqtt_credentials.txt', 'mqtt_credentials.txt'), @('mqtt_publish.ps1', 'mqtt_publish.ps1'))) {
        $from = Join-Path $dirLibrary $pair[0]
        if (Test-Path $from) { Move-Item $from (Join-Path $root $pair[1]) -Force; Info "$($pair[0]) -> SteamEngine\$($pair[1])" }
    }
    $moved = $true
}

# --- 3. Copy scripts ------------------------------------------------------------------
Step 'Copy scripts'
foreach ($d in $root, $dirAgent, $dirJobs, $dirLibrary) { New-Item -ItemType Directory -Force $d | Out-Null }
foreach ($c in $copies) {
    $source = Join-Path $repoPc $c[0]
    $target = Join-Path $c[1] (Split-Path $source -Leaf)
    if ((Test-Path $target) -and ((Get-FileHash $source).Hash -eq (Get-FileHash $target).Hash)) { Info "$(Split-Path $target -Leaf): unchanged"; continue }
    if (Test-Path $target) { Copy-Item $target ($target + '.bak_' + (Get-Date -Format 'yyyyMMdd_HHmmss')) }
    Copy-Item $source $target -Force
    Info "$(Split-Path $target -Leaf): updated"
}
# Plugin file of 0.1 (erweiterungen.psd1 with German keys) -> plugins.psd1
$oldPlugins = Join-Path $dirAgent 'erweiterungen.psd1'
$newPlugins = Join-Path $dirAgent 'plugins.psd1'
if ((Test-Path $oldPlugins) -and -not (Test-Path $newPlugins)) {
    $p = Import-PowerShellDataFile $oldPlugins
    $lines = @('# Plugins of the Steam agent (converted from erweiterungen.psd1 by Install-SteamEngine.ps1).', '@{', '    Commands = @{')
    foreach ($k in @($p.Befehle.Keys)) { $lines += "        $k = '$($p.Befehle[$k])'" }
    $lines += '    }', '    Busy = @{'
    foreach ($k in @($p.Belegt.Keys)) {
        $procs = (@($p.Belegt[$k].Prozesse) | ForEach-Object { "'$_'" }) -join ', '
        $after = if ($p.Belegt[$k].NachlaufSek) { [int]$p.Belegt[$k].NachlaufSek } else { 0 }
        $lines += "        $k = @{ Processes = @($procs); AfterSec = $after }"
    }
    $lines += '    }', '}'
    $lines | Set-Content $newPlugins -Encoding ascii
    Move-Item $oldPlugins ($oldPlugins + '.bak_' + (Get-Date -Format 'yyyyMMdd_HHmmss'))
    Info 'erweiterungen.psd1 converted to plugins.psd1 (old file kept as .bak).'
}

# An explicit -InstallMethod also changes an existing settings.psd1 (with -Update too)
if ((Test-Path $cfgFile) -and -not $New -and $PSBoundParameters.ContainsKey('InstallMethod')) {
    Step 'Install method'
    $before = $null
    try { $before = Import-PowerShellDataFile $cfgFile } catch { }
    if ($null -eq $before) {
        Warn 'settings.psd1 cannot be read, InstallMethod not changed. Please check the file or use -New.'
    } else {
        # Write back in the encoding the file came in (UTF-8 with BOM or ANSI), so other values stay
        $raw = [System.IO.File]::ReadAllBytes($cfgFile)
        $hasBom = $raw.Length -ge 3 -and $raw[0] -eq 0xEF -and $raw[1] -eq 0xBB -and $raw[2] -eq 0xBF
        $enc = if ($hasBom) { New-Object System.Text.UTF8Encoding $true } else { [System.Text.Encoding]::Default }
        $txt = Get-Content $cfgFile -Raw
        if ($txt -match '(?m)^\s*InstallMethod\s*=') {
            $txt = $txt -replace "(?m)^(\s*InstallMethod\s*=\s*)'[^']*'", ("`${1}'" + $InstallMethod + "'")
        } elseif ($txt -match '(?m)^\s*MqttPort\s*=') {
            $txt = $txt -replace '(?m)^(\s*MqttPort\s*=[^\r\n]*)', ("`${1}`r`n    InstallMethod  = '" + $InstallMethod + "'")
        } else {
            $txt = $txt -replace '(?m)^@\{', ("@{`r`n    InstallMethod  = '" + $InstallMethod + "'`r`n")
        }
        $bak = $cfgFile + '.bak_' + (Get-Date -Format 'yyyyMMdd_HHmmss')
        Copy-Item $cfgFile $bak
        [System.IO.File]::WriteAllText($cfgFile, $txt, $enc)
        # Check: the new value is there and nothing else changed, otherwise back to the old file
        $after = $null
        try { $after = Import-PowerShellDataFile $cfgFile } catch { }
        $same = $null -ne $after -and $after.InstallMethod -eq $InstallMethod
        if ($same) {
            foreach ($k in @($before.Keys) + @($after.Keys)) {
                if ($k -ne 'InstallMethod' -and "$($before[$k])" -ne "$($after[$k])") { $same = $false }
            }
        }
        if ($same) {
            Info "InstallMethod set to '$InstallMethod' in settings.psd1 (old file kept as .bak)."
        } else {
            Copy-Item $bak $cfgFile -Force
            Warn "Could not set InstallMethod in settings.psd1 (old file restored), please edit it by hand."
        }
    }
    # A SteamCMD that is set up already (e.g. from 0.2) is used as it is
    if ($Update -and $InstallMethod -eq 'steamcmd') {
        $cmdDir = if ($before -and $before.SteamCmdDir) { $before.SteamCmdDir } else { $SteamCmdDir }
        if (-not (Test-Path (Join-Path $cmdDir 'steamcmd.exe')) -or -not (Test-Path $loginFile)) {
            Warn 'Run the setup once more without -Update to download SteamCMD and store its login.'
        }
    }
}

if (-not $Update) {
    # --- 4. Settings and credentials ----------------------------------------------------
    Step 'Settings'
    if ((Test-Path $cfgFile) -and -not $New) {
        Info "settings.psd1 exists, kept (use -New to create it again)."
    } else {
        # -New: a method and SteamCMD folder chosen before stay unless given again
        $old = $null
        if (Test-Path $cfgFile) { try { $old = Import-PowerShellDataFile $cfgFile } catch { } }
        if ($old) {
            if (-not $PSBoundParameters.ContainsKey('InstallMethod') -and $old.InstallMethod -in @('client', 'steamcmd')) { $InstallMethod = $old.InstallMethod }
            if (-not $PSBoundParameters.ContainsKey('SteamCmdDir') -and $old.SteamCmdDir) { $SteamCmdDir = $old.SteamCmdDir }
        }
        # @(): with only the main Steam folder the function gives one string, not a list
        $libs = @(Get-SteamLibraries $steamRoot)
        Info 'Steam libraries:'
        for ($i = 0; $i -lt $libs.Count; $i++) {
            $drive = $null
            try { $drive = [IO.DriveInfo]::new([IO.Path]::GetPathRoot($libs[$i])) } catch { }
            if ($drive -and $drive.IsReady) {
                Info ("  [{0}] {1} ({2} GB free)" -f ($i + 1), $libs[$i], [math]::Floor($drive.AvailableFreeSpace / 1GB))
            } else {
                Info ("  [{0}] {1} (drive not available)" -f ($i + 1), $libs[$i])
            }
        }
        if (-not $MqttHost) { $MqttHost = Read-Value 'Address of the MQTT broker (Home Assistant)' 'homeassistant.local' }
        if (-not $InstallLibrary) {
            $choice = Read-Value 'Which library should games be installed to? Number' '1'
            $n = 0
            if (-not [int]::TryParse("$choice", [ref]$n) -or $n -lt 1 -or $n -gt $libs.Count) { throw "Invalid library number '$choice' (1 to $($libs.Count))." }
            $InstallLibrary = $libs[$n - 1]
        }
        # Single quotes doubled (a path like D:\Bob's Games), also the typographic ones PowerShell takes
        # as quotes (U+2018..U+201B); UTF-8 with BOM, so a library path with non-ASCII characters
        # (E:\Jeux Video with an accent) stays intact
        $quoteChars = "['" + [char]0x2018 + [char]0x2019 + [char]0x201A + [char]0x201B + "]"
        $q = { param($v) "$v" -replace $quoteChars, '$0$0' }
        @(
            '# Local settings of Steam Engine, created by Install-SteamEngine.ps1. Not for the repository.',
            '@{',
            "    MqttHost       = '$(& $q $MqttHost)'",
            '    MqttPort       = 1883',
            "    InstallMethod  = '$InstallMethod'",
            "    SteamCmdDir    = '$(& $q $SteamCmdDir)'",
            "    InstallLibrary = '$(& $q $InstallLibrary)'",
            '}'
        ) | Set-Content $cfgFile -Encoding UTF8
        # Read it back once: a file the scripts cannot read would make them run on defaults silently
        $check = $null
        try { $check = Import-PowerShellDataFile $cfgFile } catch { }
        if ($null -eq $check -or $check.InstallLibrary -ne $InstallLibrary -or $check.MqttHost -ne $MqttHost) {
            throw "settings.psd1 could not be written readably ($cfgFile). Please check the values and run the setup again."
        }
        Info "settings.psd1 created (MQTT $MqttHost, library $InstallLibrary)."
    }

}

# --- 4b. MQTT login (also with -Update: a password in plain text gets encrypted) ---------------
Step 'MQTT login'
# The shared file was copied in step 3; it reads and writes mqtt_credentials.txt
. (Join-Path $root 'mqtt_publish.ps1')
$current = Get-MqttCredentials $credFile
if ($New -or $MqttLogin -or (-not $Update -and -not (Test-Path $credFile))) {
    Info 'A user of the Mosquitto broker in Home Assistant (Settings > People > Users, or the Mosquitto login).'
    $u = Read-Value 'MQTT user' $current.Username
    $pw = Read-Secret 'MQTT password (not shown)'
    if ([string]::IsNullOrWhiteSpace($u) -or [string]::IsNullOrWhiteSpace($pw)) { throw 'MQTT user and password are needed, nothing was changed.' }
    Save-MqttCredentials $credFile $u $pw
    $pw = $null
    Info 'mqtt_credentials.txt saved, the password encrypted for this Windows user.'
} elseif ($current.PlainText -and -not $current.Problem) {
    # A plain file keeps working, so a failure here (read-only file) does not stop the update
    try {
        Save-MqttCredentials $credFile $current.Username $current.Password
        Info 'mqtt_credentials.txt: the password is now encrypted for this Windows user.'
    } catch {
        Warn "mqtt_credentials.txt: could not encrypt the password, it stays in plain text ($($_.Exception.Message))."
    }
} elseif ($current.Problem) {
    Warn "mqtt_credentials.txt: $($current.Problem)."
} else {
    Info 'mqtt_credentials.txt exists, kept (password encrypted).'
}
$current = $null

if (-not $Update) {
    # --- 5. SteamCMD (only for InstallMethod 'steamcmd') -----------------------------------
    Step 'SteamCMD'
    $cfgNow = $null
    try { $cfgNow = Import-PowerShellDataFile $cfgFile } catch { }
    $useSteamCmd = ($null -ne $cfgNow -and $cfgNow.InstallMethod -eq 'steamcmd')
    # install.ps1 takes the SteamCMD folder from settings.psd1, so the setup uses the same one
    if ($null -ne $cfgNow -and $cfgNow.SteamCmdDir) {
        if ($PSBoundParameters.ContainsKey('SteamCmdDir') -and $SteamCmdDir -ne $cfgNow.SteamCmdDir) {
            Warn "settings.psd1 names $($cfgNow.SteamCmdDir) as SteamCMD folder; that one is used (edit the file to change it)."
        }
        $SteamCmdDir = $cfgNow.SteamCmdDir
    }
    if (-not $useSteamCmd) {
        Info "Install method 'client': the Steam client installs the games, SteamCMD is not needed."
    } else {
        $steamCmdExe = Join-Path $SteamCmdDir 'steamcmd.exe'
        if (-not (Test-Path $steamCmdExe)) {
            if ($SteamCmdDir -match '[^\x00-\x7F]') { throw "The SteamCMD folder must not contain non-ASCII characters ($SteamCmdDir)." }
            New-Item -ItemType Directory -Force $SteamCmdDir | Out-Null
            $zip = Join-Path $env:TEMP 'steamcmd.zip'
            Info 'Downloading SteamCMD from Valve ...'
            Invoke-WebRequest -Uri 'https://steamcdn-a.akamaihd.net/client/installer/steamcmd.zip' -OutFile $zip -UseBasicParsing
            Expand-Archive $zip -DestinationPath $SteamCmdDir -Force
            Remove-Item $zip -Force
            Info "SteamCMD is in $SteamCmdDir."
        } else {
            Info "SteamCMD found ($steamCmdExe)."
        }
        if ((Test-Path $loginFile) -and -not $New) {
            Info 'steam_login.txt exists, the SteamCMD login stays.'
        } else {
            $steamUser = Read-Value 'Steam account name for SteamCMD (the same as in the Steam client)' ''
            Info 'SteamCMD opens now: enter the password and the Steam Guard code, then type "quit".'
            Start-Process -FilePath $steamCmdExe -ArgumentList ('+login ' + $steamUser) -Wait
            Set-Content $loginFile $steamUser -Encoding ascii
            Info 'steam_login.txt created.'
        }
    }
}

# --- 6. Scheduled task -------------------------------------------------------------------
if (-not $Update -or $moved -or -not (Get-ScheduledTask -TaskName $taskAgent -ErrorAction SilentlyContinue)) {
    Step 'Scheduled task'
    Register-Task $taskAgent (Join-Path $dirAgent 'steam-agent.ps1') 'PT1M' 'PT0S'
}
# Until 0.2 the library report had a task of its own; the agent copied in step 3 starts it now
if (Get-ScheduledTask -TaskName $taskLibrary -ErrorAction SilentlyContinue) {
    Step 'Remove the task of the library report'
    Stop-ScheduledTask -TaskName $taskLibrary -ErrorAction SilentlyContinue
    [void](Save-TaskDefinition $taskLibrary)
    Unregister-ScheduledTask -TaskName $taskLibrary -Confirm:$false
    Info "Task $taskLibrary removed, the agent starts the library report now (definition saved in agent\task_backup)."
}
if ($LockAtLogon -eq 'on') {
    Step 'Lock at logon'
    Register-Task $taskLock (Join-Path $dirAgent 'lock-at-logon.ps1') 'PT0S' 'PT1M'
    Info 'After an autologon at the PC the screen is locked at once; Steam and the agent keep running.'
} elseif ($LockAtLogon -eq 'off' -and (Get-ScheduledTask -TaskName $taskLock -ErrorAction SilentlyContinue)) {
    Step 'Lock at logon'
    Unregister-ScheduledTask -TaskName $taskLock -Confirm:$false
    Info "Task $taskLock removed."
}

# --- 7. Restart the agent ------------------------------------------------------------------
Step 'Restart the Steam agent'
Stop-Agent
Start-Sleep 2
Start-ScheduledTask -TaskName $taskAgent
Start-Sleep 10
$log = Join-Path $dirAgent 'steam-agent.log'
if (Test-Path $log) { Get-Content $log -Tail 2 | ForEach-Object { Info ($_.Substring(0, [Math]::Min(240, $_.Length))) } }
Info 'The agent sends the library in about a minute.'

# --- 8. Clear the old topics of 0.1 ------------------------------------------------------
Step 'Clear old topics'
if (Test-Path $credFile) {
    . (Join-Path $root 'mqtt_publish.ps1')
    $cfg = Get-SteamEngineConfig
    $cred = Get-MqttCredentials $credFile
    if ($cred.Problem) { Warn "Old topics not cleared, MQTT login: $($cred.Problem)."; $oldTopics = @() }
    foreach ($t in $oldTopics) {
        try {
            Publish-MqttRetained -BrokerHost $cfg.MqttHost -Port $cfg.MqttPort -ClientId ('steam-engine-setup-' + $env:COMPUTERNAME) `
                -Username $cred.Username -Password $cred.Password -Topic $t -PayloadBytes ([byte[]]@()) -Qos 1 -Retain $true
            Info "$t cleared."
        } catch { Warn "$t not cleared: $($_.Exception.Message)" }
    }
}

Step 'Done'
if ($moved) {
    Warn 'Moved from version 0.1: plugin scripts outside of this repository that use the old folders'
    Warn '(e.g. SteamBibliothekReport\mqtt_publish.ps1) need the new paths in %LOCALAPPDATA%\SteamEngine.'
}
if (-not $Update) {
    $w = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon' -ErrorAction SilentlyContinue
    if ($w.AutoAdminLogon -ne '1') {
        Warn 'Autologon is off. For Home Assistant to wake the PC and let Steam work without anyone logging in,'
        Warn 'set up autologon, best with "Autologon" from Sysinternals (stores the password encrypted):'
        Warn 'https://learn.microsoft.com/sysinternals/downloads/autologon'
        # "Only allow Windows Hello sign-in" hides the password sign-in that autologon needs
        $pl = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\PasswordLess\Device' -ErrorAction SilentlyContinue
        if ($pl -and $pl.DevicePasswordLessBuildVersion -eq 2) {
            Warn 'First turn off "For improved security, only allow Windows Hello sign-in" (Settings > Accounts >'
            Warn 'Sign-in options), otherwise autologon cannot sign in with the password.'
        }
    } elseif (-not (Get-ScheduledTask -TaskName $taskLock -ErrorAction SilentlyContinue)) {
        Info 'Autologon is on. To lock the screen right after it (Steam keeps running): -Update -LockAtLogon on'
    }
    Info 'In Home Assistant: check the MQTT integration and add the Steam Engine integration; the device "Steam PC" appears.'
}
