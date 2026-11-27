#!/bin/sh
# Orbo installs no binary that reports a version (static UI, ucode plugins, shell helpers).
case "$1" in
orbo) exit 0 ;;
esac
exit 1
