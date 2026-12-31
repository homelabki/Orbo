# Installing Orbo from its apk feed

Orbo is published as a signed apk repository for OpenWrt 25.12 and later. The `orbo` package is architecture-independent, so the same feed works on every target. The feed also has the optional [orbo-tailscale](#tailscale-on-a-router-with-little-flash-orbo-tailscale) and [orbo-ttyd](#terminal-orbo-ttyd) for aarch64 routers.

> The feed is served by GitHub Pages at `https://homelabki.github.io/Orbo/feed/`. Each [GitHub Release](https://github.com/homelabki/Orbo/releases) also has the `.apk` for [the direct install](#direct-install-from-a-release).

The `orbo` package brings its own feed: it installs the signing key as `/etc/apk/keys/orbo.pem` and the feed as `/etc/apk/repositories.d/orbo.list`, so once Orbo is installed (from the feed or from a copied `.apk`), `apk upgrade` and **Settings › About › Update Orbo** find new versions with no extra step. Both files are conffiles: an edit you make is kept on upgrade, and sysupgrade keeps them. Steps 1 and 2 are only needed to install Orbo from the feed the first time.

## Before you install

| | Minimum | Measured (OpenWrt 25.12.6) |
| --- | --- | --- |
| RAM | **128 MB** | On a 128 MB big-endian MIPS VM with LuCI: 71 MB available before Orbo, 45 MB after installing it and opening every screen (11 MB of the difference is the package lists `apk update` keeps in RAM until a restart). Orbo adds about 12 MB to rpcd. With 64 MB the kernel ran out of memory and stopped rpcd. |
| Flash | **16 MB, 3 MB free** | Orbo and what it needs: 3.7 MB of files, 1.5 MB once compressed on jffs2 (UBIFS is similar). An upgrade writes the new files next to the old ones for a moment, hence 3 MB. A stock image leaves about 8 MB on a 16 MB device (image: 7.3 MB) and too little on an 8 MB one. |
| Router packages | 4 MB of files more | Dual WAN, smart queue, WireGuard and encrypted DNS, [on a router only](#router-packages). |

Check the device first, over SSH:

```sh
free | awk '/^Mem/ {print int($2 / 1024) " MB of memory (100 or more: fine)"}'
df -k /overlay | awk 'END {print $4 " KB of flash free (3000 or more: fine)"}'
```

Do check: `apk` does not. On a full flash it writes what fits and leaves broken packages behind (seen with apk 3.0.5); free some space, then run `apk fix`, or remove Orbo with `apk del orbo`. On a device with less than 128 MB of RAM the install ends with a warning, and the setup wizard repeats it. Packages you add from Orbo afterwards are checked against the free space first.

**Architectures.** The `orbo` package has no compiled code. What has been run:

| Architecture | Examples | Tested |
| --- | --- | --- |
| arm64 | ipq807x, ipq60xx, mediatek filogic | Real hardware (Netgear RBS350), containers |
| x86-64 | PC, virtual machine | Virtual machine, on every change (CI) |
| MIPS big-endian, 32-bit (`mips_24kc`) | realtek switches, ath79 | Virtual machine with 128 MB (malta), on every change (CI) |
| MIPS little-endian, 32-bit (`mipsel_24kc`) | ramips (mt7621, mt76x8) | Virtual machine (malta), by hand |
| ARM 32-bit (`arm_cortex-a15_neon-vfpv4`) | ipq40xx, ipq806x, mvebu | Virtual machine (armsr), by hand |

No real MIPS or 32-bit ARM device has been tried yet: if you have one, a [device report](https://github.com/homelabki/Orbo/issues/new/choose) helps. On a 32-bit MIPS CPU some answers take 2 to 3 seconds (the package pages, above all).

**Optional packages per architecture.** `orbo-tailscale` and `orbo-ttyd` are built for aarch64 only. Elsewhere the Tailscale and Terminal pages install OpenWrt's packages, which are larger: `tailscale` takes about 33 MB of flash and `ttyd` with its libraries about 6 MB (measured on `mips_24kc`). A page says so when there is not enough room.

## 1. Trust the Orbo signing key (first install from the feed only)

```sh
wget -O /etc/apk/keys/orbo.pem https://homelabki.github.io/Orbo/feed/orbo.pem
```

Check it before going on. This must print the fingerprint shown in the release notes (section *Signing key*), in the repository's `keys/orbo.pem` and in Orbo's **Settings › About**:

```sh
openssl pkey -pubin -in /etc/apk/keys/orbo.pem -outform DER | sha256sum
```

`openssl` is not in every image (`apk add openssl-util`); you can also run the command on your computer on the downloaded file. The key the package installs is the same file; check it the same way after a direct install.

## 2. Add the feed (first install from the feed only)

```sh
echo "https://homelabki.github.io/Orbo/feed/packages.adb" >> /etc/apk/repositories.d/customfeeds.list
apk update
```

`customfeeds.list` is the file OpenWrt keeps for extra feeds. A repository line is the URL of the `packages.adb` index itself, not of its folder. If step 1 was skipped, `apk update` reports an untrusted signature for this feed and Orbo stays unavailable. Installing Orbo then adds `orbo.list` with the same line commented out (`# already in customfeeds.list: …`), so the feed is not read twice; you can delete the line from `customfeeds.list` and uncomment `orbo.list`, or leave both as they are.

## 3. Install

```sh
apk add orbo
```

Then open `http://<router-ip>:8888` (or `https://<router-ip>:8889`). Upgrades come with `apk upgrade` like any other package, or from **Settings › About**: *Check for updates* runs `apk update` and compares the installed version with the feed's, *Update Orbo* runs `apk upgrade orbo` and reloads the page once the new version answers. Orbo works with the Wi-Fi daemon the image already has (the stock `wpad-basic-mbedtls`) and does not replace it. To uninstall: `apk del orbo`.

### Router packages

Dual WAN (`mwan3`), smart queue (`sqm-scripts`), WireGuard (`wireguard-tools`) and encrypted DNS (`https-dns-proxy`) are not dependencies of `orbo`: a switch or an access point does not need them, and they take about 4 MB of flash with what they need themselves (measured on arm64, OpenWrt 25.12.6). The setup wizard installs them on a router, after its settings are kept and as soon as there is Internet; until then the Dashboard says what is missing and why, and a page that needs one shows an **Install** button. On a router with very little flash, turn *Install the router packages* off on the wizard's last step. By hand: `apk add mwan3 sqm-scripts wireguard-tools https-dns-proxy`. They stay when Orbo is removed; `apk del` the same names removes them.

**Upgrading from 1.7 or earlier.** There Orbo depended on them, so apk removes them in the transaction that upgrades Orbo. On a router (and wherever one is in use) Orbo downloads them during the upgrade and puts them back right after, with your settings, asked for by name from then on. This takes under a minute, during which dual WAN, the smart queue and encrypted DNS may be off; without Internet it goes on by itself later. To avoid the gap, ask for them in the same command:

```sh
apk add orbo mwan3 sqm-scripts wireguard-tools https-dns-proxy
```

An access point or a satellite lets go of those it does not use.

## Direct install from a release

Every GitHub Release has the signed `orbo-X.Y.Z-r1.apk` and a `SHA256SUMS` file. Copy the `.apk` to the router (for example with `scp -O`), then:

```sh
apk update
apk add ./orbo-X.Y.Z-r1.apk
```

Without the key from step 1, apk asks for `--allow-untrusted` (`apk add --allow-untrusted ./orbo-X.Y.Z-r1.apk`); check the file against `SHA256SUMS` first. The dependencies (uhttpd, rpcd, ucode modules, umdns, ...) still come from the OpenWrt feeds, hence `apk update`. The package installs the key and the feed, so later updates come from the feed (check the key's fingerprint as in step 1).

apk remembers a package added from a file as pinned to that file (`orbo><Q1…=` in `/etc/apk/world`), so `apk upgrade orbo` keeps the old version (#270). From 1.2.0, *Check for updates* and *Update Orbo* in Settings › About remove that pin first. By hand, or from an older version:

```sh
sed -i 's/^orbo><.*/orbo/' /etc/apk/world
apk update && apk upgrade orbo
```

## Tailscale on a router with little flash (orbo-tailscale)

OpenWrt's `tailscale` package installs a 28 MB binary. On routers with less free space, the feed also has `orbo-tailscale`. It is an unofficial build of the open-source Tailscale client by Orbo, not a Tailscale Inc. product, and is optional: `orbo` does not depend on it.

- **Sizes.** The package keeps the binary gzipped (about 6 MB of flash). At boot it unpacks it to `/tmp`, which takes about 16 MB of RAM.
- **Features.** It has what a router needs: subnet routes and exit nodes in both directions, MagicDNS and Tailnet Lock. It leaves out Tailscale SSH, Serve/Funnel, Taildrop, `tailscale cert` and userspace networking.
- **Architectures.** `aarch64` only for now (`aarch64_cortex-a53`, `-a72`, `-a76`, `aarch64_generic`); apk picks the router's. On other architectures Orbo installs OpenWrt's `tailscale`.

```sh
apk add orbo-tailscale
tailscale up
```

It uses the same `/etc/config/tailscale` and node state (`/etc/tailscale/`) as OpenWrt's `tailscale` package, and replaces it: remove one before installing the other (`apk del tailscale && apk add orbo-tailscale`). The node stays signed in. On aarch64, Orbo's Tailscale page installs `orbo-tailscale`, or keeps `tailscale` when that one is installed.

If tailscaled does not start, `logread -e orbo-tailscale` says why. The usual causes are not enough free RAM and a checksum mismatch; for a mismatch, reinstall the package. The licenses and build details are in `/usr/share/licenses/orbo-tailscale/`.

## Terminal (orbo-ttyd)

Orbo's Terminal page runs [ttyd](https://github.com/tsl0922/ttyd) for one session at a time. OpenWrt's `ttyd` package uses the router's `libwebsockets`, and on OpenWrt snapshot (libwebsockets 5.1) ttyd 1.7.7 stops right after it starts (#271). The feed therefore has `orbo-ttyd`: the same ttyd release built by Orbo with its libraries (libwebsockets 4.3, libuv, json-c, Mbed TLS, zlib) linked in, so it needs no other package and works on 25.12 and on snapshot.

- **Size.** One file, `/usr/bin/orbo-ttyd`: about 1.1 MB installed, a 670 KB download. The licenses and build details (sources and their checksums, toolchain) are in `/usr/share/licenses/orbo-ttyd/`.
- **No service.** It installs no init script and no configuration, and does not replace OpenWrt's `ttyd` (`/usr/bin/ttyd`): both can be installed. The Terminal page installs `orbo-ttyd` and uses it whenever it is installed, OpenWrt's `ttyd` only when it is alone; if ttyd stops at once, the page's error shows its last log lines.

It is built for aarch64; on other architectures the Terminal page installs OpenWrt's `ttyd`.

```sh
apk add orbo-ttyd
```

