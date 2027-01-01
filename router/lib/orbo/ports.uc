// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Port roles (docs/api.md › orbo.ports): the one place that translates roles ↔ UCI, used by the
// rpcd plugin router/ucode/orbo-ports.uc and by the setup wizard (orbo.wizard stage/defaults).
// Pure logic, no I/O and no native modules (router/tests/unit/ports.test.uc runs it on the host).
// Installed as /usr/share/ucode/orbo/ports.uc, imported as 'orbo.ports'.
//
// Inputs are plain data: `board` is /etc/board.json, configs are the `values` of rpcd's
// `uci get { config }` (section name → { '.type', '.name', '.index', options… }, lists as arrays).
//
// Public API:
//   board_ports(board)                     → [{ device, label, index, suggested }] in panel order
//   with_names(ports, orbo)                → ports with labels/names from orbo.port_<device>
//   ordered(ports, orbo)                   → ports in the user's order (orbo.main.port_order, #212)
//   roles_of(ports, network)               → PortRoles read back from `network`
//   suggested_of(ports)                    → PortRoles of the board default
//   check_roles(ports, roles, prefix, o)   → { errors, warnings } (wizard; o: wan_optional, request_port)
//   validate_roles(ports, roles, here, wo) → null or { "roles.<device>" | "roles": code } (setRoles;
//                                            wo: no `wan` port needed, see has_wwan)
//   has_wwan(cfgs)                         → an enabled Wi-Fi uplink (`wireless.wwan` sta + `network.wwan`)
//   wired_uplink(ports, network, roles)    → some wired (or 4G) uplink is left with these roles
//   role_ops(ports, cfgs, roles)           → ChangeOp[] for orbo.apply stage (cfgs: { network, dhcp, firewall })
//   port_ops(b, ports, roles, used)        → the same, into an orbo.uciops builder (wizard stage)
//   carry_ops(b, side)                     → guest/iot tagged on every LAN port, for access points (#353)
//   carried(network)                       → the side networks so shared by this router
//   live(ports, readfile, lsdir, listen, bridge) → { arp, behind, here } from /proc and sysfs
//   bridge_name(network)                   → the LAN bridge: `br-lan`, or `switch` on Realtek switches (#401)
//   routed_ops(b, roles)                   → address, DHCP and zone of the side networks ports have (#401)
//   tcp_peers(text, ports) / arp_parse(text) / fdb_parse(bytes) / request_port(...) → "You are here"
//   port_info(...)                         → PortInfo
//
// Mapping (round-trips: roles_of(apply(role_ops(r))) == r):
//   lan/guest/iot  member of br-lan; with VLAN filtering one untagged `bridge-vlan` each
//                  (lan 1, iot 30, guest 40, `<port>:u*`). VLANs are only introduced when a port
//                  becomes guest or iot; `lan` then moves from `br-lan` to `br-lan.1`.
//   wan/wan2       network.wan/wan2 `device` = the port (a VLAN suffix `.<vid>` is kept),
//                  `disabled` removed; an uplink role nobody has → `disabled 1`, and its DHCPv6
//                  sibling (`wan6` on the same port) moves to the alias `@wan` so it follows `wan`
//                  instead of running on a port that is now in the bridge (repeater mode, #182).
//   off            out of the bridge, `device` section for the port with `enabled 0`
//                  (named `orbo_port_<device>` when Orbo creates it). Sections Orbo creates
//                  are `orbo_`-prefixed so a user's own sections are never clobbered.
//   tv             a port of the bridge `br-orbo-tv`, out of the LAN bridge (#425). The rest of the box's network
//                  and the provider's TV service follow from it and from the provider: orbo.tv sync().
//   guest/iot get their interface (`br-lan.<vid>`, static), a DHCP pool and a firewall zone
//   (forward to wan only, DNS/DHCP input allowed) the first time a port uses them.
//   Guest and iot may also be *tagged* on LAN ports (`<port>:t`, #353), for access points plugged there:
//   such a port still reads as `lan`. A port that becomes `lan` gets the tags the LAN ports all have.
// On a switch (#401) the roles are those of orbo.switchmode, which adds `trunk`.
// Only ports whose role changes are touched, so a port Orbo cannot read as one role (reported
// `lan`, e.g. tagged on several VLANs) keeps its config when the roles are sent back unchanged.

'use strict';

import * as U from 'orbo.uciops';
import * as D from 'orbo.uplinkdev';	// VLAN and MAC address of an uplink (#425)

import * as T from 'orbo.tv';	// TV box port (#425)

const ROLES = ['wan', 'wan2', 'lan', 'guest', 'iot', 'tv', 'off'];
const BRIDGED = ['lan', 'guest', 'iot'];
const UPLINKS = ['wan', 'wan2'];
const VLAN = { lan: '1', iot: '30', guest: '40' };
const BRIDGE = 'br-lan';
const LABEL = 'Port roles';

const SUBNET = { guest: '192.168.40.1/24', iot: '192.168.30.1/24' };
const ZONE_NAME = { guest: 'Guest', iot: 'IoT' };

/* ── helpers ─────────────────────────────────────────────────────────── */

/** UCI section-name form of a device name (`[A-Za-z0-9_]`). */
function sid_of(device) {
	return replace(`${device}`, /[^A-Za-z0-9_]/g, '_');
}

function opt(s, o) {
	const v = s?.[o];

	return type(v) == 'string' ? v : null;
}

function list(s, o) {
	const v = s?.[o];

	if (type(v) == 'array')
		return v;

	return type(v) == 'string' ? filter(split(v, /[ \t]+/), (x) => length(x)) : [];
}

/** Sections of `cfg` (optionally of one type) in config order. */
function sections(cfg, t) {
	const out = [];

	for (let name, s in cfg ?? {})
		if (type(s) == 'object' && (t == null || s['.type'] == t))
			push(out, { ...s, '.name': s['.name'] ?? name });

	return sort(out, (a, b) => (a['.index'] ?? 0) - (b['.index'] ?? 0));
}

function find(cfg, t, pred) {
	for (let s in sections(cfg, t))
		if (pred(s))
			return s;

	return null;
}

function same(a, b) {
	return sprintf('%J', a) == sprintf('%J', b);
}

/** Port device of a netifd device name: "lan1" → "lan1", "lan1.7" → "lan1" (when lan1 is a port). */
function port_of(devices, dev) {
	if (dev == null)
		return null;

	if (dev in devices)
		return dev;

	const m = match(dev, /^(.+)\.[0-9]+$/);

	return (m && m[1] in devices) ? m[1] : null;
}

/**
 * The LAN bridge's `device` section: `br-lan`, else the bridge `network.lan` sits on (OpenWrt names it `switch`
 * on Realtek switches, with `lan` on `switch.1`, #401). null without one.
 */
function bridge_of(network) {
	const named = find(network, 'device', (s) => opt(s, 'name') == BRIDGE);

	if (named)
		return named;

	const dev = opt(network?.lan, 'device');
	const base = dev != null ? replace(dev, /\.[0-9]+$/, '') : null;

	return base != null ? find(network, 'device', (s) => opt(s, 'type') == 'bridge' && opt(s, 'name') == base) : null;
}

/** Device name of the LAN bridge (`br-lan` when there is none yet). */
function bridge_name(network) {
	return opt(bridge_of(network), 'name') ?? BRIDGE;
}

function vlans_of(network) {
	const br = bridge_name(network);

	return filter(sections(network, 'bridge-vlan'), (s) => opt(s, 'device') == br);
}

/** `device` sections that configure a port by name (not the bridge, not VLAN devices). */
function port_device(network, dev) {
	return find(network, 'device', (s) => opt(s, 'name') == dev && opt(s, 'type') == null);
}

/* ── board layout ────────────────────────────────────────────────────── */

function names_in(v) {
	if (type(v) == 'array')
		return filter(v, (x) => type(x) == 'string' && length(x));

	return type(v) == 'string' ? filter(split(v, /[ \t]+/), (x) => length(x)) : [];
}

/** Default label from the netifd name: wan → "WAN", lan3 → "LAN 3", eth0 → "eth0". */
function default_label(dev) {
	let m = match(dev, /^(wan|lan)([0-9]*)$/);

	if (m)
		return uc(m[1]) + (length(m[2]) ? ` ${m[2]}` : '');

	m = match(dev, /^port([0-9]+)$/);

	return m ? `Port ${m[1]}` : dev;
}

/**
 * Physical ports from /etc/board.json, in panel order: the WAN port(s) first, then the LAN ports
 * in board order. `suggested` is the board default (its WAN → `wan`, the rest `lan`); a board
 * without a WAN port (e.g. the RBS350) suggests its first port as `wan` so the default layout
 * can reach the internet.
 */
function board_ports(board) {
	const net = board?.network ?? {}, devs = [], wan = [];

	for (let key in ['wan', 'wan2'])
		for (let d in [...names_in(net[key]?.device), ...names_in(net[key]?.ports), ...names_in(net[key]?.ifname)])
			if (!(d in devs)) {
				push(devs, d);
				push(wan, d);
			}

	for (let d in [...names_in(net.lan?.ports), ...names_in(net.lan?.device), ...names_in(net.lan?.ifname)])
		if (!(d in devs) && d != BRIDGE)
			push(devs, d);

	const ports = [];

	for (let i = 0; i < length(devs); i++)
		push(ports, {
			device: devs[i],
			label: default_label(devs[i]),
			index: i,
			suggested: (devs[i] in wan || (!length(wan) && i == 0 && length(devs) > 1)) ? 'wan' : 'lan',
		});

	return ports;
}

/** Labels and names set by the user: orbo.port_<device>.label / .name. */
function with_names(ports, orbo) {
	return map(ports, (p) => {
		const s = orbo?.[`port_${sid_of(p.device)}`];
		const q = { ...p };

		if (length(opt(s, 'label') ?? ''))
			q.label = opt(s, 'label');

		if (length(opt(s, 'name') ?? ''))
			q.name = opt(s, 'name');

		return q;
	});
}

/**
 * The user's port order (#212): `orbo.main.port_order` lists devices left to right as on the case.
 * Devices it names that the board does not have are ignored (as are repeats); ports it does not
 * name follow in board order. `index` is renumbered to the position shown.
 */
function ordered(ports, orbo) {
	const want = list(orbo?.main, 'port_order'), out = [], seen = {};

	for (let d in want)
		for (let p in ports)
			if (p.device == d && !seen[d]) {
				seen[d] = true;
				push(out, p);
			}

	for (let p in ports)
		if (!seen[p.device])
			push(out, p);

	return map(out, (p, i) => ({ ...p, index: i }));
}

function suggested_of(ports) {
	const r = {};

	for (let p in ports)
		r[p.device] = p.suggested;

	return r;
}

/* ── UCI → roles ─────────────────────────────────────────────────────── */

function devices_of(ports) {
	return map(ports ?? [], (p) => p.device);
}

function devset(ports) {
	const d = {};

	for (let p in ports)
		d[p.device] = true;

	return d;
}

/** Entries of a bridge-vlan `ports` list: "lan1:u*" → { dev: "lan1", flags: "u*" }. */
function vlan_entries(s) {
	return map(list(s, 'ports'), (e) => {
		const i = index(e, ':');

		return i < 0 ? { dev: e, flags: '' } : { dev: substr(e, 0, i), flags: substr(e, i + 1) };
	});
}

/** An entry without flags (Realtek's stock config) is untagged, as netifd reads it. */
function untagged(e) {
	return index(e.flags, 't') < 0;
}

function role_of_vlan(vid) {
	for (let r in BRIDGED)
		if (VLAN[r] == vid)
			return r;

	return null;
}

/** Current role of every port. */
function roles_of(ports, network) {
	const devices = devset(ports), roles = {};
	const br = bridge_of(network), vlans = vlans_of(network);
	const member = {}, seen = {};

	for (let p in ports)
		roles[p.device] = 'off';

	for (let d in list(br, 'ports'))
		member[d] = true;

	for (let v in vlans)
		for (let e in vlan_entries(v)) {
			member[e.dev] = true;
			push(seen[e.dev] ??= [], { role: role_of_vlan(opt(v, 'vlan')), tagged: !untagged(e) });
		}

	for (let p in ports) {
		const d = p.device;

		if (!member[d])
			continue;

		if (!length(vlans)) {
			roles[d] = 'lan';
			continue;
		}

		// One untagged membership in a VLAN Orbo knows → that role; anything else reads as `lan`.
		const m = seen[d] ?? [];

		roles[d] = (length(m) == 1 && m[0].role && !m[0].tagged) ? m[0].role : 'lan';
	}

	// No bridge: `lan` sits on the port itself.
	const ld = br ? null : port_of(devices, opt(network?.lan, 'device'));

	if (ld && roles[ld] == 'off')
		roles[ld] = 'lan';

	// TV box port (#425)
	for (let d in T.ports_of(network))
		if (roles[d] != null)
			roles[d] = 'tv';

	for (let p in ports) {
		const s = port_device(network, p.device);

		if (opt(s, 'enabled') == '0')
			roles[p.device] = 'off';
	}

	for (let w in UPLINKS) {
		const s = network?.[w];
		const d = port_of(devices, opt(s, 'device'));

		if (s?.['.type'] == 'interface' && d && !U.is_off(s))
			roles[d] = w;
	}

	return roles;
}

/* ── validation ──────────────────────────────────────────────────────── */

/**
 * Role map check shared by `setRoles` and the wizard. Field keys are `<prefix><device>` (or the
 * prefix without its dot for the whole map): `required`, `bad-value`, `not-found`, `too-many` (a
 * second port on one uplink), `no-tv` (a TV port while no uplink with a port has a provider with a TV service,
 * `opts.tv`: that uplink), `no-wan` (unless `opts.wan_optional`), `request-port` for
 * `opts.request_port` (a warning when it loses its LAN role, an error when it would be `off`).
 * Returns { errors: [{ field, code }], warnings: [...] }.
 */
function check_roles(ports, roles, prefix, opts) {
	const errors = [], warnings = [], devices = devset(ports), uplink = {};
	const whole = rtrim(prefix ?? '', '.');
	const e = (field, code) => push(errors, { field, code });

	if (type(roles) != 'object') {
		e(whole, 'required');
		return { errors, warnings };
	}

	for (let d, r in roles) {
		if (!devices[d])
			e(prefix + d, 'not-found');
		else if (!(r in ROLES))
			e(prefix + d, 'bad-value');
	}

	for (let p in ports) {
		const d = p.device, r = roles[d];

		if (r == null)
			e(prefix + d, 'required');
		else if (r in UPLINKS) {
			if (uplink[r])
				e(prefix + d, 'too-many');

			uplink[r] = true;
		}
	}

	if (!uplink[opts?.tv ?? ''])
		for (let p in ports)
			if (roles[p.device] == 'tv')
				e(prefix + p.device, 'no-tv');

	if (!uplink.wan && !opts?.wan_optional)
		e(whole, 'no-wan');

	const here = opts?.request_port;

	if (here && roles[here] != null && roles[here] != 'lan')
		push(roles[here] == 'off' ? errors : warnings, { field: prefix + here, code: 'request-port' });

	return { errors, warnings };
}

/**
 * `setRoles` arguments. `here` is the caller's port (or null). null when valid, else fields as in
 * docs/api.md: `roles.<device>` (required, not-found, bad-value, too-many) and `roles` (required,
 * no-wan, request-port when the caller's port would be `off`). `wan_optional`: a map without a `wan`
 * port is fine (the router has a Wi-Fi uplink, see has_wwan). `tv`: the uplink with a TV service, if any.
 */
function validate_roles(ports, roles, here, wan_optional, tv) {
	const f = {};

	for (let x in check_roles(ports, roles, 'roles.', { request_port: here, wan_optional, tv }).errors) {
		if (x.code == 'request-port')
			f.roles = 'request-port';
		else if (x.field != 'roles' || f.roles == null)
			f[x.field] ??= x.code;
	}

	return length(f) ? f : null;
}

/**
 * The router has a Wi-Fi uplink (repeater mode, #182): `wireless.wwan` is a `sta` interface that is
 * not disabled and `network.wwan` exists and is not disabled. `cfgs` holds `wireless` and `network`
 * (committed plus staged), so a Wi-Fi uplink staged in the same session counts.
 */
function has_wwan(cfgs) {
	const w = cfgs?.wireless?.wwan, n = cfgs?.network?.wwan;

	return type(w) == 'object' && opt(w, 'mode') == 'sta' && opt(w, 'disabled') != '1' &&
		type(n) == 'object' && n['.type'] == 'interface' && opt(n, 'disabled') != '1';
}

/**
 * Some wired (or 4G) uplink is left with these roles: a port is `wan` or `wan2`, or `network.wan`/
 * `wan2` is an enabled interface on something that is not a board port (a USB modem).
 */
function wired_uplink(ports, network, roles) {
	const devices = devset(ports);

	for (let p in ports)
		if (roles?.[p.device] in UPLINKS)
			return true;

	for (let w in UPLINKS) {
		const s = network?.[w];

		if (s?.['.type'] == 'interface' && !U.is_off(s) && !port_of(devices, opt(s, 'device')))
			return true;
	}

	return false;
}

/** The options that turn an uplink off, or on again, for this builder. */
function on_off(s, off) {
	const v = U.off_values(s, off);

	return { ...v, disabled: length(v.disabled) ? v.disabled : null };
}

/* ── roles → UCI ─────────────────────────────────────────────────────── */

/**
 * Change-op builder over the current configs, leaving out values that are already set.
 * A value of null (or an empty list) removes the option.
 */
function builder(cfgs) {
	const o = { ops: [], cfgs, added: {} };

	o.has = (config, name) => o.cfgs[config]?.[name] != null || o.added[`${config}.${name}`];

	o.set = (config, section, values) => {
		const cur = o.cfgs[config]?.[section] ?? {}, set = {}, del = [];

		for (let k, v in values) {
			const empty = v == null || (type(v) == 'array' && !length(v));

			if (empty) {
				if (cur[k] != null)
					push(del, k);
			}
			else if (!same(type(cur[k]) == 'string' && type(v) == 'array' ? list(cur, k) : cur[k], v))
				set[k] = v;
		}

		if (length(set))
			push(o.ops, { op: 'set', config, section, values: set });

		if (length(del))
			push(o.ops, { op: 'delete', config, section, options: del });
	};

	o.add = (config, t, name, values) => {
		const v = {};

		for (let k, x in values)
			if (x != null && !(type(x) == 'array' && !length(x)))
				v[k] = x;

		const op = { op: 'add', config, type: t, values: v };

		if (name != null) {
			op.name = name;
			o.added[`${config}.${name}`] = true;
		}

		push(o.ops, op);
	};

	/** Set on an existing section, or add it under this name. */
	o.ensure = (config, t, name, values) => {
		if (o.cfgs[config]?.[name] != null)
			o.set(config, name, values);
		else if (!o.added[`${config}.${name}`])
			o.add(config, t, name, values);
	};

	return o;
}

/**
 * A side network sits on its VLAN of the LAN bridge: directly (`br-lan.40`), or through its own bridge with
 * that VLAN as a port, when the mesh link carries it too (#367, orbo.mesh vx_attach).
 */
function on_vlan(network, r) {
	const dev = opt(network?.[r], 'device'), vlan = `${bridge_name(network)}.${VLAN[r]}`;

	return dev == vlan || (dev == `br-${r}` && vlan in list(find(network, 'device', (s) => opt(s, 'name') == dev), 'ports'));
}

/** Interface, DHCP pool and firewall zone of guest or iot, added only when missing. */
function isolated_net(o, role, device) {
	const network = o.cfgs.network, dhcp = o.cfgs.dhcp, fw = o.cfgs.firewall;

	if (network?.[role] == null && !o.has('network', role))
		o.add('network', 'interface', role, { device: device ?? `${bridge_name(network)}.${VLAN[role]}`, proto: 'static', ipaddr: SUBNET[role] });

	if (dhcp != null && !find(dhcp, 'dhcp', (s) => opt(s, 'interface') == role) && !o.has('dhcp', `orbo_${role}`))
		o.add('dhcp', 'dhcp', `orbo_${role}`, { interface: role, start: '100', limit: '150', leasetime: '12h' });

	if (fw == null || find(fw, 'zone', (s) => opt(s, 'name') == role) || o.has('firewall', `orbo_${role}`))
		return;

	const Z = ZONE_NAME[role];

	o.add('firewall', 'zone', `orbo_${role}`, { name: role, network: [role], input: 'REJECT', output: 'ACCEPT', forward: 'REJECT' });

	if (!find(fw, 'forwarding', (s) => opt(s, 'src') == role && opt(s, 'dest') == 'wan'))
		o.add('firewall', 'forwarding', `orbo_${role}_wan`, { src: role, dest: 'wan' });

	o.add('firewall', 'rule', `orbo_${role}_dns`, { name: `Allow-${Z}-DNS`, src: role, dest_port: '53', proto: ['tcp', 'udp'], target: 'ACCEPT' });
	o.add('firewall', 'rule', `orbo_${role}_dhcp`, { name: `Allow-${Z}-DHCP`, src: role, dest_port: '67', proto: 'udp', family: 'ipv4', target: 'ACCEPT' });
}

/** role_ops without what the TV box port needs besides its bridge (orbo.tv sync). */
function base_ops(ports, cfgs, roles) {
	const network = cfgs.network ?? {};
	const o = builder(cfgs);
	const devices = devset(ports), cur = roles_of(ports, network);
	const changed = filter(map(ports, (p) => p.device), (d) => roles[d] != null && roles[d] != cur[d]);

	if (!length(changed))
		return [];

	const uses = (r) => length(filter(ports, (p) => roles[p.device] == r)) > 0;
	const br = bridge_of(network), vlans = vlans_of(network), bridge = bridge_name(network);
	const vlan_mode = length(vlans) > 0 || uses('guest') || uses('iot');

	// br-lan members: keep the order of the current list, drop ports that leave, append newcomers.
	// Without a bridge `lan` may sit on a port directly: it becomes a bridge once that changes.
	const lan_port = br ? null : port_of(devices, opt(network.lan, 'device'));
	let members = filter(br ? list(br, 'ports') : (lan_port ? [lan_port] : []), (d) => !(d in changed) || roles[d] in BRIDGED);

	for (let d in changed)
		if (roles[d] in BRIDGED && !(d in members))
			push(members, d);

	let lan_dev = opt(network.lan, 'device');

	if (br)
		o.set('network', br['.name'], { ports: members });
	else if (length(members) && (vlan_mode || !same(members, lan_port ? [lan_port] : []))) {
		o.add('network', 'device', 'orbo_br_lan', { name: BRIDGE, type: 'bridge', ports: members });

		if (network.lan && !vlan_mode) {
			o.set('network', 'lan', { device: BRIDGE });
			lan_dev = BRIDGE;
		}
		else if (network.lan)
			lan_dev = BRIDGE;
	}
	else if (lan_port && !length(members) && network.lan) {
		// The port `lan` sat on takes another role: `lan` keeps an (empty) bridge of its own.
		o.add('network', 'device', 'orbo_br_lan', { name: BRIDGE, type: 'bridge', bridge_empty: '1' });
		o.set('network', 'lan', { device: BRIDGE });
		lan_dev = BRIDGE;
	}

	if (vlan_mode) {
		// Turning VLAN filtering on: every bridge member needs its VLAN (unchanged lan ports and
		// non-board members such as a tap go to VLAN 1) and `lan` moves to `br-lan.1`.
		const fresh = !length(vlans);
		const old_lan = filter(ports, (p) => cur[p.device] == 'lan' && roles[p.device] == 'lan');

		for (let r in BRIDGED) {
			const s = filter(vlans, (v) => opt(v, 'vlan') == VLAN[r])[0];
			let entries = s ? list(s, 'ports') : [];
			const tags = map(filter(entries, (e) => match(e, /:t$/)), (e) => split(e, ':')[0]);
			// Shared with access points on every LAN port that stays one (#353): new LAN ports too.
			const shared = r != 'lan' && length(old_lan) > 0 && !length(filter(old_lan, (p) => !(p.device in tags)));

			entries = filter(entries, (e) => !(split(e, ':')[0] in changed));

			if (shared)
				for (let d in changed)
					if (roles[d] == 'lan')
						push(entries, `${d}:t`);

			for (let d in members)
				if ((d in changed || fresh) && (roles[d] ?? (fresh ? 'lan' : null)) == r)
					push(entries, `${d}:u*`);

			if (s)
				o.set('network', s['.name'], { ports: entries });
			else if (length(entries))
				o.add('network', 'bridge-vlan', `orbo_vlan_${r}`, { device: bridge, vlan: VLAN[r], ports: entries });
		}

		if (fresh && lan_dev == bridge)
			o.set('network', 'lan', { device: `${bridge}.${VLAN.lan}` });
	}

	for (let r in ['iot', 'guest'])
		for (let d in changed)
			if (roles[d] == r) {
				isolated_net(o, r);

				// The network may sit on its own bridge (the wizard's, for Wi-Fi only): the VLAN joins it (#387).
				const own = opt(network[r], 'device') == `br-${r}` ? find(network, 'device', (s) => opt(s, 'name') == `br-${r}`) : null;

				if (own && !on_vlan(network, r))
					o.set('network', own['.name'], { ports: [...list(own, 'ports'), `${bridge}.${VLAN[r]}`] });

				break;
			}

	// TV box port (#425): members of its own bridge.
	const tv_had = T.ports_of(network);
	const tv = [...filter(tv_had, (d) => !(d in changed)), ...filter(changed, (d) => roles[d] == 'tv')];

	if (!same(tv, tv_had))
		o.ensure('network', 'device', T.BR, { name: T.BRIDGE, type: 'bridge', ports: tv });

	// Uplinks.
	const moved = {};

	for (let w in UPLINKS) {
		const dev = filter(map(ports, (p) => p.device), (d) => roles[d] == w)[0];
		const had = filter(map(ports, (p) => p.device), (d) => cur[d] == w)[0];
		const s = network[w];

		if (dev && dev != had) {
			const old = opt(s, 'device'), m = old ? match(old, /\.([0-9]+)$/) : null;
			const vid = (m && port_of(devices, old)) ? `.${m[1]}` : '';

			moved[w] = { port: dev, vlan: length(vid) ? m[1] : null };

			if (s)
				o.set('network', w, { device: dev + vid, ...on_off(s, false) });
			else
				o.add('network', 'interface', w, { device: dev, proto: 'dhcp', ...(w == 'wan2' ? { metric: '20' } : {}) });

			// wan6 follows wan when it sits on the same device.
			const w6 = network[`${w}6`];

			// Free's IPv4 is a tunnel over wan6 (#425): it never follows the tunnel.
			if (w6 && old && (opt(w6, 'device') == old || (opt(s, 'orbo_tunnel') != null && opt(w6, 'device') == `@${w}`)))
				o.set('network', `${w}6`, { device: dev + vid });

			if (w == 'wan2' && cfgs.firewall) {
				const z = find(cfgs.firewall, 'zone', (x) => opt(x, 'name') == 'wan');

				if (z && !('wan2' in list(z, 'network')))
					o.set('firewall', z['.name'], { network: [...list(z, 'network'), 'wan2'] });
			}
		}
		else if (!dev && had && s) {
			moved[w] = {};
			o.set('network', w, on_off(s, true));

			// Its DHCPv6 sibling on the same port would keep running on a bridge member: the alias
			// `@<w>` follows the uplink instead (down now, up again when a port gets the role back).
			const w6 = network[`${w}6`];

			if (w6 && opt(w6, 'device') != null && opt(w6, 'device') == opt(s, 'device'))
				o.set('network', `${w}6`, { device: `@${w}` });
		}
	}

	// off: a disabled `device` section; leaving off removes it (ours) or its `enabled 0`.
	for (let d in changed) {
		const s = port_device(network, d);

		if (roles[d] == 'off') {
			if (s)
				o.set('network', s['.name'], { enabled: '0' });
			else
				o.add('network', 'device', `orbo_port_${sid_of(d)}`, { name: d, enabled: '0' });
		}
		else if (s && opt(s, 'enabled') == '0') {
			const own = filter(keys(s), (k) => substr(k, 0, 1) != '.' && k != 'name' && k != 'enabled');

			if (s['.name'] == `orbo_port_${sid_of(d)}` && !length(own))
				push(o.ops, { op: 'delete', config: 'network', section: s['.name'] });
			else
				o.set('network', s['.name'], { enabled: null });
		}
	}

	// The VLAN and MAC address of an uplink (#425) move with it. Sections deleted above are gone by then.
	if (length(moved)) {
		const left = { ...network };

		for (let op in o.ops)
			if (op.op == 'delete' && op.config == 'network' && !op.options)
				delete left[op.section];

		const b = U.builder({ network: left });

		for (let w, to in moved)
			D.move_ops(b, w, to.port, to.vlan);

		push(o.ops, ...b.ops());
	}

	return o.ops;
}

/**
 * Change ops that give every port its role (`roles` must pass validate_roles). `cfgs` holds the
 * current `network`, `dhcp` and `firewall` values (committed plus staged), and `orbo` and `mwan3` for the
 * TV box port. Ports whose role does not change are left alone; the same roles give no ops. `tv`
 * ({ serial }): what the TV box is told about the provider's router, may change alone.
 */
function role_ops(ports, cfgs, roles, tv) {
	const ops = base_ops(ports, cfgs, roles);

	if (!length(ops) && tv == null)
		return ops;

	const b = U.builder(U.applied(cfgs, ops));

	T.sync(b, tv);

	return [...ops, ...b.ops()];
}

/** The side networks (['guest', 'iot']) tagged on every LAN port: shared with access points (#353). */
function carried(network) {
	const of = (r) => filter(vlans_of(network), (v) => opt(v, 'vlan') == VLAN[r])[0];
	const lans = map(filter(vlan_entries(of('lan')), untagged), (e) => e.dev);

	return filter(['guest', 'iot'], (r) => {
		const tags = map(filter(vlan_entries(of(r)), (e) => !untagged(e)), (e) => e.dev);

		return length(lans) > 0 && on_vlan(network, r) && !length(filter(lans, (d) => !(d in tags)));
	});
}

/**
 * Access point mode (#353): guest and/or iot (`side`) tagged on every LAN port of the bridge, in builder
 * `b` after its port roles; the other side networks lose their tags. VLAN filtering is turned on when
 * `side` needs it (every member untagged in VLAN 1, `lan` on `br-lan.1`) and stays on. False when there
 * is no LAN bridge to carry them.
 */
function carry_ops(b, side) {
	const net = b.cfg?.network, bridge = bridge_name(net);
	const br = bridge_of(net)?.['.name'] ?? 'orbo_br_lan';

	if (!b.has('network', br))
		return false;

	// The section of a role's VLAN: the snapshot's (unless removed), else the one Orbo adds.
	const vlan_of = (r) => {
		for (let v in vlans_of(net))
			if (opt(v, 'vlan') == VLAN[r] && b.has('network', v['.name']))
				return v['.name'];

		return `orbo_vlan_${r}`;
	};
	const lan = vlan_of('lan');

	if (!b.has('network', lan)) {
		if (!length(side))
			return true;

		b.ensure('network', 'bridge-vlan', lan, { device: bridge, vlan: VLAN.lan, ports: map(list(b.now('network', br), 'ports'), (d) => `${d}:u*`) });

		if (opt(b.now('network', 'lan'), 'device') == bridge)
			b.set('network', 'lan', { device: `${bridge}.${VLAN.lan}` });
	}

	const members = map(filter(vlan_entries(b.now('network', lan)), untagged), (e) => e.dev);

	for (let r in ['iot', 'guest']) {
		const name = vlan_of(r);
		const kept = filter(list(b.now('network', name), 'ports'), (e) => !match(e, /:t$/));

		if (r in side)
			b.ensure('network', 'bridge-vlan', name, { device: bridge, vlan: VLAN[r], ports: [...kept, ...map(members, (d) => `${d}:t`)] });
		else if (b.has('network', name))
			b.set('network', name, { ports: kept });
	}

	return true;
}

/** Adds `ops` (of this module's builder) to the orbo.uciops builder `b`. */
function replay(b, ops) {
	for (let op in ops) {
		switch (op.op) {
		case 'set':
			b.set(op.config, op.section, op.values);
			break;

		case 'add':
			if (op.name != null)
				b.ensure(op.config, op.type, op.name, op.values ?? {});
			else
				b.add(op.config, op.type, op.values ?? {});

			break;

		case 'delete':
			if (op.options) {
				const v = {};

				for (let k in op.options)
					v[k] = '';

				b.set(op.config, op.section, v);
			}
			else
				b.remove(op.config, op.section);

			break;
		}
	}
}

/**
 * Side networks a port has (`roles`) but this router does not route yet: their interface, DHCP pool and
 * firewall zone, when a switch (#401, where they are only VLANs) goes back to router mode.
 */
function routed_ops(b, roles) {
	const o = builder({ network: b.cfg?.network ?? {}, dhcp: b.cfg?.dhcp, firewall: b.cfg?.firewall });

	for (let r in ['iot', 'guest'])
		if (r in values(roles))
			isolated_net(o, r);

	replay(b, o.ops);
}

/**
 * Wizard entry point: adds to builder `b` (orbo.uciops, against snapshot `b.cfg`) the ops that give
 * the ports `roles`, i.e. role_ops replayed into the builder. `used` lists the side networks a Wi-Fi
 * network serves (`{ guest: true }`): without a port of that role they still get their interface
 * (on an empty bridge `br-<role>` when none exists), DHCP pool and firewall zone. TV box ports only join or
 * leave their bridge: the caller runs orbo.tv sync() once `b` has the uplinks and their provider.
 */
function port_ops(b, ports, roles, used) {
	const cfgs = { network: b.cfg?.network ?? {}, dhcp: b.cfg?.dhcp, firewall: b.cfg?.firewall };
	const ops = base_ops(ports, cfgs, roles);
	const o = builder(cfgs);

	for (let id in ['guest', 'iot']) {
		if (!used?.[id] || length(filter(ports, (p) => roles[p.device] == id)))
			continue;

		let device = null;

		if (cfgs.network[id] == null) {
			device = `br-${id}`;

			if (!find(cfgs.network, 'device', (s) => opt(s, 'name') == device))
				o.add('network', 'device', `orbo_br_${id}`, { name: device, type: 'bridge', bridge_empty: '1' });
		}

		for (let x in ops)
			if (x.op == 'add')
				o.added[`${x.config}.${x.name}`] = true;

		isolated_net(o, id, device);
	}

	replay(b, [...ops, ...o.ops]);
}

/**
 * After an uplink changed in builder `b` (#425): the TV service moves with it. When its provider has none any
 * more, the TV box ports become Home ports and the box's network goes.
 */
function tv_follow(b, ports) {
	const network = b.cfg?.network;

	if (network?.[T.BR] == null)
		return;

	if (!T.provider_of(b)) {
		const roles = roles_of(ports, network);

		for (let d in keys(roles))
			if (roles[d] == 'tv')
				roles[d] = 'lan';

		replay(b, base_ops(ports, { network, dhcp: b.cfg.dhcp, firewall: b.cfg.firewall }, roles));
	}

	T.sync(b);
}

/* ── live state: link, FDB, neighbours, "You are here" ────────────────── */

function hex2(n) {
	return sprintf('%02x', n);
}

/** The four bytes of a 32-bit word of /proc/net/tcp, printed in host order (`be`: a big-endian CPU). */
function word_bytes(h, be) {
	const n = hex(h), b = [n & 255, (n >> 8) & 255, (n >> 16) & 255, (n >> 24) & 255];

	return be ? reverse(b) : b;
}

/**
 * Peer addresses of the ESTABLISHED connections to one of `ports` (Orbo's uhttpd ports), from
 * /proc/net/tcp or tcp6 text: [{ ip, mac?, inode }]. IPv4-mapped IPv6 peers become IPv4; an
 * IPv6 link-local peer with an EUI-64 interface id also carries the MAC it encodes. `be`: the kernel is
 * big-endian (Realtek switches), see big_endian.
 */
function tcp_peers(text, ports, be) {
	const out = [];

	for (let line in split(text ?? '', '\n')) {
		const f = split(trim(line), /[ \t]+/);

		if (length(f) < 10 || f[3] != '01')
			continue;

		const l = match(f[1], /:([0-9A-Fa-f]+)$/), r = match(f[2], /^([0-9A-Fa-f]+):/);

		if (!l || !r || !(hex(l[1]) in ports))
			continue;

		const h = r[1], peer = { inode: +f[9] };

		if (length(h) == 8)
			peer.ip = join('.', word_bytes(h, be));
		else if (length(h) == 32) {
			const b = [];

			for (let i in [0, 8, 16, 24])
				push(b, ...word_bytes(substr(h, i, 8), be));

			if (!length(filter(slice(b, 0, 8), (x) => x)) && b[8] == 0 && b[9] == 0 && b[10] == 255 && b[11] == 255)
				peer.ip = sprintf('%d.%d.%d.%d', b[12], b[13], b[14], b[15]);
			else {
				peer.ip = join(':', map([0, 2, 4, 6, 8, 10, 12, 14], (i) => sprintf('%x', b[i] * 256 + b[i + 1])));

				if (b[0] == 0xfe && (b[1] & 0xc0) == 0x80 && b[11] == 0xff && b[12] == 0xfe)
					peer.mac = join(':', map([b[8] ^ 2, b[9], b[10], b[13], b[14], b[15]], hex2));
			}
		}
		else
			continue;

		if (match(peer.ip, /^127\./) || peer.ip == '0:0:0:0:0:0:0:1')
			continue;

		push(out, peer);
	}

	return out;
}

/** /proc/net/arp → { ip: { mac, dev } } (complete entries only). */
function arp_parse(text) {
	const out = {};

	for (let line in split(text ?? '', '\n')) {
		const f = split(trim(line), /[ \t]+/);

		if (length(f) < 6 || f[0] == 'IP' || f[2] == '0x0' || f[3] == '00:00:00:00:00:00')
			continue;

		out[f[0]] = { mac: lc(f[3]), dev: f[5] };
	}

	return out;
}

/**
 * /sys/class/net/<bridge>/brforward (an array of struct __fdb_entry, 16 bytes each) →
 * [{ mac, port, local }]; `port` is the bridge port number (brif/<dev>/port_no).
 */
function fdb_parse(bytes) {
	const out = [];

	for (let i = 0; i + 16 <= length(bytes ?? ''); i += 16) {
		const mac = join(':', map([0, 1, 2, 3, 4, 5], (k) => hex2(ord(bytes, i + k))));

		push(out, { mac, port: ord(bytes, i + 6) | (ord(bytes, i + 12) << 8), local: ord(bytes, i + 7) != 0 });
	}

	return out;
}

/** MACs behind each bridge member: { dev: [mac…] } from fdb entries and { port_no: dev }. */
function fdb_by_dev(fdb, brif) {
	const out = {};

	for (let e in fdb ?? []) {
		const d = brif?.[e.port];

		if (d == null || e.local)
			continue;

		out[d] ??= [];

		if (!(e.mac in out[d]))
			push(out[d], e.mac);
	}

	return out;
}

/** Which port a MAC/neighbour device is on, or null. `bridge`: the LAN bridge's name. */
function port_for(devices, behind, mac, dev, bridge) {
	bridge ??= BRIDGE;

	if (dev && devices[dev])
		return dev;

	const p = port_of(devices, dev);

	if (p)
		return p;

	if (mac == null || (dev != null && dev != bridge && index(dev, `${bridge}.`) != 0))
		return null;

	for (let d, macs in behind)
		if (mac in macs)
			return devices[d] ? d : null;

	return null;
}

/**
 * The caller's port: the most recent (highest inode) established connection to Orbo's ports whose
 * peer resolves through the neighbour table and the bridge FDB to a board port. null when unsure.
 */
function request_port(ports, peers, arp, behind, bridge) {
	const devices = devset(ports);
	let best = null, inode = -1;

	for (let p in peers) {
		const n = arp?.[p.ip];
		const d = port_for(devices, behind, n?.mac ?? p.mac, n?.dev, bridge);

		if (d && p.inode > inode) {
			best = d;
			inode = p.inode;
		}
	}

	return best;
}

/** MACs a non-bridged port talks to (its neighbours). */
function arp_by_dev(arp) {
	const out = {};

	for (let ip, n in arp ?? {}) {
		out[n.dev] ??= [];

		if (!(n.mac in out[n.dev]))
			push(out[n.dev], n.mac);
	}

	return out;
}

/** The CPU is big-endian (MIPS of Realtek switches): byte 5 of the running program's ELF header is 2. */
function big_endian(readfile) {
	return ord(readfile('/proc/self/exe', 6) ?? '', 5) == 2;
}

/**
 * Reads what the live fields need through the given functions (fs readfile/lsdir, so this module
 * stays free of I/O): { arp, behind, here }. `listen` lists Orbo's uhttpd ports, `bridge` is the LAN
 * bridge's name (bridge_name, `br-lan` by default).
 */
function live(ports, readfile, lsdir, listen, bridge) {
	bridge ??= BRIDGE;

	const sys = '/sys/class/net', brif = {}, be = big_endian(readfile);

	for (let d in lsdir(`${sys}/${bridge}/brif`) ?? []) {
		const n = hex(trim(readfile(`${sys}/${bridge}/brif/${d}/port_no`) ?? ''));

		if (type(n) == 'int')
			brif[n] = d;
	}

	const arp = arp_parse(readfile('/proc/net/arp'));
	const behind = fdb_by_dev(fdb_parse(readfile(`${sys}/${bridge}/brforward`)), brif);
	const peers = [...tcp_peers(readfile('/proc/net/tcp'), listen, be), ...tcp_peers(readfile('/proc/net/tcp6'), listen, be)];

	return { arp, behind, here: request_port(ports, peers, arp, behind, bridge) };
}

/** DHCP leases file → { mac: hostname }. */
function leases_parse(text) {
	const out = {};

	for (let line in split(text ?? '', '\n')) {
		const f = split(trim(line), /[ \t]+/);

		if (length(f) >= 4 && f[3] != '*')
			out[lc(f[1])] = f[3];
	}

	return out;
}

/**
 * PortInfo for one port. `link` is { carrier, speed, duplex, rx_bytes, tx_bytes } from sysfs strings (null when the
 * device is missing), `macs` the MACs seen behind the port, `hosts` the lease hostnames by MAC.
 */
function port_info(p, role, link, macs, hosts, here) {
	const carrier = trim(link?.carrier ?? '') == '1';
	const info = {
		device: p.device,
		label: p.label,
		index: p.index,
		role,
		suggested: p.suggested,
		carrier,
		devices: length(macs ?? []),
		is_request_port: here == p.device,
	};

	const name = p.name ?? (length(macs ?? []) == 1 ? hosts?.[macs[0]] : null);

	if (name != null)
		info.name = name;

	// Counters of the port as the switch sees them: received = sent by what is plugged in (#401).
	for (let k in ['rx_bytes', 'tx_bytes']) {
		const n = length(trim(link?.[k] ?? '')) ? +trim(link[k]) : null;

		if (type(n) == 'int')
			info[k] = n;
	}

	const speed = +trim(link?.speed ?? '');

	if (carrier && type(speed) == 'int' && speed > 0) {
		info.speed = speed;

		const dx = trim(link?.duplex ?? '');

		if (dx == 'full' || dx == 'half')
			info.duplex = dx;
	}

	return info;
}

export {
	ROLES,
	BRIDGED,
	UPLINKS,
	VLAN,
	BRIDGE,
	LABEL,
	sid_of,
	default_label,
	board_ports,
	devices_of,
	with_names,
	ordered,
	suggested_of,
	roles_of,
	check_roles,
	validate_roles,
	has_wwan,
	wired_uplink,
	role_ops,
	port_ops,
	tv_follow,
	routed_ops,
	bridge_of,
	bridge_name,
	vlans_of,
	vlan_entries,
	untagged,
	big_endian,
	port_for,
	carry_ops,
	carried,
	tcp_peers,
	arp_parse,
	fdb_parse,
	fdb_by_dev,
	arp_by_dev,
	leases_parse,
	request_port,
	live,
	port_info
};
