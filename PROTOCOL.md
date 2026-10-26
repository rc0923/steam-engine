# MQTT protocol between the PC and Home Assistant

The Windows side (Steam agent, `install.ps1`, `uninstall.ps1`, `report.ps1`) and the integration talk
over MQTT. Up to version 0.1 every name in it was German; since version 0.2 the names are English.
The old names are listed for reference (see *Migration*).

Retained topics keep their last message, so Home Assistant has the state again after a restart.

## Topics

| Old (≤ 0.1) | New (since 0.2) | Retained | Sender | Content |
|---|---|---|---|---|
| `steam/agent/state` | `steam/agent/state` | yes | agent | Steam and game state, libraries, plugin busy flags |
| `steam/agent/status` | `steam/agent/status` | yes (last will) | agent | `online` / `offline` |
| `steam/agent/telemetrie` | `steam/agent/telemetry` | no | agent | last input, network rate |
| `steam/agent/befehl` | `steam/agent/command` | no | HA | commands, see below |
| `steam/installation` | `steam/job` | final states only | `install.ps1`, `report.ps1` | job state |
| `steam/bibliothek` | `steam/library` | yes | `report.ps1` | installed games |
| – | `steam/depots` (since 0.3) | yes | `report.ps1` | installed depots per game with their manifest IDs, `{"<appid>": {"<depot>": "<manifest id>"}}`; sent just before `steam/library`. The update check compares them with the public manifests, because an update of a single depot can keep the build ID. Not part of the library sensor (its attributes stay small) |
| `steam/verlauf` | `steam/history` | yes | `report.ps1` | recent installs and updates |
| `steam/deinstallation` | `steam/uninstall` | no | `uninstall.ps1` | uninstall result |

## Commands (`steam/agent/command`)

| Old | New | Effect |
|---|---|---|
| `auftrag:<appid>,<appid>` | `install:<appid>,<appid>` | install or update these games (Steam client, or SteamCMD with `InstallMethod = 'steamcmd'`) |
| `bibliothek` | `library` | send the library again |
| `deinstallieren:<appid>` | `uninstall:<appid>` | uninstall a game |
| `herunterfahren` | `shutdown` | shut the PC down |
| `neustarten` | `restart` | restart the PC |
| `sperren` | `lock` | lock the PC |
| `ping` | `ping` | nothing, only a line in `steam-agent.log` (tests the command path) |
| `ausfuehren:<name>[:<arg>]` | `run:<name>[:<arg>]` | run a plugin script from `plugins.psd1`; the argument goes to it as `-Job` (command and argument are lower-cased; the argument may only contain a-z, 0-9 and `_ . , = ; -`, otherwise the command is ignored) |

## Agent state (`steam/agent/state`)

| Old | New | Value |
|---|---|---|
| `steam_laeuft` | `steam_running` | `ON` / `OFF` |
| `steam_laedt` | `steam_downloading` | `ON` / `OFF` |
| `laedt_appids` | `downloading_appids` | list of app IDs |
| `spiel_laeuft` | `game_running` | `ON` / `OFF` |
| `spiel_appid` | `game_appid` | app ID or 0 |
| `frei_gb` | `free_gb` | most free space of all libraries |
| `bibliotheken` | `libraries` | list of `{path, drive, free_gb, total_gb}` (old: `pfad`, `laufwerk`, `frei_gb`, `gesamt_gb`) |
| `belegt` | `busy` | `{<plugin>: ON/OFF}` |

## Telemetry (`steam/agent/telemetry`)

| Old | New |
|---|---|
| `zuletzt_aktiv` | `last_input` |
| `netz_bytes_s` | `network_bytes_s` |
| `netz_adapter` | `network_adapter` |

## Job state (`steam/job`)

`state` (old `status`) is one of:

| Old | New | Meaning |
|---|---|---|
| `gestartet` | `started` | job accepted, attribute `appids` (old `auftraege`) |
| `laedt` | `downloading` | one game is downloading |
| `installiert` | `installed` | one game is done |
| `uebersprungen` | `skipped` | one game was skipped (Steam client busy with it, not enough space, a game is running) |
| `fehler` | `error` | one game or the whole job failed |
| `fertig` | `done` | job finished |
| `fertig_mit_fehlern` | `done_with_errors` | job finished; at least one game failed, had not enough space or was not started because a game was running |
| `abgebrochen` | `aborted` | job was interrupted (PC off, script stopped) |

Attributes:

| Old | New |
|---|---|
| `auftraege` | `appids` |
| `anzahl` | `count` |
| `position` | `position` |
| `appid` | `appid` |
| `prozent` | `percent` |
| `phase` (`laden`, `pruefen`, `uebernehmen`, `vorbereiten`) | `phase` (`download`, `verify`, `commit`, `prepare`) |
| `phase_prozent` | `phase_percent` |
| `geladen_gb` / `gesamt_gb` | `downloaded_gb` / `total_gb` |
| `stand` | `updated` |
| `grund` | `reason` (English text) |
| `benoetigt_gb` / `frei_gb` | `needed_gb` / `free_gb` |
| `ok`, `fehler`, `uebersprungen` | `ok`, `failed`, `skipped` (lists of app IDs; `skipped` only holds games the Steam client was already handling, games without space are in `no_space`, games held back by a running game in `game_running`) |
| `kein_platz` | `no_space`: list of `{appid, needed_gb, free_gb, drive}` (old: `benoetigt_gb`, `frei_gb`, `laufwerk`) |
| `neu` | `new` (app IDs installed for the first time) |
| – | `game_running` (since 0.3: app IDs not started because a game was running; client method) |

## Library (`steam/library`)

| Old | New |
|---|---|
| `anzahl` | `count` |
| `games[].appid`, `name`, `buildid`, `size_mb` | unchanged |
| `games[].zuletzt_gespielt` | `games[].last_played` (`YYYY-MM-DD`, or an empty string when never played) |
| – | `games[].unavailable` (since 0.3): `true` for a game on a library whose drive is not there (USB disk unplugged), listed with its last known data; the integration leaves it out of update checks and deletion suggestions |

## History (`steam/history`)

| Old | New |
|---|---|
| `letzte` | `latest` |
| `gesamt` | `total` |
| `eintraege` | `entries` |
| `zeit`, `appid`, `name` | `time`, `appid`, `name` |
| `art` (`installiert`, `aktualisiert`, `entfernt`) | `kind` (`installed`, `updated`, `removed`) |
| `quelle` (`Steam`, `HA`) | `source` (`steam`, `ha`) |
| `alt` / `neu` | `old_build` / `new_build` |

## Uninstall result (`steam/uninstall`)

| Old | New |
|---|---|
| `appid`, `name` | unchanged |
| `ergebnis` (`ok`, `fehler`) | `result` (`ok`, `error`) |
| `grund` | `reason`: a code (`invalid_appid`, `job_running`, `not_installed`, `drive_unavailable` (the game's library is on a drive that is not there), `library_unreadable` (libraryfolders.vdf could not be read), `steam_busy`, `unexpected_folder`, `game_running`, `steam_did_not_exit`, `delete_failed`), shown translated in HA |
| `frei_gb` | `free_gb` |

After a successful uninstall, `uninstall.ps1` runs `report.ps1` at once, so the library is up to date
without waiting for the agent's next round.

## Entities by MQTT discovery

The unique IDs stay as they are (`steam_agent_steam_laedt`, `steam_installation_status`, …), so
existing entities keep their entity IDs. Only their names become English. Since 0.2 the agent also
announces the library (`steam_bibliothek`) and history (`steam_verlauf`) sensors; before, they
existed only from an older retained discovery message.

## Migration

0.2 is rolled out in this order:

1. The integration reads both the old and the new names; it still sends the old commands.
2. All PC scripts switch to the new names at once (`Install-SteamEngine.ps1 -Aktualisieren`). The agent
   listens on both command topics and understands old and new commands. Dashboards that read the old
   states or attributes are changed at the same time.
3. The integration sends the new commands and drops the old names; the agent drops the old commands.
   `Install-SteamEngine.ps1` converts `erweiterungen.psd1` (keys `Befehle`, `Belegt`, `Prozesse`,
   `NachlaufSek`) to `plugins.psd1` (`Commands`, `Busy`, `Processes`, `AfterSec`).

All three steps are done; nothing reads the old names any more.
