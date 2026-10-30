# MQTT protocol between the PC and Home Assistant

The Windows side (Steam agent, `install.ps1`, `uninstall.ps1`, `report.ps1`) and the integration talk
over MQTT.

Retained topics keep their last message, so Home Assistant has the state again after a restart.

## Topics

| Topic | Retained | Sender | Content |
|---|---|---|---|
| `steam/agent/state` | yes | agent | Steam and game state, libraries, plugin busy flags |
| `steam/agent/status` | yes (last will) | agent | `online` / `offline` |
| `steam/agent/telemetry` | no | agent | last input, network rate |
| `steam/agent/command` | no | HA | commands, see below |
| `steam/job` | final states only | `install.ps1`, `report.ps1` | job state |
| `steam/library` | yes | `report.ps1` | installed games |
| `steam/depots` (since 0.3) | yes | `report.ps1` | installed depots per game with their manifest IDs, `{"<appid>": {"<depot>": "<manifest id>"}}`; sent just before `steam/library`. The update check compares them with the public manifests, because an update of a single depot can keep the build ID. Not part of the library sensor (its attributes stay small) |
| `steam/history` | yes | `report.ps1` | recent installs and updates |
| `steam/uninstall` | no | `uninstall.ps1` | uninstall result |

## Commands (`steam/agent/command`)

| Command | Effect |
|---|---|
| `install:<appid>,<appid>` | install or update these games (Steam client, or SteamCMD with `InstallMethod = 'steamcmd'`) |
| `library` | send the library again |
| `uninstall:<appid>` | uninstall a game |
| `launch:<appid>` | (since 0.4) start a game with `steam://rungameid/<appid>`; Steam starts first if it does not run. Older agents ignore it |
| `shutdown` | shut the PC down |
| `restart` | restart the PC |
| `lock` | lock the PC |
| `ping` | nothing, only a line in `steam-agent.log` (tests the command path) |
| `run:<name>[:<arg>]` | run a plugin script from `plugins.psd1`; the argument goes to it as `-Job` (command and argument are lower-cased; the argument may only contain a-z, 0-9 and `_ . , = ; -`, otherwise the command is ignored) |

## Agent state (`steam/agent/state`)

| Field | Value |
|---|---|
| `steam_running` | `ON` / `OFF` |
| `steam_downloading` | `ON` / `OFF` |
| `downloading_appids` | list of app IDs |
| `game_running` | `ON` / `OFF` |
| `game_appid` | app ID or 0 |
| `free_gb` | most free space of all libraries |
| `libraries` | list of `{path, drive, free_gb, total_gb}` |
| `busy` | `{<plugin>: ON/OFF}` |

## Telemetry (`steam/agent/telemetry`)

| Field | Value |
|---|---|
| `last_input` | time of the last keyboard or mouse input (UTC) |
| `network_bytes_s` | bytes per second at the adapter with the default route |
| `network_adapter` | name of that adapter |

## Job state (`steam/job`)

`state` is one of:

| State | Meaning |
|---|---|
| `started` | job accepted, attribute `appids` |
| `downloading` | one game is downloading |
| `installed` | one game is done |
| `skipped` | one game was skipped (Steam client busy with it, not enough space, a game is running) |
| `error` | one game or the whole job failed |
| `done` | job finished |
| `done_with_errors` | job finished; at least one game failed, had not enough space or was not started because a game was running |
| `aborted` | job was interrupted (PC off, script stopped) |

Attributes:

| Field | Content |
|---|---|
| `appids`, `count` | the app IDs of the job and their number |
| `position`, `appid` | the current game and its place in the job |
| `percent` | download progress of the current game |
| `phase` | `download`, `verify`, `commit` or `prepare` |
| `phase_percent` | progress of the current phase |
| `downloaded_gb` / `total_gb` | downloaded and total size |
| `updated` | time of the last progress |
| `reason` | English text |
| `needed_gb` / `free_gb` | space needed and free for a game skipped for lack of space |
| `ok`, `failed`, `skipped` | lists of app IDs; `skipped` only holds games the Steam client was already handling, games without space are in `no_space`, games held back by a running game in `game_running` |
| `no_space` | list of `{appid, needed_gb, free_gb, drive}` |
| `new` | app IDs installed for the first time |
| `game_running` | (since 0.3) app IDs not started because a game was running; client method |

## Library (`steam/library`)

| Field | Content |
|---|---|
| `count` | number of installed games |
| `games[].appid`, `name`, `buildid`, `size_mb` | per game |
| `games[].last_played` | `YYYY-MM-DD`, or an empty string when never played |
| `games[].unavailable` | (since 0.3) `true` for a game on a library whose drive is not there (USB disk unplugged), listed with its last known data; the integration leaves it out of update checks and deletion suggestions |

## History (`steam/history`)

| Field | Content |
|---|---|
| `latest` | time of the newest entry |
| `total` | number of all entries |
| `entries` | the newest entries |
| `entries[].time`, `appid`, `name` | per entry |
| `entries[].kind` | `installed`, `updated`, `removed` |
| `entries[].source` | `ha` (installed by a Steam Engine job), `steam` (by the Steam client itself) |
| `entries[].old_build` / `new_build` | build IDs before and after |

## Uninstall result (`steam/uninstall`)

| Field | Content |
|---|---|
| `appid`, `name` | the game |
| `result` | `ok`, `error` |
| `reason` | a code (`invalid_appid`, `job_running`, `not_installed`, `drive_unavailable` (the game's library is on a drive that is not there), `library_unreadable` (libraryfolders.vdf could not be read), `steam_busy`, `unexpected_folder`, `game_running`, `steam_did_not_exit`, `delete_failed`), shown translated in HA |
| `free_gb` | free space on the drive afterwards |

After a successful uninstall, `uninstall.ps1` runs `report.ps1` at once, so the library is up to date
without waiting for the agent's next round.

## Entities by MQTT discovery

The agent announces its entities on `homeassistant/<component>/<unique_id>/config` (retained), all
on the device `steam_pc` ("Steam PC"). `install.ps1` announces the job sensor too.

The unique IDs are frozen legacy IDs and must never change: Home Assistant knows each entity by its
unique ID, and a new one orphans the entity together with its history, area and labels. The
integration finds the agent's entities by these unique IDs. `default_entity_id` (Home Assistant
2025.10 or newer) only names entities new to Home Assistant; existing entities keep their entity ID.

| Entity | Component | Unique ID (frozen) | Default entity ID |
|---|---|---|---|
| Steam library | sensor | `steam_bibliothek` | `sensor.steam_pc_library` |
| Steam job | sensor | `steam_installation_status` | `sensor.steam_pc_install_status` |
| Update history | sensor | `steam_verlauf` | `sensor.steam_pc_history` |
| Agent online | binary_sensor | `steam_agent_online` | `binary_sensor.steam_pc_agent_online` |
| Steam downloading | binary_sensor | `steam_agent_steam_laedt` | `binary_sensor.steam_pc_steam_downloading` |
| Steam running | binary_sensor | `steam_agent_steam_laeuft` | `binary_sensor.steam_pc_steam_running` |
| Game running | binary_sensor | `steam_agent_spiel_laeuft` | `binary_sensor.steam_pc_game_running` |
| Last input | sensor | `steam_agent_zuletzt_aktiv` | `sensor.steam_pc_last_input` |
| Network throughput | sensor | `steam_agent_netzwerk` | `sensor.steam_pc_network` |
| Steam library free space | sensor | `steam_agent_bibliothek_frei` | `sensor.steam_pc_library_free` |
| Shut down PC | button | `steam_agent_herunterfahren` | `button.steam_pc_shutdown` |
| Restart PC | button | `steam_agent_neustarten` | `button.steam_pc_restart` |
| Lock PC | button | `steam_agent_sperren` | `button.steam_pc_lock` |
| Run `<name>` (plugin command) | button | `steam_agent_cmd_<name>` | `button.steam_pc_run_<name>` |
| Busy `<name>` (plugin busy entry) | binary_sensor | `steam_agent_busy_<name>` | `binary_sensor.steam_pc_busy_<name>` |
