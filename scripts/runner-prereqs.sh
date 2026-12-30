#!/bin/sh
# Copyright 2026 The Orbo authors
# SPDX-License-Identifier: Apache-2.0
#
# Host packages the CI runners (Ubuntu x86_64, GitHub-hosted) need, by group:
#   sdk        the OpenWrt SDK build (orbo, orbo-tailscale, orbo-ttyd)
#   qemu       the QEMU integration suite (ORBO_VM_ARCH picks qemu-system-x86, -mips or -arm)
#   ttyd       cmake, for scripts/build-ttyd.sh
#   qemu-user  qemu-aarch64-static, for package/orbo-ttyd/tests/run.sh
#   busybox    BusyBox ash, the router's shell, for package/orbo-tailscale/tests/run.sh
#   all        sdk and qemu (the default)
#
#   runner-prereqs.sh check   [<group>...]   list what is missing, exit 1 if anything is
#   runner-prereqs.sh install [<group>...]   apt-get install the missing packages
#                                            (needs root or passwordless sudo)
set -eu

# command:package pairs
sdk_tools="make:build-essential gcc:build-essential g++:build-essential gawk:gawk file:file
perl:perl python3:python3 git:git rsync:rsync unzip:unzip zstd:zstd wget:wget curl:curl
patch:patch bzip2:bzip2 diff:diffutils msgfmt:gettext openssl:openssl fakeroot:fakeroot"
# headers the SDK's prerequisite check compiles against
sdk_headers="ncurses.h:libncurses-dev"
if [ "${ORBO_VM_ARCH:-aarch64}" = x86_64 ]; then qemu_bin=qemu-system-x86_64:qemu-system-x86
elif [ "${ORBO_VM_ARCH:-aarch64}" = mips ]; then qemu_bin=qemu-system-mips:qemu-system-mips
else qemu_bin=qemu-system-aarch64:qemu-system-arm; fi
qemu_tools="$qemu_bin e2fsck:e2fsprogs resize2fs:e2fsprogs
debugfs:e2fsprogs ssh:openssh-client ssh-keygen:openssh-client openssl:openssl
python3:python3 curl:curl"

usage() { echo "usage: $0 check|install [sdk|qemu|ttyd|qemu-user|busybox|all]..." >&2; exit 2; }
action=${1:-check}
[ $# -gt 0 ] && shift
[ $# -gt 0 ] || set -- all
tools=; headers=
for group in "$@"; do
  case $group in
    sdk) tools="$tools $sdk_tools"; headers="$headers $sdk_headers" ;;
    qemu) tools="$tools $qemu_tools" ;;
    ttyd) tools="$tools cmake:cmake" ;;
    qemu-user) tools="$tools qemu-aarch64-static:qemu-user-static" ;;
    busybox) tools="$tools busybox:busybox" ;;
    all) tools="$tools $sdk_tools $qemu_tools"; headers="$headers $sdk_headers" ;;
    *) usage ;;
  esac
done

PATH="$PATH:/sbin:/usr/sbin"
missing=
for pair in $tools; do
  command -v "${pair%%:*}" >/dev/null 2>&1 || missing="$missing ${pair#*:}"
done
for pair in $headers; do
  [ -f "/usr/include/${pair%%:*}" ] || missing="$missing ${pair#*:}"
done
# shellcheck disable=SC2086
missing=$(printf '%s\n' $missing | sort -u | tr '\n' ' ')

case $action in
  check)
    [ -z "${missing% }" ] && { echo "runner prerequisites: all present"; exit 0; }
    echo "runner prerequisites missing: $missing"
    exit 1
    ;;
  install)
    [ -z "${missing% }" ] && { echo "runner prerequisites: all present"; exit 0; }
    if [ "$(id -u)" -eq 0 ]; then sudo=; elif sudo -n true 2>/dev/null; then sudo="sudo -n"; else
      echo "::error::missing on this runner: $missing (no passwordless sudo; install them once: sudo apt-get install -y $missing)"
      exit 1
    fi
    echo "installing: $missing"
    # shellcheck disable=SC2086
    $sudo env DEBIAN_FRONTEND=noninteractive apt-get update -qq
    # shellcheck disable=SC2086
    $sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends $missing
    ;;
  *) usage ;;
esac
