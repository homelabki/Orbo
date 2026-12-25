// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Used by router/tests/approval.sh: a long download that never ends by itself. Reads 2 KB every 50 ms with a
// small receive buffer, so the file with the byte count stops growing as soon as packets stop.
//   ucode slowget.uc <http://ip:port/path> <count file>

'use strict';

import * as socket from 'socket';
import { writefile } from 'fs';

const m = match(ARGV[0], /^http:\/\/([0-9.]+):([0-9]+)(\/.*)$/);
const s = socket.create(socket.AF_INET, socket.SOCK_STREAM);
let n = 0;

s.setopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 8192);

if (!s.connect(m[1], int(m[2]))) {
	warn(`connect: ${socket.error()}\n`);
	exit(1);
}

s.send(`GET ${m[3]} HTTP/1.1\r\nHost: ${m[1]}\r\n\r\n`);

while (true) {
	const d = s.recv(2048);

	if (!length(d))
		break;

	n += length(d);
	writefile(ARGV[1], `${n}\n`);
	sleep(50);
}
