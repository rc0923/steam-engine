"""Push notifications through the notify service chosen on the settings page."""

from __future__ import annotations

import logging
from typing import Any

from homeassistant.core import HomeAssistant

_LOGGER = logging.getLogger(__name__)


def _without_empty_links(data: dict[str, Any]) -> dict[str, Any]:
    """The links on the settings page are optional: drop an empty click target and "open" buttons without one."""
    extra = data.get("data")
    if not isinstance(extra, dict):
        return data
    extra = dict(extra)
    if not extra.get("clickAction"):
        extra.pop("clickAction", None)
    if "actions" in extra:
        actions = [a for a in extra["actions"] if not (a.get("action") == "URI" and not a.get("uri"))]
        if actions:
            extra["actions"] = actions
        else:
            extra.pop("actions")
    return {**data, "data": extra}


def send_push(hass: HomeAssistant, service: str, data: dict[str, Any]) -> None:
    """Send without waiting. A missing service only logs, it must not stop the caller."""
    if not service or not hass.services.has_service("notify", service):
        _LOGGER.warning("Notify service notify.%s not found, message dropped: %s", service, data.get("title"))
        return
    data = _without_empty_links(data)
    hass.async_create_task(hass.services.async_call("notify", service, data, blocking=False))
