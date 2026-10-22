"""Entities of the Steam agent and install.ps1 on the PC (step 14a).

They come by MQTT discovery with fixed unique IDs, but their entity IDs differ from setup to setup
(they follow the device name, or were renamed). So the integration looks them up in the entity
registry by unique ID. One that is not there yet (agent never ran) falls back to the entity ID
discovery would give it; after the agent's first run, reload the integration.
"""

from __future__ import annotations

from dataclasses import dataclass, fields
import logging

from homeassistant.core import HomeAssistant
from homeassistant.helpers import entity_registry as er

_LOGGER = logging.getLogger(__name__)

PLATFORM = "mqtt"

# field: (domain, unique_id). Fallback entity ID: <domain>.<unique_id> (discovery object_id).
UNIQUE_IDS: dict[str, tuple[str, str]] = {
    "library": ("sensor", "steam_bibliothek"),
    "install_status": ("sensor", "steam_installation_status"),
    "history": ("sensor", "steam_verlauf"),
    "agent_online": ("binary_sensor", "steam_agent_online"),
    "steam_loading": ("binary_sensor", "steam_agent_steam_laedt"),
    "steam_running": ("binary_sensor", "steam_agent_steam_laeuft"),
    "game_running": ("binary_sensor", "steam_agent_spiel_laeuft"),
    "last_input": ("sensor", "steam_agent_zuletzt_aktiv"),
    "network": ("sensor", "steam_agent_netzwerk"),
    "shutdown_button": ("button", "steam_agent_herunterfahren"),
}


@dataclass(frozen=True)
class AgentEntities:
    """Entity IDs of the PC side, resolved once at setup."""

    library: str
    install_status: str
    history: str
    agent_online: str
    steam_loading: str
    steam_running: str
    game_running: str
    last_input: str
    network: str
    shutdown_button: str


def resolve_agent_entities(hass: HomeAssistant) -> AgentEntities:
    registry = er.async_get(hass)
    found: dict[str, str] = {}
    missing: list[str] = []
    for field in fields(AgentEntities):
        domain, unique_id = UNIQUE_IDS[field.name]
        entity_id = registry.async_get_entity_id(domain, PLATFORM, unique_id)
        if entity_id is None:
            entity_id = f"{domain}.{unique_id}"
            missing.append(entity_id)
        found[field.name] = entity_id
    if missing:
        _LOGGER.warning(
            "Steam agent entities not found yet (has the agent run on the PC?), using %s; "
            "reload Steam Engine after the agent's first start",
            ", ".join(missing),
        )
    return AgentEntities(**found)
