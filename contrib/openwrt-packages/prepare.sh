#!/bin/sh
# Copyright 2026 The Orbo authors
# SPDX-License-Identifier: Apache-2.0
#
# Prepares the openwrt/packages submission (#76) from a release source tarball
# (scripts/source-tarball.sh, attached to every GitHub Release as orbo-<version>.tar.xz):
#   prepare.sh <orbo-X.Y.Z.tar.xz> <out-dir>
#   MAINTAINER='Real Name <real@email>' prepare.sh ...   (openwrt/packages wants a real name and email)
# Writes <out-dir>/net/orbo/: the Makefile with PKG_VERSION, PKG_HASH (and PKG_MAINTAINER) filled
# in, files/ (the OpenWrt integration files, taken from the tarball's router/), test.sh and
# test-version.sh. Copy that directory into a checkout of openwrt/packages as net/orbo.
# Nothing is sent anywhere.
set -eu

[ $# -eq 2 ] || { echo "usage: $0 <orbo-X.Y.Z.tar.xz> <out-dir>" >&2; exit 2; }
tarball=$1; out=$2
here=$(cd "$(dirname "$0")" && pwd)
base=$(basename "$tarball")
version=${base#orbo-}; version=${version%.tar.xz}
case "$version" in
  [0-9]*.[0-9]*.[0-9]*) ;;
  *) echo "cannot read the version from $base (want orbo-X.Y.Z.tar.xz)" >&2; exit 1 ;;
esac
if command -v sha256sum >/dev/null 2>&1; then hash=$(sha256sum "$tarball" | cut -d' ' -f1)
else hash=$(shasum -a 256 "$tarball" | cut -d' ' -f1); fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
tar -xJf "$tarball" -C "$work"
src=$work/orbo-$version
[ -d "$src/router" ] && [ -f "$src/ui/dist/index.html" ] || { echo "$base is not an Orbo source tarball" >&2; exit 1; }

dst=$out/net/orbo
rm -rf "$dst"; mkdir -p "$dst/files"
sed -e "s/^PKG_VERSION:=.*/PKG_VERSION:=$version/" \
    -e "s/^PKG_HASH:=.*/PKG_HASH:=$hash/" \
    -e "s/^PKG_RELEASE:=.*/PKG_RELEASE:=${PKG_RELEASE:-1}/" \
    "$here/net/orbo/Makefile" > "$dst/Makefile"
if [ -n "${MAINTAINER:-}" ]; then
  esc=$(printf '%s' "$MAINTAINER" | sed 's/[\/&|]/\\&/g')
  sed -i.bak "s|^PKG_MAINTAINER:=.*|PKG_MAINTAINER:=$esc|" "$dst/Makefile" && rm -f "$dst/Makefile.bak"
fi
cp "$here/net/orbo/test.sh" "$here/net/orbo/test-version.sh" "$dst/"
for d in acl apk config hotplug init.d keep.d netifd nftables.d uci-defaults umdns upgrade; do
  cp -R "$src/router/$d" "$dst/files/$d"
done

echo "net/orbo for $version in $dst (PKG_HASH $hash)"
grep -q '^PKG_MAINTAINER:=FILL-AT-RELEASE' "$dst/Makefile" &&
  echo "note: PKG_MAINTAINER is still a placeholder: set MAINTAINER='Real Name <real@email>'" >&2
exit 0
