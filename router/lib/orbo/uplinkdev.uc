// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// The network device of a wired uplink (#425): an optional VLAN (`<port>.<vid>`), MAC address, 802.1p map and
// IGMP version. netifd makes a plain VLAN from the name alone; the rest needs a `device` section:
//
//   network.orbo_dev_<uplink>   Orbo's own, added and removed with the settings
//   any other section of that   the board's (many set the WAN port's MAC address) or the user's: only the
//   device                      options needed are changed. What was there is kept in it as `orbo_macaddr` and
//                               `orbo_egress`, `orbo_igmpversion` ('-' = nothing), with `orbo_uplink`, and put back afterwards.
//
// No I/O and no native modules. Installed as /usr/share/ucode/orbo/uplinkdev.uc, imported as 'orbo.uplinkdev'.

'use strict';

import * as U from 'orbo.uciops';

const MAC = /^[0-9A-Fa-f]{2}(:[0-9A-Fa-f]{2}){5}$/;
const NONE = '-';

const own_of = (id) => `orbo_dev_${id}`;

/** "eth1.832" → { base: "eth1", vlan: 832 }; without a VLAN { base }. Null for no device or an alias. */
function split_device(dev) {
	if (type(dev) != 'string' || !length(dev) || substr(dev, 0, 1) == '@')
		return null;

	const m = match(dev, /^(.+)\.([0-9]+)$/);

	return m ? { base: m[1], vlan: +m[2] } : { base: dev };
}

/** A MAC address a router can use as its own: not a group address, not all zeros. */
function valid_mac(v) {
	return type(v) == 'string' && match(v, MAC) != null && !(hex(substr(v, 0, 2)) & 1) && v != '00:00:00:00:00:00';
}

/** The section that carries what Orbo set for uplink `id`, or null. */
function section_of(network, id) {
	if (network?.[own_of(id)] != null)
		return network[own_of(id)];

	for (let name, s in network ?? {})
		if (type(s) == 'object' && s['.type'] == 'device' && U.opt(s, 'orbo_uplink') == id)
			return s;

	return null;
}

/** The MAC address set in Orbo for uplink `id`, or null. */
function mac_of(network, id) {
	return U.opt(section_of(network, id), 'macaddr');
}

/** The options that give a borrowed section its own values back. */
function give_back(s) {
	const v = { orbo_uplink: '', orbo_macaddr: '', orbo_egress: '', orbo_igmpversion: '' };
	const mac = U.opt(s, 'orbo_macaddr'), egress = U.opt(s, 'orbo_egress'), igmp = U.opt(s, 'orbo_igmpversion');

	if (mac != null)
		v.macaddr = mac == NONE ? '' : mac;

	if (egress != null)
		v.egress_qos_mapping = egress == NONE ? [] : split(egress, ' ');

	if (igmp != null)
		v.igmpversion = igmp == NONE ? '' : igmp;

	return v;
}

/**
 * The device sections for uplink `id` on `port`, in builder `b` (orbo.uciops). `o`: { vlan, macaddr,
 * egress (list), igmpversion }, all optional: with none of the last three, everything Orbo set is taken away.
 */
function device_ops(b, id, port, o) {
	const name = o?.vlan != null ? `${port}.${o.vlan}` : port;
	const wanted = o?.macaddr != null || length(o?.egress ?? []) > 0 || o?.igmpversion != null;
	let theirs = null;

	for (let s in b.sections('network', 'device')) {
		if (s['.name'] == own_of(id))
			continue;

		if (U.opt(s, 'orbo_uplink') == id) {
			b.set('network', s['.name'], give_back(s));
			s = b.now('network', s['.name']);
		}

		if (U.opt(s, 'name') == name)
			theirs = s;
	}

	if (!wanted || theirs)
		b.remove('network', own_of(id));

	if (!wanted)
		return;

	if (theirs) {
		const v = { orbo_uplink: id };

		if (o.macaddr != null) {
			v.orbo_macaddr = U.opt(theirs, 'macaddr') ?? NONE;
			v.macaddr = o.macaddr;
		}

		if (length(o.egress ?? [])) {
			v.orbo_egress = join(' ', U.list(theirs, 'egress_qos_mapping')) || NONE;
			v.egress_qos_mapping = [...o.egress];
		}

		if (o.igmpversion != null) {
			v.orbo_igmpversion = U.opt(theirs, 'igmpversion') ?? NONE;
			v.igmpversion = o.igmpversion;
		}

		b.set('network', theirs['.name'], v);
		return;
	}

	b.ensure('network', 'device', own_of(id), {
		name,
		type: o.vlan != null ? '8021q' : '',
		ifname: o.vlan != null ? port : '',
		vid: o.vlan != null ? `${o.vlan}` : '',
		macaddr: o.macaddr ?? '',
		egress_qos_mapping: [...(o.egress ?? [])],
		igmpversion: o.igmpversion ?? '',
	});
}

/**
 * Port roles: uplink `id` moves to `port` with the VLAN `vlan` it had (null: it lost its port). A MAC address
 * without a VLAN is on the port itself: a port that is no longer an uplink gets its own back.
 */
function move_ops(b, id, port, vlan) {
	const s = section_of(b.cfg?.network, id);

	if (s == null || (port == null && split_device(U.opt(s, 'name'))?.vlan != null))
		return;

	if (port == null)
		return device_ops(b, id, U.opt(s, 'name'), null);

	device_ops(b, id, port, { vlan, macaddr: U.opt(s, 'macaddr'), egress: U.list(s, 'egress_qos_mapping'), igmpversion: U.opt(s, 'igmpversion') });
}

export { split_device, valid_mac, section_of, mac_of, device_ops, move_ops };
