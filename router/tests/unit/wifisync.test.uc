// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Wi-Fi sync of access points (#354): HMAC and the messages, the code, the settings and their ops
// (router/lib/orbo/wifisync.uc), the plugin (router/ucode/orbo-wifisync.uc), and the access point's job
// (router/libexec/orbo-wifisync) against a main router running the real plugin, on two fake routers.

'use strict';

import { test, eq, ok, done } from 't';
import { make } from 'fakerpcd';
import * as S from 'orbo.wifisync';
import * as A from 'orbo.apupdate'; // access point updates (#394)
import * as U from 'orbo.uciops';

for (let k, v in {
	UBUS_STATUS_OK: 0, UBUS_STATUS_INVALID_COMMAND: 1, UBUS_STATUS_INVALID_ARGUMENT: 2,
	UBUS_STATUS_METHOD_NOT_FOUND: 3, UBUS_STATUS_NOT_FOUND: 4, UBUS_STATUS_NO_DATA: 5,
	UBUS_STATUS_PERMISSION_DENIED: 6, UBUS_STATUS_TIMEOUT: 7, UBUS_STATUS_NOT_SUPPORTED: 8,
	UBUS_STATUS_UNKNOWN_ERROR: 9, UBUS_STATUS_CONNECTION_FAILED: 10,
})
	global[k] = v;

const here = sourcepath(0, true);
const copy = (v) => json(sprintf('%J', v));

/* ── messages ────────────────────────────────────────────────────────── */

test('hmac: RFC 4231 vectors', () => {
	eq(hexenc(S.hmac(hexdec('0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b'), 'Hi There')), 'b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7');
	eq(hexenc(S.hmac('Jefe', 'what do ya want for nothing?')), '5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843');

	let k = '';

	for (let i = 0; i < 131; i++)
		k += chr(0xaa);

	eq(hexenc(S.hmac(k, 'Test Using Larger Than Block-Size Key - Hash Key First')), '60e431591ee0b67f0d8a26aacbf5b77f8e0bc6213728c5140546040f0ee37f54');
});

const hex = (c, n) => join('', map(split(sprintf('%' + n + 's', ''), ''), () => c));
const KEY = hex('a1', 32), OTHER = hex('b2', 32);
const LINK = { id: '0123456789abcdef', key: KEY, address: '192.168.1.1', http: 8888, https: 8889, name: 'Orbo Home' };
const N1 = hex('11', 16), N2 = hex('22', 16), N3 = hex('33', 16), T1 = hex('44', 16), T2 = hex('55', 16);

test('request: opened with the same key only, untouched only', () => {
	const r = S.seal_request(LINK, N1, { state: 'ok', rev: T1, token: T2 });

	eq(S.open_request(KEY, r), { state: 'ok', rev: T1, token: T2 });
	eq(S.open_request(OTHER, r), null, 'another key');
	eq(S.open_request(KEY, { ...r, body: replace(r.body, 'ok', 'no') }), null, 'changed body');
	eq(S.open_request(KEY, { ...r, nonce: N2 }), null, 'changed nonce');
	eq(S.open_request(KEY, { ...r, mac: substr(r.mac, 0, 62) }), null, 'short mac');
	eq(S.open_request(KEY, { ...r, mac: null }), null);
	eq(S.open_request(KEY, {}), null);
	eq(S.open_request(KEY, S.seal_request(LINK, N1, { state: 'root' })), null, 'unknown state');
});

const STA = { mac: '3C:22:FB:90:11:AE', band: '5g', ssid: 'Orbo Home', signal: -60, rx: 400, tx: 600, idle: 20 };

test('request: the Wi-Fi devices are encrypted and covered by the mac', () => {
	const r = S.seal_request(LINK, N1, { state: 'ok' }, S.pack_devices([STA, { ...STA, mac: 'AA:BB:CC:DD:EE:FF', idle: 5 }]));

	eq(map(S.open_request(KEY, r).devices, (d) => d.mac), ['AA:BB:CC:DD:EE:FF', STA.mac]);
	eq(S.open_request(KEY, r).devices[1], STA);
	ok(index(hexdec(r.data), '3C:22') < 0 && index(r.body, '3C:22') < 0, 'not readable');
	eq(S.open_request(KEY, { ...r, data: '00' + substr(r.data, 2) }), null);
	eq(S.open_request(KEY, { ...r, data: '' }), null);
	eq(S.open_request(KEY, { ...r, data: 'zz' }), null);

	// Bytes moved from the data to the body: the length in the mac tells.
	eq(S.open_request(KEY, { ...r, body: r.body + chr(ord(hexdec(r.data), 0)), data: substr(r.data, 2) }), null);

	const many = map(split(sprintf('%99s', ''), ''), () => STA);

	eq(length(S.pack_devices(many)), 64);
	eq(S.unpack_devices([null, ['x'], [STA.mac, '9g', 'a', 1, 1, 1, 1], [STA.mac, '5g', 'a', '1', 1, 1, 1]]), []);
});

test('reply: encrypted, opened only as the answer to its own request', () => {
	const req = S.seal_request(LINK, N1, { state: 'pending' });
	const data = { token: T1, rev: T2, wifi: { n: { lan: { '2g': { p: 'maple-harbor-7319', s: 'Maison été' } } } } };
	const rep = S.seal_reply(KEY, req, N2, data);

	eq(S.open_reply(LINK, req, rep), data);
	ok(index(sprintf('%J', rep), 'maple') < 0 && index(hexdec(rep.data), 'maple') < 0, 'no password in clear');
	ok(S.seal_reply(KEY, req, N3, data).data != rep.data, 'another nonce, another keystream');

	const later = S.seal_request(LINK, N3, { state: 'pending' });

	eq(S.open_reply(LINK, later, rep), null, 'an old reply is refused');
	eq(S.open_reply({ ...LINK, key: OTHER }, req, rep), null, 'another key');
	eq(S.open_reply(LINK, req, { ...rep, data: '00' + substr(rep.data, 2) }), null, 'changed data');
	eq(S.open_reply(LINK, req, { ...rep, nonce: N3 }), null);
	eq(S.open_reply(LINK, req, null), null);
	eq(S.open_reply(LINK, req, { ...rep, data: 'zz' }), null);
});

test('fingerprint: depends on the key, so it says nothing about the password', () => {
	const d = S.digest_of({ a: 1 });

	ok(S.rev_of(KEY, d) != S.rev_of(OTHER, d));
	ok(S.rev_of(KEY, d) != S.rev_of(KEY, S.digest_of({ a: 2 })));
	ok(S.rev_of(KEY, d) != substr(hexenc(d), 0, 32));
});

test('code: round trip and refusals; addresses to try', () => {
	eq(S.decode_code(' ' + S.encode_code(LINK) + '\n'), LINK);

	const raw = (o) => 'ORBOW1-' + b64enc(sprintf('%J', o));
	const good = { v: 1, i: LINK.id, k: KEY, a: '192.168.1.1', p: 8888 };

	eq(S.decode_code(raw(good)), { id: LINK.id, key: KEY, address: '192.168.1.1', http: 8888 });

	for (let bad in [{ v: 2 }, { i: 'x' }, { k: 'abcd' }, { a: '$(reboot)' }, { p: 0 }, { p: '8888' }])
		eq(S.decode_code(raw({ ...good, ...bad })), null, sprintf('%J', bad));

	for (let bad in [null, '', 'ORBO1-abc', 'ORBOW1-%%%', 'ORBOW1-'])
		eq(S.decode_code(bad), null);

	eq(S.urls(LINK, '192.168.1.1'), ['http://192.168.1.1:8888/ubus', 'https://192.168.1.1:8889/ubus']);
	eq(S.urls({ ...LINK, https: null }, '10.0.0.1'), ['http://192.168.1.1:8888/ubus', 'http://10.0.0.1:8888/ubus']);
	eq(length(S.urls(LINK, "1.1.1.1'; reboot")), 2);
});

/* ── settings ────────────────────────────────────────────────────────── */

const ap = (device, network, ssid, key, extra) => ({
	'.type': 'wifi-iface', device, mode: 'ap', network, ssid, encryption: key ? 'sae-mixed' : 'none', ...(key ? { key } : {}), ...(extra ?? {}),
});

function index_sections(c) {
	const out = {};

	for (let config, secs in c) {
		let i = 0;

		out[config] = {};

		for (let n, s in secs)
			out[config][n] = { ...s, '.name': n, '.index': i++ };
	}

	return out;
}

const MAIN = {
	network: { lan: { '.type': 'interface', device: 'br-lan', proto: 'static', ipaddr: '192.168.1.1/24' } },
	wireless: {
		radio0: { '.type': 'wifi-device', band: '2g', channel: '6' },
		radio1: { '.type': 'wifi-device', band: '5g', channel: '36' },
		lan_2g: ap('radio0', 'lan', 'Orbo Home', 'maple-harbor-7319', { ieee80211r: '1', ieee80211k: '1', bss_transition: '1' }),
		lan_5g: ap('radio1', 'lan', 'Orbo Home', 'maple-harbor-7319', { ieee80211r: '1', ieee80211k: '1', bss_transition: '1' }),
		guest_2g: ap('radio0', 'guest', 'Visitors', null),
		iot_2g: ap('radio0', 'iot', 'Things', 'things-things', { disabled: '1', hidden: '1' }),
		orbo_mesh: { '.type': 'wifi-iface', device: 'radio1', mode: 'mesh', network: 'lan', key: 'mesh-secret' },
	},
	orbo: { main: { '.type': 'orbo' } },
	system: { sys: { '.type': 'system', hostname: 'Orbo Home' } },
};

const AP = {
	network: { lan: { '.type': 'interface', device: 'br-lan', proto: 'static', ipaddr: '192.168.254.1/24' } },
	wireless: {
		wifi0: { '.type': 'wifi-device', band: '5g', channel: '149', txpower: '20', disabled: '1' },
		wifi1: { '.type': 'wifi-device', band: '2g', channel: '11' },
		wifi2: { '.type': 'wifi-device', band: '6g', channel: '37' },
		lan_5g: ap('wifi0', 'lan', 'Old', 'old-password'),
		lan_2g: ap('wifi1', 'lan', 'Old', 'old-password'),
		guest_5g: ap('wifi0', 'guest', 'OldGuest', 'old-guest-pw'),
		extra: ap('wifi1', 'lan', 'Workshop', 'workshop-pw'),
	},
	orbo: { mesh: { '.type': 'mesh', role: 'ap', side: ['guest'] } },
	system: { sys: { '.type': 'system', hostname: 'AP' } },
};

const FULL = { ft: true, rrm: true, wnm: true, mesh: true };

function ops_of(cfg, d, wpad) {
	const b = U.builder(index_sections(cfg));

	S.sync_ops(b, d, wpad ?? FULL);

	return b.ops();
}

const sets = (ops) => {
	const out = {};

	for (let o in ops)
		out[o.section ?? `+${o.name}`] = o.values;

	return out;
};

test('settings sent: names, passwords, security, on or off and roaming; never the mesh key', () => {
	const d = S.settings_of(index_sections(MAIN));
	const home = { on: true, s: 'Orbo Home', e: 'sae-mixed', p: 'maple-harbor-7319', r: true, k: true, w: true };

	eq(d, {
		v: 1, b: ['2g', '5g'],
		n: {
			lan: { '2g': home, '5g': home },
			guest: { '2g': { on: true, s: 'Visitors', e: 'none' } },
			iot: { '2g': { on: false, s: 'Things', e: 'sae-mixed', p: 'things-things', h: true } },
		},
	});
	ok(S.valid_settings(d));
	eq(S.unsupported(d), []);

	const off = copy(MAIN);

	off.wireless.radio1.disabled = '1';
	eq(S.settings_of(index_sections(off)).n.lan['5g'].on, false, 'a radio turned off');

	const odd = copy(MAIN);

	odd.wireless.lan_2g.encryption = 'wpa2+ccmp';
	odd.wireless.lan_5g.key = 'short';

	const o = S.settings_of(index_sections(odd));

	eq(o.n.lan, { '2g': { x: 1 }, '5g': { x: 1 } });
	eq(S.unsupported(o), ['lan']);
	ok(S.valid_settings(o));
	eq(filter(keys(sets(ops_of(AP, o))), (n) => index(n, 'lan') >= 0), [], 'left alone on the access point');
});

test('settings received: refused when anything is odd', () => {
	const d = S.settings_of(index_sections(MAIN));

	for (let f in [
		(x) => { x.v = 2; }, (x) => { x.n.wan = {}; }, (x) => { x.n.lan['9g'] = x.n.lan['2g']; },
		(x) => { x.n.lan['2g'].e = 'wep'; }, (x) => { x.n.lan['2g'].s = "a\nb"; }, (x) => { x.n.lan['2g'].p = 'short'; },
		(x) => { x.b = ['7g']; }, (x) => { delete x.n; },
	]) {
		const x = copy(d);

		f(x);
		eq(S.valid_settings(x), false);
	}

	eq(S.valid_settings(null), false);
});

test('ops: Home on every band (WPA3 on 6 GHz), the carried networks, channels and other networks untouched', () => {
	const d = S.settings_of(index_sections(MAIN));
	const o = sets(ops_of(AP, d));

	eq(o.lan_2g, { ssid: 'Orbo Home', key: 'maple-harbor-7319', ieee80211r: '1', ft_over_ds: '0', ieee80211k: '1', bss_transition: '1' });
	eq(o.lan_5g, o.lan_2g);
	eq(o.wifi0, { disabled: '' }, 'the radio is turned on, its channel and power kept');
	eq([o['+lan_6g'].encryption, o['+lan_6g'].device, o['+lan_6g'].isolate], ['sae', 'wifi2', null]);
	eq(o.guest_5g, { disabled: '1' }, 'Guest is only on 2.4 GHz on the main router');
	eq([o['+guest_2g'].ssid, o['+guest_2g'].encryption, o['+guest_2g'].key, o['+guest_2g'].isolate], ['Visitors', 'none', null, '1']);
	eq(o.extra, null, 'a network of its own');
	eq(o['+iot_2g'], null, 'the cable does not bring Smart home');
	eq(o['+guest_6g'], null, 'no open network on 6 GHz');
});

test('ops: nothing once applied; roaming only as far as the wpad goes; off is off', () => {
	const d = S.settings_of(index_sections(MAIN));
	const after = copy(AP);

	for (let op in ops_of(AP, d)) {
		const s = after.wireless[op.section ?? op.name] ??= { '.type': op.type };

		for (let k, v in op.values)
			if (v == '') delete s[k]; else s[k] = v;
	}

	eq(ops_of(after, d), []);
	eq(sets(ops_of(AP, d, { ft: true, wnm: false })).lan_2g.bss_transition, null);
	eq(sets(ops_of(AP, d, {})).lan_2g.ieee80211r, null, 'unknown wpad: no 802.11r');

	const off = copy(MAIN);

	off.wireless.lan_2g.disabled = off.wireless.lan_5g.disabled = '1';
	eq(sets(ops_of(after, S.settings_of(index_sections(off)))), { lan_5g: { disabled: '1' }, lan_2g: { disabled: '1' }, lan_6g: { disabled: '1' } });
});

test('ops: a main router without Home Wi-Fi never turns this one off', () => {
	const wired = copy(MAIN);

	wired.wireless = {};
	eq(filter(keys(sets(ops_of(AP, S.settings_of(index_sections(wired))))), (n) => index(n, 'lan') >= 0), []);
	eq(S.add_errors(index_sections(wired), {}, 'Attic'), { wifi: 'not-found' });
});

test('retries: later and later, at once for other settings', () => {
	const run = {};

	ok(S.may_try(run, 'a', 0));
	S.note_failure(run, 'a', 1000);
	eq([S.may_try(run, 'a', 1599), S.may_try(run, 'a', 1600), S.may_try(run, 'b', 1001)], [false, true, true]);
	S.note_failure(run, 'a', 1600);
	eq(run.failed.until, 5200);
	S.note_failure(run, 'a', 5200);
	S.note_failure(run, 'a', 5200);
	eq(run.failed.until, 5200 + 86400);
	S.note_failure(run, 'b', 0);
	eq(run.failed.n, 1);
});

/* ── two routers ─────────────────────────────────────────────────────── */

let mono = 1000, seed = 0;

global.sleep = (ms) => { mono += ms / 1000; return true; };
global.clock = () => [int(mono), 0];
global.time = () => global.FAKE.wall;
global.ORBO_WIFISYNC_TEST = true;

function router(cfg) {
	const F = make();

	F.uciconf = { ...index_sections(copy(cfg)), uhttpd: { orbo: { '.type': 'uhttpd', listen_http: ['0.0.0.0:8888'], listen_https: ['0.0.0.0:8889'] } } };
	F.dirs = {};
	F.system = [];
	// channel plan (#356)
	F.surveys = [];
	F.deferred = { 'orbo.wifi': (method, args, cb) => { push(F.surveys, args.scan); cb(0, { radios: F.survey ?? [] }); } };

	return F;
}

global.system = (cmd) => { push(global.FAKE.system, cmd); return 0; };
global.FAKE = router(MAIN);

const api = loadfile(here + '/../../ucode/orbo-wifisync.uc')()['orbo.wifisync'];
const job = loadfile(here + '/../../libexec/orbo-wifisync')();

/** `fn()` on router `F`. */
function on(F, fn) {
	const was = global.FAKE;

	global.FAKE = F;
	// Other bytes for every call: ids, keys, nonces and tokens differ.
	seed++;
	F.files['/dev/urandom'] = sprintf('%08d%08d%08d%08d', seed, seed, seed, seed);

	const r = fn();

	global.FAKE = was;

	return r;
}

function call(F, method, args) {
	return on(F, () => {
		const out = [];
		const ret = api[method].call({ args: args ?? {}, reply: (data, code) => push(out, [code ?? 0, data]), defer: () => 'deferred' });

		F.flush();

		return type(ret) == 'object' ? [0, ret] : out[0];
	});
}

/** An access point whose requests reach `M` (M.down: they do not), with the safe apply of `F.checks`. */
function access_point(M, cfg) {
	const F = router(cfg ?? AP);

	F.requests = [];
	F.popen = (cmd) => {
		const url = match(cmd, /'(https?:[^']*)'/)?.[1];

		push(F.requests, url);

		if (M.down || !M.urls || !(url in M.urls))
			return { out: '', rc: 4 };

		const q = json(F.files['/var/run/orbo/wifisync.req']);

		eq(q.params[0], '00000000000000000000000000000000');
		ok(index(cmd, KEY) < 0 && index(cmd, 'password') < 0, 'nothing secret on the command line');
		F.last = q.params[3];

		const r = call(M, q.params[2], q.params[3]);

		return { out: sprintf('%J', { jsonrpc: '2.0', id: 1, result: r }), rc: 0 };
	};
	F.applied = [];
	F.call = (object, method, args) => {
		switch (`${object} ${method}`) {
		case 'orbo.mesh status': return { wpad: FULL };
		case 'network.interface.satellite status': return { route: [{ target: '0.0.0.0', mask: 0, nexthop: F.gateway ?? '192.168.1.1' }] };
		case 'network.wireless status': return F.wifi;
		case 'orbo.wifi survey': push(F.surveys, args.scan); return F.survey ? { radios: F.survey(F) } : null;
		case 'iwinfo assoclist': return { results: F.assoc };
		case 'session create': return { ubus_rpc_session: 'sync-sid' };
		case 'session grant': F.granted = args.objects; return {};
		case 'session destroy': return {};
		case 'orbo.apply stage': F.staged = args; return { state: 'staged' };
		case 'orbo.apply apply':
			if (F.busy)
				return null;

			F.before = copy(F.uciconf.wireless);
			F.t0 = mono;
			push(F.applied, F.staged);

			for (let op in F.staged.ops) {
				const n = op.section ?? op.name, s = F.uciconf.wireless[n] ??= { '.type': op.type, '.name': n, '.index': 99 };

				for (let k, v in op.values)
					if (v == '') delete s[k]; else s[k] = v;
			}

			if (F.on_apply)
				F.on_apply();

			return { state: 'confirming' };
		case 'orbo.apply status': return { state: 'confirming', seconds_left: 120 - (mono - F.t0), checks: [{ id: 'lan', status: 'ok' }] };
		case 'orbo.apply keep': F.kept = (F.kept ?? 0) + 1; return { state: 'idle' };
		case 'orbo.apply revert': F.uciconf.wireless = F.before; F.reverted = true; return { state: 'idle' };
		}

		die(`unexpected ${object} ${method}`);
	};

	return F;
}

function main_router() {
	const M = router(MAIN);

	M.urls = ['http://192.168.1.1:8888/ubus'];

	return M;
}

const peer = (M) => call(M, 'status')[1].peers[0];
const tick = (F, now) => on(F, () => job.tick(now));

function paired(name) {
	const M = main_router(), F = access_point(M);
	const r = call(M, 'addPeer', { name: name ?? 'Attic' })[1];

	eq(call(F, 'join', { code: r.code })[0], 0);

	return [M, F, r];
}

test('addPeer: a code each, the key in no other reply, refusals', () => {
	const M = main_router();
	const a = call(M, 'addPeer', { name: ' Attic ' })[1], b = call(M, 'addPeer', { name: 'Garden' })[1];
	const link = S.decode_code(a.code);

	eq([link.address, link.http, link.https, link.name], ['192.168.1.1', 8888, 8889, 'Orbo Home']);
	ok(link.key != S.decode_code(b.code).key && a.id != b.id);
	eq(map(b.status.peers, (p) => [p.name, p.state]), [['Attic', 'never'], ['Garden', 'never']]);
	ok(index(sprintf('%J', call(M, 'status')), link.key) < 0, 'no key in status');
	eq(M.perms['/etc/orbo/wifisync.json.tmp'], 0600);
	eq(call(M, 'addPeer', { name: 'Attic' })[1].error.fields, { name: 'exists' });
	eq(call(M, 'addPeer', { name: ' ' })[1].error.fields, { name: 'required' });
	eq(call(access_point(M), 'addPeer', { name: 'x' })[1].error.fields.role, 'not-allowed');
	eq(call(M, 'removePeer', { id: 'nope' })[0], 4);

	M.files['/dev/urandom'] = '';
	eq(on(M, () => { M.files['/dev/urandom'] = 'short'; const out = []; api.addPeer.call({ args: { name: 'x' }, reply: (d, c) => push(out, c) }); return out; }), [9], 'no key out of too few random bytes');
});

test('pull: everybody but the access points gets the same refusal, and nothing is written', () => {
	const M = main_router();
	const link = S.decode_code(call(M, 'addPeer', { name: 'Attic' })[1].code);
	const no = [6, { error: { kind: 'permission-denied', message: 'refused' } }];

	eq(call(M, 'pull', {}), no);
	eq(call(M, 'pull', { id: link.id }), no);
	eq(call(M, 'pull', S.seal_request({ ...link, key: OTHER }, N1, { state: 'ok' })), no);
	eq(call(M, 'pull', S.seal_request({ ...link, id: hex('ff', 8) }, N1, { state: 'ok' })), no);
	eq(M.files['/var/run/orbo/wifisync.json'], null);
	eq(call(M, 'pull', S.seal_request(link, N1, { state: 'ok' }))[0], 0);
});

test('first sync: applied through safe apply, kept, and up to date on the main router at once', () => {
	const r = paired(), M = r[0], F = r[1];

	eq(F.system, ['/usr/libexec/orbo-wifisync tick now </dev/null >/dev/null 2>&1 &']);
	eq(call(F, 'status')[1], { role: 'follower', link: { address: '192.168.1.1', state: 'pending', main: 'Orbo Home' } });
	tick(F, true);
	eq(F.uciconf.wireless.lan_5g.ssid, 'Orbo Home');
	eq([F.staged.label, F.granted], ['Wi-Fi from the main router', [['wireless', 'read'], ['wireless', 'write']]]);
	eq([F.kept, F.reverted], [1, null]);
	eq(peer(M).state, 'ok');

	const st = call(F, 'status')[1].link;

	eq([st.state, st.synced, st.error], ['ok', F.wall, null]);
	ok(index(sprintf('%J', call(F, 'status')), 'maple') < 0 && index(sprintf('%J', call(F, 'status')), S.decode_code(r[2].code).key) < 0);
	ok(!F.dirs['/var/run/orbo/wifisync.lock'], 'unlocked');
	eq(F.files['/var/run/orbo/wifisync.req'], null);

	F.requests = [];
	tick(F);
	eq([length(F.applied), length(F.requests)], [1, 1], 'nothing new: one request, no apply');
});

test('a new password follows; one waiting for Keep does not', () => {
	const r = paired(), M = r[0], F = r[1];

	tick(F, true);
	M.uciconf.wireless.lan_2g.key = M.uciconf.wireless.lan_5g.key = 'new-password-1';
	M.apply_sid = 'someone';
	tick(F);
	eq(length(F.applied), 1, 'still waiting on the main router');
	eq(call(F, 'status')[1].link.state, 'ok');

	M.apply_sid = null;
	eq(peer(M).state, 'pending');
	tick(F);
	eq([length(F.applied), F.uciconf.wireless.lan_2g.key, peer(M).state], [2, 'new-password-1', 'ok']);
});

test('Wi-Fi passwords (#392): in a file of its own on the access point, one revoked goes, an undone change leaves none', () => {
	const r = paired(), M = r[0], F = r[1], P = '/etc/orbo-wifi-00000000000000aa.psk';
	const files = () => filter(keys(F.files), (p) => index(p, '/etc/orbo-wifi-') == 0);
	const line = (id, pw) => `keyid=${id} 00:00:00:00:00:00 ${pw}\n`;

	for (let n in ['lan_2g', 'lan_5g']) {
		M.uciconf.wireless[n].encryption = 'psk2';
		M.uciconf.wireless[n].wpa_psk_file = P;
	}

	M.files[P] = line('00000001', 'emma-emma') + line('00000002', 'tom-tom-tom');
	tick(F, true);

	const first = F.uciconf.wireless.lan_5g.wpa_psk_file;

	eq([files(), F.files[first], F.uciconf.wireless.lan_2g.wpa_psk_file], [[first], M.files[P], first]);
	eq([F.modes[first], F.owners[first], peer(M).state], [0640, [0, 'network'], 'ok']);
	ok(index(sprintf('%J', F.staged), 'emma') < 0, 'not in the change');
	tick(F);
	eq(length(F.applied), 1, 'nothing new');

	M.files[P] = line('00000002', 'tom-tom-tom');
	tick(F);
	eq([length(F.applied), length(files()), F.files[F.uciconf.wireless.lan_2g.wpa_psk_file]], [2, 1, M.files[P]]);

	const kept = files();

	M.files[P] = line('00000003', 'new-new-new');
	F.on_apply = () => { M.down = true; };
	tick(F);
	eq([F.reverted, files()], [true, kept]);
});

test('a change made on the access point is put back', () => {
	const r = paired(), M = r[0], F = r[1];

	tick(F, true);
	F.uciconf.wireless.lan_2g.ssid = 'Mine';
	F.uciconf.wireless.wifi1.channel = '1';
	tick(F);
	eq([F.uciconf.wireless.lan_2g.ssid, F.uciconf.wireless.wifi1.channel, length(F.applied)], ['Orbo Home', '1', 2]);
	eq(peer(M).state, 'ok');
});

test('main router gone after the change: undone, said, tried again later', () => {
	const r = paired(), M = r[0], F = r[1];

	F.on_apply = () => { M.down = true; };
	tick(F, true);
	eq([F.reverted, F.kept, F.uciconf.wireless.lan_2g.ssid], [true, null, 'Old']);
	eq(call(F, 'status')[1].link.state, 'failed');

	M.down = false;
	tick(F);
	eq([length(F.applied), peer(M).state], [1, 'failed'], 'not tried again at once');

	F.on_apply = null;
	mono += 700;
	tick(F);
	eq([length(F.applied), peer(M).state, call(F, 'status')[1].link.state], [2, 'ok', 'ok']);
});

test('off for a while: away on the main router, then catches up', () => {
	const r = paired(), M = r[0], F = r[1];

	tick(F, true);
	M.uciconf.wireless.lan_2g.ssid = 'Renamed';
	M.wall += 600;
	eq(peer(M).state, 'away');
	tick(F);
	eq([F.uciconf.wireless.lan_2g.ssid, peer(M).state], ['Renamed', 'ok']);

	M.down = true;
	tick(F);

	const st = call(F, 'status')[1].link;

	eq([st.state, st.error], ['offline', 'unreachable']);
	eq(length(F.applied), 2, 'nothing is touched without the main router');
});

test('another LAN address or HTTPS only: found through the gateway and the second port', () => {
	const r = paired(), M = r[0], F = r[1];

	M.urls = ['https://10.0.0.1:8889/ubus'];
	F.gateway = '10.0.0.1';
	tick(F, true);
	eq(peer(M).state, 'ok');
	F.requests = [];
	tick(F);
	eq(F.requests, ['https://10.0.0.1:8889/ubus'], 'the one that answered comes first');
});

test('an impostor: its answers are refused', () => {
	const r = paired(), F = r[1];
	const real = F.popen;

	F.popen = (cmd) => ({ out: sprintf('%J', { result: [0, S.seal_reply(OTHER, json(F.files['/var/run/orbo/wifisync.req']).params[3], N1, { token: T1, rev: T1, wifi: {} })] }), rc: 0 });
	tick(F, true);
	eq([call(F, 'status')[1].link.error, length(F.applied)], ['bad-reply', 0]);
	F.popen = real;
});

test('a replayed request does not change what the main router shows', () => {
	const r = paired(), M = r[0], F = r[1];

	tick(F, true);

	const old = F.last;

	M.uciconf.wireless.lan_2g.key = M.uciconf.wireless.lan_5g.key = 'new-password-1';
	F.on_apply = () => { M.down = true; };
	tick(F);
	M.down = false;
	tick(F);
	eq(peer(M).state, 'failed');

	const seen = peer(M).seen;

	M.wall += 30;
	eq(call(M, 'pull', old)[0], 0);
	eq([peer(M).state, peer(M).seen], ['failed', seen]);
});

test('Wi-Fi devices (#355): reach the main router with the current token only, and go with the access point', () => {
	const r = paired(), M = r[0], F = r[1], file = `/tmp/orbo/wifiquality/ap-${r[2].id}.json`;

	F.wifi = { wifi0: { config: { band: '5g' }, interfaces: [{ ifname: 'phy0-ap0', config: { mode: 'ap', ssid: 'Orbo Home', network: ['lan'] } }] } };
	F.assoc = [{ mac: STA.mac, signal: -60, inactive: 20, rx: { rate: 400000 }, tx: { rate: 600000 } }];
	tick(F, true);
	eq(json(M.files[file]), { name: 'Attic', at: M.wall, devices: [STA] });
	eq(M.perms[`${file}.tmp`], 0600);

	F.assoc = [];
	tick(F);

	const old = F.last;

	F.assoc = [{ mac: STA.mac, signal: -61, inactive: 20 }];
	tick(F);
	eq(json(M.files[file]).devices[0].signal, -61);
	call(M, 'pull', old);
	eq(json(M.files[file]).devices[0].signal, -61, 'a replay changes nothing');

	call(M, 'removePeer', { id: r[2].id });
	eq(M.files[file], null);
});

/* ── channel plan (#356) ─────────────────────────────────────────────── */

const BSSID = { main: '02:00:00:00:00:01', ap: '02:00:00:00:00:02' };

/** A 5 GHz radio on `channel`, hearing the other router at -60 dBm. */
const radio5 = (name, own, other, channel, width) => ({
	radio: name, band: '5g', channel, width, widths: [20, 40, 80], chans: map([36, 40, 44, 48], (c) => [c, 80]),
	power: 20, powers: [10, 14, 17, 20], own: [own], nets: [[other, 36, 80, 0, -60]], age: 3,
});

function planned() {
	const r = paired(), M = r[0], F = r[1];

	M.survey = [radio5('radio1', BSSID.main, BSSID.ap, 36, 80)];
	F.uciconf.wireless.wifi0.channel = '36';
	F.uciconf.wireless.wifi0.htmode = 'HE80';
	// Runs as configured.
	F.survey = () => [radio5('wifi0', BSSID.ap, BSSID.main, +F.uciconf.wireless.wifi0.channel, +substr(F.uciconf.wireless.wifi0.htmode, 2))];
	tick(F, true);

	return [M, F, r[2].id];
}

test('plan: nothing before a click; then both look around, and suggestions come', () => {
	const r = planned(), M = r[0], F = r[1];

	eq(call(M, 'plan'), [0, { waiting: false, routers: [] }]);
	eq([M.surveys, F.surveys], [[], []], 'nobody is asked to look around');

	const v = call(M, 'planLook')[1];

	eq([M.surveys, v.waiting, map(v.routers, (x) => [x.name, x.state])], [[true], true, [['Orbo Home', 'ok'], ['Attic', 'waiting']]]);
	tick(F);
	eq(F.surveys, [true]);

	const p = call(M, 'plan')[1];

	eq([p.waiting, map(p.routers, (x) => x.state), M.surveys], [false, ['ok', 'ok'], [true, false]]);
	eq(map(p.routers, (x) => x.radios[0].with), [['Attic'], ['Orbo Home']]);
	eq(sort(map(p.routers, (x) => x.radios[0].to.channel > 40 ? 'high' : 'low')), ['high', 'low']);
	tick(F);
	eq([F.surveys, length(F.applied)], [[true], 1], 'looks once, applies nothing by itself');
	ok(index(sprintf('%J', F.last), BSSID.main) < 0, 'encrypted');
});

test('plan: an order is fetched, checked, applied through safe apply, and reported', () => {
	const r = planned(), M = r[0], F = r[1], id = r[2];
	const order = [{ radio: 'wifi0', channel: 44, width: 40, power: 14 }];

	eq(call(M, 'planSend', { id, radios: order })[1].error.fields, { radios: 'no-report' });
	call(M, 'planLook');
	tick(F);
	eq(call(M, 'planSend', { id: 'nope', radios: order })[0], 4);
	eq(call(M, 'planSend', { id, radios: [{ radio: 'wifi0', channel: 100, width: 40 }] })[1].error.fields, { radios: 'channel' });
	eq(call(M, 'planSend', { id, radios: order })[1].routers[1].order, 'sent');
	eq(length(F.applied), 1, 'nothing until the access point asks');
	tick(F);
	eq([length(F.applied), F.staged.label, F.kept], [2, 'Channel plan from the main router', 2]);
	eq([F.uciconf.wireless.wifi0.channel, F.uciconf.wireless.wifi0.htmode, F.uciconf.wireless.wifi0.txpower], ['44', 'HE40', '14']);

	const a = call(M, 'plan')[1].routers[1];

	eq([a.order, a.radios[0].channel, a.radios[0].width], ['ok', 44, 40], 'the main router knows at once');
	tick(F);
	eq([length(F.applied), peer(M).state], [2, 'ok']);
	eq(M.uciconf.wireless.radio1.channel, '36', 'nothing changed on the main router');
});

test('plan: a radio that does not come back on its channel, or a lost main router: undone, said once', () => {
	const r = planned(), M = r[0], F = r[1], id = r[2], real = F.survey;

	call(M, 'planLook');
	tick(F);
	call(M, 'planSend', { id, radios: [{ radio: 'wifi0', channel: 44, width: 40 }] });
	F.on_apply = () => { F.survey = () => []; };
	tick(F);
	eq([F.reverted, F.uciconf.wireless.wifi0.channel], [true, '36']);
	F.survey = real;
	F.on_apply = null;
	tick(F);
	eq([length(F.applied), call(M, 'plan')[1].routers[1].order], [2, 'failed'], 'not tried again by itself');
});

test('plan: an order the driver no longer allows is refused on the access point too', () => {
	const r = planned(), M = r[0], F = r[1], id = r[2], real = F.survey;

	call(M, 'planLook');
	tick(F);
	call(M, 'planSend', { id, radios: [{ radio: 'wifi0', channel: 44, width: 40 }] });
	F.survey = () => map(real(), (x) => ({ ...x, chans: [[36, 80], [40, 80]] }));
	tick(F);
	eq([length(F.applied), call(M, 'plan')[1].routers[1].order], [1, 'refused']);
});

test('plan: a replayed or late report changes nothing; an access point that never answers does not block', () => {
	const r = planned(), M = r[0], F = r[1];

	call(M, 'planLook');
	tick(F);

	const old = F.last, before = M.files['/var/run/orbo/wifiplan.json'];

	call(M, 'pull', old);
	eq(M.files['/var/run/orbo/wifiplan.json'], before);

	M.wall += 40;
	call(M, 'planLook');
	call(M, 'pull', old);
	eq(call(M, 'plan')[1].routers[1].state, 'waiting');
	M.wall += 151;

	const v = call(M, 'plan')[1];

	eq([v.waiting, v.routers[1].state, v.routers[1].radios], [false, 'silent', []]);
	call(M, 'removePeer', { id: r[2] });
	eq(length(call(M, 'plan')[1].routers), 1);
	eq(call(F, 'planLook')[1].error.fields, { role: 'not-allowed' });
});

test('plan: a request too long leaves the devices out, never the report', () => {
	const many = map(split(sprintf('%64s', ''), ''), () => [STA.mac, '5g', 'a name of thirty-two characters!', -60, 1000, 1000, 100000]);
	const big = { ask: 'x', radios: [sprintf('%14000s', 'x')] };

	eq(S.pack(many, null), many);
	eq(length(S.pack(many, { order: { id: 'a', state: 'ok' } }).s), 64);
	eq([S.pack(many, { report: big }).s, S.pack(many, { report: big }).r.ask], [[], 'x']);

	const o = S.open_request(KEY, S.seal_request(LINK, N1, { state: 'ok' }, S.pack(null, { report: { ask: 'x', radios: [] }, order: { id: 'a', state: 'ok' } })));

	eq(o, { state: 'ok', rev: null, token: null, devices: [], report: { ask: 'x', radios: [] }, order: { id: 'a', state: 'ok' } });
});

test('removed on the main router: refused; leave: nothing asked any more; router mode: idle', () => {
	let r = paired(), M = r[0], F = r[1];

	tick(F, true);
	eq(call(M, 'removePeer', { id: r[2].id })[1].peers, []);
	tick(F);
	eq([call(F, 'status')[1].link.state, call(F, 'status')[1].link.error], ['offline', 'refused']);
	eq(F.uciconf.wireless.lan_2g.ssid, 'Orbo Home', 'the Wi-Fi stays');

	eq(call(F, 'leave')[1], { role: 'follower' });
	F.requests = [];
	tick(F);
	eq(F.requests, []);
	eq(call(F, 'syncNow')[0], 4);

	r = paired();
	r[1].uciconf.orbo = {};
	tick(r[1]);
	eq(r[1].requests, []);
	eq(call(r[1], 'status')[1].role, 'main');
	eq(call(r[1], 'join', { code: r[2].code })[1].error.fields, { role: 'not-allowed' });
	eq(call(access_point(r[0]), 'join', { code: 'ORBO1-x' })[1].error.fields, { code: 'bad-value' });
});

test('another change waiting for Keep on the access point: next time', () => {
	const r = paired(), M = r[0], F = r[1];

	F.busy = true;
	tick(F, true);
	eq([call(F, 'status')[1].link.state, length(F.applied)], ['busy', 0]);
	F.busy = false;
	tick(F);
	eq([peer(M).state, length(F.applied)], ['ok', 1]);
});

/* ── access point updates (#394) ─────────────────────────────────────── */

const apkdb = (v) => `P:libc\nV:1.2.5-r4\n\nC:Q1x=\nP:orbo\nV:${v}\nT:Web UI\n\nP:orbo-ttyd\nV:9.9.9-r9\n`;
const DB = '/lib/apk/db/installed';

/** `n` access points on `from`, the main router on `to`; F.feed: what their feed offers. */
function fleet(n, from, to) {
	const M = main_router(), list = [];

	M.files[DB] = apkdb(to);

	for (let i = 0; i < n; i++) {
		const F = access_point(M), real = F.call;
		const r = call(M, 'addPeer', { name: `AP ${i + 1}` })[1];

		F.id = r.id;
		F.files[DB] = apkdb(from);
		F.feed = to;
		F.pkg = [];
		F.jobs = {};
		F.call = (object, method, args) => {
			F.error = 0;

			const no = (code) => { F.error = code; return null; };
			const job = (action, state) => { const id = `j${length(F.pkg)}`; F.jobs[id] = state; return { id, action, state: 'running' }; };

			switch (`${object} ${method}`) {
			case 'uci confirm': return no(F.waiting ? 6 : 5);
			case 'orbo.packages update': if (F.pkg_busy) return no(9); push(F.pkg, 'update'); return job('update', F.lists ?? 'done');
			case 'orbo.packages self': return {
				installed: A.installed(F.files[DB]), feed: F.nofeed ? false : true, key: true,
				...(A.compare(F.feed, A.installed(F.files[DB])) > 0 ? { available: F.feed } : {}),
			};
			case 'orbo.packages upgrade':
				push(F.pkg, `upgrade ${join(' ', args.packages)}`);
				if (F.full) return no(2);
				return job('upgrade', F.install ?? 'done');
			case 'orbo.packages job': {
				const s = F.jobs[args.id];
				if (!s) return no(4);
				if (s == 'done' && F.pkg[-1] == 'upgrade orbo') F.files[DB] = apkdb(F.installs ?? F.feed);
				return { id: args.id, state: s };
			}
			}

			return real(object, method, args);
		};
		eq(call(F, 'join', { code: r.code })[0], 0);
		push(list, F);
	}

	return [M, ...list];
}

const updates = (M) => call(M, 'updates')[1];
const states = (M) => map(updates(M).queue.items, (i) => i.error ? `${i.state} ${i.error}` : i.state);

/** A minute: every access point asks. */
function minute(M, list) {
	M.wall += 60;
	mono += 60;
	for (let F in list)
		tick(F);
}

function ready(n, from, to) {
	const r = fleet(n, from, to), M = r[0], aps = slice(r, 1);

	for (let F in aps)
		eq(call(F, 'updatesAllow', { enabled: true })[1].link, { main: 'Orbo Home', allowed: true });

	minute(M, aps);
	minute(M, aps);

	return [M, aps];
}

test('updates: versions compared as numbers, read from apk\'s database', () => {
	eq([A.compare('1.10.0-r1', '1.9.3-r2'), A.compare('1.8.0-r1', '1.8.0-r2'), A.compare('1.8.0-r1', '1.8.0-r1'), A.compare('2.0-r1', '1.99.99-r9')], [1, -1, 0, 1]);
	eq([A.installed(apkdb('1.8.0-r1')), A.installed('P:libc\nV:1\n'), A.installed(null), A.installed('P:orbo\nV:1.7.0-r1\n')], ['1.8.0-r1', null, null, '1.7.0-r1']);
	eq(A.installed('P:orbo\nT:no version\n\nP:zlib\nV:1.3-r1\n'), null);
});

test('updates: off until turned on at the access point; its version is shown either way', () => {
	const r = fleet(1, '1.8.0-r1', '1.8.1-r1'), M = r[0], F = r[1];

	eq(updates(M).peers[0].updates, 'unknown');
	minute(M, [F]);
	minute(M, [F]);

	const p = updates(M).peers[0];

	eq([p.version, p.behind, p.updates, p.away, updates(M).version], ['1.8.0-r1', true, 'off', false, '1.8.1-r1']);
	eq(call(M, 'updatesStart', { ids: [F.id] })[1].error.fields, { ids: 'off' });
	eq(call(F, 'updates')[1], { role: 'follower', version: '1.8.0-r1', link: { main: 'Orbo Home', allowed: false } });
	ok(index(sprintf('%J', F.last), '1.8.0') < 0, 'encrypted');
	eq(F.pkg, []);
});

test('updates: another code turns the switch off again', () => {
	const r = ready(1, '1.8.0-r1', '1.8.1-r1'), M = r[0], F = r[1][0];

	call(F, 'join', { code: call(M, 'addPeer', { name: 'Again' })[1].code });
	eq(call(F, 'updates')[1].link.allowed, false);
	eq(call(M, 'updatesAllow', { enabled: true })[0], 4);
	eq(call(F, 'updatesAllow', { enabled: 'yes' })[1].error.fields, { enabled: 'bad-value' });
});

test('updates: one at a time, the next only once the first is back with the version', () => {
	const r = ready(3, '1.8.0-r1', '1.8.1-r1'), M = r[0], F = r[1];

	eq(call(M, 'updatesStart', { ids: map(F, (f) => f.id) })[0], 0);
	eq(call(M, 'updatesStart', { ids: [F[0].id] })[1].error.kind, 'conflict');
	eq(states(M), ['waiting', 'waiting', 'waiting']);
	// The others ask first: not their turn.
	minute(M, [F[2], F[1], F[0]]);
	eq([states(M), F[0].pkg, F[1].pkg, F[2].pkg], [['running', 'waiting', 'waiting'], ['update', 'upgrade orbo'], [], []]);
	minute(M, [F[2], F[1], F[0]]);
	eq([states(M), F[1].pkg], [['done', 'waiting', 'waiting'], []]);
	minute(M, F);
	minute(M, F);
	minute(M, F);
	minute(M, F);
	eq([states(M), updates(M).queue.state], [['done', 'done', 'done'], 'done']);
	eq(map(updates(M).peers, (p) => [p.version, p.behind]), [['1.8.1-r1', false], ['1.8.1-r1', false], ['1.8.1-r1', false]]);
	eq(map(F, (f) => length(f.pkg)), [2, 2, 2], 'each once');
	ok(index(sprintf('%J', updates(M)), json(M.files['/etc/orbo/apupdate.json']).items[0].order) < 0, 'the order\'s id is not shown');
});

test('updates: nothing but an id is sent', () => {
	const r = ready(1, '1.8.0-r1', '1.8.1-r1'), M = r[0], F = r[1][0], sent = [];
	const real = F.popen, link = json(F.files['/etc/orbo/wifisync.json']).link;

	call(M, 'updatesStart', { ids: [F.id] });
	F.popen = (cmd) => {
		const q = json(F.files['/var/run/orbo/wifisync.req']).params[3], x = real(cmd);

		push(sent, S.open_reply(link, q, json(x.out).result[1]).up);
		return x;
	};
	minute(M, [F]);
	eq([keys(sent[0]), length(sent[0].id)], [['id'], 16]);
});

test('updates: one that does not come back stops the queue, and says so later too', () => {
	const r = ready(3, '1.8.0-r1', '1.8.1-r1'), M = r[0], F = r[1];

	call(M, 'updatesStart', { ids: map(F, (f) => f.id) });
	minute(M, F);
	// The first is gone for good; the browser is closed.
	for (let i = 0; i < 17; i++)
		minute(M, [F[1], F[2]]);

	eq([states(M), updates(M).queue.state], [['failed timeout', 'skipped', 'skipped'], 'stopped']);
	eq([F[1].pkg, F[2].pkg], [[], []]);
	// Back at last: its version is right, what happened stays said, nothing starts again.
	minute(M, F);
	minute(M, F);
	eq([states(M)[0], updates(M).peers[0].version, F[1].pkg], ['failed timeout', '1.8.1-r1', []]);
});

test('updates: one that never takes its order stops the queue', () => {
	const r = ready(2, '1.8.0-r1', '1.8.1-r1'), M = r[0], F = r[1];

	call(M, 'updatesStart', { ids: map(F, (f) => f.id) });
	for (let i = 0; i < 7; i++)
		minute(M, [F[1]]);

	eq([states(M), F[1].pkg], [['failed no-answer', 'skipped'], []]);
	minute(M, F);
	eq(F[0].pkg, [], 'too late: no order any more');
	eq(call(M, 'updatesStart', { ids: [F[0].id] })[0], 0, 'and it can be started again');
});

test('updates: back with an old version, a refused install, no feed, a failed install: stopped, with the reason', () => {
	for (let c in [
		[{ feed: '1.8.0-r1' }, 'version'], [{ feed: '1.8.1-r1' }, 'version'], [{ full: true }, 'refused'], [{ nofeed: true }, 'feed'],
		[{ install: 'failed' }, 'install'], [{ lists: 'failed', feed: '1.8.0-r1' }, 'lists'], [{ installs: '1.8.0-r1' }, 'install'],
	]) {
		const r = ready(2, '1.8.0-r1', '1.8.2-r1'), M = r[0], F = r[1];

		for (let k, v in c[0])
			F[0][k] = v;

		call(M, 'updatesStart', { ids: map(F, (f) => f.id) });
		for (let i = 0; i < 4; i++)
			minute(M, F);

		eq([states(M), F[1].pkg], [[`failed ${c[1]}`, 'skipped'], []], sprintf('%J', c));
	}
});

test('updates: the switch turned off in between is obeyed by the access point', () => {
	const r = ready(1, '1.8.0-r1', '1.8.1-r1'), M = r[0], F = r[1][0];

	call(M, 'updatesStart', { ids: [F.id] });
	call(F, 'updatesAllow', { enabled: false });
	minute(M, [F]);
	eq([states(M), F.pkg], [['failed off'], []]);
});

test('updates: waits for a change being kept and for another package job, on both sides', () => {
	const r = ready(1, '1.8.0-r1', '1.8.1-r1'), M = r[0], F = r[1][0];

	call(M, 'updatesStart', { ids: [F.id] });
	M.apply_sid = 'someone';
	minute(M, [F]);
	eq([states(M), F.pkg], [['waiting'], []]);
	M.apply_sid = null;
	F.pkg_busy = true;
	minute(M, [F]);
	eq([states(M), F.pkg], [['running'], []]);
	F.pkg_busy = false;
	F.waiting = true;
	minute(M, [F]);
	eq(F.pkg, ['update']);
	F.waiting = false;
	minute(M, [F]);
	minute(M, [F]);
	eq([states(M), F.pkg], [['done'], ['update', 'upgrade orbo']]);
});

test('updates: an access point that restarts in the middle, and a main router that does', () => {
	const r = ready(2, '1.8.0-r1', '1.8.1-r1'), M = r[0], F = r[1];

	call(M, 'updatesStart', { ids: map(F, (f) => f.id) });
	minute(M, F);
	F[0].files[DB] = apkdb('1.8.1-r1');
	delete F[0].files['/var/run/orbo/wifisync.json'];
	delete M.files['/var/run/orbo/wifisync.json'];

	for (let i = 0; i < 7; i++)
		minute(M, F);

	eq([states(M), updates(M).queue.state], [['done', 'done'], 'done']);
	eq(F[0].pkg, ['update', 'upgrade orbo', 'update'], 'looked again, nothing newer, not installed twice');
});

test('updates: stop leaves the one being updated finish, and starts no other', () => {
	const r = ready(2, '1.8.0-r1', '1.8.1-r1'), M = r[0], F = r[1];

	eq(call(M, 'updatesStop')[0], 4);
	call(M, 'updatesStart', { ids: map(F, (f) => f.id) });
	minute(M, F);
	eq(call(M, 'updatesStop')[1].queue.state, 'stopping');
	minute(M, F);
	minute(M, F);
	eq([states(M), updates(M).queue.state, F[1].pkg], [['done', 'skipped'], 'cancelled', []]);
});

test('updates: removing the one being updated stops the queue', () => {
	const r = ready(2, '1.8.0-r1', '1.8.1-r1'), M = r[0], F = r[1];

	call(M, 'updatesStart', { ids: map(F, (f) => f.id) });
	minute(M, F);
	call(M, 'removePeer', { id: F[0].id });
	eq([states(M), updates(M).queue.state], [['failed removed', 'skipped'], 'stopped']);
});

test('updates: a replayed request takes no order and changes no version; an impostor gives none', () => {
	const r = ready(1, '1.8.0-r1', '1.8.1-r1'), M = r[0], F = r[1][0], old = F.last;

	minute(M, [F]);
	call(M, 'updatesStart', { ids: [F.id] });

	const before = M.files['/etc/orbo/apupdate.json'];

	eq(call(M, 'pull', old)[0], 0);
	eq([M.files['/etc/orbo/apupdate.json'], states(M)], [before, ['waiting']]);

	F.popen = (cmd) => ({ out: sprintf('%J', { result: [0, S.seal_reply(OTHER, json(F.files['/var/run/orbo/wifisync.req']).params[3], N1, { token: T1, rev: T1, up: { id: hex('ab', 8) } })] }), rc: 0 });
	minute(M, [F]);
	eq(F.pkg, []);
});

test('updates: an access point with an earlier Orbo is told apart; one with an earlier main router says nothing new', () => {
	const M = main_router(), link = S.decode_code(call(M, 'addPeer', { name: 'Old' })[1].code);
	let token = null;

	M.files[DB] = apkdb('1.8.0-r1');

	for (let i = 0; i < 5; i++) {
		const q = S.seal_request(link, N1, { state: 'ok', ...(token ? { token } : {}) }, []);

		token = S.open_reply(link, q, call(M, 'pull', q)[1]).token;
	}

	eq(updates(M).peers[0].updates, 'old');
	eq(updates(M).peers[0].version, null);
	eq(call(M, 'updatesStart', { ids: [link.id] })[1].error.fields, { ids: 'old' });

	// The access point's first request: it does not know yet whether the main router reads versions.
	const r = fleet(1, '1.8.0-r1', '1.8.1-r1'), F = r[1], wifi = [];
	const run = () => json(F.files['/var/run/orbo/wifisync.json']).link;

	eq(run().up_ok, null);
	tick(F);
	eq(run().up_ok, true);
});

test('updates: what an access point says is rebuilt; what is asked is checked', () => {
	eq(A.clean({ v: '1.8.0-r1', on: 1, x: 2, o: { id: hex('ab', 8), s: 'failed', e: '<b>' } }), { v: '1.8.0-r1', on: false, o: { id: hex('ab', 8), s: 'failed', e: 'install' } });
	eq([A.clean({ v: 'x' }), A.clean({ v: '1.0\n2' }), A.clean('1'), A.clean({ v: '1.8.0-r1', on: true, o: { id: 'x', s: 'done' } })], [null, null, null, { v: '1.8.0-r1', on: true }]);

	const peers = { a: { ready: 'on' }, b: { ready: 'on', away: true } };

	eq(map([null, [], ['z'], [1], ['a', 'a'], ['b'], ['a']], (x) => A.start_errors(x, peers)?.ids), ['required', 'required', 'not-found', 'not-found', 'exists', 'away', null]);
});

test('updates: an access point without any radio (a switch) takes part', () => {
	const r = fleet(1, '1.8.0-r1', '1.8.1-r1'), M = r[0], F = r[1];

	F.uciconf.wireless = {};
	call(F, 'updatesAllow', { enabled: true });
	minute(M, [F]);
	minute(M, [F]);
	call(M, 'updatesStart', { ids: [F.id] });
	minute(M, [F]);
	minute(M, [F]);
	eq(states(M), ['done']);
});

test('switch mode (#401): no radio and no /etc/config/wireless: joins, follows, is updated, and can leave', () => {
	const r = fleet(1, '1.8.0-r1', '1.8.1-r1'), M = r[0], F = r[1];

	F.uciconf.orbo.mesh.role = 'switch';
	delete F.uciconf.wireless;
	F.wifi = null;
	call(F, 'leave');
	eq(call(F, 'status')[1], { role: 'follower' });
	call(M, 'removePeer', { id: F.id });

	const p = call(M, 'addPeer', { name: 'Rack switch' })[1];

	F.id = p.id;
	eq(call(F, 'join', { code: p.code })[0], 0);
	eq(call(F, 'updatesAllow', { enabled: true })[1].link.allowed, true);
	minute(M, [F]);
	minute(M, [F]);
	eq([peer(M).state, updates(M).peers[0].updates, updates(M).peers[0].behind], ['ok', 'on', true]);
	eq([F.applied, F.uciconf.wireless], [[], null], 'no Wi-Fi settings are written');
	eq(call(M, 'updatesStart', { ids: [F.id] })[0], 0);
	minute(M, [F]);
	minute(M, [F]);
	eq([states(M), updates(M).peers[0].version], [['done'], '1.8.1-r1']);
	eq(call(F, 'addPeer', { name: 'x' })[1].error.fields.role, 'not-allowed');
});

done();
