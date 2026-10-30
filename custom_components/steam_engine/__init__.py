"""Steam Engine: keeps the Steam games of a Windows PC up to date and switches the PC on and off.

The integration talks to a small agent on the PC over MQTT (see PROTOCOL.md). Its parts:
pc_power.py (wake, auto off, idle prompt, reminder, the PC switch), steam_updates.py (update
check), steam_jobs.py (install and uninstall jobs with a queue), steam_notify.py (pushes),
steam_owned.py (owned games and new purchases), steam_progress.py (download state),
plugin_busy.py (plugins that keep the PC busy), game_choice.py with select.py and button.py
(pick a game and install or uninstall it) and issues.py (hints under Repairs). All settings are on
one options page; steam_account.py checks the Steam key and account there.
"""

from __future__ import annotations

from dataclasses import dataclass
from datetime import timedelta

import voluptuous as vol

from homeassistant.config_entries import ConfigEntry
from homeassistant.const import Platform
from homeassistant.core import HomeAssistant, ServiceCall, ServiceResponse, SupportsResponse, callback
from homeassistant.helpers import config_validation as cv
from homeassistant.helpers.device_registry import DeviceInfo
from homeassistant.helpers.start import async_at_started

from .agent_entities import async_reload_when_agent_appears, resolve_agent_entities
from .const import DOMAIN, merged_options
from .device import steam_engine_device
from .game_choice import GameChoice
from .issues import SteamEngineIssues, delete_all
from .own_entities import OwnEntities
from .pc_power import PcPower
from .plugin_busy import PluginBusy
from .steam_jobs import SteamJobs, parse_appids
from .steam_notify import SteamNotify
from .steam_owned import SteamOwned
from .steam_progress import SteamProgress
from .steam_updates import SteamUpdates

PLATFORMS = [Platform.BINARY_SENSOR, Platform.BUTTON, Platform.SELECT, Platform.SENSOR, Platform.SWITCH]

SERVICE_PC_WAKE = "pc_wake"
SERVICE_PC_SHUTDOWN_WHEN_IDLE = "pc_shutdown_when_idle"
SERVICE_CHECK_UPDATES = "check_updates"
SERVICE_CHECK_OWNED = "check_owned"
SERVICE_INSTALL = "install"
SERVICE_UNINSTALL = "uninstall"
SERVICE_SET_AUTO_UPDATE = "set_auto_update"
SERVICE_LAUNCH = "launch"
SERVICES = (
    SERVICE_PC_WAKE,
    SERVICE_PC_SHUTDOWN_WHEN_IDLE,
    SERVICE_CHECK_UPDATES,
    SERVICE_CHECK_OWNED,
    SERVICE_INSTALL,
    SERVICE_UNINSTALL,
    SERVICE_SET_AUTO_UPDATE,
    SERVICE_LAUNCH,
)

PC_WAKE_SCHEMA = vol.Schema(
    {
        vol.Optional("wait_for_entity"): cv.entity_id,
        vol.Optional("wait_for_state"): cv.string,
        vol.Optional("timeout_minutes", default=6): vol.All(vol.Coerce(int), vol.Range(min=1, max=30)),
    }
)
APPID_SCHEMA = vol.Schema({vol.Required("appid"): vol.Any(cv.string, [vol.Coerce(str)])})
AUTO_UPDATE_SCHEMA = vol.Schema({vol.Required("appid"): vol.Coerce(str), vol.Optional("enabled"): cv.boolean})
LAUNCH_SCHEMA = vol.Schema({vol.Required("appid"): vol.Coerce(str)})
PC_SHUTDOWN_SCHEMA = vol.Schema(
    {
        vol.Optional("max_wait_hours", default=6): vol.All(vol.Coerce(int), vol.Range(min=1, max=24)),
    }
)



@dataclass
class SteamEngineData:
    power: PcPower
    updates: SteamUpdates
    jobs: SteamJobs
    notify: SteamNotify
    owned: SteamOwned
    progress: SteamProgress
    plugin_busy: PluginBusy
    device: DeviceInfo
    choice: GameChoice


type SteamEngineConfigEntry = ConfigEntry[SteamEngineData]


async def async_setup_entry(hass: HomeAssistant, entry: SteamEngineConfigEntry) -> bool:
    options = merged_options(dict(entry.options))
    agent, agent_complete = resolve_agent_entities(hass)
    if not agent_complete:
        entry.async_on_unload(async_reload_when_agent_appears(hass, entry.entry_id))
    issues = SteamEngineIssues(hass, options, agent)
    own = OwnEntities(hass, entry.entry_id)
    power = PcPower(hass, options, agent, own)
    updates = SteamUpdates(hass, options, agent, own)
    jobs = SteamJobs(hass, options, power, agent)
    await jobs.async_load()
    progress = SteamProgress(hass, agent, own)
    notify = SteamNotify(hass, options, progress, jobs, updates, agent, own)
    owned = SteamOwned(hass, options, agent, own)
    plugin_busy = PluginBusy(hass)
    entry.runtime_data = SteamEngineData(
        power, updates, jobs, notify, owned, progress, plugin_busy, steam_engine_device(hass, entry), GameChoice(hass)
    )
    await hass.config_entries.async_forward_entry_setups(entry, PLATFORMS)

    # Start only when HA is running, so the watched entities have their states.
    @callback
    def _start(_hass: HomeAssistant) -> None:
        progress.async_start()
        plugin_busy.async_start()
        power.async_start()
        updates.async_start()
        jobs.async_start()
        notify.async_start()
        owned.async_start()
        issues.async_start()

    entry.async_on_unload(async_at_started(hass, _start))
    entry.async_on_unload(issues.async_stop)
    entry.async_on_unload(power.async_stop)
    entry.async_on_unload(updates.async_stop)
    entry.async_on_unload(jobs.async_stop)
    entry.async_on_unload(notify.async_stop)
    entry.async_on_unload(owned.async_stop)
    entry.async_on_unload(progress.async_stop)
    entry.async_on_unload(plugin_busy.async_stop)
    entry.async_on_unload(entry.runtime_data.choice.async_stop)
    entry.async_on_unload(entry.add_update_listener(_async_options_updated))
    _register_services(hass, entry, entry.runtime_data)
    return True


async def async_unload_entry(hass: HomeAssistant, entry: SteamEngineConfigEntry) -> bool:
    for service in SERVICES:
        hass.services.async_remove(DOMAIN, service)
    return await hass.config_entries.async_unload_platforms(entry, PLATFORMS)


async def async_remove_entry(hass: HomeAssistant, entry: SteamEngineConfigEntry) -> None:
    delete_all(hass)


async def _async_options_updated(hass: HomeAssistant, entry: SteamEngineConfigEntry) -> None:
    await hass.config_entries.async_reload(entry.entry_id)


def _register_services(hass: HomeAssistant, entry: SteamEngineConfigEntry, data: SteamEngineData) -> None:
    power, updates, jobs, owned = data.power, data.updates, data.jobs, data.owned

    async def pc_wake(call: ServiceCall) -> ServiceResponse:
        return await power.async_wake(
            call.data.get("wait_for_entity"),
            call.data.get("wait_for_state"),
            timedelta(minutes=call.data["timeout_minutes"]),
        )

    async def pc_shutdown_when_idle(call: ServiceCall) -> ServiceResponse:
        max_wait = timedelta(hours=call.data["max_wait_hours"])
        if call.return_response:
            return await power.async_shutdown_when_idle(max_wait)
        # Without a response the caller does not wait (e.g. a plugin such as a backup script, whose
        # own "PC busy" label would otherwise block the shutdown until the timeout).
        entry.async_create_background_task(
            hass, power.async_shutdown_when_idle(max_wait), "steam_engine pc_shutdown_when_idle"
        )
        return None

    async def check_updates(call: ServiceCall) -> ServiceResponse:
        if call.return_response:
            return await updates.async_check()
        entry.async_create_background_task(hass, updates.async_check(), "steam_engine check_updates")
        return None

    async def check_owned(call: ServiceCall) -> ServiceResponse:
        if call.return_response:
            return await owned.async_check()
        entry.async_create_background_task(hass, owned.async_check(), "steam_engine check_owned")
        return None

    async def install(call: ServiceCall) -> ServiceResponse:
        appids = parse_appids(call.data["appid"])
        if call.return_response:
            return await jobs.async_install(appids)
        # Without a response the caller does not wait for waking the PC (up to 6 min)
        entry.async_create_background_task(hass, jobs.async_install(appids), "steam_engine install")
        return None

    async def uninstall(call: ServiceCall) -> ServiceResponse:
        appid = str(call.data["appid"])
        if call.return_response:
            return await jobs.async_uninstall(appid)
        entry.async_create_background_task(hass, jobs.async_uninstall(appid), "steam_engine uninstall")
        return None

    async def launch(call: ServiceCall) -> ServiceResponse:
        appid = call.data["appid"]
        if call.return_response:
            return await jobs.async_launch(appid)
        entry.async_create_background_task(hass, jobs.async_launch(appid), "steam_engine launch")
        return None

    hass.services.async_register(
        DOMAIN, SERVICE_LAUNCH, launch, schema=LAUNCH_SCHEMA, supports_response=SupportsResponse.OPTIONAL
    )

    for name, handler in ((SERVICE_CHECK_UPDATES, check_updates), (SERVICE_CHECK_OWNED, check_owned)):
        hass.services.async_register(DOMAIN, name, handler, supports_response=SupportsResponse.OPTIONAL)
    for name, handler in ((SERVICE_INSTALL, install), (SERVICE_UNINSTALL, uninstall)):
        hass.services.async_register(
            DOMAIN, name, handler, schema=APPID_SCHEMA, supports_response=SupportsResponse.OPTIONAL
        )
    async def set_auto_update(call: ServiceCall) -> ServiceResponse:
        result = await jobs.async_set_auto_update(call.data["appid"], call.data.get("enabled"))
        return result if call.return_response else None

    hass.services.async_register(
        DOMAIN,
        SERVICE_SET_AUTO_UPDATE,
        set_auto_update,
        schema=AUTO_UPDATE_SCHEMA,
        supports_response=SupportsResponse.OPTIONAL,
    )
    hass.services.async_register(
        DOMAIN, SERVICE_PC_WAKE, pc_wake, schema=PC_WAKE_SCHEMA, supports_response=SupportsResponse.OPTIONAL
    )
    hass.services.async_register(
        DOMAIN,
        SERVICE_PC_SHUTDOWN_WHEN_IDLE,
        pc_shutdown_when_idle,
        schema=PC_SHUTDOWN_SCHEMA,
        supports_response=SupportsResponse.OPTIONAL,
    )
