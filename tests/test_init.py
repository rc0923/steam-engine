"""The set-up integration: picking a game, the buttons, auto update of the picked game, the hint
under Repairs while the PC side has not reported. Nothing here waits for the PC (no job is started)."""

from __future__ import annotations

from datetime import timedelta

import pytest

from homeassistant.const import ATTR_ENTITY_ID
from homeassistant.core import HomeAssistant
from homeassistant.exceptions import ServiceValidationError
from homeassistant.helpers import issue_registry as ir
from homeassistant.util import dt as dt_util
from pytest_homeassistant_custom_component.common import MockConfigEntry, async_fire_time_changed

from custom_components.steam_engine.const import (
    DOMAIN,
    ENTITY_AUTO_UPDATE_PICKED,
    ENTITY_GAME_TO_INSTALL,
    ENTITY_INSTALLED_GAME,
    ENTITY_INSTALL_GAME,
    ENTITY_LAUNCH_GAME,
    ENTITY_UNINSTALL_GAME,
    merged_options,
)

# Default entity IDs of the agent (used while the agent has not reported)
LIBRARY = "sensor.steam_pc_library"
GAME_RUNNING = "binary_sensor.steam_pc_game_running"
GAMES = [
    {"appid": "10", "name": "Beta"},
    {"appid": "20", "name": "Alpha"},
    {"appid": "30", "name": "Alpha"},
    {"appid": "40", "name": "Gamma", "unavailable": True},  # drive not there
]


@pytest.fixture
async def entry(hass: HomeAssistant) -> MockConfigEntry:
    hass.states.async_set(LIBRARY, str(len(GAMES)), {"games": GAMES})
    entry = MockConfigEntry(domain=DOMAIN, data={}, options=merged_options({}))
    entry.add_to_hass(hass)
    assert await hass.config_entries.async_setup(entry.entry_id)
    await hass.async_block_till_done()
    yield entry
    assert await hass.config_entries.async_unload(entry.entry_id)
    await hass.async_block_till_done()


async def _pick(hass: HomeAssistant, entity_id: str, option: str) -> None:
    await hass.services.async_call(
        "select", "select_option", {ATTR_ENTITY_ID: entity_id, "option": option}, blocking=True
    )


async def test_entities_on_the_device(hass: HomeAssistant, entry: MockConfigEntry) -> None:
    for entity_id in (
        ENTITY_GAME_TO_INSTALL,
        ENTITY_INSTALLED_GAME,
        ENTITY_INSTALL_GAME,
        ENTITY_UNINSTALL_GAME,
        ENTITY_LAUNCH_GAME,
        ENTITY_AUTO_UPDATE_PICKED,
    ):
        assert hass.states.get(entity_id) is not None, entity_id


async def test_installed_game_options(hass: HomeAssistant, entry: MockConfigEntry) -> None:
    state = hass.states.get(ENTITY_INSTALLED_GAME)
    # Sorted by name, a shared name gets the app ID, a game on a missing drive is left out
    assert state.attributes["options"] == ["Alpha (20)", "Alpha (30)", "Beta"]
    assert state.state == "unknown"


async def test_buttons_need_a_pick(hass: HomeAssistant, entry: MockConfigEntry) -> None:
    for entity_id in (ENTITY_INSTALL_GAME, ENTITY_UNINSTALL_GAME, ENTITY_LAUNCH_GAME):
        with pytest.raises(ServiceValidationError):
            await hass.services.async_call("button", "press", {ATTR_ENTITY_ID: entity_id}, blocking=True)


async def test_launch_refused_while_a_game_runs(hass: HomeAssistant, entry: MockConfigEntry) -> None:
    hass.states.async_set(GAME_RUNNING, "on", {"appid": "20"})
    await _pick(hass, ENTITY_INSTALLED_GAME, "Beta")
    with pytest.raises(ServiceValidationError) as err:
        await hass.services.async_call("button", "press", {ATTR_ENTITY_ID: ENTITY_LAUNCH_GAME}, blocking=True)
    assert err.value.translation_key == "game_running"
    # The pick stays, so it can be started once the other game ends
    assert hass.states.get(ENTITY_INSTALLED_GAME).state == "Beta"
    response = await hass.services.async_call(
        DOMAIN, "launch", {"appid": "10"}, blocking=True, return_response=True
    )
    assert response == {"sent": False, "reason": "game_running"}


async def test_auto_update_of_the_picked_game(hass: HomeAssistant, entry: MockConfigEntry) -> None:
    jobs = entry.runtime_data.jobs
    with pytest.raises(ServiceValidationError):
        await hass.services.async_call("switch", "turn_on", {ATTR_ENTITY_ID: ENTITY_AUTO_UPDATE_PICKED}, blocking=True)

    await _pick(hass, ENTITY_INSTALLED_GAME, "Alpha (30)")
    assert hass.states.get(ENTITY_AUTO_UPDATE_PICKED).state == "off"
    await hass.services.async_call("switch", "turn_on", {ATTR_ENTITY_ID: ENTITY_AUTO_UPDATE_PICKED}, blocking=True)
    assert jobs.auto_update == ["30"]
    assert hass.states.get(ENTITY_AUTO_UPDATE_PICKED).state == "on"

    # Another pick shows that game's setting
    await _pick(hass, ENTITY_INSTALLED_GAME, "Beta")
    assert hass.states.get(ENTITY_AUTO_UPDATE_PICKED).state == "off"

    await _pick(hass, ENTITY_INSTALLED_GAME, "Alpha (30)")
    await hass.services.async_call("switch", "turn_off", {ATTR_ENTITY_ID: ENTITY_AUTO_UPDATE_PICKED}, blocking=True)
    assert jobs.auto_update == []


async def test_pick_ends_after_ten_minutes(hass: HomeAssistant, entry: MockConfigEntry) -> None:
    await _pick(hass, ENTITY_INSTALLED_GAME, "Beta")
    assert hass.states.get(ENTITY_INSTALLED_GAME).state == "Beta"
    async_fire_time_changed(hass, dt_util.utcnow() + timedelta(minutes=9))
    await hass.async_block_till_done()
    assert hass.states.get(ENTITY_INSTALLED_GAME).state == "Beta"
    async_fire_time_changed(hass, dt_util.utcnow() + timedelta(minutes=11))
    await hass.async_block_till_done()
    assert hass.states.get(ENTITY_INSTALLED_GAME).state == "unknown"


async def test_pick_ends_when_the_game_leaves_the_list(hass: HomeAssistant, entry: MockConfigEntry) -> None:
    await _pick(hass, ENTITY_INSTALLED_GAME, "Beta")
    hass.states.async_set(LIBRARY, "1", {"games": [{"appid": "20", "name": "Alpha"}]})
    await hass.async_block_till_done()
    state = hass.states.get(ENTITY_INSTALLED_GAME)
    assert state.state == "unknown"
    assert state.attributes["options"] == ["Alpha"]


async def test_hint_while_the_pc_side_has_not_reported(hass: HomeAssistant, entry: MockConfigEntry) -> None:
    # No agent entity in the entity registry: the PC side has not reported yet
    assert ir.async_get(hass).async_get_issue(DOMAIN, "agent_missing") is not None
