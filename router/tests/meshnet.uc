#!/usr/bin/ucode
// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Runs on the router (QEMU image, orbo installed): `ucode /path/to/meshnet.uc`, exit 0 = pass.
//
// Guest over the mesh link (#367) on the real netifd, firewall and dnsmasq. The image has no radio: a
// network namespace behind a veth in br-lan plays the satellite (on real routers the 802.11s interface is
// that bridge port), with the VXLAN a satellite gets. A device there must get a Guest address from the main
// router through it, pass full-size packets and reach neither Orbo nor the LAN. Then the same with Guest on
// its VLAN of the LAN bridge. run.sh installs `vxlan` (through orbo.packages), ip-full and kmod-veth first.

import * as ubus from 'ubus';
import { cursor } from 'uci';
import { access, popen, readfile, writefile, unlink } from 'fs';
import * as M from 'orbo.mesh';
import * as P from 'orbo.ports';
import * as U from 'orbo.uciops';

const conn = ubus.connect();
const IP = '/usr/libexec/ip-full', NS = 'orbosat', LEASE = '/tmp/orbo-meshnet.lease', SCRIPT = '/tmp/orbo-meshnet.sh';
const NFT = '/usr/share/nftables.d/ruleset-post/92-orbo-mesh.nft', ULA = 'fd4f:7262:6f::2';
const CONFIGS = ['network', 'dhcp', 'firewall'];
let failures = 0, macs = 0;

function check(name, cond, detail) {
	printf('%s %s%s\n', cond ? 'ok  ' : 'FAIL', name, (!cond && detail != null) ? sprintf(' — %J', detail) : '');
	if (!cond) failures++;
	return cond;
}

function sh(cmd) {
	const p = popen(`${cmd} 2>&1`, 'r'), out = p.read('all'), rc = p.close();
	return { rc, out: trim(out ?? '') };
}

const sat = (cmd) => sh(`${IP} netns exec ${NS} ${cmd}`);
const iface = (name) => conn.call(`network.interface.${name}`, 'status', {});
const mtu = (dev) => trim(readfile(`/sys/class/net/${dev}/mtu`) ?? '');

function wait_for(pred) {
	for (let i = 0; i < 40; i++) {
		if (pred())
			return true;

		system('sleep 1');
	}

	return false;
}

if (!check('netifd knows vxlan6', conn.call('network', 'get_proto_handlers')?.vxlan6 != null) ||
    !check('ip-full is there', access(IP)))
	exit(1);

function commit(ops) {
	const c = cursor();

	for (let op in ops) {
		if (!(op.config in CONFIGS))
			continue;

		const s = op.name ?? op.section;

		if (op.op == 'delete') {
			c.delete(op.config, s);
			continue;
		}

		if (op.op == 'add')
			c.set(op.config, s, op.type);

		for (let o, v in op.values)
			if (U.is_empty(v))
				c.delete(op.config, s, o);
			else
				c.set(op.config, s, o, v);
	}

	for (let n in CONFIGS)
		c.commit(n);
}

function reload() {
	system('/etc/init.d/network reload >/dev/null 2>&1; sleep 3; /etc/init.d/firewall reload >/dev/null 2>&1; /etc/init.d/dnsmasq reload >/dev/null 2>&1');
}

function snapshot() {
	const c = cursor(), cfg = {};

	for (let n in [...CONFIGS, 'orbo'])
		cfg[n] = c.get_all(n) ?? {};

	return cfg;
}

/** The satellite's VXLAN, made again. `opts`: more settings of `ip link add`, before and in its VXLAN part. */
function satellite_vxlan(opts, vx_opts) {
	sat(`${IP} link del vxsat`);

	const r = sat(`${IP} link add vxsat ${opts ?? ''} type vxlan id ${P.VLAN.guest} group ${M.VX.peer6addr} dev satup dstport ${M.VX.port} ${vx_opts ?? ''}`);

	return r.rc == 0 ? sat(`${IP} link set vxsat up`) : r;
}

/** Packets the main router dropped because their sender is not a link-local address (#419). */
function dropped() {
	const m = match(sh('nft list table inet orbo_mesh').out, /counter packets ([0-9]+)[^\n]*comment "guest"/);

	return m ? +m[1] : null;
}

/** A Guest lease on the satellite through its VXLAN: [address, router, mtu] or null. */
function lease() {
	unlink(LEASE);
	sat('ip addr flush dev vxsat scope global');

	for (let i = 0; i < 6; i++) {
		sat(`udhcpc -i vxsat -n -q -t 5 -T 2 -O mtu -s ${SCRIPT}`);

		if (access(LEASE))
			return split(trim(readfile(LEASE)), ' ');
	}

	return null;
}

function diag() {
	print(sh(`${IP} -d link show type vxlan; ls /sys/class/net/br-guest/brif; ${IP} addr show br-guest; ${IP} netns exec ${NS} ${IP} -d addr; nft list chain inet fw4 input_guest; nft list table inet orbo_mesh; ${IP} -6 route show table all | grep fe80; logread | grep 'migrated from' | head -n 20; logread | grep -v dropbear | tail -n 30`).out, '\n');
}

function traffic(when) {
	check(`${when}: the VXLAN interface is up`, wait_for(() => iface('orbo_vx_guest')?.up == true), iface('orbo_vx_guest'));
	check(`${when}: it is a port of br-guest`, wait_for(() => access('/sys/class/net/br-guest/brif/orbo_vx_guest')));
	check(`${when}: guest has its address on br-guest`, wait_for(() => iface('guest')?.l3_device == 'br-guest' && iface('guest')?.['ipv4-address']?.[0]?.address == '192.168.40.1'), iface('guest'));
	check(`${when}: the LAN keeps its MTU, guest has the smaller one`, mtu('br-lan') == '1500' && mtu('br-guest') == '1430', [mtu('br-lan'), mtu('br-guest')]);

	const l = lease();

	if (!check(`${when}: a device behind the satellite gets a Guest address`, l != null && index(l[0], '192.168.40.') == 0, l))
		return diag();

	check(`${when}: it is told the MTU`, l[2] == '1430', l);

	const p = sh(`ping -c 3 -W 2 -s 1402 ${l[0]}`);

	check(`${when}: full-size packets pass both ways`, p.rc == 0, p.out);

	for (let a in ['192.168.40.1', '192.168.1.1'])
		check(`${when}: a guest cannot open Orbo at ${a}`, sat(`uclient-fetch -q -T 5 -O /dev/null http://${a}:8888/`).rc != 0);

	// #419: while the link-local address of a router is not ready (the first second or two of its LAN), its
	// VXLAN packets leave with another address. The kernel of the other side then learned the device's place
	// without an interface, kept it so once the link-local address came, and its replies were lost for good.
	// Here a new device whose very first packets come that way.
	const mac = `02:4f:72:62:6f:${sprintf('%02x', ++macs)}`, seen = dropped();

	sat(`${IP} addr add ${ULA}/64 dev satup nodad`);
	const early = satellite_vxlan(`address ${mac}`, `local ${ULA}`);

	check(`${when}: a satellite without its link-local address yet`, early.rc == 0, early.out);
	sat('udhcpc -i vxsat -n -q -t 2 -T 1 -s /bin/true');
	sat(`${IP} addr del ${ULA}/64 dev satup`);
	check(`${when}: its packets came, and the router did not learn from them`, dropped() > (seen ?? 0), [seen, dropped()]);

	const ready = satellite_vxlan(`address ${mac}`), l2 = lease();

	if (!check(`${when}: its device gets an address once the link-local address is there`, ready.rc == 0 && l2 != null && index(l2[0], '192.168.40.') == 0, l2 ?? ready.out))
		diag();

	// The kernel deletes the VXLAN with the LAN bridge: it must come back into br-guest by itself.
	system('ifdown lan; sleep 2; ifup lan; sleep 3');
	check(`${when}: after a LAN restart it is a port of br-guest again`, wait_for(() => iface('lan')?.up == true && access('/sys/class/net/br-guest/brif/orbo_vx_guest')));

	const again = lease();

	if (!check(`${when}: after a LAN restart a device still gets an address`, again != null && index(again[0], '192.168.40.') == 0, again))
		diag();
}

const before = {};

for (let n in CONFIGS)
	before[n] = readfile(`/etc/config/${n}`);

writefile(SCRIPT, `#!/bin/sh
[ "$1" = bound ] || exit 0
${IP} addr add "$ip/24" dev "$interface"
${IP} route replace default via "$router" dev "$interface"
echo "$ip $router $mtu" >${LEASE}
`);
system(`chmod +x ${SCRIPT}`);

try {
	const up = sh(`${IP} netns add ${NS} && ${IP} link add orbosat0 type veth peer name satup && ${IP} link set satup netns ${NS} && ${IP} link set orbosat0 up && ` +
		`${IP} netns exec ${NS} ${IP} link set lo up && ${IP} netns exec ${NS} ${IP} link set satup up`);

	check('the satellite namespace', up.rc == 0, up.out);

	/* Guest on its own bridge (Wi-Fi only on the main router) */

	let b = U.builder(snapshot());
	const br = filter(b.sections('network', 'device'), (s) => s.name == 'br-lan')[0];

	b.set('network', br['.name'], { ports: [...U.list(br, 'ports'), 'orbosat0'] });
	P.port_ops(b, [], {}, { guest: true });
	commit(b.ops());

	b = U.builder(snapshot());
	M.host_side_ops(b, true);
	commit(b.ops());
	reload();

	// A satellite is an Orbo router too: the same rules there.
	const rules = sat(`nft -f ${NFT}`);

	check('the VXLAN rules load on the satellite', rules.rc == 0, rules.out);

	const vx = satellite_vxlan();

	check('the satellite VXLAN', vx.rc == 0, vx.out);
	traffic('own bridge');

	// ip-full is only in this VM: the hotplug script must work with busybox's ip.
	check("busybox's ip can do it", sh(`${IP} link set orbo_vx_guest nomaster && ACTION=ifup INTERFACE=orbo_vx_guest sh -c 'ip() { busybox ip "$@"; }; . /etc/hotplug.d/iface/20-orbo-mesh'`).rc == 0 && access('/sys/class/net/br-guest/brif/orbo_vx_guest'));

	// A satellite may have its firewall off: the script loads the rules then.
	check('the hotplug script loads the VXLAN rules', sh('nft delete table inet orbo_mesh && ACTION=ifup INTERFACE=orbo_vx_guest sh /etc/hotplug.d/iface/20-orbo-mesh; nft list table inet orbo_mesh').rc == 0);

	/* Guest on its VLAN, tagged on the LAN ports too (#353) */

	b = U.builder(snapshot());
	M.host_side_ops(b, false);
	commit(b.ops());

	b = U.builder(snapshot());
	b.set('network', 'guest', { device: 'br-lan.40' });
	P.carry_ops(b, ['guest']);
	commit(b.ops());

	b = U.builder(snapshot());
	M.host_side_ops(b, true);
	commit(b.ops());
	reload();
	check('with the VLAN: lan is on br-lan.1', wait_for(() => iface('lan')?.up == true && iface('lan')?.l3_device == 'br-lan.1'), iface('lan'));
	check('with the VLAN: it is a port of br-guest too', wait_for(() => access('/sys/class/net/br-guest/brif/br-lan.40')));
	traffic('with the VLAN');

	// The control of the refusals above: from the LAN side of the same namespace, Orbo answers.
	sat(`${IP} addr add 192.168.1.250/24 dev satup`);
	check('control: the LAN side of the satellite opens Orbo', wait_for(() => sat('uclient-fetch -q -T 5 -O /dev/null http://192.168.1.1:8888/').rc == 0));
}
catch (e) {
	check('no exception', false, `${e}`);
}

for (let n in CONFIGS)
	writefile(`/etc/config/${n}`, before[n]);

sh(`${IP} netns del ${NS}; ${IP} link del orbosat0`);
unlink(SCRIPT);
unlink(LEASE);
reload();
check('the stock LAN is back', wait_for(() => iface('lan')?.up == true && iface('lan')?.l3_device == 'br-lan' && length(iface('lan')?.['ipv4-address'] ?? []) > 0), iface('lan'));
check('no VXLAN is left', wait_for(() => !access('/sys/class/net/orbo_vx_guest')));

exit(failures ? 1 : 0);
