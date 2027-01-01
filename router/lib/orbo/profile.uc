// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// How a provider profile (#425) sits on a wired DHCP uplink. The profiles themselves are in 'orbo.providers'.
//
//   network.<uplink>       proto dhcp (or SECRET_PROTO), with the options the provider's box sends
//   network.<uplink>6      proto dhcpv6 (or SECRET_PROTO) on the same device; added when missing, then removed again
//   network.orbo_dev_…     the device: VLAN, MAC address, 802.1p map (orbo.uplinkdev)
//   orbo.provider_<uplink> provider, login, address and large (Free), and what the options above were before (`v4_…`, `v6_…`)
//
// Every option in V4_OPTIONS and V6_OPTIONS is the profile's while it is on, so going from one provider to
// another keeps the values saved by the first one: they are what plain DHCP gets back.
//
// No I/O and no native modules. Installed as /usr/share/ucode/orbo/profile.uc, imported as 'orbo.profile'.

'use strict';

import * as U from 'orbo.uciops';

/** The only entry of the 802.1p map: priority 6, given by nft_ruleset(). What skips the hook leaves with 0. */
const EGRESS = ['6:6'];

const V4_OPTIONS = ['clientid', 'sendclientid', 'vendorid', 'hostname', 'broadcast', 'norelease', 'reqopts', 'defaultreqopts',
	'sendopts', 'secretopts', 'classlessroute', 'iface6rd', 'ipaddr'];
const V6_OPTIONS = ['proto', 'disabled', 'reqaddress', 'reqprefix', 'clientid', 'sendclientid', 'norelease', 'reqopts',
	'defaultreqopts', 'noclientfqdn', 'noacceptreconfig', 'skpriority', 'sendopts', 'secretopts', 'userclass', 'vendorclass', 'iface_map'];

/**
 * dhcp and dhcpv6 with one more list, `secretopts`: options like those of `sendopts`, kept out of the system log
 * (#435, router/netifd/orbo-dhcp.sh). A profile that sends a secret uses them.
 */
const SECRET_PROTO = { v4: 'orbo_dhcp', v6: 'orbo_dhcpv6' };

const state_of = (id) => `provider_${id}`;

const from = (cfg) => (config, name) => cfg?.[config]?.[name];

/** The provider of uplink `id`, or null. `get`: (config, section) → section. */
function current(get, id) {
	return U.opt(get('orbo', state_of(id)), 'provider');
}

/** OpenWrt's defaults (no option) for all of `names`, then `values`. */
function only(names, values) {
	const out = {};

	for (let k in names)
		out[k] = values[k] ?? '';

	return out;
}

/** The protocol of the uplink itself with the options `o` of a profile. */
const v4_proto = (o) => o.v4.proto ?? 'dhcp';

/**
 * Turns uplink `id` (its proto and device already set) into a line of `provider`, in builder `b`. `o`: { login?,
 * state? (Free), v4, v6 }, the options of the two interfaces; what is not named gets OpenWrt's default. True when
 * `network.<id>6` was added.
 */
function apply_ops(b, id, provider, device, o) {
	const six = `${id}6`, name = state_of(id), was = current(b.section, id);
	const v6 = only(filter(V6_OPTIONS, (k) => k != 'disabled'), o.v6);
	const now = { provider, login: o.login ?? '', address: o.state?.address ?? '', large: o.state?.large ?? '' };
	let added = false;

	if (was != provider) {
		const old6 = b.now('network', six);

		added = old6 == null;
		v6.disabled = '';

		if (added)
			now.v6_added = '1';

		if (was == null) {
			const v4 = b.now('network', id);

			for (let k in V4_OPTIONS)
				now[`v4_${k}`] = v4?.[k];

			if (!added) {
				for (let k in V6_OPTIONS)
					now[`v6_${k}`] = old6[k];

				// The wan device itself follows the uplink; an alias (`@wan`) is put back.
				if (substr(U.opt(old6, 'device') ?? '', 0, 1) == '@')
					now.v6_device = old6.device;
			}
		}
	}

	b.ensure('orbo', 'provider', name, now);
	b.set('network', id, { ...only(V4_OPTIONS, o.v4), proto: v4_proto(o) });

	if (was != provider || b.has('network', six))
		b.ensure('network', 'interface', six, { ...v6, device });

	return added;
}

/** Back to what the uplink was before its profile. True when `network.<id>6` (added by it) was removed. */
function leave_ops(b, id) {
	const name = state_of(id), six = `${id}6`;

	if (current(b.section, id) == null)
		return false;

	const saved = b.now('orbo', name), v4 = { proto: 'dhcp' }, v6 = {};
	const added = U.opt(saved, 'v6_added') == '1';

	for (let k in V4_OPTIONS)
		v4[k] = saved[`v4_${k}`] ?? '';

	b.set('network', id, v4);

	if (added)
		b.remove('network', six);
	else if (b.has('network', six)) {
		for (let k in V6_OPTIONS)
			v6[k] = saved[`v6_${k}`] ?? '';

		if (saved.v6_device != null)
			v6.device = saved.v6_device;

		b.set('network', six, v6);
	}

	b.remove('orbo', name);
	return added;
}

/** Does an interface of the `network` config use SECRET_PROTO? */
function has_secret_proto(network) {
	for (let name, s in network ?? {})
		if (s?.['.type'] == 'interface' && (s.proto == SECRET_PROTO.v4 || s.proto == SECRET_PROTO.v6))
			return true;

	return false;
}

/* ── priority ────────────────────────────────────────────────────────── */

const table_of = (provider, id) => `orbo_${provider}_${id}`;

/**
 * The nftables rules for `device`; loading them again replaces them. `p`: { match: what leaves with priority 6,
 * igmp: the priority of IGMP, dscp: true to clear the DSCP of the rest }. Everything else leaves with priority 0.
 * The VLAN device needs the same priorities in its map (`egress`, else EGRESS).
 */
function nft_ruleset(provider, id, device, p) {
	const t = `table netdev ${table_of(provider, id)}`;
	const rules = [
		...map(p.match, (m) => `${m} meta priority set 0:6 accept`),
		...(p.igmp ? [`ip protocol igmp meta priority set 0:${p.igmp} accept`] : []),
		'meta priority set 0:0',
		...(p.dscp ? ['ip dscp != cs0 ip dscp set cs0', 'ip6 dscp != cs0 ip6 dscp set cs0'] : []),
	];

	return `${t}
delete ${t}
${t} {
	chain egress {
		type filter hook egress device "${device}" priority 0; policy accept;
		${join('\n\t\t', rules)}
	}
}
`;
}

/** Checked with `nft -c`: does this kernel have the egress hook? */
const NFT_PROBE = 'table netdev orbo_orange_probe { chain egress { type filter hook egress device "lo" priority 0; }; }\n';

/** { wan: "eth1.832" }: the uplinks of one of `providers`, from the committed `orbo` and `network`. */
function lines_of(cfg, providers) {
	const out = {};

	for (let id in ['wan', 'wan2']) {
		const s = cfg?.network?.[id];

		if (current(from(cfg), id) in providers && U.opt(s, 'disabled') != '1' && match(U.opt(s, 'device') ?? '', /^[A-Za-z0-9._-]+$/))
			out[id] = s.device;
	}

	return out;
}

export {
	EGRESS, SECRET_PROTO, has_secret_proto, v4_proto, state_of, from, current, apply_ops, leave_ops, table_of, nft_ruleset,
	NFT_PROBE, lines_of
};
