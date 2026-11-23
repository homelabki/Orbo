// Fake 'uci' module for unit tests: reads global.FAKE.uciconf ({ config: { section: { '.type', options } } }).
'use strict';

function cursor() {
	const conf = () => global.FAKE.uciconf;

	return {
		get: (config, section, option) => {
			const s = conf()[config]?.[section];

			if (!s)
				return null;

			return option == null ? s['.type'] : s[option];
		},

		// wizard (#35): reads and direct writes (`finish`), committed on set; `commit` is logged.
		get_all: (config, section) => {
			const c = conf()[config];

			if (c == null)
				return null;

			return json(sprintf('%J', section == null ? c : c[section]));
		},

		foreach: (config, type_, fn) => {
			for (let name, s in conf()[config] ?? {})
				if (type_ == null || s['.type'] == type_)
					fn(json(sprintf('%J', s)));

			return true;
		},

		set: (config, section, option, value) => {
			const c = conf()[config] ??= {};

			if (value == null)
				c[section] = { '.type': option, '.name': section, '.index': length(c) };
			else if (c[section])
				c[section][option] = value;
			else
				return false;

			return true;
		},

		commit: (config) => {
			push(global.FAKE.commits ??= [], config);
			return true;
		},
	};
}

export { cursor };
