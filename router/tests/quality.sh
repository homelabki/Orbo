#!/bin/sh
# Copyright 2026 The Orbo authors
# SPDX-License-Identifier: Apache-2.0
#
# Runs on the router (QEMU image) after `apk add orbo`, as root. Connection quality (#254): the cron
# line, a run of the sampler (pings through the WAN, samples in RAM only), `orbo.wan quality` over
# ubus, the live view (#308), off and on again. QEMU's user network may not answer ICMP, so the numbers are not checked,
# only that each minute has a sample of the uplink in use. Removal is checked by tests/integration/run.sh.
set -u

fail=0
ok() { echo "ok - $*"; }
no() { echo "not ok - $*"; fail=1; }
check() { desc=$1; shift; if "$@"; then ok "$desc"; else no "$desc"; fi; }

SAMPLER=/usr/libexec/orbo-quality
DIR=/tmp/orbo/quality
TAB=/etc/crontabs/root

check "sampler installed and executable" [ -x "$SAMPLER" ]
check "exactly one cron line for the sampler" [ "$(grep -c '/usr/libexec/orbo-quality sample' "$TAB")" = 1 ]
check "the cron line runs every minute" grep -qx '\* \* \* \* \* /usr/libexec/orbo-quality sample' "$TAB"
check "orbo.quality is on by default" [ "$(uci -q get orbo.quality.enabled)" = 1 ]

if [ -n "${ORBO_SRC:-}" ] && [ -f "$ORBO_SRC/uci-defaults/90-orbo" ]; then
	( . "$ORBO_SRC/uci-defaults/90-orbo" ) >/dev/null 2>&1
	check "90-orbo does not add a second cron line" [ "$(grep -c '/usr/libexec/orbo-quality' "$TAB")" = 1 ]
fi

# QEMU's gateway (10.0.2.2) as the only target: no request leaves the test host.
uci set orbo.quality.count=2
uci -q delete orbo.quality.target
uci add_list orbo.quality.target=10.0.2.2
uci commit orbo

# cron may be running the sampler right now: a run that finds the lock skips its minute.
run() {
	i=0
	while [ -e "$DIR/lock" ] && [ $i -lt 20 ]; do sleep 1; i=$((i + 1)); done
	"$SAMPLER" sample
}

i=0
while [ -e "$DIR/lock" ] && [ $i -lt 20 ]; do sleep 1; i=$((i + 1)); done
t0=$(date +%s)
"$SAMPLER" sample
t1=$(date +%s)
check "one run takes a few seconds (took $((t1 - t0)) s)" [ $((t1 - t0)) -le 8 ]
check "samples in RAM" [ -s "$DIR/ring.json" ]
check "RAM data is private" [ "$(ls -ld "$DIR" | cut -c1-10)" = drwx------ ]
check "no ping output left behind" sh -c "! ls $DIR/ping.* >/dev/null 2>&1"
check "lock released" [ ! -e "$DIR/lock" ]
check "nothing on flash" [ ! -e /etc/orbo/quality.json ]

out=$(ubus call orbo.wan quality)
echo "$out" | head -c 600; echo
check "quality is on" [ "$(echo "$out" | jsonfilter -e '@.enabled')" = true ]
check "one sample a minute" [ "$(echo "$out" | jsonfilter -e '@.interval')" = 60 ]
check "the uplink in use is wan" [ "$(echo "$out" | jsonfilter -e '@.uplinks[0].interface')" = wan ]
check "it pinged the configured target" [ "$(echo "$out" | jsonfilter -e '@.uplinks[0].targets[0]')" = 10.0.2.2 ]
last_t=$(echo "$out" | jsonfilter -e '@.uplinks[0].samples[*].t' | tail -n 1)
state=$(echo "$out" | jsonfilter -e '@.uplinks[0].samples[*].state' | tail -n 1)
loss=$(echo "$out" | jsonfilter -e '@.uplinks[0].samples[*].loss' | tail -n 1)
check "its sample is from this minute" [ "${last_t:-0}" -ge $((t0 - t0 % 60)) ]
check "the sample has a state ($state)" sh -c "case '$state' in up|standby|down) exit 0 ;; esac; exit 1"
check "the sample has a loss figure ($loss)" [ -n "$loss" ]

# A second run in the same minute replaces that minute's sample.
n1=$(echo "$out" | jsonfilter -e '@.uplinks[0].samples[*].t' | wc -l)
if [ $(( $(date +%s) / 60 )) = $(( t0 / 60 )) ]; then
	run
	n2=$(ubus call orbo.wan quality | jsonfilter -e '@.uplinks[0].samples[*].t' | wc -l)
	check "a second run in the same minute keeps one sample" [ "$n1" = "$n2" ]
fi

# live view (#308): a call returns the last round and starts the next one in the background.
live=$(ubus call orbo.wan qualityLive)
echo "$live"
check "live: on, a point every 2 s" [ "$(echo "$live" | jsonfilter -e '@.interval')" = 2 ]
check "live: the call does not wait for the pings" sh -c "t=\$(date +%s); ubus call orbo.wan qualityLive >/dev/null; [ \$((\$(date +%s) - t)) -le 1 ]"
i=0
while [ -e "$DIR/live.lock" ] && [ $i -lt 5 ]; do sleep 1; i=$((i + 1)); done
check "live: the round ended within 3 s" [ $i -le 3 ]
check "live: no file left behind" [ ! -e "$DIR/live.tmp" ]
live=$(ubus call orbo.wan qualityLive)
echo "$live"
check "live: a round of the uplink in use" [ "$(echo "$live" | jsonfilter -e '@.uplinks[0].interface')" = wan ]
check "live: it pinged the configured target" [ "$(echo "$live" | jsonfilter -e '@.uplinks[0].targets[0]')" = 10.0.2.2 ]
check "live: the round is recent" [ $(( $(date +%s) - $(echo "$live" | jsonfilter -e '@.t') )) -le 10 ]
check "live: a loss figure" [ -n "$(echo "$live" | jsonfilter -e '@.uplinks[0].loss')" ]
i=0
while [ -e "$DIR/live.lock" ] && [ $i -lt 5 ]; do sleep 1; i=$((i + 1)); done

# Off: nothing pinged, the samples go.
uci set orbo.quality.enabled=0
uci commit orbo
run
check "off removes the RAM samples" [ ! -e "$DIR/ring.json" ]
check "off: no uplink in the view" [ "$(ubus call orbo.wan quality | jsonfilter -e '@.enabled')" = false ]
check "off: no live view either (#308)" [ "$(ubus call orbo.wan qualityLive | jsonfilter -e '@.enabled')" = false ]

uci set orbo.quality.enabled=1
uci set orbo.quality.count=5
uci -q delete orbo.quality.target
uci commit orbo

exit $fail
