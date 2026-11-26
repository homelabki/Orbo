#!/usr/bin/ucode
// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Runs on the router (QEMU image, orbo installed): `ucode /path/to/portfwd.uc`, exit 0 = pass.
// Takes about 1 minute.
//
// Port forwarding (#50) is UI-only: the Firewall screen stages fw4 `redirect` sections through
// orbo.apply. This checks those exact change sets against the real fw4, rpcd and procd:
//   1. add `orbo_pf_test` (wan TCP 25565 → 192.168.1.15) → apply → keep: fw4 has the DNAT rule
//   2. a redirect made in LuCI (with options Orbo does not edit) is edited by `set` of the changed
//      options only: its other options survive, fw4 follows the new address
//   3. off (`enabled '0'`) removes the DNAT, on (delete `enabled`) brings it back
//   4. delete: the rules are gone, the redirects are as before.

import * as ubus from 'ubus';
import { cursor } from 'uci';
import { popen } from 'fs';

const conn = ubus.connect();
let failures = 0;

function check(name, cond, detail) {
	printf('%s %s%s\n', cond ? 'ok  ' : 'FAIL', name, (!cond && detail != null) ? sprintf(' — %J', detail) : '');
	if (!cond) failures++;
	return cond;
}

function sh(cmd) {
	const p = popen(cmd + ' 2>&1', 'r');
	const out = p.read('all');
	p.close();
	return out;
}

function session() {
	const s = conn.call('session', 'create', { timeout: 300 });
	const sid = s.ubus_rpc_session;
	const objects = [];

	for (let c in ['dhcp', 'firewall', 'mwan3', 'network', 'orbo', 'system', 'wireless'])
		push(objects, [c, 'read'], [c, 'write']);

	conn.call('session', 'grant', { ubus_rpc_session: sid, scope: 'uci', objects });
	conn.call('session', 'grant', { ubus_rpc_session: sid, scope: 'ubus', objects: [['orbo.apply', '*']] });
	return sid;
}

const sid = session();
const api = (method, args) => conn.call('orbo.apply', method, { ...(args ?? {}), ubus_rpc_session: sid });

function wait_until(what, fn, seconds) {
	for (let i = 0; i < seconds; i++) {
		const v = fn();

		if (v)
			return v;

		sleep(1000);
	}

	return check(`${what} within ${seconds} s`, false);
}

// Stage → apply → keep, the way the UI does after "Keep changes".
function apply_keep(what, ops) {
	let s = api('stage', { ops, label: `Port forward: ${what}` });
	if (!check(`${what}: staged`, s?.state == 'staged', s))
		return false;
	s = api('apply', { timeout: 60 });
	check(`${what}: confirming`, s?.state == 'confirming', s);
	s = api('keep');
	return check(`${what}: kept`, s?.state == 'idle' && s?.last?.outcome == 'kept', s);
}

const ruleset = () => sh('nft list ruleset');
// nft prints `dnat ip to 192.168.1.15:25565` in fw4's inet table (`dnat to` in older releases).
const has_dnat = (ip, port) => index(ruleset(), `to ${ip}:${port}`) >= 0;
const dnat = (ip, port) => { wait_until(`fw4 DNAT to ${ip}:${port}`, () => has_dnat(ip, port), 20); };
const no_dnat = (ip, port) => { wait_until(`no DNAT to ${ip}:${port}`, () => !has_dnat(ip, port), 20); };

function redirects() {
	const names = [];

	cursor().foreach('firewall', 'redirect', (s) => { push(names, s['.name']); });
	return names;
}

const before = redirects();

/* 1. add ─────────────────────────────────────────────────────────────── */

apply_keep('Minecraft', [{
	op: 'add', config: 'firewall', type: 'redirect', name: 'orbo_pf_test',
	values: {
		name: 'Minecraft server', proto: 'tcp', src_dport: '25565', dest: 'lan',
		dest_ip: '192.168.1.15', dest_port: '25565', src: 'wan', target: 'DNAT',
	},
}]);
check('section committed', cursor().get('firewall', 'orbo_pf_test', 'src_dport') == '25565');
dnat('192.168.1.15', '25565');
check('fw4 matches the port', index(ruleset(), 'tcp dport 25565') >= 0);

/* 2. a LuCI redirect keeps the options Orbo does not edit ────────────── */

// Written with the uci CLI, the way LuCI's rpcd uci calls end up on flash (an anonymous section).
const luci = trim(sh('uci add firewall redirect'));
sh(`uci set firewall.${luci}.name=Camera; uci set firewall.${luci}.src=wan; ` +
	`uci set firewall.${luci}.src_dport=8443; uci set firewall.${luci}.dest_ip=192.168.1.90; ` +
	`uci set firewall.${luci}.reflection=0; uci add_list firewall.${luci}.proto=tcp; ` +
	`uci add_list firewall.${luci}.proto=udp; uci commit firewall`);
check('LuCI redirect committed', match(luci, /^cfg[0-9a-f]+$/) != null && cursor().get('firewall', luci, 'src_dport') == '8443',
	{ luci, section: cursor().get_all('firewall', luci) });
sh('/etc/init.d/firewall reload');
dnat('192.168.1.90', '8443');

apply_keep('Camera', [{ op: 'set', config: 'firewall', section: luci, values: { dest_ip: '192.168.1.91' } }]);
let c = cursor();
check('LuCI options kept', c.get('firewall', luci, 'reflection') == '0' && length(c.get('firewall', luci, 'proto')) == 2,
	c.get_all('firewall', luci));
dnat('192.168.1.91', '8443');
no_dnat('192.168.1.90', '8443');

/* 3. off and on ──────────────────────────────────────────────────────── */

apply_keep('off', [{ op: 'set', config: 'firewall', section: 'orbo_pf_test', values: { enabled: '0' } }]);
no_dnat('192.168.1.15', '25565');
apply_keep('on', [{ op: 'delete', config: 'firewall', section: 'orbo_pf_test', options: ['enabled'] }]);
check('enabled option removed', cursor().get('firewall', 'orbo_pf_test', 'enabled') == null);
dnat('192.168.1.15', '25565');

/* 4. delete ──────────────────────────────────────────────────────────── */

apply_keep('delete', [
	{ op: 'delete', config: 'firewall', section: 'orbo_pf_test' },
	{ op: 'delete', config: 'firewall', section: luci },
]);
no_dnat('192.168.1.15', '25565');
no_dnat('192.168.1.91', '8443');
check('redirects as before', sprintf('%J', redirects()) == sprintf('%J', before), redirects());

conn.call('session', 'destroy', { ubus_rpc_session: sid });
printf('%s\n', failures ? `${failures} failure(s)` : 'all passed');
exit(failures ? 1 : 0);
