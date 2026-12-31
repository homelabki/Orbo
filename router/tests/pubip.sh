#!/bin/sh
# Copyright 2026 The Orbo authors
# SPDX-License-Identifier: Apache-2.0
#
# Runs on the router (QEMU image) after `apk add orbo`, as root. Public address (#426) against a local
# HTTPS stand-in for RIPEstat (tests/integration/pubip-server.py), never the real one. Its name leads to
# 198.51.100.10; packets for it leaving by eth1 (wan) go to one port of the server and those leaving by
# eth2 (wan2) to another, which answers with another address: the answer proves the way a request took.
# Certificate checks, the RAM-only result, a VPN-like route, two uplinks (with ip-tiny or ip-full, and
# with busybox's ip), the automatic mode and its hooks.
set -u

fail=0
ok() { echo "ok - $*"; }
no() { echo "not ok - $*"; fail=1; }
check() { desc=$1; shift; if "$@"; then ok "$desc"; else no "$desc"; fi; }

RUNNER=/usr/libexec/orbo-pubip
HOST=stat.orbo.test
SVC=198.51.100.10
P1=${ORBO_TEST_PUBIP_PORTS%% *}
P2=${ORBO_TEST_PUBIP_PORTS##* }

cp /etc/config/orbo /tmp/orbo-config.pubip-test
cp /etc/config/network /tmp/network-config.pubip-test
cp /etc/hosts /tmp/hosts.pubip-test
# Written in place: /etc/hosts keeps its inode for whoever watches it.
restore() {
	$RUNNER clean
	cat /tmp/orbo-config.pubip-test >/etc/config/orbo
	cat /tmp/network-config.pubip-test >/etc/config/network
	cat /tmp/hosts.pubip-test >/etc/hosts
	rm -f /tmp/orbo-config.pubip-test /tmp/network-config.pubip-test /tmp/hosts.pubip-test
	rm -f /etc/ssl/certs/orbo-pubip-test.crt /tmp/orbo/pubip/wan.json /tmp/orbo/pubip/wan2.json
	ip -4 route del $SVC/32 dev eth2 2>/dev/null
	ip -4 rule del priority 700 2>/dev/null
	ip -4 rule del priority 701 2>/dev/null
	nft delete table ip orbo_pubip_test 2>/dev/null
	ubus call network reload
}
trap restore EXIT

st() { ubus call orbo.pubip status; }
get() { st | jsonfilter -e "@.lines[@.interface='$1'].$2" 2>/dev/null; }
lookup() {
	ubus call orbo.pubip lookup "{\"interface\":\"$1\"}" >/dev/null || return 1
	i=0
	while [ "$(get "$1" running)" = true ] && [ $i -lt 90 ]; do sleep 1; i=$((i + 1)); done
	echo "# $1 after $i s: $(cat "/tmp/orbo/pubip/$1.json")"
}
stats() { uclient-fetch -4 -q -T 10 -O - "https://$HOST/stats" 2>/dev/null; }
asked() { stats | jsonfilter -e "@.lines[$1]"; }
# Connections to the service that left by an interface.
left() { nft list table ip orbo_pubip_test | sed -n "s/.*oifname \"$1\".*counter packets \([0-9]*\).*/\1/p"; }
clean() { [ -z "$(ip -4 rule | grep '^795:'; ip -6 rule | grep '^795:'; ip -4 route show table 795 2>/dev/null)" ]; }

# --- installation: off, nothing asked --------------------------------------------------

check "runner installed" [ -x "$RUNNER" ]
check "off by default" [ "$(st | jsonfilter -e '@.auto')" = false ]
check "the service is RIPEstat, over HTTPS" [ "$(uci -q get orbo.pubip.url)" = https://stat.ripe.net/data ]
check "no cron line" sh -c "! grep -qs orbo-pubip /etc/crontabs/root"
check "nothing looked up so far" [ ! -e /tmp/orbo/pubip ]

# --- the stand-in ------------------------------------------------------------------------

echo "$SVC $HOST" >>/etc/hosts
uci set orbo.pubip.url="https://$HOST/data"
uci commit orbo
nft -f - <<NFT
table ip orbo_pubip_test {
	chain out {
		type nat hook output priority -100;
		oifname "eth1" ip daddr $SVC tcp dport 443 counter dnat to 10.0.2.2:$P1
		oifname "eth2" ip daddr $SVC tcp dport 443 counter dnat to 10.0.3.2:$P2
	}
}
NFT
# Only for this redirect: a rewritten packet is routed again, by mwan3's mark (mwan3 only knows wan here), and
# would leave for 10.0.3.2 through eth1. Without a redirect the service's address, and so Orbo's rule, stays.
ip -4 rule add to 10.0.2.2 lookup main priority 700
ip -4 rule add to 10.0.3.2 lookup main priority 701

lookup wan
check "an unknown certificate is refused" [ "$(get wan error)" = certificate ]
check "and nothing else is kept" [ -z "$(get wan result)" ]

cp /tmp/orbo-src/pubip-test.crt /etc/ssl/certs/orbo-pubip-test.crt
lookup wan
check "address seen by the service" [ "$(get wan result.ipv4.ip)" = 203.0.113.7 ]
check "address block" [ "$(get wan result.ipv4.prefix)" = 203.0.113.0/24 ]
check "provider" [ "$(get wan result.ipv4.asn) $(get wan result.ipv4.holder)" = "64500 EXAMPLE-ONE - Example Télécom" ]
check "reverse name" [ "$(get wan result.ipv4.name)" = host.example.net ]
check "country and city" [ "$(get wan result.place.country) $(get wan result.place.city)" = "FR Lyon" ]
check "no VPN mentioned" [ -z "$(get wan result.via)" ]
check "4 questions, nothing but the address in them" [ "$(stats | tr -d ' \n')" = '{"lines":[4,0],"bad":0}' ]
check "no rule or route left" clean
check "result readable by root only" [ "$(ls -l /tmp/orbo/pubip/wan.json | cut -c1-10)" = "-rw-------" ]
check "nothing written to flash" sh -c "! grep -rqs 203.0.113.7 /etc/orbo /etc/config"

# --- the router's usual way is another one -----------------------------------------------

ip link set eth2 up
ip -4 route add $SVC/32 dev eth2
lookup wan
check "still asked through wan" [ "$(get wan result.ipv4.ip)" = 203.0.113.7 ]
check "the other way (a VPN) is mentioned" [ "$(get wan result.via)" = eth2 ]
ip -4 route del $SVC/32 dev eth2

# --- two uplinks -------------------------------------------------------------------------

uci set network.wan2=interface
uci set network.wan2.device=eth2
uci set network.wan2.proto=dhcp
uci set network.wan2.metric=20
uci commit network
ubus call network reload
i=0
until ifstatus wan2 | grep -q '"address": "10.0.3' || [ $i -ge 40 ]; do sleep 1; i=$((i + 1)); done
sleep 2
e1=$(left eth1)
e2=$(left eth2)
lookup wan2
echo "# connections: eth1 $e1 -> $(left eth1), eth2 $e2 -> $(left eth2)"
check "every connection of wan2 left by eth2" [ "$(left eth1)" = "$e1" -a "$(left eth2)" -gt "$e2" ]
[ "$(get wan2 result.ipv4.ip)" = 198.51.100.77 ] || { ip -4 rule; ip -4 route show table all | grep -v broadcast; nft list table ip orbo_pubip_test; }
check "wan2 is asked through wan2" [ "$(get wan2 result.ipv4.ip)" = 198.51.100.77 ]
check "no estimated location: the registry's country" [ "$(get wan2 result.place.country) $(get wan2 result.place.registered)" = "NL true" ]
lookup wan
check "wan still through wan" [ "$(get wan result.ipv4.ip)" = 203.0.113.7 ]
rm -f /tmp/orbo/pubip/wan2.json
ORBO_IP='busybox ip' $RUNNER run wan2
check "the same with busybox's ip" [ "$(get wan2 result.ipv4.ip)" = 198.51.100.77 ]
check "no rule or route left (two uplinks)" clean

# --- automatic mode ----------------------------------------------------------------------

busy() { ps w | grep -q '[o]rbo-pubip event'; }
hook() { ACTION=ifup INTERFACE=wan DEVICE=eth1 sh /etc/hotplug.d/iface/95-orbo-pubip; }
hook_done() {
	hook
	sleep 2
	i=0
	while busy && [ $i -lt 90 ]; do sleep 1; i=$((i + 1)); done
}

n=$(asked 0)
hook
sleep 1
if busy; then no "off: the hook starts nothing"; else ok "off: the hook starts nothing"; fi
rm -f /tmp/orbo/pubip/wan.json /tmp/orbo/pubip/wan2.json
check "turned on" [ "$(ubus call orbo.pubip configure '{"auto":true}' | jsonfilter -e '@.auto')" = true ]
i=0
until [ -n "$(get wan2 result.at)" ] || [ $i -ge 60 ]; do sleep 1; i=$((i + 1)); done
check "each line looked up" [ "$(get wan result.ipv4.ip) $(get wan2 result.ipv4.ip)" = "203.0.113.7 198.51.100.77" ]
check "once: 4 more questions for wan" [ "$(asked 0)" = $((n + 4)) ]
hook_done
check "the line comes back too soon: nothing asked" [ "$(asked 0)" = $((n + 4)) ]
old=$(($(date +%s) - 3600))
sed -i "s/\"tried\": *[0-9]*/\"tried\": $old/" /tmp/orbo/pubip/wan.json
hook_done
check "an hour later: asked again" [ "$(asked 0)" = $((n + 8)) ]
ubus call orbo.pubip configure '{"auto":false}' >/dev/null
check "turned off" [ "$(uci -q get orbo.pubip.auto)" = 0 ]
check "nothing but addresses was ever sent" [ "$(stats | jsonfilter -e '@.bad')" = 0 ]

exit $fail
