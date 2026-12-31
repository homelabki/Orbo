// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Pure logic of switch mode (#401): Orbo on a managed switch, behind the main router. It is access point mode
// (orbo.mesh, `role 'switch'`: address by DHCP, no DHCP server, no NAT) with a network per port:
//   lan    Home, untagged
//   trunk  Home untagged, Guest (VLAN 40) and Smart home (VLAN 30) tagged: the main router (its LAN ports
//          carry the same when it shares them, #353), access points, other switches
//   guest  Guest, untagged
//   iot    Smart home, untagged
//   off    turned off
// The networks are only VLANs here: no address, no DHCP pool, no zone of their own. One VLAN-aware bridge
// holds every port, the device's own (`br-lan`, `switch` on Realtek), and Home keeps the VLAN `network.lan`
// is on: the switch's own address never changes VLAN. VLAN filtering is not turned on for Home ports only.
// Used by router/ucode/orbo-ports.uc, orbo-mesh.uc and orbo.wizard. No I/O.
// Installed as /usr/share/ucode/orbo/switchmode.uc, imported as 'orbo.switchmode'.
//
//   roles_of(ports, network)             → { device: role }
//   check_roles(ports, roles, prefix, o) → { errors, warnings } as orbo.ports check_roles, o: { request_port,
//                                          uplink }
//   validate_roles(ports, roles, o)      → field errors of setRoles, or null
//   port_roles(ports, network, roles)    → the roles for orbo.ports port_ops, to run before vlan_ops
//   vlan_ops(b, ports, roles)            → the VLANs of every port, last in the builder (orbo.uciops)
//   uplink_of(ports, seen, gateway, br)  → the port the main router is behind, or null
//   proposed(board, wireless)            → this device looks like a switch

'use strict';

import * as P from 'orbo.ports';
import * as U from 'orbo.uciops';

const ROLES = ['lan', 'trunk', 'guest', 'iot', 'off'];
const SIDE = ['iot', 'guest'];

/** Ports a device needs, without WAN port and radio, for the setup to propose switch mode. */
const MIN_PORTS = 5;

/** VLAN id of Home on the LAN bridge: the one `network.lan` is on. */
function lan_vid(network) {
	const m = match(U.opt(network?.lan, 'device') ?? '', /^(.+)\.([0-9]+)$/);

	return m && m[1] == P.bridge_name(network) ? m[2] : P.VLAN.lan;
}

/** The VLAN ids by role, and back. */
function vids_of(network) {
	return { ...P.VLAN, lan: lan_vid(network) };
}

function entry_of(v, dev) {
	return filter(P.vlan_entries(v), (e) => e.dev == dev)[0];
}

/** `dev` is untagged in a VLAN Orbo does not know (set up by hand). */
function is_custom(network, dev) {
	const known = values(vids_of(network));

	for (let v in P.vlans_of(network)) {
		const e = entry_of(v, dev);

		if (e && P.untagged(e) && !(U.opt(v, 'vlan') in known))
			return true;
	}

	return false;
}

/** Current role of every port in switch mode. */
function roles_of(ports, network) {
	const base = P.roles_of(ports, network), vids = vids_of(network), vlans = P.vlans_of(network), out = {};

	for (let p in ports) {
		const d = p.device;
		const at = (r) => {
			for (let v in vlans)
				if (U.opt(v, 'vlan') == vids[r]) {
					const e = entry_of(v, d);

					if (e)
						return P.untagged(e) ? 'u' : 't';
				}

			return null;
		};

		out[d] = base[d] == 'off' ? 'off' : 'lan';

		if (out[d] == 'off' || !length(vlans))
			continue;

		const home = at('lan') == 'u';

		for (let r in SIDE)
			if (at(r) == 'u' && !home)
				out[d] = r;
			else if (at(r) == 't' && home)
				out[d] = 'trunk';
	}

	return out;
}

/**
 * Role map check. `opts`: { request_port (the caller's port), uplink (the port to the main router) }.
 * Errors: `required`, `not-found`, `bad-value`, `no-home` (no port left on Home: nothing would reach the switch),
 * `request-port` when the caller's port would be `off`. Warnings: `request-port` when it leaves Home,
 * `uplink-port` when the main router's port does, `no-trunk` when a port is on a side network that no trunk brings.
 */
function check_roles(ports, roles, prefix, opts) {
	const errors = [], warnings = [], whole = rtrim(prefix ?? '', '.');
	const devices = P.devices_of(ports);
	const home = (r) => r in ['lan', 'trunk'];

	if (type(roles) != 'object')
		return { errors: [{ field: whole, code: 'required' }], warnings };

	for (let d, r in roles) {
		if (!(d in devices))
			push(errors, { field: prefix + d, code: 'not-found' });
		else if (!(r in ROLES))
			push(errors, { field: prefix + d, code: 'bad-value' });
	}

	for (let d in devices)
		if (roles[d] == null)
			push(errors, { field: prefix + d, code: 'required' });

	const used = values(roles);

	if (!length(errors) && !length(filter(used, home)))
		push(errors, { field: whole, code: 'no-home' });

	const here = opts?.request_port, up = opts?.uplink;

	if (here && roles[here] != null && !home(roles[here]))
		push(roles[here] == 'off' ? errors : warnings, { field: prefix + here, code: 'request-port' });

	if (up && up != here && roles[up] != null && !home(roles[up]))
		push(warnings, { field: prefix + up, code: 'uplink-port' });

	if (('guest' in used || 'iot' in used) && !('trunk' in used))
		push(warnings, { field: whole, code: 'no-trunk' });

	return { errors, warnings };
}

/** `setRoles` fields (docs/api.md) or null, as orbo.ports validate_roles. */
function validate_roles(ports, roles, opts) {
	const f = {};

	for (let x in check_roles(ports, roles, 'roles.', opts).errors)
		if (x.code == 'request-port')
			f.roles = 'request-port';
		else
			f[x.field] ??= x.code;

	return length(f) ? f : null;
}

/** Roles for orbo.ports port_ops: every used port joins the LAN bridge, vlan_ops then gives it its VLANs. */
function port_roles(ports, network, roles) {
	const base = P.roles_of(ports, network), cur = roles_of(ports, network), out = {};

	for (let p in ports) {
		const d = p.device;

		out[d] = roles[d] == 'off' ? 'off' : roles[d] == cur[d] && base[d] in P.BRIDGED ? base[d] : 'lan';
	}

	return out;
}

/**
 * The VLANs of every port, after port_ops (and orbo.mesh, whose tags for access points on every LAN port are
 * replaced). Entries that already fit are left as they are, as are ports set up by hand in another VLAN
 * and members that are not board ports.
 */
function vlan_ops(b, ports, roles) {
	const net = b.cfg?.network ?? {}, bridge = P.bridge_name(net), vids = vids_of(net);
	const br = P.bridge_of(net)?.['.name'] ?? 'orbo_br_lan';
	const vlans = () => filter(b.sections('network', 'bridge-vlan'), (v) => U.opt(v, 'device') == bridge);

	if (!b.has('network', br))
		return;

	const devices = P.devices_of(ports), cur = roles_of(ports, net);
	const members = U.list(b.now('network', br), 'ports');	// none on Realtek: the VLANs name them
	const side = length(filter(values(roles), (r) => r in ['trunk', 'guest', 'iot'])) > 0;

	if (!length(vlans())) {
		if (!side)
			return;

		// VLAN filtering on: every member in Home first, and the addresses move with it.
		b.ensure('network', 'bridge-vlan', 'orbo_vlan_lan', { device: bridge, vlan: vids.lan, ports: map(members, (d) => `${d}:u*`) });

		for (let i in b.sections('network', 'interface'))
			if (U.opt(i, 'device') == bridge)
				b.set('network', i['.name'], { device: `${bridge}.${vids.lan}` });
	}

	/** How port `d` is in the VLAN of role `r` (null: another VLAN): 'u', 't' or null. */
	const want = (d, r) => {
		if (roles[d] == 'off')
			return null;

		if (r == 'lan')
			return roles[d] in ['lan', 'trunk'] ? 'u' : null;

		return roles[d] == r ? 'u' : roles[d] == 'trunk' ? 't' : null;
	};
	const by_vid = {};

	for (let r, vid in vids)
		by_vid[vid] = r;

	const had = {};

	for (let v in vlans()) {
		const vid = U.opt(v, 'vlan'), r = by_vid[vid], out = [], done = {};
		const old = net[v['.name']];

		had[vid] = true;

		const add = (d, e) => {
			if (done[d])
				return;

			done[d] = true;

			const text = (x) => length(x.flags) ? `${x.dev}:${x.flags}` : x.dev;

			if (!(d in devices)) {
				push(out, text(e));
				return;
			}

			// Set up by hand and not changed now: as it was.
			if (cur[d] == roles[d] && is_custom(net, d)) {
				const o = entry_of(old, d);

				if (o)
					push(out, text(o));

				return;
			}

			if (r == null) {
				if (e && cur[d] == roles[d] || (e && !P.untagged(e) && roles[d] in ['lan', 'trunk']))
					push(out, text(e));

				return;
			}

			const w = want(d, r);

			if (w)
				push(out, e && P.untagged(e) == (w == 'u') ? text(e) : `${d}:${w == 'u' ? 'u*' : 't'}`);
		};

		// The order of the config first, so that nothing changes when nothing has to.
		for (let e in P.vlan_entries(old))
			add(e.dev, entry_of(v, e.dev) ?? e);

		for (let e in P.vlan_entries(v))
			add(e.dev, e);

		for (let d in devices)
			add(d, null);

		if (sprintf('%J', out) != sprintf('%J', U.list(v, 'ports')))
			b.set('network', v['.name'], { ports: out });
	}

	for (let r in SIDE) {
		const out = map(filter(devices, (d) => want(d, r)), (d) => `${d}:${want(d, r) == 'u' ? 'u*' : 't'}`);

		if (!had[vids[r]] && length(out))
			b.ensure('network', 'bridge-vlan', `orbo_vlan_${r}`, { device: bridge, vlan: vids[r], ports: out });
	}
}

/**
 * The port the main router is behind. `seen`: orbo.ports live(), `gateway` its address (the default route),
 * `bridge` the LAN bridge's name.
 */
function uplink_of(ports, seen, gateway, bridge) {
	const n = gateway != null ? seen?.arp?.[gateway] : null, devices = {};

	if (!n)
		return null;

	for (let p in ports)
		devices[p.device] = true;

	return P.port_for(devices, seen.behind, n.mac, n.dev, bridge);
}

/** A device to propose switch mode on: many ports, none for a WAN, no radio. */
function proposed(board, wireless) {
	const wan = filter(['wan', 'wan2'], (n) => board?.network?.[n] != null);
	const radios = filter(values(wireless ?? {}), (s) => s?.['.type'] == 'wifi-device');

	return !length(wan) && !length(radios) && length(P.board_ports(board)) >= MIN_PORTS;
}

export {
	ROLES,
	MIN_PORTS,
	lan_vid,
	roles_of,
	check_roles,
	validate_roles,
	port_roles,
	vlan_ops,
	uplink_of,
	proposed
};
