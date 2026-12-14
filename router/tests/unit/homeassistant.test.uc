// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Home Assistant (#258): the pure logic (router/lib/orbo/homeassistant.uc), the plugin
// (router/ucode/orbo-homeassistant.uc) and the runner (router/libexec/orbo-homeassistant) against fake
// files, UCI, ubus and mosquitto_pub.

'use strict';

import { test, eq, ok, done } from 't';
import { make } from 'fakerpcd';
import * as H from 'orbo.homeassistant';
import * as UA from 'orbo.unattended';

for (let k, v in {
	UBUS_STATUS_OK: 0, UBUS_STATUS_INVALID_ARGUMENT: 2, UBUS_STATUS_NOT_FOUND: 4, UBUS_STATUS_NO_DATA: 5,
	UBUS_STATUS_PERMISSION_DENIED: 6, UBUS_STATUS_TIMEOUT: 7, UBUS_STATUS_UNKNOWN_ERROR: 9, UBUS_STATUS_CONNECTION_FAILED: 10,
})
	global[k] = v;

const S = { ...H.settings({ enabled: '1', host: 'ha.lan', node_id: 'orbo_aabbcc001122' }) };

const CLIENTS = [
	{ mac: '3C:22:FB:90:11:AE', name: 'Kids iPad', custom_name: 'Kids iPad', online: true, ipv4: '192.168.1.57', network: 'lan', connection: { type: 'wifi', ssid: 'Home' } },
	{ mac: 'AA:BB:CC:00:00:01', name: 'TV', fixed_ip: '192.168.1.20', online: false },
	{ mac: 'AA:BB:CC:00:00:02', name: 'Guest phone', online: true },
];

const WIRELESS = {
	radio0: { '.type': 'wifi-device', disabled: '1' },
	radio1: { '.type': 'wifi-device' },
	default_radio0: { '.type': 'wifi-iface', device: 'radio0', mode: 'ap', ssid: 'Home', network: 'lan', disabled: '1' },
	default_radio1: { '.type': 'wifi-iface', device: 'radio1', mode: 'ap', ssid: 'Home', network: 'lan' },
	guest_radio1: { '.type': 'wifi-iface', device: 'radio1', mode: 'ap', ssid: 'Visitors', network: ['guest'], disabled: '1' },
	wwan: { '.type': 'wifi-iface', device: 'radio1', mode: 'sta', ssid: 'Uplink', network: 'wwan' },
};

const NOW = 1795350000;

const DATA = {
	now: NOW,
	uptime: 3600,
	wan: { uplinks: [{ interface: 'wan', up: true, ipv4: { address: '203.0.113.7', mask: 24 } }] },
	traffic: { rate: { down: 1250000, up: 125000 } },
	clients: CLIENTS,
	quality: { uplinks: { wan: { samples: [{ t: NOW - 120, state: 'up', ms: 30 }, { t: NOW - 60, state: 'up', ms: 12.5, jitter: 1.5, loss: 0 }] } } },
	wireless: WIRELESS,
	parental: { groups: [{ id: 'kids', name: 'Kids', paused: true }], devices: [{ mac: 'AA:BB:CC:00:00:01', paused: true }] },
};

/* ── pure logic ─────────────────────────────────────────────────────── */

test('settings: defaults, and a TLS broker defaults to 8883', () => {
	eq(H.settings(null), H.DEFAULTS);
	eq(H.settings({ tls: '1' }).port, 8883);
	eq(H.settings({ port: '1884', interval: '30', trackers: 'all', commands: '1', prefix: 'ha/disc' }),
		{ ...H.DEFAULTS, port: 1884, interval: 30, trackers: 'all', commands: true, prefix: 'ha/disc' });
	eq(H.settings({ interval: '45', trackers: 'x', prefix: '#', node_id: 'Bad id' }), H.DEFAULTS, 'bad values fall back');
});

test('check: every field, nothing kept on error, enabled needs a broker', () => {
	const cur = H.settings(null);

	eq(H.check(cur, { enabled: true })[1], { host: 'required' });
	eq(H.check(cur, { host: 'bad host!', port: 0, username: 'a b', password: 'x\ny', interval: 15, trackers: 'some', prefix: 'a/#', ca: 'junk', tls: 'yes' })[1], {
		tls: 'bad-value', host: 'bad-value', port: 'out-of-range', username: 'bad-value', password: 'bad-value',
		prefix: 'bad-value', interval: 'bad-value', trackers: 'bad-value', ca: 'bad-value',
	});

	const r = H.check(cur, { enabled: true, host: ' 192.168.1.10 ', port: 1883, username: 'orbo', password: 'p w', commands: true, ca: '' });

	eq(r[1], {});
	eq([r[0].host, r[0].username, r[0].commands, r[0].enabled], ['192.168.1.10', 'orbo', true, true]);
	eq(H.check(cur, { host: 'fd00::10' })[1], {}, 'IPv6');
	eq(H.check(cur, { host: 'homeassistant.local' })[1], {});
	eq(H.check(cur, { password: sprintf('%256s', 'x') + 'y' })[1], { password: 'too-long' });
});

test('uci values and node id', () => {
	eq(H.uci_values(S).enabled, '1');
	eq(H.uci_values(S).node_id, 'orbo_aabbcc001122');
	eq(H.node_id('AA:BB:CC:00:11:22'), 'orbo_aabbcc001122');
	eq(H.node_id('', '\x01\x02\x03\x04\x05\x06'), 'orbo_010203040506', 'random when no MAC');
	eq(H.node_id('00:00:00:00:00:00', ''), 'orbo_router');
});

test('client options: the password only in the file, TLS with the system or a custom CA', () => {
	eq(H.client_options(S, 'secret'), '-h ha.lan\n-p 1883\n', 'no user: no password');
	eq(H.client_options({ ...S, username: 'orbo' }, 'se cret'), '-h ha.lan\n-p 1883\n-u orbo\n-P se cret\n');
	eq(H.client_options({ ...S, tls: true, port: 8883 }, null),
		'-h ha.lan\n-p 8883\n--cafile /etc/ssl/certs/ca-certificates.crt\n');
	eq(H.client_options({ ...S, tls: true, tls_insecure: true }, null, H.CA_FILE),
		'-h ha.lan\n-p 1883\n--cafile /etc/orbo/homeassistant-ca.pem\n--insecure\n');
});

test('mosquitto_pub: arguments, the watchdog line, errors', () => {
	eq(H.pub_args('orbo/x/state', { retain: true, file: '/var/run/f' }), "-q 1 -r -t 'orbo/x/state' -f '/var/run/f'");
	eq(H.pub_args("a'b", { message: 'online' }), "-q 1 -t 'a'\\''b' -m 'online'");
	eq(H.pub_args('t', { retain: true }), "-q 1 -r -t 't' -n", 'empty retained message');

	const cmd = H.pub_cmd('/var/run/orbo/homeassistant', '-q 1 -t t -n', 8);

	ok(index(cmd, "XDG_CONFIG_HOME='/var/run/orbo/homeassistant' /usr/bin/mosquitto_pub -q 1 -t t -n") == 0, cmd);
	ok(index(cmd, 'sleep 8; kill $p') > 0, 'killed after 8 s');
	ok(index(cmd, '-P') < 0, 'never a password on the command line');

	eq(H.pub_result('rc:0\n'), { rc: 0, ok: true });
	eq(H.pub_result('Error: Connection refused\nrc:14\n'), { rc: 14, ok: false, error: 'refused', message: 'Error: Connection refused' });
	eq(H.pub_result('Connection error: Connection Refused: not authorised.\nError: The connection was refused.\nrc:5\n').error, 'auth');
	eq(H.pub_result('Error: Unknown host.\nrc:1\n').error, 'dns');
	eq(H.pub_result('OpenSSL Error[0]: error:0A000086:SSL routines::certificate verify failed\nrc:1\n').error, 'tls');
	eq(H.pub_result('rc:143\n').error, 'timeout');
	eq(H.pub_result('sh: /usr/bin/mosquitto_pub: not found\nrc:127\n').error, 'not-installed');
	eq(H.pub_result('Error: No route to host\nrc:1\n').error, 'unreachable');
	eq(H.pub_result('').error, 'unknown');
});

test('trackers: named (Orbo name or fixed IP), all, none', () => {
	eq(map(H.tracked(CLIENTS, 'named'), (c) => c.name), ['Kids iPad', 'TV']);
	eq(length(H.tracked(CLIENTS, 'all')), 3);
	eq(H.tracked(CLIENTS, 'none'), []);
});

test('Wi-Fi networks grouped like the Wi-Fi screen; toggle ops turn the radio on', () => {
	eq(H.wifi_nets(WIRELESS), [
		{ key: 'default_radio0', ssid: 'Home', network: 'lan', sections: ['default_radio0', 'default_radio1'], radios: ['radio0', 'radio1'], on: true },
		{ key: 'guest_radio1', ssid: 'Visitors', network: 'guest', sections: ['guest_radio1'], radios: ['radio1'], on: false },
	]);

	const on = H.wifi_ops(WIRELESS, 'default_radio1', true);

	eq(on[0], [
		{ op: 'set', config: 'wireless', section: 'default_radio0', values: { disabled: '' } },
		{ op: 'set', config: 'wireless', section: 'default_radio1', values: { disabled: '' } },
		{ op: 'set', config: 'wireless', section: 'radio0', values: { disabled: '' } },
	]);
	eq(on[1].ssid, 'Home');
	eq(H.wifi_ops(WIRELESS, 'guest_radio1', false)[0], [{ op: 'set', config: 'wireless', section: 'guest_radio1', values: { disabled: '1' } }]);
	eq(H.wifi_ops(WIRELESS, 'wwan', false), [null, null], 'not an access point');
});

test('state: Internet, speeds in Mbit/s, devices, boot time, quality, presence', () => {
	const st = H.state(S, DATA);

	eq(st, {
		internet: 'ON', wan_ip: '203.0.113.7', down: 10, up: 1, clients: 2, last_boot: '2026-11-22T11:20:00+00:00',
		latency: 12.5, jitter: 1.5, loss: 0,
		home: { '3c22fb9011ae': { name: 'Kids iPad', mac: '3C:22:FB:90:11:AE', ip: '192.168.1.57', network: 'lan', connection: 'wifi', ssid: 'Home' } },
	});

	const down = H.state(S, { ...DATA, wan: { uplinks: [{ interface: 'wan', up: true, mwan3: 'offline' }] }, quality: null, traffic: null });

	eq([down.internet, down.down, down.latency], ['OFF', null, null]);
	eq(H.state(S, { ...DATA, quality: { uplinks: { wan: { samples: [{ t: NOW - 600, state: 'up', ms: 5 }] } } } }).latency, null, 'a stale sample is not shown');
});

test('state with commands: Wi-Fi networks, paused devices and groups', () => {
	const st = H.state({ ...S, commands: true }, DATA);

	eq(st.wifi, { default_radio0: 'ON', guest_radio1: 'OFF' });
	eq(st.paused, { aabbcc000001: 'ON' });
	eq(st.groups, { kids: 'ON' });
});

test('discovery: one device document, sensors expire, trackers, no commands unless allowed', () => {
	const d = H.discovery(S, { name: 'Orbo Home', model: 'QEMU', sw: 'OpenWrt 25.12.6', version: '1.2.0', url: 'http://192.168.1.1:8888/' }, DATA);

	eq(d.dev, { ids: ['orbo_aabbcc001122'], name: 'Orbo Home', mf: 'OpenWrt', mdl: 'QEMU', sw: 'OpenWrt 25.12.6', cu: 'http://192.168.1.1:8888/' });
	eq(d.o.sw, '1.2.0');
	eq([d.state_topic, d.availability_topic, d.qos], ['orbo/orbo_aabbcc001122/state', 'orbo/orbo_aabbcc001122/status', 1]);
	eq(sort(keys(d.cmps)), ['clients', 'down', 'internet', 'jitter', 'last_boot', 'latency', 'loss', 't_3c22fb9011ae', 't_aabbcc000001', 'up', 'wan_ip']);
	eq(d.cmps.internet.p, 'binary_sensor');
	eq(d.cmps.down.expire_after, 180);
	eq(d.cmps.down.value_template, "{{ value_json.get('down') }}");
	eq(d.cmps.t_3c22fb9011ae.value_template, "{{ 'home' if value_json.home['3c22fb9011ae'] is defined else 'not_home' }}");
	eq([d.cmps.t_aabbcc000001.name, d.cmps.t_aabbcc000001.source_type], ['TV', 'router']);
	eq(H.topics(S).discovery, 'homeassistant/device/orbo_aabbcc001122/config');
});

test('discovery with commands: Wi-Fi and guest switches, pause switches, restart button', () => {
	const d = H.discovery({ ...S, commands: true }, null, DATA);

	eq(d.cmps.wifi_default_radio0.command_topic, 'orbo/orbo_aabbcc001122/cmd/wifi/default_radio0');
	eq(d.cmps.wifi_default_radio0.name, 'Wi-Fi Home');
	eq(d.cmps.wifi_guest_radio1.name, 'Guest Wi-Fi Visitors');
	eq(d.cmps.pause_3c22fb9011ae.command_topic, 'orbo/orbo_aabbcc001122/cmd/pause/3c22fb9011ae');
	eq(d.cmps.group_kids.name, 'Pause Kids');
	eq([d.cmps.reboot.p, d.cmps.reboot.payload_press, d.cmps.reboot.device_class], ['button', 'PRESS', 'restart']);
	eq(d.dev.name, 'Orbo');
});

test('a component that goes away is sent once with its platform only', () => {
	const before = H.platforms(H.discovery({ ...S, commands: true }, null, DATA));
	const now = H.discovery(S, null, DATA);
	const sent = H.with_removed(json(sprintf('%J', now)), before);

	eq(sent.cmps.reboot, { p: 'button' });
	eq(sent.cmps.wifi_guest_radio1, { p: 'switch' });
	eq(sent.cmps.internet.p, 'binary_sensor');
	ok(!('reboot' in H.platforms(sent)), 'not remembered once removed');
});

test('commands: topics and payloads', () => {
	const c = (l) => H.parse_command(S, l);

	eq(c('orbo/orbo_aabbcc001122/cmd/wifi/default_radio0 OFF'), { kind: 'wifi', section: 'default_radio0', on: false });
	eq(c('orbo/orbo_aabbcc001122/cmd/pause/3c22fb9011ae ON'), { kind: 'pause', mac: '3C:22:FB:90:11:AE', on: true });
	eq(c('orbo/orbo_aabbcc001122/cmd/group/kids OFF'), { kind: 'group', id: 'kids', on: false });
	eq(c('orbo/orbo_aabbcc001122/cmd/reboot PRESS'), { kind: 'reboot' });
	eq(c('homeassistant/status online'), { kind: 'birth' });
	eq(c('homeassistant/status offline'), null);
	eq(c('orbo/orbo_aabbcc001122/cmd/reboot ON'), null, 'a restart needs PRESS');
	eq(c('orbo/orbo_aabbcc001122/cmd/wifi/default_radio0 maybe'), null);
	eq(c('orbo/orbo_aabbcc001122/cmd/pause/zz ON'), null);
	eq(c('orbo/other/cmd/reboot PRESS'), null, 'another router');
	eq(c('orbo/orbo_aabbcc001122/cmd/wifi/a;b ON'), null);
	eq(H.label({ kind: 'wifi', on: false }, 'Home'), 'Home Assistant: Wi-Fi Home off');
});

test('verdict: keep only once checks pass and the broker answers; revert on failure or time out', () => {
	const st = (checks, left) => ({ state: 'confirming', seconds_left: left ?? 50, checks });

	eq(UA.verdict(st([{ id: 'lan', status: 'pending' }]), true, 6), 'wait');
	eq(UA.verdict(st([{ id: 'lan', status: 'ok' }]), true, 3), 'wait', 'not before 5 s');
	eq(UA.verdict(st([{ id: 'lan', status: 'ok' }, { id: 'wan', status: 'skipped' }]), true, 6), 'keep');
	eq(UA.verdict(st([{ id: 'lan', status: 'ok' }]), false, 20), 'wait', 'broker not answering yet');
	eq(UA.verdict(st([{ id: 'lan', status: 'ok' }], 4), false, 56), 'revert');
	eq(UA.verdict(st([{ id: 'lan', status: 'fail' }]), true, 20), 'revert');
	eq(UA.verdict({ state: 'idle' }, true, 20), 'gone');
	ok(H.listens({ ...S, commands: true }) && !H.listens(S), 'listener only with commands');
});

/* ── plugin ─────────────────────────────────────────────────────────── */

const here = sourcepath(0, true);

function plugin(F) {
	global.FAKE = F;
	F.uciconf.orbo ??= { main: { '.type': 'orbo' } };
	F.files['/sys/class/net/br-lan/address'] = 'aa:bb:cc:00:11:22\n';
	F.system = [];
	global.system = (cmd) => { push(F.system, cmd); return 0; };

	return loadfile(here + '/../../ucode/orbo-homeassistant.uc')()['orbo.homeassistant'];
}

function call(api, method, args) {
	let out = null;
	const req = { args: args ?? {}, reply: (data, code) => { out = { code: code ?? 0, data }; }, defer: () => 'deferred' };
	const r = api[method].call(req);

	return out ?? { code: 0, data: r };
}

test('plugin: configure keeps the password root-only and never returns it', () => {
	const F = make();
	const api = plugin(F);

	eq(call(api, 'status').data.settings.enabled, false);
	eq(call(api, 'configure', { enabled: true }).data.error.fields, { host: 'required' });
	eq(F.uciconf.orbo.homeassistant, null, 'nothing saved');

	const r = call(api, 'configure', { enabled: true, host: 'ha.lan', username: 'orbo', password: 'hunter2', commands: true }).data;

	eq([r.settings.host, r.settings.node_id, r.password_set, r.client], ['ha.lan', 'orbo_aabbcc001122', true, null]);
	ok(index(sprintf('%J', r), 'hunter2') < 0, 'password not in the reply');
	ok(index(sprintf('%J', F.uciconf.orbo), 'hunter2') < 0, 'password not in UCI');
	eq(F.files['/etc/orbo/homeassistant.secret'], 'hunter2');
	eq(F.perms['/etc/orbo/homeassistant.secret'], 0600);
	eq(F.uciconf.orbo.homeassistant.commands, '1');
	ok(index(F.system[0], '/etc/init.d/orbo-homeassistant restart') == 0, F.system[0]);
	ok(index(F.system[1], '/usr/libexec/orbo-homeassistant publish --discovery') == 0, 'first publish');

	call(api, 'configure', { host: 'ha2.lan' });
	eq(F.files['/etc/orbo/homeassistant.secret'], 'hunter2', 'absent: kept');
	call(api, 'configure', { password: '', enabled: false, forget: true });
	eq(F.files['/etc/orbo/homeassistant.secret'], null, 'empty: cleared');
	ok(index(F.system[-1], 'orbo-homeassistant forget') >= 0, 'forget');
});

test('plugin: test connection with mosquitto_pub, errors for the UI', () => {
	const F = make();
	const api = plugin(F);

	F.uciconf.orbo.homeassistant = { '.type': 'homeassistant', host: 'ha.lan', username: 'orbo', node_id: 'orbo_aabbcc001122' };
	F.files['/etc/orbo/homeassistant.secret'] = 'stored';

	eq(call(api, 'test', {}).data, { ok: false, error: 'not-installed' });

	F.files['/usr/bin/mosquitto_pub'] = '';
	F.files['/lib/apk/db/installed'] = 'P:mosquitto-client-nossl\nV:2.0.23-r1\n\n';

	let seen = null;

	F.popen = (cmd) => {
		seen = { cmd, opts: F.files['/var/run/orbo/homeassistant/test/mosquitto_pub'] };
		return { out: 'Connection error: Connection Refused: not authorised.\nrc:5\n', rc: 0 };
	};

	eq(call(api, 'test', {}).data, { ok: false, error: 'auth', message: 'Connection error: Connection Refused: not authorised.' });
	ok(index(seen.cmd, "-t 'orbo/orbo_aabbcc001122/test'") > 0, seen.cmd);
	ok(index(seen.cmd, 'stored') < 0, 'password not on the command line');
	eq(seen.opts, '-h ha.lan\n-p 1883\n-u orbo\n-P stored\n');
	eq(F.files['/var/run/orbo/homeassistant/test/mosquitto_pub'], null, 'options file removed');

	F.popen = (cmd) => { seen = { cmd, opts: F.files['/var/run/orbo/homeassistant/test/mosquitto_pub'] }; return { out: 'rc:0\n', rc: 0 }; };
	eq(call(api, 'test', { host: '10.0.0.5', password: 'typed' }).data, { ok: true });
	eq(seen.opts, '-h 10.0.0.5\n-p 1883\n-u orbo\n-P typed\n', 'the typed values, not saved');
	eq(F.uciconf.orbo.homeassistant.host, 'ha.lan');
	eq(call(api, 'test', { tls: true }).data, { ok: false, error: 'needs-ssl' });
	eq(call(api, 'configure', { enabled: true, tls: true }).data.error.fields, { tls: 'needs-ssl' });
});

/* ── runner ─────────────────────────────────────────────────────────── */

global.ORBO_HA_TEST = true;
global.FAKE = make();
const runner = loadfile(here + '/../../libexec/orbo-homeassistant')();

/** A router with the integration on, answering ubus like Orbo's plugins; mosquitto_pub succeeds. */
function router(extra) {
	const F = make();

	global.FAKE = F;
	F.uciconf = {
		orbo: { homeassistant: { '.type': 'homeassistant', enabled: '1', host: 'ha.lan', username: 'orbo', node_id: 'orbo_aabbcc001122', ...(extra ?? {}) } },
		network: { lan: { '.type': 'interface', ipaddr: '192.168.1.1' } },
		wireless: WIRELESS,
	};
	F.files['/usr/bin/mosquitto_pub'] = '';
	F.files['/usr/bin/mosquitto_sub'] = '';
	F.files['/etc/orbo/homeassistant.secret'] = 'hunter2\n';
	F.files['/lib/apk/db/installed'] = 'P:orbo\nV:1.2.0-r1\n\n';
	F.pubs = [];
	F.calls = [];
	F.popen = (cmd) => {
		const m = match(cmd, /-t '([^']+)'( -f '([^']+)'| -m '([^']+)'| -n)/);

		push(F.pubs, { topic: m?.[1], body: m?.[3] ? F.files[m[3]] : (m?.[4] ?? null), opts: F.files['/var/run/orbo/homeassistant/mosquitto_pub'] });
		return { out: F.broker_down ? 'Error: Connection refused\nrc:14\n' : 'rc:0\n', rc: 0 };
	};
	F.call = (object, method, args) => {
		push(F.calls, [object, method, args]);

		return F.answer?.(object, method, args) ?? ({
			'system info': { uptime: 3600 },
			'system board': { hostname: 'Orbo Home', model: 'QEMU', release: { description: 'OpenWrt 25.12.6' } },
			'orbo.wan status': DATA.wan,
			'orbo.traffic summary': DATA.traffic,
			'orbo.clients list': { clients: CLIENTS },
			'orbo.parental status': DATA.parental,
		})[`${object} ${method}`];
	};
	F.wall = NOW;

	return F;
}

global.time = () => global.FAKE.wall;

test('runner: first publish sends discovery, online and state; then only the state', () => {
	const F = router();

	runner.publish_once(false);
	eq(map(F.pubs, (p) => p.topic), ['homeassistant/device/orbo_aabbcc001122/config', 'orbo/orbo_aabbcc001122/status', 'orbo/orbo_aabbcc001122/state']);
	eq(F.pubs[0].opts, '-h ha.lan\n-p 1883\n-u orbo\n-P hunter2\n');
	eq(F.perms['/var/run/orbo/homeassistant/mosquitto_pub'], 0600);

	const doc = json(F.pubs[0].body);

	eq([doc.dev.name, doc.dev.cu, doc.o.sw], ['Orbo Home', 'http://192.168.1.1:8888/', '1.2.0-r1']);
	eq(F.pubs[1].body, 'online');
	eq(json(F.pubs[2].body).internet, 'ON');
	eq(json(F.files['/var/run/orbo/homeassistant/last.json']).ok, true);
	ok(!F.dirs?.['/var/run/orbo/homeassistant/lock'], 'unlocked');

	F.pubs = [];
	F.wall += 60;
	runner.publish_once(false);
	eq(map(F.pubs, (p) => p.topic), ['orbo/orbo_aabbcc001122/state'], 'discovery unchanged');

	F.pubs = [];
	runner.publish_once(true);
	eq(length(F.pubs), 3, 'forced (Home Assistant restarted)');
});

test('runner: off or no client: nothing; broker down: the error is kept for the screen', () => {
	let F = router({ enabled: '0' });

	runner.publish_once(false);
	eq(F.pubs, []);

	F = router();
	delete F.files['/usr/bin/mosquitto_pub'];
	runner.publish_once(false);
	eq(F.pubs, []);

	F = router();
	F.broker_down = true;
	runner.publish_once(false);
	eq(length(F.pubs), 1, 'stops after the discovery fails');

	const last = json(F.files['/var/run/orbo/homeassistant/last.json']);

	eq([last.ok, last.error, last.message], [false, 'refused', 'Error: Connection refused']);
});

test('runner: offline, and forget clears the retained messages', () => {
	let F = router();

	runner.offline(false);
	eq(F.pubs, [{ topic: 'orbo/orbo_aabbcc001122/status', body: 'offline', opts: F.pubs[0].opts }]);

	F = router();
	runner.offline(true);
	eq(map(F.pubs, (p) => [p.topic, p.body]), [
		['homeassistant/device/orbo_aabbcc001122/config', null], ['orbo/orbo_aabbcc001122/state', null], ['orbo/orbo_aabbcc001122/status', null],
	]);
});

/** Fake clock for the safe-apply loop: sleep moves it on. */
let mono = 0;

global.sleep = (ms) => { mono += ms / 1000; return true; };
global.clock = () => [mono, 0];

/** orbo.apply as the runner sees it: confirming with the checks `checks(elapsed)` until kept. */
function apply_flow(F, checks, opts) {
	const t0 = mono;

	F.answer = (object, method, args) => {
		switch (`${object} ${method}`) {
		case 'session create': return { ubus_rpc_session: 'ha-sid' };
		case 'session grant': return {};
		case 'session destroy': return {};
		case 'orbo.apply stage': return { state: 'staged', changes: length(args.ops) };
		case 'orbo.parental pause': return { state: 'staged', changes: 1 };
		case 'orbo.apply apply': return opts?.conflict ? null : { state: 'confirming' };
		case 'orbo.apply status': return F.kept ? { state: 'idle' } : { state: 'confirming', seconds_left: 60 - (mono - t0), checks: checks(mono - t0) };
		case 'orbo.apply keep': F.kept = true; return { state: 'idle' };
		case 'orbo.apply revert': F.reverted = true; return { state: 'staged' };
		}

		return null;
	};
	F.error = () => null;
}

const calls = (F, object) => map(filter(F.calls, (c) => c[0] == object), (c) => c[1]);

test('runner: a Wi-Fi command is staged, applied with rollback and kept once checks pass and the broker answers', () => {
	const F = router({ commands: '1' });
	const conn = { call: F.call, error: () => null };

	apply_flow(F, (t) => [{ id: 'lan', status: t < 6 ? 'pending' : 'ok' }]);
	runner.command(conn, H.settings(F.uciconf.orbo.homeassistant), { kind: 'wifi', section: 'guest_radio1', on: true });

	const stage = filter(F.calls, (c) => c[1] == 'stage')[0][2];

	eq(stage.ubus_rpc_session, 'ha-sid');
	eq(stage.label, 'Home Assistant: Wi-Fi Visitors on');
	eq(stage.ops, [{ op: 'set', config: 'wireless', section: 'guest_radio1', values: { disabled: '' } }]);
	eq(filter(F.calls, (c) => c[1] == 'grant')[0][2].objects, [['wireless', 'read'], ['wireless', 'write']]);
	eq(filter(F.calls, (c) => c[1] == 'apply')[0][2].timeout, 60);
	ok(F.kept && !F.reverted, 'kept');
	eq(calls(F, 'session'), ['create', 'grant', 'destroy']);
	ok(length(filter(F.pubs, (p) => p.topic == 'orbo/orbo_aabbcc001122/state')), 'new state published');
});

test('runner: broker gone after the change: never kept, reverted before the timer ends', () => {
	const F = router({ commands: '1' });
	const conn = { call: F.call, error: () => null };

	apply_flow(F, () => [{ id: 'lan', status: 'ok' }]);
	F.broker_down = true;
	runner.command(conn, H.settings(F.uciconf.orbo.homeassistant), { kind: 'wifi', section: 'default_radio0', on: false });
	ok(!F.kept && F.reverted, 'reverted');
	eq(calls(F, 'session')[-1], 'destroy');
});

test('runner: pause goes through orbo.parental with its own session; a conflict changes nothing', () => {
	let F = router({ commands: '1' });
	let conn = { call: F.call, error: () => null };

	apply_flow(F, () => []);
	runner.command(conn, H.settings(F.uciconf.orbo.homeassistant), { kind: 'pause', mac: '3C:22:FB:90:11:AE', on: true });

	const p = filter(F.calls, (c) => c[0] == 'orbo.parental' && c[1] == 'pause')[0][2];

	eq([p.mac, p.ubus_rpc_session], ['3C:22:FB:90:11:AE', 'ha-sid']);
	eq(filter(F.calls, (c) => c[1] == 'grant')[0][2].objects, [['orbo_parental', 'read'], ['orbo_parental', 'write']]);
	ok(F.kept);

	F = router({ commands: '1' });
	conn = { call: F.call, error: () => null };
	apply_flow(F, () => [], { conflict: true });
	runner.command(conn, H.settings(F.uciconf.orbo.homeassistant), { kind: 'wifi', section: 'default_radio0', on: false });
	ok(!F.kept && !F.reverted, 'nothing to keep');
	eq(calls(F, 'orbo.apply'), ['stage', 'apply'], 'no status poll');
	eq(calls(F, 'session')[-1], 'destroy');
});

test('runner: restart says offline first', () => {
	const F = router({ commands: '1' });

	runner.command({ call: F.call, error: () => null }, H.settings(F.uciconf.orbo.homeassistant), { kind: 'reboot' });
	eq([F.pubs[0].topic, F.pubs[0].body], ['orbo/orbo_aabbcc001122/status', 'offline']);
	eq(F.calls[-1], ['system', 'reboot', {}]);
});

done();
