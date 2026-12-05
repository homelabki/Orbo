#!/bin/sh
# Copyright 2026 The Orbo authors
# SPDX-License-Identifier: Apache-2.0
#
# Build orbo-ttyd (#284): ttyd statically linked with its own libwebsockets, libuv, json-c, Mbed TLS
# and zlib, so it does not use the router's libwebsockets (stock ttyd 1.7.7 exits at once against
# OpenWrt snapshot's libwebsockets 5.1.0, #271). One .apk per OpenWrt architecture of
# package/orbo-ttyd/ttyd.env, all with the same aarch64 binary.
#   build-ttyd.sh <openwrt-version> <out-dir>
#
# - sources: the pinned tarballs of ttyd.env, each checked against its sha256 (cached in .cache/ttyd)
# - toolchain: the aarch64 musl cross compiler of the OpenWrt SDK (scripts/sdk-fetch.sh, armsr/armv8,
#   aarch64_generic: runs on every aarch64 core); static, -Os, sections garbage-collected, stripped.
#   The recipe follows ttyd's own release binaries (scripts/cross-build.sh in its source).
# - license texts of ttyd and every linked library go into /usr/share/licenses/orbo-ttyd, with a
#   BUILD file (sources, checksums, toolchain, the binary's sha256)
# - the binary is /usr/bin/orbo-ttyd: no clash with OpenWrt's ttyd package (/usr/bin/ttyd), no
#   service, no configuration (Orbo's Terminal starts it for one session at a time)
# - packages: the SDK's host apk mkpkg under fakeroot, named <out-dir>/orbo-ttyd-<version>-<arch>.apk
#   (unsigned: scripts/sign-apk.sh signs); the binary is also left in <out-dir>/bin/orbo-ttyd for
#   package/orbo-ttyd/tests/run.sh
# Every package is checked after it is written (metadata, files, the binary's checksum).
set -eu
umask 022

[ $# -eq 2 ] || { echo "usage: $0 <openwrt-version> <out-dir>" >&2; exit 2; }
owrt=$1; out=$2
root=$(cd "$(dirname "$0")/.." && pwd)
pkg=$root/package/orbo-ttyd
# shellcheck source=package/orbo-ttyd/ttyd.env
. "$pkg/ttyd.env"
name=orbo-ttyd
version=$TTYD_VERSION-r$PKG_RELEASE
work=$root/build/ttyd-work
cache=$root/.cache/ttyd

die() { echo "::error::$*" >&2; exit 1; }
missing=
for t in cmake make curl sha256sum tar bzip2 file; do
  command -v "$t" >/dev/null 2>&1 || missing="$missing $t"
done
[ -z "$missing" ] || die "missing host tools:$missing"
jobs=$(nproc 2>/dev/null || echo 2)

rm -rf "$work"
mkdir -p "$work" "$cache" "$out"
out=$(cd "$out" && pwd)
stage=$work/stage
mkdir -p "$stage"

# --- toolchain ----------------------------------------------------------------------------------
"$root/scripts/sdk-fetch.sh" "$owrt"
sdk=$root/.cache/sdk/sdk
tc=$(find "$sdk/staging_dir" -maxdepth 1 -type d -name 'toolchain-aarch64_*_musl' | head -n 1)
[ -n "$tc" ] || die "no aarch64 musl toolchain in $sdk/staging_dir"
target=aarch64-openwrt-linux-musl
cc=$tc/bin/$target-gcc
[ -x "$cc" ] || die "$cc not found"
[ -n "$(find "$tc" -name libc.a | head -n 1)" ] || die "the SDK toolchain has no static libc (libc.a)"
# OpenWrt's compiler wrapper wants STAGING_DIR; the toolchain is all it needs.
export STAGING_DIR=$tc
export PATH="$tc/bin:$PATH"
gccv=$("$cc" -dumpversion)
echo "toolchain: $(basename "$tc") (gcc $gccv)"

cflags="-Os -pipe -fPIC -ffunction-sections -fdata-sections"
cat > "$work/cross.cmake" <<EOF
set(CMAKE_SYSTEM_NAME Linux)
set(CMAKE_SYSTEM_PROCESSOR aarch64)
set(CMAKE_C_COMPILER "$cc")
set(CMAKE_AR "$tc/bin/$target-ar")
set(CMAKE_RANLIB "$tc/bin/$target-ranlib")
set(CMAKE_STRIP "$tc/bin/$target-strip")
set(CMAKE_FIND_ROOT_PATH "$stage")
set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_PACKAGE ONLY)
EOF

# --- sources ------------------------------------------------------------------------------------
fetch() { # <dir> <url> <sha256>: download (cached), check, unpack into $work/<dir>
  f=$cache/$1-$(basename "$2")
  if ! echo "$3  $f" | sha256sum -c - >/dev/null 2>&1; then
    curl -fsSL --retry 3 "$2" -o "$f.part"
    mv "$f.part" "$f"
  fi
  echo "$3  $f" | sha256sum -c - >/dev/null || die "$(basename "$2") does not match its sha256 in ttyd.env"
  mkdir "$work/$1"
  tar -xf "$f" -C "$work/$1" --strip-components=1
}
fetch zlib "$ZLIB_URL" "$ZLIB_SHA256"
fetch json-c "$JSONC_URL" "$JSONC_SHA256"
fetch libuv "$LIBUV_URL" "$LIBUV_SHA256"
fetch mbedtls "$MBEDTLS_URL" "$MBEDTLS_SHA256"
fetch libwebsockets "$LWS_URL" "$LWS_SHA256"
fetch ttyd "$TTYD_URL" "$TTYD_SHA256"

cm() { # <src-dir> <cmake options...>: configure, build and install into $stage
  d=$1; shift
  cmake -S "$d" -B "$d/build" -Wno-dev -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
    -DCMAKE_TOOLCHAIN_FILE="$work/cross.cmake" \
    -DCMAKE_BUILD_TYPE=MinSizeRel \
    -DCMAKE_INSTALL_PREFIX="$stage" \
    -DCMAKE_INSTALL_LIBDIR=lib \
    -DCMAKE_C_FLAGS="$cflags" \
    "$@"
  cmake --build "$d/build" -j "$jobs"
  cmake --install "$d/build"
}

# --- libraries (static) -------------------------------------------------------------------------
echo "=== zlib $ZLIB_VERSION"
(cd "$work/zlib" && CC=$cc AR=$target-ar RANLIB=$target-ranlib CFLAGS="$cflags" CHOST=$target \
  ./configure --static --prefix="$stage" && make -j "$jobs" install)

echo "=== json-c $JSONC_VERSION"
cm "$work/json-c" -DBUILD_SHARED_LIBS=OFF -DBUILD_STATIC_LIBS=ON -DBUILD_TESTING=OFF -DBUILD_APPS=OFF \
  -DDISABLE_THREAD_LOCAL_STORAGE=ON -DDISABLE_WERROR=ON -DDISABLE_EXTRA_LIBS=ON

echo "=== libuv $LIBUV_VERSION"
cm "$work/libuv" -DLIBUV_BUILD_SHARED=OFF -DLIBUV_BUILD_TESTS=OFF -DLIBUV_BUILD_BENCH=OFF

echo "=== Mbed TLS $MBEDTLS_VERSION"
cm "$work/mbedtls" -DENABLE_TESTING=OFF -DENABLE_PROGRAMS=OFF -DGEN_FILES=OFF -DMBEDTLS_FATAL_WARNINGS=OFF \
  -DUSE_SHARED_MBEDTLS_LIBRARY=OFF -DUSE_STATIC_MBEDTLS_LIBRARY=ON

echo "=== libwebsockets $LWS_VERSION"
# As ttyd's cross-build.sh: the installed CMake config must not name a shared library.
sed -i 's/ websockets_shared//g' "$work/libwebsockets/cmake/libwebsockets-config.cmake.in"
cm "$work/libwebsockets" -DDISABLE_WERROR=ON \
  -DLWS_WITH_SHARED=OFF -DLWS_WITH_STATIC=ON -DLWS_STATIC_PIC=ON \
  -DLWS_WITHOUT_TESTAPPS=ON -DLWS_WITH_MINIMAL_EXAMPLES=OFF \
  -DLWS_WITH_MBEDTLS=ON -DLWS_MBEDTLS_INCLUDE_DIRS="$stage/include" \
  -DMBEDTLS_LIBRARY="$stage/lib/libmbedtls.a" -DMBEDX509_LIBRARY="$stage/lib/libmbedx509.a" \
  -DMBEDCRYPTO_LIBRARY="$stage/lib/libmbedcrypto.a" \
  -DLWS_WITH_LIBUV=ON -DLWS_WITH_EVLIB_PLUGINS=OFF \
  -DLWS_LIBUV_INCLUDE_DIRS="$stage/include" -DLWS_LIBUV_LIBRARIES="$stage/lib/libuv.a" \
  -DZLIB_INCLUDE_DIR="$stage/include" -DZLIB_LIBRARY="$stage/lib/libz.a" \
  -DLWS_UNIX_SOCK=ON -DLWS_IPV6=ON -DLWS_ROLE_RAW_FILE=OFF -DLWS_WITH_HTTP2=ON \
  -DLWS_WITH_HTTP_BASIC_AUTH=OFF -DLWS_WITH_UDP=OFF -DLWS_WITHOUT_CLIENT=ON \
  -DLWS_WITHOUT_EXTENSIONS=OFF -DLWS_WITH_LEJP=OFF -DLWS_WITH_LEJP_CONF=OFF -DLWS_WITH_LWSAC=OFF \
  -DLWS_WITH_SEQUENCER=OFF

# --- ttyd ---------------------------------------------------------------------------------------
echo "=== ttyd $TTYD_VERSION"
# Git is not looked up: the source sits inside Orbo's checkout, whose tags would become ttyd's version.
# The static libraries are named again at the end of the link line, so their order never matters.
cm "$work/ttyd" -DCMAKE_DISABLE_FIND_PACKAGE_Git=TRUE \
  -DCMAKE_FIND_LIBRARY_SUFFIXES=.a \
  -DCMAKE_C_FLAGS="-Os -pipe -ffunction-sections -fdata-sections -fno-unwind-tables -fno-asynchronous-unwind-tables" \
  -DCMAKE_EXE_LINKER_FLAGS="-static -no-pie -Wl,-s -Wl,--gc-sections" \
  -DCMAKE_C_STANDARD_LIBRARIES="$stage/lib/libwebsockets.a $stage/lib/libmbedtls.a $stage/lib/libmbedx509.a $stage/lib/libmbedcrypto.a $stage/lib/libjson-c.a $stage/lib/libuv.a $stage/lib/libz.a" \
  -DLibwebsockets_DIR="$stage/lib/cmake/libwebsockets" \
  -DZLIB_INCLUDE_DIR="$stage/include" -DZLIB_LIBRARY="$stage/lib/libz.a"
bin=$stage/bin/ttyd
[ -f "$bin" ] || die "ttyd was not built"
desc=$(file -b "$bin")
case "$desc" in "ELF 64-bit LSB executable, ARM aarch64"*statically\ linked*) ;; *) die "unexpected binary: $desc" ;; esac
bsize=$(wc -c < "$bin" | tr -d ' ')
bsha=$(sha256sum "$bin" | cut -d' ' -f1)
bkb=$(( (bsize + 1023) / 1024 ))
echo "orbo-ttyd: $bsize bytes ($bkb KB, budget $TTYD_BUDGET_KB KB), sha256 $bsha"
[ "$bkb" -le "$TTYD_BUDGET_KB" ] || die "the binary is $bkb KB, over the $TTYD_BUDGET_KB KB budget (ttyd.env)"
mkdir -p "$out/bin"
cp "$bin" "$out/bin/orbo-ttyd"

# --- package tree -------------------------------------------------------------------------------
tree=$work/tree
mkdir -p "$tree/usr/bin"
cp "$bin" "$tree/usr/bin/orbo-ttyd"
chmod 0755 "$tree/usr/bin/orbo-ttyd"

lic=$tree/usr/share/licenses/$name
copy_licenses() { # <from-dir> <to-dir>
  found=
  for f in "$1"/LICENSE* "$1"/LICENCE* "$1"/COPYING* "$1"/NOTICE*; do
    [ -f "$f" ] || continue
    mkdir -p "$2"
    cp "$f" "$2/"
    found=1
  done
  [ -n "$found" ]
}
for d in ttyd libwebsockets libuv json-c mbedtls zlib; do
  copy_licenses "$work/$d" "$lic/$d" || die "no license file in $d"
done
{
  echo "orbo-ttyd $version: ttyd built by Orbo (https://github.com/homelabki/Orbo) with its libraries"
  echo "linked in statically, so it does not depend on the router's libwebsockets."
  echo
  echo "Sources (sha256):"
  echo "  ttyd $TTYD_VERSION           $TTYD_URL $TTYD_SHA256"
  echo "  libwebsockets $LWS_VERSION  $LWS_URL $LWS_SHA256"
  echo "  libuv $LIBUV_VERSION          $LIBUV_URL $LIBUV_SHA256"
  echo "  json-c $JSONC_VERSION            $JSONC_URL $JSONC_SHA256"
  echo "  Mbed TLS $MBEDTLS_VERSION        $MBEDTLS_URL $MBEDTLS_SHA256"
  echo "  zlib $ZLIB_VERSION           $ZLIB_URL $ZLIB_SHA256"
  echo
  echo "Toolchain: OpenWrt $owrt SDK (armsr/armv8), $(basename "$tc"), gcc $gccv, static, -Os"
  echo "Recipe:    scripts/build-ttyd.sh (ttyd's scripts/cross-build.sh options)"
  echo "Binary:    /usr/bin/orbo-ttyd, sha256 $bsha"
} > "$lic/BUILD"

# --- apk ----------------------------------------------------------------------------------------
host=$sdk/staging_dir/host/bin
apk=$host/apk
[ -x "$apk" ] || die "apk host tool not found at $apk"
# The host's fakeroot (scripts/runner-prereqs.sh): the SDK's needs its preload library set up.
command -v fakeroot >/dev/null 2>&1 || die "fakeroot not found (scripts/runner-prereqs.sh install sdk)"
fakeroot=fakeroot

# What package-pack.mk adds: the file list.
meta=$tree/lib/apk/packages
mkdir -p "$meta"
(cd "$tree" && find . \( -type f -o -type l \) | sed 's|^\.||' | LC_ALL=C sort) > "$work/list"
mv "$work/list" "$meta/$name.list"

description="ttyd $TTYD_VERSION (a terminal in the browser) for Orbo's Terminal page, built by Orbo with libwebsockets $LWS_VERSION, libuv, json-c, Mbed TLS and zlib linked in, so it works whatever libwebsockets the router has. Installed as /usr/bin/orbo-ttyd, next to OpenWrt's ttyd if that is installed; no service and no configuration: Orbo starts it for one session at a time."
rm -f "$out/$name"-*.apk
for arch in $TTYD_ARCHES; do
  f=$out/$name-$version-$arch.apk
  "$fakeroot" -- "$apk" mkpkg \
    --info "name:$name" \
    --info "version:$version" \
    --info "description:$description" \
    --info "arch:$arch" \
    --info "license:MIT Apache-2.0 Zlib" \
    --info "origin:package/$name" \
    --info "url:https://github.com/homelabki/Orbo" \
    --info "maintainer:The Orbo authors <https://github.com/homelabki/Orbo>" \
    --files "$tree" \
    --output "$f"
done

# --- checks -------------------------------------------------------------------------------------
for arch in $TTYD_ARCHES; do
  f=$out/$name-$version-$arch.apk
  dump=$("$apk" adbdump --allow-untrusted "$f")
  for want in "name: $name" "version: $version" "arch: $arch"; do
    printf '%s\n' "$dump" | grep -Fq -- "$want" || die "$(basename "$f"): metadata lacks '$want'"
  done
  # Nothing from the router's feeds: the binary needs no library.
  printf '%s\n' "$dump" | grep -q '^ *depends:' && die "$(basename "$f"): has dependencies"
  x=$work/check-$arch
  mkdir -p "$x"
  "$apk" extract --allow-untrusted --destination "$x" "$f" ||
    "$fakeroot" -- "$apk" extract --allow-untrusted --destination "$x" "$f" || die "$(basename "$f"): apk extract failed"
  for p in usr/bin/orbo-ttyd lib/apk/packages/$name.list usr/share/licenses/$name/BUILD \
    usr/share/licenses/$name/ttyd/LICENSE usr/share/licenses/$name/libwebsockets/LICENSE; do
    [ -e "$x/$p" ] || die "$(basename "$f"): $p missing"
  done
  [ -x "$x/usr/bin/orbo-ttyd" ] || die "$(basename "$f"): usr/bin/orbo-ttyd is not executable"
  [ ! -e "$x/usr/bin/ttyd" ] && [ ! -e "$x/etc/init.d/ttyd" ] && [ ! -e "$x/etc/config/ttyd" ] ||
    die "$(basename "$f"): ships a file of OpenWrt's ttyd package"
  [ "$(sha256sum "$x/usr/bin/orbo-ttyd" | cut -d' ' -f1)" = "$bsha" ] ||
    die "$(basename "$f"): the packaged binary is not the one built"
  rm -rf "$x"
  echo "$(basename "$f"): $(( ($(wc -c < "$f") + 1023) / 1024 )) KB, checked"
done
rm -rf "$work"
ls -l "$out"
