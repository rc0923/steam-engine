# Changelog

## 0.2.0 – 2026-10-22

First public version.

- Integration with one settings page: update check, install and uninstall jobs with a queue, new
  purchases, waking the PC, auto off, idle prompt, reminder and the PC switch with a shutdown lock.
- Entity names, attributes and push notifications in English and German, following the language of
  Home Assistant. New installs get English entity IDs (`switch.steam_engine_pc`, …).
- PC side: Steam agent, SteamCMD job scripts and library report in `%LOCALAPPDATA%\SteamEngine`,
  set up and updated by `Install-SteamEngine.ps1`, removed by `Uninstall-SteamEngine.ps1`.
- MQTT protocol in English, see [PROTOCOL.md](PROTOCOL.md).
- Plugins: entities with the label "PC busy" keep the PC on; scripts listed in `plugins.psd1` can be
  started from Home Assistant.

0.1 was the unreleased predecessor with German names; `Install-SteamEngine.ps1` moves such an
installation to the layout of 0.2.
