// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Drives router/ucode/orbo-wifi.uc against a fake netifd and a fake rpcd `iwinfo` object:
// the no-radio path, argument checks, the 5-minute cache, `force`, the DFS guard (no scan is ever
// sent), radios that are down, failed scans, two requests sharing one scan, and `advise`.

'use strict';

import { test, eq, ok, done } from 't';
import * as FX from 'wifi_fixtures';

for (let k, v in {
	UBUS_STATUS_OK: 0, UBUS_STATUS_INVALID_COMMAND: 1, UBUS_STATUS_INVALID_ARGUMENT: 2,
	UBUS_STATUS_METHOD_NOT_FOUND: 3, UBUS_STATUS_NOT_FOUND: 4, UBUS_STATUS_NO_DATA: 5,
	UBUS_STATUS_PERMISSION_DENIED: 6, UBUS_STATUS_TIMEOUT: 7, UBUS_STATUS_NOT_SUPPORTED: 8,
	UBUS_STATUS_UNKNOWN_ERROR: 9, UBUS_STATUS_CONNECTION_FAILED: 10,
})
	global[k] = v;

global.time = () => global.FAKE.wall;

const CACHE = '/var/run/orbo/wifi-scan.json';

function radio(band, channel, htmode, ifname, up) {
	return {
		up: up ?? true, pending: false, autostart: true, disabled: false,
		config: { band, channel: `${channel}`, htmode, country: 'FR' },
		interfaces: ifname ? [{ section: `default_${ifname}`, ifname, config: { mode: 'ap', ssid: 'Orbo-Home' } }] : [],
	};
}

/** Fake netifd + rpcd iwinfo. `info` is what `iwinfo info` answers per ifname. */
function fake(wireless) {
	const F = {
		wall: 1795350000,
		files: {},
		perms: {},
		log: [],
		queue: [],
		wireless: wireless ?? {},
		info: {},
		scans: {
			'phy0-ap0': FX.scan('2g'),
			'phy1-ap0': FX.scan('5g'),
		},
		freq: {
			'phy0-ap0': FX.freqlist('2g'),
			'phy1-ap0': FX.freqlist('5g'),
		},
		fail: {},
	};

	for (let name, r in F.wireless) {
		const i = r.interfaces[0];

		if (i)
			F.info[i.ifname] = { channel: +r.config.channel, htmode: r.config.htmode, country: 'FR',
				frequency: r.config.band == '2g' ? 2437 : 5220 };
	}

	F.call = (object, method, args) => {
		push(F.log, `${object}.${method}`);

		if (object == 'network.wireless' && method == 'status')
			return F.wireless;

		die(`fake ubus: synchronous call to ${object}.${method} (would deadlock inside rpcd if it is rpcd's own object)`);
	};

	F.defer = (object, method, args, cb) => {
		push(F.log, `${object}.${method}${args?.device ? ' ' + args.device : ''}`);

		if (object != 'iwinfo')
			die(`fake ubus: unexpected defer ${object}.${method}`);

		push(F.queue, () => {
			if (F.fail[method])
				return cb(UBUS_STATUS_NOT_FOUND, null);

			switch (method) {
			case 'info':
				return F.info[args.device] ? cb(0, F.info[args.device]) : cb(UBUS_STATUS_NOT_FOUND, null);
			case 'scan':
				return cb(0, { results: F.scans[args.device] ?? [] });
			case 'freqlist':
				return cb(0, { results: F.freq[args.device] ?? [] });
			case 'txpowerlist':
				return cb(0, { results: F.power ?? [] });
			}

			cb(UBUS_STATUS_METHOD_NOT_FOUND, null);
		});

		return 'deferred';
	};

	F.flush = () => {
		while (length(F.queue))
			shift(F.queue)();
	};

	return F;
}

const HOME = {
	radio0: radio('2g', 6, 'HE20', 'phy0-ap0'),
	radio1: radio('5g', 44, 'HE80', 'phy1-ap0'),
};

global.FAKE = fake();

const plugin = loadfile(sourcepath(0, true) + '/../../ucode/orbo-wifi.uc')();
const api = plugin['orbo.wifi'];

/** Starts a call like rpcd would, without running the event loop; returns its reply list. */
function start(method, args) {
	const replies = [];
	const req = {
		args: { ...(args ?? {}) },
		reply: (data, code) => {
			if (length(replies))
				die('Reply has already been sent');

			push(replies, { code: code ?? 0, data });
		},
		defer: () => 'deferred',
	};
	const ret = api[method].call(req);

	if (type(ret) == 'object')
		push(replies, { code: 0, data: ret });

	return replies;
}

function call(method, args) {
	const replies = start(method, args);

	global.FAKE.flush();

	if (length(replies) != 1)
		die(`${method}: expected exactly one reply, got ${length(replies)}`);

	return replies[0];
}

function reset(wireless) {
	global.FAKE = fake(wireless);
}

function scans() {
	return filter(global.FAKE.log, (l) => index(l, 'iwinfo.scan') == 0);
}

function one(r) {
	return r.data.radios[0];
}

test('signature: methods and argument types', () => {
	eq(sort(keys(api)), ['advise', 'quality', 'scan', 'survey']);
	eq(api.scan.args, { radio: '', force: false });
	eq(api.advise.args, { radio: '', force: false });
});

test('no radio (QEMU): empty lists, iwinfo never called', () => {
	reset();
	eq(call('scan'), { code: 0, data: { radios: [] } });
	eq(call('advise'), { code: 0, data: { radios: [] } });
	eq(global.FAKE.log, ['network.wireless.status', 'network.wireless.status']);
	eq(global.FAKE.files[CACHE], null, 'nothing cached');
});

test('arguments: bad radio name, unknown radio', () => {
	reset(HOME);

	let r = call('scan', { radio: 'radio0; reboot' });

	eq(r.code, 2);
	eq(r.data.error.kind, 'invalid');
	eq(r.data.error.fields, { radio: 'bad-name' });

	r = call('advise', { radio: 'radio9' });
	eq(r.code, 4);
	eq(r.data.error, { kind: 'not-found', message: 'radio radio9 not found', fields: { radio: 'not-found' } });
	eq(length(scans()), 0);
});

test('scan: one radio, results normalized and cached 0600', () => {
	reset(HOME);

	const r = call('scan', { radio: 'radio0' });
	const v = one(r);

	eq(r.code, 0);
	eq(length(r.data.radios), 1);
	eq([v.radio, v.band, v.channel, v.width, v.country, v.cached, v.stale, v.age, v.scanned_at],
		['radio0', '2g', 6, 20, 'FR', false, false, 0, 1795350000]);
	eq(v.skipped, null);
	eq(length(v.results), 14);
	eq(v.results[0].signal, -60, 'strongest first');
	eq(v.results[0].width, 20);
	eq(scans(), ['iwinfo.scan phy0-ap0']);
	eq(global.FAKE.perms[CACHE + '.tmp'], 0600);
	eq(length(json(global.FAKE.files[CACHE]).radio0.results), 14);
});

test('cache: answered for 5 minutes without scanning again', () => {
	reset(HOME);
	call('scan', { radio: 'radio0' });

	global.FAKE.wall += 120;

	let v = one(call('scan', { radio: 'radio0' }));

	eq([v.cached, v.age, v.stale, length(v.results)], [true, 120, false, 14]);
	eq(length(scans()), 1);

	global.FAKE.wall += 180;
	v = one(call('scan', { radio: 'radio0' }));
	eq([v.cached, v.age], [false, 0], 'rescanned at 300 s');
	eq(length(scans()), 2);
});

test('force: ignored within 30 s, rescans after', () => {
	reset(HOME);
	call('scan', { radio: 'radio0' });

	global.FAKE.wall += 10;
	eq(one(call('scan', { radio: 'radio0', force: true })).cached, true);
	eq(length(scans()), 1);

	global.FAKE.wall += 25;
	eq(one(call('scan', { radio: 'radio0', force: true })).cached, false);
	eq(length(scans()), 2);
});

test('all radios: each scanned in turn, one cache file', () => {
	reset(HOME);

	const r = call('scan');

	eq(map(r.data.radios, (v) => [v.radio, v.band, v.channel, length(v.results)]), [['radio0', '2g', 6, 14], ['radio1', '5g', 44, 46]]);
	eq(scans(), ['iwinfo.scan phy0-ap0', 'iwinfo.scan phy1-ap0']);
	eq(sort(keys(json(global.FAKE.files[CACHE]))), ['radio0', 'radio1']);
});

test('DFS: a 5 GHz radio on a radar channel is never scanned', () => {
	for (let c in [[100, 'HE80'], [52, 'HE20'], [36, 'HE160'], [140, 'VHT20']]) {
		reset({ radio1: radio('5g', c[0], c[1], 'phy1-ap0') });

		const v = one(call('scan', { force: true }));

		eq([v.skipped, v.cached, v.results, v.scanned_at], ['dfs', false, [], null], `${c[0]} ${c[1]}`);
		eq(length(scans()), 0, `${c[0]} ${c[1]}: no scan sent`);
	}
});

test('DFS: answers from an older cache, marked stale, and still advises', () => {
	reset(HOME);
	call('scan', { radio: 'radio1' });

	// The radio moved to channel 100 (DFS) since; 10 minutes later.
	global.FAKE.info['phy1-ap0'] = { channel: 100, htmode: 'HE80', country: 'FR' };
	global.FAKE.wall += 600;

	const v = one(call('scan', { radio: 'radio1' }));

	eq([v.skipped, v.cached, v.stale, v.age, length(v.results)], ['dfs', true, true, 600, 46]);
	eq(length(scans()), 1, 'only the first scan, on 44');

	const a = one(call('advise', { radio: 'radio1' }));

	eq([a.skipped, a.channel, a.networks, length(a.channels)], ['dfs', 100, 46, 19]);
	ok(a.action == 'keep' || a.action == 'switch');
	eq(length(scans()), 1);
});

test('radio down, no interface, no iwinfo: skipped with a reason, no scan', () => {
	reset({
		radio0: radio('2g', 6, 'HE20', 'phy0-ap0', false),
		radio1: radio('5g', 44, 'HE80', null),
		radio2: radio('6g', 37, 'HE160', 'phy2-ap0'),
	});
	delete global.FAKE.info['phy2-ap0'];

	const r = call('scan');

	eq(map(r.data.radios, (v) => [v.radio, v.skipped, v.results]),
		[['radio0', 'down', []], ['radio1', 'no-interface', []], ['radio2', 'no-info', []]]);
	eq(length(scans()), 0);
	eq(global.FAKE.log, ['network.wireless.status', 'iwinfo.info phy2-ap0']);
});

test('a failed scan keeps the previous results', () => {
	reset(HOME);
	call('scan', { radio: 'radio0' });

	global.FAKE.wall += 400;
	global.FAKE.fail.scan = true;

	const v = one(call('scan', { radio: 'radio0' }));

	eq([v.skipped, v.cached, v.stale, length(v.results)], ['scan-failed', true, true, 14]);
});

test('two requests at once share one scan', () => {
	reset(HOME);

	const a = start('scan', { radio: 'radio0' });

	// Let the first request reach its scan, then start the second before the scan answers.
	shift(global.FAKE.queue)();

	const b = start('scan', { radio: 'radio0' });

	// Queue is now [scan (a), info (b)]: answer b's info first, so b finds a's scan in flight.
	const q = global.FAKE.queue;

	global.FAKE.queue = [q[1], q[0]];
	global.FAKE.flush();
	eq([length(a), length(b)], [1, 1]);
	eq(length(scans()), 1);
	eq(a[0].data, b[0].data);
});

test('advise: design board, keep 44 on 5 GHz, switch 2.4 GHz to channel 1', () => {
	reset(HOME);

	const r = call('advise');
	const g2 = r.data.radios[0], g5 = r.data.radios[1];

	eq([g2.radio, g2.action, g2.reason, g2.recommended, g2.networks], ['radio0', 'switch', 'less-crowded', 1, 14]);
	eq(map(filter(g2.channels, (c) => c.channel == 1 || c.channel == 6), (c) => c.networks), [3, 7]);
	eq([g5.radio, g5.action, g5.reason, g5.recommended, g5.networks, g5.width], ['radio1', 'keep', 'least-crowded', 44, 46, 80]);
	eq(g5.results, null, 'advise does not repeat the scan results');
	eq(filter(g5.channels, (c) => c.channel == 44)[0].networks, 1);

	// Answered from the cache on the next call.
	call('advise');
	eq(length(scans()), 2);
});

test('advise: without a freqlist, the default channel set is used', () => {
	reset(HOME);
	global.FAKE.fail.freqlist = true;

	const g5 = one(call('advise', { radio: 'radio1' }));

	eq(g5.recommended, 44);
	eq(length(filter(g5.channels, (c) => c.channel == 149)), 0, 'FR defaults stop at 140');
	eq(length(g5.channels), 19);
});

test('advise: a skipped radio without results has no recommendation', () => {
	reset({ radio1: radio('5g', 100, 'HE80', 'phy1-ap0') });

	const a = one(call('advise'));

	eq([a.skipped, a.channels, a.recommended, a.networks], ['dfs', [], null, 0]);
});

test('survey (#356): what the channel plan needs; looks around only when asked', () => {
	reset(HOME);
	push(global.FAKE.wireless.radio1.interfaces, { section: 'orbo_mesh', ifname: 'phy1-mesh0', config: { mode: 'mesh' } });
	global.FAKE.info['phy1-ap0'] = { ...global.FAKE.info['phy1-ap0'], bssid: '02:00:00:00:00:01', txpower: 20, htmodes: ['HE20', 'HE40', 'HE80'] };
	global.FAKE.info['phy1-mesh0'] = { bssid: '02:00:00:00:00:02' };
	global.FAKE.power = [{ dbm: 10 }, { dbm: 20 }];

	let r = call('survey').data.radios;

	eq(length(scans()), 0);
	eq(map(r, (x) => [x.radio, x.channel, x.age, x.nets]), [['radio0', 6, null, []], ['radio1', 44, null, []]]);
	eq([r[1].pinned, r[1].own, r[1].widths, r[1].powers], ['mesh', ['02:00:00:00:00:01', '02:00:00:00:00:02'], [20, 40, 80], [10, 20]]);
	eq(map(r[1].chans, (c) => c[0]), [36, 40, 44, 48], 'the restricted ones are left out');

	r = call('survey', { scan: true }).data.radios;
	eq(length(scans()), 2);
	eq(map(r, (x) => [x.age, length(x.nets)]), [[0, 14], [0, 40]]);
	pop(HOME.radio1.interfaces);
});

test('survey: never a scan on a radar channel, nor anything of a radio that is off', () => {
	reset({ radio0: radio('2g', 6, 'HE20', 'phy0-ap0', false), radio1: radio('5g', 100, 'HE80', 'phy1-ap0') });

	const r = call('survey', { scan: true }).data.radios;

	eq([length(scans()), map(r, (x) => [x.radio, x.age])], [0, [['radio1', null]]]);
});

done();
