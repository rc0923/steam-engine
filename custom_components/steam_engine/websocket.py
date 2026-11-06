"""WebSocket commands for the frontend (the dashboard card).

steam_engine/entities: the current entity IDs of this integration's entities and of the agent's.
Entity IDs can be renamed by the user, so a card cannot rely on the default ones; this answers
from the entity registry by unique ID (the same lookup the logic uses). Keys of "entities" are the
keys of the unique IDs (<entry_id>_<key>, frozen), keys of "agent" the fields of AgentEntities plus
the keys of CARD_AGENT_UNIQUE_IDS (library_free, restart_button, lock_button, close_games_button).
An agent entity that is not in the registry yet is answered with its default entity ID. The states
themselves the card reads from hass.states as usual.

steam_engine/images: the image URLs the Steam store gave for the games the integration knows
(steam_images.py), {"images": {"<appid>": {"header": "<url>", "capsule": "<url>"}}}. Only resolved
games are in it; for the others the card keeps the old CDN paths.

steam_engine/subscribe_images: the same map as a subscription, for the card. It sends the map as an
event message right after the result and again whenever answers were added or changed, or a reload
of the integration started a new instance (SIGNAL_IMAGES_UPDATED). A subscription command needs no
admin, unlike subscribing to the event steam_engine_images_updated, which Home Assistant allows only
administrators; the event is still fired, for automations. The subscription ends when the client
unsubscribes or the connection closes; while the integration is not loaded it sends nothing.
"""

from __future__ import annotations

from dataclasses import asdict
from typing import Any

import voluptuous as vol

from homeassistant.components import websocket_api
from homeassistant.core import HomeAssistant, callback
from homeassistant.helpers import entity_registry as er
from homeassistant.helpers.dispatcher import async_dispatcher_connect

from .agent_entities import PLATFORM as AGENT_PLATFORM
from .const import DOMAIN
from .steam_images import SIGNAL_IMAGES_UPDATED

# Agent entities the card reads besides those of AgentEntities (the logic does not need them)
CARD_AGENT_UNIQUE_IDS: dict[str, tuple[str, str]] = {
    "library_free": ("steam_agent_bibliothek_frei", "sensor.steam_pc_library_free"),
    "restart_button": ("steam_agent_neustarten", "button.steam_pc_restart"),
    "lock_button": ("steam_agent_sperren", "button.steam_pc_lock"),
    "close_games_button": ("steam_agent_close_games", "button.steam_pc_close_games"),
}


@callback
def async_register_websocket(hass: HomeAssistant) -> None:
    websocket_api.async_register_command(hass, ws_entities)
    websocket_api.async_register_command(hass, ws_images)
    websocket_api.async_register_command(hass, ws_subscribe_images)


@websocket_api.websocket_command({vol.Required("type"): f"{DOMAIN}/entities"})
@callback
def ws_entities(hass: HomeAssistant, connection: websocket_api.ActiveConnection, msg: dict[str, Any]) -> None:
    entries = hass.config_entries.async_loaded_entries(DOMAIN)
    if not entries:
        connection.send_error(msg["id"], "not_loaded", "Steam Engine is not set up")
        return
    entry = entries[0]
    registry = er.async_get(hass)
    prefix = f"{entry.entry_id}_"
    own = {
        item.unique_id.removeprefix(prefix): item.entity_id
        for item in er.async_entries_for_config_entry(registry, entry.entry_id)
        if item.unique_id.startswith(prefix)
    }
    agent = asdict(entry.runtime_data.agent)
    for key, (unique_id, default_entity_id) in CARD_AGENT_UNIQUE_IDS.items():
        domain = default_entity_id.split(".", 1)[0]
        agent[key] = registry.async_get_entity_id(domain, AGENT_PLATFORM, unique_id) or default_entity_id
    connection.send_result(msg["id"], {"entities": own, "agent": agent})


@websocket_api.websocket_command({vol.Required("type"): f"{DOMAIN}/images"})
@callback
def ws_images(hass: HomeAssistant, connection: websocket_api.ActiveConnection, msg: dict[str, Any]) -> None:
    entries = hass.config_entries.async_loaded_entries(DOMAIN)
    if not entries:
        connection.send_error(msg["id"], "not_loaded", "Steam Engine is not set up")
        return
    connection.send_result(msg["id"], {"images": entries[0].runtime_data.images.resolved()})


@websocket_api.websocket_command({vol.Required("type"): f"{DOMAIN}/subscribe_images"})
@callback
def ws_subscribe_images(
    hass: HomeAssistant, connection: websocket_api.ActiveConnection, msg: dict[str, Any]
) -> None:
    entries = hass.config_entries.async_loaded_entries(DOMAIN)
    if not entries:
        connection.send_error(msg["id"], "not_loaded", "Steam Engine is not set up")
        return

    @callback
    def forward(images: dict[str, dict[str, str]]) -> None:
        connection.send_message(websocket_api.event_message(msg["id"], {"images": images}))

    connection.subscriptions[msg["id"]] = async_dispatcher_connect(hass, SIGNAL_IMAGES_UPDATED, forward)
    connection.send_result(msg["id"])
    forward(entries[0].runtime_data.images.resolved())
