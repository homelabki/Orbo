#!/bin/sh
# Copyright 2026 The Orbo authors
# SPDX-License-Identifier: Apache-2.0
#
# Runs on the router (QEMU image) after `apk add orbo`, as root. Cable health (#393): the cron line, a run
# on the real ports, a loop told by the kernel's own message, and a port that got slow. QEMU's network cards
# have no link speed, so that part runs on a copy of the sysfs files the sampler reads, with a state that is
# a few minutes from the alert. Removal is checked by tests/integration/run.sh.
set -u

fail=0
ok() { echo "ok - $*"; }
no() { echo "not ok - $*"; fail=1; }
check() { desc=$1; shift; if "$@"; then ok "$desc"; else no "$desc"; fi; }

SAMPLER=/usr/libexec/orbo-cables
DIR=/tmp/orbo/cables
TAB=/etc/crontabs/root

health() { ubus call orbo.ports health | jsonfilter -e "$1"; }
# cron may be running the sampler right now: a run that finds the lock skips its minute.
run() {
	i=0
	while [ -e "$DIR/lock" ] && [ $i -lt 20 ]; do sleep 1; i=$((i + 1)); done
	"$SAMPLER" sample
}

check "sampler installed and executable" [ -x "$SAMPLER" ]
check "exactly one cron line, every minute" [ "$(grep -cx '\* \* \* \* \* /usr/libexec/orbo-cables sample' "$TAB")" = 1 ]

if [ -n "${ORBO_SRC:-}" ] && [ -f "$ORBO_SRC/uci-defaults/90-orbo" ]; then
	( . "$ORBO_SRC/uci-defaults/90-orbo" ) >/dev/null 2>&1
	check "90-orbo does not add a second cron line" [ "$(grep -c '/usr/libexec/orbo-cables' "$TAB")" = 1 ]
fi

run
check "state in RAM" [ -s "$DIR/state.json" ]
check "RAM data is private" [ "$(ls -ld "$DIR" | cut -c1-10)" = drwx------ ]
check "lock released" [ ! -e "$DIR/lock" ]
check "health: checked" [ "$(health '@.checked')" = true ]
dev=$(health '@.ports[0].device')
check "health lists the ports ($dev)" [ -n "$dev" ]
check "no loop on a healthy network" [ -z "$(health '@.loop.devices[0]')" ]
check "an unknown port is refused" sh -c "! ubus call orbo.ports resetHealth '{\"device\":\"nope\",\"what\":\"speed\"}' >/dev/null 2>&1"

# --- a loop: the line the bridge code prints (net/bridge/br_fdb.c), through the kernel log and logd ---

for i in 1 2 3 4 5 6 7 8 9 10 11 12; do
	echo "<4>br-lan: received packet on $dev with own address as source address (addr:52:54:00:12:34:56, vlan:0)" > /dev/kmsg
done
sleep 1
run
check "the loop is seen on $dev" [ "$(health '@.loop.devices[0]')" = "$dev" ]
check "and is in the event log" sh -c "ubus call orbo.events list '{\"type\":[\"device\"]}' | grep -q events.cable.loop"
check "STP is not turned on" [ "$(cat /sys/class/net/br-lan/bridge/stp_state)" = 0 ]

# --- the same with a real packet: one end of a veth pair in a bridge of its own, the other end sends with the
# bridge's address. Only one port is in that bridge, so nothing can go round. -------------------------------

T=/tmp/orbo-cables-test
rm -rf $T
mkdir -p $T/real
modprobe veth 2>/dev/null
if ip link add orbocb0 type bridge && ip link add orbocp0 type veth peer name orbocp1; then
	mac=02:0b:0c:0d:0e:01
	ip link set orbocp0 address $mac
	ip link set orbocp1 address $mac
	ip link set orbocp0 master orbocb0
	for i in orbocb0 orbocp0 orbocp1; do ip link set $i up; done
	ip addr add 10.99.93.1/24 dev orbocp1
	ip neigh replace 10.99.93.2 lladdr 02:0b:0c:0d:0e:02 nud permanent dev orbocp1
	echo '{ "network": { "lan": { "ports": ["orbocp0"] } } }' > $T/board.json
	real() { ORBO_BOARD_JSON=$T/board.json ORBO_CABLES_DIR=$T/real ORBO_CABLES_DB=$T/real.json ORBO_EVENTS_DIR=$T/real-events "$SAMPLER" sample; }
	real
	ping -c 15 -W 1 10.99.93.2 >/dev/null 2>&1
	sleep 1
	real
	logread | grep 'own address' | tail -n 3
	check "a real packet of the router's own that comes back is a loop" [ -n "$(jsonfilter -i $T/real/state.json -e "@.loop.ports['orbocp0']")" ]
	check "the port's link and bridge are read" [ "$(jsonfilter -i $T/real/state.json -e "@.ports['orbocp0'].speed")" = 10000 ]
	ip link del orbocp0
	ip link del orbocb0
else
	no "veth and bridge devices for the loop test"
fi

# --- a slow port, on copied sysfs files --------------------------------------------------------------

mkdir -p "$T/sys/$dev/statistics" "$T/state"
echo 1 > "$T/sys/$dev/carrier"
echo 100 > "$T/sys/$dev/speed"
echo 3 > "$T/sys/$dev/carrier_changes"
echo 100000 > "$T/sys/$dev/statistics/rx_packets"
echo 0 > "$T/sys/$dev/statistics/rx_errors"
up=$(cut -d. -f1 /proc/uptime)
cat > $T/state/state.json <<JSON
{ "up": $((up - 60)), "ports": { "$dev": { "speed": 100, "relinks": 3, "age": 900, "act": 590, "macs": {}, "told": {}, "pk": 1000, "er": 0 } },
  "own": {}, "learned": { "$dev": { "speed": 1000, "macs": {} } }, "saved": 0 }
JSON
ORBO_CABLES_SYS=$T/sys ORBO_CABLES_DIR=$T/state ORBO_CABLES_DB=$T/cables.json ORBO_EVENTS_DIR=$T/events "$SAMPLER" sample
check "a port at 100 instead of 1000 Mbps is reported" [ "$(jsonfilter -i $T/state/state.json -e "@.ports['$dev'].slow")" = true ]
check "with an event" grep -q '"events.cable.slow"' $T/events/log
check "nothing learned, nothing on flash" [ ! -e $T/cables.json ]
rm -rf $T

# --- "This speed is normal" writes the usual speeds at once -------------------------------------------

had=0; [ -e /etc/orbo/cables.json ] && had=1
check "resetHealth answers" sh -c "ubus call orbo.ports resetHealth '{\"device\":\"$dev\",\"what\":\"speed\"}' | grep -q '\"ports\"'"
check "the usual speeds are on flash" [ -s /etc/orbo/cables.json ]
check "private" [ "$(ls -l /etc/orbo/cables.json | cut -c1-10)" = -rw------- ]
[ "$had" = 1 ] || rm -f /etc/orbo/cables.json
rm -rf "$DIR"

exit $fail
