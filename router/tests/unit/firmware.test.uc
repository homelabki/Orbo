// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// orbo.firmware (#252): the pure logic (router/lib/orbo/asu.uc), the rpcd plugin
// (router/ucode/orbo-firmware.uc) and the one-shot runner (router/libexec/orbo-asu) against a
// fake Attended Sysupgrade server (stubs/uclient.uc), fake files, ubus and sysupgrade: versions
// offered, the profile and image, the package list (Orbo's dependencies built in, Orbo's feed
// packages reinstalled at first boot), the build request and its polling, the sha256 and RAM
// checks, the image handed to orbo.system, cancel, failures.

'use strict';

import { test, eq, ok, done } from 't';
import * as A from 'orbo.asu';
import * as PK from 'orbo.packages';

for (let k, v in {
	UBUS_STATUS_OK: 0, UBUS_STATUS_INVALID_ARGUMENT: 2, UBUS_STATUS_NOT_FOUND: 4,
	UBUS_STATUS_PERMISSION_DENIED: 6, UBUS_STATUS_UNKNOWN_ERROR: 9,
})
	global[k] = v;

const T0 = 1796400000;
const DIR = '/tmp/orbo/firmware';
const SYS = '/tmp/orbo/system';
const SERVER = 'https://sysupgrade.openwrt.org';
const DL = 'https://downloads.openwrt.org';
const SHA = 'be977dbdca456d055b238dd5249121671247c2440fae16507e408c5bb95bf571';
const HASH = 'a1b2c3d4e5f60718293a4b5c6d7e8f90';
const IMAGE = sprintf('%1024s', 'X');	// 1 KiB stands for the image
const PEM = '-----BEGIN PUBLIC KEY-----\nMFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEorbo+key/=\n-----END PUBLIC KEY-----\n';

const OVERVIEW = {
	upstream_url: DL,
	server: { allow_defaults: true, repository_allow_list: [] },
	branches: {
		SNAPSHOT: { path: 'snapshots', enabled: true, snapshot: true, versions: ['SNAPSHOT'], targets: { 'qualcommax/ipq60xx': 'aarch64_cortex-a53' },
			package_changes: [{ source: 'old-tool', target: 'new-tool', revision: 30000 }, { source: 'later-tool', target: 'x', revision: 99999 }] },
		'25.12': { path: 'releases/{version}', enabled: true, versions: ['25.12.6', '25.12.10', '25.12.0-rc1', '25.12-SNAPSHOT'], targets: { 'qualcommax/ipq60xx': 'aarch64_cortex-a53' } },
		'24.10': { path: 'releases/{version}', enabled: true, versions: ['24.10.8'], targets: { 'qualcommax/ipq60xx': 'aarch64_cortex-a53' } },
		'26.06': { path: 'releases/{version}', enabled: true, versions: ['26.06.0'], targets: { 'mediatek/filogic': 'aarch64_cortex-a53' } },
	},
};

const PROFILES = {
	arch_packages: 'aarch64_cortex-a53',
	version_code: 'r38717-22c74e201c',
	default_packages: ['base-files', 'dnsmasq', 'firewall4', 'uclient-fetch', 'odhcpd-ipv6only', 'ppp'],
	profiles: {
		netgear_rbr350: {
			device_packages: ['ipq-wifi-netgear_rbk350', '-ppp'],
			images: [
				{ filesystem: 'squashfs', name: 'rbr350-squashfs-factory.img', size: 13763803, type: 'factory' },
				{ filesystem: 'initramfs', name: 'rbr350-initramfs-uImage.itb', size: 13441976, type: 'kernel' },
				{ filesystem: 'squashfs', name: 'rbr350-squashfs-sysupgrade.bin', size: 12933391, type: 'sysupgrade', sha256: SHA },
			],
			supported_devices: ['netgear,rbr350'],
		},
	},
};

const ARCH_INDEX = { 'base-files': '1', dnsmasq: '2', firewall4: '3', 'uclient-fetch': '4', 'odhcpd-ipv6only': '5',
	uhttpd: '6', 'uhttpd-mod-ubus': '7', rpcd: '8', mwan3: '9', 'new-tool': '10', 'luci-app-sqm': '11', libubox20260101: '12' };
const TARGET_INDEX = { packages: { 'ipq-wifi-netgear_rbk350': '1', 'kmod-tun': '2' } };

/** apk's installed database: orbo and orbo-tailscale from Orbo's feed, their dependencies, the rest. */
const DB = join('\n', [
	'P:orbo', 'V:1.1.1-r1', 'D:uhttpd uhttpd-mod-ubus rpcd mwan3 so:libubox.so.20260101', '',
	'P:orbo-tailscale', 'V:1.90.0-r1', 'D:kmod-tun orbo', '',
	'P:uhttpd', 'V:6', '', 'P:uhttpd-mod-ubus', 'V:7', '', 'P:rpcd', 'V:8', '', 'P:mwan3', 'V:9', '',
	'P:kmod-tun', 'V:2', '',
	'P:libubox20260101', 'V:12', 'p:so:libubox.so.20260101', '',
	'P:libold1', 'V:1', '', 'P:needs-old', 'V:1', 'D:libold1', '',
	'P:base-files', 'V:1', '', 'P:dnsmasq', 'V:2', '', 'P:firewall4', 'V:3', '', 'P:uclient-fetch', 'V:4', '',
	'P:ipq-wifi-netgear_rbk350', 'V:1', '', 'P:old-tool', 'V:1', '', 'P:luci-app-sqm', 'V:11', '', 'P:gone-pkg', 'V:1', '',
]) + '\n';
const WORLD = 'libold1\nbase-files\ndnsmasq\nfirewall4\nuclient-fetch\nipq-wifi-netgear_rbk350\norbo\norbo-tailscale\nold-tool\nluci-app-sqm>=11\ngone-pkg\n';

const BOARD = {
	board_name: 'netgear,rbr350', rootfs_type: 'squashfs',
	release: { distribution: 'OpenWrt', version: 'SNAPSHOT', revision: 'r38600-0123456789', target: 'qualcommax/ipq60xx' },
};

function server() {
	const F = global.FAKE;

	return (method, url, body) => {
		if (!F.reachable)
			return { error: 4 };

		if (method == 'GET' && url == `${SERVER}/json/v1/overview.json`)
			return { status: 200, body: sprintf('%J', F.overview) };

		if (method == 'GET' && url == `${DL}/snapshots/targets/qualcommax/ipq60xx/profiles.json`)
			return { status: 200, body: sprintf('%J', PROFILES) };

		if (method == 'GET' && url == `${SERVER}/json/v1/snapshots/packages/aarch64_cortex-a53-index.json`)
			return { status: 200, body: sprintf('%J', ARCH_INDEX) };

		if (method == 'GET' && url == `${SERVER}/json/v1/snapshots/targets/qualcommax/ipq60xx/index.json`)
			return { status: 200, body: sprintf('%J', TARGET_INDEX) };

		if (method == 'POST' && url == `${SERVER}/api/v1/build`) {
			F.posted = json(body);
			return shift(F.builds);
		}

		if (method == 'GET' && url == `${SERVER}/api/v1/build/${HASH}`) {
			if (F.cancel_on_poll)
				F.files[`${DIR}/cancel`] = '1\n';

			return shift(F.builds);
		}

		if (method == 'GET' && url == `${SERVER}/store/abc/rbr350-squashfs-sysupgrade.bin`)
			return { status: 200, body: F.image };

		return { status: 404, body: '{"detail":"Not Found","status":404}' };
	};
}

const queued = { status: 202, body: sprintf('%J', { status: 202, detail: 'queued', queue_position: 3, request_hash: HASH }) };
const started = { status: 202, body: sprintf('%J', { status: 202, detail: 'started', imagebuilder_status: 'building_image', request_hash: HASH }) };
const finished = (img) => ({ status: 200, body: sprintf('%J', {
	status: 200, detail: 'done', request_hash: HASH, bin_dir: 'abc', version_number: 'SNAPSHOT', version_code: 'r38717-22c74e201c',
	images: [{ filesystem: 'squashfs', type: 'sysupgrade', name: 'rbr350-squashfs-sysupgrade.bin', size: length(IMAGE), sha256: SHA, ...(img ?? {}) }],
	manifest: { 'base-files': '1', dnsmasq: '2', firewall4: '3', 'uclient-fetch': '4', 'ipq-wifi-netgear_rbk350': '1', uhttpd: '6',
		'uhttpd-mod-ubus': '7', rpcd: '8', mwan3: '9', 'kmod-tun': '2', 'new-tool': '10', 'luci-app-sqm': '11', libubox20260101: '12' },
}) });

function reset() {
	global.FAKE = {
		wall: T0,
		reachable: true,
		overview: json(sprintf('%J', OVERVIEW)),
		image: IMAGE,
		sum: SHA,
		sysupgrade_t: { out: '', rc: 0 },
		builds: [],
		files: {
			'/proc/self/stat': '4242 (ucode) R 1',
			'/proc/meminfo': 'MemTotal: 1004000 kB\nMemAvailable: 409600 kB\n',
			'/lib/apk/db/installed': DB,
			'/etc/apk/world': WORLD,
			'/etc/apk/repositories.d/orbo.list': '# Orbo\nhttps://homelabki.github.io/Orbo/feed/packages.adb\n',
			'/etc/apk/keys/orbo.pem': PEM,
		},
		dirs: {},
		uciconf: { attendedsysupgrade: {} },
		system: [],
		links: {},
	};
	global.FAKE.http = server();
	global.FAKE.call = (obj, method) => obj == 'system' && method == 'board' ? json(sprintf('%J', BOARD)) : null;
	global.FAKE.popen = (cmd) => {
		const F = global.FAKE;

		if (index(cmd, 'sha256sum ') == 0)
			return F.files[`${SYS}/upload`] != null ? { out: `${F.sum}  ${SYS}/upload\n`, rc: 0 } : { out: '', rc: 1 };

		if (index(cmd, '/sbin/sysupgrade -T ') == 0)
			return F.sysupgrade_t;

		return null;
	};
}

reset();
global.time = () => global.FAKE.wall;
global.sleep = (ms) => { global.FAKE.wall += 1; };
global.system = (cmd) => { push(global.FAKE.system, cmd); return 0; };
global.ORBO_ASU_TEST = true;

const here = sourcepath(0, true);
const runner = loadfile(here + '/../../libexec/orbo-asu')();
const api = loadfile(here + '/../../ucode/orbo-firmware.uc')()['orbo.firmware'];

function call(method, args) {
	const replies = [];
	const req = { args: { ...(args ?? {}) }, reply: (data, code) => push(replies, { code: code ?? 0, data }) };
	const ret = api[method].call(req);

	if (type(ret) == 'object')
		push(replies, { code: 0, data: ret });

	if (length(replies) != 1)
		die(`${method}: expected exactly one reply, got ${length(replies)}`);

	return replies[0];
}

const alive = (on) => {
	if (on)
		global.FAKE.links['/proc/4242/exe'] = '/usr/bin/ucode';
	else
		delete global.FAKE.links['/proc/4242/exe'];
};

/** What the detached process would do: the runner, with what the plugin passed. */
function run_launched() {
	const cmd = global.FAKE.system[-1];
	const m = match(cmd, /^\/usr\/libexec\/orbo-asu (check|build)( '([A-Za-z0-9._-]+)')? <\/dev\/null >\/dev\/null 2>&1 &$/);

	ok(m, `launch command: ${cmd}`);
	alive(true);

	const rc = runner.main(m?.[1], m?.[3]);

	alive(false);
	return rc;
}

/* ── pure logic ──────────────────────────────────────────────────────── */

test('versions: a snapshot stays, a release gets its branch latest and newer branches', () => {
	eq(A.branch_of('25.12.6'), '25.12');
	eq(A.branch_of('25.12-SNAPSHOT'), '25.12');
	eq(A.branch_of('SNAPSHOT'), 'SNAPSHOT');
	ok(A.version_cmp('25.12.10', '25.12.6') > 0, '10 > 6');
	ok(A.version_cmp('25.12.0-rc1', '25.12.0') < 0, 'rc first');
	eq(A.versions(OVERVIEW, 'SNAPSHOT', 'qualcommax/ipq60xx'), { list: ['SNAPSHOT'], default: 'SNAPSHOT' });
	eq(A.versions(OVERVIEW, '25.12-SNAPSHOT', 'qualcommax/ipq60xx'), { list: ['25.12-SNAPSHOT'], default: '25.12-SNAPSHOT' });
	// 24.10 is older, 26.06 does not build this target, rc and branch snapshots are skipped.
	eq(A.versions(OVERVIEW, '25.12.2', 'qualcommax/ipq60xx'), { list: ['25.12.10'], default: '25.12.10' });
	eq(A.versions(OVERVIEW, '24.10.1', 'qualcommax/ipq60xx'), { list: ['24.10.8', '25.12.10'], default: '24.10.8' });
	eq(A.version_path(OVERVIEW, '25.12.6'), 'releases/25.12.6');
	eq(A.version_path(OVERVIEW, 'SNAPSHOT'), 'snapshots');
	eq(A.version_path(OVERVIEW, '19.07.1'), null);
	ok(!A.valid_version("1'; reboot"), 'shell characters refused');
});

test('profile and image', () => {
	eq(A.find_profile(PROFILES, 'netgear,rbr350'), 'netgear_rbr350');
	eq(A.find_profile({ profiles: { rpi: { supported_devices: ['raspberrypi,model-b-plus'] } } }, 'raspberrypi,model-b-plus'), 'rpi');
	eq(A.find_profile({ profiles: { generic: {} } }, 'qemu-standard-pc-q35'), 'generic');
	eq(A.find_profile(PROFILES, 'other,board'), null);
	eq(A.pick_image(PROFILES.profiles.netgear_rbr350.images, 'squashfs')?.name, 'rbr350-squashfs-sysupgrade.bin');
	eq(A.pick_image(PROFILES.profiles.netgear_rbr350.images, 'ext4'), null);
	const x86 = [{ filesystem: 'ext4', type: 'combined', name: 'a' }, { filesystem: 'ext4', type: 'combined-efi', name: 'b' }, { filesystem: 'ext4', type: 'rootfs', name: 'c' }];
	eq(A.pick_image(x86, 'ext4', true).name, 'b');
	eq(A.pick_image(x86, 'ext4', false).name, 'a');
	eq(A.target_defaults(PROFILES, 'netgear_rbr350'), ['base-files', 'dnsmasq', 'firewall4', 'uclient-fetch', 'odhcpd-ipv6only', 'ipq-wifi-netgear_rbk350']);
});

test('package plan: Orbo dependencies built in, Orbo feed packages reinstalled, renames, missing', () => {
	const installed = PK.parse_installed(DB);
	const world = PK.parse_world(WORLD);
	const avail = { ...ARCH_INDEX, ...TARGET_INDEX.packages };
	const p = A.plan_packages(installed, world, A.target_defaults(PROFILES, 'netgear_rbr350'), avail, OVERVIEW.branches.SNAPSHOT.package_changes, 'r38717-22c74e201c');

	eq(p.packages, ['base-files', 'dnsmasq', 'firewall4', 'ipq-wifi-netgear_rbk350', 'kmod-tun', 'libubox20260101', 'luci-app-sqm',
		'mwan3', 'new-tool', 'rpcd', 'uclient-fetch', 'uhttpd', 'uhttpd-mod-ubus']);
	eq(p.reinstall, ['orbo', 'orbo-tailscale']);
	eq(p.missing, ['gone-pkg'], 'not in the index: left out (libold1, a dependency, silently)');
	eq(p.renamed, [{ from: 'old-tool', to: 'new-tool' }], 'later changes wait for their revision');
	eq(p.added, ['kmod-tun', 'libubox20260101', 'luci-app-sqm', 'mwan3', 'new-tool', 'rpcd', 'uhttpd', 'uhttpd-mod-ubus']);

	const q = A.plan_packages(installed, world, A.target_defaults(PROFILES, 'netgear_rbr350'), avail, [], 'r1', ['luci-app-sqm', 'mwan3']);

	eq(q.added, ['kmod-tun', 'libubox20260101', 'rpcd', 'uhttpd', 'uhttpd-mod-ubus'], 'the running image\'s own packages are not "added"');
});

test('first-boot script: feed and key restored, init script retries apk add', () => {
	const s = A.reinstall_script(['orbo', 'orbo-tailscale'], 'https://homelabki.github.io/Orbo/feed/packages.adb', PEM);

	ok(index(s, "echo 'https://homelabki.github.io/Orbo/feed/packages.adb' >/etc/apk/repositories.d/orbo.list") > 0, 'feed');
	ok(index(s, `<<'ORBO_KEY'\n${rtrim(PEM, '\n')}\nORBO_KEY\n`) > 0, 'key');
	ok(index(s, 'apk update >/dev/null 2>&1 && apk add orbo orbo-tailscale >/tmp/orbo-reinstall.log') > 0, 'apk add');
	ok(index(s, '/etc/init.d/orbo-reinstall enable\n/etc/init.d/orbo-reinstall start\nexit 0\n') > 0, 'enabled and started');
	ok(length(s) < 40960, 'under the server limit');
	eq(A.reinstall_script([], 'https://x/packages.adb', PEM), null);
	eq(A.reinstall_script(['orbo'], "https://x/'; reboot", PEM), null);
	eq(A.reinstall_script(['orbo'], 'https://x/packages.adb', 'not a key'), null);
	eq(A.reinstall_script(['orbo; reboot'], 'https://x/packages.adb', PEM), null);
});

test('view: a dead runner is reported as interrupted', () => {
	eq(A.view(null, false, T0), { state: 'idle' });
	eq(A.view({ state: 'building', pid: 1 }, false, T0).error.code, 'interrupted');
	eq(A.view({ state: 'building', pid: 1 }, true, T0), { state: 'building' });
	eq(A.view({ state: 'checked', pid: 1 }, false, T0), { state: 'checked' });
});

/* ── plugin and runner ───────────────────────────────────────────────── */

test('status before anything: idle, current firmware, RAM', () => {
	reset();
	const s = call('status').data;

	eq(s.state, 'idle');
	eq(s.current, { version: 'SNAPSHOT', revision: 'r38600-0123456789', target: 'qualcommax/ipq60xx', board: 'netgear,rbr350' });
	eq(s.ram_max, (409600 - 16384) * 1024);
});

test('check launches the runner once; the plan lists what the image will hold', () => {
	reset();
	const s = call('check').data;

	eq(s.state, 'checking');
	ok(global.FAKE.dirs[`${DIR}/lock`], 'lock taken');
	eq(call('check').code, 9, 'one at a time');

	eq(run_launched(), 0);
	ok(!global.FAKE.dirs[`${DIR}/lock`], 'lock released');

	const st = call('status').data;
	const p = st.plan;

	eq(st.state, 'checked');
	eq([p.version, p.versions, p.revision, p.profile, p.image, p.estimate, p.up_to_date], ['SNAPSHOT', ['SNAPSHOT'], 'r38717-22c74e201c',
		'netgear_rbr350', 'rbr350-squashfs-sysupgrade.bin', 12933391, false]);
	eq(p.reinstall, ['orbo', 'orbo-tailscale']);
	eq(p.reinstall_auto, true);
	eq(p.missing, ['gone-pkg']);
	eq(length(p.packages), 13);
	eq(p.server, SERVER);
	eq(global.FAKE.requests[0].headers['User-Agent'], 'orbo-asu');
	eq(length(filter(global.FAKE.requests, (r) => r.method != 'GET')), 0, 'a check builds nothing');
});

test('build: request, queue, build, download, sha256, sysupgrade -T, handed to orbo.system', () => {
	reset();
	global.FAKE.builds = [queued, started, finished()];
	eq(call('build', {}).data.error.fields, { version: 'required' });
	eq(call('build', { version: "x'" }).data.error.fields, { version: 'bad-value' });

	eq(call('build', { version: 'SNAPSHOT' }).data.state, 'checking');
	eq(run_launched(), 0);

	const b = global.FAKE.posted;

	eq([b.client, b.target, b.profile, b.version, b.filesystem, b.diff_packages], ['orbo/1.1.1-r1', 'qualcommax/ipq60xx', 'netgear_rbr350', 'SNAPSHOT', 'squashfs', true]);
	ok(index(b.packages, 'mwan3') >= 0 && index(b.packages, 'orbo') < 0, 'dependencies in, Orbo out');
	ok(index(b.defaults, 'apk add orbo orbo-tailscale') > 0, 'first-boot reinstall');
	eq(global.FAKE.requests[length(global.FAKE.requests) - 1].url, `${SERVER}/store/abc/rbr350-squashfs-sysupgrade.bin`);
	eq(global.FAKE.requests[4].headers['Content-Type'], 'application/json');

	const st = call('status').data;

	eq(st.state, 'ready');
	eq(st.image, { name: 'rbr350-squashfs-sysupgrade.bin', size: 1024, sha256: SHA, version: 'SNAPSHOT', revision: 'r38717-22c74e201c', hash: HASH, check: { ok: true, messages: [] } });
	eq(st.build, { status: 'building', hash: HASH, step: 'building_image' });
	eq(global.FAKE.files[`${SYS}/upload`], IMAGE);

	const up = json(global.FAKE.files[`${SYS}/upload.json`]);

	eq([up.kind, up.state, up.size, up.received, up.sha256, up.source, up.check], ['firmware', 'complete', 1024, 1024, SHA, 'asu', { ok: true, messages: [] }]);
});

test('a manual upload replaces a built image: ready no longer holds', () => {
	global.FAKE.files[`${SYS}/upload.json`] = sprintf('%J', { kind: 'firmware', state: 'complete', size: 5, received: 5 });
	eq(call('status').data.state, 'checked');
});

test('the sha256 must match the server\'s, the image is dropped otherwise', () => {
	reset();
	global.FAKE.builds = [finished()];
	global.FAKE.sum = '0000000000000000000000000000000000000000000000000000000000000000';
	call('build', { version: 'SNAPSHOT' });
	eq(run_launched(), 1);

	const st = call('status').data;

	eq([st.state, st.error.code], ['failed', 'sha256']);
	eq(global.FAKE.files[`${SYS}/upload`], null);
	eq(global.FAKE.files[`${SYS}/upload.json`], null);
});

test('an image sysupgrade -T refuses is ready but not installable', () => {
	reset();
	global.FAKE.builds = [finished()];
	global.FAKE.sysupgrade_t = { out: 'Image check failed.\nDevice netgear,rbr350 not supported by this image\n', rc: 1 };
	call('build', { version: 'SNAPSHOT' });
	run_launched();
	eq(call('status').data.image.check, { ok: false, messages: ['Device netgear,rbr350 not supported by this image'] });
});

test('build failures: the server\'s detail and log; no RAM; unreachable; no first-boot scripts', () => {
	reset();
	global.FAKE.builds = [{ status: 500, body: sprintf('%J', { detail: 'Error: Impossible package selection', stderr: 'line1\nERROR: unable to select packages:\n  foo (no such package)\n' }) }];
	call('build', { version: 'SNAPSHOT' });
	run_launched();

	let e = call('status').data.error;

	eq(e.code, 'build-failed');
	eq(e.message, 'Error: Impossible package selection\nline1\nERROR: unable to select packages:\n  foo (no such package)');

	reset();
	global.FAKE.builds = [{ status: 400, body: '{"detail":"Unsupported profile: x","status":400}' }];
	call('build', { version: 'SNAPSHOT' });
	run_launched();
	eq(call('status').data.error, { code: 'build-failed', message: 'Unsupported profile: x', params: { status: 400 } });

	reset();
	global.FAKE.builds = [finished({ size: 900 * 1024 * 1024 })];
	call('build', { version: 'SNAPSHOT' });
	run_launched();
	e = call('status').data.error;
	eq([e.code, e.params.size], ['no-ram', 900 * 1024 * 1024]);
	eq(length(filter(global.FAKE.requests, (r) => index(r.url, '/store/') >= 0)), 0, 'nothing downloaded');

	reset();
	global.FAKE.files['/proc/meminfo'] = 'MemAvailable: 20000 kB\n';
	call('build', { version: 'SNAPSHOT' });
	run_launched();
	eq(call('status').data.error.code, 'no-ram', 'refused before building: the stock image does not fit');
	eq(global.FAKE.posted, null);

	reset();
	global.FAKE.reachable = false;
	call('check');
	run_launched();
	eq(call('status').data.error.code, 'unreachable');

	reset();
	global.FAKE.overview.server.allow_defaults = false;
	call('build', { version: 'SNAPSHOT' });
	run_launched();
	eq(call('status').data.error.code, 'no-defaults');
	eq(call('status').data.plan.reinstall_auto, false);

	reset();
	delete global.FAKE.files['/etc/apk/keys/orbo.pem'];
	call('build', { version: 'SNAPSHOT' });
	run_launched();
	eq(call('status').data.error.code, 'no-feed');

	reset();
	call('build', { version: '25.12.6' });
	run_launched();
	eq(call('status').data.error.code, 'no-version', 'a snapshot is not moved to a release');
});

test('attendedsysupgrade.server.url picks another server', () => {
	reset();
	global.FAKE.uciconf.attendedsysupgrade = { s1: { '.type': 'server', url: 'https://asu.example.org/' } };
	call('check');
	run_launched();
	eq(global.FAKE.requests[0].url, 'https://asu.example.org/json/v1/overview.json');
});

test('cancel: stops a build between polls; afterwards forgets the result and the built image', () => {
	reset();
	global.FAKE.builds = [queued, queued, queued];
	global.FAKE.cancel_on_poll = true;
	call('build', { version: 'SNAPSHOT' });
	eq(run_launched(), 0);
	eq(call('status').data.state, 'cancelled');
	eq(global.FAKE.files[`${DIR}/cancel`], null, 'flag removed');

	// While running, cancel only raises the flag.
	call('check');
	alive(true);
	global.FAKE.files[`${DIR}/state.json`] = sprintf('%J', { state: 'checking', pid: 4242, started: T0 });
	call('cancel');
	eq(global.FAKE.files[`${DIR}/cancel`], '1\n');
	alive(false);

	reset();
	global.FAKE.builds = [finished()];
	call('build', { version: 'SNAPSHOT' });
	run_launched();
	eq(call('status').data.state, 'ready');
	eq(call('cancel').data.state, 'idle');
	eq(global.FAKE.files[`${SYS}/upload`], null);

	// A manual upload is never deleted by cancel.
	global.FAKE.files[`${SYS}/upload`] = 'IMG';
	global.FAKE.files[`${SYS}/upload.json`] = sprintf('%J', { kind: 'firmware', state: 'complete', size: 3, received: 3 });
	call('cancel');
	eq(global.FAKE.files[`${SYS}/upload`], 'IMG');
});

test('a dead runner leaves a failed state and its lock is taken over', () => {
	reset();
	call('check');
	global.FAKE.files[`${DIR}/state.json`] = sprintf('%J', { state: 'building', pid: 4242, started: T0 });
	global.FAKE.wall += 60;

	const s = call('status').data;

	eq([s.state, s.error.code], ['failed', 'interrupted']);
	eq(call('check').data.state, 'checking');
});

done();
