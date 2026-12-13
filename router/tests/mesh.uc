#!/usr/bin/ucode
// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Runs on the router (QEMU image, orbo installed): `ucode /path/to/mesh.uc`, exit 0 = pass.
//
// orbo.mesh (#250) against the real rpcd: the object, `status` with the image's wpad (whatever it is:
// its features must agree with OpenWrt's own `hostapd -v11r` / `wpa_supplicant -vmesh` probes) and a
// configured radio without hardware, also through uhttpd's /ubus on 8888 with the orbo ACL. The QEMU
// image has no radio: the 802.11s backhaul itself needs two real routers (#69).

import * as ubus from 'ubus';
import { cursor } from 'uci';
import { access, popen, readfile, writefile, unlink } from 'fs';
import * as P from 'orbo.ports';
import * as U from 'orbo.uciops';

const conn = ubus.connect();
const RADIO = 'orbomesh0';
let failures = 0;

function check(name, cond, detail) {
	printf('%s %s%s\n', cond ? 'ok  ' : 'FAIL', name, (!cond && detail != null) ? sprintf(' — %J', detail) : '');
	if (!cond) failures++;
	return cond;
}

function rc_of(cmd) {
	const p = popen(`${cmd} >/dev/null 2>&1`, 'r');
	p.read('all');
	return p.close();
}

function http_call(sid, object, method, args) {
	const body = sprintf('%J', { jsonrpc: '2.0', id: 1, method: 'call', params: [sid, object, method, args] });
	writefile('/tmp/orbo-mesh-req.json', body);
	const p = popen("uclient-fetch -q -O - --header 'Content-Type: application/json' --post-file /tmp/orbo-mesh-req.json http://127.0.0.1:8888/ubus 2>/dev/null", 'r');
	const out = p.read('all');
	p.close();
	unlink('/tmp/orbo-mesh-req.json');
	try { return json(out); } catch (e) { return out; }
}

const listed = conn.list('orbo.mesh');
const sig = type(listed) == 'array' ? listed[0] : listed;
check('orbo.mesh is registered with status', sig?.status != null, listed ?? conn.error());

let s = conn.call('orbo.mesh', 'status', {});

check('status answers', type(s?.wpad) == 'object' && type(s?.radios) == 'array', s ?? conn.error());
check('the mesh package is wpad-mesh-mbedtls', s?.package == 'wpad-mesh-mbedtls', s?.package);

for (let k in ['ft', 'rrm', 'wnm', 'mesh'])
	check(`wpad.${k} is a boolean`, type(s?.wpad?.[k]) == 'bool', s?.wpad);

if (access('/usr/sbin/hostapd'))
	check('wpad.ft agrees with hostapd -v11r', s.wpad.ft == (rc_of('/usr/sbin/hostapd -v11r') == 0), s.wpad);
else
	check('no hostapd: no 802.11r', s.wpad.ft == false || s.wpad.package != null, s.wpad);

if (access('/usr/sbin/wpa_supplicant'))
	check('wpad.mesh agrees with wpa_supplicant -vmesh', s.wpad.mesh == (rc_of('/usr/sbin/wpa_supplicant -vmesh') == 0), s.wpad);

if (s?.wpad?.variant == 'basic')
	check('the basic wpad has no 802.11v nor mesh', !s.wpad.wnm && !s.wpad.mesh, s.wpad);

/* ── a radio without hardware ────────────────────────────────────────── */

const c = cursor();
// Without radios there may be no /etc/config/wireless at all (the x86 image).
const had_config = readfile('/etc/config/wireless') != null;

if (!had_config)
	writefile('/etc/config/wireless', '');

c.set('wireless', RADIO, 'wifi-device');
c.set('wireless', RADIO, 'type', 'mac80211');
c.set('wireless', RADIO, 'band', '5g');
c.set('wireless', RADIO, 'path', 'platform/orbo-no-such-device');
c.commit('wireless');

s = conn.call('orbo.mesh', 'status', {});

const rad = filter(s?.radios ?? [], (x) => x.radio == RADIO)[0];

check('a configured radio is listed with its band', rad?.band == '5g', s?.radios);
check('no phy: nothing said about mesh', rad != null && rad.mesh == null && rad.mesh_ap == null, rad);

c.delete('wireless', RADIO);
c.commit('wireless');

if (!had_config)
	unlink('/etc/config/wireless');

/* ── through /ubus with the orbo ACL ─────────────────────────────────── */

const ses = conn.call('session', 'create', { timeout: 120 });
const sid = ses?.ubus_rpc_session;

conn.call('session', 'grant', { ubus_rpc_session: sid, scope: 'ubus', objects: [['orbo.mesh', 'status']] });

const h = http_call(sid, 'orbo.mesh', 'status', {});

check('status over /ubus', h?.result?.[0] == 0 && type(h?.result?.[1]?.wpad) == 'object', h);

conn.call('session', 'destroy', { ubus_rpc_session: sid });

/* ── setHost / setSatellite: config generation through orbo.apply (nothing applied) ── */

function session() {
	const id = conn.call('session', 'create', { timeout: 300 }).ubus_rpc_session;
	const objects = [];

	for (let n in ['dhcp', 'firewall', 'mwan3', 'network', 'orbo', 'system', 'wireless'])
		push(objects, [n, 'read'], [n, 'write']);

	conn.call('session', 'grant', { ubus_rpc_session: id, scope: 'uci', objects });
	conn.call('session', 'grant', { ubus_rpc_session: id, scope: 'ubus', objects: [['orbo.apply', '*'], ['orbo.mesh', '*'], ['orbo.wizard', '*']] });
	return id;
}

const A = session();
const apply = (method, args) => conn.call('orbo.apply', method, { ...(args ?? {}), ubus_rpc_session: A });
const b64url = (str) => replace(replace(replace(b64enc(str), '+', '-'), '/', '_'), /=+$/, '');
const CODE = 'ORBO1-' + b64url(sprintf('%J', { v: 1, id: 'orbo-1a2b3c4d', k: 'secret-mesh-key-0123', b: '5g', c: 44, w: 80, s: 'Main-Home', e: 'sae-mixed', p: 'main-password-1', l: '192.168.1.1/24', h: 'Orbo-Main' }));

apply('discard');

let r = http_call(A, 'orbo.mesh', 'setSatellite', { enabled: true, code: 'nope', backhaul: 'wired' });

check('setSatellite refuses a bad code', r?.result?.[1]?.error?.fields?.code == 'bad-value', r);

r = http_call(A, 'orbo.mesh', 'setHost', { enabled: true, radio: 'radio9' });
check('setHost refuses without the mesh wpad or radio', r?.result?.[1]?.error?.fields != null, r);

r = http_call(A, 'orbo.mesh', 'setSatellite', { enabled: true, code: CODE, backhaul: 'wired' });
check('setSatellite (cable) stages', r?.result?.[1]?.status?.state == 'staged', r);
check('the reply names the main router and the fallback', r?.result?.[1]?.main == 'Orbo-Main' && r?.result?.[1]?.fallback == '192.168.254.1', r?.result?.[1]);

const net = conn.call('uci', 'get', { config: 'network', ubus_rpc_session: A })?.values ?? {};
const dhcp = conn.call('uci', 'get', { config: 'dhcp', ubus_rpc_session: A })?.values ?? {};
const orbo = conn.call('uci', 'get', { config: 'orbo', ubus_rpc_session: A })?.values ?? {};

check('network.satellite is a DHCP client on the LAN bridge', net.satellite?.proto == 'dhcp' && net.satellite?.device == net.lan?.device, net.satellite);
check('network.lan on the fallback subnet', index(net.lan?.ipaddr ?? '', '192.168.254.1/') == 0 || index(net.lan?.ipaddr ?? '', '10.254.254.1/') == 0, net.lan);
check('no DHCP of its own on the LAN', dhcp.lan == null || dhcp.lan.ignore == '1', dhcp.lan);
check('orbo.mesh keeps what it replaced', orbo.mesh?.role == 'satellite' && orbo.mesh?.backhaul == 'wired' && orbo.mesh?.code == CODE, orbo.mesh);
check('labelled Satellite mode', 'Satellite mode' in uniq(map(apply('diff')?.changes ?? [], (c) => c.label)));

apply('discard');
check('discarded', apply('status')?.state == 'idle');

r = http_call(A, 'orbo.mesh', 'setSatellite', { enabled: false });
check('router mode on a router: nothing to stage', r?.result?.[1]?.status?.state == 'idle', r);

/* ── a code with the main router's Guest network, on a cable (#353) ── */

const CODE_N = 'ORBO1-' + b64url(sprintf('%J', { v: 1, id: 'orbo-1a2b3c4d', k: 'secret-mesh-key-0123', b: '5g', c: 44, w: 80, s: 'Main-Home', e: 'sae-mixed', p: 'main-password-1', l: '192.168.1.1/24', h: 'Orbo-Main', n: { guest: { s: 'Main-Guest', e: 'psk2', p: 'main-guest-pass', b: ['2g'] } } }));

r = http_call(A, 'orbo.mesh', 'setSatellite', { enabled: true, code: CODE_N, backhaul: 'wired' });
check('setSatellite (cable, Guest) stages', r?.result?.[1]?.status?.state == 'staged', r);

const gnet = conn.call('uci', 'get', { config: 'network', ubus_rpc_session: A })?.values ?? {};

check('Guest on its VLAN without an address', gnet.guest?.device == 'br-lan.40' && gnet.guest?.proto == 'none' && gnet.guest?.ipaddr == null, gnet.guest);
check('DHCP client on the LAN VLAN', gnet.satellite?.device == 'br-lan.1' && gnet.lan?.device == 'br-lan.1', [gnet.satellite, gnet.lan]);
apply('discard');
check('discarded again', apply('status')?.state == 'idle');

/* ── access point mode (#345): the wizard's plan, validated only (nothing staged) ── */

const plan = conn.call('orbo.wizard', 'defaults', { ubus_rpc_session: A })?.plan;

if (plan) {
	plan.admin.password = 'orbo-ap-ci-password';
	plan.internet = { mode: 'ap', uplinks: [] };

	const v = conn.call('orbo.wizard', 'validate', { plan, ubus_rpc_session: A });
	const ch = v?.changes ?? [];
	const has = (config, section, option, value) =>
		length(filter(ch, (c) => c.config == config && c.section == section && (option == null || (c.option == option && c.value == value)))) > 0;

	check('access point plan validates', v?.valid == true, v?.errors);
	check('access point: the reconnect guide of the upstream router', v?.reconnect?.ap == true && v?.reconnect?.bridge == 'on' && index(v?.reconnect?.fallback ?? '', '192.168.254.1') > 0, v?.reconnect);
	check('access point: role ap in orbo.mesh', has('orbo', 'mesh', 'role', 'ap'), ch);
	check('access point: DHCP client on the LAN bridge', has('network', 'satellite', null), ch);
	check('access point: no DHCP of its own', has('dhcp', 'lan', 'ignore', '1'), ch);
	check('access point: the WAN port joins the LAN', has('network', 'wan', 'disabled', '1') || has('network', 'wan', null), ch);
	check('access point: nothing staged', apply('status')?.state == 'idle');

	plan.internet.ap = { side: 'yes' };

	const sb = conn.call('orbo.wizard', 'validate', { plan, ubus_rpc_session: A });

	check('access point: side networks must be a boolean (#353)', length(filter(sb?.errors ?? [], (e) => e.field == 'internet.ap.side')) == 1, sb?.errors);
}
else
	check('wizard defaults for the access point plan', false, plan);

conn.call('session', 'destroy', { ubus_rpc_session: A });

/* ── Guest tagged on the LAN ports (#353), applied to the real netifd, then put back ── */

// The LAN keeps its address and stays untagged on its port, so the ssh session of this test survives.
const NETWORK = '/etc/config/network';
const before = readfile(NETWORK);
const live = cursor();
const iface = (name) => conn.call(`network.interface.${name}`, 'status', {});

function wait_for(pred) {
	for (let i = 0; i < 30; i++) {
		if (pred())
			return true;

		system('sleep 1');
	}

	return false;
}

try {
	const snap = { network: live.get_all('network') };
	const vb = U.builder(snap);

	vb.ensure('network', 'interface', 'guest', { device: 'br-lan.40', proto: 'none' });
	check('carry: there is a LAN bridge', P.carry_ops(vb, ['guest']) == true);

	for (let op in vb.ops()) {
		const section = op.name ?? op.section;

		if (op.op == 'add')
			live.set('network', section, op.type);

		for (let o, v in op.values)
			if (U.is_empty(v))
				live.delete('network', section, o);
			else
				live.set('network', section, o, v);
	}

	live.commit('network');
	system('/etc/init.d/network reload >/dev/null 2>&1');

	check('carry: netifd brings guest up on br-lan.40', wait_for(() => iface('guest')?.up == true), iface('guest'));
	check('carry: guest has no IPv4 address', length(iface('guest')?.['ipv4-address'] ?? []) == 0, iface('guest'));
	check('carry: lan is up on br-lan.1 with its address', wait_for(() => iface('lan')?.up == true && iface('lan')?.l3_device == 'br-lan.1' && length(iface('lan')?.['ipv4-address'] ?? []) > 0), iface('lan'));
	check('carry: the bridge filters VLANs', trim(readfile('/sys/class/net/br-lan/bridge/vlan_filtering') ?? '') == '1');
}
catch (e) {
	check('carry: no exception', false, `${e}`);
}

writefile(NETWORK, before);
system('/etc/init.d/network reload >/dev/null 2>&1');
check('carry: the stock LAN is back', wait_for(() => iface('lan')?.up == true && iface('lan')?.l3_device == 'br-lan' && length(iface('lan')?.['ipv4-address'] ?? []) > 0), iface('lan'));

exit(failures ? 1 : 0);
