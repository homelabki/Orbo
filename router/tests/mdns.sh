#!/bin/sh
# Copyright 2026 The Orbo authors
# SPDX-License-Identifier: Apache-2.0
#
# Runs on the router (QEMU image) after `apk add orbo`, as root.
# mdns (#317): umdns answers <hostname>.local and announces Orbo's web UI (_http._tcp 8888,
# _https._tcp 8889); /etc/init.d/orbo-mdns puts the Wi-Fi uplink in umdns's networks in bridge mode
# only, and follows hostname changes. The answer on the wire is checked from a test device on br-lan.
set -u

fail=0
ok() { echo "ok - $*"; }
no() { echo "not ok - $*"; fail=1; }
check() { desc=$1; shift; if "$@"; then ok "$desc"; else no "$desc"; fi; }

nets() { uci -q get umdns.@umdns[-1].network; }

check "umdns is installed" [ -x /usr/sbin/umdns ]
check "umdns is enabled" /etc/init.d/umdns enabled
check "umdns is running" /etc/init.d/umdns running
check "orbo-mdns is enabled" /etc/init.d/orbo-mdns enabled
check "Orbo's services file is installed" [ -s /etc/umdns/orbo.json ]
check "umdns answers on ubus" sh -c 'ubus -t 5 call umdns hosts >/dev/null'
check "umdns networks are lan (router mode)" [ "$(nets)" = lan ]

# Orbo's own announcements (`announcements` exists in recent umdns only).
if ubus -v list umdns 2>/dev/null | grep -q '"announcements"'; then
	ann=$(ubus -t 5 call umdns announcements | tr -d ' \n\t')
	echo "# $ann"
	announced() { echo "$ann" | grep -qF "\"$1\":{\"$2\":{\"port\":$3"; }
	check "announces _http._tcp on 8888" announced _http._tcp.local orbo_http 8888
	check "announces _https._tcp on 8889" announced _https._tcp.local orbo_https 8889
else
	ok "# skip announcements: this umdns has no such method (checked from the host instead)"
fi

# On the wire: a "phone" on br-lan (network namespace behind a veth pair, as in tests/vpn.uc) asks
# umdns for <hostname>.local and Orbo's services (unicast-response bit, tests/mdns/query.uc).
src=${ORBO_SRC:-/tmp/orbo-src}
NS=orbomd
if ! ip netns help 2>&1 | grep -q add || ! ip link help 2>&1 | grep -q veth || ! modinfo veth >/dev/null 2>&1; then
	echo "# installing ip-full and kmod-veth: $(apk add ip-full kmod-veth 2>&1 | tail -n 1)"
fi
ip netns del $NS 2>/dev/null; ip link del ${NS}0 2>/dev/null
if ip netns add $NS && ip link add ${NS}0 type veth peer name ${NS}1 && ip link set ${NS}1 netns $NS &&
	ip link set ${NS}0 master br-lan up && ip netns exec $NS ip link set lo up &&
	ip netns exec $NS ip addr add 192.168.1.160/24 dev ${NS}1 && ip netns exec $NS ip link set ${NS}1 up; then
	sleep 2
	host=$(cat /proc/sys/kernel/hostname)
	lhost=$(echo "$host" | tr 'A-Z' 'a-z')
	has() { echo "$1" | grep -qF "$2"; }
	ask() { ip netns exec $NS ucode "$src/tests/mdns/query.uc" 192.168.1.1 "$1" "$2" | tr -d ' '; }
	r=$(ask "$host.local" 1); echo "# A $host.local: $r"
	check "$host.local answers A 192.168.1.1" has "$r" "{\"name\":\"$lhost.local\",\"type\":\"A\",\"value\":\"192.168.1.1\"}"
	r=$(ask "$(echo "$host" | tr 'a-z' 'A-Z').LOCAL" 1); echo "# A upper case: $r"
	check "the name is case-insensitive" has "$r" '"type":"A","value":"192.168.1.1"'
	r=$(ask _http._tcp.local 12); echo "# PTR _http._tcp.local: $r"
	check "_http._tcp answers SRV 8888" has "$r" '"type":"SRV","value":8888'
	r=$(ask _https._tcp.local 12); echo "# PTR _https._tcp.local: $r"
	check "_https._tcp answers SRV 8889" has "$r" '"type":"SRV","value":8889'
else
	no "test device on br-lan (netns + veth)"
fi
ip netns del $NS 2>/dev/null; ip link del ${NS}0 2>/dev/null

# Idempotence: uci-defaults changes nothing on a second run.
before=$(uci show umdns)
( . "$src/uci-defaults/90-orbo" ) >/dev/null 2>&1
check "90-orbo leaves umdns as it is" [ "$before" = "$(uci show umdns)" ]

# Bridge mode (#232): network.relay (staged only, never committed or applied) adds wwan; back to
# router mode removes it. A network the user added is kept.
uci add_list umdns.@umdns[-1].network=guest
uci commit umdns
uci set network.relay=interface
uci set network.relay.proto=relay
/etc/init.d/orbo-mdns update
check "bridge mode: umdns networks are lan guest wwan" [ "$(nets)" = "lan guest wwan" ]
check "umdns still running after its reload" /etc/init.d/umdns running
uci set network.relay.disabled=1
/etc/init.d/orbo-mdns update
check "relay disabled: wwan removed" [ "$(nets)" = "lan guest" ]
uci revert network
uci -q del_list umdns.@umdns[-1].network=guest
uci commit umdns
/etc/init.d/orbo-mdns update
check "router mode again: lan" [ "$(nets)" = lan ]

# A missing lan is put back.
uci -q delete umdns.@umdns[-1].network
uci commit umdns
/etc/init.d/orbo-mdns update
check "lan put back" [ "$(nets)" = lan ]

# access points (#346): the role in the TXT records follows orbo.mesh.role (staged only).
txt() { grep -c "\"role=$1\"" /etc/umdns/orbo.json; }
check "TXT role=router by default" [ "$(txt router)" = 2 ]
uci -q delete orbo.mesh
uci set orbo.mesh=mesh
uci set orbo.mesh.role=ap
/etc/init.d/orbo-mdns update
check "TXT role=ap in AP mode" [ "$(txt ap)" = 2 ]
uci set orbo.mesh.role=satellite
/etc/init.d/orbo-mdns update
check "TXT role=satellite on a satellite" [ "$(txt satellite)" = 2 ]
uci set orbo.mesh.role=switch
/etc/init.d/orbo-mdns update
check "TXT role=switch on a switch (#401)" [ "$(txt switch)" = 2 ]
uci set orbo.mesh.role=satellite
/etc/init.d/orbo-mdns update
check "orbo.json is still valid JSON" sh -c 'jsonfilter -i /etc/umdns/orbo.json -e "@.orbo_http.port" | grep -qx 8888'
if ubus -v list umdns 2>/dev/null | grep -q '"announcements"'; then
	check "umdns announces the new role" sh -c 'ubus -t 5 call umdns announcements | grep -q "role=satellite"'
fi
uci revert orbo
/etc/init.d/orbo-mdns update
check "TXT role=router again" [ "$(txt router)" = 2 ]
check "same bytes as the packaged file" cmp -s /etc/umdns/orbo.json "$src/umdns/orbo.json"
check "orbo-mdns reloads on orbo changes" sh -c 'ubus call service list "{\"name\":\"orbo-mdns\",\"verbose\":true}" | grep -q "\"orbo\""'

# Hostname: the kernel hostname follows system.@system[0].hostname and umdns answers the new name.
old=$(uci -q get system.@system[0].hostname)
uci set system.@system[0].hostname=orbo-mdns-test
/etc/init.d/orbo-mdns update
check "kernel hostname follows the new name" [ "$(cat /proc/sys/kernel/hostname)" = orbo-mdns-test ]
uci revert system
/etc/init.d/orbo-mdns update
check "kernel hostname back to $old" [ "$(cat /proc/sys/kernel/hostname)" = "$old" ]
check "umdns running at the end" /etc/init.d/umdns running

exit $fail
