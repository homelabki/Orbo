# Copyright 2026 The Orbo authors
# SPDX-License-Identifier: Apache-2.0
#
# Shared by run.sh and vm.sh: download and verify the OpenWrt image, prepare a
# disposable root filesystem, boot it under QEMU.
#   ORBO_VM_ARCH=aarch64 (default): armsr/armv8, the arm64 routers Orbo targets
#   ORBO_VM_ARCH=x86_64: x86/64, for x86_64 hosts with KVM (CI): Orbo is
#                        PKGARCH:=all, so the same .apk installs on both
#   ORBO_VM_ARCH=mips: malta/be, a big-endian 32-bit CPU with 128 MB, like a realtek switch
#                      (small-device.sh only, #403)
# shellcheck shell=sh

root=$(cd "$(dirname "$0")/../.." && pwd)
images="$root/.cache/images"

log() { printf '[%s] %s\n' "$(date +%H:%M:%S)" "$*" >&2; }
die() { log "error: $*"; exit 1; }

need_tools() {
  missing=
  for t in "$@"; do command -v "$t" >/dev/null 2>&1 || missing="$missing $t"; done
  [ -z "$missing" ] || die "missing host tools:$missing (see docs/testing.md, prerequisites)"
}

VM_ARCH=${ORBO_VM_ARCH:-aarch64}
case "$VM_ARCH" in
  aarch64) QEMU=qemu-system-aarch64 target=armsr/armv8 prefix=armsr-armv8 ;;
  x86_64) QEMU=qemu-system-x86_64 target=x86/64 prefix=x86-64 ;;
  mips) QEMU=qemu-system-mips target=malta/be prefix=malta-be ;;
  *) echo "ORBO_VM_ARCH must be aarch64, x86_64 or mips, not $VM_ARCH" >&2; exit 2 ;;
esac

# Tools that live in /sbin on Debian/Ubuntu, which is not always on PATH.
PATH="$PATH:/sbin:/usr/sbin"

# fetch_image <version>: download kernel + ext4 rootfs into .cache/images/<version>
# and verify them against the release's sha256sums.
fetch_image() {
  version=$1
  base="https://downloads.openwrt.org/releases/$version/targets/$target"
  dir="$images/$version"
  [ "$VM_ARCH" = aarch64 ] || dir="$images/$version-$VM_ARCH"
  kernel_file="openwrt-$version-$prefix-generic-kernel.bin"
  rootfs_file="openwrt-$version-$prefix-generic-ext4-rootfs.img.gz"
  if [ "$VM_ARCH" = mips ]; then
    kernel_file="openwrt-$version-$prefix-vmlinux.elf"
    rootfs_file="openwrt-$version-$prefix-rootfs-ext4.img.gz"
  fi
  mkdir -p "$dir"
  [ -s "$dir/sha256sums" ] || curl -fsSL --retry 5 --retry-all-errors "$base/sha256sums" -o "$dir/sha256sums"
  for f in "$kernel_file" "$rootfs_file"; do
    if ! (cd "$dir" && grep " \*\{0,1\}$f\$" sha256sums | sha256sum -c - >/dev/null 2>&1); then
      log "downloading $f"
      curl -fsSL --retry 5 --retry-all-errors "$base/$f" -o "$dir/$f"
      (cd "$dir" && grep " \*\{0,1\}$f\$" sha256sums | sha256sum -c -) || die "checksum mismatch for $f"
    fi
  done
  KERNEL="$dir/$kernel_file"
  ROOTFS_GZ="$dir/$rootfs_file"
}

# prepare_rootfs <out.img> <size-MB> [file-to-add dest]...: a fresh writable copy of the
# rootfs, grown to <size-MB>, with extra files (owned by root, mode 0644) written in.
prepare_rootfs() {
  img=$1; size=$2; shift 2
  # OpenWrt images carry trailing metadata; gzip exits 2 ("trailing garbage") on them.
  gzip -dc "$ROOTFS_GZ" > "$img" 2>/dev/null || [ $? -eq 2 ] || die "cannot unpack $ROOTFS_GZ"
  e2fsck -fy "$img" >/dev/null 2>&1 || [ $? -le 1 ] || die "e2fsck failed on $img"
  truncate -s "${size}M" "$img"
  resize2fs "$img" >/dev/null 2>&1 || die "resize2fs failed on $img"
  cmds=$(mktemp)
  while [ $# -ge 2 ]; do
    # debugfs writes into its current directory, so cd first.
    printf 'cd %s\nwrite %s %s\nsif %s uid 0\nsif %s gid 0\nsif %s mode 0100644\n' \
      "$(dirname "$2")" "$1" "$(basename "$2")" "$2" "$2" "$2" >> "$cmds"
    shift 2
  done
  [ -s "$cmds" ] && { debugfs -w -f "$cmds" "$img" >/dev/null 2>&1 || die "debugfs failed on $img"; }
  rm -f "$cmds"
}

# free_port: an unused TCP port on 127.0.0.1.
free_port() {
  python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()'
}

# qemu_args <rootfs.img> <hostfwd...>: QEMU command line. eth0 = LAN (192.168.1.1, static,
# host ports forwarded to it), eth1 = WAN (DHCP from QEMU's user network, internet access),
# eth2 = second uplink for dual WAN (#28): another user network, 10.0.3.0/24, unconfigured at boot.
qemu_args() {
  img=$1; shift
  fwd=
  for f in "$@"; do fwd="$fwd,hostfwd=tcp:127.0.0.1:$f"; done
  if [ "$VM_ARCH" = mips ]; then
    # malta: no virtio driver in its kernel; an IDE disk and two PCnet cards. No screen (its default
    # card needs a ROM Ubuntu packages apart). Always emulated.
    echo "-M malta -cpu 24Kc -m 128 -vga none -no-reboot -kernel $KERNEL" \
      "-append 'root=/dev/sda rootfstype=ext4 rootwait console=ttyS0 noinitrd'" \
      "-drive file=$img,format=raw,if=ide,index=0" \
      "-netdev user,id=lan,net=192.168.1.0/24,host=192.168.1.2,dhcpstart=192.168.1.100$fwd" \
      "-device pcnet,netdev=lan,mac=52:54:00:12:34:56,romfile=" \
      "-netdev user,id=wan -device pcnet,netdev=wan,mac=52:54:00:12:34:57,romfile="
    return
  fi
  if [ "$VM_ARCH" = x86_64 ]; then
    machine=q35 console=ttyS0
    accel="-accel tcg,thread=multi"
    [ -w /dev/kvm ] && [ "$(uname -m)" = x86_64 ] && accel="-accel kvm -cpu host"
  else
    machine=virt console=ttyAMA0
    accel="-accel tcg,thread=multi -cpu cortex-a72"
    if [ "$(uname -s)" = Darwin ] && [ "$(uname -m)" = arm64 ]; then
      accel="-accel hvf -cpu host"
    elif [ -w /dev/kvm ] && [ "$(uname -m)" = aarch64 ]; then
      # GICv3-only hosts (most arm64 servers) cannot give the guest the default GICv2.
      machine=virt,gic-version=host
      accel="-accel kvm -cpu host"
    fi
  fi
  echo "-M $machine $accel -smp 2 -m 512 -no-reboot" \
    "-kernel $KERNEL -append 'root=/dev/vda rootfstype=ext4 rootwait console=$console noinitrd'" \
    "-drive file=$img,if=none,format=raw,id=hd0 -device virtio-blk-pci,drive=hd0" \
    "-netdev user,id=lan,net=192.168.1.0/24,host=192.168.1.2,dhcpstart=192.168.1.100$fwd" \
    "-device virtio-net-pci,netdev=lan,mac=52:54:00:12:34:56,romfile=" \
    "-netdev user,id=wan -device virtio-net-pci,netdev=wan,mac=52:54:00:12:34:57,romfile=" \
    "-netdev user,id=wan2,net=10.0.3.0/24 -device virtio-net-pci,netdev=wan2,mac=52:54:00:12:34:58,romfile="
}
