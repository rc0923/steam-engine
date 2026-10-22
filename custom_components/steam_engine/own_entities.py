"""Entities of this integration, looked up by unique ID (step 16a).

The logic reads the state of some of its own entities (the PC switch, the auto off switches, the
busy sensors). Their entity IDs differ from setup to setup (kept from an older setup, renamed by
the user, or generated for a new one), so they are looked up in the entity registry on every use.
That is a dictionary lookup, and it follows renames. Before the entity exists (first start) the
entity ID it is created with is used.
"""

from __future__ import annotations

from homeassistant.core import HomeAssistant
from homeassistant.helpers import entity_registry as er

from .const import (
    DOMAIN,
    ENTITY_AUTO_INSTALL_PURCHASES,
    ENTITY_AUTO_OFF_ENABLED,
    ENTITY_PC,
    ENTITY_PLUGIN_BUSY,
    ENTITY_STEAM_BUSY,
    ENTITY_WOKEN_BY_AUTOMATION,
    NOT_INSTALLED_SENSOR_ENTITY_ID,
)


class OwnEntities:
    """Current entity IDs of this integration's entities that the logic reads or switches."""

    def __init__(self, hass: HomeAssistant, entry_id: str) -> None:
        self._registry = er.async_get(hass)
        self._entry_id = entry_id

    def _find(self, domain: str, key: str, fallback: str) -> str:
        found = self._registry.async_get_entity_id(domain, DOMAIN, f"{self._entry_id}_{key}")
        return found or fallback

    @property
    def pc(self) -> str:
        return self._find("switch", "pc", ENTITY_PC)

    @property
    def auto_off_enabled(self) -> str:
        return self._find("switch", "auto_off_enabled", ENTITY_AUTO_OFF_ENABLED)

    @property
    def woken_by_automation(self) -> str:
        return self._find("switch", "woken_by_automation", ENTITY_WOKEN_BY_AUTOMATION)

    @property
    def auto_install_purchases(self) -> str:
        return self._find("switch", "auto_install_purchases", ENTITY_AUTO_INSTALL_PURCHASES)

    @property
    def steam_busy(self) -> str:
        return self._find("binary_sensor", "steam_busy", ENTITY_STEAM_BUSY)

    @property
    def plugin_busy(self) -> str:
        return self._find("binary_sensor", "plugin_busy", ENTITY_PLUGIN_BUSY)

    @property
    def not_installed(self) -> str:
        return self._find("sensor", "not_installed", NOT_INSTALLED_SENSOR_ENTITY_ID)
