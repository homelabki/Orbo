// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Wi-Fi quality per device (#355): the ring, moves, verdicts (router/lib/orbo/wifiquality.uc), the sampler
// (router/libexec/orbo-wifiquality) and `orbo.wifi quality` against a fake netifd and iwinfo.

'use strict';

import { test, eq, ok, done } from 't';
import { make } from 'fakerpcd';
import * as Q from 'orbo.wifiquality';

for (let k, v in {
	UBUS_STATUS_OK: 0, UBUS_STATUS_INVALID_ARGUMENT: 2, UBUS_STATUS_NOT_FOUND: 4, UBUS_STATUS_NO_DATA: 5,
	UBUS_STATUS_PERMISSION_DENIED: 6, UBUS_STATUS_TIMEOUT: 7, UBUS_STATUS_UNKNOWN_ERROR: 9, UBUS_STATUS_CONNECTION_FAILED: 10,
})
	global[k] = v;

const T0 = 1795350000;	// a multiple of 300
const A = '3C:22:FB:90:11:AE', B = '3C:22:FB:90:11:AF';
const st = (mac, band, signal, extra) => ({ mac, band, ssid: 'Orbo-Home', signal, rx: 400, tx: 600, ...(extra ?? {}) });
const empty = () => Q.ring_check(null);

/** One sample a minute with `signals`, from T0. */
function run(signals, band) {
	const r = empty();

	for (let i = 0; i < length(signals); i++)
		Q.add(r, [st(A, type(band) == 'function' ? band(i) : (band ?? '5g'), signals[i])], T0 + 60 * i);

	return r;
}

const fill = (n, v) => map(split(sprintf('%' + n + 's', ''), ''), () => v);

test('five minutes make one averaged point', () => {
	const r = run([-50, -52, -54, -56, -58, -70]);

	eq(r.devices[A].p, [[T0, 0, -54, 400, 600, 5], [T0 + 300, 0, -70, 400, 600, 1]]);
	eq(Q.answer(r, A, T0 + 300).signal, -70);
});

test('a signal the driver does not know is skipped', () => {
	const r = empty();

	Q.add(r, [st(A, '5g', 0), st(B, '5g', null)], T0);
	eq(r.devices, {});
});

test('moves: a change of link between two minutes; leaving and coming back is none', () => {
	const r = run(fill(4, -60), (i) => i < 2 ? '5g' : '2g');

	eq(r.devices[A].m, [[T0 + 120, 0, 1]]);
	eq(Q.answer(r, A, T0 + 200).history, [{ t: T0 + 120, from: { band: '5g', ssid: 'Orbo-Home' }, to: { band: '2g', ssid: 'Orbo-Home' } }]);

	Q.add(r, [st(A, '5g', -60)], T0 + 3600);
	eq(length(r.devices[A].m), 1);
});

test('kept a day, with bounds; unused links go and the indexes follow', () => {
	let r = run(fill(4, -60), (i) => i < 2 ? '5g' : '2g');

	Q.add(r, [st(A, '2g', -61)], T0 + 80000);
	Q.add(r, [st(A, '2g', -61)], T0 + 86400 + 300);
	eq(r.links, [{ band: '2g', ssid: 'Orbo-Home' }]);
	eq([r.devices[A].l, length(r.devices[A].p), r.devices[A].m], [0, 2, []]);

	// The clock moved back: what is now in the future goes.
	Q.add(r, [st(A, '2g', -61)], T0 - 900);
	eq(length(r.devices[A].p), 1);

	r = empty();

	for (let i = 0; i < Q.MAX_DEVICES + 5; i++)
		Q.add(r, [st(sprintf('02:00:00:00:%02X:%02X', i >> 8, i & 255), '5g', -50)], T0 + i);

	eq(length(r.devices), Q.MAX_DEVICES);
	ok(!r.devices['02:00:00:00:00:00'], 'the oldest went');
	ok(r.devices[sprintf('02:00:00:00:%02X:%02X', 0, Q.MAX_DEVICES + 4)], 'the newest stayed');

	r = run(fill(200, -60), (i) => i % 2 ? '5g' : '2g');
	eq(length(r.devices[A].m), Q.MAX_MOVES);
});

test('verdicts', () => {
	const v = (r, n) => Q.answer(r, A, T0 + 60 * n).verdict;

	eq(v(run(fill(5, -80)), 5), null, 'too early');
	eq(v(run(fill(30, -50)), 30), 'good');
	eq(v(run(fill(30, -65)), 30), 'fair');
	eq(v(run(fill(30, -78)), 30), 'weak');
	eq(v(run([...fill(40, -50), ...fill(15, -78)]), 55), 'spotty');

	const restless = run(fill(30, -50), (i) => i % 4 < 2 ? '5g' : '2g');

	eq(v(restless, 30), 'restless');
	eq(Q.answer(restless, A, T0 + 60 * 30 + 4000).verdict, 'good', 'calm since an hour');
});

test('list: the worst first; a ring of another shape is dropped', () => {
	const r = run(fill(30, -50));

	for (let i = 0; i < 30; i++)
		Q.add(r, [st(B, '2g', -80)], T0 + 1800 + 60 * i);

	eq(map(Q.answer(r, null, T0 + 3600), (d) => [d.mac, d.verdict]), [[B, 'weak'], [A, 'good']]);
	eq(Q.answer(r, '00:00:00:00:00:00', T0), null);
	eq(Q.ring_check({ v: 2, links: [], devices: {} }), empty());
});

test('access points: the latest frame wins, old reports do not count, a move says where', () => {
	const own = [{ ...st(A, '5g', -75), idle: 40000 }];
	const rep = (at, idle) => [{ name: 'Attic', at, devices: [{ ...st(A, '5g', -50), idle }, { ...st(B, '2g', -60), idle: 0 }] }];

	let l = Q.with_access_points(own, rep(T0 - 20, 1000), T0);

	eq(map(l, (s) => [s.mac, s.signal, s.ap]), [[A, -50, 'Attic'], [B, -60, 'Attic']]);
	l = Q.with_access_points(own, rep(T0 - 50, 0), T0);
	eq(l[0].ap, null, 'the report has aged: heard here since');
	eq(Q.with_access_points(own, rep(T0 - 400, 0), T0), own);
	eq(Q.with_access_points(own, [null, {}], T0), own);

	const r = empty();

	Q.add(r, [st(A, '5g', -60)], T0);
	Q.add(r, [st(A, '5g', -50, { ap: 'Attic' })], T0 + 60);
	eq(Q.answer(r, A, T0 + 60).history, [{ t: T0 + 60, from: { band: '5g', ssid: 'Orbo-Home' }, to: { band: '5g', ssid: 'Orbo-Home', ap: 'Attic' } }]);
});

test('far: holds on to an access point while another one served it better', () => {
	const at = (first, second, ap) => {
		const r = empty();

		for (let i = 0; i < 60; i++)
			Q.add(r, [st(A, '5g', first)], T0 + 60 * i);

		for (let i = 60; i < 80; i++)
			Q.add(r, [st(A, '5g', second, ap)], T0 + 60 * i);

		return Q.answer(r, A, T0 + 4800).verdict;
	};

	eq(at(-50, -78, { ap: 'Attic' }), 'far');
	eq(at(-50, -78), 'spotty', 'the same access point: just a weak spot');
	eq(at(-50, -65, { ap: 'Attic' }), 'good', 'not weak');
	eq(at(-69, -75, { ap: 'Attic' }), 'spotty', 'the other one was hardly better');
});

/* ── the sampler and the plugin ──────────────────────────────────────── */

const here = sourcepath(0, true);
const RING = '/tmp/orbo/wifiquality/ring.json';

global.ORBO_WIFIQUALITY_TEST = true;
global.time = () => global.FAKE.wall;

const iface = (ifname, mode) => ({ section: ifname, ifname, config: { mode: mode ?? 'ap', ssid: 'Orbo-Home', network: ['lan'] } });

function router() {
	const F = make();

	F.wall = T0;
	F.dirs = {};
	F.wireless = {
		radio0: { config: { band: '2g' }, interfaces: [iface('phy0-ap0')] },
		radio1: { config: { band: '5g' }, interfaces: [iface('phy1-ap0'), iface('phy1-sta0', 'sta')] },
	};
	F.assoc = {
		'phy0-ap0': [{ mac: A, signal: -70, inactive: 9000, rx: { rate: 72000 }, tx: { rate: 144000 } }],
		'phy1-ap0': [{ mac: lc(A), signal: -55, inactive: 20, rx: { rate: 866700 }, tx: { rate: 1200900 } }],
	};
	F.objects = { 'iwinfo.assoclist': (args) => F.assoc[args.device] ? { results: F.assoc[args.device] } : die(`assoclist of ${args.device}`) };
	global.FAKE = F;

	return F;
}

router();

const job = loadfile(here + '/../../libexec/orbo-wifiquality')();
const api = loadfile(here + '/../../ucode/orbo-wifi.uc')()['orbo.wifi'];

function quality(args) {
	const out = [];
	const ret = api.quality.call({ args: args ?? {}, reply: (data, code) => push(out, [code ?? 0, data]), defer: () => 'deferred' });

	return type(ret) == 'object' ? [0, ret] : out[0];
}

test('sampler: every access point, a device once on the link it uses; the plugin reads it', () => {
	const F = router();

	job.sample();
	eq(keys(json(F.files[RING]).devices), [A]);
	eq(F.perms[`${RING}.tmp`], 0600);
	ok(!F.dirs['/tmp/orbo/wifiquality/lock'], 'unlocked');

	const r = quality({ mac: lc(A) });

	eq(r[1].device.points, [{ t: T0, band: '5g', signal: -55, rx: 866, tx: 1200 }]);
	eq([r[1].step, r[1].now], [300, T0]);
	eq(quality()[1].devices[0].link, { band: '5g', ssid: 'Orbo-Home' });
	eq(quality({ mac: B })[1].device, null, 'unknown: no history');
	eq(quality({ mac: 'nope' })[1].error.fields, { mac: 'bad-value' });
});

test('sampler: reports of the access points are merged in', () => {
	const F = router();

	F.wireless = {};
	F.listings = { '/tmp/orbo/wifiquality': ['ap-0123456789abcdef.json', 'ring.json', 'ap-x.json'] };
	F.files['/tmp/orbo/wifiquality/ap-0123456789abcdef.json'] = sprintf('%J', { name: 'Attic', at: T0 - 30, devices: [{ ...st(B, '5g', -58), idle: 10 }] });
	job.sample();
	eq(quality({ mac: B })[1].device.link, { band: '5g', ssid: 'Orbo-Home', ap: 'Attic' });
});

test('sampler: no Wi-Fi, no file; a busy lock skips the minute; netifd silent keeps the file', () => {
	let F = router();

	F.wireless = {};
	job.sample();
	eq(F.files[RING], null);
	eq(quality()[1].devices, []);

	F = router();
	F.dirs['/tmp/orbo/wifiquality/lock'] = T0;
	job.sample();
	eq(F.files[RING], null);

	F = router();
	job.sample();
	F.wireless = null;
	F.wall += 60;
	job.sample();
	eq(keys(json(F.files[RING]).devices), [A]);
});

done();
