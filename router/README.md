# router

Everything installed on the router besides the static UI.

```
router/
  acl/orbo.json          rpcd ACL scoped to what the UI needs
  ucode/orbo-*.uc        rpcd ucode plugins, one ubus object each (orbo.apply, orbo.wizard, orbo.ports, ...; docs/api.md)
  lib/orbo/*.uc          pure ucode modules the plugins import (installed to /usr/share/ucode/orbo/)
  lib/orbo/rpc.uc        request plumbing every plugin shares: error replies ({error:{kind,message,fields}} + ubus status), method guards
  lib/orbo/files.uc      JSON files, commands, mkdir locks and shell quoting shared by the plugins and libexec scripts
  libexec/orbo-*         one-shot and cron scripts (/usr/libexec/), see below
  netifd/                protocols orbo_dhcp and orbo_dhcpv6 (/lib/netifd/, #435): DHCP with options kept out of the system log
  init.d/orbo-*          procd services without a long-running instance, except orbo-homeassistant
  hotplug/<sub>/*        iface, dhcp, net and ntp hotplug hooks
  uci-defaults/90-orbo   creates the uhttpd instance "orbo" on 8888/8889 and the self-signed certificate
  config/orbo            default /etc/config/orbo (kept across sysupgrade); also orbo_parental, orbo_notify, orbo_allowance
  apk/orbo.list          Orbo's feed for /etc/apk/repositories.d/ (#225)
  keep.d/orbo-crontab    system (#66): /lib/upgrade/keep.d entry so sysupgrade keeps /etc/crontabs/root
  keep.d/orbo-wifi       Wi-Fi passwords (#392): the same for /etc/orbo-wifi-*.psk
  upgrade/orbo-twostep.sh  two-step sign-in (#395): /lib/upgrade hook, its secrets stay out of backup files
  nftables.d/ruleset-post/90-orbo-parental.nft  parental (#58): fw4 include, table inet orbo_parental
  nftables.d/ruleset-post/91-orbo-approval.nft  device approval (#358): fw4 include, table inet orbo_approval
  hotplug/udhcpc/, hotplug/odhcp6c/             provider profiles (#425): hooks of the DHCP clients (/etc/udhcpc.user.d, /etc/odhcp6c.user.d)
  nftables.d/ruleset-post/92-orbo-mesh.nft      mesh networks (#419): fw4 include, table inet orbo_mesh
  init.d/orbo-tv, libexec/orbo-tv               TV box port (#425): igmpproxy (optional package), only while a port has the role
  init.d/orbo-reflector  casting and printers (#362): avahi as an mDNS reflector, only while turned on
  umdns/orbo.json        mdns (#317): /etc/umdns/orbo.json, Orbo's web UI announced by umdns (_http._tcp 8888, _https._tcp 8889)
  tests/*.uc, tests/*.sh plugin tests run inside the QEMU image (exit 0 = pass)
  tests/unit/            host unit tests with fake fs/ubus/uci and a fake rpcd (`tests/unit/run.sh <ucode>`)
```

Scripts in `libexec/` (no daemon: busybox cron, hotplug, procd or a plugin starts them, they exit):

| Script | Started by | What |
| --- | --- | --- |
| `orbo-banip` | `orbo.banip`, `ifup` of an uplink, cron every 5 minutes | starts, refreshes and stops banIP, keeps its allow list up to date (#364) |
| `orbo-packages` | `orbo.packages want`, `orbo.apply keep`, the package's post-upgrade; cron every minute only while something is missing | installs mwan3, sqm-scripts, wireguard-tools and https-dns-proxy on a router (#403) |
| `orbo-traffic` | cron, every minute | traffic sampler (#41) |
| `orbo-dns` | cron, every minute | blocklist downloads, DNS counters and query log (#56) |
| `orbo-apps` | cron, every minute | per-app traffic from netifyd's export → `/tmp/orbo/apps` (#78) |
| `orbo-quality` | cron, every minute | pings per uplink → `/tmp/orbo/quality`, 24 h in RAM (#254); automatic sign-in check (#291) |
| `orbo-wifiquality` | cron, every minute | signal, link rate and moves of each Wi-Fi device → `/tmp/orbo/wifiquality`, 24 h in RAM (#355) |
| `orbo-cables` | cron, every minute | link speed, receive errors and loops of the Ethernet ports → `/tmp/orbo/cables`; the usual speeds in `/etc/orbo/cables.json` (#393) |
| `orbo-notify` | cron, hotplug, `orbo.apply` | notification sender and periodic checks (#253) |
| `orbo-weekly` | `orbo-notify tick`, `orbo.notify` | weekly summary: record of the week, message (#398) |
| `orbo-allowance` | cron, every minute; `init.d/orbo-allowance` (boot, clean restart) | monthly data allowance per uplink: count, alerts, cut-off (#363) |
| `orbo-homeassistant` | cron, hotplug; `listen` by `init.d/orbo-homeassistant` | MQTT discovery and state, commands (#258) |
| `orbo-wifisync` | cron | an access point asks the main router for its Wi-Fi settings, and what was chosen in its channel plan (#356), and applies them (#354); runs its own Orbo update when the main router asks and its switch is on (#394) |
| `orbo-wifischedule` | cron | turns Wi-Fi networks off and on at the hours of their schedules (#360) |
| `orbo-leds` | `init.d/orbo-leds` (boot, `orbo` changes), `orbo.leds`; cron while there is something to do | the device's lights: off, off at night, blink (#400) |
| `orbo-poe` | `orbo.poe restart`; cron while a port restarts | cuts the power of a PoE port for a few seconds and gives it back, whatever happens (#402) |
| `orbo-guestpass` | cron; `orbo.guestpass end` | ends a guest access when its time is over (#359) |
| `orbo-parental` | cron, `init.d/orbo-parental` | sync of the nft set, cron lines and events (#58) |
| `orbo-approval` | `init.d/orbo-approval`, `hotplug/iface/95-orbo-approval`, `orbo.approval` | device approval: the list of approved devices, the nft table and events (#358) |
| `orbo-event` | hotplug | writer of the RAM event log (#63) |
| `orbo-smb-users` | `init.d/orbo-smb-users` | SMB users → `/etc/ksmbd/ksmbdpwd.db` (#170) |
| `orbo-dhcp-probe` | `orbo.wan detect` | print-only udhcpc script (#28) |
| `orbo-speedtest` | `orbo.speedtest start` | speed test runner (#61) |
| `orbo-pubip` | `orbo.pubip lookup`; `hotplug/iface/95-orbo-pubip` and `hotplug/ntp/95-orbo-pubip` only while the automatic lookup is on | asks RIPEstat what is known about an uplink's public address → `/tmp/orbo/pubip` (#426) |
| `orbo-speedsched` | cron, at the chosen time (only while turned on) | scheduled speed tests: runs `orbo-speedtest` per line, compares with the plan, alerts (#397) |
| `orbo-check` | `orbo.check start` / `tool` | one connection check, or a ping, traceroute or DNS lookup → `/tmp/orbo/check` (#357) |
| `orbo-asu` | `orbo.firmware check/build` | talks to the ASU server, downloads and checks the image (#252) |
| `orbo-backup` | cron, `orbo.apply`, `orbo.backup` | automatic configuration backups and their remote copy (#255) |
| `orbo-space` | `orbo.storage useDrive/useFlash` | extroot on a drive or a UBI volume (#251) |
| `orbo-twostep` | by hand over SSH; package removal | `list`, `off [user]`: two-step sign-in off for an account that lost its phone and codes (#395) |
| `orbo-terminal` | `orbo.terminal open` | watchdog of one ttyd session, exits with it (#202) |

`init.d/orbo-https` maps `orbo.main.force_https` to `uhttpd.orbo.redirect_https` (#64); `init.d/orbo-mdns` keeps umdns's networks and hostname (#317, below).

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
- procd respawn (#141): `90-orbo` sets `system.@service[0].respawn_retry='0'` (creating a `service` section `orbo_respawn` when none exists; a value the user set is kept), so procd always respawns crashed instances instead of giving up after five. dnsmasq's reload restarts the instance and then sends it SIGHUP; when the signal reaches the new ujail before it is up, the jail exits (`jail: Connection to ubus failed`) and procd counts a crash it never forgets while the instance is only restarted. With the stock retry of 5, the sixth such race over the router's uptime left it without DNS and DHCP until reboot. Removal deletes only the value Orbo set (marker option `orbo_respawn_retry`). `tests/dnsmasq.uc` keeps 10 dhcp applies in a row and checks DNS after each.
- `tests/*.sh` (sh) and `tests/*.uc` (ucode) run as root inside the QEMU image after `apk add orbo`, from a copy of this directory (`ORBO_SRC`). They print `ok -` / `not ok -` lines and exit non-zero on failure. `tests/integration/run.sh` finds them automatically.

## Port roles (`orbo.ports`, #25)

`ucode/orbo-ports.uc` reads `/etc/board.json`, sysfs, the `br-lan` FDB and the neighbour table; `lib/orbo/ports.uc` is the only place that maps roles to UCI and back (the setup wizard imports it too). The mapping is in [docs/api.md › orbo.ports](../docs/api.md#orboports-25). `setRoles` only stages, through `orbo.apply stage` (label `Port roles`); the change is applied with rollback like any other.

In switch mode (#401) `lib/orbo/switchmode.uc` maps the roles instead (Home, trunk, Guest, Smart home, off, on one VLAN-aware bridge); it runs after `port_ops` and only writes the `bridge-vlan` sections. Tests: `tests/unit/switchmode.test.uc` (Realtek and `br-lan` configs) and `tests/switch.uc` in the VM.

Panel order is the board's WAN port first, then its LAN ports in `board.json` order. The labels printed on the case and names by use go in `/etc/config/orbo`:

```
config port 'port_lan1'
	option label '2'
	option name 'Cable modem'
```

Boards covered by the unit tests (`tests/unit/ports.test.uc`, 150 chained random role changes each, roles → UCI → roles must come back unchanged):

| Board | `board.json` ports | Suggested | Notes |
| --- | --- | --- | --- |
| QEMU armsr/armv8 (CI) | `eth1` (wan), `eth0` | `eth1` wan, `eth0` lan | virtio NICs, `br-lan` = `eth0`. Also exercised in the VM (`tests/ports.uc`, "You are here" from the host in `tests/integration/run.sh`). |
| 6-port dual-WAN (the demo "Orbo Home") | `wan`, `lan1`–`lan5` | `wan` wan, rest lan | `wan2` on `lan1`, IoT `lan4` (VLAN 30), guest `lan5` (VLAN 40). |
| 5-port DSA router, stock config | `wan`, `lan1`–`lan4` | `wan` wan, rest lan | No VLANs until a port becomes guest or IoT. |
| Netgear RBS350 (IPQ6018) | `lan1`, `lan2` | `lan1` wan, `lan2` lan | See below. |

### Netgear RBS350

The RBS350 is an Orbi add-on unit: two Ethernet ports, neither labelled WAN, and its `board.json` declares both as LAN (`network.lan.ports = ["lan1", "lan2"]`, no `network.wan`). Whether the two ports are DSA user ports or plain netdevs, `br-lan` and its `bridge-vlan`s work the same, so the mapping is the one of any DSA board.

| Device | Index | Default label | Suggested role |
| --- | --- | --- | --- |
| `lan1` | 0 | LAN 1 | `wan` |
| `lan2` | 1 | LAN 2 | `lan` |

Set `orbo.port_lan1.label` / `port_lan2.label` to match the case if the image names them differently.

- The stock config has no `network.wan`. Because the board has no WAN, Orbo suggests the first port as `wan`; `setRoles` then adds `network.wan` (`device lan1`, `proto dhcp`). The default firewall already has a `wan` zone listing `wan`.
- Either port can be WAN (`{ lan1: "lan", lan2: "wan" }` moves it), and with dual WAN the other port becomes `wan2`, which leaves no LAN port: clients then reach the router over Wi-Fi only, and `setRoles` refuses with `request-port` if the browser's own port would become `off`.
- If a later OpenWrt image declares one of the ports as `network.wan`, that port is listed first and suggested as `wan` instead; nothing else changes.

## VPN (`orbo.vpn`, #54)

`ucode/orbo-vpn.uc` runs `wg genkey` / `wg pubkey` (wireguard-tools) and `wg show all dump`; `lib/orbo/vpn.uc` maps the server (`wg0`), its peers and imported VPN clients to `network`, `firewall`, `dhcp` and `orbo`, and parses wg-quick files. Every write only stages, through `orbo.apply stage` (labels `VPN server`, `VPN client`). `renewPeer` (#52) gives an existing peer a new key pair and returns its config once more. The mapping, policy routing (per-device `ip rule`s into table `1000 + n`), the kill switch and how it coexists with mwan3 are in [docs/api.md › orbo.vpn](../docs/api.md). Unit tests: `tests/unit/vpn.test.uc` (mapping) and `tests/unit/orbo-vpn.test.uc` (plugin, fake `wg`); in the VM `tests/vpn.uc` applies a server, two peers and a loopback client tunnel to the server, checks the interfaces, `ip rule`, table 1001 and the fw4 kill-switch rule, takes the tunnel down and checks that a test device (network namespace on `br-lan`, `ip-full` + `kmod-veth` installed on the fly) with the routed MAC has no internet while one that is not on the VPN has (#53), and removes it all again.

## Known malicious addresses (#364)

`ucode/orbo-banip.uc` (pure logic in `lib/orbo/banip.uc`) drives the optional package `banip` (feature `banip`, installed with `--no-scripts` so the install neither enables nor starts it). banIP's own scripts query rpcd, so the plugin never runs them: it writes the configuration and launches `libexec/orbo-banip` detached. See [docs/api.md](../docs/api.md#orbobanip-known-malicious-addresses-364) for what Orbo sets and keeps. Unit tests: `tests/unit/banip.test.uc`; on the router: `tests/banip.uc` (its lists are served by the router itself).

## Change history (#399)

`ucode/orbo-apply.uc` records each kept change set through `lib/orbo/history.uc` (what may be stored, the bounded file `/etc/orbo/history.log`, the undo plan); `ucode/orbo-history.uc` lists it and stages an undo through `orbo.apply`. A new non-secret option belongs in the `SAFE` list of `history.uc`: values of options it does not know are hidden, and then cannot be undone. See [docs/api.md](../docs/api.md#orbohistory-change-history-399). Unit tests: `tests/unit/history.test.uc` (both plugins on the fake rpcd); in the VM `tests/history.uc`.

## UPnP (#51)

`ucode/orbo-upnp.uc` (pure parsing in `lib/orbo/upnp.uc`) reads miniupnpd's lease file and clears it (stop, empty, flush its `inet fw4` chains, start). miniupnpd itself is the optional package `miniupnpd-nftables` (feature `upnp`); Orbo starts nothing of its own. On/off is `upnpd.<section>.enabled`, staged through `orbo.apply` (`upnpd` is one of its configs). Unit tests: `tests/unit/upnp.test.uc`, `tests/unit/orbo-upnp.test.uc`; in the VM `tests/upnp.uc` installs miniupnpd, turns it on and off through safe apply, reads and clears mappings, applies a DMZ redirect and removes it all again.

## What's open (`orbo.exposure`, #396)

`ucode/orbo-exposure.uc` says whether fw4's table is loaded and which firewall files hold rules Orbo does not read; the rest of the screen is computed in the browser. Unit test: `tests/unit/orbo-exposure.test.uc`; in the VM `tests/exposure.uc` stops and starts the firewall.

## USB storage sharing (`orbo.storage`, #77)

`ucode/orbo-storage.uc` (pure parsing in `lib/orbo/storage.uc`) lists the drives that are not the router's own (from `/proc/partitions`, `/proc/mounts`, `block info`, `df -kP`; the disks behind `/`, `/rom`, `/overlay` and `/boot` are left out), turns automount on (`fstab` `anon_mount`, committed directly) and unmounts a drive for Eject. The packages are optional features: `storage` (block-mount and the USB / file-system kmods), `smb` (ksmbd-server) and `dlna` (minidlna). Shares are `ksmbd` / `minidlna` UCI staged through `orbo.apply` by the UI. SMB users (#170) are `ksmbd` sections `orbo_user` (name + NT hash) staged the same way; `libexec/orbo-smb-users` (run by procd from `init.d/orbo-smb-users` on `ksmbd` changes, no daemon) writes them to `/etc/ksmbd/ksmbdpwd.db`. `folders` lists the sub-folders of a drive for DLNA (#171). Unit tests: `tests/unit/storage.test.uc`, `tests/unit/orbo-storage.test.uc`, `tests/unit/smb-users.test.uc`; in the VM `tests/storage.uc` checks the drive list, installs ksmbd-server and minidlna, applies a share and the media server through safe apply, checks `ksmbd.mountd`, `/var/etc/ksmbd/ksmbd.conf`, an SMB user in `ksmbdpwd.db`, `folders` and `minidlnad`, and removes it all again.

Install space (#251): `orbo.storage space` (pure logic in `lib/orbo/space.uc`) reads the overlay, Orbo's extroot (`fstab` sections `orbo_extroot` / `orbo_rwm`) and the flash layout, read-only (`/proc/mtd`, `/sys/class/ubi`, the first 4 bytes of unattached MTD partitions). `useDrive` / `useFlash` start `libexec/orbo-space` detached (one-shot, no daemon): a drive is formatted ext4, or a new UBI volume `orbo_extra` is made of free LEBs of the overlay's UBI device (only when clearly bigger than the overlay and leaving room for firmware upgrades); then fstab, the overlay copy, and a restart from the UI. Boot loader, calibration, firmware, backup and vendor partitions and UBI volumes Orbo did not make are never touched. Optional features `extroot` (e2fsprogs) and `ubi` (ubi-utils), both with block-mount. Unit tests: `tests/unit/space.test.uc` (fixture `/proc/mtd` and sysfs trees), `tests/unit/orbo-storage-space.test.uc`, `tests/unit/space-job.test.uc`; in the VM (ext4 root, no overlay, a blank second disk) `tests/space.uc` checks the report and that every action is refused without touching the disk.

## Tailscale (`orbo.tailscale`, #209)

`ucode/orbo-tailscale.uc` (pure parsing in `lib/orbo/tailscale.uc`) drives Tailscale from the optional feature `tailscale` (installed through `orbo.packages install`, not a dependency of orbo): Orbo's slim build `orbo-tailscale` (#230; same CLI, UCI and state as the OpenWrt package `tailscale`, which is managed the same when installed by hand). `status` reads tailscaled's LocalAPI over `/var/run/tailscale/tailscaled.sock` (`status`, `prefs`), falling back to `tailscale status --json` and `tailscale debug prefs`; `setEnabled` runs the init script; `login` / `logout` run `tailscale login` / `logout` detached (pid, log and exit code in `/var/run/orbo/tailscale/job.*`; an auth key goes in a 0600 file passed as `--auth-key=file:…`); `setOptions` runs `tailscale set` with every option (exit node, LAN routes, accept routes; accept routes is refused while a peer shares a route over the LAN). The firewall zone `tailscale` (`firewall.orbo_ts` on the interface `network.orbo_ts`, proto none, device tailscale0; forwardings to lan and wan and from lan) is staged through `orbo.apply` by `setFirewall`. Unit tests: `tests/unit/tailscale.test.uc`, `tests/unit/orbo-tailscale.test.uc`; in the VM `tests/tailscale.uc` applies and removes the zone through safe apply, installs tailscale when it fits, and checks status, `tailscale set`, login in the background, logout and off.

## Accounts (`orbo.accounts`, #257)

`ucode/orbo-accounts.uc` (roles and SHA-256 crypt in `lib/orbo/accounts.uc`) manages the rpcd `login` sections of `/etc/config/rpcd`, the sign-in that LuCI uses too: admin (`read '*'`, `write '*'`) or read-only (`read '*'`). New passwords are `$5$rounds=1000$…` hashes computed in ucode (no mkpasswd on OpenWrt; `uhttpd -m` is unsalted and takes the password in argv) and checked by rpcd through musl's `crypt()`. root's section is never written and the last admin is kept. Removing an account or changing its role ends its open sessions (`session list` / `session destroy`, deferred). Unit tests: `tests/unit/accounts.test.uc` (crypt vectors, roles, the plugin on a fake rpcd config); in the VM `tests/accounts.uc` signs in with a read-only and an admin account through rpcd's `session login` and checks `session access` (Orbo's and LuCI's groups), a hand-made `uhttpd -m` account, and that a removed account's session is gone; `tests/integration/run.sh` repeats the read-only check over HTTP on Orbo's `/ubus` and through LuCI's sign-in form.

Family accounts (#263): role `family` = `read 'orbo-family'` + `write 'orbo-family'`, an ACL group in `acl/orbo.json` with only `orbo.parental status`, `pauseGroup`, `resumeGroup` (plus `session access`/`destroy`, `system board`). `pauseGroup` / `resumeGroup` (`ucode/orbo-parental.uc`) write one group's `paused` / `pause_until`, commit `orbo_parental` alone (own delta directory) and run the sync, without safe apply (refused while a change set waits for Keep). Unit tests in `tests/unit/parental-plugin.test.uc` and `tests/unit/accounts.test.uc`; in the VM `tests/family.uc` (grants, denied calls, pause/resume and the nftables set) and the family block of `tests/integration/run.sh` (over HTTP, Orbo and LuCI).

## Two-step sign-in (`orbo.twostep`, #395)

`ucode/orbo-twostep.uc` (codes in `lib/orbo/twostep.uc`, the gate in `lib/orbo/accounts.uc`) asks for an authenticator app's code after the password. rpcd enforces it: the account's `login` section denies Orbo's ACL groups (`!orbo`, `!orbo-family`), and `verify` grants them to the one session with the right code. A new ACL group in `acl/orbo.json` must be added to `GATED` (a test checks it). `libexec/orbo-twostep off [user]` is the way back over SSH; `upgrade/orbo-twostep.sh` (`/lib/upgrade/`) keeps the secrets out of backup files. LuCI and SSH keep the password alone. Details: [docs/api.md › orbo.twostep](../docs/api.md).

## Home Assistant (`orbo.homeassistant`, #258)

`ucode/orbo-homeassistant.uc` saves the broker settings (`orbo.homeassistant`; the password and CA in `/etc/orbo/homeassistant.secret` / `homeassistant-ca.pem`, 0600, never in UCI or a reply) and tests the connection; `libexec/orbo-homeassistant` publishes MQTT discovery and state with `mosquitto_pub` (optional features `mqtt` / `mqtt_tls`), from cron once a minute and from the hotplug hooks. With "Allow control from Home Assistant" only, procd runs `orbo-homeassistant listen` (a kept-open `mosquitto_sub`: the one exception to "no daemon", see [docs/api.md › orbo.homeassistant](../docs/api.md)); each network command gets its own rpcd session and goes through safe apply, kept only once the health checks pass and the broker still answers. Unit tests: `tests/unit/homeassistant.test.uc`; in the VM `tests/homeassistant.uc` runs against a local mosquitto broker.

## mDNS: `<hostname>.local` (#317)

`orbo` depends on umdns, OpenWrt's mDNS responder. umdns answers `<hostname>.local` (the kernel hostname, so `system.@system[0].hostname`; case-insensitive) on the networks in `umdns.@umdns[-1].network`, and announces the services in `/etc/umdns/*.json`: Orbo installs `/etc/umdns/orbo.json` (`_http._tcp` on 8888, `_https._tcp` on 8889, TXT `path=/`, `app=orbo`, `role=router|satellite|ap`: orbo-mdns rewrites the role from `orbo.mesh.role`, #346, so another Orbo's client list can say what this box is). Orbo has no instance to carry procd service data, hence the file; umdns's jail mounts `/etc/umdns` only when it exists at start, so the package's post-install restarts umdns.

`init.d/orbo-mdns` (procd, no instance, reload trigger on `network`, `system` and `orbo`, so after apply, keep and rollback alike; also `update`, run by `uci-defaults/90-orbo`) keeps the network list: `lan` always, `wwan` (the Wi-Fi uplink) only while bridge mode is on (`network.relay` proto relay, #232), since the devices then sit on the box's network; other networks the user added stay. A routed Wi-Fi uplink (repeater) is someone else's network and is never announced on. When the list changes it reloads umdns (new interface triggers and devices), and every time it writes the hostname to the kernel (as `/etc/init.d/system` does, since procd runs the two triggers in no fixed order) and calls `ubus call umdns reload`, which reads the hostname again and re-announces. In bridge mode, a device on the box's network (its Wi-Fi or Ethernet) gets the router's address there. relayd does not carry multicast, so a device on the router's own LAN ports asks over `lan` and gets the fallback address (192.168.254.1), which only a computer with a fixed address in that subnet reaches. VM test: `tests/mdns.sh` (config, bridge toggle, hostname, announcements, and real mDNS queries from a test device on br-lan with `tests/mdns/query.uc`).

## TV box port (#425)

The port role `tv`: `lib/orbo/tv.uc` (providers' values and all UCI sections), `init.d/orbo-tv` and `libexec/orbo-tv` (igmpproxy). See [docs/api.md › TV box port](../docs/api.md). Unit tests: `tests/unit/tv.test.uc`; in the VM `tests/tv.uc` plays the box and a Home device in network namespaces against `tests/integration/orange-peer.py`: DHCP options, isolation, line pinning, one multicast channel relayed to the box only, clean removal. `tests/tv-bouygues.uc` does it for Bouygues, whose channels come on the Internet line, with a second line and no dual WAN: IGMPv2 and priorities, flow offloading, a burst of large packets, and the change from one provider to the other. No real line or TV box was ever used.

## Free: IPv4 in IPv6 (#425)

`lib/orbo/free.uc` (the profile, the tunnel's settings, status), `libexec/orbo-free` (makes the tunnel and brings it back) and its hooks `hotplug/odhcp6c/orbo-free`, `hotplug/iface/20-orbo-free` and `init.d/orbo-free` (procd, no instance: a changed setting). See [docs/api.md › Free](../docs/api.md). Unit tests: `tests/unit/free.test.uc`; in the VM `tests/free.uc` against the line `free` of `tests/integration/orange-peer.py`, whose border relay drops what does not come from the right address, ports and tunnel end. No real line was ever used.

## Casting and printers across networks (`orbo.reflector`, #362)

`init.d/orbo-reflector` runs avahi-daemon (optional feature `reflector`, `avahi-nodbus-daemon`) as an mDNS reflector while `orbo.mdns.reflect` is 1; `libexec/orbo-reflector conf` writes its config, `/var/etc/orbo-avahi.conf` (pure logic in `lib/orbo/reflector.uc`): only the chosen `proto static` networks, never one that faces the internet (by name, by zone, or by device), casting and printer services only, nothing published. It has a procd instance, avahi's, only while turned on.

Why avahi and not `mdns-repeater` (both are in the 25.12 feeds): mdns-repeater binds one socket per interface to the router's own address on port 5353 and never reads it, so questions sent straight to the router and the unicast answers of casting devices would be lost; it repeats every packet unfiltered, IPv4 only. avahi asks again in its own name, filters by service and does IPv6.

Next to umdns: both bind port 5353 with `SO_REUSEADDR`. Multicast reaches both; a unicast packet goes to the socket bound last, so the service restarts umdns once avahi listens. umdns sends with multicast loopback off and avahi publishes nothing, so `<hostname>.local` and Orbo's announcement stay umdns's, on its own networks. The package's scripts are not run (its service would announce the router a second time): the service makes the `avahi` user, and turns OpenWrt's `avahi-daemon` service off when an image enabled it.

Unit tests: `tests/unit/reflector.test.uc`; in the VM `tests/reflector.uc` installs avahi and checks reflection between two bridges with devices in network namespaces (`tests/mdns/peer.uc`), the firewall both ways, a revert, umdns next to it, and off.

## Mesh (`orbo.mesh`, #250)

`ucode/orbo-mesh.uc` (pure logic and the op generators in `lib/orbo/mesh.uc`, shared with `orbo.wizard stage`) reports what the installed wpad can do (`hostapd -v11r`, `wpa_supplicant -vmesh`, the package variant: 802.11v and 802.11s need the full or mesh wpad) and which radios the driver lets mesh (nl80211 `supported_iftypes` and `interface_combinations`, else `iw phy`). `setHost` stages the 802.11s backhaul (`wireless.orbo_mesh`, SAE, bridged into lan) on a fixed channel; `setSatellite` stages satellite mode from the main router's pairing code (DHCP client `network.satellite` on the LAN bridge, fallback LAN address, no DHCP, every port LAN, the Home Wi-Fi with fast roaming, the backhaul or a cable). `status` lists the backhaul's peers from `iw dev <mesh> station dump` / `mpath dump`. The mesh wpad is the optional feature `mesh` (`wpad-mesh-mbedtls`, replacing the stock wpad in one apk transaction); orbo never depends on a wpad variant. Unit tests: `tests/unit/mesh.test.uc`, `tests/unit/orbo-mesh.test.uc`, the satellite plan in `tests/unit/wizard.test.uc`; in the VM `tests/mesh.uc` (no radio there: the object, `status`, and the staged satellite ops).
