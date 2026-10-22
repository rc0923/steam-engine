"""Switches: office PC, auto off, wake flag (step 14c) and new purchases (step 13j).

The entity IDs are kept from the former template switch switch.buro_pc and the helpers
input_boolean.steam_neukaeufe_automatisch_laden; the two PC flags were input_booleans
(pc_automatisch_ausschalten, buro_pc_von_automation_geweckt) and keep their object ID.
"""

from __future__ import annotations

from typing import Any

from homeassistant.components.switch import SwitchEntity
from homeassistant.config_entries import ConfigEntry
from homeassistant.const import STATE_ON
from homeassistant.core import HomeAssistant, callback
from homeassistant.helpers.entity_platform import AddConfigEntryEntitiesCallback
from homeassistant.helpers.restore_state import RestoreEntity

from .const import (
    ENTITY_AUTO_INSTALL_PURCHASES,
    ENTITY_AUTO_OFF_ENABLED,
    ENTITY_PC,
    ENTITY_WOKEN_BY_AUTOMATION,
    LEGACY_AUTO_INSTALL_PURCHASES,
    LEGACY_AUTO_OFF_ENABLED,
    LEGACY_WOKEN_BY_AUTOMATION,
)
from .pc_power import PcPower


async def async_setup_entry(
    hass: HomeAssistant, entry: ConfigEntry, async_add_entities: AddConfigEntryEntitiesCallback
) -> None:
    async_add_entities(
        [
            PcSwitch(entry, entry.runtime_data.power),
            StoredSwitch(
                entry,
                "auto_off_enabled",
                ENTITY_AUTO_OFF_ENABLED,
                LEGACY_AUTO_OFF_ENABLED,
                "PC automatisch ausschalten",
                "mdi:power-sleep",
            ),
            StoredSwitch(
                entry,
                "woken_by_automation",
                ENTITY_WOKEN_BY_AUTOMATION,
                LEGACY_WOKEN_BY_AUTOMATION,
                "Büro-PC von Automation geweckt",
                "mdi:alarm",
            ),
            StoredSwitch(
                entry,
                "auto_install_purchases",
                ENTITY_AUTO_INSTALL_PURCHASES,
                LEGACY_AUTO_INSTALL_PURCHASES,
                "Steam Neukäufe automatisch laden",
                "mdi:cart-arrow-down",
            ),
        ]
    )


class PcSwitch(SwitchEntity):
    """The office PC: on while reachable or the agent reports. On wakes it (without the wake flag),
    off shuts it down unless Steam downloads or a plugin keeps it busy (then a push)."""

    _attr_should_poll = False
    _attr_name = "Büro PC"
    _attr_icon = "mdi:desktop-tower-monitor"

    def __init__(self, entry: ConfigEntry, power: PcPower) -> None:
        self._power = power
        self._attr_unique_id = f"{entry.entry_id}_pc"
        self.entity_id = ENTITY_PC

    async def async_added_to_hass(self) -> None:
        self.async_on_remove(self._power.async_add_listener(self._on_update))
        self._on_update()

    @callback
    def _on_update(self) -> None:
        is_on = self._power.pc_on()
        if is_on != self._attr_is_on:
            self._attr_is_on = is_on
            self.async_write_ha_state()

    async def async_turn_on(self, **kwargs: Any) -> None:
        await self._power.async_pc_turn_on()

    async def async_turn_off(self, **kwargs: Any) -> None:
        await self._power.async_pc_turn_off()


class StoredSwitch(SwitchEntity, RestoreEntity):
    """A plain on/off setting that survives restarts; on the first start it takes over the former helper.

    - auto_install_purchases: games bought on Steam are installed at once (read by steam_owned.py)
    - auto_off_enabled: main switch for auto off, idle prompt and reminder (pc_power.py)
    - woken_by_automation: set by every wake path, allows auto off; pc_power.py resets it
    """

    _attr_should_poll = False

    def __init__(self, entry: ConfigEntry, key: str, entity_id: str, legacy: str, name: str, icon: str) -> None:
        self._attr_unique_id = f"{entry.entry_id}_{key}"
        self.entity_id = entity_id
        self._legacy = legacy
        self._attr_name = name
        self._attr_icon = icon
        self._attr_is_on = False

    async def async_added_to_hass(self) -> None:
        last = await self.async_get_last_state()
        if last is not None:
            self._attr_is_on = last.state == STATE_ON
        else:
            # First start: take over the former helper
            legacy = self.hass.states.get(self._legacy)
            self._attr_is_on = legacy is not None and legacy.state == STATE_ON

    async def async_turn_on(self, **kwargs: Any) -> None:
        self._attr_is_on = True
        self.async_write_ha_state()

    async def async_turn_off(self, **kwargs: Any) -> None:
        self._attr_is_on = False
        self.async_write_ha_state()
