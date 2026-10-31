"""Names of the MQTT protocol between the PC scripts and the integration (see PROTOCOL.md), and the
one definition of a running job."""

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
# The end of a job: done/done_with_errors with the result lists, aborted (interrupted) without them
FINISHED = (DONE, DONE_WITH_ERRORS)
ENDED = (*FINISHED, ABORTED)

# Result lists of done/done_with_errors (app IDs; no_space holds {appid, needed_gb, free_gb, drive})
RESULT_LISTS = ("ok", "failed", "skipped", "game_running")

# Phase of a download in which percent counts (other phases: verify, commit, prepare)
PHASE_DOWNLOAD = "download"

# Attributes whose change counts as progress of a job. 'updated' moves only with real disk activity
# (commit and verify can run long without a new percent); downloading comes every 10 s unchanged.
PROGRESS_KEYS = ("phase", "phase_percent", "percent", "updated")

# reason_code (since 0.5) of a game that failed because the Steam client did not sign in
CODE_NOT_LOGGED_ON = "steam_not_logged_on"


def job_active(state: str | None, attributes: Mapping[str, Any]) -> bool:
    """A job runs: it started, a game downloads or is installed, or a game was skipped or failed
    with a position (the next game or the end of the job follows). Between two games install.ps1
    can work for minutes without a new state (app info, space check, the library report at the
    end), so these states count too. Every job ends with done, done_with_errors or aborted."""
    if state in (STARTED, DOWNLOADING, INSTALLED):
        return True
    return state in (SKIPPED, ERROR) and attributes.get("position") is not None


def _ids(value: Any) -> set[str]:
    if isinstance(value, (list, tuple)):
        return {str(i) for i in value}
    return {str(value)} if value not in (None, "") else set()


def result_appids(attributes: Mapping[str, Any]) -> set[str]:
    """App IDs that the end state of a job (done, done_with_errors) names in its result lists."""
    ids: set[str] = set()
    for key in RESULT_LISTS:
        ids |= _ids(attributes.get(key))
    no_space = attributes.get("no_space")
    if isinstance(no_space, list):
        ids |= {str(k.get("appid")) for k in no_space if isinstance(k, dict) and k.get("appid") is not None}
    return ids


def state_appids(state: str | None, attributes: Mapping[str, Any]) -> set[str]:
    """App IDs a job state is about: the games of the job at its start, the results at its end,
    otherwise the one game the state is about."""
    if state == STARTED:
        return _ids(attributes.get("appids"))
    if state in FINISHED:
        return result_appids(attributes)
    return _ids(attributes.get("appid"))
