#!/bin/sh
# Build a signed apk v3 repository index for the GitHub Pages feed.
#   build-feed.sh <apk-dir> <out-dir>
# Users add it with:  echo "https://homelabki.github.io/Orbo/feed/packages.adb" >> /etc/apk/repositories.d/customfeeds.list
set -eu

src=$1; out=$2
root=$(cd "$(dirname "$0")/.." && pwd)
apk="$root/.cache/sdk/sdk/staging_dir/host/bin/apk"
[ -x "$apk" ] || { echo "apk host tool not found; run scripts/build-apk.sh first" >&2; exit 1; }
[ -n "${APK_SIGNING_KEY:-}" ] || { echo "APK_SIGNING_KEY is not set" >&2; exit 1; }

mkdir -p "$out"
cp "$src"/*.apk "$out/"
key=$(mktemp); trap 'rm -f "$key"' EXIT
printf '%s\n' "$APK_SIGNING_KEY" > "$key"
"$apk" mkndx --allow-untrusted --sign-key "$key" --output "$out/packages.adb" "$out"/*.apk
# Public key users install to trust the feed (derived from the private key, safe to publish).
openssl pkey -in "$key" -pubout -out "$out/orbo-feed.pem"
ls -l "$out"
