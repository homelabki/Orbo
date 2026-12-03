# Installing Orbo from its apk feed

Orbo is published as a signed apk repository for OpenWrt 25.12 and later. The package is architecture-independent, so the same feed works on every target; Orbo is tested on arm64.

> The feed is served by GitHub Pages at `https://homelabki.github.io/Orbo/feed/`. Each [GitHub Release](https://github.com/homelabki/Orbo/releases) also has the `.apk` for [the direct install](#direct-install-from-a-release).

The `orbo` package brings its own feed: it installs the signing key as `/etc/apk/keys/orbo.pem` and the feed as `/etc/apk/repositories.d/orbo.list`, so once Orbo is installed (from the feed or from a copied `.apk`), `apk upgrade` and **Settings › About › Update Orbo** find new versions with no extra step. Both files are conffiles: an edit you make is kept on upgrade, and sysupgrade keeps them. Steps 1 and 2 are only needed to install Orbo from the feed the first time.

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

## Direct install from a release

Every GitHub Release has the signed `orbo-X.Y.Z-r1.apk` and a `SHA256SUMS` file. Copy the `.apk` to the router (for example with `scp -O`), then:

```sh
apk update
apk add ./orbo-X.Y.Z-r1.apk
```

Without the key from step 1, apk asks for `--allow-untrusted` (`apk add --allow-untrusted ./orbo-X.Y.Z-r1.apk`); check the file against `SHA256SUMS` first. The dependencies (uhttpd, rpcd, mwan3, sqm-scripts, wireguard-tools, ...) still come from the OpenWrt feeds, hence `apk update`. The package installs the key and the feed, so later updates come from the feed (check the key's fingerprint as in step 1).
