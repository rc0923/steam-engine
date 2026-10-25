# Changelog

## Unreleased

- PC side: games are installed and updated by the Steam client instead of SteamCMD. A first install
  writes a minimal appmanifest and restarts the client, an update runs `steam://validate/<appid>`.
  Owned DLC is installed too, no Steam login is stored, and the client is no longer logged off.
  Progress comes from the Steam content log and the bytes `steam.exe` writes.
- New setting `InstallMethod` in `settings.psd1` (`client` by default). SteamCMD is used only with
  `InstallMethod = 'steamcmd'`, never as an automatic fallback. The setup downloads SteamCMD only
  for that method; `Install-SteamEngine.ps1 -InstallMethod steamcmd` also writes the setting into an
  existing `settings.psd1`, and the setup uses the SteamCMD folder named there.
- An update stays in the library the game is in; only first installs go to the library for new games,
  which has to be a library Steam knows.
- A first install is not started while a game runs (the client cannot restart then), and an automatic
  update of the game being played is not sent. The job result lists such games under `game_running`,
  the push says so, and the integration starts them by itself once no game runs and the agent is
  online (also after the PC or Home Assistant was restarted in between). A game installed or
  uninstalled some other way in the meantime leaves that list.
- Steam errors that Steam retries by itself (a short connection loss) end a job only if Steam does not
  get past them within 10 minutes; a started download is never thrown away. A game that Steam does
  not start within 5 minutes (not owned, Steam offline) fails, and its manifest is removed, or by the
  next job if that is not possible right then; until then the agent does not count it as a download,
  so it does not block the shutdown. A client the job shut down is always started again.
- Fix: a job that finished within a second (skipped at once) was not seen as accepted, so the
  integration sent it twice more, by then as an empty `install:` command. New games are also queued
  while a job is between two games.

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
