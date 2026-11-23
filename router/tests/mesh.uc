#!/usr/bin/ucode
// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Runs on the router (QEMU image, orbo installed): `ucode /path/to/mesh.uc`, exit 0 = pass.
// Takes about 30 s.
//
// orbo.mesh (#30), main-router side, against the real rpcd, uhttpd and safe apply. The VM has no
// radio, so a 5 GHz wifi-device section is added to UCI for the test (netifd cannot bring it up;
// only the config is checked). A real two-node mesh is tested on hardware (#70).
//   1. createPairing stages the 802.11s backhaul (label "Mesh backhaul"), apply + keep commits it
//   2. the pairing call works from rpcd's unauthenticated session over /ubus and nothing else does
//   3. right code → paired, single use; 5 wrong codes → cancelled; expired; cancel

import * as ubus from 'ubus';
import { cursor } from 'uci';
import { popen, writefile, readfile, unlink, stat, access } from 'fs';

const ANON = '00000000000000000000000000000000';
const PAIRING = '/var/run/orbo/pairing.json';
const RADIO = 'orbotest5g';

const conn = ubus.connect();
let failures = 0;

function check(name, cond, detail) {
	printf('%s %s%s\n', cond ? 'ok  ' : 'FAIL', name, (!cond && detail != null) ? sprintf(' — %J', detail) : '');
	if (!cond) failures++;
	return cond;
}

function session() {
	const s = conn.call('session', 'create', { timeout: 300 });
	const sid = s.ubus_rpc_session;
	const objects = [];

	for (let c in ['dhcp', 'firewall', 'mwan3', 'network', 'orbo', 'system', 'wireless'])
		push(objects, [c, 'read'], [c, 'write']);

	conn.call('session', 'grant', { ubus_rpc_session: sid, scope: 'uci', objects });
	conn.call('session', 'grant', { ubus_rpc_session: sid, scope: 'ubus', objects: [['orbo.apply', '*'], ['orbo.mesh', '*']] });
	return sid;
}

function mesh(sid, method, args) {
	return conn.call('orbo.mesh', method, { ...(args ?? {}), ubus_rpc_session: sid });
}

function apply(sid, method, args) {
	return conn.call('orbo.apply', method, { ...(args ?? {}), ubus_rpc_session: sid });
}

/** JSON-RPC to Orbo's uhttpd /ubus, as a node (or a browser) would. */
function rpc(url, sid, object, method, args) {
	const body = sprintf('%J', { jsonrpc: '2.0', id: 1, method: 'call', params: [sid, object, method, args ?? {}] });

	writefile('/tmp/orbo-mesh-req.json', body);

	const p = popen(`uclient-fetch -q -T 8 -O - --no-check-certificate --header 'Content-Type: application/json' --post-file /tmp/orbo-mesh-req.json ${url} 2>/dev/null`, 'r');
	const out = p.read('all');

	p.close();
	unlink('/tmp/orbo-mesh-req.json');

	try { return json(out); } catch (e) { return out; }
}

const http = (sid, o, m, a) => rpc('http://127.0.0.1:8888/ubus', sid, o, m, a);
const https = (sid, o, m, a) => rpc('https://127.0.0.1:8889/ubus', sid, o, m, a);

function pairing_file() {
	try { return json(readfile(PAIRING)); } catch (e) { return null; }
}

/* ── setup: a pretend 5 GHz radio ────────────────────────────────────── */

const had_wireless = !!access('/etc/config/wireless');

if (!had_wireless)
	writefile('/etc/config/wireless', '');

let c = cursor();

c.set('wireless', RADIO, 'wifi-device');
c.set('wireless', RADIO, 'type', 'mac80211');
c.set('wireless', RADIO, 'band', '5g');
c.set('wireless', RADIO, 'channel', '36');
c.set('wireless', RADIO, 'disabled', '1');
c.commit('wireless');

const A = session();

/* 1. backhaul staged and applied ────────────────────────────────────── */

let p = mesh(A, 'createPairing');
check('createPairing: waiting', p?.state == 'waiting' && p?.seconds_left >= 599 && p?.seconds_left <= 600, p);
check('createPairing: 6 digits', match(p?.code ?? '', /^[0-9]{6}$/) != null);

const st = stat(PAIRING);
check('pairing.json is 0600', st != null && (st.mode & 0777) == 0600, st?.mode);

const pf = pairing_file();
check('mesh id orbo-<hostname>-<hex>', match(pf?.mesh_id ?? '', /^orbo-[a-z0-9-]+-[0-9a-f]{4}$/) != null, pf?.mesh_id);

let s = apply(A, 'status');
check('backhaul staged', s?.state == 'staged' && s?.changes > 0, s);

const diff = apply(A, 'diff');
check('labelled "Mesh backhaul"', length(filter(diff?.changes ?? [], (x) => x.label == 'Mesh backhaul')) > 0, diff);

s = apply(A, 'apply', { timeout: 30 });
check('apply: confirming', s?.state == 'confirming', s);
s = apply(A, 'keep');
check('keep', s?.state == 'idle' && s?.last?.outcome == 'kept', s);

c = cursor();
check('wireless.mesh0 committed as 802.11s', c.get('wireless', 'mesh0') == 'wifi-iface' && c.get('wireless', 'mesh0', 'mode') == 'mesh'
	&& c.get('wireless', 'mesh0', 'device') == RADIO && c.get('wireless', 'mesh0', 'network') == 'lan', c.get_all('wireless', 'mesh0'));
check('mesh0: mesh id and SAE key from the pairing', c.get('wireless', 'mesh0', 'mesh_id') == pf?.mesh_id
	&& c.get('wireless', 'mesh0', 'encryption') == 'sae' && c.get('wireless', 'mesh0', 'key') == pf?.mesh_key && length(pf?.mesh_key ?? '') == 32);
check('radio turned on', c.get('wireless', RADIO, 'disabled') == '0');

p = mesh(A, 'createPairing');
check('second createPairing: new code', p?.state == 'waiting');
check('second createPairing: same mesh, nothing staged', pairing_file()?.mesh_id == pf.mesh_id && apply(A, 'status')?.changes == 0);

/* 2. ACL: the unauthenticated session may call `pair` and nothing else ── */

const access_ = (fn) => conn.call('session', 'access', { ubus_rpc_session: ANON, scope: 'ubus', object: 'orbo.mesh', function: fn })?.access === true;

check('unauthenticated: orbo.mesh pair allowed', access_('pair'));
for (let fn in ['createPairing', 'pairing', 'cancelPairing', 'scan', 'join'])
	check(`unauthenticated: orbo.mesh ${fn} denied`, !access_(fn));
check('unauthenticated: orbo.apply stage denied',
	conn.call('session', 'access', { ubus_rpc_session: ANON, scope: 'ubus', object: 'orbo.apply', function: 'stage' })?.access !== true);

let h = http(ANON, 'orbo.mesh', 'pairing', {});
check('over /ubus without login: pairing → access denied', h?.error?.code == -32002 && h?.result == null, h);

/* 3. pairing lifecycle through /ubus ────────────────────────────────── */

const code = mesh(A, 'pairing')?.code;
const wrong = code == '000000' ? '111111' : '000000';

h = http(ANON, 'orbo.mesh', 'pair', { mesh_id: pf.mesh_id, code: wrong });
check('wrong code → [2, rejected]', h?.result?.[0] == 2 && h?.result?.[1]?.error?.fields?.code == 'rejected', h);
check('the reply carries no secret', index(sprintf('%J', h), code) < 0 && index(sprintf('%J', h), pf.mesh_key) < 0);

h = http(ANON, 'orbo.mesh', 'pair', { mesh_id: 'orbo-elsewhere-0000', code });
check('other mesh id → mesh_id not-found', h?.result?.[1]?.error?.fields?.mesh_id == 'not-found', h);

sleep(2100);
h = https(ANON, 'orbo.mesh', 'pair', { mesh_id: pf.mesh_id, code, node: { hostname: 'upstairs', model: 'Orbo Test', mac: '02:00:00:00:00:42' } });
check('right code over HTTPS 8889 → payload', h?.result?.[0] == 0 && h?.result?.[1]?.mesh_id == pf.mesh_id, h);
check('payload: mesh key, Wi-Fi, roaming', h?.result?.[1]?.mesh_key == pf.mesh_key && type(h?.result?.[1]?.wifi?.networks) == 'array'
	&& type(h?.result?.[1]?.wifi?.roaming) == 'object');

p = mesh(A, 'pairing');
check('pairing: paired with the node', p?.state == 'paired' && p?.node?.hostname == 'upstairs' && p?.node?.mac == '02:00:00:00:00:42', p);

h = http(ANON, 'orbo.mesh', 'pair', { mesh_id: pf.mesh_id, code });
check('single use: the code is spent', h?.result?.[1]?.error?.fields?.code == 'rejected', h);

// Lockout
p = mesh(A, 'createPairing');

const code2 = p.code, wrong2 = code2 == '000000' ? '111111' : '000000';

for (let i = 0; i < 5; i++) {
	h = http(ANON, 'orbo.mesh', 'pair', { mesh_id: pf.mesh_id, code: wrong2 });
	sleep(2100);
}

check('5 wrong codes cancel the pairing', mesh(A, 'pairing') == null && conn.error() != null);
h = http(ANON, 'orbo.mesh', 'pair', { mesh_id: pf.mesh_id, code: code2 });
check('and the right code is refused afterwards', h?.result?.[1]?.error?.fields?.code == 'rejected', h);

// Expiry (pretend 601 s went by: the plugin decides on the monotonic clock in the file)
p = mesh(A, 'createPairing');

const f = pairing_file();

f.t0 -= 601;
writefile(PAIRING, sprintf('%J', f));
p = mesh(A, 'pairing');
check('after 600 s: expired', p?.state == 'expired' && p?.seconds_left == 0, p);
h = http(ANON, 'orbo.mesh', 'pair', { mesh_id: pf.mesh_id, code: f.code });
check('expired code → expired', h?.result?.[1]?.error?.fields?.code == 'expired', h);

check('cancelPairing', mesh(A, 'cancelPairing') != null && mesh(A, 'pairing') == null);
check('pairing.json removed', !access(PAIRING));

/* ── cleanup ─────────────────────────────────────────────────────────── */

conn.call('session', 'destroy', { ubus_rpc_session: A });
c = cursor();
c.delete('wireless', 'mesh0');
c.delete('wireless', RADIO);
c.commit('wireless');

if (!had_wireless)
	unlink('/etc/config/wireless');

printf('%s\n', failures ? `${failures} failure(s)` : 'all passed');
exit(failures ? 1 : 0);
