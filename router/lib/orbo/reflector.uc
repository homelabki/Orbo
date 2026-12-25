// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Casting and printers across networks (#362): pure logic of the mDNS reflector, unit-tested on the host.
// Used by router/libexec/orbo-reflector (writes avahi's config for /etc/init.d/orbo-reflector) and
// router/ucode/orbo-reflector.uc (status).
//
// The settings are UCI, staged through orbo.apply with the firewall sections they need (docs/api.md ›
// orbo.reflector): `orbo.mdns` (type mdns) with `reflect` 1|0 and `list network`.
// avahi-daemon (package avahi-nodbus-daemon, feature `reflector`) does the reflecting. It publishes
// nothing: umdns stays the one that answers <hostname>.local and announces Orbo.

'use strict';

const DAEMON = '/usr/sbin/avahi-daemon';
const CONF = '/var/etc/orbo-avahi.conf';
/** Networks reflected at most. */
const MAX_NETWORKS = 8;

/** What crosses: casting, AirPlay, speakers, printers and scanners. Anything else stays on its network. */
const SERVICES = [
	'_googlecast._tcp',
	'_airplay._tcp', '_raop._tcp', '_companion-link._tcp', '_appletv-v2._tcp',
	'_androidtvremote2._tcp', '_amzn-wplay._tcp',
	'_spotify-connect._tcp', '_sonos._tcp',
	'_ipp._tcp', '_ipps._tcp', '_printer._tcp', '_pdl-datastream._tcp',
	'_scanner._tcp', '_uscan._tcp', '_uscans._tcp',
];

const UPLINKS = ['wan', 'wan2', 'wan6', 'wwan'];
const NAME = /^[A-Za-z0-9_]{1,32}$/;
const IFNAME = /^[A-Za-z0-9_.-]{1,15}$/;

function as_list(v) {
	return type(v) == 'array' ? v : (type(v) == 'string' ? filter(split(v, /[ \t]+/), (x) => x != '') : []);
}

/** Networks that face the internet: the uplinks by name, and every network of a wan/wwan or NAT zone. */
function outside(cfg) {
	const out = [...UPLINKS];

	for (let name, s in cfg?.firewall ?? {})
		if (s?.['.type'] == 'zone' && (s.name == 'wan' || s.name == 'wwan' || s.masq == '1' || s.masq6 == '1'))
			push(out, ...as_list(s.network));

	return out;
}

function enabled(cfg) {
	return cfg?.orbo?.mdns?.reflect == '1';
}

/**
 * The networks to reflect between: [{ name, device }]. `cfg` is { orbo, network, firewall } (uci get_all of
 * each), `l3(name)` netifd's device of a network whose config names none. Only the router's own networks
 * (proto static); never one that faces the internet, by name, zone or device, whatever the config says.
 */
function networks(cfg, l3) {
	const out = [], ext = outside(cfg), ext_dev = {}, seen = {};
	const device = (n) => {
		const d = cfg.network[n].device;

		return type(d) == 'string' && d != '' && substr(d, 0, 1) != '@' ? d : l3?.(n);
	};

	for (let n in ext)
		if (cfg?.network?.[n]?.['.type'] == 'interface') {
			const d = device(n);

			if (d)
				ext_dev[d] = true;
		}

	for (let n in as_list(cfg?.orbo?.mdns?.network)) {
		const s = cfg?.network?.[n];

		if (!match(n, NAME) || s?.['.type'] != 'interface' || s.proto != 'static' || s.disabled == '1' || n == 'loopback' || n in ext)
			continue;

		const d = device(n);

		if (type(d) != 'string' || !match(d, IFNAME) || d == 'lo' || ext_dev[d] || seen[d] || length(out) >= MAX_NETWORKS)
			continue;

		seen[d] = true;
		push(out, { name: n, device: d });
	}

	return out;
}

/** avahi-daemon.conf for these networks. `dbus`: the D-Bus build is installed (it must not insist on D-Bus). */
function conf_text(nets, dbus) {
	return join('\n', [
		'# Written by Orbo (/etc/init.d/orbo-reflector) from orbo.mdns. Do not edit.',
		'[server]',
		'use-ipv4=yes',
		'use-ipv6=yes',
		'allow-interfaces=' + join(',', map(nets, (n) => n.device)),
		...(dbus ? ['enable-dbus=warn'] : []),
		'',
		'[wide-area]',
		'enable-wide-area=no',
		'',
		'[publish]',
		'disable-publishing=yes',
		'disable-user-service-publishing=yes',
		'',
		'[reflector]',
		'enable-reflector=yes',
		'reflect-ipv=no',
		'reflect-filters=' + join(',', map(SERVICES, (s) => `${s}.local`)),
		'',
	]);
}

export { DAEMON, CONF, SERVICES, MAX_NETWORKS, enabled, networks, conf_text };
