#!/usr/bin/ucode
// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Runs on the router (QEMU image, orbo installed): `ucode /path/to/family.uc`, exit 0 = pass.
//
// family accounts (#263): a `family` account made with orbo.accounts gets the `orbo-family` ACL
// group only: rpcd grants it the Parental status and orbo.parental pauseGroup / resumeGroup, and
// denies everything else (uci, orbo.apply, the other orbo.parental methods, LuCI's groups).
// pauseGroup / resumeGroup change one group at once (no safe apply, orbo_parental only) and the
// sync puts the group's MACs in (and out of) the nftables set. tests/integration/run.sh repeats the
// session checks over HTTP, through Orbo's /ubus and LuCI's sign-in page.

import * as ubus from 'ubus';
import { cursor } from 'uci';
import { popen, readfile, writefile } from 'fs';

const conn = ubus.connect();
let failures = 0;

function check(name, cond, detail) {
	printf('%s %s%s\n', cond ? 'ok  ' : 'FAIL', name, (!cond && detail != null) ? sprintf(' — %J', detail) : '');
	if (!cond) failures++;
	return cond;
}

function call(obj, method, args) {
	const r = conn.call(obj, method, args ?? {});
	return [conn.error(true) ?? 0, r];
}

function sh(cmd) {
	const p = popen(cmd, 'r');
	const out = p.read('all');
	p.close();
	return trim(out);
}

function access(sid, scope, object, fn) {
	return conn.call('session', 'access', { ubus_rpc_session: sid, scope, object, function: fn })?.access === true;
}

const PASS = 'maple-kite-harbor-263';
const MAC = '02:0f:a0:00:02:63';
const in_set = () => index(lc(sh('nft list set inet orbo_parental blocked 2>/dev/null')), MAC) >= 0;

// Leave the router as we found it.
const saved = readfile('/etc/config/orbo_parental');
call('orbo.accounts', 'remove', { username: 'orbo-fam' });

let res = call('orbo.accounts', 'add', { username: 'orbo-fam', password: PASS, role: 'family' });
check('add a family account', res[0] == 0 && length(filter(res[1]?.accounts ?? [], (a) => a.username == 'orbo-fam' && a.role == 'family')) == 1, res);

let login = null;
cursor().foreach('rpcd', 'login', (s) => { if (s.username == 'orbo-fam') login = s; });
check('its rpcd lists are the orbo-family group', login?.read?.[0] == 'orbo-family' && login?.write?.[0] == 'orbo-family', login);

const sid = conn.call('session', 'login', { username: 'orbo-fam', password: PASS, timeout: 120 })?.ubus_rpc_session;
check('the family account signs in (session login, as LuCI does)', sid != null);

if (sid) {
	for (let c in [['orbo.parental', 'status'], ['orbo.parental', 'pauseGroup'], ['orbo.parental', 'resumeGroup'],
		['session', 'access'], ['session', 'destroy'], ['system', 'board']])
		check(`family may call ${c[0]} ${c[1]}`, access(sid, 'ubus', c[0], c[1]));

	for (let c in [['orbo.parental', 'pause'], ['orbo.parental', 'resume'], ['orbo.parental', 'setGroup'],
		['orbo.parental', 'deleteGroup'], ['orbo.parental', 'setSchedule'],
		['orbo.apply', 'stage'], ['orbo.apply', 'apply'], ['orbo.apply', 'keep'], ['orbo.apply', 'status'],
		['uci', 'get'], ['uci', 'set'], ['uci', 'commit'], ['uci', 'apply'],
		['orbo.accounts', 'list'], ['orbo.admin', 'setPassword'], ['orbo.clients', 'list'], ['orbo.terminal', 'open'],
		['system', 'reboot'], ['system', 'info'], ['file', 'read'], ['file', 'exec'], ['luci-rpc', 'getHostHints'],
		['luci', 'setPassword']])
		check(`family is denied ${c[0]} ${c[1]}`, !access(sid, 'ubus', c[0], c[1]));

	for (let cfg in ['orbo_parental', 'network', 'rpcd'])
		check(`family may not read or write uci ${cfg}`, !access(sid, 'uci', cfg, 'read') && !access(sid, 'uci', cfg, 'write'));

	check('family has no part of the orbo group', !access(sid, 'access-group', 'orbo', 'read'));
	check('family has the orbo-family group', access(sid, 'access-group', 'orbo-family', 'write'));

	if (+sh("ls /usr/share/rpcd/acl.d/ | grep -c '^luci'") > 0)
		check('family has no LuCI group (luci-base)', !access(sid, 'access-group', 'luci-base', 'read'));

	// A staged write with this session is refused by rpcd's uci rights.
	res = call('orbo.apply', 'stage', { ubus_rpc_session: sid, label: 'family test',
		ops: [{ op: 'set', config: 'orbo_parental', section: 'fam_test', values: { paused: '1' } }] });
	check('a change staged with the family session is refused', res[0] != 0, res);
	call('orbo.apply', 'discard', { ubus_rpc_session: sid });
	conn.call('session', 'destroy', { ubus_rpc_session: sid });
}

// pauseGroup / resumeGroup themselves (as rpcd runs them; the ACL above decides who may call them).
const c = cursor();
c.set('orbo_parental', 'fam_test', 'group');
c.set('orbo_parental', 'fam_test', 'name', 'Family test');
c.set('orbo_parental', 'fam_test', 'enabled', '1');
c.set('orbo_parental', 'fam_test', 'mac', [MAC]);
c.commit('orbo_parental');
sh('/usr/libexec/orbo-parental sync');
check('the test group is not paused to begin with', !in_set());

// As on a fresh boot: the plugin makes its own uci delta directory.
sh('rm -rf /var/run/orbo/parental-direct');
res = call('orbo.parental', 'pauseGroup', { group: 'fam_test', minutes: 30 });
const g = filter(res[1]?.groups ?? [], (x) => x.id == 'fam_test')[0];
check('pauseGroup answers the new status', res[0] == 0 && g?.paused == true && g?.state?.blocked == true, res);
check('committed at once: paused 1 in /etc/config/orbo_parental', cursor().get('orbo_parental', 'fam_test', 'paused') == '1');
check('with an end time', +cursor().get('orbo_parental', 'fam_test', 'pause_until') > time());
check('synced: the MAC is in the nftables set', in_set());
check('nothing staged in safe apply', call('orbo.apply', 'status')[1]?.state != 'confirming');
check('no uncommitted uci change left behind', sh('uci changes orbo_parental') == '');

res = call('orbo.parental', 'resumeGroup', { group: 'fam_test' });
check('resumeGroup', res[0] == 0 && filter(res[1]?.groups ?? [], (x) => x.id == 'fam_test')[0]?.paused == false, res);
check('synced: the MAC left the set', !in_set());
check('pauseGroup refuses an unknown group', call('orbo.parental', 'pauseGroup', { group: 'nope_263' })[0] == 2);

// Clean up.
check('remove the family account', call('orbo.accounts', 'remove', { username: 'orbo-fam' })[0] == 0);
if (saved != null)
	writefile('/etc/config/orbo_parental', saved);
sh('/usr/libexec/orbo-parental sync');

printf('%s\n', failures ? `${failures} failure(s)` : 'all passed');
exit(failures ? 1 : 0);
