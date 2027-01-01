# Testing

| Level | Tool | Where |
| --- | --- | --- |
| Unit and component | Vitest + Testing Library | `ui/src/**/*.test.ts` |
| End to end, mock backend | Playwright | `ui/e2e/` |
| End to end, emulated router | Playwright + QEMU | `tests/integration/` |
| Router plugins | ucode test harness in the QEMU image | `router/tests/` |
| Router plugin logic | host ucode (`scripts/ucode-host.sh`), fake fs/ubus/uci and fake rpcd | `router/tests/unit/` |

## OpenWrt 25.12 in QEMU

Maintainers' Apple Silicon Macs boot the official `armsr/armv8` image with HVF. CI boots the official `x86/64` image with KVM on an x86_64 runner (`ORBO_VM_ARCH=x86_64`, same `.apk`, see [docs/ci.md](ci.md#runners)); set it locally on an x86_64 Linux host with KVM.

```sh
scripts/build-apk.sh 25.12.6                    # build/apk/orbo-*.apk (needs ui/dist)
tests/integration/run.sh 25.12.6 build/apk      # the CI suite
tests/integration/small-device.sh 25.12.6 build/apk  # big-endian MIPS, 128 MB (#403)
tests/integration/vm.sh 25.12.6                 # interactive VM; ssh :2222, LuCI :8080, Orbo :8888/:8889
```

The scripts download the kernel, the ext4 root filesystem and `sha256sums` from downloads.openwrt.org into `.cache/images/<version>/` and verify them. Each run boots a fresh, disposable copy of the root filesystem (grown to 512 MB) with QEMU's `-kernel`, so no UEFI firmware is needed.

### What `run.sh` checks

1. Boot, SSH (a throwaway key and a random root password are written into the image's `uci-defaults` before boot), `apk update` over the VM's WAN.
2. `apk add wpad-basic-mbedtls` to look like a stock Wi-Fi image, then the documented install command `apk add orbo` (local file, `--allow-untrusted` because CI builds are unsigned). It must succeed with wpad-basic-mbedtls still installed, and without mwan3, sqm-scripts, wireguard-tools and https-dns-proxy (#403).
3. From the host: 8888 and 8889 (HTTPS) serve the UI's `index.html`, LuCI still answers on 80, `session.login` as root over Orbo's `/ubus` works and the session can call `system board`, a wrong password is refused.
4. The router packages are installed the way the wizard does it (`orbo.packages want`). Then every `router/tests/*.sh` (run with `sh`) and `router/tests/*.uc` (run with `ucode`) runs inside the VM as root from `/tmp/orbo-src`, a copy of `router/` (also in `ORBO_SRC`). Exit 0 = pass; the output goes to `router-test-<name>.log` and, on failure, into the job log.
5. `apk del orbo`: the `orbo` instance is gone, 8888 is closed, `uhttpd.main` is unchanged and LuCI answers. Reinstall: ports answer again and the certificate is the same.
6. The documented uninstall `apk del orbo` leaves wpad-basic-mbedtls and the router packages installed.
7. Upgrade from 1.7.0 (the released `.apk`, checksum pinned) with SQM and DNS over HTTPS on: apk removes the router packages, Orbo puts them back by itself, with the same settings and working DNS.

Networking: `eth0` is LAN (192.168.1.1) on a QEMU user network whose host ports (random, on 127.0.0.1) forward to 22, 80, 8888 and 8889; `eth1` is WAN on a second user network with internet access, so dependencies come from the official feeds; `eth2` is a second uplink on a third user network (10.0.3.0/24, unconfigured at boot) for the dual-WAN test (`router/tests/wan.uc`: failover by cutting wan's upstream with nftables while its link stays up, then 3:1 load balancing); `eth3` goes to `tests/integration/orange-peer.py` on the host, frame by frame, a provider's line (Orange on VLAN 832, Bouygues on VLAN 100, SFR untagged, Free on VLAN 836 with a border relay for IPv4 in IPv6) that records tags, priorities and DHCP options for `router/tests/orange.uc` and `router/tests/providers.uc`, `router/tests/free.uc` (#425), and a TV service (Orange: on VLAN 840, Bouygues: on the line itself) that sends two multicast streams for `router/tests/tv.uc` and `tv-bouygues.uc`: a TV box in a network namespace joins one, and a device on Home must see neither. Nothing is opened on WAN. QEMU's LAN network has its own DHCP server, so the suite sets `dhcp.lan.force=1`; otherwise dnsmasq refuses to restart and the VM loses DNS.

Logs go to `build/integration-logs/` (`run.log`, serial `console.log`, every `apk` transaction, `router-test-*.log`, the served certificate, `logread`, final `/etc/apk/world` and `uhttpd` config). CI uploads them as the artifact `integration-logs`.

### Prerequisites

Linux x86_64 (CI runners, Debian/Ubuntu package names): `scripts/runner-prereqs.sh check` lists what is missing and `install` installs it (CI runs `install`, which needs root or passwordless sudo; otherwise install once by hand):

| For | Packages |
| --- | --- |
| SDK build (`sdk`) | `build-essential gawk gettext file libncurses-dev perl python3 git rsync unzip zstd wget curl patch bzip2 diffutils fakeroot` |
| QEMU suite (`qemu`) | `qemu-system-arm` (`qemu-system-x86` with `ORBO_VM_ARCH=x86_64`) `e2fsprogs openssh-client openssl python3 curl` |

macOS (Apple Silicon): `brew install qemu e2fsprogs coreutils`, with `$(brew --prefix e2fsprogs)/sbin` on `PATH` (for `e2fsck`, `resize2fs`, `debugfs`).

### What `small-device.sh` checks

A 32-bit big-endian MIPS device with 128 MB of RAM (OpenWrt malta/be), emulated on every host, for what `run.sh` on x86 or arm64 cannot see (#403):

1. `apk add` succeeds, with no low-memory warning, and Orbo answers on 8888.
2. `router/tests/smoke.uc`: every read method of every `orbo.*` object answers, none in more than 15 s (rpcd gives up at 30 s). `router/tests/accounts.uc`: a password is hashed and checked.
3. The port of the user is found over a real connection: `/proc/net/tcp` prints addresses in the CPU's byte order.
4. After a round of the cron jobs, the kernel has stopped nothing for lack of memory and rpcd has stayed under 24 MB.

Needs `qemu-system-mips` (Homebrew's `qemu` has it).

## Real devices

The reference device is the Netgear RBS350 (IPQ6018, arm64, 2 LAN ports, no labelled WAN). Community results come in through the "Device report" issue template.

## Package downloads in the QEMU suite

The VM gets its OpenWrt packages through `tests/integration/feed-relay.py`, a small relay `run.sh` and `small-device.sh` start on the host: it resumes a download that is cut (the VM's `apk` gives up at once) and keeps each file for the rest of the run. `run.sh` also asks it, right after the package lists, for everything the tests install, so that a slow minute of the mirror does not reach a test. `apk` still checks every signature. Retries are listed in `feed-relay.log`, with the other integration logs.
