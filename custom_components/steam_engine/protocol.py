"""Names of the MQTT protocol between the PC scripts and the integration (see PROTOCOL.md)."""

from __future__ import annotations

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

# Phase of a download in which percent counts (other phases: verify, commit, prepare)
PHASE_DOWNLOAD = "download"

# Kind of a history entry for a first install
KIND_INSTALLED = "installed"

# Attributes whose change counts as progress of a job
PROGRESS_KEYS = ("phase", "phase_percent", "percent")
