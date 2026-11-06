"""The WebSocket commands for the dashboard card: steam_engine/entities (the current entity IDs) and
steam_engine/images (the image URLs the Steam store gave)."""

from __future__ import annotations

from homeassistant.core import HomeAssistant
from homeassistant.helpers import entity_registry as er
from homeassistant.setup import async_setup_component
from homeassistant.util import dt as dt_util
from pytest_homeassistant_custom_component.common import MockConfigEntry
from pytest_homeassistant_custom_component.typing import WebSocketGenerator

from custom_components.steam_engine.const import (
    DOMAIN,
    ENTITY_INSTALLED_GAME,
    ENTITY_PC,
    UPDATES_SENSOR_ENTITY_ID,
    merged_options,
)
from custom_components.steam_engine.steam_images import (
    STORAGE_KEY as IMAGES_STORAGE_KEY,
    STORAGE_VERSION as IMAGES_STORAGE_VERSION,
)


async def _entities(hass_ws_client: WebSocketGenerator, hass: HomeAssistant) -> dict:
    client = await hass_ws_client(hass)
    await client.send_json_auto_id({"type": "steam_engine/entities"})
    return await client.receive_json()


async def test_entities_by_unique_id(hass: HomeAssistant, hass_ws_client: WebSocketGenerator) -> None:
    entry = MockConfigEntry(domain=DOMAIN, data={}, options=merged_options({}))
    entry.add_to_hass(hass)
    assert await hass.config_entries.async_setup(entry.entry_id)
    await hass.async_block_till_done()

    msg = await _entities(hass_ws_client, hass)
    assert msg["success"]
    own, agent = msg["result"]["entities"], msg["result"]["agent"]
    assert len(own) == 19
    assert own["pc"] == ENTITY_PC
    assert own["updates"] == UPDATES_SENSOR_ENTITY_ID
    assert own["installed_game"] == ENTITY_INSTALLED_GAME
    # The agent has not reported: its default entity IDs
    assert agent["library"] == "sensor.steam_pc_library"
    assert agent["library_free"] == "sensor.steam_pc_library_free"
    assert agent["restart_button"] == "button.steam_pc_restart"
    assert agent["lock_button"] == "button.steam_pc_lock"
    assert agent["close_games_button"] == "button.steam_pc_close_games"

    # A renamed entity is answered with its new entity ID
    registry = er.async_get(hass)
    registry.async_update_entity(UPDATES_SENSOR_ENTITY_ID, new_entity_id="sensor.my_updates")
    await hass.async_block_till_done()
    msg = await _entities(hass_ws_client, hass)
    assert msg["result"]["entities"]["updates"] == "sensor.my_updates"

    # An agent button is found by its unique ID, under whatever entity ID it has
    lock = registry.async_get_or_create("button", "mqtt", "steam_agent_sperren")
    registry.async_update_entity(lock.entity_id, new_entity_id="button.my_pc_lock")
    await hass.async_block_till_done()
    msg = await _entities(hass_ws_client, hass)
    assert msg["result"]["agent"]["lock_button"] == "button.my_pc_lock"
    assert msg["result"]["agent"]["restart_button"] == "button.steam_pc_restart"
    close = registry.async_get_or_create("button", "mqtt", "steam_agent_close_games")
    registry.async_update_entity(close.entity_id, new_entity_id="button.my_pc_close_games")
    await hass.async_block_till_done()
    msg = await _entities(hass_ws_client, hass)
    assert msg["result"]["agent"]["close_games_button"] == "button.my_pc_close_games"

    assert await hass.config_entries.async_unload(entry.entry_id)
    await hass.async_block_till_done()


async def test_error_without_entry(hass: HomeAssistant, hass_ws_client: WebSocketGenerator) -> None:
    assert await async_setup_component(hass, DOMAIN, {})
    msg = await _entities(hass_ws_client, hass)
    assert not msg["success"]
    assert msg["error"]["code"] == "not_loaded"


async def test_images(hass: HomeAssistant, hass_ws_client: WebSocketGenerator, hass_storage: dict) -> None:
    header = "https://shared.akamai.steamstatic.com/store_item_assets/steam/apps/10/abc/header.jpg"
    capsule = "https://shared.akamai.steamstatic.com/store_item_assets/steam/apps/10/abc/capsule_231x87.jpg"
    fetched = dt_util.utcnow().isoformat()
    hass_storage[IMAGES_STORAGE_KEY] = {
        "version": IMAGES_STORAGE_VERSION,
        "minor_version": 1,
        "key": IMAGES_STORAGE_KEY,
        "data": {
            "apps": {
                "10": {"header": header, "capsule": capsule, "fetched": fetched},
                "20": {"failed": True, "fetched": fetched},
            }
        },
    }
    entry = MockConfigEntry(domain=DOMAIN, data={}, options=merged_options({}))
    entry.add_to_hass(hass)
    assert await hass.config_entries.async_setup(entry.entry_id)
    await hass.async_block_till_done()

    client = await hass_ws_client(hass)
    await client.send_json_auto_id({"type": "steam_engine/images"})
    msg = await client.receive_json()
    assert msg["success"]
    # Only the resolved games, without the time of the answer
    assert msg["result"] == {"images": {"10": {"header": header, "capsule": capsule}}}

    assert await hass.config_entries.async_unload(entry.entry_id)
    await hass.async_block_till_done()


async def test_images_error_without_entry(hass: HomeAssistant, hass_ws_client: WebSocketGenerator) -> None:
    assert await async_setup_component(hass, DOMAIN, {})
    client = await hass_ws_client(hass)
    await client.send_json_auto_id({"type": "steam_engine/images"})
    msg = await client.receive_json()
    assert not msg["success"]
    assert msg["error"]["code"] == "not_loaded"
