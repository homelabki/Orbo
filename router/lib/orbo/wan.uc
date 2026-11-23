// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Pure logic of the uplinks (rpcd plugin router/ucode/orbo-wan.uc, #28): the `status` overview from
// netifd and mwan3track, the `detect` probe output, the merged `wwanScan` list, and the generators
// that turn a `WizardInternet` (ui/src/api/types.ts) into `orbo.apply` change ops for `network`,
// `wireless`, `firewall`, `mwan3` and `orbo`. The wizard plugin (#35) calls the generators; they
// stage nothing themselves.
// No I/O and no native modules (router/tests/unit runs it with a plain ucode).
// Installed as /usr/share/ucode/orbo/wan.uc, imported as 'orbo.wan'.

'use strict';

// Exports are listed at the end (`export { … }`): the ucode of OpenWrt 25.12.6 fails to parse
// `export function`.

const UPLINKS = ['wan', 'wan2', 'wwan'];

/** Routing metric of each uplink in the main table (mwan3 needs distinct metrics). */
const METRIC = { wan: '10', wan2: '20', wwan: '30' };

/** Ping targets when a single uplink gets an mwan3 interface for the first time. */
const TRACK_DEFAULT = ['1.1.1.1', '9.9.9.9'];

/** mwan3 policy names: `WizardDual.policy` → section. `single` holds the one uplink otherwise. */
const POLICY = { failover: 'failover', balance: 'balanced' };
const POLICY_SINGLE = 'single';

/** mwan3 rules of the stock config that send traffic to a policy. Orbo points them all at its own. */
const RULES = ['default_rule_v4', 'default_rule_v6', 'https'];

const DEVICE = /^[A-Za-z0-9][A-Za-z0-9._@-]{0,14}$/;

/* ── small helpers ───────────────────────────────────────────────────── */

function opt(s, o) {
	const v = s?.[o];

	return type(v) == 'string' ? v : null;
}

function list(s, o) {
	const v = s?.[o];

	if (type(v) == 'array')
		return v;

	if (type(v) == 'string')
		return filter(split(v, /[ \t]+/), (x) => length(x));

	return [];
}

function sections(cfg, config, type_) {
	const out = [];

	for (let name, s in cfg?.[config] ?? {})
		if (type(s) == 'object' && (type_ == null || s['.type'] == type_))
			push(out, s);

	return sort(out, (a, b) => (a['.index'] ?? 0) - (b['.index'] ?? 0));
}

function find(cfg, config, type_, o, v) {
	for (let s in sections(cfg, config, type_))
		if (s[o] == v)
			return s;

	return null;
}

function is_empty(v) {
	return v == null || (type(v) == 'string' && !length(v)) || (type(v) == 'array' && !length(v));
}

function same_value(cur, v) {
	if (type(v) == 'array')
		return type(cur) == 'array' ? join('\x00', cur) == join('\x00', v) : (!length(v) && cur == null);

	if (is_empty(v))
		return cur == null;

	return type(cur) == 'string' && cur == v;
}

function copy(v) {
	return json(sprintf('%J', v ?? null));
}

/** "a.b.c.d" → prefix length (255.255.255.0 → 24), null when not a contiguous mask. */
function mask_bits(dotted) {
	const p = split(dotted ?? '', '.');

	if (length(p) != 4)
		return null;

	let bits = 0, ended = false;

	for (let x in p) {
		let n = +x;

		if (type(n) != 'int' || n < 0 || n > 255)
			return null;

		for (let i = 7; i >= 0; i--) {
			if (n & (1 << i)) {
				if (ended)
					return null;

				bits++;
			}
			else
				ended = true;
		}
	}

	return bits;
}

function valid_device(d) {
	return type(d) == 'string' && match(d, DEVICE) != null && index(d, '..') < 0;
}

/* ── status (`orbo.wan status`) ──────────────────────────────────────── */

/** UCI `proto` → `UplinkProto`. */
function proto_of(p) {
	if (p == 'pppoe' || p == 'static' || p == 'dhcp')
		return p;

	if (p in ['modemmanager', 'qmi', 'mbim', 'ncm', '3g', 'wwan'])
		return 'modem';

	return 'dhcp';
}

/** Interface of `dump` (netifd `network.interface dump`) by name. */
function dump_entry(dump, name) {
	for (let i in dump?.interface ?? [])
		if (i?.interface == name)
			return i;

	return null;
}

/** Stock `policy` name → `WanOverview.policy`; other policies by their member metrics. */
function mwan3_policy(cfg) {
	const name = opt(cfg?.mwan3?.default_rule_v4, 'use_policy');

	if (name == null || name == POLICY_SINGLE)
		return null;

	if (name == 'failover')
		return 'failover';

	if (name == 'balanced')
		return 'balance';

	const metrics = {};
	let n = 0;

	for (let m in list(cfg?.mwan3?.[name], 'use_member')) {
		const s = cfg?.mwan3?.[m];

		if (s == null)
			continue;

		metrics[opt(s, 'metric') ?? '1'] = true;
		n++;
	}

	if (n < 2)
		return null;

	return length(keys(metrics)) > 1 ? 'failover' : 'balance';
}

/**
 * mwan3 state of each uplink, from the mwan3track STATUS files (`track`: interface → file content,
 * absent when mwan3track does not run for it) and netifd's `up`. An online member that the default
 * policy does not use right now (a lower metric is online) is `standby`.
 */
function mwan3_states(cfg, track, up) {
	const out = {};

	for (let id in UPLINKS) {
		const s = cfg?.mwan3?.[id];

		if (s == null || s['.type'] != 'interface')
			continue;

		const raw = track?.[id];
		let st;

		if (opt(s, 'enabled') != '1')
			st = 'disabled';
		else if (raw == 'online' || raw == 'disconnecting')
			st = 'online';
		else if (raw == 'offline' || raw == 'connecting')
			st = 'offline';
		else if (raw == 'disabled')
			st = 'disabled';
		else
			st = up?.[id] ? 'online' : 'offline';

		if (st == 'online' && !up?.[id])
			st = 'offline';

		out[id] = st;
	}

	const policy = opt(cfg?.mwan3?.default_rule_v4, 'use_policy');
	const metric = {};
	let best = null;

	for (let m in list(cfg?.mwan3?.[policy], 'use_member')) {
		const s = cfg?.mwan3?.[m], id = opt(s, 'interface');

		if (!(id in UPLINKS))
			continue;

		const v = +(opt(s, 'metric') ?? '1');

		metric[id] = metric[id] != null ? min(metric[id], v) : v;

		if (out[id] == 'online')
			best = best != null ? min(best, v) : v;
	}

	for (let id, v in metric)
		if (out[id] == 'online' && best != null && v > best)
			out[id] = 'standby';

	return out;
}

/** `WanStatus` of uplink `id`, or null when it is not configured (no section, or `disabled 1`). */
function uplink_status(cfg, dump, id, mwan3) {
	const s = cfg?.network?.[id];

	if (s == null || s['.type'] != 'interface' || opt(s, 'disabled') == '1')
		return null;

	const live = dump_entry(dump, id);
	const st = { interface: id, proto: proto_of(opt(s, 'proto')), up: !!live?.up, dns: [] };
	const name = opt(cfg?.orbo?.[id], 'name');

	if (name)
		st.name = name;

	let device = id == 'wwan' ? (live?.device ?? live?.l3_device) : opt(s, 'device');

	if (device) {
		st.device = device;

		if (id != 'wwan') {
			const port = split(device, '.')[0];

			st.port = opt(cfg?.orbo?.[`port_${replace(port, /[^A-Za-z0-9_]/g, '_')}`], 'label') ?? port;
		}
	}

	if (live?.up) {
		if (live.uptime != null)
			st.uptime = live.uptime;

		const a = live['ipv4-address']?.[0];

		if (a?.address) {
			st.ipv4 = { address: a.address, mask: a.mask ?? 32 };

			for (let r in live.route ?? [])
				if (r?.target == '0.0.0.0' && r?.mask == 0 && r?.nexthop && r.nexthop != '0.0.0.0') {
					st.ipv4.gateway = r.nexthop;
					break;
				}

			if (st.ipv4.gateway == null && a.ptpaddress)
				st.ipv4.gateway = a.ptpaddress;
		}

		st.dns = [...(live['dns-server'] ?? [])];
	}

	// The delegated prefix sits on the DHCPv6 sibling (`wan6`, or netifd's alias `wan_6`).
	for (let n in [id, `${id}6`, `${id}_6`]) {
		const p = dump_entry(dump, n)?.['ipv6-prefix']?.[0];

		if (dump_entry(dump, n)?.up && p?.address) {
			st.ipv6_prefix = { address: p.address, mask: p.mask };
			break;
		}
	}

	if (mwan3?.[id])
		st.mwan3 = mwan3[id];

	return st;
}

/** `WanOverview` from a UCI snapshot, netifd's dump, mwan3track states and the detected modems. */
function overview(cfg, dump, track, modems) {
	const up = {};

	for (let id in UPLINKS)
		up[id] = !!dump_entry(dump, id)?.up;

	const states = mwan3_states(cfg, track, up);
	const uplinks = [];

	for (let id in UPLINKS) {
		const st = uplink_status(cfg, dump, id, states);

		if (st)
			push(uplinks, st);
	}

	const r = { uplinks, modems: modems ?? [] };
	const policy = mwan3_policy(cfg);

	if (policy)
		r.policy = policy;

	return r;
}

/* ── modems (ModemManager's mmcli -J) ────────────────────────────────── */

/** Modem paths from `mmcli -L -J`. */
function modem_paths(j) {
	return filter(j?.['modem-list'] ?? [], (p) => type(p) == 'string' && length(p));
}

/** `ModemInfo` from `mmcli -m <path> -J`, null when unusable. */
function modem_info(j) {
	const g = j?.modem?.generic;
	const device = g?.device;

	if (type(device) != 'string' || !length(device))
		return null;

	const m = { device };
	const model = join(' ', filter([g.manufacturer, g.model], (x) => type(x) == 'string' && length(x) && x != '--'));

	if (length(model))
		m.model = model;

	if (g['unlock-required'] == 'sim-pin')
		m.pin_required = true;

	return m;
}

/* ── detect (`orbo.wan detect`) ──────────────────────────────────────── */

/**
 * Lease from the output of the udhcpc probe script (router/libexec/orbo-dhcp-probe: one JSON object
 * per event). Null when no `bound` event came.
 */
function parse_dhcp_probe(text) {
	let lease = null;

	for (let line in split(text ?? '', '\n')) {
		if (!length(trim(line)))
			continue;

		let e = null;

		try {
			e = json(line);
		}
		catch (err) {
			continue;
		}

		if (type(e) != 'object' || !(e.event in ['bound', 'renew']) || !e.ip)
			continue;

		let mask = e.mask != null && length(`${e.mask}`) ? +e.mask : mask_bits(e.subnet);

		if (type(mask) != 'int' || mask < 0 || mask > 32)
			mask = 32;

		lease = { address: e.ip, mask, dns: filter(split(e.dns ?? '', /[ \t]+/), (x) => length(x)) };

		const gw = filter(split(e.router ?? '', /[ \t]+/), (x) => length(x))[0];

		if (gw)
			lease.gateway = gw;
	}

	return lease;
}

/** PADO from `pppoe-discovery` output: { ac? } when an access concentrator answered, else null. */
function parse_pppoe(text) {
	let found = null;

	for (let line in split(text ?? '', '\n')) {
		const m = match(line, /^Access-Concentrator:[ \t]*(.*)$/);

		if (m) {
			found = {};

			if (length(trim(m[1])))
				found.ac = trim(m[1]);

			break;
		}

		if (match(line, /^AC-Ethernet-Address:/))
			found ??= {};
	}

	return found;
}

/** `WanDetect`. */
function detect_result(device, carrier, dhcp, pppoe) {
	const r = { device, carrier: !!carrier };

	if (dhcp)
		r.dhcp = dhcp;

	if (pppoe)
		r.pppoe = pppoe;

	if (dhcp)
		r.suggested = 'dhcp';
	else if (pppoe)
		r.suggested = 'pppoe';

	return r;
}

/* ── wwanScan (`orbo.wan wwanScan`) ──────────────────────────────────── */

function band_of(res) {
	if (res?.band in [2, '2', '2g'])
		return '2g';

	if (res?.band in [5, '5', '5g'])
		return '5g';

	if (res?.band in [6, '6', '6g'])
		return '6g';

	const mhz = +(res?.mhz ?? 0);

	if (mhz > 0)
		return mhz < 3000 ? '2g' : mhz < 5950 ? '5g' : '6g';

	const ch = +(res?.channel ?? 0);

	return ch > 14 ? '5g' : '2g';
}

/** rpcd-mod-iwinfo `encryption` object → `WwanScanResult.encryption`. */
function encryption_of(enc) {
	if (type(enc) != 'object' || !enc.enabled)
		return 'none';

	const auth = enc.authentication ?? [];
	const wpa = enc.wpa ?? [];

	if (length(enc.wep ?? []) && !length(wpa))
		return 'wep';

	if ('802.1x' in auth)
		return (3 in wpa) ? 'wpa3-eap' : 'wpa2-eap';

	if ('sae' in auth)
		return ('psk' in auth) ? 'sae-mixed' : 'sae';

	return 'psk2';
}

function quality_of(res) {
	const q = +(res?.quality ?? 0), qmax = +(res?.quality_max ?? 0);

	if (qmax > 0)
		return min(100, max(0, int(q * 100.0 / qmax + 0.5)));

	const sig = +(res?.signal ?? -100);

	return min(100, max(0, 2 * (sig + 100)));
}

const BAND_ORDER = ['2g', '5g', '6g'];

/**
 * `WwanScanResult[]` from per-radio `iwinfo scan` results ([{ radio, results }]): one row per SSID
 * (hidden networks: one per BSSID), strongest first, with every band the SSID was heard on.
 */
function merge_scan(per_radio) {
	const by = {}, order = [];

	for (let r in per_radio ?? []) {
		for (let res in r?.results ?? []) {
			if (type(res?.bssid) != 'string')
				continue;

			const ssid = type(res.ssid) == 'string' && length(res.ssid) ? res.ssid : null;
			const key = ssid != null ? `s:${ssid}` : `b:${lc(res.bssid)}`;
			const signal = +(res.signal ?? -100);
			const band = band_of(res);
			let row = by[key];

			if (row == null) {
				row = by[key] = { bands: {}, signal: -1000 };
				push(order, key);
			}

			row.bands[band] = true;

			if (signal > row.signal) {
				row.signal = signal;
				row.best = {
					bssid: uc(res.bssid),
					channel: +(res.channel ?? 0),
					quality: quality_of(res),
					encryption: encryption_of(res.encryption),
					radio: r.radio,
				};

				if (ssid != null)
					row.best.ssid = ssid;
			}
		}
	}

	const out = [];

	for (let k in order) {
		const row = by[k], b = row.best, res = {};

		if (b.ssid != null)
			res.ssid = b.ssid;

		res.bssid = b.bssid;
		res.bands = filter(BAND_ORDER, (x) => row.bands[x]);
		res.channel = b.channel;
		res.signal = row.signal;
		res.quality = b.quality;
		res.encryption = b.encryption;
		res.radio = b.radio;
		push(out, res);
	}

	return sort(out, (a, b) => b.signal - a.signal);
}

/* ── change ops ──────────────────────────────────────────────────────── */

/**
 * Op builder against a UCI snapshot ({ config: { section: { '.type', '.name', options… } } }), with
 * the same interface as the wizard's (`orbo.uciops` builder, #35): `cfg`, `section`, `has`, `set`,
 * `ensure`, `add`, `remove`, `ops`. Values already set are left out, a later `set` on the same
 * section merges into the earlier op, an empty string or list removes the option.
 */
function builder(cfg) {
	const out = [], pending = {}, deleted = {};
	const b = { cfg };

	b.section = (config, name) => {
		const k = `${config}.${name}`;

		if (deleted[k])
			return null;

		if (pending[k]?.op == 'add')
			return { '.type': pending[k].type, '.name': name, ...pending[k].values };

		return cfg?.[config]?.[name];
	};

	b.has = (config, name) => b.section(config, name) != null;

	b.set = (config, name, values) => {
		const k = `${config}.${name}`, base = cfg?.[config]?.[name];
		let op = pending[k];

		if (op == null) {
			op = { op: 'set', config, section: name, values: {} };
			push(out, op);
			pending[k] = op;
		}

		for (let o, v in values) {
			if (op.op == 'add') {
				if (is_empty(v))
					delete op.values[o];
				else
					op.values[o] = copy(v);
			}
			else if (same_value(base?.[o], v))
				delete op.values[o];
			else
				op.values[o] = copy(v);
		}
	};

	b.ensure = (config, type_, name, values) => {
		if (b.has(config, name))
			return b.set(config, name, values);

		const v = {};

		for (let o, x in values)
			if (!is_empty(x))
				v[o] = copy(x);

		const op = { op: 'add', config, type: type_, name, values: v };

		push(out, op);
		pending[`${config}.${name}`] = op;
		delete deleted[`${config}.${name}`];
	};

	b.add = (config, type_, values) => {
		const v = {};

		for (let o, x in values)
			if (!is_empty(x))
				v[o] = copy(x);

		push(out, { op: 'add', config, type: type_, values: v });
	};

	b.remove = (config, name) => {
		if (!b.has(config, name))
			return;

		const k = `${config}.${name}`;

		push(out, { op: 'delete', config, section: name });
		delete pending[k];
		deleted[k] = true;
	};

	b.ops = () => filter(out, (op) => op.op != 'set' || length(op.values));

	return b;
}

/** Zone section (by its `name` option) as the change set leaves it. */
function zone_named(b, name) {
	for (let s in sections(b.cfg, 'firewall', 'zone'))
		if (opt(s, 'name') == name && b.has('firewall', s['.name']))
			return b.section('firewall', s['.name']);

	if (name == 'wwan' && b.has('firewall', 'orbo_wwan'))
		return b.section('firewall', 'orbo_wwan');

	return null;
}

/**
 * `network.<wan|wan2>` for one wired (or 4G) uplink (`WizardUplink`). `port` is the device of the
 * port with that role (from the port roles), null to keep the configured one.
 */
function uplink_ops(b, u, port) {
	const id = u.interface;
	const values = {
		proto: u.proto == 'modem' ? 'modemmanager' : u.proto,
		metric: METRIC[id],
		username: '', password: '', ipaddr: '', netmask: '', gateway: '', dns: [],
		apn: '', pincode: '',
		disabled: '',
	};

	if (u.proto == 'pppoe') {
		values.username = u.pppoe?.username ?? '';
		values.password = u.pppoe?.password ?? '';

		if (port)
			values.device = u.pppoe?.vlan != null ? `${port}.${u.pppoe.vlan}` : port;
	}
	else if (u.proto == 'static') {
		values.ipaddr = `${u.static.address}/${u.static.mask}`;
		values.gateway = u.static.gateway;
		values.dns = [...(u.static.dns ?? [])];
	}
	else if (u.proto == 'modem') {
		values.device = u.modem?.device ?? '';
		values.apn = u.modem?.apn ?? '';
		values.pincode = u.modem?.pin ?? '';
		values.username = u.modem?.username ?? '';
		values.password = u.modem?.password ?? '';
	}

	if (u.proto != 'pppoe' && u.proto != 'modem' && port)
		values.device = port;

	b.ensure('network', 'interface', id, values);

	if (u.name)
		b.ensure('orbo', 'uplink', id, { name: u.name });
	else if (b.has('orbo', id))
		b.set('orbo', id, { name: '' });

	// The second wired uplink shares the stock `wan` zone (masquerade, input REJECT).
	if (id == 'wan2') {
		const zone = zone_named(b, 'wan');

		if (zone) {
			const nets = list(zone, 'network');

			if (!('wan2' in nets))
				b.set('firewall', zone['.name'], { network: [...nets, 'wan2'] });
		}
	}
}

/**
 * Upstream Wi-Fi (`WizardWwan`): a `sta` wifi-iface `wwan` on the radio, `network.wwan` (DHCP,
 * metric 30) and its own firewall zone `wwan` (masquerade, input and forward REJECT) with a
 * forwarding from `lan`. Null removes the sta interface.
 */
function wwan_ops(b, ww) {
	if (ww == null) {
		b.remove('wireless', 'wwan');

		if (b.has('network', 'wwan'))
			b.set('network', 'wwan', { disabled: '1' });

		return;
	}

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

	if (b.has('wireless', ww.radio))
		b.set('wireless', ww.radio, { disabled: '' });

	b.ensure('network', 'interface', 'wwan', { proto: 'dhcp', metric: METRIC.wwan, disabled: '' });

	const zv = { name: 'wwan', network: ['wwan'], input: 'REJECT', output: 'ACCEPT', forward: 'REJECT', masq: '1', mtu_fix: '1' };
	const zone = zone_named(b, 'wwan');

	if (zone)
		b.set('firewall', zone['.name'], zv);
	else
		b.ensure('firewall', 'zone', 'orbo_wwan', zv);

	for (let s in sections(b.cfg, 'firewall', 'forwarding'))
		if (opt(s, 'src') == 'lan' && opt(s, 'dest') == 'wwan')
			return;

	b.ensure('firewall', 'forwarding', 'orbo_lan_wwan', { src: 'lan', dest: 'wwan' });
}

function member_name(m) {
	return `${m.interface}_m${m.metric}_w${m.weight}`;
}

/** Points the stock rules (and `default_rule_v4`, created if missing) at `policy`. */
function rules_ops(b, policy) {
	for (let r in RULES)
		if (b.has('mwan3', r))
			b.set('mwan3', r, { use_policy: policy });

	if (!b.has('mwan3', 'default_rule_v4'))
		b.ensure('mwan3', 'rule', 'default_rule_v4', { dest_ip: '0.0.0.0/0', family: 'ipv4', use_policy: policy });
}

/** mwan3 interfaces of uplinks not in `used` are disabled. */
function disable_unused(b, used) {
	for (let id in UPLINKS)
		if (!(id in used) && b.section('mwan3', id)?.['.type'] == 'interface' && opt(b.section('mwan3', id), 'enabled') != '0')
			b.set('mwan3', id, { enabled: '0' });
}

/**
 * Dual WAN (`WizardDual`): one mwan3 interface per member (tracking with `track_ip`, `interval`,
 * `down`, `up` = `down`, `reliability 1`: one answering target is enough), members
 * `<if>_m<metric>_w<weight>`, the policy (`failover`: lowest metric first; `balanced`: same metric
 * shared by weight) with `last_resort default` (main routing table when every member is offline,
 * never a blackhole), and the stock rules pointed at it.
 */
function mwan3_ops(b, d) {
	const names = [], used = [];

	for (let m in d.members) {
		push(names, member_name(m));
		push(used, m.interface);

		b.ensure('mwan3', 'member', member_name(m), { interface: m.interface, metric: `${m.metric}`, weight: `${m.weight}` });
		b.ensure('mwan3', 'interface', m.interface, {
			enabled: '1',
			family: 'ipv4',
			track_ip: [...d.track_ip],
			reliability: '1',
			interval: `${d.interval}`,
			down: `${d.down}`,
			up: `${d.down}`,
		});
	}

	const policy = POLICY[d.policy] ?? 'failover';

	b.ensure('mwan3', 'policy', policy, { use_member: names, last_resort: 'default' });
	rules_ops(b, policy);
	disable_unused(b, used);
}

/**
 * One uplink and mwan3 installed: policy `single` with that uplink only and `last_resort default`,
 * so the stock rules (which point at `balanced`, whose members may be gone) can never blackhole it.
 */
function single_ops(b, id) {
	if (b.cfg?.mwan3 == null)
		return;

	const m = { interface: id, metric: 1, weight: 1 };

	if (b.section('mwan3', id)?.['.type'] == 'interface')
		b.set('mwan3', id, { enabled: '1', reliability: '1' });
	else
		b.ensure('mwan3', 'interface', id, { enabled: '1', family: 'ipv4', track_ip: TRACK_DEFAULT, reliability: '1' });

	b.ensure('mwan3', 'member', member_name(m), { interface: id, metric: '1', weight: '1' });
	b.ensure('mwan3', 'policy', POLICY_SINGLE, { use_member: [member_name(m)], last_resort: 'default' });
	rules_ops(b, POLICY_SINGLE);
	disable_unused(b, [id]);
}

/**
 * Everything the "Internet" step writes (`WizardInternet`, assumed valid). `ports` maps an uplink to
 * the device of its port, e.g. { wan: 'wan', wan2: 'lan1' }; null keeps the configured devices.
 */
function internet_ops(b, inet, ports) {
	for (let u in inet.uplinks ?? [])
		uplink_ops(b, u, ports?.[u.interface]);

	const configured = map(inet.uplinks ?? [], (u) => u.interface);

	if (inet.mode != 'dual' && !('wan2' in configured) && b.has('network', 'wan2') && !ports?.wan2)
		b.set('network', 'wan2', { disabled: '1' });

	wwan_ops(b, inet.wwan);

	if (inet.mode == 'dual' && inet.dual)
		mwan3_ops(b, inet.dual);
	else if (inet.mode == 'wwan')
		single_ops(b, 'wwan');
	else if (length(configured))
		single_ops(b, configured[0]);
}

/** Convenience: the ops `internet_ops` makes against snapshot `cfg`. */
function internet_plan_ops(cfg, inet, ports) {
	const b = builder(cfg);

	internet_ops(b, inet, ports);
	return b.ops();
}

export {
	UPLINKS,
	METRIC,
	TRACK_DEFAULT,
	POLICY,
	POLICY_SINGLE,
	RULES,
	mask_bits,
	valid_device,
	proto_of,
	dump_entry,
	mwan3_policy,
	mwan3_states,
	uplink_status,
	overview,
	modem_paths,
	modem_info,
	parse_dhcp_probe,
	parse_pppoe,
	detect_result,
	band_of,
	encryption_of,
	quality_of,
	merge_scan,
	builder,
	uplink_ops,
	wwan_ops,
	mwan3_ops,
	single_ops,
	internet_ops,
	internet_plan_ops
};
