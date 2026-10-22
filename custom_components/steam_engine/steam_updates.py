"""Steam update check (step 13e): compares the installed build IDs with the public ones.

Replaces rest_command.steam_buildid, script.steam_nach_updates_suchen (removed in step 13i3, the
dashboard calls check_updates), the automations "stündlich nach Updates suchen" and "Nach Steam-Aktivität Bibliothek
aktualisieren und nach Updates suchen" and the template sensors steam_updates, steam_letzte_antwort
and steam_abfrage. The PC stays off: api.steamcmd.net answers for every app without a login.
"""

from __future__ import annotations

import asyncio
from collections.abc import Callable
from datetime import datetime, timedelta
import logging
from typing import Any

import aiohttp

from homeassistant.core import CALLBACK_TYPE, Event, HomeAssistant, callback
from homeassistant.helpers.aiohttp_client import async_get_clientsession
from homeassistant.helpers.event import (
    async_track_state_change_event,
    async_track_time_change,
    async_track_time_interval,
)
from homeassistant.util import dt as dt_util

from .agent_entities import AgentEntities
from .own_entities import OwnEntities
from .const import (
    AGENT_COMMAND_TOPIC,
    CONF_CHECK_EVERY_HOURS,
    SECTION_STEAM,
)

_LOGGER = logging.getLogger(__name__)

BUILD_URL = "https://api.steamcmd.net/v1/info/{appid}"
REQUEST_TIMEOUT = aiohttp.ClientTimeout(total=20)
REQUEST_PAUSE = 1  # seconds between two apps, keeps api.steamcmd.net friendly
LIBRARY_WAIT = 60  # seconds to wait for a fresh library after a Steam download
STALE_AFTER = timedelta(hours=3)  # no answer this long = query disturbed
QUERY_TICK = timedelta(minutes=5)
EVENT_CHECK_DONE = "steam_pruefung_ende"  # steam_notify.py reports new updates on it


def _as_int(value: Any) -> int:
    try:
        return int(value)
    except (TypeError, ValueError):
        return 0


class SteamUpdates:
    """Finds installed games with a newer public build."""

    def __init__(
        self, hass: HomeAssistant, options: dict[str, dict], agent: AgentEntities, own: OwnEntities
    ) -> None:
        self.hass = hass
        self.agent = agent
        self.own = own
        self.every_hours: int = options[SECTION_STEAM][CONF_CHECK_EVERY_HOURS]
        self._unsubs: list[CALLBACK_TYPE] = []
        self._listeners: list[Callable[[], None]] = []
        self._lock = asyncio.Lock()
        # Public state for the sensors
        self.outdated: list[dict[str, Any]] = []
        self.last_answer: datetime | None = None
        self.running: bool = False

    # --- lifecycle -------------------------------------------------------------------------

    @callback
    def async_start(self) -> None:
        self._unsubs.append(async_track_time_change(self.hass, self._on_full_hour, minute=0, second=0))
        self._unsubs.append(async_track_state_change_event(self.hass, [self.own.steam_busy], self._on_steam_busy))
        self._unsubs.append(async_track_time_interval(self.hass, self._on_query_tick, QUERY_TICK))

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
    def _changed(self) -> None:
        for listener in list(self._listeners):
            listener()

    @callback
    def restore(self, outdated: list[dict[str, Any]] | None, last_answer: datetime | None) -> None:
        """Take over the last known result after a restart (from the sensors' restore state)."""
        if outdated is not None and not self.outdated:
            self.outdated = outdated
        if last_answer is not None and self.last_answer is None:
            self.last_answer = last_answer
        self._changed()

    @property
    def query_state(self) -> str:
        if self.last_answer is None:
            return "nie"
        return "ok" if dt_util.utcnow() - self.last_answer < STALE_AFTER else "gestoert"

    # --- triggers --------------------------------------------------------------------------

    def _library(self) -> list[dict[str, Any]]:
        state = self.hass.states.get(self.agent.library)
        games = state.attributes.get("games") if state is not None else None
        return list(games) if isinstance(games, list) else []

    @callback
    def _on_full_hour(self, now: datetime) -> None:
        if dt_util.as_local(now).hour % self.every_hours or self.running or not self._library():
            return
        self.hass.async_create_background_task(self.async_check(), "steam_engine update check")

    @callback
    def _on_steam_busy(self, event: Event) -> None:
        """Steam finished something (our job or its own updater): reload the library, then check."""
        old, new = event.data["old_state"], event.data["new_state"]
        if old is None or new is None or old.state != "on" or new.state != "off":
            return
        self.hass.async_create_background_task(self._after_steam_activity(), "steam_engine after download")

    async def _after_steam_activity(self) -> None:
        library_changed = asyncio.Event()

        @callback
        def _on_library(_event: Event) -> None:
            library_changed.set()

        unsub = async_track_state_change_event(self.hass, [self.agent.library], _on_library)
        try:
            await self.hass.services.async_call(
                "mqtt", "publish", {"topic": AGENT_COMMAND_TOPIC, "payload": "bibliothek"}, blocking=True
            )
            try:
                await asyncio.wait_for(library_changed.wait(), LIBRARY_WAIT)
            except TimeoutError:
                _LOGGER.info("No fresh library within %s s, checking with the old one", LIBRARY_WAIT)
        except Exception:  # noqa: BLE001 - MQTT missing must not stop the check
            _LOGGER.warning("Could not ask the Steam agent for the library", exc_info=True)
        finally:
            unsub()
        await self.async_check()

    @callback
    def _on_query_tick(self, _now: datetime) -> None:
        self._changed()  # the query sensor turns "gestoert" by time alone

    # --- the check -------------------------------------------------------------------------

    async def async_check(self) -> dict[str, Any]:
        """Check all installed games. Returns the outdated games (also for the service response)."""
        if self._lock.locked():
            _LOGGER.info("Update check already running, skipped")
            return {"games": self.outdated, "skipped": True}
        async with self._lock:
            library = self._library()
            if not library:
                return {"games": self.outdated, "skipped": True}
            self.running = True
            self._changed()
            try:
                outdated = await self._check_games(library)
            finally:
                self.running = False
            self.outdated = outdated
            self._changed()
            self.hass.bus.async_fire(EVENT_CHECK_DONE)
            return {"games": outdated, "skipped": False}

    async def _check_games(self, library: list[dict[str, Any]]) -> list[dict[str, Any]]:
        session = async_get_clientsession(self.hass)
        previous = {game["appid"] for game in self.outdated}
        outdated: list[dict[str, Any]] = []
        answered = 0
        for index, game in enumerate(library):
            appid = str(game.get("appid", ""))
            if not appid.isdigit():
                continue
            if index:
                await asyncio.sleep(REQUEST_PAUSE)
            public = await self._public_build(session, appid)
            installed = _as_int(game.get("buildid"))
            if public is None:
                # No answer: keep what the last check knew instead of dropping the update
                is_outdated = appid in previous
            else:
                answered += 1
                self.last_answer = dt_util.utcnow()
                is_outdated = public > 0 and installed > 0 and public != installed
            if is_outdated:
                outdated.append(
                    {"appid": appid, "name": game.get("name") or f"Spiel {appid}", "size_mb": _as_int(game.get("size_mb"))}
                )
        _LOGGER.info("Update check: %s of %s answered, %s outdated", answered, len(library), len(outdated))
        return sorted(outdated, key=lambda g: g["name"])

    async def _public_build(self, session: aiohttp.ClientSession, appid: str) -> int | None:
        try:
            async with session.get(BUILD_URL.format(appid=appid), timeout=REQUEST_TIMEOUT) as response:
                if response.status != 200:
                    return None
                data = await response.json(content_type=None)
        except (aiohttp.ClientError, TimeoutError, ValueError):
            return None
        try:
            build = data["data"][appid]["depots"]["branches"]["public"]["buildid"]
        except (KeyError, TypeError):
            return None
        return _as_int(build) or None
