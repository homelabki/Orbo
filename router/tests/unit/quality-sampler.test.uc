// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Connection quality (#254): drives the cron sampler (router/libexec/orbo-quality) and
// `orbo.wan quality` (router/ucode/orbo-wan.uc) against fake files, UCI, netifd and ping: one run
// pings every target at once from one shell, the sample lands in RAM, the plugin reads it back.

'use strict';

import { test, eq, ok, done } from 't';
import { make } from 'fakerpcd';

for (let k, v in {
	UBUS_STATUS_OK: 0, UBUS_STATUS_INVALID_ARGUMENT: 2, UBUS_STATUS_NOT_FOUND: 4, UBUS_STATUS_NO_DATA: 5,
	UBUS_STATUS_PERMISSION_DENIED: 6, UBUS_STATUS_TIMEOUT: 7, UBUS_STATUS_UNKNOWN_ERROR: 9, UBUS_STATUS_CONNECTION_FAILED: 10,
})
	global[k] = v;

const T0 = 1795350000 - 1795350000 % 60;
const RING = '/tmp/orbo/quality/ring.json';

const REPLY = (target, ms) => `PING ${target} (${target}): 56 data bytes
64 bytes from ${target}: seq=0 ttl=57 time=${ms} ms
64 bytes from ${target}: seq=1 ttl=57 time=${ms + 2} ms

--- ${target} ping statistics ---
2 packets transmitted, 2 packets received, 0% packet loss
`;

function iface(name, up, dev, gw) {
	return {
		interface: name, up, l3_device: dev, device: dev,
		'ipv4-address': up ? [{ address: '10.9.0.2', mask: 24 }] : [],
		route: up ? [{ target: '0.0.0.0', mask: 0, nexthop: gw }] : [],
	};
}

/** A router with `wan` (and `wwan` when `dual`), and a ping that answers per target. */
function router(opts) {
	const F = make();

	F.wall = T0 + 5;
	F.uciconf = {
		network: {
			wan: { '.type': 'interface', proto: 'dhcp', device: 'wan' },
			...(opts.wwan ? { wwan: { '.type': 'interface', proto: 'dhcp' } } : {}),
		},
		orbo: { main: { '.type': 'orbo' }, quality: { '.type': 'quality', count: '2', ...(opts.quality ?? {}) } },
		mwan3: opts.dual ? {
			wan: { '.type': 'interface', enabled: '1', track_ip: ['1.1.1.1'] },
			wwan: { '.type': 'interface', enabled: '1', track_ip: ['9.9.9.9'] },
			m_wan: { '.type': 'member', interface: 'wan', metric: '1' },
			m_wwan: { '.type': 'member', interface: 'wwan', metric: '2' },
			failover: { '.type': 'policy', use_member: ['m_wan', 'm_wwan'] },
			default_rule_v4: { '.type': 'rule', use_policy: 'failover' },
		} : {},
	};

	if (opts.dual) {
		F.files['/var/run/mwan3track/wan/STATUS'] = 'online\n';
		F.files['/var/run/mwan3track/wwan/STATUS'] = 'online\n';
	}

	F.call = (object, method) => {
		if (object == 'network.interface' && method == 'dump')
			return { interface: [
				iface('wan', opts.wan_up ?? true, 'wan', '10.9.0.1'),
				...(opts.wwan ? [iface('wwan', true, 'phy0-sta0', '192.168.43.1')] : []),
			] };

		// sign-in check (#291)
		if (object == 'orbo.wan' && method == 'portalCheck') {
			push(F.log, 'portalCheck');
			return opts.portal ?? { state: 'online' };
		}

		die(`fake ubus: unexpected ${object}.${method}`);
	};

	// Each line of the script: `<ping …> >file 2>&1 </dev/null &`; write the file like ping would.
	F.popen = (cmd) => {
		for (let l in split(cmd, '\n')) {
			const m = match(l, /ping .* ([0-9.]+) >([^ ]+) /);

			if (!m)
				continue;

			const ms = opts.lose ? null : { '1.1.1.1': 10, '9.9.9.9': 20, '10.9.0.1': 1 }[m[1]];

			F.files[m[2]] = ms == null ? `PING ${m[1]}\n\n--- ping statistics ---\n2 packets transmitted, 0 packets received, 100% packet loss\n` : REPLY(m[1], ms);
		}

		return { out: '', rc: 0 };
	};

	return F;
}

global.FAKE = make();
global.time = () => global.FAKE.wall;
global.ORBO_QUALITY_TEST = true;

const here = sourcepath(0, true);
const sampler = loadfile(here + '/../../libexec/orbo-quality')();
const api = loadfile(here + '/../../ucode/orbo-wan.uc')()['orbo.wan'];

function quality() {
	let out = null;
	const req = { args: {}, reply: (data, code) => { out = [code ?? 0, data]; }, defer: () => 'deferred' };

	api.quality.call(req);
	return out;
}

test('one uplink: every ping in one shell, the sample in RAM, read back by orbo.wan quality', () => {
	global.FAKE = router({});

	eq(quality(), [0, { enabled: true, interval: 60, count: 2, uplinks: [] }], 'nothing yet');

	sampler.sample();

	const cmds = filter(global.FAKE.cmds ?? [], (c) => index(c, 'ping') >= 0);

	eq(length(cmds), 1, 'one shell');
	ok(index(cmds[0], 'ping -c 2 -W 2 -w 5 -I wan 1.1.1.1 >/tmp/orbo/quality/ping.0') == 0, cmds[0]);
	ok(index(cmds[0], '-I wan 10.9.0.1 >') > 0, 'gateway');
	ok(index(cmds[0], 'mwan3 use') < 0, 'no mwan3 use outside dual WAN');
	ok(match(cmds[0], /\nwait$/), 'waits for all');
	eq(filter(keys(global.FAKE.files), (f) => index(f, 'ping.') >= 0), [], 'outputs removed');
	ok(global.FAKE.files[RING], 'ring in RAM');
	ok(!global.FAKE.dirs?.['/tmp/orbo/quality/lock'], 'unlocked');

	const r = quality()[1];

	eq(r.updated, T0);
	eq(r.uplinks, [{
		interface: 'wan', targets: ['1.1.1.1', '9.9.9.9'],
		samples: [{ t: T0, state: 'up', loss: 0, ms: 16, jitter: 2, gw: 2, gw_loss: 0 }], gateway: '10.9.0.1',
	}]);
});

test('a down uplink is recorded down without pinging', () => {
	global.FAKE = router({ wan_up: false });
	sampler.sample();

	eq(filter(global.FAKE.cmds ?? [], (c) => index(c, 'ping') >= 0), []);
	eq(quality()[1].uplinks[0].samples, [{ t: T0, state: 'down' }]);
});

test('dual WAN: both members through mwan3 use, each with its health-check targets', () => {
	global.FAKE = router({ wwan: true, dual: true, quality: { gateway: '0' } });
	sampler.sample();

	const cmd = filter(global.FAKE.cmds, (c) => index(c, 'ping') >= 0)[0];

	ok(index(cmd, '/usr/sbin/mwan3 use wan ping -c 2 -W 2 -w 5 -I wan 1.1.1.1') >= 0, cmd);
	ok(index(cmd, '/usr/sbin/mwan3 use wwan ping -c 2 -W 2 -w 5 -I phy0-sta0 9.9.9.9') >= 0, cmd);

	const u = quality()[1].uplinks;

	eq(map(u, (x) => [x.interface, x.samples[0].state, x.samples[0].ms]), [['wan', 'up', 11], ['wwan', 'standby', 21]]);
});

test('off: nothing pinged and the RAM samples go', () => {
	global.FAKE = router({});
	sampler.sample();
	ok(global.FAKE.files[RING]);

	global.FAKE.uciconf.orbo.quality.enabled = '0';
	global.FAKE.cmds = [];
	sampler.sample();

	eq(global.FAKE.cmds, []);
	ok(!global.FAKE.files[RING], 'removed');
	eq(quality()[1], { enabled: false, interval: 60, count: 2, uplinks: [] });
});

test('a run still holding the lock is skipped', () => {
	global.FAKE = router({});
	global.FAKE.dirs ??= {};
	global.FAKE.dirs['/tmp/orbo/quality/lock'] = global.FAKE.wall;
	sampler.sample();

	ok(!global.FAKE.files[RING], 'skipped');
});

/* ── sign-in check (#291) ─────────────────────────────────────────────── */

const WATCH = '/tmp/orbo/portal-watch.json';

function hotel(opts) {
	const F = router({ wwan: true, wan_up: false, lose: true, ...opts });

	F.uciconf.wireless = { wwan: { '.type': 'wifi-iface', mode: 'sta', device: 'radio0', ssid: 'Hotel-Guest' } };
	return F;
}

test('sign-in check: nothing while the Wi-Fi uplink answers', () => {
	global.FAKE = hotel({ lose: false });
	sampler.sample();
	global.FAKE.wall += 60;
	sampler.sample();
	eq(json(global.FAKE.files[WATCH]), { t: T0 + 65, failing: false, ssid: 'Hotel-Guest' });
	ok(!('portalCheck' in global.FAKE.log), 'no check');
});

test('sign-in check: two lost minutes run the check once, a portal is an event', () => {
	global.FAKE = hotel({ portal: { state: 'portal', url: 'http://login.hotel.example/' } });
	sampler.sample();
	ok(!('portalCheck' in global.FAKE.log), 'one bad minute is not enough');
	global.FAKE.wall += 60;
	sampler.sample();
	eq(length(filter(global.FAKE.log, (l) => l == 'portalCheck')), 1, 'checked');

	const w = json(global.FAKE.files[WATCH]);

	eq([w.failing, w.since, w.state, w.url], [true, T0 + 65, 'portal', 'http://login.hotel.example/']);
	ok(index(join('', values(global.FAKE.files)), 'events.portal.found') >= 0, 'event recorded');

	// Still failing a minute later: no new check before 30 minutes.
	global.FAKE.wall += 60;
	sampler.sample();
	eq(length(filter(global.FAKE.log, (l) => l == 'portalCheck')), 1, 'not again');
	global.FAKE.wall += 1800;
	sampler.sample();
	global.FAKE.wall += 60;
	sampler.sample();
	eq(length(filter(global.FAKE.log, (l) => l == 'portalCheck')), 2, 'rechecked after 30 min');

	// orbo.wan portalWatch reads it back.
	let out = null;

	api.portalWatch.call({ args: {}, reply: (d) => { out = d; }, defer: () => 'deferred' });
	eq(out.failing, true);
	eq(out.check.state, 'portal');
});

done();
