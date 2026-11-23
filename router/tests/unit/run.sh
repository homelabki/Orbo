#!/bin/sh
# Copyright 2026 The Orbo authors
# SPDX-License-Identifier: Apache-2.0
#
# Host-side unit tests for the router code. Needs a plain ucode build (no OpenWrt modules):
#   router/tests/unit/run.sh [path/to/ucode]
# CI builds ucode with scripts/ucode-host.sh. Native modules (fs, ubus, uci) are replaced by
# the fakes in router/tests/unit/stubs/, which also emulate rpcd's `uci` object.
set -eu

UCODE=${1:-${UCODE:-ucode}}
here=$(cd "$(dirname "$0")" && pwd)
router=$(cd "$here/../.." && pwd)
status=0

# Compile every router script, with the real modules treated as runtime extensions:
# catches syntax errors in code the fakes do not reach.
compile() {
	if "$UCODE" -L "$router/lib/*.uc" "$1" -o /dev/null "$2"; then
		echo "ok   compile ${2#"$router"/}"
	else
		echo "FAIL compile ${2#"$router"/}"
		status=1
	fi
}
for f in "$router"/ucode/*.uc "$router"/tests/*.uc; do compile -cdynlink=fs,dynlink=ubus,dynlink=uci,dynlink=socket "$f"; done
# traffic (#41): scripts cron runs (router/libexec/)
for f in "$router"/libexec/*; do [ -f "$f" ] && compile -cdynlink=fs,dynlink=ubus,dynlink=uci "$f"; done

for t in "$here"/*.test.uc; do
	echo "== ${t#"$router"/}"
	"$UCODE" -L "$here/stubs" -L "$here" -L "$router/lib/*.uc" "$t" || status=1
done

exit $status
