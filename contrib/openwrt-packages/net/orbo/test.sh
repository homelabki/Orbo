#!/bin/sh
# openwrt/packages CI runtime test (run after `apk add` in QEMU). Orbo is a static web UI with rpcd
# ucode plugins: check that the files are in place and every plugin compiles.
case "$1" in
orbo)
	[ -s /www/orbo/index.html ] || { echo "missing /www/orbo/index.html"; exit 1; }
	[ -s /usr/share/rpcd/acl.d/orbo.json ] || { echo "missing rpcd ACL"; exit 1; }
	for f in /usr/share/rpcd/ucode/orbo-*.uc; do
		ucode -c -o /dev/null "$f" || { echo "ucode does not compile: $f"; exit 1; }
	done
	[ "$(uci -q get uhttpd.orbo)" = uhttpd ] || echo "note: uhttpd.orbo not created (uci-defaults run at boot)"
	;;
esac
exit 0
