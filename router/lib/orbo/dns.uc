// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// DNS (#56): pure logic shared by the rpcd plugin (router/ucode/orbo-dns.uc), the cron job
// (router/libexec/orbo-dns) and the setup wizard. No I/O and no native modules, so
// router/tests/unit can drive it with a plain ucode.
// Installed as /usr/share/ucode/orbo/dns.uc, imported as 'orbo.dns'.
//
// Model (docs/api.md › orbo.dns)
// - Upstream: dnsmasq (`dhcp`) forwards to the ISP (`provider`), to the user's servers (`custom`), or
//   to https-dns-proxy on 127.0.0.1#5053/#5054 (`encrypted`). Orbo owns https-dns-proxy: its instances
//   are the sections `orbo_doh1` (5053) and `orbo_doh2` (5054), and there are none unless DoH is on,
//   so the proxy makes no request while it is off.
// - Blocklists: `orbo.dnsl_<id>` sections (name, url, enabled), downloaded by the cron job into RAM,
//   normalised to one domain per line, then compiled into a dnsmasq servers-file (`server=/d/` blocks
//   a domain and its subdomains, `server=/d/#` lets an allowlisted one through). Filtering on means
//   `dhcp.<dnsmasq>.serversfile` points at that file; dnsmasq re-reads it on SIGHUP.
// - Groups (parental controls, #58): `orbo.dnsg_<tag>` sections name extra lists for the devices
//   tagged <tag>; each compiles into its own servers-file under /tmp/orbo/dns/groups/.

'use strict';

import * as U from 'orbo.uciops';

const DIR = '/tmp/orbo/dns';
/** dnsmasq's log while the query log is on (dnsmasq opens it O_APPEND; the cron job truncates it). */
const QUERY_LOG = '/tmp/orbo-dns-query.log';
/** Inside the dnsmasq instance's conf-dir (mounted into its jail); a leading dot keeps conf-dir from reading it. */
const SERVERS_NAME = '.orbo-blocklist.servers';
const LABEL = 'DNS';

const DOH_PORTS = [5053, 5054];
const DOH_SECTIONS = ['orbo_doh1', 'orbo_doh2'];
const PROVIDERS = {
	quad9: { name: 'Quad9', url: 'https://dns.quad9.net/dns-query', bootstrap: ['9.9.9.9', '149.112.112.112'] },
	cloudflare: { name: 'Cloudflare', url: 'https://cloudflare-dns.com/dns-query', bootstrap: ['1.1.1.1', '1.0.0.1'] },
	google: { name: 'Google', url: 'https://dns.google/dns-query', bootstrap: ['8.8.8.8', '8.8.4.4'] },
};
/** What the DNS board shows: Quad9 first, Cloudflare when Quad9 does not answer. */
const DEFAULT_DOH = ['quad9', 'cloudflare'];
/** https-dns-proxy settings Orbo enforces: it never edits dnsmasq, redirects DNS or phones home. */
const DOH_MAIN = { dnsmasq_config_update: '-', force_dns: '0', heartbeat_domain: '-' };

const SCHEDULES = ['daily', 'weekly', 'manual'];
const DEFAULTS = {
	filtering: false,
	schedule: 'daily',
	update_at: '04:12',
	max_domains: 300000,
	max_list_bytes: 20971520,
};
const LIMITS = {
	max_domains: [1000, 1000000],
	max_list_bytes: [1024, 67108864],
};

const MAX_LISTS = 16;
const MAX_ALLOW = 500;
const MAX_GROUPS = 16;
const MAX_SERVERS = 4;
const MAX_URL = 512;
const MAX_NAME = 64;
/** A failed download is retried after this long (seconds). */
const RETRY = 3600;

/** Query log ring and the per-day top of blocked domains. */
const LOG_LEN = 200;
const TOP_MAX = 1000;
const TOP_KEEP = 500;
const TOP_CLIENTS = 8;
const PENDING_MAX = 256;

const DOMAIN = /^[a-z0-9_]([a-z0-9_-]*[a-z0-9_])?(\.[a-z0-9_]([a-z0-9_-]*[a-z0-9_])?)+$/;
const URL = /^https?:\/\/[A-Za-z0-9.-]+(:[0-9]{1,5})?(\/[A-Za-z0-9._~!$&()*+,;=:@%\/?-]*)?$/;
const NAME = /^[A-Za-z0-9_]+$/;
const TAG = /^[A-Za-z0-9_]{1,32}$/;
const HHMM = /^([01][0-9]|2[0-3]):([0-5][0-9])$/;

const NOT_BLOCKABLE = {
	'localhost': true, 'localhost.localdomain': true, 'local': true, 'broadcasthost': true,
	'ip6-localhost': true, 'ip6-loopback': true, 'ip6-localnet': true, 'ip6-mcastprefix': true,
	'ip6-allnodes': true, 'ip6-allrouters': true, 'ip6-allhosts': true, '0.0.0.0': true,
};
const SINK = { '0.0.0.0': true, '127.0.0.1': true, '::': true, '::1': true, '::0': true, '0': true, '255.255.255.255': true };

/* ── values ──────────────────────────────────────────────────────────── */

function int_in(v, lo, hi, dflt) {
	if (type(v) == 'string' && match(v, /^[0-9]+$/))
		v = +v;

	return type(v) == 'int' && v >= lo && v <= hi ? v : dflt;
}

function bool_of(v, dflt) {
	if (v == '1' || v == 'true' || v == 'on' || v == 'yes')
		return true;

	if (v == '0' || v == 'false' || v == 'off' || v == 'no')
		return false;

	return dflt;
}

/** Lower-case domain without a trailing dot, or null when it is not one. */
function domain_of(s) {
	if (type(s) != 'string')
		return null;

	s = lc(trim(s));

	if (substr(s, -1) == '.')
		s = substr(s, 0, -1);

	if (substr(s, 0, 2) == '*.')
		s = substr(s, 2);

	if (!length(s) || length(s) > 253 || NOT_BLOCKABLE[s] || !match(s, DOMAIN) || !U.labels_fit(s, 63))
		return null;

	// An IPv4 address is not a domain.
	if (match(s, /^[0-9.]+$/))
		return null;

	return s;
}

function is_url(s) {
	return type(s) == 'string' && length(s) <= MAX_URL && match(s, URL) != null;
}

function is_name(s) {
	return type(s) == 'string' && length(trim(s)) > 0 && length(s) <= MAX_NAME && !match(s, /[[:cntrl:]]/);
}

/** A string for `sh -c`, single-quoted. Only used on validated URLs and fixed paths. */
function shell_quote(s) {
	return "'" + replace(s, "'", "'\\''") + "'";
}

/* ── list files ──────────────────────────────────────────────────────── */

/**
 * Domains on one line of a blocklist: hosts files (`0.0.0.0 a.example b.example`), plain domain
 * lists, Adblock-style `||a.example^`, and dnsmasq `address=/a.example/…`, `local=`, `server=`.
 * Comments (`#`, `!`), IPs, `localhost` and Adblock rules with options or paths give nothing.
 */
function parse_line(line) {
	if (type(line) != 'string')
		return [];

	let s = trim(line);
	const c0 = substr(s, 0, 1);

	if (!length(s) || c0 == '#' || c0 == '!' || c0 == '[')
		return [];

	const hash = index(s, '#');

	if (hash > 0)
		s = trim(substr(s, 0, hash));

	if (substr(s, 0, 2) == '||') {
		let m = match(s, /^\|\|([^\^\/$|]+)\^?$/);
		const d = m ? domain_of(m[1]) : null;

		return d ? [d] : [];
	}

	let m = match(s, /^(address|local|server)=\/([^\/]+)\//);

	if (m) {
		const d = domain_of(m[2]);

		return d ? [d] : [];
	}

	const words = split(replace(s, /[\t ]+/g, ' '), ' ');

	if (length(words) > 1) {
		if (!SINK[words[0]])
			return [];

		const out = [];

		for (let i = 1; i < length(words); i++) {
			const d = domain_of(words[i]);

			if (d)
				push(out, d);
		}

		return out;
	}

	const d = domain_of(s);

	return d ? [d] : [];
}

/**
 * Collects domains up to `max`, without duplicates. `add` returns false once full (the list is
 * then `capped`).
 */
function collector(max) {
	return { seen: {}, n: 0, max, capped: false };
}

function collect(c, d) {
	if (c.seen[d])
		return true;

	if (c.n >= c.max) {
		c.capped = true;
		return false;
	}

	c.seen[d] = true;
	c.n++;

	return true;
}

/** Allowlist as a set; entries that are not domains are dropped. */
function allow_set(allow) {
	const out = {};

	for (let a in allow ?? [])
		if (domain_of(a))
			out[domain_of(a)] = true;

	return out;
}

/** True when `d` or one of its parent domains is in `set`. */
function covered(set, d) {
	for (let s = d; s != null; ) {
		if (set[s])
			return true;

		const dot = index(s, '.');

		s = dot >= 0 ? substr(s, dot + 1) : null;
	}

	return false;
}

/**
 * dnsmasq servers-file lines for the collected domains, passed one by one to `emit` (a file of
 * 300 000 lines is never built as one string): `server=/d/` for each blocked domain that is not
 * allowlisted (itself or a parent), then `server=/a/#` for each allowlisted domain, so it and its
 * subdomains are forwarded as usual even when a parent is blocked. Returns the number of blocked lines.
 */
function servers_each(c, allow, emit) {
	const ok = allow_set(allow);
	let n = 0;

	for (let d in c.seen) {
		if (covered(ok, d))
			continue;

		emit(`server=/${d}/\n`);
		n++;
	}

	for (let a in sort(keys(ok)))
		emit(`server=/${a}/#\n`);

	return n;
}

/* ── UCI snapshot → settings ─────────────────────────────────────────── */

function settings(s) {
	const at = U.opt(s, 'update_at');

	return {
		filtering: bool_of(U.opt(s, 'filtering'), DEFAULTS.filtering),
		schedule: U.opt(s, 'schedule') in SCHEDULES ? s.schedule : DEFAULTS.schedule,
		update_at: at != null && match(at, HHMM) ? at : DEFAULTS.update_at,
		max_domains: int_in(U.opt(s, 'max_domains'), LIMITS.max_domains[0], LIMITS.max_domains[1], DEFAULTS.max_domains),
		max_list_bytes: int_in(U.opt(s, 'max_list_bytes'), LIMITS.max_list_bytes[0], LIMITS.max_list_bytes[1], DEFAULTS.max_list_bytes),
		allow: filter(U.list(s, 'allow'), (a) => domain_of(a) != null),
	};
}

/** Blocklists of an `orbo` config, in file order: [{ id, name, url, enabled }]. */
function lists_of(orbo) {
	const out = [];

	for (let s in U.sections({ orbo }, 'orbo', 'dns_list'))
		if (match(s['.name'], NAME))
			push(out, {
				id: s['.name'],
				name: U.opt(s, 'name') ?? s['.name'],
				url: U.opt(s, 'url') ?? '',
				enabled: bool_of(U.opt(s, 'enabled'), true),
			});

	return out;
}

/** Groups of an `orbo` config: [{ tag, lists }], lists limited to ones that exist. */
function groups_of(orbo) {
	const ids = {};

	for (let l in lists_of(orbo))
		ids[l.id] = true;

	const out = [];

	for (let s in U.sections({ orbo }, 'orbo', 'dns_group')) {
		const tag = U.opt(s, 'tag');

		if (tag != null && match(tag, TAG))
			push(out, { tag, lists: filter(U.list(s, 'list'), (id) => ids[id]) });
	}

	return out;
}

/** The dnsmasq section Orbo filters: the first one (the default instance). */
function main_dnsmasq(dhcp) {
	return U.sections({ dhcp }, 'dhcp', 'dnsmasq')[0];
}

/** conf-dir of a dnsmasq section, as /etc/init.d/dnsmasq computes it (options after a comma dropped). */
function confdir_of(sec) {
	const d = U.opt(sec, 'confdir') ?? `/tmp/dnsmasq.${sec?.['.name'] ?? 'cfg01411c'}.d`;

	return split(d, ',')[0];
}

function servers_path(sec) {
	return `${confdir_of(sec)}/${SERVERS_NAME}`;
}

/** Filtering is on in dnsmasq: its servers-file is ours. */
function filtering_active(sec) {
	return sec != null && U.opt(sec, 'serversfile') == servers_path(sec);
}

function query_log_active(sec) {
	return sec != null && U.opt(sec, 'logqueries') == '1' && U.opt(sec, 'logfacility') == QUERY_LOG;
}

/* ── upstream ────────────────────────────────────────────────────────── */

function provider_of_url(url) {
	for (let id, p in PROVIDERS)
		if (p.url == url)
			return id;

	return 'custom';
}

function bootstrap_list(v) {
	return filter(map(split(type(v) == 'array' ? join(',', v) : (v ?? ''), /[ ,]+/), (x) => trim(x)), (x) => length(x));
}

/** https-dns-proxy instances, by listen port: [{ id, name, url, bootstrap, port }]. */
function doh_of(hdp) {
	const out = [];

	for (let s in U.sections({ hdp }, 'hdp', 'https-dns-proxy')) {
		const url = U.opt(s, 'resolver_url');

		if (url == null)
			continue;

		const id = provider_of_url(url);

		push(out, {
			id,
			name: PROVIDERS[id]?.name ?? replace(url, /^https?:\/\/([^\/:]+).*$/, '$1'),
			url,
			bootstrap: bootstrap_list(s.bootstrap_dns),
			port: int_in(U.opt(s, 'listen_port'), 1, 65535, 5053),
		});
	}

	return sort(out, (a, b) => a.port - b.port);
}

function is_doh_server(s) {
	for (let p in DOH_PORTS)
		if (s == `127.0.0.1#${p}`)
			return true;

	return false;
}

/** `server` entries that are not upstreams (conditional forwarding `/domain/ip`, `/domain/#`): kept. */
function conditional(servers) {
	return filter(servers, (s) => index(s, '/') >= 0);
}

/** { mode, servers, doh } of the main dnsmasq section and https-dns-proxy. */
function upstream_of(sec, hdp) {
	const servers = filter(U.list(sec, 'server'), (s) => index(s, '/') < 0);
	const doh = doh_of(hdp);
	let mode;

	if (U.opt(sec, 'noresolv') != '1')
		mode = 'provider';
	else if (length(servers) && !length(filter(servers, (s) => !is_doh_server(s))))
		mode = 'encrypted';
	else
		mode = 'custom';

	return { mode, servers: mode == 'custom' ? servers : [], doh };
}

/** Request DoH entries → [provider…] (with url/bootstrap), or fields. */
function check_doh(list) {
	const f = {}, out = [];

	if (type(list) != 'array' || !length(list))
		f.doh = 'required';
	else if (length(list) > length(DOH_PORTS))
		f.doh = 'too-many';
	else
		for (let i = 0; i < length(list); i++) {
			const p = list[i], k = `doh.${i}`;

			if (type(p) != 'object' || type(p.id) != 'string') {
				f[`${k}.id`] = 'required';
				continue;
			}

			if (PROVIDERS[p.id]) {
				push(out, { id: p.id, url: PROVIDERS[p.id].url, bootstrap: PROVIDERS[p.id].bootstrap });
				continue;
			}

			if (p.id != 'custom') {
				f[`${k}.id`] = 'bad-value';
				continue;
			}

			if (!is_url(p.url) || substr(p.url, 0, 8) != 'https://')
				f[`${k}.url`] = 'bad-value';

			const boot = p.bootstrap ?? [];

			if (type(boot) != 'array' || !length(boot))
				f[`${k}.bootstrap`] = 'required';
			else if (length(boot) > 4)
				f[`${k}.bootstrap`] = 'too-many';
			else
				for (let j = 0; j < length(boot); j++)
					if (!U.is_ipv4(boot[j]))
						f[`${k}.bootstrap.${j}`] = 'bad-value';

			push(out, { id: 'custom', url: p.url, bootstrap: boot });
		}

	return [out, length(f) ? f : null];
}

/** Writes the https-dns-proxy instances for `doh` (none for an empty list) and Orbo's main settings. */
function doh_build(b, doh) {
	const hdp = b.cfg?.['https-dns-proxy'] ?? {};

	if (hdp.config != null || length(doh))
		b.ensure('https-dns-proxy', 'main', 'config', DOH_MAIN);

	for (let s in U.sections(b.cfg, 'https-dns-proxy', 'https-dns-proxy'))
		if (!(s['.name'] in DOH_SECTIONS))
			b.remove('https-dns-proxy', s['.name']);

	for (let i = 0; i < length(DOH_SECTIONS); i++) {
		if (i < length(doh))
			b.ensure('https-dns-proxy', 'https-dns-proxy', DOH_SECTIONS[i], {
				resolver_url: doh[i].url,
				bootstrap_dns: join(',', doh[i].bootstrap),
				listen_addr: '127.0.0.1',
				listen_port: `${DOH_PORTS[i]}`,
			});
		else
			b.remove('https-dns-proxy', DOH_SECTIONS[i]);
	}
}

/**
 * `setUpstream` → [ops, fields]. `req`: { mode: provider|encrypted|custom, servers? (custom: 1–4
 * IPv4 addresses, `ip#port` allowed), doh? (encrypted: 1–2 of { id } or { id: 'custom', url, bootstrap }) }.
 * Conditional-forwarding entries of `server` are kept in every mode.
 */
function upstream_ops(cfg, req) {
	const sec = main_dnsmasq(cfg?.dhcp);
	const f = {};

	if (!sec)
		return [null, { dhcp: 'not-found' }];

	const mode = req?.mode;
	let doh = [], servers = [];

	if (mode == 'encrypted') {
		const v = check_doh(type(req.doh) == 'array' && length(req.doh) ? req.doh : map(DEFAULT_DOH, (id) => ({ id })));

		if (v[1])
			return [null, v[1]];

		doh = v[0];
		servers = map(slice(DOH_PORTS, 0, length(doh)), (p) => `127.0.0.1#${p}`);
	}
	else if (mode == 'custom') {
		servers = req.servers;

		if (type(servers) != 'array' || !length(servers))
			f.servers = 'required';
		else if (length(servers) > MAX_SERVERS)
			f.servers = 'too-many';
		else
			for (let i = 0; i < length(servers); i++) {
				const m = type(servers[i]) == 'string' ? match(servers[i], /^([0-9.]+)(#([0-9]{1,5}))?$/) : null;

				if (!m || !U.is_ipv4(m[1]) || (m[3] != null && (+m[3] < 1 || +m[3] > 65535)) || is_doh_server(servers[i]))
					f[`servers.${i}`] = 'bad-value';
			}
	}
	else if (mode != 'provider')
		f.mode = 'bad-value';

	if (length(f))
		return [null, f];

	const b = U.builder(cfg);

	b.set('dhcp', sec['.name'], {
		noresolv: mode == 'provider' ? '' : '1',
		server: [...conditional(U.list(sec, 'server')), ...servers],
	});
	doh_build(b, doh);

	// router packages (#403): this choice replaces the one waiting for https-dns-proxy.
	if (U.opt(cfg?.orbo?.dns, 'doh_pending') != null)
		b.set('orbo', 'dns', { doh_pending: '' });

	return [b.ops(), null];
}

/**
 * Wizard (#35) `lan.dns.mode = encrypted`: the dnsmasq servers it writes (127.0.0.1#5053, #5054) need
 * the proxy instances. Adds Orbo's default pair when the snapshot has no instance on those ports.
 */
function wizard_doh(b) {
	const have = {};

	for (let p in doh_of(b.cfg?.['https-dns-proxy']))
		have[p.port] = true;

	if (have[DOH_PORTS[0]] && have[DOH_PORTS[1]])
		return;

	doh_build(b, map(DEFAULT_DOH, (id) => ({ id, url: PROVIDERS[id].url, bootstrap: PROVIDERS[id].bootstrap })));
}

/* ── filtering settings, lists, groups ───────────────────────────────── */

function ensure_dns(b) {
	if (!b.has('orbo', 'dns'))
		b.ensure('orbo', 'dns', 'dns', {});
}

/**
 * `setFiltering` → [ops, fields]. Every key is optional: `enabled`, `schedule`, `update_at` ("HH:MM"),
 * `allow` (domains, replaces the list), `query_log`, `rebind_protection`.
 */
function filtering_ops(cfg, req) {
	const f = {};
	const sec = main_dnsmasq(cfg?.dhcp);

	if (type(req) != 'object')
		return [null, { enabled: 'required' }];

	for (let k in ['enabled', 'query_log', 'rebind_protection'])
		if (req[k] != null && type(req[k]) != 'bool')
			f[k] = 'bad-value';

	if (req.schedule != null && !(req.schedule in SCHEDULES))
		f.schedule = 'bad-value';

	if (req.update_at != null && (type(req.update_at) != 'string' || !match(req.update_at, HHMM)))
		f.update_at = 'bad-value';

	let allow = null;

	if (req.allow != null) {
		if (type(req.allow) != 'array')
			f.allow = 'bad-value';
		else if (length(req.allow) > MAX_ALLOW)
			f.allow = 'too-many';
		else {
			allow = [];

			for (let i = 0; i < length(req.allow); i++) {
				const d = domain_of(req.allow[i]);

				if (!d)
					f[`allow.${i}`] = 'bad-value';
				else if (!(d in allow))
					push(allow, d);
			}
		}
	}

	if (!sec && (req.enabled != null || req.query_log != null || req.rebind_protection != null))
		f.dhcp = 'not-found';

	if (length(f))
		return [null, f];

	const b = U.builder(cfg);
	const o = {};

	if (req.enabled != null)
		o.filtering = req.enabled ? '1' : '0';

	if (req.schedule != null)
		o.schedule = req.schedule;

	if (req.update_at != null)
		o.update_at = req.update_at;

	if (allow != null)
		o.allow = allow;

	if (length(o)) {
		ensure_dns(b);
		b.set('orbo', 'dns', o);
	}

	if (sec) {
		const d = {};

		if (req.enabled != null)
			d.serversfile = req.enabled ? servers_path(sec) : (filtering_active(sec) ? '' : (U.opt(sec, 'serversfile') ?? ''));

		if (req.query_log === true) {
			d.logqueries = '1';
			d.logfacility = QUERY_LOG;
		}
		else if (req.query_log === false && U.opt(sec, 'logfacility') == QUERY_LOG) {
			d.logqueries = '';
			d.logfacility = '';
		}

		if (req.rebind_protection != null)
			d.rebind_protection = req.rebind_protection ? '1' : '0';

		b.set('dhcp', sec['.name'], d);
	}

	return [b.ops(), null];
}

/** Section name for a new list: `dnsl_` + a slug of its name, unique among `taken`. */
function new_list_id(name, taken) {
	let slug = replace(lc(name ?? ''), /[^a-z0-9]+/g, '_');

	slug = substr(replace(slug, /^_+|_+$/g, ''), 0, 24);

	if (!length(slug))
		slug = 'list';

	let id = `dnsl_${slug}`;

	for (let n = 2; taken[id]; n++)
		id = `dnsl_${slug}_${n}`;

	taken[id] = true;

	return id;
}

/**
 * `setLists` → [ops, fields, ids]. `lists` replaces every blocklist: [{ id?, name, url, enabled }],
 * in display order. A missing or unknown `id` adds a list; lists left out are deleted (and dropped
 * from the groups).
 */
function lists_ops(cfg, lists) {
	const f = {};

	if (type(lists) != 'array')
		return [null, { lists: 'required' }];

	if (length(lists) > MAX_LISTS)
		return [null, { lists: 'too-many' }];

	const have = {}, taken = {}, urls = {};

	for (let l in lists_of(cfg?.orbo)) {
		have[l.id] = l;
		taken[l.id] = true;
	}

	for (let n in keys(cfg?.orbo ?? {}))
		taken[n] = true;

	for (let i = 0; i < length(lists); i++) {
		const l = lists[i], k = `lists.${i}`;

		if (type(l) != 'object') {
			f[k] = 'bad-value';
			continue;
		}

		if (!is_name(l.name))
			f[`${k}.name`] = type(l.name) == 'string' && length(l.name) > MAX_NAME ? 'too-long' : 'required';

		if (!is_url(l.url))
			f[`${k}.url`] = l.url == null || l.url == '' ? 'required' : 'bad-value';
		else if (urls[l.url])
			f[`${k}.url`] = 'exists';
		else
			urls[l.url] = true;

		if (l.enabled != null && type(l.enabled) != 'bool')
			f[`${k}.enabled`] = 'bad-value';

		if (l.id != null && l.id != '' && (type(l.id) != 'string' || !match(l.id, NAME)))
			f[`${k}.id`] = 'bad-value';
	}

	if (length(f))
		return [null, f, null];

	const b = U.builder(cfg);
	const ids = [], keep = {};

	for (let l in lists) {
		const id = have[l.id] ? l.id : new_list_id(l.name, taken);
		const v = { name: trim(l.name), url: l.url, enabled: l.enabled === false ? '0' : '1' };

		keep[id] = true;
		push(ids, id);
		b.ensure('orbo', 'dns_list', id, v);
	}

	for (let id in keys(have))
		if (!keep[id])
			b.remove('orbo', id);

	// Groups keep only lists that still exist.
	for (let s in U.sections(cfg, 'orbo', 'dns_group')) {
		const left = filter(U.list(s, 'list'), (id) => keep[id]);

		if (length(left) != length(U.list(s, 'list')))
			b.set('orbo', s['.name'], { list: left });
	}

	// Display order: the lists as given. New sections land at the end, so an order op is needed
	// only when that is not already the order asked for.
	const order = [], natural = [];

	for (let s in U.sections(cfg, 'orbo')) {
		if (s['.type'] != 'dns_list')
			push(order, s['.name']);
		else if (keep[s['.name']])
			push(natural, s['.name']);
	}

	for (let id in ids)
		if (!have[id])
			push(natural, id);

	const ops = b.ops();

	if (join(',', natural) != join(',', ids))
		push(ops, { op: 'order', config: 'orbo', sections: [...order, ...ids] });

	return [ops, null, ids];
}

/**
 * `setGroup` → [ops, fields]. The lists that apply on top of the global filtering to devices that
 * parental controls (#58) tag `tag`; an empty `lists` removes the group.
 */
function group_ops(cfg, tag, lists) {
	const f = {};

	if (type(tag) != 'string' || !match(tag, TAG))
		f.tag = 'bad-value';

	const ids = {};

	for (let l in lists_of(cfg?.orbo))
		ids[l.id] = true;

	if (type(lists) != 'array')
		f.lists = 'required';
	else if (length(lists) > MAX_LISTS)
		f.lists = 'too-many';
	else
		for (let i = 0; i < length(lists); i++)
			if (!ids[lists[i]])
				f[`lists.${i}`] = 'not-found';

	if (length(f))
		return [null, f];

	const name = `dnsg_${tag}`;

	if (cfg?.orbo?.[name] == null && length(lists) && length(groups_of(cfg?.orbo)) >= MAX_GROUPS)
		return [null, { tag: 'too-many' }];

	const b = U.builder(cfg);

	if (!length(lists))
		b.remove('orbo', name);
	else
		b.ensure('orbo', 'dns_group', name, { tag, list: uniq(lists) });

	return [b.ops(), null];
}

/** Where a group's compiled list goes; a dnsmasq instance for the group uses it as its `serversfile`. */
function group_path(tag) {
	return `${DIR}/groups/${tag}.servers`;
}

/* ── schedule ────────────────────────────────────────────────────────── */

/**
 * Start of the latest scheduled slot at or before `now` (router local time), or null for `manual`.
 * `daily`: every day at update_at; `weekly`: Mondays at update_at.
 */
function last_slot(schedule, update_at, now) {
	if (schedule == 'manual')
		return null;

	const m = match(update_at ?? DEFAULTS.update_at, HHMM) ?? match(DEFAULTS.update_at, HHMM);
	const lt = localtime(now);
	let t = timelocal({ ...lt, hour: +m[1], min: +m[2], sec: 0 });

	if (t > now)
		t = timelocal({ ...lt, mday: lt.mday - 1, hour: +m[1], min: +m[2], sec: 0 });

	if (schedule == 'weekly')
		for (let i = 0; i < 7 && localtime(t).wday != 1; i++)
			t = timelocal({ ...localtime(t), mday: localtime(t).mday - 1 });

	return t;
}

/** Next slot after `now`, or null. */
function next_slot(schedule, update_at, now) {
	const last = last_slot(schedule, update_at, now);

	if (last == null)
		return null;

	const lt = localtime(last);

	return timelocal({ ...lt, mday: lt.mday + (schedule == 'weekly' ? 7 : 1) });
}

/**
 * Does list `l` need a download? `meta`: what the last attempt left ({ url, updated_at, checked_at,
 * status }), `have`: its domain file exists, `force`: "Update now".
 */
function list_due(l, meta, have, cfg, now, force) {
	if (force || meta == null || !have || meta.url != l.url)
		return true;

	if (meta.status == 'error' && now - (meta.checked_at ?? 0) >= RETRY)
		return true;

	const slot = last_slot(cfg.schedule, cfg.update_at, now);

	return slot != null && (meta.updated_at ?? 0) < slot && (meta.checked_at ?? 0) < slot;
}

/** What the compiled file depends on; the file is rewritten only when this changes. */
function fingerprint(ids, metas, allow, max) {
	const parts = [`${max}`, join(',', sort([...(allow ?? [])]))];

	for (let id in ids)
		push(parts, `${id}:${metas?.[id]?.updated_at ?? 0}:${metas?.[id]?.domains ?? 0}`);

	return join('|', parts);
}

/* ── statistics ──────────────────────────────────────────────────────── */

/**
 * Queries dnsmasq has handled since it started, from `ubus call dnsmasq metrics`: forwarded plus
 * answered locally (cache, local names, blocked domains) plus authoritative. Null without metrics.
 */
function metrics_total(m) {
	if (type(m) != 'object' || m.dns_queries_forwarded == null)
		return null;

	let n = 0;

	for (let k in ['dns_queries_forwarded', 'dns_local_answered', 'dns_auth_answered', 'dns_stale_answered'])
		n += int_in(m[k], 0, 0x7fffffffffff, 0);

	return n;
}

function day_of(t) {
	const lt = localtime(t);

	return sprintf('%04d-%02d-%02d', lt.year, lt.mon, lt.mday);
}

/**
 * One cron sample of the day counters. `st`: { day, last, queries, blocked, since, blocked_since },
 * `total`: metrics_total() now (null: dnsmasq without metrics), `blocked`: blocked queries seen in
 * the query log since the last sample (null while the log is off). A smaller total than last time
 * means dnsmasq restarted: its new total all counts.
 */
function stats_step(st, total, blocked, now) {
	const day = day_of(now);

	if (type(st) != 'object' || st.day != day)
		st = { day, queries: 0, since: now };

	if (total != null) {
		if (st.last != null)
			st.queries += total >= st.last ? total - st.last : total;

		st.last = total;
	}

	if (blocked != null) {
		if (st.blocked == null) {
			st.blocked = 0;
			st.blocked_since = now;
		}

		st.blocked += blocked;
	}
	else {
		delete st.blocked;
		delete st.blocked_since;
	}

	return st;
}

/** The day counters as the API returns them, with what dnsmasq answered since the last sample. */
function stats_view(st, total, now) {
	const day = day_of(now);
	const out = { day, queries: 0, blocked: null, source: total == null ? 'none' : 'dnsmasq' };

	if (type(st) == 'object' && st.day == day) {
		out.queries = st.queries ?? 0;
		out.since = st.since;

		if (st.blocked != null) {
			out.blocked = st.blocked;
			out.blocked_since = st.blocked_since;
		}

		if (total != null && st.last != null)
			out.queries += total >= st.last ? total - st.last : total;
	}

	return out;
}

/* ── statistics (#294) ───────────────────────────────────────────────── */

// What the query log adds up to over 7 days, kept in RAM only (`/tmp/orbo/dns/insights.json`), only while
// the log is on. Bounded: per day the 400 most looked-up and 400 most blocked names (pruned to 250 when
// over), 32 devices with their 40 most looked-up and 40 most blocked names (pruned to 25), hourly counts
// for 7 days and per device for 24 h. Pruning drops the least counted names, so long-tail counts are
// approximate.
const INS_DAYS = 7;
const INS_NAMES = [400, 250];
const INS_CLIENTS = 32;
const INS_CLIENT_NAMES = [40, 25];

function ins_state(s) {
	if (type(s) != 'object')
		s = {};

	return {
		hours: type(s.hours) == 'object' ? s.hours : {},
		days: type(s.days) == 'object' ? s.days : {},
		ch: type(s.ch) == 'object' ? s.ch : {},
	};
}

/** Counts `name` in `set`; over `cap[0]` names, keeps the `cap[1]` most counted. */
function ins_count(set, name, cap) {
	set[name] = (set[name] ?? 0) + 1;

	if (length(set) > cap[0]) {
		const names = sort(keys(set), (a, b) => set[b] - set[a]);

		for (let i = cap[1]; i < length(names); i++)
			if (names[i] != name)
				delete set[names[i]];
	}
}

/** One settled lookup (a `log_ingest` entry) into the statistics. */
function ins_add(s, e) {
	if (type(e?.t) != 'int' || !e.domain)
		return;

	const blocked = e.result == 'blocked';
	const hour = `${e.t - e.t % 3600}`;
	const h = s.hours[hour] ??= [0, 0, 0];

	h[blocked ? 1 : 0]++;

	if (e.result == 'cached')
		h[2]++;

	const d = s.days[day_of(e.t)] ??= { q: {}, b: {}, c: {} };

	ins_count(blocked ? d.b : d.q, e.domain, INS_NAMES);

	const client = e.client ?? '?';

	if (d.c[client] == null && length(d.c) >= INS_CLIENTS) {
		const least = sort(keys(d.c), (a, b) => d.c[a].n - d.c[b].n)[0];

		delete d.c[least];
	}

	const c = d.c[client] ??= { n: 0, b: 0, q: {}, k: {} };

	c.n++;

	if (blocked)
		c.b++;

	ins_count(blocked ? c.k : c.q, e.domain, INS_CLIENT_NAMES);

	if (e.t >= (c.t ?? 0)) {
		c.t = e.t;
		c.d = e.domain;
	}

	const ch = (s.ch[client] ??= {})[hour] ??= [0, 0];

	ch[blocked ? 1 : 0]++;
}

/** Drops what is older than 7 days (24 h per device). */
function ins_prune(s, now) {
	const hour = now - now % 3600;

	for (let k in keys(s.hours))
		if (+k <= hour - INS_DAYS * 86400)
			delete s.hours[k];

	const first = day_of(now - (INS_DAYS - 1) * 86400);

	for (let d in keys(s.days))
		if (d < first)
			delete s.days[d];

	for (let c in keys(s.ch)) {
		for (let k in keys(s.ch[c]))
			if (+k <= hour - 86400)
				delete s.ch[c][k];

		if (!length(s.ch[c]))
			delete s.ch[c];
	}

	return s;
}

function ins_top(set, n) {
	const out = [];

	for (let name in slice(sort(keys(set ?? {}), (a, b) => set[b] - set[a] || (a < b ? -1 : 1)), 0, n))
		push(out, { domain: name, count: set[name] });

	return out;
}

function ins_merge(into, set) {
	for (let k, v in set ?? {})
		into[k] = (into[k] ?? 0) + v;

	return into;
}

/** Hourly buckets for the last 24 h from `hours` ({ <hour start>: [allowed, blocked, …] }). */
function ins_hours(hours, now) {
	const out = [], h0 = now - now % 3600 - 23 * 3600;

	for (let i = 0; i < 24; i++) {
		const h = hours?.[`${h0 + i * 3600}`];

		push(out, { t: h0 + i * 3600, allowed: h?.[0] ?? 0, blocked: h?.[1] ?? 0 });
	}

	return out;
}

/**
 * The `stats` method's answer (`DnsInsights`). `range`: `24h` (chart: the last 24 hours; lists: today)
 * or `7d` (daily chart and lists over the last 7 days). `client`: also that device's figures.
 */
function ins_view(s, range, client, now, enabled) {
	const week = range == '7d';
	const today = day_of(now);
	const out = { enabled, range: week ? '7d' : '24h' };

	if (week) {
		const by = {};

		for (let k, h in s.hours) {
			const b = by[day_of(+k)] ??= [0, 0, 0];

			b[0] += h[0]; b[1] += h[1]; b[2] += h[2] ?? 0;
		}

		out.buckets = [];

		for (let i = INS_DAYS - 1; i >= 0; i--) {
			const lt = localtime(now - i * 86400);
			const t = timelocal({ year: lt.year, mon: lt.mon, mday: lt.mday, hour: 0, min: 0, sec: 0 });
			const b = by[day_of(t)];

			push(out.buckets, { t, allowed: b?.[0] ?? 0, blocked: b?.[1] ?? 0 });
		}
	}
	else
		out.buckets = ins_hours(s.hours, now);

	let cached = 0;

	for (let k, h in s.hours)
		if (week ? +k > now - INS_DAYS * 86400 : +k > now - now % 3600 - 24 * 3600)
			cached += h[2] ?? 0;

	out.lookups = 0;
	out.blocked = 0;

	for (let b in out.buckets) {
		out.lookups += b.allowed + b.blocked;
		out.blocked += b.blocked;
	}

	out.cached = cached;

	const days = week ? keys(s.days) : (s.days[today] ? [today] : []);
	const q = {}, k = {}, cl = {}, who = {};

	for (let day in days) {
		const d = s.days[day];

		ins_merge(q, d.q);
		ins_merge(k, d.b);

		for (let c, v in d.c) {
			const e = cl[c] ??= { n: 0, b: 0, q: {}, k: {}, t: 0 };

			e.n += v.n;
			e.b += v.b;
			ins_merge(e.q, v.q);
			ins_merge(e.k, v.k);

			if ((v.t ?? 0) >= e.t) {
				e.t = v.t ?? 0;
				e.d = v.d;
			}

			for (let name, n in v.k)
				if (who[name] == null || n > who[name][1])
					who[name] = [c, n];
		}
	}

	out.devices = length(cl);
	out.top_domains = ins_top(q, 10);
	out.top_blocked = map(ins_top(k, 10), (e) => who[e.domain] ? { ...e, client: who[e.domain][0] } : e);
	out.top_clients = map(slice(sort(keys(cl), (a, b) => cl[b].n - cl[a].n || (a < b ? -1 : 1)), 0, 10),
		(c) => ({ client: c, count: cl[c].n, blocked: cl[c].b }));

	if (client != null) {
		const e = cl[client];
		const dev = { client, lookups: e?.n ?? 0, blocked: e?.b ?? 0, buckets: ins_hours(s.ch[client], now),
			top_domains: ins_top(e?.q, 10), top_blocked: ins_top(e?.k, 10) };

		if (e?.d)
			dev.last = { t: e.t, domain: e.d };

		out.device = dev;
	}

	return out;
}

/* ── query log ───────────────────────────────────────────────────────── */

const MONTHS = { Jan: 1, Feb: 2, Mar: 3, Apr: 4, May: 5, Jun: 6, Jul: 7, Aug: 8, Sep: 9, Oct: 10, Nov: 11, Dec: 12 };

/**
 * One line of dnsmasq's log file with `--log-queries=extra`:
 *   "Nov 23 14:02:11 dnsmasq[1234]: 17 192.168.1.23/53000 query[A] ads.example from 192.168.1.23"
 * → { t, serial, client, what, name, rest }, or null for other lines (DHCP, startup).
 */
function parse_log_line(line, now) {
	const m = match(line, /^([A-Z][a-z]{2}) +([0-9]{1,2}) ([0-9]{2}):([0-9]{2}):([0-9]{2}) dnsmasq(-[a-z]+)?\[[0-9]+\]: ([0-9]+) (([0-9A-Fa-f.:]+)\/[0-9]+ )?([^ ]+) ([^ ]+)(.*)$/);

	if (!m || !MONTHS[m[1]])
		return null;

	const lt = localtime(now);
	let year = lt.year;

	// The log carries no year: a December line read in January is from last year.
	if (MONTHS[m[1]] > lt.mon + 1)
		year--;

	const t = timelocal({ year, mon: MONTHS[m[1]], mday: +m[2], hour: +m[3], min: +m[4], sec: +m[5] });

	return { t, serial: m[7], client: m[9], what: m[10], name: lc(m[11]), rest: trim(m[12]) };
}

/** Result of a query from a dnsmasq log message, or null when it does not settle it. */
function result_of(p) {
	switch (p.what) {
	case 'config':
		return match(p.rest, /^is (NXDOMAIN|NODATA|0\.0\.0\.0|::)/) ? 'blocked' : 'local';

	case 'cached':
	case 'cached-stale':
		return 'cached';

	case 'forwarded':
	case 'reply':
		return 'allowed';

	case '/etc/hosts':
	case 'DHCP':
		return 'local';
	}

	if (substr(p.what, 0, 1) == '/')
		return 'local';

	return null;
}

function log_state(s) {
	if (type(s) != 'object')
		s = {};

	return {
		entries: type(s.entries) == 'array' ? s.entries : [],
		top: type(s.top) == 'object' ? s.top : {},
		pending: type(s.pending) == 'object' ? s.pending : {},
		day: s.day,
	};
}

function top_add(top, name, client) {
	const e = top[name] ??= { n: 0, by: {} };

	e.n++;

	if (e.by[client] != null || length(e.by) < TOP_CLIENTS)
		e.by[client] = (e.by[client] ?? 0) + 1;

	if (length(top) > TOP_MAX) {
		const names = sort(keys(top), (a, b) => top[b].n - top[a].n);

		for (let i = TOP_KEEP; i < length(names); i++)
			delete top[names[i]];
	}
}

/**
 * Feeds log lines into the ring (`entries`, newest last, LOG_LEN at most), the day's top blocked
 * domains and the queries still waiting for their answer (`pending`, by serial), and each settled
 * lookup into `ins` (statistics, #294) when given. Returns the number of blocked queries among them.
 */
function log_ingest(s, lines, now, ins) {
	const day = day_of(now);
	let blocked = 0;

	if (s.day != day) {
		s.top = {};
		s.day = day;
	}

	for (let line in lines) {
		const p = parse_log_line(line, now);

		if (!p)
			continue;

		if (substr(p.what, 0, 6) == 'query[') {
			s.pending[p.serial] = { t: p.t, client: p.client, type: substr(p.what, 6, -1), domain: p.name };

			if (length(s.pending) > PENDING_MAX)
				for (let k in slice(sort(keys(s.pending), (a, b) => +a - +b), 0, length(s.pending) - PENDING_MAX / 2))
					delete s.pending[k];

			continue;
		}

		const q = s.pending[p.serial];
		const r = q ? result_of(p) : null;

		if (!r)
			continue;

		delete s.pending[p.serial];
		push(s.entries, { ...q, result: r });

		// statistics (#294)
		if (ins)
			ins_add(ins, { ...q, result: r });

		if (r == 'blocked') {
			blocked++;
			top_add(s.top, q.domain, q.client);
		}
	}

	if (length(s.entries) > LOG_LEN)
		s.entries = slice(s.entries, length(s.entries) - LOG_LEN);

	return blocked;
}

/** The `log` method's answer: newest first. */
function log_view(s, limit, enabled) {
	const entries = reverse(slice(s.entries, max(0, length(s.entries) - limit)));
	const top = [];

	for (let name in slice(sort(keys(s.top), (a, b) => s.top[b].n - s.top[a].n || (a < b ? -1 : 1)), 0, 10)) {
		const e = s.top[name];
		let who = null;

		for (let c, n in e.by)
			if (who == null || n > e.by[who])
				who = c;

		push(top, who ? { domain: name, count: e.n, client: who } : { domain: name, count: e.n });
	}

	return { enabled, entries, top_blocked: top };
}

/* ── cron ────────────────────────────────────────────────────────────── */

const CRON_CMD = '/usr/libexec/orbo-dns tick';

function cron_installed(text) {
	for (let line in split(text ?? '', '\n')) {
		line = trim(line);

		if (substr(line, 0, 1) != '#' && index(line, CRON_CMD) >= 0)
			return true;
	}

	return false;
}

export {
	DIR,
	QUERY_LOG,
	SERVERS_NAME,
	LABEL,
	DOH_PORTS,
	DOH_SECTIONS,
	PROVIDERS,
	DEFAULT_DOH,
	DOH_MAIN,
	SCHEDULES,
	DEFAULTS,
	MAX_LISTS,
	LOG_LEN,
	RETRY,
	CRON_CMD,
	domain_of,
	is_url,
	shell_quote,
	parse_line,
	collector,
	collect,
	allow_set,
	covered,
	servers_each,
	settings,
	lists_of,
	groups_of,
	main_dnsmasq,
	confdir_of,
	servers_path,
	filtering_active,
	query_log_active,
	doh_of,
	upstream_of,
	upstream_ops,
	wizard_doh,
	filtering_ops,
	lists_ops,
	group_ops,
	group_path,
	last_slot,
	next_slot,
	list_due,
	fingerprint,
	metrics_total,
	day_of,
	stats_step,
	stats_view,
	parse_log_line,
	log_state,
	ins_state,
	ins_add,
	ins_prune,
	ins_view,
	log_ingest,
	log_view,
	cron_installed
};
