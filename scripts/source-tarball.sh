#!/bin/sh
# Copyright 2026 The Orbo authors
# SPDX-License-Identifier: Apache-2.0
#
# The release source tarball for the openwrt/packages feed Makefile (#76).
#   source-tarball.sh <version> <out-dir>   ->  <out-dir>/orbo-<version>.tar.xz (+ .sha256)
#
# Builds need no npm and no network: the tarball carries the prebuilt UI (ui/dist, run
# `npm run build` in ui/ first) next to the router code. Layout, under orbo-<version>/:
#   LICENSE README.md CHANGELOG.md
#   ui/dist/                 the static UI (/www/orbo)
#   router/                  ucode plugins, libraries, libexec scripts and the OpenWrt integration
#                            files (the feed copies the latter to files/, see contrib/openwrt-packages)
#   scripts/strip-ucode.sh   drops whole-line comments from the installed ucode
#   keys/orbo.pem            the release signing key, installed as /etc/apk/keys/orbo.pem (#225)
# Reproducible: sorted entries, owner 0:0, every mtime set to the last commit (SOURCE_DATE_EPOCH).
set -eu
umask 022

[ $# -eq 2 ] || { echo "usage: $0 <version> <out-dir>" >&2; exit 2; }
version=$1; out=$2
root=$(cd "$(dirname "$0")/.." && pwd)
name=orbo-$version
[ -f "$root/ui/dist/index.html" ] || { echo "ui/dist is missing: run 'npm run build' in ui/ first" >&2; exit 1; }
epoch=${SOURCE_DATE_EPOCH:-$(git -C "$root" log -1 --format=%ct 2>/dev/null || date +%s)}

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
stage=$work/$name
mkdir -p "$stage/ui" "$stage/router" "$stage/scripts" "$stage/keys"
cp "$root/LICENSE" "$root/README.md" "$stage/"
[ -f "$root/CHANGELOG.md" ] && cp "$root/CHANGELOG.md" "$stage/"
cp -R "$root/ui/dist" "$stage/ui/dist"
for d in acl apk config hotplug init.d keep.d lib libexec netifd nftables.d uci-defaults ucode umdns upgrade; do
  cp -R "$root/router/$d" "$stage/router/$d"
done
cp "$root/router/README.md" "$stage/router/"
cp "$root/scripts/strip-ucode.sh" "$stage/scripts/"
cp "$root/keys/orbo.pem" "$stage/keys/"

# Same modes everywhere, whatever the checkout's umask was.
find "$stage" -type d -exec chmod 0755 {} +
find "$stage" -type f -exec chmod 0644 {} +
chmod 0755 "$stage/scripts/strip-ucode.sh" "$stage"/router/libexec/* "$stage"/router/init.d/* \
  "$stage"/router/netifd/* "$stage"/router/uci-defaults/*
stamp=$(date -u -d "@$epoch" +%Y%m%d%H%M.%S 2>/dev/null || date -u -r "$epoch" +%Y%m%d%H%M.%S)
find "$stage" -exec touch -h -t "$stamp" {} +

mkdir -p "$out"
out=$(cd "$out" && pwd)
(cd "$work" && find "$name" | LC_ALL=C sort > "$work/list")
if tar --version 2>/dev/null | grep -q 'GNU tar'; then
  (cd "$work" && TZ=UTC tar --no-recursion --owner=0 --group=0 --numeric-owner --format=gnu \
    -cf - -T "$work/list") > "$work/$name.tar"
else
  (cd "$work" && tar --no-recursion --uid 0 --gid 0 --uname root --gname root \
    -cf - -T "$work/list") > "$work/$name.tar"
fi
xz -9e -T1 -c "$work/$name.tar" > "$out/$name.tar.xz"
if command -v sha256sum >/dev/null 2>&1; then
  (cd "$out" && sha256sum "$name.tar.xz") > "$out/$name.tar.xz.sha256"
else
  (cd "$out" && shasum -a 256 "$name.tar.xz") > "$out/$name.tar.xz.sha256"
fi
echo "$out/$name.tar.xz ($(( ($(wc -c < "$out/$name.tar.xz") + 1023) / 1024 )) KB), sha256 $(cut -d' ' -f1 "$out/$name.tar.xz.sha256")"
