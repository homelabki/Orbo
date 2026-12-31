// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// TV box port (#425): a device that watches a live channel, for tests/tv.uc (run in a network namespace).
//   ucode udp.uc join <own ip> <group> <port> <seconds>
//     joins the multicast group and prints how many datagrams came for it.
//   ucode udp.uc send <ip> <port>
//     sends one datagram.
import * as socket from 'socket';

const s = socket.create(socket.AF_INET, socket.SOCK_DGRAM);

if (ARGV[0] == 'send') {
	s.send('orbo', 0, { family: socket.AF_INET, address: ARGV[1], port: +ARGV[2] });
}
else {
	const end = time() + +ARGV[4];
	let n = 0;

	// Bound to the group: nothing else is counted.
	if (!s.bind({ family: socket.AF_INET, address: ARGV[2], port: +ARGV[3] }) ||
	    !s.setopt(socket.IPPROTO_IP, socket.IP_ADD_MEMBERSHIP, { multiaddr: ARGV[2], address: ARGV[1], ifindex: 0 }))
		die(`join: ${socket.error()}`);

	while (time() < end) {
		const ev = socket.poll(300, s);

		if (length(ev) && ev[0][1] && length(s.recv(2048)))
			n++;
	}

	printf('%d\n', n);
}
