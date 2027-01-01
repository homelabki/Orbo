// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Free (France, #425), EXPERIMENTAL like the other provider profiles ('orbo.providers'): the line only speaks IPv6,
// and IPv4 travels in a tunnel to Free's border relay, over the prefix the line delegates.
//
//   shared IPv4   a quarter of the ports of an address: the line describes the tunnel in DHCPv6 option 94 (MAP-E),
//                 OpenWrt's `map` package makes it
//   full IPv4     the user types the address Free gave them: a plain IPv4-in-IPv6 tunnel (`ds-lite` package, protocol
//                 ipip6) whose local end is <prefix>:0:ffff:ffff:0. map.sh cannot make that address
//
// In both cases the tunnel is a dynamic netifd interface with the uplink's own name, so the firewall zone, mwan3,
// the health checks and the screens find it where they look for any uplink. netifd ignores a section with
// `disabled 1`, which leaves the name free:
//
//   network.wan    disabled 1, orbo_tunnel 1 (orbo.uciops is_off: not a disabled uplink), device eth1.836
//   network.wan6   DHCPv6; iface_map 0: OpenWrt's script would make the tunnel as wan6_4, with an MTU of 1280, and
//                  loses it when the prefix changes (netifd removes a dynamic interface whose settings change)
//   orbo.provider_wan  address (full IPv4), large 1 (packets of 1500 bytes)
//
// /usr/libexec/orbo-free (run by the DHCPv6 client's hook and hotplug) keeps the tunnel as `tunnel()` says.
//
// No I/O and no native modules. Installed as /usr/share/ucode/orbo/free.uc, imported as 'orbo.free'.

'use strict';

import * as U from 'orbo.uciops';

/** Free's border relay, when the line does not name it (published by users). */
const RELAY = '2a01:e00:29:200a::fffd';

/** The IPv6 header around each IPv4 packet. */
const OVERHEAD = 40;
/** Inside the tunnel: what any hardware can carry, and full-size packets with what they need on the line. */
const MTU = 1460, MTU_LARGE = 1500, LINE_LARGE = MTU_LARGE + OVERHEAD, MTU_MIN = 1280;

const given = (v) => v != null && v !== '';

/** The feature (orbo.packages) that makes the tunnel. */
const feature = (address) => given(address) ? 'dslite' : 'map';
/** netifd's handler of each, installed by it. */
const HANDLER = { map: '/lib/netifd/proto/map.sh', dslite: '/lib/netifd/proto/dslite.sh' };

/** An IPv4 address the Internet can use: Free gives nothing else. */
function is_public(ip) {
	if (!U.is_ipv4(ip))
		return false;

	const p = map(split(ip, '.'), (x) => +x), a = p[0], b = p[1];

	return !(a == 0 || a == 10 || a == 127 || a >= 224 || (a == 100 && b >= 64 && b < 128) || (a == 169 && b == 254) ||
		(a == 172 && b >= 16 && b < 32) || (a == 192 && b == 168));
}

/* ── the tunnel ──────────────────────────────────────────────────────── */

/** <prefix>:0:ffff:ffff:0, the router's end of the tunnel for a full IPv4 address. */
function endpoint(prefix) {
	const p = iptoarr(prefix ?? '');

	return length(p) == 16 ? arrtoip([...slice(p, 0, 8), 0, 0, 0xff, 0xff, 0xff, 0xff, 0, 0]) : null;
}

/** The border relay in a rule of odhcp6c (`type=map-e,…,br=2001:db8::1,`), or null. */
function relay_of(rule) {
	const br = match(rule ?? '', /(^|[, ])br=([0-9a-fA-F:.]+)/)?.[2];

	return length(iptoarr(br ?? '')) == 16 ? br : null;
}

/**
 * The delegated prefix in use, of netifd's list. One that the line withdrew stays listed for a while, often first,
 * with a preferred lifetime of 0 (no lifetime at all: for ever). A shared address has no choice: map's mapcalc takes
 * the first one, so its tunnel moves once the old prefix is gone (odhcp6c: a minute).
 */
function prefix_of(list, full) {
	return !full ? list?.[0] : filter(list ?? [], (p) => p?.preferred == null || p.preferred > 0)[0] ?? list?.[0];
}

/** MTU inside the tunnel for a line of `line` bytes. */
function inner_mtu(line, large) {
	return max(MTU_MIN, min(line - OVERHEAD, large ? MTU_LARGE : MTU));
}

/**
 * The netifd interfaces of uplink `id` now (`network add_dynamic`), or { problem } when there can be none:
 * 'waiting' (DHCPv6 has no answer yet), 'no-prefix' or 'no-rule' (the line did not describe the shared IPv4).
 * `o`: { address?, large?, metric }, `line`: { up, prefix: { address, mask }, rule, mtu } as the line is.
 */
function tunnel(id, o, line) {
	const six = `${id}6`, full = given(o.address);

	if (!line?.up)
		return { problem: 'waiting' };

	if (!line.prefix?.address)
		return { problem: 'no-prefix' };

	// netifd (25.12) crashes when it removes `wan6` from its configuration while the interface it looks at next (by
	// name) sits on it: that is `wan_`, the one with the tunnel's address, below and in map.sh. An interface that does
	// nothing between the two keeps them apart.
	const apart = { name: `${six}_`, proto: 'none' };
	const base = { name: id, tunlink: six, mtu: inner_mtu(line.mtu, o.large), metric: +o.metric };

	if (!full)
		return length(trim(line.rule ?? ''))
			// ip6prefix: map.sh ignores it next to a rule. It makes a new prefix a new configuration.
			? { interfaces: [{ ...base, proto: 'map', maptype: 'map-e', rule: trim(line.rule), ip6prefix: line.prefix.address }, apart] }
			: { problem: 'no-rule' };

	const local = endpoint(line.prefix.address);

	return { interfaces: [
		{ ...base, proto: 'ipip6', peeraddr: relay_of(line.rule) ?? RELAY, ip6addr: local, ip4ifaddr: o.address },
		// The address must be the router's own: map.sh does the same for its tunnels.
		{ name: `${id}_`, ifname: `@${six}`, proto: 'static', ip6addr: [local] },
		apart,
	] };
}

/** The ports of a shared address, from netifd's entry of the tunnel: { address, ports: [[16384, 32767]] } or null. */
function shared_of(entry) {
	const ports = [];
	let address = null;

	for (let r in entry?.data?.firewall ?? []) {
		const m = match(`${r?.snat_port ?? ''}`, /^([0-9]+)-([0-9]+)$/);

		if (!m || !U.is_ipv4(r.snat_ip))
			continue;

		address = r.snat_ip;

		if (!length(filter(ports, (p) => p[0] == +m[1])))
			push(ports, [+m[1], +m[2]]);
	}

	return address ? { address, ports } : null;
}

const table_of = (id) => `orbo_free_${id}`;

/**
 * Pings through a shared address: their identifier must be in the port range too (RFC 7597), or the answers go to
 * another home. fw4 drops the rule map.sh makes for them ("specifies ports but no UDP/TCP protocol").
 */
function nft_ruleset(id, device, shared) {
	const t = `table inet ${table_of(id)}`, p = shared.ports[0];

	return `${t}
delete ${t}
${t} {
	chain srcnat {
		type nat hook postrouting priority srcnat - 5; policy accept;
		oifname "${device}" ip protocol icmp snat ip to ${shared.address}:${p[0]}-${p[1]}
	}
}
`;
}

/* ── the profile ─────────────────────────────────────────────────────── */

const state_of = (cfg, id) => cfg?.orbo?.[`provider_${id}`];

const PROFILE = {
	vlan: 836,
	priority: null,
	tunnel: true,
	/** The orbo.packages feature it needs: installed before the change, since it takes the Internet away. */
	feature: (o) => feature(o?.address),
	read: (cfg, id, mac) => {
		const s = state_of(cfg, id), address = U.opt(s, 'address');

		return {
			macaddr: mac ?? '',
			...(address != null ? { address } : {}),
			...(U.opt(s, 'large') == '1' ? { large: true } : {}),
		};
	},
	errors: (o, cfg, id, valid_mac) => {
		if (type(o) != 'object')
			return [['free', 'bad-value']];

		const out = [];

		if (!given(o.macaddr))
			push(out, ['free.macaddr', 'required']);
		else if (!valid_mac(o.macaddr))
			push(out, ['free.macaddr', 'bad-value']);

		if (given(o.address) && !is_public(o.address))
			push(out, ['free.address', 'bad-value']);

		if (o.large != null && type(o.large) != 'bool')
			push(out, ['free.large', 'bad-value']);

		return out;
	},
	options: (cfg, id, o) => ({
		state: { address: o.address ?? '', large: o.large ? '1' : '' },
		v4: {},
		v6: {
			proto: 'dhcpv6', reqaddress: 'try', reqprefix: 'auto', iface_map: '0',
			clientid: `00030001${lc(replace(o.macaddr, /:/g, ''))}`,
		},
	}),
};

/** What /usr/libexec/orbo-free keeps up: { address?, large, metric } of uplink `id`, or null. */
function settings(cfg, id) {
	const s = cfg?.network?.[id], p = state_of(cfg, id);

	if (U.opt(p, 'provider') != 'free' || U.opt(s, 'orbo_tunnel') != '1')
		return null;

	return { address: U.opt(p, 'address'), large: U.opt(p, 'large') == '1', metric: U.opt(s, 'metric') ?? '0' };
}

/**
 * `WanStatus.tunnel`: { state, shared, ports?, mtu? }. `entry`, `six`: netifd's entries of the uplink and its DHCPv6
 * sibling. `seen`: { rule, mtu } kept by orbo-free, and `package`: false when what makes the tunnel is missing.
 */
function status(cfg, id, entry, six, seen) {
	const o = settings(cfg, id);

	if (!o)
		return null;

	const r = { shared: !given(o.address) };

	if (entry?.up) {
		r.state = 'up';

		if (seen?.mtu)
			r.mtu = seen.mtu;

		if (r.shared)
			r.ports = shared_of(entry)?.ports ?? [];

		return r;
	}

	const line = { up: !!six?.up, prefix: six?.['ipv6-prefix']?.[0], rule: seen?.rule, mtu: 1500 };

	r.state = seen?.package === false ? 'no-package' : (tunnel(id, o, line).problem ?? 'waiting');
	return r;
}

export {
	RELAY, HANDLER, LINE_LARGE, PROFILE,
	feature, is_public, endpoint, prefix_of, relay_of, inner_mtu, tunnel, shared_of, table_of, nft_ruleset, settings, status
};
