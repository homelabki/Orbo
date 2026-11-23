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
import * as P from 'orbo.ports';

const LABEL = 'Setup wizard';
const RESTORE_LABEL = 'Restore from backup';
const UI_PORT = 8888;

const STEPS = ['welcome', 'admin', 'ports', 'internet', 'lan', 'wifi', 'system', 'review'];
const BANDS = ['2g', '5g', '6g'];
const ENCRYPTIONS = ['sae-mixed', 'sae', 'psk2', 'none'];
const NETWORKS = ['lan', 'guest', 'iot'];
const IFACE_PREFIX = { lan: 'home', guest: 'guest', iot: 'iot' };
const ENCRYPTED_DNS = ['127.0.0.1#5053', '127.0.0.1#5054'];
const UPLINK_METRIC = { wan: '10', wan2: '20', wwan: '30' };

/** Configs `stage` and `restore` write (the `uci` write scope of the ACL). */
const CONFIGS = ['dhcp', 'firewall', 'mwan3', 'network', 'orbo', 'system', 'usteer', 'wireless'];

/** 802.11r/k/v options a mesh node copies from the main router's home access point (orbo.mesh). */
const ROAM_AP_OPTS = [
	'ieee80211r', 'mobility_domain', 'ft_over_ds', 'ft_psk_generate_local', 'reassociation_deadline',
	'ieee80211k', 'ieee80211v', 'bss_transition', 'wnm_sleep_mode', 'rrm_neighbor_report',
];
const UCI_OPTION = /^[A-Za-z0-9_]+$/;

const PASSWORD_MIN = 10;

const HOSTNAME = /^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?$/;
const DOMAIN = /^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)*$/;
const SSH_KEY = /^(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp(256|384|521)|sk-ssh-ed25519@openssh\.com|sk-ecdsa-sha2-nistp256@openssh\.com) [A-Za-z0-9+\/]+={0,3}( [^\r\n]*)?$/;

/* ── small helpers ───────────────────────────────────────────────────── */

const STEP_OF = { admin: 'admin', ports: 'ports', internet: 'internet', mesh: 'internet', lan: 'lan', wifi: 'wifi', system: 'system' };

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

/** Radios from `network.wireless status`, falling back to the config's `band`: [{ radio, band }]. */
function status_radios(wstatus, cfg) {
	const out = [];

	for (let name in sort(keys(wstatus ?? {}))) {
		const band = wstatus[name]?.config?.band ?? U.opt(cfg?.wireless?.[name], 'band');

		if (band in BANDS)
			push(out, { radio: name, band });
	}

	if (!length(keys(wstatus ?? {})))
		return radios_of(cfg);

	return out;
}

function steps_of(radios) {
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

function mwan3_policy(cfg) {
	const p = U.opt(cfg?.mwan3?.default_rule_v4, 'use_policy');

	return p == 'failover' ? 'failover' : p == 'balanced' ? 'balance' : null;
}

/**
 * A plan from the current config: what the wizard starts from. `ports` from orbo.ports.board_ports,
 * `ssh` = { key_only, keys } from dropbear. `admin.password` is absent; `mesh.mode` is `router`.
 */
function defaults_of(cfg, ports, ssh) {
	const roles = P.roles_of(ports, cfg?.network);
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

	if (length(ids) >= 2) {
		const policy = mwan3_policy(cfg) ?? 'failover';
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

		if (U.opt(ww, 'bssid'))
			internet.wwan.bssid = U.opt(ww, 'bssid');

		if (U.opt(ww, 'key'))
			internet.wwan.key = U.opt(ww, 'key');
	}

	// lan
	const cidr = U.iface_cidr(cfg?.network?.lan) ?? { address: '192.168.1.1', mask: 24 };
	const pool = cfg?.dhcp?.lan;
	const net = U.net_of(cidr.address, cidr.mask);
	const start = net + +(U.opt(pool, 'start') ?? 100);
	const dnsmasq = U.sections(cfg, 'dhcp', 'dnsmasq')[0];
	const servers = U.list(dnsmasq, 'server');
	let dns;

	if (U.opt(dnsmasq, 'noresolv') != '1')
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
		const sub = U.iface_cidr(cfg?.network?.[id]);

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
		mesh: { mode: 'router' },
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

/**
 * Checks a plan. `ctx`: { cfg, ports, password_set, zones, request_port?, modems?, doh?, ticket?, now }.
 * `ticket` is the pairing kept by `orbo.mesh join` ({ ticket, mesh_id, expires, mesh_key? }).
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

	// mesh node: the main router's settings come with the ticket
	const mesh = plan.mesh;

	if (mesh?.mode == 'node') {
		const t = ctx.ticket;

		if (!is_str(mesh.mesh_id) || !length(mesh.mesh_id))
			e('mesh.mesh_id', 'required');

		if (!t || !is_str(mesh.ticket) || t.ticket != mesh.ticket || t.mesh_id != mesh.mesh_id)
			e('mesh.ticket', 'rejected');
		else if ((t.expires ?? 0) <= ctx.now)
			e('mesh.ticket', 'expired');

		if (!(mesh.backhaul in ['wireless', 'wired']))
			e('mesh.backhaul', 'bad-value');
		else if (mesh.backhaul == 'wireless' && !length(radios_of(cfg)))
			e('mesh.backhaul', 'no-radio');

		return { errors, warnings };
	}

	if (mesh?.mode != 'router')
		e('mesh.mode', 'bad-value');

	for (let k in ['ports', 'internet', 'lan', 'wifi'])
		if (type(plan[k]) != 'object')
			e(k, 'required');

	const inet = type(plan.internet) == 'object' ? plan.internet : null;
	const roles = type(plan.ports?.roles) == 'object' ? plan.ports.roles : {};
	const role_used = (r) => length(filter(values(roles), (x) => x == r)) > 0;

	// ports
	if (type(plan.ports) == 'object') {
		const r = P.check_roles(ctx.ports, plan.ports.roles, 'ports.roles.', {
			wan_optional: inet?.mode == 'wwan',
			request_port: ctx.request_port,
		});

		for (let x in r.errors)
			e(x.field, x.code);

		for (let x in r.warnings)
			w(x.field, x.code);
	}

	// internet
	if (inet) {
		const n = { single: 1, dual: 2, wwan: 0 }[inet.mode];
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
		}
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

			const was = U.iface_cidr(cfg?.network?.lan);

			if (was && was.address != lan.address)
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
			// DNS over HTTPS goes through https-dns-proxy (127.0.0.1#5053/5054): without it nothing resolves.
			if (ctx.doh === false)
				e('lan.dns.mode', 'not-found', { package: 'https-dns-proxy' });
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
	let lan_moved = false, wifi_changed = false, port = false;

	for (let x in warnings) {
		if (x.code == 'reconnect' && x.field == 'lan.address')
			lan_moved = true;
		else if (x.code == 'reconnect' && substr(x.field, 0, 5) == 'wifi.')
			wifi_changed = true;
		else if (x.code == 'request-port')
			port = true;
	}

	if (!lan_moved && !wifi_changed && !port)
		return null;

	const address = plan?.lan?.address ?? U.iface_cidr(ctx?.cfg?.network?.lan)?.address ?? '192.168.1.1';
	const r = { url: ui_url(address, ctx?.ui_port) };

	if (wifi_changed)
		for (let n in plan.wifi.networks)
			if (n?.network == 'lan') {
				r.ssid = n.ssid;
				r.qr = wifi_qr(n.ssid, n.encryption, n.key);
				break;
			}

	return r;
}

/* ── plan to change ops (`stage`) ────────────────────────────────────── */

function uplink_ops(b, ports, roles, u) {
	const id = u.interface;
	const port = filter(P.devices_of(ports), (d) => roles[d] == id)[0];
	const values = {
		proto: u.proto == 'modem' ? 'modemmanager' : u.proto,
		metric: UPLINK_METRIC[id],
		username: '', password: '', ipaddr: '', netmask: '', gateway: '', dns: [],
		apn: '', pincode: '',
	};

	if (u.proto == 'pppoe') {
		values.username = u.pppoe.username;
		values.password = u.pppoe.password;

		if (port)
			values.device = u.pppoe.vlan != null ? `${port}.${u.pppoe.vlan}` : port;
	}
	else if (u.proto == 'static') {
		values.ipaddr = `${u.static.address}/${u.static.mask}`;
		values.gateway = u.static.gateway;
		values.dns = arr(u.static.dns);
	}
	else if (u.proto == 'modem') {
		values.device = u.modem.device;
		values.apn = u.modem.apn;
		values.pincode = u.modem.pin ?? '';
		values.username = u.modem.username ?? '';
		values.password = u.modem.password ?? '';
	}

	if (u.proto != 'pppoe' && u.proto != 'modem' && port)
		values.device = port;

	b.ensure('network', 'interface', id, values);

	if (u.name)
		b.ensure('orbo', 'uplink', id, { name: u.name });
	else if (b.has('orbo', id))
		b.set('orbo', id, { name: '' });
}

function internet_ops(b, ports, roles, inet) {
	const cfg = b.cfg;

	for (let u in inet.uplinks)
		uplink_ops(b, ports, roles, u);

	const ww = inet.wwan;

	if (ww) {
		b.ensure('wireless', 'wifi-iface', 'wwan', {
			device: ww.radio,
			mode: 'sta',
			network: 'wwan',
			ssid: ww.ssid,
			bssid: ww.bssid ?? '',
			encryption: ww.encryption,
			key: ww.encryption == 'none' ? '' : (ww.key ?? ''),
			disabled: '',
		});
		b.set('wireless', ww.radio, { disabled: '' });
		b.ensure('network', 'interface', 'wwan', { proto: 'dhcp', metric: UPLINK_METRIC.wwan });

		const zone = U.find(cfg, 'firewall', 'zone', 'name', 'wwan');
		const zv = { name: 'wwan', network: ['wwan'], input: 'REJECT', output: 'ACCEPT', forward: 'REJECT', masq: '1', mtu_fix: '1' };

		if (zone)
			b.set('firewall', zone['.name'], zv);
		else
			b.ensure('firewall', 'zone', 'orbo_wwan', zv);

		let fwd = false;

		for (let s in U.sections(cfg, 'firewall', 'forwarding'))
			if (U.opt(s, 'src') == 'lan' && U.opt(s, 'dest') == 'wwan')
				fwd = true;

		if (!fwd)
			b.ensure('firewall', 'forwarding', 'orbo_lan_wwan', { src: 'lan', dest: 'wwan' });
	}
	else
		b.remove('wireless', 'wwan');

	const d = inet.dual;

	if (inet.mode == 'dual' && d) {
		const names = [];

		for (let m in d.members) {
			const name = `${m.interface}_m${m.metric}_w${m.weight}`;

			b.ensure('mwan3', 'member', name, { interface: m.interface, metric: `${m.metric}`, weight: `${m.weight}` });
			b.ensure('mwan3', 'interface', m.interface, {
				enabled: '1',
				track_ip: d.track_ip,
				interval: `${d.interval}`,
				down: `${d.down}`,
				up: `${d.down}`,
			});
			push(names, name);
		}

		const policy = d.policy == 'failover' ? 'failover' : 'balanced';

		b.ensure('mwan3', 'policy', policy, { use_member: names, last_resort: 'unreachable' });

		if (b.has('mwan3', 'default_rule_v4'))
			b.set('mwan3', 'default_rule_v4', { use_policy: policy });
		else
			b.ensure('mwan3', 'rule', 'default_rule_v4', { dest_ip: '0.0.0.0/0', family: 'ipv4', use_policy: policy });

		if (b.has('mwan3', 'default_rule_v6'))
			b.set('mwan3', 'default_rule_v6', { use_policy: policy });
	}
}

function subnet_value(b, id, sub) {
	const cur = U.iface_cidr(b.cfg?.network?.[id]);

	if (cur && cur.address == sub.address && cur.mask == sub.mask)
		return;

	b.set('network', id, { ipaddr: `${sub.address}/${sub.mask}`, netmask: '' });
}

function lan_ops(b, lan) {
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
		const dns = lan.dns;

		b.set('dhcp', dnsmasq['.name'], {
			domain: lan.domain,
			local: `/${lan.domain}/`,
			noresolv: dns.mode == 'provider' ? '' : '1',
			server: dns.mode == 'encrypted' ? ENCRYPTED_DNS : dns.mode == 'custom' ? dns.servers : [],
		});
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

			b.ensure('wireless', 'wifi-iface', name, {
				device: radio,
				mode: 'ap',
				network,
				ssid: n.band_ssids?.[band] ?? n.ssid,
				encryption: enc,
				key: n.encryption == 'none' ? '' : (n.key ?? ''),
				disabled: n.enabled === false ? '1' : '',
				hidden: n.hidden ? '1' : '',
				isolate: network == 'lan' ? '' : '1',
			});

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

/** A UCI value from the ticket (string, or list of strings, without newlines), else null. */
function ticket_value(v) {
	if (is_str(v))
		return has_newline(v) ? null : v;

	if (type(v) == 'array' && length(v) && length(filter(v, (x) => is_str(x) && !has_newline(x))) == length(v))
		return v;

	return null;
}

/** The backhaul channel carried by the ticket ("36"), or null (absent, `auto`, malformed). */
function backhaul_channel(m) {
	const c = type(m?.channel) == 'int' ? `${m.channel}` : m?.channel;

	return is_str(c) && match(c, /^[0-9]{1,3}$/) && +c > 0 ? c : null;
}

/**
 * Roaming settings of the main router (ticket `wifi.roaming`): the home network's 802.11r/k/v
 * options on the node's home access points, and the usteer section's options (the first usteer
 * section, else a new `usteer.orbo`). Only known AP options and plain UCI values are taken.
 */
function roaming_ops(b, roaming) {
	if (type(roaming) != 'object')
		return;

	const ap = {};

	for (let k in ROAM_AP_OPTS) {
		const v = roaming.ap?.[k];

		if (is_str(v) && length(v) && !has_newline(v))
			ap[k] = v;
	}

	if (length(ap)) {
		const names = map(BANDS, (band) => `${IFACE_PREFIX.lan}_${band}`);

		for (let s in U.sections(b.cfg, 'wireless', 'wifi-iface'))
			if ((U.opt(s, 'mode') ?? 'ap') == 'ap' && network_of(s) == 'lan' && !(s['.name'] in names))
				push(names, s['.name']);

		for (let name in names)
			if (b.has('wireless', name))
				b.set('wireless', name, ap);
	}

	const values = {};

	if (type(roaming.usteer) == 'object')
		for (let k, v in roaming.usteer)
			if (match(k, UCI_OPTION) && ticket_value(v) != null)
				values[k] = ticket_value(v);

	if (length(values)) {
		const s = U.sections(b.cfg, 'usteer', 'usteer')[0];

		if (s)
			b.set('usteer', s['.name'], values);
		else
			b.ensure('usteer', 'usteer', 'orbo', values);
	}
}

function mesh_node_ops(b, mesh, ticket) {
	const cfg = b.cfg;
	const per_band = radio_per_band(cfg);
	const backhaul = ticket?.wifi?.mesh;
	const radio = per_band[backhaul?.band] ?? per_band['5g'] ?? radios_of(cfg)[0]?.radio;
	const wired = mesh.backhaul == 'wired';

	if (radio) {
		b.ensure('wireless', 'wifi-iface', 'mesh0', {
			device: radio,
			mode: 'mesh',
			mesh_id: mesh.mesh_id,
			encryption: ticket?.mesh_key ? 'sae' : 'none',
			key: ticket?.mesh_key ?? '',
			network: 'lan',
			disabled: wired ? '1' : '',
		});

		if (!wired) {
			const values = { disabled: '' };
			const channel = backhaul_channel(backhaul);

			// 802.11s peers only meet on one channel: the main router's backhaul channel.
			if (channel != null && radio == per_band[backhaul.band])
				values.channel = channel;

			b.set('wireless', radio, values);
		}
	}

	if (b.has('network', 'lan'))
		b.set('network', 'lan', { proto: 'dhcp', ipaddr: '', netmask: '', gateway: '', dns: [] });

	if (b.has('dhcp', 'lan'))
		b.set('dhcp', 'lan', { ignore: '1' });

	for (let wan in ['wan', 'wan2', 'wan6'])
		if (b.has('network', wan))
			b.set('network', wan, { disabled: '1' });

	// The main router's Wi-Fi networks, when the ticket carries them.
	if (type(ticket?.wifi?.networks) == 'array')
		wifi_ops(b, ticket.wifi);

	roaming_ops(b, ticket?.wifi?.roaming);
}

/** Networks a plan's Wi-Fi serves besides `lan` ({ guest: true }). */
function wifi_used(wifi) {
	const out = {};

	for (let n in arr(wifi?.networks))
		if (n?.network in ['guest', 'iot'])
			out[n.network] = true;

	return out;
}

/** The ops `stage` makes for a valid plan, against snapshot `ctx.cfg`. */
function plan_ops(plan, ctx) {
	const b = U.builder(ctx.cfg);

	if (plan.mesh.mode == 'node')
		mesh_node_ops(b, plan.mesh, ctx.ticket);
	else {
		const roles = plan.ports.roles;

		P.port_ops(b, ctx.ports, roles, wifi_used(plan.wifi));
		internet_ops(b, ctx.ports, roles, plan.internet);
		lan_ops(b, plan.lan);
		wifi_ops(b, plan.wifi);
	}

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
	steps_of,
	defaults_of,
	validate_plan,
	reconnect_of,
	wifi_qr,
	plan_ops,
	restore_ops,
	archive_entries
};
