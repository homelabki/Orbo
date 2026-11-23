// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Port roles ↔ UCI (docs/api.md › UCI mapping, "ports → network"): the DSA / bridge-VLAN
// translation used by `orbo.wizard stage` (#35) and meant to be reused by `orbo.ports` (#25).
// Pure: works on a UCI snapshot (see orbo.uciops) and /etc/board.json, no I/O.
// Installed as /usr/share/ucode/orbo/ports.uc, imported as 'orbo.ports'.
//
// Layout written:
// - every `lan`/`guest`/`iot` port is a port of the `br-lan` bridge (created when the board has none);
// - with a guest or IoT port (or bridge VLANs already there) the bridge filters VLANs: one
//   `bridge-vlan` per role (`lan` 1, `iot` 30, `guest` 40, ports untagged `<port>:u*`) and `lan` on
//   `br-lan.1`; without one the bridge stays plain;
// - `wan`/`wan2` use the port as `device` (a PPPoE VLAN `<port>.<vid>` is kept), an unused uplink
//   is `disabled 1`;
// - `off` ports leave the bridge and get a `device` section with `enabled 0`;
// - guest and IoT get their interface, DHCP pool and firewall zone (forward to `wan` only, DNS and
//   DHCP input allowed) when a port or a Wi-Fi network uses them. Existing ones are kept.

'use strict';

import * as U from 'orbo.uciops';

const ROLES = ['wan', 'wan2', 'lan', 'guest', 'iot', 'off'];
const BRIDGED = ['lan', 'guest', 'iot'];

/** VLAN per bridged role. */
const VLAN = { lan: '1', iot: '30', guest: '40' };

/** Subnet of a guest or IoT network the first time it is created. */
const DEFAULT_SUBNET = {
	guest: { address: '192.168.40.1', mask: 24 },
	iot: { address: '192.168.30.1', mask: 24 },
};

const BRIDGE = 'br-lan';

function san(s) {
	return replace(s, /[^A-Za-z0-9_]/g, '_');
}

/**
 * Ethernet ports of the board from /etc/board.json (parsed): WAN first, then the LAN ports, as
 * `[{ device, suggested }]`. `suggested` is the board default (`wan` → wan, the rest lan).
 */
function board_ports(board) {
	const out = [], seen = {};
	const net = board?.network ?? {};

	const add = (dev, role) => {
		if (type(dev) == 'string' && length(dev) && !seen[dev]) {
			seen[dev] = true;
			push(out, { device: dev, suggested: role });
		}
	};

	add(net.wan?.device, 'wan');

	for (let p in net.wan?.ports ?? [])
		add(p, 'wan');

	for (let p in net.lan?.ports ?? [])
		add(p, 'lan');

	add(net.lan?.device, 'lan');

	return out;
}

function devices_of(ports) {
	return map(ports, (p) => p.device);
}

function bridge_vlans(cfg) {
	return filter(U.sections(cfg, 'network', 'bridge-vlan'), (s) => U.opt(s, 'device') == BRIDGE);
}

function bridge_of(cfg) {
	for (let s in U.sections(cfg, 'network', 'device'))
		if (U.opt(s, 'name') == BRIDGE)
			return s;

	return null;
}

/** Port device sections (not bridges), by port name. */
function port_section(cfg, dev) {
	for (let s in U.sections(cfg, 'network', 'device'))
		if (U.opt(s, 'name') == dev && U.opt(s, 'type') == null)
			return s;

	return null;
}

/** The port under an uplink device: "wan" for "wan" and "wan.835". */
function base_device(dev) {
	const m = match(dev ?? '', /^(.+)\.[0-9]+$/);

	return m ? m[1] : dev;
}

/**
 * Current role of every port, read back from `network` (the inverse of `port_ops`). A port in the
 * bridge that Orbo cannot place on one role (e.g. tagged on several VLANs only) is `lan`.
 */
function roles_of(cfg, ports) {
	const roles = {};

	for (let d in devices_of(ports))
		roles[d] = 'off';

	const br = bridge_of(cfg);
	const vlans = bridge_vlans(cfg);
	const in_bridge = U.list(br, 'ports');

	for (let role in ['lan', 'iot', 'guest'])
		for (let s in vlans)
			if (U.opt(s, 'vlan') == VLAN[role])
				for (let p in U.list(s, 'ports')) {
					const d = split(p, ':')[0];

					if (roles[d] == 'off' && index(p, ':t') < 0)
						roles[d] = role;
				}

	for (let d in in_bridge)
		if (roles[d] == 'off')
			roles[d] = 'lan';

	const lan_dev = U.opt(cfg?.network?.lan, 'device');

	if (lan_dev && roles[lan_dev] == 'off')
		roles[lan_dev] = 'lan';

	for (let wan in ['wan', 'wan2']) {
		const s = cfg?.network?.[wan];
		const d = base_device(U.opt(s, 'device'));

		if (d && d in roles && U.opt(s, 'disabled') != '1')
			roles[d] = wan;
	}

	for (let d in keys(roles)) {
		const ps = port_section(cfg, d);

		if (ps && U.opt(ps, 'enabled') == '0')
			roles[d] = 'off';
	}

	return roles;
}

function suggested_of(ports) {
	const out = {};

	for (let p in ports)
		out[p.device] = p.suggested;

	return out;
}

/**
 * Checks a role map. Field keys are `<prefix><device>` (or `<prefix>` without the dot for the whole
 * map): `required`, `bad-value`, `not-found`, `too-many` (two ports on one uplink), `no-wan` (unless
 * `opts.wan_optional`), `request-port` (warning; error when the browser's port would be `off`).
 * Returns { errors: [{ field, code }], warnings: [...] }.
 */
function validate_roles(ports, roles, prefix, opts) {
	const errors = [], warnings = [];
	const e = (f, code) => push(errors, { field: f, code });
	const devs = devices_of(ports);

	if (type(roles) != 'object') {
		e(rtrim(prefix, '.'), 'required');
		return { errors, warnings };
	}

	for (let d in devs) {
		const r = roles[d];

		if (r == null)
			e(prefix + d, 'required');
		else if (!(r in ROLES))
			e(prefix + d, 'bad-value');
	}

	for (let d in keys(roles))
		if (!(d in devs))
			e(prefix + d, 'not-found');

	for (let wan in ['wan', 'wan2']) {
		const on = filter(devs, (d) => roles[d] == wan);

		for (let i = 1; i < length(on); i++)
			e(prefix + on[i], 'too-many');
	}

	if (!opts?.wan_optional && !length(filter(devs, (d) => roles[d] == 'wan')))
		e(rtrim(prefix, '.'), 'no-wan');

	const here = opts?.request_port;

	if (here && roles[here] != null && roles[here] != 'lan')
		push(roles[here] == 'off' ? errors : warnings, { field: prefix + here, code: 'request-port' });

	return { errors, warnings };
}

/** Guest or IoT network: interface, DHCP pool and firewall zone, created when missing. */
function side_network(b, id, device) {
	const cfg = b.cfg;

	if (b.has('network', id)) {
		if (device != null)
			b.set('network', id, { device });
	}
	else {
		const sub = DEFAULT_SUBNET[id];

		b.ensure('network', 'interface', id, { device, proto: 'static', ipaddr: `${sub.address}/${sub.mask}` });
	}

	if (!b.has('dhcp', id))
		b.ensure('dhcp', 'dhcp', id, { interface: id, start: '100', limit: '150', leasetime: '12h' });

	const zone = U.find(cfg, 'firewall', 'zone', 'name', id);

	if (zone) {
		const nets = U.list(zone, 'network');

		if (!(id in nets))
			b.set('firewall', zone['.name'], { network: [...nets, id] });

		return;
	}

	const Id = uc(substr(id, 0, 1)) + substr(id, 1);

	b.ensure('firewall', 'zone', `orbo_${id}`, { name: id, network: [id], input: 'REJECT', output: 'ACCEPT', forward: 'REJECT' });
	b.ensure('firewall', 'forwarding', `orbo_${id}_wan`, { src: id, dest: 'wan' });
	b.ensure('firewall', 'rule', `orbo_${id}_dns`,
		{ name: `Allow-${Id}-DNS`, src: id, dest_port: '53', proto: ['tcp', 'udp'], target: 'ACCEPT' });
	b.ensure('firewall', 'rule', `orbo_${id}_dhcp`,
		{ name: `Allow-${Id}-DHCP`, src: id, dest_port: '67', proto: 'udp', family: 'ipv4', target: 'ACCEPT' });
}

/**
 * Adds to builder `b` (orbo.uciops) the ops that give the ports `roles`. `used` lists the side
 * networks a Wi-Fi network serves (`{ guest: true }`), so they get created without a port.
 */
function port_ops(b, ports, roles, used) {
	const cfg = b.cfg;
	const devs = devices_of(ports);
	const by_role = (r) => filter(devs, (d) => roles[d] == r);
	const bridged = filter(devs, (d) => roles[d] in BRIDGED);
	const lan_if = cfg?.network?.lan;
	const lan_dev = U.opt(lan_if, 'device');
	const vlans = bridge_vlans(cfg);
	const vlan_mode = length(vlans) > 0 || length(by_role('guest')) > 0 || length(by_role('iot')) > 0;
	let br = bridge_of(cfg);

	// Bridge
	if (br)
		b.set('network', br['.name'], { ports: bridged });
	else if (vlan_mode || join(' ', bridged) != (lan_dev ?? '')) {
		b.ensure('network', 'device', 'br_lan', { name: BRIDGE, type: 'bridge', ports: bridged });
		br = { '.name': 'br_lan' };
	}

	if (lan_if && br) {
		const want = vlan_mode ? `${BRIDGE}.${VLAN.lan}` : (lan_dev == `${BRIDGE}.${VLAN.lan}` ? lan_dev : BRIDGE);

		b.set('network', 'lan', { device: want });
	}

	// One bridge VLAN per role
	if (vlan_mode)
		for (let role in ['lan', 'iot', 'guest']) {
			const tagged = map(by_role(role), (d) => `${d}:u*`);
			let s = null;

			for (let x in vlans)
				if (U.opt(x, 'vlan') == VLAN[role])
					s ??= x;

			if (s)
				b.set('network', s['.name'], { ports: tagged });
			else if (length(tagged) || role == 'lan')
				b.ensure('network', 'bridge-vlan', `br_lan_vlan${VLAN[role]}`, { device: BRIDGE, vlan: VLAN[role], ports: tagged });
		}

	// Guest and IoT networks
	for (let id in ['guest', 'iot']) {
		const has_port = length(by_role(id)) > 0;

		if (!has_port && !used?.[id])
			continue;

		let device = null;

		if (has_port)
			device = `${BRIDGE}.${VLAN[id]}`;
		else if (!b.has('network', id)) {
			device = `br-${id}`;
			b.ensure('network', 'device', `br_${id}`, { name: device, type: 'bridge', bridge_empty: '1' });
		}

		side_network(b, id, device);
	}

	// Uplinks
	const wan_zone = U.find(cfg, 'firewall', 'zone', 'name', 'wan');

	for (let wan in ['wan', 'wan2']) {
		const dev = by_role(wan)[0];
		const s = cfg?.network?.[wan];

		if (dev) {
			const cur = U.opt(s, 'device');
			const device = base_device(cur) == dev ? cur : dev;

			if (s)
				b.set('network', wan, { device, disabled: '' });
			else
				b.ensure('network', 'interface', wan, { device, proto: 'dhcp' });

			if (wan == 'wan' && U.opt(cfg?.network?.wan6, 'device') != null && substr(U.opt(cfg.network.wan6, 'device'), 0, 1) != '@')
				b.set('network', 'wan6', { device: dev });

			if (wan == 'wan2' && wan_zone && !('wan2' in U.list(wan_zone, 'network')))
				b.set('firewall', wan_zone['.name'], { network: [...U.list(wan_zone, 'network'), 'wan2'] });
		}
		else if (s && U.opt(s, 'disabled') != '1')
			b.set('network', wan, { disabled: '1' });
	}

	// Unused ports
	for (let d in devs) {
		const ps = port_section(cfg, d);

		if (roles[d] == 'off') {
			if (ps)
				b.set('network', ps['.name'], { enabled: '0' });
			else
				b.ensure('network', 'device', `port_${san(d)}`, { name: d, enabled: '0' });
		}
		else if (ps && U.opt(ps, 'enabled') == '0')
			b.set('network', ps['.name'], { enabled: '' });
	}
}

export {
	ROLES,
	VLAN,
	DEFAULT_SUBNET,
	board_ports,
	devices_of,
	base_device,
	roles_of,
	suggested_of,
	validate_roles,
	port_ops
};
