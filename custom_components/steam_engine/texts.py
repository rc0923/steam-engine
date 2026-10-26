"""Push texts in the language of Home Assistant. German and English so far; every other
language gets English.

Keys ending in _one / _other are picked by a count (Texts.n). The German texts are the ones the
integration sent before step 16c2.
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
        "done_in_client": "Already running in the Steam client: {names}.",
        "done_game_running": "not started, a game is running",
        "done_game_running_list": "Not started because a game was running: {names}. Starts by itself when the game is closed.",
        "done_no_space_list": "Not enough space: {items}.",
        "played_last": "last played {date}",
        "played_never": "never played",
        "suggest_item": "{name} ({size} GB, {played})",
        "suggest": "Free up space: {items}. Tap a button to delete (asks first).",
        "done_all": "All jobs done.",
        "aborted_title": "Steam download aborted",
        "aborted_message": "The Steam job was interrupted (the PC was off or the script was stopped).",
        "aborted_open": " Still open: {ids}. Start the Steam job again to continue.",
        "stall_package": "package {position} of {count}",
        "silent_title": "Steam stopped reporting",
        "silent_message": "The reporting script on the PC has sent nothing for {minutes} minutes. "
        "Last: {pct} % ({package}). Start the Steam job again?",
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
        "uninstall_ask_title": "Really uninstall?",
        "uninstall_ask_message": "{game} will be deleted from the PC.",
        "uninstall_yes": "Yes, delete",
        "uninstall_no": "Cancel",
        "install_all_title": "Steam is starting",
        "install_all_message": "{count} update(s) queued.",
        "agent_silent_title": "Steam Engine is not reporting",
        "agent_silent_message": "The PC is on, but the Steam agent sends nothing. Steam jobs and the download "
        "protection on shutdown are limited. Check the scheduled task \"Steam Engine Agent\".",
        "updates_title_one": "{count} Steam update",
        "updates_title_other": "{count} Steam updates",
        "updates_auto": " · {count} running automatically",
        "updates_install_all": "Install all",
        # new purchases
        "purchase_title": "Steam: new purchase",
        "purchase_auto": "{names} will be installed automatically. The PC is switched on for it if needed.",
        "purchase_manual": "{names} — not installed yet.",
    },
    "de": {
        "channel_pc": "Büro",
        "channel_steam": "Steam",
        "button_view": "Ansehen",
        "minutes_one_hour": "einer Stunde",
        "minutes_hours": "{hours} Stunden",
        "minutes_minutes": "{minutes} Minuten",
        "auto_off_title": "Büro-PC",
        "auto_off_message": "Rechner war {idle}+ Min. im Leerlauf, {quiet} Min. ununterbrochen ruhig, "
        "kein Download aktiv – wird jetzt heruntergefahren.",
        "idle_title": "Büro-PC im Leerlauf",
        "idle_message": "Computer ist seit {duration} im Leerlauf. Soll er heruntergefahren werden?",
        "idle_button": "Herunterfahren",
        "reminder_title": "Abschaltautomatik ist noch aus",
        "reminder_message": "Die automatische Abschaltung des Büro-PCs ist seit über {hours} Stunden "
        "deaktiviert. Download durch? Dann darf sie wieder an.",
        "reminder_button": "Wieder einschalten",
        "lock_steam": "Steam lädt oder installiert gerade",
        "lock_plugin": "Belegt: {names}",
        "lock_title": "PC bleibt an",
        "lock_message": "{reason} – der Büro-PC wurde nicht heruntergefahren. "
        "Zum Erzwingen: Büro → Trotzdem herunterfahren.",
        "game_fallback": "Spiel {appid}",
        "uninstall_failed_title": "Steam: Deinstallation fehlgeschlagen",
        "agent_unreachable": "Der Steam-Agent auf dem Büro-PC ist nicht erreichbar.",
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
        "done_in_client": "Läuft schon im Steam-Client: {names}.",
        "done_game_running": "nicht gestartet, ein Spiel läuft",
        "done_game_running_list": "Nicht gestartet, weil gerade ein Spiel lief: {names}. Startet von selbst, sobald das Spiel beendet ist.",
        "done_no_space_list": "Zu wenig Speicher: {items}.",
        "played_last": "zuletzt {date}",
        "played_never": "nie gespielt",
        "suggest_item": "{name} ({size} GB, {played})",
        "suggest": "Platz schaffen: {items}. Knopf tippen = löschen (mit Rückfrage).",
        "done_all": "Alle Aufträge abgearbeitet.",
        "aborted_title": "Steam-Download abgebrochen",
        "aborted_message": "Der Steam-Auftrag wurde unterbrochen (Rechner war aus oder das Skript wurde beendet).",
        "aborted_open": " Noch offen: {ids}. Zum Fortsetzen den Steam-Auftrag erneut auslösen.",
        "stall_package": "Paket {position} von {count}",
        "silent_title": "Steam meldet sich nicht mehr",
        "silent_message": "Das Melde-Skript auf dem Rechner schickt seit {minutes} Minuten nichts mehr. "
        "Zuletzt: {pct} % ({package}). Steam-Auftrag neu ausloesen?",
        "stalled_title": "Steam-Download haengt",
        "stalled_message": "Seit {minutes} Minuten {phase}bei {pct} % ({package}). ",
        "stalled_phase_verify": "beim Prüfen ",
        "stalled_phase_commit": "beim Übernehmen ",
        "stalled_phase_prepare": "beim Vorbereiten ",
        "stalled_rest": "Der Rechner bleibt noch {minutes} Minuten an.",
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
        "uninstall_ask_title": "Wirklich deinstallieren?",
        "uninstall_ask_message": "{game} wird vom Büro-PC gelöscht.",
        "uninstall_yes": "Ja, löschen",
        "uninstall_no": "Abbrechen",
        "install_all_title": "Steam legt los",
        "install_all_message": "{count} Update(s) in der Warteschlange.",
        "agent_silent_title": "Steam Engine meldet sich nicht",
        "agent_silent_message": "Der Büro-PC läuft, aber der Steam-Agent schickt nichts. Steam-Aufträge "
        "und der Download-Schutz beim Abschalten sind eingeschränkt. Aufgabe „Steam Engine Agent“ "
        "in der Aufgabenplanung prüfen.",
        "updates_title_one": "{count} Steam-Update",
        "updates_title_other": "{count} Steam-Updates",
        "updates_auto": " · {count} läuft automatisch",
        "updates_install_all": "Alle installieren",
        "purchase_title": "Steam: Neu gekauft",
        "purchase_auto": "{names} wird automatisch installiert. Der Rechner wird dafür bei Bedarf eingeschaltet.",
        "purchase_manual": "{names} — noch nicht installiert.",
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
        """Text for a reason code from the PC (since 0.2); older PCs send a text, which is shown as it is."""
        text = str(code or "")
        key = f"reason_{text}"
        return self(key) if key in TEXTS["en"] else text

    def date(self, iso_date: str) -> str:
        """YYYY-MM-DD as the language writes it."""
        year, month, day = iso_date[0:4], iso_date[5:7], iso_date[8:10]
        return f"{day}.{month}.{year}" if self._table() is TEXTS["de"] else f"{year}-{month}-{day}"
