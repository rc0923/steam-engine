"""Steam download state (step 13i1): "Steam laedt wirklich" and the download percentage.

Replaces the UI template helpers binary_sensor.steam_laedt_wirklich and
sensor.steam_download_fortschritt (same entity IDs, now from binary_sensor.py/sensor.py) and the
template sensor steam_fortschritt_aktivitaet (package steam_meldungen). The time of the last real
progress is now kept here and shown as attribute last_progress.
"""

from __future__ import annotations

from collections.abc import Callable
from datetime import datetime, timedelta
from typing import Any

from homeassistant.const import STATE_UNAVAILABLE, STATE_UNKNOWN
from homeassistant.core import CALLBACK_TYPE, Event, HomeAssistant, State, callback
from homeassistant.helpers.event import async_track_state_change_event, async_track_time_interval
from homeassistant.util import dt as dt_util

from .agent_entities import AgentEntities
from .own_entities import OwnEntities
from . import protocol
from .const import BUSY_STALL_LIMIT

LOADING = (protocol.DOWNLOADING, protocol.STARTED)
TICK = timedelta(minutes=1)  # the 6 h limit runs out by time alone


def _percent(state: State | None) -> int:
    try:
        return int(float(protocol.get(state.attributes, "percent")) + 0.5) if state is not None else 0
    except (TypeError, ValueError):
        return 0


class SteamProgress:
    """Knows whether Steam really downloads (and not only hangs) and how far it is."""

    def __init__(self, hass: HomeAssistant, agent: AgentEntities, own: OwnEntities) -> None:
        self.hass = hass
        self.agent = agent
        self.own = own
        self._unsubs: list[CALLBACK_TYPE] = []
        self._listeners: list[Callable[[], None]] = []
        # Public state for the sensors
        self.last_progress: datetime | None = None
        self.busy = False
        self.percent = 0

    # --- lifecycle -------------------------------------------------------------------------

    @callback
    def async_start(self) -> None:
        self._unsubs.append(
            async_track_state_change_event(
                self.hass, [self.agent.install_status, self.own.pc, self.agent.steam_loading], self._on_change
            )
        )
        self._unsubs.append(async_track_time_interval(self.hass, self._on_tick, TICK))
        self._evaluate()

    @callback
    def async_stop(self) -> None:
        for unsub in self._unsubs:
            unsub()
        self._unsubs.clear()

    @callback
    def async_add_listener(self, listener: Callable[[], None]) -> CALLBACK_TYPE:
        self._listeners.append(listener)

        @callback
        def remove() -> None:
            self._listeners.remove(listener)

        return remove

    @callback
    def restore(self, last_progress: datetime | None) -> None:
        """Take over the last progress time after a restart (from the sensor's restore state)."""
        if last_progress is not None and self.last_progress is None:
            self.last_progress = last_progress
        self._evaluate()

    # --- logic -----------------------------------------------------------------------------

    @callback
    def _on_change(self, event: Event) -> None:
        if event.data["entity_id"] == self.agent.install_status:
            old, new = event.data["old_state"], event.data["new_state"]
            # Real progress in any phase (download, verify, ...). Sending the same state again does not count.
            if new is not None and (
                old is None
                or protocol.job_state(old.state) != protocol.job_state(new.state)
                or any(old.attributes.get(k) != new.attributes.get(k) for k in protocol.PROGRESS_KEYS)
            ):
                self.last_progress = dt_util.utcnow()
        self._evaluate()

    @callback
    def _on_tick(self, _now: datetime) -> None:
        self._evaluate()

    def _since(self, status: State | None) -> datetime | None:
        if self.last_progress is not None:
            return self.last_progress
        return status.last_changed if status is not None else None

    def stalled_seconds(self) -> int | None:
        """Seconds since the last real progress, None if unknown."""
        since = self._since(self.hass.states.get(self.agent.install_status))
        return int((dt_util.utcnow() - since).total_seconds()) if since is not None else None

    @callback
    def _evaluate(self) -> None:
        pc = self.hass.states.get(self.own.pc)
        status = self.hass.states.get(self.agent.install_status)
        agent = self.hass.states.get(self.agent.steam_loading)
        since = self._since(status)
        job_running = (
            status is not None
            and protocol.job_state(status.state) in LOADING
            and since is not None
            and dt_util.utcnow() - since < BUSY_STALL_LIMIT
        )
        busy = pc is not None and pc.state == "on" and (job_running or (agent is not None and agent.state == "on"))
        percent = _percent(status) if status is not None and status.state not in (STATE_UNKNOWN, STATE_UNAVAILABLE) else 0
        self.busy, self.percent = busy, percent
        for listener in list(self._listeners):
            listener()

    @property
    def attributes(self) -> dict[str, Any]:
        return {"last_progress": self.last_progress.isoformat() if self.last_progress else None}
