#!/bin/sh
# Copyright 2026 The Orbo authors
# SPDX-License-Identifier: Apache-2.0
#
# Move orbo-tailscale (#230) to a new Tailscale release: rewrite TS_VERSION, TS_SOURCE_SHA256,
# GO_VERSION and PKG_RELEASE in package/orbo-tailscale/tailscale.env and write a pull request
# body. Run by .github/workflows/tailscale-bump.yml, or by hand.
#   tailscale-bump.sh [<version>] [<pr-body-file>]
# Without <version>, the latest stable release on GitHub. Prints nothing to change and exits 0
# when the pin is already there. In GitHub Actions it also sets the step outputs version and go.
# With Go on PATH, the body lists the features the new release added or removed: profile R
# leaves new ones out, so someone decides whether TS_FEATURES needs them.
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
env=$root/package/orbo-tailscale/tailscale.env
# shellcheck source=package/orbo-tailscale/tailscale.env
. "$env"
old=$TS_VERSION
body=${2:-$root/build/tailscale-bump.md}

new=${1:-}
if [ -z "$new" ]; then
  auth=
  [ -n "${GITHUB_TOKEN:-}" ] && auth="Authorization: Bearer $GITHUB_TOKEN"
  new=$(curl -fsSL --retry 3 ${auth:+-H "$auth"} https://api.github.com/repos/tailscale/tailscale/releases/latest |
    sed -n 's/^[[:space:]]*"tag_name": *"v\([0-9][0-9.]*\)".*/\1/p' | head -n 1)
fi
case "$new" in
  [0-9]*.[0-9]*.[0-9]*) ;;
  *) echo "::error::no stable Tailscale version found (got '$new')" >&2; exit 1 ;;
esac
# Tailscale's stable releases have an even minor version; odd ones are unstable builds.
minor=$(echo "$new" | cut -d. -f2)
if [ $((minor % 2)) -ne 0 ]; then
  echo "Tailscale $new is an unstable release (odd minor version): nothing to change"
  exit 0
fi
if [ "$new" = "$old" ]; then
  echo "orbo-tailscale already builds Tailscale $old: nothing to change"
  exit 0
fi
# Only forward: a lower "latest" (a retracted release) is not followed.
if [ "$(printf '%s\n%s\n' "$old" "$new" | sort -t. -k1,1n -k2,2n -k3,3n | tail -n 1)" != "$new" ]; then
  echo "latest Tailscale release $new is older than the pinned $old: nothing to change"
  exit 0
fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fetch() { # <version> <dir>
  curl -fsSL --retry 3 "https://github.com/tailscale/tailscale/archive/refs/tags/v$1.tar.gz" -o "$tmp/v$1.tar.gz"
  mkdir -p "$2"
  tar -xzf "$tmp/v$1.tar.gz" -C "$2" --strip-components=1
}
fetch "$new" "$tmp/new"
sha=$(sha256sum "$tmp/v$new.tar.gz" | cut -d' ' -f1)
[ "$(cat "$tmp/new/VERSION.txt")" = "$new" ] || { echo "::error::v$new's VERSION.txt says $(cat "$tmp/new/VERSION.txt")" >&2; exit 1; }
gov=$(sed -n 's/^go \([0-9.]*\)$/\1/p' "$tmp/new/go.mod")
[ -n "$gov" ] || { echo "::error::no go line in v$new's go.mod" >&2; exit 1; }

sed -i.bak \
  -e "s/^TS_VERSION=.*/TS_VERSION=$new/" \
  -e "s/^TS_SOURCE_SHA256=.*/TS_SOURCE_SHA256=$sha/" \
  -e "s/^GO_VERSION=.*/GO_VERSION=$gov/" \
  -e "s/^PKG_RELEASE=.*/PKG_RELEASE=1/" "$env"
rm -f "$env.bak"

# Feature tags added or removed between the two releases.
features=
if command -v go >/dev/null 2>&1; then
  fetch "$old" "$tmp/old"
  list() { (cd "$1" && GOTOOLCHAIN=auto GOFLAGS=-mod=mod go run ./cmd/featuretags --list 2>/dev/null) | awk 'NF { sub(":", "", $1); print $1 }' | sort; }
  list "$tmp/old" > "$tmp/old.list" || true
  list "$tmp/new" > "$tmp/new.list" || true
  if [ -s "$tmp/old.list" ] && [ -s "$tmp/new.list" ]; then
    added=$(comm -13 "$tmp/old.list" "$tmp/new.list" | tr '\n' ' ')
    removed=$(comm -23 "$tmp/old.list" "$tmp/new.list" | tr '\n' ' ')
    features="- Features added in v$new: ${added:-none}. Profile R leaves them out unless they go into \`TS_FEATURES\`.
- Features removed in v$new: ${removed:-none}. A removed one still in \`TS_FEATURES\` fails the build."
  fi
fi
[ -n "$features" ] || features="- Features: compare \`go run ./cmd/featuretags --list\` of both releases (Go was not available)."

mkdir -p "$(dirname "$body")"
cat > "$body" <<EOF
orbo-tailscale (#230): Tailscale $old → **$new**.

- Release notes: https://github.com/tailscale/tailscale/releases/tag/v$new
- Changes: https://github.com/tailscale/tailscale/compare/v$old...v$new
- Source tarball sha256: \`$sha\`
- Go: $GO_VERSION → $gov
$features

CI builds and checks the packages. Once this is merged, the next Orbo release ships them (cut a patch release for a security fix).

This pull request was opened by .github/workflows/tailscale-bump.yml.
EOF
echo "orbo-tailscale: Tailscale $old -> $new (Go $gov), body in $body"
if [ -n "${GITHUB_OUTPUT:-}" ]; then
  echo "version=$new" >> "$GITHUB_OUTPUT"
  echo "go=$gov" >> "$GITHUB_OUTPUT"
fi
