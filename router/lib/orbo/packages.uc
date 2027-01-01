// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Pure logic for `orbo.packages` (apk package management, #20, #48, #68): parsers for apk's
// installed database, world file, `apk list` and `apk add --simulate -v` output, `df`, the feed
// lists; which packages may be removed; the optional features; job views. No file or process
// access here; router/ucode/orbo-packages.uc does that.

'use strict';

import { sh_quote } from 'orbo.files';
import * as U from 'orbo.uciops';
import * as TV from 'orbo.tv';
import * as FR from 'orbo.free';

const DIR = '/tmp/orbo/packages';

/* router packages (#403) */
/** The features a router gets from the setup wizard; no other role does, and orbo depends on none of them. */
const ROUTER_FEATURES = ['mwan3', 'sqm', 'wireguard', 'doh'];
/** What the router installs on its own when the configuration needs it: those, and the TV box port's and Free's (#425). */
const WANTABLE = [...ROUTER_FEATURES, 'igmpproxy', 'map', 'dslite'];
/** Features still to install (once there is Internet): { features, reason, at }. In /etc/orbo: kept by sysupgrade. */
const WANT_FILE = '/etc/orbo/packages.json';
/** What comes after they are installed: Orbo's settings for them, netifd's WireGuard handler, the list above. */
const ADOPT = '/usr/libexec/orbo-packages adopt';
/* /router packages (#403) */

/** Optional features Orbo can add (Packages board, docs/api.md). */
const FEATURES = [
	{ id: 'mwan3', packages: ['mwan3'], after: ADOPT },
	{ id: 'sqm', packages: ['sqm-scripts'], after: ADOPT },
	{ id: 'wireguard', packages: ['wireguard-tools'], after: ADOPT },
	// encrypted DNS (#403): DNS over HTTPS, set up by orbo.dns.
	{ id: 'doh', packages: ['https-dns-proxy'], after: ADOPT },
	// TV box port (#425): optional, not a dependency of orbo. Run by /etc/init.d/orbo-tv with its own
	// configuration, which turns the package's own service off (it would relay to Home). ethtool: libexec/orbo-tv.
	{ id: 'igmpproxy', packages: ['igmpproxy', 'ethtool'], after: ADOPT },
	// Free (#425): optional, not dependencies of orbo. IPv4 in IPv6: MAP-E for a shared address, a plain tunnel for
	// a full one. netifd restarts after it (ADOPT).
	{ id: 'map', packages: ['map'], after: ADOPT },
	{ id: 'dslite', packages: ['ds-lite'], after: ADOPT },
	{ id: 'nlbwmon', packages: ['nlbwmon'] },
	{ id: 'ddns', packages: ['ddns-scripts'] },
	// vpn clients (#53): optional, not a dependency of orbo.
	{ id: 'openvpn', packages: ['openvpn-mbedtls'] },
	// upnp (#51): optional, not a dependency of orbo.
	{ id: 'upnp', packages: ['miniupnpd-nftables'] },
	// casting and printers (#362): optional, not a dependency of orbo. avahi as an mDNS reflector, run by
	// /etc/init.d/orbo-reflector. Without its scripts: the package's own service would announce the router
	// next to umdns. The D-Bus build, when there already, does it too.
	{ id: 'reflector', packages: ['avahi-nodbus-daemon'], any: ['avahi-nodbus-daemon', 'avahi-dbus-daemon'], no_scripts: true },
	// apps (#78): optional, not a dependency of orbo. Installed without its scripts: the package's
	// postinst would start netifyd with the stock conf (signature updates from api.netify.ai) before
	// Orbo writes its local-only one; orbo.apps setEnabled starts it.
	{ id: 'netifyd', packages: ['netifyd'], no_scripts: true },
	// storage (#77): optional, not a dependency of orbo. USB drives (automount), SMB, DLNA.
	{ id: 'storage', packages: ['block-mount', 'kmod-usb-storage', 'kmod-fs-vfat', 'kmod-fs-exfat', 'kmod-fs-ext4', 'kmod-fs-ntfs3'] },
	{ id: 'smb', packages: ['ksmbd-server'] },
	{ id: 'dlna', packages: ['minidlna'] },
	// install space (#251): optional. Extroot on a drive (mkfs.ext4), or on a new UBI volume of free flash.
	{ id: 'extroot', packages: ['e2fsprogs', 'block-mount'] },
	{ id: 'ubi', packages: ['ubi-utils', 'block-mount'] },
	// terminal (#202): optional, not a dependency of orbo. Orbo's build `orbo-ttyd` (#284: its own
	// libwebsockets linked in; OpenWrt's ttyd exits at once on snapshot, #271) is what Orbo installs;
	// OpenWrt's `ttyd` counts too when it is there. Installed without scripts, so the stock ttyd service
	// (a login prompt on the LAN, port 7681) is neither enabled nor started (orbo-ttyd has none).
	// #310: `install` adds orbo-ttyd even when OpenWrt's ttyd is the one installed (`own`), and the
	// list says when OpenWrt's ttyd cannot run here (`stock_broken`, see stock_broken()).
	{ id: 'terminal', packages: ['orbo-ttyd'], stock: ['ttyd'], no_scripts: true, prefer_own: true },
	// notifications (#253): optional, not a dependency of orbo. msmtp sends the e-mail channel.
	{ id: 'email', packages: ['msmtp'] },
	// bridge mode (#232): optional, not a dependency of orbo. The relayd pseudo-bridge (netifd proto relay).
	// The network restarts after it: netifd loads protocol handlers only when it starts (#388).
	{ id: 'relayd', packages: ['relayd'], after: '/etc/init.d/network restart' },
	// mesh (#250): optional, orbo never depends on a wpad variant. wpad-mesh-mbedtls (802.11s with SAE,
	// and 802.11v) replaces the stock wpad-basic-mbedtls in one apk transaction (`!<old>`: the wpad
	// variants all provide `hostapd` and `wpa-supplicant` with a version, so only one can be installed).
	// Any wpad with mesh counts as installed. The Wi-Fi restarts while it swaps (`wifi` after it).
	{ id: 'mesh', packages: ['wpad-mesh-mbedtls'], any: ['wpad-mesh-mbedtls', 'wpad-mesh-openssl', 'wpad-mesh-wolfssl', 'wpad-mbedtls', 'wpad-openssl', 'wpad-wolfssl', 'wpad'], replaces: /^(wpad(-basic|-mini)?(-(openssl|wolfssl|mbedtls))?|hostapd(-basic|-mini)?(-(openssl|wolfssl|mbedtls))?|wpa-supplicant(-basic|-mini|-p2p|-mesh)?(-(openssl|wolfssl|mbedtls))?)$/, after: '/sbin/wifi' },
	// mesh networks (#367): optional. Guest and Smart home over the Wi-Fi mesh link (netifd proto vxlan6, with
	// kmod-vxlan). netifd loads protocol handlers only when it starts: the network restarts after it.
	{ id: 'vxlan', packages: ['vxlan'], after: '/etc/init.d/network restart' },
	// backups (#255): optional tools for remote copies, not dependencies of orbo. ccrypt encrypts them
	// (about 40 KB); mount.cifs sends them to an SMB share; OpenSSH's sftp (with its ssh and
	// ssh-keygen, which need libopenssl) to an SFTP server. WebDAV needs nothing: uclient-fetch.
	{ id: 'backup-crypt', packages: ['ccrypt'] },
	{ id: 'backup-smb', packages: ['cifsmount'] },
	{ id: 'backup-sftp', packages: ['openssh-sftp-client', 'openssh-client', 'openssh-keygen'] },
	// tailscale (#209): optional, not a dependency of orbo. Orbo's slim build `orbo-tailscale` (#230,
	// about 6 MB, unpacked to /tmp at boot; same CLI, UCI and state paths) is what Orbo installs; the
	// OpenWrt package `tailscale` (28 MB installed) counts too when it is there (added by hand).
	{ id: 'tailscale', packages: ['orbo-tailscale'], stock: ['tailscale'] },
	// home assistant (#258): optional, not a dependency of orbo. The MQTT client tools without TLS
	// (about 100 KB with libmosquitto); the TLS build counts too when it is there. TLS needs
	// mosquitto-client-ssl (libopenssl, about 1.5 MB more), which replaces the plain build: both own
	// /usr/bin/mosquitto_pub, so its install also asks apk to drop the plain one (`!name`).
	{ id: 'mqtt', packages: ['mosquitto-client-nossl'], stock: ['mosquitto-client-ssl'] },
	{ id: 'mqtt_tls', packages: ['mosquitto-client-ssl'], any: ['mosquitto-client-ssl'], replaces: /^(mosquitto-client-nossl|libmosquitto-nossl)$/ },
	// banip (#364): optional, not a dependency of orbo. Installed without its scripts, so banIP's service
	// is neither enabled nor started, whatever an /etc/config/banip kept from before says; orbo.banip
	// setEnabled does both.
	{ id: 'banip', packages: ['banip'], no_scripts: true },
];

/** apps (#78), casting and printers (#362): packages apk must add with --no-scripts (also through `add`). */
const NO_SCRIPTS = ['netifyd', 'avahi-nodbus-daemon', /* banip (#364) */ 'banip'];

/** apps (#78): `--no-scripts ` when the list holds one of NO_SCRIPTS, else ''. */
function apk_flags(names) {
	for (let n in names ?? [])
		if (index(NO_SCRIPTS, n) >= 0)
			return '--no-scripts ';

	return '';
}

/** Never offered for removal: the system would not boot or Orbo would go away. */
const ESSENTIAL = [
	'apk-mbedtls', 'apk-openssl', 'base-files', 'busybox', 'ca-bundle', 'dropbear', 'firewall4',
	'fstools', 'kernel', 'libc', 'logd', 'mtd', 'netifd', 'orbo', 'procd', 'procd-ujail', 'rpcd',
	'ubox', 'ubus', 'ubusd', 'uci', 'uhttpd', 'uhttpd-mod-ubus', 'urandom-seed', 'urngd',
];

/** Free flash must exceed what an install adds by this factor. */
const SPACE_MARGIN = 1.1;
const MAX_NAMES = 20;
const LIST_MAX = 200;
const LOG_LINES = 20;

/** A package name as apk accepts it. */
function valid_name(n) {
	return type(n) == 'string' && length(n) <= 100 && !!match(n, /^[A-Za-z0-9][A-Za-z0-9._+-]*$/);
}

/** Problems with a `packages` argument: { packages: code } or {}. */
function names_issues(list, allow_empty) {
	if (type(list) != 'array' || (!allow_empty && !length(list)))
		return { packages: 'required' };

	if (length(list) > MAX_NAMES)
		return { packages: 'too-many' };

	for (let i, n in list)
		if (!valid_name(n))
			return { [`packages.${i}`]: 'bad-name' };

	return {};
}

/** The name in a dependency or world entry: `name>=1.2`, `name=1`, `name@tag`, `so:libc.so`. */
function dep_name(d) {
	d = ltrim(d, '!');

	return split(d, /[<>=~@]/)[0];
}

/**
 * /lib/apk/db/installed (apk's text database) → { name: { version, description, size,
 * installed_size, depends: [names], provides: [names] } }.
 */
function parse_installed(text) {
	const out = {};
	let cur = null;

	const flush = () => {
		if (cur?.name)
			out[cur.name] = cur;

		cur = null;
	};

	for (let l in split(text ?? '', '\n')) {
		if (l == '') {
			flush();
			continue;
		}

		const k = substr(l, 0, 2), v = substr(l, 2);

		cur ??= { depends: [], provides: [] };

		switch (k) {
		case 'P:': cur.name = v; break;
		case 'V:': cur.version = v; break;
		case 'A:': cur.arch = v; break;
		case 'T:': cur.description = v; break;
		case 'S:': cur.size = +v; break;
		case 'I:': cur.installed_size = +v; break;
		case 'D:': cur.depends = map(filter(split(v, ' '), (x) => x != ''), dep_name); break;
		case 'p:': cur.provides = map(filter(split(v, ' '), (x) => x != ''), dep_name); break;
		}
	}

	flush();

	return out;
}

/**
 * apk-world pin (#270): `apk add ./orbo-1.0.1-r1.apk` records `orbo><Q1…=` (that file's checksum)
 * or `orbo=1.0.1-r1` in /etc/apk/world, and `apk upgrade orbo` then never leaves that version.
 * Returns the world text with those entries of `names` back to the plain name, or null when none
 * is pinned. Only the checksum (`><`) and exact (`=`) pins; ranges and tags (`>=`, `@feed`) are the
 * user's own choice and stay.
 */
function unpin_world(text, names) {
	let changed = false;
	const words = map(split(trim(text ?? ''), /[ \t\n]+/), (w) => {
		const m = match(w, /^([A-Za-z0-9][A-Za-z0-9._+-]*)(><.*|=[^=<>~].*)$/);

		if (m && index(names, m[1]) >= 0) {
			changed = true;
			return m[1];
		}

		return w;
	});

	return changed ? join('\n', filter(words, (w) => w != '')) + '\n' : null;
}

/** /etc/apk/world → [names] (what was asked for, without version constraints). */
function parse_world(text) {
	const out = [];

	for (let w in split(trim(text ?? ''), /[ \t\n]+/))
		if (w != '')
			push(out, dep_name(w));

	return out;
}

/** `name-1.2.3-r1` → [name, version]; OpenWrt versions end in -r<N>. */
function split_namever(s) {
	const m = match(s, /^(.+)-([^-]+-r[0-9]+)$/) ?? match(s, /^(.+)-([0-9][^-]*)$/);

	return m ? [m[1], m[2]] : [s, ''];
}

/**
 * `apk list --upgradable [names]` → { name: newer version } (#278). One line per package,
 * `orbo-1.2.0-r1 noarch {feeds/base/orbo} (Apache-2.0) [upgradable from: orbo-1.1.1-r1]`.
 * Not `--manifest`: apk 3.0.5 prints only installed packages there, so never the newer one.
 */
function parse_upgradable(text) {
	const out = {};

	for (let l in split(text ?? '', '\n')) {
		const m = match(l, /^([^ ]+) [^ ]+ \{[^}]*\} \([^)]*\) \[upgradable from: [^\]]*\]/);

		if (!m)
			continue;

		const nv = split_namever(m[1]);

		if (nv[1] != '')
			out[nv[0]] = nv[1];
	}

	return out;
}

/**
 * `apk list -v …` → [{ name, version, description, installed }]: one line
 * `name-ver arch {origin} (license) [status]`, the description indented on the next line.
 */
function parse_list(text) {
	const out = [];

	for (let l in split(text ?? '', '\n')) {
		if (match(l, /^[ \t]+/)) {
			if (length(out) && out[-1].description == null)
				out[-1].description = trim(l);

			continue;
		}

		const m = match(l, /^([^ ]+) [^ ]+ \{[^}]*\} \([^)]*\)( \[([^\]]*)\])?/);

		if (!m)
			continue;

		const nv = split_namever(m[1]);

		push(out, { name: nv[0], version: nv[1], installed: m[3] == 'installed' });
	}

	return out;
}

const UNITS = { 'B': 1, 'KiB': 1024, 'MiB': 1048576, 'GiB': 1073741824 };

/**
 * `apk add --simulate -v …` → { delta (bytes, negative when freed), install: [names],
 * upgrade: [names], remove: [names] }; delta is null when apk printed no size line.
 */
function parse_simulate(text) {
	const out = { delta: null, install: [], upgrade: [], remove: [] };

	for (let l in split(text ?? '', '\n')) {
		let m = match(l, /After this operation, ([0-9.]+) (B|KiB|MiB|GiB) of additional disk space will be (used|freed)/);

		if (m) {
			out.delta = int(+m[1] * UNITS[m[2]]) * (m[3] == 'freed' ? -1 : 1);
			continue;
		}

		m = match(l, /^\([0-9]+\/[0-9]+\) (Installing|Upgrading|Purging|Removing|Downgrading|Replacing) ([^ ]+)/);

		if (m)
			push(m[1] == 'Installing' ? out.install : (m[1] == 'Purging' || m[1] == 'Removing') ? out.remove : out.upgrade, m[2]);
	}

	return out;
}

/** `apk query --format json` output → its list of packages, or [] (nothing found, or not JSON). */
function parse_query(text) {
	try {
		const l = json(text);

		return type(l) == 'array' ? filter(l, (p) => type(p?.name) == 'string') : [];
	}
	catch (e) {
		return [];
	}
}

/**
 * Bytes each missing feature adds, and the ones that are not in the feeds, from two apk queries for all of
 * them (#403: a simulated install for each took 55 s on a 32-bit MIPS CPU, over rpcd's 30 s limit).
 *   wanted   [{ id, packages, replaces? }], packages the ones to install
 *   direct   parse_query of those packages; tree: the same with everything they depend on ([]: unknown)
 */
function feature_costs(wanted, db, direct, tree) {
	const sizes = {}, unavailable = {}, by = {};

	for (let p in [...direct, ...tree]) {
		by[p.name] = p;

		for (let v in p.provides ?? [])
			by[dep_name(v)] ??= p;
	}

	const found = {};

	for (let p in direct)
		found[p.name] = true;

	for (let w in wanted) {
		if (length(filter(w.packages, (n) => !found[n]))) {
			unavailable[w.id] = true;
			continue;
		}

		const seen = {}, todo = [...w.packages];
		let sum = 0;

		while (length(todo)) {
			const p = by[shift(todo)];

			if (!p || seen[p.name] || db[p.name])
				continue;

			seen[p.name] = true;
			sum += p['installed-size'] ?? 0;
			push(todo, ...map(p.depends ?? [], dep_name));
		}

		for (let n in w.replaces ?? [])
			sum -= db[n]?.installed_size ?? 0;

		if (sum > 0)
			sizes[w.id] = sum;
	}

	return { sizes, unavailable };
}

/** True when the flash cannot take an install of `delta` bytes. */
function no_space(delta, free) {
	return delta != null && delta > 0 && free != null && delta * SPACE_MARGIN > free;
}

/* install space (#210) */
/** The UI asks before an install that would fill the flash to this percentage or more. */
const SPACE_WARN_PCT = 90;

/**
 * `apk info -s <names>` → summed installed size in bytes, or null: the fallback when the simulated
 * install printed no size line. apk prints "<pkg> installed size:" then the size, in bytes or with
 * a unit ("184 KiB").
 */
function parse_info_sizes(text) {
	let total = null, name = null;
	const seen = {};

	for (let l in split(text ?? '', '\n')) {
		const h = match(trim(l), /^([^ ]+) installed size:$/);

		if (h) {
			name = split_namever(h[1])[0];
			continue;
		}

		const m = match(trim(l), /^([0-9]+(\.[0-9]+)?)( (B|KiB|MiB|GiB))?$/);

		// #280: Orbo's feed has one index for every architecture, so `apk info -s orbo-tailscale`
		// lists the four builds: count each package once.
		if (m && !(name != null && seen[name])) {
			total = (total ?? 0) + int(+m[1] * UNITS[m[4] ?? 'B']);

			if (name != null)
				seen[name] = true;
		}
	}

	return total;
}

/**
 * The space an install would take (#210): `needed` bytes (apk's own figure from the feed index's
 * installed sizes, null when unknown), the packages it adds (`install`, dependencies included) and
 * the flash (`parse_df`, or null) → { install, needed?, total?, used?, free?, percent_now?,
 * percent_after?, fits }. `fits` uses the same margin as the refusal (`no_space`); unknown
 * figures fit (the install itself still checks).
 */
function estimate(needed, install, fl) {
	const out = { install: [...(install ?? [])], fits: !no_space(needed, fl?.free) };

	if (needed != null)
		out.needed = needed;

	if (fl?.total > 0) {
		out.total = fl.total;
		out.used = fl.used;
		out.free = fl.free;
		out.percent_now = int(fl.used * 100 / fl.total);

		if (needed != null) {
			// Rounded down, like percent_now: 90 means the flash really reaches 90 %.
			out.percent_after = int((fl.used + (needed > 0 ? needed : 0)) * 100 / fl.total);
		}
	}

	return out;
}
/* /install space (#210) */

/** `df -k <dir>` → { total, used, free } in bytes, or null. */
function parse_df(text) {
	const lines = filter(split(text ?? '', '\n'), (l) => l != '');
	// busybox may wrap a long device name onto its own line: take the last numbers.
	const m = match(join(' ', slice(lines, 1)), /([0-9]+)[ \t]+([0-9]+)[ \t]+([0-9]+)[ \t]+[0-9]+%/);

	return m ? { total: +m[1] * 1024, used: +m[2] * 1024, free: +m[3] * 1024 } : null;
}

/** Feed lines (repositories files) → [{ name, url, orbo }]. */
function parse_feeds(texts) {
	const out = [];

	for (let text in texts)
		for (let l in split(text ?? '', '\n')) {
			l = trim(l);

			if (l == '' || substr(l, 0, 1) == '#' || !match(l, /^(https?|file):\/\//) && substr(l, 0, 1) != '/')
				continue;

			const url = split(l, /[ \t]/)[0];
			const orbo = index(url, '/Orbo/feed/') >= 0 || index(url, '/orbo/feed/') >= 0;
			let name;

			if (orbo)
				name = 'orbo';
			else if (index(url, '/targets/') >= 0)
				name = 'core';
			else
				name = match(url, /\/([^\/]+)\/packages\.adb$/)?.[1] ?? url;

			push(out, { name, url, orbo });
		}

	return out;
}

/**
 * Why a package cannot be removed: 'in-use' (Orbo itself), 'required' (essential, or another
 * installed package depends on it), 'dependency' (not asked for, apk removes it with what needs
 * it), or null when `apk del` would remove it.
 */
function removal_block(name, db, world) {
	if (name == 'orbo')
		return 'in-use';

	if (index(ESSENTIAL, name) >= 0 || match(name, /^kmod-/) || match(name, /^kernel/))
		return 'required';

	const pkg = db[name];
	const names = [name, ...(pkg?.provides ?? [])];

	for (let other, p in db)
		if (other != name)
			for (let d in p.depends)
				if (index(names, d) >= 0)
					return 'required';

	if (index(world, name) < 0)
		return 'dependency';

	return null;
}

/** One package for the UI. */
function view_package(name, db, world, rom_world, upgradable) {
	const p = db[name];
	const out = { name, version: p.version ?? '', installed: true };

	if (p.description)
		out.description = p.description;

	if (p.installed_size)
		out.installed_size = p.installed_size;

	if (upgradable[name] && upgradable[name] != p.version)
		out.new_version = upgradable[name];

	out.user = index(world, name) >= 0 && rom_world != null && index(rom_world, name) < 0;

	const why = removal_block(name, db, world);

	if (why)
		out.blocked = why;

	return out;
}

/** Packages that do the job of another one, which cannot be installed next to them. */
const SAME = { ethtool: 'ethtool-full' };
const present = (db, p) => db?.[p] != null || db?.[SAME[p] ?? ''] != null;
const all_in = (db, list) => !!length(list) && length(filter(list, (p) => !present(db, p))) == 0;

/**
 * Orbo's own builds (orbo-ttyd, orbo-tailscale) exist for aarch64 only (#403): elsewhere the feature is OpenWrt's
 * package, which every architecture has. apk's database names the router's (`noarch` packages aside).
 */
function own_builds(db) {
	for (let name in ['libc', 'busybox', 'kernel', 'uhttpd'])
		if (db?.[name]?.arch != null && db[name].arch != 'noarch')
			return !!match(db[name].arch, /^aarch64/);

	return true;
}

/** The feature's package is one of Orbo's own builds, and there is none for this router's architecture. */
const no_build = (f, db) => length(filter(f.packages, (p) => match(p, /^orbo-/))) > 0 && !own_builds(db);

/**
 * tailscale (#209): the packages of a feature: { packages, variant? }. A feature with a `stock`
 * alternative reports variant 'small' (Orbo's build, what install adds) or 'stock' (installed).
 */
function feature_packages(f, db) {
	// mesh (#250): one of several packages, replacing what conflicts with it (`args`: what apk adds).
	if (f.any) {
		const have = filter(f.any, (p) => db?.[p] != null);

		if (length(have))
			return { packages: [have[0]] };

		const out = filter(sort(keys(db ?? {})), (n) => match(n, f.replaces) && !(n in f.packages));

		return { packages: [...f.packages], args: [...f.packages, ...map(out, (n) => `!${n}`)], replaces: out };
	}

	if (!f.stock)
		return { packages: [...f.packages] };

	if (!all_in(db, f.packages) && (all_in(db, f.stock) || no_build(f, db)))
		return { packages: [...f.stock], variant: 'stock' };

	return { packages: [...f.packages], variant: 'small' };
}

/**
 * #310: what `install` adds: Orbo's build for a `prefer_own` feature whose stock package is the one
 * installed (the Terminal: orbo-ttyd next to OpenWrt's ttyd, which the plugin then stops using),
 * else what feature_packages says.
 */
function install_packages(f, db) {
	const pk = feature_packages(f, db);

	return f.prefer_own && pk.variant == 'stock' && own_builds(db) ? { packages: [...f.packages], variant: 'small' } : pk;
}

/** The major version of an apk version string ("5.1.0-r1" → 5), or null. */
function major(v) {
	const m = match(v ?? '', /^([0-9]+)/);

	return m ? int(m[1]) : null;
}

/**
 * #310: OpenWrt's package of feature `f` is known not to run on this router. The Terminal: OpenWrt's
 * ttyd 1.7.7 stops right after it starts listening against libwebsockets 5 (snapshot, #271).
 */
function stock_broken(f, db) {
	if (f.id != 'terminal')
		return false;

	for (let name, p in db ?? {})
		if (match(name, /^libwebsockets(-|$)/) && (major(p?.version) ?? 0) >= 5)
			return true;

	return false;
}

/**
 * The feature list: installed or not, with packages and sizes when known. `unavailable`: ids whose
 * packages apk could not find in the configured feeds: `available: false`.
 */
function features(db, sizes, unavailable) {
	return map(FEATURES, (f) => {
		const pk = feature_packages(f, db);
		const out = { id: f.id, installed: all_in(db, pk.packages), packages: pk.packages };

		if (pk.variant)
			out.variant = pk.variant;

		// #310: the stock package is installed and `install` would add Orbo's build: say what and how big.
		if (f.prefer_own && pk.variant == 'stock' && own_builds(db)) {
			const own = { packages: [...f.packages] };

			if (sizes?.[f.id] != null)
				own.installed_size = sizes[f.id];

			if (unavailable?.[f.id])
				own.available = false;

			out.own = own;

			if (stock_broken(f, db))
				out.stock_broken = true;
		}

		if (out.installed) {
			let total = 0;

			for (let p in pk.packages)
				total += (db[p] ?? db[SAME[p]]).installed_size ?? 0;

			if (total)
				out.installed_size = total;
		}
		else {
			if (sizes?.[f.id] != null)
				out.installed_size = sizes[f.id];

			if (unavailable?.[f.id])
				out.available = false;
		}

		return out;
	});
}

function feature(id) {
	for (let f in FEATURES)
		if (f.id == id)
			return f;

	return null;
}

/** Last `n` non-empty lines of a log. */
function tail(text, n) {
	const lines = filter(split(text ?? '', '\n'), (l) => trim(l) != '');

	return slice(lines, length(lines) > n ? length(lines) - n : 0);
}

/**
 * #221: apk's refusal as one message: its last lines (up to 6, from the first ERROR line when there
 * is one), e.g. "ERROR: unable to select packages:\n  netifyd (no such package):\n    required by:
 * world[netifyd]". The last line alone ("required by: …") says nothing.
 */
function apk_error(text) {
	const lines = map(tail(text, 6), (l) => rtrim(l));
	let first = 0;

	for (let i, l in lines)
		if (match(l, /^ERROR/)) {
			first = i;
			break;
		}

	const out = slice(lines, first);

	return length(out) ? join('\n', out) : 'apk refused the change';
}

/** `--progress-fd` output ("done/total" lines) → 0..1, or null. */
function progress(text) {
	const lines = filter(split(text ?? '', '\n'), (l) => match(l, /^[0-9]+\/[0-9]+/));
	const m = length(lines) ? match(lines[-1], /^([0-9]+)\/([0-9]+)/) : null;

	if (!m || +m[2] == 0)
		return null;

	const p = +m[1] * 1.0 / +m[2];

	return p > 1 ? 1 : p;
}

/**
 * A job's view from its files: meta { id, action, packages, started }, the exit code (null while
 * running), whether the process is alive, the log and progress text.
 */
function job_view(meta, rc, alive, log, prog) {
	const out = { id: meta.id, action: meta.action, packages: meta.packages, started: meta.started };
	const lines = tail(log, LOG_LINES);

	if (rc == null && alive) {
		out.state = 'running';

		const p = progress(prog);

		if (p != null)
			out.progress = p;
	}
	else if (rc == 0) {
		out.state = 'done';
		out.progress = 1;
	}
	else {
		out.state = 'failed';

		const err = filter(lines, (l) => match(l, /^(ERROR|WARNING)|error|unable|failed/i));

		out.error = rc == null ? 'interrupted' : (length(err) ? err[-1] : `apk exited with ${rc}`);
	}

	out.log = lines;

	return out;
}

/* self-update (#225): Orbo's own version against its feed (Settings › About). */

const ORBO_KEY = '/etc/apk/keys/orbo.pem';

/** The DER bytes of a PEM public key, or null. */
function pem_der(text) {
	const m = match(text ?? '', /-----BEGIN PUBLIC KEY-----([A-Za-z0-9+\/=\r\n\t ]+)-----END PUBLIC KEY-----/);

	if (!m)
		return null;

	const der = b64dec(replace(m[1], /[^A-Za-z0-9+\/=]/g, ''));

	return der == null || der == '' ? null : der;
}

/** First field of `sha256sum` output when it is 64 hex digits, else null. */
function parse_sha256(text) {
	const m = match(text ?? '', /^([0-9a-f]{64})[ \t]/);

	return m ? m[1] : null;
}

/**
 * The `self` view: installed Orbo version (apk database), the newer one apk would upgrade to
 * (`apk list --upgradable orbo`), whether the Orbo feed and key are there.
 */
function self_view(db, upgradable, feeds, key, fingerprint, lists_at, job) {
	const inst = db.orbo?.version ?? '';
	const out = { installed: inst, feed: length(filter(feeds, (f) => f.orbo)) > 0, key: !!key };
	const up = upgradable?.orbo;

	if (up && up != inst)
		out.available = up;

	if (fingerprint)
		out.fingerprint = fingerprint;

	if (lists_at != null)
		out.lists_at = lists_at;

	if (job)
		out.job = job;

	return out;
}

/* router packages (#403): mwan3, sqm-scripts, wireguard-tools and https-dns-proxy are optional since 1.8. */

const DOH_SERVER = /^127\.0\.0\.1#505[34]$/;

/** The device routes: not a satellite, an access point or a switch (`orbo.mesh.role`), nor in bridge mode. */
function is_router(cfg) {
	const role = U.opt(cfg?.orbo?.mesh, 'role') ?? 'off';
	const relay = cfg?.network?.relay;

	return role in ['off', 'main'] &&
		!(relay?.['.type'] == 'interface' && U.opt(relay, 'proto') == 'relay' && U.opt(relay, 'disabled') != '1');
}

/**
 * A test for the `server` entries of dnsmasq that are the DNS-over-HTTPS proxy: Orbo's ports, and those of the
 * instances configured (an owner who set it up before Orbo may use others; without a port they count from 5053).
 */
function doh_server_test(cfg) {
	const ports = {};
	let next = 5053;

	for (let s in U.sections(cfg, 'https-dns-proxy', 'https-dns-proxy'))
		ports[`127.0.0.1#${U.opt(s, 'listen_port') ?? next++}`] = true;

	return (x) => match(x, DOH_SERVER) != null || !!ports[x];
}

/** dnsmasq forwards to the DNS-over-HTTPS proxy: without it, nothing resolves. */
function uses_doh(cfg) {
	const is_proxy = doh_server_test(cfg);

	for (let s in U.sections(cfg, 'dhcp', 'dnsmasq'))
		if (length(filter(U.list(s, 'server'), is_proxy)))
			return true;

	return false;
}

/** The router features the configuration needs now, whatever is installed. */
function features_in_use(cfg) {
	const out = [];
	const policy = U.opt(cfg?.mwan3?.default_rule_v4, 'use_policy');
	const lines = {};

	// Dual WAN: the default policy shares two uplinks that are on. The stock config (one uplink) is not a use.
	for (let m in U.list(cfg?.mwan3?.[policy ?? ''], 'use_member')) {
		const id = U.opt(cfg.mwan3[m], 'interface');

		if (id != null && U.opt(cfg.mwan3[id], 'enabled') == '1' && cfg?.network?.[id] != null && !U.is_off(cfg.network[id]))
			lines[id] = true;
	}

	if (length(lines) >= 2)
		push(out, 'mwan3');

	if (length(filter(U.sections(cfg, 'sqm', 'queue'), (s) => U.opt(s, 'enabled') == '1')))
		push(out, 'sqm');

	if (length(filter(U.sections(cfg, 'network', 'interface'), (s) => U.opt(s, 'proto') == 'wireguard')))
		push(out, 'wireguard');

	if (uses_doh(cfg) || U.opt(cfg?.orbo?.dns, 'doh_pending') != null)
		push(out, 'doh');

	if (TV.in_use(cfg))
		push(out, 'igmpproxy');

	// Free (#425): what makes the IPv4 tunnel. After an upgrade it can come over IPv6.
	for (let id in ['wan', 'wan2']) {
		const o = FR.settings(cfg, id);

		if (o && !(FR.feature(o.address) in out))
			push(out, FR.feature(o.address));
	}

	return out;
}

/** Of `ids`, the features with a package missing from the installed database. */
function missing_features(ids, db) {
	return filter(ids, (id) => {
		const f = FEATURES[index(map(FEATURES, (x) => x.id), id)];

		return f != null && length(filter(f.packages, (p) => !present(db, p))) > 0;
	});
}

/** The packages of features `ids`, each once. */
function packages_of(ids) {
	const out = [];

	for (let f in FEATURES)
		if (f.id in ids)
			for (let p in f.packages)
				if (!(p in out))
					push(out, p);

	return out;
}

/**
 * Upgrade from 1.7 or older: router features apk is about to remove. They came as dependencies of orbo
 * (`db` still holds the old one), nobody else asks for them (`world`), and the new orbo no longer does.
 * A router keeps them all; another role keeps those its configuration uses.
 */
function orphans_of_upgrade(cfg, db, world) {
	const deps = db?.orbo?.depends ?? [];
	const used = is_router(cfg) ? ROUTER_FEATURES : features_in_use(cfg);

	return filter(ROUTER_FEATURES, (id) => {
		const pkgs = packages_of([id]);

		return id in used && !length(filter(pkgs, (p) => db?.[p] == null || !(p in deps) || p in world));
	});
}

/** Everything `names` need, themselves included: the installed packages reached through dependencies. */
function closure(db, names) {
	const by = {}, seen = {}, todo = [...names];

	for (let name, p in db) {
		by[name] = name;

		for (let v in p.provides)
			by[v] ??= name;
	}

	while (length(todo)) {
		const n = by[shift(todo)];

		if (n == null || seen[n])
			continue;

		seen[n] = true;
		push(todo, ...db[n].depends);
	}

	return seen;
}

/** Installed packages only `names` keep (their own dependencies included): what apk removes with them. */
function only_for(db, world, names) {
	const kept = closure(db, filter(world, (w) => w != 'orbo' && !(w in names)));

	return filter(sort(keys(closure(db, names))), (n) => !kept[n] && n != 'orbo');
}

/** The want file's content, cleaned: { features, reason, at }, or null when nothing is wanted. */
function want_of(raw) {
	const ids = filter(WANTABLE, (id) => type(raw?.features) == 'array' && id in raw.features);

	return length(ids) ? { features: ids, reason: raw.reason == 'upgrade' ? 'upgrade' : 'setup', at: +(raw.at ?? 0) } : null;
}

/** Seconds before try number `tries` + 1: 1 min, doubled up to an hour. */
function retry_after(tries) {
	let s = 60;

	for (let i = 1; i < tries && s < 3600; i++)
		s *= 2;

	return s > 3600 ? 3600 : s;
}

/**
 * `wanted` for the UI: { features, reason?, state, error?, retry_at?, job? }. state: `none`, `installing`,
 * `offline` (starts by itself once online), `failed` (error `no-space`, `not-found`, `install` or `dns`; tried
 * again at retry_at) or `waiting` (starts within a minute). `last`: the last try, { why, message, next }.
 */
function want_view(want, last, job) {
	if (want == null)
		return { features: [], state: 'none' };

	const out = { features: want.features, reason: want.reason };

	if (job?.state == 'running') {
		out.state = 'installing';
		out.job = job;
		return out;
	}

	out.state = last?.why == null ? 'waiting' : last.why == 'offline' ? 'offline' : 'failed';

	if (out.state == 'failed') {
		out.error = last.why;

		if (last.message)
			out.message = last.message;
	}

	if (last?.next)
		out.retry_at = last.next;

	return out;
}
/* /router packages (#403) */

export {
	ROUTER_FEATURES, WANTABLE, WANT_FILE, ADOPT, is_router, doh_server_test, uses_doh, features_in_use, missing_features, packages_of,
	orphans_of_upgrade, only_for, want_of, retry_after, want_view,
	DIR, FEATURES, ESSENTIAL, SPACE_MARGIN, MAX_NAMES, LIST_MAX, LOG_LINES,
	valid_name, names_issues, dep_name, parse_installed, parse_world, unpin_world, split_namever, parse_upgradable,
	parse_list, parse_simulate, parse_query, feature_costs, no_space, parse_df, parse_feeds, removal_block, view_package,
	features, feature, feature_packages, install_packages, stock_broken, tail, progress, job_view, NO_SCRIPTS, apk_flags,
	SPACE_WARN_PCT, parse_info_sizes, estimate,
	apk_error,
	ORBO_KEY, pem_der, parse_sha256, self_view
};
