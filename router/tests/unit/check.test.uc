// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Guided connection check (#357): hosts and commands, the verdict, the runner (router/libexec/orbo-check)
// against fake commands, and the plugin (router/ucode/orbo-check.uc).

'use strict';

import { test, eq, ok, done } from 't';
import { make } from 'fakerpcd';
import * as K from 'orbo.check';

for (let k, v in {
	UBUS_STATUS_OK: 0, UBUS_STATUS_INVALID_ARGUMENT: 2, UBUS_STATUS_NOT_FOUND: 4, UBUS_STATUS_NO_DATA: 5,
	UBUS_STATUS_PERMISSION_DENIED: 6, UBUS_STATUS_TIMEOUT: 7, UBUS_STATUS_UNKNOWN_ERROR: 9, UBUS_STATUS_CONNECTION_FAILED: 10,
})
	global[k] = v;

test('hosts: names and addresses only', () => {
	for (let h in ['openwrt.org', 'nas', 'a-b.example.com.', '1.1.1.1', '2606:4700:4700::1111', '_dmarc.example.com'])
		ok(K.valid_host(h), h);

	for (let h in ['', '-f', '--help', 'a b', 'a;reboot', '$(id)', "a'b", '1.1.1', '1.1.1.999', 'a..b', '-a.example.com', 'a/b', ':::', 'x\ny', null, 5])
		ok(!K.valid_host(h), `${h}`);

	eq(K.tool_cmd('ping', '1.1.1.1'), "ping -c 5 -W 2 -w 12 '1.1.1.1'");
	eq(K.tool_cmd('ping', '-f'), null);
	eq(K.tool_cmd('reboot', '1.1.1.1'), null);
	eq(K.ping_cmd('1.1.1.1; reboot'), null);
	eq(K.parse_ping('64 bytes: seq=0 ttl=57 time=9.31 ms\n64 bytes: seq=1 ttl=57 time=12.0 ms\n64 bytes: seq=2 ttl=57 time=8 ms'), { got: 3, ms: 9.3 });
});

test('line: the uplink in use; what is down next to it', () => {
	const wan = { interface: 'wan', name: 'Fiber', up: true, proto: 'dhcp', mwan3: 'offline', ipv4: { address: '1.2.3.4', gateway: '1.2.3.1' } };
	const wan2 = { interface: 'wan2', name: 'Cable', up: true, proto: 'dhcp', mwan3: 'online' };

	eq(K.line_of([wan, wan2], null).interface, 'wan2');
	eq(K.down_lines([wan, wan2], { interface: 'wan2' }), ['Fiber']);
	eq(K.line_of([{ ...wan, up: false }], null).interface, 'wan');
	eq(K.line_of([], null), null);
	eq(K.line_of(null, { up: true, device: 'br-lan', 'ipv4-address': [{ address: '192.168.1.5' }], route: [{ target: '0.0.0.0', mask: 0, nexthop: '192.168.1.1' }] }),
		{ interface: 'satellite', up: true, proto: 'dhcp', device: 'br-lan', address: '192.168.1.5', gateway: '192.168.1.1' });
});

test('verdicts', () => {
	const line = { interface: 'wan', proto: 'dhcp', gateway: '1.2.3.1' };
	const v = (s, extra, down) => {
		const steps = {};

		for (let id, r in s)
			steps[id] = type(r) == 'string' ? { status: r } : r;

		return K.verdict({ ...line, ...(extra ?? {}) }, K.settle(steps), down);
	};
	const up = { link: 'ok', address: 'ok' };

	eq(K.verdict(null, {}), 'none');
	eq(v({ link: 'fail' }), 'cable');
	eq(v({ link: 'fail' }, { interface: 'wwan' }), 'wifi');
	eq(v({ link: 'ok', address: 'fail' }), 'address');
	eq(v({ link: 'ok', address: 'fail' }, { proto: 'pppoe' }), 'pppoe');
	eq(v({ ...up, gateway: 'fail', internet: 'fail', dns: 'fail', web: 'skip' }), 'gateway');
	eq(v({ ...up, gateway: 'ok', internet: 'fail', dns: 'fail', web: 'skip' }), 'internet');
	eq(v({ ...up, gateway: 'ok', internet: 'ok', dns: { status: 'fail', direct: true }, web: 'skip' }), 'dns-router');
	eq(v({ ...up, gateway: 'ok', internet: 'ok', dns: { status: 'fail', direct: false }, web: 'skip' }), 'dns');
	eq(v({ ...up, gateway: 'ok', internet: 'fail', dns: 'ok', web: { status: 'fail', portal: true } }), 'portal');
	eq(v({ ...up, gateway: 'ok', internet: 'ok', dns: 'ok', web: 'fail' }), 'web');
	eq(v({ ...up, gateway: 'fail', internet: 'fail', dns: 'ok', web: 'ok' }), 'ok', 'pings ignored, pages work');
	eq(v({ ...up, gateway: 'ok', internet: 'ok', dns: 'ok', web: 'ok' }, {}, ['Fiber']), 'backup');

	const s = K.settle({ gateway: { status: 'fail' }, internet: { status: 'ok' } });

	eq(s.gateway.status, 'warn');
});

/* ── runner and plugin ───────────────────────────────────────────────── */

const here = sourcepath(0, true);

global.ORBO_CHECK_TEST = true;
global.time = () => global.FAKE.wall;
global.system = (cmd) => { push(global.FAKE.system, cmd); return 0; };

/** `net`: which commands answer: { pings: [addresses], dns: [servers], web: 'ok' | 'portal' | null }. */
function router(uplink, net, orbo) {
	const F = make();

	F.system = [];
	F.uciconf = { orbo: orbo ?? { main: { '.type': 'orbo' } } };
	F.files['/sys/class/net/wan/carrier'] = net.carrier == false ? '0\n' : '1\n';
	F.objects = {
		'orbo.wan.status': () => ({ uplinks: uplink ? [uplink] : [] }),
	};

	const real = F.call;

	F.call = (o, m, a) => o == 'orbo.wan' ? F.objects['orbo.wan.status']() : real(o, m, a);
	F.popen = (cmd) => {
		let m = match(cmd, /^ping .* ([0-9.]+) 2>/);

		if (m)
			return m[1] in (net.pings ?? []) ? { out: '64 bytes: time=8.2 ms\n', rc: 0 } : { out: '', rc: 1 };

		m = match(cmd, /^nslookup '([^']+)' ([0-9.]+) >\/dev\/null/);

		if (m)
			return { out: '', rc: m[2] in (net.dns ?? []) ? 0 : 1 };

		m = match(cmd, /^\/bin\/uclient-fetch .* -O '([^']+)' '([^']+)'/);

		if (m) {
			if (net.web)
				F.files[m[1]] = net.web == 'portal' ? '<html>' : '';

			return { out: '', rc: net.web ? 0 : 4 };
		}

		m = match(cmd, /^(.*) >'([^']+)' 2>&1/);
		F.files[m[2]] = `ran ${m[1]}\n`;

		return { out: '', rc: 0 };
	};
	global.FAKE = F;

	return F;
}

const WAN = { interface: 'wan', name: 'Fiber', up: true, proto: 'dhcp', device: 'wan', ipv4: { address: '203.0.113.7', gateway: '203.0.113.1' } };

router(WAN, {});

const job = loadfile(here + '/../../libexec/orbo-check')();
const api = loadfile(here + '/../../ucode/orbo-check.uc')()['orbo.check'];

function call(method, args) {
	const out = [];
	const ret = api[method].call({ args: args ?? {}, reply: (data, code) => push(out, [code ?? 0, data]) });

	return type(ret) == 'object' ? [0, ret] : out[0];
}

function check() {
	call('start');
	job.run_check();

	return call('status')[1];
}

const results = (s) => map(s.steps, (x) => `${x.id}:${x.status}`);

test('run: everything works', () => {
	const F = router(WAN, { pings: ['203.0.113.1', '1.1.1.1'], dns: ['127.0.0.1'], web: 'ok' });

	eq(call('status')[1], { running: false, steps: [] });

	const s = call('start')[1];

	eq([s.running, F.system], [true, ['/usr/libexec/orbo-check run </dev/null >/dev/null 2>&1 &']]);
	call('start');
	eq(length(F.system), 1, 'a second start joins the first');
	job.run_check();

	const r = call('status')[1];

	eq([r.running, r.verdict, r.line.name, r.host], [false, 'ok', 'Fiber', 'cp.cloudflare.com']);
	eq(results(r), ['link:ok', 'address:ok', 'gateway:ok', 'internet:ok', 'dns:ok', 'web:ok']);
	eq(r.steps[3], { id: 'internet', status: 'ok', address: '1.1.1.1', ms: 8.2 });
	eq(F.files['/tmp/orbo/check/web.out'], null);
});

test('run: where it breaks', () => {
	router({ ...WAN, up: false, ipv4: null }, { carrier: false });
	eq([check().verdict, results(check())], ['cable', ['link:fail']]);

	router({ ...WAN, up: false, ipv4: null, proto: 'pppoe' }, {});
	eq([check().verdict, results(check())], ['pppoe', ['link:ok', 'address:fail']]);

	router(WAN, { pings: ['203.0.113.1'] });
	eq(check().verdict, 'internet');

	router(WAN, { pings: ['203.0.113.1', '9.9.9.9'], dns: ['1.1.1.1'] });
	eq([check().verdict, check().steps[4]], ['dns-router', { id: 'dns', status: 'fail', direct: true }]);

	router(WAN, { pings: ['203.0.113.1'], dns: ['127.0.0.1'], web: 'portal' });
	eq(check().verdict, 'portal');

	router(null, {});
	eq([check().verdict, check().steps], ['none', []]);
});

test('run: an access point checks its line to the main router', () => {
	const F = router(null, { pings: ['192.168.1.1', '1.1.1.1'], dns: ['127.0.0.1'], web: 'ok' }, { mesh: { '.type': 'mesh', role: 'ap' } });

	F.dump = { interface: [{ interface: 'satellite', up: true, device: 'br-lan', 'ipv4-address': [{ address: '192.168.1.5', mask: 24 }], route: [{ target: '0.0.0.0', mask: 0, nexthop: '192.168.1.1' }] }] };

	const s = check();

	eq([s.verdict, s.line.interface, s.line.gateway], ['ok', 'satellite', '192.168.1.1']);
});

test('tool: checked, run once at a time, its output in status', () => {
	const F = router(WAN, {});

	eq(call('tool', { kind: 'ping', host: '-f' })[1].error.fields, { host: 'bad-value' });
	eq(call('tool', { kind: 'nmap', host: '' })[1].error.fields, { kind: 'bad-value', host: 'required' });
	eq(F.system, []);

	eq(call('tool', { kind: 'dns', host: 'openwrt.org' })[1].tool.running, true);
	eq(call('tool', { kind: 'ping', host: 'openwrt.org' })[1].error.kind, 'conflict');
	job.run_tool();

	const t = call('status')[1].tool;

	eq([t.running, t.output], [false, "ran nslookup 'openwrt.org' 127.0.0.1\n"]);

	F.files['/tmp/orbo/check/tool.json'] = sprintf('%J', { kind: 'ping', host: 'a;reboot', started: F.wall });
	eq(job.run_tool(), 1, 'checked again by the runner');

	F.files['/tmp/orbo/check/tool.json'] = sprintf('%J', { kind: 'ping', host: 'a', started: F.wall - 100 });
	eq(call('status')[1].tool.running, false, 'a run that died');
});

done();
