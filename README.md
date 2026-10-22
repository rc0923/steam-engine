# Steam Engine

Home Assistant integration that keeps the Steam games on a Windows PC up to date and switches the PC
on and off for it.

- Checks your Steam library for updates every hour and installs them through SteamCMD, also for
  games you bought on another device (optional).
- Wakes the PC when there is work to do (Wake-on-LAN box, smart plug, script, anything with a
  button or switch in Home Assistant) and shuts it down again once it has been idle long enough.
- Asks by push notification whether to shut down a PC that someone started by hand and then left
  idle, and never shuts down while Steam downloads, a game runs or a plugin needs the PC.
- One settings page in Home Assistant for all wait times.

> **Status: early beta.** It runs on one setup so far. Names and notifications are in English or
> German, following the language of Home Assistant.

## How it works

```
Home Assistant (this integration)  <-- MQTT -->  Windows PC (Steam agent + SteamCMD scripts)
```

The PC side is a small PowerShell agent that runs as a scheduled task at logon. It reports the
Steam library, download state, idle time and network traffic over MQTT discovery and takes jobs
(install, uninstall, shut down, lock, restart). No Home Assistant token is stored on the PC.

## Requirements

- Home Assistant 2026.3 or newer with the MQTT integration (e.g. the Mosquitto broker app).
- A Windows 10/11 PC with the Steam client and Windows PowerShell 5.1.
- Something in Home Assistant that can switch the PC on: a button, switch or script.
  Optional: a binary sensor that shows whether the PC is reachable (e.g. Ping).
- The Home Assistant Companion App for push notifications.
- Optional: a Steam Web API key and your SteamID64 to notice new purchases.

## Installation

### 1. Home Assistant

With HACS: *HACS → ⋮ → Custom repositories*, add this repository as type *Integration*, then
install **Steam Engine** and restart Home Assistant.

Manually: copy `custom_components/steam_engine` to `/config/custom_components/` and restart.

Then add it under *Settings → Devices & services → Add integration → Steam Engine*.

### 2. The PC

Copy the `pc` folder to the PC and run in Windows PowerShell:

```powershell
powershell -ExecutionPolicy Bypass -File pc\setup\Install-SteamEngine.ps1
```

It asks for the MQTT broker address and login, downloads SteamCMD if needed, walks you through the
first Steam login (Steam Guard) and creates the scheduled tasks. To update the scripts later:

```powershell
powershell -ExecutionPolicy Bypass -File pc\setup\Install-SteamEngine.ps1 -Aktualisieren
```

`Uninstall-SteamEngine.ps1 -Ja` removes everything again (without `-Ja` it only shows what it
would do; games and the Steam client stay). After the agent's first start, reload the
integration once so it finds the agent's entities.

For waking to be useful the PC has to start without anyone logging in (Windows autologon).

## Settings

*Settings → Devices & services → Steam Engine → Configure*

| Section | What you set |
|---|---|
| PC | "PC reachable" sensor and the entity that switches the PC on |
| Notifications | Companion App notify service, page to open when tapping a notification |
| Auto off | Idle time, quiet time, minimum time after waking, network limit |
| Idle prompt | When to ask about a PC that was started by hand |
| Reminder | Reminder while auto off is switched off |
| Steam | Update check interval, stall limit, dashboard link, Steam Web API key and SteamID64 |

## Entities

Entity names follow the language of Home Assistant (English and German so far).

| Entity | Meaning |
|---|---|
| `switch.steam_engine_pc` | The PC. Off shuts it down unless Steam or a plugin keeps it busy |
| `switch.steam_engine_auto_off` | Main switch for auto off and the idle prompt |
| `switch.steam_engine_woken_by_automation` | Set when the integration woke the PC; only then auto off applies |
| `switch.steam_engine_install_new_purchases` | Install new purchases at once |
| `binary_sensor.steam_engine_safe_to_shut_down` | PC is idle and nothing needs it (attributes `safe_since`, `off_at`: planned shutdown) |
| `binary_sensor.steam_engine_steam_busy` | Steam downloads or installs |
| `binary_sensor.steam_engine_busy_by_plugin` | A plugin keeps the PC busy (attribute `busy_by`) |
| `sensor.steam_engine_updates` | Number of pending updates (attributes `games`, `check_running`, `auto_update`: games updated automatically) |
| `sensor.steam_engine_not_installed` | Owned games that are not installed (attributes `games`, `owned`, `new`) |
| `sensor.steam_engine_download_progress` | Download progress in percent (attributes `job`, `queue`) |
| `sensor.steam_engine_last_answer`, `sensor.steam_engine_query` | Details of the last update check |

## Services

| Service | Purpose |
|---|---|
| `steam_engine.install` | Install or update games (`appid`, several allowed); queued if a job runs |
| `steam_engine.uninstall` | Uninstall a game |
| `steam_engine.check_updates` | Check for updates now |
| `steam_engine.check_owned` | Check for new purchases now |
| `steam_engine.set_auto_update` | Switch automatic updates for one game on or off |
| `steam_engine.pc_wake` | Wake the PC and wait until it is ready (for your own automations) |
| `steam_engine.pc_shutdown_when_idle` | Shut down a woken PC once nothing needs it any more |

## Plugins

Your own automations can keep the PC on: give any entity the label **PC busy** (label ID `pc_busy`).
While it is on (automations and scripts: while they run), the PC is not shut down. Use
`steam_engine.pc_wake` before and `steam_engine.pc_shutdown_when_idle` after the work.

Scripts on the PC can be started from HA too: list them in `%LOCALAPPDATA%\SteamEngine\agent\plugins.psd1`
(`Commands`, see `PROTOCOL.md`), the agent then offers a button per script and a busy sensor per
`Busy` entry.

## License

MIT, see [LICENSE](LICENSE).
