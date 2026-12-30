#!/usr/bin/ucode
// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Runs on the router (QEMU image, orbo installed): `ucode /path/to/history.uc`, exit 0 = pass.
//
// Change history (#399) against the real rpcd, libuci and md5sum: a kept change is recorded with its
// account and undone through safe apply, a reverted one is not; an anonymous firewall rule is found
// again under the new name libuci gives it and comes back at its place; secrets stay out of the file;
// a change made with `uci commit` shows as made outside Orbo. Puts everything back.

import * as ubus from 'ubus';
import { cursor } from 'uci';
import { readfile, stat } from 'fs';

const LOG = '/etc/orbo/history.log';
const conn = ubus.connect(null, 60);
let failures = 0;

function check(name, cond, detail) {
	printf('%s %s%s\n', cond ? 'ok  ' : 'FAIL', name, (!cond && detail != null) ? sprintf(' — %J', detail) : '');
	if (!cond) failures++;
	return cond;
}

function session(username) {
	const sid = conn.call('session', 'create', { timeout: 300 }).ubus_rpc_session, objects = [];

	for (let c in ['firewall', 'network', 'system', 'wireless'])
		push(objects, [c, 'read'], [c, 'write']);

	conn.call('session', 'grant', { ubus_rpc_session: sid, scope: 'uci', objects });
	conn.call('session', 'grant', { ubus_rpc_session: sid, scope: 'ubus', objects: [['orbo.apply', '*'], ['orbo.history', '*']] });

	if (username)
		conn.call('session', 'set', { ubus_rpc_session: sid, values: { username } });

	return sid;
}

const A = session('alice');
const api = (method, args) => conn.call('orbo.apply', method, { ...(args ?? {}), ubus_rpc_session: A });
const list = () => conn.call('orbo.history', 'list', {})?.entries ?? [];
const undo = (id) => conn.call('orbo.history', 'undo', { id, label: 'Undo', ubus_rpc_session: A });

function keep() {
	const s = api('apply', { timeout: 60 });

	if (!check('confirming', s?.state == 'confirming', s ?? conn.error()))
		return;

	const k = api('keep');

	check('kept', k?.last?.outcome == 'kept', k);
}

function change(ops, label) {
	const s = api('stage', { ops, label });

	check(`staged: ${label}`, s?.state == 'staged', s ?? conn.error());
	keep();
}

function sections(config, type_) {
	const out = [];

	cursor().foreach(config, type_, (s) => { push(out, s); });
	return out;
}

// A test before this one may leave a change of a script that nobody but that script keeps, 5 s later at least
// (guestpass.uc, `end`): orbo.apply refuses any other change meanwhile.
for (let i = 0; i < 90 && api('status')?.state == 'confirming'; i++)
	sleep(1000);

check('no change waits for Keep at the start', api('status')?.state != 'confirming', api('status'));

const rules = () => map(sections('firewall', 'rule'), (r) => r.name);
const rule = (name) => filter(sections('firewall', 'rule'), (r) => r.name == name)[0];
const sys = sections('system', 'system')[0]['.name'];
const before = cursor().get('system', sys, 'notes');
const start = list()[0]?.id ?? 0;

/* recorded, then undone ─────────────────────────────────────────────── */

const hostname = cursor().get('system', sys, 'hostname');

change([{ op: 'set', config: 'system', section: sys, values: { hostname: 'orbo-399' } }], 'Router name');

let e = list()[0];

check('recorded with the account, the label and the values',
	e?.source == 'orbo' && e?.user == 'alice' && e?.labels?.[0] == 'Router name' && e?.count == 1 &&
	e?.changes?.[0]?.before == hostname && e?.changes?.[0]?.after == 'orbo-399' && e?.undo?.possible, e);
check('the file is root-only', (stat(LOG)?.perm?.group_read ?? true) == false && (stat(LOG)?.perm?.other_read ?? true) == false, stat(LOG));
check('a backup taken before it is linked', type(e?.backup) == 'string', e);

const first = e.id;

api('stage', { ops: [{ op: 'set', config: 'system', section: sys, values: { hostname: 'orbo-399-b' } }] });
api('apply', { timeout: 60 });
api('revert');
api('discard');
check('a reverted change leaves nothing', list()[0]?.id == first, list()[0]);

let s = undo(first);

check('undo is staged, not applied', s?.state == 'staged' && cursor().get('system', sys, 'hostname') == 'orbo-399', s);
keep();
check('undone', cursor().get('system', sys, 'hostname') == hostname);
e = list();
check('the first entry reads undone', e[1]?.id == first && e[1]?.undo?.reason == 'undone' && e[1]?.undo?.by == e[0]?.id, e[1]);

/* anonymous firewall rules ──────────────────────────────────────────── */

const order = rules();
const name = order[1];

check('the image has anonymous rules', length(order) > 3 && rule(name)['.anonymous'] == true, order);
change([{ op: 'set', config: 'firewall', section: rule(name)['.name'], values: { enabled: '0' } }], 'Firewall rule');

const edited = list()[0].id;

// An option more: libuci gives the section another name.
change([{ op: 'set', config: 'firewall', section: rule(name)['.name'], values: { limit: '900/second' } }], 'Firewall rule');
check('a rule changed since elsewhere can still be undone', list()[1]?.undo?.possible, list()[1]);
undo(edited);
keep();
check('undone in the right rule', rule(name)?.enabled == null && rule(name)?.limit == '900/second', rule(name));
undo(edited + 1);
keep();

const was = rule(name);

change([{ op: 'delete', config: 'firewall', section: was['.name'] }], 'Firewall rule');
check('rule gone', !(name in rules()));
s = undo(list()[0].id);
check('undo of a removal staged', s?.state == 'staged', s);
keep();
check('the rule is back at its place', join('|', rules()) == join('|', order), rules());
check('with its options', rule(name)?.target == was.target && rule(name)?.src == was.src, rule(name));

/* secrets ───────────────────────────────────────────────────────────── */

change([{ op: 'add', config: 'network', type: 'interface', name: 'orbo399', values: { proto: 'none', password: 'hunter2-399', username: 'isp-399' } }], 'Test interface');
e = list()[0];
check('hidden in the answer', e?.changes?.[0]?.values?.password == '(hidden)' && e?.changes?.[0]?.values?.proto == 'none', e);
check('not in the file', index(readfile(LOG), 'hunter2-399') < 0 && index(readfile(LOG), 'isp-399') < 0);
undo(e.id);
keep();
check('interface removed by its undo', cursor().get('network', 'orbo399') == null);
check('a removal with a secret cannot be undone', list()[0]?.undo?.reason == 'hidden', list()[0]);

/* outside Orbo ──────────────────────────────────────────────────────── */

check('nothing outside so far', list()[0]?.source == 'orbo', list()[0]);

const size = stat(LOG).size, c = cursor();

c.set('system', sys, 'notes', 'orbo-399');
c.commit('system');
e = list()[0];
check('a uci commit shows as an outside change', e?.source == 'outside' && join(' ', e?.configs) == 'system' && e?.user == null, e);
check('looking writes nothing', stat(LOG).size == size);

if (before == null)
	c.delete('system', sys, 'notes');
else
	c.set('system', sys, 'notes', before);

c.commit('system');
check('ids go up', list()[0].id > start);
conn.call('session', 'destroy', { ubus_rpc_session: A });

printf('%s\n', failures ? `${failures} failure(s)` : 'all passed');
exit(failures ? 1 : 0);
