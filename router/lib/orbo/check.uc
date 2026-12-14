// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Pure logic of the guided connection check (#357, `orbo.check`): the steps from the cable to a web page,
// what their results mean together, and the ping / traceroute / DNS lookup commands for a chosen host. The
// runner (router/libexec/orbo-check) does the work, only when somebody presses the button.
// No I/O. Installed as /usr/share/ucode/orbo/check.uc, imported as 'orbo.check'.

'use strict';

import { sh_quote } from 'orbo.files';

const DIR = '/tmp/orbo/check';

/** In order. Results: `ok`, `warn` (no answer, but what comes after works), `fail`, `skip`. */
const STEPS = ['link', 'address', 'gateway', 'internet', 'dns', 'web'];

/** Seconds after which a run or a tool that did not finish has died. */
const STALE = 90;

/** A public resolver asked directly when the router's own DNS does not answer. */
const DIRECT_DNS = '1.1.1.1';

const TOOLS = ['ping', 'trace', 'dns'];
const MAX_OUTPUT = 8192;

const DEVICE = /^[A-Za-z0-9][A-Za-z0-9._@-]{0,14}$/;

function valid_ip4(v) {
	return type(v) == 'string' && match(v, /^[0-9]{1,3}(\.[0-9]{1,3}){3}$/) != null && length(iptoarr(v) ?? []) == 4;
}

/** A host name or an IP address to give to a command: letters, digits, `.`, `-`, `:`; never a leading `-`. */
function valid_host(v) {
	if (type(v) != 'string' || !length(v) || length(v) > 253)
		return false;

	if (index(v, ':') >= 0)
		return match(v, /^[0-9A-Fa-f:.]+$/) != null && length(iptoarr(v) ?? []) == 16;

	if (match(v, /^[0-9.]+$/))
		return valid_ip4(v);

	for (let label in split(replace(v, /\.$/, ''), '.'))
		if (length(label) > 63 || !match(label, /^[A-Za-z0-9_]([A-Za-z0-9_-]*[A-Za-z0-9_])?$/))
			return false;

	return true;
}

/** The command of a tool, at most about 40 s. Null for an unknown tool or a bad host. */
function tool_cmd(kind, host) {
	if (!valid_host(host))
		return null;

	const h = sh_quote(host);

	switch (kind) {
	case 'ping':
		return `ping -c 5 -W 2 -w 12 ${h}`;
	case 'trace':
		return `traceroute -n -q 1 -w 2 -m 20 ${h}`;
	case 'dns':
		return `nslookup ${h} 127.0.0.1`;
	}

	return null;
}

/** Three pings to `target`; null when it is not an IPv4 address. */
function ping_cmd(target) {
	return valid_ip4(target) ? `ping -c 3 -W 2 -w 5 ${target}` : null;
}

/** busybox ping's output → { got, ms? } (median round trip). */
function parse_ping(out) {
	const rtt = [];

	for (let l in split(out ?? '', '\n')) {
		const m = match(l, /time=([0-9]+(\.[0-9]+)?) ?ms/);

		if (m)
			push(rtt, +m[1]);
	}

	const s = sort(rtt, (a, b) => a - b);

	return length(s) ? { got: length(s), ms: int(s[length(s) >> 1] * 10 + 0.5) / 10.0 } : { got: 0 };
}

/**
 * The line to check: the first uplink in use, else the first one; null when none is set up. A satellite or an
 * access point (`client`: netifd's entry of its upstream network) has that one line.
 */
function line_of(uplinks, client) {
	if (client)
		return { interface: 'satellite', up: !!client.up, proto: 'dhcp', device: client.l3_device ?? client.device,
			address: client['ipv4-address']?.[0]?.address,
			gateway: filter(client.route ?? [], (r) => r?.target == '0.0.0.0' && r?.mask == 0)[0]?.nexthop };

	const list = filter(uplinks ?? [], (u) => u.mwan3 != 'disabled');
	const u = filter(list, (x) => x.up && !(x.mwan3 in ['offline', 'standby']))[0] ??
		filter(list, (x) => x.up)[0] ?? list[0] ?? uplinks?.[0];

	if (!u)
		return null;

	const out = { interface: u.interface, up: !!u.up, proto: u.proto, device: u.device, address: u.ipv4?.address, gateway: u.ipv4?.gateway };

	if (u.ipv6_prefix)
		out.ipv6 = true;

	if (u.name)
		out.name = u.name;

	return out;
}

/** The uplinks that are down or failing while another one carries the traffic (dual WAN): their names. */
function down_lines(uplinks, line) {
	return map(filter(uplinks ?? [], (u) => u.interface != line?.interface && u.mwan3 && u.mwan3 != 'disabled' && (!u.up || u.mwan3 == 'offline')),
		(u) => u.name ?? u.interface);
}

/**
 * Where the chain breaks, from the results by step ({ status, … }) and the line: `none` (no uplink),
 * `cable`, `wifi` (the upstream Wi-Fi), `pppoe` (no session), `address`, `gateway`, `internet`, `dns-router`
 * (the router's own DNS, a public one answers), `dns`, `portal`, `web`, `backup` (works, on the other line) or
 * `ok`. What works further on excuses what did not answer before: many gateways ignore pings.
 */
function verdict(line, steps, down) {
	if (!line)
		return 'none';

	const st = (id) => steps[id]?.status;

	if (st('link') == 'fail')
		return line.interface == 'wwan' ? 'wifi' : 'cable';

	if (st('address') == 'fail')
		return line.proto == 'pppoe' ? 'pppoe' : 'address';

	if (steps.web?.portal)
		return 'portal';

	if (st('web') == 'ok')
		return length(down) ? 'backup' : 'ok';

	if (st('internet') != 'ok')
		return st('gateway') == 'ok' || line.gateway == null ? 'internet' : 'gateway';

	if (st('dns') == 'fail')
		return steps.dns?.direct ? 'dns-router' : 'dns';

	return 'web';
}

/** The results once the verdict is known: a failed ping before a step that works is only a `warn`. */
function settle(steps) {
	const works = steps.web?.status == 'ok' || steps.web?.portal;

	for (let id in ['gateway', 'internet'])
		if (steps[id]?.status == 'fail' && (works || (id == 'gateway' && steps.internet?.status == 'ok')))
			steps[id].status = 'warn';

	return steps;
}

/** A run or tool as saved: whether it is still going at `now`. */
function running(s, now) {
	return type(s) == 'object' && s.started != null && s.finished == null && now - s.started < STALE && now >= s.started;
}

/** `status`: { running, started?, finished?, line?, steps: [{ id, status, … }], verdict?, down?, tool? }. */
function view(run, tool, out, now) {
	const r = { running: running(run, now), steps: [] };

	for (let k in ['started', 'finished', 'verdict', 'host'])
		if (run?.[k] != null)
			r[k] = run[k];

	if (run?.line)
		r.line = run.line;

	if (length(run?.down))
		r.down = run.down;

	for (let id in STEPS)
		if (run?.steps?.[id])
			push(r.steps, { id, ...run.steps[id] });

	if (type(tool) == 'object')
		r.tool = { kind: tool.kind, host: tool.host, started: tool.started, running: running(tool, now), output: substr(out ?? '', 0, MAX_OUTPUT) };

	return r;
}

export {
	DIR, STEPS, STALE, DIRECT_DNS, TOOLS, DEVICE,
	valid_ip4, valid_host, tool_cmd, ping_cmd, parse_ping, line_of, down_lines, verdict, settle, running, view
};
