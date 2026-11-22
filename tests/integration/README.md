# Integration tests

`run.sh <openwrt-version> <apk-dir>` boots the official OpenWrt `armsr/armv8` image in QEMU and installs the built `orbo` package the way a user would. See [docs/testing.md](../../docs/testing.md) for what it checks, prerequisites and logs.

| File | Purpose |
| --- | --- |
| `run.sh` | CI suite: boot, `apk add`, ports 8888/8889, LuCI on 80, `session.login`, `router/tests/*.sh` and `*.uc` in the VM, remove and reinstall |
| `vm.sh` | Interactive VM for local work (serial console on the terminal) |
| `lib.sh` | Shared: image download and sha256 check, root filesystem preparation, QEMU command line |

Later suites (setup wizard, apply, keep and rollback through the UI) add their checks to `router/tests/` (in-VM, shell) or here.
