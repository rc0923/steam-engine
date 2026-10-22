"""PC busy by a plugin (step 14c, was the template sensor buro_pc_erweiterung_belegt in the package buero_pc).

Docking point for plugins (backup, ESPHome ...): every entity with the label "PC busy" (label ID
pc_busy, or pc_beschaftigt of older setups) blocks shutting down while it is on/1/true. Automations and scripts
only count while they run (attribute current > 0), because an enabled automation is always on
(step 9d, plugins as blueprints). The label is given in the HA UI, the core knows no foreign
entity IDs. The label list is read again on every tick, so newly labelled entities count
without a reload.
"""

from __future__ import annotations

from collections.abc import Callable
from datetime import datetime, timedelta

from homeassistant.core import CALLBACK_TYPE, Event, HomeAssistant, callback
from homeassistant.helpers import entity_registry as er
from homeassistant.helpers.event import async_track_state_change_event, async_track_time_interval

from .const import LABELS_PC_BUSY

TICK = timedelta(seconds=30)


class PluginBusy:
    """Which labelled entities keep the PC busy right now."""

    def __init__(self, hass: HomeAssistant) -> None:
        self.hass = hass
        self.busy_by: list[str] = []  # entity IDs
        self._labelled: frozenset[str] = frozenset()
        self._unsub_tick: CALLBACK_TYPE | None = None
        self._unsub_states: CALLBACK_TYPE | None = None
        self._listeners: list[Callable[[], None]] = []

    @property
    def busy(self) -> bool:
        return bool(self.busy_by)

    def names(self) -> list[str]:
        return [state.name if (state := self.hass.states.get(e)) else e for e in self.busy_by]

    @callback
    def async_start(self) -> None:
        self._unsub_tick = async_track_time_interval(self.hass, self._on_tick, TICK)
        self._refresh_labelled()
        self._evaluate()

    @callback
    def async_stop(self) -> None:
        if self._unsub_tick is not None:
            self._unsub_tick()
            self._unsub_tick = None
        if self._unsub_states is not None:
            self._unsub_states()
            self._unsub_states = None

    @callback
    def async_add_listener(self, listener: Callable[[], None]) -> CALLBACK_TYPE:
        self._listeners.append(listener)

        @callback
        def remove() -> None:
            self._listeners.remove(listener)

        return remove

    def _refresh_labelled(self) -> None:
        registry = er.async_get(self.hass)
        labelled = frozenset(
            entry.entity_id for label in LABELS_PC_BUSY for entry in er.async_entries_for_label(registry, label)
        )
        if labelled == self._labelled:
            return
        self._labelled = labelled
        if self._unsub_states is not None:
            self._unsub_states()
            self._unsub_states = None
        if labelled:
            self._unsub_states = async_track_state_change_event(self.hass, list(labelled), self._on_state_change)

    def _is_busy(self, entity_id: str) -> bool:
        state = self.hass.states.get(entity_id)
        if state is None:
            return False
        if entity_id.split(".", 1)[0] in ("automation", "script"):
            try:
                return int(state.attributes.get("current") or 0) > 0
            except (TypeError, ValueError):
                return False
        return state.state.lower() in ("on", "1", "true")

    @callback
    def _on_tick(self, _now: datetime) -> None:
        self._refresh_labelled()
        self._evaluate()

    @callback
    def _on_state_change(self, _event: Event) -> None:
        self._evaluate()

    @callback
    def _evaluate(self) -> None:
        busy_by = sorted(e for e in self._labelled if self._is_busy(e))
        if busy_by == self.busy_by:
            return
        self.busy_by = busy_by
        for listener in list(self._listeners):
            listener()
