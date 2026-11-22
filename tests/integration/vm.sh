#!/bin/sh
# Copyright 2026 The Orbo authors
# SPDX-License-Identifier: Apache-2.0
#
# Interactive OpenWrt armsr/armv8 VM for local work (serial console on this
# terminal; Ctrl-A X quits). A fresh copy of the image on every start.
#   tests/integration/vm.sh <openwrt-version>
# Forwards: ssh 127.0.0.1:2222, LuCI :8080, Orbo :8888 and :8889.
# Root has no password until you set one (`passwd`). To install a local build:
#   ssh -p 2222 root@127.0.0.1 'cat > /tmp/orbo.apk' < build/apk/orbo-*.apk
#   ssh -p 2222 root@127.0.0.1 "apk update && apk add --allow-untrusted /tmp/orbo.apk '!wpad-basic-mbedtls'"
set -eu

[ $# -eq 1 ] || { echo "usage: $0 <openwrt-version>" >&2; exit 2; }
version=$1
. "$(dirname "$0")/lib.sh"

need_tools qemu-system-aarch64 curl gzip sha256sum e2fsck resize2fs truncate
fetch_image "$version"
work="$root/build/vm"
mkdir -p "$work"
prepare_rootfs "$work/rootfs.img" 512

args=$(qemu_args "$work/rootfs.img" "2222-192.168.1.1:22" "8080-192.168.1.1:80" \
  "8888-192.168.1.1:8888" "8889-192.168.1.1:8889")
eval "set -- $args"
exec qemu-system-aarch64 "$@" -nographic
