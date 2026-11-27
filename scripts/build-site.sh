#!/bin/sh
# Copyright 2026 The Orbo authors
# SPDX-License-Identifier: Apache-2.0
#
# Assemble the GitHub Pages site (#74): landing page at /, the demo UI at /demo/.
#   build-site.sh <demo-dist> <landing-dir> <out-dir>
# <landing-dir>/site holds the landing page; the logo, favicon and README screenshots are copied
# from docs/assets so the site needs nothing from another host. /feed is added by release.yml.
set -eu
demo=$1; landing=$2; out=$3
root=$(cd "$(dirname "$0")/.." && pwd)
[ -f "$demo/index.html" ] || { echo "build-site: $demo/index.html missing (npm run build:demo)" >&2; exit 1; }
rm -rf "$out"; mkdir -p "$out/demo" "$out/screenshots"
cp -R "$landing/site/." "$out/"
cp "$root/docs/assets/orbo-mark.svg" "$root/docs/assets/orbo-favicon.svg" "$out/"
cp "$root/docs/assets/screenshots/"*.png "$out/screenshots/"
cp -R "$demo/." "$out/demo/"
touch "$out/.nojekyll"
"$root/scripts/check-site.sh" "$out"
