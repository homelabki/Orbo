# CI and releases

| Workflow | Trigger | Runs on | What it does |
| --- | --- | --- | --- |
| `ci.yml` | PR, push to `main` | self-hosted `[self-hosted, Linux, X64]`; forks: `ubuntu-24.04` | PR title check, lint, typecheck, Vitest, build, **UI budget < 300 KB gzipped**, Playwright on the mock backend, router plugin unit tests on a cached host ucode build, `.apk` build with the OpenWrt 25.12 SDK (cached), `PKGARCH:=all` check, **package budget < 1 MB**, QEMU arm64 integration |
| `release.yml` | push to `main` | self-hosted | release-please PR and tag; on release: signed `.apk` files, `SHA256SUMS`, installed sizes in the notes, signed apk index to `gh-pages/feed` |
| `pages.yml` | push to `main` | self-hosted | landing page at `/`, demo UI at `/demo/` |
| `codeql.yml` | PR, `main`, weekly | self-hosted | JavaScript/TypeScript and Actions code scanning |
| Dependabot | weekly | GitHub | npm (`ui/`) and GitHub Actions updates |

Jobs whose inputs do not exist yet (no `ui/package.json`, no integration suite) skip with a notice, so the skeleton is green from the first commit.

## Fork safety

- Triggers are `pull_request` and `push` only, never `pull_request_target`.
- Every self-hosted job has `if: github.event.pull_request.head.repo.full_name == github.repository` (or is not a PR), so fork code never runs on our machines.
- Fork PRs run one job, `fork-checks`, on GitHub-hosted runners, and only after a maintainer approves the run (repository setting: require approval for all outside collaborators).

## Secrets

| Secret | Used by |
| --- | --- |
| `APK_SIGNING_KEY` | `release.yml`: signs `.apk` files and the feed index (private key, PEM). Never committed. |

## While the repository is private

`pages.yml`, the `feed` job and `codeql.yml` skip themselves (`!github.event.repository.private`), and branch protection is not available on the free plan. Make the repository public to turn them on; no workflow change is needed.

## Runners

QEMU arm64 runs without KVM on the x86_64 runners, so the integration suite stays short (boot, install, a handful of flows). For fast local work, maintainers on Apple Silicon run the same image under QEMU with HVF (see `docs/testing.md`).

Host packages (Debian/Ubuntu names) are listed in `scripts/runner-prereqs.sh`. The `apk` job runs `scripts/runner-prereqs.sh install sdk` (and `qemu` for the integration suite), which installs whatever is missing when the runner user is root or has passwordless sudo, and otherwise fails with the `apt-get install` line to run once by hand:

- SDK build: `build-essential gawk gettext file libncurses-dev perl python3 git rsync unzip zstd wget curl patch bzip2 diffutils`
- QEMU suite: `qemu-system-arm e2fsprogs openssh-client openssl python3 curl`

The SDK (`.cache/sdk`, about 400 MB compressed, no feeds) and the image (`.cache/images`) are kept with `actions/cache`. Building `orbo` takes about 20 s once the SDK is cached.

## Artifacts

The account's Actions artifact storage is small while the repo is private, so no job depends on another job's artifact: the `apk` job builds the UI itself and runs the QEMU suite in the same job. Uploads (Playwright report on failure, built `.apk` and integration logs) are best-effort (`continue-on-error`) with 3-day retention.
