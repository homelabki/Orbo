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
#   5. compares the package scripts of the two Makefiles, which the installed tree does not show (#415).
#   test-sdk.sh
set -eu
root=$(cd "$(dirname "$0")/../.." && pwd)
sdk=$root/.cache/sdk/sdk
# A postrm that called a function only package/orbo/Makefile defined left Orbo's cron lines behind (#415).
section() { sed -n "/^define Package\/orbo\/$2\$/,/^endef\$/p" "$root/$1"; }
for s in conffiles postinst prerm postrm; do
  [ -n "$(section package/orbo/Makefile "$s")" ] || { echo "no $s in package/orbo/Makefile" >&2; exit 1; }
  if [ "$(section package/orbo/Makefile "$s")" != "$(section contrib/openwrt-packages/net/orbo/Makefile "$s")" ]; then
    echo "::error::$s differs between package/orbo/Makefile and contrib/openwrt-packages/net/orbo/Makefile: copy it" >&2
    exit 1
  fi
done

[ -d "$sdk/build_dir" ] || { echo "no SDK build in $sdk: run scripts/build-apk.sh first" >&2; exit 1; }
version=$(sed -n 's/^PKG_VERSION:=//p' "$root/package/orbo/Makefile")
work=$(mktemp -d)
trap 'rm -rf "$work"; rm -rf "$sdk/package/orbo"' EXIT

apk_tool=$sdk/staging_dir/host/bin/apk
# The files of a built .apk in <dir>: `apk extract`, or if this apk has no extract applet, the
# package's own listing (adbdump: paths, sizes and hashes of every file; build time dropped).
unpack() {
  mkdir -p "$2"
  if "$apk_tool" extract --allow-untrusted --destination "$2" "$1" >/dev/null 2>&1; then return 0; fi
  rm -rf "$2"; mkdir -p "$2"
  "$apk_tool" adbdump --allow-untrusted "$1" | sed -n '/^paths:/,$p' | grep -Ev '^ *(mtime|modified)' > "$2/listing" ||
    { echo "cannot read $1 with $apk_tool" >&2; return 1; }
  [ -s "$2/listing" ] || { echo "no paths in $1:" >&2; "$apk_tool" adbdump --allow-untrusted "$1" | head -n 40 >&2; return 1; }
}

repo_apk=$(ls "$root"/build/apk/orbo-*.apk | head -n 1)
unpack "$repo_apk" "$work/repo"

"$root/scripts/source-tarball.sh" "$version" "$work/src"
MAINTAINER='Orbo CI <ci@invalid>' "$root/contrib/openwrt-packages/prepare.sh" \
  "$work/src/orbo-$version.tar.xz" "$work/feed"
mkdir -p "$sdk/dl"
cp "$work/src/orbo-$version.tar.xz" "$sdk/dl/"

cd "$sdk"
find bin/packages -name 'orbo-*.apk' -delete 2>/dev/null || true
rm -rf "$sdk/package/orbo"
cp -R "$work/feed/net/orbo" "$sdk/package/orbo"
make package/orbo/clean >/dev/null 2>&1 || true
make package/orbo/compile V=s -j"$(nproc)" > "$work/build.log" 2>&1 || { tail -n 80 "$work/build.log"; exit 1; }
grep -E 'npm|node_modules' "$work/build.log" && { echo "the feed build mentions npm" >&2; exit 1; }

feed_apk=$(find bin/packages -name 'orbo-*.apk' | head -n 1)
[ -n "$feed_apk" ] || { echo "the feed build produced no orbo-*.apk" >&2; tail -n 40 "$work/build.log"; exit 1; }
unpack "$feed_apk" "$work/feed-tree"
if ! diff -r "$work/repo" "$work/feed-tree"; then
  echo "::error::net/orbo (contrib/openwrt-packages) installs something different from package/orbo" >&2
  exit 1
fi
echo "openwrt/packages net/orbo: builds from the source tarball and installs the same files as package/orbo ($(find "$work/repo" -type f | wc -l | tr -d ' ') compared)"
