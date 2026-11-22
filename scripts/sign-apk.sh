#!/bin/sh
# Copyright 2026 The Orbo authors
# SPDX-License-Identifier: Apache-2.0
#
# Sign the orbo*.apk files in <apk-dir> in place with the apk v3 private key
# in $APK_SIGNING_KEY, then verify each one against the matching public key.
#   sign-apk.sh <apk-dir>
#
# OpenWrt's own packages carry no signature (only the index is signed). Orbo
# signs its .apk anyway so a file downloaded from a GitHub Release installs
# with `apk add ./orbo-*.apk` once the public key is in /etc/apk/keys.
set -eu

[ $# -eq 1 ] || { echo "usage: $0 <apk-dir>" >&2; exit 2; }
dir=$1
# shellcheck source=scripts/signing-key.sh
. "$(dirname "$0")/signing-key.sh"
signing_key_load

ls "$dir"/orbo*.apk >/dev/null 2>&1 || signing_fail "no orbo*.apk in $dir"
for f in "$dir"/orbo*.apk; do
  "$APK_TOOL" adbsign --allow-untrusted --reset-signatures --sign-key "$SIGN_KEY" "$f"
  "$APK_TOOL" verify --keys-dir "$SIGN_KEYS" "$f" ||
    signing_fail "$(basename "$f"): signature does not verify"
  echo "$(basename "$f"): signed and verified"
done
