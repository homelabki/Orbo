# router

Everything installed on the router besides the static UI.

```
router/
  acl/orbo.json          rpcd ACL scoped to what the UI needs
  ucode/orbo-*.uc        rpcd ucode plugins (apply/rollback, wizard, ports, traffic, speed test, health)
  lib/orbo/*.uc          pure ucode modules the plugins import (installed to /usr/share/ucode/orbo/)
  uci-defaults/90-orbo   creates the uhttpd instance "orbo" on 8888/8889 and the self-signed certificate
  config/orbo            default /etc/config/orbo (kept across sysupgrade)
  tests/*.uc             plugin tests run inside the QEMU image (`ucode tests/<name>.uc`, exit 0 = pass)
  tests/unit/            host unit tests with fake fs/ubus/uci and a fake rpcd (`tests/unit/run.sh <ucode>`)
```

Plugins call rpcd's own objects (`uci`, `session`) only asynchronously (`conn.defer`): a blocking call from inside rpcd would wait on itself.

Rules: no shell CGI, no long-running daemon, never modify LuCI's uhttpd instance, files or ACLs.
