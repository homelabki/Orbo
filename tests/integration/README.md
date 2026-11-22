# Integration tests

`run.sh <openwrt-version> <apk-dir>` will boot the OpenWrt `armsr/armv8` image in QEMU, `apk add` the built packages, check that ports 8888 and 8889 answer, log in through `session.login`, run the setup wizard, and test apply, keep and rollback.

CI skips this job until `run.sh` exists and is executable (milestone v0.1).
