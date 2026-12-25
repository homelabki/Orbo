#!/bin/sh
# Copyright 2026 The Orbo authors
# SPDX-License-Identifier: Apache-2.0
#
# Runs on the router (QEMU image) after `apk add orbo`, as root. Data allowance (#363) on the real wan:
# package files, counting, the usage set by hand, the cut-off (nftables loaded by the real nft, LAN and
# SSH untouched, mwan3track sees the uplink offline when it could reach its targets), the ways out, a
# saved count. Removal is checked by tests/integration/run.sh.
set -u

fail=0
ok() { echo "ok - $*"; }
no() { echo "not ok - $*"; fail=1; }
check() { desc=$1; shift; if "$@"; then ok "$desc"; else no "$desc"; fi; }

S=/usr/libexec/orbo-allowance
DIR=/tmp/orbo/allowance
DB=/etc/orbo/allowance.json
TAB=/etc/crontabs/root

get() { ubus call orbo.allowance status | jsonfilter -e "@.uplinks[@.interface='wan'].$1"; }
set_wan() { ubus call orbo.allowance set "$1"; }
table() { nft list table inet orbo_allowance >/dev/null 2>&1; }
# The cron line may be running the script: it waits for the lock by itself.
tick() { "$S" tick; }

check "script installed and executable" [ -x "$S" ]
check "exactly one cron line" [ "$(grep -c "$S tick" "$TAB")" = 1 ]
check "boot and restart links" sh -c 'ls /etc/rc.d/S??orbo-allowance /etc/rc.d/K??orbo-allowance >/dev/null'
check "ntp hook installed" [ -f /etc/hotplug.d/ntp/90-orbo-allowance ]
tick
check "nothing counted by default" [ ! -e "$DB" ]
check "status lists wan without an allowance" [ "$(get enabled)" = false ]

rm -f "$DIR/synced"
( ACTION=stratum stratum=16; . /etc/hotplug.d/ntp/90-orbo-allowance )
check "ntp hook: not in sync, no mark" [ ! -e "$DIR/synced" ]
( ACTION=stratum stratum=3; . /etc/hotplug.d/ntp/90-orbo-allowance )
check "ntp hook: in sync, marked" [ -e "$DIR/synced" ]

# --- counting -------------------------------------------------------------------

out=$(set_wan '{"uplink":"wan","enabled":true,"limit_mb":1000,"reset_day":31,"cutoff":false}')
echo "$out"
check "set answers the status" [ "$(echo "$out" | jsonfilter -e "@.uplinks[@.interface='wan'].limit")" = 1000000000 ]
check "saved in its own config" [ "$(uci -q get orbo_allowance.wan.limit_mb)" = 1000 ]
check "saved on flash" [ -s "$DB" ]
before=$(get used)
gw=$(ip -4 route show default | sed -n 's/.*via \([0-9.]*\).*/\1/p' | head -n1)
ping -c 12 -s 1400 "${gw:-10.0.2.2}" >/dev/null 2>&1
tick
after=$(get used)
check "wan traffic is counted ($before to $after bytes)" [ "$after" -gt $((before + 12000)) ]
check "bad values are refused" sh -c '! ubus call orbo.allowance set "{\"uplink\":\"wan\",\"enabled\":true,\"limit_mb\":0,\"reset_day\":1}" >/dev/null 2>&1'

# --- cut-off --------------------------------------------------------------------

lan=$(uci -q get network.lan.ipaddr); lan=${lan%% *}; lan=${lan%%/*}
online=$(cat /var/run/mwan3track/wan/STATUS 2>/dev/null)
echo "mwan3track wan: ${online:-not tracked}"

set_wan '{"uplink":"wan","enabled":true,"limit_mb":1000,"reset_day":31,"cutoff":true,"correct":true,"used_mb":1000}' >/dev/null
check "at 100 %: cutting, not yet cut" [ "$(get state)" = cutting ]
i=0
while [ "$(get state)" != cut ] && [ $i -lt 14 ]; do sleep 10; tick; i=$((i + 1)); done
check "cut within about a minute" [ "$(get state)" = cut ]
check "nftables table loaded" table
nft list table inet orbo_allowance
check "no input hook in it" sh -c '! nft list table inet orbo_allowance | grep -q "hook input"'
check "the wan device is cut" sh -c 'nft list set inet orbo_allowance cut | grep -q eth1'
check "a ping through wan does not leave" sh -c "! ping -c 1 -W 2 ${gw:-10.0.2.2} >/dev/null 2>&1"
check "a request of the router does not leave" sh -c "! uclient-fetch -q -T 4 -O /dev/null http://1.1.1.1/ >/dev/null 2>&1"
check "Orbo answers on the LAN address" uclient-fetch -q -T 5 -O /dev/null "http://$lan:8888/"
if [ "$online" = online ]; then
	i=0
	while [ "$(cat /var/run/mwan3track/wan/STATUS)" = online ] && [ $i -lt 90 ]; do sleep 2; i=$((i + 1)); done
	check "mwan3track sees wan offline" [ "$(cat /var/run/mwan3track/wan/STATUS)" != online ]
fi

nft delete table inet orbo_allowance
tick
check "a removed table comes back" table

ubus call orbo.allowance lift '{"uplink":"wan","lifted":true}' >/dev/null
check "allowed until the reset" [ "$(get state)" = lifted ]
check "table gone" sh -c '! nft list table inet orbo_allowance >/dev/null 2>&1'
tick
check "stays lifted" [ "$(get state)" = lifted ]
check "pings leave again" ping -c 1 -W 3 "${gw:-10.0.2.2}"

# --- restart --------------------------------------------------------------------

/etc/init.d/orbo-allowance stop
used=$(get used)
rm -f "$DIR/state.json"
check "the count is on flash ($used bytes)" [ "$(get used)" = "$used" ]
tick
check "and goes on from there" [ "$(get used)" -ge "$used" ]
check "what was allowed stays allowed" [ "$(get state)" = lifted ]

set_wan '{"uplink":"wan","enabled":false}' >/dev/null
check "removed: nothing left on flash" [ ! -e "$DB" ]
check "removed: no allowance" [ "$(get enabled)" = false ]
uci -q delete orbo_allowance.wan
uci commit orbo_allowance

# Leave the network as it was for the next tests.
i=0
while [ "$online" = online ] && [ "$(cat /var/run/mwan3track/wan/STATUS)" != online ] && [ $i -lt 60 ]; do sleep 2; i=$((i + 1)); done

exit $fail
