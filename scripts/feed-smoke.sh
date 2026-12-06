#!/bin/sh
# Copyright 2026 The Orbo authors
# SPDX-License-Identifier: Apache-2.0
#
# CI's release-path check, without the real secret: sign the orbo*.apk files in <apk-dir> with a
# throwaway ECDSA P-256 key made here, build the feed in <feed-dir> and consume it the way a router
# does (sign-apk.sh, build-feed.sh, check-feed.sh: the scripts release.yml runs).
#   feed-smoke.sh <apk-dir> <feed-dir>
# The .apk files are signed in place: pass a copy of anything that must stay unsigned.
set -eu

[ $# -eq 2 ] || { echo "usage: $0 <apk-dir> <feed-dir>" >&2; exit 2; }
here=$(dirname "$0")
APK_SIGNING_KEY=$(openssl ecparam -name prime256v1 -genkey -noout)
# The throwaway key cannot match keys/orbo.pem: an empty pin turns that check off.
ORBO_KEY_PIN=
export APK_SIGNING_KEY ORBO_KEY_PIN
"$here/sign-apk.sh" "$1"
"$here/build-feed.sh" "$1" "$2"
"$here/check-feed.sh" "$2"
