# router

Everything installed on the router besides the static UI.

```
router/
  acl/orbo.json          rpcd ACL scoped to what the UI needs
  acl/orbo-mesh-pair.json  mesh (#30): rpcd's unauthenticated session may call `orbo.mesh pair`, nothing else
  ucode/orbo-*.uc        rpcd ucode plugins (apply/rollback, wizard, ports, traffic, speed test, health)
  lib/orbo/*.uc          pure ucode modules the plugins import (installed to /usr/share/ucode/orbo/)
  libexec/orbo-traffic   traffic sampler run by busybox crond once a minute (#41, /usr/libexec/)
  uci-defaults/90-orbo   creates the uhttpd instance "orbo" on 8888/8889 and the self-signed certificate
  config/orbo            default /etc/config/orbo (kept across sysupgrade)
  hotplug/<sub>/90-orbo-events   events (#63): iface, dhcp, net hotplug hooks → libexec/orbo-event
  libexec/orbo-event     events (#63): one-shot ucode writer of the RAM event log (/usr/libexec/orbo-event)
  tests/*.uc             plugin tests run inside the QEMU image (`ucode tests/<name>.uc`, exit 0 = pass)
  tests/unit/            host unit tests with fake fs/ubus/uci and a fake rpcd (`tests/unit/run.sh <ucode>`)
```

Plugins call rpcd's own objects (`uci`, `session`) only asynchronously (`conn.defer`): a blocking call from inside rpcd would wait on itself.

Rules: no shell CGI, no long-running daemon, never modify LuCI's uhttpd instance, files or ACLs.

## The `orbo` uhttpd instance

`uci-defaults/90-orbo` runs after every install and upgrade (and at first boot when Orbo is built into an image), so it is idempotent:

| Option | Value | Set |
| --- | --- | --- |
| `listen_http` | `0.0.0.0:8888`, `[::]:8888` | when the instance is created |
| `listen_https` | `0.0.0.0:8889`, `[::]:8889` | when the instance is created |
| `home` | `/www/orbo` | every run |
| `index_page` | `index.html` | every run |
| `ubus_prefix` | `/ubus` | every run |
| `cert`, `key` | `/etc/orbo/orbo.crt`, `/etc/orbo/orbo.key` | every run |
| `redirect_https` | `orbo.main.force_https` (default `0`) | every run |
| `cgi_prefix`, `lua_prefix`, `ucode_prefix`, `interpreter` | removed | every run |

- The certificate is generated once with `px5g selfsigned` (EC P-256, 825 days, CN and SAN = hostname, plus `<hostname>.lan` and the LAN IP). It is kept across upgrades and sysupgrade (`/etc/orbo/` is in conffiles) and on removal; delete `/etc/orbo` to get a new one.
- Whatever changes `orbo.main.force_https` at runtime must also set `uhttpd.orbo.redirect_https`; uhttpd's reload trigger then applies it.
- Firewall: no rule is added. The LAN zone accepts input by default, so 8888/8889 answer on LAN. They must never be opened on WAN.
- `apk del orbo` removes the instance (`prerm` maps to apk's pre-deinstall, which runs on removal only, never on upgrade) and reloads uhttpd. LuCI's `uhttpd.main` is never touched.
- `tests/*.sh` (sh) and `tests/*.uc` (ucode) run as root inside the QEMU image after `apk add orbo`, from a copy of this directory (`ORBO_SRC`). They print `ok -` / `not ok -` lines and exit non-zero on failure. `tests/integration/run.sh` finds them automatically.
