// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// /usr/libexec/orbo-weekly (#398) with the fake fs and uci: what the router recorded becomes the message,
// the preview is the message sent, one per chosen time also after a restart, no outside request.

'use strict';

import { test, eq, ok, done } from 't';
import * as T from 'orbo.traffic';

const NOW = time();
const H = 3600, D = 86400;
const l = gmtime(NOW);
const DAYS = ['sun', 'mon', 'tue', 'wed', 'thu', 'fri', 'sat'];
const DIR = '/tmp/orbo/notify', FLASH = '/etc/orbo/notify-weekly.json';

const h1 = T.ring_new('h1');
const hour = NOW - NOW % H;

T.ring_put(h1, hour - 9 * D, 'i:wan', 7000000000, 0);
T.ring_put(h1, hour - 2 * D, 'i:wan', 5000000000, 1000000000);
T.ring_put(h1, hour - 2 * D, 'c:AA:BB:CC:00:00:01', 4000000000, 0);
T.ring_put(h1, hour - 2 * D, 'c:AA:BB:CC:00:00:02', 1000000000, 0);
T.ring_put(h1, hour - H, 'i:lan', 9000000000, 0);

const samples = [];

for (let i = 180; i > 0; i--)
	push(samples, i in [100, 99, 98] ? { t: NOW - NOW % 60 - i * 60, state: 'down' } : { t: NOW - NOW % 60 - i * 60, state: 'up', ms: 9, loss: 0 });

const cmds = [];

global.FAKE = {
	wall: NOW,
	files: {
		'/proc/sys/kernel/hostname': 'OrboHome\n',
		'/var/run/orbo/clock': '',
		'/tmp/dhcp.leases': '1795180000 aa:bb:cc:00:00:02 192.168.1.11 tv *\n',
		'/etc/orbo/clients.json': '{"AA:BB:CC:00:00:01":{"name":"Laptop *_[x](y)"}}',
		'/tmp/orbo/traffic/state.json': sprintf('%J', { ...T.empty_state(), since: NOW - 20 * D, meta: { 'AA:BB:CC:00:00:01': { mac: 'AA:BB:CC:00:00:01' }, 'AA:BB:CC:00:00:02': { mac: 'AA:BB:CC:00:00:02' } } }),
		'/tmp/orbo/traffic/h1.json': sprintf('%J', h1),
		'/tmp/orbo/quality/ring.json': sprintf('%J', { v: 1, uplinks: { wan: { targets: [], samples } } }),
		'/etc/orbo-backups/state.json': sprintf('%J', { last: { time: NOW - D, reason: 'scheduled', ok: true } }),
	},
	uciconf: {
		orbo: { wan: { '.type': 'uplink', name: 'Fiber' } },
		orbo_notify: {
			main: { '.type': 'notify', enabled: '1', weekly: '1', weekly_day: DAYS[l.wday % 7], weekly_time: sprintf('%02d:%02d', l.hour, l.min) },
			ntfy: { '.type': 'channel', enabled: '1', topic: 'home' },
		},
		system: { s: { '.type': 'system', timezone: 'UTC0' } },
		dhcp: {},
	},
};

global.FAKE.popen = (cmd) => {
	push(cmds, cmd);
	return { out: index(cmd, 'apk') >= 0 ? 'orbo-9.9.9-r1 noarch {orbo} (Apache-2.0) [upgradable from: orbo-1.7.0-r1]\n' : '', rc: 0 };
};

// The script's clock stands still: on a slow CPU loading it takes over a second (#403).
global.time = () => global.FAKE.wall;

const F = global.FAKE.files;

function load(state) {
	global.ORBO_WEEKLY_TEST = true;

	const m = loadfile(sourcepath(0, true) + '/../../libexec/orbo-weekly')();

	return m;
}

const queue = () => json(F[`${DIR}/queue.json`] ?? '[]');
const record = (handled) => sprintf('%J', { v: 1, since: NOW - 30 * D, handled, saved: NOW - H, upto: 0, cur: {}, out: [], min: {}, new: [{ mac: 'aa:bb:cc:00:00:02', ts: NOW - D }] });

test('first run: the record starts, nothing is sent for a time already passed', () => {
	load().tick();
	const handled = json(F[FLASH]).handled;

	// The script reads the real clock, which may have moved on since NOW.
	eq([length(queue()), handled >= NOW && handled <= NOW + 60], [0, true]);
});

test('due: queued once, with what the router recorded', () => {
	F[`${DIR}/weekly.json`] = F[FLASH] = record(NOW - 7 * D);
	F[`${DIR}/state.json`] = sprintf('%J', { update_ok: NOW - H });
	load().tick();

	const q = queue(), body = q[0]?.p?.body ?? '';

	eq([length(q), q[0]?.event, q[0]?.p?.slot], [1, 'weekly', NOW - NOW % 60]);

	for (let s in ['Internet: 1 outage, 3 min', 'Measured for 3 h only.', 'New devices: 1\n- tv', 'Data used\n- Fiber: 6.0 GB\nTop devices\n- Laptop *_[x](y): 4.0 GB\n- tv: 1.0 GB', 'Update available: Orbo 9.9.9', 'Last backup: '])
		ok(index(body, s) >= 0, `${s}\n${body}`);

	eq(index(body, '9.0 GB'), -1, 'the LAN is no Internet line');
	load().tick();
	eq(length(queue()), 1, 'not twice');
});

test('preview: the same message, nothing written', () => {
	const files = sprintf('%J', F);
	const m = load().preview();

	eq([m.title, m.body], ['OrboHome: Weekly summary', queue()[0].p.body]);
	eq(sprintf('%J', F), files);
});

test('the package lists are read, never fetched', () => {
	for (let c in cmds)
		ok(index(c, '--no-network') > 0 || index(c, 'apk') < 0, c);
});

test('restart: queued again when it was not sent, not when it was', () => {
	for (let f in ['queue', 'state', 'weekly'])
		delete F[`${DIR}/${f}.json`];

	F[FLASH] = record(NOW - 7 * D);
	load().tick();
	eq(length(queue()), 1);

	for (let f in ['queue', 'state', 'weekly'])
		delete F[`${DIR}/${f}.json`];

	F[FLASH] = record(NOW);
	load().tick();
	eq(length(queue()), 0);
});

test('no trusted clock yet, or no Internet: it waits', () => {
	F[`${DIR}/weekly.json`] = record(NOW - 7 * D);
	F['/tmp/orbo/quality/ring.json'] = sprintf('%J', { v: 1, uplinks: { wan: { targets: [], samples: [...slice(samples, 0, -3), ...map(slice(samples, -3), (s) => ({ t: s.t, state: 'down' }))] } } });
	delete F[`${DIR}/state.json`];
	load().tick();
	eq([length(queue()), json(F[`${DIR}/state.json`]).weekly_next <= time() + 60], [0, true]);
});

test('off: nothing at all', () => {
	global.FAKE.uciconf.orbo_notify.main.weekly = '0';

	const files = sprintf('%J', F);

	load().tick();
	eq(sprintf('%J', F), files);
});

done();
