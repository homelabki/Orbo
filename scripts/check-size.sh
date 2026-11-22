#!/bin/sh
# Size budgets enforced in CI.
#   check-size.sh ui  <dist-dir> <max-gzip-kb>   total gzipped size of the UI bundle
#   check-size.sh apk <apk-dir>  <max-kb>        installed size of orbo*.apk (from its metadata)
#   check-size.sh report <apk-dir>               Markdown table for release notes
set -eu

mode=$1; dir=$2; limit=${3:-0}

gzip_total_kb() {
  find "$1" -type f ! -name '*.gz' ! -name '*.br' -print0 |
    xargs -0 -I{} sh -c 'gzip -9 -c "{}" | wc -c' |
    awk '{s+=$1} END {printf "%d", (s+1023)/1024}'
}

apk_installed_kb() {
  # .apk v3 packages carry the installed size in their metadata; fall back to file size.
  if command -v apk >/dev/null 2>&1; then
    size=$(apk adbdump "$1" 2>/dev/null | awk '/installed-size:/ {print $2; exit}')
    [ -n "${size:-}" ] && { echo $(( (size + 1023) / 1024 )); return; }
  fi
  echo $(( ($(wc -c < "$1") + 1023) / 1024 ))
}

case "$mode" in
  ui)
    kb=$(gzip_total_kb "$dir")
    echo "UI bundle: ${kb} KB gzipped (budget ${limit} KB)"
    [ "$kb" -le "$limit" ] || { echo "::error::UI bundle is ${kb} KB gzipped, over the ${limit} KB budget"; exit 1; }
    ;;
  apk)
    for f in "$dir"/orbo*.apk; do
      kb=$(apk_installed_kb "$f")
      echo "$(basename "$f"): ${kb} KB installed (budget ${limit} KB)"
      [ "$kb" -le "$limit" ] || { echo "::error::$(basename "$f") is ${kb} KB, over the ${limit} KB budget"; exit 1; }
    done
    ;;
  report)
    echo
    echo "### Package sizes"
    echo
    echo "| Package | Installed size |"
    echo "| --- | --- |"
    for f in "$dir"/orbo*.apk; do
      echo "| $(basename "$f") | $(apk_installed_kb "$f") KB |"
    done
    ;;
  *) echo "usage: $0 ui|apk|report <dir> [limit]" >&2; exit 2 ;;
esac
