# ui

The Orbo web app: Svelte 5 (runes), TypeScript, Vite and Tailwind CSS v4. No other runtime framework, no web fonts, no external requests.

```
ui/
  src/api/        typed client for every ubus call and ucode plugin method (#6)
  src/mock/       mock backend + fixtures, powers the demo build and e2e (#7)
  src/i18n/       en.json (default, bundled), fr.json (lazy chunk); t('key', { param }); language per browser (orbo.lang)
  src/lib/        design tokens, components, search index
  src/routes/     screens
  e2e/            Playwright tests (desktop + mobile), run against the demo build
```

## Commands

| Command                   | What it does                                                                                                                               |
| ------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------ |
| `npm run dev`             | Dev server with the real client. `ORBO_ROUTER=http://192.168.1.1:8888 npm run dev` proxies `/ubus` to a router.                            |
| `npm run dev:demo`        | Dev server with the mock backend.                                                                                                          |
| `npm run build`           | Router build into `dist/` (installed to `/www/orbo`).                                                                                      |
| `npm run build:demo`      | Demo build into `dist-demo/`, base `/demo/`.                                                                                               |
| `npm run lint` / `format` | ESLint and Prettier.                                                                                                                       |
| `npm run typecheck`       | `svelte-check`, warnings fail.                                                                                                             |
| `npm run test`            | Vitest (unit and component).                                                                                                               |
| `npm run e2e`             | Playwright against the demo build. `ORBO_E2E_PORT=4301` picks the preview port (default 4173); `ORBO_E2E_REUSE=1` reuses a running server. |
| `npm run tokens`          | Regenerates `src/lib/tokens/tokens.css` from the design system's `tokens.json`.                                                            |

`$backend` is a build-time alias: the router build bundles only `src/api/backend.ts`, the demo and test builds only `src/mock/backend.ts`.

## Design system

Tokens live in `src/lib/tokens/` (`tokens.json` is the design system export; `tokens.css` is generated, light + dark, mapped to Tailwind utilities such as `bg-surface text-ink rounded-lg shadow-1`). Components are in `src/lib/components/`; import them by path (no barrel, so unused component CSS never ships). The component gallery runs at `?gallery` in `npm run dev` and the demo build; the router build drops it.

## Screens and routes

Orbo uses hash routing (`#/clients`, `#/clients/aa:bb:cc:dd:ee:ff?tab=usage`): Orbo's uhttpd instance serves `index.html` only at `/` and GitHub Pages has no SPA fallback, so path URLs would 404 on reload. The router is `src/lib/router.svelte.ts` (no library): read `route`, link with `href('/wifi')`, move with `navigate('/wifi')`.

To add a screen, add one file; nothing else needs registering:

| File                            | Becomes                                                                              |
| ------------------------------- | ------------------------------------------------------------------------------------ |
| `src/routes/<id>/Page.svelte`   | A screen inside the app shell at `#/<id>`; `#/<id>/a/b` passes `params: ['a', 'b']`. |
| `src/routes/<id>/Screen.svelte` | A full-screen view without the shell (setup wizard) at `#/<id>`.                     |

Both are lazy-loaded (one chunk per sidebar group, see docs/performance.md) and receive `{ params: string[]; query: URLSearchParams }` (`PageProps` from `src/routes`). Other components in the folder are private to that screen.

- **Setup wizard:** `#/setup` (`src/routes/setup/`). Step registry, step API, first-access redirect and "Re-run setup" (`rerunSetup()` from `src/routes/setup/status.ts`): `src/routes/setup/README.md`.
- **Navigation:** the sidebar is `src/routes/nav.ts`, the six design-system groups in a fixed order (Overview, Clients, Network, Security, Insights, System; never a seventh). Every nav item already exists: its `id` is its route and its folder. Until `src/routes/<id>/Page.svelte` exists, it shows a "coming soon" placeholder with a link to LuCI. A route that is neither a page nor a nav item is a 404.
- **Title:** nav items use their label as the top-bar and document title. A screen that is not in the nav (or wants a more specific title) sets `shell.title` from `$lib/shell/state.svelte`; it resets on every navigation.
- **Shell slots:** `AppShell` (`src/lib/shell/`) takes a `banner` snippet (under the top bar: pending changes, lost connection) and a `status` snippet (top bar: apply status). The top-bar search field and the phone search button call `openSearch()`, which sets `search.open` for the search palette.
- **Safe apply:** screens never apply anything themselves. They stage a labelled change set with `apply.stage(ops, label)` from `src/lib/apply/apply.svelte` (show `fields` errors from its result); the shell then shows the pending banner, the review dialog, the countdown with Keep / Revert and the outcome, and the top-bar pill. The store reads `orbo.apply status` at boot, after each login and after every action, and polls every second only while applying, confirming or rolling back. In the demo build, "Try safe apply" in the demo strip stages a harmless Wi-Fi change.
- **Search:** the palette (`src/lib/search/`, lazy-loaded on first open) opens with Ctrl K / ⌘K, `/` (when not typing), the top-bar field and the phone search button. A screen makes itself findable with `src/routes/<id>/search.ts`, which exports `entries` (a function returning `SearchEntry[]`, translated, no data loading) and/or `provider` (async, called each time the palette opens: clients, Wi-Fi networks, firewall rules). Other modules call `register({ entries, provider })` from `$lib/search/registry`. An entry has a `group` (actions, settings, clients, networks, rules), `title`, optional `subtitle`, `keywords` (synonyms, from `search.kw.*` in en.json) and either a `route` (+ `field`) or an `action`. Actions that change the router must set `action.confirm`: they open a confirm dialog and never run straight from the palette. Global synonyms are `search.synonyms` in en.json. Ranking: title prefix > word start > inside a word > fuzzy (title only); subtitle and keyword matches count half; synonyms a little less.
- **Jump to a setting:** `#/wifi?focus=wifi-password` (what a search entry with `field: 'wifi-password'` opens) scrolls to the element with `id="wifi-password"`, focuses it (or the first control inside) and highlights it for two seconds, then drops the parameter. Give the field's wrapper or control that id. A screen that must first open a tab can call `revealField(id)` from `$lib/search/focus` itself.
- **Home-screen app (#256):** `public/manifest.json` and `public/icons/` (made by `node scripts/gen-icons.mjs`; the PNGs are committed). The service worker `src/sw/worker.ts` is built to `/sw.js` (router build only; rules in `src/sw/cache.ts`) and registered by `src/lib/pwa.ts` on HTTPS only. It caches the hashed shell files in `orbo-shell-<version>`, always loads the page itself from the router, shows a "router unreachable" page when it does not answer, and never touches `/ubus`. User side: docs/user-guide.md › Orbo on your phone.
- **Session:** `src/lib/session.svelte.ts`. On boot `session.resume()` decides between the login screen and the app. When any call finds the session expired, the app shows the login screen with a message and leaves the URL alone, so the user comes back to the same screen. Session liveness is checked on navigation and when the tab becomes visible, never on a timer (every call refreshes rpcd's idle timeout).

## Budgets and rules

- Whole UI under 450 KB gzipped (CI: `scripts/check-size.sh ui`), French included. The budget is not raised: make room by trimming, and keep new exports out of the modules every screen loads (the `lib` chunk). What the bundle is made of: docs/performance.md.
- Assets are content-hashed. uhttpd cannot serve precompressed files, so files ship uncompressed and the size is measured gzipped; the `.apk` itself is compressed.
- CSP `default-src 'self'` in `index.html`; ESLint rejects `fetch()` to absolute URLs.
