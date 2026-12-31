// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Cable health (#393): usual speeds, sleeping and swapped devices, error counters, loops
// (router/lib/orbo/cables.uc), the sampler (router/libexec/orbo-cables) on a fake sysfs and logd, and
// `orbo.ports health` / `resetHealth`.

'use strict';

import { test, eq, ok, done } from 't';
import { make } from 'fakerpcd';
import * as C from 'orbo.cables';
import * as N from 'orbo.notify';

for (let k, v in {
	UBUS_STATUS_OK: 0, UBUS_STATUS_INVALID_ARGUMENT: 2, UBUS_STATUS_NOT_FOUND: 4, UBUS_STATUS_NO_DATA: 5,
	UBUS_STATUS_PERMISSION_DENIED: 6, UBUS_STATUS_TIMEOUT: 7, UBUS_STATUS_UNKNOWN_ERROR: 9, UBUS_STATUS_CONNECTION_FAILED: 10,
})
	global[k] = v;

const AP = 'aa:bb:cc:00:00:01', PHONE = 'aa:bb:cc:00:00:02', PRINTER = 'aa:bb:cc:00:00:03';

/** A port seen once a minute: run(minutes, changes) → the events of those minutes. */
function rig(db) {
	const r = { st: C.check_state(null, db), up: 100, o: { carrier: true, speed: 1000, relinks: 1, packets: 0, errors: 0, macs: [AP], bridged: true, blocked: false } };

	r.run = (n, changes, rate) => {
		const events = [];

		for (let k, v in changes ?? {})
			r.o[k] = v;

		for (let i = 0; i < n; i++) {
			r.up += 60;
			r.o.packets += rate?.packets ?? 600;
			r.o.errors += rate?.errors ?? 0;
			push(events, ...C.step(r.st, { up: r.up, ports: { lan1: { ...r.o } }, own: rate?.own }));
		}

		return events;
	};

	r.view = () => C.view(r.st, ['lan1']);

	return r;
}

const kinds = (events) => map(events, (e) => e.kind);

test('the usual speed is learned after ten minutes', () => {
	const r = rig();

	r.run(10);
	eq(r.st.learned, {});
	r.run(1);
	eq(r.st.learned.lan1.speed, 1000);
	eq(r.view(), { checked: true, ports: [{ device: 'lan1', usual: 1000 }], loop: null });
	eq(C.view(null, ['lan1']), { checked: false, ports: [{ device: 'lan1', usual: null }], loop: null });
});

test('an access point that falls to 100 Mbps is told once, and when it is back', () => {
	const r = rig();

	r.run(20);
	eq(r.run(10, { speed: 100, relinks: 3, macs: [AP, PHONE] }), []);
	eq(r.run(30), [{ kind: 'slow', device: 'lan1', speed: 100, usual: 1000 }]);
	eq(r.view().ports[0].slow, { speed: 100, usual: 1000 });
	eq(r.run(1, { speed: 1000, relinks: 5 }), [{ kind: 'restored', device: 'lan1', speed: 1000 }]);
	eq(r.view().ports[0].slow, null);

	// Again the same day: on the screen, not told again. The next day: told.
	eq(kinds(r.run(30, { speed: 100 })), []);
	ok(r.view().ports[0].slow);
	r.run(1, { speed: 1000 });
	r.run(1440);
	eq(kinds(r.run(30, { speed: 100 })), ['slow']);
});

test('a device that is always 100 Mbps, and a faster one later', () => {
	const r = rig();

	eq(r.run(3000, { speed: 100 }), []);
	eq(r.st.learned.lan1.speed, 100);
	r.run(30, { speed: 2500 });
	eq(r.st.learned.lan1.speed, 2500);
});

test('a sleeping computer: slow and quiet', () => {
	const r = rig();

	r.run(60);
	eq(r.run(600, { speed: 100, relinks: 2 }, { packets: 5 }), []);
	eq(r.view().ports[0].slow, null);

	// A few busy minutes in the night do not add up.
	for (let i = 0; i < 20; i++) {
		eq(r.run(3, null, { packets: 200 }), []);
		eq(r.run(10, null, { packets: 5 }), []);
	}

	eq(r.st.learned.lan1.speed, 1000);
	eq(r.run(60, { speed: 1000, relinks: 3 }), []);
});

test('another device on the port: no alert, its speed becomes the usual one', () => {
	const r = rig();

	r.run(60);
	r.run(3, { carrier: false });
	eq(r.run(59, { carrier: true, speed: 100, relinks: 3, macs: [PRINTER] }), []);
	eq(r.st.learned.lan1.speed, 1000);
	eq(r.run(5), []);
	eq(r.st.learned.lan1.speed, 100);
	eq(keys(r.st.learned.lan1.macs), [PRINTER]);

	// The first one is back, then slow: told.
	r.run(20, { speed: 1000, relinks: 5, macs: [AP] });
	eq(kinds(r.run(20, { speed: 100, relinks: 6 })), ['slow']);
});

test('nothing seen behind a bridge port says nothing; a WAN port has no table', () => {
	let r = rig();

	r.run(60);
	eq(r.run(200, { speed: 100, macs: [] }), []);

	r = rig();
	r.run(60, { bridged: false, macs: null });
	eq(kinds(r.run(20, { speed: 100 })), ['slow']);
});

test('unknown speed (virtual or fibre ports) is skipped', () => {
	const r = rig();

	eq(r.run(100, { speed: null }), []);
	eq(r.view().ports[0].usual, null);
});

test('after a restart: learned speeds come from flash, counters start again', () => {
	let r = rig({ saved: 1000, learned: { lan1: { speed: 1000, macs: { [AP]: 5, junk: 1 } }, bad: 3 } });

	eq(r.st.learned, { lan1: { speed: 1000, macs: { [AP]: 5 } } });
	eq(kinds(r.run(12, { speed: 100, errors: 50000 })), ['slow']);

	// The counter went back (driver reloaded): no error.
	r = rig();
	r.run(20, { errors: 90000 });
	eq(r.run(60, { errors: 0, packets: 0 }), []);
});

test('errors that keep growing', () => {
	const r = rig();

	eq(r.run(120, null, { errors: 1, packets: 600 }), [], 'under ten in five minutes');
	eq(kinds(r.run(20, null, { errors: 5 })), ['errors']);
	ok(r.view().ports[0].errors >= 75);
	eq(r.run(100, null, { errors: 5 }), [], 'told once');

	r.run(150);
	ok(r.view().ports[0].errors != null, 'not over yet');
	r.run(60);
	eq(r.view().ports[0].errors, null, 'over after three quiet hours');

	eq(r.run(1, null, { errors: 5000 }), []);
	eq(r.run(120), [], 'one burst is nothing');
	eq(r.run(120, null, { errors: 5, packets: 100000 }), [], 'one in 20,000 packets');
	eq(r.run(120, { errors: null }), [], 'a driver without counters');
});

test('unplugging the cable forgets its errors', () => {
	const r = rig();

	r.run(30, null, { errors: 50 });
	ok(r.view().ports[0].errors);
	r.run(1, { carrier: false });
	eq(r.view().ports[0].errors, null);
});

test('errors that are not the cable', () => {
	eq(C.cable_errors({ errors: null, crc: null }), null);
	eq(C.cable_errors({ errors: 0, crc: 0 }), 0);
	eq(C.cable_errors({ errors: 100, crc: 0, length: 60, missed: 40 }), 0);
	eq(C.cable_errors({ errors: 100, crc: 70, frame: 10, length: 20 }), 80);
	eq(C.cable_errors({ errors: 100 }), 100);
	eq(C.cable_errors({ errors: 0, crc: 5 }), 5);
});

test('a loop, and its end', () => {
	const r = rig();

	eq(r.run(5, null, { own: { lan1: 4 } }), [], 'a few');
	eq(r.run(3, null, { own: { lan1: 60, phy0: 60 } }), [{ kind: 'loop', devices: ['lan1'] }]);
	eq(r.view().loop, { devices: ['lan1'] });
	r.run(9);
	ok(r.view().loop);
	r.run(3);
	eq(r.view().loop, null);
	eq(r.run(3, null, { own: { lan1: 60 } }), [], 'told once a day');
	ok(r.view().loop);
});

test('a port STP holds back', () => {
	const r = rig();

	eq(r.run(1, { blocked: true }), []);
	eq(r.run(5), [{ kind: 'paused', device: 'lan1' }]);
	eq(r.view().ports[0].paused, true);
	r.run(1, { blocked: false });
	eq(r.view().ports[0].paused, null);
});

const own = (id, port, source) => ({ id, source: source ?? 0, priority: 4, time: 1, msg: `[  12.345678] br-lan: received packet on ${port} with own address as source address (addr:e4:5f:01:a3:f0:10, vlan:0)` });

test('the kernel lines', () => {
	const log = [own(7, 'lan1'), own(8, 'lan2'), own(9, 'lan1'), own(10, 'lan1', 1), { id: 11, source: 0, msg: 'other' }];

	eq(C.own_packets({ log }, null), { last: 11, own: {} }, 'first run');
	eq(C.own_packets({ log }, 7), { last: 11, own: { lan2: 1, lan1: 1 } }, 'only new ones, only the kernel');
	eq(C.own_packets({ log }, 11), { last: 11, own: {} });
	eq(C.own_packets({ log }, 500), { last: 11, own: { lan1: 2, lan2: 1 } }, 'logd restarted');
	eq(C.own_packets(null, 7), { last: 7, own: {} }, 'no logd');
});

test('flash: once a day, only when something was learned', () => {
	const r = rig();

	ok(!C.save_due(r.st, 100000));
	r.run(20);
	ok(C.save_due(r.st, 100000), 'the first time');
	C.saved(r.st, 100000);
	r.run(100);
	ok(!C.save_due(r.st, 900000), 'nothing new');
	r.run(20, { speed: 2500 });
	ok(!C.save_due(r.st, 100000 + 3600));
	ok(C.save_due(r.st, 100000 + 86400));
	ok(C.save_due(r.st, 10), 'the clock moved back');
});

test('addresses kept per port are bounded', () => {
	const r = rig();

	for (let i = 0; i < 100; i++)
		r.run(1, { macs: [AP, sprintf('02:00:00:00:00:%02x', i)] });

	ok(length(r.st.learned.lan1.macs) <= C.CAP);
	ok(r.st.learned.lan1.macs[AP] > 50, 'the one that is always there stays');
});

/* ── the sampler and the plugin ──────────────────────────────────────── */

const SYS = '/sys/class/net', STATE = '/tmp/orbo/cables/state.json', DB = '/etc/orbo/cables.json';

function fdb(mac, port) {
	return join('', map(split(mac, ':'), (b) => chr(hex(b)))) + chr(port, 0, 0, 0, 0, 0, 0, 0, 0, 0);
}

function port(d, l) {
	const f = global.FAKE.files;

	for (let k, v in l)
		if (v == null)
			delete f[`${SYS}/${d}/${k}`];
		else
			f[`${SYS}/${d}/${k}`] = `${v}\n`;
}

global.FAKE = make();
global.FAKE.dirs = {};
global.FAKE.wall = 1795350000;
global.FAKE.now = 1000;
global.FAKE.append = true;
global.FAKE.links = { [`${SYS}/lan1/master`]: '../br-lan', [`${SYS}/lan2/master`]: '../br-lan' };
global.FAKE.listings = { [`${SYS}/br-lan/brif`]: ['lan1', 'lan2'] };
global.FAKE.files['/etc/board.json'] = sprintf('%J', { network: { lan: { ports: ['lan1', 'lan2'] }, wan: { device: 'wan' } } });
global.FAKE.files[`${SYS}/br-lan/brif/lan1/port_no`] = '0x1\n';
global.FAKE.files[`${SYS}/br-lan/brif/lan2/port_no`] = '0x2\n';
global.FAKE.files[`${SYS}/br-lan/brforward`] = fdb(AP, 1);
global.FAKE.files[`${SYS}/br-lan/bridge/stp_state`] = '0\n';
global.FAKE.uciconf = {
	orbo: { main: { '.type': 'orbo' }, port_lan1: { '.type': 'port', name: 'Office AP' } },
	orbo_notify: {
		main: { '.type': 'notify', enabled: '1' },
		ntfy: { '.type': 'channel', enabled: '1', server: 'https://ntfy.sh', topic: 'abc' },
	},
};

let lines = [];

global.FAKE.call = (object, method) => object == 'log' && method == 'read' ? { log: lines } : null;
global.time = () => global.FAKE.wall;
global.clock = () => [global.FAKE.now, 0];
global.system = () => 0;
global.sleep = () => true;
global.ORBO_CABLES_TEST = true;

const dir = sourcepath(0, true) + '/../../';
const cron = loadfile(dir + 'libexec/orbo-cables')();
const api = loadfile(dir + 'ucode/orbo-ports.uc')()['orbo.ports'];

function call(method, args) {
	let out = null;

	api[method].call({ args: args ?? {}, info: {}, defer: () => null, reply: (d) => { out = d; } });
	return out;
}

function minutes(n, packets) {
	for (let i = 0; i < n; i++) {
		global.FAKE.now += 60;
		global.FAKE.wall += 60;
		port('lan1', { 'statistics/rx_packets': global.FAKE.now * (packets ?? 10) });
		eq(cron.sample(), 0);
	}
}

const stored = () => json(global.FAKE.files[STATE]);

test('sampler: learns, saves once, tells, resets', () => {
	eq(call('health').checked, false);
	port('lan1', { carrier: 1, speed: 1000, carrier_changes: 1, 'statistics/rx_errors': 0, 'statistics/rx_crc_errors': 0, 'brport/state': 3 });
	port('lan2', { carrier: 0 });
	port('wan', { carrier: 1, speed: -1 });
	lines = [own(5, 'lan1')];
	minutes(12);
	eq(json(global.FAKE.files[DB]).learned.lan1, { speed: 1000, macs: { [AP]: 11 } });
	eq(call('health'), { checked: true, ports: [{ device: 'wan', usual: null }, { device: 'lan1', usual: 1000 }, { device: 'lan2', usual: null }], loop: null });

	const before = global.FAKE.files[DB];

	port('lan1', { speed: 100, carrier_changes: 3 });
	minutes(15);
	eq(global.FAKE.files[DB], before, 'no flash write');
	eq(call('health').ports[1], { device: 'lan1', usual: 1000, slow: { speed: 100, usual: 1000 } });

	const log = global.FAKE.files['/tmp/orbo/events/log'];

	ok(index(log, '"key": "events.cable.slow"') > 0, 'event');
	ok(index(log, 'LAN 1 (Office AP)') > 0, 'port name');

	const q = json(global.FAKE.files['/tmp/orbo/notify/queue.json']);

	eq([length(q), q[0].event, q[0].kind], [1, 'cable', 'slow']);
	eq(N.compose(q[0], {}).title, 'Slow cable on port LAN 1 (Office AP)');
	ok(index(N.compose(q[0], { lang: 'fr' }).body, '100 Mbps au lieu de 1000 Mbps') > 0);

	eq(call('resetHealth', { device: 'lan9', what: 'speed' }).error.kind, 'not-found');
	eq(call('resetHealth', { device: 'lan1' }).error.fields, { what: 'bad-value' });
	eq(call('resetHealth', { device: 'lan1', what: 'speed' }).ports[1], { device: 'lan1', usual: 100 });
	eq(json(global.FAKE.files[DB]).learned.lan1.speed, 100);
	minutes(30);
	eq(call('health').ports[1], { device: 'lan1', usual: 100 });
});

test('sampler: errors, then "I replaced the cable"', () => {
	for (let i = 1; i <= 20; i++) {
		port('lan1', { 'statistics/rx_errors': i * 100, 'statistics/rx_crc_errors': i * 90, 'statistics/rx_length_errors': i * 10 });
		minutes(1);
	}

	ok(call('health').ports[1].errors > 900);

	const before = global.FAKE.files[DB];

	eq(call('resetHealth', { device: 'lan1', what: 'errors' }).ports[1], { device: 'lan1', usual: 100 });
	eq(global.FAKE.files[DB], before);
});

test('sampler: loop and STP', () => {
	for (let i = 0; i < 12; i++)
		push(lines, own(20 + i, i % 2 ? 'lan1' : 'lan2'));

	minutes(1);
	eq(call('health').loop, null, 'six on each port so far');

	for (let i = 0; i < 12; i++)
		push(lines, own(40 + i, i % 2 ? 'lan1' : 'lan2'));

	minutes(1);
	eq(call('health').loop, { devices: ['lan1', 'lan2'] });

	const q = json(global.FAKE.files['/tmp/orbo/notify/queue.json']);

	eq(q[-1].p.port, 'LAN 1 (Office AP), LAN 2');

	global.FAKE.files[`${SYS}/br-lan/bridge/stp_state`] = '1\n';
	port('lan1', { 'brport/state': 4 });
	minutes(2);
	eq(call('health').ports[1].paused, true);
	eq(length(json(global.FAKE.files['/tmp/orbo/notify/queue.json'])), length(q), 'STP did its job: no notification');
	eq(stored().ports.lan2.told, {});
});

test('sampler: a busy lock and a device without ports', () => {
	global.FAKE.dirs['/tmp/orbo/cables/lock'] = global.FAKE.wall + 60;

	const before = global.FAKE.files[STATE];

	eq(cron.sample(), 0);
	eq(global.FAKE.files[STATE], before);
	eq(call('resetHealth', { device: 'lan1', what: 'speed' }).error.kind, 'conflict');
	delete global.FAKE.dirs['/tmp/orbo/cables/lock'];

	delete global.FAKE.files[STATE];
	global.FAKE.files['/etc/board.json'] = '{}';
	eq(cron.sample(), 0);
	eq(global.FAKE.files[STATE], null);
	eq(call('health').ports, []);
});

test('sampler: a 52-port switch, its bridge named `switch` (#401)', () => {
	const names = [];

	for (let i = 1; i <= 52; i++) {
		push(names, `lan${i}`);
		global.FAKE.links[`${SYS}/lan${i}/master`] = '../switch';
		global.FAKE.files[`${SYS}/switch/brif/lan${i}/port_no`] = sprintf('0x%x\n', i);
		port(`lan${i}`, { carrier: i > 49 ? 1 : 0, speed: i > 49 ? 1000 : -1, carrier_changes: 1, 'brport/state': 3 });
	}

	global.FAKE.files['/etc/board.json'] = sprintf('%J', { network: { lan: { ports: names, protocol: 'static' } } });
	global.FAKE.listings[`${SYS}/switch/brif`] = names;
	global.FAKE.files[`${SYS}/switch/brforward`] = fdb(AP, 52);
	delete global.FAKE.files[DB];
	lines = [own(5, 'lan1')];

	const busy = () => {
		for (let i = 0; i < 15; i++) {
			port('lan52', { 'statistics/rx_packets': global.FAKE.now * 10 });
			minutes(1);
		}
	};

	busy();
	port('lan52', { speed: 100, carrier_changes: 3 });
	busy();

	const h = call('health');

	eq(length(h.ports), 52);
	eq(h.ports[51], { device: 'lan52', usual: 1000, slow: { speed: 100, usual: 1000 } });
	eq(length(filter(h.ports, (p) => p.usual)), 3);
	eq(json(global.FAKE.files['/tmp/orbo/notify/queue.json'])[-1].p.port, 'LAN 52');
	ok(length(global.FAKE.files[STATE]) < 16384, 'state stays small');
});

done();
