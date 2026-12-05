#!/bin/sh
# Copyright 2026 The Orbo authors
# SPDX-License-Identifier: Apache-2.0
#
# Build the signed apk v3 repository published at /feed/ on GitHub Pages.
#   build-feed.sh <apk-dir> <out-dir> [<more-apk-dir>...]
#
# Each <apk-dir> holds orbo*.apk already signed by scripts/sign-apk.sh: orbo (noarch) and the
# per-architecture orbo-tailscale (#230) and orbo-ttyd (#284) packages. <out-dir> is recreated with the layout OpenWrt
# 25.12's apk reads. The repository line is the URL of packages.adb itself, and the index tells
# apk where each package is (--pkgname-spec), so one index serves every architecture:
#   <out-dir>/packages.adb                index signed with $APK_SIGNING_KEY
#   <out-dir>/<arch>/<name>-<version>.apk the packages (noarch/ for orbo, aarch64_cortex-a53/, ...)
#   <out-dir>/<name>-<version>.apk        a copy of each noarch package, where feeds before #230
#                                         had it
#   <out-dir>/orbo.pem                    public key for /etc/apk/keys/
#   <out-dir>/orbo.pem.sha256             its fingerprint, to compare with keys/orbo.pem
# Router side (docs/install.md):
#   wget -O /etc/apk/keys/orbo.pem https://homelabki.github.io/Orbo/feed/orbo.pem
#   echo https://homelabki.github.io/Orbo/feed/packages.adb >> /etc/apk/repositories.d/customfeeds.list
set -eu

[ $# -ge 2 ] || { echo "usage: $0 <apk-dir> <out-dir> [<more-apk-dir>...]" >&2; exit 2; }
first=$1; out=$2; shift 2
# shellcheck source=scripts/signing-key.sh
. "$(dirname "$0")/signing-key.sh"
signing_key_load

rm -rf "$out"
mkdir -p "$out"
out=$(cd "$out" && pwd)
# info <apk> <field>: a field of the package's info section (name, version, arch).
info() {
  "$APK_TOOL" adbdump --allow-untrusted "$1" | sed -n '/^info:/,/^[a-z]/p' |
    sed -n "s/^[[:space:]]*$2: *//p" | head -n 1
}
n=0
for d in "$first" "$@"; do
  ls "$d"/orbo*.apk >/dev/null 2>&1 || signing_fail "no orbo*.apk in $d"
  for f in "$d"/orbo*.apk; do
    # Only packages signed with this key go into the feed.
    "$APK_TOOL" verify --keys-dir "$SIGN_KEYS" "$f" ||
      signing_fail "$(basename "$f") is not signed with APK_SIGNING_KEY; run scripts/sign-apk.sh first"
    name=$(info "$f" name); version=$(info "$f" version); arch=$(info "$f" arch)
    [ -n "$name" ] && [ -n "$version" ] && [ -n "$arch" ] ||
      signing_fail "$(basename "$f"): cannot read name, version and arch"
    dest=$out/$arch/$name-$version.apk
    [ ! -e "$dest" ] || signing_fail "two packages for $arch/$name-$version.apk"
    mkdir -p "$out/$arch"
    cp "$f" "$dest"
    [ "$arch" = noarch ] && cp "$f" "$out/$name-$version.apk"
    echo "feed: $arch/$name-$version.apk"
    n=$((n + 1))
  done
done

cd "$out"
# shellcheck disable=SC2016 # apk expands the spec, not the shell
"$APK_TOOL" mkndx --keys-dir "$SIGN_KEYS" --sign-key "$SIGN_KEY" --output packages.adb \
  --pkgname-spec '${arch}/${name}-${version}.apk' */*.apk
"$APK_TOOL" verify --keys-dir "$SIGN_KEYS" packages.adb ||
  signing_fail "packages.adb signature does not verify"
cp "$SIGN_PUB" orbo.pem
echo "$SIGN_FPR  orbo.pem" > orbo.pem.sha256
"$APK_TOOL" adbdump --keys-dir "$SIGN_KEYS" packages.adb | sed -n '1,60p'
echo "feed: $n packages"
ls -lR "$out"
