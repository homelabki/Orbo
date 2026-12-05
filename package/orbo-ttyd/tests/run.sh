#!/bin/sh
# Copyright 2026 The Orbo authors
# SPDX-License-Identifier: Apache-2.0
#
# Host tests for the orbo-ttyd binary (#284), run the way Orbo's Terminal runs it
# (router/lib/orbo/terminal.uc argv): it is statically linked, starts, listens on the interface's
# IPv4 address, and keeps running (stock ttyd 1.7.7 with libwebsockets 5.1.0 stopped right after
# "Listening on port", #271); the secret base path, the origin check, the WebSocket upgrade, --once
# and TLS with a PEM EC key like the one Orbo writes. The binary is aarch64: on another host it runs
# under qemu-user (qemu-aarch64-static or qemu-aarch64, or ORBO_TTYD_EMU). Needs curl, openssl.
#   package/orbo-ttyd/tests/run.sh <orbo-ttyd binary>
set -u

[ $# -eq 1 ] || { echo "usage: $0 <orbo-ttyd binary>" >&2; exit 2; }
bin=$1
here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=package/orbo-ttyd/ttyd.env
. "$here/../ttyd.env"

if [ -n "${ORBO_TTYD_EMU+x}" ]; then
  emu=$ORBO_TTYD_EMU
else
  case $(uname -m) in
    aarch64|arm64) emu= ;;
    *) emu=$(command -v qemu-aarch64-static || command -v qemu-aarch64) ||
         { echo "FAIL no qemu-aarch64-static or qemu-aarch64 to run the aarch64 binary"; exit 1; } ;;
  esac
fi

tmp=$(mktemp -d)
pids=
cleanup() {
  for p in $pids; do kill "$p" 2>/dev/null; done
  rm -rf "$tmp"
}
trap cleanup EXIT
failures=0
pass() { echo "PASS $*"; }
fail() { echo "FAIL $*"; failures=$((failures + 1)); }
check() { # <description> <command...>
  d=$1; shift
  if "$@"; then pass "$d"; else fail "$d"; fi
}

# shellcheck disable=SC2086 # $emu is empty or one path
ttyd() { $emu "$bin" "$@"; }
status() { # <url> [curl options]: the HTTP status, 000 when nothing answers
  u=$1; shift
  curl -s -o /dev/null -w '%{http_code}' --max-time 5 "$@" "$u" 2>/dev/null
}
wait_status() { # <want> <seconds> <url> [curl options]
  want=$1; n=$2; shift 2
  i=0
  while [ "$i" -lt "$n" ]; do
    [ "$(status "$@")" = "$want" ] && return 0
    sleep 1; i=$((i + 1))
  done
  return 1
}
alive() { kill -0 "$1" 2>/dev/null; }
gone_within() { # <pid> <seconds>
  i=0
  while [ "$i" -lt "$2" ]; do
    alive "$1" || return 0
    sleep 1; i=$((i + 1))
  done
  return 1
}
# /proc/net/tcp lists 127.0.0.1:<port> listening (state 0A), as orbo.terminal open checks it.
listens_v4() { # <port>
  grep -q "^ *[0-9]*: 0100007F:$(printf '%04X' "$1") 00000000:0000 0A " /proc/net/tcp
}
ws_upgrade() { # <url> <origin>: the status line of a WebSocket upgrade (the connection is held 3 s)
  curl -s -i -N --http1.1 --max-time 3 \
    -H 'Connection: Upgrade' -H 'Upgrade: websocket' -H 'Sec-WebSocket-Version: 13' \
    -H 'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==' -H 'Sec-WebSocket-Protocol: tty' \
    -H "Origin: $2" "$1" 2>/dev/null | head -n 1 | tr -d '\r'
}

port=$((20000 + $$ % 20000))
secret=0123456789abcdef0123456789abcdef
# Orbo's options (router/lib/orbo/terminal.uc argv), on the loopback device.
opts="--port $port --interface lo --base-path /$secret --once --max-clients 1 --check-origin --writable --debug 3 --client-option disableLeaveAlert=true"

# --- the binary ---------------------------------------------------------------------------------
desc=$(file -b "$bin" 2>/dev/null)
check "aarch64 and statically linked ($desc)" \
  eval 'case "$desc" in *"ARM aarch64"*"statically linked"*) true ;; *) false ;; esac'
v=$(ttyd --version 2>&1)
check "--version says $TTYD_VERSION ($v)" eval 'case "$v" in *"$TTYD_VERSION"*) true ;; *) false ;; esac'

# --- HTTP: starts, listens, stays up ------------------------------------------------------------
base=http://127.0.0.1:$port
# shellcheck disable=SC2086
ttyd $opts /bin/sh > "$tmp/http.log" 2>&1 &
pid=$!; pids="$pids $pid"
check "starts and serves the secret path within 20 s" wait_status 200 20 "$base/$secret/"
check "listens on the interface's IPv4 address (/proc/net/tcp)" listens_v4 "$port"
sleep 5
check "still running 5 s later (#271: stock ttyd stopped right after listening)" alive "$pid"
check "404 outside the secret path" [ "$(status "$base/")" = 404 ]
check "a WebSocket from another origin is refused" \
  eval '[ "$(ws_upgrade "$base/$secret/ws" http://evil.example)" != "HTTP/1.1 101 Switching Protocols" ]'
check "still running after the refused WebSocket" alive "$pid"
check "the WebSocket upgrade from its own origin is accepted" \
  eval '[ "$(ws_upgrade "$base/$secret/ws" "$base")" = "HTTP/1.1 101 Switching Protocols" ]'
check "exits when that client leaves (--once)" gone_within "$pid" 10
if alive "$pid"; then kill "$pid" 2>/dev/null; fi
wait "$pid" 2>/dev/null
[ "$failures" -eq 0 ] || { echo "--- ttyd log (HTTP)"; tail -n 30 "$tmp/http.log"; }

# --- TLS with a PEM EC key, as Orbo writes it from its DER certificate --------------------------
f0=$failures
if openssl ecparam -name prime256v1 -genkey -noout -out "$tmp/tls.key" 2>/dev/null &&
  openssl req -new -x509 -key "$tmp/tls.key" -subj /CN=orbo -days 2 -out "$tmp/tls.crt" 2>/dev/null; then
  # shellcheck disable=SC2086
  ttyd $opts --ssl --ssl-cert "$tmp/tls.crt" --ssl-key "$tmp/tls.key" /bin/sh > "$tmp/tls.log" 2>&1 &
  pid=$!; pids="$pids $pid"
  check "serves the secret path over HTTPS within 20 s" wait_status 200 20 "https://127.0.0.1:$port/$secret/" -k
  sleep 3
  check "still running over TLS 3 s later" alive "$pid"
  kill "$pid" 2>/dev/null
  check "stops on TERM" gone_within "$pid" 5
  wait "$pid" 2>/dev/null
else
  fail "openssl could not make a test certificate"
fi
[ "$failures" -eq "$f0" ] || { echo "--- ttyd log (TLS)"; tail -n 30 "$tmp/tls.log"; }

echo
[ "$failures" -eq 0 ] && { echo "orbo-ttyd host tests: all passed"; exit 0; }
echo "orbo-ttyd host tests: $failures failed"
exit 1
