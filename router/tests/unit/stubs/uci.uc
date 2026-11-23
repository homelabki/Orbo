// Fake 'uci' module for unit tests: reads global.FAKE.uciconf ({ config: { section: { '.type', options } } }).
'use strict';

function cursor() {
	return {
		get: (config, section, option) => {
			const s = global.FAKE.uciconf[config]?.[section];

			if (!s)
				return null;

			return option == null ? s['.type'] : s[option];
		},
		foreach: (config, t, cb) => {
			for (let name, s in global.FAKE.uciconf[config] ?? {})
				if (t == null || s['.type'] == t)
					cb({ ...s, '.name': name });
		},
		// traffic (#41)
		get_all: (config, section) => global.FAKE.uciconf[config]?.[section],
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
