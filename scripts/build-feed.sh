#!/bin/sh
# Copyright 2026 The Orbo authors
# SPDX-License-Identifier: Apache-2.0
#
# Build the signed apk v3 repository published at /feed/ on GitHub Pages.
#   build-feed.sh <apk-dir> <out-dir>
#
# <apk-dir> holds orbo*.apk already signed by scripts/sign-apk.sh. <out-dir>
# is recreated with the layout OpenWrt 25.12's apk reads: the index
# packages.adb next to the packages, named <name>-<version>.apk, so the
# repository line is the URL of packages.adb itself:
#   <out-dir>/packages.adb      index signed with $APK_SIGNING_KEY
#   <out-dir>/orbo-*.apk        the packages (PKGARCH all, any target)
#   <out-dir>/orbo.pem          public key for /etc/apk/keys/
#   <out-dir>/orbo.pem.sha256   its fingerprint, to compare with keys/orbo.pem
# Router side (docs/install.md):
#   wget -O /etc/apk/keys/orbo.pem https://homelabki.github.io/Orbo/feed/orbo.pem
#   echo https://homelabki.github.io/Orbo/feed/packages.adb >> /etc/apk/repositories.d/customfeeds.list
set -eu

[ $# -eq 2 ] || { echo "usage: $0 <apk-dir> <out-dir>" >&2; exit 2; }
src=$(cd "$1" && pwd); out=$2
# shellcheck source=scripts/signing-key.sh
. "$(dirname "$0")/signing-key.sh"
signing_key_load

ls "$src"/orbo*.apk >/dev/null 2>&1 || signing_fail "no orbo*.apk in $src"
rm -rf "$out"
mkdir -p "$out"
out=$(cd "$out" && pwd)
for f in "$src"/orbo*.apk; do
  # Only packages signed with this key go into the feed.
  "$APK_TOOL" verify --keys-dir "$SIGN_KEYS" "$f" ||
    signing_fail "$(basename "$f") is not signed with APK_SIGNING_KEY; run scripts/sign-apk.sh first"
  cp "$f" "$out/"
done

cd "$out"
"$APK_TOOL" mkndx --keys-dir "$SIGN_KEYS" --sign-key "$SIGN_KEY" --output packages.adb orbo*.apk
"$APK_TOOL" verify --keys-dir "$SIGN_KEYS" packages.adb ||
  signing_fail "packages.adb signature does not verify"
cp "$SIGN_PUB" orbo.pem
echo "$SIGN_FPR  orbo.pem" > orbo.pem.sha256
"$APK_TOOL" adbdump --keys-dir "$SIGN_KEYS" packages.adb | sed -n '1,40p'
ls -l "$out"
