#!/bin/sh
# Copyright 2026 The Orbo authors
# SPDX-License-Identifier: Apache-2.0
#
# Consume a feed built by build-feed.sh the way a router does: a fresh apk
# root for aarch64 that trusts only <feed-dir>/orbo.pem fetches orbo through
# packages.adb, and the same root without the key must refuse the index.
#   check-feed.sh <feed-dir>
set -eu

[ $# -eq 1 ] || { echo "usage: $0 <feed-dir>" >&2; exit 2; }
feed=$(cd "$1" && pwd)
apk="$(cd "$(dirname "$0")/.." && pwd)/.cache/sdk/sdk/staging_dir/host/bin/apk"
[ -x "$apk" ] || { echo "apk host tool not found; run scripts/build-apk.sh first" >&2; exit 1; }
for f in packages.adb orbo.pem; do
  [ -f "$feed/$f" ] || { echo "::error::$f missing from $feed" >&2; exit 1; }
done

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' INT TERM

# apk only creates a database as root unless told it runs as a normal user (hosted CI runners);
# only `add --initdb` takes the option.
usermode=
[ "$(id -u)" -eq 0 ] || usermode=--usermode

# An empty aarch64 root, like a router with no extra feeds.
newroot() { # <root>
  mkdir -p "$1/etc/apk"
  # shellcheck disable=SC2086
  "$apk" $usermode --root "$1" --arch aarch64 --no-interactive add --initdb ||
    { echo "::error::could not create an apk root in $1" >&2; exit 1; }
}
fetch() { # <root> <out>
  mkdir -p "$2"
  "$apk" --root "$1" --arch aarch64 --no-interactive --no-cache \
    --repository "$feed/packages.adb" fetch --output "$2" orbo
}

newroot "$tmp/trusted"
mkdir -p "$tmp/trusted/etc/apk/keys"
cp "$feed/orbo.pem" "$tmp/trusted/etc/apk/keys/orbo.pem"
fetch "$tmp/trusted" "$tmp/out" || { echo "::error::apk could not fetch orbo from the signed feed" >&2; exit 1; }
ls "$tmp/out"/orbo-*.apk >/dev/null 2>&1 || { echo "::error::apk fetched no orbo-*.apk" >&2; exit 1; }
for f in "$tmp/out"/orbo-*.apk; do
  cmp -s "$f" "$feed/$(basename "$f")" || { echo "::error::fetched $(basename "$f") differs from the feed" >&2; exit 1; }
done

newroot "$tmp/untrusted"
echo "without the key (an error is expected):"
if fetch "$tmp/untrusted" "$tmp/out2" && ls "$tmp/out2"/orbo-*.apk >/dev/null 2>&1; then
  echo "::error::apk accepted the feed without its key: the index is not signed" >&2
  exit 1
fi
echo "feed OK: $(cd "$tmp/out" && ls orbo-*.apk) fetched through packages.adb with orbo.pem, refused without it"
