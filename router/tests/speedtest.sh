#!/bin/sh
# Copyright 2026 The Orbo authors
# SPDX-License-Identifier: Apache-2.0
#
# Runs on the router (QEMU image) after `apk add orbo`, as root. Speed test (#61) against a local
# HTTP server on the host side of QEMU's user network (ORBO_TEST_HTTP, started by
# tests/integration/run.sh): nothing scheduled, start returns at once and refuses a second run,
# status follows the phases, the result lands in the RAM history with an event, cancel, an
# unreachable server, persistence off by default and on/off through orbo.speedtest configure.
# Removal (runner and RAM data gone) is checked by tests/integration/run.sh.
set -u

fail=0
ok() { echo "ok - $*"; }
no() { echo "not ok - $*"; fail=1; }
check() { desc=$1; shift; if "$@"; then ok "$desc"; else no "$desc"; fi; }

RUNNER=/usr/libexec/orbo-speedtest
DIR=/tmp/orbo/speedtest
DB=/etc/orbo/speedtest.json
HTTP=${ORBO_TEST_HTTP:-http://10.0.2.2:8080}

cp /etc/config/orbo /tmp/orbo-config.speedtest-test
restore() { cp /tmp/orbo-config.speedtest-test /etc/config/orbo; rm -f /tmp/orbo-config.speedtest-test; }
trap restore EXIT

st() { ubus call orbo.speedtest status; }
field() { jsonfilter -e "$1"; }

# wait_done: polls status until the run ends (at most 120 s); prints the phases it saw.
wait_done() {
	i=0
	phases=
	while [ $i -lt 120 ]; do
		s=$(st)
		state=$(echo "$s" | field '@.state')
		[ "$state" = running ] || break
		p=$(echo "$s" | field '@.phase')
		case " $phases " in *" $p "*) ;; *) phases="$phases $p" ;; esac
		sleep 1
		i=$((i + 1))
	done
	echo "# phases seen:$phases"
}

# --- installation: present, never scheduled --------------------------------------

check "runner installed and executable" [ -x "$RUNNER" ]
check "orbo.speedtest is on ubus" ubus list orbo.speedtest
check "nothing schedules a test (no cron line)" sh -c "! grep -qs speedtest /etc/crontabs/root"
check "nothing schedules a test (no hotplug hook)" sh -c "! grep -rqs speedtest /etc/hotplug.d"
check "orbo.speedtest section exists" [ "$(uci -q get orbo.speedtest)" = speedtest ]
check "default server is Cloudflare's speed endpoint" [ "$(uci -q get orbo.speedtest.download_url)" = 'https://speed.cloudflare.com/__down?bytes={bytes}' ]
check "persistence is off by default" [ "$(uci -q get orbo.speedtest.persist)" = 0 ]
check "no run before the user starts one" [ "$(st | field '@.state')" = idle ]
check "estimate before the first run is the limit (2 x 1000 MB)" [ "$(st | field '@.estimate.bytes')" = 2000000000 ]

# --- a run against the local server -----------------------------------------------------

uci set orbo.speedtest.download_url="$HTTP/__down?bytes={bytes}"
uci set orbo.speedtest.upload_url="$HTTP/__up"
uci set orbo.speedtest.ping_host=10.0.2.2
uci set orbo.speedtest.duration=4
uci set orbo.speedtest.limit_mb=200
uci commit orbo

t0=$(date +%s)
s=$(ubus call orbo.speedtest start)
t1=$(date +%s)
check "start returns at once ($((t1 - t0)) s)" [ $((t1 - t0)) -le 3 ]
check "start answers running" [ "$(echo "$s" | field '@.state')" = running ]
check "on the wan line" [ "$(echo "$s" | field '@.iface')" = wan ]
check "the lock is taken" [ -d "$DIR/lock" ]
check "a second concurrent start is refused" sh -c "! ubus call orbo.speedtest start >/dev/null 2>&1"
sleep 2
pid=$(jsonfilter -i "$DIR/state.json" -e '@.pid' 2>/dev/null)
check "the runner is its own process (pid $pid)" grep -q orbo-speedtest "/proc/${pid:-0}/cmdline"

wait_done
s=$(st)
echo "# status: $s"
check "the run finished (done)" [ "$(echo "$s" | field '@.state')" = 'done' ]
check "progress 100" [ "$(echo "$s" | field '@.progress')" = 100 ]
check "lock released" [ ! -d "$DIR/lock" ]

down=$(echo "$s" | field '@.last.down_bps')
up=$(echo "$s" | field '@.last.up_bps')
idle=$(echo "$s" | field '@.last.idle_ms')
grade=$(echo "$s" | field '@.last.grade')
bytes=$(echo "$s" | field '@.last.bytes')
echo "# measured: down $down bit/s, up $up bit/s, idle $idle ms, loaded $(echo "$s" | field '@.last.loaded_ms') ms, grade $grade, $bytes bytes"
check "download measured" [ "${down:-0}" -gt 1000000 ]
check "upload measured" [ "${up:-0}" -gt 1000000 ]
check "idle latency measured" [ -n "$idle" ]
ld=$(echo "$s" | field '@.last.loaded_down_ms')
lu=$(echo "$s" | field '@.last.loaded_up_ms')
check "loaded latency measured both ways" [ -n "$ld" -a -n "$lu" ]
check "bufferbloat grade A-F" sh -c "echo '$grade' | grep -qx '[ABCDF]'"
check "server recorded on the result" [ "$(echo "$s" | field '@.last.server')" = 10.0.2.2 ]
check "estimate now from the last result" [ "$(echo "$s" | field '@.estimate.basis')" = last ]

stats=$(uclient-fetch -q -O - "$HTTP/stats" 2>/dev/null)
echo "# server: $stats"
srv_down=$(echo "$stats" | field '@.down')
srv_up=$(echo "$stats" | field '@.up')
check "the server sent the downloads" [ "${srv_down:-0}" -gt 1000000 ]
check "the server received the uploads (chunked POST bodies)" [ "${srv_up:-0}" -gt 1000000 ]
check "the result counts what moved" [ "${bytes:-0}" -gt 0 -a "${bytes:-0}" -le $((${srv_down:-0} + ${srv_up:-0})) ]

check "one result in the history" [ "$(ubus call orbo.speedtest history | jsonfilter -e '@.results[*].ts' | wc -l)" = 1 ]
check "RAM state is private" [ "$(ls -ld "$DIR" | cut -c1-10)" = drwx------ ]
check "no flash file by default" [ ! -e "$DB" ]
check "an event was recorded" sh -c "ubus call orbo.events list '{\"type\":[\"system\"]}' | grep -q events.speedtest.done"
check "no upload payload left in /tmp" [ ! -e "$DIR/up.bin" ]

# --- cancel ------------------------------------------------------------------------------

# Long enough to still be running when cancelled at any VM speed: with KVM the link does several
# Gbit/s, so the 200 MB cap above ends a run in under a second. 10000 MB is the maximum.
uci set orbo.speedtest.duration=10
uci set orbo.speedtest.limit_mb=10000
uci commit orbo
ubus call orbo.speedtest start >/dev/null
sleep 3
check "still running when cancelled" [ "$(st | field '@.state')" = running ]
check "cancel answers" sh -c "ubus call orbo.speedtest cancel >/dev/null"
wait_done
check "the run ends cancelled" [ "$(st | field '@.state')" = cancelled ]
check "a cancelled run stores no result" [ "$(ubus call orbo.speedtest history | jsonfilter -e '@.results[*].ts' | wc -l)" = 1 ]
check "lock released after cancel" [ ! -d "$DIR/lock" ]

# --- unreachable server ----------------------------------------------------------------

uci set orbo.speedtest.download_url='http://10.0.2.2:1/__down?bytes={bytes}'
uci set orbo.speedtest.duration=4
uci commit orbo
ubus call orbo.speedtest start >/dev/null
wait_done
s=$(st)
check "unreachable server: failed" [ "$(echo "$s" | field '@.state')" = failed ]
check "with error unreachable" [ "$(echo "$s" | field '@.error')" = unreachable ]
check "and a warning event" sh -c "ubus call orbo.events list '{\"type\":[\"system\"]}' | grep -q events.speedtest.failed"

check "invalid line is refused" sh -c "! ubus call orbo.speedtest start '{\"iface\":\"lan\"}' >/dev/null 2>&1"

# --- settings and persistence ------------------------------------------------------------

s=$(ubus call orbo.speedtest settings)
check "settings: persist false" [ "$(echo "$s" | field '@.persist')" = false ]
check "settings: the wan line is primary" [ "$(echo "$s" | field '@.lines[0].iface')/$(echo "$s" | field '@.lines[0].primary')" = wan/true ]

ubus call orbo.speedtest configure '{"persist":true}' >/dev/null
check "configure persist=true sets the UCI option" [ "$(uci -q get orbo.speedtest.persist)" = 1 ]
check "and writes the results to flash" sh -c "jsonfilter -i $DB -e '@.results[0].down_bps' | grep -q '^[1-9]'"
check "the flash file is private" [ "$(ls -l "$DB" | cut -c1-10)" = -rw------- ]
ubus call orbo.speedtest configure '{"persist":false}' >/dev/null
check "configure persist=false sets the UCI option back" [ "$(uci -q get orbo.speedtest.persist)" = 0 ]
check "and removes the flash file" [ ! -e "$DB" ]

exit $fail
