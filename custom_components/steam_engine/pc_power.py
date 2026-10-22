"""PC power logic (step 13b/13c): safe-to-shut-down, auto off, idle prompt, reminder, start type.

Since step 14c also the state and on/off of the PC switch (with the shutdown lock).

Replaces the package automations buro_pc_automatisch_herunterfahren, buro_pc_leerlauf_nachfragen,
pc_abschaltung_erinnerung, buro_pc_startart_merken and the template sensor
buro_pc_sicher_zum_abschalten. The wait times come from the settings page instead of being fixed.
"""

from __future__ import annotations

import asyncio
from collections.abc import Callable
from datetime import datetime, timedelta
import logging
from typing import Any

from homeassistant.const import STATE_UNAVAILABLE, STATE_UNKNOWN
from homeassistant.core import CALLBACK_TYPE, Event, HomeAssistant, State, callback
from homeassistant.helpers.event import (
    async_call_later,
    async_track_state_change_event,
    async_track_time_change,
    async_track_time_interval,
)
from homeassistant.util import dt as dt_util

from .const import (
    ACTION_AUTO_OFF_ON,
    ACTION_PC_SHUTDOWN,
    AGENT_SEEN_WITHIN,
    CONF_AFTER_DOWNLOAD_MINUTES,
    CONF_AFTER_GAME_MINUTES,
    CONF_IDLE_MINUTES,
    CONF_LINK,
    CONF_MIN_AFTER_WAKE_MINUTES,
    CONF_NETWORK_LIMIT_KBS,
    CONF_NOTIFY_SERVICE,
    CONF_PROMPT_AFTER_MINUTES,
    CONF_QUIET_MINUTES,
    CONF_REMINDER_AFTER_HOURS,
    CONF_REACHABLE_ENTITY,
    CONF_REMINDER_EVERY_HOURS,
    CONF_WAKE_ENTITY,
    SECTION_AUTO_OFF,
    SECTION_PC,
    WAKE_ACTIONS,
    SECTION_IDLE_PROMPT,
    SECTION_NOTIFY,
    SECTION_REMINDER,
)
from .agent_entities import AgentEntities
from .own_entities import OwnEntities
from .push import send_push
from .texts import Texts

_LOGGER = logging.getLogger(__name__)

TICK = timedelta(seconds=30)
BAD_STATES = (STATE_UNKNOWN, STATE_UNAVAILABLE, "none", "")
IDLE_PROMPT_TAG = "steam_engine_pc_idle"
REMINDER_TAG = "steam_engine_auto_off_reminder"

# Start type (step 13c, from the automation buro_pc_startart_merken). Safety margins, not settings.
OFF_CONFIRM = timedelta(minutes=2)  # unreachable this long = PC is off
LONG_OFF = timedelta(minutes=3)  # off at least this long before it came on = a real start
WAKE_WINDOW = timedelta(minutes=20)  # a wake press this recent explains the start
BOOT_SETTLE = timedelta(minutes=5)  # ignore the login timestamp right after booting
FRESH_INPUT = timedelta(minutes=3)  # only fresh input counts, not old values after a reconnect


def _minutes_text(tx: Texts, minutes: int) -> str:
    if minutes == 60:
        return tx("minutes_one_hour")
    if minutes % 60 == 0:
        return tx("minutes_hours", hours=minutes // 60)
    return tx("minutes_minutes", minutes=minutes)


class PcPower:
    """Watches the PC and decides about shutting down or asking."""

    def __init__(
        self, hass: HomeAssistant, options: dict[str, dict], agent: AgentEntities, own: OwnEntities
    ) -> None:
        self.hass = hass
        self.tx = Texts(hass)
        self.agent = agent
        self.own = own
        self.notify = options[SECTION_NOTIFY]
        self.auto_off = options[SECTION_AUTO_OFF]
        self.prompt = options[SECTION_IDLE_PROMPT]
        self.reminder = options[SECTION_REMINDER]
        # Chosen on the settings page since step 14b ("" when not set yet)
        self.reachable_entity: str = options[SECTION_PC][CONF_REACHABLE_ENTITY] or ""
        self.wake_entity: str = options[SECTION_PC][CONF_WAKE_ENTITY] or ""
        self._unsubs: list[CALLBACK_TYPE] = []
        self._listeners: list[Callable[[], None]] = []
        # Public state for the binary sensor
        self.safe: bool = False
        self.safe_since: datetime | None = None
        self.auto_off_at: datetime | None = None
        # Internal bookkeeping
        self._auto_off_done_for: datetime | None = None
        self._prompted_input: datetime | None = None
        self._off_timer: CALLBACK_TYPE | None = None

    # --- lifecycle -------------------------------------------------------------------------

    @callback
    def async_start(self) -> None:
        watched = [
            self.agent.last_input,
            self.agent.network,
            self.own.steam_busy,
            self.own.plugin_busy,
            self.agent.game_running,
            self.own.auto_off_enabled,
            self.own.woken_by_automation,
            self.own.pc,
        ]
        if self.reachable_entity:
            watched.append(self.reachable_entity)
        self._unsubs.append(self.hass.bus.async_listen("mobile_app_notification_action", self._on_push_action))
        self._unsubs.append(async_track_state_change_event(self.hass, watched, self._on_state_change))
        self._unsubs.append(async_track_time_interval(self.hass, self._on_tick, TICK))
        self._unsubs.append(async_track_time_change(self.hass, self._on_full_hour, minute=0, second=0))
        self._evaluate()

    @callback
    def async_stop(self) -> None:
        self._cancel_off_timer()
        for unsub in self._unsubs:
            unsub()
        self._unsubs.clear()

    @callback
    def async_add_listener(self, listener: Callable[[], None]) -> CALLBACK_TYPE:
        self._listeners.append(listener)

        @callback
        def remove() -> None:
            self._listeners.remove(listener)

        return remove

    # --- helpers ---------------------------------------------------------------------------

    def _state(self, entity_id: str) -> State | None:
        return self.hass.states.get(entity_id)

    def _is(self, entity_id: str, value: str) -> bool:
        state = self._state(entity_id)
        return state is not None and state.state == value

    def _timestamp(self, entity_id: str) -> datetime | None:
        state = self._state(entity_id)
        if state is None or state.state in BAD_STATES:
            return None
        return dt_util.parse_datetime(state.state)

    def _float(self, entity_id: str) -> float | None:
        state = self._state(entity_id)
        if state is None or state.state in BAD_STATES:
            return None
        try:
            return float(state.state)
        except ValueError:
            return None

    def _off_for(self, entity_id: str, minutes: int, now: datetime) -> bool:
        """State is off and has been for at least the given minutes (like a condition with for:)."""
        state = self._state(entity_id)
        return state is not None and state.state == "off" and now - state.last_changed >= timedelta(minutes=minutes)

    def _last_wake(self) -> datetime | None:
        """When the wake entity was last triggered: a button keeps it as state, a script as
        attribute last_triggered, a switch by turning on."""
        state = self._state(self.wake_entity) if self.wake_entity else None
        if state is None:
            return None
        domain = self.wake_entity.split(".", 1)[0]
        if domain in ("button", "input_button"):
            return self._timestamp(self.wake_entity)
        if domain == "script":
            last = state.attributes.get("last_triggered")
            return last if isinstance(last, datetime) else dt_util.parse_datetime(str(last)) if last else None
        return state.last_changed if state.state == "on" else None

    def _wake_action(self) -> tuple[str, str] | None:
        domain = self.wake_entity.split(".", 1)[0] if self.wake_entity else ""
        action = WAKE_ACTIONS.get(domain)
        return (domain, action) if action else None

    async def _press_wake(self) -> None:
        wake = self._wake_action()
        if wake is not None:
            await self.hass.services.async_call(wake[0], wake[1], target={"entity_id": self.wake_entity}, blocking=True)

    def _notify(self, data: dict[str, Any]) -> None:
        send_push(self.hass, self.notify[CONF_NOTIFY_SERVICE], data)

    # --- triggers --------------------------------------------------------------------------

    @callback
    def _on_state_change(self, event: Event) -> None:
        entity_id = event.data["entity_id"]
        if self.reachable_entity and entity_id == self.reachable_entity:
            self._on_reachable_change(event.data["old_state"], event.data["new_state"])
        elif entity_id == self.agent.last_input:
            self._on_input(event.data["new_state"])
        if entity_id in (self.agent.last_input, self.own.pc):
            self._maybe_clear_prompt()
        self._evaluate()

    @callback
    def _on_tick(self, _now: datetime) -> None:
        self._evaluate()

    @callback
    def _on_full_hour(self, now: datetime) -> None:
        self._reminder(dt_util.as_local(now))

    # --- logic -----------------------------------------------------------------------------

    @callback
    def _evaluate(self) -> None:
        now = dt_util.utcnow()
        last_input = self._timestamp(self.agent.last_input)
        self._update_safe(now, last_input)
        self._update_auto_off(now, last_input)
        self._idle_prompt(now, last_input)
        for listener in list(self._listeners):
            listener()

    def _update_safe(self, now: datetime, last_input: datetime | None) -> None:
        """Idle long enough, little network traffic, nothing busy, no game running."""
        network = self._float(self.agent.network)
        safe = (
            last_input is not None
            and network is not None
            and now - last_input > timedelta(minutes=self.auto_off[CONF_IDLE_MINUTES])
            and network < self.auto_off[CONF_NETWORK_LIMIT_KBS] * 1000
            and self._is(self.own.steam_busy, "off")
            and not self._is(self.own.plugin_busy, "on")
            and not self._is(self.agent.game_running, "on")
        )
        if safe and not self.safe:
            self.safe_since = now
        elif not safe:
            self.safe_since = None
        self.safe = safe

    def _update_auto_off(self, now: datetime, last_input: datetime | None) -> None:
        """Shut down a PC that an automation woke, once it has been safe for the quiet time."""
        quiet = timedelta(minutes=self.auto_off[CONF_QUIET_MINUTES])
        after_wake = timedelta(minutes=self.auto_off[CONF_MIN_AFTER_WAKE_MINUTES])
        active = (
            self._is(self.own.auto_off_enabled, "on")
            and self._is(self.own.woken_by_automation, "on")
            and self._is(self.own.pc, "on")
        )
        if not active or last_input is None:
            self.auto_off_at = None
            return

        if self.safe and self.safe_since is not None:
            due = self.safe_since + quiet
        else:
            due = last_input + timedelta(minutes=self.auto_off[CONF_IDLE_MINUTES]) + quiet
        woken = self._last_wake()
        if woken is not None and woken + after_wake > due:
            due = woken + after_wake
        self.auto_off_at = due

        if not self.safe or now < due or self._auto_off_done_for == self.safe_since:
            return
        self._auto_off_done_for = self.safe_since
        idle = self.auto_off[CONF_IDLE_MINUTES]
        _LOGGER.info("Auto off: PC safe since %s, shutting down", self.safe_since)
        self._notify(
            {
                "title": self.tx("auto_off_title"),
                "message": self.tx("auto_off_message", idle=idle, quiet=self.auto_off[CONF_QUIET_MINUTES]),
            }
        )
        self.hass.async_create_task(
            self.hass.services.async_call(
                "button", "press", target={"entity_id": self.agent.shutdown_button}, blocking=False
            )
        )

    def _idle_prompt(self, now: datetime, last_input: datetime | None) -> None:
        """Manually started PC idle for a while: ask by push whether to shut it down."""
        if last_input is None or self._prompted_input == last_input:
            return
        game = self._state(self.agent.game_running)
        game_free = game is None or game.state in (STATE_UNAVAILABLE, STATE_UNKNOWN) or self._off_for(
            self.agent.game_running, self.prompt[CONF_AFTER_GAME_MINUTES], now
        )
        prompt_minutes = self.prompt[CONF_PROMPT_AFTER_MINUTES]
        eligible = (
            self._is(self.own.auto_off_enabled, "on")
            and self._is(self.own.woken_by_automation, "off")
            and self._is(self.own.pc, "on")
            and self._off_for(self.own.steam_busy, self.prompt[CONF_AFTER_DOWNLOAD_MINUTES], now)
            and game_free
            and now - last_input >= timedelta(minutes=prompt_minutes)
        )
        if not eligible:
            return
        self._prompted_input = last_input
        _LOGGER.info("Idle prompt: no input since %s", last_input)
        self._notify(
            {
                "title": self.tx("idle_title"),
                "message": self.tx("idle_message", duration=_minutes_text(self.tx, prompt_minutes)),
                "data": {
                    "tag": IDLE_PROMPT_TAG,
                    "channel": self.tx("channel_pc"),
                    "notification_icon": "mdi:desktop-tower-monitor",
                    "clickAction": self.notify[CONF_LINK],
                    "actions": [{"action": ACTION_PC_SHUTDOWN, "title": self.tx("idle_button")}],
                },
            }
        )

    @callback
    def _maybe_clear_prompt(self) -> None:
        """Remove the idle push once someone uses the PC again or it is off."""
        if self._prompted_input is None:
            return
        last_input = self._timestamp(self.agent.last_input)
        if not (self._is(self.own.pc, "off") or (last_input is not None and last_input > self._prompted_input)):
            return
        self._prompted_input = None
        self._notify({"message": "clear_notification", "data": {"tag": IDLE_PROMPT_TAG}})

    def _reminder(self, local_now: datetime) -> None:
        """Remind while the auto off switch has been off for a long time."""
        if local_now.hour % self.reminder[CONF_REMINDER_EVERY_HOURS]:
            return
        state = self._state(self.own.auto_off_enabled)
        after = self.reminder[CONF_REMINDER_AFTER_HOURS]
        if state is None or state.state != "off" or dt_util.utcnow() - state.last_changed < timedelta(hours=after):
            return
        self._notify(
            {
                "title": self.tx("reminder_title"),
                "message": self.tx("reminder_message", hours=after),
                "data": {
                    "tag": REMINDER_TAG,
                    "channel": self.tx("channel_pc"),
                    "importance": "default",
                    "actions": [
                        {"action": ACTION_AUTO_OFF_ON, "title": self.tx("reminder_button")},
                        {"action": "URI", "title": self.tx("button_view"), "uri": self.notify[CONF_LINK]},
                    ],
                },
            }
        )

    @callback
    def _on_push_action(self, event: Event) -> None:
        """Buttons of the idle prompt (shut down) and of the reminder (switch auto off on again)."""
        action = event.data.get("action")
        if action == ACTION_PC_SHUTDOWN:
            _LOGGER.info("Shutdown from the idle push")
            self._notify({"message": "clear_notification", "data": {"tag": IDLE_PROMPT_TAG}})
            # Through the PC switch, so its shutdown lock still applies
            self.hass.async_create_task(
                self.hass.services.async_call("switch", "turn_off", target={"entity_id": self.own.pc}, blocking=False)
            )
        elif action == ACTION_AUTO_OFF_ON:
            _LOGGER.info("Auto off switched on from the reminder push")
            self._notify({"message": "clear_notification", "data": {"tag": REMINDER_TAG}})
            self.hass.async_create_task(
                self.hass.services.async_call(
                    "switch", "turn_on", target={"entity_id": self.own.auto_off_enabled}, blocking=False
                )
            )

    # --- start type: keep the wake flag honest ------------------------------------------------
    # The wake paths set switch.buro_pc_von_automation_geweckt themselves. Here it is reset
    # when the PC is off, when a wake evidently failed and the PC was later started by hand, or
    # when someone sits down at an automatically woken PC (then it counts as manual).

    def _cancel_off_timer(self) -> None:
        if self._off_timer is not None:
            self._off_timer()
            self._off_timer = None

    def _clear_woken(self, reason: str) -> None:
        _LOGGER.info("Wake flag cleared: %s", reason)
        self.hass.async_create_task(
            self.hass.services.async_call(
                "switch", "turn_off", target={"entity_id": self.own.woken_by_automation}, blocking=False
            )
        )

    @callback
    def _on_reachable_change(self, old: State | None, new: State | None) -> None:
        if new is None:
            return
        self._cancel_off_timer()
        if new.state == "off":
            self._off_timer = async_call_later(self.hass, OFF_CONFIRM, self._on_off_confirmed)
            return
        if new.state != "on" or old is None or old.state != "off" or not self._is(self.own.woken_by_automation, "on"):
            return
        woken = self._last_wake()
        if new.last_changed - old.last_changed > LONG_OFF and (
            woken is None or dt_util.utcnow() - woken > WAKE_WINDOW
        ):
            self._clear_woken("PC came on without a recent wake, flag was stale")

    @callback
    def _on_off_confirmed(self, _now: datetime) -> None:
        self._off_timer = None
        reachable = self._state(self.reachable_entity)
        flag = self._state(self.own.woken_by_automation)
        if reachable is None or reachable.state != "off" or flag is None or flag.state != "on":
            return
        # Only if the flag was set before the PC went off. A new wake within the two minutes
        # (flag set afterwards) keeps it (incident 2026-10-14 16:04).
        if flag.last_changed < reachable.last_changed:
            self._clear_woken("PC is off")

    def _on_input(self, new: State | None) -> None:
        if new is None or not self._is(self.own.woken_by_automation, "on"):
            return
        now = dt_util.utcnow()
        reachable = self._state(self.reachable_entity)
        if reachable is None or reachable.state != "on" or now - reachable.last_changed < BOOT_SETTLE:
            return
        if new.state in BAD_STATES:
            return
        last_input = dt_util.parse_datetime(new.state)
        if last_input is None or now - last_input >= FRESH_INPUT:
            return
        self._clear_woken("input at an automatically woken PC, counts as manual now")

    # --- the PC switch (step 14c, was a template switch) ------------------------------------

    def pc_on(self) -> bool:
        """On while the PC is reachable or the agent reported network traffic in the last 3 minutes."""
        if self.reachable_entity and self._is(self.reachable_entity, "on"):
            return True
        network = self._state(self.agent.network)
        return (
            network is not None
            and network.state not in (STATE_UNKNOWN, STATE_UNAVAILABLE)
            and dt_util.utcnow() - network.last_reported < AGENT_SEEN_WITHIN
        )

    async def async_pc_turn_on(self) -> None:
        """Switch on by hand (dashboard, voice): trigger the wake entity, without the wake flag."""
        if self._wake_action() is None:
            _LOGGER.warning("No wake entity chosen (settings page, section PC), cannot switch the PC on")
            return
        await self._press_wake()

    async def async_pc_turn_off(self) -> None:
        """Shut down, unless Steam downloads or a plugin keeps the PC busy (then only a push)."""
        steam_busy = self._is(self.own.steam_busy, "on")
        if steam_busy or self._is(self.own.plugin_busy, "on"):
            if steam_busy:
                reason = self.tx("lock_steam")
            else:
                busy = self._state(self.own.plugin_busy)
                reason = self.tx("lock_plugin", names=", ".join(busy.attributes.get("busy_by") or [] if busy else []))
            _LOGGER.info("PC switch off refused: %s", reason)
            self._notify(
                {
                    "title": self.tx("lock_title"),
                    "message": self.tx("lock_message", reason=reason),
                    "data": {
                        "tag": "steam_engine_pc_lock",
                        "channel": self.tx("channel_pc"),
                        "notification_icon": "mdi:shield-lock-outline",
                        "clickAction": self.notify[CONF_LINK],
                    },
                }
            )
            return
        await self.hass.services.async_call(
            "button", "press", target={"entity_id": self.agent.shutdown_button}, blocking=True
        )

    # --- services for plugins and the Steam parts (step 13d, were the package scripts) ---------

    async def async_wake(
        self, wait_for_entity: str | None, wait_for_state: str | None, timeout: timedelta
    ) -> dict[str, bool]:
        """Wake the PC if it is off (and mark it as woken, which allows auto off), then wait
        until the Steam agent and optionally another entity are ready."""
        was_off = self._is(self.own.pc, "off")
        if was_off:
            if self._wake_action() is None:
                _LOGGER.warning("No wake entity chosen (settings page, section PC), cannot wake the PC")
                return {"woken": False, "ready": False}
            await self.hass.services.async_call(
                "switch", "turn_on", target={"entity_id": self.own.woken_by_automation}, blocking=True
            )
            await self._press_wake()

        def ready() -> bool:
            shutdown = self._state(self.agent.shutdown_button)
            if not self._is(self.own.pc, "on") or shutdown is None or shutdown.state == STATE_UNAVAILABLE:
                return False
            if not wait_for_entity:
                return True
            if wait_for_state:
                return self._is(wait_for_entity, wait_for_state)
            extra = self._state(wait_for_entity)
            return extra is not None and extra.state not in (STATE_UNKNOWN, STATE_UNAVAILABLE)

        is_ready = await self._wait_until(ready, timeout)
        if was_off and is_ready:
            await asyncio.sleep(20)  # let the PC settle after booting
        _LOGGER.info("Wake: woken=%s ready=%s", was_off, is_ready)
        return {"woken": was_off, "ready": is_ready}

    async def async_shutdown_when_idle(self, max_wait: timedelta) -> dict[str, Any]:
        """Shut down a PC that an automation woke, once Steam, game and plugins are done."""
        if not self._is(self.own.woken_by_automation, "on"):
            return {"shutdown": False, "reason": "not_woken_by_automation"}

        def free() -> bool:
            return (
                self._is(self.own.steam_busy, "off")
                and not self._is(self.own.plugin_busy, "on")
                and not self._is(self.agent.game_running, "on")
            )

        if not await self._wait_until(free, max_wait):
            return {"shutdown": False, "reason": "still_busy"}
        if not self._is(self.own.woken_by_automation, "on"):
            return {"shutdown": False, "reason": "user_took_over"}
        _LOGGER.info("Shutdown when idle: PC is free, switching off")
        # Through the PC switch, so its shutdown lock still applies
        await self.hass.services.async_call("switch", "turn_off", target={"entity_id": self.own.pc}, blocking=True)
        return {"shutdown": True, "reason": "idle"}

    async def _wait_until(self, check: Callable[[], bool], timeout: timedelta) -> bool:
        deadline = dt_util.utcnow() + timeout
        while not check():
            if dt_util.utcnow() >= deadline:
                return False
            await asyncio.sleep(2)
        return True
