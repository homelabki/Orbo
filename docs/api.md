# API contracts

The UI talks to the router only through `POST /ubus` (JSON-RPC 2.0, uhttpd-mod-ubus) on the Orbo uhttpd instance. Every call is listed here. TypeScript types live in [`ui/src/api/types.ts`](../ui/src/api/types.ts), the `Backend` interface in [`ui/src/api/contract.ts`](../ui/src/api/contract.ts).

Rules:

- Screens use `backend` from `$api`, never raw ubus calls.
- Every method resolves to `Result<T>`: `{ ok: true, data }` or `{ ok: false, error: { kind, message, call, code, fields } }`. `kind` is one of `session-expired`, `permission-denied`, `not-found`, `invalid`, `conflict`, `timeout`, `network`, `unknown`.
- Orbo plugins report errors as a non-zero ubus status **with a body** `{ "error": { "kind", "message", "fields"? } }`: `invalid` → status 2, `permission-denied` → 6, `not-found` → 4, `timeout` → 7, `conflict` and `unknown` → 9. The client (`ui/src/api/rpc.ts`) takes `kind`, `message` and `fields` from the body and falls back to the status code for plain rpcd errors. Field paths name the argument, e.g. `ops.2.section`; values are i18n key suffixes (`required`, `bad-name`, `bad-value`, `not-allowed`, `not-found`, `exists`, `too-many`, `too-long`, `unknown-op`, `rejected`, `out-of-range`, `none`).
- `session-expired` (JSON-RPC `-32002` with a session) clears the session and fires `backend.session.onExpired` handlers.
- uhttpd-mod-ubus adds `ubus_rpc_session` to the arguments of every call, so `orbo.*` plugins know the caller's session and can call `uci` on its behalf.
- Adding a method: extend `contract.ts` and `types.ts`, list it here, implement it in both backends, and add the narrowest ACL entry to `router/acl/orbo.json` (`ui/src/api/acl.test.ts` checks that this table and the ACL match exactly).
- UCI configs the UI may read and write (ACL `uci` scope): `dhcp`, `firewall`, `network`, `orbo`, `system`, `wireless`. A feature that edits another config adds it there.

## OpenWrt objects

| Backend method | ubus call | Arguments | Result |
| --- | --- | --- | --- |
| `session.login` | `session login` | `username`, `password`, `timeout` (1800, or 43200 with "Keep me signed in") | `Session` |
| `session.logout` | `session destroy` | | |
| `session.resume` | `session access` | `scope: "ubus"`, `object: "orbo.apply"`, `function: "status"` | `{ access }` |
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
| `wireless.scan` | `iwinfo scan` | `device` | `{ results: ScanResult[] }` |
| `hosts.leases` | `luci-rpc getDHCPLeases` | | `{ dhcp_leases, dhcp6_leases }` |
| `hosts.hints` | `luci-rpc getHostHints` | | `HostHints` |

Staging is not done with raw `uci set`: it goes through `orbo.apply stage` so every change carries a label and lands in one change set.

## `orbo.apply` (safe apply, #12)

File `router/ucode/orbo-apply.uc`, pure logic in `router/lib/orbo/safeapply.uc` (installed as `/usr/share/ucode/orbo/safeapply.uc`). All methods return `ApplyStatus` unless noted. Every method except `status` and `diff` needs the caller's `ubus_rpc_session` (added by uhttpd-mod-ubus).

| Method | Arguments | Behaviour |
| --- | --- | --- |
| `stage` | `ops: ChangeOp[]`, `label?: string` | Applies the ops to the caller's rpcd UCI delta (rpcd `uci set/add/delete/order` with the caller's session). Validates all ops first (shape, allowed config, names, values, then that every targeted section exists, replaying the set in order so a named `add` can be targeted by a later op); nothing is staged if one fails (`invalid` with `fields`). If rpcd still rejects an op, the configs this call touched that had no earlier changes are reverted and the error is `invalid` with `fields: { "ops.<i>": "rejected" }`. Remembers `label` for `diff`. At most 200 ops, label at most 120 characters. Fails with `conflict` while `state` is `applying` or `confirming`. |
| `diff` | | `{ changes: PendingChange[] }`: `uci changes` for every config of the caller's session, with labels. |
| `discard` | | `uci revert` on every changed config. `conflict` while confirming. |
| `apply` | `timeout?: number` (default 60, 30–300) | `uci apply` with `rollback: true` and `timeout`, after recording which checks pass right now (the baseline). Returns `state: "confirming"` with `seconds_left`. `invalid` with `fields: { changes: "none" }` when nothing is staged, `fields: { timeout: "out-of-range" }` for a bad timeout; `conflict` when any apply (ours or LuCI's) is already waiting for confirmation. |
| `status` | | Current state. While confirming: `seconds_left` from the router clock and the `checks` (`wan`, `lan`, `ui`, `dns`), evaluated on each call. If a required check fails, the plugin calls `uci rollback` before the timer ends and `last.outcome` becomes `rolled-back` with `reason: "check:<id>"`. |
| `keep` | | `uci confirm`. `last.outcome = "kept"`. `conflict` when nothing is waiting, when the change set belongs to another session, or when rpcd's timer already rolled it back. |
| `revert` | | `uci rollback`. `last.outcome = "reverted"`. Same conflicts as `keep`. |

Validation errors from `stage` put one entry per bad option in `fields`, keyed `config.section.option` (or `config.section` / `config` for a missing section or config), with i18n key suffixes as values: `{ "wireless.home_5g.key": "too-short" }`.

After `revert` or any rollback, rpcd puts the reverted changes back into the owner's session delta, so `state` is `staged` again (with their labels) and the UI can offer "Try again" or Discard. After `keep` the changes are committed and `state` is `idle`.

Health checks (read-only and cheap: netifd `network.interface dump`, procd `service list`, `/proc/net/*`; no DNS lookup, nothing that blocks):

- `wan`: an up interface has a default route (IPv4 or IPv6). Details: `down`, `no-default-route`; `skipped`/`not-configured` without a `wan*` interface.
- `lan`: interface `lan` is up with an address. Details: `down`, `no-address`.
- `ui`: a running uhttpd instance serves the ports of `uhttpd.orbo` (`listen_http`, `listen_https`) and one of them has a listening socket. Details: `not-running`, `not-listening`; `skipped`/`not-configured` without `uhttpd.orbo`.
- `dns`: a dnsmasq instance is running and UDP port 53 is bound. Details: `not-running`, `not-listening`.

A check is **required** only if it passed just before apply; one that was already failing is shown as `skipped` with `detail: "down-before"` and never causes a rollback. For the first 5 s every required check is `pending` (services are reloading). A required check that is not ok stays `pending` during its grace period (wan 30 s, lan 20 s, ui 15 s, dns 20 s, capped at `timeout - 5`) and then becomes `fail`, which triggers the rollback. Checks only run while someone polls `status`; with nobody polling, rpcd's timer is the safety net.

The state lives in `/var/run/orbo/apply.json` (mode 0600; it holds the owner's session id) so a page reload or a second tab or session reads it back. If nobody calls `keep`, rpcd's own rollback timer reverts the change; the next `status` finds that rpcd no longer holds the apply (`uci confirm` with a dummy session answers "no data" instead of "denied") and reports `last.outcome = "rolled-back"`, `reason: "timeout"` (or `failed` / `lost` if that happens long before the deadline, e.g. rpcd restarted). There is no daemon: the checks, the rollback on failure and the state updates all happen inside `status` calls.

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

## `orbo.packages` (optional features, #20, #48; extended by #68)

File `router/ucode/orbo-packages.uc`.

| Method | Arguments | Result |
| --- | --- | --- |
| `features` | | `{ features: Feature[] }`: `mwan3`, `mesh` (wpad-mesh-mbedtls), `usteer`, `sqm` (sqm-scripts), `wireguard` (wireguard-tools), `nlbwmon`, each with `installed`, `packages`, sizes when the index is cached. |
| `install` | `feature: FeatureId` | `PackageJob`. Runs `apk add` in a detached one-shot process (no daemon), refuses when free flash is below the installed size plus 10%. |
| `job` | `id` | `PackageJob` with `state`, `progress`, the last log lines and `error`. |

<!-- clients (#40) -->
## `orbo.clients` (client inventory, #40)

File `router/ucode/orbo-clients.uc`, pure logic in `router/lib/orbo/clients.uc`, vendor table `router/lib/orbo/oui.uc` (generated, see below). Backend namespace `clients`. The older `hosts` namespace stays as the raw `luci-rpc` passthrough; screens that show devices use `clients`, which merges it with everything else.

| Method | Arguments | Result |
| --- | --- | --- |
| `list` | | `{ clients: Client[] }`, online first, then by name. |
| `get` | `mac` | `Client` plus `sections: { host?, block?: string[], limit? }` (the UCI sections behind it). `not-found` for an unknown MAC. |
| `rename` | `mac`, `name` (at most 64 characters, no control characters; empty clears it) | `Client`. Stored in `/etc/orbo/clients.json` and effective at once: a name changes nothing on the network, so it does not go through safe apply. A named device stays in the list while offline. |
| `setFixedIp` | `mac`, `ip` (empty removes it), `label?` | `ApplyStatus`. Stages a dhcp `host` (named `orbo_<mac>`, with `mac`, `ip` and a DNS-safe `name`) or sets `ip` on the host section that already has this MAC; removal deletes Orbo's own section and only the `ip` option of anyone else's. Fields: `ip` = `bad-value`, `out-of-range` (not in a LAN-side subnet, or not the device's current one), `not-allowed` (network, broadcast or router address), `exists` (another host has it), `in-use` (another device holds a lease on it), `none` (nothing to remove). |
| `block` | `mac`, `label?` | `ApplyStatus`. Stages firewall rule `orbo_block_<mac>`: `src '*'`, `dest` the zone holding `wan` (or `*`), `src_mac`, `proto all`, `target REJECT`. New connections to the internet are refused; flows already open end when they close (fw4 accepts established flows first). `mac: exists` when already blocked. |
| `unblock` | `mac`, `label?` | `ApplyStatus`. Removes every unconditional block of this MAC: rules that only name this device are deleted, shared rules lose this MAC from `src_mac`. Scheduled rules (parental controls) are left alone. `mac: none` when nothing blocks it. |
| `setLimits` | `mac`, `down`, `up` (kbit/s, integers, 0 = no limit, at most 10,000,000), `label?` | `ApplyStatus`. Writes `/etc/orbo/limits/<mac>-<ip hex>-<down>-<up>.nft` and stages fw4 include `orbo_limit_<mac>` (`type nftables`, `position chain-prepend`, `chain forward`, `path`). The download limit matches the device's IPv4 address (its fixed IP, else its current one: `mac: no-address` without one), the upload limit its MAC; both are nftables policers (`limit rate over … drop`) ahead of the established-flows rule, so they apply at once. Each file is named after its values, so a rollback to the previous `path` always finds its file. Both 0 removes the include (`mac: none` if there is none). IPv4 only; flows that hardware or software flow offloading takes over are not limited. |
| `wake` | `mac` | `{ sent: true, mac, network, address, port: 9 }`. Sends a Wake-on-LAN magic packet (UDP, `SO_BROADCAST`) to the broadcast address of the device's network (the LAN for an unknown device). Needs `ucode-mod-socket` (a package dependency). Mostly useful for wired devices. |

Every argument is strictly typed (rpcd checks the blobmsg type): `mac`, `ip`, `name`, `label` are strings, `down` and `up` integers. `mac` accepts any common spelling (`aa-bb-…`, `aabb.ccdd.eeff`, lower case) and is returned as `AA:BB:CC:DD:EE:FF`. Mutating methods need the caller's `ubus_rpc_session`; `setFixedIp`, `block`, `unblock` and `setLimits` stage through `orbo.apply stage` with that session, so the change shows in the pending banner with its label (the router writes an English label unless the call passes `label`) and goes live only after `apply` and `keep`. Until then `list` shows the committed state. Errors from `orbo.apply` (for example `conflict` while a change set is waiting for confirmation) come back unchanged.

Sources, all read on each call (no daemon, no cache besides the decoded vendor table):

| What | From |
| --- | --- |
| DHCPv4/v6 leases, host hints (names, IPv6 addresses) | `luci-rpc getDHCPLeases`, `getHostHints` (falls back to `/tmp/dhcp.leases`) |
| IPv4 neighbours | `/proc/net/arp` (complete entries on LAN-side static interfaces) |
| Presence and port | `/sys/class/net/<bridge>/brforward` (bridge forwarding database, kept about 5 minutes) and `brif/*/port_no` |
| Wi-Fi on this router | `iwinfo assoclist` on every AP interface of `network.wireless status` |
| Wi-Fi on other mesh nodes | `usteer get_clients` and `remote_info` (node named by its DHCP host name) |
| Fixed IPs, blocks, limits | UCI `dhcp` (`host`), `firewall` (`rule`, `include`) |
| Names, first seen | `/etc/orbo/clients.json` (0600, at most 1,000 devices; first seen is recorded the first time a device is online) |
| Vendor | `router/lib/orbo/oui.uc` |

A device is **online** when it is associated (here or on a mesh node), or in a bridge's forwarding database, or has a complete ARP entry on an interface that is not a bridge. On a bridge an ARP entry alone is not enough: Linux keeps stale entries for a long time. Devices listed while offline: unexpired leases, static leases, blocked or limited devices, named devices. The router's own MACs and the other mesh nodes (the hosts in usteer `remote_info`) are left out. Traffic counters are not part of this plugin (`orbo.traffic`, #41); nlbwmon is not needed.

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
  "connection": { "type": "wifi", "node": "192.168.1.2", "node_name": "Upstairs", "band": "5g", "ssid": "Home", "signal": -63 },
  "lease_expires": 40000,
  "fixed_ip": "192.168.1.57",
  "blocked": false,
  "limits": { "down": 20000, "up": 5000 },
  "first_seen": 1786694400,
  "sources": ["dhcp", "neigh", "wifi", "static"]
}
```

`name` is the first of: the Orbo name, the static lease name, the DHCP host name, the host hint, the vendor, the MAC. `connection` is `{ type: "wifi", node: null | "<node IP>", node_name?, band?, ifname?, ssid?, signal?, rx_rate?, tx_rate? (kbit/s), rx_bytes?, tx_bytes?, connected_time? }` (`node: null` = this router; rates and counters only for this router's own stations), `{ type: "wired", device }` (the bridge port, e.g. `lan2`) or `{ type: "unknown" }`. `lease_expires` is seconds left, `-1` for an infinite lease. `random_mac` marks locally administered ("private") addresses, which never have a vendor.

### OUI vendor table

`scripts/gen-oui.py <oui.csv>` writes `router/lib/orbo/oui.uc` from the IEEE MA-L registry (`https://standards-oui.ieee.org/oui/oui.csv`; Debian's `ieee-data` package ships the same file). It keeps the makers seen on home networks (about 13,000 prefixes of 115 vendors, listed in the script) under short names, delta-encoded per vendor in a base-32 varint alphabet: 41 KB, under the 60 KB budget that CI checks (`scripts/check-size.sh oui`). Run it by hand to refresh and commit the result; nothing is downloaded at build time or on the router. MA-M and MA-S blocks are not included.

The mock (`ui/src/mock/clients.ts`) builds the same list from the demo devices and the running config: 25 devices, 24 online (19 on Wi-Fi, 6 of them on the Upstairs node, 5 wired), Old tablet offline and blocked. Its fixed IP, block, unblock and limit calls stage the same ops and labels through the simulated safe apply; names persist with the rest of the demo state.
<!-- /clients (#40) -->

## Later plugins

Each issue adds its methods here and in the contracts: `orbo.wizard` (#35), `orbo.ports` (#25), `orbo.clients` (#40), `orbo.traffic` (#41), `orbo.wifi` (#45), `orbo.wireguard` (#54), `orbo.dns` (#56), `orbo.schedules` (#58), `orbo.speedtest` (#61), `orbo.events` (#63), `orbo.system` (#66), and the rest of `orbo.packages` (#68).

## Mock backend (demo build, e2e)

`ui/src/mock/` implements the same `Backend` in the browser with the demo home from the design boards. Sign in as `root` with any non-empty password except `wrong`. Safe apply is simulated as above, following `router/ucode/orbo-apply.uc`: checks are `pending` for 5 s then `ok`; a failing check stays `pending` for its grace period, then `fail`, shows `rolling-back` for 3 s and ends with `reason: "check:<id>"`; the countdown rolls back at 0 (`reason: "timeout"`). After a revert or rollback the changes are `staged` again with their labels, and `last` stays until the next change set ends. Keep and revert answer `conflict` when nothing is waiting or the apply belongs to another session. State lives in `sessionStorage` only. The demo build exposes `window.__orboDemo` (`reset`, `expireSession`, `failNextApply(check)`, `downBeforeApply(...checks)`, `applyFromOtherSession(changes?, timeout?)`, `fastForward(seconds)`) for e2e tests.
