#!/bin/sh
# Copyright 2026 The Orbo authors
# SPDX-License-Identifier: Apache-2.0
#
# strip-ucode.sh FILE...  Drops whole-line comments from ucode sources, in place, for the package
# (the comments are about a fifth of the router code and count against the 1 MB budget).
#
# Only lines that are nothing but a comment go: `// ...` lines and `/* ... */` blocks that start a
# line (a block ending in code keeps that code). The shebang, copyright and SPDX lines stay. Lines
# inside multi-line template literals (`...`) are never touched; trailing comments after code stay.
# router/tests/unit/run.sh compiles every stripped file, and the QEMU suite runs the stripped package.
set -eu

for f in "$@"; do
	tmp="$f.strip.$$"
	awk '
	function scan(s,    i, c, n) {
		# Track multi-line template literals: backticks outside quotes and outside a trailing //.
		n = length(s); sq = 0; dq = 0
		for (i = 1; i <= n; i++) {
			c = substr(s, i, 1)
			if (c == "\\") { i++; continue }
			if (tpl) { if (c == "`") tpl = 0; continue }
			if (sq) { if (c == "\047") sq = 0; continue }
			if (dq) { if (c == "\"") dq = 0; continue }
			if (c == "\047") sq = 1
			else if (c == "\"") dq = 1
			else if (c == "`") tpl = 1
			else if (c == "/" && substr(s, i + 1, 1) == "/") return
		}
	}
	BEGIN { tpl = 0; blk = 0 }
	NR == 1 && /^#!/ { print; next }
	/(SPDX-License-Identifier|Copyright)/ && !tpl && !blk { print; next }
	blk {
		p = index($0, "*/")
		if (!p) next
		blk = 0
		rest = substr($0, p + 2)
		if (rest ~ /^[ \t]*$/) next
		print rest; scan(rest); next
	}
	!tpl && /^[ \t]*\/\// { next }
	!tpl && /^[ \t]*\/\*/ {
		start = index($0, "/*")
		p = index(substr($0, start + 2), "*/")
		if (!p) { blk = 1; next }
		rest = substr($0, start + 2 + p + 1)
		if (rest ~ /^[ \t]*$/) next
		print rest; scan(rest); next
	}
	{ print; scan($0) }
	' "$f" >"$tmp"
	cat "$tmp" >"$f"
	rm -f "$tmp"
done
