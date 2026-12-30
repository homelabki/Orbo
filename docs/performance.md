# Performance and size

Measured on 2026-11-26 (v1.0 audit, #72); sizes updated on 2026-11-27 (#175). CI prints the exact .apk and installed sizes in the
`apk` job (`check-size.sh apk`); update the table from the PR that changes them a lot. Re-run the commands below after a large change.

## Budgets

| What | Budget | Measured | How |
| --- | --- | --- | --- |
| UI bundle, gzipped (all chunks) | 600 KB | about 448 KB at 1.4.1; 419 KB after #274 (one chunk per sidebar group, English packed, call sites by index; 449 KB before it); 410 KB after #238 (fewer chunks, short CSS scope names; 450 KB before it, after #235); 416 KB after #177 (multi-router view removed); 431 KB after #175 (French complete, SMB users, DLNA folders). It was 440 KB on CI after #168 and 464 KB after #169, over the budget, before the two savings below | `scripts/check-size.sh ui ui/dist 600` (CI) |
| `orbo` .apk file | 1024 KB | 552 KB on CI after #168 (UI 440 KB) | `scripts/check-size.sh apk build/apk 1024` (CI, after the SDK build) |
| `orbo` installed size | reported | 1847 KB on CI after #168 | printed by the same check (apk metadata) |

The UI budget started at 300 KB and was raised to 450 KB by the maintainer once v0.3 to v0.5
landed (every screen of the v1 scope, 18 screens and the 8-step wizard), then to 600 KB on 2026-12-07 (#347) when 1.4.1 left under 2 KB of room for access point mode (#345, #346). The installed size is mostly
the uncompressed UI; on the router's overlay (UBIFS or JFFS2, both compressed) it takes roughly the
.apk size of flash.

## What the UI is made of

`npm run build` (router target, 2026-11-27) gives 94 files, 1.47 MB raw, 431 KB gzipped (js 398 KB,
css 32 KB):

- **First load** (sign-in screen): `index.html`, the entry chunk, `lib` (325 KB raw, 100 KB gzipped
  since #238: the Svelte runtime, the API client, the icons, the shell, the sign-in screen and the
  English dictionary) and the one stylesheet (228 KB raw, 33 KB gzipped). uhttpd serves files uncompressed, so the raw size is what
  crosses the LAN.
- **One stylesheet** (`build.cssCodeSplit: false`, #175): every screen's scoped CSS repeats the same
  small rules (`.muted`, `.small`, tables, chips), and gzip only shares them within one file. As one
  file the CSS is 33 KB gzipped instead of 58 KB in 57 files (−25 KB); the cost is that the first load
  fetches all of it (228 KB raw) instead of about 27 KB, a few tens of milliseconds on a LAN.
- **The English dictionary** (`ui/src/i18n/en.json`, 188 KB raw, 47 KB gzipped) is the largest single
  piece. Every key is used (an unused-key scan found only keys built at run time).
- **Other languages ship without their keys** (`i18nValues` in `ui/vite.config.ts`, #175): the build
  turns `fr.json` into an array of its strings in `en.json`'s key order (the keys are already in the
  bundle with English), read back by `fromValues()` in `ui/src/i18n/index.ts`. French is 35 KB gzipped
  instead of about 51 KB. It is a separate chunk fetched only when French is chosen, so it costs
  nothing on first load but counts in the budget. A further language (about 35 KB) would not fit the
  600 KB budget with much room to spare: count non-default dictionaries separately then.
- **Chunks by who loads them** (`chunkName()` in `ui/vite.config.ts`, #238): the budget gzips every
  file on its own, so 94 small chunks cost more than a few big ones (each repeats its imports and gzip
  shares nothing across files). The build now makes 37 files: `lib` (everything the shell and the
  sign-in screen load: Svelte, `$lib`, `$api`, English; 325 KB raw, 100 KB gzipped), `setup` (modules
  only the wizard uses, its steps load together; 40 KB gzipped), `shared` (lazy modules two screens or
  more use; 32 KB gzipped, fetched with the first screen) and one lazy chunk per screen (3 to 15 KB
  gzipped), plus the search palette and French (about −37 KB gzipped).
- **One chunk per sidebar group** (#274): the screens of a group in `src/routes/nav.ts` (overview,
  clients, network, security, insights, system) and what only they use share one lazy chunk (15 to
  48 KB gzipped). Screens of a group share most of their code and words, so this is about −19 KB
  gzipped against one chunk per screen; opening a screen fetches its whole group (at most about 160 KB
  raw on a LAN), and the other screens of the group then open without a fetch.
- **English packed, keys by index** (`i18nValues` and `i18nIds` in `ui/vite.config.ts`,
  `ui/src/i18n/pack.ts`, #274): English ships as an array of its strings plus its keys front-coded in
  one string (each key gives only the segments that differ from the previous one), and a literal key
  read by `t()` (`t('a.b')`, both sides of `t(on ? 'a.on' : 'a.off')`, the search palette's
  `keywords()`/`setting()`) becomes its index (`t(42)`). Keys built at run time or held in data stay
  strings, looked up by name. French strings identical to English ship as null (English is used).
  About −6 KB gzipped.
- **Short scoped CSS names** (`cssHash` in `ui/svelte.config.js`, #238): `s` + 4 characters from the
  component's path instead of `svelte-` + a random hash, repeated about 2,900 times in the CSS and the
  markup (−3 KB gzipped).
- **Not shipped to the router**: the mock backend and the demo data (`$backend` resolves to
  `src/api/backend.ts`), the component gallery (`?gallery`, demo and dev only), source maps, axe and
  the other dev dependencies.

No obvious waste was found: no duplicated library, no unused dictionary keys, no large inlined
assets (`assetsInlineLimit: 0`), no polyfills (`es2022`, no module-preload polyfill).

## First load

`ui/scripts/measure-load.mjs` times the demo build in Chromium with an empty cache, a 20 Mbit/s,
20 ms link and a throttled CPU (median of the runs):

| CPU | Sign-in screen ready | Sign-in → dashboard with live data | Transferred |
| --- | --- | --- | --- |
| 1x (laptop) | 261 ms | 822 ms | 180 KB |
| 4x slower | 324 ms | 826 ms | 183 KB |
| 6x slower (low-end phone) | 383 ms | 851 ms | 180 KB |
| 4x slower, 2026-11-27 (one stylesheet, #175) | 362 ms | 833 ms | 209 KB |
| 4x slower, 2026-12-03, before #238 (94 files) | 367 ms | 820 ms | 218 KB |
| 4x slower, 2026-12-03, after #238 (37 files) | 287 ms | 819 ms | 231 KB |

The demo answers from an in-browser mock, so these numbers are the UI's own cost (download, parse,
render). On a router, add the ubus calls of the dashboard (a handful of `orbo.*` and `network`
calls run in parallel); the rpcd ucode plugins answer in a few milliseconds each on an arm64
router. The dashboard goal is under 2 s on a 512 MB arm64 router (RBS350); confirm it with the
real-hardware pass (#69).

```sh
cd ui && npm run build:demo
npx vite preview --mode demo --outDir dist-demo --port 4399 --strictPort &
npm run perf -- http://localhost:4399/demo/ 4 5
```

## Router cost

- **No daemon.** The plugins are rpcd ucode plugins: they run inside rpcd only while answering a
  call, so idle memory is rpcd's own plus the loaded scripts (about 500 KB of ucode source, comments
  stripped at install). uhttpd's `orbo` instance is a second uhttpd process (a few hundred KB of RSS).
- **Periodic work** is busybox cron calling a ucode script: traffic counters every minute
  (`orbo-traffic`) and the parental schedule (`orbo-parental`). Each run is a short ucode process.
- **Polling**: screens refresh their live values (the dashboard every 2 to 30 s). Since this audit,
  polling pauses while the browser tab is hidden and catches up when it is shown again
  (`ui/src/lib/states/resource.svelte.ts`), so a forgotten tab no longer keeps rpcd busy.

## Router memory and CPU

Measured on OpenWrt 25.12.6, malta/be (32-bit MIPS, emulated) with 128 MB of RAM (#403):

- **rpcd** grows from 1.7 MB to 14 MB with Orbo's plugins (peak 15.5 MB). It was 17 MB with a peak of 32 MB
  before long regex bounds were removed: musl copies a pattern once per repetition, so `{1,253}` alone takes
  2.5 MB. `router/tests/unit/run.sh` refuses bounds over 64; use `length()` (`labels_fit` in `orbo.uciops`).
- **Cron jobs** take 2 to 3 MB each while they run (some took 17 MB for the same reason).
- **Whole system**: 71 MB available before Orbo, 45 MB after installing it and reading every screen, of which
  about 11 MB are apk's package lists in RAM.
- **Slow calls**: `orbo.packages features` asks apk twice for all features (2.2 s) instead of simulating one
  install per feature (55 s, over rpcd's 30 s limit); a password hash takes 0.06 s with `ucode-mod-digest`
  instead of 39 s in ucode. The package pages take 2 to 3 s; everything else is under 2 s.
