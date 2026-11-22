#!/bin/sh
# Copyright 2026 The Orbo authors
# SPDX-License-Identifier: Apache-2.0
#
# Build the orbo .apk with the OpenWrt SDK for aarch64 (armsr/armv8).
#   build-apk.sh <openwrt-version> [--sign]
#
# Needs ui/dist (cd ui && npm run build) and a Linux x86_64 host with the SDK
# prerequisites (see docs/ci.md). The SDK and its feeds are cached in
# .cache/sdk. Output: build/apk/orbo-<version>-r<release>.apk
#
# --sign signs the package with the PEM private key in $APK_SIGNING_KEY. The
# key only ever lives in a mktemp file that is deleted on exit.
set -eu
umask 022

[ $# -ge 1 ] || { echo "usage: $0 <openwrt-version> [--sign]" >&2; exit 2; }
version=$1; sign=${2:-}
root=$(cd "$(dirname "$0")/.." && pwd)
base="https://downloads.openwrt.org/releases/${version}/targets/armsr/armv8"
cache="$root/.cache/sdk"
sdk="$cache/sdk"
out="$root/build/apk"

# No feeds are installed into the SDK on purpose: OpenWrt turns every runtime
# dependency it knows about into a build dependency, so with the feeds in
# place `make package/orbo/compile` cross-compiles uhttpd, rpcd, hostapd,
# mbedtls and friends (~20 min) for a package that only copies files. Without
# them the SDK warns that the dependencies "do not exist" and still writes
# them into the .apk's depends field, which is checked below.

[ -f "$root/ui/dist/index.html" ] || { echo "ui/dist is missing: run 'npm run build' in ui/ first" >&2; exit 1; }

missing=
for t in curl sha256sum tar zstd make gcc g++ gawk perl python3 git rsync unzip file wget patch bzip2 diff; do
  command -v "$t" >/dev/null 2>&1 || missing="$missing $t"
done
[ -z "$missing" ] || { echo "missing host tools:$missing (see docs/ci.md, runner prerequisites)" >&2; exit 1; }

mkdir -p "$cache" "$out"

stamp="$sdk/.orbo-sdk-$version"
if [ ! -f "$stamp" ]; then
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
fi

rm -rf "$sdk/package/orbo"
mkdir -p "$sdk/package/orbo"
cp "$root/package/orbo/Makefile" "$sdk/package/orbo/Makefile"
find "$sdk/bin/packages" -name 'orbo-*.apk' -delete 2>/dev/null || true
rm -f "$out"/orbo-*.apk

cd "$sdk"
[ -f .config ] || make defconfig >/dev/null
sed -i '/^# CONFIG_PACKAGE_orbo is not set$/d; /^CONFIG_PACKAGE_orbo=/d' .config
echo 'CONFIG_PACKAGE_orbo=m' >> .config
make defconfig >/dev/null
grep -q '^CONFIG_PACKAGE_orbo=m' .config || { echo "orbo is not selectable in the SDK (missing dependency metadata?)" >&2; exit 1; }
make package/orbo/clean ORBO_ROOT="$root" >/dev/null 2>&1 || true
make package/orbo/compile ORBO_ROOT="$root" V=s -j"$(nproc)"

find bin/packages -name 'orbo-*.apk' -exec cp {} "$out/" \;
ls "$out"/orbo-*.apk >/dev/null 2>&1 || { echo "no orbo-*.apk produced" >&2; exit 1; }

# Every DEPENDS entry of the Makefile must be in the package metadata.
apk_tool="$sdk/staging_dir/host/bin/apk"
want=$(sed -n '/^define Package\/orbo$/,/^endef/p' "$root/package/orbo/Makefile" |
  sed -n '/DEPENDS:=/,/[^\\]$/p' | tr -s ' \t\\' '\n' | sed -n 's/^.*+//p')
[ -n "$want" ] || { echo "could not read DEPENDS from package/orbo/Makefile" >&2; exit 1; }
for f in "$out"/orbo-*.apk; do
  meta=$("$apk_tool" adbdump --allow-untrusted "$f")
  printf '%s\n' "$meta" | sed -n '/^info:/,/^[a-z]/p'
  for d in $want; do
    printf '%s\n' "$meta" | grep -Eq "^ +- $d([<>=~].*)?\$" ||
      { echo "$(basename "$f"): dependency $d missing from the package metadata" >&2; exit 1; }
  done
  echo "$(basename "$f"): all $(echo "$want" | wc -l | tr -d ' ') dependencies present"
done

if [ "$sign" = "--sign" ]; then
  [ -n "${APK_SIGNING_KEY:-}" ] || { echo "APK_SIGNING_KEY is not set" >&2; exit 1; }
  key=$(mktemp); trap 'rm -f "$key"' EXIT INT TERM
  printf '%s\n' "$APK_SIGNING_KEY" > "$key"
  for f in "$out"/orbo-*.apk; do
    "$sdk/staging_dir/host/bin/apk" adbsign --allow-untrusted --sign-key "$key" "$f"
  done
fi

ls -l "$out"
