"""Binary sensors: PC safe to shut down, Steam really downloads, PC busy by a plugin."""

from __future__ import annotations

from typing import Any

from homeassistant.components.binary_sensor import BinarySensorDeviceClass, BinarySensorEntity
from homeassistant.config_entries import ConfigEntry
from homeassistant.core import HomeAssistant, callback
from homeassistant.helpers.entity_platform import AddConfigEntryEntitiesCallback
from homeassistant.helpers.restore_state import RestoredExtraData, RestoreEntity
from homeassistant.util import dt as dt_util

from .const import ENTITY_PLUGIN_BUSY, ENTITY_STEAM_BUSY, SAFE_SENSOR_ENTITY_ID
from .pc_power import PcPower
from .plugin_busy import PluginBusy
from .steam_progress import SteamProgress


async def async_setup_entry(
    hass: HomeAssistant, entry: ConfigEntry, async_add_entities: AddConfigEntryEntitiesCallback
) -> None:
    data = entry.runtime_data
    async_add_entities(
        [
            SafeToShutDownSensor(entry, data.power),
            SteamBusySensor(entry, data.progress),
            PluginBusySensor(entry, data.plugin_busy),
        ]
    )


class SafeToShutDownSensor(BinarySensorEntity, RestoreEntity):
    """On when the PC is idle long enough and nothing keeps it busy.

    Attributes safe_since, and off_at: when an automatically woken PC will shut down (for a countdown).
    Keeps over a restart which idle time the idle prompt was sent for (not shown).
    """

    _attr_should_poll = False
    _attr_icon = "mdi:power-sleep"
    _attr_has_entity_name = True
    _attr_translation_key = "safe_to_shut_down"

    def __init__(self, entry: ConfigEntry, power: PcPower) -> None:
        self._power = power
        self._attr_unique_id = f"{entry.entry_id}_safe_to_shut_down"
        self._attr_device_info = entry.runtime_data.device
        self.entity_id = SAFE_SENSOR_ENTITY_ID
        self._last: tuple[Any, ...] | None = None

    async def async_added_to_hass(self) -> None:
        extra = await self.async_get_last_extra_data()
        if extra is not None:
            self._power.restore_prompted_input(extra.as_dict().get("idle_prompt_for"))
        self.async_on_remove(self._power.async_add_listener(self._on_update))
        self._on_update()

    @property
    def is_on(self) -> bool:
        return self._power.safe

    @property
    def extra_restore_state_data(self) -> RestoredExtraData:
        prompted = self._power.prompted_input
        return RestoredExtraData({"idle_prompt_for": prompted.isoformat() if prompted else None})

    @property
    def extra_state_attributes(self) -> dict[str, Any]:
        return {
            "safe_since": self._power.safe_since.isoformat() if self._power.safe_since else None,
            "off_at": self._power.auto_off_at.isoformat() if self._power.auto_off_at else None,
        }

    @callback
    def _on_update(self) -> None:
        current = (self._power.safe, self._power.safe_since, self._power.auto_off_at)
        if current != self._last:
            self._last = current
            self.async_write_ha_state()


class SteamBusySensor(BinarySensorEntity, RestoreEntity):
    """On while the PC is on and our job runs with progress in the last 6 h (also between two
    of its games, protocol.job_active), while a job is handed to the agent, or while the Steam
    client itself downloads (agent). Keeps the PC from shutting down.

    Attribute last_progress: last real progress of our job in any phase.
    """

    _attr_should_poll = False
    _attr_has_entity_name = True
    _attr_translation_key = "steam_busy"
    _attr_device_class = BinarySensorDeviceClass.RUNNING

    def __init__(self, entry: ConfigEntry, progress: SteamProgress) -> None:
        self._progress = progress
        self._attr_unique_id = f"{entry.entry_id}_steam_busy"
        self._attr_device_info = entry.runtime_data.device
        self.entity_id = ENTITY_STEAM_BUSY
        self._last: tuple[Any, ...] | None = None

    async def async_added_to_hass(self) -> None:
        last = await self.async_get_last_state()
        restored = last.attributes.get("last_progress") if last else None
        if restored:
            self._progress.restore(dt_util.parse_datetime(str(restored)))
        self.async_on_remove(self._progress.async_add_listener(self._on_update))
        self._on_update()

    @property
    def is_on(self) -> bool:
        return self._progress.busy

    @property
    def extra_state_attributes(self) -> dict[str, Any]:
        return self._progress.attributes

    @callback
    def _on_update(self) -> None:
        current = (self._progress.busy, self._progress.last_progress)
        if current != self._last:
            self._last = current
            self.async_write_ha_state()


class PluginBusySensor(BinarySensorEntity):
    """On while an entity with the label "PC busy" is busy (plugin_busy.py). Blocks shutting down.

    Attribute busy_by: names of the busy entities.
    """

    _attr_should_poll = False
    _attr_has_entity_name = True
    _attr_translation_key = "plugin_busy"
    _attr_icon = "mdi:puzzle-check-outline"

    def __init__(self, entry: ConfigEntry, plugin_busy: PluginBusy) -> None:
        self._plugin_busy = plugin_busy
        self._attr_unique_id = f"{entry.entry_id}_plugin_busy"
        self._attr_device_info = entry.runtime_data.device
        self.entity_id = ENTITY_PLUGIN_BUSY

    async def async_added_to_hass(self) -> None:
        self.async_on_remove(self._plugin_busy.async_add_listener(self.async_write_ha_state))

    @property
    def is_on(self) -> bool:
        return self._plugin_busy.busy

    @property
    def extra_state_attributes(self) -> dict[str, Any]:
        return {"busy_by": self._plugin_busy.names()}
