# Contributing to Orbo

Thanks for helping. Orbo is a static web UI for OpenWrt plus a few rpcd ucode plugins, packaged as an `.apk`.

## Ground rules

- **English only** in code, UI strings, docs, issues and commits. UI strings live in `ui/src/i18n/en.json`; never hard-code text in components.
- **Never lock anyone out.** Every change that affects networking goes through the safe-apply engine (stage, apply with rollback, health check, confirm).
- **Never touch LuCI.** Do not modify its uhttpd instance, files or ACLs.
- **No telemetry, no runtime network calls, no CDN.** Every asset ships in the package. The single exception is the speed test server, contacted only during a test the user started ([docs/api.md](docs/api.md#orbospeedtest-speed-test-61)).
- **Stay small.** CI fails if the UI exceeds 300 KB gzipped or the package exceeds 1 MB.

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
npm run dev          # UI against the mock backend
npm run test         # unit and component tests
npm run e2e          # Playwright against the mock backend
```

Router-side work (ucode plugins, ACLs, uci-defaults) is tested in an OpenWrt 25.12 arm64 image under QEMU: see [docs/testing.md](docs/testing.md).

## Definition of done

An issue is done when it matches the design (desktop and mobile), has tests, passes CI including the size budget, works on the mock backend and in the QEMU OpenWrt 25.12 arm64 image, and has been reviewed.

## Pull requests from forks

Fork PRs run lint, typecheck and unit tests on GitHub-hosted runners only, after a maintainer approves the workflow run. Build, size and integration jobs run on maintainer-owned self-hosted runners and never execute code from forks.

## Licensing

By contributing you agree that your contribution is licensed under Apache-2.0.
