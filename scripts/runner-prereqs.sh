#!/bin/sh
# Copyright 2026 The Orbo authors
# SPDX-License-Identifier: Apache-2.0
#
# Host packages the CI runners (Ubuntu; x86_64 for the SDK, arm64 for QEMU) need for the
# OpenWrt SDK build and the QEMU integration suite.
#   runner-prereqs.sh check   [sdk|qemu|all]   list what is missing, exit 1 if anything is
#   runner-prereqs.sh install [sdk|qemu|all]   apt-get install the missing packages
#                                              (needs root or passwordless sudo)
set -eu

# command:package pairs
sdk_tools="make:build-essential gcc:build-essential g++:build-essential gawk:gawk file:file
perl:perl python3:python3 git:git rsync:rsync unzip:unzip zstd:zstd wget:wget curl:curl
patch:patch bzip2:bzip2 diff:diffutils msgfmt:gettext openssl:openssl fakeroot:fakeroot"
# headers the SDK's prerequisite check compiles against
sdk_headers="ncurses.h:libncurses-dev"
if [ "${ORBO_VM_ARCH:-aarch64}" = x86_64 ]; then qemu_bin=qemu-system-x86_64:qemu-system-x86
else qemu_bin=qemu-system-aarch64:qemu-system-arm; fi
qemu_tools="$qemu_bin e2fsck:e2fsprogs resize2fs:e2fsprogs
debugfs:e2fsprogs ssh:openssh-client ssh-keygen:openssh-client openssl:openssl
python3:python3 curl:curl"

case "${2:-all}" in
  sdk) tools=$sdk_tools; headers=$sdk_headers ;;
  qemu) tools=$qemu_tools; headers= ;;
  all) tools="$sdk_tools $qemu_tools"; headers=$sdk_headers ;;
  *) echo "usage: $0 check|install [sdk|qemu|all]" >&2; exit 2 ;;
esac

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

case "${1:-check}" in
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
  *) echo "usage: $0 check|install" >&2; exit 2 ;;
esac
