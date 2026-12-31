// Fake 'nl80211' module (Wi-Fi passwords, #392): FAKE.wiphy { <index>: GET_WIPHY answer }.
'use strict';

return {
	const: { NL80211_CMD_GET_WIPHY: 1, NLM_F_DUMP: 768 },
	request: (cmd, flags, args) => global.FAKE.wiphy?.[`${args.wiphy}`],
};
