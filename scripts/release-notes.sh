#!/bin/sh
# Copyright 2026 The Orbo authors
# SPDX-License-Identifier: Apache-2.0
#
# Markdown appended to the GitHub Release notes: installed sizes, checksums,
# signing key fingerprint. Writes <apk-dir>/SHA256SUMS as well.
#   release-notes.sh <apk-dir> [<feed-dir>]
#
# Everything after the marker line is replaced on a re-run (see release.yml).
set -eu

[ $# -ge 1 ] || { echo "usage: $0 <apk-dir> [<feed-dir>]" >&2; exit 2; }
dir=$1; feed=${2:-}
scripts=$(cd "$(dirname "$0")" && pwd)

(cd "$dir" && sha256sum -- orbo*.apk > SHA256SUMS)

echo "<!-- orbo-release-assets -->"
"$scripts/check-size.sh" report "$dir"
echo
echo "### Checksums (SHA256SUMS)"
echo
echo '```'
cat "$dir/SHA256SUMS"
echo '```'
if [ -n "$feed" ] && [ -f "$feed/orbo.pem.sha256" ]; then
  echo
  echo "### Signing key"
  echo
  echo "Packages and the feed index are signed with the key whose public part is \`keys/orbo.pem\` in the repository (also served as \`feed/orbo.pem\`), SHA-256 of the DER public key:"
  echo
  echo '```'
  cut -d' ' -f1 "$feed/orbo.pem.sha256"
  echo '```'
  echo
  echo "Install from the feed: see [docs/install.md](https://github.com/${GITHUB_REPOSITORY:-homelabki/Orbo}/blob/main/docs/install.md)."
fi
