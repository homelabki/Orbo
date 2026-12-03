#!/usr/bin/ucode
// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Runs on the router (QEMU image, orbo installed): `ucode /path/to/ports.uc`, exit 0 = pass.
//
// orbo.ports against the real rpcd, netifd and board.json. The armsr VM has two NICs
// (eth0 = LAN, eth1 = WAN), so this checks what it has: the layout, link state, roles read from
// the stock config, validation over /ubus, and setRoles staging through orbo.apply with the
// roles → UCI → roles round trip in the session delta, the user's port order (#212), and repeater mode (no WAN port once a
// Wi-Fi uplink is staged, #182). Nothing is applied (any role change on a
// two-port VM cuts the LAN the test runs over); tests/integration/run.sh checks "You are here"
// from the host.

import * as ubus from 'ubus';
import { cursor } from 'uci';
import { readfile, popen, writefile, unlink } from 'fs';

const conn = ubus.connect();
let failures = 0;

function check(name, cond, detail) {
	printf('%s %s%s\n', cond ? 'ok  ' : 'FAIL', name, (!cond && detail != null) ? sprintf(' — %J', detail) : '');
	if (!cond) failures++;
	return cond;
}

function session() {
	const sid = conn.call('session', 'create', { timeout: 300 }).ubus_rpc_session;
	const objects = [];

	for (let c in ['dhcp', 'firewall', 'mwan3', 'network', 'orbo', 'system', 'wireless'])
		push(objects, [c, 'read'], [c, 'write']);

	conn.call('session', 'grant', { ubus_rpc_session: sid, scope: 'uci', objects });
	conn.call('session', 'grant', { ubus_rpc_session: sid, scope: 'ubus', objects: [['orbo.apply', '*'], ['orbo.ports', '*']] });
	return sid;
}

const ports = (sid, method, args) => conn.call('orbo.ports', method, { ...(args ?? {}), ...(sid ? { ubus_rpc_session: sid } : {}) });
const apply = (sid, method, args) => conn.call('orbo.apply', method, { ...(args ?? {}), ubus_rpc_session: sid });

/** Through uhttpd's /ubus on 8888, so error bodies arrive: [status, body]. */
function http_call(sid, object, method, args) {
	writefile('/tmp/orbo-ports-req.json', sprintf('%J', { jsonrpc: '2.0', id: 1, method: 'call', params: [sid, object, method, args] }));
	const p = popen("uclient-fetch -q -O - --header 'Content-Type: application/json' --post-file /tmp/orbo-ports-req.json http://127.0.0.1:8888/ubus 2>/dev/null", 'r');
	const out = p.read('all');
	p.close();
	unlink('/tmp/orbo-ports-req.json');
	try { return json(out)?.result; } catch (e) { return out; }
}

const same = (a, b) => sprintf('%J', a) == sprintf('%J', b);

const board = json(readfile('/etc/board.json') ?? '{}');
printf('board.json network: %J\n', board.network);

const A = session();

/* layout and live state ─────────────────────────────────────────────── */

const list = ports(A, 'list')?.ports;

check('list answers', type(list) == 'array' && length(list) >= 2, list);
check('ports in panel order: eth1 (WAN), eth0', same(map(list ?? [], (p) => p.device), ['eth1', 'eth0']), list);
check('labels and indexes', same(map(list ?? [], (p) => [p.label, p.index]), [['eth1', 0], ['eth0', 1]]), list);

const eth0 = filter(list ?? [], (p) => p.device == 'eth0')[0];

check('eth0 is LAN, carrier up', eth0?.role == 'lan' && eth0?.suggested == 'lan' && eth0?.carrier === true, eth0);
check('eth1 is WAN', filter(list ?? [], (p) => p.device == 'eth1')[0]?.role == 'wan', list);
check('at most one request port', length(filter(list ?? [], (p) => p.is_request_port)) <= 1, list);
check('every port has the PortInfo fields', length(filter(list ?? [], (p) =>
	type(p.carrier) == 'bool' && type(p.devices) == 'int' && type(p.is_request_port) == 'bool' && (p.speed == null || p.carrier))) == length(list ?? []), list);

/* roles ─────────────────────────────────────────────────────────────── */

const STOCK = { eth1: 'wan', eth0: 'lan' };
let r = ports(A, 'getRoles');

check('getRoles: stock roles and suggested', same(r, { roles: STOCK, suggested: STOCK }), r);

let s = ports(A, 'setRoles', { roles: STOCK });
check('setRoles with the current roles stages nothing', s?.state == 'idle' && s?.changes == 0, s);

let h = http_call(A, 'orbo.ports', 'setRoles', { roles: { eth0: 'wan', eth1: 'lan', eth9: 'lan' } });
check('over /ubus: unknown port → [2, roles.eth9 not-found]', h?.[0] == 2 && h?.[1]?.error?.fields?.['roles.eth9'] == 'not-found', h);
h = http_call(A, 'orbo.ports', 'setRoles', { roles: { eth0: 'lan', eth1: 'lan' } });
check('over /ubus: no WAN → roles no-wan', h?.[0] == 2 && h?.[1]?.error?.fields?.roles == 'no-wan', h);
h = http_call(A, 'orbo.ports', 'list', {});
check('over /ubus: list answers through a deferred reply', h?.[0] == 0 && length(h?.[1]?.ports ?? []) == 2, h);
check('nothing staged after refusals', apply(A, 'status')?.changes == 0);

const committed_net = sprintf('%J', conn.call('uci', 'get', { config: 'network' })?.values);

/* staging and the round trip ───────────────────────────────────────── */

for (let roles in [
	{ eth1: 'wan', eth0: 'iot' },
	{ eth1: 'lan', eth0: 'wan' },
	{ eth1: 'wan', eth0: 'guest' },
	{ eth1: 'wan2', eth0: 'wan' },
	{ eth1: 'off', eth0: 'wan' },
	STOCK,
]) {
	s = ports(A, 'setRoles', { roles });
	check(`setRoles ${sprintf('%J', roles)} staged`, s?.state == 'staged' || (same(roles, STOCK) && s != null), s);
	r = ports(A, 'getRoles')?.roles;
	check(`  getRoles gives it back`, same(r, roles), r);
	check(`  list agrees`, same(map(ports(A, 'list')?.ports ?? [], (p) => [p.device, p.role]), [['eth1', roles.eth1], ['eth0', roles.eth0]]));
}

const diff = apply(A, 'diff')?.changes ?? [];

check('diff: labelled Port roles', length(diff) > 0 && length(filter(diff, (c) => c.label != 'Port roles')) == 0, diff);
check('diff: network, dhcp and firewall (guest/iot pools and zones)',
	same(sort(uniq(map(diff, (c) => c.config))), ['dhcp', 'firewall', 'network']), uniq(map(diff, (c) => c.config)));
check('committed config untouched', sprintf('%J', conn.call('uci', 'get', { config: 'network' })?.values) == committed_net);
check('getRoles without a session reads the committed roles', same(ports(null, 'getRoles')?.roles, STOCK));

// Staged ops must be what netifd accepts: the staged view has VLAN 1/30/40 on br-lan and lan on br-lan.1.
const staged = conn.call('uci', 'get', { config: 'network', ubus_rpc_session: A })?.values ?? {};
const vlans = filter(values(staged), (v) => v['.type'] == 'bridge-vlan');

check('staged: bridge VLANs 1, 30, 40', same(sort(map(vlans, (v) => v.vlan)), ['1', '30', '40']), vlans);
check('staged: lan on br-lan.1', staged.lan?.device == 'br-lan.1', staged.lan);

apply(A, 'discard');
check('discarded', apply(A, 'status')?.state == 'idle');
check('roles back to stock', same(ports(A, 'getRoles')?.roles, STOCK));

/* port order (#212): orbo.main.port_order, staged like any orbo.main preference ── */

const po = apply(A, 'stage', { label: 'Port order', ops: [{ op: 'set', config: 'orbo', section: 'main', values: { port_order: ['eth0', 'eth1'] } }] });
check('port order: staged', po?.state == 'staged', po);
check('port order: list in the staged order, indexes renumbered',
	same(map(ports(A, 'list')?.ports ?? [], (p) => [p.device, p.index]), [['eth0', 0], ['eth1', 1]]), ports(A, 'list'));
check('port order: without a session, board order', same(map(ports(null, 'list')?.ports ?? [], (p) => p.device), ['eth1', 'eth0']));
apply(A, 'discard');
check('port order: discarded, board order again', same(map(ports(A, 'list')?.ports ?? [], (p) => p.device), ['eth1', 'eth0']));

/* repeater mode (#182): no WAN port once a Wi-Fi uplink is staged ───── */

// The VM has no radio: an empty wireless config is enough to stage the sta interface.
const made_wireless = readfile('/etc/config/wireless') == null;

if (made_wireless)
	writefile('/etc/config/wireless', '');

const REPEATER = { eth1: 'lan', eth0: 'lan' };
const wwan = apply(A, 'stage', { label: 'Repeater mode: internet from Upstairs', ops: [
	{ op: 'add', config: 'wireless', type: 'wifi-iface', name: 'wwan', values: { device: 'radio0', mode: 'sta', network: 'wwan', ssid: 'Upstairs', encryption: 'psk2', key: 'upstairs-pass' } },
	{ op: 'add', config: 'network', type: 'interface', name: 'wwan', values: { proto: 'dhcp', metric: '30' } },
] });

check('repeater: Wi-Fi uplink staged', wwan?.state == 'staged', wwan);
s = ports(A, 'setRoles', { roles: REPEATER });
check('repeater: setRoles without a WAN port is accepted with the Wi-Fi uplink staged', s?.state == 'staged', s);
check('repeater: getRoles gives it back', same(ports(A, 'getRoles')?.roles, REPEATER));

const rnet = conn.call('uci', 'get', { config: 'network', ubus_rpc_session: A })?.values ?? {};

check('repeater: wan disabled, eth1 in br-lan', rnet.wan?.disabled == '1' &&
	length(filter(values(rnet), (d) => d.name == 'br-lan' && 'eth1' in (d.ports ?? []))) == 1, rnet);
check('repeater: wan6 follows wan through @wan', rnet.wan6 == null || rnet.wan6.device == '@wan', rnet.wan6);

const rmwan = conn.call('uci', 'get', { config: 'mwan3', ubus_rpc_session: A })?.values;

if (rmwan != null)
	check('repeater: mwan3 on the Wi-Fi uplink only (policy single)', rmwan.default_rule_v4?.use_policy == 'single' &&
		rmwan.wwan?.enabled == '1' && rmwan.wan?.enabled != '1', rmwan);

check('repeater: two labelled change sets', same(sort(uniq(map(apply(A, 'diff')?.changes ?? [], (c) => c.label))),
	['Port roles', 'Repeater mode: internet from Upstairs']));

apply(A, 'discard');
check('repeater: discarded, roles back to stock', apply(A, 'status')?.state == 'idle' && same(ports(A, 'getRoles')?.roles, STOCK));
h = http_call(A, 'orbo.ports', 'setRoles', { roles: REPEATER });
check('repeater: without the Wi-Fi uplink, no WAN is refused again', h?.[0] == 2 && h?.[1]?.error?.fields?.roles == 'no-wan', h);

if (made_wireless)
	unlink('/etc/config/wireless');

conn.call('session', 'destroy', { ubus_rpc_session: A });

printf('%s\n', failures ? `${failures} failure(s)` : 'all passed');
exit(failures ? 1 : 0);
