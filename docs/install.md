# Installing Orbo from its apk feed

Orbo is published as a signed apk repository for OpenWrt 25.12 and later. The package is architecture-independent, so the same feed works on every target; Orbo is tested on arm64.

> The feed is served by GitHub Pages at `https://homelabki.github.io/Orbo/feed/` once the repository is public. Until then, download `orbo-X.Y.Z-r1.apk` from a [GitHub Release](https://github.com/homelabki/Orbo/releases) and use [the direct install](#direct-install-from-a-release).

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

Connect over Ethernet: Orbo brings `wpad-mesh-mbedtls`, which replaces the stock `wpad-basic-mbedtls`, so Wi-Fi restarts during the install.

```sh
apk add orbo '!wpad-basic-mbedtls'
```

Then open `http://<router-ip>:8888` (or `https://<router-ip>:8889`). Upgrades come with `apk upgrade` like any other package. See the [README](../README.md#install-once-v10-ships) for uninstalling.

## Direct install from a release

Every GitHub Release has the signed `orbo-X.Y.Z-r1.apk` and a `SHA256SUMS` file. Copy the `.apk` to the router (for example with `scp -O`), install the key as in step 1, then:

```sh
apk add ./orbo-X.Y.Z-r1.apk '!wpad-basic-mbedtls'
```

The dependencies (uhttpd, rpcd, mwan3, wpad-mesh-mbedtls, usteer, sqm-scripts, wireguard-tools, ...) still come from the OpenWrt feeds, so run `apk update` first.
