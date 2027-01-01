#!/bin/sh
# Copyright 2026 The Orbo authors
# SPDX-License-Identifier: Apache-2.0
#
# Boot the official OpenWrt armsr/armv8 image (x86/64 with ORBO_VM_ARCH=x86_64) in QEMU, install the built
# orbo .apk the way a user would, and check it from the outside.
#   tests/integration/run.sh <openwrt-version> <apk-dir>
#
# - image cached in .cache/images, sha256-verified
# - KVM when /dev/kvm is writable and the host has the VM's architecture (CI:
#   x86/64 on an x86_64 runner), HVF on Apple Silicon, TCG emulation otherwise
# - LAN (eth0) forwarded to random 127.0.0.1 ports; WAN (eth1) has internet
#   through QEMU's user network, so `apk add` resolves dependencies from the
#   official feeds
# - logs in build/integration-logs/
# - every router/tests/*.sh runs inside the VM as root (ORBO_SRC=/tmp/orbo-src)
set -eu

[ $# -eq 2 ] || { echo "usage: $0 <openwrt-version> <apk-dir>" >&2; exit 2; }
version=$1
apkdir=$(cd "$2" && pwd)
. "$(dirname "$0")/lib.sh"

need_tools "$QEMU" curl gzip sha256sum e2fsck resize2fs debugfs truncate ssh ssh-keygen python3
ls "$apkdir"/orbo-*.apk >/dev/null 2>&1 || die "no orbo-*.apk in $apkdir"

logs="$root/build/integration-logs"
work="$root/build/integration-work"
if [ -z "${ORBO_RUN_LOGGED:-}" ]; then
  # Re-run under tee so everything also lands in run.log (POSIX sh has no pipefail).
  rm -rf "$logs" "$work"
  mkdir -p "$logs" "$work"
  { ORBO_RUN_LOGGED=1 "$0" "$@"; echo $? > "$work/status"; } 2>&1 | tee "$logs/run.log"
  exit "$(cat "$work/status" 2>/dev/null || echo 1)"
fi

started=$(date +%s)
failures=0
pass() { log "PASS $*"; }
fail() { log "FAIL $*"; failures=$((failures + 1)); show_step_log "$*"; }
# show_step_log <message>: CI artifacts are best-effort, so when a FAIL message names a step
# log ("see apk-readd.log"), print its last 60 lines to the job log; for apk steps also the
# VM's network state (most apk failures there are fetch failures).
show_step_log() {
  f=$(printf '%s' "$1" | sed -n 's/.*see \([A-Za-z0-9._-]*\.log\).*/\1/p')
  [ -n "$f" ] && [ -f "$logs/$f" ] || return 0
  echo "    --- $f (last 60 lines)"
  tail -n 60 "$logs/$f" | sed 's/^/    /'
  case "$f" in apk-*) net_diag ;; esac
}
net_diag() {
  echo "    --- network state in the VM"
  vm 'ip -4 addr show dev eth1; ip -4 route; ip -4 rule; echo "resolv: $(grep -h nameserver /tmp/resolv.conf* /tmp/resolv.conf.d/* 2>/dev/null | tr "\n" " ")";
    nslookup downloads.openwrt.org 127.0.0.1 2>&1 | tail -n 3; pidof dnsmasq >/dev/null && echo dnsmasq running || echo dnsmasq NOT running;
    ifstatus wan 2>/dev/null | grep -E "\"(up|metric|proto)\"|address\"" ; nft list tables 2>&1;
    ps w | grep -E "apk|init.d|reload|restart|uci-defaults|hotplug" | grep -v grep;
    logread | grep -v dropbear | tail -n 30' 2>&1 | sed 's/^/    /' || true
}

# --- image, credentials, ports ------------------------------------------------

fetch_image "$version"
ssh-keygen -q -t ed25519 -N '' -C orbo-ci -f "$work/id_ed25519"
password="orbo-ci-$(python3 -c 'import secrets; print(secrets.token_hex(8))')"

# First-boot script: SSH key and root password for the test (VM only, never shipped).
cat > "$work/99-orbo-ci" <<EOF
mkdir -p /etc/dropbear
chmod 0700 /etc/dropbear
echo '$(cat "$work/id_ed25519.pub")' > /etc/dropbear/authorized_keys
chmod 0600 /etc/dropbear/authorized_keys
printf '%s\n%s\n' '$password' '$password' | passwd root >/dev/null 2>&1
exit 0
EOF
prepare_rootfs "$work/rootfs.img" 512 "$work/99-orbo-ci" /etc/uci-defaults/99-orbo-ci

# install space (#251): a blank second disk (vdb), a drive the router could use. The tests only
# check that Orbo lists it and refuses to touch it (the VM has no overlay to move).
rm -f "$work/extra.img"
truncate -s 128M "$work/extra.img"

p_ssh=$(free_port); p_http=$(free_port); p_https=$(free_port); p_luci=$(free_port)
log "ports: ssh $p_ssh, 8888 -> $p_http, 8889 -> $p_https, 80 -> $p_luci"

# --- boot -----------------------------------------------------------------------

p_og=$(free_port) p_og_here=$(free_port) p_og_vm=$(free_port) # Orange (#425): eth3 and its peer
args=$(qemu_args "$work/rootfs.img" "$p_ssh-192.168.1.1:22" "$p_http-192.168.1.1:8888" \
  "$p_https-192.168.1.1:8889" "$p_luci-192.168.1.1:80")
log "$QEMU $args"
eval "set -- $args"
"$QEMU" "$@" -netdev "socket,id=orange,udp=127.0.0.1:$p_og_here,localaddr=127.0.0.1:$p_og_vm" \
  -device virtio-net-pci,netdev=orange,mac=52:54:00:12:34:59,romfile= \
  -drive "file=$work/extra.img,if=none,format=raw,id=hd1" -device virtio-blk-pci,drive=hd1 -serial "file:$logs/console.log" -monitor none -display none \
  -pidfile "$work/qemu.pid" </dev/null >"$logs/qemu.log" 2>&1 &
qemu_pid=$!
st_pid=
og_pid=
pubip_pid= # public address (#426)
relay_pid=
preload_pid=
cleanup() {
  [ -z "$preload_pid" ] || kill "$preload_pid" 2>/dev/null || true # package preload
  kill "$qemu_pid" 2>/dev/null || true
  wait "$qemu_pid" 2>/dev/null || true
  [ -z "$st_pid" ] || kill "$st_pid" 2>/dev/null || true # speedtest (#61)
  [ -z "$og_pid" ] || kill "$og_pid" 2>/dev/null || true # Orange (#425)
  [ -z "$pubip_pid" ] || kill "$pubip_pid" 2>/dev/null || true # public address (#426)
  [ -z "$relay_pid" ] || kill "$relay_pid" 2>/dev/null || true # package relay
}
trap cleanup EXIT INT TERM

ssh_opts="-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR \
  -o ConnectTimeout=5 -o BatchMode=yes -o ServerAliveInterval=10 -i $work/id_ed25519 -p $p_ssh"
# shellcheck disable=SC2086
vm() { ssh $ssh_opts root@127.0.0.1 "$@"; }

# apk_install <log> <apk path in the VM> (#187): Orbo's postinst may restart the network, which
# drops the LAN (and this SSH session) for a while. Run apk detached in the VM, poll for its
# exit code through new sessions, then wait until netifd is back (with the WireGuard handler when
# wireguard-tools is there, #403).
apk_install() {
  vm "rm -f /tmp/orbo-install.rc /tmp/orbo-install.log; ( trap '' HUP; apk add --allow-untrusted $2 >/tmp/orbo-install.log 2>&1; echo \$? >/tmp/orbo-install.rc ) </dev/null >/dev/null 2>&1 &" ||
    { echo "cannot start apk add" >"$1"; return 1; }
  deadline=$(( $(date +%s) + 900 ))
  rc=
  while [ -z "$rc" ]; do
    [ "$(date +%s)" -lt "$deadline" ] || { echo "apk add did not finish in 900 s" >"$1"; return 1; }
    sleep 5
    rc=$(vm 'cat /tmp/orbo-install.rc 2>/dev/null' 2>/dev/null || true)
  done
  deadline=$(( $(date +%s) + 300 ))
  until [ "$rc" != 0 ] || vm "{ [ ! -e /lib/netifd/proto/wireguard.sh ] || ubus call network get_proto_handlers | grep -q '\"wireguard\"'; } && ifstatus lan | grep -q '\"up\": true'" 2>/dev/null; do
    [ "$(date +%s)" -lt "$deadline" ] || { echo "network not back 300 s after apk add" >>"$1"; return 1; }
    sleep 5
  done
  vm 'cat /tmp/orbo-install.log' >"$1" 2>&1
  [ "$rc" = 0 ]
}

# CI artifacts are best-effort, so put the evidence in the job log too.
show_logs() {
  echo "--- qemu.log"; cat "$logs/qemu.log" 2>/dev/null || true
  echo "--- console.log (last 80 lines)"; tail -n 80 "$logs/console.log" 2>/dev/null || true
}

log "waiting for SSH"
deadline=$(( $(date +%s) + 300 ))
until vm true 2>/dev/null; do
  kill -0 "$qemu_pid" 2>/dev/null || { show_logs; die "QEMU exited"; }
  [ "$(date +%s)" -lt "$deadline" ] || { show_logs; die "no SSH after 300 s"; }
  sleep 5
done
log "booted in $(( $(date +%s) - started )) s: $(vm 'cat /etc/openwrt_release | grep DISTRIB_DESCRIPTION')"

# QEMU's user network on the LAN side runs its own DHCP server; dnsmasq probes for one when it
# (re)starts and refuses to run, which takes the VM's DNS down for every later apk download.
# A real LAN has no second DHCP server, so force it in the test VM only.
vm 'uci set dhcp.lan.force=1 && uci commit dhcp && /etc/init.d/dnsmasq restart' >/dev/null 2>&1 ||
  log "note: could not set dhcp.lan.force"

# Packages come through a relay on the host that retries cut downloads (feed-relay.py): the VM's apk does not.
python3 "$root/tests/integration/feed-relay.py" "$work/feed-cache" "$work/feed-relay.port" >"$logs/feed-relay.log" 2>&1 &
relay_pid=$!
i=0
until [ -s "$work/feed-relay.port" ]; do
  i=$((i + 1)); [ $i -le 50 ] || { cat "$logs/feed-relay.log"; die "the package relay did not start"; }
  sleep 0.2
done
vm "sed -i 's|https://downloads.openwrt.org|http://10.0.2.2:$(cat "$work/feed-relay.port")|' /etc/apk/repositories.d/distfeeds.list" ||
  die "cannot point the VM at the package relay"

log "waiting for WAN and the package feeds"
deadline=$(( $(date +%s) + 180 ))
until vm 'apk update' >"$logs/apk-update.log" 2>&1; do
  [ "$(date +%s)" -lt "$deadline" ] || die "apk update keeps failing, see $logs/apk-update.log"
  sleep 10
done

# The mirror sometimes stalls for a minute in the middle of a file, longer than the VM's wget waits. So the relay
# gets what the tests install now, in the background: it is complete by the time a test asks for it.
vm 'for p in tailscale ttyd mosquitto-ssl mosquitto-client-ssl mosquitto-client-nossl msmtp ksmbd-server minidlna \
    banip netifyd miniupnpd-nftables avahi-nodbus-daemon ccrypt relayd ip-full kmod-veth mwan3 sqm-scripts \
    wireguard-tools https-dns-proxy igmpproxy ethtool; do apk fetch --url --simulate --recursive $p 2>/dev/null; done' |
  sed -n 's|^http://10\.0\.2\.2:|http://127.0.0.1:|p' | sort -u >"$work/preload.txt" || true
log "preloading $(wc -l <"$work/preload.txt" | tr -d ' ') packages"
xargs -n 1 -P 4 curl -s -o /dev/null <"$work/preload.txt" >/dev/null 2>&1 &
preload_pid=$!

# --- install, the way a user with a Wi-Fi image does ----------------------------
# Stock Wi-Fi images ship wpad-basic-mbedtls, and orbo must install next to it.
# The VM has no Wi-Fi, so put it there first.

vm 'apk add wpad-basic-mbedtls' >"$logs/apk-wpad-basic.log" 2>&1 || die "cannot install wpad-basic-mbedtls"

vm 'rm -rf /tmp/orbo-apk && mkdir -p /tmp/orbo-apk'
for f in "$apkdir"/*.apk; do
  vm "cat > /tmp/orbo-apk/$(basename "$f")" < "$f"
done
apk_file=$(cd "$apkdir" && ls orbo-*.apk | head -n1)

# The documented install command (README), next to the stock wpad-basic-mbedtls.
# --allow-untrusted only because CI builds are unsigned.
if apk_install "$logs/apk-add.log" "/tmp/orbo-apk/$apk_file"; then
  pass "apk add orbo"
else
  fail "apk add orbo (see apk-add.log)"
  cat "$logs/apk-add.log"
  exit 1
fi
installed() { vm "apk list --installed $1 2>/dev/null | grep -q '^$1-[0-9]'"; }
installed wpad-basic-mbedtls && pass "wpad-basic-mbedtls kept" || fail "wpad-basic-mbedtls kept"
# router packages (#403): orbo alone does not bring them.
router_pkgs="mwan3 sqm-scripts wireguard-tools https-dns-proxy"
for p in $router_pkgs; do
  installed "$p" && fail "$p not installed with orbo" || pass "$p not installed with orbo"
done
log "ubus objects from orbo plugins: $(vm "ubus list 'orbo.*'" 2>&1 | tr '\n' ' ')"
if ! vm "ubus list 'orbo.*'" >/dev/null 2>&1; then
  # rpcd does not log plugin load errors; load each plugin by hand to show them.
  vm 'ls -l /usr/share/rpcd/ucode/ /usr/share/ucode/orbo/ 2>&1; for f in /usr/share/rpcd/ucode/*.uc; do echo "== ucode $f"; ucode "$f" 2>&1 | head -n 20; done' 2>&1 | sed 's/^/    /'
fi

# --- HTTP checks from the host -----------------------------------------------------

# http_code <url>: status code, retried while uhttpd (re)starts.
http_code() {
  i=0
  while :; do
    code=$(curl -ks -o /dev/null -w '%{http_code}' --max-time 10 "$1" || true)
    case "$code" in 000|"") ;; *) echo "$code"; return ;; esac
    i=$((i + 1)); [ $i -lt 12 ] || { echo 000; return; }
    sleep 5
  done
}

expect_code() {
  desc=$1; want=$2; url=$3
  got=$(http_code "$url")
  case " $want " in *" $got "*) pass "$desc ($got)" ;; *) fail "$desc: got $got, want $want" ;; esac
}

expect_code "8888 serves /" 200 "http://127.0.0.1:$p_http/"
expect_code "8889 serves / over HTTPS" 200 "https://127.0.0.1:$p_https/"
expect_code "8888 serves /index.html" 200 "http://127.0.0.1:$p_http/index.html"
expect_code "LuCI still answers on 80" 200 "http://127.0.0.1:$p_luci/"
expect_code "LuCI still answers on /cgi-bin/luci/" "200 403" "http://127.0.0.1:$p_luci/cgi-bin/luci/"

curl -fs --max-time 10 "http://127.0.0.1:$p_http/index.html" > "$work/index.html" || true
if [ -f "$root/ui/dist/index.html" ] && cmp -s "$work/index.html" "$root/ui/dist/index.html"; then
  pass "index.html is the built UI"
elif grep -qi '<html' "$work/index.html"; then
  pass "index.html is HTML"
else
  fail "index.html content"
fi

# Home-screen app (#256): the manifest with a JSON type (uhttpd maps .json), the worker as JavaScript.
content_type() { curl -ks -o /dev/null -w '%{content_type}' --max-time 10 "$1" || true; }
for f in manifest.json:application/json sw.js:javascript icons/icon-maskable-512.png:image/png; do
  ct=$(content_type "https://127.0.0.1:$p_https/${f%%:*}")
  case "$ct" in *"${f#*:}"*) pass "8889 serves /${f%%:*} as $ct" ;; *) fail "8889 /${f%%:*}: type '$ct', want ${f#*:}" ;; esac
done

# Certificate CN/SAN, for the log.
echo | openssl s_client -connect "127.0.0.1:$p_https" 2>/dev/null | openssl x509 -noout -subject -ext subjectAltName -enddate >"$logs/certificate.txt" 2>&1 || true

# ubus <port-scheme-url> <json>: JSON-RPC call through Orbo's /ubus.
ubus_call() {
  curl -ks --max-time 20 -H 'Content-Type: application/json' -d "$2" "$1/ubus"
}
json() { python3 -c "import json,sys; d=json.load(sys.stdin); print(eval(sys.argv[1], {'d': d}))" "$1"; }

login=$(ubus_call "http://127.0.0.1:$p_http" "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"call\",\"params\":[\"00000000000000000000000000000000\",\"session\",\"login\",{\"username\":\"root\",\"password\":\"$password\"}]}")
sid=$(printf '%s' "$login" | json "d['result'][1]['ubus_rpc_session'] if d.get('result',[1])[0]==0 else ''" 2>/dev/null || true)
if [ -n "$sid" ]; then
  pass "session.login as root over /ubus on 8888"
  board=$(ubus_call "http://127.0.0.1:$p_http" "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"call\",\"params\":[\"$sid\",\"system\",\"board\",{}]}")
  printf '%s' "$board" | json "d['result'][0]" 2>/dev/null | grep -qx 0 && pass "system.board with the session" || fail "system.board with the session: $board"
else
  fail "session.login as root over /ubus on 8888: $login"
fi
bad=$(ubus_call "https://127.0.0.1:$p_https" '{"jsonrpc":"2.0","id":3,"method":"call","params":["00000000000000000000000000000000","session","login",{"username":"root","password":"wrong"}]}')
printf '%s' "$bad" | json "d['result'][0]" 2>/dev/null | grep -qx 0 && fail "wrong password must be refused" || pass "wrong password refused over HTTPS"

# --- accounts (#257): a read-only account over HTTP, in Orbo and in LuCI ----------
# Made with orbo.accounts (rpcd login section); rpcd answers both web servers the same way.
ro_pass="ro-$(python3 -c 'import secrets; print(secrets.token_hex(8))')"
rpc() {
  a=${4:-}; [ -n "$a" ] || a='{}'
  printf '{"jsonrpc":"2.0","id":1,"method":"call","params":["%s","%s","%s",%s]}' "$1" "$2" "$3" "$a"
}
# rpc_code <base-url> <sid> <object> <method> [args]: "0" (or the ubus status) on success, the JSON-RPC error code otherwise.
rpc_code() {
  ubus_call "$1" "$(rpc "$2" "$3" "$4" "${5:-}")" | json "d['error']['code'] if 'error' in d else d['result'][0]" 2>/dev/null || echo none
}
vm "ubus call orbo.accounts add '{\"username\":\"orbo-ro\",\"password\":\"$ro_pass\",\"role\":\"readonly\"}'" >/dev/null 2>&1 &&
  pass "accounts: orbo.accounts add (read-only)" || fail "accounts: orbo.accounts add (read-only)"
ro=$(ubus_call "http://127.0.0.1:$p_http" "$(rpc 00000000000000000000000000000000 session login "{\"username\":\"orbo-ro\",\"password\":\"$ro_pass\"}")" |
  json "d['result'][1]['ubus_rpc_session'] if d.get('result',[1])[0]==0 else ''" 2>/dev/null || true)
if [ -n "$ro" ]; then
  pass "accounts: the read-only account signs in to Orbo (8888)"
  for c in "orbo.accounts list" "orbo.apply status" "system board"; do
    got=$(rpc_code "http://127.0.0.1:$p_http" "$ro" "${c% *}" "${c#* }")
    [ "$got" = 0 ] && pass "accounts: read-only may call $c" || fail "accounts: read-only may call $c (got $got)"
  done
  for c in "orbo.accounts remove" "orbo.admin setPassword" "orbo.apply stage" "system reboot"; do
    got=$(rpc_code "http://127.0.0.1:$p_http" "$ro" "${c% *}" "${c#* }" '{"username":"root","password":"x"}')
    [ "$got" = -32002 ] && pass "accounts: read-only gets access denied on $c" || fail "accounts: read-only gets access denied on $c (got $got)"
  done
else
  fail "accounts: the read-only account signs in to Orbo (8888)"
fi
# LuCI: its sign-in form calls rpcd's session login too; the sysauth cookie is the rpcd session.
luci_sid=$(curl -s -o /dev/null -D - --max-time 20 --data-urlencode "luci_username=orbo-ro" --data-urlencode "luci_password=$ro_pass" \
  "http://127.0.0.1:$p_luci/cgi-bin/luci/" | sed -n 's/^[Ss]et-[Cc]ookie: sysauth[a-z_]*=\([0-9a-f]\{32\}\).*/\1/p' | head -n1)
if [ -n "$luci_sid" ]; then
  pass "accounts: the read-only account signs in to LuCI (80)"
  got=$(rpc_code "http://127.0.0.1:$p_luci" "$luci_sid" uci get '{"config":"network"}')
  [ "$got" = 0 ] && pass "accounts: LuCI session may read (uci get)" || fail "accounts: LuCI session may read (uci get, got $got)"
  got=$(rpc_code "http://127.0.0.1:$p_luci" "$luci_sid" uci set '{"config":"network","section":"lan","values":{"ipaddr":"192.168.9.1"}}')
  [ "$got" = -32002 ] && pass "accounts: LuCI session gets access denied on uci set" || fail "accounts: LuCI session gets access denied on uci set (got $got)"
  got=$(ubus_call "http://127.0.0.1:$p_luci" "$(rpc "$luci_sid" session access '{"scope":"access-group","object":"luci-base","function":"write"}')" | json "d['result'][1]['access']" 2>/dev/null || true)
  [ "$got" = False ] && pass "accounts: LuCI shows its pages read-only (no access-group write)" || fail "accounts: LuCI access-group write is $got"
else
  fail "accounts: the read-only account signs in to LuCI (80)"
fi
vm "ubus call orbo.accounts remove '{\"username\":\"orbo-ro\"}'" >/dev/null 2>&1 && pass "accounts: removed" || fail "accounts: removed"
root_again=$(ubus_call "http://127.0.0.1:$p_http" "$(rpc 00000000000000000000000000000000 session login "{\"username\":\"root\",\"password\":\"$password\"}")" |
  json "d['result'][0]" 2>/dev/null || true)
[ "$root_again" = 0 ] && pass "accounts: root still signs in" || fail "accounts: root still signs in"

# --- two-step sign-in (#395): the password alone over HTTP, on Orbo's port and on LuCI's ---
ts_pass="ts-$(python3 -c 'import secrets; print(secrets.token_hex(8))')"
ts_login() {
  ubus_call "$1" "$(rpc 00000000000000000000000000000000 session login "{\"username\":\"orbo-ts\",\"password\":\"$ts_pass\"}")" |
    json "d['result'][1]['ubus_rpc_session'] if d.get('result',[1])[0]==0 else ''" 2>/dev/null || true
}
# ts_code <secret> <offset>: the authenticator app (RFC 6238), `offset` seconds from now.
ts_code() {
  python3 -c "import base64,hashlib,hmac,struct,sys,time
h=hmac.new(base64.b32decode(sys.argv[1]),struct.pack('>Q',int(time.time()+int(sys.argv[2]))//30),hashlib.sha1).digest()
o=h[19]&15
print('%06d'%((struct.unpack('>I',h[o:o+4])[0]&0x7fffffff)%1000000))" "$1" "$2"
}
vm "ubus call orbo.accounts add '{\"username\":\"orbo-ts\",\"password\":\"$ts_pass\",\"role\":\"admin\"}'" >/dev/null 2>&1
ts=$(ts_login "http://127.0.0.1:$p_http")
# The codes below belong together: start early in a 30 s step, so that the VM's clock, a moment behind this one,
# does not see the "next" code as two steps ahead.
while :; do
  sec=$(( $(date +%s) % 30 ))
  if [ $sec -ge 3 ] && [ $sec -le 12 ]; then break; fi
  sleep 1
done
ts_secret=$(ubus_call "http://127.0.0.1:$p_http" "$(rpc "$ts" orbo.twostep start)" | json "d['result'][1]['secret']" 2>/dev/null || true)
got=$(rpc_code "http://127.0.0.1:$p_http" "$ts" orbo.twostep confirm "{\"code\":\"$(ts_code "$ts_secret" 0)\",\"time\":$(date +%s)}")
[ "$got" = 0 ] && pass "two-step: turned on with an app's code" || fail "two-step: turned on with an app's code (got $got)"
for port in "$p_http" "$p_luci"; do
  ts=$(ts_login "http://127.0.0.1:$port")
  [ -n "$ts" ] || fail "two-step: the password signs in on $port"
  for c in "orbo.clients list" "orbo.apply status" "orbo.accounts list" "orbo.admin setPassword" "orbo.twostep status" "orbo.twostep disable" "session grant" "session set"; do
    got=$(rpc_code "http://127.0.0.1:$port" "$ts" "${c% *}" "${c#* }")
    [ "$got" = -32002 ] && pass "two-step: the password alone gets access denied on $c ($port)" || fail "two-step: the password alone on $c ($port): got $got"
  done
done
got=$(rpc_code "http://127.0.0.1:$p_http" "$ts" orbo.twostep verify '{"code":"000000","time":0}')
[ "$got" = 2 ] && pass "two-step: a wrong code is refused" || fail "two-step: a wrong code is refused (got $got)"
got=$(rpc_code "http://127.0.0.1:$p_http" "$ts" orbo.twostep verify "{\"code\":\"$(ts_code "$ts_secret" 30)\",\"time\":$(( $(date +%s) + 30 ))}")
[ "$got" = 0 ] && pass "two-step: the next code is accepted" || fail "two-step: the next code is accepted (got $got)"
for c in "orbo.clients list" "orbo.apply status" "orbo.accounts list"; do
  got=$(rpc_code "http://127.0.0.1:$p_http" "$ts" "${c% *}" "${c#* }")
  [ "$got" = 0 ] && pass "two-step: then $c answers" || fail "two-step: then $c answers (got $got)"
done
vm "ubus call orbo.accounts remove '{\"username\":\"orbo-ts\"}'" >/dev/null 2>&1 && pass "two-step: account removed" || fail "two-step: account removed"
[ "$(vm "grep -c orbo-ts /etc/orbo/twostep.json" 2>/dev/null)" = 0 ] && pass "two-step: its secret went too" || fail "two-step: its secret went too"

# --- family accounts (#263): pause / resume a parental group, nothing else, over HTTP -----
fam_pass="fam-$(python3 -c 'import secrets; print(secrets.token_hex(8))')"
vm "uci -q delete orbo_parental.fam_http; uci set orbo_parental.fam_http=group && uci set orbo_parental.fam_http.name='Family HTTP' && uci add_list orbo_parental.fam_http.mac=02:0f:a0:00:02:64 && uci commit orbo_parental" >/dev/null 2>&1
vm "ubus call orbo.accounts add '{\"username\":\"orbo-fam\",\"password\":\"$fam_pass\",\"role\":\"family\"}'" >/dev/null 2>&1 &&
  pass "family: orbo.accounts add (family)" || fail "family: orbo.accounts add (family)"
fam=$(ubus_call "http://127.0.0.1:$p_http" "$(rpc 00000000000000000000000000000000 session login "{\"username\":\"orbo-fam\",\"password\":\"$fam_pass\"}")" |
  json "d['result'][1]['ubus_rpc_session'] if d.get('result',[1])[0]==0 else ''" 2>/dev/null || true)
if [ -n "$fam" ]; then
  pass "family: the family account signs in to Orbo (8888)"
  for c in "orbo.parental status" "system board" "session access"; do
    got=$(rpc_code "http://127.0.0.1:$p_http" "$fam" "${c% *}" "${c#* }")
    [ "$got" = 0 ] && pass "family: may call $c" || fail "family: may call $c (got $got)"
  done
  reply=$(ubus_call "http://127.0.0.1:$p_http" "$(rpc "$fam" orbo.parental pauseGroup '{"group":"fam_http","minutes":30}')")
  got=$(printf '%s' "$reply" | json "d['error']['code'] if 'error' in d else d['result'][0]" 2>/dev/null || echo none)
  [ "$got" = 0 ] && pass "family: pauseGroup over HTTP" || fail "family: pauseGroup over HTTP (got $got: $reply)"
  got=$(printf '%s' "$reply" | json "[g['paused'] for g in d['result'][1]['groups'] if g['id']=='fam_http']" 2>/dev/null || true)
  [ "$got" = "[True]" ] && pass "family: pauseGroup answers the group paused" || fail "family: pauseGroup answers the group paused (got $got: $reply)"
  got=$(vm 'uci -q get orbo_parental.fam_http.paused' 2>&1 | tr -d '\r')
  [ "$got" = 1 ] && pass "family: the group is paused at once (committed)" ||
    fail "family: the group is paused at once (committed): '$got'; $(vm 'cat /etc/config/orbo_parental; ls -la /tmp/.uci /var/run/orbo 2>&1' 2>&1 | tr '\n' ' ')"
  got=$(rpc_code "http://127.0.0.1:$p_http" "$fam" orbo.parental resumeGroup '{"group":"fam_http"}')
  [ "$got" = 0 ] && pass "family: resumeGroup over HTTP" || fail "family: resumeGroup over HTTP (got $got)"
  for c in "uci set" "uci get" "uci apply" "orbo.apply stage" "orbo.apply apply" "orbo.apply keep" "orbo.apply status" \
    "orbo.parental pause" "orbo.parental setGroup" "orbo.accounts list" "orbo.clients list" "system reboot" "file exec"; do
    got=$(rpc_code "http://127.0.0.1:$p_http" "$fam" "${c% *}" "${c#* }" '{"config":"orbo_parental","section":"fam_http","values":{"paused":"1"},"group":"fam_http"}')
    [ "$got" = -32002 ] && pass "family: access denied on $c" || fail "family: access denied on $c (got $got)"
  done
else
  fail "family: the family account signs in to Orbo (8888)"
fi
# LuCI: the same rpcd login. Whether LuCI lets it in or not, its session can do nothing there.
fam_luci=$(curl -s -o /dev/null -D - --max-time 20 --data-urlencode "luci_username=orbo-fam" --data-urlencode "luci_password=$fam_pass" \
  "http://127.0.0.1:$p_luci/cgi-bin/luci/" | sed -n 's/^[Ss]et-[Cc]ookie: sysauth[a-z_]*=\([0-9a-f]\{32\}\).*/\1/p' | head -n1)
if [ -n "$fam_luci" ]; then
  pass "family: signs in to LuCI (80)"
  for c in "uci get" "uci set" "file read" "luci-rpc getHostHints"; do
    got=$(rpc_code "http://127.0.0.1:$p_luci" "$fam_luci" "${c% *}" "${c#* }" '{"config":"network","section":"lan","values":{"ipaddr":"192.168.9.1"},"path":"/etc/passwd"}')
    [ "$got" = -32002 ] && pass "family: LuCI session gets access denied on $c" || fail "family: LuCI session gets access denied on $c (got $got)"
  done
  got=$(ubus_call "http://127.0.0.1:$p_luci" "$(rpc "$fam_luci" session access '{"scope":"access-group","object":"luci-base","function":"read"}')" | json "d['result'][1]['access']" 2>/dev/null || true)
  [ "$got" = False ] && pass "family: no LuCI group (luci-base read)" || fail "family: LuCI luci-base read is $got"
else
  pass "family: LuCI gives the family account no session"
fi
vm "ubus call orbo.accounts remove '{\"username\":\"orbo-fam\"}'; uci -q delete orbo_parental.fam_http; uci commit orbo_parental; /usr/libexec/orbo-parental sync" >/dev/null 2>&1 &&
  pass "family: removed" || fail "family: removed"

# --- ports (#25): "You are here" from the host -----------------------------------
# curl reaches eth0 through QEMU's port forward: the plugin must find this very connection
# (peer 192.168.1.2 → neighbour MAC → br-lan FDB → eth0).
if [ -n "$sid" ]; then
  plist=$(ubus_call "http://127.0.0.1:$p_http" "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"call\",\"params\":[\"$sid\",\"orbo.ports\",\"list\",{}]}")
  here=$(printf '%s' "$plist" | json "','.join(p['device'] for p in d['result'][1]['ports'] if p['is_request_port'])" 2>/dev/null || true)
  if [ "$here" = eth0 ]; then
    pass "orbo.ports list: the request came in on eth0"
  else
    fail "orbo.ports list: request port '$here', want eth0: $plist"
    vm 'cat /proc/net/arp; bridge fdb show br br-lan 2>/dev/null; grep -i " 01 " /proc/net/tcp | head' 2>&1 | sed 's/^/    /'
  fi
fi

# --- router tests inside the VM -------------------------------------------------

tar -C "$root/router" -cf - . | vm 'rm -rf /tmp/orbo-src && mkdir -p /tmp/orbo-src && tar -C /tmp/orbo-src -xf -'
# speedtest (#61): a local stand-in for the speed test server on the host side of QEMU's user
# network (10.0.2.2 in the VM), so no test depends on the internet. Passed as ORBO_TEST_HTTP.
p_st=$(free_port)
python3 "$root/tests/integration/speedtest-server.py" "$p_st" 2>"$logs/speedtest-server.log" &
st_pid=$!
log "speed test server on 127.0.0.1:$p_st (10.0.2.2:$p_st in the VM)"
# Orange (#425): the other end of eth3, an Orange-like line on VLAN 832. Passed as ORBO_TEST_ORANGE.
python3 "$root/tests/integration/orange-peer.py" "$p_og" "$p_og_here" "$p_og_vm" 2>"$logs/orange-peer.log" &
og_pid=$!
# public address (#426): a local HTTPS stand-in for RIPEstat, one port per uplink (ORBO_TEST_PUBIP_PORTS).
# Its self-signed certificate is trusted by the VM only during the test.
p_ip1=$(free_port)
p_ip2=$(free_port)
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 30 -subj /CN=stat.orbo.test \
  -addext subjectAltName=DNS:stat.orbo.test -keyout "$work/pubip.key" -out "$work/pubip.crt" 2>/dev/null
python3 "$root/tests/integration/pubip-server.py" "$work/pubip.crt" "$work/pubip.key" "$p_ip1" "$p_ip2" 2>"$logs/pubip-server.log" &
pubip_pid=$!
vm 'cat >/tmp/orbo-src/pubip-test.crt' <"$work/pubip.crt"
# A test that ends by putting the network back (mesh.uc) can finish while SSH is still coming back: without
# this, every test after it failed within a second. A router that stays unreachable still fails them.
ssh_back() {
  i=0
  until vm true >/dev/null 2>&1; do
    i=$((i + 1))
    [ "$i" -lt 30 ] || { log "SSH does not answer (30 tries)"; return 1; }
    sleep 1
  done
  [ "$i" = 0 ] || log "SSH back after $i tries"
}
# router packages (#403): what the setup wizard does on a router (orbo.packages want). The router tests below
# need them. netifd restarts for WireGuard, so poll through new sessions.
# router_ready: nothing left to install, the four asked for by name, netifd knows WireGuard, LAN up.
router_ready() {
  vm "ubus call orbo.packages wanted | grep -q '\"state\": \"none\"' && ! pidof apk >/dev/null &&
    [ \"\$(grep -cE '^(mwan3|sqm-scripts|wireguard-tools|https-dns-proxy)$' /etc/apk/world)\" = 4 ] &&
    ubus call network get_proto_handlers | grep -q '\"wireguard\"' && ifstatus lan | grep -q '\"up\": true'" 2>/dev/null
}
wait_router_ready() {
  deadline=$(( $(date +%s) + 600 ))
  until router_ready; do
    [ "$(date +%s)" -lt "$deadline" ] || return 1
    sleep 5
  done
}
router_pkgs_log() {
  vm 'ubus call orbo.packages wanted; cat /etc/orbo/packages.json /tmp/orbo/packages/wanted.json; grep orbo-packages /etc/crontabs/root;
    for d in /tmp/orbo/packages/jobs/*/; do echo "== $d rc=$(cat "$d/rc" 2>&1)"; cat "$d/meta.json" "$d/log"; done; logread | grep orbo-packages; cat /etc/apk/world' >"$1" 2>&1 || true
}
vm "ubus call orbo.packages want '{\"features\":[\"mwan3\",\"sqm\",\"wireguard\",\"doh\"]}'" >/dev/null 2>&1 || true
t0=$(date +%s)
if wait_router_ready; then
  pass "router packages installed on demand ($(( $(date +%s) - t0 )) s)"
else
  router_pkgs_log "$logs/apk-router-packages.log"
  fail "router packages installed on demand (see apk-router-packages.log)"
fi
vm "grep -q orbo-packages /etc/crontabs/root" && fail "router packages: no cron line once installed" || pass "router packages: no cron line once installed"
# mesh networks (#367), for meshnet.uc: the VXLAN package the way the UI installs it. netifd must know the
# protocol afterwards (the job restarts the network, so poll through new sessions). ip-full and kmod-veth are
# only for the test's network namespace.
deadline=$(( $(date +%s) + 420 ))
until vm "ubus call network get_proto_handlers | grep -q '\"vxlan6\"' && ifstatus lan | grep -q '\"up\": true'" 2>/dev/null; do
  [ "$(date +%s)" -lt "$deadline" ] || break
  # Started again when it failed (a download): refused while the job runs.
  vm "[ -e /lib/netifd/proto/vxlan.sh ] || ubus call orbo.packages install '{\"feature\":\"vxlan\"}'" >/dev/null 2>&1 || true
  sleep 10
done
vm 'for d in /tmp/orbo/packages/jobs/*/; do echo "== $d rc=$(cat "$d/rc" 2>&1)"; cat "$d/meta.json" "$d/log"; done; ls -l /lib/netifd/proto/; lsmod | grep vxlan' >"$logs/apk-vxlan.log" 2>&1 || true
vm "ubus call network get_proto_handlers | grep -q '\"vxlan6\"'" 2>/dev/null &&
  pass "feature vxlan: installed, netifd knows vxlan6" || fail "feature vxlan: installed, netifd knows vxlan6 (see apk-vxlan.log)"
# Free (#425), for free.uc: what makes the IPv4 tunnel, the way the UI installs it. netifd restarts after each.
for f in map dslite; do
  deadline=$(( $(date +%s) + 420 ))
  until vm "ubus call network get_proto_handlers | grep -q '\"$f\"' && ifstatus lan | grep -q '\"up\": true'" 2>/dev/null; do
    [ "$(date +%s)" -lt "$deadline" ] || break
    vm "[ -e /lib/netifd/proto/$f.sh ] || ubus call orbo.packages install '{\"feature\":\"$f\"}'" >/dev/null 2>&1 || true
    sleep 10
  done
  vm "ubus call network get_proto_handlers | grep -q '\"$f\"'" 2>/dev/null &&
    pass "feature $f: installed, netifd knows it" || fail "feature $f: installed, netifd knows it (see apk-free.log)"
done
vm 'for d in /tmp/orbo/packages/jobs/*/; do echo "== $d rc=$(cat "$d/rc" 2>&1)"; cat "$d/meta.json" "$d/log"; done; ls -l /lib/netifd/proto/' >"$logs/apk-free.log" 2>&1 || true
deadline=$(( $(date +%s) + 180 ))
until vm 'apk add ip-full kmod-veth' >"$logs/apk-netns.log" 2>&1; do
  [ "$(date +%s)" -lt "$deadline" ] || { fail "cannot install ip-full and kmod-veth (see apk-netns.log)"; break; }
  sleep 10
done
# router/tests/*.sh run with sh, router/tests/*.uc with ucode; exit 0 = pass.
for t in "$root"/router/tests/*.sh "$root"/router/tests/*.uc; do
  [ -f "$t" ] || continue
  name=$(basename "$t")
  case "$name" in *.uc) runner='ucode' ;; *) runner='sh' ;; esac
  tlog="$logs/router-test-${name%.*}.log"
  # No dnsmasq restart between tests (#141): Orbo makes procd always respawn it, so the dozens of
  # dhcp applies in the suite must leave DNS working on their own.
  ssh_back || true
  t0=$(date +%s)
  if vm "cd /tmp/orbo-src && ORBO_SRC=/tmp/orbo-src ORBO_TEST_HTTP=http://10.0.2.2:$p_st ORBO_TEST_ORANGE=http://10.0.2.2:$p_og ORBO_TEST_PUBIP_PORTS='$p_ip1 $p_ip2' $runner /tmp/orbo-src/tests/$name" >"$tlog" 2>&1; then
    pass "router/tests/$name ($(( $(date +%s) - t0 )) s)"
  else
    fail "router/tests/$name"
    sed 's/^/    /' "$tlog"
    echo "    --- logread without dropbear (last 25 lines)"
    vm "logread | grep -v dropbear | tail -n 25" 2>&1 | sed "s/^/    /"
  fi
done

# --- remove and reinstall -------------------------------------------------------

# feed_check <when>: can the VM still reach the package feeds? Logged (with the network state
# when not), so a later apk failure shows whether the network broke before or during it.
feed_check() {
  feed=$(vm "grep -h '^http' /etc/apk/repositories.d/*.list /etc/apk/repositories 2>/dev/null | head -n1")
  case "$feed" in *.adb) ;; *) feed="$feed/packages.adb" ;; esac
  if vm "uclient-fetch -q -T 20 -O /dev/null '$feed'" >/dev/null 2>&1; then
    log "feeds reachable $1"
  else
    log "feeds NOT reachable $1 ($feed)"
    net_diag
  fi
}

vm '/etc/init.d/dnsmasq restart' >/dev/null 2>&1 || true
feed_check "before removal"
cert_before=$(vm 'md5sum /etc/orbo/orbo.crt' 2>/dev/null | cut -d' ' -f1)
luci_before=$(vm 'uci show uhttpd.main')
# casting and printers (#362): what Orbo adds when the reflector is on, to check that removal takes it.
vm "uci set orbo.mdns=mdns; uci set orbo.mdns.reflect=1; uci commit orbo
  uci set firewall.orbo_mdns_iot=rule; uci set firewall.orbo_mdns_iot.src=iot; uci set firewall.orbo_mdns_iot.dest_port=5353
  uci set firewall.orbo_mdns_iot.proto=udp; uci set firewall.orbo_mdns_iot.target=ACCEPT
  uci set firewall.orbo_mdns_iot_fwd=forwarding; uci set firewall.orbo_mdns_iot_fwd.src=lan; uci set firewall.orbo_mdns_iot_fwd.dest=iot
  uci commit firewall" >/dev/null 2>&1 || true
vm 'apk del orbo' >"$logs/apk-del.log" 2>&1 && pass "apk del orbo" || fail "apk del orbo (see apk-del.log)"
installed wpad-basic-mbedtls && pass "wpad-basic-mbedtls still installed after apk del orbo" || fail "wpad-basic-mbedtls still installed after apk del orbo"
[ -z "$(vm 'uci -q get uhttpd.orbo' || true)" ] && pass "uhttpd.orbo removed" || fail "uhttpd.orbo removed"
[ "$(vm 'uci show uhttpd.main')" = "$luci_before" ] && pass "uhttpd.main unchanged" || fail "uhttpd.main unchanged"
sleep 3
code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "http://127.0.0.1:$p_http/" || true)
[ "$code" = 000 ] && pass "8888 closed after removal" || fail "8888 closed after removal (got $code)"
expect_code "LuCI still answers on 80 after removal" 200 "http://127.0.0.1:$p_luci/"
# traffic (#41): removal takes the sampler's cron line and nftables table with it.
vm "grep -q orbo-traffic /etc/crontabs/root" && fail "traffic cron line removed" || pass "traffic cron line removed"
vm "nft list table inet orbo" >/dev/null 2>&1 && fail "nft table inet orbo removed" || pass "nft table inet orbo removed"
vm "[ ! -e /tmp/orbo/traffic ]" && pass "traffic RAM data removed" || fail "traffic RAM data removed"
# connection quality (#254): removal takes the cron line and the RAM samples with it.
vm "grep -q orbo-quality /etc/crontabs/root" && fail "quality cron line removed" || pass "quality cron line removed"
vm "[ ! -e /tmp/orbo/quality ]" && pass "quality RAM data removed" || fail "quality RAM data removed"
# wi-fi sync (#354): removal takes the cron line with it.
vm "grep -q orbo-wifisync /etc/crontabs/root" && fail "wifisync cron line removed" || pass "wifisync cron line removed"
# guest access (#359): removal takes the cron line and the ntpd hook with it.
vm "grep -q orbo-guestpass /etc/crontabs/root" && fail "guest access cron line removed" || pass "guest access cron line removed"
vm "[ ! -e /etc/hotplug.d/ntp/90-orbo-clock ]" && pass "ntpd hook removed" || fail "ntpd hook removed"
# wi-fi schedules (#360): removal takes the cron line with it.
vm "grep -q orbo-cables /etc/crontabs/root" && fail "cables cron line removed" || pass "cables cron line removed"
vm "grep -q orbo-wifischedule /etc/crontabs/root" && fail "wifischedule cron line removed" || pass "wifischedule cron line removed"
# lights (#400): removal takes the cron line and the boot link with it.
vm "grep -q orbo-leds /etc/crontabs/root" && fail "lights cron line removed" || pass "lights cron line removed"
vm "ls /etc/rc.d/*orbo-leds" >/dev/null 2>&1 && fail "lights boot link removed" || pass "lights boot link removed"
# poe (#402): removal takes the cron line with it.
vm "grep -q orbo-poe /etc/crontabs/root" && fail "poe cron line removed" || pass "poe cron line removed"
# wi-fi quality (#355): removal takes the cron line with it.
vm "grep -q orbo-wifiquality /etc/crontabs/root" && fail "wifiquality cron line removed" || pass "wifiquality cron line removed"
# data allowance (#363): removal takes the cron line, the cut-off table and the boot link with it.
vm "grep -q orbo-allowance /etc/crontabs/root" && fail "allowance cron line removed" || pass "allowance cron line removed"
vm "nft list table inet orbo_allowance" >/dev/null 2>&1 && fail "nft table inet orbo_allowance removed" || pass "nft table inet orbo_allowance removed"
vm "ls /etc/rc.d/*orbo-allowance" >/dev/null 2>&1 && fail "allowance boot link removed" || pass "allowance boot link removed"
# dns (#56): removal takes the DNS cron line and RAM data with it, and leaves dnsmasq without Orbo's options.
vm "grep -q orbo-dns /etc/crontabs/root" && fail "dns cron line removed" || pass "dns cron line removed"
vm "[ ! -e /tmp/orbo/dns ]" && pass "dns RAM data removed" || fail "dns RAM data removed"
vm "uci show dhcp | grep -q 'orbo-blocklist\\|orbo-dns-query'" && fail "dnsmasq options of Orbo removed" || pass "dnsmasq options of Orbo removed"
# parental (#58): removal takes the table, the cron lines, the fw4 include and the boot link with it.
vm "nft list table inet orbo_parental" >/dev/null 2>&1 && fail "nft table inet orbo_parental removed" || pass "nft table inet orbo_parental removed"
vm "grep -q orbo-parental /etc/crontabs/root" && fail "parental cron lines removed" || pass "parental cron lines removed"
vm "[ ! -e /usr/share/nftables.d/ruleset-post/90-orbo-parental.nft ]" && pass "parental fw4 include removed" || fail "parental fw4 include removed"
vm "ls /etc/rc.d/*orbo-parental" >/dev/null 2>&1 && fail "parental boot link removed" || pass "parental boot link removed"
# device approval (#358): the table, the include, the boot link and the RAM state go.
vm "nft list table inet orbo_approval" >/dev/null 2>&1 && fail "nft table inet orbo_approval removed" || pass "nft table inet orbo_approval removed"
vm "ls /etc/rc.d/*orbo-approval /usr/share/nftables.d/ruleset-post/91-orbo-approval.nft /tmp/orbo/approval" 2>/dev/null | grep -q . && fail "device approval files removed" || pass "device approval files removed"
# mesh networks (#419)
vm "nft list table inet orbo_mesh || ls /usr/share/nftables.d/ruleset-post/92-orbo-mesh.nft" >/dev/null 2>&1 && fail "mesh networks: the nft table and its include removed" || pass "mesh networks: the nft table and its include removed"
vm "ls /etc/rc.d/*orbo-smb-users" >/dev/null 2>&1 && fail "SMB users boot link removed" || pass "SMB users boot link removed"
# mdns (#317): the sync service's boot link and Orbo's umdns services go with the package.
vm "ls /etc/rc.d/*orbo-mdns" >/dev/null 2>&1 && fail "mdns boot link removed" || pass "mdns boot link removed"
vm "[ ! -e /etc/umdns/orbo.json ]" && pass "umdns services of Orbo removed" || fail "umdns services of Orbo removed"
# casting and printers (#362): the boot link, the setting, avahi's config and the firewall sections go.
vm "ls /etc/rc.d/*orbo-reflector" >/dev/null 2>&1 && fail "reflector boot link removed" || pass "reflector boot link removed"
vm "[ ! -e /var/etc/orbo-avahi.conf ] && ! uci -q get orbo.mdns" >/dev/null 2>&1 && pass "reflector setting removed" || fail "reflector setting removed"
# TV box port (#425)
vm "ls /etc/rc.d/*orbo-tv /etc/init.d/orbo-tv" >/dev/null 2>&1 && fail "TV box port: service removed" || pass "TV box port: service removed"
vm "uci show firewall | grep -q orbo_mdns_" && fail "reflector firewall sections removed" || pass "reflector firewall sections removed"
vm "[ ! -e /tmp/orbo/parental ]" && pass "parental RAM state removed" || fail "parental RAM state removed"
vm "fw4 -q reload && nft list table inet fw4" >/dev/null 2>&1 && pass "firewall reloads after removal" || fail "firewall reloads after removal"
# speedtest (#61): the runner and its RAM results go with the package.
vm "[ ! -e /usr/libexec/orbo-speedtest ] && [ ! -e /tmp/orbo/speedtest ]" && pass "speed test runner and RAM results removed" || fail "speed test runner and RAM results removed"
# public address (#426): the runner, its hooks and the RAM results go with the package.
vm "[ ! -e /usr/libexec/orbo-pubip ] && [ ! -e /etc/hotplug.d/iface/95-orbo-pubip ] && [ ! -e /etc/hotplug.d/ntp/95-orbo-pubip ] && [ ! -e /tmp/orbo/pubip ]" && pass "public address: runner, hooks and results removed" || fail "public address: runner, hooks and results removed"
# scheduled speed tests (#397): the script and its cron line go too.
vm "[ -e /usr/libexec/orbo-speedsched ] || grep -q orbo-speedsched /etc/crontabs/root" && fail "scheduled speed tests removed" || pass "scheduled speed tests removed"
# terminal (#202): the watchdog goes with the package; no ttyd of Orbo's is left listening.
vm "[ ! -e /usr/libexec/orbo-terminal ] && ! grep -q ':22BA 00000000:0000 0A' /proc/net/tcp" && pass "terminal watchdog removed, nothing on 8890" || fail "terminal watchdog removed, nothing on 8890"
# procd (#141): procd's respawn retry is back to its default (only Orbo's value goes).
[ -z "$(vm "uci -q show system | grep 'respawn_retry'" || true)" ] && pass "respawn retry removed" || fail "respawn retry removed"
# apps (#78): removal takes the collector's cron line and RAM counters with it.
vm "grep -q orbo-apps /etc/crontabs/root" && fail "apps cron line removed" || pass "apps cron line removed"
vm "[ ! -e /tmp/orbo/apps ] && [ ! -e /usr/libexec/orbo-apps ]" && pass "apps collector and RAM data removed" || fail "apps collector and RAM data removed"
# notifications (#253): the cron line, the sender and the RAM queue go; the settings (secrets, 0600) stay.
vm "grep -q orbo-notify /etc/crontabs/root" && fail "notifications cron line removed" || pass "notifications cron line removed"
vm "[ ! -e /usr/libexec/orbo-notify ]" && pass "notification sender removed" || fail "notification sender removed"
vm "[ ! -e /tmp/orbo/notify ]" && pass "notification queue removed" || { fail "notification queue removed"; vm "ls -la /tmp/orbo/notify; cat /tmp/orbo/notify/*.json" 2>&1 | sed 's/^/    /'; }

# self-update (#225): apk handles the feed list and the key as conffiles; log what removal left.
log "after apk del: $(vm 'ls /etc/apk/repositories.d/ /etc/apk/keys/ 2>&1' | tr '\n' ' ')"
# Reinstall the way the manual steps of docs/install.md leave a router: the feed already in
# customfeeds.list. The package's orbo.list must then not list it a second time.
orbo_feed=https://homelabki.github.io/Orbo/feed/packages.adb
vm "echo '$orbo_feed' >> /etc/apk/repositories.d/customfeeds.list"

feed_check "after removal"
apk_install "$logs/apk-readd.log" "/tmp/orbo-apk/$apk_file" && pass "reinstall" || fail "reinstall (see apk-readd.log)"
if [ "$(vm "cat /etc/apk/repositories.d/*.list | grep -c '^[[:space:]]*$orbo_feed'" || true)" = 1 ]; then
  pass "Orbo feed listed once when customfeeds.list already has it"
else
  fail "Orbo feed listed once when customfeeds.list already has it: $(vm 'grep -H . /etc/apk/repositories.d/*.list' | tr '\n' ' ')"
fi
vm "grep -q '^# already in customfeeds.list: $orbo_feed' /etc/apk/repositories.d/orbo.list" &&
  pass "orbo.list says where the feed already is" || fail "orbo.list says where the feed already is: $(vm 'cat /etc/apk/repositories.d/orbo.list' | tr '\n' ' ')"
vm "apk update" >"$logs/apk-update-orbo.log" 2>&1 && ! grep -q 'Orbo/feed.*\(WARNING\|ERROR\|UNTRUSTED\)' "$logs/apk-update-orbo.log" &&
  pass "apk update with the Orbo feed from customfeeds.list" || fail "apk update with the Orbo feed from customfeeds.list (see apk-update-orbo.log)"
vm "sed -i '\\|$orbo_feed|d' /etc/apk/repositories.d/customfeeds.list" || true
expect_code "8888 serves / after reinstall" 200 "http://127.0.0.1:$p_http/"
expect_code "8889 serves / after reinstall" 200 "https://127.0.0.1:$p_https/"
[ "$(vm 'md5sum /etc/orbo/orbo.crt' | cut -d' ' -f1)" = "$cert_before" ] && pass "certificate kept across reinstall" || fail "certificate kept across reinstall"
# traffic (#41): the cron line comes back once.
[ "$(vm "grep -c '/usr/libexec/orbo-traffic sample' /etc/crontabs/root")" = 1 ] && pass "traffic cron line back once after reinstall" || fail "traffic cron line back once after reinstall"
# connection quality (#254): the cron line comes back once.
[ "$(vm "grep -c '/usr/libexec/orbo-quality sample' /etc/crontabs/root")" = 1 ] && pass "quality cron line back once after reinstall" || fail "quality cron line back once after reinstall"
# wi-fi sync (#354): the cron line comes back once.
[ "$(vm "grep -c '/usr/libexec/orbo-wifisync tick' /etc/crontabs/root")" = 1 ] && pass "wifisync cron line back once after reinstall" || fail "wifisync cron line back once after reinstall"
# guest access (#359): the cron line comes back once.
[ "$(vm "grep -c '/usr/libexec/orbo-guestpass tick' /etc/crontabs/root")" = 1 ] && pass "guest access cron line back once after reinstall" || fail "guest access cron line back once after reinstall"
# wi-fi schedules (#360): the cron line comes back once.
[ "$(vm "grep -c '/usr/libexec/orbo-cables sample' /etc/crontabs/root")" = 1 ] && pass "cables cron line back once after reinstall" || fail "cables cron line back once after reinstall"
[ "$(vm "grep -c '/usr/libexec/orbo-wifischedule tick' /etc/crontabs/root")" = 1 ] && pass "wifischedule cron line back once after reinstall" || fail "wifischedule cron line back once after reinstall"
# lights (#400): the cron line comes back once.
[ "$(vm "grep -c '/usr/libexec/orbo-leds tick' /etc/crontabs/root")" = 1 ] && pass "lights cron line back once after reinstall" || fail "lights cron line back once after reinstall"
# poe (#402): the cron line comes back once.
[ "$(vm "grep -c '/usr/libexec/orbo-poe tick' /etc/crontabs/root")" = 1 ] && pass "poe cron line back once after reinstall" || fail "poe cron line back once after reinstall"
# wi-fi quality (#355): the cron line comes back once.
[ "$(vm "grep -c '/usr/libexec/orbo-wifiquality sample' /etc/crontabs/root")" = 1 ] && pass "wifiquality cron line back once after reinstall" || fail "wifiquality cron line back once after reinstall"
# dns (#56): the cron line comes back once; https-dns-proxy is taken over again (no instance, dnsmasq untouched).
[ "$(vm "grep -c '/usr/libexec/orbo-dns tick' /etc/crontabs/root")" = 1 ] && pass "dns cron line back once after reinstall" || fail "dns cron line back once after reinstall"
vm "uci show dhcp | grep -q '#505[34]\\|doh_backup'" && fail "dnsmasq not redirected to https-dns-proxy after reinstall" || pass "dnsmasq not redirected to https-dns-proxy after reinstall"
# procd (#141): respawn retry 0 is set again, in one service section.
[ "$(vm "uci -q show system | grep -c \"respawn_retry='0'\"")" = 1 ] && pass "respawn retry 0 back once after reinstall" || fail "respawn retry 0 back once after reinstall"
# apps (#78): the cron line comes back once.
[ "$(vm "grep -c '/usr/libexec/orbo-apps collect' /etc/crontabs/root")" = 1 ] && pass "apps cron line back once after reinstall" || fail "apps cron line back once after reinstall"

# The documented uninstall: a plain apk del, stock wpad stays.
vm 'apk del orbo' >"$logs/apk-uninstall.log" 2>&1 && pass "apk del orbo (uninstall)" || fail "apk del orbo (uninstall, see apk-uninstall.log)"
installed orbo && fail "orbo removed by the uninstall command" || pass "orbo removed by the uninstall command"
installed wpad-basic-mbedtls && pass "wpad-basic-mbedtls still installed after uninstall" || fail "wpad-basic-mbedtls still installed after uninstall"
expect_code "LuCI still answers on 80 after uninstall" 200 "http://127.0.0.1:$p_luci/"

# --- upgrade from 1.7 (#403) ----------------------------------------------------------
# Up to 1.7 orbo depended on the router packages: apk removes them in the transaction that upgrades it. A
# router must end up with them again, by itself, with its settings, and with DNS working meanwhile and after.
for p in $router_pkgs; do
  installed "$p" && pass "$p stays after apk del orbo" || fail "$p stays after apk del orbo"
done
old_url=https://github.com/homelabki/Orbo/releases/download/v1.7.0/orbo-1.7.0-r1.apk
old_sha=8a21b5321ccb29569852274b700866b349298694dc3011610b00c9e23afc2669
if curl -fsSL --retry 5 --retry-all-errors -o "$work/orbo-old.apk" "$old_url" && echo "$old_sha  $work/orbo-old.apk" | sha256sum -c - >/dev/null; then
  vm 'cat > /tmp/orbo-old.apk' < "$work/orbo-old.apk"
  vm "apk del $router_pkgs; rm -f /etc/config/sqm /etc/config/mwan3 /etc/config/https-dns-proxy" >"$logs/apk-del-router.log" 2>&1 || true
  apk_install "$logs/apk-old.log" /tmp/orbo-old.apk && pass "upgrade: Orbo 1.7.0 installed" || fail "upgrade: Orbo 1.7.0 installed (see apk-old.log)"
  # A router that uses them: SQM on, DNS over HTTPS on (set as orbo.dns does).
  vm 'uci set orbo.main.configured=1; uci -q delete orbo.mesh; uci commit orbo
    uci set sqm.orbo_up=queue; uci set sqm.orbo_up.enabled=1; uci set sqm.orbo_up.interface=eth1; uci set sqm.orbo_up.download=90000
    uci set sqm.orbo_up.upload=20000; uci set sqm.orbo_up.qdisc=cake; uci set sqm.orbo_up.script=piece_of_cake.qos; uci commit sqm
    uci set https-dns-proxy.orbo_doh1=https-dns-proxy; uci set https-dns-proxy.orbo_doh1.resolver_url=https://dns.quad9.net/dns-query
    uci set https-dns-proxy.orbo_doh1.bootstrap_dns=9.9.9.9,149.112.112.112; uci set https-dns-proxy.orbo_doh1.listen_addr=127.0.0.1
    uci set https-dns-proxy.orbo_doh1.listen_port=5053; uci commit https-dns-proxy
    uci set dhcp.@dnsmasq[0].noresolv=1; uci -q delete dhcp.@dnsmasq[0].server; uci add_list dhcp.@dnsmasq[0].server="127.0.0.1#5053"; uci commit dhcp
    k=$(wg genkey); uci set network.wg0=interface; uci set network.wg0.proto=wireguard; uci set network.wg0.private_key="$k"
    uci set network.wg0.listen_port=51820; uci add_list network.wg0.addresses=10.8.0.1/24; uci commit network; /etc/init.d/network reload
    /etc/init.d/https-dns-proxy restart; /etc/init.d/dnsmasq restart; sleep 5; nslookup openwrt.org 127.0.0.1' >"$logs/upgrade-before.log" 2>&1 &&
    pass "upgrade: DNS over HTTPS answers with 1.7.0" || log "note: DNS over HTTPS does not answer from this host, see upgrade-before.log"
  conf_sum() { vm 'for c in sqm mwan3 network; do uci show $c; done | md5sum' 2>/dev/null; }
  conf_before=$(conf_sum)
  apk_install "$logs/apk-upgrade.log" "/tmp/orbo-apk/$apk_file" && pass "upgrade: from 1.7.0 to this build" || fail "upgrade: from 1.7.0 to this build (see apk-upgrade.log)"
  t0=$(date +%s)
  if wait_router_ready; then
    pass "upgrade: the router packages are back on their own ($(( $(date +%s) - t0 )) s after apk)"
  else
    fail "upgrade: the router packages are back on their own (see apk-restore.log)"
  fi
  router_pkgs_log "$logs/apk-restore.log"
  for p in $router_pkgs; do
    installed "$p" && pass "upgrade: $p installed" || fail "upgrade: $p installed"
  done
  [ "$(conf_sum)" = "$conf_before" ] && pass "upgrade: SQM, dual WAN and network settings unchanged" || fail "upgrade: SQM, dual WAN and network settings unchanged"
  vm 'uci show https-dns-proxy.orbo_doh1.resolver_url | grep -q quad9' && pass "upgrade: DNS over HTTPS provider kept" || fail "upgrade: DNS over HTTPS provider kept"
  vm 'i=0; until wg show wg0 >/dev/null 2>&1 && ifstatus wg0 | grep -q "\"up\": true"; do i=$((i+1)); [ $i -lt 12 ] || exit 1; sleep 5; done' >/dev/null 2>&1 &&
    pass "upgrade: the WireGuard tunnel is up" || fail "upgrade: the WireGuard tunnel is up: $(vm 'ifstatus wg0; wg show; lsmod | grep wireguard' 2>&1 | tr '\n' ' ')"
  vm 'tc qdisc show dev eth1 | grep -q cake' && pass "upgrade: SQM shapes eth1" || fail "upgrade: SQM shapes eth1: $(vm 'tc qdisc show dev eth1; logread | grep -i sqm | tail -n 5' 2>&1 | tr '\n' ' ')"
  vm 'ls /etc/rc.d/S*mwan3 /etc/rc.d/S*sqm /etc/rc.d/S*https-dns-proxy' >/dev/null 2>&1 && pass "upgrade: their services start at boot" || fail "upgrade: their services start at boot"
  vm 'i=0; until nslookup openwrt.org 127.0.0.1; do i=$((i+1)); [ $i -lt 12 ] || exit 1; sleep 5; done' >"$logs/upgrade-dns.log" 2>&1 &&
    pass "upgrade: names resolve" || fail "upgrade: names resolve (see upgrade-dns.log)"
  vm "ls /etc/config/*.apk-new /var/cache/apk/*.apk" 2>/dev/null | grep -qE '(sqm|mwan3|https-dns-proxy)' && fail "upgrade: no leftovers" || pass "upgrade: no leftovers"
else
  fail "upgrade: cannot fetch Orbo 1.7.0 ($old_url)"
fi

# --- wrap up ------------------------------------------------------------------------

vm 'logread' >"$logs/logread.txt" 2>&1 || true
vm 'cat /etc/apk/world; echo; uci show uhttpd' >"$logs/state.txt" 2>&1 || true
vm 'poweroff' >/dev/null 2>&1 || true

log "done in $(( $(date +%s) - started )) s, $failures failure(s); logs in build/integration-logs/"
[ "$failures" -eq 0 ]
