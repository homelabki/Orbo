#!/usr/bin/ucode
// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Runs on the router (QEMU image, orbo installed): `ucode /path/to/wifi.uc`, exit 0 = pass.
//
// orbo.wifi (#45) against the real rpcd, netifd and iwinfo. The QEMU image has no radio, so this
// covers what can run without one: the object and its methods, the no-radio answer, argument
// errors (also through uhttpd's /ubus on 8888 with a session limited to orbo.wifi), a corrupt cache
// file, and a configured radio without hardware (netifd reports it down: skipped, never scanned,
// nothing cached). Scoring, the DFS guard and the 5-minute cache are unit-tested on the host
// against fixtures (router/tests/unit/wifi.test.uc, orbo-wifi.test.uc).

import * as ubus from 'ubus';
import { cursor } from 'uci';
import { popen, readfile, writefile, unlink } from 'fs';

const conn = ubus.connect();
const CACHE = '/var/run/orbo/wifi-scan.json';
const RADIO = 'orbotest0';
let failures = 0;

function check(name, cond, detail) {
	printf('%s %s%s\n', cond ? 'ok  ' : 'FAIL', name, (!cond && detail != null) ? sprintf(' — %J', detail) : '');
	if (!cond) failures++;
	return cond;
}

function api(method, args) {
	return conn.call('orbo.wifi', method, args ?? {});
}

/** [status, body] of a call that may fail, through the local ubus connection. */
function api_rc(method, args) {
	const r = conn.call('orbo.wifi', method, args ?? {});
	return [conn.error(true) ?? 0, r];
}

function http_call(sid, object, method, args) {
	const body = sprintf('%J', { jsonrpc: '2.0', id: 1, method: 'call', params: [sid, object, method, args] });
	writefile('/tmp/orbo-wifi-req.json', body);
	const p = popen("uclient-fetch -q -O - --header 'Content-Type: application/json' --post-file /tmp/orbo-wifi-req.json http://127.0.0.1:8888/ubus 2>/dev/null", 'r');
	const out = p.read('all');
	p.close();
	unlink('/tmp/orbo-wifi-req.json');
	try { return json(out); } catch (e) { return out; }
}

function wireless() {
	return conn.call('network.wireless', 'status', {}) ?? {};
}

/* ── the object ──────────────────────────────────────────────────────── */

// ucode 85922056's conn.list(path) answers [ { method: { arg: type } } ].
const listed = conn.list('orbo.wifi');
const sig = type(listed) == 'array' ? listed[0] : listed;
check('orbo.wifi is registered with scan and advise', sig?.scan != null && sig?.advise != null, listed ?? conn.error());

/* ── no radio ────────────────────────────────────────────────────────── */

const radios0 = keys(wireless());
check('the QEMU image has no radio', length(radios0) == 0, radios0);

let r = api('scan');
check('scan without radios: empty list', type(r?.radios) == 'array' && length(r.radios) == 0, r);
r = api('advise');
check('advise without radios: empty list', type(r?.radios) == 'array' && length(r.radios) == 0, r);
r = api('scan', { force: true });
check('force without radios: empty list', length(r?.radios ?? [1]) == 0, r);
check('nothing cached without radios', readfile(CACHE) == null || length(keys(json(readfile(CACHE)))) == 0);

/* ── arguments ───────────────────────────────────────────────────────── */

let x = api_rc('scan', { radio: 'radio9' });
check('unknown radio: not-found (status 4)', x[0] == 4, x);
x = api_rc('advise', { radio: 'radio0;reboot' });
check('bad radio name: invalid (status 2)', x[0] == 2, x);

/* ── through /ubus with a session limited to orbo.wifi ──────────────── */

const s = conn.call('session', 'create', { timeout: 120 });
const sid = s?.ubus_rpc_session;

conn.call('session', 'grant', { ubus_rpc_session: sid, scope: 'ubus', objects: [['orbo.wifi', 'scan'], ['orbo.wifi', 'advise']] });

let h = http_call(sid, 'orbo.wifi', 'scan', {});
check('over /ubus: scan answers through a deferred reply', h?.result?.[0] == 0 && type(h?.result?.[1]?.radios) == 'array', h);
h = http_call(sid, 'orbo.wifi', 'advise', { radio: 'radio9' });
check('over /ubus: not-found carries the error body',
	h?.result?.[0] == 4 && h?.result?.[1]?.error?.kind == 'not-found' && h?.result?.[1]?.error?.fields?.radio == 'not-found', h);
h = http_call(sid, 'iwinfo', 'scan', { device: 'phy0-ap0' });
check('over /ubus: raw iwinfo scan is not granted', h?.error?.code == -32002 || h?.result?.[0] == 6, h);

conn.call('session', 'destroy', { ubus_rpc_session: sid });

/* ── corrupt cache file ──────────────────────────────────────────────── */

system('mkdir -p /var/run/orbo');
writefile(CACHE, '{ not json');
r = api('scan');
check('a corrupt cache file is ignored', type(r?.radios) == 'array', r);
unlink(CACHE);

/* ── a configured radio without hardware ────────────────────────────── */

// Without radios there may be no /etc/config/wireless at all.
const had_config = readfile('/etc/config/wireless') != null;

if (!had_config)
	writefile('/etc/config/wireless', '');

const uci = cursor();

uci.set('wireless', RADIO, 'wifi-device');
uci.set('wireless', RADIO, 'type', 'mac80211');
uci.set('wireless', RADIO, 'path', 'platform/orbo-test-no-such-device');
uci.set('wireless', RADIO, 'band', '5g');
uci.set('wireless', RADIO, 'channel', '100');
uci.set('wireless', RADIO, 'htmode', 'HE80');
uci.set('wireless', `${RADIO}_ap`, 'wifi-iface');
uci.set('wireless', `${RADIO}_ap`, 'device', RADIO);
uci.set('wireless', `${RADIO}_ap`, 'mode', 'ap');
uci.set('wireless', `${RADIO}_ap`, 'ssid', 'orbo-test');
uci.set('wireless', `${RADIO}_ap`, 'encryption', 'none');
uci.commit('wireless');
conn.call('network', 'reload', {});

let seen = false;

for (let i = 0; i < 10 && !seen; i++) {
	seen = wireless()[RADIO] != null;

	if (!seen)
		sleep(1000);
}

if (seen) {
	r = api('scan', { radio: RADIO, force: true });

	const v = r?.radios?.[0];

	check('radio without hardware: skipped, never scanned',
		v?.radio == RADIO && v?.skipped in ['down', 'no-interface', 'no-info'] && length(v?.results ?? [1]) == 0 && !v?.scanned_at, r);

	r = api('advise', { radio: RADIO });
	check('advise on it: no recommendation', length(r?.radios?.[0]?.channels ?? [1]) == 0 && r?.radios?.[0]?.action == null, r);
	check('nothing cached for it', readfile(CACHE) == null || json(readfile(CACHE))[RADIO] == null);
}
else {
	printf('ok   (netifd does not list a radio without its driver here: down path covered by unit tests)\n');
}

uci.delete('wireless', `${RADIO}_ap`);
uci.delete('wireless', RADIO);
uci.commit('wireless');

if (!had_config)
	unlink('/etc/config/wireless');

conn.call('network', 'reload', {});

let gone = false;

for (let i = 0; i < 10 && !gone; i++) {
	gone = wireless()[RADIO] == null;

	if (!gone)
		sleep(1000);
}

check('test radio removed', gone);

// Wi-Fi quality per device (#355): the sampler runs (no Wi-Fi here: nothing kept) and the method answers.
const run = popen('/usr/libexec/orbo-wifiquality sample 2>&1', 'r');
const said = run.read('all');

check('the quality sampler runs without a word', run.close() == 0 && !length(said), said);

const q = api('quality', {});

check('quality answers', q?.step == 300 && type(q?.devices) == 'array', q);
check('quality of an unknown device', 'device' in api('quality', { mac: '02:00:00:00:00:01' }) && api('quality', { mac: '02:00:00:00:00:01' }).device == null);

printf('%s\n', failures ? `${failures} failure(s)` : 'all passed');
exit(failures ? 1 : 0);
