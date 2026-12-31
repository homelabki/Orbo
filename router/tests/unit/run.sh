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
for f in "$router"/libexec/*; do [ -f "$f" ] && compile -cdynlink=fs,dynlink=ubus,dynlink=uci,dynlink=uloop,dynlink=uclient "$f"; done

# The package strips whole-line comments (scripts/strip-ucode.sh): the stripped files must compile too.
stripped=$(mktemp -d)
mkdir -p "$stripped/lib/orbo" "$stripped/ucode" "$stripped/libexec"
cp "$router"/lib/orbo/*.uc "$stripped/lib/orbo/"
cp "$router"/ucode/*.uc "$stripped/ucode/"
cp "$router"/libexec/* "$stripped/libexec/"
"$router/../scripts/strip-ucode.sh" "$stripped"/lib/orbo/*.uc "$stripped"/ucode/*.uc "$stripped"/libexec/*
for f in "$stripped"/ucode/*.uc "$stripped"/libexec/*; do
	if "$UCODE" -L "$stripped/lib/*.uc" -cdynlink=fs,dynlink=ubus,dynlink=uci,dynlink=uloop,dynlink=uclient -o /dev/null "$f"; then
		echo "ok   compile stripped ${f#"$stripped"/}"
	else
		echo "FAIL compile stripped ${f#"$stripped"/}"
		status=1
	fi
done
rm -rf "$stripped"

# Memory (#403): musl copies a pattern once per repetition of a bound, so /^[a-z]{1,253}$/ alone takes 2.5 MB,
# in rpcd (which loads every plugin) and in each cron job. Four such patterns took 15 MB, on switches and
# access points with 128 MB. Check long lengths with length() (orbo.uciops labels_fit).
if grep -nE '/.*\{([0-9]+,)?(6[5-9]|[7-9][0-9]|[0-9]{3,})\}.*/' "$router"/lib/orbo/*.uc "$router"/ucode/*.uc "$router"/libexec/* | grep -vE '^[^:]*:[0-9]+:[[:space:]]*(//|\*|/\*)'; then
	echo "FAIL a pattern repeats more than 64 times"
	status=1
else
	echo "ok   no pattern repeats more than 64 times"
fi

for t in "$here"/*.test.uc; do
	echo "== ${t#"$router"/}"
	"$UCODE" -L "$here/stubs" -L "$here" -L "$router/lib/*.uc" "$t" || status=1
done

exit $status
