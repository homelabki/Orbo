// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Pure logic for `orbo.firmware` (#252): firmware upgrade through the OpenWrt Attended Sysupgrade
// server (ASU, https://sysupgrade.openwrt.org), the way owut does it. The router asks the server
// for an image of the new version that already contains the packages installed now (so they live
// in squashfs, not in /overlay), checks the sha256 and the free RAM, and hands the image to
// `orbo.system sysupgrade` (keeping settings).
//
// The public server cannot build packages from Orbo's own feed (its repository allow list is
// empty): their dependencies are built in, and a first-boot script (the request's `defaults`,
// /etc/uci-defaults/99-asu-defaults in the image) reinstalls them from the Orbo feed once the
// router is online.
//
// No file, process or network access here: `check` and `build` take an `io` object (the runner
// router/libexec/orbo-asu passes the real one, the unit tests a fake server).

'use strict';

/** RAM directory of the runner: state.json, lock, cancel, downloaded JSON. */
const DIR = '/tmp/orbo/firmware';
const SERVER = 'https://sysupgrade.openwrt.org';
const UPSTREAM = 'https://downloads.openwrt.org';

/** Orbo feed packages the server cannot build: reinstalled after the upgrade. */
const ORBO_FEED = ['orbo', 'orbo-tailscale', 'orbo-ttyd'];
/** In the image without a version in the package index. */
const NO_INDEX = ['kernel', 'libc'];

/** Seconds between build status requests, and the longest wait for a build (queue included). */
const POLL_S = 5;
const BUILD_MAX_S = 30 * 60;
/** Most packages a request may list (the server has no limit; this keeps the state file small). */
const MAX_PACKAGES = 600;

/** States while the runner works; `checked`, `ready`, `failed`, `cancelled` are final. */
const RUNNING = ['checking', 'building', 'downloading', 'verifying'];

/** A version or revision as the server spells them (`25.12.6`, `SNAPSHOT`, `25.12-SNAPSHOT`). */
function valid_version(v) {
	return type(v) == 'string' && !!match(v, /^[A-Za-z0-9][A-Za-z0-9._-]{0,31}$/);
}

/** `SNAPSHOT` → `SNAPSHOT`, `25.12.6` and `25.12-SNAPSHOT` → `25.12`. */
function branch_of(v) {
	if (v == 'SNAPSHOT')
		return 'SNAPSHOT';

	const m = match(v ?? '', /^([0-9]+\.[0-9]+)/);

	return m ? m[1] : '';
}

/** Compares release versions numerically (`25.12.10` > `25.12.9`); rc and -SNAPSHOT sort first. */
function version_cmp(a, b) {
	const pa = split(replace(a, /-.*/, ''), '.'), pb = split(replace(b, /-.*/, ''), '.');

	for (let i = 0; i < 3; i++) {
		const d = (+(pa[i] ?? 0)) - (+(pb[i] ?? 0));

		if (d != 0)
			return d;
	}

	const sa = index(a, '-') >= 0, sb = index(b, '-') >= 0;

	return sa == sb ? 0 : (sa ? -1 : 1);
}

/**
 * The versions this router can move to, newest last; `default` is the one offered first. A
 * snapshot stays on its own build line (`SNAPSHOT`, `25.12-SNAPSHOT`); a release gets the latest
 * release of its branch and of every newer branch that still builds its target.
 */
function versions(overview, current, target) {
	const branches = overview?.branches ?? {};

	if (index(current ?? '', 'SNAPSHOT') >= 0)
		return { list: [current], default: current };

	const mine = branch_of(current);
	const list = [];
	let def = null;

	for (let name, b in branches) {
		if (b?.enabled === false || b?.snapshot || name == 'SNAPSHOT' || type(b?.versions) != 'array')
			continue;

		if (version_cmp(name, mine) < 0 || (type(b.targets) == 'object' && b.targets[target] == null))
			continue;

		let latest = null;

		for (let v in b.versions)
			if (valid_version(v) && !match(v, /-(rc[0-9]+|SNAPSHOT)$/) && (latest == null || version_cmp(v, latest) > 0))
				latest = v;

		if (latest == null)
			continue;

		push(list, latest);

		if (name == mine)
			def = latest;
	}

	sort(list, version_cmp);

	return { list, default: def ?? list[0] ?? null };
}

/** The download path of a version (`snapshots`, `releases/25.12.6`), or null when unknown. */
function version_path(overview, version) {
	const b = overview?.branches?.[branch_of(version)];

	if (type(b?.path) != 'string')
		return null;

	return replace(b.path, '{version}', version);
}

/** The ImageBuilder profile for `board_name` in profiles.json, or null. */
function find_profile(profiles, board_name) {
	const all = profiles?.profiles ?? {};
	const id = replace(board_name ?? '', /,/g, '_');

	if (all[id])
		return id;

	for (let name, p in all)
		for (let dev in p?.supported_devices ?? [])
			if (dev == board_name || replace(dev, /,/g, '_') == id)
				return name;

	return all.generic ? 'generic' : null;
}

/**
 * The image sysupgrade takes among `images` (profiles.json or a build result): same file system,
 * not a factory or initramfs one; `sysupgrade`, else `combined-efi` / `combined` (x86), else the
 * only one left.
 */
function pick_image(images, fstype, efi) {
	const ok = filter(images ?? [], (i) => i?.filesystem == fstype && type(i?.name) == 'string' &&
		!match(i.type ?? '', /factory|kernel|initramfs|rootfs/));

	for (let t in ['sysupgrade', efi ? 'combined-efi' : 'combined', 'sdcard'])
		for (let i in ok)
			if (i.type == t)
				return i;

	return length(ok) == 1 ? ok[0] : null;
}

/** `r38717-22c74e201c` → 38717, or null. */
function rev_num(rev) {
	const m = match(rev ?? '', /^r([0-9]+)/);

	return m ? +m[1] : null;
}

/** The installed package that provides `name` (a virtual name or `so:`/`cmd:` entry), or null. */
function provider(db, name) {
	if (db[name])
		return name;

	for (let p, info in db)
		if (index(info.provides ?? [], name) >= 0)
			return p;

	return null;
}

/**
 * What to ask the server for. `db` is apk's installed database (orbo.packages parse_installed),
 * `world` /etc/apk/world, `defaults` the target's default and device packages, `available` the
 * target's package index ({ name: version }), `changes` the branch's package_changes.
 *
 * The list is absolute (`diff_packages: true`, like owut): every package asked for now, the
 * installed defaults, and the dependencies of the Orbo feed packages (so `apk add orbo` after the
 * upgrade only adds Orbo itself). Renames listed in `changes` up to the target revision apply.
 * A package the target lacks is left out: silently when another installed package depends on it
 * (an ABI-versioned library such as libubox20260213 in the image's world: the build pulls the
 * new one), else listed in `missing`. `added`: not in the target's defaults nor in `rom_world`
 * (the running image's own world), i.e. what was installed on top.
 * → { packages, reinstall, missing, renamed, added }
 */
function plan_packages(db, world, defaults, available, changes, to_rev, rom_world) {
	const want = {};
	const reinstall = [];

	for (let w in world ?? [])
		if (index(ORBO_FEED, w) < 0 && w != '')
			want[w] = true;

	for (let p in ORBO_FEED) {
		if (!db[p])
			continue;

		push(reinstall, p);

		for (let d in db[p].depends ?? []) {
			const name = provider(db, d);

			if (name && index(ORBO_FEED, name) < 0)
				want[name] = true;
		}
	}

	for (let d in defaults ?? [])
		if (db[d])
			want[d] = true;

	const renamed = [];
	const to = rev_num(to_rev);

	for (let c in changes ?? []) {
		if (type(c?.source) != 'string' || !want[c.source] || (to != null && +c.revision > to))
			continue;

		delete want[c.source];

		if (type(c.target) == 'string' && c.target != '')
			want[c.target] = true;

		push(renamed, { from: c.source, to: c.target ?? null });
	}

	const needed = {};

	for (let p, info in db)
		for (let d in info.depends ?? []) {
			needed[d] = true;

			const prov = provider(db, d);

			if (prov)
				needed[prov] = true;
		}

	const packages = [], missing = [], added = [];

	for (let name in sort(keys(want))) {
		if (!match(name, /^[A-Za-z0-9][A-Za-z0-9._+-]*$/))
			continue;

		if (available[name] == null && index(NO_INDEX, name) < 0) {
			if (!needed[name])
				push(missing, name);

			continue;
		}

		push(packages, name);

		if (index(defaults ?? [], name) < 0 && index(rom_world ?? [], name) < 0 && index(NO_INDEX, name) < 0)
			push(added, name);
	}

	return { packages, reinstall, missing, renamed, added };
}

/** The target's default packages: profiles.json `default_packages` plus the device's (`-name` removes). */
function target_defaults(profiles, profile) {
	const dev = profiles?.profiles?.[profile]?.device_packages ?? [];
	const out = [];

	for (let p in profiles?.default_packages ?? [])
		if (index(dev, `-${p}`) < 0)
			push(out, p);

	for (let p in dev)
		if (substr(p, 0, 1) != '-' && index(out, p) < 0)
			push(out, p);

	return out;
}

/** Shell-quotes a string for a POSIX shell. */
function sh_quote(s) {
	return "'" + replace(`${s}`, "'", "'\\''") + "'";
}

/**
 * The first-boot script (`defaults`) that brings Orbo's feed packages back: it restores the feed
 * and its key when the kept settings lack them, installs /etc/init.d/orbo-reinstall (enabled, and
 * started now since rc.d was read before uci-defaults ran) which retries `apk update && apk add`
 * every 20 s for 30 min per boot until it works, then disables and deletes itself. Returns null
 * when there is nothing to reinstall or the feed or key are unusable.
 */
function reinstall_script(pkgs, feed_url, key_pem) {
	if (!length(pkgs) || type(feed_url) != 'string' || !match(feed_url, /^https?:\/\/[A-Za-z0-9._~:\/?#@!$&()*+,;=%-]+$/))
		return null;

	if (type(key_pem) != 'string' || !match(key_pem, /^-----BEGIN PUBLIC KEY-----\n[A-Za-z0-9+\/=\n]+-----END PUBLIC KEY-----\n?$/))
		return null;

	for (let p in pkgs)
		if (!match(p, /^[A-Za-z0-9][A-Za-z0-9._+-]*$/))
			return null;

	const list = join(' ', pkgs);
	const pem = rtrim(key_pem, '\n');

	return `#!/bin/sh
# Orbo (#252): this image was built by the OpenWrt build server (Attended Sysupgrade), which
# cannot include packages from Orbo's feed. Reinstall them once the router is online.
mkdir -p /etc/apk/repositories.d /etc/apk/keys
[ -s /etc/apk/repositories.d/orbo.list ] || echo ${sh_quote(feed_url)} >/etc/apk/repositories.d/orbo.list
[ -s /etc/apk/keys/orbo.pem ] || cat >/etc/apk/keys/orbo.pem <<'ORBO_KEY'
${pem}
ORBO_KEY
cat >/etc/init.d/orbo-reinstall <<'ORBO_INIT'
#!/bin/sh /etc/rc.common
# Orbo (#252): reinstalls ${list} after an online firmware upgrade, then removes itself.
START=99
start() {
	( trap '' HUP
	i=0
	while [ $i -lt 90 ]; do
		sleep 20
		if apk update >/dev/null 2>&1 && apk add ${list} >/tmp/orbo-reinstall.log 2>&1; then
			logger -t orbo "reinstalled ${list} after the firmware upgrade"
			/etc/init.d/orbo-reinstall disable
			rm -f /etc/init.d/orbo-reinstall
			exit 0
		fi
		i=$((i + 1))
	done
	logger -t orbo "could not reinstall ${list}: run apk add ${list}" ) </dev/null >/dev/null 2>&1 &
}
ORBO_INIT
chmod 0755 /etc/init.d/orbo-reinstall
/etc/init.d/orbo-reinstall enable
/etc/init.d/orbo-reinstall start
exit 0
`;
}

/** The URLs of one target version on `server` (ASU) and `upstream` (downloads.openwrt.org). */
function urls(server, upstream, path, target, arch) {
	return {
		overview: `${server}/json/v1/overview.json`,
		profiles: `${upstream}/${path}/targets/${target}/profiles.json`,
		arch_index: arch ? `${server}/json/v1/${path}/packages/${arch}-index.json` : null,
		target_index: `${server}/json/v1/${path}/targets/${target}/index.json`,
		build: `${server}/api/v1/build`,
		store: `${server}/store`,
	};
}

/** A package index (`{ name: version }` or `{ packages: {…} }`) → { name: version }. */
function index_packages(j) {
	const p = type(j?.packages) == 'object' ? j.packages : j;

	return type(p) == 'object' ? p : {};
}

/** A failure: { code, message, params? }. */
function failure(code, message, params) {
	const e = { code, message: `${message}` };

	if (params)
		e.params = params;

	return e;
}

/** Text the server returned for a failed request: `detail`, then `stderr` (last lines). */
function server_message(j, status) {
	let msg = type(j?.detail) == 'string' ? j.detail : `HTTP ${status}`;
	const err = type(j?.stderr) == 'string' ? j.stderr : (type(j?.error) == 'string' ? j.error : null);

	if (err) {
		const lines = filter(split(err, '\n'), (l) => trim(l) != '');

		msg += '\n' + join('\n', slice(lines, -8));
	}

	return substr(msg, 0, 2000);
}

/**
 * Everything `build` needs, read from the servers: overview, version list, profile, image, package
 * plan. `local`: { board (ubus system board), db, world, server, upstream?, efi, meminfo_max,
 * feed_url, key_pem, orbo_version }. → [ctx, null] or [null, failure].
 */
function prepare(io, local, version) {
	const board = local.board ?? {};
	const rel = board.release ?? {};
	const target = rel.target;

	if (type(target) != 'string' || type(board.board_name) != 'string')
		return [null, failure('no-board', 'ubus system board gave no target or board name')];

	const server = local.server ?? SERVER;
	const r0 = io.get_json(`${server}/json/v1/overview.json`);

	if (r0[1])
		return [null, r0[1]];

	const overview = r0[0];
	const vs = versions(overview, rel.version, target);

	version = valid_version(version) ? version : vs.default;

	if (version == null || index(vs.list, version) < 0)
		return [null, failure('no-version', `No version to upgrade ${rel.version} (${target}) to`, { version: version ?? '' })];

	const path = version_path(overview, version);

	if (path == null)
		return [null, failure('no-version', `The server does not know version ${version}`, { version })];

	const upstream = local.upstream ?? overview.upstream_url ?? UPSTREAM;
	let u = urls(server, upstream, path, target, null);
	const r1 = io.get_json(u.profiles);

	if (r1[1])
		return [null, r1[1]];

	const profiles = r1[0];
	const profile = find_profile(profiles, board.board_name);

	if (profile == null)
		return [null, failure('no-profile', `${board.board_name} is not built for ${version}`, { board: board.board_name, version })];

	const fstype = board.rootfs_type ?? 'squashfs';
	const image = pick_image(profiles.profiles[profile].images, fstype, local.efi);

	if (image == null)
		return [null, failure('no-image', `No ${fstype} sysupgrade image of ${profile} for ${version}`, { version })];

	u = urls(server, upstream, path, target, profiles.arch_packages);

	const available = {};

	for (let url in [u.arch_index, u.target_index]) {
		const r = io.get_json(url);

		if (r[1])
			return [null, r[1]];

		for (let k, v in index_packages(r[0]))
			available[k] = v;
	}

	const defaults = target_defaults(profiles, profile);
	const changes = overview.branches?.[branch_of(version)]?.package_changes;
	const pk = plan_packages(local.db ?? {}, local.world ?? [], defaults, available, changes, profiles.version_code, local.rom_world);
	const allow = overview.server?.allow_defaults === true;
	const plan = {
		version,
		versions: vs.list,
		revision: profiles.version_code ?? null,
		current: { version: rel.version ?? null, revision: rel.revision ?? null },
		up_to_date: rel.revision != null && rel.revision == profiles.version_code,
		target,
		profile,
		image: image.name,
		estimate: +(image.size ?? 0),
		ram_max: local.meminfo_max ?? 0,
		packages: pk.packages,
		added: pk.added,
		missing: pk.missing,
		renamed: pk.renamed,
		reinstall: pk.reinstall,
		reinstall_auto: !length(pk.reinstall) || allow,
		server,
	};

	return [{ plan, urls: u, fstype, overview }, null];
}

/** Writes the state through io, keeping `started` and the plan. */
function put(io, st, patch) {
	for (let k, v in patch)
		st[k] = v;

	io.save(st);
	return st;
}

/** `check`: the plan only (nothing built). → the final state. */
function check(io, local, version, st) {
	st ??= {};
	put(io, st, { state: 'checking' });

	const r = prepare(io, local, version);

	if (r[1])
		return put(io, st, { state: 'failed', error: r[1], finished: io.now() });

	return put(io, st, { state: 'checked', plan: r[0].plan, finished: io.now() });
}

/** The JSON body of POST /api/v1/build. */
function build_request(ctx, local) {
	const p = ctx.plan;
	const body = {
		client: `orbo/${local.orbo_version ?? 'unknown'}`,
		target: p.target,
		profile: p.profile,
		version: p.version,
		filesystem: ctx.fstype,
		diff_packages: true,
		packages: p.packages,
	};

	if (length(p.reinstall)) {
		const script = reinstall_script(p.reinstall, local.feed_url, local.key_pem);

		if (script)
			body.defaults = script;
	}

	return body;
}

/**
 * `build`: plan, then POST the request and poll it, download the image into `io.image_path`,
 * check its sha256 and size, run `sysupgrade -T`. → the final state (`ready`, `failed` or
 * `cancelled`); on `ready`, `image` says what was built and io.ready() registered the upload.
 */
function build(io, local, version, st) {
	st ??= {};
	put(io, st, { state: 'checking' });

	const r = prepare(io, local, version);

	if (r[1])
		return put(io, st, { state: 'failed', error: r[1], finished: io.now() });

	const ctx = r[0], plan = ctx.plan;

	put(io, st, { plan });

	if (length(plan.packages) > MAX_PACKAGES)
		return put(io, st, { state: 'failed', error: failure('too-many', `${length(plan.packages)} packages is more than ${MAX_PACKAGES}`), finished: io.now() });

	if (length(plan.reinstall) && !plan.reinstall_auto)
		return put(io, st, { state: 'failed', error: failure('no-defaults', 'This build server does not run first-boot scripts, so Orbo could not come back after the upgrade'), finished: io.now() });

	if (plan.estimate > 0 && plan.ram_max > 0 && plan.estimate > plan.ram_max)
		return put(io, st, { state: 'failed', error: failure('no-ram', 'Not enough free RAM for the image', { size: plan.estimate, max: plan.ram_max }), finished: io.now() });

	const body = build_request(ctx, local);

	if (length(plan.reinstall) && body.defaults == null)
		return put(io, st, { state: 'failed', error: failure('no-feed', 'The Orbo feed or its key is missing, so Orbo could not come back after the upgrade'), finished: io.now() });

	put(io, st, { state: 'building', build: { status: 'requested' } });

	let res = io.post_json(ctx.urls.build, body);
	const t0 = io.now();

	while (true) {
		if (res[2])
			return put(io, st, { state: 'failed', error: res[2], finished: io.now() });

		const code = res[0], j = res[1] ?? {};

		if (code == 200)
			break;

		if (code != 202)
			return put(io, st, { state: 'failed', error: failure('build-failed', server_message(j, code), { status: code }), finished: io.now() });

		const hash = j.request_hash ?? st.build?.hash;

		if (type(hash) != 'string' || !match(hash, /^[A-Za-z0-9]+$/))
			return put(io, st, { state: 'failed', error: failure('server', 'The build server gave no request hash'), finished: io.now() });

		const b = { status: j.detail == 'queued' ? 'queued' : 'building', hash };

		if (j.detail == 'queued' && j.queue_position != null)
			b.queue = +j.queue_position;

		if (type(j.imagebuilder_status) == 'string')
			b.step = j.imagebuilder_status;

		put(io, st, { build: b });

		if (io.now() - t0 > BUILD_MAX_S)
			return put(io, st, { state: 'failed', error: failure('timeout', 'The build took too long'), finished: io.now() });

		if (io.sleep(POLL_S))
			return put(io, st, { state: 'cancelled', finished: io.now() });

		res = io.get_status(`${ctx.urls.build}/${hash}`);
	}

	const j = res[1] ?? {};
	const img = pick_image(j.images, ctx.fstype, local.efi);

	if (img == null || type(j.bin_dir) != 'string' || !match(img.sha256 ?? '', /^[0-9a-f]{64}$/))
		return put(io, st, { state: 'failed', error: failure('no-image', 'The build has no sysupgrade image'), finished: io.now() });

	const size = +(img.size ?? 0);
	const max = io.ram_max();

	if (size > 0 && size > max)
		return put(io, st, { state: 'failed', error: failure('no-ram', 'Not enough free RAM for the image', { size, max }), finished: io.now() });

	const image = {
		name: img.name,
		size,
		sha256: img.sha256,
		version: j.version_number ?? plan.version,
		revision: j.version_code ?? null,
		hash: j.request_hash ?? st.build?.hash ?? null,
	};
	const manifest = j.manifest ?? {};
	const absent = filter(plan.packages, (p) => index(NO_INDEX, p) < 0 && type(manifest) == 'object' && length(manifest) && manifest[p] == null);

	if (length(absent))
		image.absent = absent;

	put(io, st, { state: 'downloading', image, progress: { received: 0, total: size } });

	const url = `${ctx.urls.store}/${replace(j.bin_dir, /^\/+/, '')}/${img.name}`;
	const dl = io.download(url, size, (n) => put(io, st, { progress: { received: n, total: size } }));

	if (dl == 'cancelled')
		return put(io, st, { state: 'cancelled', finished: io.now() });

	if (dl)
		return put(io, st, { state: 'failed', error: dl, finished: io.now() });

	put(io, st, { state: 'verifying' });

	const sum = io.sha256();

	if (sum != img.sha256) {
		io.drop();
		return put(io, st, { state: 'failed', error: failure('sha256', 'The downloaded image does not match its SHA-256', { expected: img.sha256, got: sum ?? '' }), finished: io.now() });
	}

	image.check = io.test_image();
	io.ready(image);

	return put(io, st, { state: 'ready', progress: null, finished: io.now() });
}

/** The state for the UI (no pid), with `running` and a dead runner reported as interrupted. */
function view(st, alive, now) {
	if (st == null)
		return { state: 'idle' };

	const out = { ...st };

	delete out.pid;

	if (index(RUNNING, st.state) >= 0 && !alive) {
		out.state = 'failed';
		out.error = failure('interrupted', 'The upgrade check stopped unexpectedly');
	}

	if (out.progress == null)
		delete out.progress;

	return out;
}

export {
	DIR, SERVER, UPSTREAM, ORBO_FEED, NO_INDEX, POLL_S, BUILD_MAX_S, MAX_PACKAGES, RUNNING,
	valid_version, branch_of, version_cmp, versions, version_path, find_profile, pick_image, rev_num,
	provider, plan_packages, target_defaults, sh_quote, reinstall_script, urls, index_packages,
	failure, server_message, prepare, check, build_request, build, view
};
