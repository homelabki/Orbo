#!/bin/sh
# Copyright 2026 The Orbo authors
# SPDX-License-Identifier: Apache-2.0
#
# CI check for the openwrt/packages submission (#76). Run right after scripts/build-apk.sh, in the
# same SDK (.cache/sdk/sdk):
#   1. makes the release source tarball (scripts/source-tarball.sh, prebuilt ui/dist inside),
#   2. turns it into net/orbo with prepare.sh and puts the tarball in the SDK's dl/ (as the
#      download step would; the build itself runs no npm and fetches nothing),
#   3. builds that feed package the way openwrt/packages would, without ORBO_ROOT,
#   4. compares its installed tree with the one package/orbo/Makefile just produced: any file
#      missing, extra or different fails the job (the two Makefiles must install the same thing).
#   test-sdk.sh
set -eu
root=$(cd "$(dirname "$0")/../.." && pwd)
sdk=$root/.cache/sdk/sdk
[ -d "$sdk/build_dir" ] || { echo "no SDK build in $sdk: run scripts/build-apk.sh first" >&2; exit 1; }
version=$(sed -n 's/^PKG_VERSION:=//p' "$root/package/orbo/Makefile")
work=$(mktemp -d)
trap 'rm -rf "$work"; rm -rf "$sdk/package/orbo"' EXIT

# The install tree of a package build: the directory holding www/orbo/index.html in build_dir.
tree() {
  f=$(find "$sdk/build_dir" -path '*ipkg*' -path '*/www/orbo/index.html' -type f | head -n 1)
  [ -n "$f" ] || { echo "no installed tree of orbo found under $sdk/build_dir" >&2; return 1; }
  dirname "$(dirname "$(dirname "$f")")"
}

repo_tree=$(tree)
cp -R "$repo_tree" "$work/repo"
rm -rf "$work/repo/CONTROL"

"$root/scripts/source-tarball.sh" "$version" "$work/src"
MAINTAINER='Orbo CI <ci@invalid>' "$root/contrib/openwrt-packages/prepare.sh" \
  "$work/src/orbo-$version.tar.xz" "$work/feed"
mkdir -p "$sdk/dl"
cp "$work/src/orbo-$version.tar.xz" "$sdk/dl/"

rm -rf "$sdk/package/orbo"
cp -R "$work/feed/net/orbo" "$sdk/package/orbo"
cd "$sdk"
make package/orbo/clean >/dev/null 2>&1 || true
make package/orbo/compile V=s -j"$(nproc)" > "$work/build.log" 2>&1 || { tail -n 80 "$work/build.log"; exit 1; }
grep -E 'npm|node_modules' "$work/build.log" && { echo "the feed build mentions npm" >&2; exit 1; }

feed_tree=$(tree)
cp -R "$feed_tree" "$work/feed-tree"
rm -rf "$work/feed-tree/CONTROL"
if ! diff -r "$work/repo" "$work/feed-tree"; then
  echo "::error::net/orbo (contrib/openwrt-packages) installs something different from package/orbo" >&2
  exit 1
fi
echo "openwrt/packages net/orbo: builds from the source tarball, installs the same $(find "$work/repo" -type f | wc -l | tr -d ' ') files as package/orbo"
