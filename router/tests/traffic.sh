#!/bin/sh
# Copyright 2026 The Orbo authors
# SPDX-License-Identifier: Apache-2.0
#
# Runs on the router (QEMU image) after `apk add orbo`, as root. Traffic counters (#41):
# the cron line, sampling by cron, the nftables counters, series and summary over ubus,
# persistence off by default and on/off through orbo.traffic configure.
# Removal (the cron line and the nft table go away) is checked by tests/integration/run.sh.
set -u

fail=0
ok() { echo "ok - $*"; }
no() { echo "not ok - $*"; fail=1; }
check() { desc=$1; shift; if "$@"; then ok "$desc"; else no "$desc"; fi; }

SAMPLER=/usr/libexec/orbo-traffic
DIR=/tmp/orbo/traffic
TAB=/etc/crontabs/root

# --- installation ---------------------------------------------------------------

check "sampler installed and executable" [ -x "$SAMPLER" ]
check "exactly one cron line for the sampler" [ "$(grep -c '/usr/libexec/orbo-traffic sample' "$TAB")" = 1 ]
check "the cron line runs every minute" grep -qx '\* \* \* \* \* /usr/libexec/orbo-traffic sample' "$TAB"
check "crond is running" pidof crond
check "orbo.traffic section exists" [ "$(uci -q get orbo.traffic)" = traffic ]
check "persistence is off by default" [ "$(uci -q get orbo.traffic.persist)" = 0 ]
check "no traffic file on flash by default" [ ! -e /etc/orbo/traffic.json ]

if [ -n "${ORBO_SRC:-}" ] && [ -f "$ORBO_SRC/uci-defaults/90-orbo" ]; then
	( . "$ORBO_SRC/uci-defaults/90-orbo" ) >/dev/null 2>&1
	check "90-orbo does not add a second cron line" [ "$(grep -c '/usr/libexec/orbo-traffic' "$TAB")" = 1 ]
fi

# --- cron samples on its own ---------------------------------------------------------

i=0
while [ ! -s "$DIR/state.json" ] && [ $i -lt 26 ]; do sleep 5; i=$((i + 1)); done
check "cron ran the sampler (state in $DIR)" [ -s "$DIR/state.json" ]
check "RAM state is private" [ "$(ls -ld "$DIR" | cut -c1-10)" = drwx------ ]

check "nft table inet orbo is loaded" nft list table inet orbo
check "it hooks forward" sh -c "nft list chain inet orbo forward | grep -q 'hook forward'"
check "the WAN set holds the WAN device" sh -c "nft list set inet orbo wan | grep -q \"$(ifstatus wan | jsonfilter -e '@.l3_device')\""

# --- sampling produces series ------------------------------------------------------

# Forwarded traffic needs a LAN client, which the VM has not. The same counting statement on the
# router's own output proves nft accepts it and keeps per-address counters.
nft add chain inet orbo selftest '{ type filter hook output priority 0; policy accept; }'
nft add rule inet orbo selftest oifname @wan update @up4 '{ ip saddr counter }'
gw=$(ifstatus wan | jsonfilter -e '@.route[@.target="0.0.0.0"].nexthop' | head -n1)
wanip=$(ifstatus wan | jsonfilter -e '@["ipv4-address"][0].address')

# One run, after any run cron started has finished (a busy lock makes a run do nothing).
sample() {
	n=0
	while [ -d "$DIR/lock" ] && [ $n -lt 30 ]; do sleep 1; n=$((n + 1)); done
	"$SAMPLER" sample
}

sample
sleep 2
ping -c 12 -s 1400 "${gw:-10.0.2.2}" >/dev/null 2>&1	# ~17 kB each way
sleep 1
sample

check "per-address counters in the nft set" sh -c "nft -j list set inet orbo up4 | jsonfilter -e '@.nftables[*].set.elem[*].elem.counter.bytes' | grep -q '^[1-9]'"

sum() { awk '{ s += $1 } END { print s + 0 }'; }

wan_down=$(ubus call orbo.traffic series '{"scope":"interface","id":"wan","range":"1h"}' | jsonfilter -e '@.down[*]' | sum)
wan_up=$(ubus call orbo.traffic series '{"scope":"interface","id":"wan","range":"1h"}' | jsonfilter -e '@.up[*]' | sum)
check "WAN series has download ($wan_down bytes)" [ "$wan_down" -gt 12000 ]
check "WAN series has upload ($wan_up bytes)" [ "$wan_up" -gt 12000 ]
total=$(ubus call orbo.traffic series '{"range":"24h"}' | jsonfilter -e '@.up[*]' | sum)
check "total series (24 h, hourly) has the upload" [ "$total" -ge "$wan_up" ]
check "the 1 h series has 60 points" [ "$(ubus call orbo.traffic series '{"scope":"interface","id":"wan","range":"1h"}' | jsonfilter -e '@.down[*]' | wc -l)" = 60 ]
check "the 30 day series has 30 points" [ "$(ubus call orbo.traffic series '{"range":"30d"}' | jsonfilter -e '@.down[*]' | wc -l)" = 30 ]

summary=$(ubus call orbo.traffic summary '{"limit":0}')
check "summary source is nft" [ "$(echo "$summary" | jsonfilter -e '@.source')" = nft ]
check "summary lists the wan interface as WAN" [ "$(echo "$summary" | jsonfilter -e '@.interfaces[@.name="wan"].role')" = wan ]
self_up=$(echo "$summary" | jsonfilter -e "@.clients[@.ip=\"$wanip\"].day.up")
check "summary counts the self-test client $wanip (${self_up:-none} bytes up)" [ "${self_up:-0}" -gt 12000 ]
check "invalid series query is refused" sh -c "! ubus call orbo.traffic series '{\"scope\":\"interface\"}' >/dev/null 2>&1"

nft delete chain inet orbo selftest

# --- settings and persistence ------------------------------------------------------

s=$(ubus call orbo.traffic settings)
check "settings: persist false" [ "$(echo "$s" | jsonfilter -e '@.persist')" = false ]
check "settings: cron line seen" [ "$(echo "$s" | jsonfilter -e '@.cron')" = true ]
check "settings: nlbwmon not installed" [ "$(echo "$s" | jsonfilter -e '@.nlbwmon')" = false ]

ubus call orbo.traffic configure '{"persist":true}' >/dev/null
check "configure persist=true sets the UCI option" [ "$(uci -q get orbo.traffic.persist)" = 1 ]
check "and writes the history to flash once" [ -s /etc/orbo/traffic.json ]
m1=$(date -r /etc/orbo/traffic.json +%s)
sleep 1
ubus call orbo.traffic configure '{"persist":true}' >/dev/null
sample
check "no second write within the hour" [ "$(date -r /etc/orbo/traffic.json +%s)" = "$m1" ]
check "the flash file is private" [ "$(ls -l /etc/orbo/traffic.json | cut -c1-10)" = -rw------- ]

ubus call orbo.traffic configure '{"persist":false}' >/dev/null
check "configure persist=false sets the UCI option back" [ "$(uci -q get orbo.traffic.persist)" = 0 ]
check "and removes the flash file" [ ! -e /etc/orbo/traffic.json ]

# --- CPU cost of one run (for the log; the RBS350 measurement is #69) -------------------

start=$(date +%s%N 2>/dev/null)
for i in 1 2 3 4 5; do sample; done
end=$(date +%s%N 2>/dev/null)
case "$start$end" in
	*N*|'') echo "# 5 sampler runs (no ns clock)" ;;
	*) echo "# 5 sampler runs: $(( (end - start) / 5000000 )) ms each, wall clock, QEMU TCG" ;;
esac

exit $fail
