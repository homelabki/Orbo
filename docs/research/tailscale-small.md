# Tailscale on a router with little flash

Research for [#220](https://github.com/homelabki/Orbo/issues/220), input for [#209](https://github.com/homelabki/Orbo/issues/209) (install and manage Tailscale from Orbo). The user's router (Netgear RBR350, aarch64) has about 20 MB free on `/overlay`. The goal: offer Tailscale using 5–10 MB of flash.

Measured on 2026-12-03. MB means 10^6 bytes. The exact byte counts are in [Measurements](#measurements).

## Summary

- The stock OpenWrt package `tailscale` 1.104.6-r1 (25.12.6, `aarch64_cortex-a53`) is a 10.7 MB download and installs a single **28.4 MB** file, `/usr/sbin/tailscaled`. It is already the combined binary (`ts_include_cli`, `tailscale` is a symlink) with a few `ts_omit_*` tags. It does not fit in 5–10 MB.
- A combined binary built from tailscale v1.106.3 with only the features a router needs (profile **R** below) is **15.7 MB** raw, **6.1 MB** gzipped, 4.3 MB xz, 4.2 MB with UPX.
- **Recommendation:** an `orbo-tailscale` package, built and signed by Orbo's CI, that keeps the **gzipped** R binary on flash (**about 6.1 MB**) and unpacks it to `/tmp` at boot (**about 15.7 MB of RAM**, page cache that every process shares). It needs no Internet at boot, no USB stick, and no UPX. Where 30 MB or more is free, #209 should install the stock `tailscale` package instead.

## Options

| Option | Flash | RAM (on top of tailscaled's own heap) | Effort | Risks | Maintenance |
|---|---|---|---|---|---|
| 1. Stock `tailscale` package | 28.4 MB installed (10.7 MB download). On UBIFS, about 17.4 MB after LZO compression (estimate, see notes) | none: the binary is file-backed and pages in on demand | none: `apk add tailscale` | does not fit 20 MB free on JFFS2 and is borderline on UBIFS. Full feature set | OpenWrt packages feed |
| 2. Slim build R, uncompressed (`orbo-tailscale`) | 15.7 MB (about 9.6 MB on UBIFS, estimate) | none | medium: CI job, package, init script | features dropped (see [Profile R](#profile-r)). Still too big on JFFS2 | Orbo: rebuild for every Tailscale release, sign, publish |
| 3. Slim build R + UPX `--lzma` | **4.2 MB** | **+15.7 MB per process, not shared**: UPX unpacks the whole binary into anonymous memory. `tailscaled` pays it once, and every `tailscale …` CLI call pays it again (Orbo's status polling would trigger it each time), with LZMA decompression CPU time on each start | medium | UPX on Go/arm64 binaries works but has broken before after Go or UPX updates. Packed binaries cannot be paged out. Not measured on the device | as 2, plus watching UPX |
| 4. **Slim build R, gzipped on flash, unpacked to `/tmp` at boot** (recommended) | **6.1 MB** (+ a few KB of scripts) | **+15.7 MB** of tmpfs, shared by `tailscaled` and every CLI call, like a normal file | medium: as 2, plus an unpack step in the init script | tmpfs is lost on reboot (by design: the unpack happens on every start, about 1 s). Needs 16 MB of free RAM | as 2 |
| 5. Download to `/tmp` at boot | about 0 (script + pinned SHA-256) | +15.7 MB (Orbo's slim build) or **+73.6 MB** (the official static tarball: `tailscale` 32.1 MB + `tailscaled` 41.5 MB, 38.4 MB download) | medium | needs a working WAN before Tailscale can start: no Tailscale after a reboot during an outage or behind a captive portal, so remote access fails at the worst moment. Start order: wait for `wan` up + DNS, retries. Integrity: the expected SHA-256 must ship in the signed package (the `.sha256` file next to the tarball comes from the same server, so it only catches corruption) | Orbo has to pin and bump the hash for every release, or the binary drifts from the UI |
| 6. USB stick: extroot, or the binary on the stick | 0 internal | none | low for "binary on the stick" (init script points to `/mnt/<drive>/tailscale`), high for extroot | the stick must stay plugged in; a removed or corrupted stick means no Tailscale. Extroot moves the whole overlay: risky on sysupgrade, and Orbo would have to manage it. Most users have no stick | per user |
| 7. Plain WireGuard (Orbo's VPN page) | 0 (`wireguard-tools` is already an `orbo` dependency) | about 0 (kernel module) | none, it exists | not Tailscale (see [What plain WireGuard lacks](#what-plain-wireguard-lacks)) | none |

### Why not UPX

UPX saves about 1.9 MB of flash compared with option 4 (4.2 MB against 6.1 MB), but:

- the RAM cost is the same 15.7 MB for `tailscaled`, and the CLI is the same binary, so each `tailscale status --json` maps and unpacks another 15.7 MB for a moment, plus LZMA decompression time on a Cortex-A53. Option 4 shares one copy in tmpfs;
- UPX-packed pages are anonymous memory: the kernel cannot drop them under memory pressure, while tmpfs-backed code pages behave like any file;
- packed binaries are a known source of breakage after Go or UPX updates.

### What plain WireGuard lacks

Headscale and Tailscale do not accept plain WireGuard peers: a node needs the Tailscale client (control protocol, node and disco keys, DERP). Plain WireGuard therefore only helps if there is a hub: a VPS or a machine at home with a public UDP port, or a tailnet node that also runs a WireGuard server and advertises its routes into the tailnet. Compared with Tailscale it lacks:

- NAT traversal and DERP relays (one side needs a reachable port, CGNAT on both sides does not work);
- sign-in with an identity provider, ACLs, device approval, key expiry and rotation;
- MagicDNS, peer discovery, choosing exit nodes and subnet routes from the tailnet;
- the Tailscale apps on phones and laptops: each device gets its own WireGuard config.

It remains the right answer for "reach my home network from my phone" when the router has a public address, and it costs nothing more.

## Recommendation for #209

1. **Two install paths, one management UI.**
   - **30 MB or more free** on `/overlay`: install the stock `tailscale` package (no Orbo maintenance, every feature).
   - **Less than that, 8 MB or more free**: install `orbo-tailscale` (option 4).
   - Otherwise say how much space is missing and point to the WireGuard server on the VPN page.
   Both paths provide `/usr/sbin/tailscale`, the same UCI file `/etc/config/tailscale` (`port`, `state_file`, `fw_mode`) and the state in `/etc/tailscale/tailscaled.state`, so the rest of #209 (sign-in, status, exit node, routes, `tailscale0` firewall zone through safe apply) does not care which one is installed.
2. **`orbo-tailscale` package:**
   - Contents: `/usr/lib/orbo-tailscale/tailscaled.gz` (profile R, about 6.1 MB) and its SHA-256, an init script `/etc/init.d/tailscale` that reuses the stock one's UCI options, and the licenses.
   - Start: the init script unpacks the binary to `/tmp/orbo-tailscale/tailscaled` with busybox `gunzip`, checks the SHA-256, symlinks `/usr/sbin/tailscale` and `/usr/sbin/tailscaled` to it and starts it with procd (`START=80`, after the network). No Internet is needed.
   - Relation to the stock package: it `provides` and conflicts with `tailscale` (apk v3 `provides`), so the two never install side by side.
   - Dependencies: `kmod-tun` and `ca-bundle`, like the stock package.
   - Architecture: built per arch name (`aarch64_cortex-a53` first; the same static arm64 binary also runs on `aarch64_generic` and `aarch64_cortex-a72`). It is the first non-`all` package in the feed: `scripts/build-feed.sh` and `scripts/check-feed.sh` must accept it.
3. **Status from LocalAPI, not the CLI.** Orbo's rpcd plugin should read status over the Unix socket `/var/run/tailscale/tailscaled.sock` (LocalAPI over HTTP, with `ucode-mod-socket`) instead of running `tailscale status --json` on every poll. This is cheaper with every option, and with option 3 it would be required.
4. **Before shipping:**
   - test on the RBR350: RSS of `tailscaled`, free RAM, sign-in, subnet routes, exit node, `fw_mode nftables`, reboot without WAN;
   - add a QEMU integration test that the daemon starts and `tailscale version` runs.

### Who builds and signs it

- **Build.** Orbo's CI builds it from a pinned Tailscale tag. The build is a static Go build with no SDK or cgo: `CGO_ENABLED=0 GOOS=linux GOARCH=arm64 go build -trimpath -ldflags="-s -w" -tags "<profile R>" ./cmd/tailscaled`. Go needs the version from tailscale's `go.mod` (1.27.4 for v1.106.3). The build is reproducible with `-trimpath`, so anyone can check the binary against the tag.
- **Sign and publish.** The binary is gzipped, wrapped in an `.apk` and signed with `APK_SIGNING_KEY` like `orbo`, then published in the Orbo feed.
- **Updates.** Tailscale releases about every two weeks and ships security fixes in point releases. A dependency bot or a scheduled job should bump the pinned tag; a release of `orbo-tailscale` must not wait for an `orbo` release.
- **Licenses.** Tailscale is BSD-3-Clause. Its dependencies in profile R are BSD-3-Clause (`golang.org/x/*`), MIT (`wireguard-go`, `bart`, …), BSD-2-Clause (`goupnp`) and Apache-2.0 (`google/nftables`). All of them allow redistributing a binary if the copyright notices and license texts ship with it: install them under `/usr/share/licenses/orbo-tailscale/` (generated from `go version -m` and the module cache) and keep them in the source tree.
- **Name.** "Tailscale" is Tailscale Inc.'s trademark. The package description should say it is an unofficial build of the open-source client by Orbo, not a Tailscale product.
- **Policy decision.** This is a second package next to `orbo`. It is optional, and `orbo` does not depend on it. The maintainer must approve it, since the rules say "one package `orbo`".

### Profile R

Tags: `ts_include_cli` plus `go run ./cmd/featuretags --min --add=<list>` with

```
osrouter,nattraversal,udptransport,dns,advertiseroutes,advertiseexitnode,useexitnode,useroutes,
portmapper,health,ipnbus,peerapiserver,peerapiclient,captiveportal,c2n,linuxdnsfight,
unixsocketidentity,listenrawdisco,routecheck,exitnodehealth,tailnetlock
```

**Kept:**

- the kernel TUN device and OS routing (`osrouter`);
- direct connections (`nattraversal`, `udptransport`, `portmapper`) and DERP;
- MagicDNS;
- subnet routes and exit nodes, in both directions;
- the CLI and the LocalAPI notification bus that the login flow uses;
- Tailnet Lock (+0.8 MB raw, +0.3 MB gzipped: without it the node cannot join a locked tailnet);
- nftables. Nothing gates it: `fw_mode nftables` works, and the stock UCI default is `nftables`.

**Dropped:**

- Tailscale SSH;
- Serve/Funnel, Taildrop, Drive, the web client;
- userspace networking (`netstack`);
- the peer relay server;
- app connectors;
- `tailscale cert` (`acme`);
- log upload (`logtail`; the stock init script disables it anyway with `TS_NO_LOGS_NO_SUPPORT`);
- auto-update;
- auth keys from OAuth clients (`oauthkey`; plain auth keys still work);
- iptables (`fw_mode iptables` would not work on OpenWrt 25.12, whose firewall is nftables);
- GRO. GRO costs +2.8 MB raw and +0.7 MB gzipped. It speeds up bulk throughput, which matters less on a router-class CPU's WAN. Add it back if tests show it is needed.

The exact tag list is generated at build time; it should be pinned in the build script and reviewed on each Tailscale bump, because new features land as tags.

## Measurements

OpenWrt package: `https://downloads.openwrt.org/releases/25.12.6/packages/aarch64_cortex-a53/packages/tailscale-1.104.6-r1.apk`. It is apk v3 (`ADBd`, deflate). Decompressed and split into its ADB blocks, it holds one large data block: the ELF `tailscaled` (28 354 048 bytes, dynamically linked against musl, `CGO_ENABLED=1`). Its build tags, from `go version -m`, are `ts_include_cli,ts_omit_aws,ts_omit_bird,ts_omit_clientupdate,ts_omit_completion,ts_omit_kube,ts_omit_systray,ts_omit_taildrop,ts_omit_tap,ts_omit_tpm`.

The own builds are tailscale **v1.106.3** (latest stable tag), built with Go 1.27.4 on macOS using `GOOS=linux GOARCH=arm64 CGO_ENABLED=0 go build -trimpath -ldflags="-s -w"`, combined binary (`./cmd/tailscaled` with `ts_include_cli`), UPX 5.3.1 `--lzma`.

| Binary | Tags | Raw | gzip -9 | xz -9e | UPX --lzma |
|---|---|---:|---:|---:|---:|
| W: OpenWrt package's `tailscaled` (1.104.6) | OpenWrt's | 28 354 048 | 10 719 374 | 7 512 668 | 7 365 748 |
| A: same tags as OpenWrt, v1.106.3 | OpenWrt's | 28 704 928 | 10 833 633 | 7 593 000 | 7 373 516 |
| B: OpenWrt's + 37 more `ts_omit_*` (ssh, serve, drive, webclient, relayserver, capture, syspolicy, …) | | 19 660 960 | 7 463 310 | 5 301 368 | 5 145 388 |
| **R: router profile (recommended)** | see [Profile R](#profile-r) | **15 728 800** | **6 064 786** | 4 347 700 | 4 213 128 |
| R + `gro` | | 17 760 416 | 6 731 538 | | |
| R − `tailnetlock` | | 14 942 368 | 5 766 170 | 4 143 576 | 4 018 412 |
| D: `build_dist.sh --extra-small` (+ CLI) | `--min --add=osrouter,nattraversal` | 13 369 504 | 5 161 430 | 3 731 504 | 3 620 176 |

`--extra-small` is not usable on a router: it drops DNS, subnet routes, exit nodes and port mapping.

Official static tarball: `https://pkgs.tailscale.com/stable/tailscale_1.106.3_arm64.tgz` is 38 426 591 bytes. It holds `tailscaled` (41 497 695 bytes) and `tailscale` (32 078 155 bytes) as separate binaries. A `.sha256` and a `.sig` file are published next to it.

### Notes

- **The "installed" size depends on the filesystem.** apk unpacks files at full size. On NAND routers `/overlay` is usually UBIFS, which compresses each 4 KiB block (LZO by default). Splitting the binaries into 4 KiB chunks and compressing each with `lzop -1` gives about 17.4 MB for W and about 9.6 MB for R. These are estimates, not measured on the router. On JFFS2 (NOR) the compression is different, and on ext4/f2fs there is none. `df` on UBIFS reports free space conservatively. Check with `mount | grep overlay` and `df -h /overlay` on the RBR350 before relying on it. UPX and gzip output does not compress further, so on UBIFS the saving of options 3 and 4 over option 2 is smaller (about 4–6 MB, not 10).
- **RAM.** `tailscaled`'s own memory use (heap, netmap; it grows with tailnet size) comes on top of every figure above and is not measured here, because there is no arm64 Linux machine for it. Measure it on the device in #209. The figures above are only the cost of where the code lives: tmpfs (options 4 and 5) or UPX's anonymous copy (option 3). With option 1 or 2 the binary is file-backed on flash and pages in on demand.
- The builds were not run on a router (cross-compiled on a Mac). `strings` confirms the CLI flags #209 needs are present in R (`--advertise-routes`, `--advertise-exit-node`, `--accept-routes`, `--exit-node`, `--auth-key`, `--login-server`, `--netfilter-mode`).
