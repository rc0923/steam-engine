"""Hints under Settings > Repairs for problems the user has to fix. Each one goes away by itself
once its cause is gone.

- agent_missing: the agent's entities are not there (PC side not set up yet); the integration
  reloads by itself once the agent creates them
- api_key_invalid, profile_private: the owned games check (steam_owned.py) gets no games
- steam_not_logged_on: a game of a job failed because the Steam client did not sign in; gone after a
  game is installed or a job ends well
- agent_not_running: the PC is reachable, but the agent has not reported for AGENT_DOWN_AFTER
"""

from __future__ import annotations

from datetime import datetime, timedelta
from typing import TYPE_CHECKING

from homeassistant.const import STATE_ON, STATE_UNAVAILABLE, STATE_UNKNOWN
from homeassistant.core import Event, EventStateChangedData, HomeAssistant, callback
from homeassistant.helpers import issue_registry as ir
from homeassistant.helpers.event import async_track_state_change_event, async_track_time_interval
from homeassistant.util import dt as dt_util

from . import protocol
from .const import CONF_REACHABLE_ENTITY, DOMAIN, SECTION_PC
from .parts import Part

if TYPE_CHECKING:
    from .agent_entities import AgentEntities

ISSUE_AGENT_MISSING = "agent_missing"
ISSUE_API_KEY = "api_key_invalid"
ISSUE_PRIVATE = "profile_private"
ISSUE_STEAM_LOGON = "steam_not_logged_on"
ISSUE_AGENT_DOWN = "agent_not_running"
ISSUES = (ISSUE_AGENT_MISSING, ISSUE_API_KEY, ISSUE_PRIVATE, ISSUE_STEAM_LOGON, ISSUE_AGENT_DOWN)

AGENT_DOWN_AFTER = timedelta(minutes=30)
# Reason text of install.ps1 when the Steam client did not sign in: the PC side before 0.5 sends no
# reason_code (protocol.CODE_NOT_LOGGED_ON). Remove in 0.6.
REASON_NOT_LOGGED_ON = "did not log on"
JOB_OK = (protocol.DONE, protocol.INSTALLED)


@callback
def set_issue(hass: HomeAssistant, issue_id: str, active: bool, placeholders: dict[str, str] | None = None) -> None:
    if active:
        ir.async_create_issue(
            hass,
            DOMAIN,
            issue_id,
            is_fixable=False,
            # The others are found again after a restart; a failed job is not
            is_persistent=issue_id == ISSUE_STEAM_LOGON,
            severity=ir.IssueSeverity.WARNING,
            translation_key=issue_id,
            translation_placeholders=placeholders,
        )
    else:
        ir.async_delete_issue(hass, DOMAIN, issue_id)


@callback
def delete_all(hass: HomeAssistant) -> None:
    for issue_id in ISSUES:
        ir.async_delete_issue(hass, DOMAIN, issue_id)


class SteamEngineIssues(Part):
    """Watches the job results and whether the agent runs while the PC is reachable."""

    def __init__(self, hass: HomeAssistant, options: dict[str, dict], agent: AgentEntities) -> None:
        super().__init__(hass)
        self.agent = agent
        self.reachable: str = options[SECTION_PC].get(CONF_REACHABLE_ENTITY) or ""

    @callback
    def async_start(self) -> None:
        self._unsubs.append(async_track_state_change_event(self.hass, [self.agent.install_status], self._on_job))
        if self.reachable:
            self._unsubs.append(async_track_time_interval(self.hass, self._check_agent, timedelta(minutes=5)))
            self._check_agent(dt_util.utcnow())
        else:
            set_issue(self.hass, ISSUE_AGENT_DOWN, False)

    @callback
    def _on_job(self, event: Event[EventStateChangedData]) -> None:
        new = event.data["new_state"]
        if new is None:
            return
        if new.state in JOB_OK:
            set_issue(self.hass, ISSUE_STEAM_LOGON, False)
        elif new.state == protocol.ERROR and (
            new.attributes.get("reason_code") == protocol.CODE_NOT_LOGGED_ON
            or REASON_NOT_LOGGED_ON in str(new.attributes.get("reason") or "")
        ):
            set_issue(self.hass, ISSUE_STEAM_LOGON, True)

    @callback
    def _check_agent(self, now: datetime) -> None:
        reachable = self.hass.states.get(self.reachable)
        agent = self.hass.states.get(self.agent.agent_online)
        # No agent entity at all: agent_missing says it already
        if agent is None or agent.state == STATE_ON:
            set_issue(self.hass, ISSUE_AGENT_DOWN, False)
            return
        if agent.state in (STATE_UNAVAILABLE, STATE_UNKNOWN):
            return  # HA's MQTT connection is down: nothing known about the agent
        if reachable is not None and reachable.state in (STATE_UNAVAILABLE, STATE_UNKNOWN):
            return
        down = (
            reachable is not None
            and reachable.state == STATE_ON
            and now - reachable.last_changed >= AGENT_DOWN_AFTER
            and now - agent.last_changed >= AGENT_DOWN_AFTER
        )
        if down:
            set_issue(self.hass, ISSUE_AGENT_DOWN, True, {"minutes": str(int(AGENT_DOWN_AFTER.total_seconds() // 60))})
        elif reachable is None or reachable.state != STATE_ON:
            # PC off: nothing to say about the agent
            set_issue(self.hass, ISSUE_AGENT_DOWN, False)
