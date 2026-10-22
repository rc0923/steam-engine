# Lokale Einstellungen der Steam Engine auf dem Windows-PC (Schritt 11d1).
# Live: %LOCALAPPDATA%\SteamBibliothekReport\steam-engine.local.psd1 (legt Install-SteamEngine.ps1 an).
# Fehlt ein Wert, gilt der Standard aus Get-SteamEngineConfig (mqtt_publish.ps1).
@{
    # Adresse des MQTT-Brokers (Mosquitto in Home Assistant)
    MqttHost       = 'homeassistant.local'
    MqttPort       = 1883
    # Ordner mit steamcmd.exe
    SteamCmdDir    = 'C:\SteamCMD'
    # Steam-Bibliothek, in die SteamCMD installiert; leer = Steam-Hauptordner
    InstallLibrary = ''
}
