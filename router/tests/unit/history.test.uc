// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Change history (#399): what is stored and what is hidden, the bounded file, outside changes, and
// the whole way through both plugins (orbo.apply records, orbo.history lists and undoes) against the
// fake rpcd, whose anonymous sections get new names on commit like libuci's.

'use strict';

import { test, eq, ok, done } from 't';
import { make } from 'fakerpcd';
import * as H from 'orbo.history';

for (let k, v in {
	UBUS_STATUS_OK: 0, UBUS_STATUS_INVALID_COMMAND: 1, UBUS_STATUS_INVALID_ARGUMENT: 2,
	UBUS_STATUS_METHOD_NOT_FOUND: 3, UBUS_STATUS_NOT_FOUND: 4, UBUS_STATUS_NO_DATA: 5,
	UBUS_STATUS_PERMISSION_DENIED: 6, UBUS_STATUS_TIMEOUT: 7, UBUS_STATUS_NOT_SUPPORTED: 8,
	UBUS_STATUS_UNKNOWN_ERROR: 9, UBUS_STATUS_CONNECTION_FAILED: 10,
})
	global[k] = v;

global.clock = (monotonic) => [global.FAKE.now, 0];
global.time = () => global.FAKE.wall;

const A = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa', AUTO = 'cccccccccccccccccccccccccccccccc';
const LOG = '/etc/orbo/history.log';

/* ── what may be stored ──────────────────────────────────────────────── */

test('storable: secrets and unknown options are hidden, known ones and plain switches are not', () => {
	for (let o in ['key', 'key1', 'sae_password', 'wpa_psk', 'private_key', 'preshared_key', 'password', 'username',
		'pincode', 'auth_secret', 'password_hash', 'token', 'r0kh', 'clientid', 'something_new', 'param_enc', 'acct_secret'])
		ok(!H.storable(o, 'abc123'), `${o} hidden`);

	for (let o in ['key', 'password', 'pincode', 'wps_pin', 'auth'])
		ok(!H.storable(o, '1'), `${o}: not even a switch`);

	for (let o in ['ssid', 'channel', 'ipaddr', 'public_key', 'dest_port', 'name', 'hostname', 'track_ip'])
		ok(H.storable(o, 'abc'), o);

	ok(H.storable('something_new', '1'), 'unknown switch');
	ok(!H.storable('something_new', ['1', 'abc']), 'unknown list');
	ok(H.storable('resolver_url', 'https://cloudflare-dns.com/dns-query'));
	ok(!H.storable('resolver_url', 'https://dns.nextdns.io/abc123'), 'an account id in the path');
	ok(H.storable('url', 'https://example.org/lists/ads.txt'));
	ok(!H.storable('url', 'https://bob:pw@example.org/ads.txt'));
	ok(!H.storable('url', 'https://example.org/ads.txt?k=abc'));
});

test('storable: credentials by exact name, too', () => {
	for (let o in ['public_key', 'wpa_disable_eapol_key_retries'])
		ok(H.storable(o, 'x'), o);

	for (let o in ['key', 'psk', 'secret', 'token', 'passphrase', 'pin', 'cert', 'user', 'login', 'credentials', 'authkey'])
		ok(!H.storable(o, 'x'), o);
});

/* ── the file ────────────────────────────────────────────────────────── */

function mem() {
	const f = { files: {}, writes: 0 };

	f.fs = {
		readfile: (p) => f.files[p],
		stat: (p) => f.files[p] == null ? null : { size: length(f.files[p]) },
		mkdir: () => true,
		unlink: (p) => { delete f.files[p]; return true; },
		rename: (a, b) => { f.files[b] = f.files[a]; delete f.files[a]; return true; },
		open: (p, mode) => {
			let buf = mode == 'a' ? (f.files[p] ?? '') : '';

			return {
				write: (s) => { buf += s; return length(s); },
				close: () => { f.writes++; f.files[p] = buf; return true; },
			};
		},
	};

	return f;
}

const set1 = (b, a, o) => ({ c: 'wireless', s: 'radio1', t: 'wifi-device', k: 'set', o: o ?? 'channel', b, a });

test('file: one write per kept change, none when there is nothing new', () => {
	const m = mem(), s = H.create(m.fs, '/h');

	ok(s.append(s.read(), [{ t: 1, l: [], ch: [set1('36', '44')], n: 1 }], { wireless: 'aa', network: 'bb' }));
	eq(m.writes, 1);
	ok(s.append(s.read(), [], { wireless: 'aa', network: 'bb' }));
	eq(m.writes, 1, 'same checksums: no write');
	ok(s.append(s.read(), [{ t: 2, out: ['network'] }, { t: 3, l: [], ch: [set1('44', '1')], n: 1 }], { wireless: 'cc', network: 'bb' }));
	eq(m.writes, 2, 'two entries, one write');

	const h = s.read();

	eq(map(h.entries, (e) => e.id), [1, 2, 3]);
	eq(h.seen, { wireless: 'cc', network: 'bb' });
	s.forget(['wireless', 'dhcp']);
	eq(s.read().seen, { network: 'bb' });
});

test('file: bounded in bytes and entries, ids go on, torn lines are skipped', () => {
	const m = mem(), s = H.create(m.fs, '/h');
	let biggest = 0;

	for (let i = 1; i <= 300; i++) {
		s.append(s.read(), [{ t: i, l: ['Wi-Fi'], n: 1, ch: [set1(sprintf('%0200d', i), 'b', 'ssid')] }], { wireless: `${i}` });
		biggest = max(biggest, length(m.files['/h']));
	}

	const h = s.read();

	ok(biggest <= H.FILE_MAX, `${biggest} bytes`);
	ok(length(h.entries) <= H.MAX_ENTRIES && length(h.entries) > 20, `${length(h.entries)} entries`);
	eq(h.entries[-1].id, 300);
	eq(h.seen, { wireless: '300' });
	ok(m.writes == 300, 'one write each, compaction included');

	m.files['/h'] += '\n{"e":[{"id":301,"t":5,"ch":[{"c":"wirel';
	s.append(s.read(), [{ t: 9, l: [], ch: [set1('1', '2')], n: 1 }], {});
	eq(s.read().entries[-1].t, 9);
	eq(s.read().entries[-1].id, 301, 'the torn one never counted');
});

test('bounded: a huge change set keeps its shape, not its values', () => {
	const ch = [];

	for (let i = 0; i < 150; i++)
		push(ch, { c: 'firewall', s: `r${i}`, t: 'rule', k: 'add', v: { name: sprintf('%0100d', i) } });

	const e = H.bounded({ t: 1, l: [], ch });

	eq(e.n, 150);
	eq(e.cut, 1);
	ok(length(e.ch) <= 60 && length(sprintf('%J', e)) <= H.ENTRY_MAX);
	eq(e.ch[0].v, null);
	eq(H.plan_for([{ id: 1, ...e }], null, 1, () => ({})), { reason: 'too-large' });
});

test('outside: only files with a checksum on both sides count; the time must make sense', () => {
	eq(H.outside_configs({ network: 'a', dhcp: 'b' }, { network: 'x', dhcp: 'b', wireless: 'c' }), ['network']);
	eq(H.outside_configs({}, { network: 'x' }), [], 'first run');
	eq(H.outside_configs({ mwan3: 'a' }, {}), [], 'package removed');
	eq(H.outside_configs({ orbo: 'a' }, { orbo: 'b' }), [], 'Orbo writes this one itself');
	eq(H.outside_entry(['network'], { network: 150 }, 100, 200), { t: 150, out: ['network'] });
	eq(H.outside_entry(['network'], { network: 50 }, 100, 200).t, 200, 'before the last entry (clock not set)');
	eq(H.outside_entry(['network'], { network: 900 }, 100, 200).t, 200, 'in the future');
	eq(H.outside_entry([], {}, 100, 200), null);
	eq(H.parse_sums('d41d8cd98f00b204e9800998ecf8427e  network\nmd5sum: x\n'), { network: 'd41d8cd98f00b204' });
});

test('placed: a section back at its rank among its type', () => {
	const types = { d: 'defaults', r1: 'rule', r3: 'rule', z: 'zone', r2: 'rule' };

	eq(H.placed(['d', 'r1', 'r3', 'z', 'r2'], types, [{ name: 'r2', type: 'rule', rank: 1 }]), ['d', 'r1', 'r2', 'r3', 'z']);
	eq(H.placed(['d', 'r1', 'r2'], types, [{ name: 'r2', type: 'rule' }]), null);
});

/* ── both plugins on the fake rpcd ───────────────────────────────────── */

const here = sourcepath(0, true);

function router() {
	const F = make();

	F.live = true;
	F.append = true;
	F.committed = {
		wireless: {
			radio1: { '.type': 'wifi-device', channel: '36', htmode: 'HE80' },
			home: { '.type': 'wifi-iface', ssid: 'Home', key: 'maple-harbor-7319', encryption: 'sae-mixed' },
		},
		network: { lan: { '.type': 'interface', ipaddr: '192.168.1.1' }, wan: { '.type': 'interface', proto: 'dhcp' } },
		firewall: {},
		dhcp: {},
	};

	const anon = (config, type_, list) => {
		for (let v in list)
			F.name_section(F.committed[config], null, { '.anonymous': true, '.type': type_, ...v }, length(F.committed[config]));
	};

	anon('dhcp', 'dnsmasq', [{ domain: 'lan', cachesize: '1000' }]);
	anon('firewall', 'defaults', [{ input: 'REJECT' }]);
	anon('firewall', 'rule', [{ name: 'Allow-Ping', target: 'ACCEPT' }, { name: 'Allow-SSH', target: 'ACCEPT', dest_port: '22' }, { name: 'Allow-Web', target: 'ACCEPT' }]);

	F.uciconf = F.committed;
	F.dump = { interface: [] };
	F.popen = (cmd) => {
		if (index(cmd, 'md5sum') < 0)
			return null;

		let out = '';

		for (let c, v in F.committed) {
			const t = sprintf('%J', v);
			let h = 7;

			for (let i = 0; i < length(t); i++)
				h = (h * 31 + ord(t, i)) & 0xffffffffffff;

			out += sprintf('%016x%016x  %s\n', h, h, c);
		}

		return { out, rc: 0 };
	};
	F.deferred = {
		session: (method, args, cb) => args.ubus_rpc_session == AUTO
			? cb(0, { values: {} })
			: cb(0, { values: { username: 'alice' } }),
	};

	return F;
}

global.FAKE = router();

const apply = loadfile(here + '/../../ucode/orbo-apply.uc')()['orbo.apply'];
const history = loadfile(here + '/../../ucode/orbo-history.uc')()['orbo.history'];

function call(api, method, args, sid) {
	const replies = [];
	const req = {
		args: { ...(args ?? {}), ubus_rpc_session: sid ?? A },
		reply: (data, code) => { push(replies, { code: code ?? 0, data }); },
		defer: () => 'deferred',
	};
	const ret = api[method].call(req);

	if (type(ret) == 'object')
		push(replies, { code: 0, data: ret });

	global.FAKE.flush();

	if (length(replies) != 1)
		die(`${method}: expected exactly one reply, got ${length(replies)}`);

	return replies[0];
}

function reset() {
	global.FAKE = router();
	global.FAKE.serve('orbo.apply', apply);
}

function stage(ops, label, sid) {
	const r = call(apply, 'stage', { ops, ...(label ? { label } : {}) }, sid);

	if (r.code)
		die(sprintf('stage: %J', r));
}

function keep(sid, args) {
	global.FAKE.wall += 60;
	global.FAKE.now += 60;
	eq(call(apply, 'apply', args, sid).code, 0, 'applied');
	eq(call(apply, 'keep', {}, sid).data.last.outcome, 'kept');
}

function change(ops, label, sid, args) {
	stage(ops, label, sid);
	keep(sid, args);
}

const list = () => call(history, 'list').data.entries;
const undo = (id) => call(history, 'undo', { id, label: 'Undo' });
const channel = (v) => [{ op: 'set', config: 'wireless', section: 'radio1', values: { channel: v } }];
const cfg = (c) => global.FAKE.committed[c];
const by_name = (c, name) => filter(values(cfg(c)), (s) => s.name == name)[0];
const names = () => map(filter(values(cfg('firewall')), (s) => s['.type'] == 'rule'), (s) => s.name);

test('a kept change is recorded: who, when, what, before and after', () => {
	reset();
	change(channel('44'), 'Wi-Fi channel');

	const e = list();

	eq(length(e), 1);
	eq(e[0], {
		id: 1, time: global.FAKE.wall, source: 'orbo', labels: ['Wi-Fi channel'], count: 1,
		changes: [{ config: 'wireless', change: 'changed', section: 'radio1', type: 'wifi-device', label: 'Wi-Fi channel', option: 'channel', before: '36', after: '44' }],
		user: 'alice', undo: { possible: true },
	});
	eq(global.FAKE.perms[LOG], 0600);
	eq(global.FAKE.files['/var/run/orbo/history.json'], null, 'nothing left in RAM');
});

test('reverted, rolled back and routine changes leave no entry', () => {
	reset();
	stage(channel('44'));
	call(apply, 'apply');
	call(apply, 'revert');
	eq(list(), []);
	call(apply, 'apply');
	global.FAKE.now += 70;
	global.FAKE.expire();
	eq(call(apply, 'status').data.last.outcome, 'rolled-back');
	eq(list(), []);
	call(apply, 'discard');
	change(channel('44'), 'Wi-Fi hours', AUTO, { routine: true });
	eq(list(), []);
	eq(length(global.FAKE.files[LOG]) > 0, true, 'but its checksums are known: not an outside change later');
});

test('a session past two-step sign-in has a name too (#395)', () => {
	reset();

	global.FAKE.deferred.session = (method, args, cb) =>
		cb(0, { values: index(args.keys, 'orbo_twostep') >= 0 ? { orbo_twostep: 'bob' } : {} });
	change(channel('44'));
	eq([list()[0].source, list()[0].user], ['orbo', 'bob']);
});

test('a script is "automatic"; no answer about the session means no name', () => {
	reset();
	change(channel('44'), 'Home Assistant', AUTO);
	eq([list()[0].source, list()[0].user], ['automatic', null]);
	global.FAKE.deferred = {};
	change(channel('40'));
	eq([list()[0].source, list()[0].user], ['orbo', null]);
});

test('a failing history never fails an apply', () => {
	reset();
	global.FAKE.popen = () => die('no shell');
	stage(channel('44'));
	keep();
	eq(cfg('wireless').radio1.channel, '44');

	reset();
	global.FAKE.files[LOG] = 'garbage\n{"e":5}\n{"e":[{"id":"x"}]}\n';
	change(channel('44'));
	eq(length(list()), 1);
});

test('undo: staged through orbo.apply, then the entry reads undone; undoing the undo works', () => {
	reset();
	change(channel('44'), 'Wi-Fi channel');
	eq(undo(1).data.state, 'staged');
	eq(global.FAKE.delta[A].wireless, [['set', 'radio1', 'channel', '36']]);
	eq(cfg('wireless').radio1.channel, '44', 'nothing applied yet');
	keep();
	eq(cfg('wireless').radio1.channel, '36');

	let e = list();

	eq(e[1].undo, { possible: false, reason: 'undone', by: 2 });
	eq(e[0].undo, { possible: true });
	undo(2);
	keep();
	e = list();
	eq(cfg('wireless').radio1.channel, '44');
	eq(map(e, (x) => x.undo), [{ possible: true }, { possible: false, reason: 'undone', by: 3 }, { possible: true }]);
});

test('undo: refused when something later changed the same option, and possible again once that is undone', () => {
	reset();
	change(channel('44'));
	change(channel('100'));
	change([{ op: 'set', config: 'wireless', section: 'radio1', values: { htmode: 'HE160' } }]);
	eq(list()[2].undo, { possible: false, reason: 'changed', by: 2 });
	eq(undo(1).data.error.fields, { id: 'changed' });
	eq(global.FAKE.delta[A], {}, 'nothing staged');
	undo(2);
	keep();
	eq(cfg('wireless').radio1.channel, '44');
	eq(list()[3].undo, { possible: true });

	// Changed and changed back by later entries that do not pair up: still refused.
	reset();
	change(channel('44'));
	change(channel('100'));
	change(channel('149'));
	change(channel('44'));
	eq(list()[3].undo.reason, 'changed');
});

test('secrets: never in the file nor in RAM, and a hidden earlier value cannot be undone', () => {
	reset();
	stage([{ op: 'set', config: 'wireless', section: 'home', values: { key: 'new-secret-value', ssid: 'Home 2' } }]);
	call(apply, 'apply');

	const ram = global.FAKE.files['/var/run/orbo/history.json'];

	call(apply, 'keep');
	change([{ op: 'set', config: 'network', section: 'wan', values: { proto: 'pppoe', username: 'isp-user', password: 'isp-pass' } }]);

	for (let text in [ram, global.FAKE.files[LOG], sprintf('%J', list())])
		for (let s in ['new-secret-value', 'maple-harbor-7319', 'isp-user', 'isp-pass'])
			ok(index(text, s) < 0, `${s} leaked`);

	const e = list();
	const key = filter(e[1].changes, (c) => c.option == 'key')[0];

	eq([key.before, key.after], ['(hidden)', '(hidden)']);
	eq(e[1].undo, { possible: false, reason: 'hidden' });
	eq(undo(1).data.error.fields, { id: 'hidden' });

	// Added secrets: undoing takes them away, nothing to put back.
	eq(e[0].undo, { possible: true });
	undo(2);
	keep();
	eq(cfg('network').wan, { '.anonymous': false, '.type': 'interface', proto: 'dhcp', '.index': 1 });
});

test('a section added with a secret: undo deletes it, unless it changed since', () => {
	reset();
	change([{ op: 'add', config: 'wireless', type: 'wifi-iface', name: 'guest', values: { ssid: 'Guest', key: 'guest-pass-1' } }], 'Guest network');
	eq(list()[0].changes[0].values, { ssid: 'Guest', key: '(hidden)' });
	eq(list()[0].undo, { possible: true });

	const F = global.FAKE;

	F.committed.wireless.guest.isolate = '1';
	eq(list()[1].undo.reason, 'changed', 'an option more');
	delete F.committed.wireless.guest.isolate;
	F.committed.wireless.guest.key = 'other';
	eq(map(list(), (x) => [x.source, x.undo.reason]), [['outside', 'outside'], ['orbo', 'changed']], 'a hidden value cannot be compared');
	F.committed.wireless.guest.key = 'guest-pass-1';
	undo(1);
	keep();
	eq(cfg('wireless').guest, null);
	eq(undo(2).data.error.fields, { id: 'hidden' }, 'deleting a network with a password is not undone');
});

test('anonymous sections: found again under their new libuci name', () => {
	reset();

	const rule = (n) => filter(keys(cfg('firewall')), (k) => cfg('firewall')[k].name == n)[0];
	const dns = () => keys(cfg('dhcp'))[0];

	change([{ op: 'set', config: 'firewall', section: rule('Allow-SSH'), values: { dest_port: '2222' } }]);
	change([{ op: 'set', config: 'dhcp', section: dns(), values: { cachesize: '5000' } }]);
	eq([list()[1].changes[0].name, list()[1].changes[0].anonymous], ['Allow-SSH', true]);

	// Other options of the same sections change later, and a rule before it goes: new names.
	change([{ op: 'set', config: 'firewall', section: rule('Allow-SSH'), values: { src: 'wan' } }, { op: 'delete', config: 'firewall', section: rule('Allow-Ping') }]);
	change([{ op: 'set', config: 'dhcp', section: dns(), values: { domain: 'home' } }]);
	eq(list()[3].undo, { possible: true });
	undo(1);
	keep();
	eq(by_name('firewall', 'Allow-SSH').dest_port, '22');
	eq(list()[3].undo, { possible: true });
	undo(2);
	keep();
	eq(cfg('dhcp')[dns()].cachesize, '1000');
});

test('a removed anonymous rule comes back at its place', () => {
	reset();

	const rule = (n) => filter(keys(cfg('firewall')), (k) => cfg('firewall')[k].name == n)[0];

	change([{ op: 'delete', config: 'firewall', section: rule('Allow-Ping') }, { op: 'delete', config: 'firewall', section: rule('Allow-SSH') }]);
	eq(names(), ['Allow-Web']);
	eq(undo(1).code, 0);
	keep();
	eq(names(), ['Allow-Ping', 'Allow-SSH', 'Allow-Web']);
	eq(by_name('firewall', 'Allow-SSH').dest_port, '22');
	eq(list()[1].undo.reason, 'undone');
	eq(length(global.FAKE.delta[A]), 0);
});

test('two rules that look the same: refused, not guessed', () => {
	reset();

	const F = global.FAKE;

	change([{ op: 'add', config: 'firewall', type: 'rule', values: { name: 'New', target: 'DROP' } }]);
	eq(list()[0].undo, { possible: true });

	// The same rule twice, moved: neither its name nor its key tells which one.
	const old = values(F.committed.firewall);

	F.committed.firewall = {};

	for (let s in [{ '.anonymous': true, '.type': 'rule', name: 'New', target: 'DROP' }, ...old])
		F.name_section(F.committed.firewall, null, s, length(F.committed.firewall));

	F.uciconf = F.committed;
	eq(list()[1].undo.reason, 'gone');
});

test('a new order is recorded, not undone', () => {
	reset();

	const k = keys(cfg('network'));

	change([{ op: 'order', config: 'network', sections: reverse(k) }]);
	eq(list()[0].changes, [{ config: 'network', change: 'moved' }]);
	eq(list()[0].undo, { possible: false, reason: 'order' });
});

test('outside changes: noticed on a look (no write), stored with the next kept change', () => {
	reset();
	change(channel('44'));

	const F = global.FAKE, text = F.files[LOG];

	F.wall += 600;
	F.committed.network.lan.ipaddr = '10.0.0.1';
	eq(list()[0], { id: 0, time: F.wall, source: 'outside', configs: ['network'], undo: { possible: false, reason: 'outside' } });
	eq(F.files[LOG], text, 'looking writes nothing');
	eq(undo(0).data.error.kind, 'not-found');

	// While a change set waits for Keep, its own files are not an outside change.
	stage(channel('48'));
	call(apply, 'apply');
	eq(map(list(), (e) => e.source), ['orbo']);
	call(apply, 'keep');
	eq(map(list(), (e) => [e.id, e.source]), [[3, 'orbo'], [2, 'outside'], [1, 'orbo']]);

	// An outside change of the very option: the current value tells.
	F.committed.wireless.radio1.channel = '1';
	eq(list()[1].undo, { possible: false, reason: 'changed' });
});

test('services that write their own config while a change is confirmed are not "outside"', () => {
	reset();
	change(channel('44'));
	stage(channel('48'));
	call(apply, 'apply');
	global.FAKE.committed.dhcp.x = { '.type': 'server' };
	call(apply, 'keep');
	eq(map(list(), (e) => e.source), ['orbo', 'orbo']);
});

test('rpcd restarted while confirming: neither an entry nor an outside change', () => {
	reset();
	change(channel('44'));
	stage(channel('48'));
	call(apply, 'apply');
	global.FAKE.apply_sid = null;
	eq(call(apply, 'status').data.last.reason, 'lost');
	eq(map(list(), (e) => e.source), ['orbo']);
});

test('undo: alone, never mixed with pending changes or during a confirmation', () => {
	reset();
	change(channel('44'));
	stage([{ op: 'set', config: 'network', section: 'lan', values: { ipaddr: '10.0.0.1' } }]);
	eq(undo(1).data.error.fields, { changes: 'pending' });
	call(apply, 'apply');
	eq(undo(1).data.error.kind, 'conflict');
	call(apply, 'revert');
	call(apply, 'discard');
	eq(call(history, 'undo', { id: 77 }).data.error.kind, 'not-found');
	eq(call(history, 'undo', { id: 1, label: sprintf('%0200d', 1) }).data.error.fields, { label: 'too-long' });
});

test('list: pages, and only backups that are still there are linked', () => {
	reset();

	for (let i = 1; i <= 5; i++)
		change(channel(`${i}`));

	const p = call(history, 'list', { limit: 2 }).data;

	eq([map(p.entries, (e) => e.id), p.more], [[5, 4], true]);

	const q = call(history, 'list', { limit: 10, before: 4 }).data;

	eq([map(q.entries, (e) => e.id), q.more], [[3, 2, 1], false]);
	eq(call(history, 'list', { limit: 1000 }).data.error.fields, { limit: 'out-of-range' });
	eq(sort(keys(history)), ['list', 'undo']);
});

done();
