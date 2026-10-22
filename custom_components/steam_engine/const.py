"""Constants for the Steam Engine integration."""

from __future__ import annotations

from datetime import timedelta

DOMAIN = "steam_engine"

# Entities the PC power logic reads. The agent's entities are found by unique ID since step 14a
# (agent_entities.py).
ENTITY_STEAM_BUSY = "binary_sensor.steam_laedt_wirklich"  # from this integration since step 13i1
# Entities of this integration since step 14c (same entity IDs as the former template entities;
# the two flags were input_booleans, taken over once on the first start)
ENTITY_PLUGIN_BUSY = "binary_sensor.buro_pc_erweiterung_belegt"
ENTITY_AUTO_OFF_ENABLED = "switch.pc_automatisch_ausschalten"
ENTITY_WOKEN_BY_AUTOMATION = "switch.buro_pc_von_automation_geweckt"
ENTITY_PC = "switch.buro_pc"
LEGACY_AUTO_OFF_ENABLED = "input_boolean.pc_automatisch_ausschalten"
LEGACY_WOKEN_BY_AUTOMATION = "input_boolean.buro_pc_von_automation_geweckt"
# Label that plugins give their entities while they need the PC (label ID of "PC beschäftigt")
LABEL_PC_BUSY = "pc_beschaftigt"
# The PC counts as on while the agent reported network traffic this recently (or the PC is reachable)
AGENT_SEEN_WITHIN = timedelta(minutes=3)
# Until step 14b fixed, now chosen on the settings page (section pc); only taken over once into the options
LEGACY_PC_REACHABLE = "binary_sensor.buero_pc_erreichbar"
LEGACY_WAKE_ENTITY = "button.buero_pc_einschalten"

# Steam parts (step 13e). The library comes from the Steam agent (MQTT discovery).
# Former helpers, read once to take over their lists into the integration's store (step 13i2)
LEGACY_JOB = "input_text.steam_auftrag"
LEGACY_QUEUE = "input_text.steam_warteschlange"
LEGACY_REPORTED = "input_text.steam_gemeldet"
LEGACY_AUTO_UPDATE = "input_text.steam_auto_update"
STORAGE_KEY = "steam_engine.lists"
STORAGE_VERSION = 1
AGENT_COMMAND_TOPIC = "steam/agent/befehl"

# Steam pushes (step 13g1)
ENTITY_NOT_INSTALLED = "sensor.steam_nicht_installiert"
ENTITY_DOWNLOAD_PROGRESS = "sensor.steam_download_fortschritt"  # from this integration since step 13i1

# Steam pushes (step 13g2)
UNINSTALL_RESULT_TOPIC = "steam/deinstallation"

# Download state (step 13i1)
# A Steam job without progress this long no longer keeps the PC on (and the stall push says so)
BUSY_STALL_LIMIT = timedelta(hours=6)

# Owned games (step 13h)
# Switch of this integration since step 13j (was input_boolean.steam_neukaeufe_automatisch_laden)
ENTITY_AUTO_INSTALL_PURCHASES = "switch.steam_neukaeufe_automatisch_laden"
LEGACY_AUTO_INSTALL_PURCHASES = "input_boolean.steam_neukaeufe_automatisch_laden"

# Entity ID of the "safe to shut down" sensor, kept from the former template sensor (step 6b).
SAFE_SENSOR_ENTITY_ID = "binary_sensor.buro_pc_sicher_zum_abschalten"

# Entity IDs of the former template sensors from the package steam_kern (step 13e).
UPDATES_SENSOR_ENTITY_ID = "sensor.steam_updates"
LAST_ANSWER_SENSOR_ENTITY_ID = "sensor.steam_letzte_antwort"
QUERY_SENSOR_ENTITY_ID = "sensor.steam_abfrage"

# Entity ID of the former template sensor from the package steam_kern (step 13h).
NOT_INSTALLED_SENSOR_ENTITY_ID = "sensor.steam_nicht_installiert"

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
