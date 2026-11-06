"""Shared fixtures: the integration is loaded from custom_components/ of this repository."""

from __future__ import annotations

import pytest

from homeassistant.components.frontend import DATA_EXTRA_JS_URL_ES5, DATA_EXTRA_MODULE_URL, UrlManager
from homeassistant.core import HomeAssistant
from pytest_homeassistant_custom_component.common import mock_component

pytest_plugins = "pytest_homeassistant_custom_component"


@pytest.fixture(autouse=True)
def auto_enable_custom_integrations(enable_custom_integrations: None) -> None:
    """Let Home Assistant load custom_components/steam_engine in every test."""


@pytest.fixture(autouse=True)
def mock_frontend(hass: HomeAssistant) -> None:
    """The integration depends on the frontend (it serves the dashboard card). The real frontend needs
    the package home-assistant-frontend, which the test requirements do not install (its setup
    fails on "import hass_frontend"), and pulls in many other integrations. So it counts as set up
    here, with the lists of extra module URLs it would create (add_extra_js_url adds to them)."""
    mock_component(hass, "frontend")
    hass.data[DATA_EXTRA_MODULE_URL] = UrlManager(lambda *_: None, [])
    hass.data[DATA_EXTRA_JS_URL_ES5] = UrlManager(lambda *_: None, [])
