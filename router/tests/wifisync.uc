#!/usr/bin/ucode
// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Runs on the router (QEMU image, orbo installed): `ucode /path/to/wifisync.uc`, exit 0 = pass.
//
// Wi-Fi sync of access points (#354) against the real rpcd and uhttpd: an access point's request without a
// session on 8888 and 8889, the refusals, the access point's job asking this same router (it is made both
// ends: the settings are then already the same), and the unattended safe apply that keeps or undoes a change.
// The image has no radio: the Wi-Fi itself needs two real routers (#69).

import * as ubus from 'ubus';
import { cursor } from 'uci';
import { popen, readfile, writefile, unlink, stat } from 'fs';
import * as S from 'orbo.wifisync';
import { safe_apply } from 'orbo.unattended';

const conn = ubus.connect(null, 60);
const NULL_SID = '00000000000000000000000000000000';
const PASSWORD = 'maple-harbor-7319';
let failures = 0;

function check(name, cond, detail) {
	printf('%s %s%s\n', cond ? 'ok  ' : 'FAIL', name, (!cond && detail != null) ? sprintf(' — %J', detail) : '');
	if (!cond) failures++;
	return cond;
}

function post(url, method, args) {
	writefile('/tmp/orbo-ws-req.json', sprintf('%J', { jsonrpc: '2.0', id: 1, method: 'call', params: [NULL_SID, 'orbo.wifisync', method, args] }));
	const p = popen(`uclient-fetch -q -T 10 --no-check-certificate -O - --header='Content-Type: application/json' --post-file=/tmp/orbo-ws-req.json ${url} 2>/dev/null`, 'r');
	const out = p.read('all');
	p.close();
	unlink('/tmp/orbo-ws-req.json');
	try { return json(out); } catch (e) { return out; }
}

const call = (object, method, args) => conn.call(object, method, args ?? {});
const HTTP = 'http://127.0.0.1:8888/ubus', HTTPS = 'https://127.0.0.1:8889/ubus';

/* ── two radios without hardware, put back at the end ────────────────── */

const wireless = readfile('/etc/config/wireless'), orbo = readfile('/etc/config/orbo'), keys_before = readfile(S.FILE);

writefile('/etc/config/wireless', `
config wifi-device 'orbows0'
	option type 'mac80211'
	option band '2g'
	option path 'platform/orbo-no-such-device'

config wifi-iface 'lan_2g'
	option device 'orbows0'
	option mode 'ap'
	option network 'lan'
	option ssid 'Orbo Test'
	option encryption 'sae-mixed'
	option key '${PASSWORD}'
`);

/* ── main router ─────────────────────────────────────────────────────── */

const added = call('orbo.wifisync', 'addPeer', { name: 'QEMU access point' });
const link = S.decode_code(added?.code);

check('addPeer gives a code', link != null, added ?? conn.error());
check('the code has this router and its ports', link?.http == 8888 && link?.https == 8889, link ? { ...link, key: null } : null);
check('the keys are root only', (stat(S.FILE)?.mode & 0077) == 0, stat(S.FILE)?.mode);

const t0 = clock(true);
const N = '00112233445566778899aabbccddeeff';
let req = S.seal_request(link, N, { state: 'pending' });
let h = post(HTTP, 'pull', req);
const t1 = clock(true);
let rep = h?.result?.[0] == 0 ? S.open_reply(link, req, h.result[1]) : null;

printf('     a full request took %d ms\n', (t1[0] - t0[0]) * 1000 + (t1[1] - t0[1]) / 1000000);
check('pull without a session over HTTP', rep?.wifi?.n?.lan?.['2g']?.p == PASSWORD, h);
check('the reply shows no password', index(sprintf('%J', h), PASSWORD) < 0);

const STA = { mac: '02:00:00:00:00:01', band: '2g', ssid: 'Orbo Test', signal: -60, rx: 100, tx: 100, idle: 10 };

req = S.seal_request(link, N, { state: 'ok', rev: rep?.rev, token: rep?.token }, S.pack_devices([STA]));
h = post(HTTPS, 'pull', req);
rep = h?.result?.[0] == 0 ? S.open_reply(link, req, h.result[1]) : null;
check('pull over HTTPS: nothing new, no settings sent', rep?.rev != null && rep.wifi == null, rep ?? h);
check('up to date in status', call('orbo.wifisync', 'status')?.peers?.[0]?.state == 'ok', call('orbo.wifisync', 'status'));

// Wi-Fi quality (#355): the access point's devices reach the sampler, then `orbo.wifi quality`.
let dev = null;

// (cron may be sampling right now: a run that finds the lock skips its turn.)
for (let i = 0; i < 5 && !dev; i++) {
	if (i)
		sleep(1000);

	const p = popen('/usr/libexec/orbo-wifiquality sample', 'r');

	p.read('all');
	p.close();
	dev = call('orbo.wifi', 'quality', { mac: STA.mac })?.device;
}

check('a device of the access point is known here', dev?.link?.ap == 'QEMU access point' && dev?.signal == -60, dev);

// Channel plan (#356): asked on the main router, the access point's answer, an order and its result.
check('no plan before it is asked for', length(call('orbo.wifisync', 'plan')?.routers ?? [1]) == 0, call('orbo.wifisync', 'plan'));

let plan = call('orbo.wifisync', 'planLook');

check('planLook waits for the access point', plan?.waiting === true && plan?.routers?.[1]?.state == 'waiting', plan ?? conn.error());

const exchange = (extra) => {
	const q = S.seal_request(link, N, { state: 'ok', rev: rep?.rev, token: rep?.token }, S.pack([STA], extra));
	const a = post(HTTP, 'pull', q);

	rep = a?.result?.[0] == 0 ? S.open_reply(link, q, a.result[1]) : null;

	return rep;
};
const RADIO = { radio: 'radio0', band: '5g', channel: 36, width: 80, widths: [20, 40, 80], chans: [[36, 80], [40, 80], [44, 80], [48, 80]], powers: [14, 20], own: ['02:00:00:00:00:02'], nets: [], power: 20, age: 1 };
const asked = exchange()?.look;

check('the access point is asked to look around', type(asked) == 'string', rep);
exchange({ report: { ask: asked, radios: [RADIO] } });
plan = call('orbo.wifisync', 'plan');
check('its radios are in the plan', plan?.waiting === false && plan?.routers?.[1]?.radios?.[0]?.channel == 36, plan);
check('a channel its driver does not list is refused', call('orbo.wifisync', 'planSend', { id: link.id, radios: [{ radio: 'radio0', channel: 100, width: 80 }] })?.routers == null);
plan = call('orbo.wifisync', 'planSend', { id: link.id, radios: [{ radio: 'radio0', channel: 44, width: 40 }] });
check('planSend', plan?.routers?.[1]?.order == 'sent', plan ?? conn.error());

const order = exchange()?.plan;

check('the order reaches the access point', order?.radios?.[0]?.channel == 44, rep);
exchange({ order: { id: order?.id, state: 'ok' } });
plan = call('orbo.wifisync', 'plan');
check('and its result comes back', plan?.routers?.[1]?.order == 'ok', plan);
check('the job\'s survey answers', type(call('orbo.wifi', 'survey', { scan: false })?.radios) == 'array');

h = post(HTTP, 'pull', { ...req, mac: replace(req.mac, /^./, substr(req.mac, 0, 1) == '0' ? '1' : '0') });
check('a bad mac is refused', h?.result?.[0] == 6, h);
h = post(HTTP, 'pull', {});
check('an empty request is refused', h?.result?.[0] == 6, h);

for (let m in ['status', 'addPeer', 'join', 'plan', 'planLook', 'planSend']) {
	h = post(HTTP, m, {});
	check(`${m} needs a sign-in`, h?.error != null && h?.result == null, h);
}

/* ── access point: its job, asking this same router ──────────────────── */

const c = cursor();

c.set('orbo', 'mesh', 'mesh');
c.set('orbo', 'mesh', 'role', 'ap');
c.commit('orbo');

const local = S.encode_code({ ...link, address: '127.0.0.1' });
const joined = call('orbo.wifisync', 'join', { code: local });

check('join on an access point', joined?.role == 'follower' && joined?.link?.address == '127.0.0.1', joined ?? conn.error());

let st = null;

for (let i = 0; i < 30; i++) {
	st = call('orbo.wifisync', 'status')?.link;

	if (st?.state == 'ok')
		break;

	sleep(1000);
}

check('the job synced with the main router', st?.state == 'ok' && st?.synced > 0, st);
check('no request left behind', stat('/var/run/orbo/wifisync.req') == null);
check('leave', call('orbo.wifisync', 'leave')?.link == null);

/* ── unattended safe apply ───────────────────────────────────────────── */

const change = (ssid) => (sid) => call('orbo.apply', 'stage', {
	ubus_rpc_session: sid, label: S.LABEL, ops: [{ op: 'set', config: 'wireless', section: 'lan_2g', values: { ssid } }],
}) != null;
const ssid = () => cursor().get('wireless', 'lan_2g', 'ssid');

let r = safe_apply(call, ['wireless'], change('Orbo Kept'), () => true, 60);

check('kept when the proof holds', r == 'kept' && ssid() == 'Orbo Kept', [r, ssid()]);

r = safe_apply(call, ['wireless'], change('Orbo Undone'), () => false, 30);
check('undone when it does not', r in ['reverted', 'gone'] && ssid() == 'Orbo Kept', [r, ssid()]);

/* ── clean up ────────────────────────────────────────────────────────── */

if (wireless != null)
	writefile('/etc/config/wireless', wireless);
else
	unlink('/etc/config/wireless');

writefile('/etc/config/orbo', orbo);

if (keys_before != null)
	writefile(S.FILE, keys_before);
else
	unlink(S.FILE);

unlink(S.RUN);
unlink('/var/run/orbo/wifiplan.json');
unlink(`/tmp/orbo/wifiquality/ap-${link?.id}.json`);
unlink('/tmp/orbo/wifiquality/ring.json');

printf('%s\n', failures ? `${failures} failure(s)` : 'all passed');
exit(failures ? 1 : 0);
