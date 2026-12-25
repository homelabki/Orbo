// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// mdns (#317): one mDNS question with the unicast-response bit, sent to <server>:5353, as a phone or a
// Mac would ask (tests/mdns.sh runs it from a network namespace on br-lan).
//   ucode query.uc <server> <name> <type: 1 = A, 12 = PTR>
// Prints every record of the answers received within 2 s as JSON: [{ name, type: "A"|"PTR"|"SRV", value }].
import * as socket from 'socket';
import { u16, encode, records } from './wire.uc';

const server = ARGV[0], qname = ARGV[1], qtype = +ARGV[2];

const s = socket.create(socket.AF_INET, socket.SOCK_DGRAM);
const pkt = u16(0) + u16(0) + u16(1) + u16(0) + u16(0) + u16(0) + encode(qname) + u16(qtype) + u16(0x8001);
let got = [];

for (let attempt = 0; attempt < 5 && !length(got); attempt++) {
	s.send(pkt, 0, { family: socket.AF_INET, address: server, port: 5353 });

	for (let wait = 2000; ; wait = 500) {
		const ev = socket.poll(wait, s);

		if (!length(ev) || !ev[0][1])
			break;

		push(got, ...records(s.recv(4096) ?? ''));
	}
}

s.close();
printf('%J\n', got);
