// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// The provider profiles of a wired DHCP uplink (#425): the router takes the place of the provider's box for
// Internet access. All EXPERIMENTAL: made from what users of lafibre.info published, never tried on a line by us.
//
// A profile is data, plus code where the provider needs some (Orange's login). `WizardUplink.<name>` holds its
// settings:
//
//   vlan       the VLAN of the line, or null (untagged)
//   priority   what leaves with 802.1p 6 (orbo.profile nft_ruleset), or null: the line has no priorities
//   igmpversion  IGMP version forced on the line's device, when the TV comes on it (orbo.tv)
//   read       (cfg, uplink, mac) → the settings in use, or null
//   errors     (settings, cfg, uplink, valid_mac) → [[field, code]]
//   options    (cfg, uplink, settings) → { login?, state?, v4, v6 }: DHCP options (orbo.profile apply_ops)
//   tunnel     true: IPv4 comes in a tunnel over IPv6 ('orbo.free'), no DHCPv4
//   feature    (settings) → the orbo.packages feature it cannot work without; absent when none
//   refusal    (address, replies) → `WanStatus.refused` or null; absent when no sign of a refusal is known
//
// No I/O and no native modules. Installed as /usr/share/ucode/orbo/providers.uc, imported as 'orbo.providers'.

'use strict';

import * as U from 'orbo.uciops';
import * as E from 'orbo.profile';
import * as O from 'orbo.orange';
import * as F from 'orbo.free';

const bare = (mac) => lc(replace(mac, /:/g, ''));
const given = (v) => v != null && v !== '';

/**
 * The client identifiers of a box with this MAC address: 01 + MAC and DUID 00030001 + MAC. OpenWrt 25.12's own
 * defaults are not those: a new installation gets a `dhcp_default_duid` of its own, used for both.
 */
function identity(mac) {
	return given(mac)
		? { v4: { clientid: `01${bare(mac)}` }, v6: { clientid: `00030001${bare(mac)}` } }
		// The same two from the port's own address, since 25.12.6; older versions ignore it.
		: { v4: { sendclientid: 'hardware' }, v6: { sendclientid: 'hardware' } };
}

function mac_errors(name, o, required, valid_mac) {
	if (type(o) != 'object')
		return [[name, 'bad-value']];

	if (!given(o.macaddr))
		return required ? [[`${name}.macaddr`, 'required']] : [];

	return valid_mac(o.macaddr) ? [] : [[`${name}.macaddr`, 'bad-value']];
}

/* ── Bouygues Telecom ────────────────────────────────────────────────── */

const BOUYGUES = {
	vlan: 100,
	// Published setups only raise DHCP, and IGMP to 5 (3 until February 2025) for the TV, whose channels come on
	// this line. Always set, with IGMPv2: without a TV box port no IGMP leaves, and giving a port that role
	// does not have to cut the Internet.
	priority: { match: ['udp sport 68 udp dport 67', 'udp sport 546 udp dport 547'], igmp: 5, egress: ['5:5', '6:6'] },
	igmpversion: '2',
	read: (cfg, id, mac) => ({ macaddr: mac ?? '' }),
	errors: (o, cfg, id, valid_mac) => mac_errors('bouygues', o, true, valid_mac),
	options: (cfg, id, o) => {
		const who = identity(o.macaddr);

		return {
			v4: { ...who.v4, vendorid: 'BYGTELIAD' },
			// No release: giving the prefix back and asking again was reported to block IPv6 for an hour.
			v6: { ...who.v6, proto: 'dhcpv6', reqaddress: 'try', reqprefix: 'auto', norelease: '1', skpriority: '6' },
		};
	},
};

/* ── SFR / RED ───────────────────────────────────────────────────────── */

/**
 * What a NB6VAC box says. SFR is reported to check only that it starts with `neufbox`; this full value was
 * reported working most recently and also passes a stricter check.
 */
const SFR_VENDOR = 'neufbox_NB6VAC-MAIN-R4.0.47h3_NB6VAC-FXC-r2';

const SFR = {
	vlan: null,
	priority: null,
	read: (cfg, id, mac) => {
		const vendor = U.opt(cfg.network?.[id], 'vendorid'), r = {};

		if (mac != null)
			r.macaddr = mac;

		if (vendor != null && vendor != SFR_VENDOR)
			r.vendorid = vendor;

		return r;
	},
	errors: (o, cfg, id, valid_mac) => {
		const out = mac_errors('sfr', o, false, valid_mac), v = o?.vendorid;

		if (given(v)) {
			if (type(v) != 'string' || !match(v, /^neufbox[A-Za-z0-9._-]*$/))
				push(out, ['sfr.vendorid', 'bad-value']);
			else if (length(v) > 128)
				push(out, ['sfr.vendorid', 'too-long']);
		}

		return out;
	},
	// DHCPv6 option 16 is not sent: an OpenWrt setup without it was reported working, and the published values
	// do not agree.
	options: (cfg, id, o) => {
		const who = identity(o.macaddr);

		return {
			v4: { ...who.v4, vendorid: given(o.vendorid) ? o.vendorid : SFR_VENDOR },
			v6: { ...who.v6, proto: 'dhcpv6', reqaddress: 'try', reqprefix: 'auto' },
		};
	},
};

/* ── the list ────────────────────────────────────────────────────────── */

const PROFILES = { orange: O.PROFILE, bouygues: BOUYGUES, sfr: SFR, free: F.PROFILE };

/** The provider asked for in a `WizardUplink`, or null. */
function wanted(u) {
	if (u?.proto == 'dhcp')
		for (let name in PROFILES)
			if (u[name] != null)
				return name;

	return null;
}

/** The provider of uplink `id`, when it is one of the list. `cfg`: { orbo, network }. */
function current(cfg, id) {
	const name = E.current(E.from(cfg), id);

	return PROFILES[name ?? ''] ? name : null;
}

/** { wan: "eth1.832" }: the uplinks that need priority rules. */
const lines_of = (cfg) => E.lines_of(cfg, filter(keys(PROFILES), (n) => PROFILES[n].priority != null));

export { PROFILES, SFR_VENDOR, wanted, current, lines_of };
