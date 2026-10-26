# Local settings of Steam Engine on the Windows PC.
# Live: %LOCALAPPDATA%\SteamEngine\settings.psd1 (created by Install-SteamEngine.ps1).
# A missing value takes the default from Get-SteamEngineConfig (mqtt_publish.ps1).
@{
    # Address of the MQTT broker (Mosquitto in Home Assistant)
    MqttHost       = 'homeassistant.local'
    MqttPort       = 1883
    # How games are installed and updated:
    #   'client'   the Steam client itself (default, no SteamCMD and no stored login needed)
    #   'steamcmd' SteamCMD with the login in jobs\steam_login.txt (only when chosen: set here, or run
    #              Install-SteamEngine.ps1 -InstallMethod steamcmd; no automatic switch between the two)
    InstallMethod  = 'client'
    # Folder with steamcmd.exe (only for InstallMethod 'steamcmd')
    SteamCmdDir    = 'C:\SteamCMD'
    # Steam library for first installs; empty = the main Steam folder
    InstallLibrary = ''
}
