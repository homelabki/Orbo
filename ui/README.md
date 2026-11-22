# ui

The Orbo web app: Svelte 5 (runes), TypeScript, Vite and Tailwind CSS v4. No other runtime framework, no web fonts, no external requests.

```
ui/
  src/api/        typed client for every ubus call and ucode plugin method (#6)
  src/mock/       mock backend + fixtures, powers the demo build and e2e (#7)
  src/i18n/       en.json (v1), fr.json (v2); t('key', { param })
  src/lib/        design tokens, components, search index
  src/routes/     screens
  e2e/            Playwright tests (desktop + mobile), run against the demo build
```

## Commands

| Command                   | What it does                                                                                                    |
| ------------------------- | --------------------------------------------------------------------------------------------------------------- |
| `npm run dev`             | Dev server with the real client. `ORBO_ROUTER=http://192.168.1.1:8888 npm run dev` proxies `/ubus` to a router. |
| `npm run dev:demo`        | Dev server with the mock backend.                                                                               |
| `npm run build`           | Router build into `dist/` (installed to `/www/orbo`).                                                           |
| `npm run build:demo`      | Demo build into `dist-demo/`, base `/demo/`.                                                                    |
| `npm run lint` / `format` | ESLint and Prettier.                                                                                            |
| `npm run typecheck`       | `svelte-check`, warnings fail.                                                                                  |
| `npm run test`            | Vitest (unit and component).                                                                                    |
| `npm run e2e`             | Playwright against the demo build.                                                                              |
| `npm run tokens`          | Regenerates `src/lib/tokens/tokens.css` from the design system's `tokens.json`.                                 |

`$backend` is a build-time alias: the router build bundles only `src/api/backend.ts`, the demo and test builds only `src/mock/backend.ts`.

## Design system

Tokens live in `src/lib/tokens/` (`tokens.json` is the design system export; `tokens.css` is generated, light + dark, mapped to Tailwind utilities such as `bg-surface text-ink rounded-lg shadow-1`). Components are in `src/lib/components/`; import them by path (no barrel, so unused component CSS never ships). The component gallery runs at `?gallery` in `npm run dev` and the demo build; the router build drops it.

## Budgets and rules

- Whole UI under 300 KB gzipped (CI: `scripts/check-size.sh ui`). The empty app is about 16 KB.
- Assets are content-hashed. uhttpd cannot serve precompressed files, so files ship uncompressed and the size is measured gzipped; the `.apk` itself is compressed.
- CSP `default-src 'self'` in `index.html`; ESLint rejects `fetch()` to absolute URLs.
