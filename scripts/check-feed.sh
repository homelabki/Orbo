#!/bin/sh
# Copyright 2026 The Orbo authors
# SPDX-License-Identifier: Apache-2.0
#
# Consume a feed built by build-feed.sh the way a router does: for every package in the feed, a
# fresh apk root of its architecture (aarch64_cortex-a53 for noarch ones) that trusts
# <feed-dir>/orbo.pem resolves it by name through packages.adb with apk's solver, as `apk add`
# does, and gets the same file. A root without the key must refuse the index, and the solver of
# another architecture (x86_64) must not select the per-architecture packages (orbo-tailscale,
# #230).
# Plain `apk fetch <name>` is not enough: it ignores the architecture and takes the first package
# of that name and version in the index, while the solver skips packages of another architecture.
# `apk fetch --recursive` uses the solver, so the dependencies that come from OpenWrt's feeds
# (ca-bundle, kmod-tun, ...) are provided by empty stub packages from a second index, signed with
# a key made here and trusted only by the roots that resolve packages.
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
fetch() { # <root> <arch> <out> <name>: the feed alone, no solver
  mkdir -p "$3"
  "$apk" --root "$1" --arch "$2" --no-interactive --no-cache \
    --repository "$feed/packages.adb" fetch --output "$3" "$4"
}
resolve() { # <root> <arch> <out> <name>: what `apk add <name>` would install, stubs included
  mkdir -p "$3"
  "$apk" --root "$1" --arch "$2" --no-interactive --no-cache \
    --repository "$feed/packages.adb" --repository "$tmp/stubs/packages.adb" \
    fetch --recursive --output "$3" "$4"
}
trusting() { # <root> <arch>: a new root that trusts orbo.pem and the stub key
  newroot "$1" "$2"
  mkdir -p "$1/etc/apk/keys"
  cp "$feed/orbo.pem" "$1/etc/apk/keys/orbo.pem"
  cp "$tmp/stub-key.pub.pem" "$1/etc/apk/keys/orbo-check-stub.pem"
}

# Stubs for every dependency of the feed's packages that the feed does not provide itself.
# A versioned dependency (name>=1.2) gets a stub of that version.
"$apk" adbdump --allow-untrusted "$feed/packages.adb" > "$tmp/index.txt" ||
  { echo "::error::cannot read $feed/packages.adb" >&2; exit 1; }
listed() { # <field>: the items of that list field of every package in the index
  awk -v f="$1" '
    $1 == f":" { on = 1; next }
    on && $1 == "-" { print $2; next }
    { on = 0 }' "$tmp/index.txt"
}
{ sed -n 's/^  - name: *//p' "$tmp/index.txt"; listed provides | sed 's/[<>=~].*//'; } |
  sort -u > "$tmp/have.txt"
mkdir -p "$tmp/stubs"
if ! openssl ecparam -name prime256v1 -genkey -noout -out "$tmp/stub-key.pem" 2>/dev/null ||
  ! openssl pkey -in "$tmp/stub-key.pem" -pubout -out "$tmp/stub-key.pub.pem" 2>/dev/null; then
  echo "::error::openssl could not make the stub key" >&2; exit 1
fi
listed depends | grep -v '^!' | sort -u | while read -r dep; do
  dname=$(printf '%s\n' "$dep" | sed 's/[<>=~].*//')
  dver=$(printf '%s\n' "$dep" | sed -n 's/^[^<>=~]*[<>=~]*//p')
  grep -qxF "$dname" "$tmp/have.txt" && continue
  [ -n "$dver" ] || dver=0
  "$apk" mkpkg --info "name:$dname" --info "version:$dver" --info "arch:noarch" \
    --info "description:check-feed.sh stub" --output "$tmp/stubs/$dname-$dver.apk" ||
    { echo "::error::could not make a stub package for $dep" >&2; exit 1; }
  echo "stub: $dname-$dver"
done
# shellcheck disable=SC2046 # one argument per stub
"$apk" mkndx --allow-untrusted --sign-key "$tmp/stub-key.pem" --output "$tmp/stubs/packages.adb" \
  $(ls "$tmp/stubs"/*.apk 2>/dev/null) ||
  { echo "::error::could not index the stub packages" >&2; exit 1; }

ls "$feed"/*/*.apk >/dev/null 2>&1 || { echo "::error::no <arch>/<name>-<version>.apk in $feed" >&2; exit 1; }
n=0; perarch=
for f in "$feed"/*/*.apk; do
  arch=$(basename "$(dirname "$f")"); file=$(basename "$f")
  name=$(printf '%s\n' "$file" | sed 's/-[0-9][^-]*-r[0-9]*\.apk$//')
  rarch=$arch; [ "$arch" = noarch ] && rarch=aarch64_cortex-a53
  [ "$arch" = noarch ] || perarch="$perarch $name"
  r=$tmp/root-$n
  trusting "$r" "$rarch"
  resolve "$r" "$rarch" "$tmp/out-$n" "$name" ||
    { echo "::error::apk ($rarch) could not resolve $name from the signed feed" >&2; exit 1; }
  got=$tmp/out-$n/$file
  [ -f "$got" ] || { echo "::error::apk ($rarch) fetched no $file for $name" >&2; exit 1; }
  cmp -s "$got" "$f" || { echo "::error::$rarch: fetched $file differs from $arch/$file" >&2; exit 1; }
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
  trusting "$tmp/x86-$name" x86_64
  echo "$name on x86_64 (an error is expected):"
  if resolve "$tmp/x86-$name" x86_64 "$tmp/out-x86-$name" "$name" && ls "$tmp/out-x86-$name/$name"-*.apk >/dev/null 2>&1; then
    echo "::error::apk offered $name to x86_64" >&2
    exit 1
  fi
done
echo "feed OK: $n packages resolved through packages.adb with orbo.pem, refused without it"
