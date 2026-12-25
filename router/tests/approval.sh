#!/bin/sh
# Copyright 2026 The Orbo authors
# SPDX-License-Identifier: Apache-2.0
#
# Runs on the router (QEMU image) after `apk add orbo`, as root. Device approval (#358), with real
# packets: a "phone" (network namespace behind a veth pair on br-lan, whose MAC changes), a second home
# network with a "NAS", and an IPv6 "Internet" on a second uplink. IPv4 Internet is the real wan.
#   1. off: an unknown device reaches the Internet
#   2. on, through safe apply: known devices keep it (also the one used to turn it on); an unknown one gets
#      DHCP, DNS, Orbo, LuCI, SSH and the other home network, but no Internet, IPv4 and IPv6
#   3. approve, revoke (a download offloaded by flow offloading stops too)
#   4. firewall reload and restart, reboot (RAM state gone): still enforced, the list not written again
#   5. list damaged, rules refused by nft: nobody loses Internet, and the status says so
#   6. off again: everybody has Internet
set -u

fail=0
ok() { echo "ok - $*"; }
no() { echo "not ok - $*"; fail=1; }
check() { desc=$1; shift; if "$@"; then ok "$desc"; else no "$desc"; fi; }
checkn() { desc=$1; shift; if "$@"; then no "$desc"; else ok "$desc"; fi; }

SRC=${ORBO_SRC:-/tmp/orbo-src}
HTTP=${ORBO_TEST_HTTP:?}
RUN=/usr/libexec/orbo-approval
LIST=/etc/orbo/approved.json
STATE=/tmp/orbo/approval
INC=/usr/share/nftables.d/ruleset-post/91-orbo-approval.nft
PHONE=oa_phone NAS=oa_nas NET6=oa_net6
KNOWN=02:0a:99:00:00:01 NEW=02:0a:99:00:00:02
W=/tmp/oa-test
mkdir -p $W/www
echo hello >$W/www/index.html

for c in network firewall orbo; do cp /etc/config/$c $W/$c.bak; done
restore() {
	[ -f $W/slow.pid ] && kill "$(cat $W/slow.pid)" 2>/dev/null
	[ -f $W/uhttpd.pid ] && kill "$(cat $W/uhttpd.pid)" 2>/dev/null
	[ -f $W/inc.bak ] && cp $W/inc.bak $INC
	for c in network firewall orbo; do cp $W/$c.bak /etc/config/$c; done
	for n in $PHONE $NAS $NET6; do ip netns del $n 2>/dev/null; done
	for d in oaph0 oanas0 oanet0; do ip link del $d 2>/dev/null; done
	ip -6 addr del 2001:db8:a::1/64 dev br-lan 2>/dev/null
	"$RUN" sync
	rm -f $LIST
	ubus call network reload
	/etc/init.d/firewall restart >/dev/null 2>&1
	rm -rf $W
	sleep 3
}
trap restore EXIT

st() { ubus call orbo.approval status | jsonfilter -e "@.$1"; }
wait_active() { i=0; while [ "$(st active)" != "$1" ] && [ $i -lt 20 ]; do sleep 1; i=$((i + 1)); done; [ "$(st active)" = "$1" ]; }
in_list() { grep -qi "$1" $LIST 2>/dev/null; }

# --- installation -----------------------------------------------------------------------------

check "script installed and executable" [ -x "$RUN" ]
check "init script enabled (boot link)" sh -c 'ls /etc/rc.d/S*orbo-approval >/dev/null 2>&1'
check "off by default" [ "$(st enabled)/$(st active)/$(st supported)" = false/false/true ]
checkn "off: no rule" sh -c "nft list chain inet orbo_approval forward 2>/dev/null | grep -q drop"
checkn "off: no list on flash" [ -e $LIST ]
check "fw4 check accepts the include" fw4 -q check

# --- the network ------------------------------------------------------------------------------------

if ! ip netns help 2>&1 | grep -q add || ! ip link help 2>&1 | grep -q veth || ! modinfo veth >/dev/null 2>&1; then
	echo "# installing ip-full and kmod-veth: $(apk add ip-full kmod-veth 2>&1 | tail -n 1)"
fi
veth() { # <ns> <router side> <ns side>
	ip netns add "$1" && ip link add "$2" type veth peer name "$3" && ip link set "$3" netns "$1" &&
		ip link set "$2" up && ip netns exec "$1" ip link set lo up && ip netns exec "$1" ip link set "$3" up
}
check "three namespaces" eval "veth $PHONE oaph0 oaph1 && veth $NAS oanas0 oanas1 && veth $NET6 oanet0 oanet1"

i=0
while name=$(uci -q get "network.@device[$i].name"); do
	[ "$name" = br-lan ] && uci add_list "network.@device[$i].ports=oaph0"
	i=$((i + 1))
done
uci batch <<-EOT
	set network.oanas=interface
	set network.oanas.proto=static
	set network.oanas.device=oanas0
	set network.oanas.ipaddr=192.168.77.1
	set network.oanas.netmask=255.255.255.0
	set network.oanet=interface
	set network.oanet.proto=static
	set network.oanet.device=oanet0
	set network.oanet.ip6addr=2001:db8:f::1/64
	set firewall.@defaults[0].flow_offloading=1
EOT
i=0
while name=$(uci -q get "firewall.@zone[$i].name"); do
	case "$name" in
	lan) uci add_list "firewall.@zone[$i].network=oanas" ;;
	wan) uci add_list "firewall.@zone[$i].network=oanet" ;;
	esac
	i=$((i + 1))
done
uci commit network
uci commit firewall
ubus call network reload
sleep 4
/etc/init.d/firewall restart >/dev/null 2>&1
sleep 2
ip -6 addr add 2001:db8:a::1/64 dev br-lan nodad 2>/dev/null
ip netns exec $NAS ip addr add 192.168.77.2/24 dev oanas1
ip netns exec $NAS ip route add default via 192.168.77.1
ip netns exec $NET6 ip addr add 2001:db8:f::2/64 dev oanet1 nodad
ip netns exec $NET6 ip -6 route add default via 2001:db8:f::1
ip netns exec $NET6 uhttpd -f -h $W/www -p '[2001:db8:f::2]:80' >/dev/null 2>&1 &
echo $! >$W/uhttpd.pid

IP4=
phone() { # <mac> <last byte>: the phone comes back with this MAC and addresses
	ip netns exec $PHONE ip link set oaph1 down
	ip netns exec $PHONE ip addr flush dev oaph1
	ip netns exec $PHONE ip link set oaph1 address "$1"
	ip netns exec $PHONE ip link set oaph1 up
	IP4=192.168.1.$2
	ip netns exec $PHONE ip addr add "$IP4/24" dev oaph1
	ip netns exec $PHONE ip addr add "2001:db8:a::$2/64" dev oaph1 nodad
	ip netns exec $PHONE ip route replace default via 192.168.1.1
	ip netns exec $PHONE ip -6 route replace default via 2001:db8:a::1
	sleep 2
	ip netns exec $PHONE ping -c 2 -W 2 192.168.1.1 >/dev/null 2>&1
}
get() { ip netns exec $PHONE uclient-fetch -q -T 4 -O /dev/null "$1" 2>/dev/null; }
net4() { get "$HTTP/__down?bytes=1000" || get "$HTTP/__down?bytes=1000"; }
net6() { get 'http://[2001:db8:f::2]/' || get 'http://[2001:db8:f::2]/'; }
evidence() {
	echo "# $*"
	nft list table inet orbo_approval 2>&1 | sed 's/^/#   /'
	ubus call orbo.approval status 2>&1 | tr -d '\n\t' | sed 's/^/#   /'; echo
	{ ip addr show br-lan; ip -6 route; ip netns exec $PHONE ip addr; ip netns exec $PHONE ip -6 route; ip -6 rule; } 2>&1 | sed 's/^/#   /'
}

# --- 1. off ------------------------------------------------------------------------------------------

phone $KNOWN 201
check "off: IPv4 Internet" net4
check "off: IPv6 Internet" net6 || evidence "no IPv6 Internet while off"

# --- 2. on, through safe apply -----------------------------------------------------------------------

sid=$(ubus call session create '{"timeout":900}' | jsonfilter -e '@.ubus_rpc_session')
ubus call session grant "{\"ubus_rpc_session\":\"$sid\",\"scope\":\"uci\",\"objects\":[[\"orbo\",\"read\"],[\"orbo\",\"write\"]]}" >/dev/null
ubus call session grant "{\"ubus_rpc_session\":\"$sid\",\"scope\":\"ubus\",\"objects\":[[\"uci\",\"*\"],[\"orbo.apply\",\"*\"]]}" >/dev/null
turn() { # true|false
	r=$(ubus call orbo.approval setEnabled "{\"enabled\":$1,\"ubus_rpc_session\":\"$sid\"}" 2>&1)
	check "setEnabled $1 stages a change ($(echo "$r" | tr -d '\n\t'))" [ "$(echo "$r" | jsonfilter -e '@.state' 2>/dev/null)" = staged ]
	ubus call orbo.apply apply "{\"timeout\":60,\"ubus_rpc_session\":\"$sid\"}" >/dev/null
	wait_active "$1"
	kept=
	for _ in 1 2 3 4 5 6 7 8 9 10; do
		kept=$(ubus call orbo.apply keep "{\"ubus_rpc_session\":\"$sid\"}" 2>/dev/null | jsonfilter -e '@.last.outcome' 2>/dev/null)
		[ "$kept" = kept ] && break
		sleep 1
	done
	check "setEnabled $1: applied and kept" [ "$kept" = kept ]
}
turn true
check "on: enforced" [ "$(st active)" = true ] || evidence "not enforced"
check "on: the home networks, not the uplinks" [ "$(ubus call orbo.approval status | jsonfilter -e '@.networks[*]' | sort | tr '\n' ' ')" = "lan oanas " ]
check "on: the phone that was there is approved" in_list $KNOWN
peer=$(awk '$1 == "192.168.1.2" { print $4 }' /proc/net/arp)
check "on: the device used to turn it on is approved ($peer)" in_list "${peer:-none}"
check "known device: IPv4 Internet" net4
check "known device: IPv6 Internet" net6

phone $NEW 202
checkn "unknown device: no IPv4 Internet" net4
checkn "unknown device: no IPv6 Internet" net6
checkn "unknown device: no ping to the Internet" ip netns exec $PHONE ping -c 2 -W 2 10.0.2.2
check "unknown device: Orbo (8888)" get http://192.168.1.1:8888/
check "unknown device: Orbo over IPv6" get 'http://[2001:db8:a::1]:8888/'
check "unknown device: LuCI (80)" get http://192.168.1.1/
check "unknown device: SSH" sh -c "ip netns exec $PHONE sh -c 'sleep 2 | nc 192.168.1.1 22' | grep -q '^SSH-'"
check "unknown device: DNS" sh -c "ip netns exec $PHONE nslookup localhost 192.168.1.1 | grep -q 127.0.0.1"
check "unknown device: DHCP" sh -c "ip netns exec $PHONE udhcpc -n -q -t 5 -T 2 -i oaph1 -s /bin/true 2>&1 | grep -q 'lease of'"
check "unknown device: the other home network" ip netns exec $PHONE ping -c 3 -W 2 192.168.77.2
waiting() { ubus call orbo.clients list | jsonfilter -e "@.clients[@.mac='$(echo "$1" | tr a-f A-F)'].waiting"; }
check "Clients: the unknown device waits" [ "$(waiting $NEW)" = true ]
check "Clients: the known one does not" [ -z "$(waiting $KNOWN)" ]

# --- 3. approve, revoke, flow offloading --------------------------------------------------------------

ubus call orbo.approval approve "{\"mac\":\"$NEW\"}" >/dev/null
check "approve: on the list" in_list $NEW
check "approve: IPv4 Internet" net4
check "approve: IPv6 Internet" net6
checkn "approve: no longer waiting" [ "$(waiting $NEW)" = true ]

ip netns exec $PHONE ucode "$SRC/tests/approval/slowget.uc" "$HTTP/__down?bytes=190000000" $W/count 2>$W/slow.err &
echo $! >$W/slow.pid
sleep 4
a=$(cat $W/count 2>/dev/null); sleep 2; b=$(cat $W/count 2>/dev/null)
check "a download runs ($a, $b) $(cat $W/slow.err)" [ "${b:-0}" -gt "${a:-0}" ]
# A flow leaves the fast path now and then (a retransmission) and comes back: look for up to 10 s.
offloaded() {
	local i=0
	while [ $i -lt 20 ]; do
		grep "src=$IP4 " /proc/net/nf_conntrack | grep -q OFFLOAD && return 0
		i=$((i + 1))
		usleep 500000 2>/dev/null || sleep 1
	done
	return 1
}
if offloaded; then
	ok "the download is offloaded"
else
	no "the download is offloaded"
	{ nft list flowtables; grep "src=$IP4 " /proc/net/nf_conntrack; } 2>&1 | sed 's/^/#   /'
fi
ubus call orbo.approval revoke "{\"mac\":\"$NEW\"}" >/dev/null
sleep 3
a=$(cat $W/count 2>/dev/null); sleep 4; b=$(cat $W/count 2>/dev/null)
check "revoke: the offloaded download stops ($a, $b)" [ "${a:-0}" -gt 0 -a "$a" = "$b" ]
kill "$(cat $W/slow.pid)" 2>/dev/null
rm -f $W/slow.pid
checkn "revoke: off the list" in_list $NEW
checkn "revoke: no IPv4 Internet" net4
checkn "revoke: no IPv6 Internet" net6
check "revoke: Orbo still answers" get http://192.168.1.1:8888/

# --- 4. firewall reload and restart, reboot --------------------------------------------------------------

rules() { nft list chain inet orbo_approval forward | grep -c drop; }
fw4 -q reload
check "fw4 reload: one rule" [ "$(rules)" = 1 ]
/etc/init.d/firewall restart >/dev/null 2>&1
sleep 2
check "firewall restart: one rule" [ "$(rules)" = 1 ]
checkn "firewall restart: still no Internet" net4

sum=$(md5sum $LIST; date -r $LIST +%s)
reboot_like() { # what a reboot leaves: flash only
	rm -rf $STATE
	nft delete table inet orbo_approval 2>/dev/null
	fw4 -q reload
	/etc/init.d/orbo-approval start
	sleep 1
}
reboot_like
check "after a reboot: enforced" [ "$(st active)" = true ]
checkn "after a reboot: no Internet" net4
"$RUN" sync
check "the list was not written again" [ "$(md5sum $LIST; date -r $LIST +%s)" = "$sum" ]
check "sysupgrade keeps the list" sh -c "sysupgrade -l | grep -qx $LIST"

# --- 5. fail safe ----------------------------------------------------------------------------------------------

cp $LIST $W/list
echo '{"v":1,"macs":{"02:0a' >$LIST
reboot_like
check "damaged list: not enforced, and said" [ "$(st enabled)/$(st active)/$(st reason)" = true/false/list ]
check "damaged list: Internet works" net4
check "damaged list: an event" sh -c "ubus call orbo.events list '{\"type\":[\"device\"]}' | grep -q events.approval.not-enforced"
rm $LIST
reboot_like
check "missing list: not enforced, and said" [ "$(st active)/$(st reason)" = false/list ]
check "missing list: Internet works" net4
ubus call orbo.approval restart >/dev/null
check "restart: enforced with what is known" [ "$(st active)" = true ]
check "restart: the phone is known" in_list $NEW
cp $W/list $LIST
"$RUN" sync
checkn "enforced again" net4

cp $INC $W/inc.bak
echo 'this is not nft' >>$INC
"$RUN" sync 2>/dev/null
check "rules refused: not enforced, and said" [ "$(st active)/$(st reason)" = false/nft ]
check "rules refused: Internet works" net4
checkn "rules refused: nothing left for fw4 to load" sh -c "ls $STATE/*.nft 2>/dev/null | grep -q ."
cp $W/inc.bak $INC
rm $W/inc.bak
"$RUN" sync
check "rules accepted again: enforced" [ "$(st active)" = true ]
checkn "rules accepted again: no Internet" net4

# --- 6. off ------------------------------------------------------------------------------------------------------

turn false
check "off again: IPv4 Internet" net4
check "off again: IPv6 Internet" net6
ubus call session destroy "{\"ubus_rpc_session\":\"$sid\"}" >/dev/null 2>&1

[ $fail = 0 ] || evidence "at the end"
exit $fail
