#!/bin/sh
# Copyright 2026 The Orbo authors
# SPDX-License-Identifier: Apache-2.0
#
# Download, verify and unpack the OpenWrt SDK for armsr/armv8 into .cache/sdk/sdk (once per
# OpenWrt version). Used by build-apk.sh (orbo) and build-tailscale.sh (orbo-tailscale, which only
# needs the SDK's host apk and fakeroot).
#   sdk-fetch.sh <openwrt-version>
set -eu
umask 022

[ $# -eq 1 ] || { echo "usage: $0 <openwrt-version>" >&2; exit 2; }
version=$1
root=$(cd "$(dirname "$0")/.." && pwd)
base="https://downloads.openwrt.org/releases/${version}/targets/armsr/armv8"
cache="$root/.cache/sdk"
sdk="$cache/sdk"

mkdir -p "$cache"
stamp="$sdk/.orbo-sdk-$version"
[ -f "$stamp" ] && exit 0

# Find the SDK file name in the release's checksum list, download, verify.
curl -fsSL --retry 3 "$base/sha256sums" -o "$cache/sha256sums"
file=$(awk '{sub(/^\*/, "", $2)} $2 ~ /^openwrt-sdk-.*armsr-armv8.*Linux-x86_64\.tar\.(zst|xz)$/ {print $2; exit}' "$cache/sha256sums")
[ -n "$file" ] || { echo "SDK not found in $base/sha256sums" >&2; exit 1; }
if ! (cd "$cache" && grep " \*\{0,1\}$file\$" sha256sums | sha256sum -c - >/dev/null 2>&1); then
  echo "Downloading $base/$file"
  curl -fSL --retry 3 "$base/$file" -o "$cache/$file"
  (cd "$cache" && grep " \*\{0,1\}$file\$" sha256sums | sha256sum -c -)
fi
rm -rf "$cache/sdk"
mkdir -p "$cache/sdk"
tar -xf "$cache/$file" -C "$cache/sdk" --strip-components=1
# Keep only the extracted tree in the cache.
rm -f "$cache/$file"
touch "$stamp"
