# Local settings of Steam Engine on the Windows PC.
# Live: %LOCALAPPDATA%\SteamBibliothekReport\steam-engine.local.psd1 (created by Install-SteamEngine.ps1).
# A missing value takes the default from Get-SteamEngineConfig (mqtt_publish.ps1).
@{
    # Address of the MQTT broker (Mosquitto in Home Assistant)
    MqttHost       = 'homeassistant.local'
    MqttPort       = 1883
    # Folder with steamcmd.exe
    SteamCmdDir    = 'C:\SteamCMD'
    # Steam library that SteamCMD installs to; empty = the main Steam folder
    InstallLibrary = ''
}
