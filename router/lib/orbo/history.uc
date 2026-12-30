// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Change history (#399): the changes kept through safe apply, for the rpcd plugins
// router/ucode/orbo-apply.uc (records) and router/ucode/orbo-history.uc (list, undo).
// Installed as /usr/share/ucode/orbo/history.uc, imported as 'orbo.history'.
//
// The history is /etc/orbo/history.log (0600, on flash, kept by sysupgrade): one JSON object per line,
// appended once per kept change set and rewritten only when it passes FILE_MAX. A line holds
//   e  entries: [{ id, t, … }]    one change set kept in Orbo, and/or one outside change noticed before it
//   s  { config: checksum }       what the config files looked like then (the "seen" checksums)
// Values are stored only when the option is known to be harmless (SAFE): everything else is stored as
// "changed, value hidden", so a password can neither be read here nor put back from here.
//
// Pure logic, except create(fs) which gets the fs module from its caller.

'use strict';

import * as L from 'orbo.safeapply';

const FILE = '/etc/orbo/history.log';
/** The file is compacted when a line would push it past this, down to FILE_KEEP bytes. */
const FILE_MAX = 32768;
const FILE_KEEP = 20480;
const MAX_ENTRIES = 60;
/** One entry: past this its values go, then its last changes. */
const ENTRY_MAX = 6144;
const MAX_CHANGES = 60;
const VALUE_MAX = 512;
const PAGE = 20;
const HIDDEN = '(hidden)';

/**
 * Configs whose file is watched for changes made outside Orbo. Not `orbo` and `orbo_parental`: Orbo
 * itself writes them without safe apply (backup settings, pauses, …), which must not read as outside.
 */
const WATCHED = filter(L.CONFIGS, (c) => c != 'orbo' && c != 'orbo_parental');

/* ── what may be stored ──────────────────────────────────────────────── */

/** Options whose values are known not to be secret. Any other name: see storable(). */
const SAFE = {};

for (let names in [
	// wireless
	'ssid bssid channel channels htmode hwmode band country txpower cell_density disabled device network mode ' +
	'encryption hidden isolate ifname macfilter maclist macaddr ieee80211r ieee80211k ieee80211v ieee80211w ' +
	'ft_over_ds ft_psk_generate_local mobility_domain nasid bss_transition rrm_neighbor_report ' +
	'rrm_beacon_report time_advertisement wmm mesh_id mesh_fwding mesh_rssi_threshold wds legacy_rates ' +
	'noscan path phy radio beacon_int dtim_period max_inactivity disassoc_low_ack rts frag distance ' +
	'log_level maxassoc multicast_to_unicast wnm_sleep_mode proxy_arp wpa_disable_eapol_key_retries',
	// network
	'proto ipaddr netmask gateway broadcast dns dns_search dns_metric peerdns defaultroute metric mtu mtu6 ' +
	'type ports bridge_empty stp igmp_snooping ipv6 ip6assign ip6hint ip6addr ip6gw ip6prefix ip6class ' +
	'ip6ifaceid ula_prefix packet_steering steering_flows vlan vlan_filtering local reqaddress reqprefix ' +
	'hostname ac service apn pdptype auto force_link delegate norelease target table src dest lookup ' +
	'priority in out vid tagged untagged pvid public_key endpoint_host endpoint_port allowed_ips ' +
	'route_allowed_ips persistent_keepalive listen_port addresses description fwmark nohostroute keepalive ' +
	'ttl tunlink peeraddr peer6addr forward_bcast forward_dhcp family onlink source enabled name autoneg ' +
	'speed duplex',
	// dhcp
	'interface start limit leasetime dhcpv4 dhcpv6 ra ra_slaac ra_flags ra_management ra_default ' +
	'ra_lifetime ndp master ignore force dhcp_option dhcp_option_force networkid tag mac ip duid hostid ' +
	'server rebind_domain rebind_protection rebind_localhost domain domainneeded localise_queries ' +
	'expandhosts nonegcache cachesize authoritative readethers leasefile resolvfile noresolv localservice ' +
	'ednspacket_max boguspriv filterwin2k filter_a filter_aaaa logqueries logfacility serversfile addnhosts ' +
	'confdir port sequential_ip allservers strictorder nonwildcard notinterface listen_address address ' +
	'cname leasetrigger maindhcp loglevel instance',
	// firewall
	'input output forward masq masq6 masq_src masq_dest masq_allow_invalid mtu_fix syn_flood ' +
	'synflood_protect drop_invalid tcp_syncookies flow_offloading flow_offloading_hw custom_chains ' +
	'disable_ipv6 src_ip src_mac src_port src_dip src_dport dest_ip dest_port icmp_type limit_burst ' +
	'weekdays monthdays start_time stop_time start_date stop_date utc_time reflection reflection_src ' +
	'reflection_zone subnet counter log log_limit set_mark mark fw4_compatible reload match entry ' +
	'loadfile maxelem timeout helper auto_helper auto_includes ipset position chain',
	// system
	'timezone zonename log_size log_ip log_port log_proto log_file conloglevel cronloglevel ttylogin ' +
	'compat_version enable_server use_dhcp sysfs trigger default dev interval delayon delayoff port_mask ' +
	'speed_mask',
	// mwan3
	'track_ip track_method reliability count size max_ttl check_quality failure_interval recovery_interval ' +
	'down up initial_state weight use_member last_resort use_policy sticky mmx_mask logging flush_conntrack ' +
	'rtmon_interval',
	// sqm
	'qdisc script qdisc_advanced qdisc_really_really_advanced ingress_ecn egress_ecn itarget etarget ' +
	'ilimit elimit linklayer overhead linklayer_advanced linklayer_adaptation_mechanism tcMTU tcTSIZE tcMPU ' +
	'squash_dscp squash_ingress download upload debug_logging verbosity iqdisc_opts eqdisc_opts',
	// https-dns-proxy (resolver_url: see storable)
	'bootstrap_dns resolver_url listen_addr group force_dns force_dns_port force_dns_src_interface ' +
	'dnsmasq_config_update canary_domains_icloud canary_domains_mozilla procd_trigger_wan6 heartbeat_domain ' +
	'heartbeat_sleep_timeout heartbeat_wait_timeout',
	// upnpd
	'enable_upnp enable_natpmp secure_mode internal_iface external_iface upnp_lease_file igdv1 log_output ' +
	'use_stun stun_host stun_port system_uptime notify_interval int_ports ext_ports int_addr action comment',
	// ksmbd, minidlna
	'workgroup allow_legacy_protocols browseable read_only guest_ok create_mask dir_mask force_root ' +
	'inherit_owner hide_dot_files media_dir db_dir log_dir inotify friendly_name root_container enable_tivo ' +
	'strict_dlna serial model_number',
	// ddns (domain, interface: above; username and password are not here, on purpose)
	'service_name lookup_host use_https use_ipv6 use_syslog use_logfile ip_source ip_network ip_interface ' +
	'check_interval check_unit force_interval force_unit retry_count retry_interval retry_unit ' +
	'ddns_dateformat ddns_loglines upd_privateip',
	// orbo, orbo_parental
	'filtering schedule update_at max_domains max_list_bytes url paused pause_until theme configured ' +
	'force_https port_order reflect iface day stop filter list allow block update_check',
])
	for (let n in split(names, ' '))
		if (length(n))
			SAFE[n] = true;

/** Never shown, even as on/off: something in the name says credential. */
const SECRET = /key|pass|pwd|psk|secret|token|pin|hash|auth|cred|priv|cert|user|login|sae|eap|radius|r[01]kh/;
const SWITCH = /^(0|1|on|off|yes|no|true|false|enabled|disabled|auto)$/;
/** Paths of a DNS-over-HTTPS address that name no account (NextDNS and others put an id there). */
const DOH_PATH = /^(\/|\/(dns-query|resolve|family-filter|adult-filter|security-filter|family|unfiltered)\/?)?$/;

function one_storable(option, v) {
	const m = match(`${v}`, /^[A-Za-z0-9+.-]+:\/\/([^\/?#]*)([^?#]*)(.*)$/);

	if (m == null)
		return true;

	// user:password@host, or a query string that may carry a key.
	return index(m[1], '@') < 0 && !length(m[3]) && (option != 'resolver_url' || match(m[2], DOH_PATH) != null);
}

/**
 * May this value be stored and shown? Only for options known to be harmless; an unknown option's
 * value is hidden unless it is a plain switch and the name does not smell of a credential.
 */
function storable(option, v) {
	if (v == null)
		return true;

	const list = type(v) == 'array' ? v : [v];

	if (!SAFE[option]) {
		if (match(lc(option), SECRET) != null)
			return false;

		for (let x in list)
			if (match(`${x}`, SWITCH) == null)
				return false;

		return true;
	}

	for (let x in list)
		if (!one_storable(option, x))
			return false;

	return true;
}

function too_long(v) {
	return length(type(v) == 'array' ? join(' ', v) : `${v ?? ''}`) > VALUE_MAX;
}

/* ── recording ───────────────────────────────────────────────────────── */

/** Options that identify an anonymous section of its type: its libuci name changes with its content. */
const KEYS = [['name'], ['mac'], ['device', 'vlan']];

function key_of(values, names) {
	const key = {};

	for (let o in names) {
		if (values[o] == null || !storable(o, values[o]) || too_long(values[o]))
			return null;

		key[o] = values[o];
	}

	return key;
}

function key_matches(key, values) {
	for (let o, v in key)
		if (!L.same_value(values?.[o], v))
			return false;

	return true;
}

/** What identifies anonymous section `n` of the simulated config `c`: { an, key?, one? }. */
function identity(c, n) {
	const s = c.secs[n];

	if (!s.anon)
		return {};

	const peers = filter(c.order, (x) => c.secs[x].anon && c.secs[x].type == s.type);
	const out = { an: 1 };

	if (length(peers) == 1)
		out.one = 1;

	for (let names in KEYS) {
		const key = key_of(s.values, names);

		if (key && length(filter(peers, (x) => key_matches(key, c.secs[x].values))) == 1) {
			out.key = key;
			break;
		}
	}

	return out;
}

/** Adds an option's value to change `ch` under `slot` (b, a), or that it is hidden (hb, ha) or too long (x). */
function put_value(ch, slot, option, v) {
	if (v == null)
		return;

	if (!storable(option, v))
		ch[`h${slot}`] = 1;
	else if (too_long(v))
		ch.x = 1;
	else
		ch[slot] = v;
}

/** A whole section's options: v (values) and h (names of the hidden ones). */
function put_section(ch, values) {
	const v = {}, h = [];

	for (let o, x in values) {
		if (!storable(o, x))
			push(h, o);
		else if (too_long(x))
			ch.x = 1;
		else
			v[o] = x;
	}

	ch.v = v;

	if (length(h))
		ch.h = h;
}

/**
 * The net changes of a change set. `before` { config: committed `uci get_all` }, `delta` rpcd `uci
 * changes`, `after` like `before` once applied (only for the names libuci gave anonymous sections;
 * null: the names of the delta), `labels` the session's labels ("config.section" or "config").
 * A change: { c config, s section, t type, k: set|add|del|order, o option, b / a before and after
 * (absent: not set), hb / ha hidden, x too long to keep, v / h a whole section, an / key / one see
 * identity(), p the name before, r rank among its type when it was not the last one, l label }.
 */
function changes_of(before, delta, after, labels) {
	const out = [];

	for (let config in sort(keys(delta ?? {}))) {
		const from = L.sim_of(before?.[config]), to = L.sim_of(before?.[config]);

		for (let e in delta[config])
			if (type(e) == 'array' && length(e) >= 2)
				L.sim_entry(to, e);

		// Same file, same order: the names after commit, by position.
		const now = after?.[config] ? L.sim_of(after[config]).order : [];
		const names = {};

		for (let i = 0; i < length(to.order); i++)
			names[to.order[i]] = length(now) == length(to.order) ? now[i] : to.order[i];

		const kept = (n) => from.secs[n] != null && to.secs[n] != null && from.secs[n].type == to.secs[n].type &&
			from.secs[n].anon == to.secs[n].anon;
		const emit = (n, ch) => {
			const l = labels?.[`${config}.${n}`] ?? labels?.[config];

			if (l != null)
				ch.l = l;

			push(out, ch);
		};

		for (let n in from.order) {
			if (kept(n))
				continue;

			const s = from.secs[n], peers = filter(from.order, (x) => from.secs[x].type == s.type);
			const ch = { c: config, s: n, t: s.type, k: 'del', ...identity(from, n) };

			if (index(peers, n) < length(peers) - 1)
				ch.r = index(peers, n);

			put_section(ch, s.values);
			emit(n, ch);
		}

		for (let n in to.order) {
			const s = to.secs[n], id = () => {
				const i = { c: config, s: names[n], t: s.type, ...identity(to, n) };

				if (s.anon && names[n] != n)
					i.p = n;

				return i;
			};

			if (!kept(n)) {
				const ch = { ...id(), k: 'add' };

				put_section(ch, s.values);
				emit(n, ch);
				continue;
			}

			const a = from.secs[n].values, b = s.values, opts = [...keys(a)];

			for (let o in keys(b))
				if (a[o] == null)
					push(opts, o);

			let who = null;

			for (let o in opts) {
				if (L.same_value(a[o], b[o]))
					continue;

				const ch = { ...(who ??= id()), k: 'set', o };

				put_value(ch, 'b', o, a[o]);
				put_value(ch, 'a', o, b[o]);
				emit(n, ch);
			}
		}

		const was = filter(from.order, kept), is = filter(to.order, kept);

		if (join(' ', was) != join(' ', is))
			emit(null, { c: config, k: 'order' });
	}

	return out;
}

/** An entry within ENTRY_MAX: values too long to keep go first, then the last changes (`cut`, `n` counts all). */
function bounded(e) {
	e.n = length(e.ch);

	if (e.n <= MAX_CHANGES && length(sprintf('%J', e)) <= ENTRY_MAX)
		return e;

	e.cut = 1;
	e.ch = map(slice(e.ch, 0, MAX_CHANGES), (c) => {
		const s = { c: c.c, s: c.s, t: c.t, k: c.k, x: 1 };

		for (let k in ['o', 'an', 'key', 'one', 'p', 'l'])
			if (c[k] != null)
				s[k] = c[k];

		return s;
	});

	while (length(e.ch) > 1 && length(sprintf('%J', e)) > ENTRY_MAX)
		e.ch = slice(e.ch, 0, length(e.ch) / 2);

	return e;
}

/* ── changes made outside Orbo ───────────────────────────────────────── */

/** Shell command printing the checksums of the watched files. */
function sums_cmd(dir) {
	return `cd ${dir} && md5sum ${join(' ', WATCHED)} 2>/dev/null`;
}

function parse_sums(text) {
	const out = {};

	for (let line in split(text ?? '', '\n')) {
		const m = match(line, /^([0-9a-f]{32}) [ *]([A-Za-z0-9_-]+)$/);

		if (m)
			out[m[2]] = substr(m[1], 0, 16);
	}

	return out;
}

/**
 * Configs whose file is not as Orbo last saw it. A file without a checksum on either side (first
 * run, package just installed or removed) says nothing.
 */
function outside_configs(seen, sums) {
	return filter(WATCHED, (c) => seen?.[c] != null && sums?.[c] != null && seen[c] != sums[c]);
}

/**
 * The entry for an outside change of `configs`, or null. `mtimes` { config: Unix seconds }: the newest
 * one is the time shown when it makes sense (after the last entry, not in the future).
 */
function outside_entry(configs, mtimes, since, now) {
	if (!length(configs))
		return null;

	let t = 0;

	for (let c in configs)
		t = max(t, mtimes?.[c] ?? 0);

	return { t: t > (since ?? 0) && t <= now ? t : now, out: configs };
}

/* ── the file ────────────────────────────────────────────────────────── */

/** { entries: oldest first, seen, bytes } of the file's text; torn or foreign lines are skipped. */
function decode(text) {
	const entries = [], seen = {};

	for (let line in split(text ?? '', '\n')) {
		if (!length(line))
			continue;

		let j = null;

		try {
			j = json(line);
		}
		catch (e) {
			continue;
		}

		if (type(j) != 'object')
			continue;

		for (let e in (type(j.e) == 'array' ? j.e : []))
			if (type(e) == 'object' && type(e.id) == 'int' && type(e.t) == 'int' &&
			    (type(e.ch) == 'array' || type(e.out) == 'array'))
				push(entries, e);

		for (let c, s in (type(j.s) == 'object' ? j.s : {})) {
			if (s == null)
				delete seen[c];
			else
				seen[c] = s;
		}
	}

	return { entries, seen };
}

function encode(entries, sums) {
	const o = {};

	if (length(entries))
		o.e = entries;

	if (length(sums))
		o.s = sums;

	return sprintf('%J\n', o);
}

/** Only what changed between two checksum maps. */
function sums_delta(seen, sums) {
	const d = {};

	for (let c, s in sums)
		if (seen?.[c] != s)
			d[c] = s;

	return d;
}

/** The history file on `fs` (the fs module, or a fake). */
function create(fs, path) {
	path ??= FILE;

	const read = () => decode(fs.readfile(path));

	/**
	 * Adds entries (ids are given here) and checksums in one write. Nothing to add: no write.
	 * `h` is what read() returned. False when the file cannot be written.
	 */
	function append(h, entries, sums) {
		const s = sums_delta(h.seen, sums ?? {});

		if (!length(entries) && !length(s))
			return true;

		let id = h.entries[-1]?.id ?? 0;
		const add = map(entries, (e) => ({ id: ++id, ...e }));
		// A newline first: a line torn by a power cut never swallows this one.
		const line = `\n${encode(add, s)}`;
		const size = fs.stat(path)?.size ?? 0;

		fs.mkdir(replace(path, /\/[^\/]*$/, ''), 0700);

		if (size + length(line) <= FILE_MAX && length(h.entries) + length(add) <= MAX_ENTRIES) {
			const f = fs.open(path, 'a', 0600);

			if (!f)
				return false;

			const n = f.write(line);

			f.close();
			return n == length(line);
		}

		const all = [...h.entries, ...add], keep = [], seen = { ...h.seen, ...s };
		let bytes = length(encode([], seen));

		for (let i = length(all) - 1; i >= 0; i--) {
			const l = encode([all[i]]);

			if (length(keep) && (bytes + length(l) > FILE_KEEP || length(keep) >= MAX_ENTRIES * 3 / 4))
				break;

			bytes += length(l);
			unshift(keep, l);
		}

		const tmp = `${path}.tmp`, text = encode([], seen) + join('', keep);
		const f = fs.open(tmp, 'w', 0600);

		if (!f)
			return false;

		const n = f.write(text);

		f.close();

		if (n != length(text)) {
			fs.unlink(tmp);
			return false;
		}

		return !!fs.rename(tmp, path);
	}

	/** Forgets the checksums of `configs`: what happens to them next says nothing about outside changes. */
	function forget(configs) {
		const h = read(), s = {};

		for (let c in configs)
			if (h.seen[c] != null)
				s[c] = null;

		if (!length(s))
			return true;

		const f = fs.open(path, 'a', 0600);

		if (!f)
			return false;

		f.write(`\n${encode([], s)}`);
		f.close();

		return true;
	}

	return { read, append, forget, path };
}

/* ── undo ────────────────────────────────────────────────────────────── */

/**
 * Every name the section of change `ch` goes by, as strings: its name after and before the change and, for an
 * anonymous one, its key or being alone of its type. Two changes sharing one are about the same section.
 */
function section_ids(ch) {
	if (ch.k == 'order')
		return [`${ch.c} order`];

	const p = `${ch.c} ${ch.t} `, ids = [`${p}${ch.an ? '@' : ''}${ch.s}`];

	if (ch.p)
		push(ids, `${p}@${ch.p}`);

	if (ch.key)
		push(ids, sprintf('%s%J', p, ch.key));

	if (ch.one)
		push(ids, `${p}*`);

	return ids;
}

/**
 * What an entry touched, for quick comparisons (the router may be slow and the history has hundreds of
 * changes): { section id: { option (or '*', the whole section): change } }.
 */
function touched(e) {
	const ix = {};

	for (let ch in e.ch ?? [])
		for (let id in section_ids(ch))
			(ix[id] ??= {})[ch.k == 'set' ? ch.o : '*'] = ch;

	return ix;
}

/** Did two entries (their touched()) change the same settings? */
function overlap(a, b) {
	for (let id, x in a) {
		const y = b[id];

		if (y == null)
			continue;

		if (x['*'] || y['*'])
			return true;

		for (let o in x)
			if (y[o])
				return true;
	}

	return false;
}

/** Does change `u` put back what `x` replaced, in the same section? A hidden value never counts: nobody can tell. */
function reverts(x, u) {
	if (x.x || u.x)
		return false;

	switch (x.k) {
	case 'set':
		return u.k == 'set' && !x.hb && !u.ha && L.same_value(u.a, x.b);

	case 'add':
		return u.k == 'del';

	case 'del':
		return u.k == 'add' && !length(x.h) && !length(u.h) && length(x.v) == length(u.v) && key_matches(x.v, u.v);
	}

	return false;
}

/** Does entry `u` (touched(): `ix`) undo exactly entry `e`, whoever did it and however? */
function reverts_all(e, u, ix) {
	if (!e.ch || !u.ch || e.cut || u.cut || length(e.ch) != length(u.ch))
		return false;

	for (let x in e.ch) {
		let hit = false;

		for (let id in section_ids(x)) {
			const y = ix[id]?.[x.k == 'set' ? x.o : '*'];

			if (y && reverts(x, y)) {
				hit = true;
				break;
			}
		}

		if (!hit)
			return false;
	}

	return true;
}

/**
 * Pairs of entries that cancel out: { id: id of the entry that undid it }, and `off`, every id of a
 * pair. Newest first, so an undo that was itself undone brings the first change back. `list` is newest first;
 * `ix`: touched() of each.
 */
function cancelled(list) {
	const by = {}, off = {}, ix = map(list, touched);

	for (let i = 0; i < length(list); i++) {
		const u = list[i];

		if (off[u.id] || !u.ch)
			continue;

		for (let j = i + 1; j < length(list); j++) {
			const e = list[j];

			if (off[e.id] || !e.ch)
				continue;

			if (reverts_all(e, u, ix[i])) {
				by[e.id] = u.id;
				off[e.id] = off[u.id] = true;
				break;
			}

			if (overlap(ix[j], ix[i]))
				break;
		}
	}

	return { by, off, ix };
}

/**
 * Finds sections in the current config `cfg`: { locate(ch), keyed(type, key) }. Anonymous sections are
 * indexed by key once, on first use: a firewall may have a hundred of them.
 */
function finder(cfg) {
	const index_ = {};
	const fits = (n, ch) => cfg[n]?.['.type'] == ch.t && !!cfg[n]['.anonymous'] == !!ch.an;

	/** Names of the anonymous sections of this type with this key. */
	function keyed(type_, key) {
		const opts = keys(key), at = `${type_} ${join(' ', opts)}`;

		if (index_[at] == null) {
			const ix = index_[at] = {};

			for (let n, s in cfg)
				if (s['.type'] == type_ && s['.anonymous'])
					push(ix[sprintf('%J', map(opts, (o) => s[o]))] ??= [], n);
		}

		return index_[at][sprintf('%J', map(opts, (o) => key[o]))] ?? [];
	}

	/** Name of the section a change is about, or null when it cannot be told. */
	function locate(ch) {
		if (fits(ch.s, ch))
			return ch.s;

		if (!ch.an)
			return null;

		const hits = ch.key ? keyed(ch.t, ch.key) : ch.one ? filter(keys(cfg), (n) => fits(n, ch)) : [];

		return length(hits) == 1 ? hits[0] : null;
	}

	return { locate, keyed };
}

/** Adds "option = v" (null: not set) to `ops`, one op per section and kind. */
function put(ops, config, section, option, v) {
	const kind = v == null ? 'delete' : 'set';

	for (let op in ops)
		if (op.op == kind && op.config == config && op.section == section && (v != null || op.options)) {
			if (v == null)
				push(op.options, option);
			else
				op.values[option] = v;

			return;
		}

	push(ops, v == null
		? { op: 'delete', config, section, options: [option] }
		: { op: 'set', config, section, values: { [option]: v } });
}

/**
 * How to undo entry `i` of `list` (newest first): { ops, places } or { reason, by? }.
 *   outside     not made in Orbo
 *   undone      already put back (`by`: that entry)
 *   too-large   not all of it was kept
 *   order       a new order of sections, not kept
 *   hidden      an earlier value was hidden, so it is not known
 *   changed     something later changed the same settings (`by`: the entry, when it is one of ours)
 *   gone        the section is no longer there, or cannot be told from others
 * `get(config)`: the committed config (uci get_all) or null; `c` from cancelled(list); `places` lists
 * sections to put back at their rank: [{ config, type, name?, rank }], in the order of their `add`.
 */
function undo_plan(list, i, c, get) {
	const e = list[i];

	if (!e.ch)
		return { reason: 'outside' };

	if (c.by[e.id] != null)
		return { reason: 'undone', by: c.by[e.id] };

	for (let ch in e.ch) {
		if (ch.k == 'order')
			return { reason: 'order' };

		if (ch.hb || (ch.k == 'del' && length(ch.h)))
			return { reason: 'hidden' };
	}

	if (e.cut || length(filter(e.ch, (ch) => ch.x)))
		return { reason: 'too-large' };

	const outside = {};

	for (let j = i - 1; j >= 0; j--) {
		for (let name in list[j].out ?? [])
			outside[name] = true;

		if (!c.off[list[j].id] && overlap(c.ix[i], c.ix[j]))
			return { reason: 'changed', by: list[j].id };
	}

	const dels = [], sets = [], adds = [], places = [];

	for (let ch in e.ch) {
		const cfg = get(ch.c);

		if (cfg == null)
			return { reason: 'gone' };

		const find = (c.find ??= {})[ch.c] ??= finder(cfg);

		if (ch.k == 'del') {
			const twin = ch.an ? ch.key && length(find.keyed(ch.t, ch.key)) : cfg[ch.s] != null;

			if (twin)
				return { reason: 'changed' };

			const op = { op: 'add', config: ch.c, type: ch.t };

			if (!ch.an)
				op.name = ch.s;

			if (length(ch.v))
				op.values = ch.v;

			push(adds, op);
			push(places, { config: ch.c, type: ch.t, name: op.name, rank: ch.r });
			continue;
		}

		const n = find.locate(ch);

		if (n == null)
			return { reason: 'gone' };

		const s = cfg[n];

		// A hidden value cannot be compared: only trusted while nothing outside Orbo wrote this file.
		if ((ch.ha || length(ch.h)) && outside[ch.c])
			return { reason: 'changed' };

		if (ch.k == 'add') {
			const own = filter(keys(s), (o) => substr(o, 0, 1) != '.');

			if (length(own) != length(ch.v) + length(ch.h ?? []) || !key_matches(ch.v, s) ||
			    length(filter(ch.h ?? [], (o) => s[o] == null)))
				return { reason: 'changed' };

			push(dels, { op: 'delete', config: ch.c, section: n });
			continue;
		}

		if (ch.ha ? s[ch.o] == null : !L.same_value(s[ch.o], ch.a))
			return { reason: 'changed' };

		put(sets, ch.c, n, ch.o, ch.b);
	}

	const ops = [...sets, ...dels, ...adds];

	return length(ops) > L.MAX_OPS ? { reason: 'too-large' } : { ops, places };
}

/**
 * The section order that puts re-added sections back at their rank. `order`: the names as they are
 * now, re-added ones included; `types` { name: type }; `added` [{ name, type, rank? }]. Null when
 * the order is right already.
 */
function placed(order, types, added) {
	const names = map(added, (a) => a.name);
	let out = filter(order, (n) => !(n in names));

	for (let a in sort([...added], (x, y) => (x.rank ?? 1e9) - (y.rank ?? 1e9))) {
		const peers = filter(out, (n) => types[n] == a.type);
		const at = a.rank != null && a.rank < length(peers) ? index(out, peers[a.rank]) : length(out);

		splice(out, at, 0, a.name);
	}

	return join(' ', out) == join(' ', order) ? null : out;
}

/* ── what the UI gets ────────────────────────────────────────────────── */

function change_view(ch) {
	const v = { config: ch.c, change: 'moved' };

	if (ch.k == 'order')
		return ch.l != null ? { ...v, label: ch.l } : v;

	v.section = ch.s;
	v.type = ch.t;

	if (ch.an) {
		v.anonymous = true;

		if (ch.key)
			v.name = join(' ', map(values(ch.key), (x) => type(x) == 'array' ? join(' ', x) : x));
	}

	if (ch.l != null)
		v.label = ch.l;

	if (ch.k != 'set') {
		v.change = ch.k == 'add' ? 'added' : 'removed';

		if (ch.v != null) {
			v.values = { ...ch.v };

			for (let o in ch.h ?? [])
				v.values[o] = HIDDEN;
		}

		return v;
	}

	const b = ch.hb ? HIDDEN : ch.b, a = ch.ha ? HIDDEN : ch.a;

	v.option = ch.o;
	v.change = 'changed';

	if (b != null)
		v.before = b;

	if (a != null)
		v.after = a;

	if (ch.x)
		v.too_long = true;
	else if (b == null)
		v.change = 'added';
	else if (a == null)
		v.change = 'removed';

	return v;
}

function entry_view(e, undo, backups) {
	const v = { id: e.id, time: e.t };

	if (e.out)
		v.source = 'outside', v.configs = e.out;
	else {
		v.source = e.auto ? 'automatic' : 'orbo';
		v.labels = e.l ?? [];
		v.count = e.n;
		v.changes = map(e.ch, change_view);

		if (e.u != null)
			v.user = e.u;

		if (e.cut)
			v.truncated = true;

		if (e.b != null && e.b in (backups ?? []))
			v.backup = e.b;
	}

	v.undo = undo.ops ? { possible: true } : { possible: false, ...undo };

	return v;
}

/**
 * A page of the history, newest first: { entries, more }. `entries` as stored (oldest first), `live` an
 * outside change noticed just now (not stored yet, id 0) or null, `before` an id (0: from the newest).
 */
function page(entries, live, before, limit, get, backups) {
	const list = reverse([...entries, ...(live ? [{ id: 0, ...live }] : [])]);
	const c = cancelled(list), out = [];
	let more = false;

	for (let i = 0; i < length(list); i++) {
		if (before && (!list[i].id || list[i].id >= before))
			continue;

		if (length(out) >= limit) {
			more = true;
			break;
		}

		push(out, entry_view(list[i], undo_plan(list, i, c, get), backups));
	}

	return { entries: out, more };
}

/** The undo plan of the entry with this id, or null when there is none. */
function plan_for(entries, live, id, get) {
	const list = reverse([...entries, ...(live ? [{ id: 0, ...live }] : [])]);
	const c = cancelled(list);

	for (let i = 0; i < length(list); i++)
		if (id > 0 && list[i].id == id)
			return undo_plan(list, i, c, get);

	return null;
}

export {
	FILE, FILE_MAX, MAX_ENTRIES, ENTRY_MAX, PAGE, HIDDEN, WATCHED,
	storable, changes_of, bounded, sums_cmd, parse_sums, outside_configs, outside_entry,
	decode, create, placed, page, plan_for
};
