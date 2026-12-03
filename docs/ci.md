# CI and releases

| Workflow | Trigger | Runs on | What it does |
| --- | --- | --- | --- |
| `ci.yml` | PR, push to `main` | `ubuntu-24.04` | PR title check, lint, typecheck, Vitest, build, **UI budget < 450 KB gzipped**, Playwright on the mock backend, router plugin unit tests on a cached host ucode build, `.apk` build with the OpenWrt 25.12 SDK (cached), `PKGARCH:=all` check, **package budget < 1 MB (the `.apk` file)**, release pipeline smoke test (throwaway key); job `integration`: QEMU integration (OpenWrt x86/64 with KVM) on the built `.apk` (artifact `apk`) |
| `release.yml` | push of a `v*` tag; manual (dry run) | `ubuntu-24.04` | on a tag: same build and budgets as CI, signed `.apk`, `SHA256SUMS`, installed sizes in the notes, signed apk index to `gh-pages/feed`. See [Releases](#releases) |
| `pages.yml` | push to `main`; manual | `ubuntu-24.04`, **public repository only** (`github.event.repository.private == false`) | landing page at `/`, demo UI at `/demo/` on `gh-pages` (keeps `/feed`); CI assembles and checks the same site on every PR without deploying ([demo/README.md](../demo/README.md)) |
| `codeql.yml` | PR, `main`, weekly | `ubuntu-24.04` | JavaScript/TypeScript and Actions code scanning |
| Dependabot | weekly | GitHub | npm (`ui/`) and GitHub Actions updates |

Jobs whose inputs do not exist yet (no `ui/package.json`, no integration suite) skip with a notice, so the skeleton is green from the first commit.

## Fork safety

- Triggers are `pull_request` and `push` only, never `pull_request_target`.
- Every job runs on GitHub-hosted runners: there is no maintainer machine for fork code to reach.
- Fork PRs run the same jobs as our own, only after a maintainer approves the run (repository setting: require approval for all outside collaborators). `pull_request` runs from forks get no secrets; no CI job uses one.

## Secrets

| Secret | Used by |
| --- | --- |
| `APK_SIGNING_KEY` | `release.yml`: signs `.apk` files and the feed index (ECDSA P-256 private key, PEM). Never committed. See [Signing key](#signing-key). |

## While the repository is private

`pages.yml`, the feed publishing step of `release.yml` and `codeql.yml` skip themselves (`!github.event.repository.private`), and branch protection is not available on the free plan. Make the repository public to turn them on; no workflow change is needed.

## Runners

All jobs run on GitHub-hosted runners, free for public repositories. The OpenWrt SDK only runs on x86_64, so the `apk` job builds there and uploads the package as the artifact `apk` (3-day retention). The `integration` job boots the OpenWrt **x86/64** image with KVM on `ubuntu-24.04` (`ORBO_VM_ARCH=x86_64`). GitHub's arm64 runners have no `/dev/kvm`, and emulating `armsr/armv8` there took about 28 minutes. Orbo is `PKGARCH:=all` (ucode, shell and static files), so the same `.apk` is tested; `armsr/armv8` stays the default for local runs, and maintainers on Apple Silicon run it under QEMU with HVF (see `docs/testing.md`). The job's *KVM* step says whether KVM is available; without it QEMU falls back to TCG emulation.

Host packages (Ubuntu names) are listed in `scripts/runner-prereqs.sh`; `install sdk` and `install qemu` apt-get whatever the runner image lacks (hosted runners have passwordless sudo):

- SDK build: `build-essential gawk gettext file libncurses-dev perl python3 git rsync unzip zstd wget curl patch bzip2 diffutils`
- QEMU suite: `qemu-system-arm e2fsprogs openssh-client openssl python3 curl`

The SDK (`.cache/sdk`, about 400 MB compressed, no feeds) and the image (`.cache/images`) are kept with `actions/cache`. Building `orbo` takes about 20 s once the SDK is cached.

## Artifacts

`apk` (the built package, read by `integration`) and `integration-logs` are kept 3 days; the Playwright report is uploaded on failure only. The logs and report uploads are best-effort (`continue-on-error`).

## Releases

Releases are cut by hand from a tag. No workflow opens pull requests, so the repository setting *Allow GitHub Actions to create and approve pull requests* stays off.

### Cutting a release

1. Pick the version from the Conventional Commits since the last tag (`git log $(git describe --tags --abbrev=0 --match 'v[0-9]*')..origin/main --oneline`): `feat!`/`BREAKING CHANGE` bumps the major (the minor while in `0.x`), `feat` the minor, anything else the patch.
2. On a fresh branch from an up-to-date `main`:

   ```sh
   git fetch origin
   git switch -c chore/release-X.Y.Z origin/main
   scripts/release-prepare.sh X.Y.Z
   ```

   The script sets `PKG_VERSION:=X.Y.Z` (and `PKG_RELEASE:=1`) in `package/orbo/Makefile` (the single source of the version: the UI build reads it too, so the login screen and Settings › About show it; `ORBO_VERSION=…` overrides it), prepends a `## X.Y.Z (date)` section to `CHANGELOG.md` built from the commit subjects since the previous `v*` tag (groups *Features*, *Fixes*, *Other*; PR numbers become links; `chore(release)` commits are skipped) and commits `chore(release): X.Y.Z`. It refuses to run on `main`, with uncommitted changes, or when the tag or the changelog section already exists. It creates no tag and pushes nothing. Edit `CHANGELOG.md` by hand if needed (amend the commit).

   Then regenerate the README screenshots from the demo build and commit them on the same branch ([screenshots.md](screenshots.md)):

   ```sh
   (cd ui && npm ci && npm run screenshots)
   git add docs/assets/screenshots && git commit -m "docs: screenshots for X.Y.Z"
   ```
3. Push the branch and open the PR titled `chore(release): X.Y.Z`; merge it once CI is green.
4. Tag the merge commit and push the tag:

   ```sh
   git fetch origin
   git tag -a vX.Y.Z -m vX.Y.Z <merge-commit-sha>
   git push origin vX.Y.Z
   ```

5. The tag starts `release.yml`, in one job on `ubuntu-24.04`:
   1. It fails before building anything if the tag is not `v` + `PKG_VERSION` from the Makefile, if `CHANGELOG.md` has no section for that version, or if `APK_SIGNING_KEY` is not set.
   2. It builds the `.apk` exactly like CI (`scripts/build-apk.sh`, UI and package budgets with `scripts/check-size.sh`), signs it (`scripts/sign-apk.sh`), builds and checks the feed (`scripts/build-feed.sh`, `scripts/check-feed.sh`) and writes the installed size, checksums and key fingerprint (`scripts/release-notes.sh`).
   3. It creates the GitHub Release `vX.Y.Z` (marked latest) whose notes are the `CHANGELOG.md` section (`scripts/changelog-section.sh`) followed by that assets section, with `orbo-X.Y.Z-r1.apk` and `SHA256SUMS` attached.
   4. If the repository is public, it publishes the feed to `feed/` on the `gh-pages` branch (`scripts/publish-pages.sh --feed`), leaving the landing page and `/demo/` alone (and `pages.yml` leaves `feed/` alone). While the repository is private this step is skipped with a notice.

Re-running the workflow on the same tag (Actions > the failed run > Re-run) is safe: if the release exists, its assets are replaced (`--clobber`) and its notes rewritten. A wrong tag that has not produced a release can be deleted (`git push origin :refs/tags/vX.Y.Z`) and pushed again.

Everything runs in one job; nothing goes through Actions artifacts.

**No unsigned release, ever.** Without `APK_SIGNING_KEY` the tag build fails at its first check, before building, and creates no release. Add the secret (see [Signing key](#signing-key)) and re-run the failed workflow. `scripts/signing-key.sh` also refuses a key that is not an ECDSA P-256 PEM private key or that does not match the committed `keys/orbo.pem`.

### Dry run

Actions > Release > Run workflow (or `gh workflow run release.yml --ref <branch>`) builds, checks both budgets, signs and builds the feed when `APK_SIGNING_KEY` is set (unsigned otherwise), and writes the release notes section to the job summary. It never creates a release or touches `gh-pages`. Use it after adding the secret to check the key before pushing a release tag.

CI also runs the release scripts on every PR (step *Release pipeline smoke test* of the `apk` job) with a throwaway key generated in the job: sign, index, fetch through `packages.adb` with a fresh aarch64 apk root that trusts only that key, and check that the same root without the key refuses the index.

### One-time setup (maintainer)

#### Signing key

OpenWrt 25.12's `apk` (apk-tools v3) verifies repository indexes with the public keys in `/etc/apk/keys/*.pem`. OpenWrt signs with ECDSA P-256 keys generated by `openssl ecparam -name prime256v1` (`package/Makefile` in openwrt.git), and Orbo uses the same kind. On a trusted machine, outside the repository:

```sh
# private key: never commit it, keep a copy in your password manager
openssl ecparam -name prime256v1 -genkey -noout -out orbo-private.pem
# public key, committed as keys/orbo.pem
openssl ec -in orbo-private.pem -pubout -out orbo.pem
# fingerprint printed in every release and in feed/orbo.pem.sha256
openssl pkey -pubin -in orbo.pem -outform DER | sha256sum

gh secret set APK_SIGNING_KEY --repo homelabki/Orbo < orbo-private.pem
```

Then commit the public key as `keys/orbo.pem` (`.gitignore` ignores every other `*.pem`) in a PR. From then on the release fails if the secret and `keys/orbo.pem` do not match. Until `keys/orbo.pem` exists, releases still sign but print a warning.

Rotating the key: generate a new pair, update the secret and `keys/orbo.pem` in the same PR, and announce it in the release notes: routers that trust only the old key refuse the new index until the new `orbo.pem` is installed.

### Feed layout

`https://homelabki.github.io/Orbo/feed/` (gh-pages branch, `feed/`), built by `scripts/build-feed.sh`:

| File | What |
| --- | --- |
| `packages.adb` | apk v3 index, signed with `APK_SIGNING_KEY` (`apk mkndx --sign-key`) |
| `orbo-X.Y.Z-r1.apk` | the package of the latest release, signed (`PKGARCH:=all`, so one feed serves every target) |
| `orbo.pem` | public key to install as `/etc/apk/keys/orbo.pem` |
| `orbo.pem.sha256` | SHA-256 of the DER public key |

The `orbo` package installs `keys/orbo.pem` as `/etc/apk/keys/orbo.pem` and `router/apk/orbo.list` (this feed's `packages.adb` URL) as `/etc/apk/repositories.d/orbo.list`, both conffiles (#225): a router that installed Orbo from a copied `.apk` gets its updates from this feed. Rotating the key therefore also needs a release that ships the new `keys/orbo.pem`, signed with the old key, before the feed switches to the new one. OpenWrt 25.12 lists repositories as the URL of their `packages.adb` (see `/etc/apk/repositories.d/distfeeds.list`) and fetches packages next to it as `<name>-<version>.apk`. Only the latest release is in the feed; older `.apk` files stay attached to their GitHub Releases. User instructions: [install.md](install.md).
