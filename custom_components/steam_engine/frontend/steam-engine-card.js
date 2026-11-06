// Steam Engine dashboard card: <steam-engine-card> and its editor <steam-engine-card-editor>.
//
// One ES module without a build step and without external libraries. The integration serves it
// itself. Every action carries the app ID of the row that was shown and calls the integration's
// action (service) directly with return_response, so a list that changes in between cannot hit the
// neighbouring game. Entity IDs come from the WebSocket command steam_engine/entities (they can be
// renamed), never from fixed names. The PC section uses the integration's PC switch and auto off
// switch and the agent's shut down, restart, lock and close games buttons; those services answer
// nothing, so they are called without return_response.
//
// The file has two layers:
// - The logic layer (texts, formatting, configuration, the model built from the states, which
//   buttons show, confirmations, answers, job tracking, tabs) is made of pure functions, exported
//   for the tests in tests/js (node --test), and the controller part of the custom element (hass,
//   entity IDs, busy locks, dialogs, messages, service calls).
// - The render layer turns a view (the model plus the card's own state) into HTML. It never calls
//   Home Assistant; the controller finds its controls by their data-action / data-key attributes.
//   Today there is one style, "tiles" (see RENDERERS). A second style plugs in there without
//   touching the logic.
// The custom elements are only defined where a browser provides them, so the module can be
// imported in node.

export const CARD_TYPE = 'steam-engine-card';
export const EDITOR_TYPE = 'steam-engine-card-editor';
export const DOMAIN = 'steam_engine';
// Also the default order. Free space is the first tab: it is short, so opening the card does not
// start with the long list of installed games.
export const SECTIONS = ['status', 'pc', 'free_space', 'updates', 'installed', 'history', 'not_installed'];
// Status and PC are always shown at the top (when listed in sections), the lists below as tabs
export const TOP_SECTIONS = ['status', 'pc'];
export const LIST_SECTIONS = ['free_space', 'updates', 'installed', 'history', 'not_installed'];
export const HISTORY_LIMIT = 10; // entries of the update history the card shows
export const PICTURE_URL = 'https://cdn.cloudflare.steamstatic.com/steam/apps/{appid}/header.jpg';
const TAB_STORAGE_KEY = 'steam-engine-card.tab';
const DETAILS_STORAGE_KEY = 'steam-engine-card.pc-details'; // '1' while the PC details are open
const REFETCH_MS = 60 * 1000; // at most one steam_engine/entities request per minute
const UNINSTALL_WATCH_MS = 15 * 60 * 1000; // watch for the game to leave the library
const JOB_WATCH_MS = 12 * 60 * 60 * 1000; // watch for the end of an install or update job
const MESSAGE_MS = { success: 10000, info: 10000, error: 30000 };
const MAX_MESSAGES = 4;
const NOT_A_STATE = ['unknown', 'unavailable', ''];

// --- texts -----------------------------------------------------------------------------------
// Wording of the reasons as in texts.py (pushes). Keys ending in _one / _other are picked by a count.

export const TEXTS = {
  en: {
    card_name: 'Steam Engine',
    card_description: 'Steam games on your PC: running game, job, updates, installed and owned games.',
    section_status: 'Status',
    section_pc: 'PC',
    section_updates: 'Updates',
    section_installed: 'Installed',
    section_history: 'Update history',
    section_not_installed: 'Owned, not installed',
    section_free_space: 'Free space',
    pc_on: 'PC on',
    pc_off: 'PC off',
    state_on: 'on',
    state_off: 'off',
    agent_online: 'agent online',
    agent_offline: 'agent offline',
    pc_wake: 'Switch the PC on',
    pc_shutdown: 'Shut down the PC',
    pc_restart: 'Restart the PC',
    pc_lock: 'Lock the PC',
    action_shutdown: 'Shut down',
    action_restart: 'Restart',
    confirm_shutdown_title: 'Shut down the PC?',
    confirm_shutdown_text: 'While Steam downloads or runs a job, or a plugin needs the PC, it stays on and you get a push instead.',
    confirm_restart_title: 'Restart the PC?',
    confirm_restart_text: 'The PC restarts now.',
    warn_game: 'A game is running and will be closed.',
    warn_steam: 'Steam is downloading or running a job. The restart interrupts it; Steam resumes the download later.',
    msg_pc_wake: 'Waking the PC …',
    msg_pc_shutdown: 'The PC shuts down',
    msg_pc_restart: 'The PC restarts',
    msg_pc_lock: 'The PC is locked',
    pc_force_shutdown: 'Shut down anyway',
    force_shutdown_hint: 'does not wait for downloads, jobs, plugins or games',
    pc_close_games: 'Close the running games',
    action_force_shutdown: 'Shut down anyway',
    action_close_games: 'Close games',
    confirm_force_shutdown_title: 'Shut down the PC anyway?',
    confirm_force_shutdown_text: 'The PC shuts down at once, even while Steam downloads, a job runs, a plugin needs the PC or a game runs.',
    confirm_close_games_title: 'Close all running games?',
    confirm_close_games_title_named: 'Close {name}?',
    confirm_close_games_text: 'All games running on the PC are closed. Progress that was not saved is lost.',
    warn_force_job: 'A Steam Engine job is running and will be interrupted.',
    warn_force_download: 'Steam is downloading. The download is interrupted; Steam resumes it later.',
    warn_plugin: 'A plugin needs the PC.',
    warn_plugin_named: 'A plugin needs the PC: {names}.',
    msg_pc_force_shutdown: 'The PC shuts down',
    msg_pc_close_games: 'The running games are being closed',
    auto_off: 'Auto off when idle',
    fact_steam: 'Steam',
    fact_steam_busy: 'Steam busy',
    fact_last_input: 'Last input',
    fact_network: 'Network',
    fact_safe: 'Safe to shut down',
    fact_off_at: 'Auto off',
    fact_plugin: 'Busy by plugin',
    pc_details: 'Details',
    pc_details_label: 'Status details of the PC',
    hold: 'Keeps the PC awake: {reasons}',
    hold_plugin: 'a plugin',
    value_running: 'running',
    value_not_running: 'not running',
    value_job: 'job running',
    value_downloading: 'downloading',
    value_yes: 'yes',
    value_no: 'no',
    off_at_value: '{time} ({relative})',
    history_installed: 'installed',
    history_updated: 'updated',
    history_removed: 'uninstalled',
    history_by_ha: 'by Steam Engine',
    history_by_steam: 'by the Steam client',
    history_build: 'build {old} → {new}',
    history_unknown: 'No update history from the PC yet.',
    history_empty: 'No entries yet.',
    all_up_to_date: 'everything up to date',
    updates_count_one: '{count} update',
    updates_count_other: '{count} updates',
    now_playing: 'Now playing',
    playing_since: 'since {time}',
    job_install: 'Installing {name}',
    job_update: 'Updating {name}',
    job_starting: 'Steam job starting',
    job_waiting: 'Steam job waiting for the PC: {names}',
    job_position: 'game {position} of {count}',
    phase_download: 'downloading',
    phase_verify: 'verifying',
    phase_commit: 'committing',
    phase_prepare: 'preparing',
    queue: 'Queue: {names}',
    progress_label: 'Progress of {name}',
    agent_never: 'The PC has not reported its games yet. Is the Steam Engine agent running on the PC?',
    not_loaded: 'Steam Engine is not set up.',
    load_error: 'Steam Engine could not be read: {error}',
    loading: 'Loading …',
    auto_update: 'Automatic updates',
    auto_update_for: 'Automatic updates for {name}',
    badge_auto: 'auto',
    badge_queued: 'queued',
    badge_new: 'new',
    badge_playing: 'playing',
    action_update: 'Update',
    action_update_for: 'Update {name}',
    action_install_all: 'Install all',
    action_check: 'Check for updates',
    action_checking: 'Checking …',
    action_launch: 'Start',
    action_launch_for: 'Start {name}',
    action_uninstall: 'Uninstall',
    action_uninstall_for: 'Uninstall {name}',
    action_install: 'Install',
    action_install_for: 'Install {name}',
    action_dismiss: 'Dismiss',
    cancel: 'Cancel',
    auto_purchases: 'Install new purchases automatically',
    last_played: 'last played {date}',
    never_played: 'never played',
    drive_unavailable: 'drive not available',
    no_api_key: 'No owned games from Steam yet. To see them, enter the Steam Web API key and the Steam ID in the Steam Engine settings; the game details of the Steam profile must be public.',
    no_games: 'No games installed.',
    nothing_missing: 'All owned games are installed.',
    free_most: '{free} free',
    free_of: '{free} free of {total}',
    free_unknown: 'No data from the PC yet.',
    free_pc_off: 'The PC is off. Free space shows when it is on.',
    confirm_uninstall_title: 'Uninstall {name}?',
    confirm_uninstall_text: 'The game files ({size}) will be deleted from the PC.',
    confirm_uninstall_text_nosize: 'The game files will be deleted from the PC.',
    confirm_install_title: 'Install {name}?',
    confirm_install_text: 'The game will be downloaded to the PC. A first install can take many GB.',
    confirm_pc_off: 'The PC is switched on for it.',
    msg_waking: 'Switching the PC on for {name} …',
    msg_install_sent: 'Installation of {name} started',
    msg_update_sent: 'Update of {name} started',
    msg_uninstall_sent: 'Uninstalling {name} started',
    msg_launch_sent: '{name} is starting',
    msg_queued: '{name} is in the queue',
    msg_pending: '{name}: the PC has not taken the job yet. It starts once the agent reports.',
    msg_rejected: '{name}: not done, {reason}',
    msg_error: '{name}: {error}',
    msg_uninstalled: '{name} uninstalled',
    msg_installed: '{name} installed',
    msg_updated: '{name} updated',
    msg_failed: '{name}: the job failed (see the notification)',
    msg_no_space: '{name}: not enough space',
    msg_skipped: '{name}: already running in the Steam client',
    msg_game_running: '{name}: not started, a game is running. Starts by itself when the game is closed.',
    msg_aborted: '{name}: the Steam job was interrupted. It continues by itself once the PC is on.',
    msg_check_done: 'Update check done: {result}',
    msg_check_skipped: 'No update check right now (one is running, or the PC has not reported its games).',
    reason_invalid_appid: 'invalid app ID',
    reason_game_running: 'a game is running',
    reason_agent_offline: 'the Steam agent on the PC cannot be reached',
    reason_already_queued: 'already in the running job or the queue',
    reason_already_sent: 'sent a moment ago already',
    reason_publish_failed: 'the command could not be sent over MQTT',
    reason_unknown: 'no answer from the PC',
    game_fallback: 'Game {appid}',
    editor_title: 'Title (empty: none)',
    editor_show_images: 'Show game images',
    editor_actions_when_pc_off: 'Show actions while the PC is off (a tap switches it on)',
    tabs_label: 'Games',
    tab_updates: 'Updates',
    tab_installed: 'Installed',
    tab_history: 'History',
    tab_not_installed: 'Owned',
    tab_free_space: 'Space',
    btn_wake: 'Switch on',
    btn_shutdown: 'Shut down',
    btn_restart: 'Restart',
    btn_lock: 'Lock',
    btn_close_games: 'Close games',
    chip_downloading: 'Downloading {percent} %',
    chip_steam_downloading: 'Steam downloading',
    tag_downloading: 'downloading',
    tag_update: 'update',
    used_percent: '{percent} % used',
  },
  de: {
    card_name: 'Steam Engine',
    card_description: 'Steam-Spiele auf dem PC: laufendes Spiel, Auftrag, Updates, installierte und gekaufte Spiele.',
    section_status: 'Status',
    section_pc: 'PC',
    section_updates: 'Updates',
    section_installed: 'Installiert',
    section_history: 'Update-Verlauf',
    section_not_installed: 'Gekauft, nicht installiert',
    section_free_space: 'Freier Platz',
    pc_on: 'PC an',
    pc_off: 'PC aus',
    state_on: 'an',
    state_off: 'aus',
    agent_online: 'Agent online',
    agent_offline: 'Agent offline',
    pc_wake: 'PC einschalten',
    pc_shutdown: 'PC herunterfahren',
    pc_restart: 'PC neu starten',
    pc_lock: 'PC sperren',
    action_shutdown: 'Herunterfahren',
    action_restart: 'Neu starten',
    confirm_shutdown_title: 'PC herunterfahren?',
    confirm_shutdown_text: 'Solange Steam lädt oder einen Auftrag ausführt oder ein Plugin den PC braucht, bleibt er an, und es kommt stattdessen eine Push-Nachricht.',
    confirm_restart_title: 'PC neu starten?',
    confirm_restart_text: 'Der PC startet jetzt neu.',
    warn_game: 'Ein Spiel läuft und wird beendet.',
    warn_steam: 'Steam lädt gerade oder führt einen Auftrag aus. Der Neustart unterbricht das; Steam setzt den Download später fort.',
    msg_pc_wake: 'PC wird eingeschaltet …',
    msg_pc_shutdown: 'PC wird heruntergefahren',
    msg_pc_restart: 'PC startet neu',
    msg_pc_lock: 'PC wird gesperrt',
    pc_force_shutdown: 'Trotzdem herunterfahren',
    force_shutdown_hint: 'wartet nicht auf Downloads, Aufträge, Plugins oder Spiele',
    pc_close_games: 'Laufende Spiele beenden',
    action_force_shutdown: 'Trotzdem herunterfahren',
    action_close_games: 'Spiele beenden',
    confirm_force_shutdown_title: 'PC trotzdem herunterfahren?',
    confirm_force_shutdown_text: 'Der PC fährt sofort herunter, auch wenn Steam lädt, ein Auftrag läuft, ein Plugin den PC braucht oder ein Spiel läuft.',
    confirm_close_games_title: 'Alle laufenden Spiele beenden?',
    confirm_close_games_title_named: '{name} beenden?',
    confirm_close_games_text: 'Alle Spiele, die auf dem PC laufen, werden beendet. Nicht gespeicherter Fortschritt geht verloren.',
    warn_force_job: 'Ein Auftrag von Steam Engine läuft und wird abgebrochen.',
    warn_force_download: 'Steam lädt gerade. Der Download wird unterbrochen; Steam setzt ihn später fort.',
    warn_plugin: 'Ein Plugin braucht den PC.',
    warn_plugin_named: 'Ein Plugin braucht den PC: {names}.',
    msg_pc_force_shutdown: 'PC wird heruntergefahren',
    msg_pc_close_games: 'Laufende Spiele werden beendet',
    auto_off: 'Auto-Aus bei Leerlauf',
    fact_steam: 'Steam',
    fact_steam_busy: 'Steam beschäftigt',
    fact_last_input: 'Zuletzt aktiv',
    fact_network: 'Netzwerk',
    fact_safe: 'Sicher zum Abschalten',
    fact_off_at: 'Auto-Aus',
    fact_plugin: 'Durch Plugin belegt',
    pc_details: 'Details',
    pc_details_label: 'Statusdetails des PCs',
    hold: 'Hält den PC wach: {reasons}',
    hold_plugin: 'ein Plugin',
    value_running: 'läuft',
    value_not_running: 'läuft nicht',
    value_job: 'Auftrag läuft',
    value_downloading: 'lädt',
    value_yes: 'ja',
    value_no: 'nein',
    off_at_value: '{time} ({relative})',
    history_installed: 'neu installiert',
    history_updated: 'aktualisiert',
    history_removed: 'deinstalliert',
    history_by_ha: 'über Steam Engine',
    history_by_steam: 'vom Steam-Client',
    history_build: 'Build {old} → {new}',
    history_unknown: 'Noch kein Update-Verlauf vom PC.',
    history_empty: 'Noch keine Einträge.',
    all_up_to_date: 'alles aktuell',
    updates_count_one: '{count} Update',
    updates_count_other: '{count} Updates',
    now_playing: 'Läuft gerade',
    playing_since: 'seit {time}',
    job_install: '{name} wird installiert',
    job_update: '{name} wird aktualisiert',
    job_starting: 'Steam-Auftrag startet',
    job_waiting: 'Steam-Auftrag wartet auf den PC: {names}',
    job_position: 'Spiel {position} von {count}',
    phase_download: 'lädt',
    phase_verify: 'prüft',
    phase_commit: 'übernimmt',
    phase_prepare: 'bereitet vor',
    queue: 'Warteschlange: {names}',
    progress_label: 'Fortschritt von {name}',
    agent_never: 'Der PC hat seine Spiele noch nicht gemeldet. Läuft der Steam-Engine-Agent auf dem PC?',
    not_loaded: 'Steam Engine ist nicht eingerichtet.',
    load_error: 'Steam Engine konnte nicht gelesen werden: {error}',
    loading: 'Lädt …',
    auto_update: 'Automatische Updates',
    auto_update_for: 'Automatische Updates für {name}',
    badge_auto: 'auto',
    badge_queued: 'in Warteschlange',
    badge_new: 'neu',
    badge_playing: 'läuft',
    action_update: 'Update',
    action_update_for: '{name} aktualisieren',
    action_install_all: 'Alle installieren',
    action_check: 'Nach Updates suchen',
    action_checking: 'Sucht …',
    action_launch: 'Starten',
    action_launch_for: '{name} starten',
    action_uninstall: 'Deinstallieren',
    action_uninstall_for: '{name} deinstallieren',
    action_install: 'Installieren',
    action_install_for: '{name} installieren',
    action_dismiss: 'Schließen',
    cancel: 'Abbrechen',
    auto_purchases: 'Neukäufe automatisch laden',
    last_played: 'zuletzt {date}',
    never_played: 'nie gespielt',
    drive_unavailable: 'Laufwerk nicht verfügbar',
    no_api_key: 'Noch keine gekauften Spiele von Steam. Um sie zu sehen, in den Einstellungen von Steam Engine den Steam-Web-API-Schlüssel und die Steam-ID eintragen; die Spieldetails des Steam-Profils müssen öffentlich sein.',
    no_games: 'Keine Spiele installiert.',
    nothing_missing: 'Alle gekauften Spiele sind installiert.',
    free_most: '{free} frei',
    free_of: '{free} frei von {total}',
    free_unknown: 'Noch keine Daten vom PC.',
    free_pc_off: 'Der PC ist aus. Der freie Platz erscheint, sobald er an ist.',
    confirm_uninstall_title: '{name} deinstallieren?',
    confirm_uninstall_text: 'Die Spieldateien ({size}) werden vom PC gelöscht.',
    confirm_uninstall_text_nosize: 'Die Spieldateien werden vom PC gelöscht.',
    confirm_install_title: '{name} installieren?',
    confirm_install_text: 'Das Spiel wird auf den PC geladen. Eine Erstinstallation kann viele GB groß sein.',
    confirm_pc_off: 'Der PC wird dafür eingeschaltet.',
    msg_waking: 'PC wird für {name} eingeschaltet …',
    msg_install_sent: 'Installation von {name} gestartet',
    msg_update_sent: 'Update von {name} gestartet',
    msg_uninstall_sent: 'Deinstallation von {name} gestartet',
    msg_launch_sent: '{name} wird gestartet',
    msg_queued: '{name} in der Warteschlange',
    msg_pending: '{name}: Der PC hat den Auftrag noch nicht angenommen. Er startet, sobald sich der Agent meldet.',
    msg_rejected: '{name}: nicht ausgeführt, {reason}',
    msg_error: '{name}: {error}',
    msg_uninstalled: '{name} deinstalliert',
    msg_installed: '{name} installiert',
    msg_updated: '{name} aktualisiert',
    msg_failed: '{name}: Auftrag fehlgeschlagen (siehe Benachrichtigung)',
    msg_no_space: '{name}: zu wenig Speicher',
    msg_skipped: '{name}: läuft schon im Steam-Client',
    msg_game_running: '{name}: nicht gestartet, ein Spiel läuft. Startet von selbst, sobald das Spiel beendet ist.',
    msg_aborted: '{name}: Der Steam-Auftrag wurde unterbrochen. Er wird von selbst fortgesetzt, sobald der PC an ist.',
    msg_check_done: 'Update-Suche fertig: {result}',
    msg_check_skipped: 'Gerade keine Update-Suche (eine läuft schon, oder der PC hat seine Spiele noch nicht gemeldet).',
    reason_invalid_appid: 'ungültige App-ID',
    reason_game_running: 'es läuft gerade ein Spiel',
    reason_agent_offline: 'der Steam-Agent auf dem PC ist nicht erreichbar',
    reason_already_queued: 'schon im laufenden Auftrag oder in der Warteschlange',
    reason_already_sent: 'wurde gerade erst gesendet',
    reason_publish_failed: 'der Befehl konnte nicht über MQTT gesendet werden',
    reason_unknown: 'keine Antwort vom PC',
    game_fallback: 'Spiel {appid}',
    editor_title: 'Titel (leer: keiner)',
    editor_show_images: 'Spielbilder zeigen',
    editor_actions_when_pc_off: 'Aktionen auch bei ausgeschaltetem PC zeigen (Tippen schaltet ihn ein)',
    tabs_label: 'Spiele',
    tab_updates: 'Updates',
    tab_installed: 'Installiert',
    tab_history: 'Verlauf',
    tab_not_installed: 'Gekauft',
    tab_free_space: 'Speicher',
    btn_wake: 'Einschalten',
    btn_shutdown: 'Aus',
    btn_restart: 'Neustart',
    btn_lock: 'Sperren',
    btn_close_games: 'Spiele beenden',
    chip_downloading: 'Lädt {percent} %',
    chip_steam_downloading: 'Steam lädt',
    tag_downloading: 'lädt',
    tag_update: 'Update',
    used_percent: '{percent} % belegt',
  },
};

/** The locale of the user (hass.locale.language), canonical; 'en' when missing or invalid. */
export function localeOf(hass) {
  const tag = (hass && hass.locale && hass.locale.language) || (hass && hass.language) || 'en';
  try {
    return Intl.getCanonicalLocales(String(tag))[0] || 'en';
  } catch (e) {
    return 'en';
  }
}

/** The text table to use: German for every de-* locale, English otherwise. */
export function languageOf(hass) {
  return localeOf(hass).split('-')[0].toLowerCase() === 'de' ? 'de' : 'en';
}

export function t(lang, key, vars) {
  const table = TEXTS[lang] || TEXTS.en;
  let text = table[key];
  if (text === undefined) text = TEXTS.en[key];
  if (text === undefined) return key;
  if (!vars) return text;
  return text.replace(/\{(\w+)\}/g, (match, name) =>
    vars[name] === undefined || vars[name] === null ? match : String(vars[name]),
  );
}

/** Singular or plural form: key_one for exactly one, key_other otherwise. */
export function tn(lang, key, count, vars) {
  return t(lang, `${key}_${count === 1 ? 'one' : 'other'}`, { ...vars, count });
}

/** Text for a reason code of an action's answer; an unknown code is shown as it is. */
export function reasonText(lang, code) {
  const text = String(code || '');
  if (!text) return t(lang, 'reason_unknown');
  const key = `reason_${text}`;
  return key in TEXTS.en ? t(lang, key) : text;
}

// --- formatting ------------------------------------------------------------------------------

function numberFormat(locale, digits) {
  return new Intl.NumberFormat(locale, { maximumFractionDigits: digits });
}

/** A size in MB as the locale writes it: MB below 1 GB, otherwise GB with one decimal. '' when unknown. */
export function formatSize(mb, locale) {
  const value = Number(mb);
  if (!Number.isFinite(value) || value <= 0) return '';
  if (value < 1024) return `${numberFormat(locale, 0).format(value)} MB`;
  return `${numberFormat(locale, 1).format(value / 1024)} GB`;
}

/** A size in GB (free space of the libraries). */
export function formatGb(gb, locale) {
  const value = Number(gb);
  if (!Number.isFinite(value) || value < 0) return '';
  return `${numberFormat(locale, value >= 100 ? 0 : 1).format(value)} GB`;
}

/** YYYY-MM-DD (last_played of the library) as a date of the locale; '' when empty or invalid. */
export function formatDate(isoDate, locale) {
  const match = /^(\d{4})-(\d{2})-(\d{2})/.exec(String(isoDate || ''));
  if (!match) return '';
  const date = new Date(Number(match[1]), Number(match[2]) - 1, Number(match[3]));
  if (Number.isNaN(date.getTime())) return '';
  return new Intl.DateTimeFormat(locale, { dateStyle: 'medium' }).format(date);
}

/** A point in time: the time alone when it is today, otherwise date and time. */
export function formatSince(iso, locale, now = new Date()) {
  const date = new Date(String(iso || ''));
  if (!iso || Number.isNaN(date.getTime())) return '';
  const today = date.toDateString() === now.toDateString();
  const options = today ? { timeStyle: 'short' } : { dateStyle: 'short', timeStyle: 'short' };
  return new Intl.DateTimeFormat(locale, options).format(date);
}

/** A point in time relative to now ("5 minutes ago", "in 12 minutes", "now"); '' when invalid. */
export function formatRelative(iso, locale, now = new Date()) {
  const date = new Date(String(iso || ''));
  if (!iso || Number.isNaN(date.getTime())) return '';
  const seconds = (date.getTime() - now.getTime()) / 1000;
  const abs = Math.abs(seconds);
  const format = new Intl.RelativeTimeFormat(locale, { numeric: 'auto' });
  if (abs < 60) return format.format(0, 'second');
  if (abs < 3600) return format.format(Math.round(seconds / 60), 'minute');
  if (abs < 86400) return format.format(Math.round(seconds / 3600), 'hour');
  return format.format(Math.round(seconds / 86400), 'day');
}

const RATE_UNITS = ['B/s', 'kB/s', 'MB/s', 'GB/s'];

/** A data rate. In B/s (the agent's unit) it is scaled to kB/s, MB/s or GB/s; a unit the user chose
 * in Home Assistant is kept as it is. '' when the value is not a number. */
export function formatRate(value, unit, locale) {
  const n = Number(value);
  if (value === null || value === undefined || value === '' || !Number.isFinite(n)) return '';
  const given = String(unit || '');
  if (given && given !== 'B/s') return `${numberFormat(locale, Math.abs(n) >= 100 ? 0 : 1).format(n)} ${given}`;
  let scaled = n;
  let index = 0;
  while (Math.abs(scaled) >= 1000 && index < RATE_UNITS.length - 1) {
    scaled /= 1000;
    index += 1;
  }
  const digits = index === 0 || Math.abs(scaled) >= 100 ? 0 : 1;
  return `${numberFormat(locale, digits).format(scaled)} ${RATE_UNITS[index]}`;
}

export function pictureUrl(appid) {
  return PICTURE_URL.replace('{appid}', encodeURIComponent(String(appid)));
}

export function escapeHtml(value) {
  return String(value === undefined || value === null ? '' : value)
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&#39;');
}

// --- configuration ---------------------------------------------------------------------------

function sectionList(value, fallback, option) {
  if (value === undefined || value === null) return [...fallback];
  if (!Array.isArray(value) || value.some((s) => !SECTIONS.includes(s))) {
    throw new Error(`${option}: a list of ${SECTIONS.join(', ')}`);
  }
  return [...new Set(value)];
}

/** The card's configuration with defaults; throws on a wrong one (Home Assistant shows the error).
 * collapsed is deprecated since 0.5.0 (the lists are tabs now): it is still accepted, whatever it
 * holds, and ignored. A second style would add an option style here (e.g. 'tiles' | 'library'),
 * checked against the keys of RENDERERS; with only one style there is no option. */
export function normalizeConfig(config) {
  if (!config || typeof config !== 'object' || Array.isArray(config)) {
    throw new Error('Invalid configuration');
  }
  return {
    ...config,
    title: config.title === undefined || config.title === null ? '' : String(config.title),
    sections: sectionList(config.sections, SECTIONS, 'sections'),
    show_images: config.show_images !== false,
    actions_when_pc_off: config.actions_when_pc_off !== false,
  };
}

/** The sections shown at the top (status, PC), in the order of config.sections. */
export function topSections(config) {
  return config.sections.filter((s) => TOP_SECTIONS.includes(s));
}

/** The list sections shown as tabs, in the order of config.sections. Updates only while there are
 * any: its list and Install all have nothing to show otherwise, and Check for updates is then in
 * the status area (see checkInStatus). */
export function cardTabs(config, m) {
  const updates = !!m && Array.isArray(m.updates) && m.updates.length > 0;
  return config.sections.filter((s) => LIST_SECTIONS.includes(s) && (s !== 'updates' || updates));
}

/** The selected tab: the one remembered in this browser while it is shown, otherwise the first. */
export function selectedTab(tabs, stored) {
  return tabs.includes(stored) ? stored : (tabs[0] || '');
}

/** The tab a key moves to in the tab list (arrow keys wrap around, Home and End); '' for other keys. */
export function nextTab(tabs, current, key) {
  if (!tabs.length) return '';
  const index = Math.max(0, tabs.indexOf(current));
  switch (key) {
    case 'ArrowRight':
    case 'ArrowDown':
      return tabs[(index + 1) % tabs.length];
    case 'ArrowLeft':
    case 'ArrowUp':
      return tabs[(index - 1 + tabs.length) % tabs.length];
    case 'Home':
      return tabs[0];
    case 'End':
      return tabs[tabs.length - 1];
    default:
      return '';
  }
}

/** The number a tab shows next to its name ('' for none): updates, installed and owned games. */
export function tabCount(tab, m) {
  if (!m) return '';
  if (tab === 'updates') return m.updates.length ? String(m.updates.length) : '';
  if (tab === 'installed') return m.library ? String(m.library.length) : '';
  if (tab === 'not_installed') return m.notInstalled.known ? String(m.notInstalled.games.length) : '';
  return '';
}

/** Check for updates is in the updates tab while that one is shown, otherwise in the status area. */
export function checkInStatus(config, m) {
  return !cardTabs(config, m).includes('updates');
}

// --- data from the states --------------------------------------------------------------------

const collator = new Intl.Collator(undefined, { sensitivity: 'base', numeric: true });

function byName(a, b) {
  return collator.compare(a.name || a.appid, b.name || b.appid) || collator.compare(a.appid, b.appid);
}

function validAppid(value) {
  return /^\d+$/.test(String(value === undefined || value === null ? '' : value).trim());
}

function asIds(value) {
  if (Array.isArray(value)) return value.map((i) => String(i));
  return value === undefined || value === null || value === '' ? [] : [String(value)];
}

function attrs(state) {
  return (state && state.attributes) || {};
}

function hasState(state) {
  return !!state && !NOT_A_STATE.includes(String(state.state));
}

/** Installed games from the agent's library sensor, sorted by name; null while the PC never reported. */
export function libraryGames(state) {
  const games = attrs(state).games;
  if (!Array.isArray(games)) return null;
  return games
    .filter((g) => g && typeof g === 'object' && validAppid(g.appid))
    .map((g) => ({
      appid: String(g.appid).trim(),
      name: String(g.name || ''),
      size_mb: Number(g.size_mb) || 0,
      last_played: typeof g.last_played === 'string' ? g.last_played : '',
      unavailable: g.unavailable === true,
    }))
    .sort(byName);
}

/** App IDs with automatic updates (attribute auto_update of the updates sensor). */
export function autoUpdateSet(state) {
  return new Set(asIds(attrs(state).auto_update));
}

/** Games with an update, sorted by name, each marked when its updates run automatically. */
export function updateGames(state) {
  const games = attrs(state).games;
  const auto = autoUpdateSet(state);
  if (!Array.isArray(games)) return [];
  return games
    .filter((g) => g && typeof g === 'object' && validAppid(g.appid))
    .map((g) => {
      const appid = String(g.appid).trim();
      return { appid, name: String(g.name || ''), size_mb: Number(g.size_mb) || 0, auto: auto.has(appid) };
    })
    .sort(byName);
}

/** Owned games that are not installed. known is false while there are no owned games from Steam
 * (no Steam Web API key or Steam ID, no answer yet, a private profile): then the card shows a hint
 * instead of an empty list. */
export function notInstalledGames(state) {
  const a = attrs(state);
  const raw = Array.isArray(a.games) ? a.games : [];
  const owned = Array.isArray(a.owned) ? a.owned : [];
  const fresh = new Set(asIds(a.new));
  const games = raw
    .filter((g) => g && typeof g === 'object' && validAppid(g.appid))
    .map((g) => {
      const appid = String(g.appid).trim();
      return { appid, name: String(g.name || ''), new: fresh.has(appid) };
    })
    .sort(byName);
  return { known: owned.length > 0 || games.length > 0, games };
}

/** The running game from the current game sensor, or null. */
export function currentGame(state) {
  if (!hasState(state) || !validAppid(attrs(state).appid)) return null;
  const a = attrs(state);
  return {
    appid: String(a.appid).trim(),
    name: String(state.state),
    started: a.started ? String(a.started) : '',
    picture: a.entity_picture ? String(a.entity_picture) : pictureUrl(String(a.appid).trim()),
  };
}

/** A job runs (as protocol.job_active in the integration). */
export function jobActive(state, attributes) {
  if (state === 'started' || state === 'downloading' || state === 'installed') return true;
  const position = (attributes || {}).position;
  return (state === 'skipped' || state === 'error') && position !== undefined && position !== null;
}

function percentOf(value) {
  const n = Number(value);
  return Number.isFinite(n) ? Math.max(0, Math.min(100, Math.round(n))) : 0;
}

/** The Steam job: the games handed to the PC (job), the queue and the state of the running one. */
export function jobInfo(progress, status) {
  const pa = attrs(progress);
  const sa = attrs(status);
  const job = asIds(pa.job);
  const queue = asIds(pa.queue);
  const active = status ? jobActive(status.state, sa) : false;
  const appid = active && validAppid(sa.appid) ? String(sa.appid).trim() : '';
  return {
    job,
    queue,
    active,
    appid,
    percent: percentOf(progress && progress.state),
    phase: active && sa.phase ? String(sa.phase) : '',
    phasePercent: percentOf(sa.phase_percent),
    position: Number(sa.position) || 0,
    count: Number(sa.count) || 0,
    show: active || job.length > 0 || queue.length > 0,
  };
}

/** Free space: the most free space of all libraries and each library. null without data. */
export function freeSpace(state) {
  if (!hasState(state)) return null;
  const libraries = Array.isArray(attrs(state).libraries) ? attrs(state).libraries : [];
  return {
    free: Number(state.state),
    libraries: libraries
      .filter((l) => l && typeof l === 'object')
      .map((l) => ({
        label: String(l.drive || l.path || ''),
        path: String(l.path || ''),
        free_gb: Number(l.free_gb),
        total_gb: Number(l.total_gb),
      })),
  };
}

function timeOf(iso) {
  const time = new Date(String(iso || '')).getTime();
  return Number.isNaN(time) ? -Infinity : time;
}

/** The update history from the agent's history sensor (attribute entries, see PROTOCOL.md): newest
 * first (entries without a valid time last), at most limit. known is false while the PC never sent
 * a history. */
export function historyEntries(state, limit = HISTORY_LIMIT) {
  const entries = attrs(state).entries;
  if (!Array.isArray(entries)) return { known: false, entries: [] };
  const list = entries
    .filter((e) => e && typeof e === 'object' && (e.name || validAppid(e.appid)))
    .map((e) => ({
      time: e.time ? String(e.time) : '',
      appid: validAppid(e.appid) ? String(e.appid).trim() : '',
      name: String(e.name || ''),
      kind: String(e.kind || ''),
      source: String(e.source || ''),
      oldBuild: e.old_build ? String(e.old_build) : '',
      newBuild: e.new_build ? String(e.new_build) : '',
    }))
    .map((e, index) => ({ e, index, time: timeOf(e.time) }))
    .sort((a, b) => (b.time - a.time) || (a.index - b.index))
    .map((x) => x.e);
  return { known: true, entries: list.slice(0, Math.max(0, limit)) };
}

/** Everything the card shows, from hass.states and the entity IDs of steam_engine/entities. */
export function buildModel(states, ids) {
  const own = (ids && ids.entities) || {};
  const agent = (ids && ids.agent) || {};
  const st = (id) => (id && states ? states[id] : undefined);
  const updatesState = st(own.updates);
  const library = libraryGames(st(agent.library));
  const updates = updateGames(updatesState);
  const notInstalled = notInstalledGames(st(own.not_installed));
  const job = jobInfo(st(own.download_progress), st(agent.install_status));
  const current = currentGame(st(own.current_game));
  const names = new Map();
  for (const game of [...notInstalled.games, ...updates, ...(library || [])]) {
    if (game.name) names.set(game.appid, game.name);
  }
  if (current && current.name) names.set(current.appid, current.name);
  const pc = st(own.pc);
  const purchases = st(own.auto_install_purchases);
  const isOn = (id) => {
    const s = st(id);
    return !!s && s.state === 'on';
  };
  // A button that does not exist or is unavailable (agent offline) would be pressed without effect
  // and without an error, so it counts as unknown
  const usable = (id) => {
    const s = st(id);
    return !!s && s.state !== 'unavailable' ? id : '';
  };
  // A binary sensor without a state (missing, unknown, unavailable) is null: its line is left out
  const onOff = (id) => (hasState(st(id)) ? isOn(id) : null);
  const autoOff = st(own.auto_off_enabled);
  const safe = st(own.safe_to_shut_down);
  const lastInput = st(agent.last_input);
  const network = st(agent.network);
  const steamBusySensor = isOn(own.steam_busy);
  const steamDownloading = isOn(agent.steam_downloading);
  return {
    pcOn: !!pc && pc.state === 'on',
    agentOnline: isOn(agent.agent_online),
    steamBusy: job.active || steamBusySensor || steamDownloading,
    gameRunning: !!current || isOn(agent.game_running),
    // What keeps the PC busy, for the status lines and the warnings of a forced shut down: a job of
    // the integration, or Steam downloading by itself (Steam busy without our job is that, or a job
    // being handed over)
    jobRunning: job.active,
    steamDownloading: steamDownloading || (steamBusySensor && !job.active),
    pluginBusy: isOn(own.plugin_busy),
    pluginBusyBy: asIds(attrs(st(own.plugin_busy)).busy_by),
    steamRunning: onOff(agent.steam_running),
    safe: onOff(own.safe_to_shut_down),
    offAt: hasState(safe) && attrs(safe).off_at ? String(attrs(safe).off_at) : '',
    lastInput: hasState(lastInput) ? String(lastInput.state) : '',
    network: hasState(network) ? { value: network.state, unit: String(attrs(network).unit_of_measurement || '') } : null,
    // Entities of the PC section; an empty one (e.g. a core without the buttons, or a button that
    // is missing or unavailable) hides its button
    pcEntity: own.pc || '',
    restartEntity: usable(agent.restart_button),
    lockEntity: usable(agent.lock_button),
    forceShutdownEntity: usable(agent.shutdown_button),
    closeGamesEntity: usable(agent.close_games_button),
    autoOffEntity: own.auto_off_enabled || '',
    autoOffOn: !!autoOff && autoOff.state === 'on',
    autoOffKnown: !!autoOff,
    history: historyEntries(st(agent.history)),
    library,
    updates,
    autoUpdate: autoUpdateSet(updatesState),
    checkRunning: attrs(updatesState).check_running === true,
    notInstalled,
    job,
    open: new Set([...job.job, ...job.queue]),
    current,
    playing: current ? current.appid : '',
    purchasesEntity: own.auto_install_purchases || '',
    purchasesOn: !!purchases && purchases.state === 'on',
    purchasesKnown: !!purchases,
    free: freeSpace(st(agent.library_free)),
    names,
  };
}

export function gameName(lang, names, appid) {
  return (names && names.get(String(appid))) || t(lang, 'game_fallback', { appid });
}

/** Which controls a row shows.
 * list: 'installed', 'updates' or 'not_installed'; open: app IDs in the job or the queue. */
export function rowActions({ list, game, playing, pcOn, actionsWhenPcOff, open }) {
  const canAct = !!pcOn || actionsWhenPcOff !== false;
  const none = { launch: false, uninstall: false, autoUpdate: false, update: false, install: false };
  const queued = !!open && open.has(game.appid);
  if (list === 'installed') {
    if (game.unavailable) return none;
    const notPlaying = game.appid !== playing;
    return { ...none, autoUpdate: true, launch: canAct && notPlaying, uninstall: canAct && notPlaying };
  }
  if (list === 'updates') return { ...none, update: canAct && !queued };
  if (list === 'not_installed') return { ...none, install: canAct && !queued };
  return none;
}

/** Which buttons the PC section shows. Wake only while the PC is off (also when actions_when_pc_off
 * is off); shut down, restart, lock and the forced shut down only while the agent is online: it
 * carries them out, and its buttons are unavailable without it, so a press would be skipped without
 * an error. Close games also only while a game runs. A button whose entity is unknown (an older
 * integration or agent, or a button that is missing or unavailable) is not shown. */
export function pcActions(m) {
  const agentOnline = !!m.agentOnline;
  return {
    wake: !!m.pcEntity && !m.pcOn,
    shutdown: !!m.pcEntity && agentOnline,
    restart: !!m.restartEntity && agentOnline,
    lock: !!m.lockEntity && agentOnline,
    close_games: !!m.closeGamesEntity && agentOnline && !!m.gameRunning,
    force_shutdown: !!m.forceShutdownEntity && agentOnline,
  };
}

/** The PC actions that ask first. */
export const PC_CONFIRM = ['shutdown', 'restart', 'force_shutdown', 'close_games'];

/** The PC action of a confirm dialog's request (pc_<action>), or '' for a game's dialog. */
export function pcDialogAction(requestAction) {
  const text = String(requestAction || '');
  const action = text.startsWith('pc_') ? text.slice(3) : '';
  return PC_CONFIRM.includes(action) ? action : '';
}

/** How long the wake button stays busy after a wake was sent: the PC switch only turns on once the
 * PC is reachable or its agent reports, often a minute into the boot, and a second press of a
 * power-button device during the boot could switch the PC off again. */
export const WAKE_HOLD_MS = 3 * 60 * 1000;

/** True while a wake sent at (until - WAKE_HOLD_MS) is still pending: the PC is not on yet and
 * the hold has not run out. */
export function wakeHeld(m, until, now) {
  return !!m && !m.pcOn && now < until;
}

/** Text keys of the warnings in the confirmation of a PC action: a running game is closed by a
 * shut down or restart; a busy Steam keeps the PC on for a shut down (the dialog text says so), but
 * a restart interrupts it. The forced shut down names everything it does not wait for that applies
 * right now: a game, a job of the integration, a download of Steam, a busy plugin. */
export function pcWarnings(action, m) {
  const warnings = [];
  if (action === 'close_games') return warnings;
  if (m.gameRunning) warnings.push('warn_game');
  if (action === 'restart' && m.steamBusy) warnings.push('warn_steam');
  if (action === 'force_shutdown') {
    if (m.jobRunning) warnings.push('warn_force_job');
    if (m.steamDownloading) warnings.push('warn_force_download');
    if (m.pluginBusy) warnings.push(m.pluginBusyBy && m.pluginBusyBy.length ? 'warn_plugin_named' : 'warn_plugin');
  }
  return warnings;
}

/** The texts of the confirmation of a PC action: title, text, warnings and the confirm button.
 * Close games names the running game when it is known; the agent closes every running game. */
export function pcConfirm(lang, action, m) {
  const vars = { names: ((m && m.pluginBusyBy) || []).join(', ') };
  const warnings = pcWarnings(action, m || {}).map((key) => t(lang, key, vars));
  if (action === 'close_games') {
    const name = m && m.current && m.current.name;
    return {
      title: name ? t(lang, 'confirm_close_games_title_named', { name }) : t(lang, 'confirm_close_games_title'),
      text: t(lang, 'confirm_close_games_text'),
      warnings,
      ok: t(lang, 'action_close_games'),
    };
  }
  return {
    title: t(lang, `confirm_${action}_title`),
    text: t(lang, `confirm_${action}_text`),
    warnings,
    ok: t(lang, `action_${action}`),
  };
}

/** The status lines of the PC section as [label, value], in this order: Steam running, Steam
 * busy, last input, network, safe to shut down, planned auto off, busy plugin. A line whose data
 * is not known (sensor missing, unknown or unavailable, e.g. while the agent is offline) is left
 * out. Whether the agent is online stays in the section's first line. */
export function pcFacts(lang, m, locale, now = new Date()) {
  return pcFactItems(lang, m, locale, now).map((f) => [f.label, f.value]);
}

/** The same status lines as pcFacts, each as { key, label, value, warn }: key names the line
 * (steam, steam_busy, last_input, network, safe, off_at, plugin) for a style that shows an icon
 * per line; warn marks what keeps the PC from shutting down (not safe, a busy plugin). */
export function pcFactItems(lang, m, locale, now = new Date()) {
  const facts = [];
  const add = (key, labelKey, value, warn = false) => facts.push({ key, label: t(lang, labelKey), value, warn });
  if (m.steamRunning !== null && m.steamRunning !== undefined) {
    add('steam', 'fact_steam', t(lang, m.steamRunning ? 'value_running' : 'value_not_running'));
  }
  if (m.agentOnline || m.steamBusy) {
    const busy = m.jobRunning ? 'value_job' : (m.steamDownloading || m.steamBusy ? 'value_downloading' : 'value_no');
    add('steam_busy', 'fact_steam_busy', t(lang, busy));
  }
  const input = formatRelative(m.lastInput, locale, now);
  if (input) add('last_input', 'fact_last_input', input);
  const rate = m.network ? formatRate(m.network.value, m.network.unit, locale) : '';
  if (rate) add('network', 'fact_network', rate);
  if (m.safe !== null && m.safe !== undefined) add('safe', 'fact_safe', t(lang, m.safe ? 'value_yes' : 'value_no'), !m.safe);
  const offAt = formatSince(m.offAt, locale, now);
  if (offAt) {
    add('off_at', 'fact_off_at', t(lang, 'off_at_value', { time: offAt, relative: formatRelative(m.offAt, locale, now) }));
  }
  if (m.pluginBusy) {
    add('plugin', 'fact_plugin', m.pluginBusyBy && m.pluginBusyBy.length ? m.pluginBusyBy.join(', ') : t(lang, 'value_yes'), true);
  }
  return facts;
}

/** One short line for the PC area while something keeps the PC from being shut down, so a refused
 * shut down does not surprise while the status details are closed: a job of the integration, Steam
 * downloading by itself, busy plugins (what the PC switch waits for). '' while the PC is off or
 * nothing holds it. Not "safe to shut down" alone: that is also off after any recent input. */
export function pcHold(lang, m) {
  if (!m || !m.pcOn) return '';
  const reasons = [];
  if (m.jobRunning) reasons.push(t(lang, 'value_job'));
  else if (m.steamDownloading) reasons.push(t(lang, 'chip_steam_downloading'));
  if (m.pluginBusy) reasons.push(...(m.pluginBusyBy && m.pluginBusyBy.length ? m.pluginBusyBy : [t(lang, 'hold_plugin')]));
  return reasons.length ? t(lang, 'hold', { reasons: reasons.join(', ') }) : '';
}

/** The PC status details are open: remembered in this browser as '1', closed otherwise. */
export function detailsOpen(stored) {
  return stored === '1';
}

/** The icon of each PC action (buttons and confirmations). */
export const PC_ICONS = {
  wake: 'mdi:power',
  shutdown: 'mdi:power-off',
  restart: 'mdi:restart',
  lock: 'mdi:lock-outline',
  close_games: 'mdi:close-box-multiple-outline',
  force_shutdown: 'mdi:power-plug-off-outline',
};

/** The status chips: PC on or off, the download (of the job, or of Steam by itself), the number
 * of updates and the free space. Each as { key, tone, icon, text }; tone is one of green (on,
 * fine), blue (a job, something to do), amber (attention), red (danger), neutral. */
export function statusChips(lang, m, locale) {
  const chips = [];
  chips.push(m.pcOn
    ? { key: 'pc', tone: 'green', icon: 'mdi:power', text: t(lang, 'pc_on') }
    : { key: 'pc', tone: 'neutral', icon: 'mdi:power-off', text: t(lang, 'pc_off') });
  if (m.job && m.job.appid) {
    chips.push({ key: 'download', tone: 'blue', icon: 'mdi:download', text: t(lang, 'chip_downloading', { percent: m.job.percent }) });
  } else if (m.steamDownloading) {
    chips.push({ key: 'download', tone: 'blue', icon: 'mdi:download', text: t(lang, 'chip_steam_downloading') });
  }
  chips.push(m.updates.length
    ? { key: 'updates', tone: 'blue', icon: 'mdi:update', text: tn(lang, 'updates_count', m.updates.length) }
    : { key: 'updates', tone: 'green', icon: 'mdi:check-circle-outline', text: t(lang, 'all_up_to_date') });
  if (m.free && Number.isFinite(m.free.free)) {
    chips.push({ key: 'free', tone: 'neutral', icon: 'mdi:harddisk', text: t(lang, 'free_most', { free: formatGb(m.free.free, locale) }) });
  }
  return chips;
}

/** The state tags of a game row: { tone, tags } for the list installed, updates or not_installed.
 * The tone follows the most important state (playing, in the running job, queued, has an update,
 * new purchase); tags are { key, tone, vars } of text keys and are what the row shows. A game on a
 * missing drive is neutral without tags (its row is dimmed and says so). */
export function rowState(list, game, m) {
  const tags = [];
  const tag = (key, tone, vars) => tags.push({ key, tone, vars });
  const job = (m && m.job) || {};
  const open = (m && m.open) || new Set();
  const running = !!job.active && job.appid === game.appid;
  const queued = open.has(game.appid) && !running;
  let tone = 'neutral';
  if (list === 'installed' && game.unavailable) return { tone, tags };
  if (list === 'installed' && m && game.appid === m.playing) {
    tone = 'green';
    tag('badge_playing', 'green');
  }
  if (running) {
    if (tone === 'neutral') tone = 'blue';
    // No percent here: the row would change on every progress tick and the panel would be
    // rebuilt under the finger (lost tap). The percent lives in the header job tile and chip.
    tag('tag_downloading', 'blue');
  } else if (queued) {
    if (tone === 'neutral') tone = 'blue';
    tag('badge_queued', 'neutral');
  }
  if (list === 'updates') {
    if (tone === 'neutral') tone = 'amber';
    if (game.auto) tag('badge_auto', 'green');
  } else if (list === 'installed' && m && m.updates.some((g) => g.appid === game.appid)) {
    if (tone === 'neutral') tone = 'amber';
    if (!running && !queued) tag('tag_update', 'amber');
  } else if (list === 'not_installed' && game.new) {
    if (tone === 'neutral') tone = 'blue';
    tag('badge_new', 'blue');
  }
  return { tone, tags };
}

/** The content of a confirmation: { title, text, warnings, ok, cancel, tone, icon, okTone, okIcon,
 * image }. request is the dialog's request: { action: 'uninstall' | 'install', appid, name, size }
 * of the row tapped, or { action: 'pc_<action>' }. The image is the game's header picture when
 * images are on. A game's text says when the PC is switched on for it. */
export function confirmContent(lang, request, m, config, locale) {
  const cancel = t(lang, 'cancel');
  const pc = pcDialogAction(request.action);
  if (pc) {
    const texts = pcConfirm(lang, pc, m || {});
    return { ...texts, cancel, tone: 'red', icon: PC_ICONS[pc], okTone: 'danger', okIcon: PC_ICONS[pc], image: '' };
  }
  const uninstall = request.action === 'uninstall';
  const size = formatSize(request.size, locale);
  let text = uninstall
    ? (size ? t(lang, 'confirm_uninstall_text', { size }) : t(lang, 'confirm_uninstall_text_nosize'))
    : t(lang, 'confirm_install_text');
  if (m && !m.pcOn) text += ` ${t(lang, 'confirm_pc_off')}`;
  return {
    title: t(lang, uninstall ? 'confirm_uninstall_title' : 'confirm_install_title', { name: request.name }),
    text,
    warnings: [],
    ok: t(lang, uninstall ? 'action_uninstall' : 'action_install'),
    cancel,
    tone: uninstall ? 'red' : 'blue',
    icon: uninstall ? 'mdi:delete-outline' : 'mdi:download',
    okTone: uninstall ? 'danger' : 'fill',
    okIcon: uninstall ? 'mdi:delete-outline' : 'mdi:download',
    image: config && config.show_images && request.appid ? pictureUrl(request.appid) : '',
  };
}

/** The service call of a PC action: the integration's PC switch for wake and shut down (it refuses
 * the shut down while Steam or a plugin keeps the PC busy), the agent's buttons for restart, lock,
 * close games and the forced shut down (the agent shuts down at once, the integration's checks do
 * not apply). null when the entity is unknown. */
export function pcServiceCall(action, m) {
  const calls = {
    wake: ['switch', 'turn_on', m.pcEntity],
    shutdown: ['switch', 'turn_off', m.pcEntity],
    restart: ['button', 'press', m.restartEntity],
    lock: ['button', 'press', m.lockEntity],
    close_games: ['button', 'press', m.closeGamesEntity],
    force_shutdown: ['button', 'press', m.forceShutdownEntity],
  };
  const call = calls[action];
  if (!call || !call[2]) return null;
  return { domain: call[0], service: call[1], target: { entity_id: call[2] } };
}

const SENT_KEYS = {
  install: 'msg_install_sent',
  update: 'msg_update_sent',
  uninstall: 'msg_uninstall_sent',
  launch: 'msg_launch_sent',
};

/** The message for an action's answer (return_response). track: watch for the end of the job.
 * null when there is nothing to say (auto update switched as asked). */
export function responseMessage(lang, action, name, response) {
  const r = response && typeof response === 'object' ? response : {};
  if (action === 'check') {
    if (r.skipped === true) return { type: 'info', text: t(lang, 'msg_check_skipped'), track: false };
    const count = Array.isArray(r.games) ? r.games.length : 0;
    const result = count ? tn(lang, 'updates_count', count) : t(lang, 'all_up_to_date');
    return { type: 'success', text: t(lang, 'msg_check_done', { result }), track: false };
  }
  if (action === 'auto_update') {
    if (typeof r.auto_update === 'boolean') return null;
    return { type: 'error', text: t(lang, 'msg_rejected', { name, reason: reasonText(lang, r.reason) }), track: false };
  }
  if (r.queued === true) return { type: 'success', text: t(lang, 'msg_queued', { name }), track: true };
  if (r.sent === true) return { type: 'success', text: t(lang, SENT_KEYS[action] || 'msg_install_sent', { name }), track: action !== 'launch' };
  if (r.reason) return { type: 'error', text: t(lang, 'msg_rejected', { name, reason: reasonText(lang, r.reason) }), track: false };
  if (action === 'install' || action === 'update') {
    // Not handed over (agent not reachable or did not confirm): the job list keeps it
    return { type: 'info', text: t(lang, 'msg_pending', { name }), track: true };
  }
  return { type: 'error', text: t(lang, 'msg_rejected', { name, reason: reasonText(lang, '') }), track: false };
}

/** A fingerprint of the job state, taken when an action is sent: an end state equal to it is the
 * end of an older job (also when Home Assistant writes it again after an MQTT reconnect). */
export function statusSignature(status) {
  if (!status) return '';
  return `${status.state}|${JSON.stringify(status.attributes || {})}`;
}

/** A running job names the game (as protocol.state_appids for a running job): started lists the
 * games of the job, the other running states the one game they are about. */
export function jobRunsFor(appid, status) {
  if (!status || !jobActive(status.state, attrs(status))) return false;
  const a = attrs(status);
  return asIds(status.state === 'started' ? a.appids : a.appid).includes(String(appid));
}

/** How the job ended for one game: ok, no_space, failed, game_running, skipped, aborted, or null
 * while it has not ended (or the end does not name the game).
 * ran: a running job named the game since the action was sent. Then an end equal to the mark is
 * the end of that job (the end state has no job ID, so two jobs with the same result look alike).
 * aborted names no games, so it only counts for a game whose job was seen running. */
export function jobOutcome(appid, status, mark, ran = false) {
  if (!status) return null;
  if (!ran && statusSignature(status) === mark) return null;
  const a = attrs(status);
  if (status.state === 'aborted') return ran ? 'aborted' : null;
  if (status.state !== 'done' && status.state !== 'done_with_errors') return null;
  const id = String(appid);
  const has = (key) => asIds(a[key]).includes(id);
  if (has('ok')) return 'ok';
  if (Array.isArray(a.no_space) && a.no_space.some((k) => k && String(k.appid) === id)) return 'no_space';
  if (has('failed')) return 'failed';
  if (has('game_running')) return 'game_running';
  if (has('skipped')) return 'skipped';
  return null;
}

const OUTCOME_MESSAGES = {
  no_space: ['error', 'msg_no_space'],
  failed: ['error', 'msg_failed'],
  game_running: ['info', 'msg_game_running'],
  skipped: ['info', 'msg_skipped'],
  aborted: ['info', 'msg_aborted'],
};

/** The message when a watched job is done: an uninstalled game left the library, an install or
 * update job ended for the game. null while it is not done. */
export function completionMessage(lang, tracked, libraryState, status) {
  if (tracked.action === 'uninstall') {
    const library = libraryGames(libraryState);
    if (library && !library.some((g) => g.appid === tracked.appid)) {
      return { type: 'success', text: t(lang, 'msg_uninstalled', { name: tracked.name }) };
    }
    return null;
  }
  const outcome = jobOutcome(tracked.appid, status, tracked.mark, !!tracked.ran);
  if (!outcome) return null;
  if (outcome === 'ok') {
    return { type: 'success', text: t(lang, tracked.action === 'update' ? 'msg_updated' : 'msg_installed', { name: tracked.name }) };
  }
  const [type, key] = OUTCOME_MESSAGES[outcome];
  return { type, text: t(lang, key, { name: tracked.name }) };
}

function stored(key) {
  try {
    const value = window.localStorage.getItem(key);
    return typeof value === 'string' ? value : '';
  } catch (e) {
    return '';
  }
}

function store(key, value) {
  try {
    window.localStorage.setItem(key, value);
  } catch (e) {
    // private mode or blocked storage: the choice lasts until the page is reloaded
  }
}

function errorText(err) {
  if (!err) return '';
  if (typeof err === 'string') return err;
  return String(err.message || err.code || err);
}

// --- render layer ----------------------------------------------------------------------------
// A renderer is an object with:
//   styles             CSS of the card's shadow root
//   shell()            HTML of the card: elements .title, .body, .messages and a <dialog>
//   parts(view)        the body as [[key, html], ...], each html exactly one element; the
//                      controller replaces only parts whose HTML changed (a progress tick must
//                      not rebuild the buttons of a list and swallow a tap)
//   dialog(view, c)    the inside of the <dialog> for confirmContent c: elements #dialog-title and
//                      #dialog-text, buttons data-dialog="cancel" and data-dialog="ok"
//   message(view, msg) one message { id, type, text } with a dismiss button (data-action="dismiss")
//   cardSize(config)   the size for getCardSize
// view: { lang, locale, config, m (buildModel), tab (the selected tab), details (the PC status
// details are open), busy(key), wakeBusy }.
// Controls carry data-action (and data-appid, data-name, data-size, data-pc, data-tab, data-id as
// the action needs) and data-key, which the controller uses for busy locks and to keep the focus.

function icon(name, spin) {
  return `<ha-icon icon="${escapeHtml(name)}"${spin ? ' class="spin"' : ''}></ha-icon>`;
}

function busyAttr(busy) {
  return busy ? ' disabled aria-busy="true"' : '';
}

// --- style "tiles": Home Assistant tiles, chips and feature buttons ---------------------------

const TILES_STYLES = `
:host {
  display: block;
  --se-primary: var(--primary-color, #03a9f4);
  --se-on-primary: var(--text-primary-color, #fff);
  --se-success: var(--success-color, #43a047);
  --se-warning: var(--warning-color, #ffa600);
  --se-danger: var(--error-color, #db4437);
  --se-neutral: var(--secondary-text-color, #787c86);
  --se-text: var(--primary-text-color, #1c1d21);
  --se-text2: var(--secondary-text-color, #6b6f78);
  --se-card: var(--ha-card-background, var(--card-background-color, #fff));
  --se-border: var(--divider-color, rgba(0, 0, 0, 0.09));
  --se-surface: color-mix(in srgb, var(--se-text) 4%, transparent);
  --se-surface-2: color-mix(in srgb, var(--se-text) 7%, transparent);
  --se-track: color-mix(in srgb, var(--se-text) 12%, transparent);
  --se-r-lg: var(--ha-border-radius-lg, 12px);
  --se-r-xl: var(--ha-border-radius-xl, 16px);
  --se-r-pill: var(--ha-border-radius-pill, 9999px);
  --se-fast: var(--ha-animation-duration-fast, 150ms);
}
* { box-sizing: border-box; }
[hidden] { display: none !important; }
ha-card { overflow: hidden; color: var(--se-text); }
ha-icon { --mdc-icon-size: 20px; display: inline-flex; flex: none; }
button { font: inherit; color: inherit; }
button:focus-visible { outline: 2px solid var(--se-primary); outline-offset: 2px; }
h2 { margin: 0; font: inherit; }
ul, ol { list-style: none; margin: 0; padding: 0; }
.green { --tone: var(--se-success); }
.blue { --tone: var(--se-primary); }
.amber { --tone: var(--se-warning); }
.red { --tone: var(--se-danger); }
.neutral { --tone: var(--se-neutral); }
.title {
  padding: 16px 16px 0; line-height: 1.3;
  font-size: var(--ha-card-header-font-size, 1.5rem); color: var(--ha-card-header-color, var(--se-text));
}
.body { padding: 12px 12px 14px; display: flex; flex-direction: column; gap: 14px; }
.hint { margin: 0; padding: 0 4px; font-size: 0.8125rem; line-height: 1.45; color: var(--se-text2); }

/* hero: the running game */
.hero {
  position: relative; aspect-ratio: 460 / 215; border-radius: var(--se-r-lg); overflow: hidden;
  background: #222; color: #fff;
}
.body > .hero:first-child { margin: -12px -12px 0; border-radius: 0; }
.hero img { position: absolute; inset: 0; width: 100%; height: 100%; object-fit: cover; }
.hero::after {
  content: ""; position: absolute; inset: 0;
  background: linear-gradient(180deg, rgba(0, 0, 0, 0) 35%, rgba(0, 0, 0, 0.78) 100%);
}
.hero-top { position: absolute; top: 10px; inset-inline: 10px; display: flex; justify-content: space-between; gap: 8px; z-index: 1; }
.glass {
  display: inline-flex; align-items: center; gap: 6px; height: 28px; padding: 0 10px;
  border-radius: var(--se-r-pill); background: rgba(0, 0, 0, 0.45); backdrop-filter: blur(8px);
  font-size: 0.75rem; font-weight: 500; white-space: nowrap; --mdc-icon-size: 16px;
}
.dot { width: 8px; height: 8px; border-radius: 50%; background: #6ee07a; box-shadow: 0 0 0 3px rgba(110, 224, 122, 0.25); }
.hero-text { position: absolute; inset-inline: 14px; bottom: 12px; z-index: 1; }
.hero-name { font-size: 1.375rem; font-weight: 700; line-height: 1.2; overflow-wrap: anywhere; text-shadow: 0 1px 3px rgba(0, 0, 0, 0.5); }

/* chips */
.status { display: flex; flex-direction: column; gap: 12px; }
.chips { display: flex; flex-wrap: wrap; gap: 8px; }
.chip {
  display: inline-flex; align-items: center; gap: 6px; height: 32px; padding: 0 12px 0 8px;
  border-radius: var(--se-r-pill); background: var(--se-card); border: 1px solid var(--se-border);
  font-size: 0.75rem; font-weight: 500; white-space: nowrap; --mdc-icon-size: 18px;
}
.chip ha-icon { color: var(--tone); }
.chip.blue {
  background: color-mix(in srgb, var(--se-primary) 14%, transparent); border-color: transparent;
  color: color-mix(in srgb, var(--se-primary) 80%, var(--se-text));
}
.chip.blue ha-icon { color: inherit; }
.chip.neutral ha-icon { color: var(--se-text2); }

/* tiles and rows */
.tile { background: var(--se-surface); border-radius: var(--se-r-lg); padding: 10px; }
.tile.slim { padding: 4px 4px 4px 10px; }
.trow { display: flex; align-items: center; gap: 10px; min-height: 44px; }
.bub {
  position: relative; width: 40px; height: 40px; border-radius: 50%; display: grid; place-items: center;
  flex: none; color: var(--tone); --mdc-icon-size: 22px;
}
.bub::before { content: ""; position: absolute; inset: 0; border-radius: inherit; background: var(--tone); opacity: 0.18; }
.bub ha-icon { position: relative; }
.info { flex: 1; min-width: 0; }
.p { font-size: 0.875rem; font-weight: 500; line-height: 1.4; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
.p.wrap { white-space: normal; overflow-wrap: anywhere; }
.s { font-size: 0.75rem; line-height: 1.4; color: var(--se-text2); overflow-wrap: anywhere; }
.big { font-size: 1.25rem; font-weight: 700; color: var(--se-primary); font-variant-numeric: tabular-nums; white-space: nowrap; }
.bar { height: 8px; border-radius: var(--se-r-pill); background: var(--se-track); overflow: hidden; margin: 10px 0 8px; }
.bar > i { display: block; height: 100%; border-radius: inherit; background: var(--se-primary); transition: width 0.4s; }
.bar.thin { height: 6px; margin: 8px 0 2px; }
.mini { display: flex; align-items: center; gap: 6px; font-size: 0.75rem; color: var(--se-text2); --mdc-icon-size: 16px; }
.mini span { min-width: 0; overflow-wrap: anywhere; }
.tag {
  display: inline-block; height: 18px; line-height: 18px; padding: 0 7px; border-radius: var(--se-r-pill);
  font-size: 0.6875rem; font-weight: 600; white-space: nowrap;
  max-width: 100%; box-sizing: border-box; overflow: hidden; text-overflow: ellipsis; vertical-align: middle;
  background: color-mix(in srgb, var(--tone) 18%, transparent);
  color: color-mix(in srgb, var(--tone) 72%, var(--se-text));
}
.tag.neutral { color: var(--se-text2); }
.s .tag { margin-inline-end: 4px; }

/* section label */
.lab {
  display: flex; align-items: center; justify-content: space-between; gap: 8px; margin: 0 4px -6px;
  font-size: 0.8125rem; font-weight: 700; letter-spacing: 0.2px;
}
.lab .cnt { font-weight: 500; color: var(--se-text2); font-size: 0.75rem; }

/* PC */
.pc { display: flex; flex-direction: column; gap: 14px; }
.feat { display: grid; grid-template-columns: repeat(auto-fit, minmax(68px, 1fr)); gap: 8px; margin-top: 10px; }
.cb {
  position: relative; appearance: none; border: 0; cursor: pointer; min-height: 58px; padding: 6px 4px;
  border-radius: var(--se-r-lg); background: color-mix(in srgb, var(--se-neutral) 14%, transparent);
  color: var(--se-text); display: flex; flex-direction: column; align-items: center; justify-content: center;
  gap: 4px; font-size: 0.6875rem; font-weight: 500; line-height: 1.2; text-align: center;
  transition: background var(--se-fast) ease-in-out, transform var(--se-fast); --mdc-icon-size: 22px;
}
.cb:hover { background: color-mix(in srgb, var(--se-neutral) 22%, transparent); }
.cb:active { transform: scale(0.97); }
.cb.danger { background: color-mix(in srgb, var(--se-danger) 12%, transparent); color: color-mix(in srgb, var(--se-danger) 80%, var(--se-text)); }
.cb.danger:hover { background: color-mix(in srgb, var(--se-danger) 20%, transparent); }
.cb.primary { background: color-mix(in srgb, var(--se-primary) 14%, transparent); color: color-mix(in srgb, var(--se-primary) 80%, var(--se-text)); }
.cb.primary:hover { background: color-mix(in srgb, var(--se-primary) 22%, transparent); }
.stats { display: grid; grid-template-columns: repeat(auto-fill, minmax(140px, 1fr)); gap: 8px; margin-top: 10px; }
.stat {
  display: flex; align-items: center; gap: 8px; padding: 8px 10px; min-width: 0;
  border-radius: var(--se-r-lg); background: var(--se-card); border: 1px solid var(--se-border); --mdc-icon-size: 18px;
}
.stat ha-icon { color: var(--se-text2); }
.stat dl { margin: 0; min-width: 0; }
.stat dd { margin: 0; }
.stat .k { font-size: 0.6875rem; color: var(--se-text2); line-height: 1.25; overflow-wrap: anywhere; }
.stat .v { font-size: 0.8125rem; font-weight: 500; line-height: 1.3; overflow-wrap: anywhere; }
.stat.warn {
  border-color: color-mix(in srgb, var(--se-warning) 45%, transparent);
  background: color-mix(in srgb, var(--se-warning) 8%, var(--se-card));
}
.stat.warn ha-icon, .stat.warn .v { color: color-mix(in srgb, var(--se-warning) 72%, var(--se-text)); }
.auto-off { margin-top: 6px; }
.disc {
  appearance: none; border: 0; cursor: pointer; flex: none; display: inline-flex; align-items: center; gap: 2px;
  min-height: 44px; padding: 0 6px 0 12px; border-radius: var(--se-r-pill); background: transparent;
  color: var(--se-text2); font-size: 0.75rem; font-weight: 500; --mdc-icon-size: 18px;
  transition: background var(--se-fast), color var(--se-fast);
}
.disc:hover { background: var(--se-surface-2); color: var(--se-text); }
.disc[aria-expanded="true"] { color: var(--se-text); }
.s.hold {
  display: flex; align-items: flex-start; gap: 4px; margin-top: 2px; --mdc-icon-size: 14px;
  color: color-mix(in srgb, var(--se-warning) 72%, var(--se-text));
}
.s.hold ha-icon { margin-top: 2px; }
.force {
  display: flex; align-items: center; justify-content: space-between; flex-wrap: wrap; gap: 4px 8px;
  margin-top: 6px; padding-top: 6px; border-top: 1px dashed var(--se-border);
}
.force .pill { flex: none; }
.force small { flex: 1 1 100px; font-size: 0.6875rem; color: var(--se-text2); line-height: 1.3; text-align: end; }

/* switch */
.sw {
  appearance: none; border: 0; background: none; padding: 0; cursor: pointer; flex: none;
  min-width: 52px; height: 44px; display: inline-flex; flex-direction: column; align-items: center; justify-content: center; gap: 2px;
}
.sw .track {
  position: relative; width: 44px; height: 26px; border-radius: var(--se-r-pill);
  background: var(--switch-unchecked-track-color, var(--se-track)); transition: background var(--se-fast);
}
.sw .track::after {
  content: ""; position: absolute; top: 3px; inset-inline-start: 3px; width: 20px; height: 20px; border-radius: 50%;
  background: var(--switch-unchecked-button-color, #fff); box-shadow: 0 1px 3px rgba(0, 0, 0, 0.3);
  transition: inset-inline-start var(--se-fast);
}
.sw[aria-checked="true"] .track { background: var(--switch-checked-track-color, var(--se-primary)); }
.sw[aria-checked="true"] .track::after { inset-inline-start: 21px; background: var(--switch-checked-button-color, #fff); }
.sw.small .track { width: 36px; height: 20px; }
.sw.small .track::after { top: 2px; inset-inline-start: 2px; width: 16px; height: 16px; }
.sw.small[aria-checked="true"] .track::after { inset-inline-start: 18px; }
.sw .cap { font-size: 0.625rem; line-height: 1; color: var(--se-text2); }

/* pill and icon buttons */
.pill {
  position: relative; appearance: none; cursor: pointer; display: inline-flex; align-items: center; justify-content: center;
  gap: 6px; min-height: 44px; padding: 0 16px; border-radius: var(--se-r-pill); border: 0;
  font-size: 0.8125rem; font-weight: 500; transition: filter var(--se-fast), background var(--se-fast); --mdc-icon-size: 18px;
}
.pill.fill { background: var(--se-primary); color: var(--se-on-primary); }
.pill.fill:hover { filter: brightness(1.07); }
.pill.quiet { background: color-mix(in srgb, var(--se-primary) 12%, transparent); color: color-mix(in srgb, var(--se-primary) 80%, var(--se-text)); }
.pill.quiet:hover { background: color-mix(in srgb, var(--se-primary) 20%, transparent); }
.pill.ghost-danger { background: transparent; color: var(--se-danger); padding: 0 10px; font-size: 0.75rem; }
.pill.ghost-danger:hover { background: color-mix(in srgb, var(--se-danger) 8%, transparent); }
.pill.danger { background: var(--se-danger); color: #fff; }
.pill.neutral { background: color-mix(in srgb, var(--se-neutral) 16%, transparent); color: var(--se-text); }
.pill.grow { flex: 1; }
.ib {
  position: relative; appearance: none; border: 0; cursor: pointer; width: 44px; height: 44px; min-width: 44px; padding: 0;
  border-radius: 50%; display: grid; place-items: center; flex: none; transition: background var(--se-fast);
  background: color-mix(in srgb, var(--se-primary) 12%, transparent); color: var(--se-primary);
}
.ib:hover { background: color-mix(in srgb, var(--se-primary) 22%, transparent); }
.ib.fill { background: var(--se-primary); color: var(--se-on-primary); }
.ib.fill:hover { filter: brightness(1.07); }
.ib.danger { background: color-mix(in srgb, var(--se-danger) 12%, transparent); color: var(--se-danger); }
.ib.danger:hover { background: color-mix(in srgb, var(--se-danger) 20%, transparent); }
.ib.plain { background: transparent; color: var(--se-text2); }
.ib.plain:hover { background: var(--se-surface-2); }
.pill:disabled, .ib:disabled, .cb:disabled, .sw:disabled { cursor: default; opacity: 0.55; filter: none; transform: none; }
.toolbar { display: flex; align-items: center; flex-wrap: wrap; gap: 8px; }

/* tabs */
.tabs {
  display: grid; grid-template-columns: repeat(auto-fit, minmax(100px, 1fr)); gap: 4px; padding: 4px; border-radius: 22px; background: var(--se-surface-2);
}
.tab {
  appearance: none; border: 0; background: none; cursor: pointer; min-width: 0;
  display: inline-flex; align-items: center; justify-content: center; gap: 5px; min-height: 44px; padding: 0 10px;
  border-radius: var(--se-r-pill); font-size: 0.8125rem; font-weight: 500; color: var(--se-text2); white-space: nowrap;
  transition: background var(--se-fast), color var(--se-fast);
}
.tab:hover { color: var(--se-text); }
.tab[aria-selected="true"] { background: var(--se-card); color: var(--se-text); box-shadow: 0 1px 3px rgba(0, 0, 0, 0.12); }
.tab:focus-visible { outline-offset: -2px; }
.tab b {
  font-weight: 700; font-size: 0.6875rem; min-width: 18px; height: 18px; padding: 0 5px; border-radius: 9px;
  display: inline-grid; place-items: center; background: color-mix(in srgb, var(--se-neutral) 20%, transparent);
}
.tab b.hot { background: var(--se-primary); color: var(--se-on-primary); }
.panel { display: flex; flex-direction: column; gap: 8px; margin-top: -4px; }
.panel:focus-visible { outline: 2px solid var(--se-primary); outline-offset: 2px; border-radius: var(--se-r-lg); }

/* game rows */
.list { display: flex; flex-direction: column; gap: 6px; }
.game {
  display: flex; align-items: center; gap: 10px; min-height: 56px; padding: 6px 6px 6px 14px;
  border-radius: var(--se-r-lg); background: var(--se-surface); transition: background var(--se-fast);
}
.game:hover { background: var(--se-surface-2); }
.game.off { opacity: 0.55; }
.acts { display: flex; align-items: center; gap: 4px; flex: none; }

/* free space */
.used { font-size: 0.75rem; font-weight: 500; color: var(--se-text2); white-space: nowrap; }
.drive .bar > i { background: linear-gradient(90deg, var(--se-primary), color-mix(in srgb, var(--se-primary) 70%, transparent)); }

/* messages */
.messages { padding: 0 12px; display: flex; flex-direction: column; gap: 6px; }
.messages:not(:empty) { padding-bottom: 12px; }
.message {
  display: flex; align-items: center; gap: 10px; padding: 4px 4px 4px 8px; border-radius: var(--se-r-lg);
  background: var(--se-surface-2);
}
.message .bub { width: 32px; height: 32px; --mdc-icon-size: 18px; }
.message .text { flex: 1; min-width: 0; overflow-wrap: anywhere; font-size: 0.8125rem; line-height: 1.4; }

.spin { animation: spin 1s linear infinite; }
@keyframes spin { to { transform: rotate(360deg); } }
@media (prefers-reduced-motion: reduce) {
  .spin { animation: none; }
  .bar > i, .sw .track, .sw .track::after, .cb, .pill, .ib, .tab, .game, .disc { transition: none; }
}

/* dialog */
dialog {
  width: min(420px, calc(100vw - 32px)); max-width: calc(100vw - 32px); padding: 0; border: 0;
  border-radius: 28px; overflow: hidden; background: var(--se-card); color: var(--se-text);
  box-shadow: 0 8px 16px -2px rgba(0, 0, 0, 0.25), 0 3px 6px -1px rgba(0, 0, 0, 0.15);
}
dialog::backdrop { background: rgba(0, 0, 0, 0.5); }
dialog.fallback[open] { position: fixed; inset: 0; margin: auto; height: fit-content; z-index: 10; }
.dimg { position: relative; aspect-ratio: 460 / 215; background: var(--se-surface-2); }
.dimg img { position: absolute; inset: 0; width: 100%; height: 100%; object-fit: cover; }
.dimg::after { content: ""; position: absolute; inset: 0; background: linear-gradient(180deg, rgba(0, 0, 0, 0) 55%, var(--se-card) 100%); }
.dbody { padding: 20px; }
.dimg:not([hidden]) + .dbody { padding-top: 4px; }
.dicon { width: 48px; height: 48px; margin-bottom: 8px; position: relative; z-index: 1; border-radius: 50%; background: var(--se-card); display: grid; place-items: center; }
.dimg:not([hidden]) + .dbody .dicon { margin-top: -30px; }
.dbody h2 { margin: 0 0 6px; font-size: 1.25rem; font-weight: 700; line-height: 1.3; overflow-wrap: anywhere; }
.dbody p { margin: 0 0 12px; font-size: 0.875rem; line-height: 1.5; color: var(--se-text2); }
.dwarn {
  display: flex; gap: 8px; align-items: flex-start; padding: 10px 12px; margin-bottom: 16px; border-radius: var(--se-r-lg);
  background: color-mix(in srgb, var(--se-warning) 12%, transparent);
  color: color-mix(in srgb, var(--se-warning) 72%, var(--se-text)); font-size: 0.8125rem; line-height: 1.4; --mdc-icon-size: 18px;
}
.dwarn > span { display: flex; flex-direction: column; gap: 4px; min-width: 0; }
.dacts { display: flex; flex-wrap: wrap; gap: 8px; }
`;

function bubble(tone, mdi, spin) {
  return `<span class="bub ${tone}" aria-hidden="true">${icon(mdi, spin)}</span>`;
}

function pill(view, action, label, mdi, busy, variant, attrs = '') {
  return `<button type="button" class="pill ${variant}" data-action="${action}" data-key="${action}"${attrs}${busyAttr(busy)}>
    ${icon(busy ? 'mdi:loading' : mdi, busy)}<span>${escapeHtml(label)}</span></button>`;
}

function iconButton(view, action, appid, name, label, mdi, variant = '', attrs = '') {
  const key = `${action}:${appid}`;
  const busy = view.busy(key);
  const full = t(view.lang, `${label}_for`, { name });
  return `<button type="button" class="ib ${variant}" data-action="${action}" data-appid="${escapeHtml(appid)}"
    data-name="${escapeHtml(name)}" data-key="${escapeHtml(key)}" aria-label="${escapeHtml(full)}"
    title="${escapeHtml(t(view.lang, label))}"${attrs}${busyAttr(busy)}>${icon(busy ? 'mdi:loading' : mdi, busy)}</button>`;
}

function switchButton(view, action, appid, checked, label, title, { caption = '', attrs = '', small = false } = {}) {
  const key = `${action}:${appid}`;
  return `<button type="button" class="sw${small ? ' small' : ''}" role="switch" aria-checked="${checked ? 'true' : 'false'}"
    data-action="${action}" data-appid="${escapeHtml(appid)}" data-key="${escapeHtml(key)}"${attrs}
    aria-label="${escapeHtml(label)}" title="${escapeHtml(title)}"${busyAttr(view.busy(key))}>
    <span class="track"></span>${caption ? `<span class="cap" aria-hidden="true">${escapeHtml(caption)}</span>` : ''}</button>`;
}

function tags(view, list) {
  return list.map((tag) => `<span class="tag ${tag.tone}">${escapeHtml(t(view.lang, tag.key, tag.vars))}</span>`).join('');
}

function metaLine(tagHtml, parts) {
  const text = parts.filter(Boolean).map(escapeHtml).join(' · ');
  return tagHtml || text ? `<div class="s">${tagHtml}${text}</div>` : '';
}

function hint(text) {
  return `<p class="hint">${escapeHtml(text)}</p>`;
}

// No leading icon: it could not be tapped and only repeated the state, which the tags show
function gameRow(view, list, game, name, metaParts, controls, extraClass = '') {
  const state = rowState(list, game, view.m);
  return `<li class="game${extraClass}">
    <div class="info"><div class="p" title="${escapeHtml(name)}">${escapeHtml(name)}</div>
    ${metaLine(tags(view, state.tags), metaParts)}</div>
    ${controls.length ? `<div class="acts">${controls.join('')}</div>` : ''}</li>`;
}

function canAct(view) {
  return view.m.pcOn || view.config.actions_when_pc_off;
}

function rowActionsFor(view, list, game) {
  const m = view.m;
  return rowActions({ list, game, playing: m.playing, pcOn: m.pcOn, actionsWhenPcOff: view.config.actions_when_pc_off, open: m.open });
}

function checkButton(view) {
  const busy = view.m.checkRunning || view.busy('check');
  return pill(view, 'check', t(view.lang, busy ? 'action_checking' : 'action_check'), 'mdi:refresh', busy, 'quiet');
}

const TILES = {
  styles: TILES_STYLES,

  shell() {
    return `<ha-card>
        <div class="title" hidden></div>
        <div class="body"></div>
        <div class="messages" role="status" aria-live="polite"></div>
      </ha-card>
      <dialog aria-labelledby="dialog-title" aria-describedby="dialog-text dialog-warning"></dialog>`;
  },

  cardSize(config) {
    let size = config.title ? 1 : 0;
    size += 4 * topSections(config).length;
    if (config.sections.some((s) => LIST_SECTIONS.includes(s))) size += 6;
    return Math.max(size, 2);
  },

  parts(view) {
    const { config, m } = view;
    const parts = [];
    for (const section of topSections(config)) {
      if (section === 'status') {
        if (m.current) parts.push(['hero', TILES.hero(view)]);
        parts.push(['status', TILES.status(view)]);
      } else if (section === 'pc') {
        parts.push(['pc', TILES.pc(view)]);
      }
    }
    const tabs = cardTabs(config, m);
    if (tabs.length) {
      parts.push(['tabs', tabs.length > 1 ? TILES.tabBar(view, tabs) : TILES.label(view, view.tab)]);
      parts.push([`panel:${view.tab}`, TILES.panel(view, view.tab, tabs.length > 1)]);
    }
    return parts;
  },

  hero(view) {
    const { lang, locale, m } = view;
    const since = formatSince(m.current.started, locale);
    if (!view.config.show_images) {
      return `<div class="tile now"><div class="trow">${bubble('green', 'mdi:play')}
        <div class="info"><div class="s">${escapeHtml(t(lang, 'now_playing'))}</div>
        <div class="p" title="${escapeHtml(m.current.name)}">${escapeHtml(m.current.name)}</div>
        ${since ? `<div class="s">${escapeHtml(t(lang, 'playing_since', { time: since }))}</div>` : ''}</div></div></div>`;
    }
    return `<div class="hero"><img src="${escapeHtml(m.current.picture)}" alt="" loading="lazy">
      <div class="hero-top"><span class="glass"><span class="dot"></span>${escapeHtml(t(lang, 'now_playing'))}</span>
      ${since ? `<span class="glass">${icon('mdi:timer-outline')}${escapeHtml(t(lang, 'playing_since', { time: since }))}</span>` : ''}</div>
      <div class="hero-text"><div class="hero-name">${escapeHtml(m.current.name)}</div></div></div>`;
  },

  status(view) {
    const { lang, locale, m } = view;
    const parts = [];
    const chips = statusChips(lang, m, locale).map((c) =>
      `<span class="chip ${c.tone}">${icon(c.icon)}${escapeHtml(c.text)}</span>`);
    parts.push(`<div class="chips">${chips.join('')}</div>`);
    const job = m.job;
    if (job.show) parts.push(TILES.job(view));
    if (!m.library) parts.push(hint(t(lang, 'agent_never')));
    if (checkInStatus(view.config, m)) parts.push(`<div class="toolbar">${checkButton(view)}</div>`);
    return `<div class="status">${parts.join('')}</div>`;
  },

  job(view) {
    const { lang, m } = view;
    const job = m.job;
    const lines = [];
    if (job.appid) {
      const name = gameName(lang, m.names, job.appid);
      const isUpdate = !!m.library && m.library.some((g) => g.appid === job.appid);
      const details = [];
      if (job.phase && job.phase !== 'download') details.push(`${t(lang, `phase_${job.phase}`)} ${job.phasePercent} %`);
      else if (job.phase) details.push(t(lang, 'phase_download'));
      if (job.count > 1 && job.position) details.push(t(lang, 'job_position', { position: job.position, count: job.count }));
      lines.push(`<div class="trow">${bubble('blue', 'mdi:download')}
        <div class="info"><div class="p">${escapeHtml(t(lang, isUpdate ? 'job_update' : 'job_install', { name }))}</div>
        ${details.length ? `<div class="s">${details.map(escapeHtml).join(' · ')}</div>` : ''}</div>
        <div class="big">${job.percent} %</div></div>
        <div class="bar" role="progressbar" aria-valuemin="0" aria-valuemax="100" aria-valuenow="${job.percent}"
          aria-label="${escapeHtml(t(lang, 'progress_label', { name }))}"><i style="width:${job.percent}%"></i></div>`);
    } else {
      const text = job.active
        ? t(lang, 'job_starting')
        : (job.job.length ? t(lang, 'job_waiting', { names: job.job.map((id) => gameName(lang, m.names, id)).join(', ') }) : '');
      if (text) {
        lines.push(`<div class="trow">${bubble('blue', job.active ? 'mdi:progress-download' : 'mdi:timer-sand')}
          <div class="info"><div class="p wrap">${escapeHtml(text)}</div></div></div>`);
      }
    }
    if (job.queue.length) {
      const names = job.queue.map((id) => gameName(lang, m.names, id)).join(', ');
      lines.push(`<div class="mini">${icon('mdi:tray-full')}<span>${escapeHtml(t(lang, 'queue', { names }))}</span></div>`);
    }
    return `<div class="tile job">${lines.join('')}</div>`;
  },

  pc(view) {
    const { lang, locale, m } = view;
    const shown = pcActions(m);
    const buttons = ['wake', 'shutdown', 'restart', 'lock', 'close_games'].filter((a) => shown[a]).map((a) => {
      const key = `pc:${a}`;
      const busy = view.busy(key) || (a === 'wake' && view.wakeBusy);
      const label = t(lang, `pc_${a}`);
      const variant = a === 'wake' ? ' primary' : (a === 'lock' ? '' : ' danger');
      return `<button type="button" class="cb${variant}" data-action="pc" data-pc="${a}" data-key="${key}"
        aria-label="${escapeHtml(label)}" title="${escapeHtml(label)}"${busyAttr(busy)}>
        ${icon(busy ? 'mdi:loading' : PC_ICONS[a], busy)}<span aria-hidden="true">${escapeHtml(t(lang, `btn_${a}`))}</span></button>`;
    });
    const factIcons = {
      steam: 'mdi:steam', steam_busy: 'mdi:progress-download', last_input: 'mdi:keyboard-outline', network: 'mdi:lan',
      safe: 'mdi:shield-check-outline', off_at: 'mdi:timer-outline', plugin: 'mdi:puzzle-outline',
    };
    const facts = pcFactItems(lang, m, locale);
    const hold = pcHold(lang, m);
    const open = !!view.details;
    // The status details sit behind a disclosure (closed by default, remembered in the browser);
    // only what keeps the PC from being shut down stays visible, as one line under the state
    const toggle = facts.length
      ? `<button type="button" class="disc" data-action="details" data-key="pc:details" aria-expanded="${open ? 'true' : 'false'}"
        aria-controls="pc-details" aria-label="${escapeHtml(t(lang, 'pc_details_label'))}">
        <span>${escapeHtml(t(lang, 'pc_details'))}</span>${icon(open ? 'mdi:chevron-up' : 'mdi:chevron-down')}</button>`
      : '';
    const inner = [];
    inner.push(`<div class="trow">${bubble(m.pcOn ? 'green' : 'neutral', 'mdi:monitor')}
      <div class="info"><div class="p">${escapeHtml(t(lang, m.pcOn ? 'pc_on' : 'pc_off'))}</div>
      <div class="s">${escapeHtml(t(lang, m.agentOnline ? 'agent_online' : 'agent_offline'))}</div>
      ${hold ? `<div class="s hold">${icon('mdi:alert-outline')}<span>${escapeHtml(hold)}</span></div>` : ''}</div>${toggle}</div>`);
    // While closed only an empty target is emitted (keeps aria-controls valid): the facts change
    // often (network, last input), and rebuilding the part would swallow taps on its buttons
    if (facts.length && !open) inner.push('<div class="stats" id="pc-details" hidden></div>');
    if (facts.length && open) {
      inner.push(`<div class="stats" id="pc-details" role="group" aria-label="${escapeHtml(t(lang, 'pc_details_label'))}">
        ${facts.map((f) => `<div class="stat${f.warn ? ' warn' : ''}">
        ${icon(f.warn && f.key === 'safe' ? 'mdi:alert-outline' : factIcons[f.key])}
        <dl><dt class="k">${escapeHtml(f.label)}</dt><dd class="v">${escapeHtml(f.value)}</dd></dl></div>`).join('')}</div>`);
    }
    if (buttons.length) inner.push(`<div class="feat">${buttons.join('')}</div>`);
    if (m.autoOffKnown) {
      inner.push(`<div class="trow auto-off">${bubble('blue', 'mdi:timer-cog-outline')}
        <div class="info"><div class="p" aria-hidden="true">${escapeHtml(t(lang, 'auto_off'))}</div></div>
        ${switchButton(view, 'auto_off', 'all', m.autoOffOn, t(lang, 'auto_off'), t(lang, 'auto_off'))}</div>`);
    }
    // The forced shut down: apart from the other buttons and less prominent, it does not wait
    if (shown.force_shutdown) {
      const busy = view.busy('pc:force_shutdown');
      inner.push(`<div class="force"><button type="button" class="pill ghost-danger" data-action="pc"
        data-pc="force_shutdown" data-key="pc:force_shutdown"${busyAttr(busy)}>
        ${icon(busy ? 'mdi:loading' : PC_ICONS.force_shutdown, busy)}<span>${escapeHtml(t(lang, 'pc_force_shutdown'))}</span></button>
        <small>${escapeHtml(t(lang, 'force_shutdown_hint'))}</small></div>`);
    }
    return `<section class="pc"><h2 class="lab">${escapeHtml(t(lang, 'section_pc'))}</h2>
      <div class="tile">${inner.join('')}</div></section>`;
  },

  tabBar(view, tabs) {
    const lang = view.lang;
    const buttons = tabs.map((name) => {
      const selected = name === view.tab;
      const count = tabCount(name, view.m);
      const hot = name === 'updates' ? ' hot' : '';
      return `<button type="button" class="tab" role="tab" id="tab-${name}" aria-selected="${selected ? 'true' : 'false'}"
        aria-controls="panel" tabindex="${selected ? '0' : '-1'}" data-action="tab" data-tab="${name}" data-key="tab:${name}"
        title="${escapeHtml(t(lang, `section_${name}`))}">${escapeHtml(t(lang, `tab_${name}`))}${count ? `<b class="${hot.trim()}">${escapeHtml(count)}</b>` : ''}</button>`;
    });
    return `<div class="tabs" role="tablist" aria-label="${escapeHtml(t(lang, 'tabs_label'))}">${buttons.join('')}</div>`;
  },

  label(view, tab) {
    const count = tabCount(tab, view.m);
    return `<h2 class="lab" id="tab-${tab}"><span>${escapeHtml(t(view.lang, `section_${tab}`))}</span>
      ${count ? `<span class="cnt">${escapeHtml(count)}</span>` : ''}</h2>`;
  },

  panel(view, tab, tabbed) {
    const bodies = {
      updates: TILES.updates, installed: TILES.installed, history: TILES.history,
      not_installed: TILES.notInstalled, free_space: TILES.free,
    };
    const role = tabbed ? ' role="tabpanel" tabindex="0"' : ' role="region"';
    return `<div class="panel" id="panel"${role} aria-labelledby="tab-${tab}">${bodies[tab](view)}</div>`;
  },

  updates(view) {
    const { lang, locale, m } = view;
    const toolbar = [];
    if (m.updates.some((g) => !m.open.has(g.appid)) && canAct(view)) {
      toolbar.push(pill(view, 'install_all', t(lang, 'action_install_all'), 'mdi:download-multiple', view.busy('install_all'), 'fill grow'));
    }
    toolbar.push(checkButton(view));
    const rows = m.updates.map((game) => {
      const name = game.name || gameName(lang, m.names, game.appid);
      const actions = rowActionsFor(view, 'updates', game);
      const controls = actions.update ? [iconButton(view, 'update', game.appid, name, 'action_update', 'mdi:update')] : [];
      return gameRow(view, 'updates', game, name, [formatSize(game.size_mb, locale)], controls);
    });
    return `<div class="toolbar">${toolbar.join('')}</div><ul class="list">${rows.join('')}</ul>`;
  },

  installed(view) {
    const { lang, locale, m } = view;
    if (!m.library) return hint(t(lang, 'agent_never'));
    if (!m.library.length) return hint(t(lang, 'no_games'));
    const rows = m.library.map((game) => {
      const name = game.name || gameName(lang, m.names, game.appid);
      const actions = rowActionsFor(view, 'installed', game);
      const meta = [formatSize(game.size_mb, locale)];
      if (game.unavailable) {
        meta.push(t(lang, 'drive_unavailable'));
      } else {
        const date = formatDate(game.last_played, locale);
        meta.push(date ? t(lang, 'last_played', { date }) : t(lang, 'never_played'));
      }
      const controls = [];
      if (actions.autoUpdate) {
        controls.push(switchButton(view, 'auto', game.appid, m.autoUpdate.has(game.appid), t(lang, 'auto_update_for', { name }),
          t(lang, 'auto_update'), { caption: t(lang, 'badge_auto'), attrs: ` data-name="${escapeHtml(name)}"`, small: true }));
      }
      if (actions.launch) controls.push(iconButton(view, 'launch', game.appid, name, 'action_launch', 'mdi:play'));
      if (actions.uninstall) {
        controls.push(iconButton(view, 'uninstall', game.appid, name, 'action_uninstall', 'mdi:delete-outline', 'danger',
          ` data-size="${escapeHtml(game.size_mb)}"`));
      }
      return gameRow(view, 'installed', game, name, meta, controls, game.unavailable ? ' off' : '');
    });
    return `<ul class="list">${rows.join('')}</ul>`;
  },

  history(view) {
    const { lang, locale, m } = view;
    if (!m.history.known) return hint(t(lang, 'history_unknown'));
    if (!m.history.entries.length) return hint(t(lang, 'history_empty'));
    const kinds = {
      installed: ['history_installed', 'green'],
      updated: ['history_updated', 'blue'],
      removed: ['history_removed', 'red'],
    };
    const sources = { ha: 'history_by_ha', steam: 'history_by_steam' };
    const rows = m.history.entries.map((entry) => {
      const name = entry.name || (entry.appid ? gameName(lang, m.names, entry.appid) : '');
      const kind = kinds[entry.kind] || [null, 'neutral'];
      const label = kind[0] ? t(lang, kind[0]) : entry.kind;
      const meta = [formatSince(entry.time, locale)];
      if (entry.kind === 'updated' && entry.oldBuild && entry.newBuild && entry.oldBuild !== entry.newBuild) {
        meta.push(t(lang, 'history_build', { old: entry.oldBuild, new: entry.newBuild }));
      }
      if (sources[entry.source]) meta.push(t(lang, sources[entry.source]));
      const kindTag = label ? `<span class="tag ${kind[1]}">${escapeHtml(label)}</span>` : '';
      return `<li class="game"><div class="info"><div class="p" title="${escapeHtml(name)}">${escapeHtml(name)}</div>
        ${metaLine(kindTag, meta)}</div></li>`;
    });
    return `<ol class="list">${rows.join('')}</ol>`;
  },

  notInstalled(view) {
    const { lang, m } = view;
    if (!m.notInstalled.known) return hint(t(lang, 'no_api_key'));
    const toolbar = m.purchasesKnown
      ? `<div class="tile slim"><div class="trow">${bubble('blue', 'mdi:cart-arrow-down')}
        <div class="info"><div class="p wrap" aria-hidden="true">${escapeHtml(t(lang, 'auto_purchases'))}</div></div>
        ${switchButton(view, 'purchases', 'all', m.purchasesOn, t(lang, 'auto_purchases'), t(lang, 'auto_purchases'))}</div></div>`
      : '';
    if (!m.notInstalled.games.length) return `${toolbar}${hint(t(lang, 'nothing_missing'))}`;
    const rows = m.notInstalled.games.map((game) => {
      const name = game.name || gameName(lang, m.names, game.appid);
      const actions = rowActionsFor(view, 'not_installed', game);
      const controls = actions.install ? [iconButton(view, 'install', game.appid, name, 'action_install', 'mdi:download')] : [];
      return gameRow(view, 'not_installed', game, name, [], controls);
    });
    return `${toolbar}<ul class="list">${rows.join('')}</ul>`;
  },

  free(view) {
    const { lang, locale, m } = view;
    // The agent's free space sensor expires while the PC is off and loses its libraries then
    if (!m.free) return hint(t(lang, m.pcOn ? 'free_unknown' : 'free_pc_off'));
    if (!m.free.libraries.length) {
      return `<div class="tile drive"><div class="trow">${bubble('neutral', 'mdi:harddisk')}
        <div class="info"><div class="p">${escapeHtml(t(lang, 'free_most', { free: formatGb(m.free.free, locale) }))}</div></div></div></div>`;
    }
    return m.free.libraries.map((lib) => {
      const hasTotal = Number.isFinite(lib.total_gb) && lib.total_gb > 0 && Number.isFinite(lib.free_gb);
      const used = hasTotal ? Math.max(0, Math.min(100, Math.round(100 - (lib.free_gb / lib.total_gb) * 100))) : 0;
      const text = hasTotal
        ? t(lang, 'free_of', { free: formatGb(lib.free_gb, locale), total: formatGb(lib.total_gb, locale) })
        : t(lang, 'free_most', { free: formatGb(lib.free_gb, locale) });
      const title = lib.path && lib.path !== lib.label ? ` title="${escapeHtml(lib.path)}"` : '';
      return `<div class="tile drive"${title}><div class="trow">${bubble(used >= 90 ? 'amber' : 'neutral', 'mdi:harddisk')}
        <div class="info"><div class="p">${escapeHtml(lib.label)}</div><div class="s">${escapeHtml(text)}</div></div>
        ${hasTotal ? `<span class="used">${escapeHtml(t(lang, 'used_percent', { percent: used }))}</span>` : ''}</div>
        ${hasTotal ? `<div class="bar thin" aria-hidden="true"><i style="width:${used}%"></i></div>` : ''}</div>`;
    }).join('');
  },

  dialog(view, c) {
    const image = c.image
      ? `<div class="dimg" data-img><img src="${escapeHtml(c.image)}" alt=""></div>`
      : '';
    const warnings = c.warnings.length
      ? `<div id="dialog-warning" class="dwarn">${icon('mdi:alert-outline')}<span>${c.warnings.map((w) => `<span>${escapeHtml(w)}</span>`).join('')}</span></div>`
      : '';
    return `${image}<div class="dbody">
        <div class="dicon" aria-hidden="true">${bubble(c.tone, c.icon)}</div>
        <h2 id="dialog-title">${escapeHtml(c.title)}</h2>
        <p id="dialog-text">${escapeHtml(c.text)}</p>
        ${warnings}
        <div class="dacts">
          <button type="button" class="pill neutral grow" data-dialog="cancel">${escapeHtml(c.cancel)}</button>
          <button type="button" class="pill ${c.okTone} grow" data-dialog="ok">${icon(c.okIcon)}<span>${escapeHtml(c.ok)}</span></button>
        </div></div>`;
  },

  message(view, msg) {
    const look = { success: ['green', 'mdi:check-circle-outline'], error: ['red', 'mdi:alert-circle-outline'], info: ['blue', 'mdi:information-outline'] };
    const [tone, mdi] = look[msg.type] || look.info;
    const label = t(view.lang, 'action_dismiss');
    return `<div class="message ${msg.type}" data-id="${msg.id}">${bubble(tone, mdi)}
      <span class="text">${escapeHtml(msg.text)}</span>
      <button type="button" class="ib plain" data-action="dismiss" data-id="${msg.id}" data-key="dismiss:${msg.id}"
        aria-label="${escapeHtml(label)}" title="${escapeHtml(label)}">${icon('mdi:close')}</button></div>`;
  },
};

/** The styles the card can render. Only "tiles" today; a second style (e.g. "library": artwork grid
 * and a detail sheet) is another object with the members described above, added here and chosen by
 * the option style in normalizeConfig. */
const RENDERERS = { tiles: TILES };

// No option yet: every card renders as tiles. With a second style this becomes
// RENDERERS[config.style] (normalizeConfig validates and defaults it).
function rendererFor(config) {
  return RENDERERS.tiles;
}

// --- custom elements (controller) ------------------------------------------------------------

function defineElements() {
  class SteamEngineCard extends HTMLElement {
    constructor() {
      super();
      this.attachShadow({ mode: 'open' });
      this._config = null;
      this._renderer = RENDERERS.tiles;
      this._hass = null;
      this._ids = null;
      this._idsError = null;
      this._fetching = false;
      this._lastFetch = 0;
      this._seen = new Map();
      this._locale = '';
      this._busy = new Set();
      this._wakeUntil = 0; // see wakeHeld
      this._wakeTimer = null;
      this._messages = [];
      this._messageId = 0;
      this._timers = new Map();
      this._tracked = new Map();
      this._sending = new Set();
      this._confirm = null;
      this._tab = stored(TAB_STORAGE_KEY);
      this._details = detailsOpen(stored(DETAILS_STORAGE_KEY));
      this._built = false;
      this._lastBody = '';
      this._parts = [];
      this._focusKey = '';
      this._model = null;
      this._onNavigate = () => this._dismissDialog();
    }

    static getConfigElement() {
      return document.createElement(EDITOR_TYPE);
    }

    static getStubConfig() {
      return {};
    }

    setConfig(config) {
      this._config = normalizeConfig(config);
      const renderer = rendererFor(this._config);
      if (renderer !== this._renderer) {
        this._renderer = renderer;
        this._built = false; // a different style builds the card again
        this._parts = [];
      }
      this._lastBody = '';
      this._render();
    }

    set hass(hass) {
      this._hass = hass;
      if (!this._ids) {
        this._fetchIds();
        if (!this._built) this._render();
        return;
      }
      if (this._entityMissing()) this._fetchIds();
      if (this._statesChanged()) {
        this._checkTracked();
        this._render();
      }
    }

    get hass() {
      return this._hass;
    }

    // Messages and watched jobs survive a detach (a pop-up that closes); their timers only touch
    // this element's own list. An open confirm dialog does not: it is closed when the card leaves
    // the page or the user navigates (a pop-up closed with the back gesture may only be hidden).
    connectedCallback() {
      window.addEventListener('location-changed', this._onNavigate);
      window.addEventListener('popstate', this._onNavigate);
      if (this._config && this._hass) this._render();
    }

    disconnectedCallback() {
      window.removeEventListener('location-changed', this._onNavigate);
      window.removeEventListener('popstate', this._onNavigate);
      this._dismissDialog();
    }

    getCardSize() {
      return this._config ? this._renderer.cardSize(this._config) : 3;
    }

    getGridOptions() {
      return { columns: 12, min_columns: 6 };
    }

    // --- entity IDs and states -----------------------------------------------------------

    _fetchIds() {
      if (!this._hass || this._fetching) return;
      if (this._lastFetch && Date.now() - this._lastFetch < REFETCH_MS) return;
      this._fetching = true;
      this._lastFetch = Date.now();
      this._hass
        .callWS({ type: `${DOMAIN}/entities` })
        .then((result) => {
          this._ids = result && typeof result === 'object' ? result : { entities: {}, agent: {} };
          this._idsError = null;
          this._seen.clear();
          this._statesChanged();
          this._render();
        })
        .catch((err) => {
          if (!this._ids) {
            this._idsError = err || {};
            this._render();
          }
        })
        .finally(() => {
          this._fetching = false;
        });
    }

    _ownIds() {
      const own = (this._ids && this._ids.entities) || {};
      const agent = (this._ids && this._ids.agent) || {};
      return [
        own.pc, own.updates, own.not_installed, own.download_progress, own.current_game,
        own.auto_install_purchases, own.steam_busy, agent.library, agent.install_status, agent.library_free,
        agent.agent_online, agent.steam_downloading, agent.game_running, agent.restart_button,
        agent.lock_button, own.auto_off_enabled, own.safe_to_shut_down, own.plugin_busy,
        agent.steam_running, agent.last_input, agent.network, agent.history, agent.shutdown_button,
        agent.close_games_button,
      ].filter(Boolean);
    }

    /** An entity of the integration is not in hass.states: it may have been renamed. */
    _entityMissing() {
      const own = (this._ids && this._ids.entities) || {};
      const states = (this._hass && this._hass.states) || {};
      return [own.pc, own.updates, own.not_installed, own.download_progress, own.current_game].some(
        (id) => !id || !states[id],
      );
    }

    /** Remembers the state objects of the card's entities; true when one of them (or the
     * language) changed. Home Assistant replaces a state object on every change. */
    _statesChanged() {
      const states = (this._hass && this._hass.states) || {};
      let changed = false;
      const locale = localeOf(this._hass);
      if (locale !== this._locale) {
        this._locale = locale;
        changed = true;
      }
      const ids = this._ownIds();
      for (const id of ids) {
        if (this._seen.get(id) !== states[id]) {
          this._seen.set(id, states[id]);
          changed = true;
        }
      }
      if (this._seen.size !== ids.length) {
        for (const id of [...this._seen.keys()]) if (!ids.includes(id)) this._seen.delete(id);
      }
      return changed;
    }

    _state(group, key) {
      const id = this._ids && this._ids[group] && this._ids[group][key];
      return id && this._hass ? this._hass.states[id] : undefined;
    }

    get _lang() {
      return languageOf(this._hass);
    }

    /** What the renderer gets: the model and the card's own state, nothing to call. */
    _view() {
      const m = this._model;
      return {
        lang: this._lang,
        locale: this._locale,
        config: this._config,
        m,
        tab: m ? selectedTab(cardTabs(this._config, m), this._tab) : '',
        details: this._details,
        busy: (key) => this._busy.has(key),
        wakeBusy: !!m && wakeHeld(m, this._wakeUntil, Date.now()),
      };
    }

    // --- rendering -----------------------------------------------------------------------

    _build() {
      const root = this.shadowRoot;
      root.innerHTML = `<style>${this._renderer.styles}</style>${this._renderer.shell()}`;
      if (!this._listening) {
        this._listening = true;
        root.addEventListener('click', (ev) => this._onClick(ev));
        root.addEventListener('keydown', (ev) => this._onKeydown(ev));
        // Images that do not load (no header image on the CDN) are hidden, with their frame when
        // they have one (data-img); error does not bubble
        root.addEventListener('error', (ev) => {
          const target = ev.target;
          if (!target || target.tagName !== 'IMG') return;
          const frame = target.closest('[data-img]');
          (frame || target).hidden = true;
        }, true);
      }
      const dialog = root.querySelector('dialog');
      dialog.addEventListener('close', () => {
        // The event comes later: a dialog that was opened again since keeps its request
        if (!dialog.open) this._confirm = null;
      });
      this._parts = [];
      this._lastBody = '';
      this._built = true;
      this._renderMessages();
    }

    _render() {
      if (!this._config || !this._hass) return;
      if (!this._built) this._build();
      const root = this.shadowRoot;
      const title = root.querySelector('.title');
      title.hidden = !this._config.title;
      title.textContent = this._config.title;
      this._renderBody();
      this._renderMessages();
    }

    // The body is one element per part; only parts whose HTML changed are replaced, so a progress
    // tick in the status area does not rebuild (and swallow taps on) the list buttons.
    _renderBody() {
      if (!this._built) return;
      const lang = this._lang;
      let parts; // [key, html of one element]
      if (!this._ids) {
        const text = !this._idsError
          ? t(lang, 'loading')
          : (this._idsError.code === 'not_loaded'
            ? t(lang, 'not_loaded')
            : t(lang, 'load_error', { error: errorText(this._idsError) }));
        parts = [['hint', `<p class="hint">${escapeHtml(text)}</p>`]];
      } else {
        this._model = buildModel(this._hass.states, this._ids);
        if (this._model.pcOn) this._wakeUntil = 0; // a pending wake is done once the PC is on
        parts = this._renderer.parts(this._view()).filter((p) => p[1]);
      }
      const html = parts.map((p) => p[1]).join('');
      if (html === this._lastBody) return;
      this._lastBody = html;
      const body = this.shadowRoot.querySelector('.body');
      const active = this.shadowRoot.activeElement;
      let key = active && active.dataset ? active.dataset.key : '';
      // Focus lost to a control that was busy (disabled) comes back once it is enabled again,
      // unless the user has focused something else in the meantime
      const lost = !document.activeElement || document.activeElement === document.body;
      if (!key && this._focusKey && lost) key = this._focusKey;
      this._focusKey = '';
      const previous = this._parts;
      const nodes = [...body.children];
      const same = previous.length === parts.length && nodes.length === parts.length
        && parts.every((p, i) => p[0] === previous[i][0]);
      if (same) {
        parts.forEach((p, i) => {
          if (p[1] !== previous[i][1]) nodes[i].outerHTML = p[1];
        });
      } else {
        body.innerHTML = html;
      }
      this._parts = parts;
      if (key) {
        const again = body.querySelector(`[data-key="${key}"]`);
        if (again && !again.disabled) again.focus();
        else if (again) this._focusKey = key;
      }
    }

    // The message box is a live region: messages are added and removed one by one, so a screen
    // reader announces only the new one instead of reading all remaining messages again.
    _renderMessages() {
      if (!this._built) return;
      const box = this.shadowRoot.querySelector('.messages');
      const ids = new Set(this._messages.map((msg) => String(msg.id)));
      for (const el of [...box.children]) if (!ids.has(el.dataset.id)) el.remove();
      const shown = new Set([...box.children].map((el) => el.dataset.id));
      const view = this._view();
      for (const msg of this._messages) {
        if (shown.has(String(msg.id))) continue;
        box.insertAdjacentHTML('beforeend', this._renderer.message(view, msg));
      }
    }

    // --- messages and watched jobs -------------------------------------------------------

    _addMessage(type, text, ms = MESSAGE_MS[type]) {
      const id = ++this._messageId;
      this._messages.push({ id, type, text });
      while (this._messages.length > MAX_MESSAGES) this._dropMessage(this._messages[0].id, false);
      if (ms) this._timers.set(id, setTimeout(() => this._dropMessage(id), ms));
      if (this._built) this._renderMessages();
      return id;
    }

    _dropMessage(id, render = true) {
      const timer = this._timers.get(id);
      if (timer) clearTimeout(timer);
      this._timers.delete(id);
      this._messages = this._messages.filter((m) => m.id !== id);
      if (render && this._built) this._renderMessages();
    }

    _checkTracked() {
      if (!this._tracked.size && !this._sending.size) return;
      const lang = this._lang;
      const library = this._state('agent', 'library');
      const status = this._state('agent', 'install_status');
      const now = Date.now();
      // The job may start before the action's answer arrives: note it for the games still being sent
      for (const sending of this._sending) {
        for (const appid of sending.appids) if (jobRunsFor(appid, status)) sending.ran.add(appid);
      }
      for (const [key, tracked] of [...this._tracked]) {
        if (tracked.action !== 'uninstall' && jobRunsFor(tracked.appid, status)) tracked.ran = true;
        const message = completionMessage(lang, tracked, library, status);
        if (message) {
          this._tracked.delete(key);
          this._addMessage(message.type, message.text);
        } else if (now - tracked.since > (tracked.action === 'uninstall' ? UNINSTALL_WATCH_MS : JOB_WATCH_MS)) {
          this._tracked.delete(key);
        }
      }
    }

    // --- actions -------------------------------------------------------------------------

    /** Shows a tab and remembers it in this browser; focus moves along when asked (arrow keys). */
    _selectTab(tab, focus) {
      this._tab = tab;
      store(TAB_STORAGE_KEY, tab);
      this._renderBody();
      if (focus) {
        const button = this.shadowRoot.querySelector(`[data-key="tab:${tab}"]`);
        if (button) button.focus();
      }
    }

    _onKeydown(ev) {
      const target = ev.target && ev.target.closest ? ev.target.closest('[data-action="tab"]') : null;
      if (!target || !this._model) return;
      const next = nextTab(cardTabs(this._config, this._model), target.dataset.tab, ev.key);
      if (!next) return;
      ev.preventDefault();
      this._selectTab(next, true);
    }

    _onClick(ev) {
      const target = ev.target && ev.target.closest ? ev.target.closest('[data-action], [data-dialog]') : null;
      if (!target || target.disabled) return;
      if (target.dataset.dialog) {
        this._closeDialog(target.dataset.dialog === 'ok');
        return;
      }
      const { action, appid, name } = target.dataset;
      const m = this._model;
      switch (action) {
        case 'tab':
          this._selectTab(target.dataset.tab, false);
          break;
        case 'details':
          this._details = !this._details;
          store(DETAILS_STORAGE_KEY, this._details ? '1' : '0');
          this._renderBody();
          break;
        case 'dismiss':
          this._dropMessage(Number(target.dataset.id));
          break;
        case 'uninstall':
        case 'install':
          this._openDialog({ action, appid, name, size: Number(target.dataset.size) || 0 });
          break;
        case 'update':
          this._run(`update:${appid}`, 'update', 'install', { appid }, [{ appid, name }]);
          break;
        case 'launch':
          this._run(`launch:${appid}`, 'launch', 'launch', { appid }, [{ appid, name }]);
          break;
        case 'auto': {
          const enabled = target.getAttribute('aria-checked') !== 'true';
          this._run(`auto:${appid}`, 'auto_update', 'set_auto_update', { appid, enabled }, [{ appid, name }]);
          break;
        }
        case 'install_all': {
          if (!m) return;
          // Exactly the games shown without a job or queue mark at the time of the tap
          const games = m.updates.filter((g) => !m.open.has(g.appid))
            .map((g) => ({ appid: g.appid, name: g.name || gameName(this._lang, m.names, g.appid) }));
          if (!games.length) return;
          this._run('install_all', 'update', 'install', { appid: games.map((g) => g.appid) }, games);
          break;
        }
        case 'check':
          this._run('check', 'check', 'check_updates', {}, []);
          break;
        case 'purchases':
          if (m) this._switchEntity('purchases:all', m.purchasesEntity, target.getAttribute('aria-checked') !== 'true', 'auto_purchases');
          break;
        case 'auto_off':
          if (m) this._switchEntity('auto_off:all', m.autoOffEntity, target.getAttribute('aria-checked') !== 'true', 'auto_off');
          break;
        case 'pc': {
          // Shut down, restart, the forced shut down and close games ask first; wake and lock do not
          const pc = target.dataset.pc;
          if (PC_CONFIRM.includes(pc)) this._openDialog({ action: `pc_${pc}` });
          else this._runPc(pc);
          break;
        }
        default:
          break;
      }
    }

    _openDialog(request) {
      const root = this.shadowRoot;
      const dialog = root.querySelector('dialog');
      this._confirm = request; // the app ID and name of the row tapped, whatever the list does next
      const content = confirmContent(this._lang, request, this._model, this._config, this._locale);
      dialog.innerHTML = this._renderer.dialog(this._view(), content);
      if (typeof dialog.showModal === 'function') {
        // A dialog left open without being modal (its card was detached meanwhile) is reopened modal
        if (dialog.open) dialog.close();
        dialog.showModal();
      } else {
        dialog.classList.add('fallback');
        dialog.setAttribute('open', '');
      }
      const cancel = dialog.querySelector('[data-dialog="cancel"]');
      if (cancel) cancel.focus();
    }

    /** Closes an open confirm dialog without running its action. */
    _dismissDialog() {
      if (!this._built) return;
      if (this.shadowRoot.querySelector('dialog').hasAttribute('open')) this._closeDialog(false);
    }

    _closeDialog(confirmed) {
      const request = this._confirm;
      const dialog = this.shadowRoot.querySelector('dialog');
      if (typeof dialog.close === 'function' && dialog.open) dialog.close();
      else dialog.removeAttribute('open');
      this._confirm = null;
      if (!confirmed || !request) return;
      const pc = pcDialogAction(request.action);
      if (pc) {
        this._runPc(pc);
        return;
      }
      const games = [{ appid: request.appid, name: request.name }];
      if (request.action === 'uninstall') {
        this._run(`uninstall:${request.appid}`, 'uninstall', 'uninstall', { appid: request.appid }, games);
      } else {
        this._run(`install:${request.appid}`, 'install', 'install', { appid: request.appid }, games);
      }
    }

    async _run(key, action, service, data, games) {
      if (this._busy.has(key) || !this._hass) return;
      const lang = this._lang;
      const name = games.map((g) => g.name).join(', ');
      this._busy.add(key);
      this._lastBody = '';
      this._renderBody();
      let waking = 0;
      if (this._model && !this._model.pcOn && ['install', 'update', 'uninstall', 'launch'].includes(action)) {
        waking = this._addMessage('info', t(lang, 'msg_waking', { name }), 0);
      }
      const mark = statusSignature(this._state('agent', 'install_status'));
      const sending = { appids: games.map((g) => g.appid), ran: new Set() };
      if (action === 'install' || action === 'update') this._sending.add(sending);
      try {
        const result = await this._hass.callWS({
          type: 'call_service',
          domain: DOMAIN,
          service,
          service_data: data,
          return_response: true,
        });
        const message = responseMessage(lang, action, name, result ? result.response : undefined);
        if (message) {
          this._addMessage(message.type, message.text);
          if (message.track) {
            for (const game of games) {
              this._tracked.set(`${action}:${game.appid}`, {
                action, appid: game.appid, name: game.name, mark, ran: sending.ran.has(game.appid), since: Date.now(),
              });
            }
          }
        }
      } catch (err) {
        this._addMessage('error', t(lang, 'msg_error', { name: name || t(lang, 'card_name'), error: errorText(err) }));
      } finally {
        this._sending.delete(sending);
        if (waking) this._dropMessage(waking);
        this._busy.delete(key);
        this._lastBody = '';
        this._renderBody();
        this._checkTracked();
      }
    }

    /** A PC action: wake, shutdown, restart, lock, close_games or force_shutdown. The switch and
     * button services answer nothing, so the call is made without return_response; a refused shut
     * down (the PC switch's, not the forced one) comes back as an error that
     * names the reason. The button must still be shown by the current states (a confirm dialog may
     * have stayed open while the agent went offline), and a wake is held until the PC is on. */
    async _runPc(action) {
      const key = `pc:${action}`;
      if (this._busy.has(key) || !this._hass || !this._ids) return;
      const m = buildModel(this._hass.states, this._ids);
      if (!pcActions(m)[action]) return;
      if (action === 'wake' && wakeHeld(m, this._wakeUntil, Date.now())) return;
      const call = pcServiceCall(action, m);
      if (!call) return;
      const lang = this._lang;
      this._busy.add(key);
      this._lastBody = '';
      this._renderBody();
      try {
        await this._hass.callWS({ type: 'call_service', ...call });
        if (action === 'wake') this._holdWake();
        this._addMessage(action === 'wake' ? 'info' : 'success', t(lang, `msg_pc_${action}`));
      } catch (err) {
        this._addMessage('error', t(lang, 'msg_error', { name: t(lang, `pc_${action}`), error: errorText(err) }));
      } finally {
        this._busy.delete(key);
        this._lastBody = '';
        this._renderBody();
      }
    }

    /** Keeps the wake button busy after a wake was sent (wakeHeld); the PC switch turning on hides
     * it, the timer frees it again if the PC never comes on. */
    _holdWake() {
      this._wakeUntil = Date.now() + WAKE_HOLD_MS;
      if (this._wakeTimer) clearTimeout(this._wakeTimer);
      this._wakeTimer = setTimeout(() => {
        this._wakeTimer = null;
        if (!this._built || !this._hass || !this._ids) return;
        this._lastBody = '';
        this._renderBody();
      }, WAKE_HOLD_MS + 100);
    }

    /** Switches one of the integration's own switches (new purchases, auto off); the switch shows
     * the new state once Home Assistant reports it. */
    async _switchEntity(key, entityId, on, labelKey) {
      if (!entityId || !this._hass || this._busy.has(key)) return;
      this._busy.add(key);
      this._lastBody = '';
      this._renderBody();
      try {
        await this._hass.callWS({
          type: 'call_service',
          domain: 'switch',
          service: on ? 'turn_on' : 'turn_off',
          target: { entity_id: entityId },
        });
      } catch (err) {
        this._addMessage('error', t(this._lang, 'msg_error', { name: t(this._lang, labelKey), error: errorText(err) }));
      } finally {
        this._busy.delete(key);
        this._lastBody = '';
        this._renderBody();
      }
    }
  }

  // The editor: title, game images and actions while the PC is off. sections stays a YAML option
  // (collapsed is deprecated and ignored). Uses ha-form when the frontend has it, plain inputs otherwise.
  const EDITOR_FIELDS = ['title', 'show_images', 'actions_when_pc_off'];

  class SteamEngineCardEditor extends HTMLElement {
    constructor() {
      super();
      this.attachShadow({ mode: 'open' });
      this._config = null;
      this._hass = null;
      this._form = null;
      this._waiting = false;
    }

    setConfig(config) {
      this._config = { ...(config || {}) };
      this._render();
    }

    set hass(hass) {
      this._hass = hass;
      if (this._form) this._form.hass = hass;
      else this._render();
    }

    _data() {
      const c = this._config || {};
      return {
        title: c.title === undefined || c.title === null ? '' : String(c.title),
        show_images: c.show_images !== false,
        actions_when_pc_off: c.actions_when_pc_off !== false,
      };
    }

    _render() {
      if (!this._config) return;
      const lang = languageOf(this._hass);
      const data = this._data();
      if (typeof customElements !== 'undefined' && customElements.get('ha-form')) {
        if (!this._form) {
          this.shadowRoot.innerHTML = '';
          this._form = document.createElement('ha-form');
          this._form.addEventListener('value-changed', (ev) => this._changed(ev.detail && ev.detail.value));
          this.shadowRoot.appendChild(this._form);
        }
        this._form.hass = this._hass;
        this._form.schema = [
          { name: 'title', selector: { text: {} } },
          { name: 'show_images', selector: { boolean: {} } },
          { name: 'actions_when_pc_off', selector: { boolean: {} } },
        ];
        this._form.computeLabel = (field) => t(languageOf(this._hass), `editor_${field.name}`);
        this._form.data = data;
        return;
      }
      if (!this._waiting && typeof customElements !== 'undefined') {
        this._waiting = true;
        customElements.whenDefined('ha-form').then(() => this._render());
      }
      this.shadowRoot.innerHTML = `
        <style>
          label { display: flex; align-items: center; gap: 12px; min-height: 44px; color: var(--primary-text-color); }
          input[type="text"] { flex: 1; min-height: 36px; font: inherit; padding: 4px 8px; }
          input[type="checkbox"] { width: 20px; height: 20px; }
        </style>
        <label>${escapeHtml(t(lang, 'editor_title'))}
          <input type="text" name="title" value="${escapeHtml(data.title)}"></label>
        <label><input type="checkbox" name="show_images"${data.show_images ? ' checked' : ''}>
          ${escapeHtml(t(lang, 'editor_show_images'))}</label>
        <label><input type="checkbox" name="actions_when_pc_off"${data.actions_when_pc_off ? ' checked' : ''}>
          ${escapeHtml(t(lang, 'editor_actions_when_pc_off'))}</label>`;
      this.shadowRoot.querySelectorAll('input').forEach((input) => {
        input.addEventListener('change', () => {
          const value = {};
          this.shadowRoot.querySelectorAll('input').forEach((i) => {
            value[i.name] = i.type === 'checkbox' ? i.checked : i.value;
          });
          this._changed(value);
        });
      });
    }

    _changed(value) {
      if (!value || !this._config) return;
      const config = { ...this._config };
      for (const field of EDITOR_FIELDS) {
        if (!(field in value)) continue;
        if (field === 'title') {
          const title = String(value.title || '').trim();
          if (title) config.title = String(value.title);
          else delete config.title;
        } else if (value[field] === false) {
          config[field] = false;
        } else {
          delete config[field]; // on is the default
        }
      }
      this._config = config;
      this.dispatchEvent(new CustomEvent('config-changed', { detail: { config }, bubbles: true, composed: true }));
    }
  }

  if (!customElements.get(CARD_TYPE)) customElements.define(CARD_TYPE, SteamEngineCard);
  if (!customElements.get(EDITOR_TYPE)) customElements.define(EDITOR_TYPE, SteamEngineCardEditor);
}

if (typeof customElements !== 'undefined' && typeof HTMLElement !== 'undefined') {
  defineElements();
  if (typeof window !== 'undefined') {
    window.customCards = window.customCards || [];
    if (!window.customCards.some((c) => c && c.type === CARD_TYPE)) {
      const lang = typeof navigator !== 'undefined' && /^de\b/i.test(navigator.language || '') ? 'de' : 'en';
      window.customCards.push({
        type: CARD_TYPE,
        name: t(lang, 'card_name'),
        description: t(lang, 'card_description'),
        preview: true,
        documentationURL: 'https://github.com/dust51490-spec/steam-engine',
      });
    }
  }
}
