// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// tailscale (#209): drives router/ucode/orbo-tailscale.uc against the fake rpcd (stubs/fakerpcd.uc)
// with the real orbo.apply behind it and a fake `tailscale` CLI: nothing without the package,
// status, on/off through the init script, login started detached (URL from status or its log,
// auth key in a 0600 file, never on the command line), `tailscale set` with quoted arguments, the
// firewall zone staged through safe apply.

'use strict';

import { test, eq, ok, done } from 't';
import { make } from 'fakerpcd';

for (let k, v in {
	UBUS_STATUS_OK: 0, UBUS_STATUS_INVALID_COMMAND: 1, UBUS_STATUS_INVALID_ARGUMENT: 2,
	UBUS_STATUS_METHOD_NOT_FOUND: 3, UBUS_STATUS_NOT_FOUND: 4, UBUS_STATUS_NO_DATA: 5,
	UBUS_STATUS_PERMISSION_DENIED: 6, UBUS_STATUS_TIMEOUT: 7, UBUS_STATUS_NOT_SUPPORTED: 8,
	UBUS_STATUS_UNKNOWN_ERROR: 9, UBUS_STATUS_CONNECTION_FAILED: 10,
})
	global[k] = v;

global.clock = (monotonic) => [global.FAKE.now, 0];
global.time = () => global.FAKE.wall;

const A = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const DIR = '/var/run/orbo/tailscale';

/** Fake tailscale CLI: F.ts = { backend, url, prefs, set_rc } (null backend: tailscaled down). */
function cli(F) {
	F.ts = { backend: 'NeedsLogin', url: '', prefs: { RouteAll: false, AdvertiseRoutes: null }, sets: [] };
	F.popen = (cmd, input) => {
		const ts = F.ts;

		if (match(cmd, /^\/usr\/sbin\/tailscale status --json/)) {
			if (ts.backend == null)
				return { out: '', rc: 1 };

			return { out: sprintf('%J', {
				Version: '1.86.2-t', BackendState: ts.backend, AuthURL: ts.url,
				TailscaleIPs: ts.backend == 'Running' ? ['100.101.102.103'] : [],
				Self: { HostName: 'orbo', DNSName: 'orbo.tail1234.ts.net.', Online: ts.backend == 'Running', PrimaryRoutes: ts.approved ?? [], AllowedIPs: [] },
				CurrentTailnet: ts.backend == 'Running' ? { Name: 'maple@example.com' } : null,
				Peer: ts.backend == 'Running' ? { k: { ID: 'n1', HostName: 'pixel-9', TailscaleIPs: ['100.64.0.2'], Online: true, PrimaryRoutes: ts.peer_routes ?? [] } } : null,
			}), rc: 0 };
		}

		if (match(cmd, /^\/usr\/sbin\/tailscale debug prefs/))
			return ts.backend == null ? { out: '', rc: 1 } : { out: sprintf('%J', ts.prefs), rc: 0 };

		if (match(cmd, /^\/usr\/sbin\/tailscale set /)) {
			push(ts.sets, cmd);

			const routes = match(cmd, /'--advertise-routes=([^']*)'/);

			if (routes) {
				const list = routes[1] == '' ? [] : split(routes[1], ',');

				if (index(cmd, "'--advertise-exit-node=true'") >= 0)
					push(list, '0.0.0.0/0', '::/0');

				ts.prefs = { RouteAll: index(cmd, "'--accept-routes=true'") >= 0, AdvertiseRoutes: list };
			}

			return { out: ts.set_out ?? '', rc: ts.set_rc ?? 0 };
		}

		return { out: '', rc: 127 };
	};
}

function router() {
	const F = make();

	F.committed = {
		network: {
			lan: { '.type': 'interface', device: 'br-lan', proto: 'static', ipaddr: '192.168.1.1', netmask: '255.255.255.0' },
			wan: { '.type': 'interface', device: 'wan', proto: 'dhcp' },
		},
		firewall: {
			cfg02dc81: { '.type': 'zone', name: 'lan', network: ['lan'] },
			cfg03dc81: { '.type': 'zone', name: 'wan', network: ['wan'] },
		},
	};
	F.files['/usr/sbin/tailscale'] = 'ELF';
	F.listings = { '/etc/rc.d': ['S19dnsmasq', 'S90tailscale'] };
	F.system = [];
	cli(F);

	return F;
}

global.system = (cmd) => {
	const F = global.FAKE;

	push(F.system, cmd);

	if (index(cmd, '/etc/init.d/tailscale disable') == 0)
		F.listings['/etc/rc.d'] = filter(F.listings['/etc/rc.d'], (n) => n != 'S90tailscale');
	else if (index(cmd, '/etc/init.d/tailscale enable') == 0)
		push(F.listings['/etc/rc.d'], 'S90tailscale');
	else if (index(cmd, '/etc/init.d/tailscale stop') == 0)
		F.ts.backend = null;
	else if (index(cmd, '/etc/init.d/tailscale start') == 0)
		F.ts.backend ??= 'NeedsLogin';
	else if (index(cmd, 'sh -c ') == 0) {
		// The detached job: running, its pid alive, with what `tailscale login` prints.
		F.files[`${DIR}/job.pid`] = '4242\n';
		F.links ??= {};
		F.links['/proc/4242/exe'] = '/usr/sbin/tailscale';
		F.files[`${DIR}/job.log`] = F.ts.log ?? '';
	}
	else if (index(cmd, 'kill 4242') == 0)
		delete F.links?.['/proc/4242/exe'];

	return 0;
};

global.FAKE = router();

const dir = sourcepath(0, true) + '/../../ucode/';
const apply = loadfile(dir + 'orbo-apply.uc')()['orbo.apply'];
const api = loadfile(dir + 'orbo-tailscale.uc')()['orbo.tailscale'];

function reset() {
	global.FAKE = router();
	global.FAKE.serve('orbo.apply', apply);
}

function call(method, args, sid) {
	const replies = [];
	const req = {
		args: { ...(args ?? {}) },
		reply: (data, code) => {
			if (length(replies))
				die('Reply has already been sent');

			push(replies, { code: code ?? 0, data });
		},
		defer: () => 'deferred',
	};

	if (sid)
		req.args.ubus_rpc_session = sid;

	const ret = api[method].call(req);

	if (type(ret) == 'object')
		push(replies, { code: 0, data: ret });

	global.FAKE.flush();

	if (length(replies) != 1)
		die(`${method}: expected exactly one reply, got ${length(replies)}`);

	return replies[0];
}

const last_job = () => filter(global.FAKE.system, (c) => index(c, 'sh -c ') == 0)[-1];

test('signature', () => {
	eq(sort(keys(api)), ['login', 'logout', 'setEnabled', 'setFirewall', 'setOptions', 'status']);
});

test('not installed: status says so, writes are not-found', () => {
	reset();
	delete global.FAKE.files['/usr/sbin/tailscale'];

	const s = call('status', {}, A).data;

	eq([s.installed, s.running, s.state, s.firewall, s.lan_subnets], [false, false, 'stopped', 'none', ['192.168.1.0/24']]);
	eq(call('setEnabled', { enabled: true }, A).data.error.fields, { package: 'not-found' });
	eq(call('login', {}, A).code, 4);
});

test('status: needs login, then running with peers and options', () => {
	reset();

	let s = call('status', {}, A).data;

	eq([s.installed, s.enabled, s.running, s.state, s.options], [true, true, true, 'needs-login', { exit_node: false, lan_routes: false, accept_routes: false }]);

	global.FAKE.ts.backend = 'Running';
	s = call('status', {}, A).data;
	eq([s.state, s.tailnet, s.ips, s.online, length(s.peers), s.peers[0].name], ['running', 'maple@example.com', ['100.101.102.103'], true, 1, 'pixel-9']);
	eq(s.primary_routes, null, 'internal fields left out');
});

test('setEnabled: the init script, off stops it', () => {
	reset();

	let s = call('setEnabled', { enabled: false }, A).data;

	eq([s.enabled, s.running, s.state], [false, false, 'stopped']);
	ok(index(global.FAKE.system, '/etc/init.d/tailscale stop >/dev/null 2>&1') >= 0);

	s = call('setEnabled', { enabled: true }, A).data;
	eq([s.enabled, s.running], [true, true]);
	eq(call('setEnabled', { enabled: 'yes' }, A).data.error.fields, { enabled: 'required' });
});

test('login: detached, URL from the log until the daemon reports it', () => {
	reset();
	global.FAKE.ts.log = 'To authenticate, visit:\n\n\thttps://login.tailscale.com/a/abc123\n';

	let s = call('login', {}, A).data;

	// The command is quoted inside the quoted `sh -c` script: 'login' becomes '\''login'\''.
	ok(index(last_job(), "/usr/sbin/tailscale '\\''login'\\'' '\\''--timeout=600s'\\''") >= 0, 'login started detached');
	ok(match(last_job(), /&$/), 'in the background');
	ok(length(filter(global.FAKE.cmds, (c) => index(c, 'set --accept-dns=false') >= 0)) == 1, 'router keeps its DNS');
	eq([s.pending, s.auth_url], ['login', 'https://login.tailscale.com/a/abc123']);

	// A second click keeps the login that waits for the browser.
	const n = length(global.FAKE.system);

	call('login', {}, A);
	eq(length(global.FAKE.system), n, 'no second job');

	global.FAKE.ts.url = 'https://login.tailscale.com/a/fromdaemon';
	eq(call('status', {}, A).data.auth_url, 'https://login.tailscale.com/a/fromdaemon');

	// It times out: the error shows while still signed out.
	delete global.FAKE.links['/proc/4242/exe'];
	global.FAKE.files[`${DIR}/job.rc`] = '1\n';
	global.FAKE.files[`${DIR}/job.log`] = 'timeout waiting for Tailscale service to enter a Running state\n';
	s = call('status', {}, A).data;
	eq([s.pending, s.error], [null, 'timeout waiting for Tailscale service to enter a Running state']);

	global.FAKE.ts.backend = 'Running';
	eq(call('login', {}, A).data.error.message, 'already signed in');
});

test('login with an auth key: a 0600 file, never on the command line', () => {
	reset();

	const key = 'tskey-auth-' + 'kAbC123CNTRL-0123456789abcdef' /* fake key, split so secret scanning ignores it */;

	call('login', { auth_key: key }, A);
	eq(global.FAKE.files[`${DIR}/authkey`], key);
	eq(global.FAKE.perms[`${DIR}/authkey`], 0600);
	ok(index(last_job(), key) < 0, 'key not in the command');
	ok(index(last_job(), `--auth-key=file:${DIR}/authkey`) >= 0);
	ok(index(last_job(), 'rm -f') >= 0, 'file removed when done');

	eq(call('login', { auth_key: "tskey-auth-x'; reboot; '" }, A).data.error.fields, { auth_key: 'bad-value' });

	global.FAKE.ts.backend = null;
	eq(call('login', {}, A).data.error.fields, { enabled: 'required' }, 'daemon down');
});

test('logout: detached', () => {
	reset();
	global.FAKE.ts.backend = 'Running';

	const s = call('logout', {}, A).data;

	ok(index(last_job(), "'\\''logout'\\''") >= 0);
	eq(s.pending, 'logout');
});

test('setOptions: tailscale set with every option, quoted', () => {
	reset();
	global.FAKE.ts.backend = 'Running';

	let s = call('setOptions', { lan_routes: true, exit_node: true }, A).data;

	eq(global.FAKE.ts.sets[-1], "/usr/sbin/tailscale set '--advertise-exit-node=true' '--advertise-routes=192.168.1.0/24' '--accept-routes=false' 2>&1");
	eq(s.options, { exit_node: true, lan_routes: true, accept_routes: false });
	eq(s.approved, { exit_node: false, lan_routes: false }, 'not approved yet');

	s = call('setOptions', { exit_node: false }, A).data;
	eq(s.options, { exit_node: false, lan_routes: true, accept_routes: false }, 'others kept');

	eq(call('setOptions', {}, A).data.error.fields, { options: 'required' });
	eq(call('setOptions', { accept_routes: 1 }, A).data.error.fields, { accept_routes: 'bad-value' });

	global.FAKE.ts.peer_routes = ['192.168.0.0/16'];
	eq(call('setOptions', { accept_routes: true }, A).data.error.fields, { accept_routes: 'overlaps-lan' }, 'a route over the LAN');
	eq(call('setOptions', { accept_routes: false }, A).code, 0, 'turning it off is always fine');
	delete global.FAKE.ts.peer_routes;

	global.FAKE.ts.set_rc = 1;
	global.FAKE.ts.set_out = 'invalid subnet route\n';
	eq(call('setOptions', { accept_routes: true }, A).data.error.message, 'invalid subnet route');
});

test('setFirewall: staged through safe apply, a zone set up by hand is left alone', () => {
	reset();
	eq(call('setFirewall', { enabled: true }).data.error.fields, { ubus_rpc_session: 'required' });

	const st = call('setFirewall', { enabled: true }, A).data;

	eq(st.state, 'staged');
	eq(global.FAKE.committed.firewall.orbo_ts, null, 'not committed');
	eq(call('status', {}, A).data.firewall, 'orbo', 'the session sees the staged zone');

	const diff = global.FAKE.delta[A].firewall;

	ok(diff != null);
	eq(call('setFirewall', { enabled: true }, A).data.state, 'staged', 'nothing more to stage');

	reset();
	global.FAKE.committed.firewall.ts = { '.type': 'zone', name: 'tailscale', network: ['tailscale'] };
	eq(call('setFirewall', { enabled: true }, A).data.error.fields, { firewall: 'custom' });
	eq(call('status', {}, A).data.firewall, 'custom');
});

test('status over the LocalAPI socket when it answers, the CLI otherwise', () => {
	reset();

	const F = global.FAKE;

	F.ts.backend = 'Running';
	F.files['/var/run/tailscale/tailscaled.sock'] = '';
	F.peer = (address, port, data) => {
		push(F.asked ??= [], [address?.path, split(data, ' ')[1]]);

		const body = index(data, '/localapi/v0/status') > 0
			? sprintf('%J', { BackendState: 'Running', TailscaleIPs: ['100.70.0.9'], Self: { HostName: 'from-socket', Online: true } })
			: sprintf('%J', { RouteAll: true, AdvertiseRoutes: [] });

		// chunked, as Go's net/http sends a long reply
		return `HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nTransfer-Encoding: chunked\r\n\r\n${sprintf('%x', length(body))}\r\n${body}\r\n0\r\n\r\n`;
	};
	F.cmds = [];

	let s = call('status', {}, A).data;

	eq([s.source, s.hostname, s.ips, s.options.accept_routes], ['localapi', 'from-socket', ['100.70.0.9'], true]);
	eq(F.asked, [['/var/run/tailscale/tailscaled.sock', '/localapi/v0/status'], ['/var/run/tailscale/tailscaled.sock', '/localapi/v0/prefs']]);
	eq(length(filter(F.cmds, (c) => index(c, 'status --json') >= 0)), 0, 'no CLI');

	F.peer = () => 'HTTP/1.1 403 Forbidden\r\nContent-Length: 2\r\n\r\nno';
	s = call('status', {}, A).data;
	eq([s.source, s.hostname], ['cli', 'orbo'], 'refused: the CLI');
});

test('job liveness (#241): the CLI by executable, through its link', () => {
	reset();
	global.FAKE.links = { '/usr/sbin/tailscale': '/tmp/orbo-tailscale/tailscaled' };
	global.FAKE.files[`${DIR}/job.json`] = sprintf('%J', { action: 'login', started: global.FAKE.wall - 60 });
	global.FAKE.files[`${DIR}/job.pid`] = '4243\n';
	global.FAKE.links['/proc/4243/exe'] = '/tmp/orbo-tailscale/tailscaled';
	eq(call('status', {}, A).data.pending, 'login', 'running');

	global.FAKE.links['/proc/4243/exe'] = '/bin/busybox';
	global.FAKE.files['/proc/4243/cmdline'] = '/usr/sbin/tailscale\0login\0';
	eq(call('status', {}, A).data.pending, null, 'pid reused: cmdline alone does not count');
	delete global.FAKE.files['/proc/4243/cmdline'];

	// #335: just started, the pid is still the forked shell (busybox) until it execs the CLI.
	global.FAKE.files[`${DIR}/job.json`] = sprintf('%J', { action: 'login', started: global.FAKE.wall - 1 });
	eq(call('status', {}, A).data.pending, 'login', 'young job before its exec');
	delete global.FAKE.links['/proc/4243/exe'];
	eq(call('status', {}, A).data.pending, null, 'young job gone');
	delete global.FAKE.links;
});

test('orbo-tailscale: a link not unpacked yet counts as installed', () => {
	reset();
	delete global.FAKE.files['/usr/sbin/tailscale'];
	global.FAKE.links = { '/usr/sbin/tailscale': '/tmp/orbo-tailscale/tailscaled' };
	global.FAKE.ts.backend = null;

	const s = call('status', {}, A).data;

	eq([s.installed, s.running], [true, false]);
	delete global.FAKE.links;
});

done();
