# Locks the screen right after logon at the PC itself, so a PC that logs on by itself (autologon after
# a wake-up) does not stand open; Steam and the agent keep running in the locked session. Only while
# Windows autologon is set up (then a sign-in by hand is locked too, which is rare: autologon keeps
# the user signed in) and not in a remote desktop session.
# Started by the scheduled task "Steam Engine Lock" (Install-SteamEngine.ps1 -LockAtLogon on).
# ASCII only in this file (Windows PowerShell 5.1 reads .ps1 without BOM as ANSI).
$w = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon' -ErrorAction SilentlyContinue
if ("$($w.AutoAdminLogon)" -ne '1') { exit 0 }
Add-Type -AssemblyName System.Windows.Forms
if ([System.Windows.Forms.SystemInformation]::TerminalServerSession) { exit 0 }
Start-Process rundll32.exe -ArgumentList 'user32.dll,LockWorkStation'
