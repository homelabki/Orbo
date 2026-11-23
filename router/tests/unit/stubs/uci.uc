// Fake 'uci' module for unit tests: reads global.FAKE.uciconf ({ config: { section: { '.type', options } } }).
// get_all() returns the committed sections with '.name' added, like the real cursor.
'use strict';

function cursor() {
	return {
		get: (config, section, option) => {
			const s = global.FAKE.uciconf[config]?.[section];

			if (!s)
				return null;

			return option == null ? s['.type'] : s[option];
		},
		// traffic (#41)
		// clients (#40): without a section, the whole config with '.name' added, like the real cursor.
		get_all: (config, section) => {
			if (section != null)
				return global.FAKE.uciconf[config]?.[section];

			const c = global.FAKE.uciconf[config];

			if (!c)
				return null;

			const out = {};

			for (let name, s in c)
				out[name] = { ...s, '.name': name };

			return out;
		},
		set: (config, section, option, value) => {
			global.FAKE.uciconf[config] ??= {};

			if (value == null)
				global.FAKE.uciconf[config][section] ??= { '.type': option };
			else
				global.FAKE.uciconf[config][section][option] = value;

			return true;
		},
		commit: (config) => {
			global.FAKE.commits ??= [];
			push(global.FAKE.commits, config);
			return true;
		},
	};
}

export { cursor };
