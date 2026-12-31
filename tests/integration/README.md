# Integration tests

`run.sh <openwrt-version> <apk-dir>` boots the official OpenWrt `armsr/armv8` image (`x86/64` with `ORBO_VM_ARCH=x86_64`, as on CI) in QEMU and installs the built `orbo` package the way a user would. See [docs/testing.md](../../docs/testing.md) for what it checks, prerequisites and logs.

| File | Purpose |
| --- | --- |
| `run.sh` | CI suite: boot, `apk add`, ports 8888/8889, LuCI on 80, `session.login`, `router/tests/*.sh` and `*.uc` in the VM, remove and reinstall |
| `vm.sh` | Interactive VM for local work (serial console on the terminal) |
| `lib.sh` | Shared: image download and sha256 check, root filesystem preparation, QEMU command line |
| `pubip-server.py` | Local HTTPS stand-in for RIPEstat, one port per uplink (`ORBO_TEST_PUBIP_PORTS`), for the public address (#426) |
| `speedtest-server.py` | Local HTTP server the speed test runs against (`ORBO_TEST_HTTP`) |

A router feature adds its in-VM test to `router/tests/` (`*.sh` or `*.uc`); `run.sh` finds it.
