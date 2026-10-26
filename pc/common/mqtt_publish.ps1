# Minimal MQTT 3.1.1 publisher (CONNECT + PUBLISH[+PUBACK] + DISCONNECT) over plain TCP.
# No external MQTT client needed; enough for single retained publishes like the ones needed here.
# ASCII only in this file (Windows PowerShell 5.1 reads .ps1 without BOM as ANSI).
#
# Security note: CONNECT carries user name and password in plain text (port 1883, unencrypted).
# This file must NEVER print or log credentials - neither by Write-Host/Write-Verbose nor in thrown
# error messages. On connection errors only throw return codes or generic messages, never the
# CONNECT payload or lines read from the credentials file.

# Shared local settings of Steam Engine. Install-SteamEngine.ps1 creates them:
# %LOCALAPPDATA%\SteamEngine\settings.psd1, e.g.
# @{ MqttHost = 'homeassistant.local'; MqttPort = 1883; InstallMethod = 'client'; SteamCmdDir = 'C:\SteamCMD'; InstallLibrary = 'D:\SteamLibrary' }
# Without the file or a value the default applies. SteamRoot comes from the registry of the Steam client.
function Get-SteamEngineConfig {
    $cfg = [ordered]@{
        MqttHost       = 'homeassistant.local'
        MqttPort       = 1883
        InstallMethod  = 'client'
        SteamCmdDir    = 'C:\SteamCMD'
        InstallLibrary = ''
        SteamRoot      = 'C:\Program Files (x86)\Steam'
    }
    $reg = Get-ItemProperty 'HKCU:\Software\Valve\Steam' -ErrorAction SilentlyContinue
    if ($reg -and $reg.SteamPath) { $cfg.SteamRoot = ($reg.SteamPath -replace '/', '\') }
    $f = Join-Path $env:LOCALAPPDATA 'SteamEngine\settings.psd1'
    if (Test-Path $f) {
        try {
            $d = Import-PowerShellDataFile $f
            foreach ($k in @($d.Keys)) { if ($null -ne $d[$k] -and "$($d[$k])" -ne '') { $cfg[$k] = $d[$k] } }
        } catch { }
    }
    # Target library for first installs: empty = the main Steam folder
    if ([string]::IsNullOrWhiteSpace($cfg.InstallLibrary)) { $cfg.InstallLibrary = $cfg.SteamRoot }
    $cfg.MqttPort = [int]$cfg.MqttPort
    return $cfg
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
                $fs = [System.IO.File]::Open($vdf, 'Open', 'Read', 'ReadWrite')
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
        if (-not $connectTask.Wait($TimeoutMs)) {
            throw "Timeout connecting to ${BrokerHost}:${Port}."
        }
        $stream = $client.GetStream()
        $stream.ReadTimeout = $TimeoutMs
        $stream.WriteTimeout = $TimeoutMs

        $hasUser = -not [string]::IsNullOrEmpty($Username)
        $hasPass = -not [string]::IsNullOrEmpty($Password)

        # --- CONNECT ---
        $varHeader = [System.Collections.Generic.List[byte]]::new()
        $varHeader.AddRange((Get-MqttStringBytes 'MQTT'))
        $varHeader.Add(4)   # Protocol Level 4 = MQTT 3.1.1
        $connectFlags = 0x02   # Clean Session
        if ($hasUser) { $connectFlags = $connectFlags -bor 0x80 }
        if ($hasPass) { $connectFlags = $connectFlags -bor 0x40 }
        $varHeader.Add([byte]$connectFlags)
        $keepAlive = 30
        $varHeader.Add([byte](($keepAlive -shr 8) -band 0xFF))
        $varHeader.Add([byte]($keepAlive -band 0xFF))

        $connPayload = [System.Collections.Generic.List[byte]]::new()
        $connPayload.AddRange((Get-MqttStringBytes $ClientId))
        if ($hasUser) { $connPayload.AddRange((Get-MqttStringBytes $Username)) }
        if ($hasPass) { $connPayload.AddRange((Get-MqttStringBytes $Password)) }

        $remaining = $varHeader.Count + $connPayload.Count
        $connectPacket = [System.Collections.Generic.List[byte]]::new()
        $connectPacket.Add(0x10)
        $connectPacket.AddRange((Get-MqttRemainingLengthBytes $remaining))
        $connectPacket.AddRange($varHeader)
        $connectPacket.AddRange($connPayload)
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
