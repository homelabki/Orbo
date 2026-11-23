// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Mesh pairing (#30): pure logic of the rpcd plugin router/ucode/orbo-mesh.uc. No I/O and no
// native modules, so router/tests/unit/ can run it with a plain ucode build. Installed as
// /usr/share/ucode/orbo/mesh.uc, imported as 'orbo.mesh'.
//
// Two roles:
// - main router: a pairing code (6 random digits, 600 s, single use, cancelled after 5 wrong
//   codes), the 802.11s backhaul it stages, and the answer to a node's `pair` call (mesh id and
//   key, Wi-Fi networks, roaming settings).
// - node: input checks of `join`, where to find the main router, the `pair` request it sends and
//   the ticket it keeps in /var/run/orbo/mesh-join.json for `orbo.wizard stage`.
//
// Secrets (codes, keys, passwords) never go into messages or logs from this module.

'use strict';

/** Pairing code and ticket lifetime (s). */
const PAIRING_SECONDS = 600;
const TICKET_SECONDS = 600;
/** Wrong codes that cancel a pairing. */
const MAX_FAILURES = 5;
/** Seconds after a wrong code during which further attempts are refused uncounted. */
const RETRY_GAP = 2;

const CODE_LEN = 6;
const MESH_PREFIX = 'orbo-';
const MESH_IFACE = 'mesh0';
const LABEL = 'Mesh backhaul';
/** HTTPS port of the main router's Orbo uhttpd instance. */
const PAIR_PORT = 8889;
/** rpcd's unauthenticated session, the only one the pairing call is granted to. */
const ANON_SID = '00000000000000000000000000000000';
/** Main router addresses tried by `join`, at most. */
const MAX_CANDIDATES = 4;

const BANDS = ['2g', '5g', '6g'];
const NETWORKS = ['lan', 'guest', 'iot'];
const KEY_ALPHABET = 'abcdefghijkmnpqrstuvwxyz23456789';	// 32 symbols, 5 bits each
const KEY_LEN = 32;

/** 802.11r/k/v options copied from the main router's home access point. */
const ROAM_OPTS = [
	'ieee80211r', 'mobility_domain', 'ft_over_ds', 'ft_psk_generate_local', 'reassociation_deadline',
	'ieee80211k', 'ieee80211v', 'bss_transition', 'wnm_sleep_mode', 'rrm_neighbor_report',
];

const HOSTNAME = /^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?$/;
const MAC = /^[0-9a-f]{2}(:[0-9a-f]{2}){5}$/;
const IPV4 = /^(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])(\.(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])){3}$/;

/* ── helpers ─────────────────────────────────────────────────────────── */

function is_str(v) {
	return type(v) == 'string';
}

function opt(s, k) {
	const v = s?.[k];

	return type(v) == 'array' ? v[0] : v;
}

function list(s, k) {
	const v = s?.[k];

	return type(v) == 'array' ? v : v == null ? [] : split(v, /\s+/);
}

/** Sections of `type_` in a uci get_all() result, in file order. */
function sections(cfg, type_) {
	const out = filter(values(cfg ?? {}), (s) => type(s) == 'object' && s['.type'] == type_);

	return sort(out, (a, b) => (a['.index'] ?? 0) - (b['.index'] ?? 0));
}

/** Plain options of a section (no `.name`, `.type`, …). */
function options(s) {
	const out = {};

	for (let k, v in s ?? {})
		if (substr(k, 0, 1) != '.')
			out[k] = v;

	return out;
}

/* ── randomness (bytes come from /dev/urandom) ───────────────────────── */

/**
 * A 6-digit code from random bytes, without modulo bias: 3 bytes give 0..16777215, values from
 * 16000000 up are rejected. null when the bytes run out (the caller reads more).
 */
function code_from(bytes) {
	for (let i = 0; i + 3 <= length(bytes ?? ''); i += 3) {
		const v = (ord(bytes, i) << 16) | (ord(bytes, i + 1) << 8) | ord(bytes, i + 2);

		if (v < 16000000)
			return sprintf('%06d', v % 1000000);
	}

	return null;
}

/** `n` symbols of `alphabet` (at most 256 symbols) from random bytes, rejection sampled. */
function token_from(bytes, n, alphabet) {
	alphabet ??= KEY_ALPHABET;

	const len = length(alphabet), limit = 256 - 256 % len;
	let out = '';

	for (let i = 0; i < length(bytes ?? '') && length(out) < n; i++) {
		const b = ord(bytes, i);

		if (b < limit)
			out += substr(alphabet, b % len, 1);
	}

	return length(out) == n ? out : null;
}

/** Lowercase hex of random bytes. */
function hex_of(bytes) {
	let out = '';

	for (let i = 0; i < length(bytes ?? ''); i++)
		out += sprintf('%02x', ord(bytes, i));

	return out;
}

/* ── codes ───────────────────────────────────────────────────────────── */

/** The 6 digits of what the user typed ("482 913" → "482913"), or null. */
function normalize_code(c) {
	if (!is_str(c))
		return null;

	c = replace(c, /[[:space:]-]/g, '');

	return match(c, /^[0-9]{6}$/) ? c : null;
}

/** Compares two codes in time independent of where they differ. */
function code_equal(a, b) {
	if (!is_str(a) || !is_str(b))
		return false;

	let diff = length(a) ^ CODE_LEN;

	diff |= length(b) ^ CODE_LEN;

	for (let i = 0; i < CODE_LEN; i++)
		diff |= (ord(a, i) ?? 0) ^ (ord(b, i) ?? 0);

	return diff == 0;
}

/* ── pairing (main router) ───────────────────────────────────────────── */

/**
 * A new pairing. `wall` is unix time (for `expires`), `mono` the monotonic clock (decisions use it,
 * so a clock step from NTP cannot stretch or cut the 10 minutes). `mesh` = { mesh_id, key }.
 */
function new_pairing(code, wall, mono, mesh) {
	return {
		code,
		created: wall,
		t0: mono,
		failures: 0,
		mesh_id: mesh.mesh_id,
		mesh_key: mesh.key ?? '',
	};
}

function pairing_state(p, mono) {
	if (p.node)
		return 'paired';

	return mono - p.t0 >= PAIRING_SECONDS ? 'expired' : 'waiting';
}

/** MeshPairing as the UI sees it. */
function view(p, mono) {
	const v = {
		code: p.code,
		expires: p.created + PAIRING_SECONDS,
		seconds_left: max(0, PAIRING_SECONDS - (mono - p.t0)),
		state: pairing_state(p, mono),
	};

	if (p.node)
		v.node = { ...p.node };

	return v;
}

/** Node details from a `pair` request, cut down to safe values. */
function sanitize_node(n) {
	const out = { hostname: 'node', mac: '00:00:00:00:00:00' };

	if (is_str(n?.hostname) && match(n.hostname, HOSTNAME))
		out.hostname = n.hostname;

	if (is_str(n?.model) && length(n.model) && length(n.model) <= 64 && !match(n.model, /[^\x20-\x7e]/))
		out.model = n.model;

	if (is_str(n?.mac) && match(lc(n.mac), MAC))
		out.mac = lc(n.mac);

	return out;
}

/**
 * One `pair` attempt against pairing `p` (null when none). Returns { result, pairing }:
 * result `ok`, `rejected`, `expired`, `not-found` (another mesh id) or `bad-value` (not 6 digits);
 * `pairing` is the record to keep, null to drop it (lockout). Only a well-formed wrong code for the
 * right mesh counts as a failure; the 5th one cancels the pairing.
 */
function attempt(p, args, mono) {
	const code = normalize_code(args?.code);

	if (code == null)
		return { result: 'bad-value', pairing: p };

	if (!p)
		return { result: 'rejected', pairing: null };

	if (args?.mesh_id !== p.mesh_id)
		return { result: 'not-found', pairing: p };

	const st = pairing_state(p, mono);

	if (st == 'paired')
		return { result: 'rejected', pairing: p };

	if (st == 'expired')
		return { result: 'expired', pairing: p };

	if (p.last_fail != null && mono - p.last_fail < RETRY_GAP)
		return { result: 'rejected', pairing: p };

	if (code_equal(code, p.code))
		return { result: 'ok', pairing: { ...p, node: sanitize_node(args?.node), paired_at: mono } };

	const failures = (p.failures ?? 0) + 1;

	if (failures >= MAX_FAILURES)
		return { result: 'rejected', pairing: null };

	return { result: 'rejected', pairing: { ...p, failures, last_fail: mono } };
}

/** `invalid` fields of a failed attempt, as `join` reports them. */
function attempt_fields(result) {
	switch (result) {
	case 'not-found': return { mesh_id: 'not-found' };
	case 'expired': return { code: 'expired' };
	case 'bad-value': return { code: 'bad-value' };
	}

	return { code: 'rejected' };
}

/* ── backhaul config (main router) ───────────────────────────────────── */

/** `orbo-<hostname>-<4 hex>`, at most 32 bytes (the 802.11s mesh id limit). */
function mesh_id_for(hostname, suffix) {
	let h = replace(lc(is_str(hostname) ? hostname : ''), /[^a-z0-9-]+/g, '-');

	h = replace(substr(h, 0, 22), /^-+|-+$/g, '');

	return length(h) ? `${MESH_PREFIX}${h}-${suffix}` : `${MESH_PREFIX}${suffix}`;
}

function is_orbo_mesh(id) {
	return is_str(id) && length(id) > length(MESH_PREFIX) && length(id) <= 32 && substr(id, 0, length(MESH_PREFIX)) == MESH_PREFIX;
}

/** Main router hostname carried by an Orbo mesh id, or null. */
function hostname_of(id) {
	if (!is_orbo_mesh(id))
		return null;

	const h = replace(substr(id, length(MESH_PREFIX)), /-?[0-9a-f]{4}$/, '');

	return length(h) ? h : null;
}

/** The first 802.11s interface of a `wireless` config: { section, mesh_id, key, device } or null. */
function find_mesh(wireless) {
	for (let s in sections(wireless, 'wifi-iface'))
		if (opt(s, 'mode') == 'mesh' && is_str(opt(s, 'mesh_id')) && length(opt(s, 'mesh_id')))
			return { section: s['.name'], mesh_id: opt(s, 'mesh_id'), key: opt(s, 'key') ?? '', device: opt(s, 'device') };

	return null;
}

/** The radio for the backhaul: 5 GHz, else the first one with a band. { name, band, section } or null. */
function backhaul_radio(wireless) {
	let first = null;

	for (let r in sections(wireless, 'wifi-device')) {
		const band = opt(r, 'band');

		if (band == '5g')
			return { name: r['.name'], band, section: r };

		if (band in BANDS)
			first ??= { name: r['.name'], band, section: r };
	}

	return first;
}

/**
 * orbo.apply ops that add the 802.11s backhaul on the main router (wpad-mesh: SAE, bridged into
 * `lan`), or [] when there is no radio. `mesh` = { mesh_id, key }.
 */
function mesh_ops(wireless, mesh) {
	const radio = backhaul_radio(wireless);

	if (!radio)
		return [];

	const name = wireless?.[MESH_IFACE] ? 'orbo_mesh0' : MESH_IFACE;
	const ops = [{
		op: 'add', config: 'wireless', type: 'wifi-iface', name,
		values: {
			device: radio.name,
			mode: 'mesh',
			mesh_id: mesh.mesh_id,
			encryption: 'sae',
			key: mesh.key,
			network: 'lan',
			mesh_fwding: '1',
		},
	}];

	if (opt(radio.section, 'disabled') == '1')
		push(ops, { op: 'set', config: 'wireless', section: radio.name, values: { disabled: '0' } });

	return ops;
}

/* ── what the main router hands over ─────────────────────────────────── */

function encryption_of(v) {
	v ??= 'none';

	if (substr(v, 0, 9) == 'sae-mixed')
		return 'sae-mixed';

	if (substr(v, 0, 3) == 'sae')
		return 'sae';

	if (substr(v, 0, 3) == 'psk')
		return 'psk2';

	return 'none';
}

/**
 * The main router's Wi-Fi as a WizardWifi (what `orbo.wizard stage` applies on the node), plus
 * `roaming` (usteer section and the home AP's 802.11r/k/v options) and `mesh` (backhaul radio
 * band, channel and htmode, so the node's radio meets it on the same channel).
 * `cfg` = { wireless, usteer } as uci get_all() returns them.
 */
function wifi_export(cfg) {
	const wireless = cfg?.wireless ?? {};
	const band = {};

	for (let r in sections(wireless, 'wifi-device'))
		if (opt(r, 'band') in BANDS)
			band[r['.name']] = opt(r, 'band');

	const aps = filter(sections(wireless, 'wifi-iface'), (s) => (opt(s, 'mode') ?? 'ap') == 'ap' && band[opt(s, 'device')] != null);
	const networks = [];
	let home = null;

	for (let network in NETWORKS) {
		const mine = filter(aps, (s) => list(s, 'network')[0] == network);

		if (!length(mine))
			continue;

		let main = null;

		for (let s in mine)
			if (band[opt(s, 'device')] != '6g')
				main ??= s;

		main ??= mine[0];

		if (network == 'lan')
			home = main;

		const ssid = opt(main, 'ssid') ?? '';
		const band_ssids = {};

		for (let s in mine)
			if ((opt(s, 'ssid') ?? '') != ssid)
				band_ssids[band[opt(s, 'device')]] = opt(s, 'ssid') ?? '';

		const n = {
			network,
			enabled: length(filter(mine, (s) => opt(s, 'disabled') != '1')) > 0,
			ssid,
			encryption: encryption_of(opt(main, 'encryption')),
			bands: filter(BANDS, (b) => length(filter(mine, (s) => band[opt(s, 'device')] == b)) > 0),
		};

		if (opt(main, 'key'))
			n.key = opt(main, 'key');

		if (length(band_ssids))
			n.band_ssids = band_ssids;

		if (opt(main, 'hidden') == '1')
			n.hidden = true;

		push(networks, n);
	}

	const roaming = { ap: {} };
	const usteer = sections(cfg?.usteer, 'usteer')[0];

	if (usteer)
		roaming.usteer = options(usteer);

	for (let k in ROAM_OPTS)
		if (home?.[k] != null)
			roaming.ap[k] = home[k];

	const out = {
		country: opt(sections(wireless, 'wifi-device')[0], 'country') ?? 'US',
		networks,
		roaming,
	};

	const m = find_mesh(wireless);
	const radio = m ? wireless[m.device] : backhaul_radio(wireless)?.section;

	if (radio && opt(radio, 'band') in BANDS) {
		out.mesh = { band: opt(radio, 'band'), channel: opt(radio, 'channel') ?? 'auto' };

		if (opt(radio, 'htmode'))
			out.mesh.htmode = opt(radio, 'htmode');
	}

	return out;
}

/** The answer to a successful `pair`: everything the node needs, secrets included (TLS only). */
function pair_payload(p, cfg, hostname) {
	return {
		mesh_id: p.mesh_id,
		mesh_key: p.mesh_key ?? '',
		main: { hostname: is_str(hostname) && length(hostname) ? hostname : 'OpenWrt' },
		wifi: wifi_export(cfg),
	};
}

/* ── node side ───────────────────────────────────────────────────────── */

/** Checks `join` arguments: [{ mesh_id, code, backhaul, address? }, null] or [null, fields]. */
function join_args(a) {
	const f = {};
	const mesh_id = a?.mesh_id, code = normalize_code(a?.code);

	if (!is_str(mesh_id) || !length(mesh_id))
		f.mesh_id = 'required';
	else if (length(mesh_id) > 32 || match(mesh_id, /[^\x21-\x7e]/))
		f.mesh_id = 'bad-value';

	if (!is_str(a?.code) || !length(a.code))
		f.code = 'required';
	else if (code == null)
		f.code = 'bad-value';

	if (!(a?.backhaul in ['wireless', 'wired']))
		f.backhaul = is_str(a?.backhaul) && length(a.backhaul) ? 'bad-value' : 'required';

	if (a?.address != null && a.address !== '' && !(is_str(a.address) && match(a.address, IPV4)))
		f.address = 'bad-value';

	if (length(f))
		return [null, f];

	const v = { mesh_id, code, backhaul: a.backhaul };

	if (is_str(a.address) && length(a.address))
		v.address = a.address;

	return [v, null];
}

/**
 * Where the main router may answer, best first: the given address, then the IPv4 default gateways
 * of the node's up interfaces (netifd dump). The node's own addresses are skipped (a node fresh out
 * of the box may use the main router's LAN address itself).
 */
function candidates(dump, hint) {
	const own = {}, out = [];

	for (let i in dump?.interface ?? [])
		for (let a in i['ipv4-address'] ?? [])
			own[a.address] = true;

	const add = (ip) => {
		if (is_str(ip) && match(ip, IPV4) && ip != '0.0.0.0' && !own[ip] && !(ip in out) && length(out) < MAX_CANDIDATES)
			push(out, ip);
	};

	add(hint);

	for (let i in dump?.interface ?? []) {
		if (!i.up)
			continue;

		for (let r in i.route ?? [])
			if (r.target == '0.0.0.0' && +r.mask == 0)
				add(r.nexthop);
	}

	return out;
}

/** JSON-RPC body of the unauthenticated `orbo.mesh pair` call to the main router's /ubus. */
function pair_request(mesh_id, code, node) {
	return sprintf('%J', {
		jsonrpc: '2.0', id: 1, method: 'call',
		params: [ANON_SID, 'orbo.mesh', 'pair', { mesh_id, code, node }],
	});
}

function valid_payload(d) {
	return type(d) == 'object' && is_str(d.mesh_id) && length(d.mesh_id) && is_str(d.mesh_key)
		&& type(d.wifi) == 'object' && type(d.wifi.networks) == 'array';
}

/**
 * Reads the main router's answer (uhttpd /ubus JSON-RPC). Returns { ok: payload },
 * { fields } (the main router refused: same fields as `join` reports) or null (no Orbo
 * pairing endpoint there: try the next address).
 */
function parse_pair_reply(text) {
	let r = null;

	try {
		r = json(text ?? '');
	}
	catch (e) {
		return null;
	}

	const res = r?.result;

	if (type(res) != 'array')
		return null;	// JSON-RPC error: no such object or not granted (not an Orbo main router)

	const d = res[1];
	const e = d?.error;

	if (type(e) == 'object') {
		if (e.kind == 'invalid' && type(e.fields) == 'object') {
			for (let k, v in e.fields)
				if ((k == 'code' && v in ['rejected', 'expired', 'bad-value']) || (k == 'mesh_id' && v == 'not-found'))
					return { fields: { [k]: v } };
		}

		return { fields: { code: 'rejected' } };
	}

	if (res[0] == 0 && valid_payload(d))
		return { ok: d };

	return null;
}

/** The ticket file /var/run/orbo/mesh-join.json read by `orbo.wizard stage`. */
function join_record(payload, address, ticket, now) {
	const rec = {
		mesh_id: payload.mesh_id,
		ticket,
		expires: now + TICKET_SECONDS,
		main: { hostname: payload.main?.hostname ?? 'OpenWrt', address },
		mesh_key: payload.mesh_key,
	};

	if (type(payload.wifi) == 'object')
		rec.wifi = payload.wifi;

	return rec;
}

/** MeshJoin for the UI (no secrets). */
function join_view(rec) {
	const ssids = [];

	for (let n in rec.wifi?.networks ?? [])
		if (is_str(n?.ssid) && length(n.ssid) && !(n.ssid in ssids))
			push(ssids, n.ssid);

	return {
		mesh_id: rec.mesh_id,
		main: { ...rec.main },
		networks: ssids,
		ticket: rec.ticket,
		expires: rec.expires,
	};
}

/* ── scan (node) ─────────────────────────────────────────────────────── */

function band_of_scan(r) {
	const b = r?.band;

	if (b == 2 || b == '2g') return '2g';
	if (b == 5 || b == '5g') return '5g';
	if (b == 6 || b == '6g') return '6g';

	const mhz = +(r?.mhz ?? r?.frequency ?? 0);

	if (mhz > 0)
		return mhz < 3000 ? '2g' : mhz < 5925 ? '5g' : '6g';

	return +(r?.channel ?? 0) > 14 ? '5g' : '2g';
}

/**
 * MeshNetwork[] from `iwinfo scan` results (one array per radio): mesh points whose mesh id starts
 * with `orbo-`, merged by mesh id (strongest kept), strongest first.
 */
function scan_results(scans) {
	const best = {};

	for (let list_ in scans ?? [])
		for (let r in list_ ?? []) {
			if (!match(r?.mode ?? '', /mesh/i) || !is_orbo_mesh(r?.ssid))
				continue;

			const signal = +(r.signal ?? -100);
			const qmax = +(r.quality_max ?? 70) || 70;
			const quality = min(100, max(0, int(+(r.quality ?? 0) * 100.0 / qmax + 0.5)));
			const host = hostname_of(r.ssid);
			const n = {
				mesh_id: r.ssid,
				name: `${host ?? 'Orbo'} mesh`,
				main: { hostname: host ?? 'orbo' },
				band: band_of_scan(r),
				signal,
				quality,
			};

			if (best[r.ssid] == null || signal > best[r.ssid].signal)
				best[r.ssid] = n;
		}

	return sort(values(best), (a, b) => b.signal - a.signal || (a.mesh_id < b.mesh_id ? -1 : 1));
}

/* ── wpad-mesh detection ─────────────────────────────────────────────── */

/** True when the apk database (text) lists a wpad / wpa_supplicant build with 802.11s support. */
function has_mesh_support(installed) {
	for (let line in split(installed ?? '', '\n'))
		if (match(line, /^P:(wpad-(mesh-)?(mbedtls|openssl|wolfssl)|wpa-supplicant-(mesh-)?(mbedtls|openssl|wolfssl))$/))
			return true;

	return false;
}

export {
	PAIRING_SECONDS, TICKET_SECONDS, MAX_FAILURES, RETRY_GAP, MESH_PREFIX, MESH_IFACE, LABEL,
	PAIR_PORT, ANON_SID, KEY_LEN,
	code_from, token_from, hex_of, normalize_code, code_equal,
	new_pairing, pairing_state, view, sanitize_node, attempt, attempt_fields,
	mesh_id_for, is_orbo_mesh, hostname_of, find_mesh, backhaul_radio, mesh_ops,
	wifi_export, pair_payload,
	join_args, candidates, pair_request, parse_pair_reply, join_record, join_view,
	scan_results, has_mesh_support
};
