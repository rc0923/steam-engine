"""Steam update check: compares the installed build IDs with the public ones.

The PC stays off: api.steamcmd.net answers for every app without a login. Runs on the settings
page's interval and after each Steam download (then with a fresh library from the agent).
"""

from __future__ import annotations

import asyncio
from collections.abc import Callable
from datetime import datetime, timedelta
import logging
from typing import Any

import json

import aiohttp

from homeassistant.components import mqtt
from homeassistant.core import CALLBACK_TYPE, Event, HomeAssistant, callback
from homeassistant.helpers.aiohttp_client import async_get_clientsession
from homeassistant.helpers.event import (
    async_call_later,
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
    DEPOTS_TOPIC,
    SECTION_STEAM,
)
from .texts import Texts

_LOGGER = logging.getLogger(__name__)

BUILD_URL = "https://api.steamcmd.net/v1/info/{appid}"
REQUEST_TIMEOUT = aiohttp.ClientTimeout(total=20)
REQUEST_PAUSE = 1  # seconds between two apps, keeps api.steamcmd.net friendly
LIBRARY_WAIT = 60  # seconds to wait for a fresh library after a Steam download
DEPOTS_WAIT = 10  # seconds after subscribing until a missing depot list counts as none
STALE_AFTER = timedelta(hours=3)  # no answer this long = query disturbed
QUERY_TICK = timedelta(minutes=5)
EVENT_CHECK_DONE = "steam_engine_check_done"  # steam_notify.py reports new updates on it


def _as_int(value: Any) -> int:
    try:
        return int(value)
    except (TypeError, ValueError):
        return 0


class SteamUpdates:
    """Finds installed games with a newer public build, or with a newer manifest for one of their
    installed depots (an update of a single depot can keep the build ID)."""

    def __init__(
        self, hass: HomeAssistant, options: dict[str, dict], agent: AgentEntities, own: OwnEntities
    ) -> None:
        self.hass = hass
        self.tx = Texts(hass)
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
        # Installed depots per game from the PC (DEPOTS_TOPIC); empty with an older PC side,
        # then only the build IDs are compared
        self._depots: dict[str, dict[str, str]] = {}
        # Set once the retained depot list had its chance to arrive (or there is none)
        self._depots_ready = asyncio.Event()
        # Public state per outdated game (build and manifests of its installed depots); steam_notify
        # limits automatic updates per state, so a mismatch Steam does not clear cannot loop
        self.fingerprints: dict[str, str] = {}
        self._stopped = False

    # --- lifecycle -------------------------------------------------------------------------

    @callback
    def async_start(self) -> None:
        self._unsubs.append(async_track_time_change(self.hass, self._on_full_hour, minute=0, second=0))
        self._unsubs.append(async_track_state_change_event(self.hass, [self.own.steam_busy], self._on_steam_busy))
        self._unsubs.append(async_track_time_interval(self.hass, self._on_query_tick, QUERY_TICK))
        self.hass.async_create_background_task(self._subscribe_depots(), "steam_engine depots subscribe")

    @callback
    def async_stop(self) -> None:
        self._stopped = True
        for unsub in self._unsubs:
            unsub()
        self._unsubs.clear()

    async def _subscribe_depots(self) -> None:
        if not await mqtt.async_wait_for_mqtt_client(self.hass):
            _LOGGER.warning("MQTT not available, update check compares build IDs only")
            self._depots_ready.set()
            return
        unsub = await mqtt.async_subscribe(self.hass, DEPOTS_TOPIC, self._on_depots)
        if self._stopped:
            unsub()
            return
        self._unsubs.append(unsub)
        # A retained list arrives within moments; an older PC side sends none
        # @callback: runs in the event loop (asyncio.Event is not thread-safe)
        self._unsubs.append(async_call_later(self.hass, DEPOTS_WAIT, callback(lambda _now: self._depots_ready.set())))

    @callback
    def _on_depots(self, msg: mqtt.ReceiveMessage) -> None:
        self._depots_ready.set()
        if not msg.payload:
            # retained topic cleared (Uninstall-SteamEngine.ps1)
            self._depots = {}
            return
        try:
            data = json.loads(msg.payload)
        except (TypeError, ValueError):
            _LOGGER.warning("Depot list is no JSON")
            self._depots = {}
            return
        if not isinstance(data, dict):
            self._depots = {}
            return
        self._depots = {
            str(appid): {str(d): str(gid) for d, gid in depots.items()}
            for appid, depots in data.items()
            if isinstance(depots, dict)
        }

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
            return "never"
        return "ok" if dt_util.utcnow() - self.last_answer < STALE_AFTER else "stale"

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
                "mqtt", "publish", {"topic": AGENT_COMMAND_TOPIC, "payload": "library"}, blocking=True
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
        self._changed()  # the query sensor turns "stale" by time alone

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
            # Right after a start the retained depot list may not be there yet
            try:
                await asyncio.wait_for(self._depots_ready.wait(), DEPOTS_WAIT + 20)
            except TimeoutError:
                pass
            try:
                # A game on a library whose drive is not there (unavailable) cannot be updated now
                outdated = await self._check_games([g for g in library if not g.get("unavailable")])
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
            public = await self._public_info(session, appid)
            installed = _as_int(game.get("buildid"))
            if public is None:
                # No answer: keep what the last check knew instead of dropping the update
                is_outdated = appid in previous
            else:
                answered += 1
                self.last_answer = dt_util.utcnow()
                build, manifests = public
                # depots the PC reports as installed (report.ps1, DEPOTS_TOPIC), each with its manifest
                # ID; only depots with a public manifest count
                depots = self._depots.get(appid, {})
                changed = [d for d, gid in depots.items() if manifests.get(d) and manifests[d] != gid]
                if changed:
                    _LOGGER.info("Update check: %s has new depot manifests %s", appid, changed)
                is_outdated = (build > 0 and installed > 0 and build != installed) or bool(changed)
            if is_outdated:
                if public is not None:
                    build, manifests = public
                    depots = self._depots.get(appid, {})
                    self.fingerprints[appid] = f"{build}|" + ",".join(
                        sorted(f"{d}:{manifests[d]}" for d in depots if d in manifests)
                    )
                outdated.append(
                    {
                        "appid": appid,
                        "name": game.get("name") or self.tx("game_fallback", appid=appid),
                        "size_mb": _as_int(game.get("size_mb")),
                    }
                )
        _LOGGER.info("Update check: %s of %s answered, %s outdated", answered, len(library), len(outdated))
        return sorted(outdated, key=lambda g: g["name"])

    async def _public_info(
        self, session: aiohttp.ClientSession, appid: str
    ) -> tuple[int, dict[str, str]] | None:
        """Public build ID and the public manifest ID per depot, None without an answer."""
        try:
            async with session.get(BUILD_URL.format(appid=appid), timeout=REQUEST_TIMEOUT) as response:
                if response.status != 200:
                    return None
                data = await response.json(content_type=None)
        except (aiohttp.ClientError, TimeoutError, ValueError):
            return None
        try:
            depots = data["data"][appid]["depots"]
            build = _as_int(depots["branches"]["public"]["buildid"])
        except (KeyError, TypeError):
            return None
        if not build:
            return None
        manifests: dict[str, str] = {}
        for depot, info in depots.items():
            try:
                gid = info["manifests"]["public"]["gid"]
            except (KeyError, TypeError):
                continue
            if str(depot).isdigit() and gid:
                manifests[str(depot)] = str(gid)
        return build, manifests
