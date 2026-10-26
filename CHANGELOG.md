# Changelog

## Unreleased

- New option `Install-SteamEngine.ps1 -LockAtLogon on`: the task "Steam Engine Lock" locks the screen
  right after an autologon at the PC itself (not in a remote desktop session, not when autologon is
  off), so a PC woken by Home Assistant does not stand open; Steam and the agent keep running.
  `-LockAtLogon off` removes it, the uninstall script too. The setup also warns when "only allow
  Windows Hello sign-in" would keep autologon from working.
- One scheduled task less: the agent starts the library report itself, a minute after its start and
  every 30 minutes (stopping one that still runs after 5 minutes), besides the existing starts after
  an uninstall and on the command `library`. The setup removes the task "Steam Engine Library" (its
  definition is saved in `agent\task_backup`), the uninstall script still removes it if present.
  Going back to an older version: register the task again first, e.g.
  `Register-ScheduledTask -TaskName 'Steam Engine Library' -Xml (Get-Content <agent\task_backup\Steam_Engine_Library_*.xml> -Raw)`,
  or run the older setup without `-Update`.
- Fix: two library reports at once (the one `install.ps1`/`uninstall.ps1` runs after a game and the
  one the agent starts for Home Assistant in the same second) added history entries twice and shared
  their MQTT client IDs. `report.ps1` now runs one at a time, a second one waits for the first.
- The push "Steam Engine is not reporting" names the scheduled task "Steam Engine Agent" (it still
  said "SteamAgent", the name of 0.1).
- The MQTT password on the PC is stored encrypted with Windows DPAPI (`password_dpapi=` in
  `mqtt_credentials.txt`), readable only for the Windows user who ran the setup, on that PC. The
  setup encrypts a password still in plain text on every run, also with `-Update`; a hand-written
  `password=` line keeps working until then. New switch `-MqttLogin` enters the MQTT login again.
  The logs say why a login cannot be used (file missing, password not readable for this user), and
  the setup and the uninstall script no longer try to log in to the broker then. A hand-written file
  in ANSI is read as ANSI (a non-ASCII password is not garbled before it is encrypted). Plugins that
  read the login with `Get-MqttCredentials` need no change. Going back to an older version needs the
  MQTT login again: replace the `password_dpapi=` line by `password=<password>`.
- The update check also finds updates that change a single depot but keep the build ID (seen with
  Battlefield 2042: Steam had such an update waiting for days while the check reported none). The
  PC sends the installed depots with their manifest IDs on the new retained topic `steam/depots`,
  and the integration compares them with the public manifests from api.steamcmd.net.
- Automatic updates are sent at most twice per public state of a game, so a game that the check keeps
  seeing as outdated after Steam reported it fine (e.g. a beta branch) is not updated again and again.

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
- A Steam library on a drive that is not there (USB disk unplugged) no longer breaks the agent's
  state report, the library report, an uninstall or a job. Its games stay in the library with their
  last known data and `unavailable: true` (not reported as removed; left out of update checks and
  deletion suggestions), an install or uninstall of such a game fails with "the drive of its library
  is not available" instead of installing it a second time elsewhere, the agent still notices
  uninstalls in the other libraries, and the setup marks the drive as not available. A library folder
  that was deleted while its drive is there counts as empty.
- The agent, the library report and the install and uninstall jobs read the libraries through one
  function (`Get-SteamLibraryInfo` in `mqtt_publish.ps1`): `libraryfolders.vdf` read shared and as
  UTF-8, tried again while Steam writes it (and an error instead of a list without the other
  libraries), no duplicate main folder (the library report listed games in the main Steam folder
  twice when the registry and the vdf differ in case), and `-LiteralPath`, so `[ ]` is no wildcard
  (with `[ ]` in the library path an uninstall reported "not installed"; with `[ ]` in the game
  folder name it removed only the manifest and left the game folder behind). The uninstall reads the
  manifest as UTF-8 (a game folder with non-ASCII characters was not found).
- Setup: works with only the main Steam folder as library (the list became a single string, and the
  choice "1" picked its first letter), checks the library number, writes `settings.psd1` as UTF-8
  with all quote characters doubled and reads it back, and copies the shared `mqtt_publish.ps1`
  first.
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
