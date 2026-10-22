"""Names of the MQTT protocol between the PC scripts and the integration (see PROTOCOL.md).

Up to 0.1 the PC side sent German names, 0.2 sends English ones. During the switch the integration
reads both: the helpers here turn old names into new ones, the rest of the integration only uses
the new names.
"""

from __future__ import annotations

from collections.abc import Mapping
from typing import Any

# Job states of the install status sensor
STARTED = "started"
DOWNLOADING = "downloading"
INSTALLED = "installed"
SKIPPED = "skipped"
ERROR = "error"
DONE = "done"
DONE_WITH_ERRORS = "done_with_errors"
ABORTED = "aborted"
FINISHED = (DONE, DONE_WITH_ERRORS)

_OLD_JOB_STATES = {
    "gestartet": STARTED,
    "laedt": DOWNLOADING,
    "installiert": INSTALLED,
    "uebersprungen": SKIPPED,
    "fehler": ERROR,
    "fertig": DONE,
    "fertig_mit_fehlern": DONE_WITH_ERRORS,
    "abgebrochen": ABORTED,
}

# Phases of a download reported by install.ps1
PHASE_DOWNLOAD = "download"
_OLD_PHASES = {"laden": PHASE_DOWNLOAD, "pruefen": "verify", "uebernehmen": "commit", "vorbereiten": "prepare"}

# Kinds of history entries
KIND_INSTALLED = "installed"
_OLD_KINDS = {"installiert": KIND_INSTALLED, "aktualisiert": "updated", "entfernt": "removed"}

# New attribute or field name -> old name
_OLD_KEYS = {
    "appids": "auftraege",
    "count": "anzahl",
    "percent": "prozent",
    "phase_percent": "phase_prozent",
    "failed": "fehler",
    "skipped": "uebersprungen",
    "no_space": "kein_platz",
    "new": "neu",
    "reason": "grund",
    "needed_gb": "benoetigt_gb",
    "free_gb": "frei_gb",
    "drive": "laufwerk",
    "last_played": "zuletzt_gespielt",
    "entries": "eintraege",
    "kind": "art",
    "result": "ergebnis",
    "time": "zeit",
}
# Attributes whose change counts as progress of a job (old and new names)
PROGRESS_KEYS = ("phase", "phase_percent", "percent", "phase_prozent", "prozent")


def job_state(value: str | None) -> str | None:
    """A job state in the new name (old names are translated, others passed through)."""
    return _OLD_JOB_STATES.get(value, value) if value is not None else None


def phase(value: Any) -> str:
    text = str(value or "")
    return _OLD_PHASES.get(text, text)


def kind(value: Any) -> str:
    text = str(value or "")
    return _OLD_KINDS.get(text, text)


def get(data: Mapping[str, Any], key: str, default: Any = None) -> Any:
    """Value of a field by its new name, or by its old name from a PC that still sends 0.1."""
    if key in data:
        return data[key]
    old = _OLD_KEYS.get(key)
    if old is not None and old in data:
        return data[old]
    return default


def has(data: Mapping[str, Any], key: str) -> bool:
    old = _OLD_KEYS.get(key)
    return key in data or (old is not None and old in data)
