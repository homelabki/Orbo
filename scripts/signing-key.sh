# shellcheck shell=sh
# Copyright 2026 The Orbo authors
# SPDX-License-Identifier: Apache-2.0
#
# Sourced by sign-apk.sh and build-feed.sh, never run directly.
#
# signing_key_load reads the apk v3 private key (PEM, ECDSA P-256, as OpenWrt
# uses) from $APK_SIGNING_KEY into a private temp dir that is deleted on exit,
# checks it, and sets:
#   APK_TOOL   the SDK's host apk (scripts/build-apk.sh builds the SDK)
#   SIGN_KEY   private key file
#   SIGN_KEYS  directory holding only the matching public key (--keys-dir)
#   SIGN_PUB   that public key, $SIGN_KEYS/orbo.pem
#   SIGN_FPR   SHA-256 fingerprint of the public key (DER)
# The private key must match the committed keys/orbo.pem, so a wrong or rotated
# secret fails the release instead of publishing an untrusted feed.

signing_root=$(cd "$(dirname "$0")/.." && pwd)
APK_TOOL="$signing_root/.cache/sdk/sdk/staging_dir/host/bin/apk"
SIGNING_DOCS="docs/ci.md#signing-key"

signing_fail() {
  echo "::error::$*" >&2
  exit 1
}

pubkey_fpr() {
  openssl pkey -pubin -in "$1" -outform DER 2>/dev/null | sha256sum | cut -d' ' -f1
}

signing_key_load() {
  [ -n "${APK_SIGNING_KEY:-}" ] ||
    signing_fail "APK_SIGNING_KEY is not set: refusing to produce unsigned release files. See $SIGNING_DOCS."
  [ -x "$APK_TOOL" ] || signing_fail "apk host tool not found at $APK_TOOL; run scripts/build-apk.sh first"
  command -v openssl >/dev/null 2>&1 || signing_fail "openssl is required"

  SIGN_DIR=$(mktemp -d)
  trap 'rm -rf "$SIGN_DIR"' EXIT
  trap 'exit 1' INT TERM
  SIGN_KEY=$SIGN_DIR/private-key.pem
  SIGN_KEYS=$SIGN_DIR/keys
  SIGN_PUB=$SIGN_KEYS/orbo.pem
  (umask 077 && printf '%s\n' "$APK_SIGNING_KEY" > "$SIGN_KEY")
  mkdir "$SIGN_KEYS"

  openssl pkey -in "$SIGN_KEY" -pubout -out "$SIGN_PUB" 2>/dev/null ||
    signing_fail "APK_SIGNING_KEY is not a PEM private key. See $SIGNING_DOCS."
  openssl pkey -in "$SIGN_KEY" -noout -text 2>/dev/null | grep -Eq 'prime256v1|P-256' ||
    signing_fail "APK_SIGNING_KEY must be an ECDSA P-256 (prime256v1) key, like OpenWrt's. See $SIGNING_DOCS."
  SIGN_FPR=$(pubkey_fpr "$SIGN_PUB")

  # ORBO_KEY_PIN overrides the pinned public key; an empty value disables the
  # check (CI's smoke test signs with a throwaway key).
  committed=${ORBO_KEY_PIN-"$signing_root/keys/orbo.pem"}
  if [ -n "$committed" ]; then
    [ -f "$committed" ] || signing_fail "$committed is missing. See $SIGNING_DOCS."
    want=$(pubkey_fpr "$committed")
    [ -n "$want" ] || signing_fail "keys/orbo.pem is not a PEM public key"
    [ "$want" = "$SIGN_FPR" ] ||
      signing_fail "APK_SIGNING_KEY does not match keys/orbo.pem (key $SIGN_FPR, committed $want). See $SIGNING_DOCS."
  fi
  echo "signing key: ECDSA P-256, public key sha256 $SIGN_FPR"
}
