# Performance and size

Measured on 2026-11-26 (v1.0 audit, #72). CI prints the exact .apk and installed sizes in the
`apk` job (`check-size.sh apk`); update the table from the PR that changes them a lot. Re-run the commands below after a large change.

## Budgets

| What | Budget | Measured | How |
| --- | --- | --- | --- |
| UI bundle, gzipped (all chunks) | 450 KB | 440 KB with French (380 KB before `fr.json`) | `scripts/check-size.sh ui ui/dist 450` (CI) |
| `orbo` .apk file | 1024 KB | about 460 KB (estimate; 317 KB on CI when the UI was 236 KB) | `scripts/check-size.sh apk build/apk 1024` (CI, after the SDK build) |
| `orbo` installed size | reported | about 1.7 MB (estimate; 1072 KB on CI at 236 KB of UI) | printed by the same check (apk metadata) |

The UI budget started at 300 KB and was raised to 450 KB by the maintainer once v0.3 to v0.5
landed (every screen of the v1 scope, 18 screens and the 8-step wizard). The installed size is mostly
the uncompressed UI; on the router's overlay (UBIFS or JFFS2, both compressed) it takes roughly the
.apk size of flash.

## What the UI is made of

`npm run build` (router target) gives 107 files, 1.25 MB raw, 380 KB gzipped (js 302 KB, css 32 KB):

- **First load** (sign-in screen): `index.html`, the entry chunk (62 KB raw), the shared chunk (237 KB
  raw: the Svelte runtime, the API client, the icons and the English dictionary) and the global CSS
  (34 KB): about 335 KB raw, 100 KB gzipped. uhttpd serves files uncompressed, so the raw size is
  what crosses the LAN.
- **The English dictionary** (`ui/src/i18n/en.json`, 172 KB raw, 44 KB gzipped) is the largest single
  piece. Every key is used (an unused-key scan found only keys built at run time). `fr.json` (48 KB gzipped) is a separate chunk fetched only when French is
  chosen, so it costs nothing on first load but counts in the budget. A further language would not
  fit the 450 KB budget as it stands: count non-default dictionaries separately then.
- **Every screen and wizard step** is its own lazy chunk (5 to 15 KB gzipped each), loaded on first
  visit. The search palette, the QR code and the charts are lazy too.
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
