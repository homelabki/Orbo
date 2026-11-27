# Submitting Orbo to openwrt/packages

Issue #76. Everything is prepared in the repository; nothing is ever sent to openwrt/packages automatically. The maintainer opens the upstream pull request by hand, after a release (v1.0 or later).

| File | What |
| --- | --- |
| `contrib/openwrt-packages/net/orbo/Makefile` | The feed Makefile: `PKG_SOURCE` is the release tarball, `PKG_HASH` and `PKG_MAINTAINER` are placeholders filled by `prepare.sh` |
| `contrib/openwrt-packages/net/orbo/test.sh`, `test-version.sh` | openwrt/packages CI runtime tests (files in place, plugins compile; no version to report) |
| `contrib/openwrt-packages/prepare.sh` | `prepare.sh orbo-X.Y.Z.tar.xz <out>` writes `<out>/net/orbo/` with the version, hash, maintainer and `files/` (integration files from the tarball) |
| `contrib/openwrt-packages/PR-DESCRIPTION.md` | The pull request text, following openwrt/packages' template, and the commit message |
| `contrib/openwrt-packages/test-sdk.sh` | CI (apk job): builds the feed package from the tarball in the SDK and checks it installs exactly what `package/orbo/Makefile` installs |
| `scripts/source-tarball.sh` | `orbo-X.Y.Z.tar.xz`: prebuilt `ui/dist`, `router/`, `scripts/strip-ucode.sh`, `LICENSE`; reproducible. `release.yml` attaches it to every GitHub Release and prints its sha256 in the notes |

Why a tarball with the built UI: openwrt/packages builds offline from `PKG_SOURCE` and has no Node.js. The UI is architecture-independent static files, like other web UIs in the feed, so it ships prebuilt; the source is in the same release (the tagged repository).

## Checklist

Before:

- [ ] The release is out (`vX.Y.Z` tag, `release.yml` green) and its assets include `orbo-X.Y.Z.tar.xz`. The repository must be public so the tarball URL is downloadable.
- [ ] The device report for the Netgear RBS350 is filed ([device-testing.md](device-testing.md), #69) and no blocking bug is open.
- [ ] CI's "openwrt/packages feed Makefile" step was green on the release commit.

Prepare:

- [ ] Download the tarball and check it against the sha256 in the release notes.
- [ ] `MAINTAINER='Real Name <real@email>' contrib/openwrt-packages/prepare.sh orbo-X.Y.Z.tar.xz /tmp/orbo-feed` (real name and email: openwrt/packages rejects GitHub noreply addresses).
- [ ] `PKG_RELEASE:=1` for a new version (set `PKG_RELEASE=n` in the environment for a packaging-only change).
- [ ] Read the generated `Makefile` and `files/` once more against [CONTRIBUTING.md](https://github.com/openwrt/packages/blob/master/CONTRIBUTING.md): SPDX license, maintainer, `https://` source, no changing archive, integration files in `files/`, no patches.

Build and test in a clean tree:

- [ ] Fork openwrt/packages, branch `orbo-new` from `master`, copy `/tmp/orbo-feed/net/orbo` to `net/orbo`.
- [ ] In an OpenWrt SDK (25.12 or master) with that feed: `make package/orbo/download package/orbo/check V=s FIXUP=1` (no change expected), then `make package/orbo/compile V=s`. No npm, no network beyond the tarball.
- [ ] Install the `.apk` on the RBS350 (or QEMU): wizard, a safe apply, `apk del orbo`.

Submit (by hand, as a human, per openwrt/packages' AI policy):

- [ ] One commit, subject `orbo: add new package`, body from `PR-DESCRIPTION.md`, `git commit -s` (Signed-off-by: you).
- [ ] Open the PR with the text of `PR-DESCRIPTION.md` (fill every `<…>`), including the AI disclosure.
- [ ] Answer review comments yourself; for changes, update `contrib/openwrt-packages/` here first so both stay the same.

Later versions: bump with `prepare.sh` from the new tarball (`PKG_RELEASE:=1`), commit `orbo: update to X.Y.Z`.
