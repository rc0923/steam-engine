"""Set-up dialog and settings page: the Steam account is checked only when key or Steam ID changed."""

from __future__ import annotations

from typing import Any
from unittest.mock import patch

from homeassistant.config_entries import SOURCE_USER
from homeassistant.core import HomeAssistant
from homeassistant.data_entry_flow import FlowResultType
from pytest_homeassistant_custom_component.common import MockConfigEntry
from pytest_homeassistant_custom_component.test_util.aiohttp import AiohttpClientMocker

from custom_components.steam_engine.const import (
    CONF_API_KEY,
    CONF_STEAM_ID,
    DEFAULT_OPTIONS,
    DOMAIN,
    SECTION_PC,
    SECTION_STEAM,
    merged_options,
)
from custom_components.steam_engine.steam_owned import OWNED_URL

STEAM_ID = "76561198000000001"
OWNED_OK = {"response": {"game_count": 1, "games": [{"appid": 10}]}}


def _form_input(api_key: str = "", steam_id: str = "", options: dict | None = None) -> dict[str, Any]:
    """What the form sends: every section, without the empty entity fields."""
    data = merged_options(options or DEFAULT_OPTIONS)
    data[SECTION_PC] = {k: v for k, v in data[SECTION_PC].items() if v}
    data[SECTION_STEAM][CONF_API_KEY] = api_key
    data[SECTION_STEAM][CONF_STEAM_ID] = steam_id
    return data


async def _start(hass: HomeAssistant) -> str:
    result = await hass.config_entries.flow.async_init(DOMAIN, context={"source": SOURCE_USER})
    assert result["type"] is FlowResultType.FORM
    return result["flow_id"]


async def test_setup_without_steam_account(hass: HomeAssistant, aioclient_mock: AiohttpClientMocker) -> None:
    flow_id = await _start(hass)
    with patch("custom_components.steam_engine.async_setup_entry", return_value=True):
        result = await hass.config_entries.flow.async_configure(flow_id, _form_input())
    assert result["type"] is FlowResultType.CREATE_ENTRY
    assert aioclient_mock.call_count == 0


async def test_setup_stores_steam_id64_of_profile_url(hass: HomeAssistant, aioclient_mock: AiohttpClientMocker) -> None:
    aioclient_mock.get(OWNED_URL, json=OWNED_OK)
    flow_id = await _start(hass)
    with patch("custom_components.steam_engine.async_setup_entry", return_value=True):
        result = await hass.config_entries.flow.async_configure(
            flow_id, _form_input("KEY", f"https://steamcommunity.com/profiles/{STEAM_ID}/")
        )
    assert result["type"] is FlowResultType.CREATE_ENTRY
    assert result["options"][SECTION_STEAM][CONF_STEAM_ID] == STEAM_ID


async def test_setup_shows_rejected_key(hass: HomeAssistant, aioclient_mock: AiohttpClientMocker) -> None:
    aioclient_mock.get(OWNED_URL, status=403)
    flow_id = await _start(hass)
    result = await hass.config_entries.flow.async_configure(flow_id, _form_input("BAD", STEAM_ID))
    assert result["type"] is FlowResultType.FORM
    assert result["errors"] == {"base": "invalid_api_key"}


async def test_options_unchanged_account_is_not_checked(
    hass: HomeAssistant, aioclient_mock: AiohttpClientMocker
) -> None:
    stored = merged_options({SECTION_STEAM: {CONF_API_KEY: "KEY", CONF_STEAM_ID: STEAM_ID}})
    entry = MockConfigEntry(domain=DOMAIN, data={}, options=stored)
    entry.add_to_hass(hass)
    result = await hass.config_entries.options.async_init(entry.entry_id)
    assert result["type"] is FlowResultType.FORM
    with patch("custom_components.steam_engine.async_setup_entry", return_value=True):
        result = await hass.config_entries.options.async_configure(
            result["flow_id"], _form_input("KEY", STEAM_ID, stored)
        )
    assert result["type"] is FlowResultType.CREATE_ENTRY
    assert aioclient_mock.call_count == 0


async def test_options_private_profile_is_shown(hass: HomeAssistant, aioclient_mock: AiohttpClientMocker) -> None:
    aioclient_mock.get(OWNED_URL, json={"response": {}})
    entry = MockConfigEntry(domain=DOMAIN, data={}, options=merged_options({}))
    entry.add_to_hass(hass)
    result = await hass.config_entries.options.async_init(entry.entry_id)
    result = await hass.config_entries.options.async_configure(result["flow_id"], _form_input("KEY", STEAM_ID))
    assert result["type"] is FlowResultType.FORM
    assert result["errors"] == {"base": "profile_private"}
