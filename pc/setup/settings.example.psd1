# Local settings of Steam Engine on the Windows PC: all keys with their defaults.
# Live: %LOCALAPPDATA%\SteamEngine\settings.psd1 (created by Install-SteamEngine.ps1; -MqttHost and
# -InstallLibrary change it, with -Update too). A missing value takes the default from
# Get-SteamEngineConfig (mqtt_publish.ps1). The keys InstallMethod and SteamCmdDir of versions before
# 0.5 are ignored (SteamCMD is no longer used).
@{
    # Address of the MQTT broker (Mosquitto in Home Assistant)
    MqttHost       = 'homeassistant.local'
    MqttPort       = 1883
    # Steam library for first installs (one of the Steam client's libraries); empty = the main Steam
    # folder. Updates stay in the library a game is in.
    InstallLibrary = ''
    # Name of this PC: only for a second PC on the same Home Assistant (its topics, device and entity
    # IDs then carry it, see PROTOCOL.md); empty for the first PC. Set by the setup, not changed later.
    PcName         = ''
}
