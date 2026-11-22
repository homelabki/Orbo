# router

Everything installed on the router besides the static UI.

```
router/
  acl/orbo.json          rpcd ACL scoped to what the UI needs
  ucode/orbo-*.uc        rpcd ucode plugins (apply/rollback, wizard, ports, traffic, speed test, health)
  uci-defaults/90-orbo   creates the uhttpd instance "orbo" on 8888/8889 and the self-signed certificate
  config/orbo            default /etc/config/orbo (kept across sysupgrade)
  tests/                 plugin tests run inside the QEMU image
```

Rules: no shell CGI, no long-running daemon, never modify LuCI's uhttpd instance, files or ACLs.
