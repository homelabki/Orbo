// Fake 'socket' module for unit tests, loaded with require() like the plugin does: datagrams sent
// go to global.FAKE.sent.
'use strict';

const AF_INET = 2, SOCK_DGRAM = 2, SOL_SOCKET = 1, SO_BROADCAST = 6;

return {
	AF_INET, SOCK_DGRAM, SOL_SOCKET, SO_BROADCAST,

	create: (domain, type_) => {
		const opts = {};

		return {
			setopt: (level, opt, val) => { opts[`${level}.${opt}`] = val; return true; },
			send: (data, flags, addr) => {
				push(global.FAKE.sent ??= [], { data, addr, broadcast: opts[`${SOL_SOCKET}.${SO_BROADCAST}`] });
				return length(data);
			},
			close: () => true,
		};
	},

	error: () => null,
};
