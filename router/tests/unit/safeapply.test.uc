// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Unit tests of the pure safe-apply logic (router/lib/orbo/safeapply.uc).

'use strict';

import { test, eq, ok, done } from 't';
import * as L from 'orbo.safeapply';

/* ── validate_ops ────────────────────────────────────────────────────── */

test('valid ops of every kind', () => {
	eq(L.validate_ops([
		{ op: 'set', config: 'wireless', section: 'radio1', values: { channel: '44', htmode: 'HE80' } },
		{ op: 'set', config: 'network', section: 'lan', values: { dns: ['1.1.1.1', '9.9.9.9'] } },
		{ op: 'add', config: 'firewall', type: 'rule', values: { name: 'x' } },
		{ op: 'add', config: 'network', type: 'interface', name: 'guest' },
		{ op: 'add', config: 'dhcp', type: 'host-entry' },
		{ op: 'delete', config: 'wireless', section: 'guest' },
		{ op: 'delete', config: 'wireless', section: 'default_radio0', options: ['key'] },
		{ op: 'order', config: 'firewall', sections: ['a', 'b'] },
	], 'Wi-Fi channel'), null);
});

test('empty, missing or oversized change sets', () => {
	eq(L.validate_ops([], null), { ops: 'required' });
	eq(L.validate_ops(null, null), { ops: 'required' });
	eq(L.validate_ops('x', null), { ops: 'required' });

	const many = [];

	for (let i = 0; i <= L.MAX_OPS; i++)
		push(many, { op: 'set', config: 'network', section: 'lan', values: { a: '1' } });

	eq(L.validate_ops(many, null), { ops: 'too-many' });
});

test('labels', () => {
	const ops = [{ op: 'set', config: 'network', section: 'lan', values: { a: '1' } }];
	let long = '';

	for (let i = 0; i <= L.MAX_LABEL; i++)
		long += 'x';

	eq(L.validate_ops(ops, long), { label: 'too-long' });
	eq(L.validate_ops(ops, 42), { label: 'bad-value' });
	eq(L.validate_ops(ops, ''), null);
});

test('field paths for every error', () => {
	eq(L.validate_ops([
		{ op: 'set', config: 'network', section: 'lan' },
		{ op: 'set', config: 'rpcd', section: 'x', values: { a: '1' } },
		{ op: 'set', config: 'net.work', section: 'lan', values: { a: '1' } },
		{ op: 'set', config: 'network', section: '@interface[0]', values: { a: '1' } },
		{ op: 'set', config: 'network', section: 'lan', values: { 'bad name': '1', n: 5, l: ['a', 1] } },
		{ op: 'frob', config: 'network' },
		{ op: 'add', config: 'network', type: '' },
		{ op: 'add', config: 'network', type: 'a b', name: 'x-y' },
		{ op: 'delete', config: 'network', section: 'lan', options: [] },
		{ op: 'delete', config: 'network', section: 'lan', options: ['ok', 'no way'] },
		{ op: 'order', config: 'network', sections: 'lan' },
		7,
		{ op: 'set', section: 'lan', values: { a: '1' } },
	], null), {
		'ops.0.values': 'required',
		'ops.1.config': 'not-allowed',
		'ops.2.config': 'bad-name',
		'ops.3.section': 'bad-name',
		'ops.4.values.bad name': 'bad-name',
		'ops.4.values.n': 'bad-value',
		'ops.4.values.l': 'bad-value',
		'ops.5.op': 'unknown-op',
		'ops.6.type': 'required',
		'ops.7.type': 'bad-name',
		'ops.7.name': 'bad-name',
		'ops.8.options': 'required',
		'ops.9.options.1': 'bad-name',
		'ops.10.sections': 'required',
		'ops.11': 'bad-value',
		'ops.12.config': 'required',
	});
});

test('the writable configs match the ACL', () => {
	eq(sort([...L.CONFIGS]), ['ddns', 'dhcp', 'firewall', 'https-dns-proxy', 'ksmbd', 'minidlna', 'mwan3', 'network', 'orbo', 'orbo_parental', 'poe', 'sqm', 'system', 'upnpd', 'wireless']);
});

/* ── validate_against ────────────────────────────────────────────────── */

test('sections must exist, replaying the change set in order', () => {
	const existing = { network: ['lan', 'wan'], firewall: ['defaults'] };

	eq(L.validate_against([
		{ op: 'set', config: 'network', section: 'lan', values: { a: '1' } },
		{ op: 'add', config: 'network', type: 'interface', name: 'guest' },
		{ op: 'set', config: 'network', section: 'guest', values: { proto: 'static' } },
		{ op: 'order', config: 'network', sections: ['wan', 'lan', 'guest'] },
		{ op: 'delete', config: 'network', section: 'wan', options: ['dns'] },
		{ op: 'set', config: 'network', section: 'wan', values: { a: '1' } },
	], existing), null);

	eq(L.validate_against([
		{ op: 'set', config: 'network', section: 'nope', values: { a: '1' } },
		{ op: 'add', config: 'network', type: 'interface', name: 'lan' },
		{ op: 'delete', config: 'network', section: 'wan' },
		{ op: 'set', config: 'network', section: 'wan', values: { a: '1' } },
		{ op: 'order', config: 'firewall', sections: ['defaults', 'zz'] },
		{ op: 'set', config: 'dhcp', section: 'lan', values: { a: '1' } },
	], existing), {
		'ops.0.section': 'not-found',
		'ops.1.name': 'exists',
		'ops.3.section': 'not-found',
		'ops.4.sections.1': 'not-found',
		'ops.5.section': 'not-found',
	});
});

test('wwan band (#286): a wireless device must exist', () => {
	const existing = { wireless: ['radio0', 'radio1', 'default_radio0', 'wwan'] };

	eq(L.validate_against([
		{ op: 'set', config: 'wireless', section: 'wwan', values: { device: 'radio1' } },
		{ op: 'add', config: 'wireless', type: 'wifi-iface', name: 'guest', values: { device: 'radio0', mode: 'ap' } },
		{ op: 'set', config: 'wireless', section: 'guest', values: { device: '' } },
	], existing), null);

	eq(L.validate_against([
		{ op: 'set', config: 'wireless', section: 'wwan', values: { device: 'radio9' } },
		{ op: 'add', config: 'wireless', type: 'wifi-iface', name: 'guest', values: { device: 'radio7' } },
		{ op: 'set', config: 'network', section: 'wan', values: { device: 'nope' } },
	], { ...existing, network: ['wan'] }), {
		'ops.0.values.device': 'not-found',
		'ops.1.values.device': 'not-found',
	});

	// An empty wireless config (no radio, e.g. a VM): not checked.
	eq(L.validate_against([
		{ op: 'add', config: 'wireless', type: 'wifi-iface', name: 'wwan', values: { device: 'radio0', mode: 'sta' } },
	], { wireless: [] }), null);
});

test('configs_of and first_op_with', () => {
	const ops = [
		{ op: 'set', config: 'wireless' },
		{ op: 'set', config: 'network' },
		{ op: 'set', config: 'wireless' },
	];

	eq(L.configs_of(ops), ['wireless', 'network']);
	eq(L.first_op_with(ops, 'network'), 1);
});

/* ── rpcd calls and labels ───────────────────────────────────────────── */

test('op_call builds rpcd uci arguments', () => {
	eq(L.op_call({ op: 'set', config: 'network', section: 'lan', values: { a: '1' } }, 'S'),
		['set', { config: 'network', ubus_rpc_session: 'S', section: 'lan', values: { a: '1' } }]);
	eq(L.op_call({ op: 'add', config: 'network', type: 'interface' }, 'S'),
		['add', { config: 'network', ubus_rpc_session: 'S', type: 'interface' }]);
	eq(L.op_call({ op: 'add', config: 'network', type: 'interface', name: 'g', values: { a: '1' } }, 'S'),
		['add', { config: 'network', ubus_rpc_session: 'S', type: 'interface', name: 'g', values: { a: '1' } }]);
	eq(L.op_call({ op: 'delete', config: 'network', section: 'lan', options: ['dns'] }, 'S'),
		['delete', { config: 'network', ubus_rpc_session: 'S', section: 'lan', options: ['dns'] }]);
	eq(L.op_call({ op: 'order', config: 'network', sections: ['a'] }, 'S'),
		['order', { config: 'network', ubus_rpc_session: 'S', sections: ['a'] }]);
});

test('label keys', () => {
	eq(L.label_key({ op: 'set', config: 'wireless', section: 'radio1' }), 'wireless.radio1');
	eq(L.label_key({ op: 'add', config: 'network', type: 'interface' }, 'cfg0a1b2c'), 'network.cfg0a1b2c');
	eq(L.label_key({ op: 'add', config: 'network', type: 'interface' }, null), null);
	eq(L.label_key({ op: 'order', config: 'firewall', sections: [] }), 'firewall');
});

test('parse_changes maps rpcd change tuples and labels', () => {
	const changes = {
		wireless: [
			['set', 'radio1', 'channel', '44'],
			['set', 'guest', 'disabled', '0'],
		],
		network: [
			['add', 'cfg0a1b2c', 'interface'],
			['set', 'cfg0a1b2c', 'proto', 'static'],
			['remove', 'wan', 'dns'],
			['remove', 'wan6'],
			['list-add', 'lan', 'dns', '1.1.1.1'],
			['rename', 'lan', 'home'],
			['order', 'lan', 2],
		],
	};
	const labels = { 'wireless.radio1': 'Wi-Fi channel', 'network.cfg0a1b2c': 'Guest network', network: 'Order' };

	eq(L.parse_changes(changes, labels), [
		{ config: 'network', op: 'add', section: 'cfg0a1b2c', value: 'interface', label: 'Guest network' },
		{ config: 'network', op: 'set', section: 'cfg0a1b2c', option: 'proto', value: 'static', label: 'Guest network' },
		{ config: 'network', op: 'remove', section: 'wan', option: 'dns', label: 'Order' },
		{ config: 'network', op: 'remove', section: 'wan6', label: 'Order' },
		{ config: 'network', op: 'list-add', section: 'lan', option: 'dns', value: '1.1.1.1', label: 'Order' },
		{ config: 'network', op: 'rename', section: 'lan', value: 'home', label: 'Order' },
		{ config: 'network', op: 'order', section: 'lan', value: '2', label: 'Order' },
		{ config: 'wireless', op: 'set', section: 'radio1', option: 'channel', value: '44', label: 'Wi-Fi channel' },
		{ config: 'wireless', op: 'set', section: 'guest', option: 'disabled', value: '0' },
	]);
	eq(L.count_changes(changes), 9);
	eq(L.count_changes(null), 0);
	eq(L.parse_changes(null, null), []);
});

test('parse_changes hides an SMB user\'s password hash (#170)', () => {
	const d = L.parse_changes({ ksmbd: [['set', 'user_anna', 'password_hash', 'iEb36u6PsRetBr3YMLdYbA=='], ['set', 'user_anna', 'name', 'anna']] }, {});
	eq(map(d, (c) => c.value), ['(hidden)', 'anna']);
});

/* ── idempotent staging (#245) ─────────────────────────────────────── */

test('same_value: empty means unset, lists compare in order', () => {
	ok(L.same_value(null, ''));
	ok(L.same_value(null, []));
	ok(L.same_value('1', '1'));
	ok(!L.same_value('1', '0'));
	ok(!L.same_value(null, '0'));
	ok(L.same_value(['a', 'b'], ['a', 'b']));
	ok(!L.same_value(['a', 'b'], ['b', 'a']));
	ok(!L.same_value(['a'], 'a'), 'a list is not an option');
});

const BASE = {
	orbo: { dns: { '.type': 'dns', '.anonymous': false, '.index': 0, filtering: '1', blocklist: ['a', 'b'] } },
	network: {
		lan: { '.type': 'interface', '.anonymous': false, '.index': 0, proto: 'static' },
		wan: { '.type': 'interface', '.anonymous': false, '.index': 1, proto: 'dhcp' },
	},
	dhcp: { cfg01411c: { '.type': 'dnsmasq', '.anonymous': true, '.index': 0, domain: 'lan' } },
};

test('stage_plan: only what differs from the committed view', () => {
	const r = L.stage_plan({ orbo: BASE.orbo, network: BASE.network }, {}, [
		{ op: 'set', config: 'orbo', section: 'dns', values: { filtering: '1', blocklist: ['a', 'b'], mode: 'strict' } },
		{ op: 'delete', config: 'orbo', section: 'dns', options: ['nope', 'filtering'] },
		{ op: 'order', config: 'network', sections: ['lan', 'wan'] },
		{ op: 'add', config: 'network', type: 'interface', name: 'guest', values: { proto: 'static' } },
		{ op: 'set', config: 'network', section: 'guest', values: { proto: 'static', ipaddr: '10.0.0.1' } },
		{ op: 'delete', config: 'network', section: 'wan' },
	]);

	eq(r.ops, [
		{ op: 'set', config: 'orbo', section: 'dns', values: { mode: 'strict' } },
		{ op: 'delete', config: 'orbo', section: 'dns', options: ['filtering'] },
		{ op: 'delete', config: 'network', section: 'wan' },
		{ op: 'add', config: 'network', type: 'interface', name: 'guest', values: { proto: 'static', ipaddr: '10.0.0.1' } },
	]);
	eq(r.index, [0, 1, 5, 4]);
	eq(BASE.orbo.dns.filtering, '1', 'base is not modified');

	eq(L.stage_plan({ orbo: BASE.orbo }, {}, [
		{ op: 'set', config: 'orbo', section: 'dns', values: { filtering: '0' } },
		{ op: 'set', config: 'orbo', section: 'dns', values: { filtering: '1' } },
	]).ops, [], 'last write of an option wins within one call');
});

test('stage_plan folds the pending changes with the new ops', () => {
	const pending = {
		orbo: [['set', 'dns', 'filtering', '0'], ['set', 'dns', 'mode', 'strict'], ['list-add', 'dns', 'blocklist', 'c']],
		network: [['order', 'wan', '0'], ['order', 'lan', '1']],
	};

	// on → off → on: back to the committed value, the other pending options stay.
	eq(L.stage_plan({ orbo: BASE.orbo }, pending, [{ op: 'set', config: 'orbo', section: 'dns', values: { filtering: '1' } }]), {
		ops: [{ op: 'set', config: 'orbo', section: 'dns', values: { blocklist: ['a', 'b', 'c'], mode: 'strict' } }],
		index: [null],
	});

	// Nothing new: the pending state again (what a restore replays).
	eq(L.stage_plan({ network: BASE.network }, pending, []).ops, [{ op: 'order', config: 'network', sections: ['wan', 'lan'] }]);
	eq(L.stage_plan({ network: BASE.network }, pending, [{ op: 'order', config: 'network', sections: ['lan', 'wan'] }]).ops, [], 'order back');

	// list-del, rename and a section re-created as another type.
	eq(L.stage_plan({ orbo: BASE.orbo }, { orbo: [['list-del', 'dns', 'blocklist', 'a'], ['remove', 'dns'], ['set', 'dns', 'other'], ['set', 'dns', 'x', '1']] }, []).ops, [
		{ op: 'delete', config: 'orbo', section: 'dns' },
		{ op: 'add', config: 'orbo', type: 'other', name: 'dns', values: { x: '1' } },
	]);
	eq(L.stage_plan({ network: BASE.network }, { network: [['rename', 'lan', 'proto', 'p']] }, []).ops, [
		{ op: 'set', config: 'network', section: 'lan', values: { p: 'static' } },
		{ op: 'delete', config: 'network', section: 'lan', options: ['proto'] },
	]);
});

test('stage_plan: anonymous sections are added by ref, added-then-deleted vanish', () => {
	const pending = { dhcp: [['add', 'cfg0a0b0c', 'host'], ['set', 'cfg0a0b0c', 'name', 'tv'], ['add', 'cfg0d0e0f', 'host'], ['set', 'cfg01411c', 'domain', 'home']] };
	const r = L.stage_plan({ dhcp: BASE.dhcp }, pending, [
		{ op: 'set', config: 'dhcp', section: 'cfg0a0b0c', values: { ip: '192.168.1.5' } },
		{ op: 'delete', config: 'dhcp', section: 'cfg0d0e0f' },
		{ op: 'add', config: 'dhcp', type: 'host', values: { name: 'pc', ip: '' } },
		{ op: 'set', config: 'dhcp', section: 'cfg01411c', values: { domain: 'lan' } },
	]);

	eq(r.ops, [
		{ op: 'add', config: 'dhcp', type: 'host', ref: 'cfg0a0b0c', values: { name: 'tv', ip: '192.168.1.5' } },
		{ op: 'add', config: 'dhcp', type: 'host', ref: '#2', values: { name: 'pc' } },
	]);
	eq(r.index, [0, 2]);

	const names = { 'dhcp.cfg0a0b0c': 'cfg123456', 'dhcp.#2': 'cfg654321' };

	eq(L.resolve_op({ op: 'order', config: 'dhcp', sections: ['cfg0a0b0c', 'cfg01411c'] }, names), { op: 'order', config: 'dhcp', sections: ['cfg123456', 'cfg01411c'] });
	eq(L.resolve_op({ op: 'set', config: 'dhcp', section: 'cfg0a0b0c', values: { a: '1' } }, names), { op: 'set', config: 'dhcp', section: 'cfg123456', values: { a: '1' } });
	eq(L.resolve_op(r.ops[0], names), { op: 'add', config: 'dhcp', type: 'host', values: { name: 'tv', ip: '192.168.1.5' } }, 'no ref left for rpcd');

	const s = { labels: { aa: { 'dhcp.cfg0a0b0c': 'Reserve', 'dhcp.cfg01411c': 'DNS', network: 'Order' } } };

	eq(L.rename_labels(s, 'aa', names).labels.aa, { 'dhcp.cfg123456': 'Reserve', 'dhcp.cfg01411c': 'DNS', network: 'Order' });
	eq(L.rename_labels({}, 'aa', names), {}, 'no labels');
});

test('stage_plan: an order is staged when the final order is not the natural one', () => {
	const pending = { network: [['add', 'cfg000001', 'route']] };

	eq(L.stage_plan({ network: BASE.network }, pending, [{ op: 'order', config: 'network', sections: ['cfg000001', 'lan', 'wan'] }]).ops, [
		{ op: 'add', config: 'network', type: 'route', ref: 'cfg000001' },
		{ op: 'order', config: 'network', sections: ['cfg000001', 'lan', 'wan'] },
	]);
});

test('prune_labels keeps the labels of what is still pending', () => {
	const s = { labels: { [ 'aa' ]: { 'orbo.dns': 'Ad blocking', 'dhcp.x': 'Ad blocking', network: 'Order' }, bb: { 'orbo.dns': 'B' } } };

	eq(L.prune_labels(s, 'aa', { dhcp: [['set', 'x', 'serversfile', '/a']] }).labels,
		{ aa: { 'dhcp.x': 'Ad blocking' }, bb: { 'orbo.dns': 'B' } });
	eq(L.prune_labels(s, 'aa', {}).labels, { bb: { 'orbo.dns': 'B' } });
	eq(L.prune_labels(s, 'zz', {}).labels, { bb: { 'orbo.dns': 'B' } }, 'no labels: unchanged');
});

test('parse_changes folds an option\'s entries into one line', () => {
	const changes = {
		dhcp: [
			['set', 'lan', 'start', '100'],
			['remove', 'lan', 'dhcp_option'],
			['list-add', 'lan', 'dhcp_option', '6,1.1.1.1'],
			['list-add', 'lan', 'dhcp_option', '3,192.168.1.1'],
			['set', 'lan', 'start', '120'],
			['list-add', 'wan', 'dhcp_option', 'x'],
			['set', 'lan', 'leasetime', '12h'],
			['remove', 'lan', 'leasetime'],
			['set', 'cfg01', 'server', '1.1.1.1'],
			['list-add', 'cfg01', 'server', '9.9.9.9'],
			['list-del', 'cfg01', 'server', '1.1.1.1'],
			['remove', 'lan'],
		],
	};

	eq(L.parse_changes(changes, { 'dhcp.lan': 'DHCP' }), [
		{ config: 'dhcp', op: 'set', section: 'lan', option: 'start', value: '120', label: 'DHCP' },
		{ config: 'dhcp', op: 'set', section: 'lan', option: 'dhcp_option', value: ['6,1.1.1.1', '3,192.168.1.1'], label: 'DHCP' },
		{ config: 'dhcp', op: 'list-add', section: 'wan', option: 'dhcp_option', value: 'x' },
		{ config: 'dhcp', op: 'remove', section: 'lan', option: 'leasetime', label: 'DHCP' },
		{ config: 'dhcp', op: 'set', section: 'cfg01', option: 'server', value: ['9.9.9.9'] },
		{ config: 'dhcp', op: 'remove', section: 'lan', label: 'DHCP' },
	]);
	eq(L.count_changes(changes), 6);
});

test('timeouts', () => {
	eq(L.normalize_timeout(null), 60);
	eq(L.normalize_timeout(30), 30);
	eq(L.normalize_timeout(300), 300);
	eq(L.normalize_timeout(29), null);
	eq(L.normalize_timeout(301), null);
	eq(L.normalize_timeout(60.5), null);
	eq(L.normalize_timeout('60'), null);
});

test('labels are remembered per session and pruned', () => {
	let s = L.empty_state();

	s = L.remember_labels(s, 'A', ['wireless.radio1', null], 'Wi-Fi');
	s = L.remember_labels(s, 'A', ['network.lan'], 'LAN');
	s = L.remember_labels(s, 'B', ['network.lan'], null);
	eq(s.labels, { A: { 'wireless.radio1': 'Wi-Fi', 'network.lan': 'LAN' } });

	for (let i = 0; i < L.MAX_LABEL_SESSIONS + 3; i++)
		s = L.remember_labels(s, `S${i}`, ['x.y'], 'z');

	eq(length(s.labels), L.MAX_LABEL_SESSIONS);
	ok(!s.labels.A, 'oldest session dropped');
	ok(s.labels[`S${L.MAX_LABEL_SESSIONS + 2}`], 'newest kept');

	s = L.forget_labels(s, `S${L.MAX_LABEL_SESSIONS + 2}`);
	ok(!s.labels[`S${L.MAX_LABEL_SESSIONS + 2}`], 'forgotten');
});

/* ── health checks ───────────────────────────────────────────────────── */

const DUMP_OK = {
	interface: [
		{ interface: 'lan', up: true, 'ipv4-address': [{ address: '192.168.1.1', mask: 24 }], 'ipv6-address': [], route: [] },
		{ interface: 'wan', up: true, 'ipv4-address': [{ address: '203.0.113.7', mask: 24 }],
			route: [{ target: '0.0.0.0', mask: 0, nexthop: '203.0.113.1' }] },
		{ interface: 'wan6', up: false, route: [] },
	],
};

test('wan', () => {
	eq(L.check_wan(DUMP_OK), { status: 'ok' });
	eq(L.check_wan({ interface: [{ interface: 'wan', up: true, route: [] }] }), { status: 'fail', detail: 'no-default-route' });
	eq(L.check_wan({ interface: [{ interface: 'wan', up: false }, { interface: 'wan6', up: false }] }), { status: 'fail', detail: 'down' });
	eq(L.check_wan({ interface: [{ interface: 'lan', up: true }] }), { status: 'skipped', detail: 'not-configured' });
	eq(L.check_wan({ interface: [{ interface: 'wwan', up: true, route: [{ target: '::', mask: 0 }] }] }), { status: 'ok' });
	eq(L.check_wan(null), { status: 'fail', detail: 'unavailable' });
});

test('lan', () => {
	eq(L.check_lan(DUMP_OK), { status: 'ok' });
	eq(L.check_lan({ interface: [{ interface: 'lan', up: false }] }), { status: 'fail', detail: 'down' });
	eq(L.check_lan({ interface: [{ interface: 'lan', up: true, 'ipv4-address': [] }] }), { status: 'fail', detail: 'no-address' });
	eq(L.check_lan({ interface: [{ interface: 'lan', up: true, 'ipv6-address': [{ address: 'fd00::1', mask: 64 }] }] }), { status: 'ok' });
	eq(L.check_lan({ interface: [] }), { status: 'skipped', detail: 'not-configured' });
	eq(L.check_lan(null), { status: 'fail', detail: 'unavailable' });
});

const TCP = `  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode
   0: 00000000:22B8 00000000:0000 0A 00000000:00000000 00:00000000 00000000     0        0 1001 1 0000000000000000 100 0 0 10 0
   1: 00000000:0050 00000000:0000 0A 00000000:00000000 00:00000000 00000000     0        0 1002 1 0000000000000000 100 0 0 10 0
   2: 0100A8C0:22B9 0200A8C0:D431 01 00000000:00000000 00:00000000 00000000     0        0 1003 1 0000000000000000 100 0 0 10 0
`;
const TCP6 = `  sl  local_address                         remote_address                        st
   0: 00000000000000000000000000000000:22B9 00000000000000000000000000000000:0000 0A 00000000:00000000
`;
const UDP = `   sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode ref pointer drops
  100: 0100007F:0035 00000000:0000 07 00000000:00000000 00:00000000 00000000     0        0 2001 2 0000000000000000 0
`;

test('/proc/net parsing and uhttpd listen values', () => {
	eq(L.proc_net_ports(TCP, '0A'), [8888, 80]);
	eq(L.proc_net_ports(TCP6, '0A'), [8889]);
	eq(L.proc_net_ports(UDP), [53]);
	eq(L.proc_net_ports(null, '0A'), []);
	eq(L.listen_ports(['0.0.0.0:8888', '[::]:8888']), [8888]);
	eq(L.listen_ports('8889'), [8889]);
	eq(L.listen_ports(null), []);
});

const UHTTPD = {
	instance1: { running: true, command: ['/usr/sbin/uhttpd', '-f', '-h', '/www', '-p', '0.0.0.0:80', '-p', '[::]:80'] },
	instance2: { running: true, command: ['/usr/sbin/uhttpd', '-f', '-h', '/www/orbo', '-p', '0.0.0.0:8888', '-s', '0.0.0.0:8889'] },
};

test('ui', () => {
	eq(L.check_ui(UHTTPD, [8888, 8889], [80, 8888]), { status: 'ok' });
	eq(L.check_ui(UHTTPD, [8888, 8889], [80]), { status: 'fail', detail: 'not-listening' });
	eq(L.check_ui({ instance1: UHTTPD.instance1 }, [8888], [80, 8888]), { status: 'fail', detail: 'not-running' });
	eq(L.check_ui({ instance2: { ...UHTTPD.instance2, running: false } }, [8888], [8888]), { status: 'fail', detail: 'not-running' });
	eq(L.check_ui(UHTTPD, null, [8888]), { status: 'skipped', detail: 'not-configured' });
	eq(L.check_ui(null, [8888], [8888]), { status: 'fail', detail: 'not-running' });
});

test('dns', () => {
	eq(L.check_dns({ cfg01411c: { running: true } }, [53, 67]), { status: 'ok' });
	eq(L.check_dns({ cfg01411c: { running: true } }, [67]), { status: 'fail', detail: 'not-listening' });
	eq(L.check_dns({ cfg01411c: { running: false } }, [53]), { status: 'fail', detail: 'not-running' });
	eq(L.check_dns(null, [53]), { status: 'skipped', detail: 'not-configured' });
});

/* ── evaluation and state ────────────────────────────────────────────── */

const ALL_OK = { wan: { status: 'ok' }, lan: { status: 'ok' }, ui: { status: 'ok' }, dns: { status: 'ok' } };

test('checks are pending while services settle, then ok', () => {
	eq(L.evaluate(ALL_OK, ALL_OK, 2, 60), {
		checks: [{ id: 'wan', status: 'pending' }, { id: 'lan', status: 'pending' }, { id: 'ui', status: 'pending' }, { id: 'dns', status: 'pending' }],
		failed: null,
	});
	eq(L.evaluate(ALL_OK, ALL_OK, 6, 60).checks[0], { id: 'wan', status: 'ok' });
});

test('a required check fails after its grace period', () => {
	const obs = { ...ALL_OK, wan: { status: 'fail', detail: 'no-default-route' } };

	eq(L.evaluate(ALL_OK, obs, 10, 60).checks[0], { id: 'wan', status: 'pending', detail: 'no-default-route' });
	eq(L.evaluate(ALL_OK, obs, 10, 60).failed, null);
	eq(L.evaluate(ALL_OK, obs, 30, 60).checks[0], { id: 'wan', status: 'fail', detail: 'no-default-route' });
	eq(L.evaluate(ALL_OK, obs, 30, 60).failed, 'wan');

	// A short timeout shortens the grace so the plugin reverts before rpcd's timer.
	eq(L.evaluate(ALL_OK, obs, 25, 30).failed, 'wan');
	eq(L.evaluate(ALL_OK, { ...ALL_OK, ui: { status: 'fail' } }, 15, 60).failed, 'ui');
	eq(L.evaluate(ALL_OK, { ...ALL_OK, lan: { status: 'fail' }, ui: { status: 'fail' } }, 40, 60).failed, 'lan');
	eq(L.evaluate(ALL_OK, { wan: ALL_OK.wan }, 40, 60).checks[1], { id: 'lan', status: 'fail', detail: 'unavailable' });
});

test('checks that were not ok before apply are skipped, never fatal', () => {
	const base = { ...ALL_OK, wan: { status: 'fail', detail: 'down' }, dns: { status: 'skipped', detail: 'not-configured' } };
	const r = L.evaluate(base, { ...ALL_OK, wan: { status: 'fail' }, dns: { status: 'fail' } }, 59, 60);

	eq(r.failed, null);
	eq(r.checks[0], { id: 'wan', status: 'skipped', detail: 'down-before' });
	eq(r.checks[3], { id: 'dns', status: 'skipped', detail: 'not-configured' });
	eq(L.initial_checks(base)[1], { id: 'lan', status: 'pending' });
});

test('state transitions and the status view', () => {
	let s = L.empty_state();

	eq(L.view(s, null, 0, 100), { state: 'idle', changes: 0, checks: [] });
	eq(L.view(s, null, 3, 100), { state: 'staged', changes: 3, checks: [] });
	eq(L.view(s, 'applying', 3, 100).state, 'applying');

	s = L.remember_labels(s, 'A', ['wireless.radio1'], 'Wi-Fi');
	s = L.start(s, 'A', 60, 3, ALL_OK, 1000);
	eq(s.state, 'confirming');
	eq(s.deadline, 1060);
	eq(L.view(s, null, 0, 1018), {
		state: 'confirming', changes: 3, timeout: 60, seconds_left: 42,
		checks: [{ id: 'wan', status: 'pending' }, { id: 'lan', status: 'pending' }, { id: 'ui', status: 'pending' }, { id: 'dns', status: 'pending' }],
	});
	eq(L.view(s, null, 0, 2000).seconds_left, 0);
	eq(L.view(s, 'rolling-back', 0, 1030).state, 'rolling-back');

	const kept = L.finish(s, 'kept', null, 1795350000);
	eq(kept, { state: 'idle', labels: {}, last: { outcome: 'kept', at: 1795350000, changes: 3, labels: ['Wi-Fi'] } });
	eq(L.view(kept, null, 0, 1030), { state: 'idle', changes: 0, checks: [], last: { outcome: 'kept', at: 1795350000, changes: 3, labels: ['Wi-Fi'] } });

	s = L.remember_labels(L.empty_state(), 'A', ['wireless.radio1'], 'Wi-Fi');
	s = L.start(s, 'A', 60, 3, ALL_OK, 1000);
	const back = L.finish(s, 'rolled-back', 'check:wan', 1795350000);
	eq(back.last, { outcome: 'rolled-back', at: 1795350000, changes: 3, labels: ['Wi-Fi'], reason: 'check:wan' });
	eq(back.labels, { A: { 'wireless.radio1': 'Wi-Fi' } }, 'labels kept for Try again');
	eq(L.view(back, null, 3, 1030).state, 'staged', 'rpcd restored the delta');
});

test('vanished apply: timeout vs lost', () => {
	const s = L.start(L.empty_state(), 'A', 60, 1, ALL_OK, 1000);

	eq(L.vanished(s, 1060), ['rolled-back', 'timeout']);
	eq(L.vanished(s, 1059), ['rolled-back', 'timeout']);
	eq(L.vanished(s, 1020), ['failed', 'lost']);
});

done();
