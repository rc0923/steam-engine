"""Buttons that install or uninstall the game picked in the matching select (select.py).

They start the same jobs as the actions steam_engine.install and steam_engine.uninstall, without
waiting for the PC to wake (up to 6 min), and clear the pick.
"""

from __future__ import annotations

from typing import TYPE_CHECKING

from homeassistant.components.button import ButtonEntity
from homeassistant.config_entries import ConfigEntry
from homeassistant.core import HomeAssistant
from homeassistant.exceptions import ServiceValidationError
from homeassistant.helpers.entity_platform import AddConfigEntryEntitiesCallback

from .const import DOMAIN, ENTITY_INSTALL_GAME, ENTITY_UNINSTALL_GAME
from .game_choice import PICK_INSTALL, PICK_UNINSTALL

if TYPE_CHECKING:
    from . import SteamEngineData


async def async_setup_entry(
    hass: HomeAssistant, entry: ConfigEntry, async_add_entities: AddConfigEntryEntitiesCallback
) -> None:
    data = entry.runtime_data
    async_add_entities(
        [
            GameButton(entry, data, "install_game", PICK_INSTALL, ENTITY_INSTALL_GAME, "mdi:download"),
            GameButton(entry, data, "uninstall_game", PICK_UNINSTALL, ENTITY_UNINSTALL_GAME, "mdi:trash-can-outline"),
        ]
    )


class GameButton(ButtonEntity):
    """install_game: installs the game picked in game_to_install; uninstall_game: uninstalls the
    game picked in installed_game."""

    _attr_should_poll = False
    _attr_has_entity_name = True

    def __init__(self, entry: ConfigEntry, data: SteamEngineData, key: str, pick: str, entity_id: str, icon: str) -> None:
        self._entry = entry
        self._choice = data.choice
        self._jobs = data.jobs
        self._key = key
        self._pick = pick
        self._attr_unique_id = f"{entry.entry_id}_{key}"
        self._attr_device_info = entry.runtime_data.device
        self.entity_id = entity_id
        self._attr_translation_key = key
        self._attr_icon = icon

    async def async_press(self) -> None:
        appid = self._choice.get(self._pick)
        if appid is None:
            raise ServiceValidationError(translation_domain=DOMAIN, translation_key="no_game_picked")
        self._choice.set(self._pick, None)
        job = self._jobs.async_install([appid]) if self._pick == PICK_INSTALL else self._jobs.async_uninstall(appid)
        self._entry.async_create_background_task(self.hass, job, f"steam_engine {self._key}")
