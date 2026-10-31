# Locks the screen right after logon at the PC itself, so a PC that logs on by itself (autologon after
# a wake-up) does not stand open; Steam and the agent keep running in the locked session. Only while
# Windows autologon is set up (then a sign-in by hand is locked too, which is rare: autologon keeps
# the user signed in) and not in a remote desktop session. One line per logon in lock-at-logon.log.
# Started by the scheduled task "Steam Engine Lock" (Install-SteamEngine.ps1 -Update -LockAtLogon on).
# ASCII only in this file (Windows PowerShell 5.1 reads .ps1 without BOM as ANSI).
$logFile = Join-Path $PSScriptRoot 'lock-at-logon.log'

# Never throws. The shared library is loaded only here, after the decision: the lock must not depend
# on it.
function Write-Log([string]$message) {
    try {
        . (Join-Path (Split-Path $PSScriptRoot -Parent) 'mqtt_publish.ps1')
        Write-SteamEngineLog $logFile $message
    } catch {
        try { [System.IO.File]::AppendAllText($logFile, ([DateTime]::Now.ToString('yyyy-MM-dd HH:mm:ss', [System.Globalization.CultureInfo]::InvariantCulture) + '  ' + $message + "`r`n")) } catch { }
    }
}

$w = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon' -ErrorAction SilentlyContinue
if ("$($w.AutoAdminLogon)" -ne '1') { Write-Log 'Not locked: autologon is off.'; exit 0 }
Add-Type -AssemblyName System.Windows.Forms
if ([System.Windows.Forms.SystemInformation]::TerminalServerSession) { Write-Log 'Not locked: remote desktop session.'; exit 0 }
Start-Process rundll32.exe -ArgumentList 'user32.dll,LockWorkStation'
Write-Log 'Screen locked.'
