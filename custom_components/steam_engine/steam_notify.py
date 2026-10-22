"""Steam pushes: progress and result of a job, aborted job, stalled download (step 13g1),
uninstall result with the "make space" buttons, silent agent and new updates (step 13g2).

Replaces the automations "Fortschritt und Ergebnis als Push", "Auftrag abgebrochen melden",
"Download haengt oder meldet sich nicht", "Agent meldet sich nicht" (package steam_meldungen),
"Deinstallation melden", "Deinstallieren aus Push" (steam_installation) and "Updates melden"
(steam_updates). Texts, tags and icons are the same as before. The template sensor
steam_fortschritt_aktivitaet is gone since step 13i1, the stall check asks steam_progress.py.
"""

from __future__ import annotations

from datetime import datetime, timedelta
import json
import logging
from typing import Any

from homeassistant.const import STATE_UNAVAILABLE, STATE_UNKNOWN
from homeassistant.core import CALLBACK_TYPE, Event, HomeAssistant, State, callback
from homeassistant.components import mqtt
from homeassistant.helpers.event import async_track_state_change_event, async_track_time_interval
from homeassistant.util import dt as dt_util

from .const import (
    CONF_LINK,
    CONF_NOTIFY_SERVICE,
    CONF_STALLED_MINUTES,
    CONF_STEAM_LINK,
    BUSY_STALL_LIMIT,
    DOMAIN,
    SECTION_NOTIFY,
    SECTION_STEAM,
    UNINSTALL_RESULT_TOPICS,
)
from .agent_entities import AgentEntities
from .own_entities import OwnEntities
from . import protocol
from .push import send_push
from .texts import Texts
from .steam_jobs import SteamJobs
from .steam_progress import SteamProgress
from .steam_updates import EVENT_CHECK_DONE, SteamUpdates

_LOGGER = logging.getLogger(__name__)

TAG_PROGRESS = "steam-updates"  # also replaces the "Updates verfuegbar" push
TAG_STALLED = "steam_haengt"  # shared by the stalled and the aborted push, one replaces the other
DONE = protocol.FINISHED
LOADING = (protocol.DOWNLOADING, protocol.STARTED)
NOT_FROM = (STATE_UNKNOWN, STATE_UNAVAILABLE)  # HA reads the retained status again after a restart
STALL_TICK = timedelta(minutes=10)
STALL_REPEAT = timedelta(minutes=30)
SUGGEST_RECENT_DAYS = 14  # games played this recently are suggested for deletion last
AGENT_SILENT_AFTER = timedelta(minutes=10)  # PC on, agent quiet this long: push
AGENT_TICK = timedelta(minutes=1)
TAG_AGENT = "steam_engine_agent"
TAG_UNINSTALL_ASK = "steam-deinstallieren"
ACTION_PREFIX = "STEAM_DEINST_"
ACTION_INSTALL_ALL = "STEAM_ALLE_UPDATEN"
STALL_PHASES = ("verify", "commit", "prepare")  # phases of install.ps1 with their own text


def _num(value: Any, default: float) -> float:
    try:
        return float(value)
    except (TypeError, ValueError):
        return default


def _whole(value: float) -> int:
    """Round like Jinja's round(0) (half up), not Python's half to even."""
    return int(value + 0.5) if value >= 0 else -int(-value + 0.5)


def _games(state: State | None) -> list[dict[str, Any]]:
    games = state.attributes.get("games") if state is not None else None
    return [g for g in games if isinstance(g, dict)] if isinstance(games, list) else []


class SteamNotify:
    """Sends the Steam job pushes."""

    def __init__(
        self,
        hass: HomeAssistant,
        options: dict[str, dict],
        progress: SteamProgress,
        jobs: SteamJobs,
        updates: SteamUpdates,
        agent: AgentEntities,
        own: OwnEntities,
    ) -> None:
        self.hass = hass
        self.tx = Texts(hass)
        self.agent = agent
        self.own = own
        self.progress = progress
        self.jobs = jobs
        self.updates = updates
        self.notify_service: str = options[SECTION_NOTIFY][CONF_NOTIFY_SERVICE]
        self.link: str = options[SECTION_STEAM][CONF_STEAM_LINK]
        self.stalled_seconds: int = options[SECTION_STEAM][CONF_STALLED_MINUTES] * 60
        self.agent_link: str = options[SECTION_NOTIFY][CONF_LINK]
        self._unsubs: list[CALLBACK_TYPE] = []
        self._stopped = False
        self._stall_sent: datetime | None = None
        self._agent_warned = False
        self._reporting_updates = False

    # --- lifecycle -------------------------------------------------------------------------

    @callback
    def async_start(self) -> None:
        self._unsubs.append(async_track_state_change_event(self.hass, [self.agent.install_status], self._on_status))
        self._unsubs.append(async_track_time_interval(self.hass, self._on_stall_tick, STALL_TICK))
        self._unsubs.append(
            async_track_state_change_event(self.hass, [self.own.pc, self.agent.steam_running], self._on_agent_change)
        )
        self._unsubs.append(async_track_time_interval(self.hass, self._on_agent_tick, AGENT_TICK))
        self._unsubs.append(self.hass.bus.async_listen("mobile_app_notification_action", self._on_push_action))
        self._unsubs.append(self.hass.bus.async_listen(EVENT_CHECK_DONE, self._on_check_done))
        self.hass.async_create_background_task(self._subscribe_uninstall(), "steam_engine uninstall subscribe")

    @callback
    def async_stop(self) -> None:
        self._stopped = True
        for unsub in self._unsubs:
            unsub()
        self._unsubs.clear()

    async def _subscribe_uninstall(self) -> None:
        if not await mqtt.async_wait_for_mqtt_client(self.hass):
            _LOGGER.warning("MQTT not available, no uninstall result pushes")
            return
        for topic in UNINSTALL_RESULT_TOPICS:
            unsub = await mqtt.async_subscribe(self.hass, topic, self._on_uninstall_result)
            if self._stopped:
                unsub()
            else:
                self._unsubs.append(unsub)

    # --- helpers ---------------------------------------------------------------------------

    def _push(self, data: dict[str, Any]) -> None:
        send_push(self.hass, self.notify_service, data)

    def _clear(self, tag: str) -> None:
        self._push({"message": "clear_notification", "data": {"tag": tag}})

    def _library(self) -> list[dict[str, Any]]:
        return _games(self.hass.states.get(self.agent.library))

    def _name_source(self) -> list[dict[str, Any]]:
        return self._library() + _games(self.hass.states.get(self.own.not_installed))

    @staticmethod
    def _name(source: list[dict[str, Any]], appid: Any) -> str | None:
        for game in source:
            if str(game.get("appid")) == str(appid):
                return game.get("name")
        return None

    def _names(self, source: list[dict[str, Any]], appids: Any) -> list[str]:
        return [self._name(source, i) or self.tx("game_fallback", appid=i) for i in (appids or [])]

    # --- status changes --------------------------------------------------------------------

    @callback
    def _on_status(self, event: Event) -> None:
        old, new = event.data["old_state"], event.data["new_state"]
        if new is None:
            return
        state = protocol.job_state(new.state)
        # Compared after translating, so the switch from the German to the English names is no new event
        if old is not None and protocol.job_state(old.state) != state and old.state not in NOT_FROM:
            if state == protocol.STARTED:
                self._started(new.attributes)
            elif state in DONE:
                self._done(new.attributes)
            elif state == protocol.ABORTED:
                self._aborted()
        if state == protocol.DOWNLOADING and (
            old is None or protocol.get(old.attributes, "percent") != protocol.get(new.attributes, "percent")
        ):
            self._progress(old, new)

    def _started(self, attrs: dict[str, Any]) -> None:
        """Start: indeterminate bar with the game names."""
        source = self._name_source()
        known = {str(g.get("appid")) for g in self._library()}
        jobs = protocol.get(attrs, "appids") or []
        names = self._names(source, jobs)
        new_count = sum(1 for i in jobs if str(i) not in known)
        count = len(names)
        if new_count == 0:
            title = self.tx.n("started_update", count)
        elif new_count == count:
            title = self.tx.n("started_install", count)
        else:
            title = self.tx("started_mixed", count=count)
        self._push(
            {
                "title": f"Steam: {title}",
                "message": ", ".join(names),
                "data": {
                    "tag": TAG_PROGRESS,
                    "channel": self.tx("channel_steam"),
                    "notification_icon": "mdi:steam",
                    "progress": 0,
                    "progress_max": 100,
                    "progress_indeterminate": True,
                    "alert_once": True,
                    "sticky": True,
                    "clickAction": self.link,
                },
            }
        )

    def _progress(self, old: State | None, new: State) -> None:
        """Progress bar, only on a new 5 % step or the next game of the job."""
        attrs = new.attributes
        now_pct = _num(protocol.get(attrs, "percent"), 0)
        was_downloading = old is not None and protocol.job_state(old.state) == protocol.DOWNLOADING
        old_pct = _num(protocol.get(old.attributes, "percent"), -10) if was_downloading else -10
        old_pos = old.attributes.get("position") if old is not None else None
        if now_pct // 5 == old_pct // 5 and attrs.get("position") == old_pos:
            return
        appid = str(attrs.get("appid"))
        is_update = any(str(g.get("appid")) == appid for g in self._library())
        pct = _whole(now_pct)
        count = int(_num(protocol.get(attrs, "count"), 1))
        message = self.tx("progress_update" if is_update else "progress_install", pct=pct)
        if count > 1:
            message += self.tx("progress_position", position=attrs.get("position"), count=count)
        self._push(
            {
                "title": self._name(self._name_source(), appid) or self.tx("game_fallback", appid=appid),
                "message": message,
                "data": {
                    "tag": TAG_PROGRESS,
                    "channel": self.tx("channel_steam"),
                    "notification_icon": "mdi:progress-download",
                    "progress": pct,
                    "progress_max": 100,
                    "alert_once": True,
                    "sticky": True,
                    "clickAction": self.link,
                },
            }
        )

    def _done(self, attrs: dict[str, Any]) -> None:
        """End: result with the game names, on too little space with deletion suggestions."""
        source = self._name_source()
        library = self._library()
        ok_ids = attrs.get("ok") or []
        ok = self._names(source, ok_ids)
        failed = self._names(source, protocol.get(attrs, "failed"))
        in_client = self._names(source, protocol.get(attrs, "skipped"))
        no_space_raw = [k for k in (protocol.get(attrs, "no_space") or []) if isinstance(k, dict)]
        no_space = [
            self.tx(
                "no_space_item",
                name=self._name(source, k.get("appid")) or self.tx("game_fallback", appid=k.get("appid")),
                needed=_whole(_num(protocol.get(k, "needed_gb"), 0)),
                free=_whole(_num(protocol.get(k, "free_gb"), 0)),
                drive=protocol.get(k, "drive"),
            )
            for k in no_space_raw
        ]
        new_ok = self._new_installs(source, ok_ids, attrs)
        updated = [n for n in ok if n not in new_ok]
        suggest = self._suggest_deletions(library, no_space_raw)

        if failed:
            title = self.tx.n("done_failed", len(failed))
        elif not ok and no_space:
            title = self.tx("done_no_space")
        elif new_ok and not updated:
            title = self.tx.n("done_install", len(new_ok))
        elif not new_ok:
            title = self.tx.n("done_update", max(len(updated), 1))
        else:
            title = self.tx("done_mixed", count=len(ok))

        parts: list[str] = []
        if new_ok:
            parts.append(self.tx.n("done_installed", len(new_ok), names=", ".join(new_ok)))
        if updated:
            parts.append(self.tx.n("done_updated", len(updated), names=", ".join(updated)))
        if failed:
            parts.append(self.tx("done_failed_list", names=", ".join(failed)))
        if in_client:
            parts.append(self.tx("done_in_client", names=", ".join(in_client)))
        if no_space:
            parts.append(self.tx("done_no_space_list", items=", ".join(no_space)))
        if suggest:
            listed = []
            for game in suggest:
                played = str(protocol.get(game, "last_played") or "")
                when = self.tx("played_last", date=self.tx.date(played)) if played else self.tx("played_never")
                size = _whole(_num(game.get("size_mb"), 0) / 1024)
                listed.append(self.tx("suggest_item", name=game.get("name"), size=size, played=when))
            parts.append(self.tx("suggest", items=", ".join(listed)))

        if suggest:
            actions = [{"action": f"STEAM_DEINST_FRAGE_{g.get('appid')}", "title": g.get("name")} for g in suggest]
        else:
            actions = [{"action": "URI", "title": self.tx("button_view"), "uri": self.link}]
        if failed:
            icon = "mdi:alert-circle"
        elif no_space:
            icon = "mdi:harddisk-remove"
        else:
            icon = "mdi:check-circle"
        self._push(
            {
                "title": f"Steam: {title}",
                "message": " ".join(parts) if parts else self.tx("done_all"),
                "data": {
                    "tag": TAG_PROGRESS,
                    "channel": self.tx("channel_steam"),
                    "notification_icon": icon,
                    "sticky": False,
                    "clickAction": self.link,
                    "actions": actions,
                },
            }
        )

    def _new_installs(self, source: list[dict[str, Any]], ok_ids: list[Any], attrs: dict[str, Any]) -> list[str]:
        """Names of freshly installed games. install.ps1 reports them since step 10a (new);
        only without that list it is guessed from the Steam history."""
        history_state = self.hass.states.get(self.agent.history)
        history = protocol.get(history_state.attributes, "entries") if history_state is not None else None
        history = [e for e in history if isinstance(e, dict)] if isinstance(history, list) else []
        reported = {str(i) for i in (protocol.get(attrs, "new") or [])} if protocol.has(attrs, "new") else None
        names = []
        for appid in ok_ids:
            entries = [e for e in history if str(e.get("appid")) == str(appid)]
            if reported is not None:
                is_new = str(appid) in reported
            else:
                is_new = bool(entries) and protocol.kind(protocol.get(entries[0], "kind")) == protocol.KIND_INSTALLED
            if is_new:
                names.append(
                    self._name(source, appid)
                    or (entries[0].get("name") if entries else "")
                    or self.tx("game_fallback", appid=appid)
                )
        return names

    def _suggest_deletions(self, library: list[dict[str, Any]], no_space: list[dict[str, Any]]) -> list[dict[str, Any]]:
        """Up to three of the largest games, those played in the last 14 days and the running one last."""
        if not no_space:
            return []
        skip = {str(k.get("appid")) for k in no_space}
        game_state = self.hass.states.get(self.agent.game_running)
        running = str(game_state.attributes.get("appid")) if game_state is not None else "None"
        limit = (dt_util.now() - timedelta(days=SUGGEST_RECENT_DAYS)).strftime("%Y-%m-%d")
        old, recent = [], []
        for game in sorted(library, key=lambda g: _num(g.get("size_mb"), 0), reverse=True):
            appid = str(game.get("appid"))
            if appid in skip or appid == running:
                continue
            (recent if str(protocol.get(game, "last_played") or "") >= limit else old).append(game)
        return (old + recent)[:3]

    def _aborted(self) -> None:
        """Remove the progress bar and say which games are still open."""
        self._clear(TAG_PROGRESS)
        open_ids = self.jobs.job
        message = self.tx("aborted_message")
        if open_ids:
            message += self.tx("aborted_open", ids=", ".join(open_ids))
        self._push(
            {
                "title": self.tx("aborted_title"),
                "message": message,
                "data": {"tag": TAG_STALLED, "channel": self.tx("channel_steam"), "importance": "default"},
            }
        )

    # --- stalled download ------------------------------------------------------------------

    @callback
    def _on_stall_tick(self, _now: datetime) -> None:
        pc = self.hass.states.get(self.own.pc)
        status = self.hass.states.get(self.agent.install_status)
        if pc is None or pc.state != "on" or status is None or protocol.job_state(status.state) not in LOADING:
            return
        stalled = self.progress.stalled_seconds()
        if stalled is None:
            return
        now = dt_util.utcnow()
        if stalled <= self.stalled_seconds:
            return
        if self._stall_sent is not None and now - self._stall_sent <= STALL_REPEAT:
            return
        self._stall_sent = now
        attrs = status.attributes
        silent = _whole((now - status.last_updated).total_seconds() / 60)
        phase = protocol.phase(attrs.get("phase"))
        if phase not in ("", protocol.PHASE_DOWNLOAD):
            pct: Any = _whole(_num(protocol.get(attrs, "phase_percent"), 0))
        else:
            pct = self.progress.percent
        package = self.tx("stall_package", position=attrs.get("position"), count=protocol.get(attrs, "count"))
        if silent > 10:
            title = self.tx("silent_title")
            message = self.tx("silent_message", minutes=silent, pct=pct, package=package)
        else:
            title = self.tx("stalled_title")
            rest = _whole((BUSY_STALL_LIMIT.total_seconds() - stalled) / 60)
            phase_text = self.tx(f"stalled_phase_{phase}") if phase in STALL_PHASES else ""
            message = self.tx(
                "stalled_message", minutes=_whole(stalled / 60), phase=phase_text, pct=pct, package=package
            )
            message += self.tx("stalled_rest", minutes=rest) if rest > 0 else self.tx("stalled_free")
        _LOGGER.info("Steam download stalled for %s s (status silent %s min)", stalled, silent)
        self._push(
            {
                "title": title,
                "message": message,
                "data": {"tag": TAG_STALLED, "channel": self.tx("channel_steam"), "importance": "default"},
            }
        )

    # --- uninstall result and the "make space" buttons -------------------------------------

    @callback
    def _on_uninstall_result(self, msg: mqtt.ReceiveMessage) -> None:
        """Result of uninstall.ps1. The Steam agent updates the library by itself."""
        try:
            data = json.loads(msg.payload)
        except (TypeError, ValueError):
            _LOGGER.warning("Uninstall result is no JSON: %s", msg.payload)
            return
        if not isinstance(data, dict):
            return
        ok = protocol.get(data, "result") == "ok"
        name = data.get("name") or data.get("appid")
        if ok:
            message = self.tx("uninstalled_message", name=name)
            if protocol.get(data, "free_gb") is not None:
                message += self.tx("uninstalled_free", free=protocol.get(data, "free_gb"))
        else:
            message = f"{name}: {self.tx.reason(protocol.get(data, 'reason'))}"
        self._push(
            {
                "title": self.tx("uninstalled_title" if ok else "uninstall_failed_title"),
                "message": message,
                "data": {
                    "clickAction": self.link,
                    "tag": "steam-deinstallation",
                    "channel": self.tx("channel_steam"),
                    "notification_icon": "mdi:delete-outline" if ok else "mdi:delete-alert-outline",
                },
            }
        )

    @callback
    def _on_push_action(self, event: Event) -> None:
        """Buttons of the pushes: "Alle installieren" of the update push; those of the
        "zu wenig Speicher" push (first ask, only "Ja, loeschen" uninstalls)."""
        action = str(event.data.get("action") or "")
        if action == ACTION_INSTALL_ALL:
            self.hass.async_create_task(self._install_all())
            return
        if not action.startswith(ACTION_PREFIX):
            return
        appid = action.rsplit("_", 1)[-1]
        if action.startswith(f"{ACTION_PREFIX}FRAGE_"):
            game = next((g for g in self._library() if str(g.get("appid")) == appid), {})
            message = str(game.get("name") or self.tx("game_fallback", appid=appid))
            if "size_mb" in game:
                message += f" ({_whole(_num(game.get('size_mb'), 0) / 1024)} GB)"
            self._push(
                {
                    "title": self.tx("uninstall_ask_title"),
                    "message": self.tx("uninstall_ask_message", game=message),
                    "data": {
                        "tag": TAG_UNINSTALL_ASK,
                        "channel": self.tx("channel_steam"),
                        "notification_icon": "mdi:delete-alert",
                        "actions": [
                            {"action": f"{ACTION_PREFIX}JA_{appid}", "title": self.tx("uninstall_yes")},
                            {"action": f"{ACTION_PREFIX}NEIN_0", "title": self.tx("uninstall_no")},
                        ],
                    },
                }
            )
            return
        self._clear(TAG_UNINSTALL_ASK)
        if action.startswith(f"{ACTION_PREFIX}JA_") and appid.isdigit() and int(appid) > 0:
            _LOGGER.info("Uninstall %s confirmed from push", appid)
            self.hass.async_create_task(
                self.hass.services.async_call(DOMAIN, "uninstall", {"appid": appid}, blocking=True)
            )

    async def _install_all(self) -> None:
        ids = [str(g.get("appid")) for g in self.updates.outdated]
        _LOGGER.info("Install all updates from push: %s", ids)
        if ids:
            await self.hass.services.async_call(DOMAIN, "install", {"appid": ",".join(ids)}, blocking=True)
        self._push(
            {
                "title": self.tx("install_all_title"),
                "message": self.tx("install_all_message", count=len(ids)),
                "data": {
                    "tag": TAG_PROGRESS,
                    "channel": self.tx("channel_steam"),
                    "clickAction": self.link,
                    "notification_icon": "mdi:steam",
                },
            }
        )

    # --- silent agent ----------------------------------------------------------------------

    def _agent_silent_since(self) -> datetime | None:
        """Since when the PC is on while the agent sends nothing; None if that is not the case."""
        pc = self.hass.states.get(self.own.pc)
        agent = self.hass.states.get(self.agent.steam_running)
        if pc is None or pc.state != "on":
            return None
        if agent is not None and agent.state not in NOT_FROM:
            return None
        # Like the former triggers "PC on for 10 min" or "agent unavailable for 10 min"
        return min(pc.last_changed, agent.last_changed) if agent is not None else pc.last_changed

    @callback
    def _on_agent_change(self, _event: Event) -> None:
        if self._agent_warned and self._agent_silent_since() is None:
            self._agent_warned = False
            self._clear(TAG_AGENT)

    @callback
    def _on_agent_tick(self, _now: datetime) -> None:
        since = self._agent_silent_since()
        if self._agent_warned or since is None or dt_util.utcnow() - since < AGENT_SILENT_AFTER:
            return
        self._agent_warned = True
        _LOGGER.info("Steam agent silent while the PC is on (since %s)", since)
        self._push(
            {
                "title": self.tx("agent_silent_title"),
                "message": self.tx("agent_silent_message"),
                "data": {
                    "tag": TAG_AGENT,
                    "channel": self.tx("channel_steam"),
                    "notification_icon": "mdi:lan-disconnect",
                    "clickAction": self.agent_link,
                },
            }
        )

    # --- new updates -----------------------------------------------------------------------

    @callback
    def _on_check_done(self, _event: Event) -> None:
        if self._reporting_updates:
            return  # like the former automation (mode single)
        self.hass.async_create_background_task(self._report_updates(), "steam_engine report updates")

    async def _report_updates(self) -> None:
        """Start games with auto update at once. Push only when a game is new since the last
        push, but then list all open updates."""
        self._reporting_updates = True
        try:
            outdated_ids = {str(g.get("appid")) for g in self.updates.outdated}
            outdated = [g for g in self._library() if str(g.get("appid")) in outdated_ids]
            auto = set(self.jobs.auto_update)
            reported = self.jobs.reported
            auto_games = [g for g in outdated if str(g.get("appid")) in auto]
            rest = sorted((g for g in outdated if str(g.get("appid")) not in auto), key=lambda g: str(g.get("name")))
            rest_ids = [str(g.get("appid")) for g in rest]
            new = [i for i in rest_ids if i not in reported]
            if auto_games:
                ids = [str(g.get("appid")) for g in auto_games]
                _LOGGER.info("Auto update: %s", ids)
                await self.hass.services.async_call(DOMAIN, "install", {"appid": ",".join(ids)}, blocking=True)
            if not new:
                await self.jobs.async_set_reported(i for i in reported if i in rest_ids)
                return
            message = ", ".join(str(g.get("name")) for g in rest)
            if auto_games:
                message += self.tx("updates_auto", count=len(auto_games))
            self._push(
                {
                    "title": self.tx.n("updates_title", len(rest)),
                    "message": message,
                    "data": {
                        "clickAction": self.link,
                        "tag": TAG_PROGRESS,
                        "channel": self.tx("channel_steam"),
                        "actions": [
                            {"action": "STEAM_ALLE_UPDATEN", "title": self.tx("updates_install_all")},
                            {"action": "URI", "title": self.tx("button_view"), "uri": self.link},
                        ],
                    },
                }
            )
            await self.jobs.async_set_reported(rest_ids)
        finally:
            self._reporting_updates = False
