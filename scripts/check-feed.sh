#!/bin/sh
# Copyright 2026 The Orbo authors
# SPDX-License-Identifier: Apache-2.0
#
# Consume a feed built by build-feed.sh the way a router does: for every package in the feed, a
# fresh apk root of its architecture (aarch64_cortex-a53 for noarch ones) that trusts only
# <feed-dir>/orbo.pem fetches it by name through packages.adb and gets the same file. A root
# without the key must refuse the index, and a root of another architecture (x86_64) must not
# get the per-architecture packages (orbo-tailscale, #230).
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

# An empty root of <arch>, like a router with no extra feeds.
newroot() { # <root> <arch>
  mkdir -p "$1/etc/apk"
  # shellcheck disable=SC2086
  "$apk" $usermode --root "$1" --arch "$2" --no-interactive add --initdb ||
    { echo "::error::could not create an apk root in $1" >&2; exit 1; }
}
fetch() { # <root> <arch> <out> <name>
  mkdir -p "$3"
  "$apk" --root "$1" --arch "$2" --no-interactive --no-cache \
    --repository "$feed/packages.adb" fetch --output "$3" "$4"
}

ls "$feed"/*/*.apk >/dev/null 2>&1 || { echo "::error::no <arch>/<name>-<version>.apk in $feed" >&2; exit 1; }
n=0; perarch=
for f in "$feed"/*/*.apk; do
  arch=$(basename "$(dirname "$f")"); file=$(basename "$f")
  name=$(printf '%s\n' "$file" | sed 's/-[0-9][^-]*-r[0-9]*\.apk$//')
  rarch=$arch; [ "$arch" = noarch ] && rarch=aarch64_cortex-a53
  [ "$arch" = noarch ] || perarch="$perarch $name"
  r=$tmp/root-$n
  newroot "$r" "$rarch"
  mkdir -p "$r/etc/apk/keys"
  cp "$feed/orbo.pem" "$r/etc/apk/keys/orbo.pem"
  fetch "$r" "$rarch" "$tmp/out-$n" "$name" ||
    { echo "::error::apk ($rarch) could not fetch $name from the signed feed" >&2; exit 1; }
  got=$(ls "$tmp/out-$n"/*.apk 2>/dev/null | head -n 1)
  [ -n "$got" ] || { echo "::error::apk ($rarch) fetched no file for $name" >&2; exit 1; }
  cmp -s "$got" "$f" || { echo "::error::$rarch: fetched $(basename "$got") differs from $arch/$file" >&2; exit 1; }
  echo "fetched $name for $rarch: $arch/$file"
  n=$((n + 1))
done

first=$(ls "$feed"/*/*.apk | head -n 1)
first=$(basename "$first" | sed 's/-[0-9][^-]*-r[0-9]*\.apk$//')
newroot "$tmp/untrusted" aarch64_cortex-a53
echo "without the key (an error is expected):"
if fetch "$tmp/untrusted" aarch64_cortex-a53 "$tmp/out-untrusted" "$first" && ls "$tmp/out-untrusted"/*.apk >/dev/null 2>&1; then
  echo "::error::apk accepted the feed without its key: the index is not signed" >&2
  exit 1
fi
for name in $(printf '%s\n' $perarch | sort -u); do
  newroot "$tmp/x86-$name" x86_64
  mkdir -p "$tmp/x86-$name/etc/apk/keys"
  cp "$feed/orbo.pem" "$tmp/x86-$name/etc/apk/keys/orbo.pem"
  echo "$name on x86_64 (an error is expected):"
  if fetch "$tmp/x86-$name" x86_64 "$tmp/out-x86-$name" "$name" && ls "$tmp/out-x86-$name"/*.apk >/dev/null 2>&1; then
    echo "::error::apk offered $name to x86_64" >&2
    exit 1
  fi
done
echo "feed OK: $n packages fetched through packages.adb with orbo.pem, refused without it"
