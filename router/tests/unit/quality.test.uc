// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Unit tests of connection quality (router/lib/orbo/quality.uc, #254): settings and targets, which
// uplinks are measured (one Internet unless dual WAN, #217), ping commands and output, the minute
// sample, the 24-hour ring and the `orbo.wan quality` view.

'use strict';

import { test, eq, ok, done } from 't';
import * as Q from 'orbo.quality';

const T0 = 1795350000 - 1795350000 % 60;

/* ── settings ────────────────────────────────────────────────────────── */

test('settings: defaults without a section', () => {
	eq(Q.settings(null), { enabled: true, count: 5, gateway: true, targets: [] });
});

test('settings: values, clamps and invalid targets dropped', () => {
	eq(Q.settings({ enabled: '0', count: '50', gateway: '0', target: ['8.8.8.8', '8.8.8.8', 'x; reboot', '1.1.1.1', '9.9.9.9', '4.4.4.4'] }),
		{ enabled: false, count: 10, gateway: false, targets: ['8.8.8.8', '1.1.1.1', '9.9.9.9'] });
	eq(Q.settings({ count: 'abc', target: '10.0.2.2' }).count, 5);
	eq(Q.settings({ count: '0' }).count, 5);
	eq(Q.settings({ target: '10.0.2.2' }).targets, ['10.0.2.2']);
	eq(Q.settings({ target: '256.1.1.1' }).targets, []);
});

test('targets: configured, else mwan3 health checks, else the defaults', () => {
	const mwan3 = { wan: { '.type': 'interface', track_ip: ['8.8.4.4', 'bad'] }, wwan: { '.type': 'interface' } };

	eq(Q.targets_of(Q.settings({ target: ['10.0.2.2'] }), 'wan', mwan3), ['10.0.2.2']);
	eq(Q.targets_of(Q.settings(null), 'wan', mwan3), ['8.8.4.4']);
	eq(Q.targets_of(Q.settings(null), 'wwan', mwan3), Q.DEFAULT_TARGETS);
	eq(Q.targets_of(Q.settings(null), 'wan2', null), ['1.1.1.1', '9.9.9.9']);
});

/* ── plan (#217) ─────────────────────────────────────────────────────── */

const WIRED = { interface: 'wan', up: true, ipv4: { address: '84.12.53.201', mask: 24, gateway: '84.12.53.1' } };
const WIFI = { interface: 'wwan', up: true, ipv4: { address: '192.168.43.20', mask: 24, gateway: '192.168.43.1' } };
const DEVS = { wan: 'wan', wan2: 'lan1', wwan: 'phy0-sta0' };

test('plan: one uplink, measured with its gateway', () => {
	eq(Q.plan({ uplinks: [WIRED] }, DEVS, Q.settings(null), null), [
		{ id: 'wan', state: 'up', targets: ['1.1.1.1', '9.9.9.9'], wrap: false, dev: 'wan', gateway: '84.12.53.1' },
	]);
});

test('plan: outside dual WAN only the uplink in use, wired or Wi-Fi', () => {
	const ov = { uplinks: [{ ...WIRED, up: false, ipv4: null }, WIFI] };
	const p = Q.plan(ov, DEVS, Q.settings({ gateway: '0' }), null);

	eq(length(p), 1);
	eq([p[0].id, p[0].dev, p[0].state, p[0].wrap, p[0].gateway], ['wwan', 'phy0-sta0', 'up', false, null]);
});

test('plan: nothing online, the chosen uplink is recorded down without a device', () => {
	const p = Q.plan({ uplinks: [{ ...WIRED, up: false }] }, {}, Q.settings(null), null);

	eq([p[0].id, p[0].state, p[0].dev], ['wan', 'down', null]);
	eq(Q.ping_cmd(p[0], '1.1.1.1', 5), null);
});

test('plan: dual WAN measures every member, the backup through mwan3 use', () => {
	const ov = {
		policy: 'failover',
		uplinks: [
			{ ...WIRED, mwan3: 'online' },
			{ interface: 'wan2', up: true, mwan3: 'standby', ipv4: { address: '10.1.0.2', mask: 24, gateway: '10.1.0.1' } },
		],
	};
	const p = Q.plan(ov, DEVS, Q.settings(null), null);

	eq(map(p, (j) => [j.id, j.state, j.wrap, j.dev]), [['wan', 'up', true, 'wan'], ['wan2', 'standby', true, 'lan1']]);
	eq(Q.ping_cmd(p[1], '1.1.1.1', 5), '/usr/sbin/mwan3 use wan2 ping -c 5 -W 2 -w 8 -I lan1 1.1.1.1');
});

test('plan: mwan3 offline with the link up is pinged and recorded down', () => {
	const ov = { policy: 'failover', uplinks: [{ ...WIRED, mwan3: 'offline' }, { ...WIFI, mwan3: 'online' }] };
	const p = Q.plan(ov, DEVS, Q.settings(null), null);

	eq(map(p, (j) => [j.id, j.state, j.dev]), [['wan', 'down', 'wan'], ['wwan', 'up', 'phy0-sta0']]);
});

test('plan: the gateway is not pinged twice when it is a target, unsafe devices are not pinged', () => {
	const p = Q.plan({ uplinks: [WIRED] }, { wan: 'wan;reboot' }, Q.settings({ target: '84.12.53.1' }), null);

	eq([p[0].gateway, p[0].dev], [null, null]);
});

test('ping_cmd: plain on the uplink in use, refuses bad targets', () => {
	const job = { id: 'wan', dev: 'pppoe-wan', wrap: false, targets: [] };

	eq(Q.ping_cmd(job, '9.9.9.9', 3), 'ping -c 3 -W 2 -w 6 -I pppoe-wan 9.9.9.9');
	eq(Q.ping_cmd(job, '9.9.9.9; reboot', 3), null);
});

/* ── ping output and the minute sample ───────────────────────────────── */

const BUSYBOX = `PING 1.1.1.1 (1.1.1.1): 56 data bytes
64 bytes from 1.1.1.1: seq=0 ttl=57 time=12.100 ms
64 bytes from 1.1.1.1: seq=1 ttl=57 time=14.100 ms
64 bytes from 1.1.1.1: seq=3 ttl=57 time=13.100 ms

--- 1.1.1.1 ping statistics ---
4 packets transmitted, 3 packets received, 25% packet loss
round-trip min/avg/max = 12.100/13.100/14.100 ms
`;

test('parse_ping: replies and probes sent', () => {
	eq(Q.parse_ping(BUSYBOX, 4), { sent: 4, rtt: [12.1, 14.1, 13.1] });
	eq(Q.parse_ping('ping: sendto: Network unreachable\n', 5), { sent: 5, rtt: [] });
	eq(Q.parse_ping(null, 3), { sent: 3, rtt: [] });
});

test('sample: median latency, jitter between replies, loss; gateway apart', () => {
	const a = Q.parse_ping(BUSYBOX, 4);
	const b = { sent: 4, rtt: [20, 22, 20, 22] };
	const gw = { sent: 4, rtt: [1, 1.4, 1.2, 1] };
	const s = Q.sample({ id: 'wan', state: 'up' }, [a, b], gw, T0 + 17);

	eq(s.t, T0);
	eq(s.state, 'up');
	eq(s.ms, 20);		// median of 12.1 13.1 14.1 20 20 22 22
	eq(s.jitter, 1.8);	// (2 + 1 + 2 + 2 + 2) / 5
	eq(s.loss, 12.5);	// 1 of 8
	eq([s.gw, s.gw_loss], [1.1, 0]);
});

test('sample: every probe lost gives loss 100 and no latency; down has the state only', () => {
	eq(Q.sample({ state: 'up' }, [{ sent: 5, rtt: [] }], null, T0), { t: T0, state: 'up', loss: 100 });
	eq(Q.sample({ state: 'down' }, [], null, T0), { t: T0, state: 'down' });
	eq(Q.sample({ state: 'weird' }, [], null, T0).state, 'down');
});

/* ── ring ────────────────────────────────────────────────────────────── */

test('ring_check: drops what does not look like ours', () => {
	eq(Q.ring_check(null), { v: 1, uplinks: {} });
	eq(Q.ring_check({ v: 2, uplinks: {} }), { v: 1, uplinks: {} });

	const r = Q.ring_check({ v: 1, uplinks: {
		wan: { targets: ['1.1.1.1', 'x'], gateway: '84.12.53.1', samples: [{ t: T0, state: 'up', ms: 9 }, { t: 'x' }, { t: T0, state: 'up', ms: '9' }] },
		lan: { targets: [], samples: [] },
	} });

	eq(r, { v: 1, uplinks: { wan: { targets: ['1.1.1.1'], samples: [{ t: T0, state: 'up', ms: 9 }], gateway: '84.12.53.1' } } });
});

test('ring_add: one sample a minute, 24 hours kept, a second run replaces the minute', () => {
	const job = { id: 'wan', state: 'up', targets: ['1.1.1.1'], gateway: '84.12.53.1' };
	let r = Q.ring_check(null);

	for (let i = 0; i < 1500; i++) {
		const now = T0 + i * 60;

		r = Q.ring_add(r, job, Q.sample(job, [{ sent: 1, rtt: [10 + i % 3] }], null, now), now);
	}

	const s = r.uplinks.wan.samples;
	const now = T0 + 1499 * 60;

	eq(length(s), 1440);
	ok(s[0].t > now - Q.KEEP, 'nothing older than 24 h');
	eq(r.uplinks.wan.gateway, '84.12.53.1');

	r = Q.ring_add(r, { ...job, gateway: null }, Q.sample(job, [{ sent: 1, rtt: [] }], null, now + 30), now + 30);
	eq(length(r.uplinks.wan.samples), 1440);
	eq(r.uplinks.wan.samples[-1].loss, 100);
	eq(r.uplinks.wan.gateway, null);
});

test('ring_prune: an uplink with no recent sample goes, the clock moving back drops the future', () => {
	const r = Q.ring_check({ v: 1, uplinks: {
		wan: { targets: [], samples: [{ t: T0 - Q.KEEP - 60, state: 'up' }] },
		wwan: { targets: [], samples: [{ t: T0, state: 'up' }, { t: T0 + 600, state: 'up' }] },
	} });

	Q.ring_prune(r, T0 + 30);
	eq(keys(r.uplinks), ['wwan']);
	eq(length(r.uplinks.wwan.samples), 1);
});

/* ── view ────────────────────────────────────────────────────────────── */

test('view: settings, uplinks in a fixed order, newest sample time', () => {
	const ring = { v: 1, uplinks: {
		wwan: { targets: ['1.1.1.1'], samples: [{ t: T0 - 60, state: 'standby', ms: 30 }] },
		wan: { targets: ['1.1.1.1'], gateway: '84.12.53.1', samples: [{ t: T0, state: 'up', ms: 9, loss: 0 }] },
	} };
	const v = Q.view(Q.settings(null), ring, T0 + 10);

	eq(v.enabled, true);
	eq([v.interval, v.count, v.updated], [60, 5, T0]);
	eq(map(v.uplinks, (u) => u.interface), ['wan', 'wwan']);
	eq(v.uplinks[0], { interface: 'wan', targets: ['1.1.1.1'], samples: [{ t: T0, state: 'up', ms: 9, loss: 0 }], gateway: '84.12.53.1' });
});

test('view: nothing measured yet, or off', () => {
	eq(Q.view(Q.settings(null), null, T0), { enabled: true, interval: 60, count: 5, uplinks: [] });
	eq(Q.view(Q.settings({ enabled: '0' }), null, T0).enabled, false);
});

/* ── live view (#308) ────────────────────────────────────────────────── */

test('devices: layer-3 device of each uplink that is up', () => {
	eq(Q.devices({ interface: [
		{ interface: 'wan', up: true, l3_device: 'pppoe-wan', device: 'wan' },
		{ interface: 'wan2', up: false, device: 'lan1' },
		{ interface: 'wwan', up: true, device: 'phy0-sta0' },
	] }), { wan: 'pppoe-wan', wwan: 'phy0-sta0' });
	eq(Q.devices(null), {});
});

test('ping_cmd live: one ping, 1 s for the reply, 2 s at most', () => {
	eq(Q.ping_cmd({ id: 'wan', dev: 'wan', wrap: false }, '1.1.1.1', 5, true), 'ping -c 1 -W 1 -w 2 -I wan 1.1.1.1');
	eq(Q.ping_cmd({ id: 'wan2', dev: 'lan1', wrap: true }, '1.1.1.1', 5, true), '/usr/sbin/mwan3 use wan2 ping -c 1 -W 1 -w 2 -I lan1 1.1.1.1');
});

test('live_script: every ping at once, tagged, into a file renamed when whole', () => {
	const jobs = [
		{ id: 'wan', state: 'up', dev: 'wan', wrap: false, targets: ['1.1.1.1', '9.9.9.9; reboot'] },
		{ id: 'wwan', state: 'down', targets: ['1.1.1.1'] },
		{ id: 'evil', state: 'up', dev: 'wan', targets: ['1.1.1.1'] },
	];

	eq(Q.live_script(jobs, T0, '/tmp/orbo/quality/live'),
		"{ echo 't " + T0 + "'\n" +
		"echo 'wan up 1.1.1.1 start'\nping -c 1 -W 1 -w 2 -I wan 1.1.1.1 2>&1 </dev/null | sed 's/^/wan up 1.1.1.1 /' &\n" +
		"echo 'wwan down - start'\n" +
		"wait; } >/tmp/orbo/quality/live.tmp 2>/dev/null; mv -f /tmp/orbo/quality/live.tmp /tmp/orbo/quality/live");
	eq(Q.live_script(jobs, T0, '/tmp/x; reboot'), null);
	eq(Q.live_script(jobs, 'now', '/tmp/x'), null);
});

const LIVE = `t ${T0}
wan up 1.1.1.1 start
wan up 9.9.9.9 start
wan2 standby 1.1.1.1 start
wwan down - start
wan up 1.1.1.1 PING 1.1.1.1 (1.1.1.1): 56 data bytes
wan up 9.9.9.9 PING 9.9.9.9 (9.9.9.9): 56 data bytes
wan up 1.1.1.1 64 bytes from 1.1.1.1: seq=0 ttl=57 time=12.400 ms
wan up 1.1.1.1 
wan up 1.1.1.1 --- 1.1.1.1 ping statistics ---
wan up 1.1.1.1 1 packets transmitted, 1 packets received, 0% packet loss
wan up 9.9.9.9 64 bytes from 9.9.9.9: seq=0 ttl=57 time=15.000 ms
wan up 9.9.9.9 1 packets transmitted, 1 packets received, 0% packet loss
wan2 standby 1.1.1.1 1 packets transmitted, 0 packets received, 100% packet loss
`;

test('live_parse: median of the replies and loss per uplink, in uplink order', () => {
	eq(Q.live_parse(LIVE, T0 + 2), { t: T0, uplinks: [
		{ interface: 'wan', state: 'up', targets: ['1.1.1.1', '9.9.9.9'], loss: 0, ms: 13.7 },
		{ interface: 'wan2', state: 'standby', targets: ['1.1.1.1'], loss: 100 },
		{ interface: 'wwan', state: 'down', targets: [] },
	] });
});

test('live_parse: a ping that printed nothing is lost; old or missing rounds are null', () => {
	eq(Q.live_parse(`t ${T0}\nwan up 1.1.1.1 start\n`, T0 + 1).uplinks, [{ interface: 'wan', state: 'up', targets: ['1.1.1.1'], loss: 100 }]);
	eq(Q.live_parse(LIVE, T0 + Q.LIVE_FRESH + 1), null);
	eq(Q.live_parse(LIVE, T0 - 60), null);
	eq(Q.live_parse(null, T0), null);
	eq(Q.live_parse('garbage', T0), null);
});

test('live_view: the last round, nothing while off', () => {
	const last = Q.live_parse(LIVE, T0);

	eq(Q.live_view(Q.settings(null), null), { enabled: true, interval: 2, uplinks: [] });
	eq(Q.live_view(Q.settings(null), last), { enabled: true, interval: 2, uplinks: last.uplinks, t: T0 });
	eq(Q.live_view(Q.settings({ enabled: '0' }), last), { enabled: false, interval: 2, uplinks: [] });
});

done();
