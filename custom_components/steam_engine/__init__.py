"""Steam Engine: keeps the Steam games of a Windows PC up to date and switches the PC on and off.

The integration talks to a small agent on the PC over MQTT (see PROTOCOL.md). Its parts:
pc_power.py (wake, auto off, idle prompt, reminder, the PC switch), steam_updates.py (update
check), steam_jobs.py (install and uninstall jobs with a queue), steam_notify.py (pushes),
steam_owned.py (owned games and new purchases), steam_progress.py (download state) and
plugin_busy.py (plugins that keep the PC busy). All settings are on one options page.
"""

from __future__ import annotations

from dataclasses import dataclass
from datetime import timedelta

import voluptuous as vol

from homeassistant.config_entries import ConfigEntry
from homeassistant.const import Platform
from homeassistant.core import HomeAssistant, ServiceCall, ServiceResponse, SupportsResponse, callback
from homeassistant.helpers import config_validation as cv
from homeassistant.helpers.start import async_at_started

from .agent_entities import resolve_agent_entities
from .const import (
    CONF_REACHABLE_ENTITY,
    CONF_WAKE_ENTITY,
    DOMAIN,
    LEGACY_PC_REACHABLE,
    LEGACY_WAKE_ENTITY,
    SECTION_PC,
    merged_options,
)
from .own_entities import OwnEntities
from .pc_power import PcPower
from .plugin_busy import PluginBusy
from .steam_jobs import SteamJobs, parse_appids
from .steam_notify import SteamNotify
from .steam_owned import SteamOwned
from .steam_progress import SteamProgress
from .steam_updates import SteamUpdates

PLATFORMS = [Platform.BINARY_SENSOR, Platform.SENSOR, Platform.SWITCH]

SERVICE_PC_WAKE = "pc_wake"
SERVICE_PC_SHUTDOWN_WHEN_IDLE = "pc_shutdown_when_idle"
SERVICE_CHECK_UPDATES = "check_updates"
SERVICE_CHECK_OWNED = "check_owned"
SERVICE_INSTALL = "install"
SERVICE_UNINSTALL = "uninstall"
SERVICE_SET_AUTO_UPDATE = "set_auto_update"
SERVICES = (
    SERVICE_PC_WAKE,
    SERVICE_PC_SHUTDOWN_WHEN_IDLE,
    SERVICE_CHECK_UPDATES,
    SERVICE_CHECK_OWNED,
    SERVICE_INSTALL,
    SERVICE_UNINSTALL,
    SERVICE_SET_AUTO_UPDATE,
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


type SteamEngineConfigEntry = ConfigEntry[SteamEngineData]


def _take_over_pc_entities(hass: HomeAssistant, entry: SteamEngineConfigEntry) -> None:
    """Older versions had fixed PC entities; take them over once into the options."""
    if SECTION_PC in entry.options:
        return
    pc = {
        CONF_REACHABLE_ENTITY: LEGACY_PC_REACHABLE if hass.states.get(LEGACY_PC_REACHABLE) else "",
        CONF_WAKE_ENTITY: LEGACY_WAKE_ENTITY if hass.states.get(LEGACY_WAKE_ENTITY) else "",
    }
    hass.config_entries.async_update_entry(entry, options={**entry.options, SECTION_PC: pc})


async def async_setup_entry(hass: HomeAssistant, entry: SteamEngineConfigEntry) -> bool:
    _take_over_pc_entities(hass, entry)
    options = merged_options(dict(entry.options))
    agent = resolve_agent_entities(hass)
    own = OwnEntities(hass, entry.entry_id)
    power = PcPower(hass, options, agent, own)
    updates = SteamUpdates(hass, options, agent, own)
    jobs = SteamJobs(hass, options, power, agent)
    await jobs.async_load()
    progress = SteamProgress(hass, agent, own)
    notify = SteamNotify(hass, options, progress, jobs, updates, agent, own)
    owned = SteamOwned(hass, options, agent, own)
    plugin_busy = PluginBusy(hass)
    entry.runtime_data = SteamEngineData(power, updates, jobs, notify, owned, progress, plugin_busy)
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

    entry.async_on_unload(async_at_started(hass, _start))
    entry.async_on_unload(power.async_stop)
    entry.async_on_unload(updates.async_stop)
    entry.async_on_unload(jobs.async_stop)
    entry.async_on_unload(notify.async_stop)
    entry.async_on_unload(owned.async_stop)
    entry.async_on_unload(progress.async_stop)
    entry.async_on_unload(plugin_busy.async_stop)
    entry.async_on_unload(entry.add_update_listener(_async_options_updated))
    _register_services(hass, entry, entry.runtime_data)
    return True


async def async_unload_entry(hass: HomeAssistant, entry: SteamEngineConfigEntry) -> bool:
    for service in SERVICES:
        hass.services.async_remove(DOMAIN, service)
    return await hass.config_entries.async_unload_platforms(entry, PLATFORMS)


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
        # Without a response the caller does not wait (e.g. the backup plugin, whose own
        # "PC busy" label would otherwise block the shutdown until the timeout).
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
