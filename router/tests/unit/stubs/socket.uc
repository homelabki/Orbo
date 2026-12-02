// Fake 'socket' module for unit tests, loaded with require() like the plugin does: datagrams sent
// go to global.FAKE.sent. Connected sockets (portal, #185) are answered by
// global.FAKE.peer(address, port, data) → what recv() returns (null: no answer).
'use strict';

const AF_INET = 2, SOCK_DGRAM = 2, SOL_SOCKET = 1, SO_BROADCAST = 6;
const SOCK_STREAM = 1, SO_BINDTODEVICE = 25, SO_MARK = 36, SO_RCVTIMEO = 20, SO_SNDTIMEO = 21;

return {
	AF_INET, SOCK_DGRAM, SOL_SOCKET, SO_BROADCAST,
	SOCK_STREAM, SO_BINDTODEVICE, SO_MARK, SO_RCVTIMEO, SO_SNDTIMEO,

	create: (domain, type_) => {
		const opts = {};
		let to = null, answer = null;

		return {
			setopt: (level, opt, val) => { opts[`${level}.${opt}`] = val; return true; },
			connect: (address, port) => {
				to = [address, port];
				push(global.FAKE.connects ??= [], { address, port, device: opts[`${SOL_SOCKET}.${SO_BINDTODEVICE}`], mark: opts[`${SOL_SOCKET}.${SO_MARK}`] });
				return true;
			},
			recv: () => {
				const r = answer;

				answer = null;
				return r;
			},
			send: (data, flags, addr) => {
				if (to) {
					answer = global.FAKE.peer(to[0], to[1], data);
					return length(data);
				}

				push(global.FAKE.sent ??= [], { data, addr, broadcast: opts[`${SOL_SOCKET}.${SO_BROADCAST}`] });
				return length(data);
			},
			close: () => true,
		};
	},

	error: () => null,
};
