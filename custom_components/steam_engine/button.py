"""Buttons that install, uninstall or start the game picked in the matching select (select.py).

They start the same jobs as the actions steam_engine.install, steam_engine.uninstall and
steam_engine.launch, without waiting for the PC to wake (up to 6 min), and clear the pick. The job
belongs to the config entry: a reload cancels it, and its errors are logged (parts.start_task).
"""

from __future__ import annotations

from collections.abc import Callable, Coroutine
from typing import TYPE_CHECKING, Any

from homeassistant.components.button import ButtonEntity
from homeassistant.config_entries import ConfigEntry
from homeassistant.core import HomeAssistant
from homeassistant.exceptions import ServiceValidationError
from homeassistant.helpers.entity_platform import AddConfigEntryEntitiesCallback

from .const import DOMAIN, ENTITY_INSTALL_GAME, ENTITY_LAUNCH_GAME, ENTITY_UNINSTALL_GAME
from .game_choice import PICK_INSTALL, PICK_UNINSTALL
from .parts import start_task
from .steam_jobs import SteamJobs

if TYPE_CHECKING:
    from . import SteamEngineData

Action = Callable[[SteamJobs, str], Coroutine[Any, Any, Any]]


async def async_setup_entry(
    hass: HomeAssistant, entry: ConfigEntry, async_add_entities: AddConfigEntryEntitiesCallback
) -> None:
    data = entry.runtime_data
    async_add_entities(
        [
            GameButton(
                entry, data, "install_game", PICK_INSTALL, ENTITY_INSTALL_GAME, "mdi:download",
                lambda jobs, appid: jobs.async_install([appid]),
            ),
            GameButton(
                entry, data, "uninstall_game", PICK_UNINSTALL, ENTITY_UNINSTALL_GAME, "mdi:trash-can-outline",
                lambda jobs, appid: jobs.async_uninstall(appid),
            ),
            GameButton(
                entry, data, "launch_game", PICK_UNINSTALL, ENTITY_LAUNCH_GAME, "mdi:play",
                lambda jobs, appid: jobs.async_launch(appid),
            ),
        ]
    )


class GameButton(ButtonEntity):
    """install_game: installs the game picked in game_to_install; uninstall_game and launch_game:
    uninstall or start the game picked in installed_game."""

    _attr_should_poll = False
    _attr_has_entity_name = True

    def __init__(
        self, entry: ConfigEntry, data: SteamEngineData, key: str, pick: str, entity_id: str, icon: str, action: Action
    ) -> None:
        self._entry = entry
        self._choice = data.choice
        self._jobs = data.jobs
        self._key = key
        self._pick = pick
        self._action = action
        self._attr_unique_id = f"{entry.entry_id}_{key}"
        self._attr_device_info = entry.runtime_data.device
        self.entity_id = entity_id
        self._attr_translation_key = key
        self._attr_icon = icon

    async def async_press(self) -> None:
        appid = self._choice.get(self._pick)
        if appid is None:
            raise ServiceValidationError(translation_domain=DOMAIN, translation_key="no_game_picked")
        # Said here, as the job runs in the background and its answer would be lost
        if self._key == "launch_game" and self._jobs.game_running():
            raise ServiceValidationError(translation_domain=DOMAIN, translation_key="game_running")
        self._choice.set(self._pick, None)
        start_task(self.hass, self._entry, self._action(self._jobs, appid), self._key)
