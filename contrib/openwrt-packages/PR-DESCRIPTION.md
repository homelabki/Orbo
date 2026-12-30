<!--
  Text for the openwrt/packages pull request that adds net/orbo (#76), following that repository's
  CONTRIBUTING.md and pull request template. The maintainer opens it by hand after a release;
  nothing here is sent automatically. Replace every <…> before posting, keep it short, and write
  any later comments to the reviewers yourself (openwrt/packages' AI policy).

  Commit (one commit, in the openwrt/packages fork, branch e.g. orbo-new):
    subject:  orbo: add new package
    body:     what Orbo is, in two or three lines (see "Description" below), then
              Signed-off-by: <Real Name> <real@email>     (real name and email, not a GitHub noreply
                                                          address; added by a human, `git commit -s`)
-->

## 📦 Package Details

**Maintainer:** @<github-username>

**Description:**

New package `orbo`: a friendly web interface for OpenWrt that runs next to LuCI, on its own uhttpd instance (ports 8888/8889, HTTPS with a px5g self-signed certificate). It is a prebuilt static Svelte app plus a few rpcd ucode plugins talking over ubus: no daemon, no CGI, no runtime external requests, no telemetry. Every network-affecting change goes through staged apply with an automatic 60 s rollback unless the user keeps it. LuCI's `uhttpd.main`, files and ACLs are never touched.

- `PKGARCH:=all`, nothing is compiled. The release tarball (`orbo-<version>.tar.xz`, attached to the upstream GitHub Release) carries the built UI, so the build needs no Node.js/npm and no network beyond `PKG_SOURCE`.
- OpenWrt integration files (rpcd ACL, UCI defaults, init scripts, uci-defaults, hotplug, fw4 include, sysupgrade keep.d) are in `files/` as the guidelines ask.
- Depends on packages from core and this feed only: uhttpd, uhttpd-mod-ubus, rpcd and modules, px5g-mbedtls, ucode modules, uclient-fetch, pppoe-discovery, umdns. mwan3, sqm-scripts, wireguard-tools and https-dns-proxy are optional: on a router the setup wizard installs them. Works with the image's existing wpad variant.
- `.apk` around <size> KB, about <installed> KB installed.
- `test.sh` checks the installed files and that every rpcd plugin compiles; `test-version.sh` exits 0 (no binary reports a version).
- License Apache-2.0. Upstream: https://github.com/homelabki/Orbo

---

## 🧪 Run Testing Details

- **OpenWrt Version:** 25.12.<x>
- **OpenWrt Target/Subtarget:** qualcommax/ipq60xx; armsr/armv8 (QEMU)
- **OpenWrt Device:** Netgear RBS350; QEMU arm64 virt

Tested: `apk add orbo` on a clean image, setup wizard, every screen, safe apply rollback, `apk del orbo`, sysupgrade with settings kept (see the upstream device report <link>).

---

## ✅ Formalities

- [ ] I have reviewed the CONTRIBUTING.md file for detailed contributing guidelines.
- [ ] AI/LLM disclosure: Orbo itself was largely written with an AI coding assistant (Claude) under my review; I tested it on the devices above. This Makefile and description were drafted with the same assistant and checked by me. The Signed-off-by is mine.

No patches.
