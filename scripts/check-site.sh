#!/bin/sh
# Copyright 2026 The Orbo authors
# SPDX-License-Identifier: Apache-2.0
#
# Checks an assembled Pages site (scripts/build-site.sh, #74):
# - the landing page, the demo and every file the landing page references exist;
# - nothing is loaded from another host: no src/srcset/stylesheet/url()/@import/fetch to http(s)://
#   in any HTML, CSS or JS file (plain <a href> links to GitHub are fine: they load nothing).
#   check-site.sh <site-dir>
set -eu
site=$1
fail=0
err() { echo "check-site: $*" >&2; fail=1; }

[ -f "$site/index.html" ] || err "index.html missing"
[ -f "$site/demo/index.html" ] || err "demo/index.html missing"
[ -f "$site/.nojekyll" ] || err ".nojekyll missing"

# Local files the landing page references (src, srcset, href without a scheme or #).
for ref in $(grep -oE '(src|srcset|href)="[^"]*"' "$site/index.html" | sed -E 's/^[a-z]+="([^"]*)"$/\1/' |
  grep -vE '^(https?:|mailto:|#)' | sed 's/#.*//'); do
  case "$ref" in */) ref=${ref}index.html ;; '') continue ;; esac
  [ -e "$site/$ref" ] || err "index.html references missing file $ref"
done

# External resources (anything the browser would fetch on its own).
pattern='(src|srcset|poster|data)=["'"'"']?(https?:)?//|<link[^>]+href=["'"'"']?(https?:)?//|url\(["'"'"']?(https?:)?//|@import[^;]*(https?:)?//|fetch\(["'"'"'`]https?:'
hits=$(find "$site" -type f \( -name '*.html' -o -name '*.css' -o -name '*.js' \) -exec grep -lE "$pattern" {} + 2>/dev/null || true)
for f in $hits; do
  err "external resource in ${f#"$site"/}: $(grep -oE "$pattern" "$f" | head -n 3 | tr '\n' ' ')"
done

[ "$fail" = 0 ] && echo "check-site: ok ($(find "$site" -type f | wc -l | tr -d ' ') files)"
exit "$fail"
