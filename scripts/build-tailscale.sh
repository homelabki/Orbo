#!/bin/sh
# Copyright 2026 The Orbo authors
# SPDX-License-Identifier: Apache-2.0
#
# Build orbo-tailscale (#230): Tailscale's combined binary (tailscale + tailscaled) for the small-
# flash profile R, gzipped, in one .apk per OpenWrt architecture of package/orbo-tailscale/tailscale.env.
#   build-tailscale.sh <openwrt-version> <out-dir>
#   build-tailscale.sh --tree-only <out-dir>     binary and package tree only, no SDK (any host)
#
# - source: the release tarball of tag v$TS_VERSION, checked against TS_SOURCE_SHA256 (cached in
#   .cache/tailscale); Go modules come through the Go module proxy, checked against go.sum
# - Go: exactly $GO_VERSION (GOTOOLCHAIN=local), static (CGO_ENABLED=0), -trimpath, -s -w
# - license texts of Go, Tailscale and every linked module go into /usr/share/licenses/orbo-tailscale
# - packages: the SDK's host apk mkpkg under fakeroot, the way OpenWrt's package-pack.mk does it,
#   named <out-dir>/orbo-tailscale-<version>-<arch>.apk (unsigned: scripts/sign-apk.sh signs)
# Every package is checked after it is written (metadata, files, the binary's checksum).
set -eu
umask 022

usage() { echo "usage: $0 <openwrt-version> <out-dir> | --tree-only <out-dir>" >&2; exit 2; }
[ $# -eq 2 ] || usage
owrt=$1; out=$2
root=$(cd "$(dirname "$0")/.." && pwd)
pkg=$root/package/orbo-tailscale
# shellcheck source=package/orbo-tailscale/tailscale.env
. "$pkg/tailscale.env"
name=orbo-tailscale
version=$TS_VERSION-r$PKG_RELEASE
work=$root/build/tailscale-work
cache=$root/.cache/tailscale

die() { echo "::error::$*" >&2; exit 1; }
missing=
for t in go curl sha256sum tar gzip file; do
  command -v "$t" >/dev/null 2>&1 || missing="$missing $t"
done
[ -z "$missing" ] || die "missing host tools:$missing"

export GOTOOLCHAIN=local GOFLAGS=-mod=readonly
gov=$(go env GOVERSION)
[ "$gov" = "go$GO_VERSION" ] || die "Go $GO_VERSION is required (tailscale.env GO_VERSION), found $gov"

rm -rf "$work"
mkdir -p "$work" "$cache" "$out"
out=$(cd "$out" && pwd)

# --- source -------------------------------------------------------------------------------------
tarball=$cache/tailscale-$TS_VERSION.tar.gz
if ! echo "$TS_SOURCE_SHA256  $tarball" | sha256sum -c - >/dev/null 2>&1; then
  curl -fsSL --retry 3 "https://github.com/tailscale/tailscale/archive/refs/tags/v$TS_VERSION.tar.gz" -o "$tarball.part"
  mv "$tarball.part" "$tarball"
fi
echo "$TS_SOURCE_SHA256  $tarball" | sha256sum -c - >/dev/null ||
  die "tailscale-$TS_VERSION.tar.gz does not match TS_SOURCE_SHA256"
mkdir "$work/src"
tar -xzf "$tarball" -C "$work/src" --strip-components=1
src=$work/src
[ "$(cat "$src/VERSION.txt")" = "$TS_VERSION" ] || die "VERSION.txt in the source says $(cat "$src/VERSION.txt"), not $TS_VERSION"
modgo=$(sed -n 's/^go \([0-9.]*\)$/\1/p' "$src/go.mod")
[ "$modgo" = "$GO_VERSION" ] || die "Tailscale's go.mod asks for Go $modgo, tailscale.env says $GO_VERSION"

# --- binary -------------------------------------------------------------------------------------
cd "$src"
omit=$(GOOS='' GOARCH='' go run ./cmd/featuretags --min --add="$TS_FEATURES")
tags=ts_include_cli,$omit
echo "tags: $tags"
CGO_ENABLED=0 GOOS=linux GOARCH=$TS_GOARCH go build -trimpath -buildvcs=false -tags "$tags" \
  -ldflags "-s -w -X tailscale.com/version.longStamp=$version-orbo -X tailscale.com/version.shortStamp=$TS_VERSION" \
  -o "$work/tailscaled" ./cmd/tailscaled
case "$TS_GOARCH" in arm64) elf='ARM aarch64' ;; *) elf= ;; esac
desc=$(file -b "$work/tailscaled")
case "$desc" in "ELF 64-bit LSB executable, $elf"*statically\ linked*) ;; *) die "unexpected binary: $desc" ;; esac
bsize=$(wc -c < "$work/tailscaled" | tr -d ' ')
bsha=$(sha256sum "$work/tailscaled" | cut -d' ' -f1)

# --- package tree -------------------------------------------------------------------------------
tree=$work/tree
mkdir -p "$tree"
cp -R "$pkg/files/." "$tree/"
ln -s tailscale "$tree/usr/sbin/tailscaled"
lib=$tree/usr/lib/orbo-tailscale
mkdir -p "$lib"
gzip -9 -n -c "$work/tailscaled" > "$lib/tailscaled.gz"
echo "$bsha  tailscaled" > "$lib/tailscaled.sha256"
echo "$bsize" > "$lib/tailscaled.size"
gzkb=$(( ($(wc -c < "$lib/tailscaled.gz") + 1023) / 1024 ))
echo "tailscaled: $bsize bytes, gzipped ${gzkb} KB (budget $TS_GZ_BUDGET_KB KB), sha256 $bsha"
[ "$gzkb" -le "$TS_GZ_BUDGET_KB" ] || die "tailscaled.gz is ${gzkb} KB, over the $TS_GZ_BUDGET_KB KB budget (tailscale.env)"

# Licenses: Go (the runtime is linked in), Tailscale, and each module `go version -m` lists.
lic=$tree/usr/share/licenses/$name
copy_licenses() { # <from-dir> <to-dir>
  found=
  for f in "$1"/LICENSE* "$1"/LICENCE* "$1"/COPYING* "$1"/NOTICE* "$1"/PATENTS*; do
    [ -f "$f" ] || continue
    mkdir -p "$2"
    cp "$f" "$2/"
    found=1
  done
  [ -n "$found" ]
}
goroot=$(go env GOROOT)
copy_licenses "$goroot" "$lic/go" || [ -n "${ORBO_TS_NO_GO_LICENSE:-}" ] || die "no LICENSE in $goroot"
copy_licenses "$src" "$lic/tailscale.com" || die "no LICENSE in the Tailscale source"
deps=$(go version -m "$work/tailscaled" | awk '$1 == "dep" { print $2 "@" $3 } $1 == "=>" { print "replace " $2 "@" $3 }')
[ -n "$deps" ] || die "go version -m lists no modules"
printf '%s\n' "$deps" | grep -q '^replace ' && die "replaced modules are not handled: $(printf '%s\n' "$deps" | grep '^replace ')"
for m in $deps; do
  dir=$(go mod download -json "$m" | sed -n 's/^[[:space:]]*"Dir": "\(.*\)",$/\1/p')
  [ -n "$dir" ] || die "go mod download found no directory for $m"
  copy_licenses "$dir" "$lic/${m%@*}" || die "$m has no license file"
done
{
  echo "orbo-tailscale $version: an unofficial build of the open-source Tailscale client by Orbo"
  echo "(https://github.com/homelabki/Orbo), not a Tailscale Inc. product."
  echo
  echo "Source: https://github.com/tailscale/tailscale/archive/refs/tags/v$TS_VERSION.tar.gz"
  echo "        sha256 $TS_SOURCE_SHA256"
  echo "Go:     $gov, CGO_ENABLED=0 GOOS=linux GOARCH=$TS_GOARCH"
  echo "Build:  go build -trimpath -buildvcs=false -ldflags \"-s -w ...\" ./cmd/tailscaled"
  echo "Tags:   $tags"
  echo "Binary: sha256 $bsha"
  echo
  echo "Modules:"
  printf '  %s\n' $deps
} > "$lic/BUILD"
echo "licenses: $(find "$lic" -type f | wc -l | tr -d ' ') files for Go, Tailscale and $(printf '%s\n' $deps | wc -l | tr -d ' ') modules"

if [ "$owrt" = --tree-only ]; then
  rm -rf "$out/tree" && cp -R "$tree" "$out/tree"
  echo "tree in $out/tree"
  exit 0
fi

# --- apk ----------------------------------------------------------------------------------------
"$root/scripts/sdk-fetch.sh" "$owrt"
host=$root/.cache/sdk/sdk/staging_dir/host/bin
apk=$host/apk
[ -x "$apk" ] || die "apk host tool not found at $apk"
# The host's fakeroot (scripts/runner-prereqs.sh): the SDK's needs its preload library set up.
command -v fakeroot >/dev/null 2>&1 || die "fakeroot not found (scripts/runner-prereqs.sh install sdk)"
fakeroot=fakeroot

# What package-pack.mk adds: the file list and the conffiles with their default checksums.
meta=$tree/lib/apk/packages
mkdir -p "$meta"
(cd "$tree" && find . \( -type f -o -type l \) | sed 's|^\.||' | LC_ALL=C sort) > "$work/list"
mv "$work/list" "$meta/$name.list"
echo /etc/config/tailscale > "$meta/$name.conffiles"
echo "/etc/config/tailscale $(sha256sum "$tree/etc/config/tailscale" | cut -d' ' -f1)" > "$meta/$name.conffiles_static"

scripts=$work/scripts
mkdir -p "$scripts"
{
  echo '#!/bin/sh'
  echo '[ "${IPKG_NO_SCRIPT}" = "1" ] && exit 0'
  echo '[ -s ${IPKG_INSTROOT}/lib/functions.sh ] || exit 0'
  echo '. ${IPKG_INSTROOT}/lib/functions.sh'
  echo 'export root="${IPKG_INSTROOT}"'
  echo "export pkgname=\"$name\""
  echo 'add_group_and_user'
  echo 'default_postinst'
  sed '/^[[:space:]]*#!/d' "$pkg/postinst"
} > "$scripts/post-install"
{ echo '#!/bin/sh'; echo 'export PKG_UPGRADE=1'; sed '/^[[:space:]]*#!/d' "$scripts/post-install"; } > "$scripts/post-upgrade"
{
  echo '#!/bin/sh'
  echo '[ -s ${IPKG_INSTROOT}/lib/functions.sh ] || exit 0'
  echo '. ${IPKG_INSTROOT}/lib/functions.sh'
  echo 'export root="${IPKG_INSTROOT}"'
  echo "export pkgname=\"$name\""
  echo 'default_prerm'
} > "$scripts/pre-deinstall"
cp "$pkg/postrm" "$scripts/post-deinstall"

description="Tailscale (tailscale and tailscaled in one binary) for routers with little flash. An unofficial build of the open-source client by Orbo, not a Tailscale Inc. product: profile R of docs/research/tailscale-small.md (no SSH, Serve, Taildrop or userspace networking). The binary is stored gzipped and unpacked to /tmp, checked against its sha256, before tailscaled starts (about $((bsize / 1048576 + 1)) MB of RAM). Same /etc/config/tailscale and state as the tailscale package, which it replaces."
rm -f "$out/$name"-*.apk
for arch in $TS_ARCHES; do
  f=$out/$name-$version-$arch.apk
  "$fakeroot" -- "$apk" mkpkg \
    --info "name:$name" \
    --info "version:$version" \
    --info "description:$description" \
    --info "arch:$arch" \
    --info "license:BSD-3-Clause Apache-2.0 MIT BSD-2-Clause" \
    --info "origin:package/$name" \
    --info "url:https://github.com/homelabki/Orbo" \
    --info "maintainer:The Orbo authors <https://github.com/homelabki/Orbo>" \
    --info "provides:tailscale=$version" \
    --info "depends:kmod-tun ca-bundle" \
    --script "post-install:$scripts/post-install" \
    --script "post-upgrade:$scripts/post-upgrade" \
    --script "pre-deinstall:$scripts/pre-deinstall" \
    --script "post-deinstall:$scripts/post-deinstall" \
    --files "$tree" \
    --output "$f"
done

# --- checks -------------------------------------------------------------------------------------
for arch in $TS_ARCHES; do
  f=$out/$name-$version-$arch.apk
  dump=$("$apk" adbdump --allow-untrusted "$f")
  for want in "name: $name" "version: $version" "arch: $arch" "- tailscale=$version" "- kmod-tun" "- ca-bundle"; do
    printf '%s\n' "$dump" | grep -Fq -- "$want" || die "$(basename "$f"): metadata lacks '$want'"
  done
  x=$work/check-$arch
  mkdir -p "$x"
  "$apk" extract --allow-untrusted --destination "$x" "$f" ||
    "$fakeroot" -- "$apk" extract --allow-untrusted --destination "$x" "$f" || die "$(basename "$f"): apk extract failed"
  for p in etc/config/tailscale etc/init.d/tailscale usr/sbin/tailscale usr/libexec/orbo-tailscale-unpack \
    usr/lib/orbo-tailscale/tailscaled.gz usr/lib/orbo-tailscale/tailscaled.sha256 usr/lib/orbo-tailscale/tailscaled.size \
    lib/upgrade/keep.d/orbo-tailscale lib/apk/packages/$name.list lib/apk/packages/$name.conffiles \
    usr/share/licenses/$name/BUILD usr/share/licenses/$name/tailscale.com/LICENSE; do
    [ -e "$x/$p" ] || die "$(basename "$f"): $p missing"
  done
  [ "$(readlink "$x/usr/sbin/tailscaled")" = tailscale ] || die "$(basename "$f"): usr/sbin/tailscaled is not a symlink to tailscale"
  for p in etc/init.d/tailscale usr/sbin/tailscale usr/libexec/orbo-tailscale-unpack; do
    [ -x "$x/$p" ] || die "$(basename "$f"): $p is not executable"
  done
  [ "$(gzip -dc "$x/usr/lib/orbo-tailscale/tailscaled.gz" | sha256sum | cut -d' ' -f1)" = "$bsha" ] ||
    die "$(basename "$f"): the packaged binary does not match tailscaled.sha256"
  rm -rf "$x"
  echo "$(basename "$f"): $(( ($(wc -c < "$f") + 1023) / 1024 )) KB, checked"
done
rm -rf "$work"
ls -l "$out"
