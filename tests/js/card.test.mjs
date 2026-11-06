// Tests of the pure functions of the dashboard card (node --test, no npm packages).
// Importing the module must not need a browser: the custom elements are only defined there.

import { test } from 'node:test';
import assert from 'node:assert/strict';

import * as card from '../../custom_components/steam_engine/frontend/steam-engine-card.js';

const state = (value, attributes = {}, extra = {}) => ({ state: value, attributes, ...extra });

test('the module imports without a browser and defines nothing', () => {
  assert.equal(typeof globalThis.customElements, 'undefined');
  assert.equal(card.CARD_TYPE, 'steam-engine-card');
});

test('English and German texts have the same keys and placeholders', () => {
  const placeholders = (text) => [...text.matchAll(/\{(\w+)\}/g)].map((m) => m[1]).sort().join(',');
  const en = card.TEXTS.en;
  const de = card.TEXTS.de;
  assert.deepEqual(Object.keys(de).sort(), Object.keys(en).sort());
  for (const key of Object.keys(en)) {
    assert.equal(placeholders(de[key]), placeholders(en[key]), key);
  }
});

test('language and locale follow hass.locale', () => {
  assert.equal(card.languageOf({ locale: { language: 'de' } }), 'de');
  assert.equal(card.languageOf({ locale: { language: 'de-CH' } }), 'de');
  assert.equal(card.languageOf({ locale: { language: 'fr' } }), 'en');
  assert.equal(card.languageOf({ language: 'de' }), 'de');
  assert.equal(card.languageOf(undefined), 'en');
  assert.equal(card.localeOf({ locale: { language: 'not a locale!' } }), 'en');
});

test('texts are filled in and fall back to English', () => {
  assert.equal(card.t('de', 'msg_uninstalled', { name: 'Raft' }), 'Raft deinstalliert');
  assert.equal(card.t('fr', 'msg_uninstalled', { name: 'Raft' }), 'Raft uninstalled');
  assert.equal(card.t('en', 'no_such_key'), 'no_such_key');
  assert.equal(card.tn('en', 'updates_count', 1), '1 update');
  assert.equal(card.tn('de', 'updates_count', 3), '3 Updates');
});

test('reasons are translated, unknown codes shown as they are', () => {
  assert.equal(card.reasonText('de', 'game_running'), 'es läuft gerade ein Spiel');
  assert.equal(card.reasonText('en', 'agent_offline'), 'the Steam agent on the PC cannot be reached');
  assert.equal(card.reasonText('en', 'already_sent'), 'sent a moment ago already');
  assert.equal(card.reasonText('de', 'already_queued'), 'schon im laufenden Auftrag oder in der Warteschlange');
  assert.equal(card.reasonText('en', 'something_new'), 'something_new');
  assert.equal(card.reasonText('en', undefined), 'no answer from the PC');
});

test('sizes and dates are written as the locale does', () => {
  assert.equal(card.formatSize(3277, 'de'), '3,2\u00a0GB');
  assert.equal(card.formatSize(3277, 'en'), '3.2\u00a0GB');
  assert.equal(card.formatSize(500, 'en'), '500\u00a0MB');
  assert.equal(card.formatSize(0, 'en'), '');
  assert.equal(card.formatSize('x', 'en'), '');
  assert.equal(card.formatGb(123.4, 'en'), '123\u00a0GB');
  assert.equal(card.formatGb(12.34, 'de'), '12,3\u00a0GB');
  assert.equal(card.formatDate('2026-11-03', 'de'), '03.11.2026');
  assert.equal(card.formatDate('', 'de'), '');
  assert.equal(card.formatSince('', 'en'), '');
  assert.notEqual(card.formatSince('2026-11-03T12:00:00+00:00', 'en', new Date('2026-11-06T12:00:00Z')), '');
});

test('the configuration gets its defaults and refuses unknown sections', () => {
  const config = card.normalizeConfig({ type: 'custom:steam-engine-card' });
  assert.deepEqual(config.sections, ['status', 'pc', 'updates', 'installed', 'not_installed', 'free_space']);
  assert.deepEqual(config.collapsed, ['pc', 'updates', 'installed', 'not_installed', 'free_space']);
  assert.equal(config.show_images, true);
  assert.equal(config.actions_when_pc_off, true);
  assert.equal(config.title, '');

  const own = card.normalizeConfig({ sections: ['installed', 'status', 'installed'], collapsed: [], show_images: false, actions_when_pc_off: false, title: 'Steam' });
  assert.deepEqual(own.sections, ['installed', 'status']);
  assert.deepEqual(own.collapsed, []);
  assert.equal(own.show_images, false);
  assert.equal(own.actions_when_pc_off, false);
  assert.equal(own.title, 'Steam');

  assert.throws(() => card.normalizeConfig({ sections: ['status', 'history'] }));
  assert.throws(() => card.normalizeConfig({ sections: 'status' }));
  assert.throws(() => card.normalizeConfig(null));
});

test('the collapse state of the browser wins over the configuration', () => {
  const config = card.normalizeConfig({});
  assert.equal(card.isCollapsed('status', config, {}), false);
  assert.equal(card.isCollapsed('installed', config, {}), true);
  assert.equal(card.isCollapsed('installed', config, { installed: false }), false);
  assert.equal(card.isCollapsed('status', config, { status: true }), true);
  assert.equal(card.isCollapsed('pc', config, {}), true);
});

test('the library is sorted by name and skips entries without a numeric app ID', () => {
  const library = state('3', {
    games: [
      { appid: '20', name: 'beta', size_mb: 100, last_played: '2026-11-01' },
      { appid: 'x', name: 'broken' },
      { appid: 10, name: 'Alpha', size_mb: '2048', last_played: '', unavailable: true },
      { appid: '30', name: 'Gamma 10' },
      { appid: '31', name: 'Gamma 9' },
    ],
  });
  const games = card.libraryGames(library);
  assert.deepEqual(games.map((g) => g.appid), ['10', '20', '31', '30']);
  assert.equal(games[0].unavailable, true);
  assert.equal(games[0].size_mb, 2048);
  assert.equal(games[1].unavailable, false);
  assert.equal(card.libraryGames(state('unknown', {})), null);
  assert.equal(card.libraryGames(undefined), null);
});

test('updates are merged with the automatic updates', () => {
  const updates = state('2', {
    games: [
      { appid: '2', name: 'Zeta', size_mb: 10 },
      { appid: '1', name: 'Alpha', size_mb: 20 },
    ],
    auto_update: ['2', 99],
    check_running: false,
  });
  assert.deepEqual(card.updateGames(updates), [
    { appid: '1', name: 'Alpha', size_mb: 20, auto: false },
    { appid: '2', name: 'Zeta', size_mb: 10, auto: true },
  ]);
  assert.deepEqual([...card.autoUpdateSet(updates)], ['2', '99']);
  assert.deepEqual(card.updateGames(undefined), []);
});

test('owned games: a hint without Steam account data, new purchases marked', () => {
  assert.deepEqual(card.notInstalledGames(state('0', { games: [], owned: [], new: [] })), { known: false, games: [] });
  const owned = card.notInstalledGames(state('2', {
    games: [{ appid: '7', name: 'b' }, { appid: '5', name: 'A' }],
    owned: ['5', '7', '9'],
    new: ['7'],
  }));
  assert.equal(owned.known, true);
  assert.deepEqual(owned.games, [
    { appid: '5', name: 'A', new: false },
    { appid: '7', name: 'b', new: true },
  ]);
  assert.equal(card.notInstalledGames(state('0', { games: [], owned: ['5'] })).known, true);
});

test('the running game and the job', () => {
  assert.equal(card.currentGame(state('unknown', { appid: null })), null);
  const current = card.currentGame(state('Raft', { appid: '648800', started: '2026-11-06T10:00:00+00:00' }));
  assert.equal(current.appid, '648800');
  assert.equal(current.picture, 'https://cdn.cloudflare.steamstatic.com/steam/apps/648800/header.jpg');

  assert.equal(card.jobActive('downloading', {}), true);
  assert.equal(card.jobActive('error', { position: 1 }), true);
  assert.equal(card.jobActive('error', {}), false);
  assert.equal(card.jobActive('done', {}), false);

  const job = card.jobInfo(
    state('42', { job: ['1', '2'], queue: [3] }),
    state('downloading', { appid: '2', phase: 'verify', phase_percent: 55.6, position: 2, count: 2 }),
  );
  assert.deepEqual(job, {
    job: ['1', '2'], queue: ['3'], active: true, appid: '2', percent: 42, phase: 'verify',
    phasePercent: 56, position: 2, count: 2, show: true,
  });
  const idle = card.jobInfo(state('0', { job: [], queue: [] }), state('done', { ok: ['2'] }));
  assert.equal(idle.show, false);
  assert.equal(idle.appid, '');
});

test('the model reads the entity IDs given by steam_engine/entities', () => {
  const ids = {
    entities: {
      pc: 'switch.my_pc', updates: 'sensor.u', not_installed: 'sensor.n', download_progress: 'sensor.p',
      current_game: 'sensor.c', auto_install_purchases: 'switch.buy',
    },
    agent: { library: 'sensor.lib', install_status: 'sensor.job', library_free: 'sensor.free' },
  };
  const states = {
    'switch.my_pc': state('on'),
    'sensor.u': state('1', { games: [{ appid: '1', name: 'One' }], auto_update: [], check_running: true }),
    'sensor.n': state('0', { games: [], owned: [] }),
    'sensor.p': state('0', { job: [], queue: ['5'] }),
    'sensor.c': state('One', { appid: '1' }),
    'switch.buy': state('off'),
    'sensor.lib': state('1', { games: [{ appid: '1', name: 'One', size_mb: 5 }] }),
    'sensor.job': state('done', {}),
    'sensor.free': state('120.5', { libraries: [{ path: 'F:\\SteamLibrary', drive: 'F:', free_gb: 120.5, total_gb: 931 }] }),
  };
  const model = card.buildModel(states, ids);
  assert.equal(model.pcOn, true);
  assert.equal(model.playing, '1');
  assert.equal(model.checkRunning, true);
  assert.deepEqual([...model.open], ['5']);
  assert.equal(model.purchasesEntity, 'switch.buy');
  assert.equal(model.purchasesOn, false);
  assert.equal(model.free.free, 120.5);
  assert.equal(model.free.libraries[0].label, 'F:');
  assert.equal(card.gameName('en', model.names, '1'), 'One');
  assert.equal(card.gameName('de', model.names, '77'), 'Spiel 77');

  // PC section: the agent's buttons and the busy states
  assert.equal(model.pcEntity, 'switch.my_pc');
  assert.equal(model.restartEntity, '');
  assert.equal(model.agentOnline, false);
  assert.equal(model.gameRunning, true);
  assert.equal(model.steamBusy, false);
  const withAgent = card.buildModel({
    ...states,
    'sensor.c': state('unknown', {}),
    'binary_sensor.online': state('on'),
    'binary_sensor.dl': state('on'),
    'binary_sensor.game': state('off'),
    'button.r': state('unknown'),
    'button.l': state('2026-01-01T00:00:00+00:00'),
  }, {
    entities: { ...ids.entities, steam_busy: 'binary_sensor.busy' },
    agent: {
      ...ids.agent, agent_online: 'binary_sensor.online', steam_downloading: 'binary_sensor.dl',
      game_running: 'binary_sensor.game', restart_button: 'button.r', lock_button: 'button.l',
    },
  });
  assert.equal(withAgent.agentOnline, true);
  assert.equal(withAgent.steamBusy, true);
  assert.equal(withAgent.gameRunning, false);
  assert.equal(withAgent.restartEntity, 'button.r');
  assert.equal(withAgent.lockEntity, 'button.l');
  // A button that is missing or unavailable (agent offline) counts as unknown: pressing it does nothing
  const deadButtons = card.buildModel({ ...states, 'button.r': state('unavailable') }, {
    entities: ids.entities,
    agent: { ...ids.agent, restart_button: 'button.r', lock_button: 'button.l' },
  });
  assert.equal(deadButtons.restartEntity, '');
  assert.equal(deadButtons.lockEntity, '');

  const empty = card.buildModel({}, ids);
  assert.equal(empty.pcOn, false);
  assert.equal(empty.library, null);
  assert.equal(empty.free, null);
  assert.equal(empty.purchasesKnown, false);
});

test('which buttons a row shows', () => {
  const base = { playing: '', pcOn: true, actionsWhenPcOff: true, open: new Set() };
  const game = { appid: '1', unavailable: false };
  assert.deepEqual(card.rowActions({ ...base, list: 'installed', game }),
    { launch: true, uninstall: true, autoUpdate: true, update: false, install: false });
  // The running game: no start, no uninstall
  assert.deepEqual(card.rowActions({ ...base, list: 'installed', game, playing: '1' }),
    { launch: false, uninstall: false, autoUpdate: true, update: false, install: false });
  // A game on a missing drive: no controls at all
  assert.deepEqual(card.rowActions({ ...base, list: 'installed', game: { appid: '1', unavailable: true } }),
    { launch: false, uninstall: false, autoUpdate: false, update: false, install: false });
  // PC off: the actions stay unless switched off; auto update always stays
  assert.equal(card.rowActions({ ...base, pcOn: false, list: 'installed', game }).launch, true);
  const off = card.rowActions({ ...base, pcOn: false, actionsWhenPcOff: false, list: 'installed', game });
  assert.equal(off.launch, false);
  assert.equal(off.uninstall, false);
  assert.equal(off.autoUpdate, true);
  assert.equal(card.rowActions({ ...base, pcOn: false, actionsWhenPcOff: false, list: 'updates', game }).update, false);
  assert.equal(card.rowActions({ ...base, pcOn: false, actionsWhenPcOff: false, list: 'not_installed', game }).install, false);
  // Already in the job or the queue
  assert.equal(card.rowActions({ ...base, list: 'updates', game, open: new Set(['1']) }).update, false);
  assert.equal(card.rowActions({ ...base, list: 'not_installed', game, open: new Set(['1']) }).install, false);
  assert.equal(card.rowActions({ ...base, list: 'not_installed', game }).install, true);
});

test('a sent wake holds the wake button until the PC is on', () => {
  const now = 1000000;
  const until = now + card.WAKE_HOLD_MS;
  assert.equal(card.wakeHeld({ pcOn: false }, until, now), true);
  assert.equal(card.wakeHeld({ pcOn: false }, until, until), false);
  assert.equal(card.wakeHeld({ pcOn: true }, until, now), false);
  assert.equal(card.wakeHeld({ pcOn: false }, 0, now), false);
  assert.equal(card.wakeHeld(null, until, now), false);
});

test('which buttons the PC section shows', () => {
  const all = { pcEntity: 'switch.pc', restartEntity: 'button.r', lockEntity: 'button.l' };
  // PC off, agent offline: only wake (actions_when_pc_off plays no part)
  assert.deepEqual(card.pcActions({ ...all, pcOn: false, agentOnline: false }),
    { wake: true, shutdown: false, restart: false, lock: false });
  // PC on, agent online: everything but wake
  assert.deepEqual(card.pcActions({ ...all, pcOn: true, agentOnline: true }),
    { wake: false, shutdown: true, restart: true, lock: true });
  // PC on (reachable) but agent offline: nothing, the agent's buttons are unavailable
  assert.deepEqual(card.pcActions({ ...all, pcOn: true, agentOnline: false }),
    { wake: false, shutdown: false, restart: false, lock: false });
  // A core without the agent buttons in steam_engine/entities: they are hidden
  assert.deepEqual(card.pcActions({ pcEntity: 'switch.pc', restartEntity: '', lockEntity: '', pcOn: true, agentOnline: true }),
    { wake: false, shutdown: true, restart: false, lock: false });
  assert.deepEqual(card.pcActions({ pcEntity: '', pcOn: false, agentOnline: false }),
    { wake: false, shutdown: false, restart: false, lock: false });
});

test('PC actions warn about a running game and, for a restart, a busy Steam', () => {
  assert.deepEqual(card.pcWarnings('restart', { gameRunning: false, steamBusy: false }), []);
  assert.deepEqual(card.pcWarnings('restart', { gameRunning: true, steamBusy: true }), ['warn_game', 'warn_steam']);
  assert.deepEqual(card.pcWarnings('restart', { gameRunning: false, steamBusy: true }), ['warn_steam']);
  // A busy Steam keeps the PC on for a shut down; the dialog text says so
  assert.deepEqual(card.pcWarnings('shutdown', { gameRunning: false, steamBusy: true }), []);
  assert.deepEqual(card.pcWarnings('shutdown', { gameRunning: true, steamBusy: false }), ['warn_game']);
});

test('PC actions call the PC switch and the agent buttons', () => {
  const m = { pcEntity: 'switch.pc', restartEntity: 'button.r', lockEntity: '' };
  assert.deepEqual(card.pcServiceCall('wake', m), { domain: 'switch', service: 'turn_on', target: { entity_id: 'switch.pc' } });
  assert.deepEqual(card.pcServiceCall('shutdown', m), { domain: 'switch', service: 'turn_off', target: { entity_id: 'switch.pc' } });
  assert.deepEqual(card.pcServiceCall('restart', m), { domain: 'button', service: 'press', target: { entity_id: 'button.r' } });
  assert.equal(card.pcServiceCall('lock', m), null);
  assert.equal(card.pcServiceCall('other', m), null);
});

test('answers of the actions become messages with the game name', () => {
  assert.deepEqual(card.responseMessage('de', 'uninstall', 'Raft', { sent: true }),
    { type: 'success', text: 'Deinstallation von Raft gestartet', track: true });
  assert.deepEqual(card.responseMessage('de', 'install', 'Raft', { queued: true, sent: false }),
    { type: 'success', text: 'Raft in der Warteschlange', track: true });
  assert.deepEqual(card.responseMessage('en', 'update', 'Raft', { queued: false, sent: true, woken: false }),
    { type: 'success', text: 'Update of Raft started', track: true });
  assert.deepEqual(card.responseMessage('en', 'launch', 'Raft', { sent: true }),
    { type: 'success', text: 'Raft is starting', track: false });
  assert.deepEqual(card.responseMessage('en', 'launch', 'Raft', { sent: false, reason: 'game_running' }),
    { type: 'error', text: 'Raft: not done, a game is running', track: false });
  assert.deepEqual(card.responseMessage('de', 'uninstall', 'Raft', { sent: false, reason: 'already_sent' }),
    { type: 'error', text: 'Raft: nicht ausgeführt, wurde gerade erst gesendet', track: false });
  assert.deepEqual(card.responseMessage('en', 'install', 'Raft', { queued: false, sent: false, reason: 'already_queued' }),
    { type: 'error', text: 'Raft: not done, already in the running job or the queue', track: false });
  // Not handed over without a reason: the job waits for the agent
  const pending = card.responseMessage('en', 'install', 'Raft', { queued: false, sent: false, woken: true });
  assert.equal(pending.type, 'info');
  assert.equal(pending.track, true);
  assert.equal(card.responseMessage('en', 'auto_update', 'Raft', { appid: '1', auto_update: true }), null);
  assert.equal(card.responseMessage('en', 'auto_update', 'Raft', { appid: 'x', auto_update: null, reason: 'invalid_appid' }).type, 'error');
  assert.equal(card.responseMessage('en', 'check', '', { games: [{}, {}], skipped: false }).text, 'Update check done: 2 updates');
  assert.equal(card.responseMessage('de', 'check', '', { games: [], skipped: false }).text, 'Update-Suche fertig: alles aktuell');
  assert.equal(card.responseMessage('en', 'check', '', { games: [], skipped: true }).type, 'info');
});

test('the end of a job is only taken when it came after the action', () => {
  const before = state('done', { ok: ['1'] });
  const mark = card.statusSignature(before);
  // The same end again (e.g. written again after an MQTT reconnect) is not the end of the new job
  assert.equal(card.jobOutcome('1', state('done', { ok: ['1'] }), mark), null);
  assert.equal(card.jobOutcome('1', state('downloading', { appid: '1', position: 1 }), mark), null);
  assert.equal(card.jobOutcome('1', state('done', { ok: ['1'], updated: 'later' }), mark), 'ok');
  assert.equal(card.jobOutcome('1', state('done_with_errors', { ok: [], failed: ['1'] }), mark), 'failed');
  assert.equal(card.jobOutcome('1', state('done_with_errors', { no_space: [{ appid: '1', needed_gb: 50 }] }), mark), 'no_space');
  assert.equal(card.jobOutcome('1', state('done_with_errors', { game_running: ['1'] }), mark), 'game_running');
  assert.equal(card.jobOutcome('1', state('done', { skipped: '1' }), mark), 'skipped');
  // The end of another job (ours was queued)
  assert.equal(card.jobOutcome('1', state('done', { ok: ['2'] }), mark), null);
  // aborted names no games: it only counts once the game's job was seen running
  assert.equal(card.jobOutcome('1', state('aborted', {}), mark), null);
  assert.equal(card.jobOutcome('1', state('aborted', {}), mark, true), 'aborted');
  assert.equal(card.jobOutcome('1', undefined, mark), null);
  // A job with the same result as the one before: its end equals the mark, the run tells it apart
  assert.equal(card.jobOutcome('1', state('done', { ok: ['1'] }), mark, true), 'ok');
});

test('a running job names the games it is about', () => {
  assert.equal(card.jobRunsFor('1', state('started', { appids: ['1', '2'], count: 2 })), true);
  assert.equal(card.jobRunsFor('3', state('started', { appids: ['1', '2'], count: 2 })), false);
  assert.equal(card.jobRunsFor('1', state('downloading', { appid: '1', position: 1 })), true);
  assert.equal(card.jobRunsFor('1', state('downloading', { appid: '2', position: 1 })), false);
  assert.equal(card.jobRunsFor('1', state('error', { appid: '1', position: 1 })), true);
  // Ends and states without a running job do not count
  assert.equal(card.jobRunsFor('1', state('error', { appid: '1' })), false);
  assert.equal(card.jobRunsFor('1', state('done', { ok: ['1'] })), false);
  assert.equal(card.jobRunsFor('1', undefined), false);
});

test('completion messages name the game', () => {
  const library = state('1', { games: [{ appid: '2', name: 'Other' }] });
  const uninstall = { action: 'uninstall', appid: '1', name: 'Raft', mark: '' };
  assert.deepEqual(card.completionMessage('de', uninstall, library, undefined), { type: 'success', text: 'Raft deinstalliert' });
  const stillThere = state('1', { games: [{ appid: '1', name: 'Raft' }] });
  assert.equal(card.completionMessage('de', uninstall, stillThere, undefined), null);
  // While the library is not known nothing is said
  assert.equal(card.completionMessage('de', uninstall, undefined, undefined), null);

  const mark = card.statusSignature(state('done', { ok: ['9'] }));
  const update = { action: 'update', appid: '1', name: 'Raft', mark };
  assert.deepEqual(card.completionMessage('en', update, library, state('done', { ok: ['1'] })), { type: 'success', text: 'Raft updated' });
  const install = { action: 'install', appid: '1', name: 'Raft', mark };
  assert.deepEqual(card.completionMessage('en', install, library, state('done', { ok: ['1'] })), { type: 'success', text: 'Raft installed' });
  assert.equal(card.completionMessage('en', install, library, state('done_with_errors', { failed: ['1'] })).type, 'error');
  assert.equal(card.completionMessage('en', install, library, state('done', { ok: ['9'] })), null);
  // The same end as at the tap, after the game's job was seen running
  const same = card.statusSignature(state('done', { ok: ['1'] }));
  assert.equal(card.completionMessage('en', { ...update, mark: same }, library, state('done', { ok: ['1'] })), null);
  assert.deepEqual(card.completionMessage('en', { ...update, mark: same, ran: true }, library, state('done', { ok: ['1'] })),
    { type: 'success', text: 'Raft updated' });
});

test('HTML is escaped and image URLs are built from the app ID', () => {
  assert.equal(card.escapeHtml('<a href="x">&\'</a>'), '&lt;a href=&quot;x&quot;&gt;&amp;&#39;&lt;/a&gt;');
  assert.equal(card.escapeHtml(undefined), '');
  assert.equal(card.pictureUrl('440'), 'https://cdn.cloudflare.steamstatic.com/steam/apps/440/header.jpg');
});
