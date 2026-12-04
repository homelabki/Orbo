// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// rpcd ucode plugin: ubus object `orbo.homeassistant` (#258, docs/api.md): Home Assistant over MQTT
// discovery. Settings › Integrations reads and saves the broker settings and tests the connection
// here; publishing is done by /usr/libexec/orbo-homeassistant (cron, hotplug, and the procd listener
// when commands are on). The password and the CA certificate are kept root-only in /etc/orbo
// (0600), never in UCI, and are never returned. The settings are not network configuration: they
// are written directly (no safe apply). Commands from Home Assistant that change the network do go
// through safe apply (see the runner).

'use strict';

import { readfile, open, mkdir, unlink, access, popen, chmod } from 'fs';
import { connect } from 'ubus';
import { cursor } from 'uci';
import * as H from 'orbo.homeassistant';

const RUN = getenv('ORBO_HA_DIR') ?? H.RUN_DIR;
const SECRET = getenv('ORBO_HA_SECRET') ?? H.SECRET;
const CA = getenv('ORBO_HA_CA') ?? H.CA_FILE;
const RUNNER = '/usr/libexec/orbo-homeassistant';
const INIT = '/etc/init.d/orbo-homeassistant';

let conn = null;

function bus() {
	conn ??= connect(null, 10);
	return conn;
}

function fail(req, kind, message, fields) {
	const error = { kind, message };

	if (fields)
		error.fields = fields;

	req.reply({ error }, kind == 'invalid' ? UBUS_STATUS_INVALID_ARGUMENT : UBUS_STATUS_UNKNOWN_ERROR);
	return null;
}

function guard(fn) {
	return (req) => {
		try {
			return fn(req, req.args ?? {});
		}
		catch (e) {
			warn(`orbo.homeassistant: ${e}\n${e?.stacktrace?.[0]?.context ?? ''}\n`);
			return fail(req, 'unknown', `${e}`);
		}
	};
}

function write(path, data) {
	const f = open(path, 'w', 0600);

	if (!f)
		return false;

	f.write(data);
	f.close();
	chmod(path, 0600);

	return true;
}

function load(path) {
	try {
		return json(readfile(path) ?? 'null');
	}
	catch (e) {
		return null;
	}
}

/** Which mosquitto client is installed: null, 'nossl' or 'ssl' (TLS needs the latter). */
function client() {
	if (!access(H.PUB))
		return null;

	return match(readfile('/lib/apk/db/installed') ?? '', /(^|\n)P:(mosquitto-client-ssl|libmosquitto-ssl)\n/) ? 'ssl' : 'nossl';
}

function listener_running() {
	try {
		const l = bus().call('service', 'list', { name: 'orbo-homeassistant' });

		for (let n, i in l?.['orbo-homeassistant']?.instances ?? {})
			if (i?.running)
				return true;
	}
	catch (e) {
		conn = null;
	}

	return false;
}

function status() {
	const s = H.settings(cursor().get_all('orbo', 'homeassistant'));
	const out = {
		settings: s,
		password_set: length(readfile(SECRET) ?? '') > 0,
		ca_set: !!access(CA),
		client: client(),
		listening: H.listens(s) ? listener_running() : false,
	};
	const last = load(`${RUN}/last.json`);

	if (s.node_id)
		out.topics = H.topics(s);

	if (type(last) == 'object')
		out.last = last;

	return out;
}

function m_status(req) {
	return status();
}

function lan_mac() {
	return trim(readfile('/sys/class/net/br-lan/address') ?? readfile('/sys/class/net/eth0/address') ?? '');
}

function spawn(args) {
	system(`${RUNNER} ${args} </dev/null >/dev/null 2>&1 &`);
}

function m_configure(req, args) {
	const c = cursor();
	const before = H.settings(c.get_all('orbo', 'homeassistant'));
	const r = H.check(before, args);
	const s = r[0];

	if (length(r[1]))
		return fail(req, 'invalid', 'invalid settings, nothing was saved', r[1]);

	if (s.enabled && s.tls && client() == 'nossl')
		return fail(req, 'invalid', 'TLS needs mosquitto-client-ssl', { tls: 'needs-ssl' });

	s.node_id ||= H.node_id(lan_mac(), readfile('/dev/urandom', 6));

	if (c.get('orbo', 'homeassistant') != 'homeassistant') {
		c.delete('orbo', 'homeassistant');
		c.set('orbo', 'homeassistant', 'homeassistant');
	}

	for (let k, v in H.uci_values(s))
		c.set('orbo', 'homeassistant', k, v);

	c.commit('orbo');
	mkdir('/etc/orbo', 0700);

	if (args.password != null) {
		if (args.password == '')
			unlink(SECRET);
		else
			write(SECRET, args.password);
	}

	if (args.ca != null) {
		if (args.ca == '')
			unlink(CA);
		else
			write(CA, args.ca);
	}

	// The listener (commands) runs only while H.listens(); the init script decides.
	system(`${INIT} restart </dev/null >/dev/null 2>&1`);

	if (s.enabled)
		spawn('publish --discovery');
	else if (args.forget === true)
		spawn('forget');
	else if (before.enabled)
		spawn('offline');

	return status();
}

/** Test the connection with the settings given (stored ones for what is absent): one message to <base>/test. */
function m_test(req, args) {
	const cur = H.settings(cursor().get_all('orbo', 'homeassistant'));
	const r = H.check(cur, { ...args, enabled: false });

	if (length(r[1]))
		return fail(req, 'invalid', 'invalid settings', r[1]);

	const s = r[0];

	if (s.host == '')
		return fail(req, 'invalid', 'no broker', { host: 'required' });

	const kind = client();

	if (!kind)
		return { ok: false, error: 'not-installed' };

	if (s.tls && kind != 'ssl')
		return { ok: false, error: 'needs-ssl' };

	const dir = `${RUN}/test`;
	const ca = args.ca != null && args.ca != '' ? `${dir}/ca.pem` : null;

	mkdir('/var/run/orbo', 0700);
	mkdir(RUN, 0700);
	mkdir(dir, 0700);

	if (ca)
		write(ca, args.ca);

	const stored_ca = args.ca == null && access(CA) ? CA : null;

	write(`${dir}/mosquitto_pub`, H.client_options(s, args.password ?? rtrim(readfile(SECRET) ?? '', '\n'), ca ?? stored_ca));

	const p = popen(H.pub_cmd(dir, H.pub_args(`orbo/${s.node_id || 'orbo_test'}/test`, { message: 'test' }), 8), 'r');
	const out = p ? p.read('all') : '';

	p?.close();
	unlink(`${dir}/mosquitto_pub`);

	if (ca)
		unlink(ca);

	const res = H.pub_result(out);
	const reply = { ok: res.ok };

	if (!res.ok) {
		reply.error = res.error;

		if (res.message)
			reply.message = res.message;
	}

	return reply;
}

return {
	'orbo.homeassistant': {
		status: { args: {}, call: guard(m_status) },
		configure: {
			args: {
				enabled: true, host: '', port: 0, username: '', password: '', tls: true, tls_insecure: true,
				ca: '', prefix: '', interval: 0, trackers: '', commands: true, forget: true,
			},
			call: guard(m_configure),
		},
		test: {
			// The whole form is sent; only the connection fields matter here.
			args: {
				enabled: true, host: '', port: 0, username: '', password: '', tls: true, tls_insecure: true,
				ca: '', prefix: '', interval: 0, trackers: '', commands: true,
			},
			call: guard(m_test),
		},
	},
};
