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
| `steam/agent/info` (since 0.7) | yes | agent | who runs as this PC: `{"computer": "<computer name>", "pc_id": "", "pc_name": ""}`, sent on each connect; cleared by the uninstall. Home Assistant shows a PC that is not set up yet as found (MQTT discovery) |
| `steam/agent/command` | no | HA | commands, see below |
| `steam/job` | final states only | `install.ps1`, `report.ps1` (`aborted`, or an end state `install.ps1` could not send) | job state |
| `steam/library` | yes | `report.ps1` | installed games |
| `steam/depots` (since 0.3) | yes | `report.ps1` | installed depots per game with their manifest IDs, `{"<appid>": {"<depot>": "<manifest id>"}}`; sent just before `steam/library`. The update check compares them with the public manifests, because an update of a single depot can keep the build ID. Not part of the library sensor (its attributes stay small) |
| `steam/history` | yes | `report.ps1` | recent installs and updates |
| `steam/uninstall` | no | `uninstall.ps1` | uninstall result |
| `steam/launch_pending` (since 0.6) | yes, QoS 1 | HA (set and clear), lock script (clear) | note that a game start from Home Assistant woke the PC, so the lock at logon is left out once, see below |

## Commands (`steam/agent/command`)

| Command | Effect |
|---|---|
| `install:<appid>,<appid>` | install or update these games with the Steam client (an app ID given twice counts once). One job at a time: games the running job has, or a job that ended since the command came, are left out (so the same command sent again runs once); the others wait for a running install job, and up to 10 minutes for anything else (an uninstall). Nothing is sent on `steam/job` while they wait |
| `library` | send the library again |
| `uninstall:<appid>` | uninstall a game |
| `launch:<appid>` | (since 0.4) start a game with `steam://rungameid/<appid>`; Steam starts first if it does not run. Older agents ignore it |
| `shutdown` | shut the PC down |
| `restart` | restart the PC |
| `lock` | lock the PC |
| `close_games` | (since 0.5) close all running games: every process of the logged-on user's session whose executable lies in the install folder (`<library>\steamapps\common\<installdir>\`) of an app Steam runs right now (`RunningAppID` and every app with `Running` = 1 under `HKCU\Software\Valve\Steam\Apps`, so several games at once are covered). The Steam client itself is never touched, nor a tool in `steamapps\common` that Steam did not start (e.g. Wallpaper Engine started with Windows). The games are asked to close first (their main window gets a close request); those still running after 10 s are stopped by force. A process that cannot be stopped (elevated, an anti-cheat service) is skipped and logged. The agent keeps taking commands meanwhile and sends its state about 3 s after the end, so `game_running` turns `OFF` without waiting for the next round. Older agents ignore it |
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

`steam_downloading` is `ON` while the manifest of a game shows that Steam works on it right now
(StateFlags: update running, reconfiguring, validating, adding files, preallocating, downloading,
staging, committing), or while Steam wrote to `steamapps\downloading\<appid>` within the last 3
minutes (15 minutes for a game whose update is only paused or queued). Since 0.5 a paused or queued
update alone no longer counts, so it does not block the shutdown for good.

## Telemetry (`steam/agent/telemetry`)

| Field | Value |
|---|---|
| `last_input` | time of the last keyboard or mouse input, ISO 8601 in UTC, e.g. `2026-10-31T12:34:56+00:00` (since 0.5 independent of the PC's language settings) |
| `network_bytes_s` | bytes per second at the adapter with the default route; `null` in the first round and while it cannot be measured |
| `network_adapter` | name of that adapter; `null` while the rate cannot be measured (since 0.5; before, the last name stayed) |

## Job state (`steam/job`)

`state` is one of:

| State | Meaning |
|---|---|
| `started` | job accepted, attribute `appids` |
| `downloading` | one game is downloading |
| `installed` | one game is done |
| `skipped` | one game was skipped (Steam client working on it right now, not enough space, a game is running) |
| `error` | one game failed (always with `appid` and `position`) |
| `done` | job finished |
| `done_with_errors` | job finished; at least one game failed, had not enough space or was not started because a game was running. Also when the job itself failed: then `failed` holds all games not handled yet, with `reason` and `reason_code` |
| `aborted` | job was interrupted (PC off, script stopped); sent by `report.ps1` when it finds `install.lock` of a job that no longer runs |

Every job that sent `started` ends with `done`, `done_with_errors` or `aborted`. If `install.ps1`
cannot send its end state for about a minute (MQTT down), it keeps it in `jobs\install_final.json`;
the next `report.ps1` or job sends it (retained) instead of `aborted`. A game the Steam client only
holds paused or queued is not skipped: the job starts it with `steam://validate/<appid>`.

While a game downloads, `downloading` is sent every 10 seconds, also unchanged: only end states are
retained, so after a restart of Home Assistant or an MQTT reconnect a running job shows again within
seconds. The integration counts a job as running from `started` to its end, also while it reports
`installed`, `skipped` or `error` (with `position`) between two games; it compares the result lists
of an end state with the games it sent, so an end read again after a restart is not taken for the
end of a newer job.

Attributes:

| Field | Content |
|---|---|
| `appids`, `count` | the app IDs of the job and their number |
| `position`, `appid` | the current game and its place in the job |
| `percent` | download progress of the current game |
| `phase` | `download`, `verify`, `commit` or `prepare` |
| `phase_percent` | progress of the current phase |
| `downloaded_gb` / `total_gb` | downloaded and total size |
| `updated` | time of the last progress, ISO 8601 in UTC with `+00:00` (since 0.5; before, local time without offset) |
| `reason` | English text |
| `reason_code` | (since 0.5) a code for `reason` on `error` and `skipped`, and on a `done_with_errors` of the whole job, see below |
| `needed_gb` / `free_gb` | space needed and free for a game skipped for lack of space |
| `ok`, `failed`, `skipped` | lists of app IDs; `skipped` only holds games the Steam client was already handling, games without space are in `no_space`, games held back by a running game in `game_running` |
| `no_space` | list of `{appid, needed_gb, free_gb, drive}` |
| `new` | app IDs installed for the first time |
| `game_running` | (since 0.3) app IDs not started because a game was running |

`reason_code` (since 0.5; `reason` stays the English text):

| Code | Meaning |
|---|---|
| `drive_unavailable` | the drive of the game's library is not there |
| `settings_unreadable` | `settings.psd1` cannot be read, so there is no library for a first install |
| `not_a_library` | `InstallLibrary` is not a library of the Steam client |
| `steam_busy` | `skipped`: the Steam client works on the game right now |
| `game_running` | `skipped`: a game is running |
| `install_folder_unknown` | a first install without app info from api.steamcmd.net |
| `no_space` | `skipped`: not enough space (with `needed_gb`, `free_gb`, `drive`) |
| `steam_did_not_exit` | the Steam client did not exit for the restart a first install needs |
| `manifest_not_written` | the manifest for a first install could not be written |
| `steam_not_logged_on` | the Steam client did not log on |
| `not_installed_after` | Steam ended without the game installed |
| `steam_error` | Steam reported an error it did not get past |
| `download_not_started` | Steam never started the download |
| `steam_not_running` | the Steam client is not running |
| `no_progress` | no progress for the idle time |
| `unexpected_error` | an unexpected error with this game |
| `job_failed` | `done_with_errors`: the job stopped unexpectedly |
| `job_running` | `done_with_errors`: another Steam job (not an install) held the job lock for more than 10 minutes |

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
| `entries[].source` | `ha` (installed, updated or, since 0.5, removed by a Steam Engine job), `steam` (by the Steam client itself) |
| `entries[].old_build` / `new_build` | build IDs before and after |

## Uninstall result (`steam/uninstall`)

| Field | Content |
|---|---|
| `appid`, `name` | the game |
| `result` | `ok`, `error` |
| `reason` | a code (`invalid_appid`, `job_running` (an install job runs, or another uninstall still runs after 3 minutes), `not_installed`, `drive_unavailable` (the game's library is on a drive that is not there), `library_unreadable` (libraryfolders.vdf could not be read), `steam_busy` (Steam works on the game right now; since 0.5 a paused or queued update does not count), `unexpected_folder`, `game_running`, `steam_did_not_exit`, `delete_failed`, `unexpected_error` (since 0.5)), shown translated in HA |
| `free_gb` | free space on the drive afterwards |

After a successful uninstall the agent notices the removed manifest in its next round (20 s) and runs
`report.ps1`, so the library is up to date without waiting for the regular report. (Before 0.5
`uninstall.ps1` also ran it itself, so it ran twice.)

## Game start without the lock (`steam/launch_pending`)

Since 0.6. The scheduled task "Steam Engine Lock" (`lock-at-logon.ps1`) locks the screen right after
the automatic sign-in; Windows cannot be unlocked by a script, so a game started from Home Assistant
on a switched-off PC would run behind the lock screen. With the integration option *Start games
without the lock* (settings page, section PC, off by default) Home Assistant leaves a note first:

```json
{"appid": "<appid>", "until": "2026-11-07T12:00:00Z"}
```

`appid` is the game as text of digits, `until` the end of the note's validity in UTC (ISO 8601 with
`Z`), 10 minutes after it was sent. An empty retained message clears it.

| Who | When |
|---|---|
| HA sets it | only for `steam_engine.launch` (also the *Start game* button and the card), only with the option on, and only when the start has to wake the PC (it is off): right before the wake entity is triggered. A start while the PC is on, a manual wake (`pc_wake`, the PC switch) and install or uninstall jobs never set it |
| HA clears it | once the `launch:<appid>` command was sent (or sending it failed), when the agent does not come online within the wake timeout, 10 minutes after setting it at the latest (timer), and at every start or reload of the integration (a note an earlier run left, or one left while the option was on). A clear the broker does not take is sent again every minute as long as the note may still be valid |
| The lock script reads and clears it | before it locks (autologon on, not a remote session): it reads the retained message with a hard limit of about 3 s. A valid note (`until` in exactly the form above, in the future and at most 15 minutes ahead, `appid` only digits, not the note it used last, which it keeps in `lock-at-logon.used`) means it does not lock and clears the note (empty retained). No note, an expired, used or malformed one, a timeout or any error: it locks as before |

The PC does not know the option, so the lock script always looks for the note, which can leave the
desktop open for up to about 3 s after each automatic sign-in. Older lock scripts ignore the topic
and always lock.

The note is not signed: any MQTT client allowed to publish on `steam/launch_pending` can leave the
lock out at the next automatic sign-in. With the option on, give the broker an ACL that lets only
Home Assistant's MQTT user and the PC's user write this topic.

## PC names (since 0.7, in progress)

All topics and entities above belong to the PC without a name, the first and usual one. The scripts
take their names from one place (`Get-SteamEngineNames` in `mqtt_publish.ps1`), from `PcName` in
`settings.psd1` (asked by the setup; empty = no name). Home Assistant does not support named PCs yet.
A named PC has topics `steam/pc/<id>/...` instead of `steam/...`,
device `steam_pc_<id>` with the PC's name, unique IDs and entity IDs `steam_pc_<id>_<key>` (the key
as at the end of the default entity IDs below, plugins `run_<name>` and `busy_<name>`). The ID comes
from the name: lower case, umlauts as two letters, only `a-z` and `0-9`, at most 16 characters
(`Kinder-PC` becomes `kinderpc`). The unnamed PC keeps all names below unchanged.

## Entities by MQTT discovery

The agent announces its entities on `homeassistant/<component>/<unique_id>/config` (retained) each
time it connects, all on the device `steam_pc` ("Steam PC"). The configs are defined once in
`mqtt_publish.ps1` (`Get-SteamEngineDiscovery`), which `Uninstall-SteamEngine.ps1` also uses to clear
them. Since 0.5 `install.ps1` no longer announces the job sensor.

Plugin names (keys in `plugins.psd1`) may only contain `A-Z`, `a-z`, `0-9` and `_`; they are
lower-cased in topics, unique IDs and entity IDs. The agent notes the plugin entities it announced in
`agent\announced_plugins.txt`. When a name is no longer in `plugins.psd1`, it clears that entity's
config (empty retained message) on its next connect. An entry it leaves out because of a mistake
(e.g. a busy entry without `Processes`) keeps its entity, and nothing is cleared while `plugins.psd1`
cannot be read.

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
| Close games (since 0.5) | button | `steam_agent_close_games` | `button.steam_pc_close_games` |
| Run `<name>` (plugin command) | button | `steam_agent_cmd_<name>` | `button.steam_pc_run_<name>` |
| Busy `<name>` (plugin busy entry) | binary_sensor | `steam_agent_busy_<name>` | `binary_sensor.steam_pc_busy_<name>` |
