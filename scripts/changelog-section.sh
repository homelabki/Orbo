#!/bin/sh
# Copyright 2026 The Orbo authors
# SPDX-License-Identifier: Apache-2.0
#
# Prints the body of the CHANGELOG.md section for one version (without its
# "## X.Y.Z (date)" heading). Fails when the section is missing.
#   changelog-section.sh <X.Y.Z> [<changelog>]
set -eu

[ $# -ge 1 ] || { echo "usage: $0 <X.Y.Z> [<changelog>]" >&2; exit 2; }
version=$1; file=${2:-CHANGELOG.md}
[ -f "$file" ] || { echo "$0: $file not found" >&2; exit 1; }

# $(...) drops trailing blank lines; the second awk drops leading ones.
body=$(awk -v v="$version" '
  /^## / {
    if (found) exit
    h = $0; sub(/^## +/, "", h); sub(/[ \t].*$/, "", h)
    if (h == v || h == "[" v "]") { found = 1; next }
  }
  found { print }
  END { if (!found) exit 3 }
' "$file") || { echo "$0: no section for $version in $file" >&2; exit 1; }
printf '%s\n' "$body" | awk 'NF { started = 1 } started'
