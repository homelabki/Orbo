// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// The TV box port (#425, port role `tv`): a network of its own for the provider's TV box, joined to the
// provider's TV service. EXPERIMENTAL: made from what users of lafibre.info published, never tried on a line.
//
// What is specific to a provider is in PROFILES, by the `provider` of `orbo.provider_<uplink>`. The rest of
// the module only knows the shape of a profile. A provider without an entry has no TV port.
//
//   network.orbo_tv_br      bridge `br-orbo-tv` with the TV ports, IGMP snooping on. Not a VLAN of br-lan:
//                           a multicast stream cannot reach a Home port, and br-lan stays as it is.
//   network.orbo_tv         the box's network, dhcp.orbo_tv its addresses with the options the box expects
//   network.orbo_tv_dev/_up the TV VLAN on the provider's port, with its fixed address (Orange). Without `vlan` in
//                           the profile the streams come on the Internet line itself (Bouygues), and there is none
//   network.orbo_tv_local/_line  ip rules: the box always uses the provider's line, also without dual WAN. The
//                           table they look up is filled by libexec/orbo-tv while the line is up
//   firewall.orbo_tv…       zone `orbo_tv` (to the Internet and the TV service, not to Home nor the router)
//   firewall.orbo_tvwan…    IGMP to the router and multicast to the box, from the zone `orbo_tvwan` of the TV VLAN,
//                           or from `wan`. The streams skip conntrack: flow offloading would take them away from
//                           the multicast router, and go on sending a channel the box has left
//   mwan3.orbo_tv…          the same line in mwan3, with dual WAN
//   orbo.tv                 `provider`, and the `serial` number of the provider's own router, sent to the box
//
// Everything is derived from the bridge's ports and the provider: sync() makes the rest match, or takes it all
// away. The multicast streams are relayed by igmpproxy (optional package), run by /etc/init.d/orbo-tv.
//
// No I/O and no native modules. Installed as /usr/share/ucode/orbo/tv.uc, imported as 'orbo.tv'.

'use strict';

import * as U from 'orbo.uciops';
import * as D from 'orbo.uplinkdev';

/* ── providers ───────────────────────────────────────────────────────── */

const PROFILES = {
	orange: {
		vlan: 840,
		// Never used by the service itself: IGMP needs some address on the interface.
		address: '192.168.255.254/32',
		// 802.1p priority of all that leaves on the TV VLAN.
		priority: 5,
		// The TV service's own names are only known to these.
		dns: ['81.253.149.10', '80.10.246.3'],
		domain: 'orange.fr',
		// DHCP option 125 (TR-069 gateway identity): the box checks that it is behind the provider's router.
		gateway: { enterprise: 3561, model: 'Livebox 4' },
		// Sources of the streams.
		altnet: ['0.0.0.0/0'],
	},
	bouygues: {
		// No `vlan`: live channels come on the Internet line, whose profile (orbo.providers) has what IGMP needs.
		dns: ['194.158.122.10', '194.158.122.15'],
		// Lists of source networks were published, and they differ. One that is missing would be a channel without
		// a picture, and only what the box asked for is relayed: any source.
		altnet: ['0.0.0.0/0'],
	},
};

const BRIDGE = 'br-orbo-tv';
const BR = 'orbo_tv_br', NET = 'orbo_tv', DEV = 'orbo_tv_dev', UP = 'orbo_tv_up', UPZONE = 'orbo_tvwan';
const STATE = 'tv';
const CONF = '/var/etc/orbo-igmpproxy.conf';
const PROG = '/usr/sbin/igmpproxy';
const SERIAL = /^[A-Za-z0-9-]+$/;
const SERIAL_MAX = 32;
/** Routing table with the provider's line only. Its rules come after the VPN's (900, 901), before mwan3's (1001). */
const TABLE = '903';
const PRIO_LOCAL = '902', PRIO_LINE = '903';

/** Sections sync() makes, by config: removed together. */
const OWN = {
	network: ['orbo_tv_local', 'orbo_tv_back', 'orbo_tv_line', UP, DEV, NET, BR],
	dhcp: [NET],
	firewall: ['orbo_tv_wan', 'orbo_tv_tvwan', 'orbo_tv_dhcp', 'orbo_tv_igmp', 'orbo_tvwan_igmp', 'orbo_tvwan_streams', 'orbo_tvwan_raw', NET, UPZONE],
	mwan3: [NET, 'orbo_tv_only', 'orbo_tv_line'],
	orbo: [STATE],
};

/** The uplink whose provider has a TV profile: { uplink, provider, port, profile }, or null. */
function provider_of(b) {
	for (let id in ['wan', 'wan2']) {
		const provider = U.opt(b.now('orbo', `provider_${id}`), 'provider');
		const profile = provider != null ? PROFILES[provider] : null;
		const s = b.now('network', id);
		const port = D.split_device(U.opt(s, 'device'))?.base;

		if (profile && port != null && U.opt(s, 'disabled') != '1')
			return { uplink: id, provider, port, profile };
	}

	return null;
}

const provider_in = (cfg) => provider_of(U.builder(cfg));

/** The same from the wizard's `WizardUplink`s, whose key for a profile is the provider's name: "wan" or null. */
function planned(uplinks) {
	for (let u in type(uplinks) == 'array' ? uplinks : [])
		if (type(u) == 'object' && u.proto == 'dhcp')
			for (let name in PROFILES)
				if (type(u[name]) == 'object')
					return u.interface;

	return null;
}

/** Ports of the TV bridge in a `network` snapshot. */
const ports_of = (network) => U.list(network?.[BR], 'ports');

/* ── DHCP option 125 ─────────────────────────────────────────────────── */

function sub(code, text) {
	return sprintf('%02x%02x', code, length(text)) + hexenc(text);
}

/**
 * The gateway's identity as DHCP option 125: maker (first half of its MAC address), serial number and model,
 * "aa:bb:…" as dnsmasq reads it. Null without a MAC address. The serial is left out when it is not known.
 */
function gateway_option(g, mac, serial) {
	if (!D.valid_mac(mac))
		return null;

	const body = sub(4, uc(substr(replace(mac, /:/g, ''), 0, 6))) + (length(serial ?? '') ? sub(5, serial) : '') + sub(6, g.model);
	const raw = sprintf('%08x%02x', g.enterprise, length(body) / 2) + body;
	const out = [];

	for (let i = 0; i < length(raw); i += 2)
		push(out, substr(raw, i, 2));

	return join(':', out);
}

/* ── settings ────────────────────────────────────────────────────────── */

/** Errors of the `tv` argument ({ serial? }) as [[field, code]], fields under `tv`. */
function errors(tv) {
	if (tv == null)
		return [];

	if (type(tv) != 'object')
		return [['tv', 'bad-value']];

	const s = tv.serial;

	if (s == null || s === '')
		return [];

	if (type(s) != 'string' || !match(s, SERIAL))
		return [['tv.serial', 'bad-value']];

	return length(s) > SERIAL_MAX ? [['tv.serial', 'too-long']] : [];
}

/** What the port roles screen needs: { provider, uplink, serial } when a TV port can be chosen, else null. */
function read(cfg) {
	const p = provider_in(cfg);

	return p ? { provider: p.provider, uplink: p.uplink, serial: U.opt(cfg?.orbo?.[STATE], 'serial') ?? '' } : null;
}

/** igmpproxy has something to relay (`cfg`: network). */
function in_use(cfg) {
	return cfg?.network?.[NET] != null || cfg?.network?.[UP] != null;
}

/* ── UCI ─────────────────────────────────────────────────────────────── */

/** The box's network: the one it has, unless another network now overlaps it, else the first free one. */
function subnet(b) {
	const taken = [];

	for (let s in b.sections('network', 'interface'))
		if (s['.name'] != NET && s['.name'] != UP) {
			const c = U.iface_cidr(s);

			if (c)
				push(taken, c);
		}

	const free = (c) => c != null && !length(filter(taken, (t) => U.overlaps(t, c)));

	if (free(U.iface_cidr(b.now('network', NET))))
		return b.now('network', NET).ipaddr;

	for (let i = 50; i < 100; i++)
		if (free({ address: `192.168.${i}.1`, mask: 24 }))
			return `192.168.${i}.1/24`;

	return '172.31.50.1/24';
}

function remove_all(b) {
	for (let config, names in OWN)
		for (let name in names)
			b.remove(config, name);
}

/** The box's network as "192.168.50.0/24". */
function net_cidr(b) {
	const c = U.iface_cidr(b.now('network', NET));

	return `${U.int_to_ip(U.net_of(c.address, c.mask))}/${c.mask}`;
}

function network_ops(b, p) {
	const x = p.profile, vlan = `${p.port}.${x.vlan}`;

	b.set('network', BR, { name: BRIDGE, type: 'bridge', igmp_snooping: '1' });
	b.ensure('network', 'interface', NET, { device: BRIDGE, proto: 'static', ipaddr: subnet(b), netmask: '' });

	const src = net_cidr(b);

	// The router's own networks first: what the box sends to Home must meet the firewall, not leave by the line.
	b.ensure('network', 'rule', 'orbo_tv_local', { src, lookup: 'main', suppress_prefixlength: '0', priority: PRIO_LOCAL });
	// The answers to the box: mwan3 looks them up in the line's own table, where a network made after the line came up
	// is missing unless mwan3 tracks the line at that moment. They would go back out by the line.
	b.ensure('network', 'rule', 'orbo_tv_back', { dest: src, lookup: 'main', suppress_prefixlength: '0', priority: PRIO_LOCAL });
	b.ensure('network', 'rule', 'orbo_tv_line', { src, lookup: TABLE, priority: PRIO_LINE });

	if (x.vlan == null) {
		b.remove('network', UP);
		b.remove('network', DEV);
		return;
	}

	b.ensure('network', 'device', DEV, {
		name: vlan, type: '8021q', ifname: p.port, vid: `${x.vlan}`,
		egress_qos_mapping: map([0, 1, 2, 3, 4, 5, 6, 7], (n) => `${n}:${x.priority}`),
	});
	b.ensure('network', 'interface', UP, { device: vlan, proto: 'static', ipaddr: x.address, delegate: '0' });
}

function dhcp_ops(b, p) {
	const x = p.profile, network = {}, options = [`6,${join(',', x.dns)}`];

	if (x.domain != null)
		push(options, `15,${x.domain}`);

	for (let s in b.sections('network', 'device'))
		network[s['.name']] = s;

	const id = x.gateway && gateway_option(x.gateway, D.mac_of(network, p.uplink), U.opt(b.now('orbo', STATE), 'serial'));

	b.ensure('dhcp', 'dhcp', NET, {
		interface: NET, start: '100', limit: '100', leasetime: '12h', dhcpv6: 'disabled', ra: 'disabled',
		dhcp_option: options,
		// Sent even when the box does not ask for it.
		dhcp_option_force: id ? [`125,${id}`] : [],
	});
}

function firewall_ops(b, p) {
	const rule = (name, v) => b.ensure('firewall', 'rule', name, { family: 'ipv4', target: 'ACCEPT', ...v });
	const own = p.profile.vlan != null, from = own ? UPZONE : 'wan';

	b.ensure('firewall', 'zone', NET, { name: NET, network: [NET], input: 'REJECT', output: 'ACCEPT', forward: 'REJECT' });

	if (own)
		b.ensure('firewall', 'zone', UPZONE, { name: UPZONE, network: [UP], input: 'DROP', output: 'ACCEPT', forward: 'DROP', masq: '1' });
	b.ensure('firewall', 'forwarding', 'orbo_tv_wan', { src: NET, dest: 'wan' });

	if (own)
		b.ensure('firewall', 'forwarding', 'orbo_tv_tvwan', { src: NET, dest: UPZONE });
	else {
		b.remove('firewall', 'orbo_tv_tvwan');
		b.remove('firewall', UPZONE);
	}

	rule('orbo_tv_dhcp', { name: 'Allow-TV-DHCP', src: NET, proto: 'udp', dest_port: '67' });
	rule('orbo_tv_igmp', { name: 'Allow-TV-IGMP', src: NET, proto: 'igmp' });
	rule('orbo_tvwan_igmp', { name: 'Allow-TV-Service-IGMP', src: from, proto: 'igmp' });
	rule('orbo_tvwan_streams', { name: 'Allow-TV-Streams', src: from, dest: NET, proto: 'udp', dest_ip: '224.0.0.0/4' });
	rule('orbo_tvwan_raw', { name: 'TV-Streams-No-Conntrack', src: from, proto: 'udp', dest_ip: '224.0.0.0/4', target: 'NOTRACK' });
}

/**
 * Dual WAN: the box's traffic keeps to the provider's line, its DNS servers answer nobody else. mwan3 takes the
 * first rule that matches, and Orbo's own match everything: this one goes first.
 */
function mwan3_ops(b, p) {
	if (b.cfg?.mwan3 == null)
		return;

	const first = !b.has('mwan3', NET);

	b.ensure('mwan3', 'member', 'orbo_tv_line', { interface: p.uplink, metric: '1', weight: '1' });
	b.ensure('mwan3', 'policy', 'orbo_tv_only', { use_member: ['orbo_tv_line'], last_resort: 'default' });
	b.ensure('mwan3', 'rule', NET, { src_ip: net_cidr(b), family: 'ipv4', use_policy: 'orbo_tv_only' });

	if (first)
		b.order('mwan3', [NET]);
}

/**
 * Makes the configuration match the TV bridge's ports and the provider, in builder `b` (orbo.uciops, over
 * network, dhcp, firewall, mwan3 and orbo). Without a port or a provider nothing is left; the ports are the
 * caller's to give another role (orbo.ports). `tv`: { serial } to change, null keeps it.
 */
function sync(b, tv) {
	const p = provider_of(b);

	if (!p || !length(U.list(b.now('network', BR), 'ports')))
		return remove_all(b);

	// The serial number is that of one provider's box: it does not go with the next one, nor where none is sent.
	const old = U.opt(b.now('orbo', STATE), 'provider');
	const serial = !p.profile.gateway || (old != null && old != p.provider) ? '' : null;

	b.ensure('orbo', 'tv', STATE, {
		provider: p.provider,
		...(serial != null ? { serial } : {}),
		...(p.profile.gateway && tv?.serial != null ? { serial: uc(tv.serial) } : {}),
	});
	network_ops(b, p);
	dhcp_ops(b, p);
	firewall_ops(b, p);
	mwan3_ops(b, p);
}

/* ── igmpproxy ───────────────────────────────────────────────────────── */

const IFNAME = /^[A-Za-z0-9_.-]{1,15}$/;

/**
 * igmpproxy's configuration, or null when there is nothing to relay. `l3(network)`: { device, index, address } of
 * a network that is up, null otherwise. The indexes, and the address of an Internet line, make the file differ
 * after a device was made again or the line got another address, so procd restarts igmpproxy, which reads them only
 * when it starts. igmpproxy leaves every interface not named here alone.
 */
function conf_text(cfg, l3) {
	const p = in_use(cfg) ? provider_in(cfg) : null, own = p?.profile?.vlan != null;
	const u = p ? l3(own ? UP : p.uplink) : null, d = p ? l3(NET) : null, up = u?.device, down = d?.device;

	if (!match(up ?? '', IFNAME) || !match(down ?? '', IFNAME))
		return null;

	return join('\n', [
		'# Written by Orbo (/etc/init.d/orbo-tv) for the TV box port. Do not edit.',
		`# ${u.index} ${d.index}${own ? '' : ` ${u.address}`}`,
		'quickleave',
		`phyint ${up} upstream ratelimit 0 threshold 1`,
		...map(p.profile.altnet, (n) => `\taltnet ${n}`),
		`phyint ${down} downstream ratelimit 0 threshold 1`,
		'',
	]);
}

/* ── the provider's line ─────────────────────────────────────────────── */

/**
 * What libexec/orbo-tv sets outside UCI while a port has the role, or null. `status(network)`: netifd's.
 *   port    the provider's port: OpenWrt's kernels (24.10, 25.12) merge UDP packets that arrive on it ("fraglist
 *           GRO"), then drop the merged ones when they are multicast to relay (openwrt#25713): turned off there
 *   device, gateway   the line's default route, for TABLE. Both null while the line is down: the box then uses
 *           what the router uses
 */
function line_of(cfg, status) {
	const p = in_use(cfg) ? provider_in(cfg) : null;

	if (!p || !match(p.port, IFNAME))
		return null;

	const st = status(p.uplink), out = { port: p.port, device: null, gateway: null };

	for (let r in st?.up ? st.route ?? [] : [])
		if (r.target == '0.0.0.0' && r.mask == 0 && U.is_ipv4(r.nexthop) && r.nexthop != '0.0.0.0' && match(st.l3_device ?? '', IFNAME)) {
			out.device = st.l3_device;
			out.gateway = r.nexthop;
			break;
		}

	return out;
}

/** The shell command that makes TABLE follow `line` (line_of). */
function route_cmd(line) {
	return line?.device
		? `ip -4 route replace default via ${line.gateway} dev ${line.device} onlink table ${TABLE}`
		: `ip -4 route flush table ${TABLE} 2>/dev/null`;
}

/** `ethtool -k` output: merging of received packets is on and can be turned off. */
const merges = (out) => match(out ?? '', /(^|\n)rx-gro-list: on *(\n|$)/) != null;

/** The configuration igmpproxy's package comes with, untouched (`cfg`: uci igmpproxy), or none. */
function stock_conf(cfg) {
	const phy = U.sections({ igmpproxy: cfg }, 'igmpproxy', 'phyint');

	if (!length(phy))
		return true;

	return length(phy) == 2 &&
		U.opt(phy[0], 'network') == 'wan' && U.opt(phy[0], 'direction') == 'upstream' && join(' ', U.list(phy[0], 'altnet')) == '192.168.1.0/24' &&
		U.opt(phy[1], 'network') == 'lan' && U.opt(phy[1], 'direction') == 'downstream';
}

export {
	PROFILES, BRIDGE, BR, NET, UP, UPZONE, STATE, CONF, PROG, TABLE, provider_of, provider_in, planned, ports_of, gateway_option, errors,
	read, in_use, sync, conf_text, stock_conf, line_of, route_cmd, merges
};
