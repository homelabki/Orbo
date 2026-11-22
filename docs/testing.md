# Testing

| Level | Tool | Where |
| --- | --- | --- |
| Unit and component | Vitest + Testing Library | `ui/src/**/*.test.ts` |
| End to end, mock backend | Playwright | `ui/e2e/` |
| End to end, emulated router | Playwright + QEMU | `tests/integration/` |
| Router plugins | ucode test harness in the QEMU image | `router/tests/` |
| Router plugin logic | host ucode (`scripts/ucode-host.sh`), fake fs/ubus/uci and fake rpcd | `router/tests/unit/` |

## OpenWrt 25.12 arm64 in QEMU

CI (x86_64, no KVM) and maintainers' Apple Silicon Macs (HVF acceleration) use the same `armsr/armv8` image:

```sh
tests/integration/run.sh 25.12.0 build/apk      # boot, apk add, ports 8888/8889, login, wizard, apply, rollback
tests/integration/vm.sh 25.12.0                 # interactive VM; LuCI on :8080, Orbo on :8888/:8889 via port forwarding
```

The scripts download the image and its `sha256sums` from downloads.openwrt.org into `.cache/images` and verify them.

## Real devices

The reference device is the Netgear RBS350 (IPQ6018, arm64, 2 LAN ports, no labelled WAN). A second arm64 router covers mesh tests. Community results come in through the "Device report" issue template.
