#!/bin/sh
# Copyright 2026 The Orbo authors
# SPDX-License-Identifier: Apache-2.0
#
# Host tests for orbo-tailscale's router scripts (#230): the unpack step, the tailscale and
# tailscaled wrappers and the init script, with a stand-in binary (a shell script) and procd
# stubs. The real binary is aarch64 and the QEMU suite runs x86/64, so this is where the
# boot logic is tested. Needs sh, gzip, sha256sum, df.
#   package/orbo-tailscale/tests/run.sh
#   ORBO_TEST_SH="busybox sh" busybox sh package/orbo-tailscale/tests/run.sh   (the router's shell)
set -u

here=$(cd "$(dirname "$0")" && pwd)
files=$here/../files
unpack=$files/usr/libexec/orbo-tailscale-unpack
# The shell the scripts under test run with (their #!/bin/sh on the router is BusyBox ash).
SH=${ORBO_TEST_SH:-sh}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
failures=0
pass() { echo "PASS $*"; }
fail() { echo "FAIL $*"; failures=$((failures + 1)); }
check() { # <description> <command...>
  d=$1; shift
  if "$@"; then pass "$d"; else fail "$d"; fi
}

# A package as installed: the stand-in binary prints the name it runs as and its arguments.
mkpkg() { # <src-dir> <marker>
  mkdir -p "$1"
  printf '#!/bin/sh\necho "%s ${0##*/} $*"\n' "$2" > "$tmp/bin"
  gzip -9 -n -c "$tmp/bin" > "$1/tailscaled.gz"
  echo "$(sha256sum "$tmp/bin" | cut -d' ' -f1)  tailscaled" > "$1/tailscaled.sha256"
  wc -c < "$tmp/bin" | tr -d ' ' > "$1/tailscaled.size"
}
export ORBO_TS_SRC="$tmp/src" ORBO_TS_DIR="$tmp/ram" ORBO_TS_RESERVE_KB=0 ORBO_TS_LOCK_WAIT=2
mkpkg "$tmp/src" v1
# unpack: the script under test, run with $SH (also what the wrappers and the init script call).
printf '#!/bin/sh\nexec %s "%s" "$@"\n' "$SH" "$unpack" > "$tmp/unpack"
chmod +x "$tmp/unpack"
unpack=$tmp/unpack

# --- unpack -------------------------------------------------------------------------------------
out=$("$unpack" 2>"$tmp/err")
check "unpack prints the binary's path" [ "$out" = "$tmp/ram/tailscaled" ]
check "unpacked binary is executable" [ -x "$tmp/ram/tailscaled" ]
check "tailscale symlink next to it" [ "$(readlink "$tmp/ram/tailscale")" = tailscaled ]
check "checksum recorded" [ "$(cat "$tmp/ram/.sha256")" = "$(cut -d' ' -f1 "$tmp/src/tailscaled.sha256")" ]
check "no lock or temp file left" eval '[ ! -e "$tmp/ram/.lock" ] && [ ! -e "$tmp/ram/tailscaled.new" ]'

# Second call: nothing is unpacked again (the file is not rewritten).
touch -t 200001010000 "$tmp/ram/tailscaled"
"$unpack" > /dev/null 2>&1
check "second call keeps the unpacked copy" [ -z "$(find "$tmp/ram/tailscaled" -newer "$tmp/src/tailscaled.gz")" ]

# Upgrade: a new package (other checksum) is unpacked over the old copy.
mkpkg "$tmp/src" v2
"$unpack" > /dev/null 2>&1
check "upgrade unpacks the new binary" grep -q v2 "$tmp/ram/tailscaled"

# Tampered package: the checksum does not match, nothing runnable is left.
rm -rf "$tmp/ram"
mkpkg "$tmp/src" v3
echo "0000000000000000000000000000000000000000000000000000000000000000  tailscaled" > "$tmp/src/tailscaled.sha256"
if "$unpack" > /dev/null 2>"$tmp/err"; then fail "checksum mismatch is refused"; else pass "checksum mismatch is refused"; fi
check "mismatch message names the checksum" grep -q "checksum mismatch" "$tmp/err"
check "mismatch leaves no binary" eval '[ ! -e "$tmp/ram/tailscaled" ] && [ ! -e "$tmp/ram/tailscaled.new" ]'

# Corrupt gzip.
mkpkg "$tmp/src" v4
echo garbage > "$tmp/src/tailscaled.gz"
if "$unpack" > /dev/null 2>"$tmp/err"; then fail "corrupt archive is refused"; else pass "corrupt archive is refused"; fi
check "corrupt archive leaves no binary" [ ! -e "$tmp/ram/tailscaled" ]

# Incomplete package.
mkpkg "$tmp/src" v5
rm "$tmp/src/tailscaled.size"
if "$unpack" > /dev/null 2>"$tmp/err"; then fail "incomplete package is refused"; else pass "incomplete package is refused"; fi
check "incomplete message says reinstall" grep -q reinstall "$tmp/err"

# Not enough RAM: more reserve than any tmp has.
mkpkg "$tmp/src" v6
if ORBO_TS_RESERVE_KB=999999999999 "$unpack" > /dev/null 2>"$tmp/err"; then
  fail "not enough RAM is refused"
else
  pass "not enough RAM is refused"
fi
check "RAM message gives the sizes" grep -q "KB free" "$tmp/err"
check "no binary without RAM" [ ! -e "$tmp/ram/tailscaled" ]

# A lock left by a killed unpack is taken over after ORBO_TS_LOCK_WAIT seconds.
mkdir -p "$tmp/ram/.lock"
out=$("$unpack" 2>/dev/null)
check "stale lock is taken over" [ "$out" = "$tmp/ram/tailscaled" ]

# Two calls at once (init script and a CLI call at boot) both succeed.
rm -rf "$tmp/ram"
"$unpack" > "$tmp/a" 2>&1 &
"$unpack" > "$tmp/b" 2>&1 &
wait
check "concurrent calls both get the binary" eval '[ "$(cat "$tmp/a")" = "$tmp/ram/tailscaled" ] && [ "$(cat "$tmp/b")" = "$tmp/ram/tailscaled" ]'

# --- wrappers -----------------------------------------------------------------------------------
export ORBO_TS_UNPACK="$unpack"
mkdir -p "$tmp/sbin"
cp "$files/usr/sbin/tailscale" "$tmp/sbin/tailscale"
ln -s tailscale "$tmp/sbin/tailscaled"
check "tailscale runs the CLI" [ "$($SH "$tmp/sbin/tailscale" status --json)" = "v6 tailscale status --json" ]
check "tailscaled runs the daemon" [ "$($SH "$tmp/sbin/tailscaled" --cleanup)" = "v6 tailscaled --cleanup" ]
rm -rf "$tmp/ram"
check "the wrapper unpacks when needed" [ "$($SH "$tmp/sbin/tailscale" version)" = "v6 tailscale version" ]
echo "0000000000000000000000000000000000000000000000000000000000000000  tailscaled" > "$tmp/src/tailscaled.sha256"
if $SH "$tmp/sbin/tailscale" version > /dev/null 2>&1; then fail "the wrapper fails when unpack fails"; else pass "the wrapper fails when unpack fails"; fi
mkpkg "$tmp/src" v7

# --- init script (procd stubs) ------------------------------------------------------------------
# rc.common and procd are not on the host: the stubs record what the script asks procd for.
run_init() { # <uci-values: key=value ...> -- function
  (
    log=$tmp/procd.log
    : > "$log"
    uci_vals=$1
    config_load() { :; }
    config_get() { # <var> <section> <option> [default]
      v=$(printf '%s\n' $uci_vals | sed -n "s/^$3=//p")
      eval "$1=\${v:-\${4:-}}"
    }
    config_get_bool() { config_get "$@"; }
    procd_open_instance() { echo "open" >> "$log"; }
    procd_set_param() { echo "set $*" >> "$log"; }
    procd_append_param() { echo "append $*" >> "$log"; }
    procd_close_instance() { echo "close" >> "$log"; }
    # shellcheck disable=SC1090,SC1091
    . "$files/etc/init.d/tailscale"
    "$2"
  )
}
rm -rf "$tmp/ram"
run_init "port=41642 fw_mode=nftables" start_service > "$tmp/init.out" 2>&1
st=$?
check "start_service succeeds" [ "$st" -eq 0 ]
check "start ran --cleanup on the RAM copy" grep -q "v7 tailscaled --cleanup" "$tmp/init.out"
check "procd command is the RAM copy" grep -qx "set command $tmp/ram/tailscaled" "$tmp/procd.log"
check "port from UCI" grep -qx "append command --port 41642" "$tmp/procd.log"
check "default state file" grep -qx "append command --state /etc/tailscale/tailscaled.state" "$tmp/procd.log"
check "firewall mode from UCI" grep -qx "set env TS_DEBUG_FIREWALL_MODE=nftables" "$tmp/procd.log"
check "no log upload" grep -qx "append env TS_NO_LOGS_NO_SUPPORT=true" "$tmp/procd.log"
check "respawn" grep -qx "set respawn" "$tmp/procd.log"
out=$(run_init "" stop_service 2>&1)
check "stop_service cleans up" [ "$out" = "v7 tailscaled --cleanup" ]

rm -rf "$tmp/ram"
echo "0000000000000000000000000000000000000000000000000000000000000000  tailscaled" > "$tmp/src/tailscaled.sha256"
run_init "" start_service > "$tmp/init.out" 2>&1
st=$?
check "start_service fails when the binary does not check out" [ "$st" -ne 0 ]
check "no instance without a checked binary" [ ! -s "$tmp/procd.log" ]
check "start says why" grep -q "not started" "$tmp/init.out"
out=$(run_init "" stop_service 2>&1)
st=$?
check "stop_service without a binary is quiet and succeeds" eval '[ "$st" -eq 0 ] && [ -z "$out" ]'

# --- package files ------------------------------------------------------------------------------
check "same UCI defaults as OpenWrt's tailscale package" \
  [ "$(sha256sum "$files/etc/config/tailscale" | cut -d' ' -f1)" = f3ab1a4e582a482d7884dcbafbdb9356e5f76aea337f00afb9e73c4b179cfb11 ]
check "sysupgrade keeps the config and the node state" \
  [ "$(cat "$files/lib/upgrade/keep.d/orbo-tailscale")" = "$(printf '/etc/config/tailscale\n/etc/tailscale/')" ]
for f in "$files/usr/libexec/orbo-tailscale-unpack" "$files/usr/sbin/tailscale" "$files/etc/init.d/tailscale" "$here/../postinst" "$here/../postrm"; do
  check "$SH -n $(basename "$f")" $SH -n "$f"
done

echo
[ "$failures" -eq 0 ] && { echo "orbo-tailscale host tests: all passed"; exit 0; }
echo "orbo-tailscale host tests: $failures failed"
exit 1
