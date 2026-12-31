#!/bin/sh
# Copyright 2026 The Orbo authors
# SPDX-License-Identifier: Apache-2.0
#
# #403: Orbo on a small big-endian device (realtek switches, ath79): the official OpenWrt malta/be image
# (32-bit MIPS) with 128 MB of RAM, one LAN port and no WAN in its board file. Emulated, so it is a short
# suite; run.sh is the full one.
#   tests/integration/small-device.sh <openwrt-version> <apk-dir>
# Logs in build/small-device-logs/.
set -eu

[ $# -eq 2 ] || { echo "usage: $0 <openwrt-version> <apk-dir>" >&2; exit 2; }
version=$1
apkdir=$(cd "$2" && pwd)
export ORBO_VM_ARCH=mips
. "$(dirname "$0")/lib.sh"

need_tools "$QEMU" curl gzip sha256sum e2fsck resize2fs debugfs truncate ssh ssh-keygen python3
apk=$(ls "$apkdir"/orbo-[0-9]*.apk 2>/dev/null | head -n 1)
[ -n "$apk" ] || die "no orbo-*.apk in $apkdir"

logs="$root/build/small-device-logs"
work="$root/build/small-device-work"
rm -rf "$logs" "$work"
mkdir -p "$logs" "$work"
failures=0
pass() { log "PASS $*"; }
fail() { log "FAIL $*"; failures=$((failures + 1)); }

fetch_image "$version"
ssh-keygen -q -t ed25519 -N '' -C orbo-ci -f "$work/id"
password="orbo-ci-$(python3 -c 'import secrets; print(secrets.token_hex(8))')"
# First boot (VM only, never shipped): SSH key, root password, and Internet through eth1.
cat > "$work/99-orbo-ci" <<EOF
mkdir -p /etc/dropbear
chmod 0700 /etc/dropbear
echo '$(cat "$work/id.pub")' > /etc/dropbear/authorized_keys
chmod 0600 /etc/dropbear/authorized_keys
printf '%s\n%s\n' '$password' '$password' | passwd root >/dev/null 2>&1
uci -q batch <<UCI
set network.wan=interface
set network.wan.device=eth1
set network.wan.proto=dhcp
commit network
set dhcp.lan.force=1
commit dhcp
UCI
exit 0
EOF
prepare_rootfs "$work/rootfs.img" 256 "$work/99-orbo-ci" /etc/uci-defaults/99-orbo-ci

p_ssh=$(free_port); p_http=$(free_port)
args=$(qemu_args "$work/rootfs.img" "$p_ssh-192.168.1.1:22" "$p_http-192.168.1.1:8888")
log "$QEMU $args"
eval "set -- $args"
"$QEMU" "$@" -serial "file:$logs/console.log" -monitor none -display none </dev/null >"$logs/qemu.log" 2>&1 &
qemu_pid=$!
relay_pid=
cleanup() {
  kill "$qemu_pid" 2>/dev/null || true
  wait "$qemu_pid" 2>/dev/null || true
  [ -z "$relay_pid" ] || kill "$relay_pid" 2>/dev/null || true
}
trap cleanup EXIT INT TERM

vm() {
  ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=10 \
    -o BatchMode=yes -o ServerAliveInterval=15 -i "$work/id" -p "$p_ssh" root@127.0.0.1 "$@"
}
gone() { tail -n 60 "$logs/console.log" "$logs/qemu.log"; die "$1"; }
# until_ok <seconds> <what> <command...>
until_ok() {
  end=$(( $(date +%s) + $1 )); what=$2; shift 2
  until "$@" >/dev/null 2>&1; do
    kill -0 "$qemu_pid" 2>/dev/null || gone "QEMU exited"
    [ "$(date +%s)" -lt "$end" ] || gone "timed out: $what"
    sleep 5
  done
}

until_ok 400 "SSH" vm true
# Packages come through a relay on the host that retries cut downloads, as in run.sh.
python3 "$root/tests/integration/feed-relay.py" "$work/feed-cache" "$work/feed-relay.port" >"$logs/feed-relay.log" 2>&1 &
relay_pid=$!
until_ok 20 "the package relay" test -s "$work/feed-relay.port"
vm "sed -i 's|https://downloads.openwrt.org|http://10.0.2.2:$(cat "$work/feed-relay.port")|' /etc/apk/repositories.d/distfeeds.list" ||
  die "cannot point the VM at the package relay"
until_ok 180 "Internet in the VM" vm 'nslookup downloads.openwrt.org'
log "up: $(vm 'cat /etc/apk/arch; uname -m; free | sed -n 2p' | tr '\n' ' ')"

# --- install --------------------------------------------------------------------

vm 'cat > /tmp/orbo.apk' < "$apk"
until_ok 300 "apk update" vm 'apk update'
if vm 'apk add --allow-untrusted /tmp/orbo.apk' > "$logs/apk-add.log" 2>&1; then pass "apk add"; else
  cat "$logs/apk-add.log"; fail "apk add"
fi
if grep -q '^ *\*\{0,1\} *WARNING: this device has' "$logs/apk-add.log"; then fail "128 MB is not enough for the package"; else pass "no memory warning with 128 MB"; fi
vm 'rm -f /tmp/orbo.apk'
until_ok 120 "Orbo over HTTP" curl -fsS --max-time 10 "http://127.0.0.1:$p_http/"
pass "Orbo answers on port 8888"

# --- every screen's data ----------------------------------------------------------

tar -C "$root/router" -cf - . | vm 'mkdir -p /tmp/orbo-src && tar -C /tmp/orbo-src -xf -'
for t in smoke accounts twostep; do
  if vm "ucode /tmp/orbo-src/tests/$t.uc" > "$logs/router-test-$t.log" 2>&1; then pass "router/tests/$t.uc"; else
    cat "$logs/router-test-$t.log"; fail "router/tests/$t.uc"
  fi
done

# "You are here" reads /proc/net/tcp, which this CPU prints the other way round. Over a real connection.
if python3 - "http://127.0.0.1:$p_http/ubus" "$password" > "$logs/here.log" 2>&1 <<'EOF'
import json, sys, urllib.request
url, password = sys.argv[1:]
def call(sid, obj, method, args):
    body = json.dumps({"jsonrpc": "2.0", "id": 1, "method": "call", "params": [sid, obj, method, args]}).encode()
    with urllib.request.urlopen(urllib.request.Request(url, body), timeout=60) as r:
        return json.load(r)["result"][1]
sid = call("0" * 32, "session", "login", {"username": "root", "password": password})["ubus_rpc_session"]
ports = call(sid, "orbo.ports", "list", {})["ports"]
print(ports)
sys.exit(0 if any(p["is_request_port"] for p in ports) else 1)
EOF
then pass "the port this device is plugged in is found"; else cat "$logs/here.log"; fail "the port this device is plugged in is found"; fi

# --- memory -----------------------------------------------------------------------

sleep 65 # the jobs cron starts every minute
vm 'free; grep -E "VmHWM|VmRSS" /proc/$(pidof rpcd)/status; dmesg' > "$logs/memory.log" 2>&1 || true
head -n 6 "$logs/memory.log"
if grep -qi 'out of memory' "$logs/memory.log"; then fail "ran out of memory"; else pass "never out of memory"; fi
rss=$(sed -n 's/^VmHWM:[^0-9]*\([0-9]*\).*/\1/p' "$logs/memory.log")
if [ "${rss:-999999}" -lt 24000 ]; then pass "rpcd peak $rss KiB"; else fail "rpcd peak ${rss:-unknown} KiB, over 24000"; fi

vm 'logread' > "$logs/logread.log" 2>&1 || true
[ "$failures" -eq 0 ] || { log "$failures failed, see $logs"; exit 1; }
log "all passed"
