"""Push texts in the language of Home Assistant. German and English so far; every other
language gets English.

Keys ending in _one / _other are picked by a count (Texts.n).
"""

from __future__ import annotations

from typing import Any

from homeassistant.core import HomeAssistant

TEXTS: dict[str, dict[str, str]] = {
    "en": {
        # notification channels (Android); changing them creates a new channel on the phone
        "channel_pc": "PC",
        "channel_steam": "Steam",
        "button_view": "View",
        "button_back": "Back",
        # PC power
        "minutes_one_hour": "an hour",
        "minutes_hours": "{hours} hours",
        "minutes_minutes": "{minutes} minutes",
        "auto_off_title": "PC",
        "auto_off_message": "The PC was idle for {idle}+ min, quiet for {quiet} min and nothing is downloading – "
        "shutting it down now.",
        "idle_title": "PC idle",
        "idle_message": "The PC has been idle for {duration}. Shut it down?",
        "idle_button": "Shut down",
        "reminder_title": "Auto off is still switched off",
        "reminder_message": "Auto off for the PC has been switched off for more than {hours} hours. "
        "Download done? Then it can be switched on again.",
        "reminder_button": "Switch on again",
        "lock_steam": "Steam is downloading or installing",
        "lock_plugin": "Busy: {names}",
        "lock_title": "PC stays on",
        "lock_message": "{reason} – the PC was not shut down. To force it, use the PC's shut down button.",
        # Steam jobs
        "game_fallback": "Game {appid}",
        "uninstall_failed_title": "Steam: uninstall failed",
        "launch_failed_title": "Steam: game not started",
        "agent_unreachable": "The Steam agent on the PC cannot be reached.",
        "started_update_one": "Update starting",
        "started_update_other": "{count} updates starting",
        "started_install_one": "Installation starting",
        "started_install_other": "{count} installations starting",
        "started_mixed": "{count} jobs starting",
        "progress_update": "Update running · {pct} %",
        "progress_install": "Installation running · {pct} %",
        "progress_position": " · game {position} of {count}",
        "no_space_item": "{name} (needs {needed} GB, {free} GB free on {drive})",
        "done_failed_one": "{count} job failed",
        "done_failed_other": "{count} jobs failed",
        "done_no_space": "not enough space",
        "done_install_one": "Installation done",
        "done_install_other": "{count} installations done",
        "done_update_one": "Update done",
        "done_update_other": "{count} updates done",
        "done_mixed": "{count} jobs done",
        "done_installed_one": "{names} is installed and ready to play.",
        "done_installed_other": "{names} are installed and ready to play.",
        "done_updated_one": "{names} is up to date.",
        "done_updated_other": "{names} are up to date.",
        "done_failed_list": "Failed: {names}.",
        "name_reason": "{name} ({reason})",
        "done_in_client_title": "already running in the Steam client",
        "done_in_client": "Already running in the Steam client: {names}.",
        "done_game_running": "not started, a game is running",
        "done_game_running_list": "Not started because a game was running: {names}. Starts by itself when the game is closed.",
        "done_no_space_list": "Not enough space: {items}.",
        "played_last": "last played {date}",
        "played_never": "never played",
        "suggest_item": "{name} ({size} GB, {played})",
        "suggest": "Removing one of these games on {drive} frees enough for {name}: {items}.",
        "suggest_none": "Removing one game on {drive} does not free enough for {name} ({missing} GB missing).",
        "suggest_later": "No game on {drive} can be suggested for removal right now ({missing} GB missing for {name}).",
        # the push "not enough space" and the pushes its buttons lead to (no_space.py)
        "no_space_title": "Steam: not enough space on {drive}",
        "no_space_update_title": "Steam: no space for the update on {drive}",
        "no_space_install": "{name} needs {needed} GB (with reserve), {free} GB are free.",
        "no_space_update": "{name}: {missing} GB missing for the update (needs {needed} GB with reserve, "
        "{free} GB free). The game stays installed.",
        "no_space_others": "Not enough space for these either: {names}.",
        "no_space_gone": "This push about {name} is out of date (installed or sent again meanwhile, or "
        "Home Assistant was restarted). See the card.",
        "no_space_gone_kept": " {game} was not deleted.",
        "fits_on": "Fits on: {drives}.",
        "drive_free": "{drive} with {free} GB free",
        "button_room": "Free up space",
        "button_other": "Other drive",
        "room_title": "Steam: free up space on {drive}",
        "room_tap": " Tap a game to delete it (asks first).",
        "other_title": "Steam: other drive for {name}",
        "other_message": "{name} needs {needed} GB with reserve and fits on: {drives}. Tap a drive to install "
        "it there.",
        "other_none": "{name} fits on no other drive right now.",
        "uninstall_then_install": " Then {name} will be installed on {drive}.",
        "uninstall_then_update": " Then {name} will be updated.",
        "uninstalled_then_install": " {name} is being installed now.",
        "uninstalled_then_update": " {name} is being updated now.",
        "room_failed_install": "{name} is not installed: removing {game} failed ({reason}).",
        "room_failed_update": "{name} is not updated: removing {game} failed ({reason}).",
        "still_no_space_title": "Steam: still not enough space",
        "still_no_space": "{missing} GB are still missing on {drive} for {name}.",
        # a new purchase sent to the overflow drive (steam_jobs.py): the result of that try, and the
        # push "not enough space" when it found no space there either
        "done_overflow_no_space": "{name} is installed on {drive}, there was no space on {full} (overflow drive).",
        "done_overflow_default_no_space": "{name} is installed on {drive}, there was no space on the default "
        "drive (overflow drive).",
        "done_overflow_unavailable": "{name} is installed on {drive}, {full} was not available (overflow drive).",
        "done_overflow_default_unavailable": "{name} is installed on {drive}, the default drive was not "
        "available (overflow drive).",
        "overflow_tried_no_space": "It went to the overflow drive as there was no space on {full}.",
        "overflow_tried_default_no_space": "It went to the overflow drive as there was no space on the default drive.",
        "overflow_tried_unavailable": "It went to the overflow drive as {full} was not available.",
        "overflow_tried_default_unavailable": "It went to the overflow drive as the default drive was not available.",
        # the result of that try when it did not end with the game installed
        "overflow_note_no_space": "{name} went to {drive} (overflow drive) as there was no space on {full}.",
        "overflow_note_default_no_space": "{name} went to {drive} (overflow drive) as there was no space on the "
        "default drive.",
        "overflow_note_unavailable": "{name} went to {drive} (overflow drive) as {full} was not available.",
        "overflow_note_default_unavailable": "{name} went to {drive} (overflow drive) as the default drive was not "
        "available.",
        # the choice of the overflow drive in the settings (config_flow.py)
        "drive_option_free": "{free} GB free",
        "drive_option_new": "new library",
        "drive_option_default": "default library, no effect",
        "drive_option_missing": "not reported now",
        "done_all": "All jobs done.",
        "aborted_title": "Steam download aborted",
        "aborted_message": "The Steam job was interrupted (the PC was off or the script was stopped).",
        "aborted_open": " Still open: {ids}. The job continues by itself once the PC is on.",
        "stall_package": "package {position} of {count}",
        "stalled_title": "Steam download stuck",
        "stalled_message": "Stuck {phase}at {pct} % ({package}) for {minutes} minutes. ",
        "stalled_phase_verify": "while verifying ",
        "stalled_phase_commit": "while committing ",
        "stalled_phase_prepare": "while preparing ",
        "stalled_rest": "The PC stays on for {minutes} more minutes.",
        "stalled_free": "Auto off is free again now.",
        "uninstalled_title": "Steam: uninstalled",
        "uninstalled_message": "{name} was removed.",
        "uninstalled_free": " Free on the drive: {free} GB.",
        "reason_invalid_appid": "invalid app ID",
        "reason_job_running": "a Steam job is running",
        "reason_not_installed": "not installed",
        "reason_drive_unavailable": "the drive of its library is not available",
        "reason_library_unreadable": "the list of Steam libraries could not be read",
        "reason_steam_busy": "Steam is working on the game right now",
        "reason_unexpected_folder": "unexpected install folder",
        "reason_game_running": "a game is running",
        "reason_steam_did_not_exit": "the Steam client did not exit",
        "reason_delete_failed": "deleting failed",
        "reason_unexpected_error": "an unexpected error",
        # HA side: an uninstall that did not go out (steam_jobs.async_uninstall)
        "reason_agent_offline": "the Steam agent cannot be reached",
        "reason_publish_failed": "the command could not be sent",
        # reason_code of install.ps1 (PROTOCOL.md); job_running, steam_busy, game_running,
        # drive_unavailable and steam_did_not_exit as above
        "reason_settings_unreadable": "settings.psd1 on the PC cannot be read",
        "reason_not_a_library": "the folder of the Steam library on the drive is missing",
        "reason_install_folder_unknown": "no game info from api.steamcmd.net",
        "reason_no_space": "not enough space",
        "reason_manifest_not_written": "the Steam manifest could not be written",
        "reason_drive_not_suitable": "the drive cannot take a new Steam library (it must be a fixed NTFS drive without a SteamLibrary folder in use)",
        "reason_library_not_created": "the new Steam library could not be set up, the old library list was kept",
        "reason_library_config_lost": "Steam lost its list of libraries, the old list was put back",
        "reason_steam_not_logged_on": "the Steam client did not sign in",
        "reason_not_installed_after": "Steam finished without installing it",
        "reason_steam_error": "Steam reported an error",
        "reason_download_not_started": "Steam did not start the download",
        "reason_steam_not_running": "the Steam client is not running",
        "reason_no_progress": "no progress any more",
        "reason_job_failed": "the job stopped unexpectedly",
        "uninstall_ask_title": "Really uninstall?",
        "uninstall_ask_message": "{game} will be deleted from the PC.",
        "uninstall_yes": "Yes, delete",
        "uninstall_no": "Cancel",
        "install_all_title": "Steam is starting",
        "install_all_message_one": "{count} update queued.",
        "install_all_message_other": "{count} updates queued.",
        "install_all_nothing": "Nothing to install: the updates are already in a job or done.",
        "install_failed_title": "Steam: job not started",
        "install_pending": " The job starts once the agent reports.",
        "agent_silent_title": "Steam Engine is not reporting",
        "agent_silent_message": "The PC is on, but the Steam agent sends nothing. Steam jobs and the download "
        "protection on shutdown are limited. Check the scheduled task \"Steam Engine Agent\".",
        "updates_title_one": "{count} Steam update",
        "updates_title_other": "{count} Steam updates",
        "updates_auto_one": " · {count} runs automatically",
        "updates_auto_other": " · {count} run automatically",
        "updates_auto_deferred_one": " · {count} runs automatically at {time}",
        "updates_auto_deferred_other": " · {count} run automatically at {time}",
        "updates_install_all": "Install all",
        # new purchases
        "purchase_title": "Steam: new purchase",
        "purchase_auto": "{names} will be installed automatically. The PC is switched on for it if needed.",
        "purchase_auto_deferred": "{names} will be installed automatically at {time}, when the active hours "
        "begin. The PC is switched on for it if needed.",
        "purchase_manual": "{names} — not installed yet.",
        "purchase_install_on": "Install on {pc}",
    },
    "de": {
        "channel_pc": "PC",
        "channel_steam": "Steam",
        "button_view": "Ansehen",
        "button_back": "Zurück",
        "minutes_one_hour": "einer Stunde",
        "minutes_hours": "{hours} Stunden",
        "minutes_minutes": "{minutes} Minuten",
        "auto_off_title": "PC",
        "auto_off_message": "Der PC war {idle}+ Min. im Leerlauf, {quiet} Min. ununterbrochen ruhig, "
        "kein Download aktiv – wird jetzt heruntergefahren.",
        "idle_title": "PC im Leerlauf",
        "idle_message": "Der PC ist seit {duration} im Leerlauf. Soll er heruntergefahren werden?",
        "idle_button": "Herunterfahren",
        "reminder_title": "Abschaltautomatik ist noch aus",
        "reminder_message": "Die automatische Abschaltung des PCs ist seit über {hours} Stunden "
        "deaktiviert. Download durch? Dann darf sie wieder an.",
        "reminder_button": "Wieder einschalten",
        "lock_steam": "Steam lädt oder installiert gerade",
        "lock_plugin": "Belegt: {names}",
        "lock_title": "PC bleibt an",
        "lock_message": "{reason} – der PC wurde nicht heruntergefahren. "
        "Zum Erzwingen den Herunterfahren-Knopf des PCs benutzen.",
        "game_fallback": "Spiel {appid}",
        "uninstall_failed_title": "Steam: Deinstallation fehlgeschlagen",
        "launch_failed_title": "Steam: Spiel nicht gestartet",
        "agent_unreachable": "Der Steam-Agent auf dem PC ist nicht erreichbar.",
        "started_update_one": "Update startet",
        "started_update_other": "{count} Updates starten",
        "started_install_one": "Installation startet",
        "started_install_other": "{count} Installationen starten",
        "started_mixed": "{count} Aufträge starten",
        "progress_update": "Update läuft · {pct} %",
        "progress_install": "Installation läuft · {pct} %",
        "progress_position": " · Spiel {position} von {count}",
        "no_space_item": "{name} (braucht {needed} GB, frei {free} GB auf {drive})",
        "done_failed_one": "{count} Auftrag fehlgeschlagen",
        "done_failed_other": "{count} Aufträge fehlgeschlagen",
        "done_no_space": "zu wenig Speicher",
        "done_install_one": "Installation fertig",
        "done_install_other": "{count} Installationen fertig",
        "done_update_one": "Update fertig",
        "done_update_other": "{count} Updates fertig",
        "done_mixed": "{count} Aufträge fertig",
        "done_installed_one": "{names} ist installiert und spielbereit.",
        "done_installed_other": "{names} sind installiert und spielbereit.",
        "done_updated_one": "{names} ist auf dem neuesten Stand.",
        "done_updated_other": "{names} sind auf dem neuesten Stand.",
        "done_failed_list": "Fehlgeschlagen: {names}.",
        "name_reason": "{name} ({reason})",
        "done_in_client_title": "läuft schon im Steam-Client",
        "done_in_client": "Läuft schon im Steam-Client: {names}.",
        "done_game_running": "nicht gestartet, ein Spiel läuft",
        "done_game_running_list": "Nicht gestartet, weil gerade ein Spiel lief: {names}. Startet von selbst, sobald das Spiel beendet ist.",
        "done_no_space_list": "Zu wenig Speicher: {items}.",
        "played_last": "zuletzt {date}",
        "played_never": "nie gespielt",
        "suggest_item": "{name} ({size} GB, {played})",
        "suggest": "Auf {drive} reicht für {name} das Löschen eines dieser Spiele: {items}.",
        "suggest_none": "Auf {drive} reicht das Löschen eines einzelnen Spiels für {name} nicht (fehlen {missing} GB).",
        "suggest_later": "Gerade lässt sich kein Spiel auf {drive} zum Löschen vorschlagen (für {name} fehlen {missing} GB).",
        "no_space_title": "Steam: Kein Platz auf {drive}",
        "no_space_update_title": "Steam: Kein Platz für das Update auf {drive}",
        "no_space_install": "{name} braucht {needed} GB (mit Reserve), frei sind {free} GB.",
        "no_space_update": "{name}: Für das Update fehlen {missing} GB (braucht {needed} GB mit Reserve, "
        "frei {free} GB). Das Spiel bleibt installiert.",
        "no_space_others": "Ebenfalls kein Platz für: {names}.",
        "no_space_gone": "Diese Push-Nachricht zu {name} ist veraltet (inzwischen installiert oder erneut "
        "gesendet, oder Home Assistant wurde neu gestartet). Siehe Karte.",
        "no_space_gone_kept": " {game} wurde nicht gelöscht.",
        "fits_on": "Passt auf: {drives}.",
        "drive_free": "{drive} mit {free} GB frei",
        "button_room": "Platz schaffen",
        "button_other": "Andere Platte",
        "room_title": "Steam: Platz schaffen auf {drive}",
        "room_tap": " Spiel antippen = löschen (mit Rückfrage).",
        "other_title": "Steam: Andere Platte für {name}",
        "other_message": "{name} braucht {needed} GB mit Reserve und passt auf: {drives}. Platte antippen = "
        "dort installieren.",
        "other_none": "{name} passt gerade auf keine andere Platte.",
        "uninstall_then_install": " Danach wird {name} auf {drive} installiert.",
        "uninstall_then_update": " Danach wird {name} aktualisiert.",
        "uninstalled_then_install": " {name} wird jetzt installiert.",
        "uninstalled_then_update": " {name} wird jetzt aktualisiert.",
        "room_failed_install": "{name} wird nicht installiert: Löschen von {game} ist fehlgeschlagen ({reason}).",
        "room_failed_update": "{name} wird nicht aktualisiert: Löschen von {game} ist fehlgeschlagen ({reason}).",
        "still_no_space_title": "Steam: immer noch zu wenig Platz",
        "still_no_space": "Auf {drive} fehlen für {name} noch {missing} GB.",
        "done_overflow_no_space": "{name} ist auf {drive} installiert, auf {full} war kein Platz (Overflow-Platte).",
        "done_overflow_default_no_space": "{name} ist auf {drive} installiert, auf der Standard-Platte war kein "
        "Platz (Overflow-Platte).",
        "done_overflow_unavailable": "{name} ist auf {drive} installiert, {full} war nicht verfügbar (Overflow-Platte).",
        "done_overflow_default_unavailable": "{name} ist auf {drive} installiert, die Standard-Platte war nicht "
        "verfügbar (Overflow-Platte).",
        "overflow_tried_no_space": "Es sollte auf die Overflow-Platte, weil auf {full} kein Platz war.",
        "overflow_tried_default_no_space": "Es sollte auf die Overflow-Platte, weil auf der Standard-Platte kein Platz war.",
        "overflow_tried_unavailable": "Es sollte auf die Overflow-Platte, weil {full} nicht verfügbar war.",
        "overflow_tried_default_unavailable": "Es sollte auf die Overflow-Platte, weil die Standard-Platte nicht "
        "verfügbar war.",
        "overflow_note_no_space": "{name} sollte auf {drive} (Overflow-Platte), weil auf {full} kein Platz war.",
        "overflow_note_default_no_space": "{name} sollte auf {drive} (Overflow-Platte), weil auf der Standard-Platte "
        "kein Platz war.",
        "overflow_note_unavailable": "{name} sollte auf {drive} (Overflow-Platte), weil {full} nicht verfügbar war.",
        "overflow_note_default_unavailable": "{name} sollte auf {drive} (Overflow-Platte), weil die Standard-Platte "
        "nicht verfügbar war.",
        "drive_option_free": "{free} GB frei",
        "drive_option_new": "neue Bibliothek",
        "drive_option_default": "Standard-Bibliothek, ohne Wirkung",
        "drive_option_missing": "gerade nicht gemeldet",
        "done_all": "Alle Aufträge abgearbeitet.",
        "aborted_title": "Steam-Download abgebrochen",
        "aborted_message": "Der Steam-Auftrag wurde unterbrochen (der PC war aus oder das Skript wurde beendet).",
        "aborted_open": " Noch offen: {ids}. Der Auftrag wird von selbst fortgesetzt, sobald der PC an ist.",
        "stall_package": "Paket {position} von {count}",
        "stalled_title": "Steam-Download hängt",
        "stalled_message": "Seit {minutes} Minuten {phase}bei {pct} % ({package}). ",
        "stalled_phase_verify": "beim Prüfen ",
        "stalled_phase_commit": "beim Übernehmen ",
        "stalled_phase_prepare": "beim Vorbereiten ",
        "stalled_rest": "Der PC bleibt noch {minutes} Minuten an.",
        "stalled_free": "Die Abschaltautomatik ist jetzt wieder frei.",
        "uninstalled_title": "Steam: Deinstalliert",
        "uninstalled_message": "{name} wurde entfernt.",
        "uninstalled_free": " Frei auf dem Laufwerk: {free} GB.",
        "reason_invalid_appid": "ungültige App-ID",
        "reason_job_running": "es läuft gerade ein Steam-Auftrag",
        "reason_not_installed": "nicht installiert",
        "reason_drive_unavailable": "das Laufwerk seiner Bibliothek ist nicht verfügbar",
        "reason_library_unreadable": "die Liste der Steam-Bibliotheken war nicht lesbar",
        "reason_steam_busy": "Steam bearbeitet das Spiel gerade",
        "reason_unexpected_folder": "unerwarteter Installationsordner",
        "reason_game_running": "es läuft gerade ein Spiel",
        "reason_steam_did_not_exit": "der Steam-Client hat sich nicht beendet",
        "reason_delete_failed": "Löschen fehlgeschlagen",
        "reason_unexpected_error": "unerwarteter Fehler",
        "reason_agent_offline": "der Steam-Agent ist nicht erreichbar",
        "reason_publish_failed": "der Befehl konnte nicht gesendet werden",
        "reason_settings_unreadable": "settings.psd1 auf dem PC ist nicht lesbar",
        "reason_not_a_library": "der Ordner der Steam-Bibliothek auf dem Laufwerk fehlt",
        "reason_install_folder_unknown": "keine Spielinfos von api.steamcmd.net",
        "reason_no_space": "zu wenig Speicher",
        "reason_manifest_not_written": "das Steam-Manifest konnte nicht geschrieben werden",
        "reason_drive_not_suitable": "auf dem Laufwerk geht keine neue Steam-Bibliothek (es muss ein festes NTFS-Laufwerk ohne belegten Ordner SteamLibrary sein)",
        "reason_library_not_created": "die neue Steam-Bibliothek ließ sich nicht einrichten, die alte Bibliotheksliste bleibt",
        "reason_library_config_lost": "Steam hat seine Bibliotheksliste verloren, die alte Liste wurde zurückgeschrieben",
        "reason_steam_not_logged_on": "der Steam-Client hat sich nicht angemeldet",
        "reason_not_installed_after": "Steam ist fertig, das Spiel aber nicht installiert",
        "reason_steam_error": "Steam meldet einen Fehler",
        "reason_download_not_started": "Steam hat den Download nicht gestartet",
        "reason_steam_not_running": "der Steam-Client läuft nicht",
        "reason_no_progress": "kein Fortschritt mehr",
        "reason_job_failed": "der Auftrag ist unerwartet abgebrochen",
        "uninstall_ask_title": "Wirklich deinstallieren?",
        "uninstall_ask_message": "{game} wird vom PC gelöscht.",
        "uninstall_yes": "Ja, löschen",
        "uninstall_no": "Abbrechen",
        "install_all_title": "Steam legt los",
        "install_all_message_one": "{count} Update in der Warteschlange.",
        "install_all_message_other": "{count} Updates in der Warteschlange.",
        "install_all_nothing": "Nichts zu installieren: Die Updates laufen schon oder sind fertig.",
        "install_failed_title": "Steam: Auftrag nicht gestartet",
        "install_pending": " Der Auftrag startet, sobald sich der Agent meldet.",
        "agent_silent_title": "Steam Engine meldet sich nicht",
        "agent_silent_message": "Der PC läuft, aber der Steam-Agent schickt nichts. Steam-Aufträge "
        "und der Download-Schutz beim Abschalten sind eingeschränkt. Aufgabe „Steam Engine Agent“ "
        "in der Aufgabenplanung prüfen.",
        "updates_title_one": "{count} Steam-Update",
        "updates_title_other": "{count} Steam-Updates",
        "updates_auto_one": " · {count} läuft automatisch",
        "updates_auto_other": " · {count} laufen automatisch",
        "updates_auto_deferred_one": " · {count} läuft automatisch um {time}",
        "updates_auto_deferred_other": " · {count} laufen automatisch um {time}",
        "updates_install_all": "Alle installieren",
        "purchase_title": "Steam: Neu gekauft",
        "purchase_auto": "{names} wird automatisch installiert. Der PC wird dafür bei Bedarf eingeschaltet.",
        "purchase_auto_deferred": "{names} wird um {time} automatisch installiert, wenn die Aktivitätszeit "
        "beginnt. Der PC wird dafür bei Bedarf eingeschaltet.",
        "purchase_manual": "{names} — noch nicht installiert.",
        "purchase_install_on": "Auf {pc} installieren",
    },
}


class Texts:
    """Texts in the language Home Assistant is set to (read on every use, so a change applies at once)."""

    def __init__(self, hass: HomeAssistant) -> None:
        self.hass = hass

    def _table(self) -> dict[str, str]:
        language = (self.hass.config.language or "en").split("-")[0].lower()
        return TEXTS.get(language, TEXTS["en"])

    def __call__(self, key: str, **values: Any) -> str:
        text = self._table().get(key) or TEXTS["en"][key]
        return text.format(**values) if values else text

    def n(self, key: str, count: int, **values: Any) -> str:
        """Singular or plural form: key_one for exactly one, key_other otherwise."""
        return self(f"{key}_{'one' if count == 1 else 'other'}", count=count, **values)

    def reason(self, code: Any) -> str:
        """Text for a reason code from the PC; an unknown code is shown as it is."""
        text = str(code or "")
        key = f"reason_{text}"
        return self(key) if key in TEXTS["en"] else text

    def date(self, iso_date: str) -> str:
        """YYYY-MM-DD as the language writes it."""
        year, month, day = iso_date[0:4], iso_date[5:7], iso_date[8:10]
        return f"{day}.{month}.{year}" if self._table() is TEXTS["de"] else f"{year}-{month}-{day}"
