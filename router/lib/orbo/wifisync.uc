// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Pure logic of `orbo.wifisync` (#354, router/ucode/orbo-wifisync.uc, router/libexec/orbo-wifisync):
// access points and satellites follow the main router's Wi-Fi settings.
//
//   main router   makes a code per access point, with a random 256-bit key of its own, and answers `pull`
//   access point  asks once a minute (cron) with that key and applies what changed through safe apply
//
// `pull` is open to rpcd's `unauthenticated` group, over plain HTTP on the LAN, and its answer holds Wi-Fi
// passwords. So, with K the access point's key and H = HMAC-SHA256:
//
//   request  { id, nonce, body, data, mac }   mac = H(K, "req" id nonce |body| body data): nothing is
//            answered without it. `data` (#355): the access point's Wi-Fi devices, encrypted like the reply
//            with S = H(K, "sta" id nonce), the access point's nonce being random. It also carries what the
//            channel plan (#356, orbo.chanplan) asked for: this access point's radios, how an order went.
//            The body is readable (state, the settings' fingerprint, the last token); it holds no secret:
//            the fingerprint is H(K, "rev" SHA256(settings)), so a password cannot be guessed from it.
//   reply    { nonce, data, mac }       data = JSON xor keystream, then mac = H(K, "rep" id nonces data).
//            keystream block i = SHA256(S | i), S = H(K, "key" id nonces): a new S per reply, since the
//            main router's nonce is random. The access point's nonce is in the mac: an old reply is refused.
//   token    random, in each reply, sent back in the next request: the main router believes what a request
//            says about the access point only with the current token, so a replayed request changes nothing.
//
// No I/O: the callers pass the random bytes. Installed as /usr/share/ucode/orbo/wifisync.uc.

'use strict';

import * as U from 'orbo.uciops';
import * as W from 'orbo.wifipass'; // Wi-Fi passwords (#392)
import { aps_of, is_client, side_of } from 'orbo.mesh';
import { sha256 } from 'orbo.accounts';

/** Keys, names and the last settings received: root only (0600), kept by sysupgrade like the rest of /etc/orbo. */
const FILE = '/etc/orbo/wifisync.json';
/** What was seen last, in RAM. */
const RUN = '/var/run/orbo/wifisync.json';

const PREFIX = 'ORBOW1-';
const MAX_PEERS = 32;
const MAX_BODY = 512;
const MAX_DATA = 16384;

const BANDS = ['2g', '5g', '6g'];
const NETS = ['lan', 'guest', 'iot'];
const ENC = ['sae-mixed', 'sae', 'psk2', 'none'];

const LABEL = 'Wi-Fi from the main router';

/** What an access point says about itself. */
const STATES = ['ok', 'pending', 'failed'];

function is_str(v, lo, hi) {
	return type(v) == 'string' && length(v) >= lo && length(v) <= hi;
}

function is_hex(v, n) {
	return type(v) == 'string' && length(v) == n && match(v, /^[0-9a-f]+$/) != null;
}

/* ── HMAC-SHA256 and the two messages ────────────────────────────────── */

function xor(a, b) {
	const out = [];

	for (let i = 0; i < length(a); i++)
		push(out, chr(ord(a, i) ^ ord(b, i)));

	return join('', out);
}

/** A byte string of `n` times byte `c`. */
function fill(c, n) {
	let out = '';

	for (let i = 0; i < n; i++)
		out += chr(c);

	return out;
}

const IPAD = fill(0x36, 64), OPAD = fill(0x5c, 64), ZERO = fill(0, 64);

/** HMAC-SHA256 as a 32-byte string. */
function hmac(key, msg) {
	if (length(key) > 64)
		key = sha256(key);

	key += substr(ZERO, 0, 64 - length(key));

	return sha256(xor(key, OPAD) + sha256(xor(key, IPAD) + msg));
}

/** Compares two strings in a time that does not depend on where they differ. */
function same(a, b) {
	if (type(a) != 'string' || type(b) != 'string' || length(a) != length(b))
		return false;

	let d = 0;

	for (let i = 0; i < length(a); i++)
		d |= ord(a, i) ^ ord(b, i);

	return d == 0;
}

/** H(K, kind, parts…): every part but the last has a fixed length, so the parts cannot shift. */
function tag(key, kind, parts) {
	return hmac(hexdec(key), `orbo-wifisync-1 ${kind}\n` + join('', parts));
}

function crypt(secret, data) {
	const out = [];

	for (let i = 0, n = 0; i < length(data); i += 32, n++)
		push(out, xor(substr(data, i, 32), sha256(secret + chr((n >> 24) & 255, (n >> 16) & 255, (n >> 8) & 255, n & 255))));

	return join('', out);
}

/** The parts of a request its mac covers; the body's length keeps it apart from the data. */
const request_parts = (id, nonce, body, data) => [id, nonce, sprintf('%08x', length(body)), body, data];

/**
 * The access point's request. `nonce`: 32 hex digits, random; `body`: { state, rev?, token? }; `devices`
 * (#355): its Wi-Fi devices (pack_devices), none when absent.
 */
function seal_request(link, nonce, body, devices) {
	const text = sprintf('%J', body);
	const data = devices ? crypt(tag(link.key, 'sta', [link.id, nonce]), sprintf('%J', devices)) : '';

	return { id: link.id, nonce, body: text, data: hexenc(data), mac: hexenc(tag(link.key, 'req', request_parts(link.id, nonce, text, data))) };
}

/* ── Wi-Fi devices of an access point (#355) ─────────────────────────── */

const MAX_STATIONS = 64;

/** Stations (orbo.wifiquality stations_of) as sent: [[mac, band, name, dBm, rx, tx, idle ms]], the latest heard first. */
function pack_devices(stations) {
	return map(slice(sort([...stations], (a, b) => a.idle - b.idle), 0, MAX_STATIONS),
		(s) => [s.mac, s.band, s.ssid, s.signal, s.rx, s.tx, s.idle]);
}

/** The other way round, only what is well formed. */
function unpack_devices(list) {
	const out = [];

	for (let s in type(list) == 'array' ? slice(list, 0, MAX_STATIONS) : []) {
		if (type(s) != 'array' || type(s[0]) != 'string' || !match(s[0], /^[0-9A-F]{2}(:[0-9A-F]{2}){5}$/) ||
		    !(s[1] in BANDS) || !is_str(s[2], 1, 32) || length(filter(slice(s, 3, 7), (n) => type(n) != 'int')) || length(s) != 7)
			continue;

		push(out, { mac: s[0], band: s[1], ssid: s[2], signal: s[3], rx: s[4], tx: s[5], idle: s[6] });
	}

	return out;
}

/**
 * What goes in a request's `data`: the Wi-Fi devices alone, or with what the channel plan (#356) adds:
 * { s: devices, r?: report, o?: order result }, and access point updates (#394): u?: version and update. That form only answers a main router that asked, so one with
 * an earlier Orbo never gets it. The devices are left out when all of it would be too long.
 */
function pack(devices, extra) {
	if (!extra)
		return devices;

	const out = {
		s: devices ?? [],
		...(extra.report ? { r: extra.report } : {}), ...(extra.order ? { o: extra.order } : {}),
		...(extra.update ? { u: extra.update } : {}), // access point updates (#394)
	};

	if (length(sprintf('%J', out)) > MAX_DATA)
		out.s = [];

	return out;
}

/** Main router: the request's body, or null (malformed, or not made with this key). */
function open_request(key, args) {
	if (!is_hex(args?.id, 16) || !is_hex(args?.nonce, 32) || !is_str(args?.body, 2, MAX_BODY) || !is_hex(args?.mac, 64))
		return null;

	const hex = args.data ?? '';

	if (type(hex) != 'string' || length(hex) > 2 * MAX_DATA || length(hex) % 2 || (length(hex) && !is_hex(hex, length(hex))))
		return null;

	const data = length(hex) ? hexdec(hex) : '';

	if (!same(hexenc(tag(key, 'req', request_parts(args.id, args.nonce, args.body, data))), args.mac))
		return null;

	let b = null, devices = null, extra = {};

	try {
		b = json(args.body);

		if (length(data)) {
			const d = json(crypt(tag(key, 'sta', [args.id, args.nonce]), data)), o = type(d) == 'object';

			devices = unpack_devices(o ? d.s : d);

			// channel plan (#356): checked by orbo.chanplan heard_from.
			if (o && type(d.r) == 'object')
				extra.report = d.r;

			if (o && type(d.o) == 'object')
				extra.order = d.o;

			// access point updates (#394): checked by orbo.apupdate clean.
			if (o && type(d.u) == 'object')
				extra.update = d.u;
		}
	}
	catch (e) {
		b = null;
	}

	if (type(b) != 'object' || !(b.state in STATES))
		return null;

	return {
		state: b.state,
		rev: is_hex(b.rev, 32) ? b.rev : null,
		token: is_hex(b.token, 32) ? b.token : null,
		...(devices ? { devices } : {}),
		...extra,
	};
}

/** Main router: the encrypted reply to request `args`. `nonce`: 32 hex digits, random. */
function seal_reply(key, args, nonce, reply) {
	const head = [args.id, args.nonce, nonce];
	const data = crypt(tag(key, 'key', head), sprintf('%J', reply));

	return { nonce, data: hexenc(data), mac: hexenc(tag(key, 'rep', [...head, data])) };
}

/** Access point: what the main router answered to `req`, or null (not from it, or not to this request). */
function open_reply(link, req, rep) {
	if (!is_hex(rep?.nonce, 32) || type(rep?.data) != 'string' || length(rep.data) % 2 ||
	    !is_hex(rep.data, min(length(rep.data), 2 * MAX_DATA)) || !is_hex(rep?.mac, 64))
		return null;

	const head = [req.id, req.nonce, rep.nonce], data = hexdec(rep.data);

	if (!same(hexenc(tag(link.key, 'rep', [...head, data])), rep.mac))
		return null;

	try {
		const r = json(crypt(tag(link.key, 'key', head), data));

		return type(r) == 'object' ? r : null;
	}
	catch (e) {
		return null;
	}
}

/** SHA-256 of settings (once, for every access point's rev_of). Never sent: a password could be guessed from it. */
function digest_of(settings) {
	return sha256(sprintf('%J', settings));
}

/** The fingerprint of settings for one access point: 32 hex digits. */
function rev_of(key, digest) {
	return substr(hexenc(tag(key, 'rev', [digest])), 0, 32);
}

/* ── the code ────────────────────────────────────────────────────────── */

function b64url(s) {
	return replace(replace(replace(b64enc(s), '+', '-'), '/', '_'), /=+$/, '');
}

function b64url_dec(s) {
	s = replace(replace(s, '-', '+'), '_', '/');

	while (length(s) % 4)
		s += '=';

	return b64dec(s);
}

/** `ORBOW1-` + base64url of { v, i: id, k: key, a: LAN address, p: HTTP port, q: HTTPS port, h: hostname }. */
function encode_code(link) {
	return PREFIX + b64url(sprintf('%J', { v: 1, i: link.id, k: link.key, a: link.address, p: link.http, q: link.https, h: link.name }));
}

/** A code → { id, key, address, http?, https?, name? }, or null. */
function decode_code(code) {
	if (type(code) != 'string')
		return null;

	code = trim(code);

	if (substr(code, 0, length(PREFIX)) != PREFIX || length(code) > 512)
		return null;

	let p = null;

	try {
		p = json(b64url_dec(substr(code, length(PREFIX))) ?? 'null');
	}
	catch (e) {
		p = null;
	}

	const port = (n) => type(n) == 'int' && n > 0 && n < 65536;

	if (type(p) != 'object' || p.v != 1 || !is_hex(p.i, 16) || !is_hex(p.k, 64) || !U.is_ipv4(p.a) || !(port(p.p) || port(p.q)))
		return null;

	const out = { id: p.i, key: p.k, address: p.a };

	if (port(p.p))
		out.http = p.p;

	if (port(p.q))
		out.https = p.q;

	if (is_str(p.h, 1, 64))
		out.name = p.h;

	return out;
}

/**
 * Where to ask, in order: the address of the code, then the gateway the access point got from its lease
 * (the main router's LAN address may change). Plain HTTP first; HTTPS when HTTP is redirected to it.
 * The reply's mac proves who answered, so the certificate is not checked.
 */
function urls(link, gateway) {
	const out = [];

	for (let a in [link.address, gateway]) {
		if (!U.is_ipv4(a))
			continue;

		for (let u in [link.http ? `http://${a}:${link.http}/ubus` : null, link.https ? `https://${a}:${link.https}/ubus` : null])
			if (u && !(u in out))
				push(out, u);
	}

	return out;
}

/* ── the settings ────────────────────────────────────────────────────── */

/** Whether a network's name, encryption and password can be set as they are. */
function valid_wifi(v) {
	if (type(v.on) != 'bool' || !is_str(v.s, 1, 32) || match(v.s, /[[:cntrl:]]/) || !(v.e in ENC))
		return false;

	return v.e == 'none' || (is_str(v.p, 8, 64) && !match(v.p, /[[:cntrl:]]/));
}

/**
 * The main router's Wi-Fi as sent: { v: 1, b: [its bands], n: { <net>: { <band>: W } } }, W =
 * { on, s (name), e (encryption), p? (password), h? (hidden), r? (802.11r), k? (802.11k), w? (802.11v) },
 * or { x: 1 } for what Orbo does not set (another security type, an odd password): left alone there. The first access
 * point of each network on each band; a radio turned off counts as off.
 * `u` (#392), only when there are some: { <net>: [[id, network it leads to, password]] }, from the file those
 * access points name; `load(path)` reads it. An access point with an earlier Orbo ignores it.
 */
function settings_of(cfg, load) {
	const out = { v: 1, b: [], n: {} };

	for (let r in U.sections(cfg, 'wireless', 'wifi-device')) {
		const b = U.opt(r, 'band');

		if (b in BANDS && !(b in out.b))
			push(out.b, b);
	}

	for (let net in NETS) {
		const w = {}, files = {};

		for (let s in aps_of(cfg, net)) {
			const r = cfg.wireless?.[U.opt(s, 'device')], b = U.opt(r, 'band');

			if (!(b in BANDS))
				continue;

			const e = U.opt(s, 'encryption') ?? 'none';
			const on = U.opt(s, 'disabled') != '1' && U.opt(r, 'disabled') != '1';

			// Several on one band: the first that is on.
			if (w[b] != null && (w[b].x || w[b].on || !on))
				continue;

			const v = { on, s: U.opt(s, 'ssid') ?? '', e };

			if (e != 'none')
				v.p = U.opt(s, 'key') ?? '';

			delete files[b];

			if (!valid_wifi(v)) {
				w[b] = { x: 1 };
				continue;
			}

			if (e == 'psk2' && W.file_of(s))
				files[b] = W.file_of(s);

			if (U.opt(s, 'hidden') == '1')
				v.h = true;

			for (let o, k in { ieee80211r: 'r', ieee80211k: 'k', bss_transition: 'w' })
				if (U.opt(s, o) == '1')
					v[k] = true;

			w[b] = v;
		}

		if (length(w))
			out.n[net] = w;

		// Wi-Fi passwords (#392)
		const file = values(files)[0], list = file && load ? W.pack(W.parse(load(file))) : [];

		if (length(list)) {
			out.u ??= {};
			out.u[net] = list;
		}
	}

	return out;
}

/** Whether settings received can be applied as they are. */
function valid_settings(d) {
	if (type(d) != 'object' || d.v != 1 || type(d.n) != 'object' || type(d.b) != 'array' ||
	    length(filter(d.b, (b) => !(b in BANDS))))
		return false;

	for (let net, w in d.n) {
		if (!(net in NETS) || type(w) != 'object')
			return false;

		for (let b, v in w) {
			if (!(b in BANDS) || type(v) != 'object')
				return false;

			if (!v.x && !valid_wifi(v))
				return false;
		}
	}

	// Wi-Fi passwords (#392)
	if (d.u != null && type(d.u) != 'object')
		return false;

	for (let net, list in d.u ?? {})
		if (!(net in NETS) || !W.valid_pack(list))
			return false;

	return true;
}

/**
 * What `band` gets of a network's settings `w`: its own; on a band the main router has no radio for, the
 * nearest one's (WPA3 on 6 GHz, where an open network is not allowed). Null: off.
 */
function pick(w, bands, band) {
	if (w[band])
		return w[band];

	if (band in bands)
		return null;

	for (let b in (band == '2g' ? ['5g', '6g'] : band == '5g' ? ['2g', '6g'] : ['5g', '2g'])) {
		if (!w[b])
			continue;

		if (band != '6g' || w[b].x)
			return w[b];

		return w[b].e == 'none' ? null : { ...w[b], e: 'sae' };
	}

	return null;
}

/** The roaming options of W on this device: 802.11r and v only when its wpad has them (else hostapd stops). */
function roaming(v, wpad) {
	const r = v.r && v.e != 'none' && wpad?.ft;

	return {
		ieee80211r: r ? '1' : '',
		ft_over_ds: r ? '0' : '',
		ft_psk_generate_local: r && v.e == 'psk2' ? '1' : '',
		ieee80211k: v.k ? '1' : '',
		bss_transition: v.w && wpad?.wnm ? '1' : '',
	};
}

/**
 * Ops that give this access point or satellite the settings `d`: the first access point of each network on
 * each radio (added where a radio has none). Home always, when the main router has one; Guest and Smart
 * home only where the cable brings them (orbo.mesh side_of). Channels, power, the mesh link and other
 * networks of this device are left alone. `wpad`: orbo.mesh features.
 * `pw` (#392): { caps: orbo.wifipass capable(), file(current, text): the path of a file with `text`, `current`
 * when it has it already }; without it the passwords per device are left as they are. Those that lead to a
 * network this device does not have are left out.
 */
function sync_ops(b, d, wpad, pw) {
	const here = ['lan', ...side_of(b.cfg)];

	for (let net in here) {
		const w = d.n[net];
		const list = W.unpack(d.u?.[net], net, here), away = filter(here, (n) => length(filter(list, (e) => e.to == n)));
		const with_pw = [];

		// A main router without Home Wi-Fi: nothing to follow. Never a reason to turn this one's off.
		if (net == 'lan' && w == null)
			continue;

		for (let r in U.sections(b.cfg, 'wireless', 'wifi-device')) {
			const radio = r['.name'], band = U.opt(r, 'band');

			if (!(band in BANDS))
				continue;

			const v = pick(w ?? {}, d.b, band);
			const ap = filter(aps_of(b.cfg, net), (s) => U.opt(s, 'device') == radio)[0]?.['.name'];

			if (v?.x)
				continue;

			if (!v?.on) {
				if (ap)
					b.set('wireless', ap, { disabled: '1' });

				continue;
			}

			const o = {
				ssid: v.s, encryption: v.e, key: v.e == 'none' ? '' : v.p, hidden: v.h ? '1' : '', disabled: '',
				...roaming(v, wpad),
			};

			// Wi-Fi passwords (#392)
			const psk = v.e == 'psk2' && band != '6g' && length(list), cur = W.file_of(b.cfg.wireless[ap]);

			if (pw && (psk || cur))
				o.wpa_psk_file = psk ? pw.file(cur, W.format(list)) : '';

			if (psk && length(away))
				for (let k, x in W.NO_FT)
					o[k] = x;

			if (ap)
				b.set('wireless', ap, o);
			else
				b.ensure('wireless', 'wifi-iface', b.has('wireless', `${net}_${band}`) ? `orbo_${net}_${radio}` : `${net}_${band}`,
					{ device: radio, mode: 'ap', network: net, isolate: net == 'lan' ? '' : '1', ...o });

			b.set('wireless', radio, { disabled: '' });

			if (pw && psk)
				push(with_pw, { name: ap ?? (b.cfg.wireless[`${net}_${band}`] ? `orbo_${net}_${radio}` : `${net}_${band}`), radio });
		}

		if (length(with_pw))
			W.vlan_ops(b, with_pw, away, pw.caps);
	}
}

/** Networks of the main router with a security type or a password that is not sent. */
function unsupported(d) {
	return filter(keys(d.n), (net) => length(filter(values(d.n[net]), (v) => v.x)) > 0);
}

/* ── main router ─────────────────────────────────────────────────────── */

/** The name of an access point as typed: trimmed, or null. */
function clean_name(v) {
	v = type(v) == 'string' ? trim(v) : '';

	return is_str(v, 1, 64) && !match(v, /[[:cntrl:]]/) ? v : null;
}

/** Field errors of `addPeer`, or null. */
function add_errors(cfg, store, name) {
	const e = {};

	if (is_client(cfg))
		e.role = 'not-allowed';

	if (clean_name(name) == null)
		e.name = length(trim(`${name ?? ''}`)) ? 'bad-value' : 'required';
	else if (length(filter(values(store?.peers ?? {}), (p) => p.name == clean_name(name))))
		e.name = 'exists';

	if (length(store?.peers ?? {}) >= MAX_PEERS)
		e.peers = 'too-many';

	if (!settings_of(cfg).n.lan)
		e.wifi = 'not-found';

	return length(e) ? e : null;
}

/**
 * Answers a pull of `peer` and records what it says. `seen`: what is known of it ({ token, at, rev,
 * state }), updated. `waiting`: a change is waiting for Keep here, so nothing is sent: it may be undone.
 * `accept(body)` is called only when what the request says can be believed (the current token).
 * Returns the reply: { token, wait } | { token, rev, wifi? }.
 */
function answer(key, body, seen, settings, waiting, now, new_token, accept) {
	const fresh = seen.token != null && body.token == seen.token;

	if (fresh) {
		seen.at = now;
		seen.rev = body.rev;
		seen.state = body.state;
		delete seen.token;
	}

	if (fresh && accept)
		accept(body);

	seen.token ??= new_token;

	if (waiting)
		return { token: seen.token, wait: true };

	const rev = rev_of(key, digest_of(settings)), out = { token: seen.token, rev };

	if (body.rev != rev)
		out.wifi = settings;

	return out;
}

/** Seconds without news before an access point is shown as away (it asks every minute). */
const AWAY = 180;

/**
 * An access point as `status` shows it: { id, name, added, seen?, state }: `never` (its code was not used
 * yet, or nothing heard since this router started), `away`, `ok` (up to date), `pending` or `failed`.
 */
function peer_view(id, p, seen, digest, now) {
	const out = { id, name: p.name, added: p.added, state: 'never' };

	if (seen?.at == null)
		return out;

	out.seen = seen.at;
	out.state = now - seen.at > AWAY ? 'away'
		: seen.state == 'failed' ? 'failed'
		: seen.state == 'ok' && seen.rev == rev_of(p.key, digest) ? 'ok' : 'pending';

	return out;
}

/* ── access point ────────────────────────────────────────────────────── */

/** After a change that did not hold: tried again after 10 minutes, then an hour, then once a day. */
const RETRY = [600, 3600, 86400];

/** Whether settings `rev` may be tried at monotonic time `now`, `run` being the state in RAM. */
function may_try(run, rev, now) {
	return run?.failed?.rev != rev || now >= run.failed.until;
}

function note_failure(run, rev, now) {
	const n = run.failed?.rev == rev ? run.failed.n + 1 : 1;

	run.failed = { rev, n, until: now + RETRY[min(n, length(RETRY)) - 1] };
}

/** Field errors of `join`, or null. */
function join_errors(cfg, code) {
	const e = {};

	if (!is_client(cfg))
		e.role = 'not-allowed';

	if (!is_str(code, 1, 4096) || !length(trim(code)))
		e.code = 'required';
	else if (!decode_code(code))
		e.code = 'bad-value';

	return length(e) ? e : null;
}

/** The access point's side of `status`: { main?, address, state, synced?, checked?, error? }. */
function link_view(link, run) {
	const out = { address: link.address, state: run?.state ?? 'pending' };

	if (link.name)
		out.main = link.name;

	for (let k in ['synced', 'checked', 'error'])
		if (run?.[k] != null)
			out[k] = run[k];

	return out;
}

export {
	FILE, RUN, LABEL, MAX_PEERS, AWAY,
	hmac, same, crypt, pack, pack_devices, unpack_devices, seal_request, open_request, seal_reply, open_reply, digest_of, rev_of,
	encode_code, decode_code, urls,
	settings_of, valid_settings, pick, sync_ops, unsupported,
	clean_name, add_errors, answer, peer_view,
	may_try, note_failure, join_errors, link_view
};
