# Minimaler MQTT-3.1.1-Publisher (CONNECT + PUBLISH[+PUBACK] + DISCONNECT) ueber rohes TCP.
# Kein externer MQTT-Client noetig; genuegt fuer einzelne retained Publishes wie hier gebraucht.
#
# Sicherheitshinweis: CONNECT enthaelt Benutzername/Passwort im Klartext (Port 1883,
# unverschluesselt). Diese Datei darf Zugangsdaten NIRGENDS ausgeben oder loggen - weder
# ueber Write-Host/Write-Verbose noch in geworfenen Fehlermeldungen. Bei Verbindungsfehlern
# nur Rueckgabecodes/generische Meldungen werfen, nie den CONNECT-Payload oder gelesene
# Zeilen aus der Zugangsdaten-Datei.

# Gemeinsame lokale Einstellungen der Steam Engine (Schritt 11d1). Install-SteamEngine.ps1 legt sie an:
# %LOCALAPPDATA%\SteamBibliothekReport\steam-engine.local.psd1, z. B.
# @{ MqttHost = 'homeassistant.local'; MqttPort = 1883; SteamCmdDir = 'C:\SteamCMD'; InstallLibrary = 'D:\SteamLibrary' }
# Fehlt die Datei oder ein Wert, gilt der Standard. SteamRoot kommt aus der Registry des Steam-Clients.
function Get-SteamEngineConfig {
    $cfg = [ordered]@{
        MqttHost       = 'homeassistant.local'
        MqttPort       = 1883
        SteamCmdDir    = 'C:\SteamCMD'
        InstallLibrary = ''
        SteamRoot      = 'C:\Program Files (x86)\Steam'
    }
    $reg = Get-ItemProperty 'HKCU:\Software\Valve\Steam' -ErrorAction SilentlyContinue
    if ($reg -and $reg.SteamPath) { $cfg.SteamRoot = ($reg.SteamPath -replace '/', '\') }
    $f = Join-Path $env:LOCALAPPDATA 'SteamBibliothekReport\steam-engine.local.psd1'
    if (Test-Path $f) {
        try {
            $d = Import-PowerShellDataFile $f
            foreach ($k in @($d.Keys)) { if ($null -ne $d[$k] -and "$($d[$k])" -ne '') { $cfg[$k] = $d[$k] } }
        } catch { }
    }
    # Ziel-Bibliothek fuer SteamCMD: leer = Steam-Hauptordner
    if ([string]::IsNullOrWhiteSpace($cfg.InstallLibrary)) { $cfg.InstallLibrary = $cfg.SteamRoot }
    $cfg.MqttPort = [int]$cfg.MqttPort
    return $cfg
}

function Get-MqttCredentials([string]$Path) {
    $result = [ordered]@{ Username = ''; Password = '' }
    if (Test-Path $Path) {
        foreach ($line in Get-Content $Path) {
            if ($line -match '^\s*username\s*=\s*(.*)$') { $result.Username = $matches[1].Trim() }
            if ($line -match '^\s*password\s*=\s*(.*)$') { $result.Password = $matches[1].Trim() }
        }
    }
    return $result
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
        if ($read -le 0) { throw "Verbindung geschlossen beim Lesen der MQTT-Antwort." }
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
            throw "Zeitueberschreitung beim Verbindungsaufbau zu ${BrokerHost}:${Port}."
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
            throw "Unerwartete CONNACK-Antwort vom Broker."
        }
        $connAckBody = Read-MqttExactBytes $stream 2
        if ($connAckBody[1] -ne 0x00) {
            throw "MQTT-Verbindung vom Broker abgelehnt, Return Code $($connAckBody[1])."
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
                throw "Unerwartete PUBACK-Antwort vom Broker."
            }
            $pubAckBody = Read-MqttExactBytes $stream 2
            $ackId = ([int]$pubAckBody[0] -shl 8) -bor [int]$pubAckBody[1]
            if ($ackId -ne $packetId) {
                throw "PUBACK-Packet-ID passt nicht (erwartet $packetId, erhalten $ackId)."
            }
        }

        # --- DISCONNECT ---
        $disconnect = [byte[]]@(0xE0, 0x00)
        $stream.Write($disconnect, 0, 2)
    } finally {
        $client.Close()
    }
}
