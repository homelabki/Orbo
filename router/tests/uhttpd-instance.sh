#!/bin/sh
# Copyright 2026 The Orbo authors
# SPDX-License-Identifier: Apache-2.0
#
# Runs on the router (QEMU image) after `apk add orbo`, as root.
# ORBO_SRC points at a copy of the repository's router/ directory.
# Checks the uhttpd instance created by uci-defaults/90-orbo (#15).
set -u

fail=0
ok() { echo "ok - $*"; }
no() { echo "not ok - $*"; fail=1; }
check() { desc=$1; shift; if "$@"; then ok "$desc"; else no "$desc"; fi; }
has() { echo " $1 " | grep -qF " $2 "; }

src=${ORBO_SRC:-/tmp/orbo-src}

check "uhttpd.orbo is a uhttpd section" [ "$(uci -q get uhttpd.orbo)" = uhttpd ]
check "home is /www/orbo" [ "$(uci -q get uhttpd.orbo.home)" = /www/orbo ]
check "ubus_prefix is /ubus" [ "$(uci -q get uhttpd.orbo.ubus_prefix)" = /ubus ]
check "index_page is index.html" [ "$(uci -q get uhttpd.orbo.index_page)" = index.html ]
check "no CGI prefix" [ -z "$(uci -q get uhttpd.orbo.cgi_prefix)" ]
http=$(uci -q get uhttpd.orbo.listen_http)
https=$(uci -q get uhttpd.orbo.listen_https)
check "HTTP on 0.0.0.0:8888" has "$http" 0.0.0.0:8888
check "HTTP on [::]:8888" has "$http" '[::]:8888'
check "HTTPS on 0.0.0.0:8889" has "$https" 0.0.0.0:8889
check "HTTPS on [::]:8889" has "$https" '[::]:8889'
check "certificate exists" [ -s /etc/orbo/orbo.crt ]
check "key exists" [ -s /etc/orbo/orbo.key ]
check "key is private" [ "$(ls -l /etc/orbo/orbo.key | cut -c1-10)" = "-rw-------" ]
check "redirect_https follows orbo.main.force_https" \
	[ "$(uci -q get uhttpd.orbo.redirect_https)" = "$(uci -q get orbo.main.force_https)" ]
# #177: the removed multi-router view's CORS option is never set
check "no CORS option on the orbo instance" sh -c "! uci -q show uhttpd.orbo | grep -q _cors="

# LuCI's instance is untouched.
check "uhttpd.main still serves /www" [ "$(uci -q get uhttpd.main.home)" = /www ]
check "uhttpd.main still listens on 80" has "$(uci -q get uhttpd.main.listen_http)" 0.0.0.0:80
check "uhttpd.main has no Orbo port" sh -c "! uci -q show uhttpd.main | grep -q 888[89]"

# No firewall rule for Orbo's ports (LAN accepts input; WAN must stay closed).
check "no firewall rule mentions 8888/8889" sh -c "! uci -q show firewall | grep -q 888[89]"

# Idempotence: running the script again changes nothing and keeps the certificate.
if [ -f "$src/uci-defaults/90-orbo" ]; then
	before=$(uci show uhttpd; md5sum /etc/orbo/orbo.crt /etc/orbo/orbo.key)
	( . "$src/uci-defaults/90-orbo" )
	after=$(uci show uhttpd; md5sum /etc/orbo/orbo.crt /etc/orbo/orbo.key)
	check "90-orbo is idempotent" [ "$before" = "$after" ]

	uci set orbo.main.force_https=1
	( . "$src/uci-defaults/90-orbo" )
	check "force_https=1 sets redirect_https=1" [ "$(uci -q get uhttpd.orbo.redirect_https)" = 1 ]
	uci set orbo.main.force_https=0
	uci commit orbo
	( . "$src/uci-defaults/90-orbo" )
	check "force_https=0 sets redirect_https=0" [ "$(uci -q get uhttpd.orbo.redirect_https)" = 0 ]
	/etc/init.d/uhttpd reload
else
	no "90-orbo source not found in $src"
fi

exit $fail
