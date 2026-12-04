// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Pure logic of the Home Assistant integration (#258): MQTT discovery so Home Assistant finds the
// router's entities without a custom component. Settings and their checks, the mosquitto client
// options file, the discovery document, the state message, command topics and the Wi-Fi ops a
// command stages. No I/O and no native modules (router/tests/unit runs it with a plain ucode).
// Used by the plugin (router/ucode/orbo-homeassistant.uc) and the runner
// (router/libexec/orbo-homeassistant). Installed as /usr/share/ucode/orbo/homeassistant.uc.
//
// Topics (`<base>` = `orbo/<node_id>`):
//   <prefix>/device/<node_id>/config   discovery (one retained message for the whole device, HA 2024.12+)
//   <base>/status                      availability: online / offline (retained; the listener's will)
//   <base>/state                       every value in one retained JSON message
//   <base>/cmd/wifi/<section>          ON / OFF   (commands on only)
//   <base>/cmd/pause/<mac12>           ON / OFF
//   <base>/cmd/group/<id>              ON / OFF
//   <base>/cmd/reboot                  PRESS

'use strict';

// Exports are listed at the end (`export { … }`): the ucode of OpenWrt 25.12.6 fails to parse
// `export function`.

/** Where the password and the CA certificate live: root only (0600), never in UCI, never returned. */
const SECRET = '/etc/orbo/homeassistant.secret';
const CA_FILE = '/etc/orbo/homeassistant-ca.pem';
const SYSTEM_CA = '/etc/ssl/certs/ca-certificates.crt';
/** Runtime files (RAM): the mosquitto client options, the last discovery, the last result. */
const RUN_DIR = '/var/run/orbo/homeassistant';

const DEFAULTS = {
	enabled: false,
	host: '',
	port: 1883,
	username: '',
	tls: false,
	tls_insecure: false,
	prefix: 'homeassistant',
	interval: 60,
	trackers: 'named',
	commands: false,
	node_id: '',
};

const INTERVALS = [30, 60];
const TRACKERS = ['named', 'all', 'none'];
const MAX_TRACKERS = 200;
const MAX_CA = 16384;
/** Discovery is sent again at least this often (a broker without persistence forgets it on restart). */
const REDISCOVER = 900;

const HOST = /^[A-Za-z0-9]([A-Za-z0-9.-]{0,251}[A-Za-z0-9])?$/;
const IPV6 = /^[0-9A-Fa-f:.]{2,45}$/;
const PREFIX = /^[A-Za-z0-9_-]+(\/[A-Za-z0-9_-]+)*$/;
const NODE = /^[a-z0-9_]{1,40}$/;
const SECTION = /^[A-Za-z0-9_]{1,64}$/;
const CONTROL = /[[:cntrl:]]/;

/* ── settings ────────────────────────────────────────────────────────── */

const flag = (v) => v === true || v === 1 || v === '1' || v === 'true' || v === 'on' || v === 'yes';

/** The `orbo.homeassistant` UCI section (null when missing) → settings with defaults. */
function settings(s) {
	const out = { ...DEFAULTS };

	if (type(s) != 'object')
		return out;

	out.enabled = flag(s.enabled);
	out.host = type(s.host) == 'string' ? trim(s.host) : '';
	out.port = +(s.port ?? 0) >= 1 && +s.port <= 65535 ? +s.port : (flag(s.tls) ? 8883 : 1883);
	out.username = type(s.username) == 'string' ? s.username : '';
	out.tls = flag(s.tls);
	out.tls_insecure = flag(s.tls_insecure);
	out.prefix = type(s.prefix) == 'string' && match(s.prefix, PREFIX) ? s.prefix : DEFAULTS.prefix;
	out.interval = +s.interval in INTERVALS ? +s.interval : DEFAULTS.interval;
	out.trackers = s.trackers in TRACKERS ? s.trackers : DEFAULTS.trackers;
	out.commands = flag(s.commands);
	out.node_id = type(s.node_id) == 'string' && match(s.node_id, NODE) ? s.node_id : '';

	return out;
}

function valid_host(h) {
	if (type(h) != 'string' || h == '' || length(h) > 253)
		return false;

	return match(h, HOST) != null || (index(h, ':') >= 0 && match(h, IPV6) != null);
}

/**
 * Checks a `configure` call against the current settings: [settings, fields]. Absent arguments keep
 * their value. `password`: absent keeps it, '' clears it. `ca`: absent keeps it, '' removes it.
 */
function check(cur, args) {
	const out = { ...cur }, fields = {};
	const bool = (k) => {
		if (args[k] == null)
			return;

		if (type(args[k]) != 'bool')
			fields[k] = 'bad-value';
		else
			out[k] = args[k];
	};

	for (let k in ['enabled', 'tls', 'tls_insecure', 'commands'])
		bool(k);

	if (args.host != null) {
		const h = type(args.host) == 'string' ? trim(args.host) : null;

		if (h == null || (h != '' && !valid_host(h)))
			fields.host = 'bad-value';
		else
			out.host = h;
	}

	if (args.port != null) {
		if (type(args.port) != 'int' || args.port < 1 || args.port > 65535)
			fields.port = 'out-of-range';
		else
			out.port = args.port;
	}

	if (args.username != null) {
		if (type(args.username) != 'string' || match(args.username, CONTROL) || index(args.username, ' ') >= 0)
			fields.username = 'bad-value';
		else if (length(args.username) > 128)
			fields.username = 'too-long';
		else
			out.username = args.username;
	}

	if (args.password != null) {
		if (type(args.password) != 'string' || match(args.password, CONTROL))
			fields.password = 'bad-value';
		else if (length(args.password) > 256)
			fields.password = 'too-long';
	}

	if (args.prefix != null) {
		if (type(args.prefix) != 'string' || !match(args.prefix, PREFIX) || length(args.prefix) > 64)
			fields.prefix = 'bad-value';
		else
			out.prefix = args.prefix;
	}

	if (args.interval != null) {
		if (!(args.interval in INTERVALS))
			fields.interval = 'bad-value';
		else
			out.interval = args.interval;
	}

	if (args.trackers != null) {
		if (!(args.trackers in TRACKERS))
			fields.trackers = 'bad-value';
		else
			out.trackers = args.trackers;
	}

	if (args.ca != null) {
		if (type(args.ca) != 'string')
			fields.ca = 'bad-value';
		else if (length(args.ca) > MAX_CA)
			fields.ca = 'too-long';
		else if (args.ca != '' && index(args.ca, '-----BEGIN CERTIFICATE-----') < 0)
			fields.ca = 'bad-value';
	}

	if (out.enabled && out.host == '' && !fields.host)
		fields.host = 'required';

	return [out, fields];
}

/** UCI values of the settings (strings), for `set`; node_id only when known. */
function uci_values(s) {
	const out = {
		enabled: s.enabled ? '1' : '0',
		host: s.host,
		port: `${s.port}`,
		username: s.username,
		tls: s.tls ? '1' : '0',
		tls_insecure: s.tls_insecure ? '1' : '0',
		prefix: s.prefix,
		interval: `${s.interval}`,
		trackers: s.trackers,
		commands: s.commands ? '1' : '0',
	};

	if (s.node_id)
		out.node_id = s.node_id;

	return out;
}

/** A node id from the LAN bridge's MAC (`orbo_<12 hex>`), else from 6 random bytes. */
function node_id(mac, random) {
	const hex = lc(replace(mac ?? '', /[^0-9A-Fa-f]/g, ''));

	if (length(hex) == 12 && hex != '000000000000')
		return `orbo_${hex}`;

	let r = '';

	for (let i = 0; i < length(random ?? '') && length(r) < 12; i++)
		r += sprintf('%02x', ord(random, i));

	return length(r) == 12 ? `orbo_${r}` : 'orbo_router';
}

/* ── mosquitto client options ───────────────────────────────────────── */

/**
 * The options file mosquitto_pub / mosquitto_sub read from $XDG_CONFIG_HOME/<name> (one option per
 * line, the value is the rest of the line), so the password never shows on a command line.
 * `ca`: the path of a custom CA certificate (null: the system's CA bundle).
 */
function client_options(s, password, ca) {
	const lines = [`-h ${s.host}`, `-p ${s.port}`];

	if (s.username != '')
		push(lines, `-u ${s.username}`);

	if (s.username != '' && password != null && password != '')
		push(lines, `-P ${password}`);

	if (s.tls) {
		push(lines, `--cafile ${ca ?? SYSTEM_CA}`);

		if (s.tls_insecure)
			push(lines, '--insecure');
	}

	return join('\n', lines) + '\n';
}

/** What went wrong, from mosquitto_pub's output and exit code: an error code for the UI. */
function classify(out, rc, timed_out) {
	if (rc == 0 && !timed_out)
		return null;

	if (timed_out)
		return 'timeout';

	const o = lc(out ?? '');

	if (rc == 127 || index(o, 'not found') >= 0 && index(o, 'mosquitto_') >= 0)
		return 'not-installed';

	if (match(o, /not authori[sz]ed|bad user ?name or password|identifier rejected/))
		return 'auth';

	if (match(o, /tls|ssl|certificate|handshake/))
		return 'tls';

	if (match(o, /unknown host|name does not resolve|name or service not known|lookup/))
		return 'dns';

	if (index(o, 'connection refused') >= 0)
		return 'refused';

	if (match(o, /unreachable|no route|timed out/))
		return 'unreachable';

	return 'unknown';
}

/** First non-empty line of a tool's output (the message shown with an error), at most 200 characters. */
function first_line(out) {
	for (let l in split(out ?? '', '\n')) {
		l = trim(l);

		if (l != '')
			return substr(l, 0, 200);
	}

	return '';
}

/* ── state ───────────────────────────────────────────────────────────── */

const mac12 = (mac) => lc(replace(mac ?? '', /[^0-9A-Fa-f]/g, ''));

function mac_of12(m) {
	return uc(join(':', map([0, 2, 4, 6, 8, 10], (i) => substr(m, i, 2))));
}

/** Clients that get a device tracker: named in Orbo or with a fixed IP ('named'), all, or none. */
function tracked(clients, mode) {
	if (mode == 'none')
		return [];

	const out = [];

	for (let c in clients ?? []) {
		if (type(c?.mac) != 'string' || length(mac12(c.mac)) != 12)
			continue;

		if (mode == 'named' && !c.custom_name && !c.fixed_ip)
			continue;

		push(out, c);

		if (length(out) >= MAX_TRACKERS)
			break;
	}

	return out;
}

/**
 * Wi-Fi networks as the Wi-Fi screen shows them (ui/src/routes/wifi/model.ts readNets): access
 * points grouped by network and SSID. → [{ key (first section), ssid, network, sections, radios, on }].
 */
function wifi_nets(wireless) {
	const out = [], by = {};

	for (let name in sort(keys(wireless ?? {}))) {
		const s = wireless[name];

		if (s?.['.type'] != 'wifi-iface' || (s.mode ?? 'ap') != 'ap' || !match(name, SECTION))
			continue;

		const network = type(s.network) == 'array' ? (s.network[0] ?? '') : split(trim(s.network ?? ''), /\s+/)[0];
		const k = `${network}|${s.ssid ?? ''}`;
		let n = by[k];

		if (!n) {
			n = by[k] = { key: name, ssid: s.ssid ?? '', network, sections: [], radios: [], on: false };
			push(out, n);
		}

		push(n.sections, name);

		if (s.device && !(s.device in n.radios))
			push(n.radios, s.device);

		if (s.disabled != '1')
			n.on = true;
	}

	const rank = (n) => ({ lan: 0, guest: 1, iot: 2 })[n.network] ?? 9;

	return sort(out, (a, b) => rank(a) - rank(b));
}

/** The ops that turn the Wi-Fi network holding `section` on or off on every band (like the Wi-Fi screen). */
function wifi_ops(wireless, section, on) {
	for (let n in wifi_nets(wireless)) {
		if (!(section in n.sections))
			continue;

		const ops = map(n.sections, (s) => ({ op: 'set', config: 'wireless', section: s, values: { disabled: on ? '' : '1' } }));

		// A radio serving an enabled network must be on.
		if (on)
			for (let r in n.radios)
				if (wireless[r]?.disabled == '1')
					push(ops, { op: 'set', config: 'wireless', section: r, values: { disabled: '' } });

		return [ops, n];
	}

	return [null, null];
}

const rate = (bytes) => bytes == null ? null : int(bytes * 8 / 10000 + 0.5) / 100;

/** Latest quality sample of the uplink carrying traffic (a minute old at most + one run). */
function latest_quality(ring, now) {
	let best = null;

	for (let id in ['wan', 'wan2', 'wwan']) {
		const s = ring?.uplinks?.[id]?.samples;
		const last = type(s) == 'array' ? s[-1] : null;

		if (last?.state == 'up' && now - last.t <= 180 && (best == null || last.t > best.t))
			best = last;
	}

	return best;
}

function iso_utc(t) {
	const d = gmtime(t);

	return sprintf('%04d-%02d-%02dT%02d:%02d:%02d+00:00', d.year, d.mon, d.mday, d.hour, d.min, d.sec);
}

/**
 * The state message from what the runner read (each part may be null):
 * { wan: WanOverview, traffic: TrafficSummary, clients: Client[], quality: ring, uptime (s), now,
 *   wireless: UCI, parental: ParentalStatus }.
 */
function state(s, d) {
	const out = {};
	const uplinks = d.wan?.uplinks ?? [];
	const live = filter(uplinks, (u) => u?.up && (u.mwan3 == null || u.mwan3 == 'online'));

	out.internet = length(live) ? 'ON' : 'OFF';

	const v4 = live[0]?.ipv4?.address ?? filter(uplinks, (u) => u?.up)[0]?.ipv4?.address;

	if (v4)
		out.wan_ip = v4;

	if (d.traffic?.rate) {
		out.down = rate(d.traffic.rate.down ?? 0);
		out.up = rate(d.traffic.rate.up ?? 0);
	}

	if (d.clients != null)
		out.clients = length(filter(d.clients, (c) => c?.online));

	if (d.uptime != null)
		out.last_boot = iso_utc(d.now - d.uptime - (d.now - d.uptime) % 60);

	const q = latest_quality(d.quality, d.now);

	if (q) {
		if (q.ms != null)
			out.latency = q.ms;

		if (q.jitter != null)
			out.jitter = q.jitter;

		if (q.loss != null)
			out.loss = q.loss;
	}

	out.home = {};

	for (let c in tracked(d.clients, s.trackers)) {
		if (!c.online)
			continue;

		const a = { name: c.name ?? c.mac, mac: uc(c.mac) };

		if (c.ipv4)
			a.ip = c.ipv4;

		if (c.network)
			a.network = c.network;

		if (c.connection?.type)
			a.connection = c.connection.type;

		if (c.connection?.ssid)
			a.ssid = c.connection.ssid;

		out.home[mac12(c.mac)] = a;
	}

	if (s.commands) {
		out.wifi = {};

		for (let n in wifi_nets(d.wireless))
			out.wifi[n.key] = n.on ? 'ON' : 'OFF';

		out.paused = {};

		for (let dev in d.parental?.devices ?? [])
			if (dev?.paused)
				out.paused[mac12(dev.mac)] = 'ON';

		out.groups = {};

		for (let g in d.parental?.groups ?? [])
			if (match(g?.id ?? '', SECTION))
				out.groups[g.id] = g.paused ? 'ON' : 'OFF';
	}

	return out;
}

/* ── discovery ───────────────────────────────────────────────────────── */

function base(s) {
	return `orbo/${s.node_id}`;
}

function topics(s) {
	const b = base(s);

	return {
		discovery: `${s.prefix}/device/${s.node_id}/config`,
		status: `${b}/status`,
		state: `${b}/state`,
		commands: `${b}/cmd/#`,
		test: `${b}/test`,
		birth: `${s.prefix}/status`,
	};
}

/** A sensor-like component reading `key` of the state (unknown when absent). */
function sensor(s, key, name, extra) {
	return {
		p: 'sensor',
		name,
		unique_id: `${s.node_id}_${key}`,
		value_template: `{{ value_json.get('${key}') }}`,
		expire_after: s.interval * 3,
		...(extra ?? {}),
	};
}

/**
 * The device discovery document: { dev, o, cmps, state_topic, availability_topic, qos }.
 * `info`: { name, model, sw (OpenWrt), version (Orbo), url (the Orbo UI) }.
 * `d`: what the state was built from (clients, wireless, parental) to list the per-client and
 * per-network entities.
 */
function discovery(s, info, d) {
	const t = topics(s), b = base(s);
	const cmps = {};

	cmps.internet = {
		p: 'binary_sensor', name: 'Internet', device_class: 'connectivity',
		unique_id: `${s.node_id}_internet`, value_template: '{{ value_json.internet }}',
		payload_on: 'ON', payload_off: 'OFF', expire_after: s.interval * 3,
	};
	cmps.down = sensor(s, 'down', 'Download speed', { device_class: 'data_rate', unit_of_measurement: 'Mbit/s', state_class: 'measurement', suggested_display_precision: 1 });
	cmps.up = sensor(s, 'up', 'Upload speed', { device_class: 'data_rate', unit_of_measurement: 'Mbit/s', state_class: 'measurement', suggested_display_precision: 1 });
	cmps.clients = sensor(s, 'clients', 'Connected devices', { state_class: 'measurement', icon: 'mdi:devices' });
	cmps.latency = sensor(s, 'latency', 'Latency', { device_class: 'duration', unit_of_measurement: 'ms', state_class: 'measurement' });
	cmps.jitter = sensor(s, 'jitter', 'Jitter', { device_class: 'duration', unit_of_measurement: 'ms', state_class: 'measurement' });
	cmps.loss = sensor(s, 'loss', 'Packet loss', { unit_of_measurement: '%', state_class: 'measurement', icon: 'mdi:lan-disconnect' });
	cmps.last_boot = sensor(s, 'last_boot', 'Last boot', { device_class: 'timestamp', entity_category: 'diagnostic' });
	cmps.wan_ip = sensor(s, 'wan_ip', 'WAN IPv4', { entity_category: 'diagnostic', icon: 'mdi:ip-network' });

	for (let c in tracked(d.clients, s.trackers)) {
		const m = mac12(c.mac);

		cmps[`t_${m}`] = {
			p: 'device_tracker',
			name: c.name ?? uc(c.mac),
			unique_id: `${s.node_id}_t_${m}`,
			value_template: `{{ 'home' if value_json.home['${m}'] is defined else 'not_home' }}`,
			payload_home: 'home',
			payload_not_home: 'not_home',
			source_type: 'router',
			json_attributes_topic: t.state,
			json_attributes_template: `{{ value_json.home['${m}'] | default({}) | tojson }}`,
		};

		if (s.commands)
			cmps[`pause_${m}`] = {
				p: 'switch',
				name: `Pause ${c.name ?? uc(c.mac)}`,
				unique_id: `${s.node_id}_pause_${m}`,
				icon: 'mdi:pause-circle-outline',
				command_topic: `${b}/cmd/pause/${m}`,
				value_template: `{{ value_json.paused.get('${m}', 'OFF') }}`,
				payload_on: 'ON', payload_off: 'OFF',
			};
	}

	if (s.commands) {
		for (let n in wifi_nets(d.wireless))
			cmps[`wifi_${n.key}`] = {
				p: 'switch',
				name: n.network == 'guest' ? `Guest Wi-Fi ${n.ssid}` : `Wi-Fi ${n.ssid}`,
				unique_id: `${s.node_id}_wifi_${n.key}`,
				icon: n.network == 'guest' ? 'mdi:wifi-star' : 'mdi:wifi',
				command_topic: `${b}/cmd/wifi/${n.key}`,
				value_template: `{{ value_json.wifi.get('${n.key}', 'OFF') }}`,
				payload_on: 'ON', payload_off: 'OFF',
			};

		for (let g in d.parental?.groups ?? [])
			if (match(g?.id ?? '', SECTION))
				cmps[`group_${g.id}`] = {
					p: 'switch',
					name: `Pause ${g.name ?? g.id}`,
					unique_id: `${s.node_id}_group_${g.id}`,
					icon: 'mdi:pause-circle-outline',
					command_topic: `${b}/cmd/group/${g.id}`,
					value_template: `{{ value_json.groups.get('${g.id}', 'OFF') }}`,
					payload_on: 'ON', payload_off: 'OFF',
				};

		cmps.reboot = {
			p: 'button', name: 'Restart', device_class: 'restart', entity_category: 'config',
			unique_id: `${s.node_id}_reboot`, command_topic: `${b}/cmd/reboot`, payload_press: 'PRESS',
		};
	}

	const dev = { ids: [s.node_id], name: info?.name ?? 'Orbo', mf: 'OpenWrt' };

	if (info?.model)
		dev.mdl = info.model;

	if (info?.sw)
		dev.sw = info.sw;

	if (info?.url)
		dev.cu = info.url;

	return {
		dev,
		o: { name: 'Orbo', ...(info?.version ? { sw: info.version } : {}), url: 'https://github.com/homelabki/Orbo' },
		cmps,
		state_topic: t.state,
		availability_topic: t.status,
		qos: 1,
	};
}

/**
 * Components that were announced before and are gone now: Home Assistant removes an entity of a
 * device discovery only when its component comes back with nothing but its platform.
 * `prev`: { key: platform } of the last discovery → the document with those added.
 */
function with_removed(doc, prev) {
	for (let k, p in prev ?? {})
		if (doc.cmps[k] == null && type(p) == 'string')
			doc.cmps[k] = { p };

	return doc;
}

/** { key: platform } of a document (what the next run compares with). */
function platforms(doc) {
	const out = {};

	for (let k, c in doc?.cmps ?? {})
		if (length(keys(c)) > 1)
			out[k] = c.p;

	return out;
}

/* ── commands ────────────────────────────────────────────────────────── */

/**
 * A received message ("<topic> <payload>", what `mosquitto_sub -v` prints) → a command, or null:
 * { kind: 'wifi', section, on } | { kind: 'pause', mac, on } | { kind: 'group', id, on } |
 * { kind: 'reboot' } | { kind: 'birth' } (Home Assistant came online: announce everything again).
 */
function parse_command(s, line) {
	const t = topics(s);
	const sp = index(line ?? '', ' ');
	const topic = sp < 0 ? (line ?? '') : substr(line, 0, sp);
	const payload = sp < 0 ? '' : trim(substr(line, sp + 1));

	if (topic == t.birth)
		return payload == 'online' ? { kind: 'birth' } : null;

	const pre = `${base(s)}/cmd/`;

	if (substr(topic, 0, length(pre)) != pre)
		return null;

	const parts = split(substr(topic, length(pre)), '/');
	const on = payload == 'ON' ? true : (payload == 'OFF' ? false : null);

	if (parts[0] == 'reboot' && length(parts) == 1)
		return payload == 'PRESS' ? { kind: 'reboot' } : null;

	if (length(parts) != 2 || on == null || !match(parts[1], SECTION))
		return null;

	switch (parts[0]) {
	case 'wifi':
		return { kind: 'wifi', section: parts[1], on };

	case 'pause':
		return length(parts[1]) == 12 && match(parts[1], /^[0-9a-f]{12}$/) ? { kind: 'pause', mac: mac_of12(parts[1]), on } : null;

	case 'group':
		return { kind: 'group', id: parts[1], on };
	}

	return null;
}

/** The English label of a command's change set (shown in Orbo's pending banner and event log). */
function label(cmd, what) {
	switch (cmd.kind) {
	case 'wifi':
		return `Home Assistant: Wi-Fi ${what ?? cmd.section} ${cmd.on ? 'on' : 'off'}`;

	case 'pause':
	case 'group':
		return `Home Assistant: ${cmd.on ? 'pause' : 'resume'} ${what ?? cmd.mac ?? cmd.id}`;
	}

	return 'Home Assistant';
}

/**
 * Whether to keep a change set Home Assistant applied, from `orbo.apply status` and whether the broker
 * answered after the change: 'keep', 'wait' or 'revert'. Kept only once no health check is pending or
 * failing (5 s at least) and the broker still answers: the same proof as a browser that can still
 * press Keep. Never kept when time runs out: rpcd's timer (or this 'revert') undoes it.
 */
function verdict(st, broker_ok, elapsed) {
	if (st?.state != 'confirming')
		return 'gone';

	for (let c in st.checks ?? [])
		if (c.status == 'fail')
			return 'revert';

	const pending = length(filter(st.checks ?? [], (c) => c.status == 'pending')) > 0;

	if (!pending && elapsed >= 5 && broker_ok)
		return 'keep';

	if ((st.seconds_left ?? 0) <= 5)
		return 'revert';

	return 'wait';
}

/* ── mosquitto_pub ────────────────────────────────────────────────────── */

const PUB = '/usr/bin/mosquitto_pub';
const SUB = '/usr/bin/mosquitto_sub';

/** A shell word. */
function q(s) {
	return "'" + replace(`${s}`, "'", "'\\''") + "'";
}

/** mosquitto_pub arguments: one message (from `file`, `message`, or empty), QoS 1. */
function pub_args(topic, opts) {
	let a = `-q 1 ${opts?.retain ? '-r ' : ''}-t ${q(topic)}`;

	if (opts?.file)
		a += ` -f ${q(opts.file)}`;
	else if (opts?.message != null)
		a += ` -m ${q(opts.message)}`;
	else
		a += ' -n';

	return a;
}

/**
 * The shell line that runs mosquitto_pub with the options file in `dir` and kills it after `wait`
 * seconds (it has no connect timeout of its own): its output, then a last line `rc:<exit code>`.
 */
function pub_cmd(dir, args, wait) {
	return `XDG_CONFIG_HOME=${q(dir)} ${PUB} ${args} </dev/null 2>&1 & p=$!; ( sleep ${wait ?? 10}; kill $p ) >/dev/null 2>&1 & w=$!; wait $p; r=$?; kill $w 2>/dev/null; echo "rc:$r"`;
}

/** pub_cmd's output → { rc, out, timed_out, error (classify), message }. */
function pub_result(text) {
	const lines = split(rtrim(text ?? ''), '\n');
	const m = match(lines[-1] ?? '', /^rc:([0-9]+)$/);
	const rc = m ? +m[1] : 1;
	const out = join('\n', m ? slice(lines, 0, -1) : lines);
	const timed_out = rc == 143;
	const error = classify(out, rc, timed_out);
	const r = { rc, ok: error == null };

	if (error) {
		r.error = error;
		r.message = first_line(out);
	}

	return r;
}

/** The init script runs the listener only when this is true. */
function listens(s) {
	return s.enabled && s.commands && s.host != '' && s.node_id != '';
}

export {
	SECRET, CA_FILE, SYSTEM_CA, RUN_DIR, DEFAULTS, REDISCOVER, MAX_TRACKERS,
	settings, check, uci_values, node_id, valid_host,
	client_options, classify, first_line,
	mac12, tracked, wifi_nets, wifi_ops, latest_quality, iso_utc, state,
	topics, discovery, with_removed, platforms,
	parse_command, label, verdict, listens,
	PUB, SUB, q, pub_args, pub_cmd, pub_result
};
