# Installing Orbo from its apk feed

Orbo is published as a signed apk repository for OpenWrt 25.12 and later. The `orbo` package is architecture-independent, so the same feed works on every target; Orbo is tested on arm64. The feed also has the optional [orbo-tailscale](#tailscale-on-a-router-with-little-flash-orbo-tailscale) for aarch64 routers.

> The feed is served by GitHub Pages at `https://homelabki.github.io/Orbo/feed/`. Each [GitHub Release](https://github.com/homelabki/Orbo/releases) also has the `.apk` for [the direct install](#direct-install-from-a-release).

## 1. Trust the Orbo signing key

```sh
wget -O /etc/apk/keys/orbo.pem https://homelabki.github.io/Orbo/feed/orbo.pem
```

Check it before going on. This must print the fingerprint shown in the release notes (section *Signing key*) and in the repository's `keys/orbo.pem`:

```sh
openssl pkey -pubin -in /etc/apk/keys/orbo.pem -outform DER | sha256sum
```

`openssl` is not in every image (`apk add openssl-util`); you can also run the command on your computer on the downloaded file.

## 2. Add the feed

```sh
echo "https://homelabki.github.io/Orbo/feed/packages.adb" >> /etc/apk/repositories.d/customfeeds.list
apk update
```

`customfeeds.list` is the file OpenWrt keeps for extra feeds. A repository line is the URL of the `packages.adb` index itself, not of its folder. If step 1 was skipped, `apk update` reports an untrusted signature for this feed and Orbo stays unavailable.

## 3. Install

```sh
apk add orbo
```

Then open `http://<router-ip>:8888` (or `https://<router-ip>:8889`). Upgrades come with `apk upgrade` like any other package. Orbo works with the Wi-Fi daemon the image already has (the stock `wpad-basic-mbedtls`) and does not replace it. To uninstall: `apk del orbo`.

## Direct install from a release

Every GitHub Release has the signed `orbo-X.Y.Z-r1.apk` and a `SHA256SUMS` file. Copy the `.apk` to the router (for example with `scp -O`), install the key as in step 1, then:

```sh
apk add ./orbo-X.Y.Z-r1.apk
```

The dependencies (uhttpd, rpcd, mwan3, sqm-scripts, wireguard-tools, ...) still come from the OpenWrt feeds, so run `apk update` first.

## Tailscale on a router with little flash (orbo-tailscale)

OpenWrt's `tailscale` package installs a 28 MB binary. On routers with less free space, the feed also has `orbo-tailscale`. It is an unofficial build of the open-source Tailscale client by Orbo, not a Tailscale Inc. product, and is optional: `orbo` does not depend on it.

- **Sizes.** The package keeps the binary gzipped (about 6 MB of flash). At boot it unpacks it to `/tmp`, which takes about 16 MB of RAM.
- **Features.** It has what a router needs: subnet routes and exit nodes in both directions, MagicDNS and Tailnet Lock. It leaves out Tailscale SSH, Serve/Funnel, Taildrop, `tailscale cert` and userspace networking.
- **Architectures.** `aarch64` only for now (`aarch64_cortex-a53`, `-a72`, `-a76`, `aarch64_generic`); apk picks the router's.

```sh
apk add orbo-tailscale
tailscale up
```

It uses the same `/etc/config/tailscale` and node state (`/etc/tailscale/`) as OpenWrt's `tailscale` package, and replaces it: remove one before installing the other (`apk del tailscale && apk add orbo-tailscale`). The node stays signed in. Orbo's Tailscale page installs `tailscale` when 30 MB or more is free, and `orbo-tailscale` otherwise.

If tailscaled does not start, `logread -e orbo-tailscale` says why. The usual causes are not enough free RAM and a checksum mismatch; for a mismatch, reinstall the package. The licenses and build details are in `/usr/share/licenses/orbo-tailscale/`.
