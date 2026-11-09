"""Push notifications through the notify service chosen on the settings page."""

from __future__ import annotations

import logging
from typing import Any

from homeassistant.core import HomeAssistant

from .pc import UNNAMED

_LOGGER = logging.getLogger(__name__)

# Tags of the pushes (of the unnamed PC, pc.py): a push replaces the one with the same tag on the
# phone. Fixed, as automations may clear a push by its tag.
TAG_PC_IDLE = UNNAMED.tag("steam_engine_pc_idle")
TAG_AUTO_OFF_REMINDER = UNNAMED.tag("steam_engine_auto_off_reminder")
TAG_PC_LOCK = UNNAMED.tag("steam_engine_pc_lock")
TAG_PROGRESS = UNNAMED.tag("steam_engine_progress")  # start, progress and result of a job, and new updates
TAG_STALLED = UNNAMED.tag("steam_engine_stalled")  # shared by the stalled and the aborted push
TAG_AGENT = UNNAMED.tag("steam_engine_agent")
TAG_UNINSTALL = UNNAMED.tag("steam_engine_uninstall")
TAG_UNINSTALL_ASK = UNNAMED.tag("steam_engine_uninstall_ask")
TAG_LAUNCH = UNNAMED.tag("steam_engine_launch")
TAG_PURCHASE = UNNAMED.tag("steam_engine_new_purchase")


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
    service = (service or "").removeprefix("notify.")  # saved with the prefix before 0.5
    if not service or not hass.services.has_service("notify", service):
        _LOGGER.warning("Notify service notify.%s not found, message dropped: %s", service, data.get("title"))
        return
    data = _without_empty_links(data)
    hass.async_create_task(hass.services.async_call("notify", service, data, blocking=False))
