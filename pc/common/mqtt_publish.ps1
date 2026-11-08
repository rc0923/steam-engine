# Shared library of Steam Engine on the PC: settings, logging, Steam libraries and manifests, control
# of the Steam client, the job lock, and a minimal MQTT 3.1.1 publisher (CONNECT + PUBLISH[+PUBACK] +
# DISCONNECT over plain TCP, no external client needed) with a reader for one retained message.
# Dot-sourced by the agent, the jobs, the library report and the setup. The file keeps its old name
# because plugins dot-source it by this path (they use Get-SteamEngineConfig, Get-MqttCredentials and
# Publish-MqttRetained). It defines only functions with Steam or Mqtt in their name plus Get-AcfValue,
# Read-FileTail and Read-SharedTextFile, and two variables, $SteamAppState and $SteamEngineTopic, so it
# never replaces a caller's own Write-Log or similar.
# ASCII only in this file (Windows PowerShell 5.1 reads .ps1 without BOM as ANSI).
#
# Security note: CONNECT carries user name and password in plain text (port 1883, unencrypted).
# This file must NEVER print or log credentials - neither by Write-Host/Write-Verbose nor in thrown
# error messages. On connection errors only throw return codes or generic messages, never the
# CONNECT payload or lines read from the credentials file.

# Bits of StateFlags in an appmanifest (EAppState of the Steam client)
$SteamAppState = @{
    UpdateRequired = 2
    FullyInstalled = 4
    UpdateRunning  = 256
    UpdatePaused   = 512
    UpdateStarted  = 1024
    Uninstalling   = 2048
    Reconfiguring  = 65536
    Validating     = 131072
    AddingFiles    = 262144
    Preallocating  = 524288
    Downloading    = 1048576
    Staging        = 2097152
    Committing     = 4194304
}
# Steam works on the game right now. Not FullyInstalled (set on every installed game), and not
# UpdatePaused or UpdateStarted alone: those only mean paused or queued, which can last for weeks.
$SteamAppState.Active = 256 -bor 65536 -bor 131072 -bor 262144 -bor 524288 -bor 1048576 -bor 2097152 -bor 4194304
# Paused or queued, nothing happening right now
$SteamAppState.Queued = 512 -bor 1024

# Shared local settings of Steam Engine. Install-SteamEngine.ps1 creates them:
# %LOCALAPPDATA%\SteamEngine\settings.psd1, e.g. (all keys: pc/setup/settings.example.psd1)
# @{ MqttHost = 'homeassistant.local'; MqttPort = 1883; InstallLibrary = 'D:\SteamLibrary' }
# Without the file or a value the default applies. SteamRoot comes from the registry of the Steam client.
# ConfigProblem says why the file could not be used (fully or in part); empty when it is fine or
# missing. When the file exists but cannot be read, InstallLibrary stays empty: first installs must
# not land in the main Steam folder unnoticed. The settings InstallMethod and SteamCmdDir of older
# versions are ignored.
function Get-SteamEngineConfig {
    $cfg = [ordered]@{
        MqttHost       = 'homeassistant.local'
        MqttPort       = 1883
        InstallLibrary = ''
        PcName         = ''
        SteamRoot      = 'C:\Program Files (x86)\Steam'
        ConfigProblem  = ''
    }
    $problems = @()
    $settingsRead = $true
    $reg = Get-ItemProperty 'HKCU:\Software\Valve\Steam' -ErrorAction SilentlyContinue
    if ($reg -and $reg.SteamPath) { $cfg.SteamRoot = ($reg.SteamPath -replace '/', '\') }
    $f = Join-Path $env:LOCALAPPDATA 'SteamEngine\settings.psd1'
    if (Test-Path -LiteralPath $f) {
        try {
            $d = Import-PowerShellDataFile -LiteralPath $f -ErrorAction Stop
            foreach ($k in @($d.Keys)) {
                if ($k -in @('InstallMethod', 'SteamCmdDir', 'ConfigProblem')) { continue }
                if ($null -ne $d[$k] -and "$($d[$k])" -ne '') { $cfg[$k] = $d[$k] }
            }
        } catch {
            $settingsRead = $false
            $problems += "settings.psd1 not readable, defaults used and no library for first installs ($($_.Exception.Message))"
        }
    }
    # Target library for first installs: empty in the file = the main Steam folder
    if ($settingsRead -and [string]::IsNullOrWhiteSpace($cfg.InstallLibrary)) { $cfg.InstallLibrary = $cfg.SteamRoot }
    $port = 0
    if ([int]::TryParse(("$($cfg.MqttPort)").Trim(), [ref]$port) -and $port -ge 1 -and $port -le 65535) {
        $cfg.MqttPort = $port
    } else {
        $problems += "MqttPort '$($cfg.MqttPort)' in settings.psd1 is no port number, 1883 used"
        $cfg.MqttPort = 1883
    }
    $cfg.ConfigProblem = $problems -join '; '
    return $cfg
}

# Appends a line with the local time to a log file. Never throws: a log that cannot be written (locked
# by a reader, disk full) must not end a job or the agent. Tries a few times, then drops the line.
# Moves the file to <file>.old (replacing it) once it is larger than $MaxBytes. UTF-8 without BOM.
function Write-SteamEngineLog([string]$Path, [string]$Message, [int64]$MaxBytes = 1MB) {
    try {
        $stamp = [DateTime]::Now.ToString('yyyy-MM-dd HH:mm:ss', [System.Globalization.CultureInfo]::InvariantCulture)
        $bytes = (New-Object System.Text.UTF8Encoding($false)).GetBytes($stamp + '  ' + $Message + "`r`n")
        $length = [int64]0
        for ($try = 1; $try -le 3; $try++) {
            try {
                # FileShare ReadWrite, Delete: other writers, readers and the rotation are not blocked
                $fs = [System.IO.File]::Open($Path, 'Append', 'Write', 'ReadWrite,Delete')
                try { $fs.Write($bytes, 0, $bytes.Length); $length = $fs.Length } finally { $fs.Dispose() }
                break
            } catch {
                if ($try -lt 3) { Start-Sleep -Milliseconds 200 }
            }
        }
        if ($length -gt $MaxBytes) {
            try {
                $old = $Path + '.old'
                if ([System.IO.File]::Exists($old)) { [System.IO.File]::Delete($old) }
                [System.IO.File]::Move($Path, $old)
            } catch { }
        }
    } catch { }
}

# ISO 8601 time in UTC with the offset written out, e.g. 2026-10-31T12:34:56+00:00. Independent of the
# culture: in .NET format strings ':' is the culture's time separator ('.' under fi-FI).
function Format-SteamEngineUtc([datetime]$Time) {
    return $Time.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ss', [System.Globalization.CultureInfo]::InvariantCulture) + '+00:00'
}

# Reads a whole text file (UTF-8, a BOM decides otherwise) while others may write, rename or delete it
# (FileShare ReadWrite, Delete): Steam's manifests and logs, and the scripts' own logs. A reader must
# never block a writer or the log rotation. $null when the file is missing or cannot be read.
function Read-SharedTextFile([string]$Path) {
    try {
        $fs = [System.IO.File]::Open($Path, 'Open', 'Read', 'ReadWrite,Delete')
        try {
            $reader = New-Object System.IO.StreamReader($fs, [System.Text.Encoding]::UTF8, $true)
            return $reader.ReadToEnd()
        } finally { $fs.Dispose() }
    } catch {
        return $null
    }
}

# The last $Bytes of a text file (UTF-8), read like Read-SharedTextFile. A line cut off at the start is
# left out. $null when the file is missing or cannot be read.
function Read-FileTail([string]$Path, [int]$Bytes = 65536) {
    try {
        $fs = [System.IO.File]::Open($Path, 'Open', 'Read', 'ReadWrite,Delete')
        try {
            # One byte more before the cut: a line break there means the first line is whole
            $n = [int][Math]::Min([int64]$Bytes + 1, $fs.Length)
            $start = $fs.Length - $n
            [void]$fs.Seek($start, 'Begin')
            $buf = New-Object byte[] $n
            $read = 0
            while ($read -lt $n) {
                $r = $fs.Read($buf, $read, $n - $read)
                if ($r -le 0) { break }
                $read += $r
            }
        } finally { $fs.Dispose() }
    } catch {
        return $null
    }
    if ($start -eq 0) { return [System.Text.Encoding]::UTF8.GetString($buf, 0, $read) }
    $nl = [Array]::IndexOf($buf, [byte]10, 0, $read)
    if ($nl -lt 0) { return '' }
    return [System.Text.Encoding]::UTF8.GetString($buf, $nl + 1, $read - $nl - 1)
}

# The first value of "<Key>" "<value>" in an appmanifest (.acf) or another vdf file, as a string, or
# $null. Reads $Path shared; give -Text instead to take several values from one read.
function Get-AcfValue([string]$Path, [string]$Key, [string]$Text = '') {
    if (-not $Text) { $Text = Read-SharedTextFile $Path }
    if (-not $Text) { return $null }
    $m = [regex]::Match($Text, '"' + [regex]::Escape($Key) + '"\s+"([^"]*)"', 'IgnoreCase')
    if ($m.Success) { return $m.Groups[1].Value }
    return $null
}

# The Steam libraries: the main Steam folder plus every library in libraryfolders.vdf, each as
#   Path       - without a trailing backslash; paths are compared without case
#   DriveReady - the drive is there (a USB disk can be unplugged while Steam keeps it listed)
#   Ready      - drive there and steamapps readable (a deleted library folder: DriveReady, not Ready)
#   AppIds     - the games Steam lists for this library in the vdf (also when it is not Ready)
# Paths are built with Path.Combine and tested with -LiteralPath: Join-Path throws for a missing
# drive, and a path with [ ] would be read as a wildcard. The vdf is UTF-8 without BOM. Steam rewrites
# it at every start, so it is read shared and tried again; if it stays unreadable this throws (a
# list without the other libraries would make their games look uninstalled).
function Get-SteamLibraryInfo([string]$SteamRoot) {
    $libs = New-Object System.Collections.ArrayList
    $add = {
        param([string]$p, $ids)
        $p = $p.TrimEnd('\')
        foreach ($l in $libs) {
            if ($l.Path -ieq $p) {
                foreach ($i in $ids) { if (-not $l.AppIds.Contains($i)) { [void]$l.AppIds.Add($i) } }
                return
            }
        }
        $driveReady = $false
        $ready = $false
        try {
            $driveReady = ([System.IO.DriveInfo]::new([System.IO.Path]::GetPathRoot($p))).IsReady
            $ready = $driveReady -and (Test-Path -LiteralPath ([System.IO.Path]::Combine($p, 'steamapps')))
        } catch { }
        $list = New-Object System.Collections.ArrayList
        foreach ($i in $ids) { if (-not $list.Contains($i)) { [void]$list.Add($i) } }
        [void]$libs.Add([pscustomobject]@{ Path = $p; DriveReady = $driveReady; Ready = $ready; AppIds = $list })
    }
    & $add $SteamRoot @()
    foreach ($vdf in @([System.IO.Path]::Combine($SteamRoot, 'steamapps', 'libraryfolders.vdf'), [System.IO.Path]::Combine($SteamRoot, 'config', 'libraryfolders.vdf'))) {
        if (-not (Test-Path -LiteralPath $vdf)) { continue }
        $text = $null
        $lastError = $null
        for ($try = 1; $try -le 5 -and $null -eq $text; $try++) {
            try {
                $fs = [System.IO.File]::Open($vdf, 'Open', 'Read', 'ReadWrite,Delete')
                try { $text = (New-Object System.IO.StreamReader($fs, [System.Text.Encoding]::UTF8)).ReadToEnd() } finally { $fs.Close() }
                # A file Steam is just writing can be empty or cut off: braces must match
                if ($text -notmatch '"libraryfolders"' -or ([regex]::Matches($text, '\{').Count -ne [regex]::Matches($text, '\}').Count)) {
                    $text = $null
                    $lastError = 'incomplete'
                }
            } catch {
                $lastError = $_.Exception.Message
            }
            if ($null -eq $text) { Start-Sleep -Milliseconds 500 }
        }
        if ($null -eq $text) { throw "libraryfolders.vdf not readable ($vdf): $lastError" }
        # One block per library: "path" "...", later "apps" { "<appid>" "<size>" ... }
        $pm = [regex]::Matches($text, '"path"\s+"([^"]+)"')
        for ($k = 0; $k -lt $pm.Count; $k++) {
            $end = if ($k + 1 -lt $pm.Count) { $pm[$k + 1].Index } else { $text.Length }
            $block = $text.Substring($pm[$k].Index, $end - $pm[$k].Index)
            $ids = @()
            $am = [regex]::Match($block, '"apps"\s*\{([^{}]*)\}')
            if ($am.Success) { $ids = @([regex]::Matches($am.Groups[1].Value, '"(\d+)"\s+"\d+"') | ForEach-Object { $_.Groups[1].Value }) }
            & $add ($pm[$k].Groups[1].Value -replace '\\\\', '\') $ids
        }
    }
    return @($libs.ToArray())
}

# Where a game is installed, from the list of Get-SteamLibraryInfo:
#   Library, Manifest - the first Ready library with the game's appmanifest, and that manifest
#   OfflineLibrary    - otherwise a library on a drive that is not there but listed with the game in
#                       libraryfolders.vdf (USB disk unplugged): the game must not be installed twice
# All empty: not installed.
function Find-SteamGameLibrary($LibInfos, [string]$AppId) {
    foreach ($li in @($LibInfos)) {
        if (-not $li.Ready) { continue }
        $p = [System.IO.Path]::Combine($li.Path, 'steamapps', ('appmanifest_{0}.acf' -f $AppId))
        if (Test-Path -LiteralPath $p) { return [pscustomobject]@{ Library = $li.Path; Manifest = $p; OfflineLibrary = $null } }
    }
    $offline = $null
    foreach ($li in @($LibInfos)) {
        if (-not $li.DriveReady -and $li.AppIds.Contains([string]$AppId)) { $offline = $li.Path; break }
    }
    return [pscustomobject]@{ Library = $null; Manifest = $null; OfflineLibrary = $offline }
}

# --- Steam client --------------------------------------------------------------------------------
# Never closed by force: -shutdown asks the client to exit. A job that closed it must start it again,
# also when it exits only after the wait (Start-SteamClient -WaitExitSec), so it never stays closed.

function Get-SteamClientExe {
    $reg = Get-ItemProperty 'HKCU:\Software\Valve\Steam' -ErrorAction SilentlyContinue
    if ($reg -and $reg.SteamExe) { return ($reg.SteamExe -replace '/', '\') }
    $root = if ($reg -and $reg.SteamPath) { $reg.SteamPath -replace '/', '\' } else { 'C:\Program Files (x86)\Steam' }
    return [System.IO.Path]::Combine($root, 'steam.exe')
}

function Test-SteamClientRunning {
    return [bool](Get-Process -Name steam -ErrorAction SilentlyContinue)
}

# The app ID of the game Steam runs right now, or 0
function Get-SteamRunningAppId {
    $reg = Get-ItemProperty 'HKCU:\Software\Valve\Steam' -ErrorAction SilentlyContinue
    $id = [int64]0
    if ($reg -and [int64]::TryParse("$($reg.RunningAppID)", [ref]$id)) { return $id }
    return [int64]0
}

# Waits up to $TimeoutSec for the client to exit; $true when it does not run (any more)
function Wait-SteamClientExit([int]$TimeoutSec) {
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    while ((Test-SteamClientRunning) -and $sw.Elapsed.TotalSeconds -lt $TimeoutSec) { Start-Sleep -Seconds 1 }
    return -not (Test-SteamClientRunning)
}

# Asks the client to exit and waits up to $TimeoutSec; $true when it does not run (any more)
function Stop-SteamClient([int]$TimeoutSec = 90) {
    if (-not (Test-SteamClientRunning)) { return $true }
    Start-Process -FilePath (Get-SteamClientExe) -ArgumentList '-shutdown'
    return (Wait-SteamClientExit $TimeoutSec)
}

# Starts the client in the background (-silent). -WaitExitSec first waits that long for a client that
# is still shutting down. $true when started, $false when a client still runs (nothing started).
# Throws when steam.exe cannot be started.
function Start-SteamClient([int]$WaitExitSec = 0) {
    if ($WaitExitSec -gt 0) { [void](Wait-SteamClientExit $WaitExitSec) }
    if (Test-SteamClientRunning) { return $false }
    Start-Process -FilePath (Get-SteamClientExe) -ArgumentList '-silent'
    return $true
}

# --- Job lock ------------------------------------------------------------------------------------
# One Steam job at a time: install.ps1 and uninstall.ps1 hold the named mutex Local\SteamEngineJob
# while they work. Windows frees it when the process ends, also when it is killed. install.ps1 also
# writes jobs\install.lock (Write-SteamInstallMarker) and removes it at its end: a lock file while the
# mutex is free means the job was interrupted (report.ps1 then reports 'aborted'), unless the process
# it names still runs (Read-SteamInstallMarker): an install job of 0.4 writes install.lock but does not
# take the mutex, so right after an update it counts as a held lock.

# The mutex when this process owns it now, or $null when another process holds it longer than
# $TimeoutMs. Release it with Exit-SteamEngineJobLock.
function Enter-SteamEngineJobLock([int]$TimeoutMs = 0) {
    $m = New-Object System.Threading.Mutex($false, 'Local\SteamEngineJob')
    $owned = $false
    try {
        $owned = $m.WaitOne($TimeoutMs)
    } catch {
        # Abandoned: the last owner ended without releasing it; it is ours now
        $e = $_.Exception
        if ($e -is [System.Threading.AbandonedMutexException] -or $e.InnerException -is [System.Threading.AbandonedMutexException]) {
            $owned = $true
        } else {
            $m.Dispose()
            throw
        }
    }
    if ($owned) { return $m }
    $m.Dispose()
    return $null
}

function Exit-SteamEngineJobLock($Mutex) {
    if ($null -eq $Mutex) { return }
    try { $Mutex.ReleaseMutex() } catch { }
    try { $Mutex.Dispose() } catch { }
}

# install.lock: the PID of the install job and its app IDs (ASCII, one line each)
function Write-SteamInstallMarker([string]$Path, $AppIds) {
    [System.IO.File]::WriteAllText($Path, ("{0}`r`n{1}`r`n" -f $PID, (@($AppIds) -join ',')), [System.Text.Encoding]::ASCII)
}

# The install job named in install.lock: Pid, AppIds, and Running = that process still runs. A PID can
# be used again after a restart, so the process must be PowerShell and older than the file.
function Read-SteamInstallMarker([string]$Path) {
    $r = [pscustomobject]@{ Pid = 0; AppIds = @(); Running = $false }
    $text = Read-SharedTextFile $Path
    if (-not $text) { return $r }
    $lines = @($text -split "`r?`n")
    if ($lines[0].Trim() -match '^\d+$') { $r.Pid = [int]$lines[0].Trim() }
    if ($lines.Count -gt 1) { $r.AppIds = @($lines[1] -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ -match '^\d+$' }) }
    if ($r.Pid -gt 0) {
        try {
            $p = Get-Process -Id $r.Pid -ErrorAction SilentlyContinue
            $written = [System.IO.File]::GetLastWriteTime($Path)
            $r.Running = [bool]($p -and $p.ProcessName -eq 'powershell' -and $p.StartTime -le $written)
        } catch { }
    }
    return $r
}

# --- MQTT credentials ----------------------------------------------------------------------------

# Secrets on the PC are encrypted with DPAPI for the current Windows user (the scheduled tasks run as
# the user who ran the setup). Other Windows accounts and copies of the file cannot read them, every
# program of this user can. Base64 in the files.
function Protect-SteamEngineSecret([string]$Text) {
    Add-Type -AssemblyName System.Security
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($Text)
    return [Convert]::ToBase64String([System.Security.Cryptography.ProtectedData]::Protect($bytes, $null, 'CurrentUser'))
}

function Unprotect-SteamEngineSecret([string]$Base64) {
    Add-Type -AssemblyName System.Security
    $bytes = [System.Security.Cryptography.ProtectedData]::Unprotect([Convert]::FromBase64String($Base64), $null, 'CurrentUser')
    return [System.Text.Encoding]::UTF8.GetString($bytes)
}

# mqtt_credentials.txt: "username=<user>" and "password_dpapi=<base64>" (see
# Protect-SteamEngineSecret), written by Install-SteamEngine.ps1. A hand-written "password=<plain
# text>" is read too and wins over the encrypted line (the setup never writes both); the next run of
# the setup encrypts it. Problem says why the login cannot be used, without any secret.
function Get-MqttCredentials([string]$Path) {
    $result = [ordered]@{ Username = ''; Password = ''; PlainText = $false; Problem = '' }
    $hint = 'enter it again with Install-SteamEngine.ps1 -Update -MqttLogin'
    # The setup replaces the file now and then: a read in that moment finds it missing or locked
    $bytes = $null
    for ($try = 1; $try -le 5 -and $null -eq $bytes; $try++) {
        try { $bytes = [System.IO.File]::ReadAllBytes($Path) } catch { Start-Sleep -Milliseconds 200 }
    }
    if ($null -eq $bytes) {
        $result.Problem = if (Test-Path -LiteralPath $Path) { "file not readable, $hint" } else { "file missing, $hint" }
        return $result
    }
    # A BOM decides; without one UTF-8 if the bytes are valid UTF-8, else ANSI (a file written by hand
    # with Set-Content or an ANSI editor; a non-ASCII password must not be garbled before encrypting)
    $text = $null
    foreach ($enc in @((New-Object System.Text.UTF8Encoding($false, $true)), [System.Text.Encoding]::Default)) {
        try {
            $reader = New-Object System.IO.StreamReader(([System.IO.MemoryStream]::new($bytes)), $enc, $true)
            try { $text = $reader.ReadToEnd() } finally { $reader.Dispose() }
            break
        } catch { }
    }
    $protected = ''
    foreach ($line in ($text -split "`r?`n")) {
        if ($line -match '^\s*username\s*=\s*(.*)$') { $result.Username = $matches[1].Trim() }
        elseif ($line -match '^\s*password_dpapi\s*=\s*(.*)$') { $protected = $matches[1].Trim() }
        elseif ($line -match '^\s*password\s*=\s*(.*)$') { $result.Password = $matches[1].Trim() }
    }
    if ($result.Password) {
        $result.PlainText = $true
    } elseif ($protected) {
        try {
            $result.Password = Unprotect-SteamEngineSecret $protected
        } catch {
            # Also after an administrator reset the Windows password (DPAPI keys are lost then)
            $result.Problem = "password not readable for this Windows user (other user or PC, Windows password reset, or damaged), $hint"
        }
    }
    if (-not $result.Problem -and ([string]::IsNullOrWhiteSpace($result.Username) -or [string]::IsNullOrWhiteSpace($result.Password))) {
        $result.Problem = "user or password missing, $hint"
    }
    return $result
}

# Writes mqtt_credentials.txt with the password encrypted and reads it back before it replaces the
# old file, so a failed write never leaves the scripts without a login.
function Save-MqttCredentials([string]$Path, [string]$Username, [string]$Password) {
    if ([string]::IsNullOrWhiteSpace($Username) -or [string]::IsNullOrWhiteSpace($Password)) { throw 'MQTT user and password are needed.' }
    $tmp = $Path + '.new'
    # UTF-8 without BOM, CRLF
    [System.IO.File]::WriteAllLines($tmp, [string[]]@("username=$Username", "password_dpapi=$(Protect-SteamEngineSecret $Password)"))
    $check = Get-MqttCredentials $tmp
    if ($check.Username -cne $Username.Trim() -or $check.Password -cne $Password -or $check.PlainText) {
        Remove-Item -LiteralPath $tmp -Force
        throw 'The MQTT login could not be stored readably.'
    }
    if (-not (Test-Path -LiteralPath $Path)) {
        Move-Item -LiteralPath $tmp -Destination $Path
        return
    }
    # A script reading the old file right now can block the replace for a moment
    for ($try = 1; ; $try++) {
        try {
            # [NullString]: no backup file ($null would arrive as an empty path)
            [System.IO.File]::Replace($tmp, $Path, [NullString]::Value)
            break
        } catch {
            if ($try -ge 5) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue; throw }
            Start-Sleep -Milliseconds 500
        }
    }
}

# --- MQTT 3.1.1 ----------------------------------------------------------------------------------

function Get-MqttStringBytes([string]$Text) {
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($Text)
    $len = $bytes.Length
    $out = [System.Collections.Generic.List[byte]]::new()
    $out.Add([byte](($len -shr 8) -band 0xFF))
    $out.Add([byte]($len -band 0xFF))
    $out.AddRange($bytes)
    return ,$out.ToArray()
}

function Get-MqttRemainingLengthBytes([int]$Length) {
    $out = [System.Collections.Generic.List[byte]]::new()
    do {
        $encByte = $Length % 128
        $Length = [math]::Floor($Length / 128)
        if ($Length -gt 0) { $encByte = $encByte -bor 0x80 }
        $out.Add([byte]$encByte)
    } while ($Length -gt 0)
    return ,$out.ToArray()
}

function Read-MqttExactBytes([System.IO.Stream]$Stream, [int]$Count) {
    $buffer = New-Object byte[] $Count
    $offset = 0
    while ($offset -lt $Count) {
        $read = $Stream.Read($buffer, $offset, $Count - $offset)
        if ($read -le 0) { throw "Connection closed while reading the MQTT answer." }
        $offset += $read
    }
    return $buffer
}

# Body of a CONNECT packet (clean session; user and password when given). -WillTopic adds a last will
# (QoS 1, retained), as the agent uses it for 'offline'. Holds the password: never log or show it.
function New-MqttConnectBody([string]$ClientId, [string]$Username, [string]$Password, [int]$KeepAliveSec = 30, [string]$WillTopic = '', [string]$WillMessage = '') {
    $hasUser = -not [string]::IsNullOrEmpty($Username)
    $hasPass = -not [string]::IsNullOrEmpty($Password)
    $hasWill = -not [string]::IsNullOrEmpty($WillTopic)
    $body = [System.Collections.Generic.List[byte]]::new()
    $body.AddRange((Get-MqttStringBytes 'MQTT'))
    $body.Add(4)   # Protocol Level 4 = MQTT 3.1.1
    $flags = 0x02   # Clean Session
    if ($hasWill) { $flags = $flags -bor 0x04 -bor 0x08 -bor 0x20 }   # will, will QoS 1, will retain
    if ($hasUser) { $flags = $flags -bor 0x80 }
    if ($hasPass) { $flags = $flags -bor 0x40 }
    $body.Add([byte]$flags)
    $body.Add([byte](($KeepAliveSec -shr 8) -band 0xFF))
    $body.Add([byte]($KeepAliveSec -band 0xFF))
    $body.AddRange((Get-MqttStringBytes $ClientId))
    if ($hasWill) {
        $body.AddRange((Get-MqttStringBytes $WillTopic))
        $body.AddRange((Get-MqttStringBytes $WillMessage))
    }
    if ($hasUser) { $body.AddRange((Get-MqttStringBytes $Username)) }
    if ($hasPass) { $body.AddRange((Get-MqttStringBytes $Password)) }
    return ,$body.ToArray()
}

# One message to the broker: its own connection, retained unless -Retain $false. Throws on errors
# (with the cause, never with credentials).
function Publish-MqttRetained {
    param(
        [Parameter(Mandatory)] [string]$BrokerHost,
        [int]$Port = 1883,
        [Parameter(Mandatory)] [string]$ClientId,
        [string]$Username,
        [string]$Password,
        [Parameter(Mandatory)] [string]$Topic,
        [Parameter(Mandatory)] [AllowEmptyCollection()] [byte[]]$PayloadBytes,
        [int]$Qos = 1,
        [bool]$Retain = $true,
        [int]$TimeoutMs = 10000
    )

    $client = [System.Net.Sockets.TcpClient]::new()
    try {
        $connectTask = $client.ConnectAsync($BrokerHost, $Port)
        $connected = $false
        try {
            $connected = $connectTask.Wait($TimeoutMs)
        } catch {
            # A failed connect arrives wrapped twice; the innermost message names the cause
            throw "Cannot connect to ${BrokerHost}:${Port}: $($_.Exception.GetBaseException().Message)"
        }
        if (-not $connected) {
            throw "Timeout connecting to ${BrokerHost}:${Port}."
        }
        $stream = $client.GetStream()
        $stream.ReadTimeout = $TimeoutMs
        $stream.WriteTimeout = $TimeoutMs

        # --- CONNECT ---
        $connectBody = New-MqttConnectBody $ClientId $Username $Password 30
        $connectPacket = [System.Collections.Generic.List[byte]]::new()
        $connectPacket.Add(0x10)
        $connectPacket.AddRange((Get-MqttRemainingLengthBytes $connectBody.Length))
        $connectPacket.AddRange($connectBody)
        $bytes = $connectPacket.ToArray()
        $stream.Write($bytes, 0, $bytes.Length)

        $connAckHeader = Read-MqttExactBytes $stream 2
        if ($connAckHeader[0] -ne 0x20 -or $connAckHeader[1] -ne 0x02) {
            throw "Unexpected CONNACK from the broker."
        }
        $connAckBody = Read-MqttExactBytes $stream 2
        if ($connAckBody[1] -ne 0x00) {
            throw "MQTT connection refused by the broker, return code $($connAckBody[1])."
        }

        # --- PUBLISH ---
        $packetId = Get-Random -Minimum 1 -Maximum 65535
        $pubVarHeader = [System.Collections.Generic.List[byte]]::new()
        $pubVarHeader.AddRange((Get-MqttStringBytes $Topic))
        if ($Qos -gt 0) {
            $pubVarHeader.Add([byte](($packetId -shr 8) -band 0xFF))
            $pubVarHeader.Add([byte]($packetId -band 0xFF))
        }

        $pubRemaining = $pubVarHeader.Count + $PayloadBytes.Length
        $flags = 0x30
        if ($Retain) { $flags = $flags -bor 0x01 }
        if ($Qos -gt 0) { $flags = $flags -bor ($Qos -shl 1) }

        $pubPacket = [System.Collections.Generic.List[byte]]::new()
        $pubPacket.Add([byte]$flags)
        $pubPacket.AddRange((Get-MqttRemainingLengthBytes $pubRemaining))
        $pubPacket.AddRange($pubVarHeader)
        $pubPacket.AddRange($PayloadBytes)
        $pubBytes = $pubPacket.ToArray()
        $stream.Write($pubBytes, 0, $pubBytes.Length)

        if ($Qos -gt 0) {
            $pubAckHeader = Read-MqttExactBytes $stream 2
            if ($pubAckHeader[0] -ne 0x40 -or $pubAckHeader[1] -ne 0x02) {
                throw "Unexpected PUBACK from the broker."
            }
            $pubAckBody = Read-MqttExactBytes $stream 2
            $ackId = ([int]$pubAckBody[0] -shl 8) -bor [int]$pubAckBody[1]
            if ($ackId -ne $packetId) {
                throw "PUBACK packet ID does not match (expected $packetId, got $ackId)."
            }
        }

        # --- DISCONNECT ---
        $disconnect = [byte[]]@(0xE0, 0x00)
        $stream.Write($disconnect, 0, 2)
    } finally {
        $client.Close()
    }
}

# Reads one packet (header byte and body) or returns $null when none starts before $DeadlineMs on
# $Clock. A packet that starts but does not finish in time throws (read timeout of the stream).
function Read-MqttPacketWithDeadline([System.Net.Sockets.NetworkStream]$Stream, [System.Diagnostics.Stopwatch]$Clock, [int]$DeadlineMs) {
    while (-not $Stream.DataAvailable) {
        if ($Clock.ElapsedMilliseconds -ge $DeadlineMs) { return $null }
        Start-Sleep -Milliseconds 20
    }
    $Stream.ReadTimeout = [int][math]::Max(100, $DeadlineMs - $Clock.ElapsedMilliseconds)
    $header = (Read-MqttExactBytes $Stream 1)[0]
    $length = 0
    $factor = 1
    for ($i = 0; $i -lt 4; $i++) {
        $b = (Read-MqttExactBytes $Stream 1)[0]
        $length += ($b -band 0x7F) * $factor
        $factor *= 128
        if (($b -band 0x80) -eq 0) { break }
    }
    $body = if ($length -gt 0) { Read-MqttExactBytes $Stream $length } else { [byte[]]@() }
    return [pscustomobject]@{ Header = [int]$header; Body = [byte[]]$body }
}

# The retained message of one topic: its own connection, SUBSCRIBE (QoS 0) and the payload of the
# first message on the topic. $null when the broker has none (or an empty one): nothing arrives within
# -WaitAfterSubAckMs after the SUBACK, or before -TimeoutMs in all. Throws on errors (with the cause,
# never with credentials).
function Get-MqttRetainedMessage {
    param(
        [Parameter(Mandatory)] [string]$BrokerHost,
        [int]$Port = 1883,
        [Parameter(Mandatory)] [string]$ClientId,
        [string]$Username,
        [string]$Password,
        [Parameter(Mandatory)] [string]$Topic,
        [int]$TimeoutMs = 3000,
        [int]$WaitAfterSubAckMs = 1000
    )

    $clock = [System.Diagnostics.Stopwatch]::StartNew()
    $client = [System.Net.Sockets.TcpClient]::new()
    try {
        $connected = $false
        try {
            $connected = $client.ConnectAsync($BrokerHost, $Port).Wait($TimeoutMs)
        } catch {
            throw "Cannot connect to ${BrokerHost}:${Port}: $($_.Exception.GetBaseException().Message)"
        }
        if (-not $connected) { throw "Timeout connecting to ${BrokerHost}:${Port}." }
        $stream = $client.GetStream()
        $stream.WriteTimeout = $TimeoutMs

        # --- CONNECT ---
        $connectBody = New-MqttConnectBody $ClientId $Username $Password 30
        $packet = [System.Collections.Generic.List[byte]]::new()
        $packet.Add(0x10)
        $packet.AddRange((Get-MqttRemainingLengthBytes $connectBody.Length))
        $packet.AddRange($connectBody)
        $bytes = $packet.ToArray()
        $stream.Write($bytes, 0, $bytes.Length)
        $connAck = Read-MqttPacketWithDeadline $stream $clock $TimeoutMs
        if ($null -eq $connAck) { throw "Timeout waiting for the CONNACK." }
        if ($connAck.Header -ne 0x20 -or $connAck.Body.Length -ne 2) { throw "Unexpected CONNACK from the broker." }
        if ($connAck.Body[1] -ne 0x00) { throw "MQTT connection refused by the broker, return code $($connAck.Body[1])." }

        # --- SUBSCRIBE ---
        $packetId = Get-Random -Minimum 1 -Maximum 65535
        $subBody = [System.Collections.Generic.List[byte]]::new()
        $subBody.Add([byte](($packetId -shr 8) -band 0xFF))
        $subBody.Add([byte]($packetId -band 0xFF))
        $subBody.AddRange((Get-MqttStringBytes $Topic))
        $subBody.Add(0)   # QoS 0: no PUBACK needed
        $packet = [System.Collections.Generic.List[byte]]::new()
        $packet.Add(0x82)
        $packet.AddRange((Get-MqttRemainingLengthBytes $subBody.Count))
        $packet.AddRange($subBody)
        $bytes = $packet.ToArray()
        $stream.Write($bytes, 0, $bytes.Length)

        # --- SUBACK, then the retained PUBLISH (the broker sends it right after the SUBACK) ---
        $deadline = $TimeoutMs
        $payload = $null
        while ($true) {
            $p = Read-MqttPacketWithDeadline $stream $clock $deadline
            if ($null -eq $p) { break }
            $type = $p.Header -band 0xF0
            if ($type -eq 0x90) {
                if ($p.Body.Length -ge 3 -and $p.Body[2] -eq 0x80) { throw "The broker refused the subscription." }
                $deadline = [int][math]::Min($TimeoutMs, $clock.ElapsedMilliseconds + $WaitAfterSubAckMs)
            } elseif ($type -eq 0x30 -and $p.Body.Length -ge 2) {
                $topicLength = ([int]$p.Body[0] -shl 8) -bor [int]$p.Body[1]
                $start = 2 + $topicLength
                if ((($p.Header -shr 1) -band 0x03) -gt 0) { $start += 2 }   # packet ID
                if ($start -gt $p.Body.Length) { throw "Malformed PUBLISH from the broker." }
                $name = [System.Text.Encoding]::UTF8.GetString($p.Body, 2, $topicLength)
                if ($name -ceq $Topic) {
                    if ($start -lt $p.Body.Length) { $payload = [byte[]]$p.Body[$start..($p.Body.Length - 1)] }
                    break
                }
            }
        }

        # --- DISCONNECT ---
        $disconnect = [byte[]]@(0xE0, 0x00)
        try { $stream.Write($disconnect, 0, 2) } catch { }
        return ,$payload
    } finally {
        $client.Close()
    }
}

# --- Names of a PC: MQTT topics and discovery ------------------------------------------------------
# Defined once for the agent, which announces the entities, the jobs and report.ps1, which send on the
# topics, and Uninstall-SteamEngine.ps1, which clears them (see PROTOCOL.md).
#
# A PC without a name (the only PC, the default) keeps the names of the versions before 0.7: topics
# steam/..., device "Steam PC" (identifier steam_pc), the legacy unique IDs and the entity IDs
# <domain>.steam_pc_<key>. A named PC (one more PC on the same Home Assistant) gets names of its own:
# topics steam/pc/<id>/..., device <name> (steam_pc_<id>), unique IDs steam_pc_<id>_<key> and entity
# IDs <domain>.steam_pc_<id>_<key>. Its ID comes from the name: a-z and 0-9, at most 16 characters
# (Kinder-PC -> kinderpc). Only the unnamed PC is used so far.

# The ID of a PC name; '' for no name. Throws when a name gives no usable ID (e.g. only symbols).
function ConvertTo-SteamEnginePcId([string]$Name) {
    if ([string]::IsNullOrWhiteSpace($Name)) { return '' }
    $id = $Name.Trim().ToLowerInvariant()
    # Umlauts as two letters (the script itself stays ASCII)
    foreach ($pair in @(@([char]0xE4, 'ae'), @([char]0xF6, 'oe'), @([char]0xFC, 'ue'), @([char]0xDF, 'ss'))) {
        $id = $id.Replace([string]$pair[0], $pair[1])
    }
    $id = $id -replace '[^a-z0-9]', ''
    if ($id.Length -gt 16) { $id = $id.Substring(0, 16) }
    if (-not $id) { throw "The PC name '$Name' has no letters or digits to make an ID from." }
    return $id
}

# All names of a PC (see above). PcName '' = the unnamed PC.
function Get-SteamEngineNames([string]$PcName = '') {
    $id = ConvertTo-SteamEnginePcId $PcName
    $base = if ($id) { "steam/pc/$id" } else { 'steam' }
    return [pscustomobject]@{
        PcId         = $id
        PcName       = if ($id) { $PcName.Trim() } else { '' }
        DeviceId     = if ($id) { "steam_pc_$id" } else { 'steam_pc' }
        DeviceName   = if ($id) { $PcName.Trim() } else { 'Steam PC' }
        EntityPrefix = if ($id) { "steam_pc_${id}_" } else { 'steam_pc_' }
        Topic        = [ordered]@{
            AgentState     = "$base/agent/state"
            AgentStatus    = "$base/agent/status"      # online/offline; the broker sets offline by the last will
            AgentCommand   = "$base/agent/command"
            AgentTelemetry = "$base/agent/telemetry"   # every round: last input, network rate
            AgentInfo      = "$base/agent/info"        # who runs as this PC (computer name), retained
            Job            = "$base/job"               # install.ps1, report.ps1
            Library        = "$base/library"           # report.ps1
            Depots         = "$base/depots"            # report.ps1
            History        = "$base/history"           # report.ps1
            Uninstall      = "$base/uninstall"         # uninstall.ps1, not retained
            LaunchPending  = "$base/launch_pending"    # set by HA, read and cleared by lock-at-logon.ps1
        }
    }
}

# The name of this PC from settings.psd1 ('' when there is none). Throws when the file is there but
# cannot be read, or the name gives no ID: which PC this is would be unknown, and running as the
# unnamed PC could take over the jobs of another computer.
function Get-SteamEnginePcName {
    $f = Join-Path $env:LOCALAPPDATA 'SteamEngine\settings.psd1'
    if (-not (Test-Path -LiteralPath $f)) { return '' }
    try {
        $d = Import-PowerShellDataFile -LiteralPath $f -ErrorAction Stop
    } catch {
        throw "settings.psd1 not readable, so it is unknown which PC this is ($($_.Exception.Message))"
    }
    return "$($d.PcName)".Trim()
}

# The names of this PC, for every script that loads this file. When they cannot be known
# ($SteamEngineNamesProblem says why), $SteamEngineNames and $SteamEngineTopic are $null and the
# scripts stop instead of using another PC's topics.
$SteamEngineNamesProblem = ''
try {
    $SteamEngineNames = Get-SteamEngineNames (Get-SteamEnginePcName)
} catch {
    $SteamEngineNames = $null
    $SteamEngineNamesProblem = $_.Exception.Message
}
$SteamEngineTopic = if ($SteamEngineNames) { $SteamEngineNames.Topic } else { $null }

# The retained state topics (cleared by the uninstall)
function Get-SteamEngineRetainedTopics($Names = $SteamEngineNames) {
    $t = $Names.Topic
    return @($t.AgentState, $t.AgentStatus, $t.AgentInfo, $t.Job, $t.Library, $t.Depots, $t.History)
}

# What the agent says about itself on steam/.../agent/info (retained): the computer it runs on, so
# that a second computer set up with the same PC name can be noticed.
function Get-SteamEngineAgentInfo($Names = $SteamEngineNames) {
    return [ordered]@{ computer = $env:COMPUTERNAME; pc_id = $Names.PcId; pc_name = $Names.PcName }
}

# The unique ID of an entity of the agent: the legacy ID for the unnamed PC (frozen, see below),
# steam_pc_<id>_<key> for a named one
function Get-SteamEngineUniqueId($Names, [string]$LegacyId, [string]$Key) {
    if ($Names.PcId) { return $Names.EntityPrefix + $Key }
    return $LegacyId
}

# The discovery of the agent's own entities: a list of Topic (homeassistant/<component>/<unique_id>/
# config) and Config. The unique IDs, and with them the topics, of the unnamed PC are frozen legacy
# IDs and must never change: Home Assistant knows each entity by its unique ID, a new one orphans the
# entity together with its history, area and labels. The integration finds the entities by these IDs
# (agent_entities.py). default_entity_id (HA 2025.10 or newer) only names entities new to Home
# Assistant; existing ones keep their entity ID.
function Get-SteamEngineDiscovery($Names = $SteamEngineNames) {
    $t = $Names.Topic
    # HA marks the state sensors unavailable when the agent is silent this long (it sends every 5 min);
    # telemetry comes every round, hence the short time
    $expireSec = 900
    $telemetryExpireSec = 90
    $device = [ordered]@{ identifiers = @($Names.DeviceId); name = $Names.DeviceName; manufacturer = 'Steam Engine' }
    $list = New-Object System.Collections.ArrayList
    # name, unique_id and default_entity_id first, then the rest in its order (the payload of the
    # unnamed PC stays the same as before 0.7)
    $add = {
        param([string]$component, [string]$legacyId, [string]$key, $cfg)
        $uid = Get-SteamEngineUniqueId $Names $legacyId $key
        $full = [ordered]@{ name = $cfg.name; unique_id = $uid; default_entity_id = "$component.$($Names.EntityPrefix)$key" }
        foreach ($k in @($cfg.Keys)) { if ($k -ne 'name') { $full[$k] = $cfg[$k] } }
        [void]$list.Add([pscustomobject]@{ Topic = "homeassistant/$component/$uid/config"; Config = $full })
    }
    # key: the state field, also the end of the entity ID (binary_sensor.steam_pc_<key>)
    $sensors = @(
        @{ uid = 'steam_laedt';  key = 'steam_downloading'; name = 'Steam downloading'; icon = 'mdi:download';        attrs = '{{ {"appids": value_json.downloading_appids} | tojson }}' },
        @{ uid = 'steam_laeuft'; key = 'steam_running';     name = 'Steam running';     icon = 'mdi:steam';           attrs = $null },
        @{ uid = 'spiel_laeuft'; key = 'game_running';      name = 'Game running';      icon = 'mdi:gamepad-variant'; attrs = '{{ {"appid": value_json.game_appid} | tojson }}' }
    )
    foreach ($s in $sensors) {
        $cfg = [ordered]@{
            name           = $s.name
            state_topic    = $t.AgentState
            value_template = '{{ value_json.' + $s.key + ' }}'
            payload_on     = 'ON'
            payload_off    = 'OFF'
            device_class   = 'running'
            icon           = $s.icon
            expire_after   = $expireSec
            device         = $device
        }
        if ($s.attrs) {
            $cfg['json_attributes_topic'] = $t.AgentState
            $cfg['json_attributes_template'] = $s.attrs
        }
        & $add 'binary_sensor' ('steam_agent_' + $s.uid) $s.key $cfg
    }
    # Free space: the state is the largest value, the list per library is an attribute
    & $add 'sensor' 'steam_agent_bibliothek_frei' 'library_free' ([ordered]@{
        name                     = 'Steam library free space'
        state_topic              = $t.AgentState
        value_template           = '{{ value_json.free_gb }}'
        unit_of_measurement      = 'GB'
        device_class             = 'data_size'
        state_class              = 'measurement'
        icon                     = 'mdi:harddisk'
        json_attributes_topic    = $t.AgentState
        json_attributes_template = '{{ {"libraries": value_json.libraries} | tojson }}'
        expire_after             = $expireSec
        device                   = $device
    })
    & $add 'sensor' 'steam_agent_zuletzt_aktiv' 'last_input' ([ordered]@{
        name           = 'Last input'
        state_topic    = $t.AgentTelemetry
        value_template = '{{ value_json.last_input }}'
        device_class   = 'timestamp'
        icon           = 'mdi:clock-time-three-outline'
        expire_after   = $telemetryExpireSec
        device         = $device
    })
    # A rate that could not be measured shows as 0: the integration takes a known value of this sensor
    # as a sign of life of the agent (the attribute adapter is then empty)
    & $add 'sensor' 'steam_agent_netzwerk' 'network' ([ordered]@{
        name                     = 'Network throughput'
        state_topic              = $t.AgentTelemetry
        value_template           = '{{ value_json.network_bytes_s if value_json.network_bytes_s is not none else 0 }}'
        unit_of_measurement      = 'B/s'
        device_class             = 'data_rate'
        state_class              = 'measurement'
        icon                     = 'mdi:lan-connect'
        json_attributes_topic    = $t.AgentTelemetry
        json_attributes_template = '{{ {"adapter": value_json.network_adapter} | tojson }}'
        expire_after             = $telemetryExpireSec
        device                   = $device
    })
    # Library and history from report.ps1 (retained), which only sends the states
    & $add 'sensor' 'steam_bibliothek' 'library' ([ordered]@{
        name                     = 'Steam library'
        state_topic              = $t.Library
        value_template           = '{{ value_json.count }}'
        unit_of_measurement      = 'games'
        icon                     = 'mdi:steam'
        json_attributes_topic    = $t.Library
        json_attributes_template = '{{ {"count": value_json.count, "games": value_json.games} | tojson }}'
        device                   = $device
    })
    & $add 'sensor' 'steam_verlauf' 'history' ([ordered]@{
        name                     = 'Update history'
        state_topic              = $t.History
        value_template           = '{{ value_json.latest }}'
        device_class             = 'timestamp'
        icon                     = 'mdi:history'
        json_attributes_topic    = $t.History
        json_attributes_template = '{{ {"total": value_json.total, "entries": value_json.entries} | tojson }}'
        device                   = $device
    })
    # Job state from install.ps1 and report.ps1
    & $add 'sensor' 'steam_installation_status' 'install_status' ([ordered]@{
        name                  = 'Steam job'
        state_topic           = $t.Job
        value_template        = '{{ value_json.state }}'
        json_attributes_topic = $t.Job
        icon                  = 'mdi:tray-arrow-down'
        device                = $device
    })
    # PC buttons, available while the agent is online (key: the command, also the end of the entity
    # ID button.steam_pc_<key>). Close games: since 0.5; an older agent ignores the command.
    foreach ($k in @(
            @{ uid = 'herunterfahren'; key = 'shutdown';    name = 'Shut down PC'; icon = 'mdi:power' },
            @{ uid = 'neustarten';     key = 'restart';     name = 'Restart PC';   icon = 'mdi:restart' },
            @{ uid = 'sperren';        key = 'lock';        name = 'Lock PC';      icon = 'mdi:lock' },
            @{ uid = 'close_games';    key = 'close_games'; name = 'Close games';  icon = 'mdi:close-box-multiple' })) {
        & $add 'button' ('steam_agent_' + $k.uid) $k.key ([ordered]@{
            name                  = $k.name
            command_topic         = $t.AgentCommand
            payload_press         = $k.key
            availability_topic    = $t.AgentStatus
            payload_available     = 'online'
            payload_not_available = 'offline'
            icon                  = $k.icon
            device                = $device
        })
    }
    # Agent reachable: online on connect, offline by the last will (PC off, agent crashed)
    & $add 'binary_sensor' 'steam_agent_online' 'agent_online' ([ordered]@{
        name         = 'Agent online'
        state_topic  = $t.AgentStatus
        payload_on   = 'online'
        payload_off  = 'offline'
        device_class = 'connectivity'
        icon         = 'mdi:lan-connect'
        device       = $device
    })
    return @($list.ToArray())
}

# The discovery topic of a plugin entity: Kind 'command' (button "Run <name>") or 'busy' (binary
# sensor "Busy <name>"). The name in lower case, as the agent announces it.
function Get-SteamEnginePluginTopic([string]$Kind, [string]$Name, $Names = $SteamEngineNames) {
    $n = $Name.ToLowerInvariant()
    if ($Kind -eq 'command') {
        return 'homeassistant/button/' + (Get-SteamEngineUniqueId $Names "steam_agent_cmd_$n" "run_$n") + '/config'
    }
    return 'homeassistant/binary_sensor/' + (Get-SteamEngineUniqueId $Names "steam_agent_busy_$n" "busy_$n") + '/config'
}

# The discovery of the plugin entities (Topic and Config, like Get-SteamEngineDiscovery). The names
# must be checked before (the agent takes only A-Z, a-z, 0-9 and _).
function Get-SteamEnginePluginDiscovery($CommandNames, $BusyNames, $Names = $SteamEngineNames) {
    $t = $Names.Topic
    $device = [ordered]@{ identifiers = @($Names.DeviceId); name = $Names.DeviceName; manufacturer = 'Steam Engine' }
    $list = New-Object System.Collections.ArrayList
    foreach ($name in @($CommandNames)) {
        if (-not "$name") { continue }
        $n = "$name".ToLowerInvariant()
        [void]$list.Add([pscustomobject]@{ Topic = (Get-SteamEnginePluginTopic 'command' $n $Names); Config = [ordered]@{
                name                  = 'Run ' + $n
                unique_id             = Get-SteamEngineUniqueId $Names "steam_agent_cmd_$n" "run_$n"
                default_entity_id     = 'button.' + $Names.EntityPrefix + 'run_' + $n
                command_topic         = $t.AgentCommand
                payload_press         = 'run:' + $n
                availability_topic    = $t.AgentStatus
                payload_available     = 'online'
                payload_not_available = 'offline'
                icon                  = 'mdi:play-box-outline'
                device                = $device
            } })
    }
    foreach ($name in @($BusyNames)) {
        if (-not "$name") { continue }
        $n = "$name".ToLowerInvariant()
        [void]$list.Add([pscustomobject]@{ Topic = (Get-SteamEnginePluginTopic 'busy' $n $Names); Config = [ordered]@{
                name              = 'Busy ' + $n
                unique_id         = Get-SteamEngineUniqueId $Names "steam_agent_busy_$n" "busy_$n"
                default_entity_id = 'binary_sensor.' + $Names.EntityPrefix + 'busy_' + $n
                state_topic       = $t.AgentState
                value_template    = '{{ value_json.busy.' + $n + ' | default("OFF") }}'
                payload_on        = 'ON'
                payload_off       = 'OFF'
                device_class      = 'running'
                icon              = 'mdi:progress-wrench'
                expire_after      = 900   # as the state sensors of Get-SteamEngineDiscovery
                device            = $device
            } })
    }
    return @($list.ToArray())
}
