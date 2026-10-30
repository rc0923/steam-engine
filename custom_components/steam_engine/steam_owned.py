"""Owned Steam games: which bought games are not installed, and new purchases.

The PC stays off: the Steam Web API answers for the account (key and SteamID64 on the settings page).
Free games count once played (Steam gives the licence then); free games never played are not part
of the answer.
"""

from __future__ import annotations

import asyncio
from collections.abc import Callable
from datetime import datetime
import logging
from typing import Any

import aiohttp

from homeassistant.const import STATE_UNAVAILABLE, STATE_UNKNOWN
from homeassistant.core import CALLBACK_TYPE, Event, HomeAssistant, callback
from homeassistant.helpers.aiohttp_client import async_get_clientsession
from homeassistant.helpers.event import async_track_state_change_event, async_track_time_change

from .const import (
    CONF_API_KEY,
    CONF_NOTIFY_SERVICE,
    CONF_STEAM_ID,
    CONF_STEAM_LINK,
    DOMAIN,
    SECTION_NOTIFY,
    SECTION_STEAM,
)
from .agent_entities import AgentEntities
from .issues import ISSUE_API_KEY, ISSUE_PRIVATE, set_issue
from .own_entities import OwnEntities
from .push import send_push
from .texts import Texts

_LOGGER = logging.getLogger(__name__)

OWNED_URL = "https://api.steampowered.com/IPlayerService/GetOwnedGames/v1/"
REQUEST_TIMEOUT = aiohttp.ClientTimeout(total=30)


class SteamOwned:
    """Compares the owned games with the installed ones."""

    def __init__(
        self, hass: HomeAssistant, options: dict[str, dict], agent: AgentEntities, own: OwnEntities
    ) -> None:
        self.hass = hass
        self.tx = Texts(hass)
        self.agent = agent
        self.own = own
        self.api_key: str = (options[SECTION_STEAM].get(CONF_API_KEY) or "").strip()
        self.steam_id: str = (options[SECTION_STEAM].get(CONF_STEAM_ID) or "").strip()
        self.notify_service: str = options[SECTION_NOTIFY][CONF_NOTIFY_SERVICE]
        self.link: str = options[SECTION_STEAM][CONF_STEAM_LINK]
        self._unsubs: list[CALLBACK_TYPE] = []
        self._listeners: list[Callable[[], None]] = []
        self._lock = asyncio.Lock()
        self._again = False
        self._empty_answers = 0  # empty answers of Steam in a row (profile_private hint)
        # Public state for the sensor
        self.missing: list[dict[str, str]] = []  # owned, not installed: [{appid, name}] by name
        self.owned: list[str] = []
        self.new: list[str] = []
        # The known list includes the played free games (older versions left them out: the first check
        # with them must not report them as new purchases)
        self.with_free = False

    # --- lifecycle -------------------------------------------------------------------------

    @callback
    def async_start(self) -> None:
        self._unsubs.append(async_track_time_change(self.hass, self._on_full_hour, minute=0, second=0))
        self._unsubs.append(async_track_state_change_event(self.hass, [self.agent.library], self._on_library))
        # One check right away, so a hint under Repairs fits the settings at once (also after a change)
        if self.api_key and self.steam_id:
            self.hass.async_create_background_task(self.async_check(), "steam_engine check_owned at start")
        else:
            set_issue(self.hass, ISSUE_API_KEY, False)
            set_issue(self.hass, ISSUE_PRIVATE, False)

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
    def restore(self, missing: list[dict[str, str]] | None, owned: list[str] | None, with_free: bool) -> None:
        """Take over the last known result after a restart (from the sensor's restore state)."""
        if missing is not None and not self.missing:
            self.missing = missing
        if owned is not None and not self.owned:
            self.owned = owned
            self.with_free = with_free
        self._changed()

    # --- triggers --------------------------------------------------------------------------

    def _installed(self) -> set[str]:
        state = self.hass.states.get(self.agent.library)
        games = state.attributes.get("games") if state is not None else None
        if not isinstance(games, list):
            return set()
        return {str(g.get("appid")) for g in games if isinstance(g, dict)}

    @callback
    def _on_full_hour(self, _now: datetime) -> None:
        self.hass.async_create_background_task(self.async_check(), "steam_engine owned check")

    @callback
    def _on_library(self, event: Event) -> None:
        """The PC reported a changed library (e.g. uninstalled in the Steam client): compare at once."""
        old, new = event.data["old_state"], event.data["new_state"]
        if old is None or new is None or new.state in (STATE_UNKNOWN, STATE_UNAVAILABLE):
            return
        if old.attributes.get("games") == new.attributes.get("games"):
            return
        self.hass.async_create_background_task(self.async_check(), "steam_engine owned check")

    # --- the check -------------------------------------------------------------------------

    async def async_check(self) -> dict[str, Any]:
        """Ask Steam for the owned games. A check asked for while one runs follows right after."""
        if self._lock.locked():
            self._again = True
            return {"games": self.missing, "new": [], "skipped": True}
        async with self._lock:
            result = await self._check()
            while self._again:
                self._again = False
                result = await self._check()
            return result

    async def _check(self) -> dict[str, Any]:
        installed = self._installed()
        if not installed:
            return {"games": self.missing, "new": [], "skipped": True}  # library of the PC not known yet
        if not self.api_key or not self.steam_id:
            _LOGGER.warning("Steam API key or Steam ID missing (settings page), owned games not checked")
            return {"games": self.missing, "new": [], "skipped": True}
        owned_games = await self._fetch()
        if owned_games is None:
            return {"games": self.missing, "new": [], "skipped": True}
        owned = [str(g.get("appid")) for g in owned_games if isinstance(g, dict)]
        missing = sorted(
            (
                {"appid": str(g.get("appid")), "name": g.get("name") or f"App {g.get('appid')}"}
                for g in owned_games
                if isinstance(g, dict) and str(g.get("appid")) not in installed
            ),
            key=lambda g: g["name"].lower(),  # not case sensitive
        )
        # New = not owned before. Uninstalled games were owned already and do not count; on the
        # very first check (nothing known) it stays quiet, as does the first one with the free games.
        before = set(self.owned)
        new = [g["appid"] for g in missing if g["appid"] not in before] if before and self.with_free else []
        self.missing, self.owned, self.new, self.with_free = missing, owned, new, True
        self._changed()
        _LOGGER.info("Owned games: %s, not installed %s, new %s", len(owned), len(missing), new)
        if new:
            await self._report_purchases(new)
        return {"games": missing, "new": new, "skipped": False}

    async def _fetch(self) -> list[dict[str, Any]] | None:
        params = {
            "key": self.api_key,
            "steamid": self.steam_id,
            "include_appinfo": "1",
            "include_played_free_games": "1",  # otherwise played free games are missing
            "format": "json",
        }
        session = async_get_clientsession(self.hass)
        try:
            async with session.get(OWNED_URL, params=params, timeout=REQUEST_TIMEOUT) as response:
                if response.status != 200:
                    _LOGGER.warning("Steam Web API answered %s for the owned games", response.status)
                    # Other codes (rate limit, maintenance) say nothing about the key
                    if response.status in (401, 403):
                        set_issue(self.hass, ISSUE_API_KEY, True)
                    return None
                data = await response.json(content_type=None)
        except (aiohttp.ClientError, TimeoutError, ValueError) as err:
            # Only the error type: the text of some errors holds the request URL with the API key
            _LOGGER.warning("Steam Web API not reachable (%s)", type(err).__name__)
            return None
        set_issue(self.hass, ISSUE_API_KEY, False)
        answer = data.get("response") if isinstance(data, dict) else None
        # A profile whose game details are not public answers with an empty response; Steam also does
        # that now and then for a public one, so the hint comes after two in a row
        if isinstance(answer, dict) and "game_count" in answer:
            self._empty_answers = 0
            set_issue(self.hass, ISSUE_PRIVATE, False)
        else:
            self._empty_answers += 1
            if self._empty_answers >= 2:
                set_issue(self.hass, ISSUE_PRIVATE, True)
        games = answer.get("games") if isinstance(answer, dict) else None
        return games if isinstance(games, list) else None

    async def _report_purchases(self, new: list[str]) -> None:
        """New purchases that are not installed. With the switch on, they are installed at once."""
        names = ", ".join(g["name"] for g in self.missing if g["appid"] in new)
        auto = self.hass.states.get(self.own.auto_install_purchases)
        if auto is not None and auto.state == "on":
            await self.hass.services.async_call(DOMAIN, "install", {"appid": ",".join(new)}, blocking=True)
            message = self.tx("purchase_auto", names=names)
            icon = "mdi:cart-arrow-down"
        else:
            message = self.tx("purchase_manual", names=names)
            icon = "mdi:cart-outline"
        send_push(
            self.hass,
            self.notify_service,
            {
                "title": self.tx("purchase_title"),
                "message": message,
                "data": {"clickAction": self.link, "tag": "steam_engine_new_purchase", "channel": self.tx("channel_steam"), "notification_icon": icon},
            },
        )
