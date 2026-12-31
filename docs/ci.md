# CI and releases

| Workflow | Trigger | Runs on | What it does |
| --- | --- | --- | --- |
| `ci.yml` | PR, push to `main` | `ubuntu-24.04` | PR title check, lint, typecheck, Vitest, build, **UI budget < 600 KB gzipped**, Playwright on the mock backend, router plugin unit tests on a cached host ucode build, `.apk` build with the OpenWrt 25.12 SDK (cached), `PKGARCH:=all` check, **package budget < 1 MB (the `.apk` file)**, release pipeline smoke test (throwaway key); job `tailscale`: [orbo-tailscale](#orbo-tailscale) build, host tests and signed feed check; job `ttyd`: [orbo-ttyd](#orbo-ttyd) static build, host tests under qemu-user and signed feed check; job `integration`: QEMU integration (OpenWrt x86/64 with KVM) on the built `.apk` (artifact `apk`); job `small-device`: the same `.apk` on a big-endian MIPS device with 128 MB of RAM (OpenWrt malta, emulated) |
| `release.yml` | push of a `v*` tag; manual (dry run) | `ubuntu-24.04` | on a tag: same build and budgets as CI, plus orbo-tailscale and orbo-ttyd, signed `.apk`, `SHA256SUMS`, installed sizes in the notes, signed apk index to `gh-pages/feed`. See [Releases](#releases) |
| `pages.yml` | push to `main`; manual | `ubuntu-24.04`, **public repository only** (`github.event.repository.private == false`) | landing page at `/`, demo UI at `/demo/` on `gh-pages` (keeps `/feed`); CI assembles and checks the same site on every PR without deploying ([demo/README.md](../demo/README.md)) |
| `tailscale-bump.yml` | daily; manual | `ubuntu-24.04` | opens a PR when Tailscale has a newer stable release than the one orbo-tailscale pins (CI starts when a maintainer closes and reopens it). See [orbo-tailscale](#orbo-tailscale) |
| `codeql.yml` | PR, `main`, weekly | `ubuntu-24.04` | JavaScript/TypeScript and Actions code scanning |
| Dependabot | weekly | GitHub | npm (`ui/`) and GitHub Actions updates |

A pull request that changes only `ui/`, `docs/` and top-level `*.md` files skips the `integration` and `small-device` jobs (the package is still built and size-checked); every push to `main` runs it.

## Fork safety

- Triggers are `pull_request` and `push` only, never `pull_request_target`.
- Every job runs on GitHub-hosted runners: there is no maintainer machine for fork code to reach.
- Fork PRs run the same jobs as our own, only after a maintainer approves the run (repository setting: require approval for all outside collaborators). `pull_request` runs from forks get no secrets; no CI job uses one.

## Secrets

| Secret | Used by |
| --- | --- |
| `APK_SIGNING_KEY` | `release.yml`: signs `.apk` files and the feed index (ECDSA P-256 private key, PEM). Never committed. See [Signing key](#signing-key). |

## Private forks

The repository is public. In a private fork, `pages.yml`, the feed publishing step of `release.yml` and `codeql.yml` skip themselves (`github.event.repository.private`): GitHub Pages and code scanning need a public repository on the free plan.

## Runners

All jobs run on GitHub-hosted runners, free for public repositories. The OpenWrt SDK only runs on x86_64, so the `apk` job builds there and uploads the package as the artifact `apk` (3-day retention). The `integration` job boots the OpenWrt **x86/64** image with KVM on `ubuntu-24.04` (`ORBO_VM_ARCH=x86_64`). GitHub's arm64 runners have no `/dev/kvm`, and emulating `armsr/armv8` there took about 28 minutes. Orbo is `PKGARCH:=all` (ucode, shell and static files), so the same `.apk` is tested; `armsr/armv8` stays the default for local runs, and maintainers on Apple Silicon run it under QEMU with HVF (see `docs/testing.md`). The job's *KVM* step says whether KVM is available; without it QEMU falls back to TCG emulation.

The `small-device` job (#403) boots OpenWrt **malta/be** (`ORBO_VM_ARCH=mips`): 32-bit big-endian MIPS, 128 MB of RAM and one LAN port, like a realtek switch. No runner has such a CPU, so it is always emulated and runs a short suite, `tests/integration/small-device.sh` (2.5 minutes on an Apple Silicon Mac).

Host packages (Ubuntu names) are listed in `scripts/runner-prereqs.sh`; `install <group>...` apt-gets whatever the runner image lacks (hosted runners have passwordless sudo):

- `sdk`, the SDK build: `build-essential gawk gettext file libncurses-dev perl python3 git rsync unzip zstd wget curl patch bzip2 diffutils fakeroot`
- `qemu`, the QEMU suite: `qemu-system-x86` (`qemu-system-mips` when `ORBO_VM_ARCH` is `mips`, `qemu-system-arm` when it is not set), `e2fsprogs openssh-client openssl python3 curl`
- `ttyd`: `cmake`; `qemu-user`: `qemu-user-static` (the `ttyd` job's host tests); `busybox`: BusyBox ash, the router's shell (the `tailscale` job's host tests)

The SDK (`.cache/sdk`, about 400 MB compressed, no feeds), the image (`.cache/images`), the host ucode (`.cache/ucode-host`) and the orbo-tailscale and orbo-ttyd builds are kept with `actions/cache`: every job restores (`actions/cache/restore`), and only pushes to `main` save (`actions/cache/save`), so a pull request can never write a cache that `main` or a release later restores (CodeQL `actions/cache-poisoning`). `release.yml` only restores. Building `orbo` takes about 20 s once the SDK is cached.

## Artifacts

`apk` (the built package, read by `integration` and `small-device`), `integration-logs` and `small-device-logs` are kept 3 days; the Playwright report is uploaded on failure only. The logs and report uploads are best-effort (`continue-on-error`).

## Releases

Releases are cut by hand from a tag.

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
   2. It builds the `.apk` exactly like CI (`scripts/build-apk.sh`, UI and package budgets with `scripts/check-size.sh`), builds [orbo-tailscale](#orbo-tailscale) and [orbo-ttyd](#orbo-ttyd), signs them (`scripts/sign-apk.sh`), builds and checks the feed (`scripts/build-feed.sh`, `scripts/check-feed.sh`) and writes the installed size, checksums and key fingerprint (`scripts/release-notes.sh`).
   3. It creates the GitHub Release `vX.Y.Z` (marked latest) whose notes are the `CHANGELOG.md` section (`scripts/changelog-section.sh`) followed by that assets section, with `orbo-X.Y.Z-r1.apk`, the orbo-tailscale and orbo-ttyd packages, `SHA256SUMS` and the source tarball `orbo-X.Y.Z.tar.xz` ([openwrt-packages.md](openwrt-packages.md)) attached.
   4. It publishes the feed to `feed/` on the `gh-pages` branch (`scripts/publish-pages.sh --feed`), leaving the landing page and `/demo/` alone (and `pages.yml` leaves `feed/` alone).

Re-running the workflow on the same tag (Actions > the failed run > Re-run) is safe: if the release exists, its assets are replaced (`--clobber`) and its notes rewritten. A wrong tag that has not produced a release can be deleted (`git push origin :refs/tags/vX.Y.Z`) and pushed again.

Everything runs in one job; nothing goes through Actions artifacts.

**No unsigned release, ever.** Without `APK_SIGNING_KEY` the tag build fails at its first check, before building, and creates no release. Add the secret (see [Signing key](#signing-key)) and re-run the failed workflow. `scripts/signing-key.sh` also refuses a key that is not an ECDSA P-256 PEM private key or that does not match the committed `keys/orbo.pem`.

### Dry run

Actions > Release > Run workflow (or `gh workflow run release.yml --ref <branch>`) builds, checks both budgets, signs and builds the feed when `APK_SIGNING_KEY` is set (unsigned otherwise), and writes the release notes section to the job summary. It never creates a release or touches `gh-pages`. Use it after adding the secret to check the key before pushing a release tag.

CI also runs the release scripts on every PR (step *Release pipeline smoke test* of the `apk` job, and the feed steps of the `tailscale` and `ttyd` jobs) through `scripts/feed-smoke.sh`, with a throwaway key generated in the job: sign, index, fetch through `packages.adb` with a fresh aarch64 apk root that trusts only that key, and check that the same root without the key refuses the index.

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

Then commit the public key as `keys/orbo.pem` (`.gitignore` ignores every other `*.pem`) in a PR. The release fails if the secret and `keys/orbo.pem` do not match, or if `keys/orbo.pem` is missing.

Rotating the key: generate a new pair, update the secret and `keys/orbo.pem` in the same PR, and announce it in the release notes: routers that trust only the old key refuse the new index until the new `orbo.pem` is installed.

### Feed layout

`https://homelabki.github.io/Orbo/feed/` (gh-pages branch, `feed/`), built by `scripts/build-feed.sh`:

| File | What |
| --- | --- |
| `packages.adb` | apk v3 index, signed with `APK_SIGNING_KEY` (`apk mkndx --sign-key`), with `--pkgname-spec '${arch}/${name}-${version}.apk'` |
| `noarch/orbo-X.Y.Z-r1.apk` | the package of the latest release, signed (`PKGARCH:=all`, so it serves every target) |
| `orbo-X.Y.Z-r1.apk` | a copy of it where feeds before orbo-tailscale had it |
| `<arch>/orbo-tailscale-V-rN.apk` | [orbo-tailscale](#orbo-tailscale), one per architecture (`aarch64_cortex-a53/`, `aarch64_cortex-a72/`, `aarch64_cortex-a76/`, `aarch64_generic/`) |
| `<arch>/orbo-ttyd-V-rN.apk` | [orbo-ttyd](#orbo-ttyd), one per architecture (the same four) |
| `orbo.pem` | public key to install as `/etc/apk/keys/orbo.pem` |
| `orbo.pem.sha256` | SHA-256 of the DER public key |

The `orbo` package installs `keys/orbo.pem` as `/etc/apk/keys/orbo.pem` and `router/apk/orbo.list` (this feed's `packages.adb` URL) as `/etc/apk/repositories.d/orbo.list`, both conffiles (#225): a router that installed Orbo from a copied `.apk` gets its updates from this feed. Rotating the key therefore also needs a release that ships the new `keys/orbo.pem`, signed with the old key, before the feed switches to the new one. OpenWrt 25.12 lists repositories as the URL of their `packages.adb` (see `/etc/apk/repositories.d/distfeeds.list`). By default apk fetches packages next to it as `<name>-<version>.apk`. Orbo's index sets the package name spec to `<arch>/<name>-<version>.apk` (apk-tools 3.0.5, `apk mkndx --pkgname-spec`), so one index and one repository line serve the noarch `orbo` and the per-architecture `orbo-tailscale` and `orbo-ttyd`. apk only offers a router the packages of its own architecture. `scripts/check-feed.sh` resolves every package with apk's solver (`apk fetch --recursive`, as `apk add` would pick it; plain `apk fetch` ignores the architecture) in an apk root of its architecture, with stub packages for the dependencies from OpenWrt's feeds, checks that an x86_64 root does not get `orbo-tailscale` or `orbo-ttyd`, and checks that a root without the key refuses the index. Only the latest release is in the feed; older `.apk` files stay attached to their GitHub Releases. User instructions: [install.md](install.md).

## orbo-tailscale

`orbo-tailscale` (#230) is Tailscale for routers with little flash: the slim profile R from [research/tailscale-small.md](research/tailscale-small.md). It is a second package next to `orbo`, approved as an exception to the one-package rule. It is optional: `orbo` does not depend on it. The 1 MB budget applies to `orbo` only; the gzipped binary has its own guard, `TS_GZ_BUDGET_KB` (7 MB).

- **Pins.** `package/orbo-tailscale/tailscale.env` sets:
  - the Tailscale release (`TS_VERSION`) and the sha256 of its source tarball;
  - the exact Go version from Tailscale's `go.mod`;
  - `PKG_RELEASE`;
  - the feature list (`TS_FEATURES`, given to `featuretags --min --add`);
  - the architectures.
- **Build.** `scripts/build-tailscale.sh <openwrt-version> <out-dir>` downloads and checks the tarball, then builds one static binary (`CGO_ENABLED=0 GOOS=linux GOARCH=arm64`, `-trimpath -s -w`, tags `ts_include_cli` + profile R) and gzips it. It copies the license files of Go, Tailscale and every linked module (from `go version -m`) to `/usr/share/licenses/orbo-tailscale/`, with a `BUILD` file that records the source, Go, tags and the binary's sha256.
- **Packaging.** The script writes one `.apk` per architecture with the SDK's `apk mkpkg` under fakeroot, the way OpenWrt's `package-pack.mk` does: the same post-install, post-upgrade, pre-deinstall and post-deinstall scripts, plus the file list and conffiles. It then checks each package: metadata, files, modes, and that the packaged binary matches its sha256. `--tree-only <out-dir>` stops before the SDK and runs on any host with the right Go.
- **Package contents.**
  - The binary is `/usr/lib/orbo-tailscale/tailscaled.gz`, with `tailscaled.sha256` and `tailscaled.size`.
  - `/usr/libexec/orbo-tailscale-unpack` unpacks it to `/tmp/orbo-tailscale/` once per boot. It first checks free RAM, keeping 4 MB spare. It then verifies the sha256 and uses nothing unless it matches.
  - `/etc/init.d/tailscale` calls the unpack step before tailscaled starts, and does not start tailscaled if it fails.
  - `/usr/sbin/tailscale` and `/usr/sbin/tailscaled` are wrappers that unpack when needed.
- **Compatibility with the stock package.**
  - The package `provides` `tailscale=<version>`, so apk never installs it next to OpenWrt's `tailscale`.
  - `/etc/config/tailscale` is byte for byte the stock default, and the state file is the same (`/etc/tailscale/tailscaled.state`).
  - `/lib/upgrade/keep.d/orbo-tailscale` keeps both across sysupgrade.
- **Tests.** The CI job `tailscale` runs `package/orbo-tailscale/tests/run.sh` with dash and with BusyBox ash. It covers the unpack step (checksum mismatch, corrupt archive, low RAM, stale lock, concurrent calls, upgrade), the wrappers, and the init script against procd stubs. It then builds the packages and runs the signed-feed check with a throwaway key. The aarch64 binary cannot run in the x86/64 QEMU suite.
- **Release.** `release.yml` builds orbo-tailscale with every Orbo release. It attaches the packages as `orbo-tailscale-V-rN-<arch>.apk`, adds them to `SHA256SUMS`, and publishes them in the feed. A Tailscale update therefore ships with the next Orbo release: cut a patch release for a security fix.
- **Updates.** `tailscale-bump.yml` runs `scripts/tailscale-bump.sh` daily. It only considers stable releases (even minor version), rewrites the pins and opens a PR. The PR body lists the feature tags the new release added or removed: new features stay out until someone adds them to `TS_FEATURES`. A removed feature that is still listed fails the build.
  - Pull requests opened with `GITHUB_TOKEN` start no workflows: close and reopen the PR to start CI. `ci.yml` has no `workflow_dispatch`, so only pull requests and pushes to `main` run it, and only the latter save caches.
  - It needs **Settings › Actions › General › Workflow permissions › "Allow GitHub Actions to create and approve pull requests"**. Without it, `gh pr create` fails, and the branch stays for a maintainer to open the PR by hand.

## orbo-ttyd

`orbo-ttyd` (#284) is the ttyd behind Orbo's Terminal page. OpenWrt's `ttyd` 1.7.7 links the router's `libwebsockets`; against snapshot's libwebsockets 5.1.0 (libuv foreign loop) it logs `Listening on port` and then `lws_context_destroy`, and exits (#271). Like orbo-tailscale it is an approved exception to the one-package rule, optional (`orbo` does not depend on it) and outside the 1 MB budget; the binary has its own guard, `TTYD_BUDGET_KB` (2 MB).

- **Pins.** `package/orbo-ttyd/ttyd.env` sets the ttyd release and every library (libwebsockets 4.3, libuv, json-c, Mbed TLS 3.6 LTS, zlib), each as a URL and the sha256 of the file. Bumps are by hand (no bump workflow): change the version, URL and sha256, and `PKG_RELEASE`.
- **Build.** `scripts/build-ttyd.sh <openwrt-version> <out-dir>` builds the libraries and ttyd as static archives with the aarch64 musl cross compiler of the cached OpenWrt SDK (armsr/armv8, `aarch64_generic`, so the binary runs on every aarch64 core), with the options of ttyd's own release binaries (`scripts/cross-build.sh` in its source; libuv built in, not as an lws plugin). The result is one static, stripped `-Os` binary with no runtime dependency. The license files of ttyd and each library go to `/usr/share/licenses/orbo-ttyd/`, with a `BUILD` file (sources, checksums, toolchain, the binary's sha256).
- **Package.** One file, `/usr/bin/orbo-ttyd`; no init script, no configuration, no package scripts, no `provides`: it installs next to OpenWrt's `ttyd` (`/usr/bin/ttyd`). One `.apk` per architecture (`aarch64_cortex-a53`, `-a72`, `-a76`, `aarch64_generic`), all with the same binary.
- **Tests.** The CI job `ttyd` builds it, then `package/orbo-ttyd/tests/run.sh` runs the binary under qemu-user with Orbo's options (`router/lib/orbo/terminal.uc`): statically linked, `--version`, it listens on the interface's IPv4 address and is still running 5 s later (the #271 bug), 404 outside the secret base path, a WebSocket from another origin refused and from its own origin upgraded, exit when that client leaves (`--once`), and HTTPS with a PEM EC key like the one Orbo writes. Then the signed-feed check with a throwaway key.
- **Release.** `release.yml` builds orbo-ttyd with every Orbo release, attaches `orbo-ttyd-V-rN-<arch>.apk`, adds them to `SHA256SUMS` and publishes them in the feed.
