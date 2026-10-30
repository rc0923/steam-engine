"""Steam jobs: install/update and uninstall through the Steam agent, with a queue.

The job list, the queue, the updates already reported and the games with automatic updates live in
the integration's store (.storage/steam_engine.lists).
"""

from __future__ import annotations

import asyncio
from collections.abc import Callable, Iterable
from datetime import datetime, timedelta
import logging
from typing import Any

from homeassistant.const import STATE_UNAVAILABLE, STATE_UNKNOWN
from homeassistant.core import CALLBACK_TYPE, Event, HomeAssistant, callback
from homeassistant.helpers.event import async_call_later, async_track_state_change_event
from homeassistant.helpers.storage import Store
from homeassistant.util import dt as dt_util

from .const import (
    AGENT_COMMAND_TOPIC,
    CONF_NOTIFY_SERVICE,
    CONF_STEAM_LINK,
    SECTION_NOTIFY,
    SECTION_STEAM,
    STORAGE_KEY,
    STORAGE_VERSION,
    UNINSTALL_GUARD,
)
from .pc_power import PcPower
from .agent_entities import AgentEntities
from . import protocol
from .push import send_push
from .texts import Texts

_LOGGER = logging.getLogger(__name__)

RUNNING = (protocol.STARTED, protocol.DOWNLOADING, protocol.INSTALLED)
DONE = protocol.FINISHED
WAKE_TIMEOUT = timedelta(minutes=6)
SEND_TRIES = 3
SEND_WAIT = timedelta(seconds=60)  # per try: the agent must report the job as started
QUEUE_DELAY = 20  # seconds the status must stay done before the queue moves on
# Lists in the store
JOB = "job"  # games of the running job (stays after an abort, so the push can name them)
QUEUE = "queue"  # games waiting for the next job
REPORTED = "reported"  # updates already announced by push (steam_notify.py)
AUTO_UPDATE = "auto_update"  # games whose updates start without asking
WAITING = "after_game"  # games not started because a game was running; sent again when it is closed


def parse_appids(value: Any) -> list[str]:
    """App IDs from a comma separated text or a list; anything that is not a number is dropped."""
    items = value if isinstance(value, (list, tuple)) else str(value or "").split(",")
    return [item for item in (str(i).strip() for i in items) if item.isdigit()]


class SteamJobs:
    """Hands install and uninstall jobs to the Steam agent, waking the PC when needed."""

    def __init__(self, hass: HomeAssistant, options: dict[str, dict], power: PcPower, agent: AgentEntities) -> None:
        self.hass = hass
        self._uninstall_sent: dict[str, datetime] = {}
        self.tx = Texts(hass)
        self.agent = agent
        self.power = power
        self.notify_service: str = options[SECTION_NOTIFY][CONF_NOTIFY_SERVICE]
        self.link: str = options[SECTION_STEAM][CONF_STEAM_LINK]
        self._lock = asyncio.Lock()  # one job hand-over at a time; later calls wait their turn
        self._unsubs: list[CALLBACK_TYPE] = []
        self._queue_timer: CALLBACK_TYPE | None = None
        self._store: Store[dict[str, list[str]]] = Store(hass, STORAGE_VERSION, STORAGE_KEY)
        self._lists: dict[str, list[str]] = {JOB: [], QUEUE: [], REPORTED: [], AUTO_UPDATE: [], WAITING: []}
        self._listeners: list[Callable[[], None]] = []

    # --- lifecycle -------------------------------------------------------------------------

    async def async_load(self) -> None:
        """Read the lists from the store; a list it does not know yet starts empty."""
        data = await self._store.async_load() or {}
        for key in self._lists:
            items = data.get(key)
            self._lists[key] = [str(i) for i in items] if isinstance(items, list) else []

    @callback
    def async_add_listener(self, listener: Callable[[], None]) -> CALLBACK_TYPE:
        self._listeners.append(listener)

        @callback
        def remove() -> None:
            self._listeners.remove(listener)

        return remove

    @property
    def job(self) -> list[str]:
        return list(self._lists[JOB])

    @property
    def queue(self) -> list[str]:
        return list(self._lists[QUEUE])

    @callback
    def async_start(self) -> None:
        self._unsubs.append(async_track_state_change_event(self.hass, [self.agent.install_status], self._on_status))
        self._unsubs.append(
            async_track_state_change_event(
                self.hass, [self.agent.game_running, self.agent.agent_online], self._on_game_running
            )
        )
        # Games that waited for a game before a restart
        self._drain_waiting()
        # A queue left over from before a restart moves on like after a finished job
        if self._status() in DONE and self._list(QUEUE):
            self._schedule_queue()

    @callback
    def async_stop(self) -> None:
        self._cancel_queue_timer()
        for unsub in self._unsubs:
            unsub()
        self._unsubs.clear()

    # --- helpers ---------------------------------------------------------------------------

    def _status(self) -> str | None:
        state = self.hass.states.get(self.agent.install_status)
        return state.state if state is not None else None

    def _job_in_progress(self) -> bool:
        """A job runs. Between two games install.ps1 reports skipped/error with a position; the
        next game or the end of the job follows, so new games must wait in the queue then too."""
        state = self.hass.states.get(self.agent.install_status)
        if state is None:
            return False
        if state.state in RUNNING:
            return True
        return state.state in (protocol.SKIPPED, protocol.ERROR) and state.attributes.get("position") is not None

    def game_running(self) -> bool:
        state = self.hass.states.get(self.agent.game_running)
        return state is not None and state.state == "on"

    def _list(self, key: str) -> list[str]:
        return list(self._lists[key])

    async def _set_list(self, key: str, items: Iterable[str], keep_order: bool = False) -> None:
        values = list(dict.fromkeys(items)) if keep_order else sorted(set(items))
        if values == self._lists[key]:
            return
        self._lists[key] = values
        await self._store.async_save(self._lists)
        for listener in list(self._listeners):
            listener()

    @property
    def reported(self) -> list[str]:
        return list(self._lists[REPORTED])

    async def async_set_reported(self, items: Iterable[str]) -> None:
        await self._set_list(REPORTED, items)

    @property
    def auto_update(self) -> list[str]:
        return list(self._lists[AUTO_UPDATE])

    async def async_set_auto_update(self, appid: str, enabled: bool | None) -> dict[str, Any]:
        """Switch automatic updates for one game on or off (toggle without enabled)."""
        appid = str(appid).strip()
        if not appid.isdigit():
            return {"appid": appid, "auto_update": None, "reason": "invalid_appid"}
        current = self._list(AUTO_UPDATE)
        on = (appid not in current) if enabled is None else enabled
        await self._set_list(AUTO_UPDATE, [i for i in current if i != appid] + ([appid] if on else []))
        return {"appid": appid, "auto_update": on}

    async def _publish(self, payload: str) -> None:
        await self.hass.services.async_call(
            "mqtt", "publish", {"topic": AGENT_COMMAND_TOPIC, "payload": payload}, blocking=True
        )

    async def _wait_until(self, check: Callable[[], bool], timeout: timedelta) -> bool:
        deadline = dt_util.utcnow() + timeout
        while not check():
            if dt_util.utcnow() >= deadline:
                return False
            await asyncio.sleep(2)
        return True

    # --- status changes --------------------------------------------------------------------

    @callback
    def _on_status(self, event: Event) -> None:
        old, new = event.data["old_state"], event.data["new_state"]
        self._cancel_queue_timer()
        if new is None or new.state not in DONE:
            return
        # Job done: clear it. Not when HA reads the retained status again after a restart. After
        # an abort the job stays, so the "aborted" push can name the open games.
        if old is not None and old.state not in (STATE_UNKNOWN, STATE_UNAVAILABLE):
            self.hass.async_create_task(self._job_done(parse_appids(new.attributes.get("game_running") or [])))
        elif self._list(QUEUE):
            self._schedule_queue()

    async def _job_done(self, game_running: list[str]) -> None:
        await self._set_list(JOB, [])
        if game_running:
            if self.game_running():
                _LOGGER.info("Not started because a game runs, waiting for it to close: %s", game_running)
                await self._set_list(WAITING, self._list(WAITING) + game_running)
            else:
                # the game was closed in the meantime: next job
                await self._set_list(QUEUE, self._list(QUEUE) + game_running)
        if self._list(QUEUE) and self._queue_timer is None:
            self._schedule_queue()

    @callback
    def _on_game_running(self, event: Event) -> None:
        """The game was closed, or the agent came (back) online: the waiting games may go now.
        Also after a missed edge (PC shut down right after playing, MQTT or HA restart)."""
        old, new = event.data["old_state"], event.data["new_state"]
        if new is None or (old is not None and old.state == new.state):
            return
        self._drain_waiting()

    @callback
    def _drain_waiting(self) -> None:
        agent = self.hass.states.get(self.agent.agent_online)
        game = self.hass.states.get(self.agent.game_running)
        if not self._list(WAITING) or agent is None or agent.state != "on" or game is None or game.state != "off":
            return
        self.hass.async_create_background_task(self._install_waiting(), "steam_engine after game")

    async def _install_waiting(self) -> None:
        appids = self._list(WAITING)
        if not appids:
            return
        await self._set_list(WAITING, [])
        _LOGGER.info("Game closed, installing what waited for it: %s", appids)
        await self.async_install(appids)

    async def async_wait_for_game(self, appids: Iterable[str]) -> None:
        """Install these games once the running game is closed (an update of the game itself)."""
        await self._set_list(WAITING, self._list(WAITING) + list(appids))

    @callback
    def _schedule_queue(self) -> None:
        self._queue_timer = async_call_later(self.hass, QUEUE_DELAY, self._on_queue_timer)

    def _cancel_queue_timer(self) -> None:
        if self._queue_timer is not None:
            self._queue_timer()
            self._queue_timer = None

    @callback
    def _on_queue_timer(self, _now: datetime) -> None:
        self._queue_timer = None
        self.hass.async_create_background_task(self._run_queue(), "steam_engine queue")

    async def _run_queue(self) -> None:
        async with self._lock:
            queue = self._list(QUEUE)
            if not queue or self._status() not in DONE:
                return
            _LOGGER.info("Queue moves on: %s", queue)
            await self._set_list(JOB, queue, keep_order=True)
            await self._set_list(QUEUE, [])
            await self._wake_and_send()

    # --- install / update ------------------------------------------------------------------

    async def async_install(self, appids: list[str]) -> dict[str, Any]:
        """Install or update games. While a job runs they wait in the queue."""
        if not appids:
            return {"queued": False, "sent": False, "reason": "invalid_appid"}
        async with self._lock:
            # Sent now: no longer waiting for a game (if a game still runs, the result puts it back)
            if any(i in self._list(WAITING) for i in appids):
                await self._set_list(WAITING, [i for i in self._list(WAITING) if i not in appids])
            if self._job_in_progress():
                await self._set_list(QUEUE, self._list(QUEUE) + appids)
                _LOGGER.info("Job running, queued: %s", appids)
                return {"queued": True, "sent": False}
            await self._set_list(JOB, self._list(JOB) + appids)
            woken, sent = await self._wake_and_send()
            return {"queued": False, "sent": sent, "woken": woken}

    async def _wake_and_send(self) -> tuple[bool, bool]:
        wake = await self.power.async_wake(self.agent.agent_online, "on", WAKE_TIMEOUT)
        for attempt in range(1, SEND_TRIES + 1):
            if not self._list(JOB):
                # cleared by a finished job in the meantime: nothing left to send
                return wake["woken"], True
            job = ",".join(self._list(JOB)) + ","
            try:
                await self._publish(f"install:{job}")
            except Exception:  # noqa: BLE001 - a failed publish must not stop the job, the next try follows
                _LOGGER.warning("Could not publish the Steam job", exc_info=True)
            # Accepted when it runs, or when it already ended: a job skipped at once is over between
            # two looks, and its end clears the job list (only a real end, not an MQTT reconnect)
            if await self._wait_until(lambda: self._status() in RUNNING or not self._list(JOB), SEND_WAIT):
                _LOGGER.info("Steam job %s accepted (try %s)", job, attempt)
                return wake["woken"], True
        _LOGGER.warning("Steam agent did not accept the job %s after %s tries", job, SEND_TRIES)
        return wake["woken"], False

    # --- uninstall -------------------------------------------------------------------------

    async def async_uninstall(self, appid: str) -> dict[str, Any]:
        """Uninstall a game. The result arrives as MQTT steam/uninstall (push from steam_notify.py)."""
        appid = str(appid).strip()
        if not appid.isdigit():
            return {"sent": False, "reason": "invalid_appid"}
        now = dt_util.utcnow()
        last = self._uninstall_sent.get(appid)
        if last is not None and now - last < UNINSTALL_GUARD:
            _LOGGER.info("Uninstall %s ignored, sent %s s ago", appid, int((now - last).total_seconds()))
            return {"sent": False, "reason": "already_sent"}
        self._uninstall_sent[appid] = now
        if appid in self._list(WAITING):
            await self._set_list(WAITING, [i for i in self._list(WAITING) if i != appid])
        await self.power.async_wake(self.agent.agent_online, "on", WAKE_TIMEOUT)
        agent = self.hass.states.get(self.agent.agent_online)
        if agent is None or agent.state != "on":
            send_push(
                self.hass,
                self.notify_service,
                {
                    "title": self.tx("uninstall_failed_title"),
                    "message": self.tx("agent_unreachable"),
                    "data": {
                        "clickAction": self.link,
                        "tag": "steam_engine_uninstall",
                        "channel": self.tx("channel_steam"),
                        "notification_icon": "mdi:delete-alert-outline",
                    },
                },
            )
            return {"sent": False, "reason": "agent_offline"}
        await self._publish(f"uninstall:{appid}")
        return {"sent": True}

    # --- launch ----------------------------------------------------------------------------

    async def async_launch(self, appid: str) -> dict[str, Any]:
        """Start a game on the PC (steam://rungameid through the agent), waking the PC first. Steam
        starts itself if it does not run yet. Not while a game runs."""
        appid = str(appid).strip()
        if not appid.isdigit():
            return {"sent": False, "reason": "invalid_appid"}
        if self.game_running():
            return {"sent": False, "reason": "game_running"}
        await self.power.async_wake(self.agent.agent_online, "on", WAKE_TIMEOUT)
        agent = self.hass.states.get(self.agent.agent_online)
        if agent is None or agent.state != "on":
            send_push(
                self.hass,
                self.notify_service,
                {
                    "title": self.tx("launch_failed_title"),
                    "message": self.tx("agent_unreachable"),
                    "data": {
                        "clickAction": self.link,
                        "tag": "steam_engine_launch",
                        "channel": self.tx("channel_steam"),
                        "notification_icon": "mdi:gamepad-variant-outline",
                    },
                },
            )
            return {"sent": False, "reason": "agent_offline"}
        await self._publish(f"launch:{appid}")
        _LOGGER.info("Game %s started on the PC", appid)
        return {"sent": True}
