#!/bin/sh
# Copyright 2026 The Orbo authors
# SPDX-License-Identifier: Apache-2.0
#
# Runs on the router (QEMU image) after `apk add orbo`, as root. Speed test (#61) against a local
# HTTP server on the host side of QEMU's user network (ORBO_TEST_HTTP, started by
# tests/integration/run.sh): nothing scheduled by default, start returns at once and refuses a second run,
# status follows the phases, the result lands in the RAM history with an event, cancel, an
# unreachable server, persistence off by default and on/off through orbo.speedtest configure.
# Then the scheduled tests (#397): crontab line, a run by hand and one by crond, the verdict, off again.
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
cp /etc/config/network /tmp/network-config.speedtest-test
restore() {
	cp /tmp/orbo-config.speedtest-test /etc/config/orbo
	rm -f /tmp/orbo-config.speedtest-test
	if [ -e /tmp/speedtest-two-lines ]; then
		cat /tmp/network-config.speedtest-test >/etc/config/network
		nft delete table ip orbo_speedtest_test 2>/dev/null
		uci -q delete dhcp.orbo_speedtest_test
		uci commit dhcp
		/etc/init.d/dnsmasq restart
		ubus call network reload
	fi
	rm -f /tmp/network-config.speedtest-test /tmp/speedtest-two-lines
}
trap restore EXIT

st() { ubus call orbo.speedtest status; }
field() { jsonfilter -e "$1"; }

# wait_done: polls status until the run ends (at most 120 s); prints the phases it saw.
# The runner writes the state, then the event: a fast reader may come in between.
has_event() {
	for _ in 1 2 3 4 5 6 7 8 9 10; do
		ubus call orbo.events list '{"type":["system"]}' | grep -q "$1" && return 0
		sleep 1
	done
	return 1
}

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
check "scheduled tests: off by default, no cron line" sh -c "! grep -qs orbo-speedsched /etc/crontabs/root"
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
check "an event was recorded" has_event events.speedtest.done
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
check "and a warning event" has_event events.speedtest.failed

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

# --- scheduled tests (#397) ----------------------------------------------------------------

SCHED=/usr/libexec/orbo-speedsched
TAB=/etc/crontabs/root
SDB=/etc/orbo/speedsched.json
line() { ubus call orbo.speedtest schedule | jsonfilter -e "@.lines[@.iface='wan'].$1"; }
results() { ubus call orbo.speedtest history '{"limit":30}' | jsonfilter -e '@.results[*].ts' | wc -l; }
# schedule <enabled> <time> <kbit/s promised>
schedule() {
	ubus call orbo.speedtest setSchedule "{\"enabled\":$1,\"frequency\":\"daily\",\"day\":\"sun\",\"time\":\"$2\",\"lines\":[{\"iface\":\"wan\",\"enabled\":true,\"down_kbit\":$3,\"up_kbit\":$3}]}"
}

uci set orbo.speedtest.download_url="$HTTP/__down?bytes={bytes}"
uci set orbo.speedtest.duration=3
uci set orbo.speedtest.limit_mb=200
uci commit orbo
# A time server may not have answered the VM yet: say that one did, through the hook ntpd calls.
( ACTION=stratum stratum=3; . /etc/hotplug.d/ntp/90-orbo-clock )
others=$(grep -vc orbo-speedsched "$TAB")

check "script installed and executable" [ -x "$SCHED" ]
check "schedule: off" [ "$(ubus call orbo.speedtest schedule | field '@.enabled')" = false ]
check "schedule refuses a bad time" sh -c '! ubus call orbo.speedtest setSchedule "{\"enabled\":true,\"frequency\":\"daily\",\"day\":\"sun\",\"time\":\"25:00\",\"lines\":[]}" >/dev/null 2>&1'
schedule true 04:10 1000 >/dev/null
check "one cron line at the chosen time" [ "$(grep orbo-speedsched "$TAB")" = "10 4 * * * $SCHED run" ]
check "the other cron lines are kept" [ "$(grep -vc orbo-speedsched "$TAB")" = "$others" ]

n=$(results)
"$SCHED" run
echo "# $(ubus call orbo.speedtest schedule)"
check "a run adds one result" [ "$(results)" = $((n + 1)) ]
check "marked as scheduled" [ "$(ubus call orbo.speedtest history | field '@.results[0].scheduled')" = true ]
check "as promised (1 Mbit/s)" [ "$(line last.verdict)" = ok ]
check "nothing on flash for a healthy line" [ ! -e "$SDB" ]
check "locks released" [ ! -d "$DIR/lock" -a ! -d "$DIR/sched.lock" ]

schedule true 04:10 100000000 >/dev/null
"$SCHED" run
echo "# $(ubus call orbo.speedtest schedule) $(cat "$DIR/state.json")"
case "$(line last.verdict)" in low|unsure) ok "under 100 Gbit/s: $(line last.verdict) $(line last.reason)" ;; *) no "under 100 Gbit/s: $(line last.verdict)" ;; esac
check "no alert after one test" [ -z "$(line alerted)" ]

n=$(results)
schedule true "$(date -d "@$(($(date +%s) + 150))" +%H:%M)" 1000 >/dev/null
i=0
while [ "$(results)" = "$n" ] && [ $i -lt 50 ]; do sleep 5; i=$((i + 1)); done
check "crond ran it at the chosen time" [ "$(results)" = $((n + 1)) ]
wait_done
schedule false 04:10 0 >/dev/null
check "off: the cron line is gone" sh -c "! grep -q orbo-speedsched $TAB"
rm -f "$SDB"

# --- a second uplink and a server with a name (#429) ----------------------------------------
# Only dnsmasq knows the name (not /etc/hosts, which programs read without asking DNS). It leads to
# 198.51.100.20; what leaves for it by eth1 (wan) or eth2 (wan2) is counted, then sent to the local server.

NAME=speed.orbo.test
SVC=198.51.100.20
PORT=${HTTP##*:}
touch /tmp/speedtest-two-lines
uci set dhcp.orbo_speedtest_test=domain
uci set dhcp.orbo_speedtest_test.name=$NAME
uci set dhcp.orbo_speedtest_test.ip=$SVC
uci commit dhcp
/etc/init.d/dnsmasq restart
nft -f - <<NFT
table ip orbo_speedtest_test {
	chain out {
		type nat hook output priority -100;
		oifname "eth1" ip daddr $SVC tcp dport $PORT counter dnat to 10.0.2.2:$PORT
		oifname "eth2" ip daddr $SVC tcp dport $PORT counter dnat to 10.0.3.2:$PORT
	}
}
NFT
uci set network.wan2=interface
uci set network.wan2.device=eth2
uci set network.wan2.proto=dhcp
uci set network.wan2.metric=20
uci commit network
ubus call network reload
i=0
until ifstatus wan2 | grep -q '"address": "10.0.3' && nslookup $NAME 127.0.0.1 2>/dev/null | grep -q "$SVC" || [ $i -ge 40 ]; do sleep 1; i=$((i + 1)); done
sleep 2
# Connections to the server that left by an interface.
left() { nft list table ip orbo_speedtest_test | sed -n "s/.*oifname \"$1\".*counter packets \([0-9]*\).*/\1/p"; }
diag() {
	echo "# --- resolv.conf:"; cat /etc/resolv.conf
	echo "# --- rules and routes:"; ip -4 rule; ip -4 route show table all | grep -v broadcast
	echo "# --- mwan3 use, by name then by address:"
	for h in $NAME $SVC; do
		/usr/sbin/mwan3 use wan2 uclient-fetch -T 5 -O /dev/null "http://$h:$PORT/__down?bytes=1000" 2>&1
		echo "# rc=$?"
	done
	nft list table ip orbo_speedtest_test
}

check "mwan3 is installed" [ -x /usr/sbin/mwan3 ]
check "the router resolves the name" sh -c "nslookup $NAME 127.0.0.1 | grep -q $SVC"
diag
uci set orbo.speedtest.download_url="http://$NAME:$PORT/__down?bytes={bytes}"
uci set orbo.speedtest.upload_url="http://$NAME:$PORT/__up"
uci set orbo.speedtest.duration=3
uci set orbo.speedtest.limit_mb=50
uci commit orbo

e1=$(left eth1)
e2=$(left eth2)
ubus call orbo.speedtest start '{"iface":"wan2"}' >/dev/null
wait_done
s=$(st)
echo "# status: $s"
echo "# connections: eth1 $e1 -> $(left eth1), eth2 $e2 -> $(left eth2)"
check "second uplink, server with a name: done" [ "$(echo "$s" | field '@.state') $(echo "$s" | field '@.last.iface')" = "done wan2" ]
check "every connection of it left by eth2" [ "$(left eth1)" = "$e1" -a "$(left eth2)" -gt "$e2" ]

# A scheduled test with several lines up is held on its line, the main one's too.
e1=$(left eth1)
e2=$(left eth2)
$RUNNER run wan scheduled
s=$(st)
echo "# status: $s"
echo "# connections: eth1 $e1 -> $(left eth1), eth2 $e2 -> $(left eth2)"
check "scheduled, main uplink, server with a name: done" [ "$(echo "$s" | field '@.state') $(echo "$s" | field '@.last.iface')" = "done wan" ]
check "every connection of it left by eth1" [ "$(left eth2)" = "$e2" -a "$(left eth1)" -gt "$e1" ]

exit $fail
