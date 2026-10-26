"""Constants for the Steam Engine integration."""

from __future__ import annotations

from datetime import timedelta

DOMAIN = "steam_engine"

# Entity IDs this integration creates its entities with. An entity that already exists
# keeps the entity ID it has in the registry (older setups have German ones), so the logic looks its
# own entities up by unique ID (own_entities.py). The agent's entities are found by unique ID too
# (agent_entities.py).
ENTITY_PC = "switch.steam_engine_pc"
ENTITY_AUTO_OFF_ENABLED = "switch.steam_engine_auto_off"
ENTITY_WOKEN_BY_AUTOMATION = "switch.steam_engine_woken_by_automation"
ENTITY_AUTO_INSTALL_PURCHASES = "switch.steam_engine_install_new_purchases"
SAFE_SENSOR_ENTITY_ID = "binary_sensor.steam_engine_safe_to_shut_down"
ENTITY_STEAM_BUSY = "binary_sensor.steam_engine_steam_busy"
ENTITY_PLUGIN_BUSY = "binary_sensor.steam_engine_busy_by_plugin"
UPDATES_SENSOR_ENTITY_ID = "sensor.steam_engine_updates"
LAST_ANSWER_SENSOR_ENTITY_ID = "sensor.steam_engine_last_answer"
QUERY_SENSOR_ENTITY_ID = "sensor.steam_engine_query"
NOT_INSTALLED_SENSOR_ENTITY_ID = "sensor.steam_engine_not_installed"
ENTITY_DOWNLOAD_PROGRESS = "sensor.steam_engine_download_progress"

# Former helpers of the original YAML setup; read once on the first start to take over their values.
LEGACY_AUTO_OFF_ENABLED = "input_boolean.pc_automatisch_ausschalten"
LEGACY_WOKEN_BY_AUTOMATION = "input_boolean.buro_pc_von_automation_geweckt"
LEGACY_AUTO_INSTALL_PURCHASES = "input_boolean.steam_neukaeufe_automatisch_laden"
LEGACY_PC_REACHABLE = "binary_sensor.buero_pc_erreichbar"
LEGACY_WAKE_ENTITY = "button.buero_pc_einschalten"
LEGACY_JOB = "input_text.steam_auftrag"
LEGACY_QUEUE = "input_text.steam_warteschlange"
LEGACY_REPORTED = "input_text.steam_gemeldet"
LEGACY_AUTO_UPDATE = "input_text.steam_auto_update"

# Labels that plugins give their entities while they need the PC: "PC busy" (pc_busy); the German
# "PC beschäftigt" (pc_beschaftigt) of older setups counts too
LABELS_PC_BUSY = ("pc_busy", "pc_beschaftigt")
# Buttons of the PC pushes (mobile_app_notification_action)
ACTION_PC_SHUTDOWN = "STEAM_ENGINE_PC_SHUTDOWN"
ACTION_AUTO_OFF_ON = "STEAM_ENGINE_AUTO_OFF_ON"
# The PC counts as on while the agent reported network traffic this recently (or the PC is reachable)
AGENT_SEEN_WITHIN = timedelta(minutes=3)

# Steam jobs and the integration's store
STORAGE_KEY = "steam_engine.lists"
STORAGE_VERSION = 1
AGENT_COMMAND_TOPIC = "steam/agent/command"
UNINSTALL_RESULT_TOPIC = "steam/uninstall"
# Installed depots per game with their manifest IDs (report.ps1, retained): {"<appid>": {"<depot>": "<id>"}}.
# Not in the library sensor, so its attributes stay small for the recorder.
DEPOTS_TOPIC = "steam/depots"
# A second uninstall of the same game within this time is ignored (the list in the dashboard lags behind)
UNINSTALL_GUARD = timedelta(minutes=2)
# A Steam job without progress this long no longer keeps the PC on (and the stall push says so)
BUSY_STALL_LIMIT = timedelta(hours=6)

# Options. Sections group the settings page; values inside are stored per section.
SECTION_NOTIFY = "notify"
CONF_NOTIFY_SERVICE = "notify_service"
CONF_LINK = "link"

SECTION_AUTO_OFF = "auto_off"
CONF_IDLE_MINUTES = "idle_minutes"
CONF_QUIET_MINUTES = "quiet_minutes"
CONF_MIN_AFTER_WAKE_MINUTES = "min_after_wake_minutes"
CONF_NETWORK_LIMIT_KBS = "network_limit_kbs"

SECTION_IDLE_PROMPT = "idle_prompt"
CONF_PROMPT_AFTER_MINUTES = "prompt_after_minutes"
CONF_AFTER_DOWNLOAD_MINUTES = "after_download_minutes"
CONF_AFTER_GAME_MINUTES = "after_game_minutes"

SECTION_REMINDER = "reminder"
CONF_REMINDER_AFTER_HOURS = "after_hours"
CONF_REMINDER_EVERY_HOURS = "every_hours"

SECTION_PC = "pc"
CONF_REACHABLE_ENTITY = "reachable_entity"
CONF_WAKE_ENTITY = "wake_entity"
# Entity domains that can wake the PC, and how they are triggered
WAKE_ACTIONS = {"button": "press", "input_button": "press", "switch": "turn_on", "script": "turn_on"}

SECTION_STEAM = "steam"
CONF_CHECK_EVERY_HOURS = "check_every_hours"
CONF_STEAM_LINK = "link"
CONF_STALLED_MINUTES = "stalled_minutes"
CONF_API_KEY = "api_key"
CONF_STEAM_ID = "steam_id"

DEFAULT_OPTIONS: dict[str, dict] = {
    SECTION_PC: {
        CONF_REACHABLE_ENTITY: "",
        CONF_WAKE_ENTITY: "",
    },
    SECTION_NOTIFY: {
        CONF_NOTIFY_SERVICE: "",
        CONF_LINK: "",
    },
    SECTION_AUTO_OFF: {
        CONF_IDLE_MINUTES: 30,
        CONF_QUIET_MINUTES: 15,
        CONF_MIN_AFTER_WAKE_MINUTES: 30,
        CONF_NETWORK_LIMIT_KBS: 100,
    },
    SECTION_IDLE_PROMPT: {
        CONF_PROMPT_AFTER_MINUTES: 60,
        CONF_AFTER_DOWNLOAD_MINUTES: 30,
        CONF_AFTER_GAME_MINUTES: 30,
    },
    SECTION_REMINDER: {
        CONF_REMINDER_AFTER_HOURS: 10,
        CONF_REMINDER_EVERY_HOURS: 3,
    },
    SECTION_STEAM: {
        CONF_CHECK_EVERY_HOURS: 1,
        CONF_STEAM_LINK: "",
        CONF_STALLED_MINUTES: 20,
        CONF_API_KEY: "",
        CONF_STEAM_ID: "",
    },
}


def merged_options(options: dict) -> dict[str, dict]:
    """Return the stored options on top of the defaults, section by section."""
    return {
        section: {**defaults, **(options.get(section) or {})}
        for section, defaults in DEFAULT_OPTIONS.items()
    }
