<#
Sets up the PC side of Steam Engine or updates it.

  Set up (new PC):       powershell -ExecutionPolicy Bypass -File Install-SteamEngine.ps1
  Update scripts only:   powershell -ExecutionPolicy Bypass -File Install-SteamEngine.ps1 -Update
  New MQTT login:        powershell -ExecutionPolicy Bypass -File Install-SteamEngine.ps1 -Update -MqttLogin
  Autologon:             powershell -ExecutionPolicy Bypass -File Install-SteamEngine.ps1 -Update -Autologon on
                         (-Autologon off turns it off; see Set-Autologon.ps1)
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
  2. Copies the scripts from this repository.
  3. Creates settings.psd1 (MQTT address, library, install method) and mqtt_credentials.txt, only if
     they are missing or -New is given (the MQTT login also with -MqttLogin). Passwords are asked for
     hidden and never printed. The MQTT password is stored encrypted with DPAPI, readable only for
     this Windows user on this PC; a password in plain text (older versions, or written by hand) is
     encrypted on every run, also with -Update. A new login is tried with the broker before it is
     saved (three tries; an unreachable broker asks for its address again if that was asked in this
     run); a kept login is tried too, a failure then only warns.
  4. Only with -InstallMethod steamcmd (or InstallMethod = 'steamcmd' in settings.psd1): downloads
     SteamCMD if it is missing and guides through the first login (Steam Guard). The default method
     'client' lets the Steam client install the games and needs neither.
  5. Creates the scheduled task "Steam Engine Agent" (at logon, without a window) if it is missing or
     on a new setup, and removes the task "Steam Engine Library" of 0.2 (the agent starts the library
     report itself now). With -Autologon on|off it turns Windows autologon on or off with
     Set-Autologon.ps1 (password checked first and stored encrypted, asked for in a window with
     administrator rights); a setup without -Update asks for it while autologon is off.
     With -LockAtLogon on the task "Steam Engine Lock": it locks the screen right
     after an autologon at the PC itself (Steam and the agent keep running), so a woken PC does not
     stand open; -LockAtLogon off removes it. A setup without -Update asks for it if the task is
     missing and -LockAtLogon is not given.
  6. Restarts the agent, checks that it runs and says what is left to do in Home Assistant.
Plugins (e.g. a backup script) bring their own parts; their entries in agent\plugins.psd1 stay.
For the PC to start without anyone logging in after a wake-up, it needs autologon (step 5).
ASCII only in this file (Windows PowerShell 5.1 reads .ps1 without BOM as ANSI).
#>
param(
    [switch]$Update,
    [switch]$New,
    [switch]$MqttLogin,
    [ValidateSet('on', 'off')][string]$Autologon,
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
$taskLibrary = 'Steam Engine Library'   # until 0.2; removed in step 5, the agent starts the report
$taskLock    = 'Steam Engine Lock'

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

function Read-YesNo($question, [bool]$default) {
    $hint = if ($default) { 'Y/n' } else { 'y/N' }
    $a = Read-Host ("   $question [$hint]")
    if ([string]::IsNullOrWhiteSpace($a)) { return $default }
    return ($a.Trim() -match '^(y|yes|j|ja)$')
}

# Tries the MQTT login with an empty retained message to a topic nothing uses (it keeps nothing on
# the broker). Needs mqtt_publish.ps1. Returns $null if it works, else @{ Kind; Message } with Kind
# 'login' (user or password refused), 'network' (broker not reachable) or 'other'.
function Test-MqttLogin($hostName, [int]$port, $user, $password) {
    try {
        Publish-MqttRetained -BrokerHost $hostName -Port $port -ClientId ('steam-engine-setup-' + $env:COMPUTERNAME.ToLower()) `
            -Username $user -Password $password -Topic 'steam/setup/test' -PayloadBytes ([byte[]]@()) -Qos 1 -Retain $true -TimeoutMs 5000
        return $null
    } catch {
        # The messages of Publish-MqttRetained never contain the login
        $m = $_.Exception.GetBaseException().Message.TrimEnd('.')
        if ($m -match 'return code (\d+)') {
            if ([int]$matches[1] -in 4, 5) { return @{ Kind = 'login'; Message = 'The MQTT broker refused the login: user or password wrong, or the user may not use MQTT.' } }
            return @{ Kind = 'other'; Message = "The MQTT broker refused the connection ($m)." }
        }
        return @{ Kind = 'network'; Message = "The MQTT broker ${hostName}:$port is not reachable ($m)." }
    }
}

# Writes settings.psd1 from $MqttHost, $InstallMethod, $SteamCmdDir and $InstallLibrary
function Save-Settings {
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
    Info "settings.psd1 saved (MQTT $MqttHost, library $InstallLibrary)."
}

function Get-SteamLibraries($steamRoot) {
    $paths = @($steamRoot)
    $vdf = Join-Path $steamRoot 'steamapps\libraryfolders.vdf'
    if (Test-Path $vdf) {
        # UTF-8 without BOM (PS 5.1 would read ANSI and garble non-ASCII paths)
        foreach ($m in [regex]::Matches((Get-Content $vdf -Raw -Encoding UTF8), '"path"\s+"([^"]+)"')) { $paths += ($m.Groups[1].Value -replace '\\\\', '\') }
    }
    # without a trailing backslash, in the spelling of the file system (Steam keeps its own folder in
    # lower case, c:\program files (x86)\steam); Sort-Object -Unique ignores case
    return @($paths | ForEach-Object { Get-ActualPath $_.TrimEnd('\') } | Sort-Object -Unique)
}

# A path as the file system spells it; unchanged if a part of it does not exist
function Get-ActualPath($path) {
    try {
        $dir = [IO.DirectoryInfo]::new($path)
        $parts = @()
        while ($dir.Parent) {
            $match = @($dir.Parent.GetFileSystemInfos($dir.Name))
            if ($match.Count -ne 1) { return $path }
            $parts = @($match[0].Name) + $parts
            $dir = $dir.Parent
        }
        return (Join-Path $dir.Name.ToUpper() ($parts -join '\'))
    } catch { return $path }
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

# Only the agent of this Windows user (started from its own folder): an agent of another user on the
# same PC stays, and stopping it would need administrator rights
function Get-AgentProcess {
    $script = Join-Path $dirAgent 'steam-agent.ps1'
    Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object { $_.CommandLine -and $_.CommandLine.IndexOf($script, [StringComparison]::OrdinalIgnoreCase) -ge 0 }
}

function Stop-Agent {
    Get-AgentProcess | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
}

# A first setup on this PC (for the hints at the end)
$firstSetup = -not (Test-Path $cfgFile)
$settingsSaved = $false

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

# --- 2. Copy scripts ------------------------------------------------------------------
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
    # --- 3. Settings and credentials ----------------------------------------------------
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
        if (-not $InstallLibrary) {
            if ($libs.Count -eq 1) {
                $InstallLibrary = $libs[0]
                Info "New games will be installed to the only Steam library: $InstallLibrary"
            } else {
                Info 'Your Steam libraries:'
                for ($i = 0; $i -lt $libs.Count; $i++) {
                    $drive = $null
                    try { $drive = [IO.DriveInfo]::new([IO.Path]::GetPathRoot($libs[$i])) } catch { }
                    if ($drive -and $drive.IsReady) {
                        Info ("  {0} = {1} ({2} GB free)" -f ($i + 1), $libs[$i], [math]::Floor($drive.AvailableFreeSpace / 1GB))
                    } else {
                        Info ("  {0} = {1} (drive not available)" -f ($i + 1), $libs[$i])
                    }
                }
                for ($try = 1; -not $InstallLibrary; $try++) {
                    $choice = Read-Value "Which of them should new games be installed to? Type its number (1 to $($libs.Count)) and press Enter, or just Enter for" '1'
                    $n = 0
                    if ([int]::TryParse("$choice", [ref]$n) -and $n -ge 1 -and $n -le $libs.Count) {
                        $InstallLibrary = $libs[$n - 1]
                    } elseif ($try -ge 3) {
                        throw "Invalid library number '$choice' (1 to $($libs.Count))."
                    } else {
                        Warn "'$choice' is not one of the numbers 1 to $($libs.Count)."
                    }
                }
            }
        }
        if (-not $MqttHost) { $MqttHost = Read-Value 'Address of the MQTT broker (Home Assistant)' 'homeassistant.local' }
        Save-Settings
        $settingsSaved = $true
    }

}

# --- 3b. MQTT login (also with -Update: a password in plain text gets encrypted) ---------------
Step 'MQTT login'
# The shared file was copied in step 2; it reads and writes mqtt_credentials.txt
. (Join-Path $root 'mqtt_publish.ps1')
$current = Get-MqttCredentials $credFile
$loginOk = $false
$loginTested = $false
if ($New -or $MqttLogin -or (-not $Update -and -not (Test-Path $credFile))) {
    Info 'A user of the Mosquitto broker in Home Assistant (Settings > People > Users, or the Mosquitto login).'
    $cfg = Get-SteamEngineConfig
    $u = $current.Username
    $askLogin = $true
    $saveUnchecked = $false
    # Three tries; a broker that is not reachable asks for its address again (only if it was asked
    # in this run), a refused login for user and password
    for ($try = 1; $try -le 3 -and -not $loginOk -and -not $saveUnchecked; $try++) {
        if ($askLogin) {
            $u = Read-Value 'MQTT user' $u
            $pw = Read-Secret 'MQTT password (not shown)'
            if ([string]::IsNullOrWhiteSpace($u) -or [string]::IsNullOrWhiteSpace($pw)) { throw 'MQTT user and password are needed, nothing was changed.' }
        }
        $problem = Test-MqttLogin $cfg.MqttHost $cfg.MqttPort $u $pw
        if (-not $problem) { $loginOk = $true; break }
        Warn $problem.Message
        $askLogin = ($problem.Kind -ne 'network')
        if ($problem.Kind -eq 'network' -and $try -lt 3) {
            if ($settingsSaved) {
                $MqttHost = Read-Value 'Address of the MQTT broker (Home Assistant)' $cfg.MqttHost
                Save-Settings
                $cfg = Get-SteamEngineConfig
            } elseif (Read-YesNo "Save the login anyway (the address $($cfg.MqttHost) is in settings.psd1)?" $false) {
                $saveUnchecked = $true
            } else {
                break
            }
        }
    }
    if (-not $loginOk -and -not $saveUnchecked) {
        $pw = $null
        throw 'The MQTT login did not work, it was not saved. Check that Home Assistant runs, its MQTT broker and the MQTT user, then run the setup again.'
    }
    Save-MqttCredentials $credFile $u $pw
    $pw = $null
    $loginTested = $true
    if ($loginOk) { Info "The login works (broker $($cfg.MqttHost))." }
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
# A login that was kept: check it, but do not stop (Home Assistant may just be restarting)
if (-not $loginTested) {
    $kept = Get-MqttCredentials $credFile
    if (-not $kept.Problem) {
        $cfg = Get-SteamEngineConfig
        $problem = Test-MqttLogin $cfg.MqttHost $cfg.MqttPort $kept.Username $kept.Password
        if ($problem) {
            Warn $problem.Message
            if ($problem.Kind -eq 'login') { Warn 'Enter it again with: Install.cmd -MqttLogin' }
            Warn 'Until this works the agent cannot reach Home Assistant.'
        } else {
            $loginOk = $true
            Info "The login works (broker $($cfg.MqttHost))."
        }
    }
    $kept = $null
}

if (-not $Update) {
    # --- 4. SteamCMD (only for InstallMethod 'steamcmd') -----------------------------------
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

# --- 5. Scheduled task -------------------------------------------------------------------
if (-not $Update -or -not (Get-ScheduledTask -TaskName $taskAgent -ErrorAction SilentlyContinue)) {
    Step 'Scheduled task'
    Register-Task $taskAgent (Join-Path $dirAgent 'steam-agent.ps1') 'PT1M' 'PT0S'
}
# Until 0.2 the library report had a task of its own; the agent copied in step 2 starts it now
if (Get-ScheduledTask -TaskName $taskLibrary -ErrorAction SilentlyContinue) {
    Step 'Remove the task of the library report'
    Stop-ScheduledTask -TaskName $taskLibrary -ErrorAction SilentlyContinue
    [void](Save-TaskDefinition $taskLibrary)
    Unregister-ScheduledTask -TaskName $taskLibrary -Confirm:$false
    Info "Task $taskLibrary removed, the agent starts the library report now (definition saved in agent\task_backup)."
}
# Autologon: a setup without -Update asks while it is off. Set-Autologon.ps1 asks for the password
# in a window with administrator rights; this script keeps running without them.
$winlogon = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon' -ErrorAction SilentlyContinue
$autologonAsked = $false
if (-not $Update -and -not $Autologon -and $winlogon.AutoAdminLogon -ne '1') {
    Step 'Autologon'
    $autologonAsked = $true
    Info 'When Home Assistant wakes this PC, Windows has to sign in by itself (autologon), or Steam cannot work.'
    Info 'The password is checked first and stored encrypted by Windows, as Sysinternals Autologon does.'
    if (Read-YesNo 'Set up autologon now?' $true) { $Autologon = 'on' } else { Info 'Not set up (later: Install.cmd -Autologon on).' }
}
if ($Autologon) {
    if (-not $autologonAsked) { Step 'Autologon' }
    & (Join-Path $PSScriptRoot 'Set-Autologon.ps1') -State $Autologon
}
# A setup without -Update asks once (the task does nothing while autologon is off, so it can come first)
$lockAsked = $false
if (-not $Update -and -not $LockAtLogon -and -not (Get-ScheduledTask -TaskName $taskLock -ErrorAction SilentlyContinue)) {
    Step 'Lock at logon'
    $lockAsked = $true
    Info 'When Home Assistant wakes this PC, Windows signs in by itself (autologon) and the PC stands open.'
    Info 'Steam Engine can lock the screen right after such a logon; Steam and the agent keep running.'
    if (Read-YesNo 'Lock the screen after an automatic logon?' $true) { $LockAtLogon = 'on' } else { Info 'Not set up (later: Install.cmd -LockAtLogon on).' }
}
if ($LockAtLogon -eq 'on') {
    if (-not $lockAsked) { Step 'Lock at logon' }
    Register-Task $taskLock (Join-Path $dirAgent 'lock-at-logon.ps1') 'PT0S' 'PT1M'
    Info 'After an autologon at the PC the screen is locked at once; Steam and the agent keep running.'
} elseif ($LockAtLogon -eq 'off' -and (Get-ScheduledTask -TaskName $taskLock -ErrorAction SilentlyContinue)) {
    Step 'Lock at logon'
    Unregister-ScheduledTask -TaskName $taskLock -Confirm:$false
    Info "Task $taskLock removed."
}

# --- 6. Restart the agent ------------------------------------------------------------------
Step 'Restart the Steam agent'
Stop-Agent
Start-Sleep 2
Start-ScheduledTask -TaskName $taskAgent
Start-Sleep 10
$log = Join-Path $dirAgent 'steam-agent.log'
# The agent's lines since its last start; it stops at once when the MQTT login is not usable
$sinceStart = @()
if (Test-Path $log) {
    $lines = @(Get-Content $log -Tail 50)
    $i = -1
    for ($n = 0; $n -lt $lines.Count; $n++) { if ($lines[$n] -match '  Start \(PID ') { $i = $n } }
    if ($i -ge 0) { $sinceStart = @($lines[$i..($lines.Count - 1)]) }
}
$stopped = @($sinceStart | Where-Object { $_ -match '  Stopped: ' })
$agentRuns = [bool](Get-AgentProcess)
if ($agentRuns -and -not $stopped) {
    Info 'The agent runs; it sends the library in about a minute.'
} else {
    Warn 'The agent does not run:'
    foreach ($l in @(@($stopped) + @($sinceStart | Select-Object -Last 2) | Select-Object -Unique)) { Warn ($l.Substring(0, [Math]::Min(240, $l.Length))) }
    Warn "Log: $log"
}

Step 'Done'
if ($agentRuns -and -not $stopped -and $loginOk) {
    Info 'Steam Engine runs on this PC and reaches Home Assistant.'
} elseif ($agentRuns -and -not $stopped) {
    Warn 'Steam Engine runs on this PC, but the MQTT login could not be checked (see above).'
} else {
    Warn 'Steam Engine does not run on this PC yet (see above). Fix the cause and run the setup again.'
}
if ($firstSetup) {
    Info 'Next, in Home Assistant: install Steam Engine with HACS and add it under Settings > Devices & services.'
    Info 'The device "Steam PC" appears within a minute; if the integration was there before, reload it once.'
} else {
    Info 'Home Assistant needs the Steam Engine integration of the same version as these scripts.'
}
if (-not $Update -or $Autologon) {
    $w = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon' -ErrorAction SilentlyContinue
    if ($w.AutoAdminLogon -ne '1') {
        Warn 'Autologon is off. For Home Assistant to wake the PC and let Steam work without anyone logging in,'
        Warn 'set it up with: Install.cmd -Autologon on'
    }
}
