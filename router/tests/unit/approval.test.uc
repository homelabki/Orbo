// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Device approval (#358): the pure logic (router/lib/orbo/approval.uc), the one-shot script
// (router/libexec/orbo-approval) against fake files, nft and `ip neigh` (seeding, fail open, approve,
// revoke, connections cut), and the rpcd plugin with the real orbo.apply behind it.

'use strict';

import { test, eq, ok, done } from 't';
import { make } from 'fakerpcd';
import * as A from 'orbo.approval';

for (let k, v in {
	UBUS_STATUS_OK: 0, UBUS_STATUS_INVALID_COMMAND: 1, UBUS_STATUS_INVALID_ARGUMENT: 2,
	UBUS_STATUS_METHOD_NOT_FOUND: 3, UBUS_STATUS_NOT_FOUND: 4, UBUS_STATUS_NO_DATA: 5,
	UBUS_STATUS_PERMISSION_DENIED: 6, UBUS_STATUS_TIMEOUT: 7, UBUS_STATUS_NOT_SUPPORTED: 8,
	UBUS_STATUS_UNKNOWN_ERROR: 9, UBUS_STATUS_CONNECTION_FAILED: 10,
})
	global[k] = v;

const NOW = 1798200000;

global.clock = (monotonic) => [global.FAKE.now, 0];
global.time = () => NOW;
global.sleep = () => true;

const SID = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const RULES = '/tmp/orbo/approval/rules.nft';
const INC = A.NFT_INCLUDE;
const INCLUDE = 'table inet orbo_approval {\n}\ninclude "/tmp/orbo/approval/*.nft"\n';
const LAPTOP = '02:00:00:00:00:01', TV = '02:00:00:00:00:02', PRINTER = '02:00:00:00:00:03';
const TABLET = '02:00:00:00:00:04', PAPER = '02:00:00:00:00:05', NEW = '02:00:00:00:00:99';

const IFACES = [
	{ interface: 'loopback', up: true, proto: 'static', l3_device: 'lo' },
	{ interface: 'lan', up: true, proto: 'static', l3_device: 'br-lan' },
	{ interface: 'guest', up: true, proto: 'static', l3_device: 'br-guest' },
	{ interface: 'modem', up: true, proto: 'static', l3_device: 'eth1.2' },
	{ interface: 'wan', up: true, proto: 'static', l3_device: 'eth1', route: [{ target: '0.0.0.0', mask: 0 }] },
	{ interface: 'wg0', up: true, proto: 'wireguard', l3_device: 'wg0' },
];
const FIREWALL = {
	z1: { '.type': 'zone', name: 'lan', network: ['lan'] },
	z2: { '.type': 'zone', name: 'wan', network: ['wan', 'wan6', 'modem'], masq: '1' },
	z3: { '.type': 'zone', name: 'guest', network: 'guest' },
};

/** One entry of the kernel's forwarding database (16 bytes, see orbo.clients parse_fdb). */
function fdb(mac, local) {
	return join('', map(split(mac, ':'), (h) => chr(hex(h)))) + chr(1) + chr(local ? 1 : 0) + '\0\0\0\0\0\0\0\0';
}

function router(enabled) {
	const F = make();

	F.wall = NOW;
	F.dirs = {};
	F.append = true;
	F.committed = { orbo: { main: { '.type': 'orbo' }, ...(enabled ? { approval: { '.type': 'approval', enabled: '1' } } : {}) } };
	F.uciconf = {
		orbo: json(sprintf('%J', F.committed.orbo)),
		network: { lan: { '.type': 'interface', proto: 'static' } },
		firewall: FIREWALL,
		dhcp: { h1: { '.type': 'host', mac: '02:00:00:00:00:03', ip: '192.168.1.9' } },
		orbo_parental: { kids: { '.type': 'group', name: 'Kids', mac: ['02:00:00:00:00:04'] } },
	};
	F.files[INC] = INCLUDE;
	F.files['/tmp/dhcp.leases'] = `0 ${LAPTOP} 192.168.1.10 laptop *\n`;
	F.files['/etc/orbo/notify-known'] = `${TV}\n`;
	F.files['/sys/class/net/br-lan/brforward'] = fdb(PAPER) + fdb('02:00:00:00:00:77', true);
	F.files['/proc/net/nf_conntrack'] = '';
	F.nft = [];
	F.neigh = '';
	F.popen = (cmd) => {
		if (index(cmd, '/usr/sbin/nft -c') == 0)
			return F.nft_fails ? { out: 'Error: syntax error', rc: 1 } : { out: '', rc: 0 };

		if (index(cmd, '/usr/sbin/nft') == 0) {
			push(F.nft, index(cmd, 'delete') > 0 ? 'delete' : F.files[RULES]);
			return { out: '', rc: 0 };
		}

		return { out: index(cmd, 'ip -4 neigh') == 0 ? F.neigh : '', rc: 0 };
	};

	return F;
}

global.FAKE = router();
global.ORBO_APPROVAL_TEST = true;

const here = sourcepath(0, true);
const apply = loadfile(here + '/../../ucode/orbo-apply.uc')()['orbo.apply'];
const api = loadfile(here + '/../../ucode/orbo-approval.uc')()['orbo.approval'];
const script = loadfile(here + '/../../libexec/orbo-approval')();

function reset(enabled) {
	global.FAKE = router(enabled);
	global.FAKE.serve('orbo.apply', apply);
	global.FAKE.dump = { interface: IFACES };
}

const state = () => json(global.FAKE.files[A.STATE] ?? 'null');
const approved = () => sort(keys(A.parse_list(global.FAKE.files[A.LIST]) ?? {}));
const events = () => map(filter(split(global.FAKE.files['/tmp/orbo/events/log'] ?? '', '\n'), length), (l) => json(l).key);

/* ── pure logic ─────────────────────────────────────────────────────── */

test('list: read, damaged, empty', () => {
	eq(A.parse_list('{"v":1,"macs":{"AA:BB:CC:00:00:01":5,"junk":1}}'), { 'aa:bb:cc:00:00:01': 5 });

	for (let bad in [null, '', '{"v":1,"macs":{"aa:bb', '[]', '{"v":2,"macs":{"aa:bb:cc:00:00:01":5}}', '{"v":1,"macs":{}}'])
		eq(A.parse_list(bad), null, `${bad}`);

	eq(A.parse_list(A.list_text({ [LAPTOP]: 1 })), { [LAPTOP]: 1 });
	eq(A.merge({ [LAPTOP]: 1 }, ['02-00-00-00-00-01', 'AA:BB:CC:00:00:01', 'x'], 9), { [LAPTOP]: 1, 'aa:bb:cc:00:00:01': 9 });
});

test('home networks: never an uplink, whatever its protocol', () => {
	eq(A.home_networks({ firewall: FIREWALL }, { interface: IFACES }), [{ name: 'lan', device: 'br-lan' }, { name: 'guest', device: 'br-guest' }]);
	eq(A.home_networks({ firewall: {} }, { interface: [
		{ interface: 'lan', up: true, proto: 'static', l3_device: 'br-lan' },
		{ interface: 'wan', up: true, proto: 'dhcp', l3_device: 'eth1' },
		{ interface: 'modem', up: true, proto: 'static', l3_device: 'eth1' },
		{ interface: 'odd', up: true, proto: 'static', l3_device: 'a"; drop' },
	] }), [{ name: 'lan', device: 'br-lan' }], 'a device shared with an uplink is left out');
});

test('mode: access point, bridge, by hand', () => {
	const route = [{ target: '0.0.0.0', mask: 0 }];

	eq(A.mode_of({ orbo: { mesh: { role: 'ap' } } }, null), 'ap');
	eq(A.mode_of({ orbo: { mesh: { role: 'main' } } }, { interface: IFACES }), null);
	eq(A.mode_of({ network: { r: { '.type': 'interface', proto: 'relay', network: ['lan', 'wwan'] } } }, null), 'bridge');
	eq(A.mode_of({}, { interface: [{ interface: 'lan', up: true, route }] }), 'ap');
	eq(A.mode_of({}, null), null);
});

test('nft rules: only what goes out of the home networks', () => {
	eq(A.nft_rules({ [TV]: 1, [LAPTOP]: 1 }, ['br-lan', 'br-guest', 'br-lan']),
		`add element inet orbo_approval approved { ${LAPTOP}, ${TV} }\n` +
		'add rule inet orbo_approval forward iifname { "br-lan", "br-guest" } oifname != { "br-lan", "br-guest" } ether saddr != @approved counter drop comment "orbo approval"\n');
	eq(A.nft_rules({}, ['br-lan']), '# not enforced\n');
	eq(A.nft_rules({ [TV]: 1 }, []), '# not enforced\n');
	eq(A.nft_check(INCLUDE, 'RULES\n'), 'table inet orbo_approval {\n}\nRULES\n\n');
});

test('cut list: addresses of unapproved home devices', () => {
	const neigh = A.parse_neigh(`192.168.1.10 dev br-lan lladdr ${LAPTOP} REACHABLE\n` +
		`fe80::1 dev br-lan lladdr ${NEW} router STALE\n10.0.0.1 dev eth1 lladdr ${NEW} STALE\n192.168.1.7 dev br-lan FAILED\n`);

	eq(length(neigh), 3);
	eq(A.cut_list(neigh, [{ mac: uc(NEW), ip: '192.168.1.99' }], ['br-lan'], { [LAPTOP]: 1 }), ['192.168.1.99', 'fe80::1']);
});

test('waiting', () => {
	const st = { active: true, macs: { [LAPTOP]: 1 } };

	eq([A.waiting(st, uc(LAPTOP)), A.waiting(st, NEW), A.waiting({ ...st, active: false }, NEW), A.waiting(null, NEW)], [false, true, false, false]);
});

/* ── the script ─────────────────────────────────────────────────────── */

test('off: nothing loaded, nothing written to flash', () => {
	reset();
	eq(script.main('sync'), 0);
	eq(global.FAKE.nft, ['# not enforced\n'], 'once, at boot');
	eq(script.main('sync'), 0);
	eq(length(global.FAKE.nft), 1, 'later config changes load nothing');
	eq([state().enabled, state().active, global.FAKE.files[A.LIST]], [false, false, null]);
});

test('turned on: everything known is approved once', () => {
	reset(true);
	global.FAKE.files[A.SEED] = '1\n';
	eq(script.main('sync'), 0);
	eq(approved(), [LAPTOP, TV, PRINTER, TABLET, PAPER]);
	eq([state().active, state().networks, state().reason], [true, ['lan', 'guest'], null]);
	eq(global.FAKE.files[A.SEED], null, 'marker used');
	ok(index(global.FAKE.nft[-1], 'counter drop') > 0);

	// A device that comes later is not approved by the next sync, and the list is not written again.
	const list = global.FAKE.files[A.LIST];

	global.FAKE.files['/tmp/dhcp.leases'] += `0 ${NEW} 192.168.1.99 phone *\n`;
	script.main('sync');
	eq(global.FAKE.files[A.LIST], list);
	ok(A.waiting(state(), NEW));
});

test('after a reboot: the list is enforced, open connections of others are cut', () => {
	reset(true);
	global.FAKE.append = false;
	global.FAKE.files[A.LIST] = A.list_text({ [LAPTOP]: 1 });
	global.FAKE.neigh = `192.168.1.99 dev br-lan lladdr ${NEW} REACHABLE\n192.168.1.10 dev br-lan lladdr ${LAPTOP} REACHABLE\n`;
	eq(script.main('sync'), 0);
	eq(state().active, true);
	eq(approved(), [LAPTOP]);
	eq(global.FAKE.files['/proc/net/nf_conntrack'], '192.168.1.99\n');
});

test('list missing or damaged: nobody is blocked, it says so once, restart repairs it', () => {
	for (let text in [null, '{"v":1,"ma']) {
		reset(true);

		if (text != null)
			global.FAKE.files[A.LIST] = text;

		script.main('sync');
		eq([state().active, state().reason], [false, 'list']);
		eq(global.FAKE.nft[-1], '# not enforced\n');
		eq(global.FAKE.files[A.LIST], text, 'never rebuilt by itself');
		script.main('sync');
		eq(events(), ['events.approval.not-enforced'], 'one event');
		eq(script.main('approve', NEW), A.EXIT.no_list);
		eq(script.main('restart'), 0);
		eq([state().active, length(approved())], [true, 5]);
	}
});

test('rules refused by nft: the table goes, nobody is blocked', () => {
	reset(true);
	global.FAKE.files[A.LIST] = A.list_text({ [LAPTOP]: 1 });
	global.FAKE.nft_fails = true;
	eq(script.main('sync'), 1);
	eq([state().active, state().reason, state().error], [false, 'nft', 'Error: syntax error']);
	eq([global.FAKE.nft, global.FAKE.files[RULES]], [['delete'], null], 'fw4 finds no broken file either');
});

test('approve and revoke', () => {
	reset(true);
	global.FAKE.append = false;
	global.FAKE.files[A.LIST] = A.list_text({ [LAPTOP]: 1 });
	script.main('sync');
	global.FAKE.neigh = `192.168.1.99 dev br-lan lladdr ${NEW} REACHABLE\n`;

	eq(script.main('approve', uc(NEW)), 0);
	eq(approved(), [LAPTOP, NEW]);
	ok(index(global.FAKE.nft[-1], NEW) > 0);
	eq(events(), ['events.approval.approved']);

	global.FAKE.files['/proc/net/nf_conntrack'] = '';
	eq(script.main('revoke', NEW), 0);
	eq(approved(), [LAPTOP]);
	eq(global.FAKE.files['/proc/net/nf_conntrack'], '192.168.1.99\n', 'its connections are cut');
	eq(script.main('revoke', LAPTOP), A.EXIT.last);
	eq(script.main('approve', 'nope; reboot'), A.EXIT.usage);
	eq(global.FAKE.dirs['/tmp/orbo/approval/lock'], null, 'lock released');
});

test('netifd does not answer: what is enforced stays', () => {
	reset(true);
	global.FAKE.files[A.LIST] = A.list_text({ [LAPTOP]: 1 });
	script.main('sync');
	global.FAKE.dump = null;
	eq(script.main('sync'), 1);
	eq([state().active, length(global.FAKE.nft)], [true, 1]);
});

test('access point: enabled but never enforced', () => {
	reset(true);
	global.FAKE.uciconf.orbo.mesh = { '.type': 'mesh', role: 'ap' };
	global.FAKE.files[A.LIST] = A.list_text({ [LAPTOP]: 1 });
	script.main('sync');
	eq([state().active, state().reason], [false, 'ap']);
});

/* ── the plugin ─────────────────────────────────────────────────────── */

function call(method, args, sid) {
	const replies = [];
	const req = {
		args: { ...(args ?? {}), ...(sid ? { ubus_rpc_session: sid } : {}) },
		reply: (data, code) => push(replies, { code: code ?? 0, data }),
		defer: () => 'deferred',
	};

	api[method].call(req);
	global.FAKE.flush();
	eq(length(replies), 1, `${method}: one reply`);

	return replies[0];
}

test('plugin: setEnabled is staged, approve runs the script', () => {
	reset();
	global.system = (cmd) => {
		const m = match(cmd, /^\/usr\/libexec\/orbo-approval ([a-z]+) ?([0-9a-f:]*) </);

		return m ? script.main(m[1], m[2]) : 0;
	};

	eq(call('status').data, { supported: true, enabled: false, active: false, approved: 0, networks: [] });
	eq(call('setEnabled', { enabled: true }).data.error.fields, { ubus_rpc_session: 'required' });
	eq(call('setEnabled', { enabled: true }, SID).data.state, 'staged');
	ok(global.FAKE.files[A.SEED], 'marker for the sync');
	eq(call('setEnabled', { enabled: false }, SID).code, 0);
	eq(global.FAKE.files[A.SEED], null);

	global.FAKE.uciconf.orbo.approval = { '.type': 'approval', enabled: '1' };
	eq(call('approve', { mac: NEW }).data.error.kind, 'conflict', 'no list yet');
	eq(call('restart').data.approved, 5);
	eq(call('approve', { mac: uc(NEW) }).data, { supported: true, enabled: true, active: true, approved: 6, networks: ['lan', 'guest'] });
	eq(call('revoke', { mac: NEW }).data.approved, 5);
	eq(call('approve', { mac: '$(reboot)' }).data.error.fields, { mac: 'bad-value' });
	eq(call('approve', {}).data.error.fields, { mac: 'required' });

	global.FAKE.uciconf.orbo.mesh = { '.type': 'mesh', role: 'satellite' };
	eq(call('status').data.mode, 'ap');
	eq(call('setEnabled', { enabled: true }, SID).data.error.fields, { enabled: 'not-allowed' });
});

done();
