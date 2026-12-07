#!/bin/sh
# Copyright 2026 The Orbo authors
# SPDX-License-Identifier: Apache-2.0
#
# Size budgets enforced in CI.
#   check-size.sh ui  <dist-dir> <max-gzip-kb>   total gzipped size of the UI bundle
#   check-size.sh apk <apk-dir>  <max-kb>        size of the orbo*.apk file (what users download)
#   check-size.sh report <apk-dir>               Markdown table for release notes (sizes in MB)
#   check-size.sh oui <file> <max-kb>            generated OUI vendor table (scripts/gen-oui.py)
set -eu

mode=$1; dir=$2; limit=${3:-0}

gzip_total_kb() {
  find "$1" -type f ! -name '*.gz' ! -name '*.br' -print0 |
    xargs -0 -I{} sh -c 'gzip -9 -c "{}" | wc -c' |
    awk '{s+=$1} END {printf "%d", (s+1023)/1024}'
}

# apk host tool: on PATH, or the one the SDK builds (scripts/build-apk.sh).
apk_tool() {
  sdk_apk="$(cd "$(dirname "$0")/.." && pwd)/.cache/sdk/sdk/staging_dir/host/bin/apk"
  if [ -x "$sdk_apk" ]; then echo "$sdk_apk"; elif command -v apk >/dev/null 2>&1; then command -v apk; fi
}

apk_installed_kb() {
  # .apk v3 packages carry the installed size in their metadata; fall back to file size.
  tool=$(apk_tool)
  if [ -n "$tool" ]; then
    size=$("$tool" adbdump --allow-untrusted "$1" 2>/dev/null | awk '/installed-size:/ {print $2; exit}')
    [ -n "${size:-}" ] && { echo $(( (size + 1023) / 1024 )); return; }
  fi
  echo "::warning::installed size unknown for $(basename "$1"), using the file size" >&2
  echo $(( ($(wc -c < "$1") + 1023) / 1024 ))
}

# KB -> "1.23 MB" (release notes, #347).
mb() { awk -v k="$1" 'BEGIN { printf "%.2f MB", k / 1024 }'; }

case "$mode" in
  ui)
    kb=$(gzip_total_kb "$dir")
    echo "UI bundle: ${kb} KB gzipped (budget ${limit} KB)"
    [ "$kb" -le "$limit" ] || { echo "::error::UI bundle is ${kb} KB gzipped, over the ${limit} KB budget"; exit 1; }
    ;;
  apk)
    ls "$dir"/orbo*.apk >/dev/null 2>&1 || { echo "::error::no orbo*.apk in $dir"; exit 1; }
    # The budget is the downloaded .apk file; the installed size is printed for information.
    for f in "$dir"/orbo*.apk; do
      kb=$(( ($(wc -c < "$f") + 1023) / 1024 ))
      echo "$(basename "$f"): ${kb} KB .apk file, $(apk_installed_kb "$f") KB installed (budget ${limit} KB for the file)"
      [ "$kb" -le "$limit" ] || { echo "::error::$(basename "$f") is ${kb} KB, over the ${limit} KB budget"; exit 1; }
    done
    ;;
  report)
    echo
    echo "### Package sizes"
    echo
    echo "| Package | Download | Installed size |"
    echo "| --- | --- | --- |"
    for f in "$dir"/orbo*.apk; do
      echo "| $(basename "$f") | $(mb "$(( ($(wc -c < "$f") + 1023) / 1024 ))") | $(mb "$(apk_installed_kb "$f")") |"
    done
    ;;
  oui)
    kb=$(( ($(wc -c < "$dir") + 1023) / 1024 ))
    echo "OUI table: ${kb} KB, $(gzip -9 -c "$dir" | wc -c | awk '{printf "%d", ($1+1023)/1024}') KB gzipped (budget ${limit} KB)"
    [ "$kb" -le "$limit" ] || { echo "::error::$(basename "$dir") is ${kb} KB, over the ${limit} KB budget"; exit 1; }
    ;;
  *) echo "usage: $0 ui|apk|report|oui <dir|file> [limit]" >&2; exit 2 ;;
esac
