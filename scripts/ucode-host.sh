#!/bin/sh
# Copyright 2026 The Orbo authors
# SPDX-License-Identifier: Apache-2.0
#
# Builds a plain host ucode interpreter (no OpenWrt modules) for router/tests/unit:
#   scripts/ucode-host.sh <prefix>      → <prefix>/bin/ucode
# Pinned to the ucode commit of the OpenWrt 25.12.6 release (tag v25.12.6, package/utils/ucode). json-c is built from
# source when the host has no json-c development package. Needs cc, cmake, pkg-config, curl.
set -eu

UCODE_COMMIT=85922056ef7abeace3cca3ab28bc1ac2d88e31b1
JSONC_TAG=json-c-0.18-20240915

prefix=$(mkdir -p "$1" && cd "$1" && pwd)
[ -x "$prefix/bin/ucode" ] && { echo "ucode already built in $prefix"; exit 0; }

for tool in cc cmake pkg-config curl tar; do
	command -v "$tool" >/dev/null || { echo "ucode-host: $tool is required" >&2; exit 1; }
done

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

if ! pkg-config --exists json-c; then
	mkdir "$work/json-c"
	curl -fsSL "https://github.com/json-c/json-c/archive/refs/tags/$JSONC_TAG.tar.gz" | tar xz -C "$work/json-c" --strip-components=1
	cmake -S "$work/json-c" -B "$work/json-c/build" -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$prefix" \
		-DCMAKE_INSTALL_LIBDIR=lib -DBUILD_SHARED_LIBS=OFF -DBUILD_TESTING=OFF -DBUILD_APPS=OFF \
		-DCMAKE_POSITION_INDEPENDENT_CODE=ON >/dev/null
	cmake --build "$work/json-c/build" -j"$(nproc 2>/dev/null || echo 2)" >/dev/null
	cmake --install "$work/json-c/build" >/dev/null
	PKG_CONFIG_PATH="$prefix/lib/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
	export PKG_CONFIG_PATH
fi

mkdir "$work/ucode"
curl -fsSL "https://github.com/jow-/ucode/archive/$UCODE_COMMIT.tar.gz" | tar xz -C "$work/ucode" --strip-components=1
off=""
for m in DEBUG FS IO MATH UBUS UCI RTNL NL80211 RESOLV STRUCT ULOOP LOG SOCKET ZLIB DIGEST; do
	off="$off -D${m}_SUPPORT=OFF"
done
# shellcheck disable=SC2086
cmake -S "$work/ucode" -B "$work/ucode/build" -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$prefix" \
	-DCMAKE_INSTALL_RPATH="$prefix/lib" $off >/dev/null
cmake --build "$work/ucode/build" -j"$(nproc 2>/dev/null || echo 2)" >/dev/null
cmake --install "$work/ucode/build" >/dev/null

"$prefix/bin/ucode" -e 'print("ucode ok\n")'
