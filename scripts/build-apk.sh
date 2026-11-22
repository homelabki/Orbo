#!/bin/sh
# Build orbo and orbo-full with the OpenWrt SDK for aarch64 (armsr/armv8).
#   build-apk.sh <openwrt-version> [--sign]
# The SDK is cached in .cache/sdk. Output: build/apk/*.apk
set -eu

version=$1; sign=${2:-}
root=$(cd "$(dirname "$0")/.." && pwd)
base="https://downloads.openwrt.org/releases/${version}/targets/armsr/armv8"
cache="$root/.cache/sdk"
mkdir -p "$cache" "$root/build/apk"

if [ ! -d "$cache/sdk" ]; then
  # Find the SDK file name from the release's checksum list, then verify it.
  curl -fsSL "$base/sha256sums" -o "$cache/sha256sums"
  file=$(awk '/openwrt-sdk-.*\.tar\.(zst|xz)$/ {sub(/^\*/, "", $2); print $2; exit}' "$cache/sha256sums")
  [ -n "$file" ] || { echo "SDK not found in $base/sha256sums" >&2; exit 1; }
  curl -fsSL "$base/$file" -o "$cache/$file"
  (cd "$cache" && grep " \*\?$file\$" sha256sums | sha256sum -c -)
  mkdir -p "$cache/sdk"
  tar -xf "$cache/$file" -C "$cache/sdk" --strip-components=1
fi

sdk="$cache/sdk"
rm -rf "$sdk/package/orbo"
mkdir -p "$sdk/package/orbo"
cp "$root/package/orbo/Makefile" "$sdk/package/orbo/Makefile"

cd "$sdk"
[ -f .config ] || { ./scripts/feeds update base >/dev/null && make defconfig >/dev/null; }
make package/orbo/compile ORBO_ROOT="$root" V=s -j"$(nproc)"

find bin/packages -name 'orbo*.apk' -exec cp {} "$root/build/apk/" \;

if [ "$sign" = "--sign" ]; then
  [ -n "${APK_SIGNING_KEY:-}" ] || { echo "APK_SIGNING_KEY is not set" >&2; exit 1; }
  key=$(mktemp); trap 'rm -f "$key"' EXIT
  printf '%s\n' "$APK_SIGNING_KEY" > "$key"
  for f in "$root"/build/apk/orbo*.apk; do
    "$sdk/staging_dir/host/bin/apk" adbsign --allow-untrusted --sign-key "$key" "$f"
  done
fi

ls -l "$root/build/apk"
