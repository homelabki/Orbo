#!/usr/bin/ucode
// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Runs on the router (QEMU image, orbo installed): `ucode /path/to/wifipass.uc`, exit 0 = pass.
//
// Several passwords on one Wi-Fi name (#392) with the stock wpad-basic-mbedtls and the kernel's simulated radios
// (mac80211_hwsim): the real netifd, hostapd and wpa_supplicant. One radio is the access point, two are devices.
// Checked: a device lands on the network of its password, a new password or a revoked one disconnects nobody else,
// a revoked one disconnects its device, and the passwords stay out of UCI and the logs.

import * as ubus from 'ubus';
import { cursor } from 'uci';
import { popen, readfile, writefile, unlink, stat, lsdir, basename, readlink } from 'fs';
import * as W from 'orbo.wifipass';

const conn = ubus.connect(null, 60);
const MAIN = 'maple-harbor-7319', EMMA = 'emma-guest-4417', SSID = 'Orbo PSK Test';
let failures = 0;

function check(name, cond, detail) {
	printf('%s %s%s\n', cond ? 'ok  ' : 'FAIL', name, (!cond && detail != null) ? sprintf(' — %J', detail) : '');
	if (!cond) failures++;
	return cond;
}

function run(cmd) {
	const p = popen(`${cmd} 2>&1`, 'r'), out = p.read('all');
	p.close();
	return out;
}

function wait_for(fn, s) {
	for (let i = 0; i < s; i++) {
		if (fn())
			return true;

		sleep(1000);
	}

	return false;
}

const call = (object, method, args) => conn.call(object, method, args ?? {});

/* ── radios ──────────────────────────────────────────────────────────── */

const before = {};

for (let c in ['wireless', 'network', 'orbo'])
	before[c] = readfile(`/etc/config/${c}`);

let apk = null;

if (!wait_for(() => { apk = run('apk add kmod-mac80211-hwsim ucode-mod-nl80211 iw; echo rc=$?'); return index(apk, 'rc=0') >= 0; }, 5))
	check('simulated radios installed', false, apk);

// (modprobe takes no parameter here.)
const ins = run('rmmod mac80211_hwsim; insmod mac80211_hwsim radios=3');

check('three simulated radios', wait_for(() => length(lsdir('/sys/class/ieee80211') ?? []) == 3, 10), [lsdir('/sys/class/ieee80211'), ins]);
sleep(3000);	// OpenWrt's own detection writes /etc/config/wireless

// hostapd runs as `network`: ubusd lets it in by a file it reads when it starts, which came with wpad after that.
const on_ubus = () => length(conn.list('hostapd') ?? []) && length(conn.list('wpa_supplicant') ?? []);

if (!on_ubus())
	run('kill -HUP $(pidof ubusd); sleep 1; /etc/init.d/wpad restart');

check('hostapd is on ubus', wait_for(on_ubus, 20), run('ls /usr/share/acl.d; ps w | grep -E "hostapd|wpa_supp|ubusd"'));

// netifd loads its Wi-Fi part when it starts, and this image started without a radio.
if (!length(conn.list('network.wireless') ?? [])) {
	run('/etc/init.d/network restart');
	check('netifd knows Wi-Fi', wait_for(() => length(conn.list('network.wireless') ?? []) && call('network.interface.lan', 'status')?.up, 60),
		run('logread | grep -i wireless | tail -n 5'));
}

const phys = sort(lsdir('/sys/class/ieee80211') ?? []), PHY = phys[0];
const c0 = cursor();

if (!c0.get('network', 'guest')) {
	c0.set('network', 'orbo_test_br', 'device');
	c0.set('network', 'orbo_test_br', 'type', 'bridge');
	c0.set('network', 'orbo_test_br', 'name', 'br-guest');
	c0.set('network', 'orbo_test_br', 'bridge_empty', '1');
	c0.set('network', 'guest', 'interface');
	c0.set('network', 'guest', 'device', 'br-guest');
	c0.set('network', 'guest', 'proto', 'static');
	c0.set('network', 'guest', 'ipaddr', '192.168.77.1/24');
	c0.commit('network');
}

writefile('/etc/config/wireless', `
config wifi-device 'radio0'
	option type 'mac80211'
	option phy '${PHY}'
	option band '2g'
	option channel '1'
	option htmode 'HT20'
	option country 'FR'

config wifi-iface 'lan_2g'
	option device 'radio0'
	option mode 'ap'
	option network 'lan'
	option ssid '${SSID}'
	option encryption 'sae-mixed'
	option key '${MAIN}'
	option ieee80211r '1'
	option ft_over_ds '0'
`);
run('/etc/init.d/wpad enabled; /etc/init.d/wpad start; /etc/init.d/network reload; wifi up');

const ap = () => filter(call('network.wireless', 'status')?.radio0?.interfaces ?? [], (i) => i.section == 'lan_2g')[0];
const ifname = () => ap()?.ifname;
const vif = (net) => filter(ap()?.vlans ?? [], (v) => v.config?.network?.[0] == net)[0]?.ifname;
const master = (i) => basename(readlink(`/sys/class/net/${i}/master`) ?? '');
const beacons = () => index(run(`iw dev ${ifname()} info`), `ssid ${SSID}`) >= 0;

function diag() {
	print(run(`ubus list | grep -E "wireless|hostapd"; cat /etc/config/wireless; ubus call network.wireless status; iw dev; cat /var/run/hostapd-${PHY}.conf | grep -v -i pass; ls -la /etc/orbo-wifi-*; ps w | grep -E "hostapd|wpa_supp"; logread | grep -E "hostapd|wifi|netifd|wpa_supp" | tail -n 60`), '\n');
}

if (!check('the access point is on', wait_for(() => ifname() && beacons(), 60)))
	diag();

/* ── add ─────────────────────────────────────────────────────────────── */

const sid = call('session', 'create', { timeout: 900 }).ubus_rpc_session;
const grants = [];

for (let c in ['wireless', 'network', 'orbo'])
	push(grants, [c, 'read'], [c, 'write']);

call('session', 'grant', { ubus_rpc_session: sid, scope: 'uci', objects: grants });

const status = () => call('orbo.wifipass', 'status');
let s = status();

print(run('cat /tmp/wifipass.dbg; ubus call orbo.wifipass status >/dev/null; /etc/init.d/rpcd restart; sleep 3; ubus call orbo.wifipass status >/dev/null; echo restarted; cat /tmp/wifipass.dbg; for i in /sys/class/ieee80211/*; do echo $i; cat $i/index; done; iw phy | grep -E "Wiphy|AP/VLAN"'), '\n'); exit(1); // TEMPORARY (#392)
check('stock wpad: several passwords, Guest too', s?.ready && s.networks?.[0]?.targets?.guest == 'ok' && s.networks[0].targets.lan == 'ok', s ?? conn.error());
check('said before: becomes WPA2, fast roaming goes off', s?.networks?.[0]?.wpa2 === false && s.networks[0].roaming === true, s?.networks);

function change(what, method, args) {
	if (!check(`${what}: staged`, call('orbo.wifipass', method, { ubus_rpc_session: sid, ...args }) != null, conn.error()))
		return;

	check(`${what}: applied`, call('orbo.apply', 'apply', { ubus_rpc_session: sid, timeout: 60 }) != null, conn.error());
	sleep(4000);
	check(`${what}: kept`, call('orbo.apply', 'keep', { ubus_rpc_session: sid }) != null, conn.error());
}

const id_of = (name) => filter(status()?.passwords ?? [], (p) => p.name == name)[0]?.id;

change('Emma on Guest', 'add', { section: 'lan_2g', name: 'Emma', to: 'guest', key: EMMA });
s = status();
check('Emma is there', s?.passwords?.[0]?.name == 'Emma' && s.passwords[0].state == 'ok', s);

if (!check('an interface of its own, in the guest bridge', wait_for(() => vif('guest') && master(vif('guest')) == 'br-guest', 60), [ap(), vif('guest') ? master(vif('guest')) : null]))
	diag();

check('the network is back on', wait_for(beacons, 60));

const file = W.file_of(cursor().get_all('wireless', 'lan_2g')), st = stat(file ?? '/none');

check('the file: root and hostapd only', st?.perm != null && !st.perm.other_read && st.perm.group_read && !st.perm.group_write && st.gid == 101, st);

/* ── devices ─────────────────────────────────────────────────────────── */

function device(n, key) {
	const dev = `orbosta${n}`, out = run(`iw phy ${phys[n]} interface add ${dev} type managed`);

	check(`device ${n}`, stat(`/sys/class/net/${dev}`) != null, out);
	writefile(`/tmp/orbo-sta${n}.conf`, `network={\n\tssid="${SSID}"\n\tpsk="${key}"\n\tkey_mgmt=WPA-PSK\n\tscan_freq=2412\n}\n`);
	const sup = run(`ip link set ${dev} up; wpa_supplicant -B -P /tmp/orbo-sta${n}.pid -D nl80211 -i ${dev} -c /tmp/orbo-sta${n}.conf; echo rc=$?`);

	check(`device ${n}: wpa_supplicant runs`, index(sup, 'rc=0') >= 0, sup);

	return lc(trim(readfile(`/sys/class/net/${dev}/address`) ?? ''));
}

function stations(i) {
	const out = {};
	let mac = null;

	for (let l in split(i ? run(`iw dev ${i} station dump`) : '', '\n')) {
		const m = match(l, /^Station ([0-9a-f:]+)/), a = match(l, /authorized:[ \t]*yes/), t = match(l, /connected time:[ \t]*([0-9]+)/);

		if (m)
			mac = m[1];
		else if (a)
			out[mac] = { ...(out[mac] ?? {}), on: true };
		else if (t)
			out[mac] = { ...(out[mac] ?? {}), time: +t[1] };
	}

	return out;
}

const on = (i, mac) => stations(i)[mac]?.on === true;
const home = device(1, MAIN), emma = device(2, EMMA);

if (!check('the main password leads to Home', wait_for(() => on(ifname(), home), 60), [home, stations(ifname())]))
	diag();

if (!check('Emma\'s leads to Guest', wait_for(() => on(vif('guest'), emma), 60), [emma, stations(vif('guest')), stations(ifname())]))
	diag();

check('and not to Home', !on(ifname(), emma));
check('Home is the LAN bridge', master(ifname()) == 'br-lan', master(ifname()));

const seen = call('iwinfo', 'assoclist', { device: vif('guest') })?.results;

check('iwinfo lists a device of that interface', lc(seen?.[0]?.mac ?? '') == emma, seen);

/* ── add and revoke without disturbing the others ────────────────────── */

sleep(5000);

const t0 = stations(ifname())[home]?.time, t1 = stations(vif('guest'))[emma]?.time;

change('Tom on Home', 'add', { section: 'lan_2g', name: 'Tom', to: 'lan', key: '' });
sleep(3000);
check('a new password disconnects nobody', stations(ifname())[home]?.time > t0 && stations(vif('guest'))[emma]?.time > t1,
	[t0, stations(ifname()), t1, stations(vif('guest'))]);

const tom = call('orbo.wifipass', 'show', { ubus_rpc_session: sid, id: id_of('Tom') })?.password;

check('show gives the password', match(tom ?? '', /^[a-z2-9-]{14}$/) != null);

const t2 = stations(ifname())[home]?.time;

change('Emma revoked', 'revoke', { id: id_of('Emma') });

if (!check('her device is disconnected', wait_for(() => !on(vif('guest'), emma), 15), stations(vif('guest'))))
	diag();

sleep(8000);
check('and cannot come back', !on(vif('guest'), emma) && !on(ifname(), emma), [stations(vif('guest')), stations(ifname())]);
check('the others stay connected', stations(ifname())[home]?.time > t2, [t2, stations(ifname())]);

/* ── a missing file ──────────────────────────────────────────────────── */

for (let n in lsdir('/etc'))
	if (match(`/etc/${n}`, W.FILE_RE))
		unlink(`/etc/${n}`);

run('wifi down; sleep 2; wifi up');

if (!check('without its file the network still starts, with its own password', wait_for(() => on(ifname(), home), 60), stations(ifname())))
	diag();

check('said', status()?.passwords?.[0]?.state == 'lost', status());

/* ── secrets ─────────────────────────────────────────────────────────── */

const logs = run('logread') + (readfile('/tmp/orbo/events/log') ?? '') + (readfile('/var/run/orbo/apply.json') ?? '') +
	run('cat /etc/config/*') + sprintf('%J', status());

for (let k in [EMMA, tom ?? 'x'])
	check('not in the logs, the events, UCI or the status', index(logs, k) < 0, filter(split(logs, '\n'), (l) => index(l, k) >= 0)[0]);

/* ── clean up ────────────────────────────────────────────────────────── */

run('kill $(cat /tmp/orbo-sta1.pid /tmp/orbo-sta2.pid); rm -f /tmp/orbo-sta*');
call('session', 'destroy', { ubus_rpc_session: sid });

for (let c, text in before)
	if (text != null)
		writefile(`/etc/config/${c}`, text);
	else
		unlink(`/etc/config/${c}`);

run('wifi down; /etc/init.d/network reload; sleep 3; rmmod mac80211_hwsim; rm -f /etc/orbo-wifi-*.psk; apk del kmod-mac80211-hwsim iw');

printf('%s\n', failures ? `${failures} failure(s)` : 'all passed');
exit(failures ? 1 : 0);
