// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Several passwords on one Wi-Fi name (#392): hostapd's file, what a network and a radio can do, the ops
// (router/lib/orbo/wifipass.uc), what the other screens write on such a network, the access points that follow
// (orbo.wifisync), and the plugin (router/ucode/orbo-wifipass.uc) on a fake router.

'use strict';

import { test, eq, ok, done } from 't';
import { make } from 'fakerpcd';
import * as W from 'orbo.wifipass';
import * as S from 'orbo.wifisync';
import * as M from 'orbo.mesh';
import * as C from 'orbo.clients';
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

function named(cfg) {
	const out = copy(cfg);

	for (let c, secs in out) {
		let i = 0;

		for (let n, s in secs) {
			s['.name'] = n;
			s['.index'] = i++;
		}
	}

	return out;
}

const MAIN = 'maple-harbor-7319';
const ap = (device, network, ssid, more) => ({ '.type': 'wifi-iface', device, mode: 'ap', network, ssid, encryption: 'sae-mixed', key: MAIN, ...(more ?? {}) });
const net = (device) => ({ '.type': 'interface', device, proto: 'static' });
const FT = { ieee80211r: '1', ft_over_ds: '0' };
const CFG = named({
	network: { lan: net('br-lan'), guest: net('br-guest'), iot: net('br-lan.30') },
	wireless: {
		radio0: { '.type': 'wifi-device', band: '2g' },
		radio1: { '.type': 'wifi-device', band: '5g' },
		radio2: { '.type': 'wifi-device', band: '6g' },
		lan_2g: ap('radio0', 'lan', 'Home', FT),
		lan_5g: ap('radio1', 'lan', 'Home', FT),
		lan_6g: ap('radio2', 'lan', 'Home', { ...FT, encryption: 'sae' }),
		guest_2g: ap('radio0', 'guest', 'Visitors', { encryption: 'none' }),
	},
	orbo: { main: { '.type': 'orbo' } },
});
const ALL = { radio0: true, radio1: true, radio2: true };
const F1 = '/etc/orbo-wifi-0011223344556677.psk', F2 = '/etc/orbo-wifi-8899aabbccddeeff.psk';

function applied(cfg, ops) {
	const out = copy(cfg);

	for (let op in ops) {
		const n = op.section ?? op.name;

		if (op.op == 'delete') {
			delete out[op.config][n];
			continue;
		}

		const s = out[op.config][n] ??= { '.type': op.type, '.name': n, '.index': 99 };

		for (let k, v in op.values)
			if (v === '') delete s[k]; else s[k] = v;
	}

	return out;
}

function added(cfg, to, path, caps, id) {
	const b = U.builder(cfg);

	W.add_ops(b, W.group_at(cfg, 'lan_2g'), { id: id ?? 'aabbccdd', name: 'Emma', to, added: 5 }, path ?? F1, caps ?? ALL);

	return applied(cfg, b.ops());
}

/* ── pure ────────────────────────────────────────────────────────────── */

test('file: what hostapd reads, and nothing it would refuse', () => {
	const list = [{ id: '00000001', key: 'abcd-efgh' }, { id: '00000002', to: 'guest', key: 'a=b #c|d'  }];

	list[1].key = 'a=b#c|d"\\';

	const text = W.format(list);

	eq(text, 'keyid=00000001 00:00:00:00:00:00 abcd-efgh\nkeyid=00000002 vlanid=102 00:00:00:00:00:00 a=b#c|d"\\\n');
	eq(W.parse(text), list);
	eq(W.parse(null), []);
	eq(W.parse('# note\n00:00:00:00:00:00 no-id-here\nkeyid=00000003 vlanid=9 00:00:00:00:00:00 elsewhere\n'), []);

	for (let bad in ['short', 'with space', "new\nline-key", 'accentué-key', substr(sprintf('%080d', 0), 0, 64)]) {
		eq(W.is_key(bad), false, bad);

		let died = false;

		try { W.format([{ id: '00000001', key: bad }]); } catch (e) { died = index(`${e}`, bad) < 0; }

		ok(died, 'refused, and the error does not hold the password');
	}
});

test('a radio: asked to its driver, not known while it is off', () => {
	const files = { '/sys/class/net/phy0-ap0/phy80211/index': '0\n', '/sys/class/net/phy1-ap0/phy80211/index': '1\n' };
	const nl = { const: {}, request: (c, f, a) => a.wiphy ? { supported_iftypes: { ap: true } } : [{}, { supported_iftypes: { ap: true, ap_vlan: true } }] };
	const st = { radio0: { interfaces: [{ ifname: 'phy0-ap0' }] }, radio1: { interfaces: [{}, { ifname: 'phy1-ap0' }] }, radio2: { interfaces: [{}] } };

	eq(W.capable(st, (p) => files[p], nl), { radio0: true, radio1: false });
	eq(W.capable(st, (p) => files[p], null), {});
	eq(W.capable(st, (p) => files[p], { const: {}, request: () => die('no') }), {});
	eq(W.capable(null, null, null), {});
});

test('where a password can lead', () => {
	const g = W.group_at(CFG, 'lan_5g');

	eq(length(g.aps), 3);
	eq(W.targets(CFG, g, ALL), { lan: 'ok', guest: 'ok', iot: 'ok' });
	eq(W.targets(CFG, g, { radio0: true, radio1: false }), { lan: 'ok', guest: 'radio', iot: 'radio' }, 'ath11k');
	eq(W.targets(CFG, g, { radio0: true }), { lan: 'ok', guest: 'off', iot: 'off' }, 'the 6 GHz radio does not count');

	const c = copy(CFG);

	delete c.network.guest;
	c.network.iot.device = 'eth2';
	eq(W.targets(c, g, ALL), { lan: 'ok', guest: 'no-network', iot: 'no-network' });
});

test('networks that cannot have several passwords', () => {
	const why = (change) => {
		const c = copy(CFG);

		change(c.wireless);

		return W.reason_of(c, W.group_at(c, 'lan_2g'));
	};

	eq(W.reason_of(CFG, W.group_at(CFG, 'lan_2g')), null);
	eq(W.reason_of(CFG, W.group_at(CFG, 'guest_2g')), 'open');
	eq(why((w) => { w.lan_2g.encryption = 'wpa3'; }), 'unsupported');
	eq(why((w) => { w.lan_2g.wpa_psk_file = '/etc/mine.psk'; }), 'unsupported');
	eq(why((w) => { w.s = { '.type': 'wifi-station', key: 'from-luci' }; }), 'unsupported');
	eq(why((w) => { w.s = { '.type': 'wifi-station', key: 'from-luci', iface: ['guest_2g'] }; }), null);
	eq(why((w) => { w.radio0.band = w.radio1.band = '6g'; }), '6g');
});

test('add for Home: WPA2, roaming stays, 6 GHz untouched', () => {
	const c = added(CFG, 'lan'), w = c.wireless;

	eq([w.lan_2g.encryption, w.lan_2g.wpa_psk_file, w.lan_2g.ieee80211r, w.lan_2g.ft_psk_generate_local], ['psk2', F1, '1', '1']);
	eq(w.lan_6g, CFG.wireless.lan_6g);
	eq(w.guest_2g, CFG.wireless.guest_2g);
	eq(filter(keys(w), (n) => index(n, 'orbo_vlan') == 0), []);
	eq(c.orbo.wifi_pass_aabbccdd, { '.type': 'wifi_pass', '.name': 'wifi_pass_aabbccdd', '.index': 99, name: 'Emma', to: 'lan', ssid: 'Home', added: '5' });
});

test('add for Guest: every network at once, no 802.11r on any band', () => {
	const w = added(CFG, 'guest').wireless;

	eq(w.orbo_vlan_guest, { '.type': 'wifi-vlan', '.name': 'orbo_vlan_guest', '.index': 99, name: 'g', vid: '102', network: 'guest', iface: ['lan_2g', 'lan_5g'] });
	eq([w.orbo_vlan_iot.network, w.orbo_vlan_iot.vid, w.orbo_vlan_lan], ['iot', '103', null]);

	for (let n in ['lan_2g', 'lan_5g', 'lan_6g'])
		eq([w[n].ieee80211r, w[n].ft_over_ds, w[n].ft_psk_generate_local], [null, null, null], n);

	// The next one touches nothing but the file: the other devices stay connected.
	const b = U.builder(named(added(CFG, 'guest')));

	W.add_ops(b, W.group_at(b.cfg, 'lan_2g'), { id: '00000002', name: 'Tom', to: 'iot', added: 6 }, F2, ALL);
	eq(map(filter(b.ops(), (o) => o.config == 'wireless'), (o) => [o.section, o.values]), [['lan_2g', { wpa_psk_file: F2 }], ['lan_5g', { wpa_psk_file: F2 }]]);
});

test('a wifi-vlan never without an access point (it would apply to all of them)', () => {
	const cfg = named(added(CFG, 'guest'));
	const both = [{ name: 'lan_2g', radio: 'radio0' }, { name: 'lan_5g', radio: 'radio1' }];
	const run = (caps) => {
		const b = U.builder(cfg);

		W.vlan_ops(b, both, ['guest'], caps);

		return map(b.ops(), (o) => [o.op, o.values?.iface]);
	};

	eq(run({ radio0: true, radio1: false }), [['set', ['lan_2g']]]);
	eq(run({ radio0: false, radio1: false }), [['delete', null]]);
	eq(run({}), [], 'not known: unchanged');

	const b = U.builder(CFG);

	W.vlan_ops(b, both, ['guest'], {});
	eq(b.ops(), []);
});

test('revoke: the others stay; the last one leaves no file', () => {
	const text = W.format([{ id: 'aabbccdd', to: 'guest', key: 'emma-emma' }, { id: '00000002', key: 'tom-tom-tom' }]);
	const cfg = named(added(CFG, 'guest')), at = W.find(cfg, 'aabbccdd', (p) => p == F1 ? text : null);

	eq([at.path, length(at.entries)], [F1, 2]);
	eq(W.find(cfg, 'ffffffff', () => text), null);

	let b = U.builder(cfg);

	W.revoke_ops(b, at, 'aabbccdd', F2);
	eq(b.ops(), [
		{ op: 'set', config: 'wireless', section: 'lan_2g', values: { wpa_psk_file: F2 } },
		{ op: 'set', config: 'wireless', section: 'lan_5g', values: { wpa_psk_file: F2 } },
		{ op: 'delete', config: 'orbo', section: 'wifi_pass_aabbccdd' },
	]);

	b = U.builder(cfg);
	W.revoke_ops(b, at, 'aabbccdd', null);
	eq(applied(cfg, b.ops()).wireless.lan_2g.wpa_psk_file, null);
});

test('states: said when it does not work', () => {
	const cfg = named(added(CFG, 'guest')), text = W.format([{ id: 'aabbccdd', to: 'guest', key: 'emma-emma' }]);
	const state = (change, t) => {
		const c = copy(cfg);

		change(c);

		return W.view(c, () => t ?? text, ALL, false).passwords[0].state;
	};

	eq(state(() => null), 'ok');
	eq(state((c) => { c.wireless.lan_5g.encryption = 'sae-mixed'; }), 'security');
	eq(state((c) => { c.wireless.lan_5g.ieee80211r = '1'; }), 'roaming');
	eq(state((c) => { delete c.network.guest; }), 'network');
	eq(state((c) => { delete c.wireless.orbo_vlan_guest; }), 'network');
	eq(state((c) => { c.wireless.lan_2g.disabled = c.wireless.radio1.disabled = '1'; }), 'off');
	eq(state(() => null, ''), 'lost');

	const v = W.view(cfg, () => text, ALL, true);

	eq([v.ready, v.reason, v.networks[0].away, v.networks[0].wpa2, v.networks[0].six], [false, 'follower', true, true, true]);
	ok(index(sprintf('%J', v), 'emma-emma') < 0 && index(sprintf('%J', v), F1) < 0);
});

/* ── the other screens ───────────────────────────────────────────────── */

test('fit: WPA2 stays, no 802.11r where a password leads elsewhere', () => {
	const away = named(added(CFG, 'guest')), home = named(added(CFG, 'lan'));

	eq(W.fit(away, 'lan_2g', { encryption: 'sae-mixed', ...FT }), { encryption: 'psk2', ieee80211r: '', ft_over_ds: '', ft_psk_generate_local: '' });
	eq(W.fit(home, 'lan_2g', { encryption: 'sae', ...FT }), { encryption: 'psk2', ...FT });
	eq(W.fit(home, 'lan_2g', { encryption: 'none' }), { encryption: 'none' });
	eq(W.fit(home, 'lan_6g', { encryption: 'sae' }), { encryption: 'sae' });
	eq(W.fit(CFG, 'lan_2g', { encryption: 'sae-mixed', ...FT }), { encryption: 'sae-mixed', ...FT });
	eq(W.fit(CFG, 'new', FT), FT);
});

test('mesh: hosting satellites does not turn 802.11r on again', () => {
	const cfg = named(added(CFG, 'guest')), b = U.builder(cfg);

	M.host_ops(b, true, { radio: 'radio1', mesh_id: 'm', key: 'k', wnm: false });
	eq(applied(cfg, b.ops()).wireless.lan_2g.ieee80211r, null);
	eq(b.cfg.wireless.lan_2g.encryption, 'psk2');
});

test('clients: a device whose password leads elsewhere is still on Wi-Fi', () => {
	eq(C.radios({ radio0: { config: { band: '2g' }, interfaces: [{ ifname: 'phy0-ap0', config: { ssid: 'Home', mode: 'ap', network: ['lan'] },
		vlans: [{ ifname: 'phy0-ap0-g', config: { network: ['guest'] } }, { config: {} }] }] } })['phy0-ap0-g'],
		{ band: '2g', ssid: 'Home', mode: 'ap', networks: ['guest'] });
});

/* ── access points that follow (#354) ────────────────────────────────── */

const LIST = [{ id: 'aabbccdd', to: 'guest', key: 'emma-emma' }, { id: '00000002', key: 'tom-tom-tom' }, { id: '00000003', to: 'iot', key: 'lamp-lamp' }];
const APC = named({
	network: { lan: net('br-lan'), guest: net('br-lan.40') },
	wireless: {
		wifi0: { '.type': 'wifi-device', band: '2g' },
		wifi1: { '.type': 'wifi-device', band: '5g' },
		wifi2: { '.type': 'wifi-device', band: '6g' },
		lan_2g: ap('wifi0', 'lan', 'Old'),
	},
	orbo: { mesh: { '.type': 'mesh', role: 'ap', side: ['guest'] } },
});

function synced(cfg, d, caps, disk) {
	const b = U.builder(cfg);

	disk ??= {};
	S.sync_ops(b, d, { ft: true }, { caps, file: (cur, text) => {
		if (cur && disk[cur] == text)
			return cur;

		disk[F2] = text;
		return F2;
	} });

	return [applied(cfg, b.ops()), b.ops(), disk];
}

test('sync: sent with the settings, checked before it is written', () => {
	const main = named(added(CFG, 'guest')), d = S.settings_of(main, (p) => p == F1 ? W.format(LIST) : null);

	eq(d.u, { lan: [['aabbccdd', 'guest', 'emma-emma'], ['00000002', '', 'tom-tom-tom'], ['00000003', 'iot', 'lamp-lamp']] });
	eq(d.n.lan['2g'].r, null);
	ok(S.valid_settings(d));
	eq(S.settings_of(CFG, () => W.format(LIST)).u, null);

	for (let bad in [[['aabbccdd', 'guest', "a-key\nkeyid=x"]], [['x', '', 'tom-tom-tom']], [['aabbccdd', 'wan', 'tom-tom-tom']], [['aabbccdd', '']], 'x', [null]])
		eq(S.valid_settings({ ...d, u: { lan: bad } }), false, sprintf('%J', bad));

	eq(S.valid_settings({ ...d, u: { wan: [] } }), false);
});

test('sync: the access point gets those that lead to a network it has', () => {
	const main = named(added(CFG, 'guest')), d = S.settings_of(main, () => W.format(LIST)), caps = { wifi0: true, wifi1: true };
	const r = synced(APC, d, caps), w = r[0].wireless;

	eq(W.parse(r[2][F2]), [LIST[0], LIST[1]], 'no Smart home there');
	eq([w.lan_2g.wpa_psk_file, w.lan_2g.encryption, w.lan_5g.wpa_psk_file, w.lan_6g.wpa_psk_file], [F2, 'psk2', F2, null]);
	eq([w.orbo_vlan_guest.iface, w.orbo_vlan_iot], [['lan_2g', 'lan_5g'], null]);
	eq(synced(named(r[0]), d, caps, r[2])[1], [], 'nothing to do the next minute');
	eq(synced(named(r[0]), d, {}, r[2])[1], [], 'nor while its Wi-Fi is off');

	// ath11k: the network still starts, that password alone is refused.
	const old = synced(APC, d, { wifi0: false, wifi1: false })[0].wireless;

	eq([old.orbo_vlan_guest, old.lan_2g.wpa_psk_file], [null, F2]);

	// Revoked on the main router, all of them.
	const none = synced(named(r[0]), S.settings_of(main, () => ''), caps, r[2])[0].wireless;

	eq([none.lan_2g.wpa_psk_file, none.lan_5g.wpa_psk_file], [null, null]);
});

/* ── the plugin ──────────────────────────────────────────────────────── */

let seed = 0;

global.time = () => global.FAKE.wall;

function router(cfg) {
	const F = make();

	global.FAKE = F;
	F.uciconf = copy(cfg ?? CFG);
	F.committed = F.uciconf;
	F.wall = 1800000000;
	F.listings = {};
	F.wiphy = { '0': { supported_iftypes: { ap: true, ap_vlan: true } } };
	F.files['/sys/class/net/phy0-ap0/phy80211/index'] = '0';
	F.deferred = { 'orbo.apply': (method, args, cb) => { F.staged = args; cb(0, { state: 'staged' }); } };
	F.call = (object, method) => object == 'network.wireless' && method == 'status'
		? { radio0: { interfaces: [{ ifname: 'phy0-ap0' }] }, radio1: { interfaces: [{ ifname: 'phy0-ap0' }] } } : die(`${object} ${method}`);

	return F;
}

router();

const api = loadfile(here + '/../../ucode/orbo-wifipass.uc')()['orbo.wifipass'];

function call(method, args, sid) {
	const F = global.FAKE, out = [];
	let s = '';

	seed++;

	for (let i = 0; i < 80; i++)
		s += chr((i * 37 + seed * 11) % 248);

	F.files['/dev/urandom'] = s;
	api[method].call({ args: { ubus_rpc_session: 'me', ...(args ?? {}) }, reply: (d, c) => push(out, [c ?? 0, d]), defer: () => 'deferred' });
	F.flush();

	return out[0];
}

function commit() {
	const F = global.FAKE;

	F.uciconf = F.committed = named(applied(F.uciconf, F.staged.ops));
}

const psk_files = () => filter(keys(global.FAKE.files), (p) => index(p, '/etc/orbo-wifi-') == 0);

test('plugin: add, show, revoke; the password is in the file and in `show` only', () => {
	const F = router();

	eq(call('status')[1].networks[0].targets, { lan: 'ok', guest: 'ok', iot: 'ok' });

	const r = call('add', { section: 'lan_2g', name: ' Emma ', to: 'guest', key: '' });

	eq(r, [0, { state: 'staged' }]);
	eq([F.staged.label, F.staged.ubus_rpc_session], ['Wi-Fi password: Emma', 'me']);

	const file = psk_files()[0], key = W.parse(F.files[file])[0].key;

	ok(match(key, /^[a-z2-9]{4}-[a-z2-9]{4}-[a-z2-9]{4}$/), key);
	eq([F.modes[`${file}.tmp`], F.owners[`${file}.tmp`]], [0640, [0, 'network']]);
	ok(index(sprintf('%J', F.staged), key) < 0, 'not in the changes');

	commit();

	const s = call('status')[1], p = s.passwords[0];

	eq([p.name, p.to, p.state, p.ssid, p.section], ['Emma', 'guest', 'ok', 'Home', 'lan_2g']);
	ok(index(sprintf('%J', s), key) < 0);
	eq(call('show', { id: p.id })[1], { id: p.id, ssid: 'Home', password: key });
	eq(call('show', { id: 'ffffffff' })[1].error.kind, 'not-found');
	eq(call('show', { id: '../../x' })[1].error.kind, 'not-found');

	eq(call('add', { section: 'lan_2g', name: 'Tom', to: 'lan', key: 'my-own-password' })[0], 0);
	commit();
	eq(length(psk_files()), 2, 'the earlier file stays for a rollback');

	eq(call('revoke', { id: p.id })[0], 0);

	// Staged, not applied: used again at once, its devices would stay on the old network.
	const F2_ = global.FAKE;

	eq(call('add', { section: 'lan_2g', name: 'Again', to: 'lan', key })[1].error.fields, { key: 'exists' });
	F2_.staged = null;
	eq(call('revoke', { id: p.id })[0], 0);
	commit();
	eq(map(call('status')[1].passwords, (x) => x.name), ['Tom']);
	eq(call('revoke', { id: p.id })[1].error.kind, 'not-found');

	F.listings['/etc'] = map(psk_files(), (f) => substr(f, 5));
	F.wall += 8 * 86400;
	eq(call('revoke', { id: call('status')[1].passwords[0].id })[0], 0);
	eq(length(psk_files()), 1, 'only the one in use is left after a week');
	commit();
	eq(call('status')[1].passwords, []);
});

test('plugin: a driver loaded after rpcd looked for one is asked in another process', () => {
	const F = router();
	let cmd = null;

	F.wiphy = {};
	F.popen = (c) => { cmd = c; return { out: '[{"supported_iftypes":{"ap":true,"ap_vlan":true}}]', rc: 0 }; };
	eq(call('status')[1].networks[0].targets.guest, 'ok');
	ok(index(cmd, 'wiphy: 0,') > 0, cmd);
	F.popen = () => ({ out: '', rc: 255 });
	eq(call('status')[1].networks[0].targets.guest, 'off');
});

test('plugin: refusals, each on its field', () => {
	router();

	const bad = (a) => call('add', { section: 'lan_2g', name: 'Emma', to: 'lan', key: '', ...a })[1]?.error?.fields;

	eq(bad({ section: 'nope' }), { section: 'not-found' });
	eq(bad({ section: 'guest_2g', to: 'guest' }), { section: 'open' });
	eq(bad({ name: '  ' }), { name: 'required' });
	eq(bad({ name: "a\nb" }), { name: 'bad-value' });
	eq(bad({ to: '' }), { to: 'required' });
	eq(bad({ to: 'wan' }), { to: 'bad-value' });
	eq(bad({ key: 'short' }), { key: 'bad-value' });
	eq(bad({ key: MAIN }), { key: 'exists' });
	eq(psk_files(), [], 'nothing written');

	global.FAKE.wiphy['0'].supported_iftypes.ap_vlan = false;
	eq(bad({ to: 'guest' }), { to: 'radio' });
	eq(bad({ to: 'lan' }), null);

	const F = router(named({ ...CFG, orbo: { mesh: { '.type': 'mesh', role: 'ap' } } }));

	F.files['/etc/orbo/wifisync.json'] = '{"link":{"id":"x"}}';
	eq(bad({}), { role: 'not-allowed' });
	eq(call('status')[1].reason, 'follower');
});

done();
