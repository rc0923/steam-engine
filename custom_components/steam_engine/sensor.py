"""Sensors of the Steam update check, the owned games, the download progress and the running game."""

from __future__ import annotations

from datetime import datetime
from typing import Any

from homeassistant.components.sensor import SensorDeviceClass, SensorEntity
from homeassistant.config_entries import ConfigEntry
from homeassistant.const import STATE_UNAVAILABLE, STATE_UNKNOWN
from homeassistant.core import Event, EventStateChangedData, HomeAssistant, callback
from homeassistant.helpers.entity_platform import AddConfigEntryEntitiesCallback
from homeassistant.helpers.event import async_track_state_change_event
from homeassistant.helpers.restore_state import RestoreEntity
from homeassistant.util import dt as dt_util

from .agent_entities import AgentEntities, library_games
from .const import (
    ENTITY_CURRENT_GAME,
    ENTITY_DOWNLOAD_PROGRESS,
    LAST_ANSWER_SENSOR_ENTITY_ID,
    NOT_INSTALLED_SENSOR_ENTITY_ID,
    QUERY_SENSOR_ENTITY_ID,
    UPDATES_SENSOR_ENTITY_ID,
)
from .steam_images import SteamImages
from .steam_jobs import SteamJobs
from .steam_owned import SteamOwned
from .steam_progress import SteamProgress
from .steam_updates import SteamUpdates
from .texts import Texts


async def async_setup_entry(
    hass: HomeAssistant, entry: ConfigEntry, async_add_entities: AddConfigEntryEntitiesCallback
) -> None:
    updates: SteamUpdates = entry.runtime_data.updates
    async_add_entities(
        [
            SteamUpdatesSensor(entry, updates, entry.runtime_data.jobs),
            SteamLastAnswerSensor(entry, updates),
            SteamQuerySensor(entry, updates),
            SteamNotInstalledSensor(entry, entry.runtime_data.owned),
            SteamDownloadProgressSensor(entry, entry.runtime_data.progress, entry.runtime_data.jobs),
            SteamCurrentGameSensor(
                entry, entry.runtime_data.agent, entry.runtime_data.owned, entry.runtime_data.images
            ),
        ]
    )


class _UpdatesEntity(SensorEntity):
    _attr_should_poll = False

    def __init__(
        self, entry: ConfigEntry, updates: SteamUpdates | SteamOwned | SteamProgress, key: str, entity_id: str
    ) -> None:
        self._updates = updates
        self._attr_unique_id = f"{entry.entry_id}_{key}"
        self._attr_device_info = entry.runtime_data.device
        self.entity_id = entity_id
        self._last: Any = None

    async def async_added_to_hass(self) -> None:
        self.async_on_remove(self._updates.async_add_listener(self._on_update))
        self._on_update()

    def _current(self) -> Any:
        return (self.native_value, self.extra_state_attributes)

    @callback
    def _on_update(self) -> None:
        current = self._current()
        if current != self._last:
            self._last = current
            self.async_write_ha_state()


class SteamUpdatesSensor(_UpdatesEntity, RestoreEntity):
    """Number of installed games with an update, attribute games [{appid, name, size_mb}];
    auto_update: app IDs whose updates start without asking; active_hours: {start, end} (HH:MM)
    while they are switched on, else None; deferred: app IDs of automatic work (updates, new
    purchases) waiting for them; deferred_until: their next start (local ISO time) while games
    wait, else None."""

    _attr_has_entity_name = True
    _attr_translation_key = "updates"
    _attr_icon = "mdi:steam"

    def __init__(self, entry: ConfigEntry, updates: SteamUpdates, jobs: SteamJobs) -> None:
        super().__init__(entry, updates, "updates", UPDATES_SENSOR_ENTITY_ID)
        self._jobs = jobs

    async def async_added_to_hass(self) -> None:
        last = await self.async_get_last_state()
        if last is not None and isinstance(last.attributes.get("games"), list):
            self._updates.restore(list(last.attributes["games"]), None)
        self.async_on_remove(self._jobs.async_add_listener(self._on_update))
        await super().async_added_to_hass()

    @property
    def native_value(self) -> int:
        return len(self._updates.outdated)

    @property
    def extra_state_attributes(self) -> dict[str, Any]:
        hours = self._jobs.hours
        deferred = self._jobs.deferred
        until = hours.next_start if deferred else None
        return {
            "games": self._updates.outdated,
            "check_running": self._updates.running,
            "auto_update": self._jobs.auto_update,
            "active_hours": hours.attribute(),
            "deferred": deferred,
            "deferred_until": dt_util.as_local(until).isoformat() if until is not None else None,
        }


class SteamLastAnswerSensor(_UpdatesEntity, RestoreEntity):
    """When api.steamcmd.net last answered."""

    _attr_has_entity_name = True
    _attr_translation_key = "last_answer"
    _attr_icon = "mdi:cloud-check"
    _attr_device_class = SensorDeviceClass.TIMESTAMP

    def __init__(self, entry: ConfigEntry, updates: SteamUpdates) -> None:
        super().__init__(entry, updates, "last_answer", LAST_ANSWER_SENSOR_ENTITY_ID)

    async def async_added_to_hass(self) -> None:
        last = await self.async_get_last_state()
        if last is not None and last.state not in (STATE_UNKNOWN, STATE_UNAVAILABLE):
            self._updates.restore(None, dt_util.parse_datetime(last.state))
        await super().async_added_to_hass()

    @property
    def native_value(self) -> datetime | None:
        return self._updates.last_answer


class SteamQuerySensor(_UpdatesEntity):
    """ok, stale (no answer for 3 h) or never; shown translated."""

    _attr_has_entity_name = True
    _attr_translation_key = "query"
    _attr_device_class = SensorDeviceClass.ENUM
    _attr_options = ["ok", "stale", "never"]
    _attr_icon = "mdi:cloud-search"

    def __init__(self, entry: ConfigEntry, updates: SteamUpdates) -> None:
        super().__init__(entry, updates, "query", QUERY_SENSOR_ENTITY_ID)

    @property
    def native_value(self) -> str:
        return self._updates.query_state


class SteamNotInstalledSensor(_UpdatesEntity, RestoreEntity):
    """Owned games that are not installed, attributes games [{appid, name}], owned, new."""

    _attr_has_entity_name = True
    _attr_translation_key = "not_installed"
    _attr_icon = "mdi:tray-arrow-down"
    # Large accounts would go over the recorder's attribute limit; the state (the count) is recorded
    _unrecorded_attributes = frozenset({"games", "owned", "new", "with_free_games"})

    def __init__(self, entry: ConfigEntry, owned: SteamOwned) -> None:
        super().__init__(entry, owned, "not_installed", NOT_INSTALLED_SENSOR_ENTITY_ID)
        self._owned = owned

    async def async_added_to_hass(self) -> None:
        last = await self.async_get_last_state()
        if last is not None:
            games = last.attributes.get("games")
            owned = last.attributes.get("owned")
            self._owned.restore(
                list(games) if isinstance(games, list) else None,
                [str(i) for i in owned] if isinstance(owned, list) else None,
                last.attributes.get("with_free_games") is True,
            )
        await super().async_added_to_hass()

    @property
    def native_value(self) -> int:
        return len(self._owned.missing)

    @property
    def extra_state_attributes(self) -> dict[str, Any]:
        return {
            "games": self._owned.missing,
            "owned": self._owned.owned,
            "new": self._owned.new,
            "with_free_games": self._owned.with_free,
        }


class SteamDownloadProgressSensor(_UpdatesEntity):
    """Percentage of the running Steam job (0 when none runs), attributes job and queue."""

    _attr_has_entity_name = True
    _attr_translation_key = "download_progress"
    _attr_icon = "mdi:progress-download"
    _attr_native_unit_of_measurement = "%"

    def __init__(self, entry: ConfigEntry, progress: SteamProgress, jobs: SteamJobs) -> None:
        super().__init__(entry, progress, "download_progress", ENTITY_DOWNLOAD_PROGRESS)
        self._progress = progress
        self._jobs = jobs

    async def async_added_to_hass(self) -> None:
        self.async_on_remove(self._jobs.async_add_listener(self._on_update))
        await super().async_added_to_hass()

    @property
    def native_value(self) -> int:
        return self._progress.percent

    @property
    def extra_state_attributes(self) -> dict[str, Any]:
        return {"job": self._jobs.job, "queue": self._jobs.queue}


# The old fixed CDN path, for a game the Steam store has not answered for yet (steam_images.py)
GAME_PICTURE_URL = "https://cdn.cloudflare.steamstatic.com/steam/apps/{appid}/header.jpg"


class SteamCurrentGameSensor(SensorEntity, RestoreEntity):
    """Name of the Steam game running on the PC (unknown when none runs), attributes appid and
    started; the entity picture is the game's header image (the URL the Steam store gave, else the
    old CDN path)."""

    _attr_should_poll = False
    _attr_has_entity_name = True
    _attr_translation_key = "current_game"
    _attr_icon = "mdi:gamepad-variant"

    def __init__(self, entry: ConfigEntry, agent: AgentEntities, owned: SteamOwned, images: SteamImages) -> None:
        self._attr_unique_id = f"{entry.entry_id}_current_game"
        self._attr_device_info = entry.runtime_data.device
        self.entity_id = ENTITY_CURRENT_GAME
        self._agent = agent
        self._owned = owned
        self._images = images
        self._appid = ""
        self._started: datetime | None = None
        self._restored: tuple[str, datetime | None] | None = None
        self._last: Any = None

    async def async_added_to_hass(self) -> None:
        last = await self.async_get_last_state()
        if last is not None and last.attributes.get("appid"):
            # Keep the start time over a restart of HA if the same game still runs (the agent's
            # sensor may come back only after this one).
            self._restored = (
                str(last.attributes["appid"]),
                dt_util.parse_datetime(str(last.attributes.get("started") or "")),
            )
        self.async_on_remove(
            async_track_state_change_event(
                self.hass, [self._agent.game_running, self._agent.library], self._on_state_change
            )
        )
        self.async_on_remove(self._owned.async_add_listener(self._refresh))
        self.async_on_remove(self._images.async_add_listener(self._refresh))
        self._refresh()

    @callback
    def _on_state_change(self, event: Event[EventStateChangedData]) -> None:
        self._refresh()

    def _running_appid(self) -> str:
        state = self.hass.states.get(self._agent.game_running)
        if state is None or state.state != "on":
            return ""
        appid = str(state.attributes.get("appid") or "")
        return "" if appid in ("", "0") else appid

    def _name(self, appid: str) -> str:
        for game in (library_games(self.hass, self._agent) or []) + self._owned.missing:
            if str(game.get("appid")) == appid and game.get("name"):
                return str(game["name"])
        return Texts(self.hass)("game_fallback", appid=appid)

    def _picture(self, appid: str) -> str:
        images = self._images.get(appid)
        return images["header"] if images is not None else GAME_PICTURE_URL.format(appid=appid)

    @callback
    def _refresh(self) -> None:
        appid = self._running_appid()
        if self._restored is not None and appid != self._restored[0]:
            # The agent reported that no game or another one runs: the remembered start is void
            state = self.hass.states.get(self._agent.game_running)
            if state is not None and state.state in ("on", "off"):
                self._restored = None
        if appid != self._appid:
            self._appid = appid
            self._started = dt_util.utcnow() if appid else None
            if appid and self._restored is not None:
                if self._restored[0] == appid and self._restored[1] is not None:
                    self._started = self._restored[1]
                self._restored = None
        self._attr_native_value = self._name(appid) if appid else None
        self._attr_entity_picture = self._picture(appid) if appid else None
        self._attr_extra_state_attributes = {
            "appid": appid or None,
            "started": self._started.isoformat() if self._started else None,
        }
        current = (self._attr_native_value, self._attr_entity_picture, self._attr_extra_state_attributes)
        if current != self._last:
            self._last = current
            self.async_write_ha_state()
