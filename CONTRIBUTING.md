# Contributing to Orbo

Thanks for helping. Orbo is a static web UI for OpenWrt plus a few rpcd ucode plugins, packaged as an `.apk`.

## Ground rules

- **English** in code, docs, issues and commits. UI strings live in `ui/src/i18n/en.json` (and its translations, such as `fr.json`); never hard-code text in components.
- **Never lock anyone out.** Every change that affects networking goes through the safe-apply engine (stage, apply with rollback, health check, confirm).
- **Never touch LuCI.** Do not modify its uhttpd instance, files or ACLs.
- **No telemetry, no CDN, no web fonts.** Every asset ships in the package and the browser only talks to the router. The router contacts other hosts only for features the user starts or turns on (the list is at the end of the [README](README.md)); a new one is documented in [docs/api.md](docs/api.md) like the [captive portal check](docs/api.md#captive-portal-sign-in-185), the [speed test](docs/api.md#orbospeedtest-speed-test-61) and the [public address](docs/api.md#orbopubip-public-address-of-each-uplink-426).
- **Stay small.** CI fails if the UI exceeds 600 KB gzipped or the `orbo` package exceeds 1 MB. Keep growth in check ([docs/performance.md](docs/performance.md)).
- **One package.** Features are dependencies of `orbo` or optional features it installs on demand (e.g. the mesh Wi-Fi package). The only extra packages are `orbo-tailscale` and `orbo-ttyd` ([docs/ci.md](docs/ci.md#orbo-tailscale)).

## Workflow

1. Pick an issue (look for `good first issue` and `help wanted`) and say you are working on it.
2. Branch from `main`: `feat/<issue>-<slug>`, `fix/<issue>-<slug>` or `chore/<issue>-<slug>`.
3. Keep the PR small: one issue per PR, `Closes #N` in the description.
4. Use [Conventional Commits](https://www.conventionalcommits.org/) for commit messages and PR titles: `feat(ui): add port panel`, `fix(router): keep rollback timer on reload`. Scopes: `ui`, `router`, `packaging`, `ci`, `demo`, `docs`, `design`, and `release` for release commits only (`chore(release): X.Y.Z`, see [docs/ci.md](docs/ci.md#releases)).
5. Match the validated design (see [docs/design.md](docs/design.md)) on desktop and at 360 px.
6. Add tests: Vitest for logic, component tests for key flows, Playwright for user flows against the mock backend.

## Local development

```sh
cd ui
npm ci
npm run dev:demo     # UI against the mock backend (password: demo)
npm run dev          # UI against a real router: ORBO_ROUTER=http://192.168.1.1:8888 npm run dev
```

Before pushing, run what CI runs:

```sh
cd ui
npm run lint && npm run typecheck && npx vitest --run
npm run build && npm run build:demo && ../scripts/check-size.sh ui dist 600
npm run e2e          # Playwright on the demo build, includes the axe accessibility checks
cd .. && router/tests/unit/run.sh /path/to/ucode   # router logic on a host ucode (scripts/ucode-host.sh builds one)
```

Router-side work (ucode plugins, ACLs, uci-defaults) is also tested in an OpenWrt 25.12 image under QEMU: see [docs/testing.md](docs/testing.md).

## Where things go

- **A screen**: `ui/src/routes/<id>/Page.svelte`, listed in `ui/src/routes/nav.ts`, with search entries in `ui/src/routes/<id>/search.ts`. Build it from `ui/src/lib/components/` (gallery at `?gallery` in the demo) and the states in `ui/src/lib/states/` (loading, error, missing package).
- **A router call**: the plugin in `router/ucode/orbo-<name>.uc` with its pure logic in `router/lib/orbo/<name>.uc` and a unit test in `router/tests/`; the method in `ui/src/api/contract.ts`, both backends (`ui/src/api/backend.ts` for the router, `ui/src/mock/backend.ts` for the demo), `docs/api.md` and `router/acl/orbo.json` (`acl.test.ts` checks they agree). ucode 25.12: no `export function`, one `export { … };` at the end.
- **A network change** goes through safe apply (`orbo.apply` stage → apply), never `uci commit`.
- **Text**: `ui/src/i18n/en.json` (flat keys, `t('key', { param })`). Add the French string to `fr.json` too; `i18n.test.ts` checks that both have the same keys and placeholders. If you do not speak French, copy the English text and say so in the PR.

See [docs/architecture.md](docs/architecture.md) for how the pieces fit, [docs/accessibility.md](docs/accessibility.md) and [docs/performance.md](docs/performance.md) for the rules and budgets.

## Definition of done

An issue is done when it matches the design (desktop and mobile), has tests, passes CI including the size budget, works on the mock backend and in the QEMU OpenWrt 25.12 image, and has been reviewed.

## Pull requests from forks

Fork PRs run the full CI (lint, tests, size budgets, package build and the QEMU suite) on GitHub-hosted runners, after a maintainer approves the workflow run. No CI job uses a secret.

## Licensing

By contributing you agree that your contribution is licensed under Apache-2.0.
