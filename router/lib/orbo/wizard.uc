// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Pure logic of the setup wizard (rpcd plugin router/ucode/orbo-wizard.uc, docs/api.md › orbo.wizard):
// read a WizardPlan back from the config (`defaults`), validate a plan into WizardIssues mapped to
// wizard steps (`validate`), and turn a valid plan into `orbo.apply` change ops across network,
// wireless, dhcp, firewall, mwan3, system and orbo (`stage`). Also the `restore` ops and small
// parsers for `status`. Mirrors ui/src/mock/wizard.ts; the port-role translation lives in
// orbo.ports (shared with the `orbo.ports` plugin, #25).
// No I/O and no native modules, so router/tests/unit/ runs it with a plain ucode.
// Installed as /usr/share/ucode/orbo/wizard.uc, imported as 'orbo.wizard'.

'use strict';

import * as U from 'orbo.uciops';
import { fit } from 'orbo.wifipass'; // Wi-Fi passwords (#392): their network stays WPA2
import * as K from 'orbo.packages';	// router packages (#403)
import * as DNS from 'orbo.dns';	// dns (#56)
import * as P from 'orbo.ports';
import * as W from 'orbo.wan';
import * as M from 'orbo.mesh';	// mesh (#250)
import * as S from 'orbo.switchmode';	// switch mode (#401)

const LABEL = 'Setup wizard';
const RESTORE_LABEL = 'Restore from backup';
const UI_PORT = 8888;

const STEPS = ['welcome', 'admin', 'ports', 'internet', 'lan', 'wifi', 'system', 'review'];
const BANDS = ['2g', '5g', '6g'];
const ENCRYPTIONS = ['sae-mixed', 'sae', 'psk2', 'none'];
const NETWORKS = ['lan', 'guest', 'iot'];
const IFACE_PREFIX = { lan: 'home', guest: 'guest', iot: 'iot' };
const ENCRYPTED_DNS = ['127.0.0.1#5053', '127.0.0.1#5054'];

/** Configs `stage` and `restore` write (the `uci` write scope of the ACL). */
const CONFIGS = ['dhcp', 'firewall', 'mwan3', 'network', 'orbo', 'system', 'wireless'];

const PASSWORD_MIN = 10;

const HOSTNAME = /^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?$/;
const DOMAIN = /^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)*$/;
const SSH_KEY = /^(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp(256|384|521)|sk-ssh-ed25519@openssh\.com|sk-ecdsa-sha2-nistp256@openssh\.com) [A-Za-z0-9+\/]+={0,3}( [^\r\n]*)?$/;

/* ── small helpers ───────────────────────────────────────────────────── */

const STEP_OF = { admin: 'admin', ports: 'ports', internet: 'internet', lan: 'lan', wifi: 'wifi', system: 'system' };

function step_of(field) {
	return STEP_OF[split(field, '.')[0]] ?? 'review';
}

function issue(field, code, params) {
	const i = { step: step_of(field), field, code };

	if (params != null)
		i.params = params;

	return i;
}

/** A UCI key rejected by the staging engine (`config.section…`), mapped to a step by its config. */
function uci_issue(key, code) {
	const config = split(key, '.')[0];
	const step = { wireless: 'wifi', dhcp: 'lan', network: 'lan', mwan3: 'internet', system: 'system', orbo: 'system' }[config] ?? 'review';

	return { step, field: key, code };
}

/** `invalid` fields of `stage`: plan path → code. */
function fields_of(issues) {
	const f = {};

	for (let i in issues)
		f[i.field] ??= i.code;

	return f;
}

/** Fields of a refused `orbo.apply stage` ("ops.3.section": "not-found") as UCI keys of our ops. */
function op_fields(ops, fields) {
	const out = {};

	for (let k, code in fields ?? {}) {
		const m = match(k, /^ops\.([0-9]+)/);
		const op = m ? ops[+m[1]] : null;

		if (op)
			out[join('.', filter([op.config, op.section ?? op.name], (x) => x != null))] = code;
		else
			out[k] = code;
	}

	return out;
}

function is_int(v, lo, hi) {
	return type(v) == 'int' && v >= lo && v <= hi;
}

function is_str(v) {
	return type(v) == 'string';
}

function arr(v) {
	return type(v) == 'array' ? v : [];
}

/** Characters of a UTF-8 string (continuation bytes not counted). */
function chars(s) {
	let n = 0;

	for (let i = 0; i < length(s); i++)
		if ((ord(s, i) & 0xc0) != 0x80)
			n++;

	return n;
}

function has_newline(s) {
	return index(s, '\n') >= 0 || index(s, '\r') >= 0;
}

function tz_of(zones, name) {
	for (let z in zones ?? [])
		if (z[0] == name)
			return z[1];

	return null;
}

/** `dhcp.*.leasetime` ("12h", "1d", "3600") in whole hours, 1–168. */
function lease_hours(v) {
	const m = match(v ?? '', /^([0-9]+)([smhdw]?)$/);

	if (!m)
		return 12;

	const secs = +m[1] * { '': 1, s: 1, m: 60, h: 3600, d: 86400, w: 604800 }[m[2]];

	return max(1, min(168, int(secs / 3600)));
}

function encryption_of(v) {
	v ??= 'none';

	if (substr(v, 0, 9) == 'sae-mixed')
		return 'sae-mixed';

	if (substr(v, 0, 3) == 'sae')
		return 'sae';

	if (substr(v, 0, 4) == 'psk2' || substr(v, 0, 9) == 'psk-mixed' || substr(v, 0, 3) == 'psk')
		return 'psk2';

	return 'none';
}

function proto_of(v) {
	return { dhcp: 'dhcp', pppoe: 'pppoe', static: 'static', modemmanager: 'modem' }[v ?? 'dhcp'] ?? 'dhcp';
}

/** Radios with a known band: [{ radio, band }], in file order. */
function radios_of(cfg) {
	const out = [];

	for (let s in U.sections(cfg, 'wireless', 'wifi-device'))
		if (U.opt(s, 'band') in BANDS)
			push(out, { radio: s['.name'], band: U.opt(s, 'band') });

	return out;
}

/** The radio serving each band (the first one when a board has two on one band). */
function radio_per_band(cfg) {
	const out = {};

	for (let r in radios_of(cfg))
		out[r.band] ??= r.radio;

	return out;
}

function network_of(s) {
	return U.list(s, 'network')[0];
}

/* ── status ──────────────────────────────────────────────────────────── */

/** root has a password in /etc/shadow (text). */
function password_set(shadow) {
	for (let line in split(shadow ?? '', '\n')) {
		const f = split(line, ':');

		if (f[0] == 'root')
			return length(f[1] ?? '') > 0 && !(substr(f[1], 0, 1) in ['!', '*']);
	}

	return false;
}

/** `configured`: orbo.main.configured = 1, or a root password exists and the wizard never ran. */
function configured(main, has_password) {
	const c = U.opt(main, 'configured');

	if (c != null)
		return c == '1';

	return !!has_password && U.opt(main, 'finished_at') == null;
}

/**
 * Radios from `network.wireless status`, falling back to the config's `band`: [{ radio, band }], with
 * `ap_sta` when `caps` ({ radio0: true }) knows whether the radio can be a client and an access point at once.
 */
function status_radios(wstatus, cfg, caps) {
	let out = [];

	for (let name in sort(keys(wstatus ?? {}))) {
		const band = wstatus[name]?.config?.band ?? U.opt(cfg?.wireless?.[name], 'band');

		if (band in BANDS)
			push(out, { radio: name, band });
	}

	if (!length(keys(wstatus ?? {})))
		out = radios_of(cfg);

	for (let r in out)
		if (type(caps?.[r.radio]) == 'bool')
			r.ap_sta = caps[r.radio];

	return out;
}

/**
 * The upstream Wi-Fi radio of a plan that cannot also serve an access point (`caps[radio] === false`),
 * as { radio, band } when the wizard's access points of that band go on it; else null.
 */
function wwan_blocked(cfg, inet, caps) {
	const radio = type(inet) == 'object' && type(inet.wwan) == 'object' && (inet.mode == 'wwan' || inet.wwan.backup) ? inet.wwan.radio : null;

	if (!is_str(radio) || caps?.[radio] !== false)
		return null;

	for (let band, r in radio_per_band(cfg))
		if (r == radio)
			return { radio, band };

	return null;
}

/**
 * Whether a radio can join an upstream Wi-Fi (station) and serve an access point at the same time, from
 * nl80211 `interface_combinations` ([{ limits: [{ types: { managed, ap }, max }], maxnum }]). No
 * combinations: the driver runs one interface at a time.
 */
function ap_sta_of_combos(combos) {
	for (let c in arr(combos)) {
		if (type(c) != 'object' || (c.maxnum ?? 0) < 2)
			continue;

		const limits = filter(arr(c.limits), (l) => type(l) == 'object' && (l.max ?? 0) >= 1);

		for (let a in limits)
			for (let b in limits)
				if (a.types?.managed && b.types?.ap && (a != b || a.max >= 2))
					return true;
	}

	return false;
}

/** `ap_sta_of_combos` from the text of `iw phy <phy> info`; null when it is not that output. */
function ap_sta_of_iw(text) {
	if (!is_str(text) || index(text, 'Wiphy ') < 0)
		return null;

	const lines = split(text, '\n');
	let i = 0;

	while (i < length(lines) && index(lines[i], 'valid interface combinations:') < 0)
		i++;

	let body = '';

	for (let j = i + 1; j < length(lines) && substr(lines[j], 0, 2) == '\t\t'; j++)
		body += ' ' + trim(lines[j]);

	const combos = [];

	for (let part in slice(split(body, '* '), 1)) {
		const limits = [];

		for (let m in match(part, /#\{([^}]*)\} <= ([0-9]+)/g) ?? []) {
			const types = {};

			for (let name in split(m[1], ','))
				types[{ managed: 'managed', AP: 'ap' }[trim(name)] ?? trim(name)] = true;

			push(limits, { types, max: +m[2] });
		}

		const total = match(part, /total <= ([0-9]+)/);

		push(combos, { limits, maxnum: total ? +total[1] : 0 });
	}

	return ap_sta_of_combos(combos);
}

/** `sw`: switch mode (#401) is on or proposed: no Internet and home network steps. */
function steps_of(radios, sw) {
	if (sw)
		return filter(STEPS, (s) => !(s in ['internet', 'lan']) && (s != 'wifi' || length(radios)));

	return length(radios) ? [...STEPS] : filter(STEPS, (s) => s != 'wifi');
}

/* ── plan from the config (`defaults`) ──────────────────────────────── */

function uplink_of(cfg, id) {
	const s = cfg?.network?.[id];
	const name = U.opt(cfg?.orbo?.[id], 'name');
	const proto = proto_of(U.opt(s, 'proto'));
	const u = { interface: id, proto };

	if (name)
		u.name = name;

	if (proto == 'pppoe') {
		u.pppoe = { username: U.opt(s, 'username') ?? '', password: U.opt(s, 'password') ?? '' };

		const m = match(U.opt(s, 'device') ?? '', /\.([0-9]+)$/);

		if (m)
			u.pppoe.vlan = +m[1];
	}
	else if (proto == 'static') {
		const c = U.iface_cidr(s);

		u.static = {
			address: c?.address ?? '',
			mask: c?.mask ?? 24,
			gateway: U.opt(s, 'gateway') ?? '',
			dns: U.list(s, 'dns'),
		};
	}
	else if (proto == 'modem') {
		u.modem = { device: U.opt(s, 'device') ?? '', apn: U.opt(s, 'apn') ?? '' };

		for (let k, o in { pin: 'pincode', username: 'username', password: 'password' })
			if (U.opt(s, o) != null)
				u.modem[k] = U.opt(s, o);
	}

	return u;
}

/** mesh (#250): the plan makes this router a satellite of another Orbo router. */
function satellite_plan(inet) {
	return type(inet) == 'object' && inet.mode == 'satellite' && type(inet.satellite) == 'object';
}

/** access point mode (#345): the plan makes this router an access point behind another router. */
function ap_plan(inet) {
	return type(inet) == 'object' && inet.mode == 'ap';
}

/** switch mode (#401): the plan makes this device a switch behind the main router, with a network per port. */
function switch_plan(inet) {
	return type(inet) == 'object' && inet.mode == 'switch';
}

/** The plan takes this device's LAN from another router over a cable: access point or switch. */
function client_plan(inet) {
	return ap_plan(inet) || switch_plan(inet);
}

/** The plan makes this device route (#403): not bridge mode, a satellite, an access point or any other role. */
function router_plan(inet) {
	return type(inet) == 'object' && inet.mode in ['single', 'dual', 'wwan'] && !(inet.mode == 'wwan' && inet.wwan?.bridge === true);
}

/**
 * router packages (#403): the features to install once `plan` is kept. All of them on a router; only those its
 * answers need when the plan says `router_packages: false`; none in another role.
 */
function router_features(plan) {
	if (!router_plan(plan?.internet))
		return [];

	return filter(K.ROUTER_FEATURES, (id) => plan.router_packages !== false ||
		(id == 'mwan3' && plan.internet.mode == 'dual') || (id == 'doh' && plan.lan?.dns?.mode == 'encrypted'));
}

/** mesh (#250): the LAN address a satellite (or an access point, #345) saved for router mode, or null. */
function satellite_routed_lan(cfg) {
	return M.is_client(cfg) ? U.parse_cidr(U.opt(cfg?.orbo?.[M.STATE], 'lan_ipaddr')) : null;
}

/**
 * A plan from the current config: what the wizard starts from. `ports` from orbo.ports.board_ports,
 * `ssh` = { key_only, keys } from dropbear. `admin.password` is absent.
 */
function defaults_of(cfg, ports, ssh) {
	const roles = (M.role_of(cfg) == 'switch' ? S : P).roles_of(ports, cfg?.network);
	const has = (r) => length(filter(values(roles), (x) => x == r)) > 0;
	const ids = filter(['wan', 'wan2'], (id) => has(id) && cfg?.network?.[id] != null);
	const radios = radios_of(cfg);
	const band_of = (s) => {
		for (let r in radios)
			if (r.radio == U.opt(s, 'device'))
				return r.band;

		return null;
	};

	// internet
	const ww = cfg?.wireless?.wwan;
	const internet = { mode: length(ids) >= 2 ? 'dual' : length(ids) == 0 && ww ? 'wwan' : 'single', uplinks: map(ids, (id) => uplink_of(cfg, id)) };

	// mesh (#250): a satellite reads back as such, with the code it was paired with.
	if (M.role_of(cfg) == 'satellite' && M.decode_code(U.opt(cfg?.orbo?.[M.STATE], 'code'))) {
		internet.mode = 'satellite';
		internet.uplinks = [];
		internet.satellite = {
			code: U.opt(cfg.orbo[M.STATE], 'code'),
			backhaul: U.opt(cfg.orbo[M.STATE], 'backhaul') == 'wired' ? 'wired' : 'wireless',
		};
	}

	// access point mode (#345)
	if (M.role_of(cfg) == 'ap') {
		internet.mode = 'ap';
		internet.uplinks = [];

		if (length(M.side_of(cfg)))
			internet.ap = { side: true };	// #353
	}

	// switch mode (#401)
	if (M.role_of(cfg) == 'switch') {
		internet.mode = 'switch';
		internet.uplinks = [];
	}

	if (length(ids) >= 2) {
		const policy = W.mwan3_policy(cfg) ?? 'failover';
		const members = [];

		for (let m in U.list(cfg?.mwan3?.[policy == 'failover' ? 'failover' : 'balanced'], 'use_member')) {
			const s = cfg?.mwan3?.[m];

			if (s)
				push(members, { interface: U.opt(s, 'interface'), metric: +(U.opt(s, 'metric') ?? 1), weight: +(U.opt(s, 'weight') ?? 1) });
		}

		const track = cfg?.mwan3?.wan;

		internet.dual = {
			policy,
			members,
			track_ip: U.list(track, 'track_ip'),
			interval: +(U.opt(track, 'interval') ?? 5),
			down: +(U.opt(track, 'down') ?? 3),
		};
	}

	if (ww && U.opt(ww, 'mode') == 'sta') {
		internet.wwan = {
			radio: U.opt(ww, 'device') ?? '',
			ssid: U.opt(ww, 'ssid') ?? '',
			hidden: false,
			encryption: encryption_of(U.opt(ww, 'encryption')),
			backup: internet.mode == 'dual',
		};

		// bridge mode (#232)
		if (internet.mode == 'wwan' && W.is_bridge(cfg))
			internet.wwan.bridge = true;

		if (U.opt(ww, 'bssid'))
			internet.wwan.bssid = U.opt(ww, 'bssid');

		if (U.opt(ww, 'key'))
			internet.wwan.key = U.opt(ww, 'key');
	}

	// lan (bridge mode #232: the address saved for router mode, not the fallback one)
	const cidr = W.bridge_routed_lan(cfg) ?? satellite_routed_lan(cfg) ?? U.iface_cidr(cfg?.network?.lan) ?? { address: '192.168.1.1', mask: 24 };
	const pool = cfg?.dhcp?.lan;
	const net = U.net_of(cidr.address, cidr.mask);
	const start = net + +(U.opt(pool, 'start') ?? 100);
	const dnsmasq = U.sections(cfg, 'dhcp', 'dnsmasq')[0];
	const servers = U.list(dnsmasq, 'server');
	let dns;

	if (U.opt(cfg?.orbo?.dns, 'doh_pending') != null)
		dns = { mode: 'encrypted' };	// #403
	else if (U.opt(dnsmasq, 'noresolv') != '1')
		dns = { mode: 'provider' };
	else if (length(servers) && !length(filter(servers, (s) => !(s in ENCRYPTED_DNS))))
		dns = { mode: 'encrypted' };
	else
		dns = { mode: 'custom', servers };

	const lan = {
		address: cidr.address,
		mask: cidr.mask,
		dhcp: {
			start: U.int_to_ip(start),
			end: U.int_to_ip(start + +(U.opt(pool, 'limit') ?? 150) - 1),
			leasetime: lease_hours(U.opt(pool, 'leasetime') ?? '12h'),
		},
		domain: U.opt(dnsmasq, 'domain') ?? 'lan',
		dns,
	};

	for (let id in ['guest', 'iot']) {
		const sub = M.side_cidr(cfg, id) ?? U.iface_cidr(cfg?.network?.[id]);

		if (sub)
			lan[id] = sub;
	}

	// wifi
	const aps = filter(U.sections(cfg, 'wireless', 'wifi-iface'), (s) => (U.opt(s, 'mode') ?? 'ap') == 'ap');
	const networks = [];

	for (let network in NETWORKS) {
		const mine = filter(aps, (s) => network_of(s) == network && band_of(s) != null);

		if (!length(mine))
			continue;

		let main = null;

		for (let s in mine)
			if (band_of(s) != '6g')
				main ??= s;

		main ??= mine[0];

		const ssid = U.opt(main, 'ssid') ?? '';
		const band_ssids = {};

		for (let s in mine)
			if ((U.opt(s, 'ssid') ?? '') != ssid)
				band_ssids[band_of(s)] = U.opt(s, 'ssid') ?? '';

		const n = {
			network,
			enabled: length(filter(mine, (s) => U.opt(s, 'disabled') != '1')) > 0,
			ssid,
			encryption: encryption_of(U.opt(main, 'encryption')),
			bands: filter(BANDS, (b) => length(filter(mine, (s) => band_of(s) == b)) > 0),
		};

		if (U.opt(main, 'key'))
			n.key = U.opt(main, 'key');

		if (length(band_ssids))
			n.band_ssids = band_ssids;

		if (U.opt(main, 'hidden') == '1')
			n.hidden = true;

		push(networks, n);
	}

	const sys = U.sections(cfg, 'system', 'system')[0];
	const main = cfg?.orbo?.main;
	const theme = U.opt(main, 'theme');

	return {
		admin: { ssh: { key_only: !!ssh?.key_only, keys: [...(ssh?.keys ?? [])] } },
		ports: { roles },
		internet,
		lan,
		wifi: { country: U.opt(U.sections(cfg, 'wireless', 'wifi-device')[0], 'country') ?? 'US', networks },
		system: {
			hostname: U.opt(sys, 'hostname') ?? 'OpenWrt',
			zonename: U.opt(sys, 'zonename') ?? 'UTC',
			update_check: U.opt(main, 'update_check') == '1',
			theme: theme in ['system', 'light', 'dark'] ? theme : 'system',
		},
	};
}

/* ── validation (`validate`) ─────────────────────────────────────────── */

function key_error(enc, key) {
	if (enc == 'none')
		return null;

	if (!is_str(key) || !length(key))
		return 'required';

	if (match(key, /^[0-9A-Fa-f]{64}$/))
		return null;

	if (has_newline(key))
		return 'bad-value';

	return length(key) < 8 ? 'too-short' : length(key) > 63 ? 'too-long' : null;
}

function ssid_error(s) {
	if (!is_str(s) || !length(s))
		return 'required';

	return length(s) > 32 ? 'too-long' : has_newline(s) ? 'bad-value' : null;
}

function ui_url(address, port) {
	return `http://${address}:${port ?? UI_PORT}`;
}

/** `WIFI:` QR payload, special characters escaped. */
function wifi_qr(ssid, enc, key) {
	const esc = (s) => replace(s ?? '', /([\\;,:"])/g, '\\$1');

	if (enc == 'none')
		return `WIFI:T:nopass;S:${esc(ssid)};;`;

	return `WIFI:T:${enc == 'psk2' ? 'WPA' : 'SAE'};S:${esc(ssid)};P:${esc(key)};;`;
}

/** bridge mode (#232): the plan relays the upstream Wi-Fi to the LAN ports. */
function bridged_plan(inet) {
	return type(inet) == 'object' && inet.mode == 'wwan' && inet.wwan?.bridge === true;
}

/** bridge mode (#232): Orbo's address on the LAN ports, the current one when already bridged. */
function bridge_fallback_of(ctx) {
	return (W.is_bridge(ctx?.cfg) ? U.iface_cidr(ctx.cfg.network?.lan) : null) ?? W.bridge_fallback(ctx?.wwan);
}

/**
 * Checks a plan. `ctx`: { cfg, ports, password_set, zones, request_port?, modems?, doh?, now }.
 * Returns { errors, warnings } (WizardIssue lists). Never throws on a malformed plan.
 */
function validate_plan(plan, ctx) {
	const errors = [], warnings = [];
	const e = (f, code, params) => push(errors, issue(f, code, params));
	const w = (f, code, params) => push(warnings, issue(f, code, params));
	const cfg = ctx.cfg;

	if (type(plan) != 'object') {
		e('plan', 'required');
		return { errors, warnings };
	}

	// admin
	const a = plan.admin;

	if (type(a) != 'object')
		e('admin', 'required');
	else {
		if (a.password == null || (is_str(a.password) && !length(a.password))) {
			if (!ctx.password_set)
				e('admin.password', 'required');
		}
		else if (!is_str(a.password) || has_newline(a.password) || index(a.password, '\x00') >= 0)
			e('admin.password', 'bad-value');
		else if (chars(a.password) < PASSWORD_MIN)
			e('admin.password', 'too-short', { min: PASSWORD_MIN });
		else if (length(a.password) > 256)
			e('admin.password', 'too-long', { max: 256 });

		const keys_ = a.ssh?.keys;

		if (keys_ != null && type(keys_) != 'array')
			e('admin.ssh.keys', 'bad-value');
		else {
			if (a.ssh?.key_only && !length(keys_ ?? []))
				e('admin.ssh.keys', 'no-key');

			for (let i = 0; i < length(keys_ ?? []); i++)
				if (!is_str(keys_[i]) || has_newline(trim(keys_[i])) || !match(trim(keys_[i]), SSH_KEY))
					e(`admin.ssh.keys.${i}`, 'bad-key');
		}
	}

	// system
	const s = plan.system;

	if (type(s) != 'object')
		e('system', 'required');
	else {
		if (!is_str(s.hostname) || !match(s.hostname, HOSTNAME))
			e('system.hostname', 'bad-value');

		if (!is_str(s.zonename) || tz_of(ctx.zones, s.zonename) == null)
			e('system.zonename', 'not-found');

		if (s.update_check != null && type(s.update_check) != 'bool')
			e('system.update_check', 'bad-value');

		if (s.theme != null && !(s.theme in ['system', 'light', 'dark']))
			e('system.theme', 'bad-value');
	}

	// router packages (#403)
	if (plan.router_packages != null && type(plan.router_packages) != 'bool')
		e('router_packages', 'bad-value');

	for (let k in ['ports', 'internet', 'lan', 'wifi'])
		if (type(plan[k]) != 'object')
			e(k, 'required');

	const inet = type(plan.internet) == 'object' ? plan.internet : null;
	const roles = type(plan.ports?.roles) == 'object' ? plan.ports.roles : {};
	const role_used = (r) => length(filter(values(roles), (x) => x == r)) > 0;

	// ports
	if (type(plan.ports) == 'object') {
		const opts = {
			wan_optional: inet?.mode in ['wwan', 'satellite', 'ap'],
			request_port: ctx.request_port,
		};
		const r = (switch_plan(inet) ? S : P).check_roles(ctx.ports, plan.ports.roles, 'ports.roles.', opts);

		for (let x in r.errors)
			e(x.field, x.code);

		for (let x in r.warnings)
			w(x.field, x.code);
	}

	// internet
	if (inet) {
		const n = { single: 1, dual: 2, wwan: 0, satellite: 0, ap: 0, switch: 0 }[inet.mode];
		const uplinks = arr(inet.uplinks);

		if (n == null)
			e('internet.mode', 'bad-value');
		else if (length(uplinks) != n)
			e('internet.uplinks', n > length(uplinks) ? 'required' : 'too-many');

		const seen = {};

		for (let i = 0; i < length(uplinks); i++) {
			const u = uplinks[i], f = `internet.uplinks.${i}`;

			if (type(u) != 'object') {
				e(f, 'bad-value');
				continue;
			}

			if (!(u.interface in ['wan', 'wan2']))
				e(`${f}.interface`, 'bad-value');
			else if (seen[u.interface])
				e(`${f}.interface`, 'exists');
			else if (u.proto != 'modem' && !role_used(u.interface))
				e(`${f}.interface`, 'not-found');

			seen[u.interface] = true;

			if (u.name != null && (!is_str(u.name) || !length(u.name) || chars(u.name) > 32 || has_newline(u.name)))
				e(`${f}.name`, 'too-long');

			if (u.proto == 'pppoe') {
				if (!is_str(u.pppoe?.username) || !length(u.pppoe.username))
					e(`${f}.pppoe.username`, 'required');

				if (!is_str(u.pppoe?.password) || !length(u.pppoe.password))
					e(`${f}.pppoe.password`, 'required');

				if (u.pppoe?.vlan != null && !is_int(u.pppoe.vlan, 1, 4094))
					e(`${f}.pppoe.vlan`, 'out-of-range');
			}
			else if (u.proto == 'static') {
				const st = u.static;

				if (!U.is_ipv4(st?.address))
					e(`${f}.static.address`, 'bad-value');

				if (!is_int(st?.mask, 1, 32))
					e(`${f}.static.mask`, 'out-of-range');

				if (!U.is_ipv4(st?.gateway))
					e(`${f}.static.gateway`, 'bad-value');

				const dns = arr(st?.dns);

				for (let j = 0; j < length(dns); j++)
					if (!U.is_ipv4(dns[j]))
						e(`${f}.static.dns.${j}`, 'bad-value');
			}
			else if (u.proto == 'modem') {
				if (!(u.modem?.device in (ctx.modems ?? [])))
					e(`${f}.proto`, 'no-modem');
				else if (!is_str(u.modem?.apn) || !length(u.modem.apn))
					e(`${f}.modem.apn`, 'required');
			}
			else if (u.proto != 'dhcp')
				e(`${f}.proto`, 'bad-value');
		}

		if (inet.mode == 'dual') {
			const d = inet.dual;

			if (type(d) != 'object')
				e('internet.dual', 'required');
			else {
				if (!(d.policy in ['failover', 'balance']))
					e('internet.dual.policy', 'bad-value');

				const allowed = {};

				for (let u in uplinks)
					if (is_str(u?.interface))
						allowed[u.interface] = true;

				if (inet.wwan?.backup)
					allowed.wwan = true;

				const members = arr(d.members);

				for (let i = 0; i < length(members); i++) {
					const m = members[i], f = `internet.dual.members.${i}`;

					if (!allowed[m?.interface])
						e(`${f}.interface`, 'not-found');

					if (!is_int(m?.metric, 1, 256))
						e(`${f}.metric`, 'out-of-range');

					if (!is_int(m?.weight, 1, 1000))
						e(`${f}.weight`, 'out-of-range');
				}

				if (length(members) != length(allowed))
					e('internet.dual.members', 'required');

				const track = arr(d.track_ip);

				if (!length(track))
					e('internet.dual.track_ip', 'required');
				else if (length(track) > 4)
					e('internet.dual.track_ip', 'too-many');

				for (let i = 0; i < length(track); i++)
					if (!U.is_ipv4(track[i]))
						e(`internet.dual.track_ip.${i}`, 'bad-value');

				if (!is_int(d.interval, 1, 60))
					e('internet.dual.interval', 'out-of-range');

				if (!is_int(d.down, 1, 10))
					e('internet.dual.down', 'out-of-range');
			}
		}

		if (inet.mode == 'wwan' && type(inet.wwan) != 'object')
			e('internet.wwan', 'required');

		if (type(inet.wwan) == 'object') {
			const ww = inet.wwan;

			if (!is_str(ww.radio) || cfg?.wireless?.[ww.radio]?.['.type'] != 'wifi-device')
				e('internet.wwan.radio', 'no-radio');

			const se = ssid_error(ww.ssid);

			if (se)
				e('internet.wwan.ssid', se);

			if (!(ww.encryption in ENCRYPTIONS))
				e('internet.wwan.encryption', 'bad-value');
			else {
				const ke = key_error(ww.encryption, ww.key);

				if (ke)
					e('internet.wwan.key', ke);
			}

			if (ww.bssid != null && !match(ww.bssid ?? '', /^[0-9A-Fa-f]{2}(:[0-9A-Fa-f]{2}){5}$/))
				e('internet.wwan.bssid', 'bad-value');

			// bridge mode (#232): relayd joins the LAN ports to the upstream Wi-Fi.
			if (ww.bridge != null && type(ww.bridge) != 'bool')
				e('internet.wwan.bridge', 'bad-value');
			else if (ww.bridge && inet.mode != 'wwan')
				e('internet.wwan.bridge', 'bad-value');
			else if (ww.bridge && !ctx.relayd)
				e('internet.wwan.bridge', 'not-found', { package: 'relayd' });
		}

		// bridge mode (#232): turning it on or off moves the browser to another address.
		if (bridged_plan(inet) != W.is_bridge(cfg))
			w('internet.wwan.bridge', 'reconnect');

		// mesh (#250): a satellite of another Orbo router (its pairing code, a wireless or wired backhaul).
		if (inet.mode == 'satellite') {
			const sat = inet.satellite;

			if (type(sat) != 'object')
				e('internet.satellite', 'required');
			else {
				const bad = M.satellite_errors(cfg, { enabled: true, code: sat.code, backhaul: sat.backhaul }, { wpad: ctx.mesh?.wpad, radios: ctx.mesh?.radios, bridge: false, vxlan: ctx.mesh?.vxlan });

				for (let k, code in bad ?? {})
					if (k == 'package')
						e('internet.satellite.backhaul', 'not-found', { package: M.MESH_PACKAGE });
					else
						e(`internet.satellite.${k}`, code == 'not-allowed' ? 'bad-value' : code);
			}

			if (type(inet.wwan) == 'object')
				e('internet.wwan', 'bad-value');
		}

		// access point mode (#345): behind any router, no code; not on the main router of satellites.
		if (inet.mode == 'ap') {
			for (let k, code in M.ap_errors(cfg, { enabled: true }, {}) ?? {})
				e(`internet.ap.${k}`, code);

			// Guest and Smart home from the main router over the cable (#353).
			if (inet.ap != null && (type(inet.ap) != 'object' || (inet.ap.side != null && type(inet.ap.side) != 'bool')))
				e('internet.ap.side', 'bad-value');

			if (type(inet.wwan) == 'object')
				e('internet.wwan', 'bad-value');
		}

		// switch mode (#401): the same, with a network per port.
		if (switch_plan(inet)) {
			for (let k, code in M.ap_errors(cfg, { enabled: true }, {}) ?? {})
				e(`internet.switch.${k}`, code);

			if (type(inet.wwan) == 'object')
				e('internet.wwan', 'bad-value');
		}

		if (switch_plan(inet) != (M.role_of(cfg) == 'switch'))
			w('internet.switch', 'reconnect');
		else if (ap_plan(inet) != (M.role_of(cfg) == 'ap'))
			w('internet.ap', 'reconnect');
		else if (satellite_plan(inet) != (M.role_of(cfg) == 'satellite'))
			w('internet.satellite', 'reconnect');
	}

	// lan
	const lan = type(plan.lan) == 'object' ? plan.lan : null;

	if (lan) {
		const ok_addr = U.is_ipv4(lan.address) && is_int(lan.mask, 16, 30);

		if (!U.is_ipv4(lan.address))
			e('lan.address', 'bad-value');

		if (!is_int(lan.mask, 16, 30))
			e('lan.mask', 'out-of-range');

		if (ok_addr) {
			const net = U.net_of(lan.address, lan.mask);
			const last = net + U.block(lan.mask) - 1;
			const inside = (ip) => U.ip_to_int(ip) > net && U.ip_to_int(ip) < last;

			if (!inside(lan.address))
				e('lan.address', 'bad-value');

			for (let k in ['start', 'end']) {
				const ip = lan.dhcp?.[k];

				if (!U.is_ipv4(ip))
					e(`lan.dhcp.${k}`, 'bad-value');
				else if (!inside(ip))
					e(`lan.dhcp.${k}`, 'outside-subnet', { min: U.int_to_ip(net + 1), max: U.int_to_ip(last - 1) });
			}

			const st = lan.dhcp?.start, en = lan.dhcp?.end;

			if (U.is_ipv4(st) && U.is_ipv4(en)) {
				if (U.ip_to_int(st) > U.ip_to_int(en))
					e('lan.dhcp.end', 'out-of-range', { min: st });

				const router = U.ip_to_int(lan.address);

				if (router >= U.ip_to_int(st) && router <= U.ip_to_int(en))
					e('lan.dhcp.start', 'overlap', { address: lan.address });
			}

			for (let id in ['guest', 'iot']) {
				const sub = lan[id];

				if (sub == null)
					continue;

				if (!U.is_ipv4(sub?.address))
					e(`lan.${id}.address`, 'bad-value');
				else if (!is_int(sub.mask, 16, 30))
					e(`lan.${id}.mask`, 'out-of-range');
				else if (U.overlaps(sub, lan))
					e(`lan.${id}.address`, 'overlap');
			}

			if (U.is_ipv4(lan.guest?.address) && U.is_ipv4(lan.iot?.address) && is_int(lan.guest.mask, 16, 30) && is_int(lan.iot.mask, 16, 30) && U.overlaps(lan.guest, lan.iot))
				e('lan.iot.address', 'overlap');

			// bridge mode (#232): the LAN address the router has as a router (saved while bridged).
			const was = W.bridge_routed_lan(cfg) ?? U.iface_cidr(cfg?.network?.lan);

			if (was && was.address != lan.address && !bridged_plan(inet) && !satellite_plan(inet) && !client_plan(inet))
				w('lan.address', 'reconnect', { url: ui_url(lan.address, ctx.ui_port) });
		}

		if (!is_int(lan.dhcp?.leasetime, 1, 168))
			e('lan.dhcp.leasetime', 'out-of-range');

		if (!is_str(lan.domain) || !match(lan.domain, DOMAIN) || length(lan.domain) > 253)
			e('lan.domain', 'bad-value');

		const mode = lan.dns?.mode;

		if (mode == 'custom') {
			const servers = arr(lan.dns.servers);

			if (!length(servers))
				e('lan.dns.servers', 'required');
			else if (length(servers) > 2)
				e('lan.dns.servers', 'too-many');

			for (let i = 0; i < length(servers); i++)
				if (!U.is_ipv4(servers[i]))
					e(`lan.dns.servers.${i}`, 'bad-value');
		}
		else if (mode == 'encrypted') {
			// router packages (#403): DNS over HTTPS goes through https-dns-proxy (127.0.0.1#5053/5054). A router
			// gets it after setup and uses the provider's DNS until then.
			if (ctx.doh === false && router_plan(plan.internet))
				w('lan.dns.mode', 'later', { package: 'https-dns-proxy' });
		}
		else if (mode != 'provider')
			e('lan.dns.mode', 'bad-value');
	}

	// wifi
	const wifi = type(plan.wifi) == 'object' ? plan.wifi : null;

	if (wifi) {
		if (!is_str(wifi.country) || !match(wifi.country, /^[A-Z]{2}$/))
			e('wifi.country', 'bad-value');

		const bands = map(radios_of(cfg), (r) => r.band);
		const blocked = wwan_blocked(cfg, plan.internet, ctx.ap_sta);
		const nets = arr(wifi.networks);
		const seen = {};
		let home = null;

		for (let s in U.sections(cfg, 'wireless', 'wifi-iface'))
			if ((U.opt(s, 'mode') ?? 'ap') == 'ap' && network_of(s) == 'lan')
				home ??= s;

		for (let i = 0; i < length(nets); i++) {
			const n = nets[i], f = `wifi.networks.${i}`;

			if (type(n) != 'object') {
				e(f, 'bad-value');
				continue;
			}

			if (!(n.network in NETWORKS))
				e(`${f}.network`, 'bad-value');
			else if (seen[n.network])
				e(`${f}.network`, 'exists');

			seen[n.network] = true;

			if (n.enabled != null && type(n.enabled) != 'bool')
				e(`${f}.enabled`, 'bad-value');

			const se = ssid_error(n.ssid);

			if (se)
				e(`${f}.ssid`, se);

			if (!(n.encryption in ENCRYPTIONS))
				e(`${f}.encryption`, 'bad-value');
			else {
				const ke = key_error(n.encryption, n.key);

				if (ke)
					e(`${f}.key`, ke);
			}

			const nb = arr(n.bands);

			if (!length(nb))
				e(`${f}.bands`, 'required');

			for (let j = 0; j < length(nb); j++) {
				if (!(nb[j] in bands))
					e(`${f}.bands.${j}`, 'no-radio');
				else if (nb[j] == '6g' && n.encryption == 'none')
					e(`${f}.bands.${j}`, 'bad-value');
				else if (nb[j] == blocked?.band && n.enabled !== false)
					e(`${f}.bands.${j}`, 'wwan-radio', { radio: blocked.radio });
			}

			for (let b, ssid in (type(n.band_ssids) == 'object' ? n.band_ssids : {})) {
				const be = !(b in BANDS) ? 'bad-value' : ssid_error(ssid);

				if (be)
					e(`${f}.band_ssids.${b}`, be);
			}

			if (n.network == 'lan' && home && (U.opt(home, 'ssid') != n.ssid || (U.opt(home, 'key') ?? null) != (n.encryption == 'none' ? null : n.key)))
				w(`${f}.ssid`, 'reconnect', { ssid: n.ssid });
		}
	}

	return { errors, warnings };
}

/** WizardValidation.reconnect from the warnings, or null. */
function reconnect_of(plan, warnings, ctx) {
	let lan_moved = false, wifi_changed = false, port = false, bridge = false, satellite = false;

	for (let x in warnings) {
		if (x.code == 'reconnect' && x.field == 'internet.wwan.bridge')
			bridge = true;
		else if (x.code == 'reconnect' && x.field in ['internet.satellite', 'internet.ap', 'internet.switch'])
			satellite = true;	// mesh (#250), access point mode (#345)
		else if (x.code == 'reconnect' && x.field == 'lan.address')
			lan_moved = true;
		else if (x.code == 'reconnect' && substr(x.field, 0, 5) == 'wifi.')
			wifi_changed = true;
		else if (x.code == 'request-port')
			port = true;
	}

	if (!lan_moved && !wifi_changed && !port && !bridge && !satellite)
		return null;

	const address = plan?.lan?.address ?? U.iface_cidr(ctx?.cfg?.network?.lan)?.address ?? '192.168.1.1';
	const r = { url: ui_url(address, ctx?.ui_port) };

	// bridge mode (#232): on, Orbo is at its address from the box (the Wi-Fi uplink's lease, kept when it
	// is up now) or at the fallback address on the LAN ports; off, at the LAN address of the plan.
	if (bridge) {
		const on = bridged_plan(plan?.internet);

		r.bridge = on ? 'on' : 'off';
		r.hostname = U.sections(ctx?.cfg, 'system', 'system')[0]?.hostname ?? 'OpenWrt';

		if (on) {
			r.fallback = ui_url(bridge_fallback_of(ctx).address, ctx?.ui_port);
			r.url = ctx?.wwan ? ui_url(ctx.wwan.address, ctx?.ui_port) : r.fallback;
		}
	}

	// mesh (#250): on, Orbo is at the address the main router hands out (unknown before) or at the
	// fallback; off, at the LAN address of the plan. The bridge guide says it, with `satellite`.
	if (satellite) {
		const ap = client_plan(plan?.internet);
		const on = ap || satellite_plan(plan?.internet);
		const pair = on && !ap ? M.decode_code(plan.internet.satellite.code) : null;

		r.bridge = on ? 'on' : 'off';
		r.satellite = true;

		if (ap)
			r.ap = true;	// access point mode (#345): the guide speaks of the upstream router

		if (switch_plan(plan?.internet))
			r.switch = true;	// switch mode (#401)

		r.hostname = U.sections(ctx?.cfg, 'system', 'system')[0]?.hostname ?? 'OpenWrt';

		if (on) {
			r.fallback = ui_url(M.fallback_of(pair).address, ctx?.ui_port);
			r.url = r.fallback;

			if (pair?.h)
				r.main = pair.h;
		}
	}

	if (wifi_changed && !(satellite && (satellite_plan(plan?.internet) || client_plan(plan?.internet))))
		for (let n in plan.wifi.networks)
			if (n?.network == 'lan') {
				r.ssid = n.ssid;
				r.qr = wifi_qr(n.ssid, n.encryption, n.key);
				break;
			}

	return r;
}

/* ── plan to change ops (`stage`) ────────────────────────────────────── */

/**
 * The "Internet" step: the generators of 'orbo.wan' (#28) with the device of each uplink's port.
 * They write the uplinks, mwan3 (failover / balance, `last_resort default`) and the wwan zone.
 */
function internet_ops(b, ports, roles, inet) {
	const devices = {};

	for (let id in ['wan', 'wan2'])
		devices[id] = filter(P.devices_of(ports), (d) => roles[d] == id)[0];

	W.internet_ops(b, inet, devices);
}

function subnet_value(b, id, sub) {
	const cur = U.iface_cidr(b.cfg?.network?.[id]);

	if (cur && cur.address == sub.address && cur.mask == sub.mask)
		return;

	b.set('network', id, { ipaddr: `${sub.address}/${sub.mask}`, netmask: '' });
}

/** `doh`: https-dns-proxy is there; `later`: it comes after setup (#403). */
function lan_ops(b, lan, doh, later) {
	const cfg = b.cfg;

	if (b.has('network', 'lan'))
		subnet_value(b, 'lan', lan);

	const net = U.net_of(lan.address, lan.mask);
	const start = U.ip_to_int(lan.dhcp.start);
	const pool = cfg?.dhcp?.lan;

	if (b.has('dhcp', 'lan')) {
		const values = { start: `${start - net}`, limit: `${U.ip_to_int(lan.dhcp.end) - start + 1}` };

		if (lease_hours(U.opt(pool, 'leasetime') ?? '12h') != lan.dhcp.leasetime || U.opt(pool, 'leasetime') == null)
			values.leasetime = `${lan.dhcp.leasetime}h`;

		b.set('dhcp', 'lan', values);
	}

	const dnsmasq = U.sections(cfg, 'dhcp', 'dnsmasq')[0];

	if (dnsmasq) {
		const wait = lan.dns.mode == 'encrypted' && !doh;
		const dns = wait ? { mode: 'provider' } : lan.dns;

		if (wait && later)
			b.ensure('orbo', 'dns', 'dns', { doh_pending: 'setup' });
		else if (U.opt(cfg?.orbo?.dns, 'doh_pending') != null)
			b.set('orbo', 'dns', { doh_pending: '' });

		b.set('dhcp', dnsmasq['.name'], {
			domain: lan.domain,
			local: `/${lan.domain}/`,
			noresolv: dns.mode == 'provider' ? '' : '1',
			server: dns.mode == 'encrypted' ? ENCRYPTED_DNS : dns.mode == 'custom' ? dns.servers : [],
		});

		// dns (#56): 127.0.0.1#5053/#5054 answer only when the https-dns-proxy instances exist.
		if (dns.mode == 'encrypted' && b.cfg?.['https-dns-proxy'] != null)
			DNS.wizard_doh(b);
	}

	for (let id in ['guest', 'iot'])
		if (lan[id] && b.has('network', id))
			subnet_value(b, id, lan[id]);
}

function wifi_ops(b, wifi) {
	const cfg = b.cfg;
	const per_band = radio_per_band(cfg);
	const keep = {};

	for (let r in U.sections(cfg, 'wireless', 'wifi-device'))
		if (wifi.country != null)
			b.set('wireless', r['.name'], { country: wifi.country });

	for (let network in NETWORKS) {
		let n = null;

		for (let x in wifi.networks)
			if (x.network == network)
				n ??= x;

		for (let band in BANDS) {
			const radio = per_band[band];

			if (radio == null)
				continue;

			const name = `${IFACE_PREFIX[network]}_${band}`;

			if (!n || !(band in n.bands)) {
				b.remove('wireless', name);
				continue;
			}

			keep[name] = true;

			const enc = band == '6g' ? 'sae' : n.encryption;

			b.ensure('wireless', 'wifi-iface', name, fit(cfg, name, {
				device: radio,
				mode: 'ap',
				network,
				ssid: n.band_ssids?.[band] ?? n.ssid,
				encryption: enc,
				key: n.encryption == 'none' ? '' : (n.key ?? ''),
				disabled: n.enabled === false ? '1' : '',
				hidden: n.hidden ? '1' : '',
				isolate: network == 'lan' ? '' : '1',
			}));

			if (n.enabled !== false)
				b.set('wireless', radio, { disabled: '' });
		}
	}

	// Access points of these networks under other names (the board's `default_radio0`, LuCI's)
	// would be a second copy of the network: the wizard's own sections replace them.
	for (let s in U.sections(cfg, 'wireless', 'wifi-iface'))
		if ((U.opt(s, 'mode') ?? 'ap') == 'ap' && network_of(s) in NETWORKS && !keep[s['.name']] && U.opt(s, 'device') in values(per_band))
			b.remove('wireless', s['.name']);
}

function system_ops(b, sys, zones) {
	const s = U.sections(b.cfg, 'system', 'system')[0];

	if (s)
		b.set('system', s['.name'], { hostname: sys.hostname, zonename: sys.zonename, timezone: tz_of(zones, sys.zonename) ?? 'UTC0' });

	b.ensure('orbo', 'orbo', 'main', {
		update_check: sys.update_check ? '1' : '0',
		theme: sys.theme ?? 'system',
	});
}

/** Networks a plan's Wi-Fi serves besides `lan` ({ guest: true }). */
function wifi_used(wifi) {
	const out = {};

	for (let n in arr(wifi?.networks))
		if (n?.network in ['guest', 'iot'])
			out[n.network] = true;

	return out;
}

/** mesh (#250): the Wi-Fi of a satellite plan: the code's Home network on every band, the others off. */
function satellite_wifi(wifi, pair, radios) {
	const out = { ...wifi, networks: [] };

	push(out.networks, { network: 'lan', enabled: true, ssid: pair.s, key: pair.p, encryption: pair.e, bands: uniq(map(filter(radios, (r) => r.band in BANDS), (r) => r.band)), hidden: false });

	for (let n in arr(wifi?.networks))
		if (n?.network != 'lan')
			push(out.networks, { ...n, enabled: false });

	return out;
}

/** The side networks an access point plan takes from the cable (#353): those its Wi-Fi has, on or off. */
function ap_side(plan) {
	return plan.internet?.ap?.side === true ? keys(wifi_used(plan.wifi)) : [];
}

/** access point mode (#345): the plan's Wi-Fi with Guest and Smart home off (routed on the main router). */
function ap_wifi(wifi) {
	return { ...wifi, networks: map(arr(wifi?.networks), (n) => n?.network == 'lan' ? n : { ...n, enabled: false }) };
}

/** The ops `stage` makes for a valid plan, against snapshot `ctx.cfg`. */
function plan_ops(plan, ctx) {
	const b = U.builder(ctx.cfg);

	let roles = plan.ports.roles;
	const satellite = satellite_plan(plan.internet);	// mesh (#250)
	const ap = client_plan(plan.internet);	// access point mode (#345), switch mode (#401)
	const sw = switch_plan(plan.internet);

	// mesh (#250): on a satellite (or an access point, #345) every Ethernet port is a LAN port (a cable
	// from the main router works in any).
	if (sw)
		roles = S.port_roles(ctx.ports, ctx.cfg?.network, roles);
	else if (satellite || ap) {
		roles = {};

		for (let p in ctx.ports)
			roles[p.device] = 'lan';
	}

	// mesh (#250): the main router's pairing code; its side networks (#353) need their network here.
	const pair = satellite ? M.decode_code(plan.internet.satellite.code) : null;
	const used = wifi_used(plan.wifi);

	if (satellite)
		for (let n in M.pair_side(pair, plan.internet.satellite.backhaul))
			used[n] = true;

	P.port_ops(b, ctx.ports, roles, used);
	internet_ops(b, ctx.ports, roles, plan.internet);

	// mesh (#250): back to router mode first, so the plan's LAN settings win.
	if (!satellite && !ap)
		M.satellite_ops(b, false, { roles });

	lan_ops(b, plan.lan, ctx.doh !== false, router_plan(plan.internet));

	// bridge mode (#232): the plan's LAN address is the one saved for router mode (and put back when off).
	const bridged = bridged_plan(plan.internet);

	W.bridge_ops(b, bridged, { fallback: bridged ? bridge_fallback_of(ctx) : null, lan: { address: plan.lan.address, mask: plan.lan.mask } });
	// mesh (#250): a satellite serves the main router's Home Wi-Fi on every band; Guest and Smart home
	// stay on the main router, unless the code has them (#353, satellite_ops).
	const wifi = satellite ? satellite_wifi(plan.wifi, pair, radios_of(ctx.cfg)) : ap && !sw && !plan.internet.ap?.side ? ap_wifi(plan.wifi) : plan.wifi;

	wifi_ops(b, wifi);

	// mesh (#250): last, over the LAN step (DHCP from the main router, the backhaul, fast roaming).
	if (satellite) {
		const home_aps = map(wifi.networks[0].bands, (band) => ({ name: `${IFACE_PREFIX.lan}_${band}`, band }));

		M.satellite_ops(b, true, { pair, backhaul: plan.internet.satellite.backhaul, wnm: !!ctx.mesh?.wpad?.wnm, fallback: M.fallback_of(pair), home_aps });
	}

	// access point mode (#345): the same, with the plan's own Home Wi-Fi (fast roaming added).
	if (ap) {
		const home = filter(wifi.networks, (n) => n?.network == 'lan' && n.enabled !== false)[0];
		const home_aps = map(home ? arr(home.bands) : [], (band) => ({ name: `${IFACE_PREFIX.lan}_${band}`, band, encryption: home.encryption }));

		M.satellite_ops(b, true, { ap: true, role: sw ? 'switch' : 'ap', side: ap_side(plan), wnm: !!ctx.mesh?.wpad?.wnm, fallback: M.fallback_of(null), home_aps });
	}

	// switch mode (#401): the VLANs of every port, over what the steps above left.
	if (sw)
		S.vlan_ops(b, ctx.ports, plan.ports.roles);

	system_ops(b, plan.system, ctx.zones);

	return b.ops();
}

/* ── restore ─────────────────────────────────────────────────────────── */

/**
 * Ops that replace each config of `backup` (a snapshot, configs Orbo writes only) as a whole:
 * every current section is deleted, then the backup's sections are added in order (named ones
 * under their name).
 */
function restore_ops(cur, backup) {
	const b = U.builder(cur);

	for (let config in sort(keys(backup))) {
		for (let s in U.sections(cur, config))
			b.remove(config, s['.name']);

		for (let s in U.sections(backup, config)) {
			const values = {};

			for (let k, v in s)
				if (substr(k, 0, 1) != '.')
					values[k] = v;

			if (s['.anonymous'])
				b.add(config, s['.type'], values);
			else
				b.ensure(config, s['.type'], s['.name'], values);
		}
	}

	return b.ops();
}

/**
 * Splits `tar -t` output into restorable configs and the other entries:
 * { configs: ["network", …], paths: { network: "etc/config/network" }, skipped: ["etc/config/luci", …] }.
 */
function archive_entries(listing) {
	const configs = [], skipped = [], paths = {};

	for (let line in split(listing ?? '', '\n')) {
		let p = trim(line);

		if (substr(p, 0, 2) == './')
			p = substr(p, 2);

		if (!length(p) || substr(p, -1) == '/')
			continue;

		const m = match(p, /^etc\/config\/([A-Za-z0-9_-]+)$/);

		if (m && m[1] in CONFIGS && paths[m[1]] == null) {
			push(configs, m[1]);
			paths[m[1]] = trim(line);
		}
		else
			push(skipped, p);
	}

	return { configs: sort(configs), paths, skipped: sort(skipped) };
}

export {
	LABEL,
	RESTORE_LABEL,
	UI_PORT,
	STEPS,
	CONFIGS,
	ENCRYPTED_DNS,
	step_of,
	issue,
	uci_issue,
	fields_of,
	op_fields,
	tz_of,
	lease_hours,
	radios_of,
	password_set,
	configured,
	status_radios,
	ap_sta_of_combos,
	ap_sta_of_iw,
	wwan_blocked,
	steps_of,
	defaults_of,
	validate_plan,
	reconnect_of,
	wifi_qr,
	plan_ops,
	router_features,
	restore_ops,
	archive_entries
};
