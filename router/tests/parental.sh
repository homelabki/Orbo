#!/bin/sh
# Copyright 2026 The Orbo authors
# SPDX-License-Identifier: Apache-2.0
#
# Runs on the router (QEMU image) after `apk add orbo`, as root. Parental controls (#58):
# the fw4 include and the nftables table, pausing a fake MAC (set contains it), expiry (the
# MAC goes), schedule cron lines, firewall reload and restart keep the table and its set,
# orbo.parental over ubus staging through safe apply, events.
# Removal (table, cron lines, include) is checked by tests/integration/run.sh.
set -u

fail=0
ok() { echo "ok - $*"; }
no() { echo "not ok - $*"; fail=1; }
check() { desc=$1; shift; if "$@"; then ok "$desc"; else no "$desc"; fi; }

SYNC=/usr/libexec/orbo-parental
TAB=/etc/crontabs/root
INC=/usr/share/nftables.d/ruleset-post/90-orbo-parental.nft
MAC=02:0b:0b:00:00:01
MAC2=02:0b:0b:00:00:02

in_set() { nft list set inet orbo_parental blocked 2>/dev/null | grep -qi "$1"; }
cron_lines() { grep -c '/usr/libexec/orbo-parental sync' "$TAB" 2>/dev/null; }

# Leave the router as we found it.
cp /etc/config/orbo_parental /tmp/orbo_parental.bak 2>/dev/null
restore() {
	cp /tmp/orbo_parental.bak /etc/config/orbo_parental 2>/dev/null
	"$SYNC" sync >/dev/null 2>&1
}
trap restore EXIT

# --- installation ---------------------------------------------------------------

check "sync installed and executable" [ -x "$SYNC" ]
check "init script enabled (boot link)" sh -c 'ls /etc/rc.d/S*orbo-parental >/dev/null 2>&1'
check "fw4 include installed" [ -f "$INC" ]
check "config installed" [ -f /etc/config/orbo_parental ]
check "procd knows the reload triggers" sh -c "ubus call service list '{\"name\":\"orbo-parental\",\"verbose\":true}' | grep -q orbo_parental"
check "table inet orbo_parental loaded" nft list table inet orbo_parental
check "it hooks forward before fw4" sh -c "nft list chain inet orbo_parental forward | grep -q 'hook forward priority filter - 10'"
check "the drop rule matches the set" sh -c "nft list chain inet orbo_parental forward | grep -q 'ether saddr @blocked'"
check "fw4 check accepts the include" fw4 -q check
check "fw4 renders the include" sh -c "fw4 print | grep -q '$INC'"

# --- pause a fake MAC ------------------------------------------------------------------

now=$(date +%s)
# The schedule must not be running now (it would block the MAC on its own): put its nights three
# and four days from today, so neither tonight nor the night that ends this morning is one of them.
DAYS='sun mon tue wed thu fri sat'
dow=$(date +%w)
d1=$(( (dow + 3) % 7 )); d2=$(( (dow + 4) % 7 )); e1=$(( (dow + 4) % 7 )); e2=$(( (dow + 5) % 7 ))
day_name() { echo $DAYS | cut -d' ' -f$(($1 + 1)); }
cron_days() { if [ "$1" -lt "$2" ]; then echo "$1,$2"; else echo "$2,$1"; fi; }
start_days=$(cron_days $d1 $d2); stop_days=$(cron_days $e1 $e2)
cat >/etc/config/orbo_parental <<EOF
config group 'qemu'
	option name 'QEMU kids'
	list mac '$MAC'
	option paused '1'
	option pause_until '$((now + 75))'

config schedule 'qemu_nights'
	option group 'qemu'
	option name 'Nights'
	list day '$(day_name $d1)'
	list day '$(day_name $d2)'
	option start '21:00'
	option stop '07:30'

config device 'dev_020b0b000002'
	option mac '$MAC2'
	option paused '1'
EOF
/etc/init.d/orbo-parental reload
sleep 2

check "the paused MAC is in the set" in_set "$MAC"
check "the paused device is in the set" in_set "$MAC2"
check "RAM elements file written" grep -qi "$MAC" /tmp/orbo/parental/blocked.nft
check "schedule start line (21:00 days $start_days)" grep -qx "0 21 \\* \\* $start_days /usr/libexec/orbo-parental sync" "$TAB"
check "schedule end line (07:30 days $stop_days)" grep -qx "30 7 \\* \\* $stop_days /usr/libexec/orbo-parental sync" "$TAB"
check "a one-off line for the end of the pause" sh -c "grep '/usr/libexec/orbo-parental sync' '$TAB' | grep -q '^[0-9]* [0-9]* [0-9]* [0-9]* \* '"
check "three parental cron lines" [ "$(cron_lines)" = 3 ]
check "other cron lines kept" grep -q '/usr/libexec/orbo-traffic sample' "$TAB"

"$SYNC" sync
check "a second sync adds no line" [ "$(cron_lines)" = 3 ]

s=$(ubus call orbo.parental status)
check "status: the group is blocked by its pause" [ "$(echo "$s" | jsonfilter -e '@.groups[0].state.reason')" = pause ]
check "status: blocked MACs" sh -c "echo '$s' | jsonfilter -e '@.blocked[*]' | grep -qi '$MAC'"
check "status: three cron lines" [ "$(echo "$s" | jsonfilter -e '@.cron')" = 3 ]
check "event recorded for the pause" sh -c "ubus call orbo.events list '{\"type\":[\"device\"]}' | grep -q 'events.parental.paused'"

# --- the firewall keeps the table ------------------------------------------------------

fw4 -q reload
check "fw4 reload keeps the table" nft list table inet orbo_parental
check "fw4 reload keeps the paused MAC" in_set "$MAC"
check "fw4 reload does not duplicate the rule" [ "$(nft list chain inet orbo_parental forward | grep -c 'ether saddr @blocked')" = 1 ]
/etc/init.d/firewall restart >/dev/null 2>&1
sleep 1
check "firewall restart keeps the table" nft list table inet orbo_parental
check "firewall restart keeps the paused MAC" in_set "$MAC"
check "fw4 still runs" nft list table inet fw4

# --- expiry ------------------------------------------------------------------------------

# crond runs the sync at the minute after pause_until; wait for it (up to ~3 minutes).
i=0
while in_set "$MAC" && [ $i -lt 40 ]; do sleep 5; i=$((i + 1)); done
check "cron removed the MAC when the pause ended" sh -c "! nft list set inet orbo_parental blocked | grep -qi '$MAC'"
check "the device pause stays" in_set "$MAC2"
check "the one-off line is gone" [ "$(cron_lines)" = 2 ]
check "event recorded for the resume" sh -c "ubus call orbo.events list '{\"type\":[\"device\"]}' | grep -q 'events.parental.resumed'"

# --- the ubus API stages through safe apply -----------------------------------------------

sid=$(ubus call session create '{"timeout":300}' | jsonfilter -e '@.ubus_rpc_session')
ubus call session grant "{\"ubus_rpc_session\":\"$sid\",\"scope\":\"uci\",\"objects\":[[\"orbo_parental\",\"read\"],[\"orbo_parental\",\"write\"]]}" >/dev/null
ubus call session grant "{\"ubus_rpc_session\":\"$sid\",\"scope\":\"ubus\",\"objects\":[[\"uci\",\"*\"],[\"orbo.apply\",\"*\"]]}" >/dev/null
r=$(ubus call orbo.parental pause "{\"group\":\"qemu\",\"minutes\":30,\"ubus_rpc_session\":\"$sid\"}" 2>&1)
check "pause stages a change set ($r)" [ "$(echo "$r" | jsonfilter -e '@.state' 2>/dev/null)" = staged ]
check "nothing enforced before apply" sh -c "! nft list set inet orbo_parental blocked | grep -qi '$MAC'"
r=$(ubus call orbo.parental setGroup "{\"group\":{\"name\":\"Bad\",\"macs\":[\"zz\"]},\"ubus_rpc_session\":\"$sid\"}" 2>&1)
check "invalid input is refused" sh -c "echo '$r' | grep -q 'group.macs.0'"
ubus call orbo.apply discard "{\"ubus_rpc_session\":\"$sid\"}" >/dev/null 2>&1
ubus call session destroy "{\"ubus_rpc_session\":\"$sid\"}" >/dev/null 2>&1

# --- time zone ------------------------------------------------------------------------------

old_tz=$(uci -q get system.@system[0].timezone)
old_zn=$(uci -q get system.@system[0].zonename)
uci set system.@system[0].timezone='<+14>-14'
uci set system.@system[0].zonename='Pacific/Kiritimati'
uci commit system
"$SYNC" sync
check "status follows the time zone" [ "$(ubus call orbo.parental status | jsonfilter -e '@.timezone')" = '<+14>-14' ]
uci set system.@system[0].timezone="${old_tz:-UTC}"
if [ -n "$old_zn" ]; then uci set system.@system[0].zonename="$old_zn"; else uci -q delete system.@system[0].zonename; fi
uci commit system
"$SYNC" sync

# --- nothing configured: nothing blocked, no lines -----------------------------------------------

: >/etc/config/orbo_parental
"$SYNC" sync
check "empty config: set empty" sh -c "! nft list set inet orbo_parental blocked | grep -q elements"
check "empty config: no cron line" [ "$(cron_lines)" = 0 ]

exit $fail
