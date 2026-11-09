# Changelog

## 0.7.0 – unreleased

### Changes (integration)

- Internal, preparation for several PCs: every name of a PC (MQTT topics, the agent's unique IDs,
  the own entity IDs, push tags and actions, store, label, device name) comes from one place
  (`pc.py`); tests pin the names of the PC without a name, which stay exactly the same.
- Every action has an optional field `pc` (the name of the PC). Without it, the action goes to the
  only PC, else to the PC without a name, else it says that a PC is needed; an unknown name says
  which PCs there are. With one PC nothing changes.
- Several PCs: Steam Engine can be added once per PC. The first PC has no name; adding another one
  asks for the name it got in its setup, then for its settings (filled in with the first PC's). Each
  PC has its own device ("Steam Engine <name>"), entities (`switch.steam_engine_<id>_pc`, ...),
  MQTT topics, agent entities, job lists and image cache; the dashboard card's WebSocket commands
  take `pc` like the actions. The PC's name shows in push titles only while there is more than
  one PC.
- One Steam account on several PCs: a new purchase is reported once, by the PC without a name (else
  the first one set up), with a button per PC that lacks the game ("Install on <PC>"); only that
  PC installs new purchases by itself. Every event has `pc` (the PC's name, empty for the PC
  without a name).
- Dashboard card: one card per PC, option `pc` (the card editor offers it once there is more
  than one PC). New WebSocket command `steam_engine/pcs`.
- A PC whose agent runs but that is not set up yet shows as found under *Devices & services*
  (MQTT discovery of `agent/info`), the first PC as well as further ones.
- Per PC (prepared, for named PCs only): pushes carry the PC's name in the title, a tag and button
  actions of their own (a button acts only on its PC), hints under Repairs, the job lists in
  `.storage` and the label "PC busy" are kept apart. The PC without a name keeps all of them as they
  are.

### Changes (PC side)

- Preparation for several PCs: the scripts take their MQTT topics and entity names from one place
  (`Get-SteamEngineNames` in `mqtt_publish.ps1`); for the PC without a name, the only one so far,
  they stay exactly the same. The uninstall clears only this PC's topics and entities.
- The agent sends on each connect who runs as this PC (`steam/agent/info`, retained, with the
  computer name), see PROTOCOL.md.
- A new setup asks for the PC's name (`PcName` in `settings.psd1`; Enter = none, the first PC) and
  checks with the broker that no other computer already runs under that name; it stops unless you
  confirm. Home Assistant does not support named PCs yet (coming with 0.7).
- A `settings.psd1` that is there but cannot be read (or a name without letters or digits) now stops
  the agent, the jobs and the library report with a line in their logs, instead of running as the
  PC without a name, which could take over the jobs of another computer.

## 0.6.0 – 2026-11-08

### Changes (integration)

- Start a game on a switched-off PC without the lock at logon (integration option *Start games
  without the lock*, settings page, section PC, off by default). When a game is started from Home
  Assistant and the PC has to be woken for it, the integration first leaves a retained note on
  `steam/launch_pending` (game and a validity of 10 minutes, see PROTOCOL.md); the lock script reads
  it after the automatic sign-in, leaves the lock out once and the game starts. The integration
  clears the note once the start command was sent, when the PC does not come, after 10 minutes at
  the latest and at each start of the integration (a clear that fails is tried again every minute
  while the note is valid). A start while the PC is on, a manual wake and
  other jobs never set it. Security trade-off: until you lock it, anyone at the PC can use it. Needs
  the PC side of 0.6.
- Events for automations of your own: `steam_engine_job_done`, `steam_engine_uninstalled`,
  `steam_engine_updates_found`, `steam_engine_purchased`, `steam_engine_game_started` and
  `steam_engine_game_ended`, with the games as `{appid, name}` (see README, Events). They are fired
  whether pushes are set up or not.
- *Sync now* in the card (was *Check for updates*) and the new action `steam_engine.refresh`: asks
  the PC for its game library first (when the agent is online), then checks for updates and new
  purchases; the card says how many of each it found.
- The services are registered once when Home Assistant starts, so they stay available while the
  integration reloads (after a settings change); a call while it is not loaded says so instead of
  "service not found".
- The hint *Agent not running* under Repairs comes exactly when the agent has been silent for 30
  minutes while the PC is reachable, and goes as soon as it reports (before: checked every 5 minutes).
- The Steam sign-in hint no longer reads the reason text of PC sides before 0.5 (only the reason
  code); update the PC side if it is older.
- Internal: one base class for all entities (unique ID, device, write on change), the keys of the
  entities as constants, the start button as its own class; tests also run against the oldest
  supported Home Assistant (2026.8.0).

### Changes (PC side)

- The lock at logon (`lock-at-logon.ps1`, task "Steam Engine Lock") looks for the note on
  `steam/launch_pending` before it locks, with a hard limit of about 3 s (it reads the retained
  message with the agent's settings and stored MQTT login). A valid note (game as digits, validity
  not over) leaves the lock out once, is written to `lock-at-logon.log` and is cleared. No note, an
  expired or malformed one, a timeout or any error: it locks as before. The PC does not know the
  option, so the desktop can stay open for up to about 3 s after each automatic logon.
- Shared library: `Get-MqttRetainedMessage` reads the retained message of one topic.

### Upgrading from 0.5.0

1. Update the integration and restart Home Assistant.
2. Update the PC with the 0.6.0 package (`Install.cmd`, or
   `powershell -ExecutionPolicy Bypass -File pc\setup\Install-SteamEngine.ps1 -Update`). Without it
   the option has no effect: the old lock script always locks.

## 0.5.0 – 2026-11-06

A dashboard card of its own: add **Steam Engine** to a dashboard and it shows the running game, the
job, updates, installed and owned games and the update history, and installs, updates, starts and
uninstalls the game you tap. Its default look is a game library with the games' Steam artwork and a
sheet per game; a second look with tiles is an option. It also controls the PC: switch on, shut
down, restart, lock, close the running games, shut down anyway, auto off, and a short status. Real
game images: the integration looks up the image URLs in the Steam store, so newer games no longer
show a grey box. Active hours: automatic updates and purchases can be limited to a time of day (off
by default). A sturdier PC side: SteamCMD is gone, every job ends for Home Assistant even after an
unexpected error, the agent no longer stops or reconnects in a loop because of a locked log or a
typo in `plugins.psd1`, and a paused download in Steam no longer keeps the PC on for good. And a
sturdier integration: no shutdown between two games of a job, no update sent twice, no queue held
up by a job the PC never finished, and a wake flag that is reset without the optional "PC
reachable" sensor.

### Upgrading from 0.4.0

1. Update the integration and restart Home Assistant. Then reload the browser page (close and open
   the Companion App, or reset its frontend cache in the app settings) to get the new dashboard
   card. The integration serves the card itself: no resource entry and no HACS frontend repository
   are needed. A dashboard built from the entities (e.g. the example in the README) keeps working
   as it is.
2. Update the PC with the 0.5.0 package (`Install.cmd`, or
   `powershell -ExecutionPolicy Bypass -File pc\setup\Install-SteamEngine.ps1 -Update`). Without it
   the agent of 0.4 keeps working, but it has no *Close games* button (the card leaves that button
   out) and none of the fixes of the PC side below.
   - SteamCMD is removed, also as an option: the Steam client is the only installer. The setup has
     no `-InstallMethod` and `-SteamCmdDir` any more, the uninstall no `-SteamCmd`, and
     `InstallMethod` and `SteamCmdDir` in `settings.psd1` are ignored (the lines may stay). A PC that
     still used `InstallMethod = 'steamcmd'` now installs with the Steam client, which has to sign in
     by itself when it starts (account remembered, not in offline mode); otherwise jobs fail with
     "the Steam client did not log on".
   - The update deletes `jobs\steam_login.txt` and the SteamCMD logs in `jobs\`. The SteamCMD folder
     stays: delete `C:\SteamCMD` (or the folder named in `SteamCmdDir`) by hand once you do not need
     it any more; that also removes the Steam login SteamCMD stored there.
   - The logs (`install.log`, `uninstall.log`, `report.log`, `steam-agent.log`, `lock-at-logon.log`)
     are written as UTF-8 now and move to `<name>.log.old` at 1 MB; older lines with non-ASCII
     characters may look different.
   - Of the old script versions only the newest `.bak_<time>` per script stays, and in
     `agent\task_backup` the newest three definitions per task; the update deletes the older ones.
   - Plugins: names in `plugins.psd1` may only contain letters, digits and `_`, and a busy entry needs
     `Processes`. The agent leaves out other entries and says why in its log; the setup shows it at
     its end. `mqtt_publish.ps1` has new shared functions (all with `Steam` or `Mqtt` in the name,
     plus `Get-AcfValue`, `Read-FileTail` and `Read-SharedTextFile`, see the README); a plugin must not
     define functions of the same names before it dot-sources it.
3. Changes in Home Assistant that your own automations may notice:
   - `steam_engine.uninstall`, `steam_engine.launch` and `steam_engine.set_auto_update` take exactly
     one app ID (a list or `440,550` is refused with an error; before, it ended as `invalid_appid`
     unseen). `steam_engine.launch` without a response fails with "A game is already running on the
     PC" while a game runs. `steam_engine.check_updates` and `steam_engine.check_owned` take no
     fields.
   - The PC switch says why it does nothing: switching it on without a wake entity is an error, and
     switching it off while Steam works or a plugin keeps the PC busy is an error that names the
     reason (the push still comes). Switching it on while the PC is on does nothing (before, it
     pressed the wake entity again).
   - The push about new updates no longer comes while a job runs (its progress replaced it at once):
     it waits for the end of the job and then lists the updates still open. Its tag stays
     `steam_engine_progress`.
   - `steam_engine.install` answers `reason: already_queued` for games the running job or the queue
     has already.
   - Removing the integration also deletes its lists (`.storage/steam_engine.lists`).
   - The picture of `sensor.steam_engine_current_game` is the image URL from the Steam store once
     the integration has looked it up (the old CDN path until then). Home Assistant now asks
     `store.steampowered.com` for the images of your games (no key, no account data).
4. Optional, under *Configure*: the new section **Active hours** is off, so automatic work runs at
   any time as before until you switch it on.
5. A card set up with a development version of 0.5 that still has the option `collapsed` keeps
   working: the option is deprecated and ignored; remove it when you edit the card. Without the
   option `style` a card shows the new default look, the library; add `style: tiles` for the tiles.

### Changes (integration)

- Game images from the Steam store: the old fixed image paths of the Steam CDN give many newer games
  (e.g. Battlefield 6) a grey placeholder, so the dashboard showed a grey box. The integration now
  asks the store's public API (`appdetails`, no key) for the real image URLs of the games it knows
  (installed, with an update, owned and not installed, running): one game every 2 seconds, starting
  a minute after Home Assistant started, a new game about half a minute after it appeared, waiting
  5 minutes (doubling up to 2 hours) when the store refuses. The answers are kept in
  `.storage/steam_engine.images` (removed with the integration) and asked again after 30 days, a game
  without images on the store after 7 days. The picture of `sensor.steam_engine_current_game` uses
  them (the old path while there is no answer). New WebSocket command `steam_engine/images`
  (`{"images": {"<appid>": {"header", "capsule"}}}`, only games with an answer), the subscription
  `steam_engine/subscribe_images` (the same map right away and again whenever answers were added or
  changed, open to users who are not administrators) and the event `steam_engine_images_updated`
  when answers were added or changed (for automations; Home Assistant lets only administrators
  subscribe to it). The dashboard card uses the subscription, so it shows new images for every user
  without polling; while Home Assistant starts it tries again after 5, 15 and 60 seconds, and at
  once when the integration's entities appear or the connection is back. No new entities.

- New settings section **Active hours** (off by default, 08:00 to 20:00 preset): automatic updates
  (with their second try), the automatic install of new purchases and switching the PC on for them
  start only inside this time of day. What comes up outside it waits in the queue without waking
  the PC and starts by itself when the active hours begin (an update found at 22:00 starts at 08:00),
  also after a restart of Home Assistant; games that need nothing any more by then are left out.
  Everything started by hand (card, buttons, *Install all*, `steam_engine.install`, `uninstall`,
  `launch`, `pc_wake`) runs at once, and the update and purchase checks keep running at any time. A
  job running when the active hours end is not stopped; automatic games queued behind it wait for
  the next start. The window may cross midnight; the same start and end means all day; it follows
  Home Assistant's time zone across daylight saving time changes. The update push counts waiting
  automatic updates with their start time ("1 runs automatically at 08:00"), the purchase push says
  when the install starts. `sensor.steam_engine_updates` has the new attributes `active_hours`
  (`{start, end}` as `HH:MM`, or null while off), `deferred` (app IDs waiting) and `deferred_until`
  (their start as local ISO time, or null). Games waiting for the active hours stay in the queue
  (`queue` of `sensor.steam_engine_download_progress`); the store keeps which of them automatic work
  added (lists `auto_added`, `auto_added_new` for new purchases). If the PC cannot be woken when
  the window opens, they stay in the queue; an automatic update of a game uninstalled meanwhile is
  dropped. The dashboard card marks waiting games as *waiting*, shows a line with their start
  ("Waiting for active hours – starts at 08:00") and the window under *Details*; its *Update*,
  *Install* and *Install all* start such a game at once. No new entities.

- New dashboard card **Steam Engine** (`custom:steam-engine-card`, see *Dashboard card* in the
  README): status (running game, job, queue, PC on or off), a PC section (PC on or off, agent online
  or offline; switch the PC on while it is off, shut it down, restart and lock it, the first only
  while it is off and the others only while the agent is online; shut down and restart ask first
  and warn about a running game, the restart also about a busy Steam; a shut down refused because
  Steam or a plugin keeps the PC busy shows the reason, and the push still comes), updates with
  *Install all*, installed games with auto-update switch, *Start* and *Uninstall*, owned games with
  *Install* and the switch for new purchases, and free space. Every game button calls the integration's action with the app ID of
  its row, so a list that changes in between can no longer hit the game next to it; uninstall and
  install ask first with the game's name, and the card says with the game's name when a job was
  started, queued, rejected (with the reason) or done. Options `title`, `sections`, `show_images`
  and `actions_when_pc_off` (show the buttons while the PC is off, a tap switches it on; on by
  default), all but `sections` also in the card editor. English and German. The
  integration serves the card itself and loads it into the frontend (no resource entry, no HACS
  frontend repository); `frontend`, `http` and `websocket_api` are new dependencies in
  `manifest.json`. The card finds
  its entities with `steam_engine/entities`, so renamed entities work. No new entities.
- The card's PC section also shows a short status list (Steam running, Steam busy, last input,
  network throughput, safe to shut down with the planned auto off time, a busy plugin), the switch
  *Auto off when idle*, a button to close the running games (only while the agent is online and a
  game runs; it asks first and names the game) and, set apart, *Shut down anyway*: it presses the
  agent's shut down button, so the PC shuts down even while Steam downloads, a job runs, a plugin
  needs it or a game runs; its confirmation lists which of these apply right now. New section
  *Update history* (`history`) with the last 10 entries of the agent's
  history, newest first. `steam_engine/entities` names the agent's new close games button
  (`close_games_button`); the card shows that button only once the PC side is on 0.5.0 (see
  *Changes (PC side)*).
- The card looks like Home Assistant's own tile cards instead of a column of fold-out sections:
  coloured tags for the state of each game (no icon per row), status chips (PC, download, updates,
  free space), the running game with its header image, the job as a tile with a progress bar, and
  the PC area with tinted buttons; both are always shown at the top. The PC's status tiles are
  behind *Details* (closed at first, remembered in the browser); while a job, a download of Steam
  or a plugin keeps the PC from shutting down, one line under the PC state says so. The lists (free
  space, updates, installed, history, owned) are tabs below, in the order of `sections`, which now
  starts with `free_space` so the card does not open on the long installed list; the tab you pick
  is remembered in the browser, the updates tab only shows while there are updates. Colours,
  radii and fonts come from the theme, so light, dark and own themes fit. The option `collapsed` is
  deprecated: it is still accepted and ignored. Inside, the card is split into a logic part and a
  render part, so another look can be added later without touching the logic.
- The card has a second look, `style: library`, which is the default (also in the card editor;
  `style: tiles` keeps the tiles look, an unknown value shows the library): the running game, or the download while no game runs, as a large
  header image with the progress, the PC as a slim bar with the same buttons, *Details* and the
  awake line, and the lists as segments in the same order (free space first, choice remembered).
  Installed, updates and owned games are a grid of Steam capsule images with small state badges;
  games with an update are framed, *Install all* and *Check for updates* stay. A tap on a game opens
  a sheet from the bottom with its picture, state, size and last played and all its actions (start,
  update, automatic updates, uninstall or install; uninstall and install still ask first). The
  images load lazily from Steam's CDN; with `show_images: false`, or when Steam has no image, the
  grid shows tinted tiles with the names. A progress tick no longer rebuilds parts of the card that
  did not change, so images are not loaded again.
- Settings: emptied text fields (Steam Web API key, Steam ID, the two links) are saved empty; before,
  the old value came back, so owned games could not be switched off again.
- Settings: the notify service may be entered with or without "notify." in front; a changed one
  that does not exist is refused instead of silently dropping every push.
- The list of owned games is no longer written to the recorder (large accounts went over its
  attribute limit); the sensor state, the number of games, still is.
- Steam busy stays on between two games of a job (the result of one game, then app info, space
  check and the library report before the next state), so `steam_engine.pc_shutdown_when_idle`
  (e.g. after a backup) and the PC switch no longer shut the PC down in the middle of a job. It is
  also on while a job is being handed to the agent. One definition of a running job is used by the
  busy sensor, the queue and the pushes.
- The wake flag is reset when the PC is off for two minutes, also without the optional "PC
  reachable" sensor (then the agent's reports tell). Before, the flag stayed on after the first
  automatic wake, so every later manual start was shut down by auto off without asking. A wake
  within those two minutes keeps it, and a wake right after a shutdown wakes the PC once it is off.
- An automatic update is no longer sent again while its own job runs (it was queued and then
  validated a second time); `steam_engine.install`, "Install all" and new purchases leave out games
  a job or the queue has. The decision about automatic updates moved from the pushes to the jobs,
  and the limit of two tries per public state of a game survives a restart; a game that used them
  up is listed in the update push again, and the log says so once.
- A job that the PC never finished (switched off, crashed) no longer holds up later installs:
  while the PC is off or the agent offline, new games are sent instead of queued. `aborted` moves the
  queue on, and its push names the open games instead of app IDs.
- The end state read again after a restart of Home Assistant or an MQTT reconnect is compared with
  the job by its result lists: games it names leave the job list, the queue moves on, and the rest
  is sent again once the agent is online (the PC leaves out games of a job that still runs). Before,
  an old `done` could drop the queue or keep finished games that the next install validated again.
  A job is accepted only when the PC reports a state of its games.
- A job that could not be handed over (agent unreachable) gets a push and is sent once the agent is
  online; a job interrupted by a reload of the integration goes out again too.
- An update check asked for while one runs follows right after it, so a game updated just now is
  no longer left as outdated (and updated again automatically).
- The stall push no longer claims that the reporting script sends nothing while it runs; it shows the
  phase and how long the PC stays on. After a restart of Home Assistant the 6 h limit of a stuck job
  continues from the PC's time of the last progress instead of starting over. The stall push goes
  away when the job goes on or ends.
- The result push names the reason of each failed game (from `reason_code` since 0.5, e.g. "the
  Steam client did not sign in"), and says "already running in the Steam client" instead of "Update
  done" when nothing was done. The progress push keeps install or update as known at the start.
- The Repairs hint "Steam client not signed in" uses `reason_code`; the old text match stays for a
  PC side of 0.4. The uninstall result knows `unexpected_error`.
- The silent agent push no longer comes while Home Assistant's MQTT connection is down.
- Jobs started without waiting (services without a response, buttons, pushes, the queue, checks)
  belong to the integration's entry: a reload stops them instead of leaving them running next to the
  new instance, and their errors and the stop are logged.
- A renamed agent entity or entity of the integration reloads the integration, so auto off, the
  queue and the pushes follow the new entity ID.
- The owned games are compared also when no game is installed yet (the list of games to install was
  empty for a new user), only when the set of installed games changes, and without a warning every
  hour when no Steam Web API key is set. A game without a name gets the translated "Game <id>".
- The update check runs when its interval has passed since the last check (before, at hours divisible
  by the interval, so 5 h gave a gap of 4 h at midnight), and "query" no longer shows `stale` between
  two checks of a long interval.
- The safe-to-shut-down sensor shows no `off_at` while something other than the idle time keeps the
  PC on, the idle prompt is not sent again after a restart or options change, and the network limit
  also works when the network sensor shows another unit than B/s.
- Disabling the busy sensors or the PC switch no longer stops auto off or the shutdown lock: the
  logic reads them directly instead of through their states. Newly labelled "PC busy" entities count
  at once (no 30 s poll).
- The games of a job keep the order in which they were asked for (before, sorted by app ID).
- "Current game" no longer shows a start time from before a restart of Home Assistant when that game
  is started again later (the time is kept only while the game still runs).
- The account check in the settings asks Steam once more after an empty answer before it says the
  profile is private (Steam sends that now and then for a public profile too). The check in the
  settings and the owned games use the same request now.
- The settings page no longer says "You can change them later under Configure" while you are there.
- New WebSocket command `steam_engine/entities` for dashboard cards: the current entity IDs of the
  integration's entities (by the key of their unique ID) and of the agent's (including its free
  space sensor and its restart and lock buttons as `library_free`, `restart_button` and
  `lock_button`), so a card keeps working after entities were renamed.
- The workflow *Release package* runs all checks of *Validate* first and packs only if they pass;
  *Validate* also compares `strings.json` with `translations/en.json` and the keys and placeholders of
  `translations/de.json`, and checks the dashboard card with Node (`node --check` and the tests in
  `tests/js`).

### Changes (PC side)

- SteamCMD removed: no install method, no SteamCMD download or login in the setup, no
  `steam_login.txt`. Install folder, name and size of a game still come from api.steamcmd.net, a
  public web API.
- Every job ends for Home Assistant: an unexpected error now ends it with `done_with_errors`
  (`reason_code` `job_failed`, the games not handled yet in `failed`). Before, Home Assistant could
  stay at "running" until its restart and queued every later install. If MQTT is down at the end,
  the end state is kept and sent later instead of "aborted".
- One Steam job at a time, safely: install and uninstall share a lock (the PID check before could be
  fooled by a PID used again after a power cut, and dropped the job without a message). An install
  command for games the running job has, or a job that ended since the command came, is ignored, so
  a command Home Assistant sends again while an uninstall runs installs the games once. Other games
  wait for a running install job, and up to 10 minutes for anything else (then `done_with_errors`,
  `job_running`). An install job of 0.4 still running during the update counts as running.
- The library report runs once at the end of a job that installed or updated a game (before: after
  every game), with a time limit of 5 minutes.
- Updates of installed games also run when api.steamcmd.net does not answer (without the space
  check); only a first install needs it. The cheap local checks now come before that web call.
- A paused or queued update in Steam no longer counts as busy: a job starts it instead of skipping
  it, it can be uninstalled, and it no longer keeps the PC from shutting down for good (the agent
  counts it only while Steam wrote to its download folder within 15 minutes).
- Uninstalling a game never leaves the Steam client closed, also when it exits late. The library
  report after an uninstall runs once (started by the agent) instead of twice.
- A `settings.psd1` that cannot be read is logged, and first installs are refused (`reason_code`
  `settings_unreadable`) instead of going to the main Steam folder unnoticed. An `MqttPort` that is no
  number now means 1883 and a log line instead of a stop of every script.
- A log that cannot be written (locked by a reader such as `tail -f`, disk full) no longer ends the
  agent or a job; all logs rotate at 1 MB.
- Job states carry a `reason_code` on `error` and `skipped` (codes in PROTOCOL.md; the English
  `reason` stays). `error` is always about one game. `updated` is UTC with offset now.
- Agent: an error while collecting the state is logged and no longer drops the MQTT connection, a
  command that fails (e.g. `launch` without a handler for `steam://`) is logged, and only a deliberate
  exit ends the agent. Connection errors name their cause, a refused login is tried less and less
  often (up to every 5 minutes), a repeated error is logged once, and errors at its start land in
  `steam-agent.log`. A subscription the broker refuses is logged.
- Agent: the last input is written independent of the PC's language settings. With e.g. Finnish
  settings it was no valid time, so auto off and the idle prompt never acted. The same for the
  history times.
- Agent: a busy entry without `Processes` no longer sends the agent into an endless reconnect loop,
  invalid plugin names are left out with a warning, a plugin command whose script is missing is
  refused with a log line, and the entities of plugins removed from `plugins.psd1` disappear from
  Home Assistant.
- Agent: its time limits run in UTC, so the change to or from summer time no longer causes a
  reconnect or an hour too much of "busy".
- Agent: new command `close_games` and button *Close games* (`button.steam_pc_close_games`,
  unique ID `steam_agent_close_games`). It closes every game Steam runs right now (also several at
  once): first it asks them to close, after 10 s it stops the ones still running. The Steam client
  and tools in `steamapps\common` that Steam did not start are left alone. The state follows about
  3 s after the end. An agent of 0.4 ignores the command and has no button, so the card's *Close
  the running games* appears only after the PC update.
- Agent: less work every 20 seconds (manifests read only when they changed, the default route looked
  up every 5 minutes, the Steam registry key read once). A network rate that cannot be measured is
  logged once, and `network_adapter` is empty meanwhile.
- Library report: reads only the end of the history and the job logs, counts games removed by an
  uninstall from Home Assistant as `ha` in the history, sorts by UTC, and logs why it stopped.
- Setup: `-MqttHost` and `-InstallLibrary` change an existing `settings.psd1`, also with `-Update`;
  the library must be one of the Steam client's libraries. `-New` offers the old values and keeps
  the port. The hints name `Install.cmd -Update -...` (without `-Update` the whole setup runs again).
- Uninstall: stops while a game is being installed or uninstalled, stops the agent before it clears
  the retained topics (before, the agent's last will put "offline" back), also clears plugin
  entities, and a broken `plugins.psd1` no longer stops it.
- Autologon: with a Microsoft account, "only allow Windows Hello sign-in" is turned off only after
  the password check, and on again if autologon cannot be set up.
- The workflow *Validate* also checks the PC side: every script parses, `pc/` is ASCII only, the
  `.cmd` files have CRLF.

## 0.4.0 – 2026-10-30

Easier to start with: the integration's entities have a device of their own, games can be
installed, uninstalled and started from the device page without scripts, the settings check the
Steam account, Settings → Repairs says what is wrong, and the PC setup sets up Windows autologon
itself. Needs Home Assistant 2026.8 or newer.

### Upgrading from 0.3.0

1. Before the update, if needed:
   - Entity names. Up to Home Assistant 2026.10, an entity with a name of your own keeps it when it
     gets the device. To keep the old name of any other entity, set it under the entity's settings
     first. From Home Assistant 2026.11 on, the device name also comes first in names of your own
     (e.g. "Steam Engine My PC"); Home Assistant keeps the old names only for entities that already
     belong to a device when it updates to 2026.11. So update Steam Engine first and Home Assistant
     afterwards.
   - Matterbridge. matterbridge-hass skips entities of a service device like "Steam Engine". If you
     share the PC switch with Google Home, Alexa or Apple Home through it, add the switch to
     `splitEntities` in the plugin's settings. It then keeps its name and serial number.
2. Update the integration and restart Home Assistant.
3. Update the PC with the 0.4.0 package (`Install.cmd`, or
   `powershell -ExecutionPolicy Bypass -File pc\setup\Install-SteamEngine.ps1 -Update`). The agent
   learned to start games; an agent of 0.3 ignores that command, everything else works as before.
   To let the setup set up autologon, add `-Autologon on`.

### Changes

- The entities of the integration belong to a device "Steam Engine" now, shown as connected through
  the agent's device "Steam PC". Entity IDs stay the same. The device name now comes first in an
  entity's name (e.g. "Steam Engine Current game"), so three names lost their "Steam": "Updates",
  "Last answer", "Query".
- Install and uninstall games without your own scripts: pick a game in "Game to install" or
  "Installed game" and press "Install game" or "Uninstall game"; "Auto-update picked game" switches
  automatic updates of the installed game picked (five new entities on the device "Steam Engine").
  A pick lasts 10 minutes, so a forgotten one is not acted on later. Picking a game
  to install needs the Steam Web API key and SteamID64. The README has a dashboard example with
  built-in cards only.
- Start a game from Home Assistant: the action `steam_engine.launch` and the button "Launch game"
  (for the game picked in "Installed game") wake the PC if needed and start the game through the
  agent (`launch:<appid>`, `steam://rungameid`); Steam starts first if it does not run. Not while a
  game runs. Handy with Steam Remote Play or Steam Link on another screen.
- The PC setup sets up Windows autologon itself (`Install.cmd -Autologon on|off`; a new setup asks
  while autologon is off), so Sysinternals Autologon is not needed any more. Like that tool it checks
  the password with a real logon and stores it encrypted as the LSA secret `DefaultPassword`, never
  in plain text; only this part asks for administrator rights. Microsoft accounts work too (e-mail
  address and account password), and the setup offers to turn off "only allow Windows Hello
  sign-in". `off` also deletes the stored password. `pc\setup\Set-Autologon.ps1 -State on -DryRun`
  only checks the password. Not yet tried with a Microsoft account on a real PC.
- Free-to-play games you have played once now count as owned, so they show up among the games that
  are not installed and can be installed from Home Assistant. The first check after the update takes
  them in quietly (no "new purchase" push). Free games never played still need "Play" in Steam once.
- Fixed: the push "Steam Engine is not reporting" came right after waking the PC when it had been
  off for more than about 10 minutes. The 10 minutes now count from the PC switching on.
- Firmware and build guide for a Wake-on-LAN box (`hardware/wol-box/`): a WT32-ETH01 with ESPHome
  that switches on a PC on Wi-Fi through a cable into its LAN port.
- Each release also has `steam_engine-<version>.zip` with the integration, for installing it without
  HACS.
- The settings check the Steam Web API key and the Steam ID with Steam before saving them (only when
  they changed) and say what is wrong. The Steam ID field also takes the profile address or its
  custom name and saves the SteamID64.
- Hints under Settings → Repairs for problems you have to fix: the PC side has not reported yet, Steam
  rejects the key, the profile shows no games, the Steam client on the PC is not signed in, the agent
  does not run although the PC is reachable. Each goes away by itself once fixed.
- After the agent's first start the integration reloads by itself to pick up its entities (no more
  reloading by hand).
- Fixed: the help text under "Push to" on the settings page showed "Translation error" instead of
  the text (an example in angle brackets).

## 0.3.0 – 2026-10-28

The Steam client installs the games now instead of SteamCMD, the update check also finds updates of
single depots, and the PC side got smaller and safer: one scheduled task, the MQTT password
encrypted, and optionally the screen locked after an autologon. New agent entities get English
entity IDs, and the leftovers of the unreleased 0.1 are gone.

### Upgrading from 0.2.0

1. Update the integration and restart Home Assistant. Until the PC runs 0.3 (step 2) and has sent its
   first library report, the update check compares build IDs only, as before. If entities of your
   plugins carry the German label "PC beschäftigt" (label ID `pc_beschaftigt`), give them a new label
   "PC busy" first (renaming the old label keeps its ID): 0.3 reads only `pc_busy`, so a running
   plugin would no longer keep the PC on.
2. Then update the PC with the scripts of this version:
   `powershell -ExecutionPolicy Bypass -File pc\setup\Install-SteamEngine.ps1 -Update`. This
   - switches to the Steam client as installer (a `settings.psd1` of 0.2 has no `InstallMethod`, and
     `client` is the default). The client then installs the games itself, so it has to sign in by
     itself when it starts (account remembered, not in offline mode); otherwise jobs fail with "the
     Steam client did not log on". To keep SteamCMD, run
     `Install-SteamEngine.ps1 -Update -InstallMethod steamcmd` instead; the SteamCMD folder and
     `jobs\steam_login.txt` of 0.2 are used as they are. With the client they are no longer used;
     keep them as long as you may go back to 0.2.0.
   - encrypts the MQTT password in `mqtt_credentials.txt`. A plugin that reads the `password=` line
     itself finds no password any more; it has to dot-source `mqtt_publish.ps1` and use
     `Get-MqttCredentials`.
   - removes the scheduled task "Steam Engine Library" (the agent starts the library report now),
   - restarts the agent.

   If the setup stops with an error, fix the cause and run the same command again; it only does what
   is still missing. Until then the old agent keeps running.
3. Optional: `-Update -LockAtLogon on` locks the screen after an autologon (see below).

Going back to 0.2.0, in this order:

1. With 0.3 still installed: if you turned on the lock, run `Install-SteamEngine.ps1 -Update
   -LockAtLogon off` (0.2 does not know that task). If `jobs\pending_manifest_cleanup.txt` exists,
   close Steam and delete the `appmanifest_<appid>.acf` files listed in it (0.2 would take them for a
   running download and never shut the PC down).
2. Replace the `password_dpapi=` line in `mqtt_credentials.txt` by `password=<password>` (0.2 cannot
   read the encrypted one).
3. If the SteamCMD folder and `jobs\steam_login.txt` are still there: register the task again from
   the newest `agent\task_backup\Steam_Engine_Library_*.xml`
   (`Register-ScheduledTask -TaskName 'Steam Engine Library' -Xml (Get-Content <file> -Raw)`), then
   run the setup of 0.2.0 with `-Update` (without the task it stops at its last step). Otherwise run
   the setup of 0.2.0 without `-Update`: it downloads SteamCMD, asks for the Steam login (Steam
   Guard) and registers both tasks. If the agent was restarted before step 2, start it again with
   `Start-ScheduledTask 'Steam Engine Agent'`.
4. Install the integration 0.2.0 and restart Home Assistant. It drops the list of games waiting for a
   running game to close; start those again by hand. If the integration stays at 0.3, clear the
   retained depot list once the PC runs 0.2 (`mqtt.publish` with `topic: steam/depots`, empty
   payload, `retain: true`), otherwise games the 0.2 PC updated keep showing as outdated.

### Current game

- New `sensor.steam_engine_current_game`: the name of the Steam game running on the PC (from the
  library, "Game <appid>" if it has none), unknown when no game runs. Attributes `appid` and
  `started` (kept over a restart of Home Assistant while the same game runs); the entity picture is
  the game's header image from the Steam CDN, loaded by the browser. Use it in cards, or trigger on
  it to start a scene per game. Only games started through Steam are seen (the agent reads the
  running app ID from Steam); the PC side needs no update for it.

### Installing and updating with the Steam client

- Games are installed and updated by the Steam client instead of SteamCMD. A first install writes a
  minimal appmanifest and restarts the client, an update runs `steam://validate/<appid>` (this also
  pulls in an update Steam had put off). Owned DLC is installed too, no Steam login is stored, and the
  client is no longer logged off. Progress comes from the Steam content log and the bytes `steam.exe`
  writes. Install folder, name and size of each game come from api.steamcmd.net, which the PC now
  asks itself (SteamCMD's `app_info_print` before); if it does not answer, the game fails with
  "install folder unknown", also for an update.
- New setting `InstallMethod` in `settings.psd1` (`client` by default). SteamCMD is used only with
  `InstallMethod = 'steamcmd'`, never as an automatic fallback. The setup downloads SteamCMD only
  for that method; `Install-SteamEngine.ps1 -InstallMethod steamcmd` also writes the setting into an
  existing `settings.psd1` (its hint to run the setup again without `-Update` comes only when SteamCMD
  or its login are missing), and the setup uses the SteamCMD folder named there. A setup with `-New`
  keeps the method and SteamCMD folder chosen before unless they are given again.
- An update stays in the library the game is in; only first installs go to the library for new games,
  which has to be a library Steam knows.
- A first install is not started while any game runs (the client cannot restart then), and an update
  of the game being played is not started (an automatic one is not even sent). The job result lists
  such games under `game_running` and the job ends as `done_with_errors`; the push says so, and the
  integration starts them by itself once no game runs and the agent is online (also after the PC or
  Home Assistant was restarted in between). Sending the game again or uninstalling it with Steam
  Engine in the meantime takes it off that list; an install or uninstall in the Steam client itself
  does not.
- A job starts the Steam client if it is not running. Steam errors that Steam retries by itself (a
  short connection loss) end a job only if Steam does not get past them within 10 minutes; a started
  download is never thrown away. A game fails when Steam makes no progress for 60 minutes (less than
  32 MB written or read), when the Steam client is closed for 2 minutes, or when a client the job
  started does not log on within 3 minutes. A game that Steam does not start within 5 minutes (not
  owned, Steam offline) fails, and its manifest is removed, or by the next job if that is not possible
  right then (kept in `jobs\pending_manifest_cleanup.txt`; that job closes and restarts the Steam
  client to remove it, not while a game runs); until then the agent does not count it as a download,
  so it does not block the shutdown. A client the job shut down is always started again.

### Update check

- The update check also finds updates that change a single depot but keep the build ID (Steam can
  keep such an update waiting for days, and the check used to report none). The PC sends the
  installed depots with their manifest IDs on the new retained topic `steam/depots` (cleared by
  `Uninstall-SteamEngine.ps1`), and the integration compares them with the public manifests from
  api.steamcmd.net.
- Automatic updates are sent at most twice per public state of a game (counted since Home Assistant
  or the integration was last started), so a game that the check keeps seeing as outdated after
  Steam reported it fine (e.g. a beta branch) is not updated again and again.

### Libraries, drives and paths

- A Steam library on a drive that is not there (USB disk unplugged) no longer breaks the agent's
  state report, the library report, an uninstall or a job. Its games stay in the library with their
  last known data (from `library\library_cache.json`, written by every report; after the update from
  0.2 only once a report of 0.3 has seen the drive) and `unavailable: true` (not reported as removed;
  left out of update checks and deletion suggestions). An install of such a game fails with the
  reason "the drive of the library <path> is not available" instead of installing it a second time
  elsewhere, an uninstall with the new reason code `drive_unavailable`; the agent still notices
  uninstalls in the other libraries, and the setup marks the drive as not available. A library folder
  that was deleted while its drive is there counts as empty.
- The agent, the library report and the install and uninstall jobs read the libraries through one
  function (`Get-SteamLibraryInfo` in `mqtt_publish.ps1`): `libraryfolders.vdf` read shared and as
  UTF-8, tried again while Steam writes it (and an error instead of a list without the other
  libraries; an uninstall then fails with the new reason code `library_unreadable`), no duplicate
  main folder (the library report listed games in the main Steam folder twice when the registry and
  the vdf differ in case), and `-LiteralPath`, so `[ ]` is no wildcard (with `[ ]` in the library path
  an uninstall reported "not installed"; with `[ ]` in the game folder name it removed only the
  manifest and left the game folder behind). The uninstall reads the manifest as UTF-8 (a game folder
  with non-ASCII characters was not found).

### PC side: security and fewer parts

- The MQTT password on the PC is stored encrypted with Windows DPAPI (`password_dpapi=` in
  `mqtt_credentials.txt`), readable only for the Windows user who ran the setup, on that PC. The
  setup encrypts a password still in plain text on every run, also with `-Update`; a hand-written
  `password=` line keeps working until then. New switch `-MqttLogin` enters the MQTT login again.
  The logs say why a login cannot be used (file missing, password not readable for this user), and
  the setup and the uninstall script no longer try to log in to the broker then. A hand-written file
  in ANSI is read as ANSI (a non-ASCII password is not garbled before it is encrypted). Plugins that
  read the login with `Get-MqttCredentials` need no change.
- One scheduled task less: the agent starts the library report itself, a minute after its start and
  every 30 minutes (a report that runs longer than 5 minutes is stopped), besides the existing starts
  after an uninstall and on the command `library`. The setup removes the task "Steam Engine Library"
  (its definition is saved in `agent\task_backup`), the uninstall script still removes it if present.
- New option `Install-SteamEngine.ps1 -LockAtLogon on`: the task "Steam Engine Lock" locks the screen
  right after every logon of this Windows user at the PC itself while Windows autologon is set up
  (a sign-in by hand too; nothing in a remote desktop session or without autologon), so a PC woken by
  Home Assistant does not stand open; Steam and the agent keep running. `-LockAtLogon off` removes
  it, the uninstall script too. A setup without `-Update` also warns, while autologon is off, when
  "only allow Windows Hello sign-in" would keep autologon from working.
- Setup: works with only the main Steam folder as library (the list became a single string, and the
  choice "1" picked its first letter), checks the library number, writes `settings.psd1` as UTF-8
  with all quote characters doubled and reads it back, and copies the shared `mqtt_publish.ps1`
  first.
- Ready-made package for the PC: each release has a `SteamEngine-PC-<version>.zip` with
  `Install.cmd` (set up or update by double-click; the window stays open at the end) and
  `Uninstall.cmd` (shows what it would remove, then asks). Built by a GitHub Action that also checks
  the tag against the version in `manifest.json`.
- Setup: a new MQTT login is tried with the broker before it is saved (three tries; a wrong password
  asks for the login again, an unreachable broker for its address if that was asked in the same run,
  otherwise whether to save it unchecked); a kept login is tried on every run and only warns. A setup
  without `-Update` asks whether to lock the screen after an automatic logon (unless the task exists
  or `-LockAtLogon` is given). At the end it checks that the agent runs and says what is left to do in
  Home Assistant (add the integration on a first setup, otherwise the same version).
- Setup, library for new games: asked right below the list of libraries (numbered "1 = <path>"),
  three tries for a valid number; with only one library there is no question. The paths are shown
  and saved as the file system spells them (Steam keeps its own folder in lower case).

### Entity IDs, names and texts

- The agent and `install.ps1` announce their entities with `default_entity_id` instead of the
  deprecated MQTT `object_id` (Home Assistant 2025.10 or newer; this integration needs 2026.3
  anyway). Entities new to Home Assistant get English entity IDs such as `sensor.steam_pc_library`,
  `binary_sensor.steam_pc_steam_downloading` and `button.steam_pc_shutdown` (all of them in the
  README); entities that already exist keep their entity IDs. The discovery unique IDs and topics
  stay as they are and are documented as frozen. Until the agent has run once, the integration
  looks for its entities under these new entity IDs too.
- The PC scripts connect with new MQTT client IDs: `<pc>-steam-job`, `<pc>-steam-uninstall`,
  `<pc>-steam-library` (`-depots`, `-history`) and `<pc>-steam-job-check`. A broker that only lets
  in known client IDs needs them.
- German: "PC" instead of "Büro-PC" and other mixed wording in the pushes, umlauts fixed, and the
  push "PC bleibt an" points to the shut down button of the PC. The German push channel of the PC is
  now called "PC", so Android creates a new channel; set its sound and importance again. The German
  entity names follow the English ones (e.g. "Steam beschäftigt", "Sicher zum Abschalten", "Nicht
  installierte Spiele"); entity IDs do not change, dashboard cards without a name of their own show
  the new names.
- English: the settings section "Office PC" is now "PC".
- An outdated game without a name is listed as "Game <appid>" in the language of Home Assistant
  (it was always the German "Spiel <appid>").
- The service examples use app ID 440. PROTOCOL.md lists only the current names, with a table of the
  discovery unique IDs and default entity IDs.

### Removed

- The one-time takeover of the YAML setup of the unreleased 0.1 (its input_boolean and input_text
  helpers for the switches and job lists, and fixed entities for "PC reachable" and waking the PC).
  Updating from that setup is no longer supported, updating from 0.2.0 is not affected.
  `input_boolean` is no longer an after-dependency.
- The German label ID `pc_beschaftigt`: only the label "PC busy" (label ID `pc_busy`) keeps the PC
  from shutting down (see *Upgrading from 0.2.0*).
- Restoring the attributes `besitz` and `letzter_fortschritt` of versions before 0.2 after a restart.
- `Install-SteamEngine.ps1` no longer moves an installation of 0.1 to the current layout and no
  longer clears its MQTT topics; `Uninstall-SteamEngine.ps1` no longer removes its folders, tasks and
  topics. `report.ps1` no longer reads history lines with the German keys of 0.1 and no longer
  renames its history files.
- The German switch aliases: use `-Update` and `-New` (`Install-SteamEngine.ps1`) and `-Yes`
  (`Uninstall-SteamEngine.ps1`) instead of `-Aktualisieren`, `-Neu` and `-Ja`.

### Fixes

- Two library reports at once (the one `install.ps1`/`uninstall.ps1` runs after a game and the one
  the agent starts for Home Assistant in the same second) added history entries twice and shared
  their MQTT client IDs. `report.ps1` now runs one at a time; a second one waits up to 2 minutes for
  the first and is dropped after that.
- A job that finished within a second (skipped at once) was not seen as accepted, so the
  integration sent it twice more, by then as an empty `install:` command. New games are also queued
  while a job is between two games.
- The push "Steam Engine is not reporting" names the scheduled task "Steam Engine Agent" (it still
  said "SteamAgent", the name of 0.1).
- Errors of the Steam Web API are logged without the request URL, so the API key and the SteamID no
  longer end up in `home-assistant.log`.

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

0.1 was an unreleased predecessor.
