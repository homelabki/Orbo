# API contracts

The UI talks to the router only through `POST /ubus` (JSON-RPC 2.0, uhttpd-mod-ubus) on the Orbo uhttpd instance. Every call is listed here. TypeScript types live in [`ui/src/api/types.ts`](../ui/src/api/types.ts), the `Backend` interface in [`ui/src/api/contract.ts`](../ui/src/api/contract.ts).

Rules:

- Screens use `backend` from `$api`, never raw ubus calls.
- Every method resolves to `Result<T>`: `{ ok: true, data }` or `{ ok: false, error: { kind, message, call, code, fields } }`. `kind` is one of `session-expired`, `permission-denied`, `not-found`, `invalid`, `conflict`, `timeout`, `network`, `unknown`.
- Orbo plugins report errors as a non-zero ubus status **with a body** `{ "error": { "kind", "message", "fields"? } }`: `invalid` → status 2, `permission-denied` → 6, `not-found` → 4, `timeout` → 7, `conflict` and `unknown` → 9. The client (`ui/src/api/rpc.ts`) takes `kind`, `message` and `fields` from the body and falls back to the status code for plain rpcd errors. The body does reach the browser: rpcd's ucode bridge sends the reply then the status, and uhttpd-mod-ubus puts both in the legacy `call` result `[status, body]` (#310, checked in rpcd `ucode.c` and uhttpd `ubus.c`). A status without a body comes from rpcd itself: status 2 there means an argument the plugin method does not declare in its `args` signature (or of another blobmsg type), refused before the plugin runs; so every argument the UI sends must be declared (`ui/src/api/signatures.test.ts`). Field paths name the argument, e.g. `ops.2.section`; values are i18n key suffixes (`required`, `bad-name`, `bad-value`, `not-allowed`, `not-found`, `exists`, `too-many`, `too-long`, `unknown-op`, `rejected`, `out-of-range`, `none`).
- `session-expired` (JSON-RPC `-32002` with a session) clears the session and fires `backend.session.onExpired` handlers.
- uhttpd-mod-ubus adds `ubus_rpc_session` to the arguments of every call, so `orbo.*` plugins know the caller's session and can call `uci` on its behalf.
- Adding a method: extend `contract.ts` and `types.ts`, list it here, implement it in both backends, and add the narrowest ACL entry to `router/acl/orbo.json` (`ui/src/api/acl.test.ts` checks that this table and the ACL match exactly).
- UCI configs the UI may read and write (ACL `uci` scope): `ddns` (Internet screen, when ddns-scripts is installed), `dhcp`, `firewall`, `https-dns-proxy` (dns, #56), `mwan3`, `network`, `orbo`, `system`, `wireless`, `orbo_parental` (parental controls, #58), `sqm` (QoS screen, #60), `upnpd` (UPnP on/off, #51, when miniupnpd is installed), `ksmbd` and `minidlna` (USB & sharing, #77, when ksmbd-server / minidlna are installed), `poe` (PoE per port, #402, on hardware with it). A feature that edits another config adds it there.

## OpenWrt objects

| Backend method | ubus call | Arguments | Result |
| --- | --- | --- | --- |
| `session.login` | `session login` | `username` (root, or any rpcd account, #257), `password`, `timeout` (1800, or 43200 with "Keep me signed in") | `Session` |
| `session.logout` | `session destroy` | | |
| `session.resume` | `session access` | `scope: "ubus"`, `object: "session"`, `function: "access"` (granted to the `orbo` and `orbo-family` groups alike, #263) | `{ access }` |
| `session.acl` | `session access` | (none) | `SessionAcl`: the session's grants, `{ "access-group": { group: ["read", "write"] }, ubus: { object: [methods] }, uci: { config: ["read", "write"] } }` (accounts, #257) |
| `system.board` | `system board` | | `BoardInfo` |
| `system.info` | `system info` | | `SystemInfo` |
| `system.reboot` | `system reboot` | | |
| `uci.get` | `uci get` | `config` | `{ values: UciConfig }` |
| `uci.section` | `uci get` | `config`, `section` | `{ values: UciSection }` |
| `network.interfaces` | `network.interface dump` | | `{ interface: NetworkInterface[] }` |
| `network.devices` | `network.device status` | | `Record<string, DeviceStatus>` |
| `wireless.status` | `network.wireless status` | | `WirelessStatus` |
| `wireless.info` | `iwinfo info` | `device` | `IwinfoInfo` |
| `wireless.stations` | `iwinfo assoclist` | `device` | `{ results: AssocStation[] }` |
| `hosts.leases` | `luci-rpc getDHCPLeases` | | `{ dhcp_leases, dhcp6_leases }` |
| `hosts.hints` | `luci-rpc getHostHints` | | `HostHints` |
| `logs.read` | `log read` | `lines?` (default: all), `stream: false`, `oneshot: true` | `{ log: LogEntry[] }` (logs, #62) |

Staging is not done with raw `uci set`: it goes through `orbo.apply stage` so every change carries a label and lands in one change set.

## `orbo.apply` (safe apply, #12)

File `router/ucode/orbo-apply.uc`, pure logic in `router/lib/orbo/safeapply.uc` (installed as `/usr/share/ucode/orbo/safeapply.uc`). All methods return `ApplyStatus` unless noted. Every method except `status`, `diff` and `reconnect` needs the caller's `ubus_rpc_session` (added by uhttpd-mod-ubus).

| Method | Arguments | Behaviour |
| --- | --- | --- |
| `stage` | `ops: ChangeOp[]`, `label?: string` | Applies the ops to the caller's rpcd UCI delta (rpcd `uci set/add/delete/order` with the caller's session). Validates all ops first (shape, allowed config, names, values, then that every targeted section exists, replaying the set in order so a named `add` can be targeted by a later op); nothing is staged if one fails (`invalid` with `fields`). Idempotent per option (#245): for each config the ops touch, the session's pending changes (`uci changes`) and the ops are folded into a net state, compared with the committed view, and the config is reverted (`uci revert`) and replayed with only the net difference (last write of an option wins within one call), so on → off → on leaves one pending change and a value back to the committed one leaves none; a section added in the session and deleted again leaves nothing, and labels of what no longer changes are forgotten. An anonymous section added in the session is added again on replay, so rpcd gives it a new name (`cfgXXXXXX`); its label follows, and callers read section names again from `diff` after `stage`. If rpcd rejects a replayed op, the touched configs are reverted and their earlier pending changes replayed, and the error is `invalid` with `fields: { "ops.<i>": "rejected" }` (`i` is the index in the call's `ops`; `ops` when the refused op only carries earlier changes). Remembers `label` for `diff`. At most 200 ops, label at most 120 characters. Fails with `conflict` while `state` is `applying` or `confirming`. |
| `diff` | | `{ changes: PendingChange[] }`: `uci changes` for every config of the caller's session, with labels, one line per option (#245: an option's `remove`/`set`/list entries fold into `set` with its final value, or `remove`). `status.changes` counts these lines. |
| `discard` | | `uci revert` on every changed config. `conflict` while confirming. |
| `apply` | `timeout?: number` (default 60, 30–300), `routine?: boolean` (#360: a change made every day, no copy of `/etc/config` before it) | `uci apply` with `rollback: true` and `timeout`, after recording which checks pass right now (the baseline). Returns `state: "confirming"` with `seconds_left`. `invalid` with `fields: { changes: "none" }` when nothing is staged, `fields: { timeout: "out-of-range" }` for a bad timeout; `conflict` when any apply (ours or LuCI's) is already waiting for confirmation. |
| `status` | | Current state. While confirming: `seconds_left` from the router clock and the `checks` (`wan`, `lan`, `ui`, `dns`), evaluated on each call. If a required check fails, the plugin calls `uci rollback` before the timer ends and `last.outcome` becomes `rolled-back` with `reason: "check:<id>"`. |
| `keep` | | `uci confirm`. `last.outcome = "kept"`. `conflict` when nothing is waiting, when the change set belongs to another session, or when rpcd's timer already rolled it back. |
| `revert` | | `uci rollback`. `last.outcome = "reverted"`. Same conflicts as `keep`. |
| `reconnectToken` | | `{ token, expires_in }`: a one-time reconnect token (32 hex digits) for the change set waiting for confirmation, valid until its countdown ends (`expires_in`, seconds). Only the session that applied it; replaces an earlier token. `conflict` when nothing is waiting or the change set belongs to another session. See [Reconnect token](#reconnect-token-237). |
| `reconnect` | `token: string`, `action: "keep" \| "revert"` | Open to rpcd's `unauthenticated` group (no session needed). With a valid token: `uci confirm` / `uci rollback` of the change set it was issued for, as the session that applied it, then `ApplyStatus` like `keep` / `revert`. The token is used up. Otherwise `permission-denied` with `fields: { token: "invalid" \| "expired" \| "locked" }`; `invalid` with `fields: { action: "bad-value" }` for another action. |

Validation errors from `stage` put one entry per bad option in `fields`, keyed `config.section.option` (or `config.section` / `config` for a missing section or config), with i18n key suffixes as values: `{ "wireless.home_5g.key": "too-short" }`.

After `revert` or any rollback, rpcd puts the reverted changes back into the owner's session delta, so `state` is `staged` again (with their labels) and the UI can offer "Try again" or Discard. After `keep` the changes are committed and `state` is `idle`.

Health checks (read-only and cheap: netifd `network.interface dump`, procd `service list`, `/proc/net/*`; no DNS lookup, nothing that blocks):

- `wan`: an up interface has a default route (IPv4 or IPv6). Details: `down`, `no-default-route`; `skipped`/`not-configured` without a `wan*` interface.
- `lan`: interface `lan` is up with an address. Details: `down`, `no-address`.
- `ui`: a running uhttpd instance serves the ports of `uhttpd.orbo` (`listen_http`, `listen_https`) and one of them has a listening socket. Details: `not-running`, `not-listening`; `skipped`/`not-configured` without `uhttpd.orbo`.
- `dns`: a dnsmasq instance is running and UDP port 53 is bound. Details: `not-running`, `not-listening`.

A check is **required** only if it passed just before apply; one that was already failing is shown as `skipped` with `detail: "down-before"` and never causes a rollback. For the first 5 s every required check is `pending` (services are reloading). A required check that is not ok stays `pending` during its grace period (wan 30 s, lan 20 s, ui 15 s, dns 20 s, capped at `timeout - 5`) and then becomes `fail`, which triggers the rollback. Checks only run while someone polls `status`; with nobody polling, rpcd's timer is the safety net.

The state lives in `/var/run/orbo/apply.json` (mode 0600; it holds the owner's session id) so a page reload or a second tab or session reads it back. If nobody calls `keep`, rpcd's own rollback timer reverts the change; the next `status` finds that rpcd no longer holds the apply (`uci confirm` with a dummy session answers "no data" instead of "denied") and reports `last.outcome = "rolled-back"`, `reason: "timeout"` (or `failed` / `lost` if that happens long before the deadline, e.g. rpcd restarted). There is no daemon: the checks, the rollback on failure and the state updates all happen inside `status` calls.

### Reconnect token (#237)

Some changes move Orbo to another address (bridge mode, a new LAN address in the setup wizard): the browser then opens it as a new origin with no session, and rpcd only lets the session that applied a change set confirm it. The reconnect guide's link carries a one-time token instead of a session: `http://<new address>:8888/#orbo-reconnect=<token>&to=<screen>` (`ui/src/api/handoff.ts`). At startup the app moves the token from the address bar to the tab's sessionStorage and shows Keep / Revert above the sign-in screen (or the app, when this browser is already signed in there). Pressing one calls `reconnect`; anything else needs a normal sign-in.

Design: a keep/revert-by-token call rather than a fresh session. It needs no session plumbing in the plugin (no `session create` / `grant`), the token can do exactly two things to exactly one change set, and the rest of the UI keeps its normal sign-in.

Security notes:

- 128 random bits from `/dev/urandom`, issued only to the session that applied the change set and only while it waits for Keep.
- Only its SHA-256 is stored, in the confirming state of `/var/run/orbo/apply.json` (0600, RAM), with the change set it is bound to and the confirm deadline as its expiry (at most 300 s). Keep, revert, rollback or the end of the countdown drop the whole state, so the token never outlives its change set; a token for an earlier change set never matches.
- Single use: `reconnect` deletes it before calling rpcd, whatever the outcome. An expired token is deleted when tried.
- Five wrong tokens burn the stored one (`locked`): Keep then needs the session that applied it (or the countdown reverts the change, the safe outcome). Brute force is not practical anyway (2^128).
- It is in the URL fragment, which browsers never send to the server and which the app removes from the address bar and history entry at startup. A leaked link (history, screenshot) is worth at most one Keep or Revert of a change the user is already applying, for a few minutes.
- ACL: the `unauthenticated` group in `router/acl/orbo.json` grants only `orbo.apply reconnect` and `orbo.wifisync pull` (#354, below; #394 adds none) (checked by `ui/src/api/acl.test.ts`). rpcd gives that group to every session, LuCI's port included; the method does nothing without the token.
- Over plain HTTP (8888) anyone who can read the LAN traffic can read the token, as they could the session id or the password at sign-in; HTTPS (8889) avoids that.

`ApplyStatus`:

```json
{
  "state": "confirming",
  "changes": 3,
  "timeout": 60,
  "seconds_left": 42,
  "checks": [
    { "id": "wan", "status": "ok" },
    { "id": "lan", "status": "ok" },
    { "id": "ui", "status": "ok" },
    { "id": "dns", "status": "pending" }
  ],
  "last": { "outcome": "kept", "at": 1795350000, "changes": 1 }
}
```

## `orbo.packages` (optional features and apk package management, #20, #48, #68)

File `router/ucode/orbo-packages.uc`, pure logic in `router/lib/orbo/packages.uc`. Reads apk's installed database (`/lib/apk/db/installed`), `/etc/apk/world` (and `/rom/etc/apk/world` for "added by you"), the feed lists (`/etc/apk/repositories`, `/etc/apk/repositories.d/*.list`) and `df -k /overlay`. Changes run as **jobs**: one `apk` command started detached (no daemon), writing its log, `--progress-fd` progress and exit code to `/tmp/orbo/packages/jobs/<id>` (the last 5 are kept). One job at a time: starting another while one runs is `conflict`.

| Method | Arguments | Result |
| --- | --- | --- |
| `features` | | `{ features: Feature[] }`: `mwan3`, `sqm` (sqm-scripts), `wireguard` (wireguard-tools), `doh` (https-dns-proxy, #403), `igmpproxy` ([TV box port](#tv-box-port-425); optional, not a dependency of orbo), `map` and `dslite` (`ds-lite`; [Free](#free-ipv4-in-ipv6-425), optional), `nlbwmon`, `ddns` (ddns-scripts, Internet screen #42), `openvpn` (openvpn-mbedtls, VPN screen #53; optional, not a dependency of orbo), `upnp` (miniupnpd-nftables, Firewall screen #51), `netifyd` (apps (#78): netifyd, Apps screen; installed with `apk add --no-scripts`, see `orbo.apps`), `banip` (banIP, Firewall screen #364; also installed with `--no-scripts`, see `orbo.banip`), `tailscale` (tailscale (#209): Tailscale screen, see `orbo.tailscale`; `packages` is Orbo's slim build `orbo-tailscale` (#230), or `tailscale` when the OpenWrt package is the one installed, with `variant: "small" | "stock"`; `install` adds `orbo-tailscale`), `mqtt` (home assistant (#258): `mosquitto-client-nossl`, or `mosquitto-client-ssl` when that one is installed) and `mqtt_tls` (`mosquitto-client-ssl`; `install` and `estimate` add `!mosquitto-client-nossl` / `!libmosquitto-nossl` to the apk command when those are installed, so apk swaps the builds in one transaction), each with `installed`, `packages`, `installed_size`, `available: false` when the simulated install is refused (the package is not in the configured feeds; tailscale #209) (from the database, or a simulated install for missing ones, cached 10 minutes). |
| `features` | | `{ features: Feature[] }`: `mwan3`, `sqm` (sqm-scripts), `wireguard` (wireguard-tools), `doh` (https-dns-proxy, #403), `igmpproxy` ([TV box port](#tv-box-port-425); optional, not a dependency of orbo), `map` and `dslite` (`ds-lite`; [Free](#free-ipv4-in-ipv6-425), optional), `nlbwmon`, `ddns` (ddns-scripts, Internet screen #42), `openvpn` (openvpn-mbedtls, VPN screen #53; optional, not a dependency of orbo), `upnp` (miniupnpd-nftables, Firewall screen #51), `reflector` (avahi-nodbus-daemon, or avahi-dbus-daemon when that one is installed; Firewall screen #362, installed with `apk add --no-scripts`, see `orbo.reflector`), `storage` (block-mount, kmod-usb-storage, kmod-fs-vfat, kmod-fs-exfat, kmod-fs-ext4, kmod-fs-ntfs3), `smb` (ksmbd-server) and `dlna` (minidlna) (USB & sharing screen #77; optional, not dependencies of orbo), `terminal` (terminal (#202): Terminal screen, see `orbo.terminal`; optional, not a dependency of orbo; `packages` is Orbo's build `orbo-ttyd` (#284), or `ttyd` when OpenWrt's package is the one installed, with `variant: "small" | "stock"`; `install` runs `apk add --no-scripts orbo-ttyd`, also when OpenWrt's `ttyd` is installed; then `own` and `stock_broken`, #310, see `orbo.terminal`), `relayd` (bridge mode on the Internet screen #232; optional, not a dependency of orbo; the network restarts after its install, like `vxlan`), `vxlan` (Guest and Smart home over the Wi-Fi mesh link #367; optional, not a dependency of orbo; the network restarts after its install, since netifd loads protocol handlers only when it starts), `extroot` (e2fsprogs, block-mount) and `ubi` (ubi-utils, block-mount) (install space on the USB & sharing screen #251; optional, not dependencies of orbo), each with `installed`, `packages`, `installed_size` (from the database, or a simulated install for missing ones, cached 10 minutes). |
| `install` | `feature: FeatureId` | `PackageJob` running `apk add` for the feature's packages (a quick no-op job when installed). Same checks as `add`, reported on `feature`. |
| `status` | | `PackagesStatus`: `installed` (count), `user` (in `world` but not in the image's own world; absent without `/rom`), `upgradable` (count), `flash` `{ total, used, free }` (bytes), `feeds` (`{ name, url, orbo }`: `core` for the target feed, the feed directory otherwise, `orbo` for `…/Orbo/feed/`), `orbo_feed`, `lists_at` (when the package lists were fetched), `job` (the running or last `PackageJob`). |
| `list` | `filter?: "installed" \| "upgradable" \| "available"` (default installed), `query?`, `offset?`, `limit?` (1–200, default 50) | `{ total, packages: PackageInfo[] }` sorted by name. `query` matches the name or description (installed) or the name (`available`, which needs at least 2 characters, `apk list -v --available '*query*'`). A `PackageInfo` has `name`, `version`, `installed`, `description`, `installed_size`, `new_version` (upgrade available), `user`, and `blocked` when it cannot be removed: `in-use` (orbo), `required` (essential to OpenWrt, or another installed package depends on it), `dependency` (not asked for: apk removes it with what needs it). |
| `add` | `packages: string[]` (1–20 names) | `PackageJob` (`apk add`; `apk add --no-scripts` when the list holds `netifyd`, apps (#78), or `banip` (#364)). First runs `apk add --simulate -v`: `invalid` with `fields: { packages: "not-found" }` when apk refuses (unknown package, conflict; the message is apk's output from its first `ERROR` line, up to 6 lines, #221). When that happens with no package lists cached (they live in RAM and are gone after a reboot), it runs `apk update` once and simulates again, `"no-space"` when free flash is below what it adds plus 10%. Names: `packages.<i>: "bad-name"`. |
| `remove` | `packages: string[]` | `PackageJob` (`apk del`). `invalid` with `packages.<i>`: `not-found` (not installed) or `not-allowed` (`blocked`). |
| `upgrade` | `packages?: string[]` (empty: everything upgradable) | `PackageJob` (`apk upgrade`), after the same simulated space check. |
| `update` | | `PackageJob` (`apk update`: fetch the package lists). |
| `estimate` | `feature?: FeatureId` or `packages?: string[]` (1–20 names) | install space (#210): `InstallEstimate` for adding them, without changing anything. `install` (the packages `apk add` would add, new dependencies included), `needed` (bytes: apk's "After this operation" figure from `apk add --simulate -v`, i.e. the installed sizes in the feed index; when apk prints none, the sum of `apk info -s` for `install`; absent when unknown), `total`, `used`, `free` (bytes, `df -k /overlay`, absent when unknown), `percent_now`, `percent_after` (used/total in %, rounded down), `fits` (false when `add` would be refused with `no-space`: free flash below `needed` plus 10%). The download itself is not counted: OpenWrt's apk keeps no package cache on the flash. The UI asks for confirmation when `percent_after` ≥ 90 and blocks when `fits` is false (`ui/src/lib/states/install-space.ts`). Same errors as `add` (`feature: "unknown"`, `packages: "not-found"`, `packages.<i>: "bad-name"`). |
| `wanted` | | router packages (#403): `WantedPackages`: `features` still missing, `state` (`none`, `waiting`, `installing` with `job`, `offline`, `failed`), `reason` (`setup`, `upgrade`), and with `failed`: `error` (`no-space`, `not-found`, `install`, `dns`: https-dns-proxy is there but does not answer), `message`, `retry_at`. |
| `want` | `features: FeatureId[]` | router packages (#403): `WantedPackages`. Lists the missing ones and tries at once; `[]` gives up. `invalid` with `features.<i>: "unknown"`. |
| `job` | `id` | `PackageJob`: `id`, `action`, `packages`, `started`, `state` (`running`, `done`, `failed`), `progress` (0–1), `log` (last 20 lines), `error` (apk's last error line, or `interrupted` when the process vanished). `not-found` for an unknown id. |
| `self` | | self-update (#225), Settings › About. `OrboSelf`: `installed` (Orbo's version in apk's database, `""` when not installed by apk), `available` (only when `apk list --upgradable orbo` has a newer one, read fresh, not cached), `feed` (a feed list has the Orbo feed), `key` (`/etc/apk/keys/orbo.pem` exists), `fingerprint` (SHA-256 of that key's DER form, as `docs/install.md` has users check it), `lists_at`, `job` (running or last job). Check for updates = `update` then `self`; Update Orbo = `upgrade { packages: ["orbo"] }` then `self` until `installed` is the new version. The package installs the feed (`/etc/apk/repositories.d/orbo.list`) and the key; its postinst comments the feed line out when another list already has it. |

**Router packages (#403).** mwan3, sqm-scripts, wireguard-tools and https-dns-proxy are optional. `/etc/orbo/packages.json` lists those a router should have and lacks; it is written by `want`, by `orbo.wizard finish`, during an upgrade from 1.7, at the first boot of a firmware image without them, and after a kept change that uses one. While it exists, busybox crond runs `/usr/libexec/orbo-packages tick` once a minute: nothing without a default route or while a change waits for Keep; else one `apk add` job for all of them, with the same space check as `add`; a failure is tried again after 1 minute, doubled up to an hour. After the install (`adopt`): Orbo's settings for https-dns-proxy, an mwan3 policy for the uplink that is up (the stock ones only know `wan`), encrypted DNS when it was waiting (`orbo.dns.doh_pending`; dnsmasq is switched over only once the proxy answers), and a network restart when netifd does not know WireGuard yet. Then the file and the cron line go.

**Upgrade from 1.7.** apk removes them as orphans in the transaction that upgrades orbo, right after orbo's post-upgrade. That script (`orbo-packages keep`) lists them when the device is a router or uses them (role from `orbo.mesh.role` and `network.relay`), downloads them and their dependencies to apk's cache in RAM while DNS and the uplinks still work, and starts `orbo-packages restore`, detached: `apk --cache-packages --wait 900 add …`, which waits for the upgrade to finish. `/etc/config` files changed since the install are kept by apk.

<!-- clients (#40) -->
## `orbo.clients` (client inventory, #40)

File `router/ucode/orbo-clients.uc`, pure logic in `router/lib/orbo/clients.uc`, vendor table `router/lib/orbo/oui.uc` (generated, see below). Backend namespace `clients`. The older `hosts` namespace stays as the raw `luci-rpc` passthrough; screens that show devices use `clients`, which merges it with everything else.

| Method | Arguments | Result |
| --- | --- | --- |
| `list` | | `{ clients: Client[] }`, online first, then by name. |
| `get` | `mac` | `Client` (`waiting: true` in `list` and `get` when [device approval](#orboapproval-approve-new-devices-before-they-get-internet-358) keeps it off the Internet) plus `sections: { host?, block?: string[], limit? }` (the UCI sections behind it). `not-found` for an unknown MAC. |
| `rename` | `mac`, `name` (at most 64 characters, no control characters; empty clears it) | `Client`. Stored in `/etc/orbo/clients.json` and effective at once: a name changes nothing on the network, so it does not go through safe apply. A named device stays in the list while offline. |
| `setFixedIp` | `mac`, `ip` (empty removes it), `label?` | `ApplyStatus`. Stages a dhcp `host` (named `orbo_<mac>`, with `mac`, `ip` and a DNS-safe `name`) or sets `ip` on the host section that already has this MAC; removal deletes Orbo's own section and only the `ip` option of anyone else's. Fields: `ip` = `bad-value`, `out-of-range` (not in a LAN-side subnet, or not the device's current one), `not-allowed` (network, broadcast or router address), `exists` (another host has it), `in-use` (another device holds a lease on it), `none` (nothing to remove). |
| `block` | `mac`, `label?` | `ApplyStatus`. Stages firewall rule `orbo_block_<mac>`: `src '*'`, `dest` the zone holding `wan` (or `*`), `src_mac`, `proto all`, `target REJECT`. New connections to the internet are refused; flows already open end when they close (fw4 accepts established flows first). `mac: exists` when already blocked. |
| `unblock` | `mac`, `label?` | `ApplyStatus`. Removes every unconditional block of this MAC: rules that only name this device are deleted, shared rules lose this MAC from `src_mac`. Scheduled rules (parental controls) are left alone. `mac: none` when nothing blocks it. |
| `setLimits` | `mac`, `down`, `up` (kbit/s, integers, 0 = no limit, at most 10,000,000), `label?` | `ApplyStatus`. Writes `/etc/orbo/limits/<mac>-<ip hex>-<down>-<up>.nft` and stages fw4 include `orbo_limit_<mac>` (`type nftables`, `position chain-prepend`, `chain forward`, `path`). The download limit matches the device's IPv4 address (its fixed IP, else its current one: `mac: no-address` without one), the upload limit its MAC; both are nftables policers (`limit rate over … drop`) ahead of the established-flows rule, so they apply at once. Each file is named after its values, so a rollback to the previous `path` always finds its file. Both 0 removes the include (`mac: none` if there is none). IPv4 only; flows that hardware or software flow offloading takes over are not limited. |
| `wake` | `mac` | `{ sent: true, mac, network, address, port: 9 }`. Sends a Wake-on-LAN magic packet (UDP, `SO_BROADCAST`) to the broadcast address of the device's network (the LAN for an unknown device). Needs `ucode-mod-socket` (a package dependency). Mostly useful for wired devices. |
| `setAccessPoint` | `mac`, `ap?` (boolean) | `Client`. access points (#346): `true` marks the device as an access point, `false` unmarks it (also a wrong guess: an Orbo, a mesh peer or an AP maker), no `ap` goes back to automatic. Stored in `/etc/orbo/clients.json` and effective at once, like `rename`; a marked device stays in the list while offline. Fields: `ap` = `bad-value`. |

Every argument is strictly typed (rpcd checks the blobmsg type): `mac`, `ip`, `name`, `label` are strings, `down` and `up` integers. `mac` accepts any common spelling (`aa-bb-…`, `aabb.ccdd.eeff`, lower case) and is returned as `AA:BB:CC:DD:EE:FF`. Mutating methods need the caller's `ubus_rpc_session`; `setFixedIp`, `block`, `unblock` and `setLimits` stage through `orbo.apply stage` with that session, so the change shows in the pending banner with its label (the router writes an English label unless the call passes `label`) and goes live only after `apply` and `keep`. Until then `list` shows the committed state. Errors from `orbo.apply` (for example `conflict` while a change set is waiting for confirmation) come back unchanged.

Sources, all read on each call (no daemon, no cache besides the decoded vendor table):

| What | From |
| --- | --- |
| DHCPv4/v6 leases, host hints (names, IPv6 addresses) | `luci-rpc getDHCPLeases`, `getHostHints` (falls back to `/tmp/dhcp.leases`) |
| IPv4 neighbours | `/proc/net/arp` (complete entries on LAN-side static interfaces) |
| Presence and port | `/sys/class/net/<bridge>/brforward` (bridge forwarding database, kept about 5 minutes) and `brif/*/port_no` |
| Wi-Fi on this router | `iwinfo assoclist` on every AP interface of `network.wireless status` |
| Fixed IPs, blocks, limits | UCI `dhcp` (`host`), `firewall` (`rule`, `include`) |
| Names, first seen | `/etc/orbo/clients.json` (0600, at most 1,000 devices; first seen is recorded the first time a device is online) |
| Vendor | `router/lib/orbo/oui.uc` |
| Other Orbo devices (#346) | `umdns browse` (`array: true`): `_http._tcp` / `_https._tcp` instances with TXT `app=orbo`, matched by IPv4 |
| Mesh satellites (#346) | `orbo.mesh status` `peers`, only on a mesh main router (`orbo.mesh.role` `main`), matched by MAC |

A device is **online** when it is associated, or in a bridge's forwarding database, or has a complete ARP entry on an interface that is not a bridge. On a bridge an ARP entry alone is not enough: Linux keeps stale entries for a long time. Devices listed while offline: unexpired leases, static leases, blocked or limited devices, named devices. The router's own MACs are left out. Traffic counters are not part of this plugin (`orbo.traffic`, #41); nlbwmon is not needed.

`Client`:

```json
{
  "mac": "3C:22:FB:90:11:AE",
  "name": "Kids iPad",
  "custom_name": "Kids iPad",
  "hostname": "Kids-iPad",
  "vendor": "Apple",
  "random_mac": false,
  "ipv4": "192.168.1.57",
  "ipv6": ["fd00::57"],
  "network": "lan",
  "online": true,
  "connection": { "type": "wifi", "band": "5g", "ifname": "phy1-ap0", "ssid": "Home", "signal": -63, "rx_rate": 433300, "tx_rate": 390000, "connected_time": 600 },
  "lease_expires": 40000,
  "fixed_ip": "192.168.1.57",
  "blocked": false,
  "limits": { "down": 20000, "up": 5000 },
  "first_seen": 1786694400,
  "sources": ["dhcp", "neigh", "wifi", "static"]
}
```

**Access points (#346).** `ap?: { kind, role?, link? }` is set when the client is an access point; `ap_mark?: boolean` is the user's mark (`setAccessPoint`). In order: `ap_mark: false` → never; another Orbo → `kind: "orbo"` with `role` from its TXT `role=router|satellite|ap` (absent for an Orbo older than this change, 1.4.1 and before); a mesh peer → `kind: "orbo"`, `role: "satellite"`; a maker of dedicated APs (`HPE Aruba`, `Ubiquiti`, `Ruckus`, `Meraki`, `EnGenius`, `Cambium`; not broad brands such as TP-Link or Netgear) → `kind: "vendor"`; `ap_mark: true` → `kind: "user"`. `link` is `wired` (on an Ethernet port) or `mesh` (a mesh peer, or behind the mesh interface) when known. The UI opens an Orbo at `http://<ip>:8888/`, anything else at `http://<ip>/`.

Every Orbo announces its role: `/etc/init.d/orbo-mdns` writes `/etc/umdns/orbo.json` (TXT `path=/`, `app=orbo`, `role=…` on `_http._tcp` 8888 and `_https._tcp` 8889) from `orbo.mesh.role` (`satellite` → `satellite`, `ap` → `ap`, `switch` → `switch` (#401), otherwise `router`) and reloads umdns. It runs on install and upgrade, at boot, and from procd's reload trigger on `/etc/config/orbo` (a role changes through safe apply, which reloads the configs it touched). The packaged file is the `router` version; a stale `orbo.json.apk-new` is removed, and `apk del orbo` removes the file.

`name` is the first of: the Orbo name, the static lease name, the DHCP host name, the host hint, the vendor, the MAC. `connection` is `{ type: "wifi", band?, ifname?, ssid?, signal?, rx_rate?, tx_rate? (kbit/s), rx_bytes?, tx_bytes?, connected_time? }`, `{ type: "wired", device }` (the bridge port, e.g. `lan2`) or `{ type: "unknown" }`. `lease_expires` is seconds left, `-1` for an infinite lease. `random_mac` marks locally administered ("private") addresses, which never have a vendor.

### OUI vendor table

`scripts/gen-oui.py <oui.csv>` writes `router/lib/orbo/oui.uc` from the IEEE MA-L registry (`https://standards-oui.ieee.org/oui/oui.csv`; Debian's `ieee-data` package ships the same file). It keeps the makers seen on home networks (about 13,500 prefixes of 119 vendors, listed in the script, with the access point makers of #346) under short names, delta-encoded per vendor in a base-32 varint alphabet: 41 KB, under the 60 KB budget that CI checks (`scripts/check-size.sh oui`). Run it by hand to refresh and commit the result; nothing is downloaded at build time or on the router. MA-M and MA-S blocks are not included.

The mock (`ui/src/mock/clients.ts`) builds the same list from the demo devices and the running config: 25 devices, 24 online (19 on Wi-Fi, 5 wired), Old tablet offline and blocked; Upstairs AP is an Orbo access point (wired) and Garden AP a Ubiquiti one (#346). Its fixed IP, block, unblock and limit calls stage the same ops and labels through the simulated safe apply; names persist with the rest of the demo state.
<!-- /clients (#40) -->

## `orbo.wifi` (Wi-Fi scan and channel advisor, #45)

File `router/ucode/orbo-wifi.uc`, pure logic (spans, DFS guard, normalisation, cache decision, scoring) in `router/lib/orbo/wifi.uc` (installed as `/usr/share/ucode/orbo/wifi.uc`), unit-tested on the host against fixtures (`router/tests/unit/wifi.test.uc`, `orbo-wifi.test.uc`). Backend namespace `wifi`. `scan` and `advise` take `radio?: string` (a `wifi-device` section, e.g. `radio1`; all radios when absent; `invalid` with `fields: { radio: "bad-name" }` or `not-found` with `fields: { radio: "not-found" }`) and `force?: boolean`.

| Method | Arguments | Result |
| --- | --- | --- |
| `scan` | `radio?`, `force?` | `{ radios: WifiRadioScan[] }`, one per radio in section order: operating `channel`, `width` (MHz), `country`, `cached`, `scanned_at`, `age`, `stale`, `skipped?` and the neighbours as `ScanResult[]` (strongest first, at most 256). |
| `advise` | `radio?`, `force?` | `{ radios: WifiAdvice[] }`: the same view without `results`, plus `networks` (neighbours scored), `action` (`keep` / `switch`), `reason`, `recommended` and `channels: WifiChannelScore[]` (every allowed channel of the band). Scans first when the cache is old, like `scan`. |
| `quality` | `mac?` | #355, below. Without `mac`: `WifiQuality` `{ now, step: 300, devices: WifiDevice[] }`, the worst first. With one: `{ now, step, device }`, the device with its `points` and `history`, or `null` when this router's Wi-Fi did not see it in 24 hours. `invalid` with `fields: { mac: "bad-value" }`. Takes no `radio` nor `force`. |

Behaviour:

- Radios come from netifd (`network.wireless status`); the plugin asks rpcd's `iwinfo` object (`info`, `scan`, `freqlist`) about the radio's AP interface. Those calls are made from inside rpcd, so they are asynchronous and need no ACL entry for the UI.
- **Never a scan that can drop clients.** A scan makes the radio leave its channel. A 5 GHz radio whose span touches a DFS channel (52–144; e.g. 36 at 160 MHz) is never scanned: the answer is `skipped: "dfs"` with the last cached results if any (`stale: true` once older than 5 minutes). Other skips: `down` (radio off or not up), `no-interface`, `no-info` (iwinfo cannot tell the channel, so the DFS guard cannot decide), `scan-failed` (previous results kept). `force` does not override any of them.
- **Cache.** Results are kept per radio in `/var/run/orbo/wifi-scan.json` (mode 0600) and answered for 5 minutes (`cached: true`, `age` in seconds). `force: true` (the Rescan button) rescans only when the cache is at least 30 s old. Two requests for the same radio while a scan runs share it.
- **Scoring** (`advise`). Load of a channel = Σ over neighbours overlapping it at the radio's width of `weight(signal) × factor`, with `weight` 1 at −50 dBm or stronger down to 0.1 at −91 dBm, factor 1 on the same primary channel, 1.2 for a partial overlap on 2.4 GHz (adjacent-channel interference), 0.5 for a different primary inside the span on 5/6 GHz; plus 1 for a DFS channel (radar check on every move) and 1.5 more for 5 GHz 120–128 (weather radar, 10-minute check in Europe). `score = round(100 / (1 + load))`. Candidates: 2.4 GHz 1, 6, 11; 5 GHz every channel whose whole block at this width is allowed; 6 GHz the preferred scanning channels (5, 21, 37, …). Allowed channels come from `iwinfo freqlist` (the regulatory domain, split by band on dual-band phys), or a conservative set for the country without it. A move is advised only when it lowers the load by at least 0.75 (about one strong network); `reason`: `least-crowded`, `within-margin` (keep), `less-crowded`, `not-recommended` (switch: the current channel is not a candidate, e.g. 2.4 GHz channel 3), `no-candidate`. A radio without results has no `action` and `channels: []`.
- Applying a recommendation is an ordinary `orbo.apply stage` of `wireless.<radio>.channel`.

- **`survey`** (#356; `scan?: boolean`) is for root only (`orbo.wifisync` and its job), not in the ACL: this router's radios for the channel plan, below. `scan: true` looks around like `scan` with `force`, with the same DFS guard and cache; otherwise it never scans.

Decision (#45): the existing `ScanResult` type is reused for the neighbours, extended with optional `mhz`, `width` and `sec` (the plugin normalizes rpcd's `ht_operation` / `vht_operation` into them). The raw `wireless.scan` (`iwinfo scan`) is removed from the contract and from the ACL: called directly it bypasses the DFS guard and the cache, so the UI can only scan through `orbo.wifi`.

**Quality per device (#355).** `/usr/libexec/orbo-wifiquality sample`, run by busybox crond once a minute (line added by `uci-defaults/90-orbo`, removed by `apk del orbo`), reads `iwinfo assoclist` on this router's access points (no scan, nothing sent) into `/tmp/orbo/wifiquality/ring.json`: RAM only, 24 hours, the 128 devices seen last, one averaged point per 5 minutes (`t`, `band`, `signal` dBm, `rx` / `tx` Mbit/s as the router receives and sends), at most 50 moves each. A **move** is a change of link (band, network name and access point) between two minutes; away for more than 3 minutes is not one. `verdict`: `restless` (6 moves or more in the last hour), `weak` (under −70 dBm in at least half of the points), `spotty` (a fifth), `fair` (median −70 to −60 dBm), `good`; `null` under 3 points. Pure logic in `router/lib/orbo/wifiquality.uc`, tests in `router/tests/unit/wifiquality.test.uc`. **Access points** that follow this router (#354) send their own devices with each request that has the current token (at most 64, the latest heard first: MAC, band, network name, signal, rates, idle time), kept as `ap-<id>.json` next to the ring; the sampler merges reports younger than 150 s, a device listed twice counting on the link with the latest frame. Their links have `ap`, the access point's name. `verdict` `far`: under −70 dBm for the last three points, while another access point served it at least 10 dB better within the day.

## `orbo.events` (event recorder, #63)

<!-- events (#63) -->

File `router/ucode/orbo-events.uc`, pure logic in `router/lib/orbo/events.uc`, the RAM ring buffer in `router/lib/orbo/eventlog.uc`. Read-only for the UI.

| Method | Arguments | Result |
| --- | --- | --- |
| `list` | `type?: EventType[]`, `client?: string` (MAC), `since?: number` (Unix s), `limit?: number` (default 100, 1–500) | `EventList`: `{ events: RouterEvent[], more }`, newest first; `more` when the filter matched more than `limit`. Bad filters are `invalid` with `fields` (`type.<i>`, `client`, `since`: `bad-value`; `limit`: `out-of-range`). |
| `summary` | `since?: number` (default: 24 h ago) | `EventSummary`: `{ since, total, by_type, by_severity, alerts }`; `alerts` are the 3 newest warnings, errors and updates, firewall blocks excepted (the dashboard's Alerts). |

`RouterEvent`:

```json
{ "id": "r0000002a", "ts": 1795350000, "type": "dhcp", "severity": "info",
  "key": "events.dhcp.lease", "params": { "mac": "d4:3a:2c:6e:55:18", "ip": "192.168.1.61", "name": "Pixel-8", "device": "br-lan" },
  "mac": "d4:3a:2c:6e:55:18" }
```

- `type`: `dhcp`, `wan-failover`, `firewall-block`, `apply`, `update`, `interface`, `device`, `system`. `severity`: `info`, `success`, `warning`, `error`.
- `key` is an `en.json` key (`events.*`), `params` its placeholders (strings and numbers). The UI renders `t(key, params)`; the router never sends English.
- `mac` (lower case) is the client the event is about, `iface` the netifd interface; `count` (> 1) for grouped events.
- `id` is `r…` for stored events and `l<logd id>` for events parsed from logd; ids from logd restart with the router.

Where events come from (no daemon, nothing on flash):

| Source | Events |
| --- | --- |
| `/etc/hotplug.d/iface/90-orbo-events` (netifd) | `interface`: `events.iface.up` (success on an uplink: `wan`, `wan2`, `wwan` and their IPv6 siblings `wan6`, `wan_6`), `events.iface.down` (warning on an uplink), `events.iface.failed`. `ifupdate` is not recorded. Outside dual WAN (#217: no mwan3 policy with two tracked uplinks), the down and failed events of an uplink not in use (left out of mwan3, or not the one carrying the traffic) are not recorded while another uplink carries the traffic. |
| `/etc/hotplug.d/dhcp/90-orbo-events` (dnsmasq `dhcp-script` → procd `hotplug.dhcp`) | `dhcp`: `events.dhcp.lease` / `events.dhcp.lease-unnamed` for a new lease. Renewals and expiries are not recorded. The package reloads dnsmasq once at install so it starts calling the script. |
| `/etc/hotplug.d/net/90-orbo-events` (kernel) | `device`: `events.net.added`, `events.net.removed`; virtual devices (`lo`, `ifb*`, `veth*`, …) are skipped. |
| `/usr/libexec/orbo-cables` (cron, #393) | `device`: `events.cable.slow`, `events.cable.errors`, `events.cable.loop` (warning), `events.cable.restored`, `events.cable.paused` (info). |
| `orbo.apply` (state-file transitions) | `apply`: `events.apply.started`, `kept` (success), `reverted`, `rolled-back` (warning, `params.reason`), `failed` (error). Each key has a `.labels` variant naming the change set's labels (`params.what`: "Internet, DNS", at most 5; `last.labels` in `orbo.apply status`) and a `.one` variant for a single change. |
| logd, read with `log read` on each call | `firewall-block` (fw4 zone logging `drop\|reject <zone> in: … SRC= PROTO= DPT=`; the same source, port and protocol within 10 min is one event with `count`), `wan-failover` (mwan3track `Interface <if> (<dev>) is offline\|online`; outside dual WAN, the offline line of an uplink not in use now is dropped and the in-use one's is `events.wan.lost` instead of `events.wan.offline`, #217). |
| `/usr/libexec/orbo-event record '<json>'` | Any other producer (cron jobs such as update checks, `update`). |

The buffer lives in `/tmp/orbo/events` (mode 0700): `log` and `log.1`, JSON lines, at most 32 KiB each (a few hundred events in 64 KiB), rotated atomically by rename under an `flock` that serialises concurrent hotplug writers. It is cleared on reboot and removed with the package.

<!-- /events (#63) -->

## v0.2 First run (setup wizard)

Contracts for #21–#35. Types (`WizardPlan`, `PortInfo`, `WanStatus`, …) are in the "v0.2 First run" block of `types.ts`. The four plugins below follow the same rules as `orbo.apply`: errors are `{ "error": { "kind", "message", "fields"? } }`, nothing outside `orbo.wizard stage`, `orbo.wizard restore`, `orbo.ports setRoles`, `orbo.wan setBridge` (#232) and `orbo.wan setUplink` (#425) changes UCI, and those only stage into the caller's session through the safe-apply library (`router/lib/orbo/safeapply.uc`), so the change then goes through `orbo.apply apply` → `keep` like any other. `mwan3` is a writable config for this milestone.

Flow: `wizard status` (show the wizard? "Skip"?) → `wizard defaults` (prefill) → the steps, calling `wizard validate` with the plan so far when leaving a step → `wizard stage` on "Apply" → `apply apply` (60 s) → `apply keep` → `wizard finish`. The plan stays in the browser (sessionStorage) until `stage`; nothing is sent to the router before the review step except reads and probes.

Field paths in `fields` and in `WizardIssue.field` are paths into the plan (`lan.dhcp.end`, `wifi.networks.0.key`, `ports.roles.lan2`, `internet.uplinks.1.pppoe.vlan`). The step is the first segment, and `WizardIssue.step` says it explicitly. Codes are i18n key suffixes: the common ones above, plus `not-supported` (`proto`: a provider profile on a router that cannot tag the line or give packets their priority, #425), `weak` (password), `bad-key` (SSH key), `no-key` (key-only without a key), `no-wan` (no port is WAN), `request-port` (the browser's port would lose its LAN role; a warning, or an error when it would end up `off`), `outside-subnet`, `overlap` (two subnets overlap), `no-radio`, `wwan-radio` (a Wi-Fi network on the band whose radio is the upstream Wi-Fi and cannot also be an access point), `no-modem`.

## `orbo.wizard` (#35)

File `router/ucode/orbo-wizard.uc`.

| Method | Arguments | Result |
| --- | --- | --- |
| `status` | | `WizardStatus`: `configured` (`orbo.main.configured = 1`, or a root password exists and the wizard never ran), `password_set` (`/etc/shadow`), `steps`, `radios` (from `network.wireless status`; `ap_sta` when the driver says whether the radio can join an upstream Wi-Fi and serve an access point at once: nl80211 interface combinations, else `iw phy <phy> info`), `pending`, `finished_at`. |
| `defaults` | | `{ plan: WizardPlan }` from the current config: roles from `orbo.ports getRoles`, uplinks from `network`, mwan3 policy, LAN, Wi-Fi (`band_ssids` only when the bands differ), system. `admin.password` is absent; `admin.ssh.keys` lists `/etc/dropbear/authorized_keys`. |
| `timezones` | | `{ zones: TimeZone[] }` sorted by name, from the zoneinfo table shipped with the package (same data as LuCI's `luci.sys.zoneinfo`), always including `UTC`. |
| `validate` | `plan: WizardPlan` | `WizardValidation`. Never fails for a bad plan: problems are in `errors` (blocking) and `warnings`. `changes` is the `PendingChange` list `stage` would produce, computed on a scratch copy (never touches the session delta). `reconnect` is set when the LAN address, the UI port's role, or the SSID/password of the network the browser is on changes. `invalid` only when `plan` is not an object. |
| `stage` | `plan: WizardPlan` | `ApplyStatus` (`state: "staged"`). Runs `validate`; any error → `invalid` with `fields` (plan path → code), nothing staged. Otherwise builds the ops for `network`, `wireless`, `dhcp`, `firewall`, `mwan3`, `system` and `orbo` and stages them as one change set labelled `Setup wizard` (all or nothing, like `orbo.apply stage`). Drops this session's earlier staged changes first (the review warns when `orbo.apply diff` is not empty). When the plan changes nothing in UCI, nothing is staged (`state` stays `idle`) and the UI calls `finish` right away. Holds `admin` (password, keys, key-only) in `/var/run/orbo/wizard.json` (mode 0600, RAM only, never logged) for `finish`. `conflict` while an apply is waiting for confirmation. |
| `finish` | | `WizardStatus`. Only after the wizard change set was kept (`orbo.apply` `last.outcome = "kept"` for it), or when `stage` found nothing to change in UCI: sets the root password (as `passwd` does), writes `authorized_keys`, sets dropbear `PasswordAuth`/`RootPasswordAuth` from `key_only` and restarts dropbear, sets `orbo.main.configured = 1` and `finished_at`, then deletes the held file. `conflict` when the change set is still staged, waiting, reverted or rolled back; `not-found` when nothing is held. |
| `restore` | `archive: string` (base64 `.tar.gz`, ≤ 512 KiB decoded), or `upload: true` for the backup uploaded with `orbo.system uploadStart`/`uploadChunk` (#66) | `WizardRestore`. Reads `etc/config/*` from an Orbo or LuCI (`sysupgrade -b`) backup, stages the writable configs among them as one change set labelled `Restore from backup` (each config replaced as a whole), lists the other entries in `skipped`. `invalid` with `fields: { archive: "bad-value" }` for something that is not a backup, `too-long` above the size limit. |

`WizardPlan` (the demo home, W2–W7):

```json
{
  "admin": { "password": "copper-lantern-river-42", "ssh": { "key_only": false, "keys": [] } },
  "ports": { "roles": { "wan": "wan", "lan1": "wan2", "lan2": "lan", "lan3": "lan", "lan4": "iot", "lan5": "guest" } },
  "internet": {
    "mode": "dual",
    "uplinks": [
      { "interface": "wan", "name": "Fiber", "proto": "dhcp" },
      { "interface": "wan2", "name": "Cable", "proto": "dhcp" }
    ],
    "dual": {
      "policy": "failover",
      "members": [
        { "interface": "wan", "metric": 1, "weight": 3 },
        { "interface": "wan2", "metric": 2, "weight": 1 }
      ],
      "track_ip": ["1.1.1.1", "9.9.9.9"],
      "interval": 5,
      "down": 3
    }
  },
  "lan": {
    "address": "192.168.1.1",
    "mask": 24,
    "dhcp": { "start": "192.168.1.100", "end": "192.168.1.250", "leasetime": 12 },
    "domain": "home.lan",
    "dns": { "mode": "encrypted" }
  },
  "wifi": {
    "country": "FR",
    "networks": [
      { "network": "lan", "enabled": true, "ssid": "Orbo-Home", "key": "maple-harbor-7319", "encryption": "sae-mixed", "bands": ["2g", "5g", "6g"] },
      { "network": "guest", "enabled": true, "ssid": "Orbo-Guest", "key": "sunny-guest-2026", "encryption": "sae-mixed", "bands": ["2g", "5g"] }
    ]
  },
  "system": { "hostname": "orbo-home", "zonename": "Europe/Paris", "update_check": false, "theme": "system" }
}
```

UCI mapping (what `stage` writes; the plugins own the details):

- `ports` → `network`: `br-lan` ports, one `bridge-vlan` per role (`lan` VLAN 1, `iot` 30, `guest` 40, untagged `:u*`), `wan`/`wan2` `device` = the port; `off` ports leave the bridge and get a `device` section for the port with `enabled 0` (`network.orbo_port_<device>` when Orbo creates it). Guest and IoT get their interface, DHCP pool and firewall zone (forward to `wan` only, DNS/DHCP input allowed) when a port or Wi-Fi uses them.
- `internet` → `network.wan`/`wan2` (`proto`, PPPoE `username`/`password`, a VLAN device `<port>.<vlan>`, static `ipaddr`/`gateway`/`dns`, modem `proto modemmanager`; DHCP with `vlan`, `macaddr`, `orange`, `bouygues`, `sfr` or `free`: see [VLAN, MAC address and providers](#vlan-mac-address-and-providers-425)), `metric` 10/20, `orbo.<interface>.name`; `dual` → `mwan3` interfaces (`track_ip`, `interval`, `down`, `up`), members `<if>_m<metric>_w<weight>`, policy `failover` or `balanced`, `default_rule_v4`/`_v6`; `wwan` → `wireless` `wifi-iface wwan` (`mode sta`) + `network.wwan` (`proto dhcp`) in its own firewall zone `wwan` (masq, input REJECT), metric 30.
- `lan` → `network.lan.ipaddr` (CIDR), `dhcp.lan.start`/`limit`/`leasetime` (`start` = offset from the network address), `dhcp.@dnsmasq[0].domain`/`local`, DNS: `encrypted` = dnsmasq `noresolv 1` + `server 127.0.0.1#5053/5054` (https-dns-proxy), `provider` = `noresolv 0`, `custom` = `server` list.
- `wifi` → `wireless.<radio>.country`; per network and band a `wifi-iface` `<network>_<band>` (`home_2g`, `guest_5g`, `iot_2g`), `disabled 1` when not enabled, removed when the network is left out; guest/iot get `isolate 1`; 6 GHz forces `encryption sae`.
- `system` → `system.@system[0].hostname`/`zonename`/`timezone`, `orbo.main.update_check`/`theme`.

Implementation (wizard #35): pure logic in `router/lib/orbo/wizard.uc` (validation, plan → ops, `defaults`, restore ops), the port-role translation in `router/lib/orbo/ports.uc` (for `orbo.ports`, #25, to reuse), the op builder in `router/lib/orbo/uciops.uc`, the zone table in `router/lib/orbo/zoneinfo.uc` (generated by `scripts/gen-zoneinfo.py` from tzdata). Details the mapping above leaves open:

- `stage` reads the committed config, validates everything (plan checks, then the `orbo.apply` op checks on the ops it built), and only then calls `orbo.apply discard` and `orbo.apply stage` over ubus with the caller's session, in chunks of 200 ops (all chunks carry the label; a refused chunk discards the whole set again). A UCI-level refusal comes back as `invalid` with `fields` keyed `config.section`.
- Ports: the bridge only filters VLANs (`bridge-vlan` per role, `lan` on `br-lan.1`) when a guest or IoT port exists or bridge VLANs are already configured; otherwise `br-lan` stays a plain bridge. A board without `br-lan` (one LAN port, e.g. the QEMU image) gets one only when the LAN ports change. A Wi-Fi-only guest or IoT network gets an empty bridge `br-guest`/`br-iot` (section `orbo_br_<id>`); new side networks get firewall zone `orbo_<id>`, forwarding to `wan` and DNS/DHCP input rules. `wan2` joins the `wan` zone.
- Uplinks: `wwan` also gets a `lan` → `wwan` forwarding. mwan3 is only written in `dual` mode (`up` = `down`), `default_rule_v4` is created when missing.
- LAN: an unchanged address keeps its `ipaddr`/`netmask` form; a new one is written in CIDR form and `netmask` removed. `lan.dns.mode: "encrypted"` without https-dns-proxy: a warning (`lan.dns.mode` `later`, `params.package: "https-dns-proxy"`); the provider's DNS is staged with `orbo.dns.doh_pending setup`, and encrypted DNS starts once the package is there (#403).
- Router packages (#403): `router_packages` (bool, optional). `finish` lists `mwan3`, `sqm`, `wireguard` and `doh` for `orbo.packages want` when the device is a router; with `false` only those an answer needs (`mwan3` for `dual`, `doh` for `encrypted`). With a `tv` port, `igmpproxy` too, always (#425). Never for an access point, a satellite, bridge mode or a switch.
- Wi-Fi: one radio per band (the first); stock or LuCI access points of `lan`/`guest`/`iot` under other names are replaced by the wizard's `<network>_<band>` sections; a radio serving an enabled network gets `disabled` removed. 6 GHz with `encryption: "none"` is refused (`wifi.networks.<i>.bands.<j>` `bad-value`).
- Admin: passwords and SSH keys with a line break are refused (`bad-value` / `bad-key`). `finish` sets the password with `passwd root` (stdin) and checks that `/etc/shadow` changed; it restarts dropbear only when `PasswordAuth`/`RootPasswordAuth` change.
- Not yet on the router: the request port (`orbo.ports`, #25) and modem detection (`orbo.wan`, #28), so `request-port` is never reported and `proto: "modem"` is `no-modem`.
- `restore` reads the archive with `tar -t` / `tar -xO` (nothing is extracted to disk from the archive's paths). uhttpd-mod-ubus refuses request bodies over 64 KiB, so through `/ubus` the archive is limited to about 48 KiB (a `sysupgrade -b` backup is typically 5–30 KiB); the 512 KiB limit applies to direct ubus calls.

## `orbo.ports` (#25)

File `router/ucode/orbo-ports.uc`, pure logic in `router/lib/orbo/ports.uc` (imported as `orbo.ports`; `orbo.wizard` uses the same module for `ports` → UCI, so there is one mapping). Ports come from `/etc/board.json` (`network.wan.device` first, then `network.lan.ports`, in board order); labels from `orbo.port_<device>.label` when set, else the board name (`wan` → "WAN", `lan2` → "LAN 2", others as is); `suggested` is the board default (`wan` → `wan`, the rest `lan`; a board without a WAN port, like the RBS350, suggests its first port as `wan`). Link state, speed and duplex come from sysfs (`/sys/class/net/<device>/carrier|speed|duplex`), `devices` from the `br-lan` FDB (`brforward`) or, for a port outside the bridge, the neighbour table. uhttpd-mod-ubus passes no client address, so the request port is found from the established TCP connections to the Orbo uhttpd ports (8888/8889): peer address (`/proc/net/tcp`, `tcp6`; IPv4-mapped peers as IPv4, an EUI-64 link-local peer carries its MAC) → neighbour table MAC (`/proc/net/arp`) → bridge FDB port, or the neighbour's device itself for a port outside the bridge (the most recent connection, by socket inode, wins; loopback peers are ignored). When that fails (Wi-Fi client, no neighbour entry, peer behind a router) no port has `is_request_port` and the UI shows no "You are here".

Roles ↔ UCI, per port and only for ports whose role changes (so a port Orbo reads as `lan` without understanding it, e.g. tagged on several VLANs, keeps its config when the roles come back unchanged):

| Role | `network` |
| --- | --- |
| `lan`, `guest`, `iot` | member of `br-lan`; once VLAN filtering is on, untagged (`<port>:u*`) in the `bridge-vlan` of its role (`lan` 1, `iot` 30, `guest` 40). VLAN filtering is turned on the first time a port becomes `guest` or `iot`: every bridge member goes into its VLAN and `lan` moves from `br-lan` to `br-lan.1`. Guest and IoT get `network.<role>` (`br-lan.<vid>`, static `192.168.40.1/24` / `192.168.30.1/24`), `dhcp.orbo_<role>` and a firewall zone named `<role>` (section `orbo_<role>`) with `orbo_<role>_wan` forwarding and `orbo_<role>_dns`/`orbo_<role>_dhcp` rules, each only when missing. Sections Orbo creates are `orbo_`-prefixed (also `orbo_vlan_<role>`, `orbo_port_<device>`) so a user's own sections are never clobbered. |
| `wan`, `wan2` | `network.wan`/`wan2` `device` = the port (a VLAN suffix `.<vid>` is kept), `disabled` removed; `wan6` follows `wan` when it was on the same device; `wan2` is created (`dhcp`, metric 20) when missing and added to the `wan` firewall zone. An uplink no port has any more gets `disabled 1`, and its `wan6` on the same device moves to the alias `@wan` (it follows `wan` from then on). |
| `off` (unused port) | out of the bridge and its VLANs, `device` section for the port with `enabled 0` (`orbo_port_<device>` when Orbo creates it, deleted again when the port gets a role). |

| Method | Arguments | Result |
| --- | --- | --- |
| `list` | | `{ ports: PortInfo[] }` in panel order (the user's order when `orbo.main.port_order` is set, see below; `index` is the position in that order). `role` reflects committed config plus the caller's staged changes. `name` from `orbo.port_<device>.name`, else the host hint of the only device behind the port, else absent. |
| `getRoles` | | `{ roles: PortRoles, suggested: PortRoles, tv?: TvService }`, every port listed. `tv` `{ provider, uplink, serial, installed }` when the provider of an uplink has a TV service: a port can then have the role `tv` ([TV box port](#tv-box-port-425)). A port whose config Orbo cannot read as one role (e.g. tagged on several VLANs) is reported `lan`. |
| `setRoles` | `roles: PortRoles`, `tv?: { serial }` | `ApplyStatus`. Stages the `network`/`dhcp`/`firewall` changes for the roles as one change set labelled `Port roles`. `invalid` with `fields`: `roles.<device>` `not-found` (no such port), `bad-value`; `roles.<device>` `required` (a board port is missing), `too-many` (a second `wan` or `wan2`), `no-tv` (a `tv` port without an uplink whose provider has a TV service); `tv.serial` `bad-value`, `too-long`; `roles` `no-wan` (unless the router has a Wi-Fi uplink, see below), or `request-port` when the caller's port would be `off`. Nothing staged on error. Roles the config already has stage nothing (the reply is `orbo.apply status`). Other errors (`conflict` while confirming, `ops.<i>` rejections) come from `orbo.apply stage` unchanged. Roles round-trip: `setRoles(r)` then `getRoles()` gives `r`. |
| `health` | | `CableHealth` `{ checked, ports: [{ device, usual, slow?: { speed, usual }, errors?, paused? }], loop: { devices } \| null }` (#393, see "Cable health" below). `checked` is false until the first check after a restart; `usual` is null until learned; `errors` counts the last hour. |
| `resetHealth` | `device`, `what`: `speed` or `errors` | `CableHealth`. `speed`: the speed the port has now becomes its usual one (without a link: forgotten), saved at once. `errors`: the cable was replaced, the errors are counted from zero. `not-found` for an unknown port, `conflict` when the check holds the lock for more than 2 s. No setting of the router changes, so no safe apply. |

<!-- repeater (#182) -->
**Repeater mode** (#182): a role map without a `wan` port is accepted when the router has a Wi-Fi uplink, committed or staged in the caller's session: `wireless.wwan` with `mode sta`, not disabled, and `network.wwan` not disabled. Every Ethernet port can then be `lan` (routed WISP: own LAN subnet, NAT through the `wwan` zone; no relayd). When the last wired uplink loses its port (no port is `wan`/`wan2` and no `wan`/`wan2` interface is left on a non-port device such as a 4G modem), the same change set also gets the wizard's mwan3 ops for a Wi-Fi-only router (`orbo.wan` `single_ops('wwan')`: the other mwan3 interfaces `enabled 0`, policy `single` with `wwan_m1_w1`, `last_resort default`, the default rules on it). When a port gets `wan` (or `wan2`) back while no wired uplink was left, `single_ops` makes that uplink the single one again. Without mwan3 there is nothing more. The Internet screen's "Repeater" choice stages the Wi-Fi uplink (`internet.label.repeater`) and then calls `setRoles` with every `wan`/`wan2` port as `lan`, so both land in one safe-apply session.
<!-- /repeater (#182) -->

<!-- cable health (#393) -->
**Cable health** (#393): pure logic in `router/lib/orbo/cables.uc`, the check in `router/libexec/orbo-cables` (`orbo-cables sample`, busybox crond, once a minute; no daemon). It only reads: sysfs (`carrier`, `speed`, `carrier_changes`, `statistics/rx_*`, `brport/state`), the bridges' address tables (`brforward`) and the last 200 lines of logd. No packet is sent, no setting is changed.

| Problem | When |
| --- | --- |
| Slow link (`slow`) | The port links under its usual speed for 10 minutes during which the device is awake (30 packets a minute received; quiet minutes count back) and is the device the speed was learned with (one MAC address in common in the bridge's table; a port outside a bridge, like WAN, is taken as the same). A sleeping computer that drops to 10 or 100 Mbps stays under the packet limit. Another device: no alert, its speed becomes the usual one after an hour. |
| Usual speed | The highest speed held for 10 minutes. A device that is always 100 Mbps has 100 as its usual speed. |
| Receive errors (`errors`) | At least 10 damaged packets and 1 in 10,000 in a 5-minute window, 3 such windows within an hour. Over after 3 hours without one, or as soon as the port is seen without a link. Counted: `rx_crc_errors` + `rx_frame_errors`, or `rx_errors` less the length, overrun, FIFO and missed ones, whichever is more. A counter that goes back (restart, driver reload) counts as no error. |
| Loop (`loop`) | 10 packets of the router's own come back within 2 minutes: the kernel's bridge says `received packet on <port> with own address as source address` (only lines with logd's kernel source count, only Ethernet ports). Over after 10 quiet minutes. One port alone can also be a device with the router's MAC address. |
| Standby (`paused`) | STP is on (`bridge/stp_state`) and has held a linked port in `blocking` for a minute. Nothing is broken: an event, no notification. |

- **What cannot be seen.** Many switch drivers do not publish their hardware counters in sysfs (Linux 6.12: mt7530 and qca8k do not, OpenWrt 25.12's realtek driver does): errors then stay at 0 and only packets that reach the CPU count as "awake", so a slow link may be told later or not at all. A loop is seen only when the router's own packets come back to its CPU: not one that a managed switch already blocks, nor one on a network the router has no address or traffic on. A cable that was already bad when the port was first seen has a slow "usual" speed. Boards with a `swconfig` switch have no per-port state.
- **STP is never turned on by Orbo**: every port stops for some seconds when it starts. To turn it on: `option stp '1'` in the bridge's `config device` section.
- **Told** once a day at most for the same problem on the same port: events (type `device`) `events.cable.slow`, `errors`, `loop` (warning), `paused`, `restored` (info), and the notification `cable` for the first three. After a restart a problem that is still there is told again.
- **Storage.** State in RAM (`/tmp/orbo/cables/state.json`). `/etc/orbo/cables.json` (0600; per port the usual speed and at most 16 MAC addresses) is written only when a usual speed or the device behind a port changed, once a day at most, and at once by `resetHealth`.
<!-- /cable health (#393) -->

<!-- switch mode (#401) -->
**Switch mode** (#401, `orbo.mesh.role = switch`, pure logic in `router/lib/orbo/switchmode.uc`). The roles are `lan` (Home), `trunk`, `guest`, `iot` and `off`; `wan` and `wan2` are `bad-value`, and `suggested` is `lan` for every port. All ports stay on the device's one bridge, whatever its name (`br-lan`; `switch` on Realtek, where the `bridge-vlan` sections name the ports and the bridge has no `ports` list): no bridge is ever created per network.

| Role | VLANs of the port |
| --- | --- |
| Home (`lan`) | Home untagged |
| Trunk (`trunk`) | Home untagged, Guest (40) and Smart home (30) tagged: the main router, access points, other switches |
| `guest`, `iot` | 40 or 30 untagged, not in Home |
| Off (`off`) | none, `enabled 0` |

Home is the VLAN `network.lan` is already on (1 unless the config says otherwise), so the switch's own address never changes VLAN. VLAN filtering is turned on only when a port is `trunk`, `guest` or `iot`. Ports in a VLAN set up by hand, and bridge members that are not board ports, are left alone.

- `list` adds, on every device: `uplink: true` on the port the main router is behind (access point, satellite and switch: the default route's gateway → neighbour table → bridge FDB), and `rx_bytes` / `tx_bytes` (sysfs counters, as the port sees them: `tx` goes to the device). Two readings give the port's traffic.
- `setRoles` errors: `roles` `no-home` (no port on Home or trunk), `roles` `request-port` (the caller's port would be `off`). A caller on another network comes through the uplink, so the uplink is then protected as the caller's port.
- `orbo.wizard validate` gives the same errors under `ports.roles`, and the warnings `request-port` (the caller's port leaves Home), `uplink-port` (the main router's port does) and `no-trunk` (a Guest or Smart home port, and no trunk to bring that network).
<!-- /switch mode (#401) -->

<!-- port order (#212) -->
**Port order** (#212): `orbo.main.port_order` is a list of devices, left to right as printed on the case (e.g. `lan3 lan2 lan1 wan` on a board whose `board.json` lists them the other way round). `list` returns the ports it names first, in that order, then the others in board order; devices the board does not have and repeats are ignored, so a stale or partial list never hides a port. Committed config plus the caller's staged changes, like `role`. There is no method for it: the LAN screen's "Reorder" stages `{ op: "set", config: "orbo", section: "main", values: { port_order: [...] } }` through `orbo.apply stage` (label `Port order`) like the other `orbo.main` preferences (quick toggles, Force HTTPS), then apply → keep. Every screen (dashboard, LAN, setup wizard, topology, clients) reads the ports from `list`, so they all follow it. `getRoles`/`setRoles` are keyed by device and do not depend on it.
<!-- /port order (#212) -->

## `orbo.wan` (#28)

File `router/ucode/orbo-wan.uc`, pure logic in `router/lib/orbo/wan.uc` (`orbo.wan`). Changes no config: uplinks are configured through `orbo.wizard stage` (and later screens), which builds its ops with the generators below. Only `setBridge` (#232) and `setUplink` (#425) stage a change themselves, into the caller's session through `orbo.apply stage`.

<!-- internet (#42) -->
The Internet screen (`#/internet`, #42) edits uplinks, dual WAN, the Wi-Fi uplink, IPv6 and Dynamic DNS without a plugin method of its own: `ui/src/routes/internet/ops.ts` builds the UCI ops from the configs it read (`uci get`), with the same mapping as `orbo.wizard stage` (below), and stages them with `orbo.apply stage` as one labelled change set per edit. Edits of a configured wired uplink go through `setUplink` (#425), so the router makes those ops. Dynamic DNS writes one `ddns` `service` section (`orbo`, or the first enabled one) and is offered only when ddns-scripts is installed (feature `ddns`); there is no live update status yet.
<!-- /internet (#42) -->

| Method | Arguments | Result |
| --- | --- | --- |
| `status` | | `WanOverview`: one `WanStatus` per configured `wan`, `wan2`, `wwan` (netifd, plus the mwan3 tracking state when mwan3 runs), detected modems (ModemManager over ubus, else none), the default rule's policy. |
| `detect` | `device` | `WanDetect`. Sends a DHCP discover (`udhcpc -n -q -t 3` without applying the lease) and a PPPoE discovery on `device`, at most 10 s. `not-found` for an unknown device. Changes no config. |
| `wwanScan` | `radio?` | `{ results: WwanScanResult[] }`: `iwinfo scan` on the radio (or every radio), merged by SSID, strongest first. |
| `wwanInfo` | | `WwanLink` (wwan band #286): the Wi-Fi uplink now, `{ connected, radio?, band?, ssid?, bssid?, channel?, signal?, quality?, macaddr?, radios: [{ radio, band, channel?, ap: string[] }] }`. See [Wi-Fi uplink band](#wi-fi-uplink-band-286). |
| `portalCheck` | | `PortalCheck`: `state` `online`, `portal` (with `url`), `offline` (with `reason`: `dns`, `no-answer`, `server-error`) or `not-connected`. See [Captive portal sign-in](#captive-portal-sign-in-185). |
| `portalOpen` | | `PortalAccess` `{ client, seconds, router? }`. Runtime only. `conflict` with `fields: { wwan: "not-found" }` when the Wi-Fi uplink is down, `not-found` with `fields: { client: "not-found" }` when the calling device has no MAC on the local network. |
| `portalClose` | | `{ closed: true }`. Ends the access of every device; does nothing when there is none. |
| `portalWatch` | | `PortalWatch` (#291) `{ failing, ssid?, since?, check?: { at, state, url?, reason? } }`: whether the Wi-Fi uplink fails its health checks now and the last automatic sign-in check of that network, as the cron sampler saved it. See [Automatic sign-in check](#automatic-sign-in-check-291). |
| `setBridge` | `enabled: boolean`, `fallback?: { address, mask }` | `BridgeChange` `{ status: ApplyStatus, hostname, port, fallback, address? }`. Bridge mode (#232) on or off, staged through `orbo.apply stage` as one change set labelled `Bridge mode` / `Router mode` (nothing staged when nothing changes: `status` is `orbo.apply status`). See [Bridge mode](#bridge-mode-232). `invalid` with `fields`: `ubus_rpc_session` `required`; `enabled` `bad-value`; on: `relayd` `not-found` (relayd not installed), `wwan` `not-found` (no Wi-Fi uplink, committed or staged in the caller's session), `wan` `not-allowed` (a wired or 4G uplink is left), `fallback.address` `bad-value` / `overlap` (in the Wi-Fi uplink's current subnet), `fallback.mask` `out-of-range` (16–30). Other errors (`conflict` while confirming) come from `orbo.apply stage`. |
| `setUplink` | `uplink: WizardUplink`, `label?: string` | `ApplyStatus` (#425). The settings of a configured `wan` or `wan2`, with the checks and ops of the wizard, staged through `orbo.apply stage` as one change set (nothing staged when nothing changes). `invalid` with `fields`: `ubus_rpc_session` / `uplink` `required`, `interface` `bad-value`, else paths into the uplink (`pppoe.vlan`, `orange.password`; `proto` `not-supported`, `no-port`, `no-modem`). `not-found` when that uplink is not configured. See [VLAN, MAC address and providers](#vlan-mac-address-and-providers-425). |
| `quality` | | `ConnectionQuality` (#254) `{ enabled, interval: 60, count, uplinks: UplinkQuality[], updated? }`: each uplink's minute samples of the last 24 hours (`{ t, state, ms?, jitter?, loss?, gw?, gw_loss? }`, oldest first), read from RAM. See [Connection quality](#connection-quality-254). |
| `qualityLive` | | `QualityLive` (live view #308) `{ enabled, interval: 2, t?, uplinks: [{ interface, state, targets, ms?, loss? }] }`: the last round of one ping per target (`t` when it started; none yet, older than 10 s or off: no `t`, `uplinks` empty), and starts the next round in the background. See [Live view](#live-view-308). |

<!-- Orange (#425) -->
### VLAN, MAC address and providers (#425)

A DHCP uplink takes an optional `vlan` (1–4094) and `macaddr`, or one **experimental** provider profile that puts the router in the place of the provider's box (France) for Internet access:

| Setting | Provider | Line |
| --- | --- | --- |
| `orange: { username, password?, macaddr }` | Orange | VLAN 832, login, priorities |
| `bouygues: { macaddr }` | Bouygues Telecom | VLAN 100, priorities, IGMPv2 |
| `sfr: { macaddr?, vendorid? }` | SFR / RED | untagged |
| `free: { macaddr, address?, large? }` | Free | VLAN 836, no DHCPv4: IPv4 in an IPv6 tunnel, see [Free](#free-ipv4-in-ipv6-425) |

They are made from what users of lafibre.info published and have **not been tried on a real line**. No phone, and the ONT is set up elsewhere; TV, with Orange and Bouygues Telecom: see [TV box port](#tv-box-port-425). `WanStatus.provider` names the profile in use. Pure logic in `router/lib/orbo/uplinkdev.uc` (device sections), `profile.uc` (how a profile sits on an uplink), `providers.uc` (the list: a profile is data, plus code where one needs it) and `orange.uc`.

- **Device.** `<port>.<vlan>`; netifd needs no section for a plain VLAN. A MAC address or priority map goes in `network.orbo_dev_<uplink>`, or, when a `device` section of that name exists (many boards set the WAN port's MAC address in one), in that section: the values it had are kept in it as `orbo_macaddr` / `orbo_egress` / `orbo_igmpversion` and put back. `<uplink>6` and the smart queues (`sqm`) on the uplink's old device follow it. `orbo.ports setRoles` moves all of it with the port.
- **On and off.** While a profile is on, the DHCP options of `<uplink>` and `<uplink>6` are its own. State in `orbo.provider_<uplink>`: `provider`, `login` (Orange) and the options that were there before, put back when the uplink becomes anything else. From one provider straight to another, those saved options stay the ones from before the first. `<uplink>6` is added when missing, then removed again.
- **Orange.** `network.<uplink>`: VLAN 832, DHCPv4 options 60, 61, 77 and 90 (authentication), no host name. `network.<uplink>6`: DHCPv6 with DUID `00030001` + MAC, a prefix and no address, options 11 (same authentication), 15, 16 and 17. The MAC address of the device, option 61 and the DUID are always the same.
- **Bouygues Telecom.** VLAN 100, DHCPv4 option 60 `BYGTELIAD`, option 61 `01` + MAC, DUID `00030001` + MAC, a prefix and an address when offered, and no DHCPv6 release (`norelease`: giving the prefix back and asking again was reported to block IPv6 for an hour). The device has `igmpversion 2`: the live channels of the TV come on it. Without a TV box port no IGMP leaves; always set, so that giving a port that role does not interrupt the line.
- **SFR / RED.** No VLAN. Option 60 is `vendorid`, which must start with `neufbox` (letters, digits, `.`, `_`, `-`, 128 at most); left out, `neufbox_NB6VAC-MAIN-R4.0.47h3_NB6VAC-FXC-r2`, which `orbo.wizard defaults` does not return. With `macaddr`, the device, option 61 and the DUID use it; without, they use the port's own address (`sendclientid hardware`, OpenWrt 25.12.6; older versions send OpenWrt's own identifiers). DHCPv6 option 16 is not sent: an OpenWrt setup without it was reported working, and the published values disagree.
- **Leases.** OpenWrt's clients do all of it, Orbo adds no retry. udhcpc asks its server at half the lease, then broadcasts in the last 30 seconds; a lost lease is asked for again every 3 seconds. The answer may come from another server than the one asked: the firewall's `Allow-DHCP-Renew` rule lets it in. A renewal that changes nothing runs no hotplug script at all: no event, no notification, no public address lookup, even with SFR's leases of a few minutes.
- **Shared IPv4.** SFR gives many lines a private address (10.x.y.z, /31) behind its own NAT. With `sfr` or `bouygues` there is no box in front, so the public address card and What's open call a private address shared (CGNAT), not "behind another router".
- **Secrets.** The authentication value (salted MD5) is made on the router when a password is given and then stays the same. The password is not stored, and `orbo.wizard defaults` does not return it: leaving it out keeps the value while `username` does not change. The value is as good as the password: it is only in `secretopts` (of `<uplink>` and `<uplink>6`), which `orbo.apply diff`, `orbo.wizard validate`, the change history and the backup comparison show as `(hidden)`. Backups contain it, like a PPPoE password.
- **Protocols `orbo_dhcp` and `orbo_dhcpv6`** (#435), for Orange only. netifd starts a DHCP client when the protocol's script hands it the whole command line through `ubus call`; when the interface goes down at that moment the call is refused, and `ubus` prints its arguments, `sendopts` included, to the system log. These two protocols (`router/netifd/orbo-dhcp.sh`, installed in `/lib/netifd/proto/`) run OpenWrt's own `dhcp.sh` and `dhcpv6.sh` with one more list, `secretopts`. Those scripts do not read it, and the command given to netifd is `/lib/netifd/orbo-dhcp-client`, which adds the list from the configuration and becomes udhcpc or odhcp6c. The value is therefore in no `ubus` call; like with OpenWrt's protocols, it is in the arguments of the running client, which root can list. netifd loads protocols only when it starts: when it does not know them yet, applying a change with such a line restarts the network once (`orbo-orange protocols`). LuCI does not know these protocols: edit the line in Orbo. `WanStatus.proto` and `WizardUplink.proto` stay `dhcp`.
- **Priority.** Orange: DHCP, ARP and neighbour discovery must leave with 802.1p priority 6, everything else with 0 and DSCP 0. Bouygues: DHCP with 6, IGMP with 5 (for the TV), everything else with 0, DSCP left alone. SFR: none. The VLAN device maps priority 6 to 6 (and 5 to 5); the nftables table `netdev orbo_<provider>_<uplink>` (egress hook) gives those packets their priority. `/usr/libexec/orbo-orange` loads it, apart from fw4, from the hooks of the DHCP clients (`/etc/udhcpc.user.d/`, `/etc/odhcp6c.user.d/`: before their first packet) and hotplug, and takes it away with the profile. It needs a kernel with `CONFIG_NETFILTER_EGRESS`, as OpenWrt's own images have: `nft -c` is asked first, and `proto` `not-supported` says when it is missing (or on a `swconfig` switch). Not covered: what the kernel sends by itself before the rules are loaded, and the DSCP of offloaded traffic that skips the VLAN device (its priority is 0).
- **Refusal.** Only known for Orange, which gives a refused line an address in 172.19.0.0/16. `WanStatus` then has `refused`, with the `code` from DHCPv4 option 125 or DHCPv6 option 17 when it has the known layout (`01xx` model or line, `0199` priority, `02xx` login or password, `03xx` closed, `04xx` billing). Orbo does not retry by itself.
- `detect` probes the port without a VLAN, so it cannot see such a line (nor one that only answers to the provider's box).
- Removing the orbo package leaves the settings, but not what loads the priority rules at the next start: go back to plain DHCP first. The removal turns `orbo_dhcp` and `orbo_dhcpv6` back into `dhcp` and `dhcpv6`, with the same options.

### Free: IPv4 in IPv6 (#425)

The least certain profile. The line only answers DHCPv6: it delegates a prefix, and IPv4 travels to Free's border relay in IPv6 packets. OpenWrt's stock packages make the tunnel; Orbo decides when.

| | Shared address (default) | Full address (`address`) |
| --- | --- | --- |
| Package (feature) | `map` (`map`) | `ds-lite` (`dslite`) |
| netifd protocol | `map`, type `map-e` | `ipip6` |
| Comes from | the line: DHCPv6 option 94 | the user; the relay from option 94, else `2a01:e00:29:200a::fffd` |
| Router's end of the tunnel | made by `map` (RFC 7597) | `<first 64 bits of the prefix>:0:ffff:ffff:0` |

- **The package comes first.** `setUplink` and the wizard answer `free.package` `not-installed` while it is missing: it comes from the Internet, which the change may take away. Installing it restarts the network once (netifd learns protocols only when it starts). `orbo.packages` puts it back after a firmware upgrade.
- **Config.** `network.<uplink>` has `disabled 1` and `orbo_tunnel 1`: netifd ignores the section, which leaves its name to the tunnel, a dynamic interface. So the firewall zone, mwan3, health checks and screens find an uplink like the others. Code that asks whether an uplink is turned off must use `is_off` (`orbo.uciops`; `uplinkOff` in the UI). `network.<uplink>6` is the line: `iface_map 0` keeps OpenWrt from making its own tunnel (`wan6_4`, 1280 bytes, lost when the prefix changes). `orbo.provider_<uplink>`: `address`, `large`. `firewall.orbo_tunnel_<uplink>` accepts protocol 4 over IPv6: without it, connections from outside only work while the router has just sent something.
- **`/usr/libexec/orbo-free`** makes the tunnel and brings it back. Not a daemon: the DHCPv6 client's hook runs it on each answer of the line, hotplug when the uplink comes or goes, procd (`/etc/init.d/orbo-free`, no instance) when a setting changes. netifd forgets a dynamic interface as soon as it goes down; a new prefix or description makes a new tunnel (with a shared address, once the old prefix expires, about a minute: map's `mapcalc` takes the first one listed). An inert interface `<uplink>6_` stands between the line's and the tunnel's address in netifd's list: without it netifd 25.12 crashes when `<uplink>6` leaves its configuration (`vlist_flush` keeps a pointer to the next interface, which that removal frees). State in `/var/run/orbo/free-<uplink>.json`.
- **Packet size.** 40 bytes go to the IPv6 header: 1460 inside a line of 1500 (OpenWrt's default would be 1280), with the wan zone's MSS clamping. `large` raises the port and the VLAN device to 1540 for 1500 inside; if the port refuses, or the line announces less, it stays at what fits. An optical module or a line that silently drops larger packets cannot be detected.
- **Pings.** The identifier of a ping must be in the shared address's ports too. fw4 ignores the rule `map` makes for that, so `inet orbo_free_<uplink>` does it: mwan3's health checks depend on it.
- **`WanStatus.tunnel`**: `{ state, shared, ports?, mtu? }`; `state` `up`, `waiting`, `no-package`, `no-prefix`, `no-rule`. A shared address counts as shared (CGNAT) for the public address and What's open; the Firewall screen names the port forwards out of its ports.
- **Not done**: TV and phone, the optical unit, UPnP and VPN servers choosing a port of the range by themselves.
- Go back to plain DHCP before removing the orbo package: nothing would make the tunnel at the next start.

### TV box port (#425)

The port role `tv` gives a provider's TV box a network of its own and joins it to the provider's TV service. **Experimental**: made from what users of lafibre.info published, never tried on a line or with a box. Pure logic and the values of each provider (`PROFILES`, by `orbo.provider_<uplink>.provider`) in `router/lib/orbo/tv.uc`; a provider without an entry has no TV port. `sync()` derives everything from the bridge's ports and the provider, and is run by `orbo.ports setRoles`, `orbo.wan setUplink`, `orbo.wizard stage` (`ports.roles`, `ports.tv.serial`) and `orbo.mesh`. Without a TV port or a provider nothing of it is left; when only the provider goes, the TV ports become `lan`.

| Section | What |
| --- | --- |
| `network.orbo_tv_br`, `orbo_tv` | Bridge `br-orbo-tv` with the TV ports (IGMP snooping on), outside `br-lan`; 192.168.50.1/24 or the next free /24 |
| `network.orbo_tv_dev`, `orbo_tv_up` | Orange only: the TV VLAN on the provider's port with a fixed address, VLAN 840, 192.168.255.254/32, every frame with 802.1p priority 5. Bouygues sends the live channels on the Internet line (VLAN 100) |
| `network.orbo_tv_local`, `orbo_tv_back`, `orbo_tv_line` | ip rules 902 and 903 for the box's network: the router's own networks and the answers to the box, then table 903, which has only the provider's line. The box so keeps to it with two lines, also without dual WAN |
| `dhcp.orbo_tv` | The provider's DNS servers (option 6). Orange: domain (15), and option 125, sent unasked: TR-069 gateway identity (enterprise 3561) with the first half of the uplink's MAC address, `serial` when given, and the model |
| `firewall.orbo_tv…` | Zone `orbo_tv`: to `wan` and the TV service; only DHCP and IGMP to the router, nothing to or from the other networks. From the TV service (Orange: zone `orbo_tvwan`; Bouygues: `wan`): IGMP in, multicast UDP to `orbo_tv` and nowhere else, without connection tracking (a tracked stream would be flow-offloaded past the multicast router) |
| `mwan3.orbo_tv`, `orbo_tv_only`, `orbo_tv_line` | With an mwan3 configuration: the first rule keeps the box on the provider's line |
| `orbo.tv` | `provider`, `serial` (Orange only: letters, digits, `-`, 32 at most, stored in capitals) |

`/etc/init.d/orbo-tv` runs igmpproxy with `/var/etc/orbo-igmpproxy.conf` (`/usr/libexec/orbo-tv conf`) while the box's network and the one the channels come from are up (started again when the address of a Bouygues line changes), and turns the package's own service off, since only one multicast router can run. When `/etc/config/igmpproxy` was changed by hand it is left alone, the relay does not start and the log says so. `igmpproxy` is a feature of `orbo.packages`, installed on demand (with `ethtool`) once the change is kept, like the router packages. `/usr/libexec/orbo-tv line`, run by the same service when an uplink comes or goes, fills table 903 and turns `rx-gro-list` off on the provider's port: OpenWrt 24.10 and 25.12 merge UDP packets there and then drop the merged ones instead of relaying them ([openwrt#25713](https://github.com/openwrt/openwrt/issues/25713)). Both are undone with the last TV port. Going from one provider with TV to the other keeps the TV ports; the serial number goes. Orbo's DNS interception and blocking do not apply to the zone. banIP's UDP limit is 0 in what Orbo writes; a banIP set up by hand with `ban_udplimit` could drop streams.

Not available on an access point, a satellite or a switch: the box belongs behind the router that has the line. Removing the orbo package leaves the network but stops the relay.
<!-- /Orange (#425) -->

<!-- bridge mode (#232) -->
### Bridge mode (#232)

A repeater (the Wi-Fi uplink is the only uplink, every Ethernet port LAN, #182) routes: its own LAN subnet, its own DHCP, NAT through the `wwan` zone. Bridge mode instead relays the upstream Wi-Fi to the LAN ports with **relayd** (package `relayd`, feature `relayd`; optional, not a dependency of orbo, installed through the package flow with the install space check), a pseudo-bridge: ARP proxy, DHCP and broadcast forwarding. Wired devices (and the router's own Wi-Fi clients) get their addresses from the upstream box and sit on its network. It works with any access point; a true WDS / 4-address bridge is not offered, since most ISP boxes refuse 4-address clients. Generator `bridge_ops(b, on, { fallback, lan? })` in `router/lib/orbo/wan.uc`, used by `setBridge` and by `orbo.wizard stage` (`internet.wwan.bridge`):

- `network.relay`: `proto relay`, `list network 'lan' 'wwan'`, `forward_dhcp 1`, `forward_bcast 1` (netifd starts relayd).
- `network.lan` stays `proto static` and moves to the fallback subnet, `192.168.254.1/24` by default (`10.254.254.1/24` when the Wi-Fi uplink is in 192.168.254.0/24; `fallback` overrides it): Orbo's own address on the LAN ports, for a computer set to a fixed address there. The router's address on the box's network is the `wwan` DHCP lease (reachable from the LAN ports through relayd); the box lists it under the router's hostname.
- `dhcp.lan`: `ignore 1`, `dhcpv4`, `dhcpv6`, `ra`, `ndp` `disabled` (dnsmasq and odhcpd serve nothing on the LAN; dnsmasq keeps running for the router itself).
- firewall: zone `wwan` `input ACCEPT`, `forward ACCEPT`, no `masq`/`mtu_fix`, and forwarding `orbo_wwan_lan` (`wwan` → `lan`) next to `lan` → `wwan`: the box's network and the LAN ports are one network.
- mwan3: interface `wwan` `enabled 0` (relayd's host routes must not be policy-routed).
- `orbo.bridge` (type `bridge`) keeps what bridge mode replaced: `lan_ipaddr` (CIDR), `dhcp_<ignore|dhcpv4|dhcpv6|ra|ndp>`, `mwan3_wwan`. Off removes `network.relay` and `orbo.bridge`, and puts these back (stock `dhcp.lan` values when relayd was configured by hand without `orbo.bridge`), the `wwan` zone back to `REJECT` with masquerade, and removes `orbo_wwan_lan`.

A bridged router reads as `isBridge` on the Internet screen (`network.relay` with `proto relay`). The wizard reads it back as `internet.wwan.bridge: true` with `lan` = `orbo.bridge.lan_ipaddr`, and warns `internet.wwan.bridge` `reconnect` when the plan turns bridge mode on or off; `reconnect` then has `bridge: "on" | "off"`, `hostname`, `fallback` (on) and `url` (on: the Wi-Fi uplink's address when it is up, else the fallback).

Turning it on or off moves the browser: the computer keeps its old lease until it asks again. The UI applies these changes with a 300 s rollback (`apply` `timeout: 300`) and shows a reconnect guide: unplug and plug back the cable (or toggle Wi-Fi), open Orbo at the address from the box (or look for the hostname in the box's device list, or use the fallback address with a fixed address on the computer), press Keep. While the change waits, the link carries a one-time reconnect token (`#orbo-reconnect=<token>&to=<screen>`, see [Reconnect token](#reconnect-token-237)), since only the session that applied can `keep` and the new address has no session.

Limitations, also listed in the UI: IPv6 is not relayed (IPv4 only for wired devices); multicast discovery (mDNS, AirPlay, Chromecast) may not cross between the box's Wi-Fi and the LAN ports; devices with several addresses (virtual machines) or non-IPv4 protocols may not work; Orbo's per-device features see less, since the box hands out the addresses. QEMU integration covers the staged ops only (relayd needs a Wi-Fi uplink to relay).
<!-- /bridge mode (#232) -->

`status`:

- An uplink is listed when `network.<id>` exists and is not `disabled 1`. `name` from `orbo.<id>.name`, `port` from `orbo.port_<device>.label` (else the device), `ipv6_prefix` from the DHCPv6 sibling (`wan6` or netifd's `wan_6`).
- `mwan3` comes from mwan3track's `/var/run/mwan3track/<id>/STATUS` (`online`/`disconnecting` → `online`, `offline`/`connecting` → `offline`, `disabled`), only for uplinks with an mwan3 `interface`; netifd down always wins. An online member whose metric in the default rule's policy is higher than another online member's is `standby`.
- `speed`: the newest speed test of that uplink (`orbo.speedtest` history: RAM, else the flash copy when persistence is on), `{ down: down_bps, up: up_bps }`; absent for an uplink never tested (#199).
- `link` (Wi-Fi uplink, #292): the station's link to the access point, `WanLink` `{ down?, up?, signal?, band? }` in bit/s and dBm, from rpcd `iwinfo assoclist` (rx rate → `down`, tx rate → `up`, signal; the entry of `info.bssid` when there are several) and `iwinfo info` (`bitrate` → `up` when the assoclist has no rate, `frequency` → `band`) on its netifd device (e.g. `phy1-sta0`), deferred since iwinfo lives in rpcd. Only while `wwan` is up; absent when neither call gives a rate. A link rate, not a measured speed: the UI shows it as "Wi-Fi link rate" only while the uplink has no `speed`.
- `policy`: `default_rule_v4`'s `use_policy` — `failover` or `balanced` (`balance`), another policy by its member metrics, absent for `single` (one uplink).
- `modems`: `mmcli -L -J` and `mmcli -m <path> -J` when ModemManager is installed (it has no ubus object), else `[]`.

`detect` runs udhcpc in the foreground with a print-only script (`/usr/libexec/orbo-dhcp-probe`), so the lease is reported and never applied, and without releasing: a port that already is a DHCP WAN keeps its lease (the server answers the second request from the same MAC with the same address). `pppoe-discovery -t 3 -a 1` (package dependency) only sends PADI and waits for PADO; it never opens a session. Both run at once, about 7 s at most (this blocks rpcd meanwhile; only the wizard's Internet step calls it). A port that is administratively down (unconfigured) is brought up for the probe and down again. A port that is a bridge member (still a LAN port) cannot be probed without cutting what is plugged in there: the bridge takes every frame before the probes' packet sockets see it, so only `carrier` is reported. `invalid` with `fields: { device: "required" | "bad-value" }` for a missing or malformed name.

`wwanScan` calls rpcd's `iwinfo scan` deferred, one radio after the other (rpcd serves `iwinfo` itself). One row per SSID (hidden networks: one per BSSID) with the bands it was heard on and the strongest BSSID's channel, signal, quality and radio. `not-found` with `fields: { radio: "not-found" }` for an unknown radio.

<!-- wwan band (#286) -->
### Wi-Fi uplink band (#286)

`WwanScanResult.seen` lists, per band the SSID was heard on (2.4, 5, 6 GHz order), the strongest BSSID there: `{ band, radio, bssid, channel, signal, quality }`. The Internet screen's Wi-Fi uplink › Edit opens on the network configured now (`wireless.wwan`: SSID, security, password, band) with the live link from `wwanInfo`; "Choose another network" opens the scan. When an SSID is heard on several bands the user picks the band, staged as `wireless.wwan.device` (the radio of that band) through `orbo.apply stage` like every Wi-Fi uplink change.

`wwanInfo` reads `wireless` (UCI), `network.wireless status` (the station's netifd interface: the iface whose `section` is `wwan`), rpcd's `iwinfo info` on that interface (deferred) and `/sys/class/net/<ifname>/address`. `connected` is true when the station on the configured radio has a non-zero BSSID and a signal; then `ssid`, `bssid`, `channel`, `signal` (dBm) and `quality` (0–100) are set. `radios` lists each `wifi-device` with a known `band`, its fixed `channel` (absent for `auto`) and the SSIDs of the enabled access points it serves (`ap`).

What moving the station to another radio implies:

- A station sets the channel of its radio: the access points on the new radio move to the upstream network's channel (a fixed `channel` there is overridden), and their clients drop for a moment while the radio switches (longer on a 5 GHz DFS channel: radar check). The UI says so when the new radio serves access points.
- The station's MAC address is the new radio's, so the upstream box sees a new client and may give a new address. In bridge mode (#232) that address is Orbo's address on the box's network, so the UI also sets `network.wwan.clientid` to the old station's client identifier (`01` + `macaddr`, when not set yet): most boxes then hand out the same lease. If the box ignores it, Orbo moves to a new address and the change is rolled back after 60 s unless confirmed from there.
- Bridge mode (relayd over `lan` and `wwan`), the zone and mwan3 settings do not depend on the radio and stay as they are. The setup wizard reads the radio back as `internet.wwan.radio` and keeps it.

`orbo.apply stage` checks the `device` of every `wireless` op when the wireless config has sections (a router without radios, such as the QEMU VM, stages into an empty one): it must name a section that exists (committed, staged or added before in the same change set), else `invalid` with `fields: { "ops.<i>.values.device": "not-found" }`.
<!-- /wwan band (#286) -->

Generators (`router/lib/orbo/wan.uc`, for `orbo.wizard stage`): `internet_ops(b, internet, ports)` adds the ops of a valid `WizardInternet` to an op builder `b` (`orbo.uciops` `builder(cfg)`, shared with the wizard, which calls this for its Internet step), with `ports` = the device of each uplink's port (`{ wan: "wan", wan2: "lan1" }`). `internet_plan_ops(cfg, internet, ports)` returns the ops directly. Values already set are left out, so building on the result gives no ops. Beyond the UCI mapping above:

- `wan2` joins the stock `wan` firewall zone (masquerade, input REJECT).
- mwan3 interfaces get `family ipv4`, `track_ip`, `interval`, `down`, `up` = `down` and `reliability 1` (one answering target is enough; the stock `wan` has 2, which never comes online with a single target).
- Policies `failover` / `balanced` and `single` use `last_resort default`: with every member offline, traffic follows the main routing table (metrics 10/20/30) instead of being dropped. The stock rules `default_rule_v4`, `default_rule_v6` and `https` (sticky, normally on `balanced`) all point at Orbo's policy, so no rule still uses stock members of a removed uplink; IPv6 has no Orbo members and falls through to the main table.
- One uplink: mwan3 is left alone when the default rule's policy already uses it (the stock config, or an earlier dual setup); otherwise (WWAN only: the stock policies only know `wan`) policy `single` holds that uplink. mwan3 interfaces of uplinks the plan no longer has get `enabled 0`; `network.wan2` / `network.wwan` get `disabled 1`, `wireless.wwan` is deleted.

WWAN recovery (travelmate-like, without a daemon): the `sta` interface is a normal netifd/wpa_supplicant client, so when the upstream disappears wpa_supplicant keeps scanning and reassociates when it comes back, netifd re-runs DHCP, and mwan3 (when `wwan` is a member: the "third backup") moves traffic away from it and back. The access points on the same radio stay up meanwhile (hostapd follows the station's channel). What travelmate adds on top, rotating through several saved upstream networks and signing in to portals automatically, is not included; signing in by hand is below.

<!-- connection quality (#254) -->
### Connection quality (#254)

Pure logic in `router/lib/orbo/quality.uc` (`orbo.quality`), the sampler `/usr/libexec/orbo-quality`, UI in `ui/src/routes/internet/QualityCard.svelte` (graph on the Internet screen) and `ui/src/routes/internet/quality.ts` (lines, outages, failovers, summary; also the dashboard's Internet card). No daemon: busybox crond runs `orbo-quality sample` once a minute (cron line added by `uci-defaults/90-orbo`, never twice, removed by `apk del orbo`).

- **What is measured.** One Internet unless dual WAN (#217, `orbo.events` `shown_uplinks`): outside dual WAN only the uplink in use (wired or Wi-Fi) is pinged, with dual WAN every member, the backup (`standby`) included through `mwan3 use <uplink>` so it is measured over its own line. Each run pings every target `count` times (one second apart, 2 s per reply, a deadline of `count` + 3 s) and the uplink's IPv4 gateway (`gw`: the local link apart from the provider), all at once from one shell (`ping -I <l3 device>`, so PPPoE's `pppoe-wan`), about `count` + 1 seconds per run.
- **Settings** (`orbo.quality`, a missing section means the defaults): `enabled` (`1`), `count` (`5`, 1–10), `gateway` (`1`), `list target` (IPv4, 3 at most). Without targets each uplink uses its dual-WAN health checks (`mwan3.<uplink>.track_ip`, so the Internet screen's Health checks set both), else `1.1.1.1` and `9.9.9.9`. Like the speed test and the portal check, an exception to "no runtime external requests": ICMP echo only, no data, and `enabled 0` stops it (the RAM samples are removed at the next run). No UI for the settings yet.
- **Sample** (one a minute per uplink, `t` = start of the minute): `state` `up` (carrying traffic), `standby` (mwan3's backup) or `down` (netifd down or mwan3 offline; nothing pinged when the link is down, so `down` alone); `ms` median round trip over every reply, `jitter` mean change between consecutive replies of a target, `loss` lost pings in percent (one decimal), `gw` / `gw_loss` the same for the gateway. A second run in the same minute replaces that minute's sample.
- **Storage.** `/tmp/orbo/quality/ring.json` (RAM, `0600`, written to `.tmp` and renamed): `{ v: 1, uplinks: { <id>: { targets, gateway?, samples } } }`, 1440 samples per uplink at most, older than 24 h dropped, never written to flash (a reboot starts empty). About 90 KB per uplink when full.
- **Reading** (`quality`): every uplink that has samples, in `wan`, `wan2`, `wwan` order. The UI merges them into one "Internet" line outside dual WAN; an outage is a run of minutes `down` or with every ping lost (a gap of more than 2 minutes ends it), a failover a minute where the first uplink `up` (in that order) changes.
- **Not reused from mwan3.** mwan3track keeps only its last check (whole milliseconds, and only with `check_quality 1`, which Orbo does not set), so it gives no jitter and no per-minute loss; its STATUS files only give each uplink's role (`state`).
<!-- /connection quality (#254) -->

<!-- live view (#308) -->
#### Live view (#308)

The Connection quality card's periods: Live (the last 60 s), 5 min, 15 min, 1 h, 24 h. 5 min to 24 h are drawn from the minute samples (one point per sample up to 1 h, 5-minute points over 24 h); outages under a minute show in seconds. Live is measured while the card shows it, without a daemon and without making rpcd wait:

- The UI calls `orbo.wan qualityLive` every 2 s while Live is chosen and the page is visible; it stops when another period is chosen, the page is left or hidden. Points are kept in the browser's memory only (the last 60 s); jitter is the change between consecutive points.
- Each call returns the last round from `/tmp/orbo/quality/live` (RAM) and, unless a round is running (lock directory `/tmp/orbo/quality/live.lock`, ignored after 10 s), starts the next one detached: one shell, `ping -c 1 -W 1 -w 2` to each target of each uplink measured (the same plan as the sampler: one Internet unless dual WAN, the backup through `mwan3 use`; no gateway ping), every ping at once, each output line tagged with its uplink, role and target, written to `.tmp` and renamed. A round lasts about 1 s (2 s at most) and is one ICMP echo per target: with the defaults, two pings every 2 s per uplink. Several open pages share the same rounds.
- So a point is about one call (2 s) old. `orbo.quality.enabled 0` turns the live view off too (nothing pinged).
<!-- /live view (#308) -->

### Captive portal sign-in (#185)

Pure logic in `router/lib/orbo/portal.uc` (`orbo.portal`), UI in `ui/src/routes/internet/PortalCard.svelte`. No daemon, no cron line, no UCI change.

**Check** (`portalCheck`): one `GET` of `orbo.portal.url` (default `http://cp.cloudflare.com/generate_204`; `http://` only, invalid values fall back to the default). It is the second exception to "no runtime external requests" (the first is the [speed test](#orbospeedtest-speed-test-61)) and never runs in the background: the UI calls it when the user presses Check, once by itself after the user joined a network on the Internet screen and kept the change, and when the user comes back to the tab while signing in. It sends no identifier.

- The name is looked up with the hotspot's own DNS servers (from its DHCP lease, else its gateway; two at most), not with dnsmasq, so encrypted DNS does not hide the portal. Both sockets are bound to the uplink's device and carry mwan3's "default" mark (`mwan3.globals.mmx_mask`), as `mwan3 use` does, so the answer is about this Wi-Fi even when another uplink carries the traffic.
- `204` → `online`; `5xx` except `511` → `offline`; anything else → `portal`. `url` is the redirect's `Location` (absolute or starting with `/`, only `http(s)`, printable ASCII without quotes, angle brackets or backslashes, 2048 characters at most), else the check URL. The UI checks the scheme again before it makes a link.
- It blocks rpcd like `detect`: 2 s per DNS server, 3 s to connect, about 6 s to read, usually well under a second.

**Access** (`portalOpen`): the portal remembers the router's MAC (NAT), so one sign-in covers every device. The page itself often does not open behind a router: rebind protection drops portal names with private addresses, encrypted or custom DNS does not know them, and mwan3 avoids an uplink without internet. The device using Orbo, found by the newest connection to Orbo's ports whose peer has a MAC (`/proc/net/tcp*`, ARP, `ip -6 neigh`), is added to a set for 600 s. With several devices using Orbo at once this can pick another one; the UI shows the address, and opening again adds the right one.

- nftables table `inet orbo_portal`: set `clients` (`ether_addr`, a timeout per device). Their IPv4 packets get mark `0x1000000` (outside mwan3's `0x3F00`), their IPv4 DNS goes to the hotspot's first server, and their IPv6 DNS to the router and forwarded IPv6 are rejected so nothing goes around it. fw4 and parental controls still filter them; DNS filtering, encrypted DNS and the VPN (rules 900/901) do not apply meanwhile, which the UI says.
- `ip -4 rule` 790 (marked: main table without its default route) and 791 (marked: table 790, the default route over the Wi-Fi uplink). When the uplink goes down its route disappears and marked packets follow the usual rules.
- The access ends when the UI sees `online` (or Cancel) and calls `portalClose`, or by itself when the timeout ends; what is left then (table and rules without devices) matches nothing. A reboot or `apk del orbo` removes it.
- The hotspot's DNS does not know the router's local name, so `router` gives the LAN address to use meanwhile.

Not covered: portals that need a certificate or app, networks that tie the sign-in to a specific device's MAC, and devices that force their own encrypted DNS.

<!-- sign-in check (#291) -->
### Automatic sign-in check (#291)

Nothing shows on the Internet screen while the internet works. The check runs by itself in two cases:

- In the UI, once, right after a change that joins a Wi-Fi network is kept (as in #185). An `online` answer there shows nothing.
- On the router, when the Wi-Fi uplink is connected but its health checks start failing. There is no daemon: the connection quality sampler (`/usr/libexec/orbo-quality sample`, busybox cron, once a minute, #254) does it after its pings, with the pure logic in `orbo.portal` (`failing`, `auto_step`, `auto_record`, `auto_view`).
  - The uplink is *failing* when netifd has `wwan` up and either mwan3track's `wwan` STATUS is `offline`, or the last two quality samples of the last 3 minutes lost every ping (`loss` 100). With connection quality off and mwan3 not tracking `wwan` (bridge mode), only the check after joining and the manual one remain.
  - When a failure starts, the sampler calls `orbo.wan portalCheck` (the same request as by hand, see above), unless this network was checked less than 5 minutes ago. While it keeps failing, it checks at most every 30 minutes.
  - The state lives in RAM in `/tmp/orbo/portal-watch.json`: `{ t, failing, ssid?, since?, at?, state?, url?, reason? }`. It is never written to flash, and it is per network (another SSID starts afresh).
  - A sign-in page that the previous check of this network did not see is recorded as an event (`type: interface`, `severity: warning`, `key: events.portal.found`, `params.ssid`, `iface: wwan`). The event shows in the dashboard's alerts and the event log.

`portalWatch` returns that state: `failing` is false when the sampler has not written for 3 minutes. The UI polls it every minute while the Wi-Fi uplink is up:

- a sign-in page found while failing → "<network> needs you to sign in" with **Open the sign-in page**;
- failing without one → a warning ("<network> may need a sign-in", plus when the last automatic check found nothing) with **Check for a sign-in page**;
- otherwise nothing.

The Internet screen's Advanced details say what the automatic check sends (the DNS query for the check host and one HTTP request to the check URL).
<!-- /sign-in check (#291) -->

## `orbo.traffic` (traffic counters, #41)

File `router/ucode/orbo-traffic.uc`, sampler `router/libexec/orbo-traffic` (installed as `/usr/libexec/orbo-traffic`), pure logic in `router/lib/orbo/traffic.uc`. Types `TrafficSummary`, `TrafficSeries`, `TrafficQuery`, `TrafficSettings`.

| Method | Arguments | Result |
| --- | --- | --- |
| `summary` | `limit?: number` (top clients, default 10, 0 = all, at most 256) | `TrafficSummary`: WAN `rate` (bytes/s, last full minute), `day` (last 24 h, with `busiest_hour`), `month` (last 30 local days, with `days` and `busiest_day`, never today), every `interfaces` entry with its `role`, `day` and `month`, the busiest `clients` (`id` = MAC, or the IP address when no MAC is known; `rate` = speed now in bytes/s over the last sample, absent when it is over 150 s old), `clients_total`, `source` and `since`. |
| `series` | `scope?: "total" \| "interface" \| "client"` (default `total`), `id` (interface name or client id, unless `total`), `range?: "1h" \| "24h" \| "30d"` (default `24h`), `step?` (seconds) | `TrafficSeries`: `start` (first bucket) and `down[]`/`up[]` bytes per bucket, oldest first; the last bucket is still running. |
| `settings` | | `TrafficSettings`: `persist`, `save_interval`, `db`, `saved_at?`, `source`, `nlbwmon` (installed), `cron` (the sampler's cron line is there), `last_sample?`. |
| `configure` | `persist: boolean` | Sets `orbo.traffic.persist` and commits `/etc/config/orbo`. On: writes the history to flash now unless it was written less than `save_interval` ago. Off: deletes the flash file. Returns `TrafficSettings`. |

Steps per range (anything else is `invalid` with `fields: { step: "bad-value" }`):

| Range | Total and interfaces | Clients | Default |
| --- | --- | --- | --- |
| 1 hour, `1h` | 60, 300 | 300 | 60 (clients 300) |
| 24 hours, `24h` | 60, 300, 3600 | 300, 3600 | 3600 |
| 30 days, `30d` | 3600, 86400 | 3600, 86400 | 86400 |

With `step: 86400` the buckets are the router's local days (30, today last), `start` is local midnight of the first one. Unknown ids answer zeros, not an error (a client may have had no traffic yet). Other errors: `fields: { id: "required" }`, `{ scope | range: "bad-value" }`, `{ limit: "out-of-range" }`, `{ persist: "required" }`.

Directions are from the home's point of view: `down` is towards the home, `up` away from it. For a WAN interface (one with a default route) `down` is what it received; for a LAN-side interface (`lan`, `guest`, `iot`, …) `down` is what the router sent into it. `total` is every WAN interface together; "router itself" on the Traffic board is `total` minus the LAN-side interfaces.

### How the counters are sampled (no daemon)

- `uci-defaults/90-orbo` adds `* * * * * /usr/libexec/orbo-traffic sample` to `/etc/crontabs/root` once (never twice) and restarts busybox crond; `apk del orbo` (postrm) removes the line, the nftables table and `/tmp/orbo/traffic`. The flash file, if any, stays like the certificate.
- Each run reads `network.interface dump` (one ubus call) and `/sys/class/net/<device>/statistics/{rx,tx}_bytes` for every up interface (one per L3 device, loopback skipped), and `/proc/net/arp` to map client addresses to MACs (IPv6 neighbours through ucode's `rtnl` module when installed).
- Per-client counters come from one process per run: `nlbw -c json -g mac` when nlbwmon is installed and running (it is never required), otherwise `nft -j list table inet orbo`. That table is Orbo's own: four dynamic sets (`up4`, `down4`, `up6`, `down6`, 4096 entries, 1 day idle timeout) filled by four rules in a `forward` hook at priority `filter + 10` (after fw4, so dropped packets do not count), keyed by the LAN-side address of packets that leave or enter through a WAN device (set `wan`, refreshed by the sampler when the WAN devices change). The sampler reloads the table when it is missing (boot, `nft flush ruleset`) and removes it while nlbwmon counts. Traffic that bypasses the forward hook (hardware flow offloading, software offloading after the first packets) is missing from the per-client counters; interface counters are unaffected.
- Counter resets (reboot, reloaded table, a smaller value) count from zero; a sample more than 10 minutes after the previous one only re-bases (nothing is invented for the gap); a delta is spread over the minutes it covers.
- An interface delta faster than its link speed + 10 % (sysfs `speed`, when the device has one) or than 10 Gbit/s is a counter glitch, not traffic: that sample only re-bases (#214).
- Ring buffers in RAM, `/tmp/orbo/traffic` (mode 0700): `m1.json` 24 h at 1 minute (interfaces and total), `m5.json` 24 h at 5 minutes (clients and total), `h1.json` 30 days hourly (everything), and `state.json` (last counters, the buckets not closed yet). A ring is rewritten only when one of its buckets closes. At most 256 client series; a client without traffic for 30 days is dropped.
- Persistence: `orbo.traffic.persist` (default `0`). When `1`, the hourly ring is written to `orbo.traffic.db` (default `/etc/orbo/traffic.json`, only file names under `/etc/orbo/` are accepted, mode 0600) when an hour closes, at most once per `orbo.traffic.save_interval` (default and minimum 3600 s). After a reboot the first run restores it into RAM.

### CPU cost

Bounded by construction: a run is one short-lived ucode process per minute, reads only sysfs/procfs files and small JSON files in tmpfs, starts at most one helper process (`nft` or `nlbw`, two when the nft table or its WAN set must be (re)loaded), never one per client or per interface, and does no work that grows with traffic volume. The rings it rewrites every minute are bounded (1440 slots × interfaces). busybox crond logs each run at its default log level; set `system.@system[0].cronloglevel='9'` to silence it. The measurement on the RBS350 (acceptance: under 1 %) is tracked in #69.

## `orbo.dns` (DNS-over-HTTPS and blocklists, #56)

File `router/ucode/orbo-dns.uc`, cron job `router/libexec/orbo-dns` (installed as `/usr/libexec/orbo-dns`), pure logic in `router/lib/orbo/dns.uc` (imported as `orbo.dns`; the wizard uses it for `lan.dns.mode = encrypted`). Types `DnsStatus`, `DnsLog`, `DnsUpstreamSet`, `DnsFilteringSet`, `BlocklistSet`. Every `set*` method stages through `orbo.apply stage` with the label `DNS` and returns `ApplyStatus` (a request that changes nothing stages nothing and returns `orbo.apply status`); validation errors are `invalid` with `fields`, nothing staged; `conflict` and `ops.<i>` rejections come from `orbo.apply` unchanged. The `set*` methods need the caller's `ubus_rpc_session`.

| Method | Arguments | Result |
| --- | --- | --- |
| `status` | | `DnsStatus`: settings (`filtering`, `schedule`, `update_at`, `allow`, `query_log`, `rebind_protection`, `max_domains`), every list with its download state (`status`: `ok`, `pending`, `error` with `error`, or `off` when neither filtering nor a group uses it; `domains`, `updated_at`, `checked_at`), `groups`, `domains` compiled into dnsmasq (`capped` when `max_domains` cut some), `upstream` (`mode`, `servers`, `doh` instances, `doh_available`, `doh_running`), today's `stats`, `updating`, `queued`, `last_update`, `next_update`, `cron`. UCI values are the caller's view (committed + staged); download state and counters are what the router runs. `upstream.doh_available` says whether https-dns-proxy is installed, `upstream.doh_pending: true` that encrypted DNS was chosen and starts once it is (#403); without the package `setUpstream { mode: "encrypted" }` is `invalid` with `mode: "not-found"`. |
| `log` | `limit?: number` (1–200, default 50) | `DnsLog`: `enabled` (query log on), recent lookups newest first (`t`, `client` address, `type`, `domain`, `result`: `blocked`, `allowed`, `cached`, `local`), `top_blocked` today (10, with the client that asked most). `fields: { limit: "out-of-range" }`. |
| `stats` | `range?: "24h" \| "7d"` (default `24h`), `client?: string` (an address from the lists) | `DnsInsights` (#294): `enabled` (query log on), `buckets` (24 hourly `{ t, allowed, blocked }` for `24h`, 7 daily ones for `7d`), `lookups`, `blocked`, `cached` over the chart's period, then over today (`24h`) or the 7 days (`7d`): `devices` that asked, `top_domains` (10 most looked-up allowed names), `top_blocked` (10, with the client that asked most), `top_clients` (10 busiest `{ client, count, blocked }`). With `client`, `device`: its `lookups`, `blocked`, `last` lookup `{ t, domain }`, 24 hourly `buckets`, `top_domains`, `top_blocked`. `fields: { range \| client: "bad-value" }`. |
| `setUpstream` | `mode: "provider" \| "custom" \| "encrypted"`, `servers?` (custom: 1–4 IPv4, `ip#port` allowed), `doh?` (encrypted: 1–2 of `{ id: "quad9" \| "cloudflare" \| "google" }` or `{ id: "custom", url: "https://…", bootstrap: [IPv4, …] }`, primary first; default Quad9 then Cloudflare) | `ApplyStatus`. `dhcp`: `noresolv` and `server` (conditional-forwarding entries `/domain/…` are kept). `https-dns-proxy`: `orbo_doh1` (127.0.0.1#5053) and `orbo_doh2` (#5054) for `encrypted`, every instance removed otherwise. Fields: `mode`, `servers`, `servers.<i>`, `doh`, `doh.<i>.id`, `doh.<i>.url`, `doh.<i>.bootstrap(.<j>)`: `required`, `too-many`, `bad-value`. |
| `setFiltering` | any of `enabled`, `schedule` (`daily`, `weekly` = Mondays, `manual`), `update_at` (`"HH:MM"`), `allow` (domains, replaces the allowlist, 500 at most), `query_log`, `rebind_protection` | `ApplyStatus`. Keys left out stay as they are (the method declares no rpcd arguments, so rpcd does not fill them in). `orbo.dns.filtering/schedule/update_at/allow`; `dhcp.<dnsmasq>.serversfile` (on: Orbo's file; off: removed if it is Orbo's), `logqueries` + `logfacility` (query log), `rebind_protection`. |
| `setLists` | `lists: BlocklistSet[]` (16 at most) | `ApplyStatus`. Replaces every list, in display order: an entry with a known `id` updates it, one without adds `orbo.dnsl_<slug of name>`, lists left out are deleted (and dropped from groups). Fields `lists.<i>.name` (`required`, `too-long`: 64), `lists.<i>.url` (`required`, `bad-value`: `http(s)://` with no quote, space or shell character, 512 at most; `exists`: a duplicate), `lists.<i>.enabled`, `lists.<i>.id`. |
| `setGroup` | `tag` (`[A-Za-z0-9_]`, 32 at most), `lists: string[]` (list ids; empty removes the group) | `ApplyStatus`. `orbo.dnsg_<tag>` (`tag`, `list`). Fields `tag`, `lists`, `lists.<i>: "not-found"`; `tag: "too-many"` past 16 groups. |
| `update` | | `{ queued: true }`: the next run of the cron job (within a minute) downloads every list in use. Nothing is downloaded by the plugin itself. |

UCI (`/etc/config/orbo`, created by `uci-defaults/90-orbo`):

```
config dns 'dns'
	option filtering '0'          # 1: dnsmasq uses the compiled lists
	option schedule 'daily'       # daily | weekly (Mondays) | manual
	option update_at '04:37'      # random 03:11–05:59 at install, router local time
	option max_domains '300000'   # domains compiled per file (1000–1000000)
	option max_list_bytes '20971520'  # per download (1 KiB–64 MiB), longer downloads are refused
	list allow 'shop.example.com'
config dns_list 'dnsl_oisd_basic'
	option name 'OISD basic'
	option url 'https://small.oisd.nl/domainswild'
	option enabled '1'
config dns_group 'dnsg_kids'
	option tag 'kids'
	list list 'dnsl_oisd_basic'
```

### Upstream and DNS-over-HTTPS

`https-dns-proxy` is optional (#403) and Orbo owns its config once both are installed (`/usr/libexec/orbo-packages`, run by `uci-defaults/90-orbo` on every install and upgrade and after Orbo installs the package): `dnsmasq_config_update '-'` and `heartbeat_domain '-'` (no lookup of the package's heartbeat domain). When Orbo's own job has just installed it, nobody asked for the package's defaults: what it wrote to dnsmasq is undone, `force_dns` is `'0'` (no DNS redirect firewall rules), and every instance is deleted unless dnsmasq already forwarded to it. When dnsmasq already forwards to the proxy before Orbo comes (on any port), it is the owner's choice: encrypted DNS stays on with their instances and their `force_dns`; only the package's `doh_*` options go from `dhcp`. With no instance nothing runs, so the proxy makes no request until DoH is turned on (wizard `encrypted` or `setUpstream`). The init script stays enabled so procd keeps its config trigger: applying a DoH change through `orbo.apply` starts or stops the instances, and `dhcp`'s trigger restarts dnsmasq. `apk del orbo` (postrm) moves dnsmasq off 127.0.0.1#5053/#5054 back to the ISP's servers, since apk removes the proxy with Orbo.

### Blocklists (no daemon)

- `uci-defaults/90-orbo` adds `* * * * * /usr/libexec/orbo-dns tick` to `/etc/crontabs/root` once (never twice); `apk del orbo` removes it, the RAM files and Orbo's dnsmasq options.
- Downloads are user-configured runtime requests: none happen until the user adds a list and turns filtering on (or a group uses it). A list is downloaded when it is in use and: never downloaded or its URL changed, its file is gone (after a reboot, lists live in RAM only), the schedule slot passed since the last attempt, "Update now" (`update`), or an hour after a failed attempt. Download: `uclient-fetch -T 30` piped through `head -c max_list_bytes+1`; a download that is too long (`too-large`), fails (`download-failed`), or has no domain (`empty`) is refused and **the previous list stays in use**.
- Parsing: hosts files (`0.0.0.0 a.example b.example`), plain domain lists, Adblock `||a.example^` (rules with options or paths are skipped), dnsmasq `address=/…/`, `local=/…/`, `server=/…/`; comments, IPs and `localhost`-style names are dropped; lower-cased, deduplicated, at most `max_domains` per list. Each list becomes `/tmp/orbo/dns/lists/<id>.txt` (one domain per line); state in `/tmp/orbo/dns/lists.json`.
- Compiling: the enabled lists, deduplicated and capped at `max_domains`, minus allowlisted domains (and their subdomains), become a dnsmasq servers-file: `server=/d/` per blocked domain (NXDOMAIN for it and its subdomains) and `server=/a/#` per allowlisted domain (forwarded as usual even under a blocked parent). The file is `<conf-dir>/.orbo-blocklist.servers` of the first dnsmasq section (default conf-dir `/tmp/dnsmasq.<section>.d`, which the init script creates and mounts into dnsmasq's jail; the dot keeps conf-dir from reading it as a config file), named by `dhcp.<section>.serversfile` while filtering is on, so turning filtering on or off goes through safe apply like any dnsmasq option. It is rewritten in place (the jail may bind-mount the file itself) only when its inputs change, then dnsmasq gets SIGHUP through procd (`service signal`), which re-reads a servers-file without a restart.
- Memory (512 MB devices): at most `max_list_bytes` (20 MiB) of download in `/tmp` at a time, list files hold only domains, and dnsmasq holds at most `max_domains` (300 000) entries, roughly 30 MB. The job reads files line by line and writes in 2000-line chunks.

### Counters and the query log

- Queries: `ubus call dnsmasq metrics` (dnsmasq's own ubus object, no signal): `dns_queries_forwarded + dns_local_answered + dns_auth_answered + dns_stale_answered`, i.e. every query answered (local answers include the cache, local names and blocked domains). These counters are cumulative since dnsmasq started; the job samples them once a minute into today's count (`/tmp/orbo/dns/stats.json`), counting from zero after a dnsmasq restart and starting over at local midnight. `status` adds what dnsmasq answered since the last sample. SIGUSR1 is not used: it only writes the statistics to syslog.
- Blocked: dnsmasq has no counter for them, so they come from the query log, only while the user turns it on (`blocked: null` otherwise; `blocked_since` when it started today). `query_log: true` sets `dhcp.<dnsmasq>.logqueries '1'` (`--log-queries=extra`) and `logfacility '/tmp/orbo-dns-query.log'`: dnsmasq then writes its log (DHCP messages included) to that file instead of syslog. Each minute the job reads the new lines (the last 1 MiB when the file grew past 2 MiB), then truncates the file (dnsmasq opened it `O_APPEND`). A query is matched to its answer by the serial number of the extra format; `config <d> is NXDOMAIN` (or `0.0.0.0`, `::`, `NODATA`) counts as blocked. Kept in `/tmp/orbo/dns/log.json`: the last 200 lookups, the day's top blocked domains (1000 at most, with up to 8 clients each), and at most 256 queries waiting for their answer. Turning the log off removes both options; the job deletes the file and the ring.
- Statistics (#294, `stats`): the same job feeds each settled lookup of the query log into `/tmp/orbo/dns/insights.json` (RAM only, mode of the other files), only while the query log is on; turning the log off deletes it, and a reboot loses it. Kept: hourly counts (allowed, blocked, from cache) for 7 days; per local day (7 days) the 400 most looked-up and 400 most blocked names (pruned to the 250 most counted when over), and up to 32 devices (the least busy one gives way) with their counts, last lookup, 40 most looked-up and 40 most blocked names (pruned to 25); per device, hourly counts for 24 h. Pruning drops the least counted names, so counts of rare names are approximate. "Allowed" is every lookup not blocked (forwarded, cached, local names).

### Groups (parental controls, #58)

dnsmasq cannot filter per client or per DHCP tag: `dhcp-option` tags only change DHCP answers. A group is a set of extra lists for the devices that parental controls tag `<tag>`. The job compiles each group's lists (downloaded even when disabled globally) with the allowlist into `/tmp/orbo/dns/groups/<tag>.servers` (same format, same caps; the file 0644 and `/tmp/orbo`, `/tmp/orbo/dns` and `groups` 0755, so an instance running as user `dnsmasq` can read it, #142) and sends SIGHUP to every dnsmasq instance when one changes. To apply it, #58 runs a second dnsmasq instance for the tag, `dhcp.orbo_<tag>` with `serversfile '/tmp/orbo/dns/groups/<tag>.servers'`, `noresolv '1'`, `server '127.0.0.1#53'` (so the main instance's filtering and upstream still apply), its own `port`, and no DHCP (the `dhcp` sections need `instance` set to the main one); the tagged devices' DNS is steered to it (a firewall `redirect` of port 53 by `src_mac` to that port). `setGroup` and `group_path(tag)` / `groups_of()` in `orbo.dns` are the hook; the instance and redirect belong to #58.

### Local names (#361)

The DNS screen names addresses without a method of its own: `ui/src/routes/dns/names.ts` builds UCI ops on `dhcp` from `uci get` (`dhcp`, `system`) and `luci-rpc getDHCPLeases`, and stages them with `orbo.apply stage`.

- An address is a `domain` section (`name`, `ip`), new ones named `orbo_name_<name>`. The name is written without the local domain when dnsmasq has `expandhosts` (it then follows a change of the local domain), in full otherwise. One IPv4 and one IPv6 section may share a name.
- Another name is a `cname` section (`cname`, `target`), both in full because dnsmasq does not expand them. The target must be a name with an address.
- Refused: the router's `system.hostname` and `localhost`, names outside the local domain, names already in a `domain`, `cname`, `hostrecord` or dnsmasq `address` entry, and names of a static or DHCP lease with another address (the same address is accepted while the device has no lease).
- Sections made by hand or in LuCI are listed too. An edit writes only the changed option; sections with several names, a wildcard or an invalid address are read-only.

## `orbo.parental` (parental controls, #58)

File `router/ucode/orbo-parental.uc`, sync `router/libexec/orbo-parental` (installed as `/usr/libexec/orbo-parental`), init script `router/init.d/orbo-parental`, fw4 include `router/nftables.d/ruleset-post/90-orbo-parental.nft`, pure logic in `router/lib/orbo/parental.uc`. Config `/etc/config/orbo_parental` (staged through `orbo.apply` like every other config, kept across sysupgrade). Types `ParentalStatus`, `ParentalGroup`, `ParentalSchedule`, `ParentalDevice`, `ParentalState`, `ParentalGroupInput`, `ParentalScheduleInput`, `ParentalTarget`.

| Method | Arguments | Result |
| --- | --- | --- |
| `status` | | `ParentalStatus`: what the router enforces now (committed config, not the caller's staged changes; read `uci.get('orbo_parental')` for those). `groups` with their `schedules`, `dns_tag` and `state`; `devices` paused on their own; `blocked` (MACs without internet now); `dns` (the #56 hook below); `timezone` (POSIX string the schedules are evaluated in); `cron` (Orbo's lines in `/etc/crontabs/root`); `synced_at` and `error` from the last sync. |
| `setGroup` | `group: ParentalGroupInput` | `ApplyStatus`. Without `id`: adds a group (section name from the name, e.g. `kids`, `kids_2`). With `id`: replaces its name, MACs, `enabled` and `filter`. Label `Parental group <name>`. Fields: `group.name` `required`/`bad-value` (1–64 characters), `group.macs` `required`/`too-many` (64), `group.macs.<i>` `bad-value`/`exists`, `group.filter` `bad-value`, `group.id` `bad-name`/`not-found`, `group` `too-many` (16 groups). |
| `deleteGroup` | `id` | `ApplyStatus`. Deletes the group and its schedules. `id` `not-found`. |
| `setSchedule` | `schedule: ParentalScheduleInput` | `ApplyStatus`. Adds (`<group>_<name>`) or replaces a schedule. Label `Schedule <name>`. Fields: `schedule.group` `not-found`, `schedule.days.<i>` `bad-value`, `schedule.start`/`stop` `required`/`bad-value` (`HH:MM`), `schedule.id` `not-found`, `schedule` `too-many` (64). |
| `deleteSchedule` | `id` | `ApplyStatus`. `id` `not-found`. |
| `pause` | `group` or `mac`, `minutes?` (1–10080; 0 or absent: until resumed), `label?` | `ApplyStatus`. Pauses a group (`paused 1`, `pause_until` = now + minutes) or one device (a `device` section `dev_<mac>`). Label `Pause <name>`, or the caller's `label` (Home Assistant #258: `Home Assistant: pause <mac>`). Fields: `group` `required`/`not-found`, `mac` `bad-value` (or both given), `minutes` `out-of-range`. |
| `resume` | `group` or `mac`, `label?` | `ApplyStatus`. Ends a pause (`paused 0`; a device's section is deleted). Schedules still apply. Nothing to resume stages nothing (the reply is `orbo.apply status`). Label `Resume <name>`, or the caller's `label`. |
| `pauseGroup` | `group`, `minutes?` (1–10080; 0 or absent: until resumed) | `ParentalStatus` after the change. Family accounts (#263): pauses one group **at once, without safe apply**: the plugin sets `paused` / `pause_until` of that group, commits `orbo_parental` alone (its own delta directory, so nobody's uncommitted `uci set` is taken along) and runs the sync. Fields: `group` `required`/`bad-name`/`not-found`, `minutes` `out-of-range`. `conflict` while any change set (Orbo's or LuCI's) waits for Keep, since its rollback would restore `orbo_parental`. The only change the `orbo-family` ACL group grants. |
| `resumeGroup` | `group` | `ParentalStatus`. Ends a group's pause at once, like `pauseGroup`. |

Errors as in the rules at the top: `invalid` with `fields` (nothing staged), `conflict` while an apply waits for confirmation (from `orbo.apply stage`). The changes take effect when the change set is applied: rpcd's `uci apply` (and a rollback) sends `config.change`, procd's reload trigger runs `/etc/init.d/orbo-parental reload`, which runs the sync. Pausing your own device cuts the browser off: the 60 s rollback then undoes it.

`pauseGroup` / `resumeGroup` (#263) skip safe apply on purpose: they are what a family account may do, and safe apply needs `orbo.apply apply`/`keep`, which act on every staged config. They change only `paused` / `pause_until` of an existing group, which only stops forwarding for that group's MACs (the router, LAN, Wi-Fi and this UI keep answering), so nobody can be locked out of the router by them; a parent who pauses their own device's group resumes from another device or waits for `minutes`.

### UCI (`/etc/config/orbo_parental`)

- `config group '<id>'`: `name`, `list mac` (any case, stored `AA:BB:…`), `enabled` (default `1`), `filter` (`off` default, `adult`), `paused` (`1` = no internet now), `pause_until` (Unix seconds; absent = until resumed; ignored once past).
- `config schedule '<id>'`: `group`, `name`, `enabled`, `list day` (`sun` … `sat`), `start`, `stop` (`HH:MM`, router local time). The window starts on each listed day; a `stop` not after `start` ends the next day (`sun` 21:00–07:00 is Sunday night to Monday morning); `start` = `stop` is a whole day.
- `config device '<id>'`: `mac`, `paused`, `pause_until`, optional `name`. Pauses one device whatever its groups.

A MAC has no internet when an enabled group it is in is paused or inside one of its enabled schedules, or its own `device` is paused. Times: `state.until` is when the current block ends (absent: until resumed, or a schedule that never ends), `state.next_pause` the next schedule start after it.

### How it is enforced (no daemon)

- nftables: Orbo's own table `inet orbo_parental`, a set `blocked` (`ether_addr`) and one rule `ether saddr @blocked counter drop` in a `forward` chain at priority `filter - 10` (before fw4, accept policy otherwise). Only forwarded traffic is dropped: the router itself (DNS, DHCP, this UI) still answers, so a paused device keeps its address and sees a "no internet" state. With flow offloading on, connections already offloaded keep going until they end; new ones are blocked.
- The table is defined in the fw4 include `/usr/share/nftables.d/ruleset-post/90-orbo-parental.nft`, which fw4 loads after its own table on every start, reload and restart: it recreates the table, flushes the chain and the set and includes `/tmp/orbo/parental/*.nft` (the elements file the sync writes; no file is not an error). So a firewall reload never loses or duplicates anything, and the set always matches the last sync.
- `orbo-parental sync` (one ucode process, exits): reads the config and `system.@system[0].timezone`, evaluates every group and device at the current local time (POSIX TZ string parsed in `parental.uc`, DST included, so a time zone change applies on the next run whatever time zone the process has), writes `/tmp/orbo/parental/blocked.nft`, runs `nft -f` on the include, rewrites Orbo's lines in `/etc/crontabs/root` only when they change (and writes `cron.update` so busybox crond re-reads it without a restart), records events, and keeps `state.json` in `/tmp/orbo/parental` (0700).
- busybox crond runs the sync at every schedule transition (`M H * * <days>`, local time, one line per distinct time) and once at the minute a timed pause ends (`M H <day> <month> *`). Nothing timed, no line. Other lines in the crontab are never touched.
- procd: `/etc/init.d/orbo-parental` (START 99, after the firewall, no instance like `/etc/init.d/firewall`) runs the sync at boot and on `config.change` of `orbo_parental` (apply, keep, rollback) or `system` (time zone; crond is restarted then, since it keeps the zone it started with).
- Events (`orbo.events`, type `device`): `events.parental.paused` (`name`, `devices`), `events.parental.schedule-start` (`name`, `devices`, `schedule`), `events.parental.resumed`; device events carry `mac`. The first sync after boot records none (baseline).
- `apk del orbo` removes the table, the cron lines, the RAM state, the include and the boot link; `/etc/config/orbo_parental` stays like `/etc/config/orbo`.

### DNS filtering hook (#56)

Per-group DNS filtering is configured here (`group.filter`) and enforced by the DNS plugin (#56), which owns dnsmasq. `status.dns` (and `dns_hook()` in `parental.uc`, for the #56 plugin to import) lists every enabled group with filtering on: `{ group, tag, filter, macs }`. `tag` is `orbo_parental_<group>`: #56 gives those MACs that dnsmasq tag (`dhcp` `host`/`tag` sections) and maps the tag to its filtering upstream or blocklist for `filter` (`adult`: adult content blocked, safe search forced). This plugin writes nothing to dnsmasq.

<!-- parental screen (#57) -->
**Not enforced yet (as of #57).** Nothing on the router applies `group.filter` today: `orbo.dns` compiles each `dnsg_<tag>` group's lists (see "Groups" above), but no `dnsg_` section is created for a parental group, and neither plugin runs the second dnsmasq instance or the port-53 redirect for the tagged MACs. Doing that safely needs a named main `dnsmasq` section and `instance` set on every `dhcp` section (otherwise the second instance would also serve DHCP), an adult-content list, and the redirect in `inet orbo_parental`; it is left to a follow-up. The Parental screen saves the setting and says it is not enforced yet.

### Parental screen (#57)

The Parental controls screen (`#/parental`) reads the caller's view of `orbo_parental` with `uci get` (staged changes included) for the groups, schedules and paused devices, and `orbo.parental status` (polled every 30 s and after every safe-apply step) for what is enforced now (`state`, `next_pause`, `blocked`). Device names and addresses come from `luci-rpc getDHCPLeases` / `getHostHints`; times are shown in the router's zone (`system.@system[0].zonename`, through `Intl`). Every action calls an `orbo.parental` method, which stages through `orbo.apply` (pending banner, apply with rollback, Keep / Revert); Pause and Resume open the review dialog right away, since they are meant to take effect now. Schedules and timed pauses are enforced by cron and procd on the router, with no browser open.
<!-- /parental screen (#57) -->

## `orbo.vpn` (vpn (#54): WireGuard server, peers and VPN clients)

File `router/ucode/orbo-vpn.uc`, pure logic in `router/lib/orbo/vpn.uc` (imported as `orbo.vpn`). Types `VpnStatus`, `VpnServer`, `VpnPeer`, `VpnPeerCreated`, `VpnClient`, `VpnClientDevice`, `VpnClientImport`. Every write is staged through `orbo.apply stage` (label `VPN server` or `VPN client`) and needs the caller's session; nothing changes before apply → keep. Writes answer `conflict` while another `orbo.vpn` write is being staged, and pass on `orbo.apply` errors (`conflict` while confirming) unchanged.

| Method | Arguments | Result |
| --- | --- | --- |
| `status` | | `VpnStatus`: `server` (null until set up; `public_key`, `subnet`, `address`, `port`, `enabled`, `up`, `endpoint?`, `wan_address?`), `peers` and `clients` with live data from `wg show all dump` (`connected` = handshake in the last 180 s, `last_handshake`, `rx_bytes`, `tx_bytes`, `remote` address while connected). Reflects the caller's staged changes. Never contains a private key. |
| `setServer` | `enabled: boolean`, `port?: number` (1–65535, default 51820), `subnet?: string` (router address in CIDR form, `/16`–`/29`, default `10.8.0.1/24`; a network address means its first host), `endpoint?: string` (host name or address the peer configs dial; `""` clears it) | `ApplyStatus`. Creates `wg0` the first time with a key from `wg genkey`; an existing key is never replaced. `invalid` with `fields`: `enabled` `required`, `port` `out-of-range`, `subnet` `bad-value` / `not-allowed` (overlaps another interface, or peers exist and the subnet would change), `endpoint` `bad-value`, `interface` `exists` (a `wg0` that is not WireGuard). |
| `addPeer` | `name: string` (1–64 characters), `access?: "full" \| "lan"` (default `full`) | `VpnPeerCreated`: `{ peer, config, status }`. Makes the device's key pair on the router, takes the lowest free address of the subnet, stages the peer (public key only) and returns the device's wg-quick `config` **once** (the UI renders the QR code and the download from it; Orbo keeps no copy of the device's private key). `full`: `AllowedIPs = 0.0.0.0/0, ::/0`; `lan` ("Home network only"): the VPN subnet and the `lan` subnet, and a firewall rule stops the peer's address from reaching `wan`. `Endpoint` is `endpoint`, else the WAN address. `invalid`: `server` `not-found` / `too-many` (subnet full), `name` `required` / `bad-value`, `access` `bad-value`, `endpoint` `required` (no endpoint set and no WAN address). |
| `renewPeer` | `id` | `VpnPeerCreated` (#52, the VPN screen's "QR code" button). A new key pair for an existing peer: stages its new public key and returns its config **once** more (same address, access and endpoint rules as `addPeer`); the old config stops working after apply → keep. `invalid`: `server` `not-found`, `endpoint` `required`; `not-found`: `id`. |
| `updatePeer` | `id`, `name?`, `access?`, `enabled?` | `ApplyStatus`. Rename (`description`), switch access (adds or removes the home-only rule), turn the peer off (`disabled 1`). The device's config is not re-issued. `id` `not-found`. |
| `removePeer` | `id` | `ApplyStatus`. Removes the peer and its home-only rule. `not-found` for an unknown id. |
| `importClient` | `name: string`, `config: string` (a wg-quick file, ≤ 16 KiB), `enabled?: boolean` (default true) | `VpnClientImport`: `{ client, ignored, status }`. Stages interface `orbo_vpnc<n>` (n = 1…8) from `[Interface]` (`PrivateKey`, `Address`, `MTU`, `ListenPort`) and one peer section per `[Peer]` (`PublicKey`, `PresharedKey`, `Endpoint`, `AllowedIPs`, `PersistentKeepalive`, default 25). `DNS` is read but not applied (devices keep the router's DNS). wg-quick-only keys (`PostUp`, `Table`, `SaveConfig`, …) are listed in `ignored`. `invalid` with `fields`: `name`, `config` (`required`, `bad-value`, `too-long`, `too-many` with 8 clients), `config.interface[.private_key \| .address \| .mtu \| .listen_port]`, `config.peer[.public_key \| .preshared_key \| .endpoint \| .allowed_ips \| .persistent_keepalive]` (`required` / `bad-value`). The private key is never echoed. |
| `updateClient` | `id`, `name?`, `enabled?`, `devices?: { mac, ip?, kill_switch? }[]` (the whole list, at most 64) | `ApplyStatus`. Turning the client off (`enabled: false`) also removes its routing and kill-switch rules, so a device is never blocked by a VPN the user switched off. A device's address is `ip`, else its static lease, else its current DHCP lease; it is pinned with a static lease (`dhcp.orbo_pin_<mac>`) when it has none. `kill_switch` defaults to true. `invalid`: `id` `not-found`, `devices.<i>.mac` `bad-value` / `exists` (listed twice, or used by another client), `devices.<i>.ip` `required` / `bad-value`. |
| `removeClient` | `id` | `ApplyStatus`. Removes the interface, its peers, route, rules, pins and, with the last client, the `vpnc` zone. |

UCI written (sections Orbo creates are `orbo_`-prefixed, except the server interface `wg0`, which LuCI users know by that name and which Orbo adopts when it already is a WireGuard interface):

| What | Sections |
| --- | --- |
| Server | `network.wg0` (`proto wireguard`, `private_key`, `listen_port`, `addresses`, `disabled`), peers `network.orbo_peer_<n>` (type `wireguard_wg0`: `description`, `public_key`, `allowed_ips <ip>/32`; peers made elsewhere are listed by their section name), `firewall.orbo_vpn` (zone `vpn` with `wg0`, input ACCEPT so peers reach DNS and the UI), forwardings `orbo_vpn_lan`, `orbo_vpn_wan`, rule `orbo_vpn_in` (UDP port from `wan`; `enabled 0` while the server is off), rule `orbo_lanonly_<peer>` (home only), `orbo.vpn_server.endpoint`. |
| Client | `network.orbo_vpnc<n>` (`proto wireguard`, `nohostroute 1`), peers `network.orbo_vpnc<n>_peer<i>` (`route_allowed_ips 0`), `network.orbo_vpnc<n>_route` (`0.0.0.0/0` on the tunnel in table `1000 + n`), `firewall.orbo_vpnc` (zone `vpnc`, masq) and `orbo_vpnc_lan` (lan → vpnc), `orbo.orbo_vpnc<n>` (type `vpn_client`: `name`, list `device '<MAC>,<ip>,<kill 0\|1>'`). |
| Per device, while the client is on | `network.orbo_vpnc<n>_s<mac>`: `rule` `src <ip>/32 lookup main suppress_prefixlength 0` priority 900 (local and LAN routes still win); `network.orbo_vpnc<n>_t<mac>`: `rule` `src <ip>/32 lookup 1000+n` priority 901; `firewall.orbo_vpnc<n>_k<mac>`: `src * src_mac <MAC> dest wan REJECT`, any family with the kill switch, IPv6 only without it (the tunnel carries the device's IPv4; its IPv6 may not go around it). |

Keys and secrets: `wg genkey` / `wg pubkey` run as short processes from the plugin; a private key goes to `wg pubkey` on stdin, never on a command line or into a file. `orbo.apply diff` shows `network` options `private_key` and `preshared_key` as `(hidden)`. The server key lives in `/etc/config/network` like any OpenWrt WireGuard interface, so a root session can still read it with `uci get network` (the ACL cannot hide one option); no `orbo.vpn` reply contains it.

netifd loads protocol handlers only when it starts, so the package's post-install restarts the network once when wireguard-tools arrived in the same transaction and netifd does not list `wireguard` in `network get_proto_handlers` yet.

Policy routing, reboot and WAN failover: everything is UCI, so netifd (rules, the route in table `1000 + n`, the tunnel) and fw4 (zone, kill switch) rebuild it at boot with no Orbo code running. Only the selected devices' source addresses look up the VPN table; the router's own traffic, including the tunnel's encrypted UDP, uses the normal routing (`nohostroute 1`: no host route pins the endpoint to one uplink). With mwan3, its rules sit at priority 1001 and above, after Orbo's 900/901, so a VPN device's packets take the tunnel whatever mwan3 marks them with, while the tunnel itself follows mwan3's policy for router traffic: when the primary uplink fails, the next handshake leaves through the backup and WireGuard follows it (the provider sees a new source address and carries on). When the tunnel is down its route disappears from table `1000 + n`, the lookup falls through to the main table and the kill-switch rule rejects the device's packets towards `wan` (`wan2` is in the same zone), so nothing leaks while the tunnel reconnects. Orbo's mark-free rules leave mwan3's mark bits (`0x3F00`) alone.

<!-- vpn screen (#52) -->
### VPN screen (#52)

The VPN screen (`#/vpn`) uses only `orbo.vpn`: `status` every 5 s, and every write through `apply.stageVia` (the plugin stages into safe apply itself; the shell shows the pending banner, apply with rollback and Keep / Revert). A device's config from `addPeer` / `renewPeer` is kept in the page's memory only (never in browser storage) until "Done" or leaving the screen; the QR code is drawn in the browser (`ui/src/lib/qr.ts`, byte mode, level M, SVG) and the download is a `blob:` file named for the WireGuard apps (`[A-Za-z0-9_=+.-]{1,15}.conf`). The on-screen preview hides the private key. The "QR code" button of an existing device calls `renewPeer` after a confirmation, because Orbo cannot show an old key again. "Advanced details" is rebuilt from `status` (no `uci get network`, so the server key is never fetched by this screen).
<!-- /vpn screen (#52) -->
<!-- vpn clients (#53) -->
VPN clients on the same screen (#53): "Import config" sends the provider's wg-quick text once to `importClient` (imported **off**, so nothing changes routing before the user picked devices and turned it on; the form is cleared afterwards) and lists `ignored` keys in a toast. "Which devices use it" edits the whole `devices` list with `updateClient` (add from the DHCP leases, remove, kill switch per device); device names come from static leases (`dhcp` host `name`), then host hints. The OpenVPN client is an install card for feature `openvpn` (`openvpn-mbedtls`, optional); once installed the card links to LuCI's OpenVPN page, Orbo does not import `.ovpn` files yet. The QEMU test `router/tests/vpn.uc` proves the kill switch with a real packet path: a network namespace on `br-lan` with the routed MAC and address cannot resolve a name through the WAN DNS server while the tunnel is down, and a device that is not on the VPN can.
<!-- /vpn clients (#53) -->

## `orbo.speedtest` (speed test, #61)

<!-- speedtest (#61) -->

File `router/ucode/orbo-speedtest.uc`, runner `router/libexec/orbo-speedtest` (installed as `/usr/libexec/orbo-speedtest`), pure logic in `router/lib/orbo/speedtest.uc`. Types `SpeedtestStatus`, `SpeedtestResult`, `SpeedtestSettings`.

| Method | Arguments | Result |
| --- | --- | --- |
| `status` | | `SpeedtestStatus`: `state` (`idle` \| `running` \| `done` \| `failed` \| `cancelled`), `progress` (0–100), while running `phase` (`starting`, `latency`, `download`, `upload`) and `live` (`idle_ms`, `down_bps`, `up_bps` so far), `started`, `finished`, `iface`, `error` (`unreachable`, `no-tls`, `no-wan`, `interrupted`, `internal`), `last` (newest `SpeedtestResult`), `server` (host name) and `estimate` `{ bytes, basis }`: the data a run will use, from the last result (`last`) or, without one, the configured limit (`limit`, an upper bound). Poll it every second or two while `running`. |
| `start` | `iface?: string` (default: the line carrying the router's own traffic) | `SpeedtestStatus` (`running`), at once: the test runs in a detached process. `conflict` while a run is going (one at a time). `invalid` with `fields: { iface: "none" }` (no line with a default route), `"not-found"`, `"not-allowed"` (a backup line needs mwan3, which routes the test over it with `mwan3 use`) or `"bad-value"`. |
| `cancel` | | `SpeedtestStatus`. Asks the running test to stop after its current round (about 2 s); it then ends `cancelled`. Does nothing when no test runs. |
| `history` | `limit?: number` (default 10, 1–30) | `{ results: SpeedtestResult[] }`, newest first. `fields: { limit: "out-of-range" }`. |
| `settings` | | `SpeedtestSettings`: `persist`, `db`, `saved_at?`, `download_url`, `upload_url`, `ping_host`, `server`, `duration`, `streams`, `limit_mb`, `lines` (`[{ iface, device, primary }]`, the lines a test can run on), `mwan3` (installed). |
| `schedule` | | `SpeedSchedule`: the scheduled tests and what the last ones said, see [below](#scheduled-speed-tests-397). |
| `setSchedule` | `enabled`, `frequency` (`daily`, `weekly`), `day` (`sun`…`sat`, for `weekly`), `time` (`HH:MM`, router time), `lines: [{ iface, enabled, down_kbit, up_kbit, allow_metered }]` | `SpeedSchedule`. Saved at once in `/etc/config/orbo` (not network-affecting, so no safe apply) with the crontab line. Lines left out keep their settings. `invalid` with `fields`: `frequency`, `day`, `time`, `lines` (`bad-value`, or `required` when it is on without a line), `lines.<iface>.down_kbit` / `up_kbit` (`out-of-range`: 0 or 100 to 10^8). `conflict` while a change set waits for Keep: a rollback would undo it. |
| `configure` | `persist: boolean` | Sets `orbo.speedtest.persist` and commits `/etc/config/orbo`. On: writes the results to flash now. Off: deletes the flash file. Returns `SpeedtestSettings`. `fields: { persist: "required" }`. |

`SpeedtestResult`:

```json
{ "ts": 1795350000, "iface": "wan", "device": "eth1", "server": "speed.cloudflare.com", "sqm": true, "duration": 10,
  "down_bps": 932000000, "up_bps": 318000000, "bytes": 1562000000,
  "idle_ms": 8, "jitter_ms": 0.4, "loaded_down_ms": 12, "loaded_up_ms": 11, "loaded_ms": 12, "bloat_ms": 4, "grade": "A" }
```

- Speeds in bit/s, latencies in ms (median of the pings). `loaded_ms` is the worse of the two directions; `bloat_ms` = `loaded_ms − idle_ms` (never negative).
- `grade` (bufferbloat, for QoS #60) from `bloat_ms`: **A** < 30, **B** < 60, **C** < 200, **D** < 400, **F** otherwise. Latency fields and `grade` are missing when the ping host did not answer.
- `sqm`: sqm-scripts had an enabled queue on this line during the test. Tests are not routed around the smart queue: with SQM on, speeds are the shaped ones and the grade shows what SQM achieves; a test with `sqm: false` measures the raw line.
- `bytes`: data the test moved (both directions).
- `scheduled: true`: the test was run by the schedule (#397). `status` has it too while such a test runs.

### How a test runs (no daemon, never scheduled)

- **Only on explicit user action**, or at the time the user chose (off by default, [below](#scheduled-speed-tests-397)). `start` takes a lock (`/tmp/orbo/speedtest/lock`), writes the initial state and launches `/usr/libexec/orbo-speedtest run <iface>` through `sh -c '… &'`, so the ubus call returns at once. The runner releases the lock when it ends; a lock whose runner died (checked through `/proc/<pid>`) is taken over by the next test, and `status` then reports the dead run as `failed` / `interrupted`.
- A run (about 25 s with the defaults): 5 pings for idle latency, then download and upload for `duration` seconds each. Each direction runs in rounds of `streams` parallel `uclient-fetch` requests (download: GET `download_url` with `{bytes}` replaced by the request size; upload: POST of a file of zeros in `/tmp/orbo/speedtest`) while `ping` runs alongside for loaded latency. Request sizes adapt so a round takes about 2 s (64 KiB up to 50 MiB down, up to 8 MiB up and at most an eighth of the free memory for all upload streams, since `uclient-fetch` holds a POST body in memory). The first round is left out of the speed when the others cover a second. A direction stops at `limit_mb` MB.
- Progress and live speeds go to `/tmp/orbo/speedtest/state.json` after every round; `cancel` drops a flag file the runner checks between rounds.
- When a test ends, `/usr/libexec/orbo-event record` adds an event (#63): type `system`, `events.speedtest.done` (`iface`, `down` and `up` in Mbit/s, `grade`) or, as a warning, `events.speedtest.failed` (`iface`, `reason`). A cancelled test records nothing.
- A backup line (not the one with the lowest-metric default route) is tested with `mwan3 use <iface>` around each request and `ping -I <device>`.
- Results: the last 30 in RAM (`/tmp/orbo/speedtest/history.json`, mode 0600 in a 0700 directory). Persistence: `orbo.speedtest.persist` (default `0`); when `1`, the list is also written to `orbo.speedtest.db` (default `/etc/orbo/speedtest.json`, only file names under `/etc/orbo/` are accepted, mode 0600) after each test, so at most one flash write per test. After a reboot the saved list is the history. `apk del orbo` removes the RAM data; the flash file stays, like the certificate.

### Scheduled speed tests (#397)

Off by default. `/usr/libexec/orbo-speedsched run` is run by busybox crond at the chosen time; its crontab line exists only while the schedule is on with at least one line. Pure logic in `router/lib/orbo/speedsched.uc`. It tests one line after the other with the same runner (`orbo-speedtest run <iface> scheduled`), so the same server, history (`scheduled: true`), events and lock: there is never more than one test at a time, manual or scheduled.

`SpeedSchedule`: `enabled`, `frequency`, `day`, `time`, `server`, `low_pct` (70), `alert_after` (3), `lines: [{ iface, up, testable, enabled, down_kbit, up_kbit, metered, allow_metered, estimate, low, alerted?, last? }]`. `down_kbit` and `up_kbit` are what the provider promises (0 = not given, that direction is not compared); `estimate` the bytes a test should take; `low` the low results in a row; `alerted` when the alert was given, until the line is well again; `last` `{ ts, verdict, reason?, low?, down_bps?, up_bps? }`.

**Before a test**, a line is `skipped` when:

- it has a data allowance (#363) and `allow_metered` is off (`allowance`), or it is on but the test would go past the allowance (`allowance-left`);
- it is down (`down`), or it is not the main line and mwan3 is not installed (`mwan3`). With mwan3 and several lines up, every scheduled test goes through `mwan3 use <iface>`, the main line's too, since a balanced or failover policy could send it elsewhere;
- the router's clock was not set since it started (`clock`, as for `orbo.allowance`);
- another test runs (`running`) or the line is in use (`in-use`: over 5 % of the promise, and over 1 Mbit/s, during 5 s). These two are looked at again every 2 minutes for up to 20 minutes.

**The verdict.** `ok` from 70 % of the promise in both directions. Under that, a direction is `unsure` when something known on the router may explain it, in this order: `in-use` (other traffic over 10 % of the promise during the transfer), `sqm` (the smart queue's limit is under the promise and the test reached at least 70 % of that limit), `link` (the same for the speed of the port), `cpu` (a core at least 85 % busy during the transfer), `test-limit` (the largest requests the router can make took under a second, for lack of memory or on a very fast line, or `limit_mb` ended the transfer in its first third), `wifi` (the line goes through Wi-Fi). Otherwise it is `low`, and so is the test. `unrated`: no promised speed. `failed`: `reason` is the test's `error`.

**The alert** comes at the third `low` in a row: an event (`events.speedtest.slow`, warning) and a notification (`speed`, see `orbo.notify`), once. `unsure`, `skipped` and `failed` neither count nor clear anything; an `ok` before the alert starts the count again. The episode ends with two tests in a row from 80 % in both directions (`events.speedtest.recovered`, no notification); only then can another alert come. Another promised speed starts the count again. A weekly test therefore needs three weeks.

The last verdicts are in RAM (`/tmp/orbo/speedtest/sched.json`). Only counts that are not zero go to flash (`/etc/orbo/speedsched.json`, about 100 bytes), when they change: a line in order never writes, and a restart does not lose a count.

What it cannot know: a slow or far speed-test server, a limit in the operator's box or behind it, and traffic that hardware flow offloading hides from the counters.

```
config speedtest_schedule 'speedtest_schedule'
	option enabled '1'
	option frequency 'daily'   # or weekly, with day 'sun'…'sat'
	option day 'sun'
	option time '04:00'

config speedtest_line 'speedtest_wan'
	option iface 'wan'
	option enabled '1'
	option down_kbit '1000000'
	option up_kbit '300000'
	option allow_metered '0'
```

### The speed test server: an exception to "no runtime external requests"

Orbo makes no request to the internet on its own. Besides the [captive portal check](#captive-portal-sign-in-185) and the [public address](#orbopubip-public-address-of-each-uplink-426), the speed test is the **only exception**, and only because the user starts it or turned on the [scheduled tests](#scheduled-speed-tests-397) (off by default; the UI shows the server and the data estimate before the run): during a test the router contacts the configured server. Defaults, in `/etc/config/orbo`:

```
config speedtest 'speedtest'
	option download_url 'https://speed.cloudflare.com/__down?bytes={bytes}'
	option upload_url 'https://speed.cloudflare.com/__up'
	option ping_host '1.1.1.1'
	option duration '10'      # seconds per direction, 3–30
	option streams '4'        # parallel requests, 1–8
	option limit_mb '1000'    # at most this many MB per direction
	option persist '0'
	option db '/etc/orbo/speedtest.json'
```

Cloudflare's speed endpoints are public, need no account and serve any size; any server with a GET that returns `{bytes}` bytes (or a fixed large file: without `{bytes}` the URL is fetched as is) and a POST that accepts a body works, e.g. one on your own network. HTTPS needs `libustream-mbedtls` (in default OpenWrt images); without it an `https://` server fails with `no-tls`. URLs and the ping host are checked (no quotes, spaces or shell characters) and fall back to the defaults when invalid.

<!-- /speedtest (#61) -->
<!-- firewall (#49) -->
### Firewall screen (#49)

The Firewall screen (`#/firewall`) has no plugin method of its own: it reads `firewall`, `network` and `orbo` with `uci get` and stages edits with `orbo.apply stage` (`ui/src/routes/firewall/ops.ts`). Zones are matched by `option name` (OpenWrt's anonymous sections and Orbo's `orbo_<role>` ones alike): `wan` Internet, `lan` Home, `guest` Guest, `iot` Smart home, `wwan` Wi-Fi uplink. "Who can reach whom" edits `forwarding` sections (allowing a pair re-enables a disabled forwarding or adds `orbo_fwd_<from>_<to>`; blocking it deletes the exact forwardings; wildcard ones are left to LuCI), labelled `Zone rules`. Zone policies set the zone's `input` and `forward`, labelled `<Zone> zone policy`; the dialog warns before blocking router access from the zone the browser is in (the zone whose subnet holds the URL's address, else `lan`). Traffic rules, NAT rules and IP sets are shown read-only with a link to LuCI.
<!-- /firewall (#49) -->
<!-- dns-ui (#55) -->
### DNS screen (#55)

The DNS & filtering screen (`#/dns`) is built on `orbo.dns` (`status` every 15 s, `log` with `limit: 8` every 10 s) plus `uci get` of `dhcp`, `orbo` and `https-dns-proxy` (Advanced details) and `luci-rpc getDHCPLeases` (device names: static lease `dhcp.host.name`, else the lease host name, else the address). Every toggle and form calls one `orbo.dns set*` method (label `DNS`), then reads `orbo.apply status` so the pending banner shows; "Update now" calls `update`. The local domain is not part of `orbo.dns`: it is staged with `orbo.apply stage` as `dhcp.<first dnsmasq>.domain`, plus `local '/<domain>/'` when `local` was unset or matched the old domain (label `Local domain`). Blocked counts, top blocked domains and recent lookups need the query log; the screen offers to turn it on with a privacy note. The Lookups card (#294) calls `stats` every 60 s (`range` from its 24 h / 7 days switch): four counters, the allowed vs blocked chart, Most looked-up, Most blocked (with Allow) and Busiest devices; a device opens a dialog from `stats` with `client`. The router has no lookup-latency counter, so the fourth counter is the next list update.
<!-- /dns-ui (#55) -->

<!-- port forwarding (#50) -->
Port forwarding (#50) is UCI only too (`ui/src/routes/firewall/forwards.ts`): a port forward is a `redirect` from an internet zone with target DNAT and a `src_dport`. New ones are `orbo_pf_<name>` (`src wan`, `target DNAT`, `dest` = the zone of `dest_ip`, `proto` a list for TCP+UDP); edits set only the changed options among name, proto, src_dport, dest, dest_ip, dest_port; off = `enabled '0'`, on = delete `enabled`; label `Port forward: <name>`. Conflicts (same zone, shared protocol, overlapping external port with another enabled forward, or with an enabled IPv4 ACCEPT `rule` from that zone without `dest`) are refused in the UI.
<!-- /port forwarding (#50) -->

<!-- upnp (#51) -->
DMZ (#51, `ui/src/routes/firewall/dmz.ts`): a DNAT `redirect` from an internet zone with `proto all`, a `dest_ip` and no `src_dport` (LuCI-compatible). Orbo's is `orbo_dmz` (one made in LuCI is edited in place: `dest_ip`, `dest`, `enabled`); off = `enabled '0'` (the device is remembered); label `DMZ`. fw4 applies redirects in section order, so a port forward added while a DMZ exists comes with an `order` op that lists the port forwards first. UPnP on/off is `upnpd.<first upnpd section>.enabled` (`1`/`0`), label `UPnP`, staged like any change.
<!-- /upnp (#51) -->

## `orbo.pubip` (public address of each uplink, #426)

<!-- public address (#426) -->

Files `router/ucode/orbo-pubip.uc`, pure logic in `router/lib/orbo/pubip.uc`, one-shot runner `router/libexec/orbo-pubip` (installed as `/usr/libexec/orbo-pubip`), hooks `router/hotplug/iface/95-orbo-pubip` and `router/hotplug/ntp/95-orbo-pubip`. Backend namespace `pubip`, types `PublicAddress*`. UI: a part of each uplink card on the Internet screen (`ui/src/routes/internet/PublicAddress.svelte`).

| Method | Arguments | Returns |
| --- | --- | --- |
| `status` | | `PublicAddressStatus`: `auto`, `service` (host asked), `lines`: per configured `wan`, `wan2`, `wwan`: `running`, `tried` (epoch s), `error` or `result`, `changed` (the line's own addresses are not those of `result` any more), `due` (automatic mode: it would look now). `result`: `at`, `ipv4` and `ipv6` (`ip`, `prefix`, `asn`, `holder`, `name`), `place` (`country`, `city`; `registered` when it is only the registry's country), `via`, `elsewhere`, `partial`. Asks nobody. |
| `lookup` | `interface` (`wan`, `wan2`, `wwan`) | `PublicAddressStatus`, with that line `running`. Starts the runner in the background; joins a lookup already running. `invalid` / `not-found` with `fields.interface`. |
| `configure` | `auto: boolean` | `PublicAddressStatus`. Saves `orbo.pubip.auto` directly; on: looks up every line not looked up yet. `conflict` while a change waits for Keep. |

**An exception to "no runtime external requests".** The provider and country of an address are not on the router, so an outside service is asked, only when the user presses the button (which names it) or turned the automatic mode on (off by default). The router asks, not the browser, over HTTPS with certificate checks. Nothing but the address is sent: no identifier, no cookie, uclient-fetch's own User-Agent. The answers stay in RAM (`/tmp/orbo/pubip/<uplink>.json`, 0600) until the restart. Family accounts have no access; a read-only account sees results but cannot ask.

**The service: RIPEstat** ([data API](https://stat.ripe.net/docs/data-api/ripestat-data-api), run by the RIPE NCC, the address registry for Europe, the Middle East and Central Asia). No key. A lookup makes 4 requests over IPv4 and 3 over IPv6, one after the other: `whats-my-ip`, `prefix-overview`, `reverse-dns-ip`, `maxmind-geo-lite` (for one family), and `rir-geo` when that has no country. Rules read on 2026-12-31: 8 requests at once per address at most, registration asked for above 1000 requests a day, no commercial use or redistribution of the data without permission ([terms](https://www.ripe.net/about-us/legal/ripestat-service-terms-and-conditions/)). The location is MaxMind's GeoLite data: the card credits it. `orbo.pubip.url` takes another server with the same data calls (`https://` only).

- **Through its own uplink.** The service's addresses are resolved first, then an `ip rule` (priority 795, `iif lo`: the router's own requests only) sends them to table 795, whose default route is this uplink's. It comes before mwan3's and the VPN's rules, works without mwan3, and is removed at the end (also by the next lookup and by the package's removal). `ip route get` must then name the uplink's device, else nothing is asked (`other-line`).
- **Never another line's address.** When the uplink has a public address of its own and the service saw another one, a VPN or relay carried the request: the family is listed in `elsewhere`, its address is neither kept nor asked about. `via` names the device the router's traffic usually leaves through when it is no uplink (a VPN).
- **Untrusted answers.** 32 KiB, 8 s without data and 15 s at most per request; no new request after 60 s. Each field is checked: the address is public and of the right family, the block contains it, the AS number is one, names are host names, countries two letters, text is valid UTF-8 without control, invisible or direction characters. Anything else is left out; `partial` when a question got no answer.
- **Errors**: `offline`, `dns`, `no-tls`, `certificate` (also a wrong clock or a sign-in page), `refused` (HTTP error), `unreachable`, `bad-answer`, `other-line`, `internal`.
- **Automatic mode.** No daemon, cron line or polling: the hotplug hook of `ifup` and of an address or prefix change waits 15 s, then looks when the line's own address changed, or when the line reconnected behind a NAT (its own address does not tell). At most once in 30 minutes per line, 5 after a failure. A change inside that time is caught up when someone opens the Internet screen (`due`). The NTP hook tries again when a lookup at start-up failed because the clock was not set. An external address that changes behind another router without the line reconnecting is not noticed.
- **Known without asking**: public, shared (CGNAT) or behind another router, from the uplink's own address (`ui/src/routes/internet/address.ts`, shared with What's open).

Unit tests: `router/tests/unit/pubip.test.uc`; QEMU: `router/tests/pubip.sh` against `tests/integration/pubip-server.py`, never the real service.
<!-- /public address (#426) -->

## `orbo.upnp` (UPnP mappings, #51)

<!-- upnp (#51) -->

File `router/ucode/orbo-upnp.uc`, pure logic in `router/lib/orbo/upnp.uc`. Types `UpnpStatus`, `UpnpMapping`. miniupnpd (package `miniupnpd-nftables`, optional, feature `upnp`) does the work; the plugin reads it and clears its mappings. On/off is UCI (see the Firewall screen above).

| Method | Arguments | Result |
| --- | --- | --- |
| `status` | | `UpnpStatus`: `installed` (`/etc/init.d/miniupnpd` exists), `enabled` (committed `upnpd` `enabled '1'`), `running` (a process whose `/proc/<pid>/exe` is `/usr/sbin/miniupnpd`), `mappings` from miniupnpd's lease file (`upnp_lease_file`, default `/var/run/miniupnpd.leases`; lines `PROTO:EXT_PORT:ADDR:PORT:EXPIRES:DESC`, the pre-2.0 form without `EXPIRES` too), TCP/UDP and IPv4 only, expired ones left out, at most 256; empty while miniupnpd is not running. |
| `clear` | | `UpnpStatus` with `cleared` (how many). Stops miniupnpd, empties the lease file, flushes `inet fw4` chains `upnp_forward`, `upnp_prerouting`, `upnp_postrouting`, starts it again when enabled. Not staged: it only closes ports, devices open them again when needed. `not-found` with `fields: { package: "not-found" }` without miniupnpd. |

<!-- /upnp (#51) -->

## `orbo.reflector` (casting and printers across networks, #362)

<!-- casting and printers (#362) -->

File `router/ucode/orbo-reflector.uc`, pure logic in `router/lib/orbo/reflector.uc`. Type `ReflectorStatus`. avahi (package `avahi-nodbus-daemon`, optional, feature `reflector`, added with `apk add --no-scripts`) reflects mDNS between the chosen networks; `/etc/init.d/orbo-reflector` runs it from the committed config, so apply, keep and rollback all reach it. Read only: on/off is UCI.

| Method | Args | Returns |
| --- | --- | --- |
| `status` | | `ReflectorStatus`: `installed` (`/usr/sbin/avahi-daemon` exists), `enabled` (committed `orbo.mdns.reflect` is `1`), `running`, `networks` (those it reflects between; a network that faces the internet is never one). |

What the Firewall screen stages (label `Casting and printers`):

- `orbo.mdns` (type `mdns`): `reflect` `1`/`0`, `list network` (`lan` and the chosen ones, at most 8).
- `firewall.orbo_mdns_<zone>`: rule `Allow-<zone>-mDNS`, UDP 5353 from the zone to the router. Only for zones whose `input` is not `ACCEPT`.
- `firewall.orbo_mdns_<zone>_fwd`: forwarding from Home to the zone, when "Let Home connect to them" is on and no other forwarding allows it. The answers come back by connection tracking; no section ever allows the zone to reach Home.

Off sets `reflect 0` and deletes every `firewall.orbo_mdns_*`; removing the package `orbo` deletes `orbo.mdns` too. Removing a VLAN on the LAN screen takes it out of the list. Only the services in `SERVICES` of `reflector.uc` cross (Chromecast, AirPlay, Android TV, Spotify Connect, Sonos, printers, scanners); host names and addresses in the answers are not filtered by avahi.

<!-- /casting and printers (#362) -->

## `orbo.exposure` (what is open from the Internet, #396)

<!-- what is open (#396) -->

File `router/ucode/orbo-exposure.uc`. Type `ExposureStatus`. Read only; nothing outside the router is asked.

| Method | Arguments | Result |
| --- | --- | --- |
| `status` | | `ExposureStatus`: `firewall` (`on`: `nft list tables inet` lists `fw4`; `off`: it does not; `unknown`: nft did not answer), `custom` (at most 20 paths: files of `/etc/nftables.d` and `/usr/share/nftables.d`, and enabled `include` sections of `firewall`, that hold more than comments; Orbo's own and miniupnpd's are left out). |

The What's open screen (`#/exposure`, `ui/src/routes/exposure/model.ts`) puts it together with `uci get` (`network`, `firewall`, `orbo`, `wireless`, `dhcp`, `upnpd`, staged changes included), `network.interface dump`, `orbo.upnp status`, `orbo.tailscale status` and the DHCP leases and host hints (device names).

- **Uplink zones**: fw4 zones named `wan*` / `wwan*`, or holding an uplink network (`wan*`, `wwan*`, or a protocol only an uplink uses; `dhcp` too, except on `lan`, `guest`, `iot`) by name or device. An uplink in no zone follows the global `input` policy.
- **Listed**: uplink zones with `input ACCEPT`; global `forward ACCEPT`; `forwarding` and ACCEPT `rule` sections from an uplink zone or `*` (to the router, a local zone or `*`); DNAT `redirect` sections (without `src_dport`: DMZ); UPnP mappings, and UPnP itself while it runs; WireGuard (the rule for an interface's `listen_port`); Tailscale while signed in.
- **Opinion**: `close` (every port, the router's own sign-in, SSH or DNS, services that are attacked all the time), `check` (SSH, unencrypted pages, more than 100 ports, a whole network, an unknown device or one without a fixed address, an address list), `fine`. ICMP, IGMP, DHCP renewal and OpenWrt's IPsec rules are recognised by what they let in, not by their name, and listed apart as normal. Disabled entries are listed apart too.
- **Close** stages `enabled '0'` on the section (label `Close: <name>`), `input` or `forward` `REJECT` for a policy, `upnpd.<section>.enabled '0'` for UPnP. Orbo's WireGuard server and Tailscale link to their screen.
- **Line**: from the uplink's own IPv4 address: 100.64.0.0/10, 192.0.0.0/24 or proto `map` is CGNAT, a private address means another router in front.
- **Unknown**: a source that failed, or files Orbo does not read, are named, and the screen then never says that nothing is open. `network` unreadable: no report at all.
- Access point, satellite and bridge mode, or no uplink network: the screen says the main router decides.

Limits: blocking rules, banIP and device approval are not subtracted (an entry can be less open than it says); a VPN client's provider side, Tailscale Funnel, IPv6 ports opened by UPnP and MAP port ranges are not looked at.

<!-- /what is open (#396) -->

## `orbo.system` (backup, restore, sysupgrade and scheduled reboot, #66)

File `router/ucode/orbo-system.uc`, pure logic in `router/lib/orbo/system.uc`. No daemon: sysupgrade, the factory reset and the Wi-Fi restart are one-shot commands started detached a few seconds after the reply. Uploads live in RAM (`/tmp/orbo/system/upload`, state in `upload.json`).

| Method | Arguments | Result |
| --- | --- | --- |
| `status` | | `SystemStatus`: `upload_max` (MemAvailable minus 16 MiB), `chunk_max` (49152 base64 characters), `backup_max` (512 KiB), `upload` (`SystemUpload` or null), `reboot` (`RebootSchedule`, with `next` when on), `luci` (#201: `{ installed, http_port, https_port }`; `installed` from `/www/cgi-bin/luci`, since the stock `uhttpd.main` serves `/www` on port 80 without LuCI too; the ports are the first `listen_http`/`listen_https` of `uhttpd.main`, read only, null when LuCI is missing). |
| `sensors` | | `{ sensors: TemperatureSensor[] }` (#365), `lib/orbo/sensors.uc`: the thermal zones (`/sys/class/thermal`) and hwmon temperatures (`/sys/class/hwmon`; the thermal core's hwmon twins are skipped). Each is `{ id, name, kind: "cpu" \| "wifi" \| "sfp" \| "disk" \| "other", c, crit?, level: "ok" \| "warm" \| "critical" }`. Readings of exactly 0 or outside -30 to 130 °C are left out; `crit` is the sensor's own critical threshold (50 to 150 °C) and `level` is always `ok` without one. Empty without a sensor: the UI shows nothing. |
| `backup` | | `SystemBackup` `{ name, size, data }`: `sysupgrade -k -b` (falls back to `-b`), base64, file deleted right away. Name `backup-<hostname>-<YYYY-MM-DD>.tar.gz`. `unknown` above 700 KiB (ubus message limit). |
| `uploadStart` | `kind: "backup" \| "firmware"`, `size` (bytes) | `SystemUpload` (`state: "receiving"`). Drops any earlier upload. `invalid` with `fields: { size: "too-long" }` and `params.max` when `size` is above `upload_max` (backups: also above `backup_max`), `kind: "bad-value"`, `size: "required"`. |
| `uploadChunk` | `offset`, `data` (base64, at most `chunk_max` characters) | `SystemUpload`. `offset` must equal `received` (`bad-value`, `params.received` says where to resume). The last chunk sets `state: "complete"` and `sha256`; a backup that is not gzip is dropped (`data: "bad-value"`). `conflict` with `upload: "none"` when nothing is receiving. |
| `uploadCancel` | | `SystemStatus`; the upload is deleted. |
| `firmwareCheck` | | `SystemUpload` with `check: { ok, messages }` from `sysupgrade -T` (the reasons it refuses the image: board, metadata, …). `conflict` with `upload: "none"` without a complete firmware upload. |
| `sysupgrade` | `wipe?: boolean` (default false: keep settings) | `SystemUpload` (`state: "flashing"`). Runs `sysupgrade [-n] <upload>` after 3 s. `conflict` with `check: "required"` before `firmwareCheck`, `"rejected"` when it failed. |
| `setSchedule` | `enabled`, `day` (`daily`, `sun`…`sat`), `time` (`HH:MM`) | `RebootSchedule`. Saves `orbo.reboot` and keeps one line in `/etc/crontabs/root`: `M H * * D sleep 70 && touch /etc/banner && reboot # orbo-reboot` (`sleep 70` so a clock jump at boot cannot reboot twice). |
| `setQuick` | `quick: string[]` (at most 8, no duplicates: `guest-wifi`, `adblock`, `vpn-server`, `pause:<parental group id>`, `pause:*` = the first group; since #307 also `main-wifi`, `tailscale`, `upnp`, `vpn-client:<VPN client id>`) | `{ quick }`. The dashboard's quick toggles (#204), in order: sets `list quick` in `orbo.main` and commits (`none` when the list is empty; no option = the defaults `guest-wifi`, `pause:*`, `adblock`, `vpn-server`). A UI preference, so written directly, not staged. `invalid` with `fields: { quick: "bad-value" \| "too-many" \| "required" }`. |
| `restartWifi` | | `{ restarting: true }`: `wifi down; wifi up` after 1 s. |
| `factoryReset` | `confirm: "factory-reset"` | `{ resetting: true }`: `firstboot -y; reboot` after 3 s. `invalid` with `confirm: "required"` otherwise. |

Restoring a backup is staged, not flashed: upload it with `uploadStart`/`uploadChunk` (`kind: "backup"`), then `orbo.wizard restore` with `upload: true` stages its writable configs as one change set (`Restore from backup`) that goes through safe apply like any other change. This also lifts the ~48 KiB limit of the inline `archive` argument.

Kept across sysupgrade (keep settings): `/etc/config/orbo`, `/etc/config/orbo_parental`, `/etc/orbo/` (package conffiles) and `/etc/crontabs/root` (`/lib/upgrade/keep.d/orbo-crontab`). The `orbo` package itself is only there after the upgrade if the new image includes it; otherwise `apk add orbo` brings it back with its settings. An image built by [`orbo.firmware`](#orbofirmware-online-firmware-upgrade-keeping-the-installed-packages-252) brings Orbo back by itself, and its `SystemUpload` has `source: "asu"`.

## `orbo.firmware` (online firmware upgrade keeping the installed packages, #252)

<!-- firmware (#252) -->

File `router/ucode/orbo-firmware.uc`, runner `router/libexec/orbo-asu` (installed as `/usr/libexec/orbo-asu`), pure logic in `router/lib/orbo/asu.uc`. Types `FirmwareStatus`, `FirmwarePlan`, `FirmwareImage`. Uses the OpenWrt [Attended Sysupgrade](https://openwrt.org/docs/guide-user/installation/attended.sysupgrade) server (ASU) the way `owut` does: the server builds an image of the new version that already holds the packages installed now, so they live in the read-only squashfs instead of `/overlay` and survive the upgrade. Needs `ucode-mod-uclient` and `ucode-mod-uloop` (package dependencies) and, for HTTPS, `libustream-mbedtls` and `ca-bundle` (in default images).

| Method | Arguments | Result |
| --- | --- | --- |
| `status` | | `FirmwareStatus`: `state` (`idle` \| `checking` \| `checked` \| `building` \| `downloading` \| `verifying` \| `ready` \| `failed` \| `cancelled`), `current` (`{ version, revision, target, board }` from `system board`), `ram_max` (MemAvailable minus 16 MiB, the largest image RAM can hold now), and when known `plan` (`FirmwarePlan`), `build` (`{ status: "requested" \| "queued" \| "building", hash, queue?, step? }`: the server's queue position and ImageBuilder step), `progress` (`{ received, total }` while downloading), `image` (`FirmwareImage`, from `downloading` on), `error` (`{ code, message, params? }`), `started`, `finished`. A `ready` state whose image left orbo.system's upload slot (another upload, `uploadCancel`, a reboot) reads `checked`. Poll every 2 s while it runs. |
| `check` | `version?: string` (default: the newest of the router's branch; a snapshot stays on its build line) | `FirmwareStatus` (`checking`), at once: the runner reads the server and writes the plan, nothing is built. `conflict` while a check or build runs (one at a time), `fields: { version: "bad-value" }`. |
| `build` | `version: string` (one of `plan.versions`) | `FirmwareStatus` (`checking`), at once. The runner makes the plan again, posts the build, follows it, downloads the image into orbo.system's upload slot, checks its sha256 and runs `sysupgrade -T`: then `ready`, and `orbo.system sysupgrade` (settings kept) flashes it. `fields: { version: "required" \| "bad-value" }`, `conflict` like `check`. |
| `cancel` | | `FirmwareStatus`. While running: asks the runner to stop (between status requests, or during the download); it ends `cancelled`. Otherwise forgets the result and deletes the built image (never an uploaded one). |

`FirmwarePlan`: `version` (target), `versions` (what `build` accepts), `revision` (the target's `version_code` from `profiles.json`), `current` (`{ version, revision }`), `up_to_date` (same revision: a build still moves the installed packages into squashfs), `target`, `profile` (ImageBuilder profile: `board_name` with `,` → `_`, else a `supported_devices` match, else `generic`), `image` (file name) and `estimate` (bytes, the stock sysupgrade image: the built one is a little larger), `ram_max`, `packages` (the request), `added` (those neither in the target's defaults nor in the running image's `/rom/etc/apk/world`: what was installed on top), `missing` (asked for but not in the target's package index: left out; a library another package depends on, such as an ABI-versioned `libubox20260213` in the image's world, is left out silently since the build pulls the new one), `renamed` (`[{ from, to }]`, the branch's `package_changes` up to the target revision), `reinstall` (Orbo feed packages, below), `reinstall_auto` (the server runs first-boot scripts), `server`.

`FirmwareImage`: `name`, `size`, `sha256` (the server's), `version`, `revision` (what was built), `hash` (the request hash), `check` (`{ ok, messages }` from `sysupgrade -T`), `absent?` (requested packages the build manifest lacks).

Error codes: `unreachable` (`params.url`), `no-tls`, `server`, `not-found`, `no-board`, `no-version`, `no-profile`, `no-image`, `no-ram` (`params.size`, `params.max`: checked against the stock image before building and against the built one before downloading), `too-many`, `no-defaults`, `no-feed`, `build-failed` (the server's `detail` and the last lines of its log, `params.status`), `timeout` (30 min), `sha256` (`params.expected`, `params.got`; the image is deleted), `interrupted` (the runner died), `internal`.

### What is asked for

- Server: `attendedsysupgrade.server.url` when set (LuCI's ASU app uses it too), else `https://sysupgrade.openwrt.org`. Requests: `GET /json/v1/overview.json` (branches, versions, `upstream_url`, `server.allow_defaults`), `GET <upstream_url>/<path>/targets/<target>/profiles.json` (profile, images, default packages, `version_code`), `GET /json/v1/<path>/packages/<arch>-index.json` and `/json/v1/<path>/targets/<target>/index.json` (available packages), `POST /api/v1/build`, `GET /api/v1/build/<hash>` every 5 s, `GET /store/<bin_dir>/<image>`. User agent `orbo-asu`; the request's `client` is `orbo/<version>`.
- The build request: `target`, `profile`, `version`, `filesystem` (the running `rootfs_type`), `diff_packages: true` (an absolute list, like owut) and `packages`: `/etc/apk/world` without Orbo's feed packages, plus the installed default packages of the target, plus the dependencies of Orbo's feed packages (so after the upgrade `apk add orbo` only adds Orbo itself), renames applied, packages the target lacks left out.
- **Orbo's own packages** (`orbo`, `orbo-tailscale`) come from Orbo's feed, which the public server cannot use (its repository allow list is empty). The request's `defaults` (a first-boot script, `/etc/uci-defaults/99-asu-defaults` in the image) restores the feed and key when the kept settings lack them (`/etc/apk/repositories.d/orbo.list`, `/etc/apk/keys/orbo.pem`, both read from the router) and installs `/etc/init.d/orbo-reinstall`: enabled and started at once, it retries `apk update && apk add orbo …` every 20 s for 30 min per boot, then disables and deletes itself. Orbo is back about a minute after the router is online; its settings were kept. After a factory reset the script runs again, so Orbo comes back then too. A server that does not run first-boot scripts (`allow_defaults: false`) is refused (`no-defaults`) when Orbo would not come back.
- The image goes to orbo.system's RAM upload slot (`/tmp/orbo/system/upload`, `upload.json` with `source: "asu"`), so the image check, the RAM limit and `sysupgrade` are the uploaded image's. The sha256 must equal the server's; the size may not exceed `ram_max`.

### How it runs (no daemon, never scheduled)

`check` and `build` take a lock (`/tmp/orbo/firmware/lock`), write the initial state and launch `/usr/libexec/orbo-asu check|build [<version>]` through `sh -c '… &'`, so the ubus call returns at once. The runner writes `/tmp/orbo/firmware/state.json` after each step and releases the lock when it ends; a lock whose runner died (checked through `/proc/<pid>/exe`) is taken over by the next call, and `status` reports the dead run as `failed` / `interrupted`. `cancel` drops a flag file the runner checks between requests. A build takes 1–5 minutes on the public server (longer when it is busy: `build.queue`).

### The build server: an exception to "no runtime external requests"

Like the [speed test](#the-speed-test-server-an-exception-to-no-runtime-external-requests), the build server (and `downloads.openwrt.org` for `profiles.json`) is contacted only by a check or build the user started, from the router, never from the browser. The request sends the router's target, board, version and package list (what owut and LuCI's Attended Sysupgrade send).

<!-- /firmware (#252) -->

## `orbo.backup` (automatic configuration backups, #255)

File `router/ucode/orbo-backup.uc`, pure logic in `router/lib/orbo/backup.uc`, the program that writes the history `router/libexec/orbo-backup` (installed as `/usr/libexec/orbo-backup`). Types: the "backups (#255)" block of `types.ts`. No daemon:

- **Scheduled**: busybox crond runs `orbo-backup take scheduled` from one line in `/etc/crontabs/root` ending in `# orbo-backup` (`M H * * D`, `D` = `*` for daily). It takes a full `sysupgrade -k -b` archive (like `orbo.system backup`), then sends the remote copy.
- **Before each safe apply**: `orbo.apply apply` runs `orbo-backup take apply '<labels>'` right before `uci apply` (bounded to 20 s; a failed copy never stops the apply). It is a `tar -czf` of `/etc/config` (the configuration the change set is about to replace), labelled with the change set's labels (`backup_label` in `router/lib/orbo/safeapply.uc`), and skipped when `/etc/config` has the same checksums (`md5sum`) as the newest copy. Never sent to the remote.
- **Where**: on a USB drive mounted read-write under `/mnt` (`/dev/sd*`, see `orbo.storage`) in `orbo-backups/` when `usb` is on and one is there, else on flash in `/etc/orbo-backups/` (not under `/etc/orbo/`, a conffile directory: `sysupgrade -b` would put every earlier copy into each new one; so the flash history does not survive a firmware upgrade). Each place has its own `index.json`. Caps, oldest copies dropped first, the newest always kept: flash `local_max` KiB (64–1024, default 256) and 40 copies, USB 32 MiB and 200 copies. A copy is not written to flash when less than 1 MiB would stay free (`take`: `unknown` with `fields: { space: "no-space" }`).
- **Remote copy** (only to the server set here; nothing else is contacted): `webdav` = HTTP(S) `PUT` with `uclient-fetch --method=PUT --body-file` (no extra package; Basic authentication sent with the request, since uclient-fetch would not resend the body after a 401, so no Digest; 201 Created counts as success; certificates are checked against `ca-bundle`), `smb` = `mount.cifs` (feature `backup-smb`, package `cifsmount`) with a credentials file in RAM, copy, unmount; `sftp` = OpenSSH `sftp -b` (feature `backup-sftp`) signing in with a key Orbo creates (`/etc/orbo/backup_ed25519`, public key in `status.sftp_key`, to add to the server's `authorized_keys`; the server's host key is accepted the first time and pinned in `/etc/orbo/backup_known_hosts`). Name `backup-<hostname>-<YYYY-MM-DD-HHMM>.tar.gz`; Orbo deletes its own older copies beyond `remote.keep` (default 10). `encrypt` (feature `backup-crypt`, package `ccrypt`, ~40 KB): the copy is encrypted with the passphrase (`ccrypt -e -k <key file in RAM>`, Rijndael-256) and named `….tar.gz.cpt`; decrypt with `ccdecrypt` (or `ccrypt -d`) on any computer, then restore the `.tar.gz` from Maintenance. Local copies are not encrypted (0600, root only).
- **Secrets**: the remote password and the passphrase are in `/etc/orbo/backup.json` (0600), never in UCI (`uci get orbo` is readable by the UI) and never returned (`password_set`, `passphrase_set`).

Settings (`config backup 'backup'` in `/etc/config/orbo`, created by `/etc/uci-defaults/90-orbo` with a weekly copy on Sunday at 03:30, `before_apply '1'`, `usb '1'`, `local_max '256'`, `remote 'none'`) are written directly, like the reboot schedule (not a network change).

| Method | Arguments | Result |
| --- | --- | --- |
| `status` | | `BackupStatus`: `settings` (`BackupSettings` with `remote.password_set`, `remote.passphrase_set`), `where` (`flash` or `usb`: where the next copy goes), `flash` `{ used, max, free }` and `usb` `{ mount, used, max, free }` or null (bytes; `free` from `df`, null when unknown), `tools` `{ ccrypt, cifs, sftp }` (installed), `sftp_key` (public key or null), `last` (the last scheduled or manual run: `{ time, reason, ok, error?, skipped? }` or null), `remote_last` (`{ time, ok, type, name, error?, running? }` or null), `next` (Unix time of the next scheduled copy, null when off), `backups` (`BackupEntry[]`, both places, newest first: `{ id, time, reason: "scheduled" \| "manual" \| "apply", label?, size, full, where, configs }`). |
| `configure` | `schedule` (`off`, `daily`, `weekly`), `day` (`sun`…`sat`, for weekly), `time` (`HH:MM`), `before_apply`, `usb` (booleans), `local_max` (KiB, 64–1024), `remote: { type: "none" \| "webdav" \| "smb" \| "sftp", url?, user?, password?, clear_password?, keep?, encrypt, passphrase? }` | `BackupStatus`. Saves `orbo.backup`, the secrets and the crontab line, creates the SFTP key when `sftp` is chosen and `ssh-keygen` is there, then applies the caps again. An empty or missing `password`/`passphrase` keeps the saved one; `clear_password: true` drops the password; `type: "none"` drops both. URLs: `http(s)://host[:port]/path` (WebDAV folder), `//host/share[/folder]` or `smb://…` (SMB, `user` required), `sftp://[user@]host[:port][/folder]` (a user is required). `invalid` with `fields` keyed by argument (`time`, `local_max: "out-of-range"`, `remote.url: "required" \| "bad-value"`, `remote.user`, `remote.passphrase: "required" \| "too-short"` (8–128 characters), `remote.keep`, …). |
| `take` | | `BackupTake` `{ entry?, skipped?: "unchanged", status }`: "Back up now", a full archive into the history (`skipped` with no new copy when nothing changed since the newest full copy). With a remote set, `orbo-backup push <id>` sends the copy (or the newest one when skipped) detached; `status.remote_last.running` until it ends. `unknown` with `fields.space: "no-space"` when flash is too full, `conflict` while another copy is being written. |
| `remove` | `id` | `BackupStatus` without that copy. `not-found` (`fields.id`). |
| `download` | `id` | `SystemBackup` `{ name: "backup-<hostname>-<id>.tar.gz", size, data }` (base64). `not-found`; `unknown` above 700 KiB. |
| `compare` | `id`, `against?` (another id; default the current configuration) | `BackupCompare` `{ id, against, configs: [{ config, change: "added" \| "removed" \| "changed", changes: [{ section, type, change, option?, before?, after? }] }], truncated }`: what changed from copy `id` to `against`, per config file and option. Only the files whose checksums differ are read (`tar -xzO`, parsed by uci in a RAM directory). Anonymous sections are named `@type[n]`. Values of options that hold secrets (`key`, `password`, `*_key`, `psk`, `hash`, …) are shown as `(hidden)`. At most 400 changes (`truncated: true`). |
| `restore` | `id` | `WizardRestore`: hands the archive to `orbo.wizard restore`, which stages its writable configs in the caller's session as one change set (`Restore from backup`) that goes through safe apply. Its errors are passed on (`conflict` while a change set is waiting, `fields.id` for `archive` problems). |

## `orbo.admin` (root password and SSH sign-in, #64)

File `router/ucode/orbo-admin.uc`. Written directly, like the setup wizard's `finish` (not network-affecting UCI, no safe apply).

| Method | Arguments | Result |
| --- | --- | --- |
| `status` | | `AdminStatus`: `password_set`, `password_changed` (Unix seconds, from the `/etc/shadow` last-change day), `ssh: { keys, key_only }` (`authorized_keys` lines, dropbear `PasswordAuth` off). |
| `setPassword` | `password` (10–256 characters, no line break) | `AdminStatus`. Runs `passwd root` like the wizard. `invalid` with `password`: `required`, `too-short`, `too-long`, `bad-value`. |
| `setSsh` | `key_only: boolean` | `AdminStatus`. Sets dropbear `PasswordAuth` and `RootPasswordAuth` (`off` for key-only) and restarts dropbear when they change. `invalid` with `key_only: "no-key"` without an authorized key. |

Force HTTPS (Settings) is `orbo.main.force_https`, staged through `orbo.apply` like any other change. The UI never writes `uhttpd`: `/etc/init.d/orbo-https` (procd, no instance, reload trigger on the `orbo` config) copies it to `uhttpd.orbo.redirect_https` and reloads uhttpd whenever it differs, after apply, keep and rollback alike (and `uci-defaults/90-orbo` on upgrade). LuCI's `uhttpd.main` is never touched. The UI only offers turning it on while the page itself is open over HTTPS (port 8889), so the redirect never cuts off the browser that has to press Keep.

<!-- mdns (#317) -->
The hostname (Settings › Router, `system.@system[0].hostname`) is also the router's mDNS name: umdns (a dependency of `orbo`) answers `<hostname>.local` and announces `_http._tcp` 8888 / `_https._tcp` 8889 from `/etc/umdns/orbo.json`. No RPC is involved: `/etc/init.d/orbo-mdns` (procd, no instance, reload trigger on `network` and `system`) keeps `umdns.@umdns[-1].network` at `lan`, plus `wwan` while bridge mode is on (`network.relay`, #232), and makes umdns read the new hostname, after apply, keep and rollback alike. The Settings hint shows `<hostname>.local` in lowercase (mDNS names are case-insensitive). See router/README.md › mDNS.
<!-- banip (#364) -->
## `orbo.banip` (known malicious addresses, #364)

File `router/ucode/orbo-banip.uc`, pure logic in `router/lib/orbo/banip.uc`, helper `router/libexec/orbo-banip` (installed as `/usr/libexec/orbo-banip`), `ifup` hotplug `95-orbo-banip`. Types `BanipStatus`, `BanipList`, `BanipAllow`. The package `banip` (optional, feature `banip`, 1.9.2 in the 25.12 feed; pulls gawk) does the work with its own nftables table `inet banIP`.

| Method | Arguments | Result |
| --- | --- | --- |
| `status` | | `BanipStatus`: `installed`, `enabled` (`ban_enabled`), `state` `off`, `loading`, `active` or `error` with `reason` (`no-wan`: no Internet interface; `no-list`: none of the chosen lists loaded; `stopped`: banIP is on but not running), `custom` (set up in LuCI), `lists` (Orbo's five plus those chosen in LuCI: `id` is banIP's feed name, `known`, `selected`, `recommended`, `loaded`, `memory` MB needed to load it, `inbound` / `outbound` packets dropped, `description` for unknown ones), `blocked` (their sum), `allow`, `automatic` (allowed by Orbo), `entries`, `loaded_at`, `memory` `{ total, available, base }` in MB. |
| `setEnabled` | `enabled: boolean`, `lists?: string[]` | `BanipStatus`, `loading` at once. `invalid` with `lists`: `required` (none chosen), `not-found` (not one of banIP's feeds), or `memory`: `too-low`, `unsupported`. |
| `setLists` | `lists: string[]` | `BanipStatus`. Saved while off; loaded at once when on. Same errors. |
| `addAllow` | `address`, `name?` | `BanipStatus`. An IPv4 or IPv6 address or network, in force at once. `invalid` with `address`: `required`, `bad-address`, `too-wide` (wider than /8, /16 for IPv6), `exists`, `too-many`. |
| `removeAllow` | `address` | `BanipStatus`. `not-found` when it is not there. |
| `update` | | `BanipStatus`: downloads the lists again. `conflict` when off. |

Without banIP every write is `not-found` with `fields: { package: "not-found" }`.

**Outbound requests.** Nothing is downloaded before the user turns it on. Then the router downloads the ticked lists, at once and again about once a day (around 04:00, or when they are more than 26 hours old), from their publishers: `spamhaus` `www.spamhaus.org`, `dshield` `feeds.dshield.org`, `debl` `lists.blocklist.de`, `cinsscore` `cinsscore.com`, `hagezi` `raw.githubusercontent.com`. Each publisher sees the router's public address. The URLs are banIP's own (`/etc/banip/banip.feeds`). banIP's log monitor, which looks attackers up on the Internet, is left off (`ban_loglimit 0`). Most of these lists are free for private use only.

**Off by default.** The package is installed with `apk add --no-scripts`: its post-install step would enable the service at boot. `ban_enabled` stays `0` until `setEnabled`.

**Never blocked.** Private, CGNAT and link-local ranges, the router's own addresses, its gateways and its DNS servers are kept in banIP's allow list (`/etc/banip/banip.allowlist`, lines tagged `# orbo-auto`), which comes before every list. They are refreshed before each start, when an uplink comes up and every 5 minutes. Traffic from the local network to the router is never filtered.

**Not staged.** Unlike other firewall changes this does not go through safe apply: banIP only filters what comes from or goes to the Internet, on any error it removes its table (nothing is blocked), and a download does not fit in the confirmation window.

**Memory.** nftables loads a list in one go, so turning on or adding a list needs 64 MB available plus 1 MB per 1000 entries, and a router with at least 180 MB in total (sold as 256 MB).

**Existing settings.** On an untouched configuration Orbo names every uplink itself (banIP's detection finds only one), and turns off banIP's flood limits, whose defaults are low for a home. The option `orbo_managed` marks that. A configuration made in LuCI is kept: Orbo then changes only `ban_enabled`, `ban_feed` and its own allow list lines, does not retry by itself, and leaves the daily refresh to a cron line for `banip` when there is one.

**Helper.** banIP's scripts call `ubus call rpc-sys packagelist`, which rpcd itself answers, so running them from the plugin would block rpcd. `/usr/libexec/orbo-banip` runs detached: `apply` and `refresh` (from the plugin), `event` (`ifup`) and `tick` (cron, every 5 minutes: allow list, daily refresh, retry after 10 minutes, 1 hour, then every 6 hours when no list could be loaded or 48 hours when only some could). Counters start again at 0 each time the lists are loaded.
<!-- /banip (#364) -->

<!-- /mdns (#317) -->

## `orbo.apps` (per-application traffic, netifyd, #78)

<!-- apps (#78) -->

File `router/ucode/orbo-apps.uc`, pure logic in `router/lib/orbo/apps.uc`, cron collector `router/libexec/orbo-apps`. Types `AppsStatus`, `AppUsage`, `AppDay`. netifyd (package `netifyd`, optional, feature `netifyd`, not a dependency of orbo) classifies flows by application; Orbo only reads what it exports and adds it up.

| Method | Arguments | Result |
| --- | --- | --- |
| `status` | | `AppsStatus`: `installed` (`/etc/init.d/netifyd` exists), `enabled` (`netifyd` UCI `enabled '1'` **and** a boot link `/etc/rc.d/S??netifyd`), `running` (its pid file, else `pidof netifyd`), `local_only` (`/etc/netifyd.conf` has no sink, signature updates off, no TCP `listen_address`, no plugins), `since` (Unix seconds: start of today's counting, local midnight or the first count / reset; absent before the collector ever ran), `updated` (last export counted), `apps` (today, at most 50, by total: `{ id, name, category?, rx, tx, devices: [{ mac, rx, tx }] }`, at most 20 devices each), `days` (the last 7 local days, oldest first, today last: `{ day: "YYYY-MM-DD", apps: [{ id, name, rx, tx }] }`, at most 50 apps each). `rx` = bytes the LAN device downloaded (netifyd `other_bytes`), `tx` = uploaded (`local_bytes`). `id` is netifyd's application name (`netify.youtube`), `unknown` for flows it could not classify, `other` once a day holds 100 apps; `name` comes from a small table (`YouTube`, `iCloud`…), else the title case of the part after `netify.`. |
| `setEnabled` | `enabled: boolean` | `AppsStatus`. On: writes Orbo's local-only `/etc/netifyd.conf` (tmp file + rename, 0644), sets `netifyd.<first netifyd section>.enabled '1'` (commit), `/etc/init.d/netifyd enable` and `restart`. Off: `enabled '0'`, `stop` and `disable`; the counters stay. `invalid` with `enabled: "required"`; `not-found` with `fields: { package: "not-found" }` without netifyd. |
| `reset` | | `AppsStatus` with empty counters (today and the history). `conflict` while the collector runs. |

**Decision: not through safe apply.** netifyd only watches a copy of the traffic (passive capture on the LAN and WAN devices); turning it on or off changes nothing on the network, so a mistake cannot lock anyone out. `/etc/config/netifyd` is written by the plugin (UCI commit), not staged, and is not in the ACL's `uci` scope.

### Local only (no telemetry, no external requests)

netifyd 4.4.7 (OpenWrt 25.12 packages feed) phones home by default: `[netify_api] enable_updates` defaults to **on** (application signatures from `https://api.netify.ai`), and with `[netifyd] enable_sink` it uploads flows to `sink.netify.ai`. Orbo's `/etc/netifyd.conf` (written by `setEnabled true`, with a comment header saying so):

```ini
[netifyd]
enable_sink = no
export_json = yes
update_interval = 60
ssl_verify = yes

[netify_api]
enable_updates = no
url_api =

[socket]
listen_path[0] = /var/run/netifyd/netifyd.sock

[protocols]
all=include
```

The control socket is the local unix socket only (no `listen_address`, so no TCP port), and no `plugin_*` section loads a plugin. The status card shows a warning with "Make it local-only" (`setEnabled true`) whenever `local_only` is false, e.g. after someone edited the file.

**Install without scripts.** The package's postinst (OpenWrt's default) enables and starts netifyd with the stock conf right after `apk add`, before Orbo could rewrite it. So `orbo.packages install { feature: "netifyd" }` runs `apk add --no-scripts netifyd` (`add` does the same when the list holds `netifyd`): nothing starts until `setEnabled true` has written the local-only conf. The package's UCI says `enabled '1'` out of the box, which is why `enabled` also needs the boot link. Removing netifyd (`apk del`) runs its prerm normally. Removing Orbo leaves netifyd as it is, with Orbo's conf.

### The collector (no daemon)

With `export_json` and no sink, netifyd writes `/var/run/netifyd/sink-request.json` (RAM, 0600) every `update_interval` seconds: `flows: { "<device>": [flow, …] }`, each flow with the bytes of that interval only (netifyd resets its counters after each export; NAT duplicates are left out). busybox crond runs `/usr/libexec/orbo-apps collect` once a minute (line `* * * * * /usr/libexec/orbo-apps collect`, added by `uci-defaults/90-orbo`, removed by postrm). A run exits at once unless netifyd is installed and on; otherwise it stats the export, skips it when its mtime is the one already counted, and adds every flow to the internet (`other_type` `remote`) with bytes to its app and its device (`local_mac`) in `/tmp/orbo/apps/usage.json` (RAM only, 0600, lock directory `lock` like `orbo-traffic`). At local midnight today's per-app totals move into the history (7 days kept); per-device detail is kept for today only. Caps: 100 apps a day (the rest under `other`), 32 devices per app (the app total still counts them all), exports above 8 MiB are skipped.

Known limit: netifyd's 60 s timer and cron's minute are not in step, so now and then an export is overwritten before the collector reads it and that interval is lost. The counts are approximate; the Traffic screen (#41) stays the reference for totals.

<!-- /apps (#78) -->

## `orbo.storage` (USB storage sharing, #77)

<!-- storage (#77) -->

File `router/ucode/orbo-storage.uc`, pure logic in `router/lib/orbo/storage.uc`. Types `StorageStatus`, `StorageDrive`. Screen `storage` ("USB & sharing", System group). Everything is optional and never a dependency of orbo: feature `storage` (block-mount + kmod-usb-storage + kmod-fs-vfat/exfat/ext4/ntfs3: USB drives and automount), `smb` (ksmbd-server, the kernel SMB server; not samba4) and `dlna` (minidlna). No daemon of Orbo's own: drives are read on each call.

| Method | Arguments | Result |
| --- | --- | --- |
| `status` | | `StorageStatus` `{ drives, automount, smb: { installed, running }, dlna: { installed, running } }`. Drives: block devices that are not the router's own: `sd*`, `vd*`, `nvme*` and `mmcblk*` partitions (a whole disk only when it has no partition table), never `mtdblock*`, `ubi*`, `loop*`, `zram*`, `ram*`, extended-partition stubs, swap, nor any partition of a disk that holds `/`, `/rom`, `/overlay`, `/boot` (`/proc/mounts`, `stat` device numbers of those mount points, `root=/dev/…` on the kernel command line). Sources: `/proc/partitions`, `/proc/mounts`, one `block info` (label, uuid, type; only with block-mount) and one `df -kP` (only when a drive is mounted). Each drive: `device` (`/dev/sda1`), `label?`, `fs?`, `uuid?`, `mount` (null when not mounted), `size?` (bytes: the file system when mounted, else the partition), `free?` (bytes, mounted only), `usb` (`/sys/block/<disk>` links through a USB bus). `automount`: `fstab.@global[0].anon_mount '1'`. `smb.running`: a process running `/usr/sbin/ksmbd.mountd` (its `/proc/<pid>/exe`, links resolved); `dlna.running`: one running `/usr/sbin/minidlnad`. At most 32 drives. |
| `mount` | | `StorageStatus`. Sets `fstab.@global[0].anon_mount '1'` and `auto_mount '1'` and commits directly (fstab is not network-affecting: no safe apply), then runs `block mount`. Drives mount at `/mnt/<device>` (`/mnt/sda1`). `not-found` with `fields: { package: "not-found" }` without block-mount. |
| `eject` | `device` (`/dev/…` as in `status`) | `StorageStatus`. Unmounts every mount point of that drive, deepest first. Only devices in the drive list (never a system device): `invalid` with `device: "required"` / `"bad-value"`, `not-found` with `device: "not-found"`; `conflict` with `device: "in-use"` when `umount` fails (files open). |
| `folders` | `path` (a drive's mount point or a ksmbd share `path`, or a folder below one) | `StorageFolders` `{ path, folders }` (#171): the names of the folders directly in `path` (trailing `/` removed), sorted, without dot folders, at most 200; files are left out. `invalid` with `path: "required"`, `"bad-value"` (relative, `.` or `..` segments, control characters, over 4096) or `"not-allowed"` (not under a drive or share); `not-found` with `path: "not-found"` when it is not a folder. Read-only (ACL `read`). |
| `space` | | `StorageSpace` `{ overlay, extroot, flash, job }` (install space, #251). Read-only; see [Install space](#install-space-251). ACL `read`. |
| `useDrive` | `device` (a drive from `status`), `confirm` (the same device again) | `StorageSpace`. Starts the extroot job on that drive (it is **erased**): `/usr/libexec/orbo-space drive <device>` detached; follow it with `space` (`job`). `invalid` with `confirm: "required"` (not repeated), `device: "required"` / `"bad-value"` / `"too-small"` (under 64 MiB or not bigger than the overlay) / `"is-overlay"`; `not-found` with `device: "not-found"` (not a drive), `package: "block-mount"` or `package: "e2fsprogs"` (feature `extroot`); `conflict` with `job: "running"` (a job is running) or `"apk"` (apk is running), `overlay: "not-supported"` (no `/overlay`: x86 ext4 images, the QEMU VM), `extroot: <state>` (already set up, or made by hand). |
| `useFlash` | `size` (bytes: `flash.offer.size` from `space`) | `StorageSpace`. Starts `/usr/libexec/orbo-space flash <ubi> <size> <reuse>` detached: a new UBI volume `orbo_extra` used as extroot. `conflict` with `flash: "none"` (no offer), `size: "changed"` (the offer changed: read `space` again), and the `job`, `extroot` and `overlay` conflicts of `useDrive`; `not-found` with `package: "block-mount"` or `"ubi-utils"` (feature `ubi`). |
| `stopExtra` | | `StorageSpace`. Turns Orbo's extroot off: `orbo_extroot` and `orbo_rwm` get `enabled '0'` in `/etc/config/fstab`, and, while it is in use, in the flash overlay's copy too (`uci -c /rwm/upper/etc/config`). State `pending`/`missing` → `off` at once; `active` → `stopping` (the flash overlay is used again from the next restart). `conflict` with `extroot: <state>` when there is nothing Orbo can turn off (`off`, `manual`, `stopping`, or `active` without `/rwm`), `job: "running"`. |
| `removeVolume` | | `StorageSpace`. Deletes Orbo's own `orbo_extra` UBI volume when it is not in use (`ubirmvol /dev/ubiN -N orbo_extra`), giving its LEBs back to the UBI device. `not-found` with `volume: "not-found"` (none, or in use), `package: "ubi-utils"`; `conflict` with `extroot: <state>` while Orbo's extroot is set up, `volume: "in-use"` when ubirmvol fails. |

Shares are UCI, staged through `orbo.apply` like any change (`ksmbd` and `minidlna` are in safe apply's configs and the ACL `uci` scope); the UI builds them (`ui/src/routes/storage/model.ts`):

- SMB share: ksmbd section type `share` named `orbo_<name>` (`[A-Za-z0-9_]`, unique) with `name` (share name from the drive label, `[A-Za-z0-9_-]`, other characters become `-`, at most 32, unique ignoring case with `-2`, `-3`…; the device name without a label), `path` (mount point), `read_only` `yes`/`no`, `guest_ok 'yes'`, `force_root '1'`, `create_mask '0666'`, `dir_mask '0777'`, `browseable 'yes'`. Label `File sharing: <name>`. A share that asks for a password (#170) has `guest_ok 'no'`: every SMB user below may open it with their own password. Opening it to the LAN again sets `guest_ok 'yes'`. **Decision: no per-share user list.** ksmbd's init script writes `valid users` only for shares without `force_root`, and Orbo's shares need `force_root '1'` so that users need no Unix account; a share is either open to the LAN or open to Orbo's SMB users. ksmbd's init script writes `/var/etc/ksmbd/ksmbd.conf` and reloads on `ksmbd` changes; it has no enabled option (the package enables the service). The `globals` section is left alone, so ksmbd listens on `lan` only. Addresses shown: `\\<hostname>\<share>` and `smb://<hostname>.<dhcp domain>/<share>`. Shares are LAN-only: the firewall is never changed.
- SMB users (#170): ksmbd sections of type `orbo_user` named `user_<name>` (`[A-Za-z0-9_]`, unique) with `name` (`[A-Za-z0-9_][A-Za-z0-9_.-]{0,31}`, unique ignoring case) and `password_hash`: the NT hash of the password (MD4 of its UTF-16LE bytes, 16 bytes, base64), computed in the browser (`ui/src/routes/storage/nthash.ts`) so the password itself is never sent or stored. Passwords have at least 8 characters. Saving a user whose name exists sets its new hash. Removing a user deletes its section. Label `File sharing user: <name>`. Safe apply's diff shows `password_hash` as `(hidden)`. ksmbd's init script ignores these sections; `/usr/libexec/orbo-smb-users sync` (ucode, run by procd: `/etc/init.d/orbo-smb-users` has a reload trigger on `ksmbd`, like the firewall's, and runs once at boot; no daemon) writes them to `/etc/ksmbd/ksmbdpwd.db` (`name:hash` lines, as `ksmbd.adduser` writes them; temp file + rename, mode 0600) and reloads ksmbd when the file changed. Lines of users Orbo did not write (made with `ksmbd.adduser` by hand) are kept; the names Orbo wrote are listed in `/etc/ksmbd/orbo-users`, so a user removed in UCI (or by a rollback) leaves the file too. Shares use `force_root '1'` (files are read and written as root, whoever signs in), so a user needs no Unix account.
- A share whose drive is unplugged or ejected stays in UCI; the screen shows it as "Drive not connected" with Remove (delete).
- DLNA: minidlna's `config` section (type `minidlna`): `enabled`, `media_dir` (list: the shared drives' mount points; entries may carry minidlna's `A,`/`V,`/`P,` prefix), `friendly_name` (the hostname, set when it is turned on). Turning it on replaces a `media_dir` that points at none of the shared drives (the package default `/mnt`) with all of them. Stopping a share removes its folder; the last folder removed turns DLNA off. `interface` stays as the package sets it (`br-lan`). Label `Media server`.
- DLNA folders (#171): a shared drive is indexed whole (its mount point in `media_dir`) or only chosen folders of it (one level, listed with `folders`): their paths replace the mount point in `media_dir` (minidlna scans each entry with its sub-folders). A drive counts as indexed when any `media_dir` entry is its mount point or below it; turning it off, or stopping its share, removes all of them. Saving with no folder chosen goes back to the whole drive.

### Install space (#251)

<!-- install space (#251) -->

More room for packages: the **overlay** (`/overlay`, where apk writes) moved to a bigger device with block-mount's **extroot**, either a drive or unused flash. Pure logic in `router/lib/orbo/space.uc`, the job in `router/libexec/orbo-space`, the card "Space for apps" on the USB & sharing screen (`ui/src/routes/storage/InstallSpace.svelte`). Nothing takes effect before a restart, and Orbo never touches the boot loader, calibration (ART), firmware, backup firmware or vendor partitions, nor UBI volumes it did not make.

`StorageSpace`:

- `overlay`: `{ device, fs, size, free, extroot }` (`/proc/mounts`, `df -kP /overlay`; `extroot`: the overlay is Orbo's extroot now), null without an overlay.
- `extroot`: `{ state, kind?, device?, uuid?, revertable, blocked? }`. `state`: `off`; `pending` (set up during this boot, `orbo_boot` is this boot's id: restart to use it); `active` (the overlay is on it: `orbo_extroot`'s `uuid` is the UUID of the device mounted at `/overlay`); `missing` (set up before this boot but the router started without it: drive not found, or block-mount could not use it; it then uses the flash overlay); `stopping` (turned off, still in use until the restart); `manual` (an enabled fstab `mount` with target `/overlay` that Orbo did not write: left alone, nothing offered). `kind` `drive` or `flash`, `device` (`/dev/sda1`, `ubi0:orbo_extra`). `revertable`: `stopExtra` can turn it off (`pending`, `missing`, or `active` with `/rwm` mounted and `/rwm/upper/etc/config/fstab` present). `blocked`: why a drive cannot be used now: `no-overlay`, `no-block` (block-mount missing), `no-mkfs` (`/usr/sbin/mkfs.ext4` missing: feature `extroot`).
- `flash`: the read-only report `{ parts, ubi, verdict, notes, offer, needs? }`.
  - `parts`: `/proc/mtd` partitions `{ index, name, size, role, ubi?, ubi_image?, in_use }`. `role` from the name (`0:` prefix and case ignored): `boot` (SBL, MIBIB, QSEE, APPSBL, u-boot, its environment, partition tables…), `calibration` (ART, caldata, factory, EEPROM, ETHPHYFW…), `firmware` (firmware, kernel, rootfs, ubi…), `backup` (a second firmware slot: rootfs_1, kernel_1, firmware2, ubi_1…), `vendor` (config, reserved, ntgrdata…), `unknown`. `ubi`: the UBI device attached to it. `ubi_image`: not attached, but its first 4 bytes are `UBI#` (read from `/dev/mtdN`, never for `boot`/`calibration` partitions or ones under 1 MiB). `in_use`: attached, mounted (`/dev/mtdblockN`), `boot` or `calibration`.
  - `ubi`: `/sys/class/ubi` devices `{ device, mtd, size, free, leb_size, overlay, volumes: [{ id, name, size, role, in_use }] }` (`eraseblock_size` is the LEB size, `free` = `avail_eraseblocks` × LEB, a volume's size `reserved_ebs` × `usable_eb_size`). Volume `role`: `system` (kernel, rootfs, rootfs_data, ubootenv, wifi_fw…), `orbo` (`orbo_extra`), `unknown`; `in_use`: mounted (`/dev/ubiX_Y` or `ubiX:name`), an `ubiblock` exists, or `system`. `overlay`: it holds the overlay.
  - `offer`: `{ ubi, size, reuse }` or null. Only when the overlay is a UBI volume, Orbo's extroot is `off`, and the free LEBs of that UBI device (plus Orbo's own unused `orbo_extra`, then `reuse: true`), minus a reserve for firmware upgrades (sysupgrade deletes and recreates the kernel and rootfs volumes: at least 32 MiB, or the size of the current kernel and rootfs volumes when bigger), make a volume of at least 32 MiB **and** at least 16 MiB bigger than the overlay. Not offered when `block info` lists no UBI volume (fstools without UBIFS extroot). rootfs_data itself cannot grow while it is mounted (UBI refuses to resize an open volume), so the offer is a new volume, not a resize.
  - `verdict`: `action` (an offer), `info` (nothing to do, but something worth showing: `notes` `unknown-volume` (a UBI volume Orbo does not know, not mounted: it may belong to the vendor firmware), `backup-firmware` (an unused backup firmware slot: the boot loader may fall back to it), `other-ubi` (another UBI device with free space)), `none`. Other `notes`: `no-overlay`, `extroot` (already moved), `no-mtd` (no raw flash: eMMC, x86, VM), `nor` (JFFS2 on NOR: the layout is fixed by the firmware), `not-ubi`, `ubi-full` (rootfs_data already took every LEB), `ubi-small` (free LEBs, but not enough to be worth it), `no-ubifs-extroot`.
  - `needs: "ubi"`: the offer needs feature `ubi` installed (block-mount, ubi-utils).
- `job`: `/tmp/orbo/space/job.json` `{ kind, device, size?, state, step, error?, at }` or null. `state` `running`/`done`/`failed`; `step` `prepare`, `format`, `volume`, `config`, `copy`, `done`; `error` `bad-device`, `no-overlay`, `is-overlay`, `no-mkfs`, `no-ubi-utils`, `in-use` (the drive could not be unmounted), `format`, `no-uuid`, `mount`, `volume`, `no-ubifs-extroot`, `copy`, `stale` (no update for 15 minutes).

The job (`/usr/libexec/orbo-space`, ucode, runs once and exits):

- drive: unmount the drive, `mkfs.ext4 -F -q -E nodiscard -L orbo-extroot`, read its UUID (`block info`), mount it at `/tmp/orbo/space/mnt`;
- flash: (`reuse`: `ubirmvol` Orbo's old `orbo_extra`), `ubimkvol /dev/ubiN -N orbo_extra -s <size>`, mount it as UBIFS (the first mount formats an empty volume), read its UUID; when `block info` has none, unmount and delete the volume again (`no-ubifs-extroot`);
- then fstab, committed **before** the copy so the copy carries it: `orbo_extroot` (type `mount`: `uuid`, `target '/overlay'`, `enabled '1'`, `orbo_kind`, `orbo_device`, `orbo_boot` = `/proc/sys/kernel/random/boot_id`) and `orbo_rwm` (`device` = the current overlay device, `target '/rwm'`: the flash overlay stays reachable, to turn the extroot off), as in the OpenWrt extroot guide; `tar -C /overlay -cf - . | tar -C <mnt> -xf -`, `sync`, unmount. A failed copy disables both sections again (and deletes a new volume).
- The UI then offers to restart (`system reboot`). At boot block-mount mounts the device as the overlay (and records the flash overlay's UUID in `etc/.extroot-uuid` on it, so a drive from another router is ignored). Without the drive the router starts from the flash overlay as before.
- Turning it off (`stopExtra`) goes back to the flash overlay **as it was when the extroot was set up**: packages and settings changed since then stay on the drive. The UI says so.
- QEMU (armsr, ext4 root without overlay) covers `space` and the refusals; the job and the reboot need a real router.

<!-- /install space (#251) -->

<!-- /storage (#77) -->

## `orbo.terminal` (root shell in the browser, #202)

<!-- terminal (#202) -->

File `router/ucode/orbo-terminal.uc`, watchdog `router/libexec/orbo-terminal` (installed as `/usr/libexec/orbo-terminal`), pure logic in `router/lib/orbo/terminal.uc`. Type `TerminalSession`. Screen `terminal` ("Terminal", System group). Optional feature `terminal` (package `orbo-ttyd`, #284, or OpenWrt's `ttyd`; never a dependency of orbo). Both methods are in the ACL **write** scope: only a signed-in Orbo session (root) can open a shell.

| Method | Arguments | Result |
| --- | --- | --- |
| `open` | `tls?: boolean` (the page is on HTTPS; default false), `host?: string` (the page's hostname, #284) | `TerminalSession` `{ port, path, tls, address, expires, idle_timeout }`: the browser loads `http(s)://<host>:<port><path>` (in an iframe), `<host>` being the host the page was opened with (`address`, the IPv4 address ttyd listens on, when that is an IPv6 literal). Where ttyd listens: the LAN; in bridge mode (#232, `network.relay`) the `wwan` address, or the LAN's when `host` is that address or `wwan` has no lease (see below). `path` is `/<32 hex>/`, a fresh 128-bit secret. `expires`: the time (s) by which the browser must connect; `idle_timeout` (s). Stops the session before, if any (one terminal at a time: a second tab takes it over). Starts the watchdog detached and waits up to 3 s for ttyd to listen. `not-found` with `fields: { package: "not-found" }` without ttyd (neither `/usr/bin/orbo-ttyd` nor `/usr/bin/ttyd`), `{ interface: "not-found" }` when the LAN (`network.interface.lan`; in bridge mode also `wwan`) is down or has no IPv4 address, `{ tls: "not-found" }` when `uhttpd.orbo.cert` / `key` cannot be read; `invalid` with `{ tls: "bad-value" }` or `{ host: "bad-value" }` (not a string); `conflict` with `{ port: "exists" }` when something else listens on 8890; `unknown` with `ttyd did not start: <why>` when ttyd did not listen within 3 s or ended before (then at once): its last stderr lines and its lines in the system log since `open` (`logread -t -e ttyd`, #271: OpenWrt's ttyd logs there), plus a hint to `apk add orbo-ttyd` and `fields: { ttyd: "stock" }` (#310) when OpenWrt's ttyd was used. Both arguments are declared in the method's signature (`{ tls: false, host: "" }`): rpcd refuses any undeclared argument with ubus status 2 and no body before the plugin runs (#310: 1.2.2 sent `host` without declaring it; `ui/src/api/signatures.test.ts` now checks every backend call). |
| `close` | | `{ closed }`: stops ttyd (TERM, KILL after 2 s) and removes the session; `closed: false` when none was open. The UI calls it when the page is left or Close is pressed. |

### How a session runs (no daemon)

- **Which ttyd** (#284): `/usr/bin/orbo-ttyd` (Orbo's build, its own libwebsockets linked in) when installed, else `/usr/bin/ttyd` (OpenWrt's; on snapshot its libwebsockets 5.1 makes it exit right after listening, #271). The path is in the session; the watchdog and `close` recognise the process by that executable.
- `open` writes `/tmp/orbo/terminal/session.json` (mode 0600, directory 0700: id, ttyd, secret, device, TLS files, shell, start time) and launches `/usr/libexec/orbo-terminal run <id>` through `sh -c '… &'`. The watchdog starts ttyd and checks every 2 s; it exits with the session and removes its files (`/tmp/orbo/terminal/<id>/`: `pid`, `ttyd.log`). When ttyd ended by itself before anyone connected, its `ttyd.log` is kept as `/tmp/orbo/terminal/<id>.log`; `open` stops waiting when it sees it (or the directory gone), reads it into the error and removes it.
- ttyd's command line (`router/lib/orbo/terminal.uc` `argv`, every word shell-quoted): `ttyd --port 8890 --interface <LAN device, or wwan's in bridge mode> --base-path /<secret> --once --max-clients 1 --check-origin --writable --debug 3 --client-option disableLeaveAlert=true --client-option 'titleFixed=Orbo terminal' [--ssl --ssl-cert <uhttpd.orbo.cert> --ssl-key <uhttpd.orbo.key>] /bin/login -f root` (`/bin/ash -l` without `/bin/login`).
- The session ends when: the client disconnects or the shell exits (`--once`: ttyd exits); nobody connected within 60 s; the shell's terminal (`/dev/pts/N` of ttyd's child, its atime and mtime) had no input or output for 30 minutes; `close`; another `open`. Opening and closing are logged to the system log (`logger -t orbo-terminal`), never the secret.
- Installing: feature `terminal` runs `apk add --no-scripts orbo-ttyd` (one static binary, no service, no configuration). On other architectures than aarch64 it adds OpenWrt's `ttyd`, the same way (#403). OpenWrt's `ttyd` counts when it is the one installed (variant `stock`); #310: `install` then still adds `orbo-ttyd` next to it (`open` prefers it), the feature list carries `own: { packages: ["orbo-ttyd"], installed_size?, available? }` (what install adds) and `stock_broken: true` when a `libwebsockets*` package of major version 5 or later is installed (OpenWrt's ttyd 1.7.7 stops right after listening against it, #271). The Terminal page then offers Install orbo-ttyd instead of the terminal when `stock_broken`, above it otherwise. Orbo no longer installs it; versions before #284 did, with `--no-scripts`, so its stock service (`/etc/config/ttyd`: a login prompt on the LAN, port 7681) stayed off. Orbo leaves that service alone.

### Security

- **Never on WAN.** ttyd binds to the LAN device's address only (`--interface br-lan`), on port 8890; nothing opens a port in the firewall (the LAN zone's input policy accepts it, WAN input rejects). From WAN, a VPN or a guest network the page cannot connect and says it works from the home network only.
- **Bridge mode** (#232, #284): the router relays the box's Wi-Fi to its LAN ports, so the home network is the box's and the router's address there is its `wwan` DHCP lease; `br-lan` keeps only the fallback subnet (192.168.254.1/24), down while no cable is in a LAN port. ttyd then binds the `wwan` device (`network.interface.wwan` status: `l3_device` and its first IPv4 address), whose zone accepts input in bridge mode, unless the browser reached Orbo at the LAN's fallback address (`host`), or `wwan` has no lease yet. The UI sends its `location.hostname` as `host`. In router mode `wwan` (a Wi-Fi uplink) is WAN and never used.
- **Never without auth.** Orbo's session (ACL write scope) is needed to start ttyd. ttyd then answers only under the secret base path (404 elsewhere, WebSocket upgrades on other paths refused) and accepts WebSockets only from its own origin (`--check-origin`), one client, once: after the browser connected, nobody else can, and when it leaves ttyd exits. HTTP basic auth (`--credential`) is not used: browsers do not send credentials from an iframe URL. ttyd reads PEM: Orbo's DER certificate and key (px5g `-der`) are copied as PEM into the session directory (0600) and removed with it. Residual risk: the secret is on ttyd's command line, readable in `/proc` by local processes, until the browser connects (about a second) or 60 s pass.
- **TLS** with Orbo's own certificate when the page is on HTTPS (8889), so the iframe is not mixed content. Firefox keeps a certificate exception per host and port: the page offers "Open in a new tab" to accept it once for 8890, which is why the port is fixed.
- The UI's Content-Security-Policy allows frames only from port 8890 of any host (`frame-src http://*:8890 https://*:8890`), the terminal's fixed port (another origin than the UI). Keep it in step with `PORT` in `router/lib/orbo/terminal.uc`.
<!-- /terminal (#202) -->

## `orbo.tailscale` (Tailscale, #209)

<!-- tailscale (#209) -->

File `router/ucode/orbo-tailscale.uc`, pure logic in `router/lib/orbo/tailscale.uc`. Types `TailscaleStatus`, `TailscalePeer`, `TailscaleOptions`. Tailscale (package `tailscale`, optional feature `tailscale`, **not** a dependency of orbo: tens of MB installed, 30–50 MB of RAM) is installed with `orbo.packages install` like any feature; the router refuses it when the flash cannot take it (`no-space`). The plugin reads tailscaled's LocalAPI over its Unix socket `/var/run/tailscale/tailscaled.sock` (`GET /localapi/v0/status` and `/localapi/v0/prefs`, HTTP/1.1 with `Connection: close`, with `ucode-mod-socket`; rpcd runs as root, which the LocalAPI trusts by peer credentials), and falls back to the CLI (`tailscale status --json`, `tailscale debug prefs`) when the socket does not answer; it drives the CLI (`/usr/sbin/tailscale`, a file, or a link into /tmp with `orbo-tailscale`) and the init script `/etc/init.d/tailscale` for the rest; no daemon of Orbo's own. Both packages (`tailscale`, `orbo-tailscale`) share the CLI, `/etc/config/tailscale` and the state file, so nothing below depends on which one is installed. Every argument is shell-quoted; the CLI calls in `status` and `setOptions` are short local calls to tailscaled; `login` and `logout`, which wait on Tailscale's servers, run detached (`sh -c '… & wait'`), their pid, log and exit code in `/var/run/orbo/tailscale/job.*`.

| Method | Arguments | Result |
| --- | --- | --- |
| `status` | | `TailscaleStatus`: `installed` (`/usr/sbin/tailscale` exists, or is a link), `source` (`localapi` or `cli`), `enabled` (boot link `/etc/rc.d/S??tailscale`), `running` (`tailscale status --json` answered), `state` from its `BackendState` (`Running` → `running`, `NeedsLogin` → `needs-login`, `NeedsMachineAuth` → `needs-approval`, `Stopped` → `stopped`, `Starting`/`NoState` → `starting`, else `unknown`; `stopped` too while tailscaled is not running), `backend_state`, `auth_url` (`AuthURL`, else the `https://` line `tailscale login` printed; only `https://` URLs), `pending` (`login`/`logout` while Orbo's detached job runs), `error` (the last line of a failed login, while still signed out), `version`, `tailnet` (`CurrentTailnet.Name`), `hostname`, `dns_name`, `ips` (`TailscaleIPs`), `online`, `key_expiry` (Unix s), `peers` (online first then by name, at most 100: `{ id, name, dns_name?, os?, ips, online, last_seen?, exit_node, exit_node_option, rx, tx, routes }`), `health` (at most 10), `options` (from `tailscale debug prefs`: `exit_node` = `AdvertiseRoutes` holds `0.0.0.0/0` or `::/0`, `lan_routes` = other advertised routes, `accept_routes` = `RouteAll`; null while tailscaled does not answer), `approved` (`exit_node`: `0.0.0.0/0` in `Self.AllowedIPs`; `lan_routes`: every advertised route in `Self.PrimaryRoutes`/`AllowedIPs`), `lan_subnets` (IPv4 networks of the `lan` firewall zone's interfaces, from the caller's committed + staged `network`), `firewall` (`orbo`: `firewall.orbo_ts` exists; `custom`: another zone named `tailscale` or holding `tailscale0` or an interface on it other than `orbo_ts`; `none`). |
| `setEnabled` | `enabled: boolean` | `TailscaleStatus`. On: `/etc/init.d/tailscale enable` + `start`; off: stops a pending login, `stop` + `disable`. `invalid` with `enabled: "required"`; `not-found` with `fields: { package: "not-found" }` without the package. |
| `login` | `auth_key?: string` | `TailscaleStatus` with `pending: "login"`. First `tailscale set --accept-dns=false` (the router keeps dnsmasq and its own `/etc/resolv.conf`), then `tailscale login --timeout=600s` detached; the login URL then comes back in `status`. With `auth_key` (`^tskey-[A-Za-z0-9_-]{8,200}$`, else `invalid` `auth_key: "bad-value"`) the key is written to `/var/run/orbo/tailscale/authkey` (0600) and passed as `--auth-key=file:…`, never on a command line; the file is removed when the login ends. A login already waiting for the browser is kept (no second job). `state: "stopped"` (signed in, `tailscale down`): `tailscale up --timeout=600s` without flags. `conflict` when already signed in, or when tailscaled is not running (`fields: { enabled: "required" }`). |
| `logout` | | `TailscaleStatus` with `pending: "logout"` (`tailscale logout` detached; a pending login is stopped). `conflict` (`enabled: "required"`) when tailscaled is not running. |
| `setOptions` | `exit_node?: boolean`, `lan_routes?: boolean`, `accept_routes?: boolean` (at least one) | `TailscaleStatus`. Reads the current options (`tailscale debug prefs`), merges, and runs `tailscale set --advertise-exit-node=<b> --advertise-routes=<lan_subnets or ""> --accept-routes=<b>` (every flag, so none is reset by accident). `invalid`: `options: "required"`, `<key>: "bad-value"`, `lan_routes: "not-found"` without a LAN subnet, `accept_routes: "overlaps-lan"` when a peer shares a route over a LAN subnet (see below); `conflict` when tailscaled is not running; `unknown` with tailscale's last output line when `set` fails. |
| `setFirewall` | `enabled: boolean` | `ApplyStatus`: stages through `orbo.apply stage` (label `Tailscale`) the interface `network.orbo_ts` (`proto none`, `device tailscale0`) and the zone `firewall.orbo_ts` (`name tailscale`, `list network orbo_ts`, `input`/`output`/`forward ACCEPT`, `masq 1`, `mtu_fix 1`) and the forwardings `orbo_ts_lan` (tailscale → lan), `orbo_lan_ts` (lan → tailscale), `orbo_ts_wan` (tailscale → wan, for the exit node); `enabled: false` stages their removal (interface included). Nothing to change: `orbo.apply status`. `invalid` with `firewall: "custom"` beside a zone set up by hand (left alone). Needs `ubus_rpc_session`. |

**Decisions.**

- **Own screen** (`#/tailscale`, Security group after VPN), not a section of the VPN screen: it has its own install gate, sign-in flow, peer list and polling, and the VPN screen is WireGuard/OpenVPN's.
- **Sign-in and options are not staged.** They are Tailscale's own state (`/etc/tailscale/tailscaled.state`), not UCI, and they cannot cut the LAN off: the router's own address, the LAN and the UI do not depend on them. The one lock-out risk is `accept_routes`: Tailscale's routing table (52, rule 5270) comes before `main`, so a route another device shares over the LAN would take the router's own LAN traffic into the tunnel. `setOptions` refuses `accept_routes: true` while a peer shares such a route (`invalid`, `accept_routes: "overlaps-lan"`); a device that starts sharing one later is not caught (documented on the screen's option text).
- **The firewall zone is UCI and goes through safe apply** (stage → apply with rollback → Keep). The UI stages it by itself when "Share your home network" or the exit node is turned on without it. `tailscale0` gets an interface of its own (`network.orbo_ts`, proto none), as in the OpenWrt wiki: fw4 renders forwardings into the zone only while tailscale0 exists (seen in the QEMU test), and with an interface netifd's hotplug reloads fw4 when tailscaled creates the device, whichever comes first (zone or install). The interface is staged with the zone. The zone accepts input like `lan` so tailnet devices reach the router and Orbo at its Tailscale address.
- **MagicDNS off on the router** (`--accept-dns=false`): dnsmasq stays the resolver for the LAN.
- **Orbo's slim build by default** (research #220, docs/research/tailscale-small.md; the user's choice): `install` adds `orbo-tailscale` (#230, about 6 MB on the flash, unpacked to /tmp at boot) whatever the free space. On other architectures than aarch64, which have no `orbo-tailscale`, `install` adds OpenWrt's `tailscale` (about 33 MB; `variant: "stock"` before the install too, #403). No "stock package" option on the screen: it would be a second install path for the few routers with 30 MB free, and the OpenWrt `tailscale` added by hand (Packages) is managed the same way (`variant: "stock"`). While `orbo-tailscale` is not in the router's feeds (`available: false`), the screen says so and points to Packages › Check for updates instead of an install that fails; `update` drops the cached sizes so the feature shows up right after.
- **Status from the LocalAPI socket**, not a CLI process per poll (the screen polls every 15 s, faster only while signing in); the CLI stays as the fallback.
- Small flash: when the slim build does not fit, the screen says so before the install and points at a USB drive for packages (extroot) or the WireGuard VPN screen. Orbo does not set up extroot.

<!-- /tailscale (#209) -->

## `orbo.notify` (notifications: ntfy, Telegram, e-mail, #253)

<!-- notifications (#253) -->

File `router/ucode/orbo-notify.uc`, pure logic in `router/lib/orbo/notify.uc`, queue and sending in `router/lib/orbo/notifyq.uc`, sender `router/libexec/orbo-notify` (installed as `/usr/libexec/orbo-notify`). Types `NotifySettings`, `NotifyChanges`, `NotifyOutcome`. Screen `notifications` ("Notifications", System group). E-mail needs the optional feature `email` (package `msmtp`, with GnuTLS: about 1.5 MB to download, never a dependency of orbo), installed with `orbo.packages install` like any feature, so the flash check of #210 applies. ntfy and Telegram use `uclient-fetch`, already a dependency. `get` is in the ACL **read** scope, `set` and `test` in **write**.

| Method | Arguments | Result |
| --- | --- | --- |
| `get` | | `NotifySettings` `{ enabled, lang, events, quiet: { enabled, start, end }, rate_limit, storage_pct, channels: { ntfy: { enabled, server, topic_set, token_set, ready }, telegram: { enabled, chat_id, token_set, ready }, email: { enabled, host, port, security, user, from, to, password_set, ready, installed } }, queued, last? }`. `events` has every id of `device-new`, `internet`, `failover`, `storage`, `temperature` (#365: a sensor reaches its own critical threshold; again only once 5 °C under it), `update`, `rollback`, `allowance` (#363), `speed` (#397) (true/false); an event Orbo added after the list was saved (`events_known`) is on until it is turned off. Secrets are never answered: `topic_set`, `token_set`, `password_set` say whether one is saved. `ready`: everything needed to send is saved; `installed`: `/usr/bin/msmtp` exists. `queued`: notifications waiting; `last`: `{ at, ok?, test?, channels: { <id>: "ok" \| reason } }` of the last send or test. |
| `set` | `NotifyChanges`: any of `enabled`, `lang` (`en`, `fr`: the language of the messages; the UI sends its own), `events: { <id>: boolean }`, `quiet: { enabled?, start?, end? }` (`HH:MM` local time), `rate_limit` (1–60 messages per hour), `storage_pct` (50–99), `channels: { ntfy?: { enabled?, server?, topic?, token? }, telegram?: { enabled?, token?, chat_id? }, email?: { enabled?, host?, port?, security? (starttls, tls, none), user?, password?, from?, to? } }` | `NotifySettings`. Saved at once (`uci commit orbo_notify`, then `chmod 0600`): not network-affecting, so no safe apply. A secret left out keeps its value, `""` removes it. `invalid` with `fields` keyed by path (`channels.ntfy.topic`, `quiet.end`…): `required` (a channel turned on without its values: ntfy `topic`; Telegram `token`, `chat_id`; e-mail `host`, `from`, `to`), `bad-value` (ntfy topic `[A-Za-z0-9_-]{1,64}`; server `http(s)://host[:port][/path]`; ntfy token `[A-Za-z0-9_.-]{1,128}`; Telegram token `<digits>:<20–64 of [A-Za-z0-9_-]>`; chat id a number or `@channel`; any control character; quiet hours that start and end at the same time), `out-of-range`, `too-many` (more than 5 recipients), `too-long`, `not-allowed` (unknown key), `not-found` on `channels.email.enabled` without msmtp. The first time `device-new` can fire, the devices already there are remembered (dnsmasq's leases, ARP, static leases, Orbo's client names) so only later ones count. Turning notifications off empties the queue. |
| `test` | `channel` (`ntfy`, `telegram`, `email`) | `{ sent: true, channel }`: a test message sent now through that saved channel, on or off, whatever the quiet hours and the rate limit (the UI saves first). `invalid` with `channel: "bad-value"` or `"required"` (not set up), `not-found` with `package: "not-found"` (e-mail without msmtp), `unknown` with `fields: { channel: <reason> }`: `auth` (HTTP 401/403, msmtp 77 or an authentication error), `not-found` (404), `rate-limited` (429), `network` (no connection, DNS), `tls` (certificate, TLS), `rejected` (any other refusal, e.g. Telegram's 400 for a wrong chat id), `missing` (no such program). Only the code comes back, never the command's output (Telegram's token is in its URL). Blocks the call for up to 15 s (the send timeout). |

| `weeklyPreview` | | `{ title, body }`: the weekly summary (#398) exactly as it would be sent now, in the saved language, on or off. Read scope. `unknown` when it could not be made. |
| `weeklySend` | `channel` | `{ sent: true, channel, title, body }`: the summary written and sent now through that saved channel; errors and waiting like `test`. It does not replace the next scheduled one. |

### UCI (`/etc/config/orbo_notify`, mode 0600)

```
config notify 'main'
	option enabled '0'
	list events 'device-new'            # … no list = every event; 'none' = none
	list events_known 'device-new'      # … every event Orbo had when `events` was saved
	option lang 'en'
	option quiet '0'
	option quiet_start '22:00'
	option quiet_end '07:00'
	option rate_limit '10'
	option storage_pct '90'
	option weekly '0'                   # weekly summary (#398)
	option weekly_day 'mon'             # sun mon tue wed thu fri sat
	option weekly_time '09:00'          # local time
config channel 'ntfy'                   # enabled, server (https://ntfy.sh), topic*, token*
config channel 'telegram'               # enabled, token*, chat_id
config channel 'email'                  # enabled, host, port (587), security (starttls), user, password*, from, to
```

`*` = secret. The package installs the file 0600 (`INSTALL_CONF`), `90-orbo` sets 0600 again on every upgrade, and the plugin after every save. It is **not** in the ACL's `uci` scope: the UI cannot `uci get` it, only `orbo.notify get` (without secrets). It is a conffile (kept on upgrade and by sysupgrade; a backup made with Orbo contains it, secrets included).

### Events and how they are found (no daemon)

| Event | Source |
| --- | --- |
| New device (`device-new`) | dnsmasq's dhcp hotplug (`add`) through `/usr/libexec/orbo-event`, for a MAC not in `/etc/orbo/notify-known` (flash, one line per MAC, at most 2000; written only when a new device appears). Phones with a private (random) address count as new when they change it. |
| Internet down and back (`internet`) | iface hotplug of an uplink (`wan`, `wan2`, `wwan`; `ifup`, `ifdown`, `ifup-failed`, and mwan3's `connected`/`disconnected`): "Internet is down" when no uplink is up any more, "Internet is back" with the outage's length. While the line is down nothing can be sent: the "down" message waits and is replaced by "back, down for N min" when it returns. |
| WAN failover (`failover`) | the same hotplug calls with dual WAN (an mwan3 policy over two uplinks, `orbo.events` `is_dual`): one uplink down while the other carries the traffic, and its return. |
| Storage almost full (`storage`) | `orbo-notify tick` (busybox cron, every minute): `df /overlay` at or over `storage_pct`; once, again only after it dropped 5 points under. |
| Update available (`update`) | `orbo-notify tick`, once a day (the first an hour after boot): `apk update` then `apk list --upgradable`: Orbo's new version and how many other packages can be upgraded; again only when that changes (or after a reboot). This is the only request besides the messages, made only while `update` is chosen and a channel is set up. |
| Data allowance (`allowance`, #363) | `/usr/libexec/orbo-allowance` (busybox cron, every minute): an uplink reaches 80 %, then 100 % of its monthly allowance; each once per period. See `orbo.allowance`. |
| Cable problem (`cable`, #393) | `/usr/libexec/orbo-cables` (busybox cron, every minute): a port slower than usual, receive errors that keep growing, a loop; once a day at most per port and problem. See `orbo.ports`, Cable health. |
| Internet slower than promised (`speed`, #397) | `/usr/libexec/orbo-speedsched` (busybox cron, at the chosen time, only while the scheduled speed test is on): three low tests in a row on a line, once per episode. See [Scheduled speed tests](#scheduled-speed-tests-397). |
| Change rolled back (`rollback`) | `orbo.apply`, when it records a rolled-back change set (`events.apply.rolled-back*`, #63), i.e. at the next status read after rpcd's rollback. |

- Hotplug and `orbo.apply` only queue (`/tmp/orbo/notify/queue.json`, RAM, under a lock) and start `orbo-notify flush` detached; the sending never holds up hotplug or rpcd. `orbo-notify tick` runs every minute and flushes too: retries, the end of quiet hours, the rate limit. It does nothing while notifications are off.
- One message per flush: one notification as is, several as a digest (one line each, with its time). Quiet hours hold everything until they end (local time from `system.@system[0].timezone`). The rate limit counts messages sent in the last hour; over it, notifications wait and go into the next message. A failed send (every channel failed) is retried after 1, 2, 4, 8, then every 15 minutes; notifications older than 24 h are dropped. When at least one channel worked the message counts as sent (no duplicates on the others).
- Messages are written on the router in English or French (`lang`), titled `<hostname>: …`; a new device shows its DHCP name, else the vendor from the OUI table.
- ntfy: `POST <server>/<topic>?title=…&priority=…&tags=…` with the message as the body, `Authorization: Bearer <token>` when one is set. Telegram: `POST https://api.telegram.org/bot<token>/sendMessage` (`chat_id`, `text`, form-encoded). E-mail: `msmtp -C <rc> -t` with a config written 0600 to `/tmp/orbo/notify/msmtprc` for the send and removed after (`tls_trust_file /etc/ssl/certs/ca-certificates.crt`); `From: Orbo <from>`, UTF-8 plain text.
- Residual risk: uclient-fetch takes the URL and headers on its command line, so the Telegram token, the ntfy topic and token are readable in `/proc/<pid>/cmdline` by local processes for the second or two a send takes. The message body and msmtp's password are only in 0600 files.

### Weekly summary (#398)

Off by default. `/usr/libexec/orbo-weekly` (started by `orbo-notify tick` once an hour and at the chosen time, never a daemon) writes it from what the router already recorded; texts and rules in `router/lib/orbo/weekly.uc`. `NotifySettings.weekly` is `{ enabled, day, time }`, and `set` takes any of the three (`weekly.day`, `weekly.time`: `bad-value`).

| Section | Source | How long it is kept |
| --- | --- | --- |
| Outages | the connection samples (`orbo.quality`, one a minute, 24 h in RAM), added every hour to the record of the week | the record: RAM, copied to flash once a day and when an outage begins or ends (an hour apart at least). A restart loses at most what came after the last copy. |
| New devices | the dhcp hotplug call that also makes the `device-new` notification (chosen or not) | the record, on flash at once. Only a router that gives the addresses (DHCP) sees them. |
| Data used, top 5 devices | `orbo.traffic`, hourly, 30 days in RAM | lost by a restart unless traffic history is saved to flash; Internet lines only |
| Updates | the daily check of the `update` event, read again with `apk --no-network` | RAM, two days. Left out while `update` is off or before the first check (an hour after a start). **The summary never fetches anything.** |
| Last backup | `orbo.backup` (`/etc/orbo-backups`, USB drive) | flash |

- A section without data is left out. One that covers less than the week says so: "Measured for 3 of 7 days", "Data used since 19 Nov 12:00", "New devices since 18 Nov". With nothing at all (a switch, an access point) the message is "Nothing to report this week."
- Outage: two minutes or more without an answer to any ping, on every line. It begins only after a minute with an answer, so a provider that blocks pings and a router that is starting count as nothing (the section is then left out), and it goes on across a restart of up to an hour. With dual WAN, a line with outages of its own gets its own line.
- The record is `/tmp/orbo/notify/weekly.json` and `/etc/orbo/notify-weekly.json` (0600, a few KB: outages and new devices of eight days, and the last chosen time handled). Turning the summary or the notifications off removes it.
- When: the latest chosen time not handled yet. A router that was off or offline then sends it when it is back, within three days; later that week is skipped. Nothing goes out before a time server set the clock (or an hour after the start), nor while the Internet is down. Turning it on, or changing the day or time, never sends for a time already passed.
- Once: a chosen time is queued once, and marked on flash as soon as one channel took the message, so a restart does not repeat it. A send that the service accepted but that timed out is sent again, like any notification.
- It is its own message, never part of a digest; quiet hours and the hourly limit apply. Plain text on every channel (no Markdown or HTML mode), so names with `*`, `_` or `<` arrive as they are; names are cut at 40 bytes and lists at five, about 1.5 KB at most (ntfy takes 4096 bytes, Telegram 4096 characters).

### Outbound requests: an opt-in exception

Like the speed test and the captive portal check, notifications are an exception to "no runtime external requests": nothing is contacted until notifications are on and a channel is set up, and then only the router contacts only the servers configured here (plus `apk update` once a day for `update`). The UI bundle never makes any of these requests.

<!-- /notifications (#253) -->

## `orbo.allowance` (monthly data allowance per uplink, #363)

<!-- data allowance (#363) -->

File `router/ucode/orbo-allowance.uc`, pure logic in `router/lib/orbo/allowance.uc`, the count in `router/libexec/orbo-allowance` (installed as `/usr/libexec/orbo-allowance`), `router/init.d/orbo-allowance`. Types `AllowanceStatus`, `UplinkAllowance`, `AllowanceInput`. Card "Data allowance" of the Internet screen. `status` is in the ACL **read** scope, `set` and `lift` in **write**.

| Method | Arguments | Result |
| --- | --- | --- |
| `status` | | `AllowanceStatus` `{ now, clock, uplinks: [{ interface, enabled, limit, reset_day, cutoff, used, start, end, state }] }`: every configured uplink (`wan`, `wan2`, `wwan`); only `interface` and `enabled: false` without an allowance. `limit` and `used` in bytes (download + upload), `start` and `end` (the next reset) in Unix seconds. `state`: `open`, `cutting` (100 % reached, cut at the next run), `cut`, `lifted` (let through until the reset). `clock`: false until the clock can be trusted after a restart (below). At most a minute old. |
| `set` | `uplink`, `enabled`, `limit_mb` (1 to 10^9; 1 MB = 1 000 000 bytes), `reset_day` (1–31), `cutoff`, `correct`, `used_mb` | `AllowanceStatus`. `enabled: false` removes the allowance and its count. `correct: true` sets the usage so far to `used_mb` (0 to 10^9), otherwise the count goes on: another limit or reset day never changes it. `invalid` with `fields` (`uplink`, `limit_mb`, `reset_day`, `used_mb`), `not-found` when the router has no such uplink. |
| `lift` | `uplink`, `lifted` | `AllowanceStatus`. True: no cut-off on this uplink until the reset. False: it applies again, from the next run. `not-found` without an allowance there. |

**Settings** are in `/etc/config/orbo_allowance` (`config uplink '<id>'`: `enabled`, `limit_mb`, `reset_day`, `cutoff`), a conffile, written and committed at once. No safe apply: a cut-off never touches the LAN, Wi-Fi or this UI. The config is Orbo's own, not in `orbo.apply`'s list nor in the UI's UCI scope, so saving it neither takes along nor is undone by a change set that is staged or waiting for Keep.

**Counting.** busybox crond runs `orbo-allowance tick` once a minute (it exits at once without an allowance): one `network.interface dump`, `/proc/net/dev` and the ifindex of each uplink's layer 3 device.

- The same ifindex (whatever the device is called now): the difference; a counter that went back counts from zero. A device created since the last run, or a restart of the router: its whole counter, which started at zero. An uplink moved to a device that already existed: counting starts there. More than 10 Gbit/s each way is a glitch and is left out.
- What passes between the last run and the moment a device disappears (PPPoE or modem reconnection) is not counted: less than a minute.
- The operator's count can differ (rounding, protocol overhead, other devices on the plan, its own reset hour). The card says so, and the usage can be corrected.

**Flash.** The state lives in `/tmp/orbo/allowance/state.json`. `/etc/orbo/allowance.json` (0600, about 500 bytes) is written at most once an hour and only when something was counted; sooner, but never within 10 minutes of the last write, once 1 % of a limit was used since; and at once for an alert, a cut or its end, a new period or a setting. `/etc/init.d/orbo-allowance stop` writes it on a clean restart, which loses less than a minute. **A power cut loses at most the last hour, or in heavy use 10 minutes or 1 % of the limit, whichever is more.**

**Periods** run from local midnight (`system.@system[0].timezone`) of the reset day to the next; 29, 30 and 31 fall on the last day of a shorter month. A period only ends on a clock that can be trusted: a time server answered since the router started (busybox ntpd's hotplug, `/var/run/orbo/clock`, #359), or the router has been up for an hour without one, and never before 2025. Until then usage is added to the saved period, no alert is given and no new cut starts; what was counted meanwhile goes to the new period if one began. A clock that was ahead and is set right again takes the earlier period up where it was.

**Alerts** at 80 % and at 100 %, once each per period (a higher limit or a corrected usage arms them again), through `orbo.notify` (event `allowance`) and always in the event log (`events.allowance.warn`, `full`, `cut`, `lifted`, `reset`).

**Cut-off** (off by default). At 100 % the notification is queued first and the uplink is cut at the next run at least 45 s later, so that it can still leave through a single line; not while a change set waits for Keep. It is one nftables table in RAM, `inet orbo_allowance`, keyed by device name; nothing in `network`, `firewall` or `mwan3` changes, and the minute run puts it back if it is gone.

- `forward`: nothing out (TCP reset, or ICMP admin-prohibited) or in, except private addresses right behind the uplink (a modem's page, the network joined in bridge mode).
- `output`: the router's own requests are dropped. Pings too, even to private addresses: mwan3track then sees the uplink offline and moves traffic to the other one, after its usual `down` × `interval`. Still allowed: answers to connections made to the router, DHCP, NTP, IPv6 neighbour discovery, private addresses except DNS, and DNS until the clock is set.
- There is no `input` rule and a device the LAN also uses is never cut: Orbo and SSH answer from the LAN and, where the firewall lets them, from outside. Remote access the router itself starts (Tailscale, a WireGuard client) through that uplink stops.
- Open connections of the uplink are forgotten (`/proc/net/nf_conntrack`: its IPv4 address, or everything when `flow_offloading` is on, since offloaded flows skip nftables).
- It ends at the reset day, with "Allow until the reset", with a higher limit or a corrected usage, or when the allowance or its cut-off is turned off. After a restart it is put back at boot.
- While cut, the uplink reads as offline elsewhere (mwan3 state, connection quality, "Internet is down" or failover notifications).
- Without dual WAN (mwan3) there is no other line to move to, even when a second uplink is up.

<!-- /data allowance (#363) -->

<!-- mesh (#250) -->
## `orbo.mesh` (fast roaming and mesh satellites, #250)

File `router/ucode/orbo-mesh.uc`, pure logic in `router/lib/orbo/mesh.uc` (`orbo.mesh`), unit-tested on the host (`router/tests/unit/mesh.test.uc`). Backend namespace `mesh`.

| Method | Arguments | Result |
| --- | --- | --- |
| `status` | | `MeshStatus` `{ wpad: WpadFeatures, radios: MeshRadio[], package: "wpad-mesh-mbedtls", role, host?, satellite?, upstream?, vxlan?, side_nets?, side? }`. `role`: `main`, `satellite`, `ap` (access point mode, #345), `switch` (switch mode, #401) or `off`. On a satellite, an access point or a switch, `upstream: { address?, gateway? }`: the address the upstream router leased to `network.satellite` and its default gateway (from `network.interface.satellite status`; empty while there is no lease). `vxlan`, `side_nets` (role `main`) and `side`: Guest and Smart home over the mesh link (#367, below). Reads only (committed config). |
| `setHost` | `enabled: boolean`, `radio?`, `side?: boolean` | `{ status: ApplyStatus }`. This router hosts the backhaul for satellites on `radio` (on) or stops (off), staged through `orbo.apply stage` as one change set labelled `Mesh for satellites` / `Mesh off` (nothing staged when nothing changes: `status` is `orbo.apply status`). `invalid` with `fields`: `ubus_rpc_session` `required`; `enabled` `bad-value`; on: `package` `not-found` (no wpad with mesh: install feature `mesh`), `radio` `required` / `not-found` / `bad-value` (not 2.4 or 5 GHz) / `not-supported` (the driver cannot mesh next to access points) / `disabled`, `role` `not-allowed` (a satellite or an access point); `side: true` (#367): `vxlan` `not-found` (install feature `vxlan`), `side` `not-found` (no Guest or Smart home network). `side` absent: unchanged. |
| `setSatellite` | `enabled: boolean`, `code?`, `backhaul?: "wireless" \| "wired"` | `SatelliteChange` `{ status: ApplyStatus, hostname, port, fallback, main? }`. This router becomes a satellite of the router whose pairing code this is (on) or a router again (off), staged as `Satellite mode` / `Router mode`. Off also ends access point mode (#345); on from access point mode switches directly (what router mode saved is kept). `invalid` with `fields`: `ubus_rpc_session` `required`; `enabled` `bad-value`; on: `code` `required` / `bad-value`, `backhaul` `bad-value`, wireless: `package` `not-found`, `radio` `not-found` (no radio on the code's band) / `not-supported`, `vxlan` `not-found` (the code has `m`, #367, and the package is missing); `role` `not-allowed` (hosts satellites), `bridge` `not-allowed` (bridge mode is on). |

- `wpad`: the installed wpad / hostapd package (`package`, `variant` `basic` / `mini` / `mesh` / `full`, from `/lib/apk/db/installed`) and what it can do: `ft` (802.11r, `hostapd -v11r`), `rrm` (802.11k neighbour reports), `wnm` (802.11v BSS transition), `mesh` (802.11s with SAE, `wpa_supplicant -vmesh`). From the OpenWrt hostapd Makefile and configs: the stock `wpad-basic-mbedtls` has 802.11r and 802.11k but not `CONFIG_WNM` (802.11v) nor `CONFIG_MESH`; the `mesh` and full variants have all four. The probes win over the variant when the binaries answer.
- `radios`: every `wifi-device` with `band` and what its driver says (nl80211 `supported_iftypes` and `interface_combinations`, else `iw phy <phy> info`): `mesh` (it can be a mesh point), `mesh_ap` (a mesh point next to access points on the same radio). Absent when neither answers.

Fast roaming has no method: the Wi-Fi screen stages it with `orbo.apply stage` on every access point of a network (`wireless.<ap>`): `ieee80211r 1`, `ft_over_ds 0`, `ieee80211k 1`, `bss_transition 1` only when `wpad.wnm` (an unknown option would stop hostapd), and `ft_psk_generate_local 1` on WPA2 access points. WPA3 (SAE, and the WPA2/WPA3 mix) leaves `ft_psk_generate_local` unset: the wifi scripts then derive the key holders from the mobility domain (by default the first 4 hex digits of the MD5 of the network name) and the password, the same on every access point with the same name and password. Off clears the five options. Not offered on open networks.

### Satellites

Generators in `router/lib/orbo/mesh.uc`, shared by `setHost` / `setSatellite` and `orbo.wizard stage` (`internet.mode: "satellite"`). What a role replaced is kept in `orbo.mesh` (type `mesh`: `role`, `radio`, `channel`, `htmode`, and on a satellite `lan_ipaddr`, `dhcp_<option>`, `aps_off`, `backhaul`, `code`) and put back when it is turned off.

- **Main router** (`host_ops`): `wireless.orbo_mesh` (`mode mesh`, `mesh_id orbo-<8 hex>`, `encryption sae`, `key` 32 random hex digits, `network lan`, `mesh_fwding 1`): plain 802.11s bridged into `br-lan` (no batman-adv). The radio gets a fixed channel (its own when fixed and off radar channels, else 36 on 5 GHz, 6 on 2.4 GHz) and at most 80 MHz (20 MHz on 2.4 GHz): satellites need the same channel and width, and a mesh on a radar channel would stop at every radar check. The Home access points get fast roaming. 6 GHz is not offered.
- **Pairing code** (`MeshHost.code`, only on the main router, only with a Home Wi-Fi password): `ORBO1-` + base64url of `{ v: 1, id, k, b, c, w, s, e, p, l?, h?, n?, m? }` (mesh id and key, band, channel, width, Home SSID, encryption and password, the main router's LAN in CIDR and its hostname; `n` (#353): `{ guest?, iot? }`, each `{ s, e, p?, b: bands }`, the side networks tagged on every LAN port with their Wi-Fi on; an Orbo from before `n` ignores it). On a wired backhaul the satellite serves `n` as an access point does with `ap.side` (below), on the same bands; on a wireless one it serves `m` (#367, below) and nothing without it. It holds the Wi-Fi password: the UI hides it until shown.
- **Satellite** (`satellite_ops`; every port becomes a LAN port through `orbo.ports` `port_ops`, so a cable from the main router works in any port and `network.wan` is disabled): `network.satellite` (`proto dhcp` on the LAN bridge: the address, gateway and DNS come from the main router), `network.lan` stays `proto static` on a fallback subnet (`192.168.254.1/24`, `10.254.254.1/24` when that is the main router's LAN) so Orbo stays reachable with a fixed address on the computer, `dhcp.lan` `ignore 1` and `dhcpv4`/`dhcpv6`/`ra`/`ndp` `disabled` (no DHCP or RA of its own; no NAT is involved since nothing is routed). The Home access points take the code's name, password and encryption (WPA3 on 6 GHz) with fast roaming, on every radio (an access point is added where a radio has none); Guest and Smart home access points are turned off (their networks are routed on the main router). Wireless backhaul: `wireless.orbo_mesh` with the code's mesh id and key on the first radio of the code's band, set to the code's channel and width. Wired: no `orbo_mesh`. Off: the LAN address and `dhcp.lan` back, `network.satellite`, `orbo_mesh` and `orbo.mesh` removed, the radio's channel and the Guest / Smart home access points back; the Home Wi-Fi keeps its new name and the ports stay LAN ports.
- **Setup wizard**: `WizardInternet` `mode: "satellite"` with `satellite: { code, backhaul }` and no uplinks; `ports.roles` may have no `wan` (every port becomes LAN anyway). The Local network and Wi-Fi steps are hidden; the plan's Wi-Fi is the code's Home network on every band, Guest and Smart home off. Issues: `internet.satellite.code` `required` / `bad-value`, `internet.satellite.backhaul` `not-found` (`params.package`: the mesh wpad), `internet.satellite.radio` `not-found`, `internet.satellite.vxlan` `not-found` (#367), `internet.satellite.role` `bad-value`; warning `internet.satellite` `reconnect` when the plan turns satellite mode on or off, and then `reconnect` has `bridge: "on" | "off"`, `satellite: true`, `hostname`, `fallback`, `url` (the fallback: the main router's lease is not known before) and `main` (its hostname). Defaults read a satellite back as such.
- **Access point** (#345, `satellite_ops` with `ap: true`; errors `ap_errors`): a wired satellite behind any router (an Orbo router, the ISP box, anything), without a pairing code. The same as a wired satellite (every port LAN, `network.satellite` DHCP client, `network.lan` on the fallback `192.168.254.1/24` since the upstream LAN is unknown, `dhcp.lan` off, Guest and Smart home access points off, no `orbo_mesh`), but the Home access points keep this device's own name, password and encryption, with fast roaming added (802.11r/k, v with the full wpad: several access points with the same name and password hand devices over). `orbo.mesh` has `role ap`, `backhaul wired`, no `code`. A satellite may become an access point and back directly; the main router of satellites may not (`role` `not-allowed`), nor bridge mode. Off (`setSatellite` off, or a wizard plan of another mode): as a satellite. No method of its own: it is turned on by the setup wizard (below).
- **Setup wizard, access point** (#345): `WizardInternet` `mode: "ap"`, no uplinks, no `satellite`; `ports.roles` may have no `wan`. Only the Local network step is hidden: the Wi-Fi step sets the Home network; the plan's Guest and Smart home networks are written disabled, unless `ap: { side: true }` (#353, below). Issues: `internet.ap.role` `not-allowed` (hosts satellites), `internet.ap.side` `bad-value`; warning `internet.ap` `reconnect` when the plan turns access point mode on or off (instead of `internet.satellite`), and then `reconnect` has `bridge`, `satellite: true`, `ap: true` (on), `hostname`, `fallback` and `url` (the fallback). Defaults read an access point back as `{ mode: "ap", uplinks: [] }`, with `ap: { side: true }` when it carries side networks.
- **Setup wizard, switch** (#401): `WizardInternet` `mode: "switch"`, no uplinks. The same as access point mode (`satellite_ops` with `ap: true, role: 'switch'`: DHCP client, fallback `192.168.254.1/24`, no DHCP server, no NAT), and `ports.roles` takes the switch roles ([orbo.ports](#orboports-25)). `network.guest` / `network.iot` get no address here. Works without `/etc/config/wireless` and without a WAN in `board.json`. `orbo.wizard status` has `switch: true` when switch mode is on, or proposed: at least 5 ports, no `wan` in `board.json`, no radio; `steps` then leaves out `internet`, `lan` and, without radios, `wifi`. Warning `internet.switch` `reconnect` and `reconnect.switch: true` as for an access point; error `internet.switch.role` `not-allowed` (hosts satellites). Leaving the mode gives Guest and Smart home ports their routed networks back; a `trunk` port becomes `lan`.
- **Guest and Smart home on an access point** (#353, `internet.ap.side`): the networks of the plan's Wi-Fi (`guest` VLAN 40, `iot` VLAN 30), on or off there, come tagged on the cable. `orbo.ports carry_ops`: VLAN filtering on (`lan` and `satellite` on `br-lan.1`), every port `u*` in VLAN 1 and `t` in theirs; `network.guest` / `network.iot` on `br-lan.<vid>` with `proto none` and no address, their DHCP pool ignored, their zone kept (input rejected); their access points get fast roaming. `orbo.mesh` has `side` (the list) and the router-mode `<net>_ipaddr`, `<net>_ip6assign`, `<net>_ignore`, put back when access point mode ends. The **main router** side has no method: the LAN screen stages `network` ops that tag both VLANs on every LAN port (moving a Wi-Fi only `br-guest` / `br-iot` network to `br-lan.<vid>`). `setRoles` keeps these tags on ports that stay `lan` and gives them to a new LAN port when every other LAN port has them.
- **Guest and Smart home over the mesh link** (#367, `setHost` `side`; **experimental**, off by default: tested in QEMU without radios, not on real routers). Whether a mesh point in a VLAN-filtering bridge carries tagged frames depends on the driver, so none are sent: each network gets a VXLAN between the routers' LANs, which is plain IP traffic for the Wi-Fi.
  - `network.orbo_vx_<net>`: `proto vxlan6`, `vid` 40 / 30, `peer6addr ff12::4f72:626f`, `tunlink lan`, `port 4789`, `mtu 1430`. The link-local multicast group finds the other routers and the kernel then learns their link-local addresses: no address to configure, none that changes with a lease, any number of satellites and hops. It needs IPv6 on the LAN bridge (OpenWrt's default).
  - The VXLAN runs over `br-lan` and so cannot be its port: it joins `br-<net>`, the network's own bridge, from `/etc/hotplug.d/iface/20-orbo-mesh` each time one of the two comes up. It is not in the bridge's `ports`: the kernel deletes a VXLAN together with the bridge it runs over (any LAN restart), and netifd does not create it again while another bridge holds it. On a main router where the network is on `br-lan.<vid>` (a port role, or shared on the cable, #353), `br-<net>` gets that VLAN as a port too and `network.<net>` moves there. A satellite never joins the two, so a cable next to the mesh link adds no loop through these networks (it still makes one in the LAN itself, as before).
  - Table `inet orbo_mesh` (`/usr/share/nftables.d/ruleset-post/92-orbo-mesh.nft`, a fw4 include; the hotplug script loads it when the firewall is off) drops the packets of these two VXLANs that do not come from a link-local address (#419). A router whose link-local address is not ready yet (just after its LAN starts) sends with its ULA address; the kernel then learns that sender without an interface and never adds it, so replies to the devices behind it were lost until the next LAN restart.
  - On a satellite the network is as on a cable (`proto none`, no address, pool ignored, `orbo.mesh.side`), with `<net>_device` saved too.
  - MTU 1430 (IPv6 40, UDP 8, VXLAN 8, Ethernet 14): the main router adds DHCP option 26 to the pool and `mtu_fix` to the zone (`<net>_mtu_fix` in `orbo.mesh` when it was not set). The LAN keeps 1500. Between two devices of the same network, one of them behind a satellite, larger packets are lost when the device ignores option 26.
  - Isolation: a guest reaches neither router (their zone rejects input, UDP 4789 included) and only the main router routes. A device on the **Home** network can send VXLAN packets, so it can put frames into Guest or Smart home, or listen to their broadcasts: the same as with the tagged VLANs of #353, and VXLAN has no encryption of its own.
  - `status` `side: { network, up }[]` says whether each VXLAN interface is up. The pairing code has `m: { guest?, iot? }`, each as in `n`, or `true` when `n` already has it; a satellite paired earlier needs the new code. `m` is ignored on a wired backhaul and by an older Orbo.
- **Mesh Wi-Fi package**: feature `mesh` (`orbo.packages`): `wpad-mesh-mbedtls`, never a dependency of orbo. The wpad variants all provide `hostapd` and `wpa-supplicant` with a version, so apk installs only one: `install` runs `apk add wpad-mesh-mbedtls '!wpad-basic-mbedtls'` (the installed conflicting variants, one transaction, simulated first for the install space check), then `wifi` to bring the Wi-Fi back on the new daemon. Any wpad with mesh (`wpad-mesh-*`, the full `wpad-*`) counts as installed. The Wi-Fi restarts for a few seconds meanwhile.

- **Peers** (the network map): with `wireless.orbo_mesh` configured, `status` has `peers: MeshPeer[]` from `iw dev <mesh> station dump` (the stations with an established peer link: `signal`, `rx_rate` / `tx_rate` in Mbit/s, `expected` throughput, `plink`, `inactive` ms, `connected` s; `hops: 1`) and `iw dev <mesh> mpath dump` (nodes reached through another one: `via`, `hops`, `metric`); the interface name comes from netifd (`network.wireless status`). `[]` while the link is down. The map names a peer "Satellite <last two MAC bytes>" ("Mesh node …" on a satellite: the link does not say which end is the main router). Wired satellites are not peers: they show as wired devices.

The UI turns satellite mode on and off through the setup wizard (the Internet screen's *Make this router a satellite* / *Back to router mode* open its Internet step; `setSatellite` is the same change for other clients), applied with the bridge timeout (300 s) and the bridge reconnect guide in the main router's words: the computer gets a new address from the main router (or uses the fallback). Hosting the backhaul goes through the normal 60 s apply. Untestable without a second router: unit tests cover the ops, the QEMU test the object and `status` (#69 for the real two-router test).
<!-- /mesh (#250) -->

<!-- wi-fi sync (#354) -->
## `orbo.wifisync` (access points follow the main router's Wi-Fi, #354)

Files `router/ucode/orbo-wifisync.uc`, pure logic in `router/lib/orbo/wifisync.uc`, the access point's job `router/libexec/orbo-wifisync` (installed as `/usr/libexec/orbo-wifisync`). Backend namespace `wifiSync`. Wi-Fi settings, and Orbo's own update when the access point allows it (#394): an Orbo router does not manage another one.

| Method | Arguments | Result |
| --- | --- | --- |
| `status` | | `WifiSyncStatus`. `role` `follower` on a satellite or an access point (`orbo.mesh.role`), with `link?: { address, main?, state, synced?, checked?, error? }` when it follows a main router: `state` `pending`, `ok`, `failed` (the settings did not hold and were undone), `busy` (a change waits for Keep here), `offline` (`error` `unreachable`, `refused`: the key is unknown there or that Orbo has no `pull`, `bad-reply`: not from the router of the code). Else `role` `main` with `peers: { id, name, added, seen?, state }[]` (`never`: nothing heard yet, `away`: silent for 180 s, `pending`, `failed`, `ok`), `unsupported` (networks that cannot be sent) and `ready` (there is a Home Wi-Fi). Never a key or a password. |
| `addPeer` | `name` (1–64 characters, unique) | `{ id, code, status }`. Main router: a new access point with a random 256-bit key of its own. `code` is returned only here. `invalid` with `fields`: `name` `required` / `bad-value` / `exists`, `role` `not-allowed` (a follower), `wifi` `not-found` (no Home Wi-Fi), `peers` `too-many` (32). |
| `removePeer` | `id` | `WifiSyncStatus`. The key stops working at once; the access point keeps its Wi-Fi. `not-found`. |
| `join` | `code` | `WifiSyncStatus`. Access point or satellite: follows the router of this code (replacing another one) and syncs at once. `invalid` with `fields`: `code` `required` / `bad-value`, `role` `not-allowed`. |
| `leave` | | `WifiSyncStatus`. Stops following; the Wi-Fi stays as it is. |
| `syncNow` | | `WifiSyncStatus`. Runs the job now, and tries settings again that did not hold. `not-found` when it follows no router. |
| `plan` | | `WifiPlan` (#356, below). Main router: `{ looked?, waiting, routers: { id?, name, state, radios, order? }[] }`, this router first. No routers when nobody asked in the last hour. Never scans. |
| `planLook` | | `WifiPlan`. Main router: looks around, and asks the access points to at their next request. `invalid` with `fields`: `role` `not-allowed` (a follower). |
| `planSend` | `id`, `radios: { radio, channel?, width?, power? }[]` | `WifiPlan`. Main router: what the user chose for one access point, which fetches it and applies it itself. `not-found`; `invalid` with `fields`: `radios` `no-report` (it has not answered since `planLook`), `empty`, `radio`, `pinned`, `channel`, `width`, `power` (not in what that radio's driver lists). |
| `updates` | | `ApUpdates` (#394, below). Main router: `{ role, version, peers: { id, name, version?, behind?, updates, away }[], queue? }`; `updates` `on`, `off` (the access point's switch), `old` (an Orbo before this: update it by hand once), `unknown` (no news yet). `queue` `{ at, state, items: { id, name, state, error?, version? }[] }`. Access point: `{ role, version, link?: { main, allowed } }`. |
| `updatesStart` | `ids: string[]` | `ApUpdates`. Main router: updates these access points in this order, one at a time. `invalid` with `fields`: `ids` `required`, `not-found`, `exists` (twice), `off`, `old`, `unknown`, `away`; `role` `not-allowed` (a follower). `conflict` while a queue runs. |
| `updatesStop` | | `ApUpdates`. The one being updated finishes, no other starts. `not-found` when none runs. |
| `updatesAllow` | `enabled: boolean` | `ApUpdates`. Access point: whether its main router may start its Orbo update. Off until turned on here, and again after `join`. `not-found` when it follows no router. |
| `pull` | `id`, `nonce`, `body`, `data`, `mac` | Open to rpcd's `unauthenticated` group (no session): an access point's request, below. `permission-denied` for an unknown id, a bad `mac` or a malformed request alike, with nothing written. |

- **Files**: `/etc/orbo/wifisync.json` (0600; keys, names, and on an access point the last settings received; kept by sysupgrade like the rest of `/etc/orbo`) and `/var/run/orbo/wifisync.json` (RAM: last news, tokens, retries). Keys are never in UCI.
- **Code**: `ORBOW1-` + base64url of `{ v: 1, i: id, k: key, a: LAN address, p: HTTP port, q: HTTPS port, h: hostname }`.
- **Job**: busybox crond runs `orbo-wifisync tick` once a minute (line added by `uci-defaults/90-orbo`, removed by `apk del orbo`); it exits at once unless this router is a follower with a code, then waits 0–15 s so that access points do not all ask together. It asks the address of the code, then the gateway of its lease (the main router's LAN address may have changed), over HTTP then HTTPS (Force HTTPS redirects the first), the one that answered last first.
- **Messages** (K the access point's key, H = HMAC-SHA256). Plain HTTP on the LAN is assumed to be read and changed by others. Request: `nonce` (16 random bytes), `body` = JSON `{ state, rev?, token? }`, `data` (#355, may be empty) = the access point's Wi-Fi devices, encrypted like the reply with S = H(K, "sta" id nonce), `mac` = H(K, "req" id nonce length(body) body data). Reply: `{ nonce, data, mac }`, `data` = the JSON reply xor a keystream (block i = SHA256(S ‖ i), S = H(K, "key" id nonces)), `mac` = H(K, "rep" id nonces data), checked before anything is decrypted. The random nonce of the main router makes every keystream new; the access point's nonce in `mac` makes an old reply useless. `rev` is H(K, "rev" SHA256(settings)), so it does not help guessing a password. `token`, random, comes in each reply and goes back in the next request: without the current one the main router answers but records nothing, so a replayed request cannot change what `status` shows. The HTTPS certificate is not checked: `mac` proves who answers. There is no forward secrecy: whoever has an access point's key can read recorded exchanges with that access point.
- **Reply**: `{ token, rev, wifi? }`, `wifi` only when `rev` differs from the request's; `{ token, wait: true }` while a change (Orbo's or LuCI's) waits for Keep on the main router, since it may be undone.
- **Settings** (`settings_of`): per network (`lan`, `guest`, `iot`) and band, the first access point: on or off (a radio turned off counts as off), name, encryption, password, hidden, 802.11r, k and v. Another encryption (WPA-Enterprise…) or a password outside 8–64 characters is sent as `{ x: 1 }` and left alone. The mesh link, channels, power and other networks are not sent.
- **Applied** (`sync_ops`): Home on every radio; Guest and Smart home only where the cable brings them (`orbo.mesh.side`). A band the main router has no radio for takes the nearest band's settings (WPA3 on 6 GHz). 802.11r and v only when this device's wpad has them. A main router without Home Wi-Fi changes nothing. Any of these changed on the access point is put back at the next run.
- **Safe apply** (`router/lib/orbo/unattended.uc`, shared with Home Assistant's commands): `Wi-Fi from the main router`, 120 s rollback, kept only once the health checks pass and the main router gives a valid reply; otherwise undone and tried again after 10 minutes, an hour, then once a day (other settings: at once).

**Channel plan (#356).** Pure logic in `router/lib/orbo/chanplan.uc`, tests in `router/tests/unit/chanplan.test.uc`. Suggestions only: nothing is applied without a click, and nothing is asked of the access points before one.

- **Exchange**, inside the messages above. After `planLook` a reply carries `look` (the ask's id) until the access point has answered; it then looks around once (`orbo.wifi survey`) and its next request's `data` is `{ s: devices, r: { ask, radios } }` instead of the devices alone. An order is `plan: { id, radios }` in the reply, for an hour at most, until the access point returns `o: { id, state }` (`ok`, `failed`: undone, `refused`). Neither is sent while a change waits for Keep on the main router. An access point with an Orbo before #356 ignores both and is shown `silent`, as one that does not answer in 150 s. The state is in RAM (`/var/run/orbo/wifiplan.json`, 0600).
- **Trust.** A report is kept only with the current token and the current ask, and rebuilt field by field (`clean`): at most 4 radios, 40 neighbours each. It only feeds the suggestions: no message from an access point changes a setting of the main router. An order holds only what the access point's driver lists, checked on the main router against the report, then again on the access point against its driver.
- **A radio** as described: operating channel, width and power; the widths its htmode family has (`iwinfo info`); the channels of `iwinfo freqlist` without the disabled, `restricted` / `NO_IR` and `NO_20MHZ` ones, each with the widest block its flags allow; the powers of `iwinfo txpowerlist`; its own BSSIDs and its last scan (less than 24 hours old). Without a channel list there is no suggestion (`pinned: "no-list"`); with a driver-side antenna gain (`txpower_offset`) none for the power.
- **Choice**, band by band: the lowest sum of the advisor's load of the neighbours, 1 for a DFS channel, 0.45 per halving of the width, and for each pair of the user's own radios in the same air 3 × the advisor's weight of the signal between them (0.2 when one looked around and did not hear the other, 0.6 when none did). Candidates: 2.4 GHz 1, 6, 11 at 20 MHz; 5 GHz any allowed block; 6 GHz the preferred scanning channels; never wider than now; never weather radar (120–128). A radio moves only for a gain of 0.3, the band for 0.75 in all.
- **Left alone** (`pinned`): a radio with a mesh link (`mesh`) or a client interface (`uplink`), since the other end must follow; one on a radar channel that never looked around (`no-scan`), unless another of the user's routers is in the same air.
- **Power** is only ever lowered: a radio another router of the user's hears above −55 dBm goes down towards −62 dBm, by 3 to 10 dB, to a listed value, not under 10 dBm (2.4 GHz) or 14 dBm (5 and 6 GHz). *Use full power* (Wi-Fi › Radios) removes `txpower`.
- **Applied**: on the main router an ordinary `orbo.apply stage`; on an access point its unattended safe apply (`Channel plan from the main router`, 120 s rollback), kept only once every radio is back on the channel given (a radar check takes a minute) and the main router answers. What was undone is not tried again.

**Updating access points (#394).** Pure logic in `router/lib/orbo/apupdate.uc`. Updates of Orbo only, for access points, satellites and switches that follow this router.

- **Pull, nothing new is open.** The main router never connects to an access point, and an access point has no method reachable without a sign-in. The order travels in the reply of `pull`, which the access point already asks for once a minute, so it has that message's guarantees: made with this access point's key, encrypted, and tied to the random nonce of this very request (an old reply is refused).
- **Exchange.** Every reply carries `up: {}`: this Orbo reads versions. From then on the request's `data` is `{ s: devices, u: { v: version, on: switch, o?: { id, s, e? } } }`. An order is `up: { id }`, a random id and nothing else: no package, version, address or option. A main router before #394 never sends `up`, so it never gets the longer form; an access point before #394 ignores `up`, and after three requests without `u` it is shown `old`.
- **On the access point** (`orbo-wifisync`), only with its switch on (`link.updates` in `/etc/orbo/wifisync.json`; a new code turns it off): `orbo.packages` `update`, `self`, then `upgrade { packages: ["orbo"] }`, as Settings › About does, from its own feed list, checked by apk against its own keys. Not without the Orbo feed and key; not while a change waits for Keep or another package job runs. Until the install starts it goes on only while each reply still carries the order. An id is run once; after a restart it may be run again, and then finds nothing newer.
- **Queue** (`/etc/orbo/apupdate.json`, 0600, about four small writes per access point; it survives a closed browser and a restart of the main router). No timer: it moves when an access point asks or when `updates` is read. Item states: `waiting`, `sent`, `running`, `done`, `failed`, `skipped`. The next one gets its order only once this one says `done` with a version that is the main router's (at the start of the queue) or newer. Otherwise the queue is `stopped`, the rest `skipped`, with `error`: `no-answer` (did not take its order in 5 minutes), `timeout` (not back 15 minutes after), `version` (its feed has nothing as new as this router), `off`, `feed` (no Orbo feed or key there), `lists` (`apk update` failed), `refused` (no room, or apk refused), `install`, `removed`. Queue states: `running`, `stopping`, `cancelled`, `done`, `stopped`.
- **Trust.** Orders and news count only with the current token, so a replayed request takes no order. Whoever has an access point's key can at most have that access point install the newest signed Orbo of its feed, when its switch is on; apk never installs an older one.

Unit tests: `router/tests/unit/wifisync.test.uc` (RFC 4231 vectors, messages, ops, and the job against the plugin on two fake routers); QEMU: `router/tests/wifisync.uc` (the real rpcd and uhttpd; no radio there, so the Wi-Fi itself needs two real routers, #69).
<!-- /wi-fi sync (#354) -->

<!-- device approval (#358) -->
## `orbo.approval` (approve new devices before they get Internet, #358)

Files `router/ucode/orbo-approval.uc`, pure logic in `router/lib/orbo/approval.uc`, one-shot script `router/libexec/orbo-approval` (installed as `/usr/libexec/orbo-approval`), init script `router/init.d/orbo-approval`, `router/hotplug/iface/95-orbo-approval`, fw4 include `router/nftables.d/ruleset-post/91-orbo-approval.nft`. Backend namespace `approval`. Off by default. No daemon.

| Method | Arguments | Result |
| --- | --- | --- |
| `status` | | `ApprovalStatus` `{ supported, mode?, enabled, active, reason?, error?, approved, networks }`. `active`: devices that are not approved are being kept off the Internet now. `mode`: `ap` (access point, satellite) or `bridge` (relayed uplink), where this router does not route the home's traffic. `reason`, when on but not enforced: `list`, `write`, `nft` (with `error`), `networks`, or the mode. |
| `setEnabled` | `enabled`, `label?` | `ApplyStatus`. Stages `orbo.approval.enabled` through `orbo.apply`. When it is applied, every device the router knows is approved. `invalid` with `fields.enabled`: `required`, `bad-value`, `not-allowed` (see `mode`). |
| `approve` | `mac` | The new `ApprovalStatus`, at once. `invalid` with `fields.mac`: `required`, `bad-value`, `too-many` (4000). `conflict` while the list is missing or damaged. |
| `revoke` | `mac` | The new `ApprovalStatus`, at once; the device's open connections are cut. `fields.mac`: also `last` (the last approved device stays). |
| `restart` | | The new `ApprovalStatus`. Makes a lost list again from the devices known now and enforces again. |

`approve`, `revoke` and `restart` do not go through safe apply: they decide who reaches the Internet, never who reaches the router.

- **Rule**: Orbo's own table `inet orbo_approval`, a `forward` chain at priority `filter - 10` that drops what comes from a home network, leaves by something that is not one, and whose source MAC is not in the `approved` set. IPv4 and IPv6. There is no `input` chain: a waiting device gets DHCP and DNS and reaches Orbo, LuCI, SSH and the other home networks as fw4 allows. The Internet side includes VPN tunnels.
- **Known devices** (approved when it is turned on, or by `restart`): DHCP leases, ARP and IPv6 neighbours, the bridges' forwarding tables, fixed addresses, names given in Orbo, devices already seen by the notifications, parental control devices.
- **List**: `/etc/orbo/approved.json` (kept across sysupgrade), written only when it changes, to a new file that is synced and then renamed. It is never made again by itself.
- **Fails open**: list missing or damaged, a full disk, or rules nft refuses (checked with `nft -c` first): nobody is dropped, `reason` says why, `events.approval.not-enforced` is recorded once, and the dashboard and Clients show a warning with *Start again*.
- **Flow offloading**: turning it on and `revoke` delete the conntrack entries of the devices concerned, which also ends their offloaded flows.
- **Waiting devices** have `waiting: true` in `orbo.clients` `list` and `get`. The new-device notification says so and links to the device's page, where a signed-in user approves it.
- Events (`orbo.events`, type `device`): `events.approval.approved` (`name`), `events.approval.revoked` (`name`), `events.approval.not-enforced` (`reason`).
- Limits: a MAC address can be copied, so this keeps out unknown devices, not a determined attacker. A device with a private address that changes comes back as a new one.

Tests: `router/tests/unit/approval.test.uc`, QEMU `router/tests/approval.sh` (real packets from network namespaces, IPv4 and IPv6).
<!-- /device approval (#358) -->

<!-- guest access (#359) -->
## `orbo.guestpass` (guest Wi-Fi access that ends by itself, #359)

Files `router/ucode/orbo-guestpass.uc`, pure logic in `router/lib/orbo/guestpass.uc`, the job `router/libexec/orbo-guestpass` (installed as `/usr/libexec/orbo-guestpass`). Backend namespace `guestPass`. The password is never in an answer, a log, an event or a command line: the QR code is made from the Wi-Fi settings (`uci.get('wireless')`).

| Method | Arguments | Result |
| --- | --- | --- |
| `status` | | `GuestPassStatus`, from the committed config: `ready` (a guest access can be made), else `reason` `no-guest` (no guest Wi-Fi), `unsupported` (a security type Orbo does not set) or `follower` (this access point copies the main router's Wi-Fi, #354: make it there); `clock` (NTP set the clock since the last boot); `pass?: { state, ssid, section, end, left, wait? }`: `state` `active` or `ending` (over, being removed), `section` the first access point, `left` seconds, `wait` why an ending one is still there: `busy` (a change waits for Keep), `staged` (Wi-Fi changes not applied yet), `failed` (undone by a health check, tried again after 5 minutes, 30, then every hour). |
| `start` | `hours` (1–168) or `weekend: true`, `end` (`password` or `off`) | `ApplyStatus`. Stages, in the caller's session, a new random password on every band of the guest Wi-Fi, turned on, and the pass. It counts from this call. The weekend ends at midnight after Sunday, local time. A pass already running is replaced. `invalid` with `fields`: `duration` `required` / `out-of-range` / `clock` (the weekend needs the right time), `end` `bad-value`, `guest` `not-found` / `unsupported`, `role` `not-allowed`. |
| `end` | | `GuestPassStatus`. Ends the pass now, in the background, without Keep. `not-found` when there is none. |

- **UCI**: `orbo.guest_pass` (`id`, `iface`, `seconds`, `until`, `end`, `off`), in the same change set as the password, so a rollback takes both back. After the end the section stays, empty, or with `off 1` when the pass turned the guest Wi-Fi off: until somebody turns it on, nothing automatic may (`stays_off`, for schedules). The job removes `off` once the guest Wi-Fi is on.
- **Password**: 12 characters of `a-z2-9` without look-alikes, drawn evenly from `/dev/urandom` (59 bits). An open guest network gets WPA2/WPA3.
- **Job**: busybox crond runs `orbo-guestpass tick` once a minute (line added by `uci-defaults/90-orbo`, removed by `apk del orbo`); it exits at once without a pass.
- **End**: always a new password, also with `off`, so that earlier guests stay out when the guest Wi-Fi is turned on again. One unattended safe apply (`router/lib/orbo/unattended.uc`, 60 s rollback) changes the password, turns the Wi-Fi off if chosen and removes the pass: done entirely, or tried again. While another change waits for Keep, it waits. For Wi-Fi changes staged by a session that is still open it waits 15 minutes at most, then ends the pass; they stay staged. `end` does not wait for staged changes.
- **Time**: after a boot the clock is read only once ntpd reached a server (`/etc/hotplug.d/ntp/90-orbo-clock`, or dnsmasq's `/var/state/dnsmasqsec`). Until then, or without NTP, the time the router has been running since the start counts. That never runs ahead of real time, so a pass never ends early, even with a clock in the future; time spent off is added once the clock is right. It is kept in `/etc/orbo/guestpass.json` (0600), written at most about 50 times a day and only while a pass runs. A router that never gets the time and keeps restarting still counts at least half of the time it is on. A pass made while the clock was wrong gets its end time when the clock is right.
- **Access points** (#354) that follow this router get the new password, and its end, at their next request (within about a minute).
- `apk del orbo` during a pass leaves the guest Wi-Fi as it is: nothing ends it.

Unit tests: `router/tests/unit/guestpass.test.uc`; QEMU: `router/tests/guestpass.uc` (the real rpcd, safe apply and ntpd hook; no radio there).
<!-- /guest access (#359) -->

<!-- wi-fi passwords (#392) -->
## `orbo.wifipass` (several passwords on one Wi-Fi name, #392)

Files `router/ucode/orbo-wifipass.uc`, pure logic in `router/lib/orbo/wifipass.uc`. Backend namespace `wifiPass`. Any wpad works, the stock `wpad-basic-mbedtls` included.

| Method | Arguments | Result |
| --- | --- | --- |
| `status` | | `WifiPassStatus`, from the committed config, never a password: `ready`, else `reason: "follower"` (this access point copies the main router's Wi-Fi, #354: add them there); `max` (32); `networks[]`: `section`, `ssid`, `network`, `reason?` (`open`, `unsupported`: another security type, or passwords set outside Orbo, `6g`: WPA3 only) or `targets: { lan, guest, iot }` (`ok`, `no-network`, `radio`: the driver cannot, `off`: not known while the Wi-Fi is off), `wpa2`, `roaming`, `six`, `passwords`, `away`; `passwords[]`: `id`, `name`, `ssid`, `section?`, `to`, `added`, `state` (`ok`, `lost`, `security`, `roaming`, `network`, `off`). |
| `add` | `section` (an access point of the network), `name`, `to` (`lan`, `guest`, `iot`), `key?` (8–63 printable ASCII without a space; made by the router when absent) | `ApplyStatus`, staged in the caller's session. `invalid` with `fields`: `section` (`not-found` or a `reason`), `name` / `key` `required` / `bad-value` / `exists`, `to` (`required`, `bad-value` or as in `targets`), `passwords` `too-many`, `role` `not-allowed`. |
| `show` | `id` | `{ id, ssid, password }`. In the **write** scope of the ACL: a read-only account cannot call it. |
| `revoke` | `id` | `ApplyStatus`, staged. `not-found` for an unknown one. |

- **Where the passwords are**: `/etc/orbo-wifi-<random>.psk` (0640, `root:network`: hostapd runs as `network`), named by `wireless.<ap>.wpa_psk_file` on the 2.4 and 5 GHz access points. Not in UCI (`wifi-station`), which every account may read. A file never changes: each change makes a new one, so a rollback finds the old one. Files no config names are removed after 7 days. Kept by sysupgrade (`/lib/upgrade/keep.d/orbo-wifi`) and in the full backup (write scope), not in the history of changes: an old copy put back may show passwords as `lost`. Without its file a network still starts, with its own password.
- **UCI**: `orbo.wifi_pass_<id>` (`name`, `to`, `ssid`, `added`); `wireless.orbo_vlan_<net>` (`wifi-vlan`: `name` `h`/`g`/`s`, `vid` 101/102/103, `network`, `iface`), for every network it could lead to at once, since adding one later restarts the radio.
- **WPA2 only**: with WPA3 (SAE) the device never says which password it uses, and hostapd takes the first one. `add` therefore sets `psk2` on the network; 6 GHz (WPA3 only) keeps the network's own password. The Wi-Fi screen, the wizard and the mesh keep it (`fit`).
- **802.11r** is turned off on a network with a password that leads elsewhere: when a device roams, hostapd forgets its VLAN and it would land on the network's own. It stays on when every password leads to the network itself.
- **Drivers**: leading elsewhere needs AP_VLAN, asked to the driver through nl80211 (`supported_iftypes`). ath11k and ath12k do not have it (some ath10k firmware neither), and a network with a `wifi-vlan` would not start there, so it is refused (`radio`).
- **Revoking**: hostapd reads the new file without restarting and disconnects the devices whose password is gone; the others stay. A password being revoked cannot be added again in the same change set.
- **Access points that follow** (#354) get the passwords with the settings (`u: { <net>: [[id, to, password]] }`, sealed like the rest), into a file of their own. Those that lead to a network the access point does not have are left out; on a radio that cannot lead elsewhere they are refused.
- Two devices on Guest through such passwords, on the same radio, may reach each other: client isolation is a setting of the access point, not of the VLAN.

Unit tests: `router/tests/unit/wifipass.test.uc`; QEMU: `router/tests/wifipass.uc` (real netifd, hostapd and wpa_supplicant on simulated radios, `mac80211_hwsim`).
<!-- /wi-fi passwords (#392) -->

<!-- wi-fi schedules (#360) -->
## `orbo.wifischedule` (hours when a Wi-Fi network is off, #360)

Files `router/ucode/orbo-wifischedule.uc`, pure logic in `router/lib/orbo/wifischedule.uc` (windows, time zone and DST from `orbo.parental`), the job `router/libexec/orbo-wifischedule` (installed as `/usr/libexec/orbo-wifischedule`). Backend namespace `wifiSchedule`.

| Method | Arguments | Result |
| --- | --- | --- |
| `status` | | `WifiScheduleStatus`: `now`, `zonename`, `clock` (NTP has set it since the start), `follower` (an access point or satellite: nothing is done here), `failed?` (the last change was undone) and `networks` that have a schedule, on or off: `{ ssid, network, ifaces, backhaul, pass, off, active, end?, next?, skip?, skipped?, busy }`. |
| `override` | `iface` (an access point section of the network), `on` | `WifiScheduleStatus`. `on: true` ("On until tomorrow") keeps the network on until the end of the current off time, or of the next one when it starts within a day, at most a day of it; `false` follows the schedule again. The job runs at once (`busy` until then). `not-found` without a schedule; `invalid` with `fields`: `iface` `bad-value` (no off time within a day), `role` `not-allowed` (a follower). |

- **Schedules**: `config wifi_schedule '<id>'` in `/etc/config/orbo`, staged by the browser like any setting: `list iface` (access points of the network), `list day` (`sun`…`sat`, the day the off time starts), `start`, `stop` (`HH:MM`, router time; a stop not after the start is the next day, the same time is a whole day), `enabled`. A network is the access points with the same `network` and `ssid`; one `iface` of it is enough to cover them all. Invalid sections are ignored.
- **Job**: busybox crond runs `orbo-wifischedule tick` once a minute (line added by `uci-defaults/90-orbo`, removed by `apk del orbo`); it exits at once without a schedule. It sets or clears `disabled` on the network's access points, never on a radio or another kind of interface, so a mesh link keeps working; a network with a WDS access point is never turned off.
- **Safe apply** (`router/lib/orbo/unattended.uc`): `Wi-Fi schedule: <name> off`, 60 s rollback, kept once the health checks pass; when undone, tried again after 10 minutes. `apply` gets `routine: true`, so no copy of `/etc/config` goes into the backup history. While any change (Orbo's or LuCI's) waits for Keep the job does nothing and comes back the next minute. Changes only staged are not touched.
- **Whose decision**: `/etc/orbo/wifischedule.json` holds `off` (the access points the schedule turned off, written before the change) and `skip` (kept on until). Only those in `off` are turned on again: a network turned off by hand stays off. One turned on by hand during its off time stays on until that ends.
- **Guest access** (#359): a network with a running pass (`pass`) is not turned off, the schedule applies again when it ends. A guest Wi-Fi turned off by an expired pass (`stays_off`) is not turned on.
- **Clock**: `/etc/hotplug.d/ntp/90-orbo-clock` creates `/var/run/orbo/clock` when NTP sets the time (dnsmasq's `/var/state/dnsmasqsec` counts too). Without it nothing is turned off, and what is off by schedule is turned on 3 minutes after the start. A router without NTP therefore never follows its schedules; `status` says so.
- **Access points** that follow this router (#354) receive the network as off, then on, with their next request. An access point's or a satellite's own schedules are ignored.
- **Removal**: `apk del orbo` first turns on what the schedules turned off (`orbo-wifischedule release`).

Unit tests: `router/tests/unit/wifischedule.test.uc`; QEMU: `router/tests/wifischedule.uc` (the real rpcd and safe apply; no radio there).
<!-- /wi-fi schedules (#360) -->

<!-- lights (#400) -->
## `orbo.leds` (the device's own lights, #400)

Files `router/ucode/orbo-leds.uc`, logic in `router/lib/orbo/leds.uc`, the job `router/libexec/orbo-leds` (installed as `/usr/libexec/orbo-leds`, the only writer of `/sys/class/leds`), `router/init.d/orbo-leds`. Backend namespace `leds`.

| Method | Arguments | Result |
| --- | --- | --- |
| `status` | | `LedsStatus`: `count` (LEDs Orbo can drive; 0: the UI shows nothing), `mode` (`on`, `off`, `schedule`), `start`, `stop`, `clock` (NTP has set it since the start), `due` (they should be off now), `dark` (they were turned off), `lit` (names of those that still report being lit while `dark`, 64 at most), `blink` (seconds left), `system_off` (OpenWrt's `system.@system[0].leds_off`). |
| `set` | `mode`, `start`, `stop` (`HH:MM`, used with `schedule`) | `LedsStatus`. Saves `orbo.leds` directly (not a network change: no safe apply) and starts the job. `invalid` with `fields` `mode`, `start`, `stop` `bad-value` (also for equal hours); `not-found` without a LED, except for `on`. |
| `blink` | `stop?: boolean` | `LedsStatus` with the expected `blink`. Every LED, one flash per second (kernel trigger `timer`) for 60 s, then what they should be. `stop: true` ends it. `not-found` without a LED. |

- **Which LEDs**: every entry of `/sys/class/leds` but keyboard and laptop LEDs (`input*::*`, `*::mute`…) and SD host LEDs (`mmc*::`). Lights wired to a switch chip or a PHY without a kernel driver are not there, which is the case for most port lights of managed switches: nothing can turn those off. Some that are there ignore what is written; `lit` has those that report it, others cannot be detected.
- **Back to normal**: before the first change, the trigger of each LED, its options, brightness and colour go to `/var/run/orbo/leds.json` (RAM), and come back from there. Then `/etc/init.d/led start` applies the `led` sections of `/etc/config/system`, which Orbo never writes. A LED that something else lights meanwhile (LuCI, a Wi-Fi restart) is turned off again within a minute, and its new state is the one that comes back.
- **Restart, crash**: after a restart the kernel and OpenWrt set the LEDs up from scratch and the RAM file is gone, so a blink leaves no trace; `init.d/orbo-leds` (after `led`) turns them off again when they should be. A job that dies is finished by cron.
- **Cron**: `[ ! -e /var/run/orbo/leds.json ] || /usr/libexec/orbo-leds tick`, once a minute: the file is there only while the lights are off, have hours, or blink.
- **Schedule**: every day from `start` to `stop`, router time; a stop before the start is the next day. Without a clock set by NTP since the start (`/var/run/orbo/clock`, as for `orbo.wifischedule`) the lights stay on: a restart at night leaves them on until NTP answers, up to a minute more.
- **Removal**: `apk del orbo` first puts the lights back (`orbo-leds release`).

Unit tests: `router/tests/unit/leds.test.uc` (a fake LED class); QEMU: `router/tests/leds.uc` (real rpcd, cron line and init script; the image has no LED, so plain files stand in).
<!-- /lights (#400) -->

<!-- PoE (#402) -->
## `orbo.poe` (Power over Ethernet, #402)

Files `router/ucode/orbo-poe.uc`, logic in `router/lib/orbo/poe.uc`, the job `router/libexec/orbo-poe` (installed as `/usr/libexec/orbo-poe`). Backend namespace `poe`. UI: the ports card of LAN & VLANs.

| Method | Arguments | Result |
| --- | --- | --- |
| `status` | | `PoeStatus`: `available` (false without PoE hardware: the UI shows nothing), `ports` by device name: `enabled` (config, with what the session staged), `state` (`off`, `searching`, `requesting`, `on`, `fault`, `unknown`), `watts` (missing while `unknown`), `restarting`; `used` (W, all ports; missing until the controller answered), `budget` (W; missing when unknown). |
| `setPort` | `port`, `enabled`, `force?: boolean` | `ApplyStatus`. Stages `poe.<port section>.enable` through `orbo.apply` (safe apply: a rollback gives the power back). |
| `restart` | `port`, `force?: boolean` | `PoeStatus` with `restarting` on the port. Cuts the power for about ten seconds, in the background. `conflict` while the port restarts; `invalid` `port` `off` when its config gives no power. |

Without `force`, cutting power answers `invalid` with `fields.port`: `request-port` (the caller's connection comes through this port, also behind an access point on it), `uplink-port` (the main router is behind it), `unchecked` (neither is known on any port). Turning on never needs it. An unknown port is `not-found`.

**Where it comes from.** ubus `poe`, the object of OpenWrt's [realtek-poe](https://github.com/Hurricos/realtek-poe) (packages feed, part of the images of the Realtek switches with PoE). Read in its sources at 1.3.2:

- `poe info`: `firmware` (`v0.0` until the controller answered), `mcu`, `budget`, `consumption`, `ports.<device>`: `priority`, `mode`, `status` (`Disabled`, `Searching`, `Requesting power`, `Delivering power`, `Fault`, `Other fault`, `unknown`), `consumption` (left out at 0). Asked from the controller every 2 s; when it stops answering, the last values stay.
- `budget` is what `/etc/config/poe` says (`global.budget`, written from the board's description on the first start), not a measurement. Without that option the daemon answers 31 or 65 of its own: Orbo then leaves `budget` out.
- `poe manage { port, enable }`: power on or off at once, not saved. Ignored without an error for a port whose config says off; up to 1.3.1 a success answers ubus status 12. So the status is ignored, and `poe info` says whether it worked.
- `poe reload`: reads the `port` sections again and sends them to every port, without a restart of the daemon. Its init script calls it on each change of `/etc/config/poe`, which is how a safe apply and its rollback reach the ports.

`poemgr` (UniFi Flex, Plasma Cloud) has no ubus object: not supported.

**A restart always ends with the power on.** `restart` only uses `poe manage`: the config still says on, so a restart of the device or of the daemon, or any `poe reload`, turns the port on too. Before the cut, `orbo.poe` writes `/var/run/orbo/poe/<port>` (RAM) with the time from which others may step in; if it cannot, nothing is cut. The job cuts, waits, turns on, and removes the file only once `poe info` says that the port is on again; after two tries it uses `poe reload`. The browser plays no part. If the job dies, cron (`[ ! -e /var/run/orbo/poe ] || /usr/libexec/orbo-poe tick`, once a minute) turns the port on within about a minute and a half, and goes on until it is. When the controller never confirmed the cut, a later "on" proves nothing: cron then repeats the command for ten minutes. `apk del orbo` turns the ports on first (`orbo-poe release`).

Unit tests: `router/tests/unit/poe.test.uc` (a stand-in for the daemon; the job killed at every second, the controller hanging, the daemon restarting); QEMU: `router/tests/poe.uc` (the real rpcd, safe apply, procd trigger and cron, with a stand-in for the daemon). No test on real PoE hardware yet.
<!-- /PoE (#402) -->

<!-- connection check (#357) -->
## `orbo.check` ("Why isn't it working?", #357)

Files `router/ucode/orbo-check.uc`, pure logic in `router/lib/orbo/check.uc`, one-shot runner `router/libexec/orbo-check` (installed as `/usr/libexec/orbo-check`). Backend namespace `check`. Runs only when asked: no cron line. `start` and `tool` launch the runner in the background and answer at once; the screen polls `status`.

| Method | Arguments | Result |
| --- | --- | --- |
| `status` | | `CheckStatus` `{ running, started?, finished?, line?, steps: CheckStep[], verdict?, down?, host?, tool? }`: the last check (RAM, `/tmp/orbo/check`), or the one running with the steps done so far. `tool`: `{ kind, host, started, running, output }`, at most 8 KB of output. |
| `start` | | `CheckStatus`. Runs the check; one already running is joined. |
| `tool` | `kind: "ping" \| "trace" \| "dns"`, `host` | `CheckStatus`. `ping -c 5`, `traceroute -n` (20 hops) or `nslookup` through the router's own DNS, all time-limited. `invalid` with `fields`: `kind` `bad-value`, `host` `required` / `bad-value` (a host name, IPv4 or IPv6 address; never an option), `conflict` while another one runs. |

`start` and `tool` are in the ACL's write scope: a read-only account cannot run them.

- **Line**: the uplink in use (`orbo.wan status`); on a satellite or an access point, its link to the main router (`network.satellite`).
- **Steps**, each `ok`, `warn`, `fail` or `skip`: `link` (the uplink is up, else the carrier of its port), `address`, `gateway` (3 pings), `internet` (3 pings to the targets of `orbo.quality`, by default 1.1.1.1 then 9.9.9.9), `dns` (the host of the sign-in check's URL through `127.0.0.1`; when that fails, asked to 1.1.1.1 directly: `direct`), `web` (that URL, by default `http://cp.cloudflare.com/generate_204`: an empty answer is the Internet, a page is a sign-in page: `portal`). It stops at a `link` or `address` that fails. A gateway or target that ignores pings is a `warn` when what comes after works.
- **Verdict**: `none` (no uplink), `cable`, `wifi`, `pppoe`, `address`, `gateway`, `internet`, `dns-router` (a public resolver answers, not the router's), `dns`, `portal`, `web`, `backup` (works, with the lines in `down` out), `ok`.
- **One device**: the device page needs no method. `ui/src/routes/clients/diagnose.ts` reads `orbo.clients`, `orbo.parental` and `orbo.wifi quality`: blocked, waiting for approval, paused, offline, no address, a self-assigned address, weak Wi-Fi, a very low limit, or a pause in the next half hour. Nothing is sent to the device.

Tests: `router/tests/unit/check.test.uc`, QEMU `router/tests/check.uc`.
<!-- /connection check (#357) -->

<!-- accounts (#257) -->
## `orbo.accounts` (accounts shared with LuCI, #257)

File `router/ucode/orbo-accounts.uc`, pure logic (roles, SHA-256 crypt) in `router/lib/orbo/accounts.uc`. Written directly to `/etc/config/rpcd` (not network configuration, no safe apply); rpcd reads its `login` sections at every sign-in, so nothing is reloaded. Every method answers `{ accounts: Account[] }`, the `login` sections in file order (the first of a duplicated name only).

| Method | Arguments | Result |
| --- | --- | --- |
| `list` | | `{ accounts }`. `Account`: `username`, `role` (`admin` = `read '*'` + `write '*'`; `readonly` = `read '*'`, no `write`; `family` = `read 'orbo-family'` + `write 'orbo-family'` (#263); `custom` = anything else, e.g. set up by hand), `root` (the `root` section), `password` (`shadow` for `$p$<user>`, `hash` for a crypt hash, `none` when rpcd would let anyone in), `read`, `write` (the ACL group patterns, without those of two-step sign-in), `twostep` (#395). Never the password or its hash. |
| `add` | `username` (`[A-Za-z0-9_][A-Za-z0-9_.-]{0,31}`), `password` (10–256 characters, no line break), `role` (`admin` \| `readonly` \| `family`) | `{ accounts }`. A new section `login_<name>` with `password` = `$5$rounds=1000$<salt>$…` (SHA-256 crypt, computed in ucode with 12 bytes of `/dev/urandom`; musl's `crypt()`, which rpcd calls, checks it). `invalid` with `username`: `required`, `bad-name`, `exists`; `password`: as `orbo.admin setPassword`; `role`: `required`, `bad-value`. |
| `update` | `username`, `role?`, `password?` (at least one) | `{ accounts }`. A role replaces the `read`/`write` lists (also of a `custom` account); a password replaces the hash (a `$p$<user>` account gets its own hash; `/etc/shadow` is not touched). `invalid` with `username`: `not-found`, `not-allowed` (root); `role`: `bad-value`, `required` (nothing to change), `last-admin`. |
| `remove` | `username` | `{ accounts }`. Deletes the section. `invalid` with `username`: `not-found`, `not-allowed` (root), `last-admin`. |

- **root is never written** here (two-step sign-in, #395, adds its entries to the lists): its section stays as OpenWrt ships it (`$p$root`, `read '*'`, `write '*'`); its password is `orbo.admin setPassword` (`passwd root`).
- **The last admin stays**: an admin (with a password) cannot be removed or made read-only when no other admin would be left. The UI also refuses removing or demoting the account you are signed in with.
- **Sessions follow the change**: rpcd gives a session its rights at sign-in and keeps them until it expires, so `remove` and a role change end the account's open sessions (`session list`, then `session destroy` for each with that `username`, Orbo's and LuCI's alike; asynchronous, just after the reply). A new password alone keeps them, like `passwd`.
- **Read-only is rpcd's**: `read '*'` grants the read part of every ACL group (Orbo's `orbo` and every `luci-*` group), no write part. uhttpd-mod-ubus answers any other call with JSON-RPC `-32002` (Access denied), on Orbo's 8888/8889 and LuCI's port 80 alike; LuCI shows its pages read-only. Like a read-only LuCI user, such an account can read every UCI config Orbo or LuCI can (Wi-Fi keys included).
- **The UI follows the session** (`session.acl`): without the `orbo` group's `write` (access-group scope), every switch and every primary or danger button is disabled (they all change the router), a banner says the account is read-only, and Settings › Accounts hides Add, Edit and Remove (`orbo.accounts add` not granted). An account without the `orbo` group's `read` (made for LuCI only) is signed out at once with a message.
- **Family is an ACL group** (#263): `orbo-family` in `router/acl/orbo.json` grants `session access`/`destroy`, `system board`, `orbo.parental status` (read) and `orbo.parental pauseGroup`/`resumeGroup` (write), and nothing else: no `uci`, no `orbo.apply`, no `luci-*` group. A family account signs in to LuCI too (same rpcd login) and gets `-32002` for everything there. Orbo shows such a session only the groups with their Pause / Resume buttons (and Sign out); any other address says it is not available for this account. Admins (`write '*'`) and read-only accounts (`read '*'`) match the group too.

<!-- /accounts (#257) -->

<!-- two-step sign-in (#395) -->
## `orbo.twostep` (two-step sign-in, #395)

Files `router/ucode/orbo-twostep.uc`, pure logic (TOTP, recovery codes) in `router/lib/orbo/twostep.uc`, the gate in `router/lib/orbo/accounts.uc`, `router/libexec/orbo-twostep` (the way back over SSH), `router/upgrade/orbo-twostep.sh`. A code from an authenticator app (RFC 6238: SHA-1, 6 digits, 30 s) after the password. Every method acts on the account of the calling session, which rpcd names, never the caller.

| Method | Arguments | Result |
| --- | --- | --- |
| `challenge` | | `TwoStepChallenge`: `username`, `required` (this session still needs a code), `clock` (a time server set the router's clock since it started), `wait` (seconds before the next app code is looked at). ACL group `orbo-twostep`. |
| `verify` | `code` (6 digits, or a recovery code; spaces, `-` and case ignored), `time` (the browser's Unix time) | `{ ok, codes_left }`; rpcd now gives this session the account's Orbo rights. ACL group `orbo-twostep`. |
| `status` | | `TwoStepStatus`: `username`, `on`, `since`, `codes_left`, `clock`, `available` (false when the account's lists already name `!orbo`, `!orbo-family` or `orbo-twostep`, by hand) |
| `start` | | `{ secret, uri }` (base32, `otpauth://` address for the QR code). Kept 15 minutes in memory; nothing changes yet. `conflict` when it is on or not available. |
| `confirm` | `code`, `time` | `{ codes, status }`: turned on. `codes`: 10 recovery codes, sent this once. Ends the account's other sessions, LuCI's included. `conflict`: start again. |
| `disable` | `code`, `time` | `TwoStepStatus`, off |
| `newCodes` | `code`, `time` | `{ codes, status }`; the old recovery codes stop working |
| `reset` | `username` | `{ ok }`: off for **another** account, for an admin (write scope). `invalid` with `username`: `not-allowed` for one's own. |

A refused code is `invalid` with `fields.code`: `required`, `bad-value`, `bad-code`, `used`, `wait`; `fields.wait` is the seconds to wait, `fields.clock` is `unset` when the router's clock may be the reason.

- **rpcd enforces it.** An account with two-step sign-in gets `!orbo` and `!orbo-family` in the `read` and `write` lists of its `login` section, and `orbo-twostep` in `read` (root's section too: the one case where Orbo writes it). rpcd checks negations first, so `session login` with the password alone gives a session without any of Orbo's groups, and uhttpd answers `-32002` to every Orbo call but `challenge` and `verify`, whichever port or program asks. `verify` then gives that session, and no other, the groups with `session grant`. Neither LuCI's files nor its ACLs are touched.
- **What it does not protect.** The password alone still opens LuCI and SSH, with all their rights, and LuCI's own ubus calls answer such a session on Orbo's port too. That is enough to change the router and to turn two-step sign-in off. It protects what goes through Orbo, no more; it is worth most where LuCI is not installed and SSH takes keys only. Settings and the setup dialog say so.
- **Session reuse.** While a change waits for Keep, rpcd's `session login` hands the session that applied it to the next sign-in with the same `username`. A checked session therefore loses `username` from its session data and carries `orbo_twostep` instead. Consequence: with two-step sign-in, signing in again during the 60 seconds opens a new session that cannot press Keep; the page that applied it can, and so can the reconnect link (#237).
- **rpcd reload** (every package install): sessions stay, rights are worked out again from `username`. The plugin gives the groups back to the sessions that carry `orbo_twostep` when it loads. A restart of rpcd or of the router ends every session, as before.
- **Codes**: one step before and after is accepted; a code, or an older one, is never accepted twice (`last` is written at each sign-in, the only flash write). After 5 wrong app codes in a row the account waits 30 s, doubling to 15 minutes, whatever the session; in memory, a restart forgets it. Recovery codes (50 random bits, single use, kept as salted SHA-256) never wait, so someone who knows the password cannot keep the owner out by typing wrong codes.
- **Wrong clock**: the router's clock decides. Only while no time server has set it since the start (the files `orbo.guestpass` uses), the browser's `time` is tried too. That gives no better odds of guessing; somebody who saw a code that was never used could use it later on a router kept from NTP. Codes at or before the last used step stay refused.
- **Where the secrets are**: `/etc/orbo/twostep.json`, 0600, never in UCI or a reply (but `start`). sysupgrade keeps `/etc/orbo/` in an upgrade; `/lib/upgrade/orbo-twostep.sh` takes this file out of every backup file (`sysupgrade -b`: Orbo's, its remote copies, LuCI's).
- **The file decides**: when rpcd starts, the lists follow it. A restored older `/etc/config/rpcd` is gated again; a backup restored on another router, or after a factory reset, has no secret, so the password alone works and two-step sign-in must be turned on again. A damaged file changes nothing (codes are refused, the SSH command repairs it).
- **Never a lockout**: `/usr/libexec/orbo-twostep off [user]` over SSH, or LuCI. `apk del orbo` puts the lists back (`release`) and keeps the secrets for a reinstall. An Orbo older than 1.8 does not know the lists: turn it off before going back to one.
- Family accounts cannot use it: they can only pause groups.

Tests: `router/tests/unit/twostep.test.uc`, `ui/src/api/acl.test.ts` (every group is behind the code), QEMU `router/tests/twostep.uc` and `tests/integration/run.sh` (over HTTP on both ports).
<!-- /two-step sign-in (#395) -->

<!-- home assistant (#258) -->
## `orbo.homeassistant` (Home Assistant over MQTT, #258)

File `router/ucode/orbo-homeassistant.uc`, runner `router/libexec/orbo-homeassistant` (installed as `/usr/libexec/orbo-homeassistant`), init script `router/init.d/orbo-homeassistant`, hotplug hooks `router/hotplug/{iface,dhcp}/95-orbo-homeassistant`, pure logic in `router/lib/orbo/homeassistant.uc`. UI: Settings › Integrations (`#/integrations`). Types `HomeAssistantStatus`, `HomeAssistantSettings`, `HomeAssistantInput`, `HomeAssistantTest`.

| Method | Arguments | Result |
| --- | --- | --- |
| `status` | | `HomeAssistantStatus`: `settings` (`enabled`, `host`, `port`, `username`, `tls`, `tls_insecure`, `prefix`, `interval` 30 \| 60, `trackers` `named` \| `all` \| `none`, `commands`, `node_id`), `password_set`, `ca_set` (never the password or the certificate), `client` (`nossl`, `ssl` or null: the installed mosquitto client), `listening` (the commands listener runs), `topics` (once `node_id` is set), `last` (`{ at, ok, published?, error?, message? }`: the last publish). |
| `configure` | `HomeAssistantInput`: any setting; `password?` (absent keeps it, `""` removes it; at most 256 characters, no control character), `ca?` (PEM, at most 16 KB; `""` removes it), `forget?` (with `enabled: false`) | `HomeAssistantStatus`. Writes `orbo.homeassistant` and commits `/etc/config/orbo` directly (not network configuration: no safe apply); the password goes to `/etc/orbo/homeassistant.secret`, the CA to `/etc/orbo/homeassistant-ca.pem` (both 0600, root only, kept on sysupgrade). The first save sets `node_id` (`orbo_` + the LAN bridge's MAC). Then restarts the listener (`/etc/init.d/orbo-homeassistant restart`: an instance only with `enabled` and `commands`) and, in the background, publishes with discovery (on), availability `offline` (turned off) or clears the retained discovery, state and availability (`forget`). `invalid` with `fields`: `host` (`required` when enabled, `bad-value`), `port` (`out-of-range`), `username` / `password` (`bad-value`, `too-long`), `prefix`, `interval`, `trackers`, `ca` (`bad-value`), `tls` (`needs-ssl`: TLS with only the client without TLS). Nothing is saved on error. |
| `test` | the same fields as `configure` (stored values for what is absent, the stored password unless one is given) | `HomeAssistantTest`: `{ ok }`, or `{ ok: false, error, message? }` with `error` `not-installed`, `needs-ssl`, `auth`, `tls`, `dns`, `refused`, `unreachable`, `timeout` (8 s) or `unknown` and mosquitto_pub's first line. Publishes one message `test` (not retained) to `orbo/<node_id>/test`. Saves nothing. `invalid` as `configure` (`host: required` without a broker). |

**Design.** MQTT discovery so Home Assistant finds everything without a custom component (Settings › Devices › MQTT shows the router as one device). The router talks only to the broker the user entered: no other outbound connection, nothing until the integration is turned on. The MQTT client is the optional feature `mqtt` (`mosquitto-client-nossl`, about 100 KB with libmosquitto; `mosquitto-client-ssl` counts too) or `mqtt_tls` for TLS (`mosquitto-client-ssl`, which needs libopenssl, about 1.5 MB more; its install asks apk to drop the plain build, `!mosquitto-client-nossl`, since both own `/usr/bin/mosquitto_pub`). Both go through the install card with the storage check (#210).

**Topics** (`<base>` = `orbo/<node_id>`, discovery prefix `homeassistant` by default):

| Topic | Retained | Payload |
| --- | --- | --- |
| `<prefix>/device/<node_id>/config` | yes | Device discovery (Home Assistant 2024.12 or later): `dev` (name = the router's host name, model, OpenWrt release, `cu` = Orbo's address), `o` (Orbo and its version), `cmps` (every entity), shared `state_topic`, `availability_topic`, `qos: 1`. Sent when it changes, at least every 15 minutes (a broker without persistence forgets it), and when Home Assistant says `online` on `<prefix>/status` (commands on). |
| `<base>/status` | yes | `online` / `offline` (turned off, restart; with commands on also the listener's MQTT will when its connection drops). |
| `<base>/state` | yes | One JSON object with every value (below), each run. |
| `<base>/cmd/wifi/<section>`, `<base>/cmd/pause/<mac12>`, `<base>/cmd/group/<id>` | no | `ON` / `OFF` (commands on). |
| `<base>/cmd/reboot` | no | `PRESS` (commands on). |
| `<base>/test` | no | `test` (`test` method). |

**Entities.** Sensors expire after three intervals (unavailable when the router stops sending): `binary_sensor` Internet (connectivity: an uplink up, and online for mwan3), `sensor` Download speed / Upload speed (Mbit/s, WAN throughput over the last full minute, `orbo.traffic summary`), Connected devices (online clients, `orbo.clients list`), Latency, Jitter (ms) and Packet loss (%) (the newest sample of the uplink in use, #254; unknown when connection quality is off or the sample is older than 3 minutes), Last boot (timestamp, diagnostic: rather than an uptime that changes every minute), WAN IPv4 (diagnostic). `device_tracker` per tracked device (`source_type: router`, `home` / `not_home`, attributes name, mac, ip, network, connection, ssid): `trackers` `named` (default: devices named in Orbo or with a fixed IP), `all` (every listed device, 200 at most) or `none`. With `commands`: a `switch` per Wi-Fi network as the Wi-Fi screen groups them (network + SSID, every band; the guest network's is "Guest Wi-Fi …"), a `switch` "Pause <device>" per tracked device and "Pause <group>" per parental group, and a `button` Restart. A component that goes away (commands turned off, a device no longer tracked) is sent once with only its platform, which makes Home Assistant remove it.

State message:

```json
{
  "internet": "ON", "wan_ip": "203.0.113.7", "down": 10, "up": 1, "clients": 24,
  "last_boot": "2026-11-22T11:20:00+00:00", "latency": 12.5, "jitter": 1.5, "loss": 0,
  "home": { "3c22fb9011ae": { "name": "Kids iPad", "mac": "3C:22:FB:90:11:AE", "ip": "192.168.1.57", "network": "lan", "connection": "wifi", "ssid": "Home" } },
  "wifi": { "default_radio0": "ON", "guest_radio1": "OFF" }, "paused": { "aabbcc000001": "ON" }, "groups": { "kids": "OFF" }
}
```

(`wifi`, `paused`, `groups` only with commands on.)

**Publishing (no daemon).** busybox crond runs `orbo-homeassistant tick` once a minute (line added by `uci-defaults/90-orbo`, never twice, removed by `apk del orbo`); it exits at once while the integration is off; with `interval 30` it publishes twice, 30 s apart. The hotplug hooks run `orbo-homeassistant event` detached on `ifup`, `ifdown`, mwan3's `connected` / `disconnected` and new or released DHCP leases (`add`, `del`): one publish 3 s later, at most one every 5 s. Each run reads `orbo.wan status`, `orbo.traffic summary`, `orbo.clients list`, `system info` / `board` (and with commands `orbo.parental status` and the `wireless` config) over ubus, plus `/tmp/orbo/quality/ring.json`. One `mosquitto_pub -q 1` per message (discovery when needed, then state), each stopped after 10 s (mosquitto_pub has no connect timeout of its own). The broker, user name and password are in an options file (`/var/run/orbo/homeassistant/mosquitto_pub`, 0600) that the mosquitto clients read from `$XDG_CONFIG_HOME`: the password is never on a command line (`ps`). The last result is kept in `/var/run/orbo/homeassistant/last.json` for the screen.

**Commands: the one exception to "no daemon", opt-in.** MQTT cannot fetch a command later on demand (a cron job polling a persistent session would answer a switch up to a minute late), so receiving Home Assistant's switches and button needs a connection that stays open. Commands are off by default (state only); turning on "Allow control from Home Assistant" makes procd run `/usr/libexec/orbo-homeassistant listen` (`mosquitto_sub -v -q 1 -R` on `<base>/cmd/#` and `<prefix>/status`, with an MQTT will `offline` on `<base>/status`; one ucode process reads its lines; respawned 15 s after it ends, e.g. when the broker restarts). No instance exists while either switch is off. `-R` ignores retained messages, so a stale command is never replayed.

**Commands go through safe apply.** Each network change (Wi-Fi on/off, pause/resume) gets its own rpcd session (`session create`, `session grant` on the one config it changes: `wireless` or `orbo_parental`), is staged (`orbo.apply stage` with label `Home Assistant: Wi-Fi Home off`, or `orbo.parental pause` / `resume` with `label: "Home Assistant: pause …"`), applied with the 60 s rollback (`orbo.apply apply`) and then polled (`orbo.apply status`, which runs the health checks every 2 s). **Auto-keep decision**: nobody is in front of a browser to press Keep, so the listener presses it itself, but only once no health check is pending or failing (5 s at least) and a fresh `mosquitto_pub` to the broker succeeds after the change: the same proof as a browser that can still press Keep (the controller still reaches the router). If the broker stops answering (say, the Wi-Fi network carrying Home Assistant was turned off) or a check fails, it is never kept: the listener reverts 5 s before the deadline, or rpcd's own timer does. A change set already waiting for confirmation (someone applying in the UI or LuCI) makes the command fail (`conflict`), nothing changes, and the switch falls back at the next state. Restart (`system reboot`) is not a configuration change: availability goes `offline`, then the router restarts. The session is destroyed afterwards. Apply, keep and rollback appear in the event log with the label.

**Security.** Whoever can publish to `<base>/cmd/#` on the broker can use these controls: give the router's broker user its own credentials and an ACL (`orbo/#`, `homeassistant/#`). TLS checks the broker's certificate against the system CA bundle or the pasted CA, and its host name unless `tls_insecure` (for a certificate issued to a name while the router uses an address). Nothing listens on the router: the listener is an outgoing client connection.

**The other way: Home Assistant's OpenWrt (ubus) integration.** Without a broker, Home Assistant's built-in `ubus` device tracker asks the router who is connected (presence only, no sensors or switches). Create a dedicated read-only account in Settings › Accounts (#257, e.g. `homeassistant`; read-only = rpcd `read '*'`, it can change nothing and removing it cuts it off at once) and point it at Orbo's own port:

```yaml
device_tracker:
  - platform: ubus
    host: 192.168.1.1:8888
    username: homeassistant
    password: !secret orbo_password
```

It calls `session login`, then `hostapd.*` `get_clients` and the DHCP leases (`file read` / `luci-rpc` depending on its `dhcp_software`); the read-only role grants the read part of every installed ACL group. Untested in CI (needs Home Assistant).

Unit tests: `router/tests/unit/homeassistant.test.uc` (settings, options file, error classification, state, discovery, removed components, command topics, the keep verdict, the plugin, the runner with a fake broker and a fake safe apply). In the VM, `router/tests/homeassistant.uc` installs the mosquitto broker and client when the feed answers, and checks test, configure, the retained discovery and state, a pause command through the listener with safe apply, forget, and removes them again.
<!-- /home assistant (#258) -->

## `orbo.history` (change history, #399)

File `router/ucode/orbo-history.uc`, pure logic in `router/lib/orbo/history.uc`; the recording itself is in `router/ucode/orbo-apply.uc`. Types: the "change history (#399)" block of `types.ts`. No daemon.

- **What is recorded**: change sets that were **kept** (`keep`, or `reconnect` with `keep`). Reverted and rolled back ones leave nothing, and neither do `routine` ones (Wi-Fi schedules, twice a day). `apply` reads the committed values just before `uci apply`; once it has answered, the net changes (secrets already left out) wait in RAM (`/var/run/orbo/history.json`, 0600); once `keep` has answered they become one line on flash. Every step catches its own errors: the history can never make an apply fail, and nobody waits for it.
- **Who**: the user name rpcd keeps with the session that applied. A session without one belongs to a script (Home Assistant, Wi-Fi sync, channel plan): `source: "automatic"`. When rpcd does not say, there is no name.
- **Where**: `/etc/orbo/history.log` (0600, kept by firmware upgrades like the rest of `/etc/orbo`), appended once per kept change set. At most 32 KiB and 60 entries: past that it is rewritten once with the newest 20 KiB. An entry is at most 6 KiB; a bigger change set (a restored backup) keeps the names of its first changes without values (`truncated`).
- **Secrets**: values are stored only for options known to be harmless (`SAFE` in `history.uc`). Any other option, unknown ones included, is stored as "changed" and reads `(hidden)`; an unknown on/off value is shown unless its name looks like a credential. Addresses with a user name or a query, and DNS-over-HTTPS addresses with an account in the path, are hidden too. When adding an option to Orbo that is not secret, add it to `SAFE`, or its changes cannot be undone.
- **Outside Orbo**: with each line go the checksums (`md5sum`) of the config files Orbo manages, as they were at `keep`. When a file differs later and no change set is waiting, something else wrote it: LuCI, the command line, a package, an update, or a restart before a change was confirmed. That is all that is known, so the entry has the files and a time (the newest file's, when it makes sense) and never an author. `orbo` and `orbo_parental` are not watched (Orbo writes them itself), nor are configs outside the ACL's list. `list` notices it without writing; it is stored with the next kept change. `orbo.backup compare` tells what differs from an earlier copy.
- **Undo** puts back the earlier values of a whole entry. It is staged through `orbo.apply stage` in the caller's session, then reviewed, applied and kept like any change (and recorded as one). Anonymous sections, whose libuci name changes with their content, are found again by name, MAC address or device and VLAN, or by being the only one of their type; removed sections come back at their place. When an entry is put back, by its undo or by hand, both cancel out: earlier entries can be undone again, and undoing the undo brings the change back.
- **Who may see it**: every account with the `orbo` ACL group (admin and read-only, who can read the configuration anyway); `undo` needs write access. Family accounts have neither.

| Method | Arguments | Result |
| --- | --- | --- |
| `list` | `before?: number` (an entry's `id`; default from the newest), `limit?: number` (1–60, default 20) | `HistoryPage` `{ entries: HistoryEntry[], more }`, newest first. An entry: `id`, `time`, `source` (`orbo`, `automatic`, `outside`), `user?`, `labels`, `count`, `changes: HistoryChange[]`, `truncated?`, `configs` (outside only), `backup?` (id of the `orbo.backup` copy taken just before, while it still exists) and `undo: { possible, reason?, by? }`. The outside change noticed just now has `id: 0`. |
| `undo` | `id: number`, `label?: string` (≤ 120) | `ApplyStatus` (`staged`). `conflict` while a change set is waiting for confirmation, and with `fields: { changes: "pending" }` when the session has other staged changes (an undo stands alone). `not-found` for an unknown id. `invalid` with `fields: { id: <reason> }` when it cannot be undone. |

Reasons: `undone` (already put back, `by` that entry), `changed` (something changed the same settings later: `by` the entry, or absent when it was not one of ours), `hidden` (an earlier value was not kept because it may be secret), `gone` (the section is not there any more or cannot be told from another), `order` (a new order of rules; the earlier one is not kept), `too-large`, `outside`.

## Mock backend (demo build, e2e)

`ui/src/mock/` implements the same `Backend` in the browser with the demo home from the design boards. Sign in as `root` with any non-empty password except `wrong`, or as the read-only `viewer` with `harbor-view-7319` (accounts, #257: a read-only session gets `permission-denied`, code -32002, for every write of the ACL, like rpcd), or as the family account `family` with `harbor-kids-7319` (#263: every call outside the `orbo-family` group is refused). Two-step sign-in (#395) takes any 6 digits as the app's code, except `000000` and the last one used. Safe apply is simulated as above, following `router/ucode/orbo-apply.uc`: checks are `pending` for 5 s then `ok`; a failing check stays `pending` for its grace period, then `fail`, shows `rolling-back` for 3 s and ends with `reason: "check:<id>"`; the countdown rolls back at 0 (`reason: "timeout"`). After a revert or rollback the changes are `staged` again with their labels, and `last` stays until the next change set ends. Keep and revert answer `conflict` when nothing is waiting or the apply belongs to another session. State lives in `sessionStorage` only. The demo build exposes `window.__orboDemo` (`reset`, `expireSession`, `failNextApply(check)`, `downBeforeApply(...checks)`, `applyFromOtherSession(changes?, timeout?)`, `fastForward(seconds)`, `firstRun()`: no root password, not configured; `meshScenario()` (#250): the demo home has no mesh nodes, this installs the mesh Wi-Fi package, hosts the backhaul on 5 GHz and links two satellites, one through the other) for e2e tests. The v0.2 wizard plugins are simulated in `ui/src/mock/wizard.ts`: `defaults` reads the demo home back as a plan that stages nothing, `stage` turns a plan into ops on the demo config, ports 1–6 are `wan`, `lan1`…`lan5` with port 3 as the request port, and `restore` accepts any gzip data and stages the demo identity.
