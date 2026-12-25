// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// casting and printers (#362): a device that speaks multicast DNS from port 5353, as phones and casting
// devices do (tests/reflector.uc runs it in network namespaces behind two bridges).
//   ucode peer.uc serve <own ip> <tcp port> <name>
//     answers _googlecast._tcp ("<name>", <tcp port>), _http._tcp ("<name>-web") and <name>.local by
//     multicast, and accepts TCP connections on <tcp port>. Runs until killed.
//   ucode peer.uc ask <own ip> <name> <type: 1 = A, 12 = PTR> <seconds> [text]
//     asks by multicast once a second and prints the records heard, as JSON; stops early at one whose
//     name or value holds <text>.
//   ucode peer.uc connect <ip> <port>
//     prints "open" when a TCP connection is accepted within 3 s, else "closed".
import * as socket from 'socket';
import { u16, at16, encode, read_name, records } from './wire.uc';

const GROUP = '224.0.0.251';
const mode = ARGV[0], ip = ARGV[1];

function mdns() {
	const s = socket.create(socket.AF_INET, socket.SOCK_DGRAM);

	s.setopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, true);

	if (!s.bind({ family: socket.AF_INET, address: '0.0.0.0', port: 5353 }))
		die(`bind: ${socket.error()}`);

	const m = { multiaddr: GROUP, address: ip, ifindex: 0 };

	if (!s.setopt(socket.IPPROTO_IP, socket.IP_ADD_MEMBERSHIP, m) || !s.setopt(socket.IPPROTO_IP, socket.IP_MULTICAST_IF, m))
		die(`multicast: ${socket.error()}`);

	s.setopt(socket.IPPROTO_IP, socket.IP_MULTICAST_TTL, 255);

	return s;
}

const send = (s, pkt) => s.send(pkt, 0, { family: socket.AF_INET, address: GROUP, port: 5353 });

function rr(name, rtype, data) {
	return encode(name) + u16(rtype) + u16(rtype == 12 ? 1 : 0x8001) + u16(0) + u16(120) + u16(length(data)) + data;
}

function service(kind, name, port) {
	return [
		rr(kind, 12, encode(`${name}.${kind}`)),
		rr(`${name}.${kind}`, 33, u16(0) + u16(0) + u16(port) + encode(`${ARGV[3]}.local`)),
		rr(`${name}.${kind}`, 16, chr(4) + 'id=1'),
	];
}

function serve(port, host) {
	const addr = rr(`${host}.local`, 1, chr(...map(split(ip, '.'), (x) => +x)));
	const zone = {
		'_googlecast._tcp.local': [...service('_googlecast._tcp.local', host, port), addr],
		'_http._tcp.local': [...service('_http._tcp.local', `${host}-web`, 80), addr],
		[`${host}.local`]: [addr],
	};
	const s = mdns();
	const t = socket.listen('0.0.0.0', port, { family: socket.AF_INET, socktype: socket.SOCK_STREAM }, 8, true);

	if (!t)
		die(`listen: ${socket.error()}`);

	while (true) {
		for (let ev in socket.poll(1000, s, t) ?? []) {
			if (!ev[1])
				continue;

			if (ev[0] == t) {
				t.accept()?.close();
				continue;
			}

			const b = s.recv(4096) ?? '';

			// Queries only (QR bit clear).
			if (length(b) < 12 || (ord(b, 2) & 0x80))
				continue;

			for (let i = 0, o = 12; i < at16(b, 4) && o < length(b); i++) {
				const q = read_name(b, o);
				const answers = zone[q[0]];

				o = q[1] + 4;

				if (answers)
					send(s, u16(0) + u16(0x8400) + u16(0) + u16(length(answers)) + u16(0) + u16(0) + join('', answers));
			}
		}
	}
}

function ask(name, qtype, seconds, text) {
	const s = mdns();
	const pkt = u16(0) + u16(0) + u16(1) + u16(0) + u16(0) + u16(0) + encode(name) + u16(qtype) + u16(1);
	const end = time() + seconds, seen = {}, got = [];
	let asked = 0, found = false;

	while (!found && time() <= end) {
		if (time() != asked) {
			asked = time();
			send(s, pkt);
		}

		const ev = socket.poll(300, s);

		if (!length(ev) || !ev[0][1])
			continue;

		const b = s.recv(9000) ?? '';

		if (length(b) < 12 || !(ord(b, 2) & 0x80))
			continue;

		for (let r in records(b)) {
			const k = sprintf('%J', r);

			if (!seen[k])
				push(got, r);

			seen[k] = true;
			found ||= text != null && index(k, text) >= 0;
		}
	}

	printf('%J\n', got);
}

switch (mode) {
case 'serve':
	serve(+ARGV[2], ARGV[3]);
	break;

case 'ask':
	ask(ARGV[2], +ARGV[3], +ARGV[4], ARGV[5]);
	break;

case 'connect':
	print(socket.connect(ip, +ARGV[2], { family: socket.AF_INET, socktype: socket.SOCK_STREAM }, 3000) ? 'open\n' : 'closed\n');
	break;
}
