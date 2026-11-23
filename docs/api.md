# API contracts

The UI talks to the router only through `POST /ubus` (JSON-RPC 2.0, uhttpd-mod-ubus) on the Orbo uhttpd instance. Every call is listed here. TypeScript types live in [`ui/src/api/types.ts`](../ui/src/api/types.ts), the `Backend` interface in [`ui/src/api/contract.ts`](../ui/src/api/contract.ts).

Rules:

- Screens use `backend` from `$api`, never raw ubus calls.
- Every method resolves to `Result<T>`: `{ ok: true, data }` or `{ ok: false, error: { kind, message, call, code, fields } }`. `kind` is one of `session-expired`, `permission-denied`, `not-found`, `invalid`, `conflict`, `timeout`, `network`, `unknown`.
- Orbo plugins report errors as a non-zero ubus status **with a body** `{ "error": { "kind", "message", "fields"? } }`: `invalid` → status 2, `permission-denied` → 6, `not-found` → 4, `timeout` → 7, `conflict` and `unknown` → 9. The client (`ui/src/api/rpc.ts`) takes `kind`, `message` and `fields` from the body and falls back to the status code for plain rpcd errors. Field paths name the argument, e.g. `ops.2.section`; values are i18n key suffixes (`required`, `bad-name`, `bad-value`, `not-allowed`, `not-found`, `exists`, `too-many`, `too-long`, `unknown-op`, `rejected`, `out-of-range`, `none`).
- `session-expired` (JSON-RPC `-32002` with a session) clears the session and fires `backend.session.onExpired` handlers.
- uhttpd-mod-ubus adds `ubus_rpc_session` to the arguments of every call, so `orbo.*` plugins know the caller's session and can call `uci` on its behalf.
- Adding a method: extend `contract.ts` and `types.ts`, list it here, implement it in both backends, and add the narrowest ACL entry to `router/acl/orbo.json` (`ui/src/api/acl.test.ts` checks that this table and the ACL match exactly).
- UCI configs the UI may read and write (ACL `uci` scope): `dhcp`, `firewall`, `mwan3`, `network`, `orbo`, `system`, `wireless`. A feature that edits another config adds it there.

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

- `type`: `dhcp`, `roam`, `wan-failover`, `firewall-block`, `apply`, `update`, `interface`, `device`, `system`. `severity`: `info`, `success`, `warning`, `error`.
- `key` is an `en.json` key (`events.*`), `params` its placeholders (strings and numbers). The UI renders `t(key, params)`; the router never sends English.
- `mac` (lower case) is the client the event is about, `iface` the netifd interface; `count` (> 1) for grouped events.
- `id` is `r…` for stored events and `l<logd id>` for events parsed from logd; ids from logd restart with the router.

Where events come from (no daemon, nothing on flash):

| Source | Events |
| --- | --- |
| `/etc/hotplug.d/iface/90-orbo-events` (netifd) | `interface`: `events.iface.up` (success on `wan*`), `events.iface.down` (warning on `wan*`), `events.iface.failed`. `ifupdate` is not recorded. |
| `/etc/hotplug.d/dhcp/90-orbo-events` (dnsmasq `dhcp-script` → procd `hotplug.dhcp`) | `dhcp`: `events.dhcp.lease` / `events.dhcp.lease-unnamed` for a new lease. Renewals and expiries are not recorded. The package reloads dnsmasq once at install so it starts calling the script. |
| `/etc/hotplug.d/net/90-orbo-events` (kernel) | `device`: `events.net.added`, `events.net.removed`; virtual devices (`lo`, `ifb*`, `veth*`, …) are skipped. |
| `orbo.apply` (state-file transitions) | `apply`: `events.apply.started`, `kept` (success), `reverted`, `rolled-back` (warning, `params.reason`), `failed` (error). |
| logd, read with `log read` on each call | `firewall-block` (fw4 zone logging `drop\|reject <zone> in: … SRC= PROTO= DPT=`; the same source, port and protocol within 10 min is one event with `count`), `roam` (usteer lines, hostapd `BSS-TM-RESP` with status 0), `wan-failover` (mwan3track `Interface <if> (<dev>) is offline\|online`). |
| `/usr/libexec/orbo-event record '<json>'` | Any other producer (cron jobs such as update checks, `update`). |

The buffer lives in `/tmp/orbo/events` (mode 0700): `log` and `log.1`, JSON lines, at most 32 KiB each (a few hundred events in 64 KiB), rotated atomically by rename under an `flock` that serialises concurrent hotplug writers. It is cleared on reboot and removed with the package.

<!-- /events (#63) -->

## v0.2 First run (setup wizard)

Contracts for #21–#35. Types (`WizardPlan`, `PortInfo`, `WanStatus`, …) are in the "v0.2 First run" block of `types.ts`. The four plugins below follow the same rules as `orbo.apply`: errors are `{ "error": { "kind", "message", "fields"? } }`, nothing outside `orbo.wizard stage`, `orbo.wizard restore` and `orbo.ports setRoles` changes UCI, and those three only stage into the caller's session through the safe-apply library (`router/lib/orbo/safeapply.uc`), so the change then goes through `orbo.apply apply` → `keep` like any other. `mwan3` is a writable config for this milestone.

Flow: `wizard status` (show the wizard? "Skip"?) → `wizard defaults` (prefill) → the steps, calling `wizard validate` with the plan so far when leaving a step → `wizard stage` on "Apply" → `apply apply` (60 s) → `apply keep` → `wizard finish`. The plan stays in the browser (sessionStorage) until `stage`; nothing is sent to the router before the review step except reads and probes.

Field paths in `fields` and in `WizardIssue.field` are paths into the plan (`lan.dhcp.end`, `wifi.networks.0.key`, `ports.roles.lan2`, `internet.uplinks.1.pppoe.vlan`). The step is the first segment (`mesh.*` → `internet`), and `WizardIssue.step` says it explicitly. Codes are i18n key suffixes: the common ones above, plus `weak` (password), `bad-key` (SSH key), `no-key` (key-only without a key), `no-wan` (no port is WAN), `request-port` (the browser's port would lose its LAN role; a warning, or an error when it would end up `off`), `outside-subnet`, `overlap` (two subnets overlap), `no-radio`, `no-modem`, `expired` (pairing code or ticket).

## `orbo.wizard` (#35)

File `router/ucode/orbo-wizard.uc`.

| Method | Arguments | Result |
| --- | --- | --- |
| `status` | | `WizardStatus`: `configured` (`orbo.main.configured = 1`, or a root password exists and the wizard never ran), `password_set` (`/etc/shadow`), `steps`, `radios` (from `network.wireless status`), `pending`, `finished_at`. |
| `defaults` | | `{ plan: WizardPlan }` from the current config: roles from `orbo.ports getRoles`, uplinks from `network`, mwan3 policy, LAN, Wi-Fi (`band_ssids` only when the bands differ), system. `admin.password` is absent; `admin.ssh.keys` lists `/etc/dropbear/authorized_keys`. `mesh.mode` is `router`. |
| `timezones` | | `{ zones: TimeZone[] }` sorted by name, from the zoneinfo table shipped with the package (same data as LuCI's `luci.sys.zoneinfo`), always including `UTC`. |
| `validate` | `plan: WizardPlan` | `WizardValidation`. Never fails for a bad plan: problems are in `errors` (blocking) and `warnings`. `changes` is the `PendingChange` list `stage` would produce, computed on a scratch copy (never touches the session delta). `reconnect` is set when the LAN address, the UI port's role, or the SSID/password of the network the browser is on changes. `invalid` only when `plan` is not an object. |
| `stage` | `plan: WizardPlan` | `ApplyStatus` (`state: "staged"`). Runs `validate`; any error → `invalid` with `fields` (plan path → code), nothing staged. Otherwise builds the ops for `network`, `wireless`, `dhcp`, `firewall`, `mwan3`, `system` and `orbo` and stages them as one change set labelled `Setup wizard` (all or nothing, like `orbo.apply stage`). Drops this session's earlier staged changes first (the review warns when `orbo.apply diff` is not empty). When the plan changes nothing in UCI, nothing is staged (`state` stays `idle`) and the UI calls `finish` right away. Holds `admin` (password, keys, key-only) in `/var/run/orbo/wizard.json` (mode 0600, RAM only, never logged) for `finish`. `conflict` while an apply is waiting for confirmation. |
| `finish` | | `WizardStatus`. Only after the wizard change set was kept (`orbo.apply` `last.outcome = "kept"` for it), or when `stage` found nothing to change in UCI: sets the root password (as `passwd` does), writes `authorized_keys`, sets dropbear `PasswordAuth`/`RootPasswordAuth` from `key_only` and restarts dropbear, sets `orbo.main.configured = 1` and `finished_at`, then deletes the held file. `conflict` when the change set is still staged, waiting, reverted or rolled back; `not-found` when nothing is held. |
| `restore` | `archive: string` (base64 `.tar.gz`, ≤ 512 KiB decoded) | `WizardRestore`. Reads `etc/config/*` from an Orbo or LuCI (`sysupgrade -b`) backup, stages the writable configs among them as one change set labelled `Restore from backup` (each config replaced as a whole), lists the other entries in `skipped`. `invalid` with `fields: { archive: "bad-value" }` for something that is not a backup, `too-long` above the size limit. |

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
  "system": { "hostname": "orbo-home", "zonename": "Europe/Paris", "update_check": false, "theme": "system" },
  "mesh": { "mode": "router" }
}
```

A mesh node sends `{ "admin", "system", "mesh": { "mode": "node", "mesh_id", "ticket", "backhaul" } }`: the plugin stages the 802.11s interface (or the wired backhaul), `lan` as a DHCP client bridged to the backhaul, the Wi-Fi networks and roaming settings carried by the ticket, and turns off the node's DHCP server and WAN.

UCI mapping (what `stage` writes; the plugins own the details):

- `ports` → `network`: `br-lan` ports, one `bridge-vlan` per role (`lan` VLAN 1, `iot` 30, `guest` 40, untagged `:u*`), `wan`/`wan2` `device` = the port; `off` ports leave the bridge and get a `device` section for the port with `enabled 0` (`network.orbo_port_<device>` when Orbo creates it). Guest and IoT get their interface, DHCP pool and firewall zone (forward to `wan` only, DNS/DHCP input allowed) when a port or Wi-Fi uses them.
- `internet` → `network.wan`/`wan2` (`proto`, PPPoE `username`/`password`, a VLAN device `<port>.<vlan>`, static `ipaddr`/`gateway`/`dns`, modem `proto modemmanager`), `metric` 10/20, `orbo.<interface>.name`; `dual` → `mwan3` interfaces (`track_ip`, `interval`, `down`, `up`), members `<if>_m<metric>_w<weight>`, policy `failover` or `balanced`, `default_rule_v4`/`_v6`; `wwan` → `wireless` `wifi-iface wwan` (`mode sta`) + `network.wwan` (`proto dhcp`) in its own firewall zone `wwan` (masq, input REJECT), metric 30.
- `lan` → `network.lan.ipaddr` (CIDR), `dhcp.lan.start`/`limit`/`leasetime` (`start` = offset from the network address), `dhcp.@dnsmasq[0].domain`/`local`, DNS: `encrypted` = dnsmasq `noresolv 1` + `server 127.0.0.1#5053/5054` (https-dns-proxy), `provider` = `noresolv 0`, `custom` = `server` list.
- `wifi` → `wireless.<radio>.country`; per network and band a `wifi-iface` `<network>_<band>` (`home_2g`, `guest_5g`, `iot_2g`), `disabled 1` when not enabled, removed when the network is left out; guest/iot get `isolate 1`; 6 GHz forces `encryption sae`.
- `system` → `system.@system[0].hostname`/`zonename`/`timezone`, `orbo.main.update_check`/`theme`.

Implementation (wizard #35): pure logic in `router/lib/orbo/wizard.uc` (validation, plan → ops, `defaults`, restore ops), the port-role translation in `router/lib/orbo/ports.uc` (for `orbo.ports`, #25, to reuse), the op builder in `router/lib/orbo/uciops.uc`, the zone table in `router/lib/orbo/zoneinfo.uc` (generated by `scripts/gen-zoneinfo.py` from tzdata). Details the mapping above leaves open:

- `stage` reads the committed config, validates everything (plan checks, then the `orbo.apply` op checks on the ops it built), and only then calls `orbo.apply discard` and `orbo.apply stage` over ubus with the caller's session, in chunks of 200 ops (all chunks carry the label; a refused chunk discards the whole set again). A UCI-level refusal comes back as `invalid` with `fields` keyed `config.section`.
- Ports: the bridge only filters VLANs (`bridge-vlan` per role, `lan` on `br-lan.1`) when a guest or IoT port exists or bridge VLANs are already configured; otherwise `br-lan` stays a plain bridge. A board without `br-lan` (one LAN port, e.g. the QEMU image) gets one only when the LAN ports change. A Wi-Fi-only guest or IoT network gets an empty bridge `br-guest`/`br-iot` (section `orbo_br_<id>`); new side networks get firewall zone `orbo_<id>`, forwarding to `wan` and DNS/DHCP input rules. `wan2` joins the `wan` zone.
- Uplinks: `wwan` also gets a `lan` → `wwan` forwarding. mwan3 is only written in `dual` mode (`up` = `down`), `default_rule_v4` is created when missing.
- LAN: an unchanged address keeps its `ipaddr`/`netmask` form; a new one is written in CIDR form and `netmask` removed. `lan.dns.mode: "encrypted"` is refused (`lan.dns.mode` `not-found`, `params.package: "https-dns-proxy"`) when https-dns-proxy is not installed, since nothing would resolve.
- Wi-Fi: one radio per band (the first); stock or LuCI access points of `lan`/`guest`/`iot` under other names are replaced by the wizard's `<network>_<band>` sections; a radio serving an enabled network gets `disabled` removed. 6 GHz with `encryption: "none"` is refused (`wifi.networks.<i>.bands.<j>` `bad-value`).
- Admin: passwords and SSH keys with a line break are refused (`bad-value` / `bad-key`). `finish` sets the password with `passwd root` (stdin) and checks that `/etc/shadow` changed; it restarts dropbear only when `PasswordAuth`/`RootPasswordAuth` change.
- Not yet on the router: the request port (`orbo.ports`, #25) and modem detection (`orbo.wan`, #28), so `request-port` is never reported and `proto: "modem"` is `no-modem`. A mesh node's ticket is read from `/var/run/orbo/mesh-join.json`, written by `orbo.mesh join` (#30): `{ mesh_id, ticket, expires, main, mesh_key, wifi?: WizardWifi }`; `mesh_key` is the SAE key of the 802.11s link, `wifi` the main router's networks.
- `restore` reads the archive with `tar -t` / `tar -xO` (nothing is extracted to disk from the archive's paths). uhttpd-mod-ubus refuses request bodies over 64 KiB, so through `/ubus` the archive is limited to about 48 KiB (a `sysupgrade -b` backup is typically 5–30 KiB); the 512 KiB limit applies to direct ubus calls.

## `orbo.ports` (#25)

File `router/ucode/orbo-ports.uc`, pure logic in `router/lib/orbo/ports.uc` (imported as `orbo.ports`; `orbo.wizard` uses the same module for `ports` → UCI, so there is one mapping). Ports come from `/etc/board.json` (`network.wan.device` first, then `network.lan.ports`, in board order); labels from `orbo.port_<device>.label` when set, else the board name (`wan` → "WAN", `lan2` → "LAN 2", others as is); `suggested` is the board default (`wan` → `wan`, the rest `lan`; a board without a WAN port, like the RBS350, suggests its first port as `wan`). Link state, speed and duplex come from sysfs (`/sys/class/net/<device>/carrier|speed|duplex`), `devices` from the `br-lan` FDB (`brforward`) or, for a port outside the bridge, the neighbour table. uhttpd-mod-ubus passes no client address, so the request port is found from the established TCP connections to the Orbo uhttpd ports (8888/8889): peer address (`/proc/net/tcp`, `tcp6`; IPv4-mapped peers as IPv4, an EUI-64 link-local peer carries its MAC) → neighbour table MAC (`/proc/net/arp`) → bridge FDB port, or the neighbour's device itself for a port outside the bridge (the most recent connection, by socket inode, wins; loopback peers are ignored). When that fails (Wi-Fi client, no neighbour entry, peer behind a router) no port has `is_request_port` and the UI shows no "You are here".

Roles ↔ UCI, per port and only for ports whose role changes (so a port Orbo reads as `lan` without understanding it, e.g. tagged on several VLANs, keeps its config when the roles come back unchanged):

| Role | `network` |
| --- | --- |
| `lan`, `guest`, `iot` | member of `br-lan`; once VLAN filtering is on, untagged (`<port>:u*`) in the `bridge-vlan` of its role (`lan` 1, `iot` 30, `guest` 40). VLAN filtering is turned on the first time a port becomes `guest` or `iot`: every bridge member goes into its VLAN and `lan` moves from `br-lan` to `br-lan.1`. Guest and IoT get `network.<role>` (`br-lan.<vid>`, static `192.168.40.1/24` / `192.168.30.1/24`), `dhcp.orbo_<role>` and a firewall zone named `<role>` (section `orbo_<role>`) with `orbo_<role>_wan` forwarding and `orbo_<role>_dns`/`orbo_<role>_dhcp` rules, each only when missing. Sections Orbo creates are `orbo_`-prefixed (also `orbo_vlan_<role>`, `orbo_port_<device>`) so a user's own sections are never clobbered. |
| `wan`, `wan2` | `network.wan`/`wan2` `device` = the port (a VLAN suffix `.<vid>` is kept), `disabled` removed; `wan6` follows `wan` when it was on the same device; `wan2` is created (`dhcp`, metric 20) when missing and added to the `wan` firewall zone. An uplink no port has any more gets `disabled 1`. |
| `off` (unused port) | out of the bridge and its VLANs, `device` section for the port with `enabled 0` (`orbo_port_<device>` when Orbo creates it, deleted again when the port gets a role). |

| Method | Arguments | Result |
| --- | --- | --- |
| `list` | | `{ ports: PortInfo[] }` in panel order. `role` reflects committed config plus the caller's staged changes. `name` from `orbo.port_<device>.name`, else the host hint of the only device behind the port, else absent. |
| `getRoles` | | `{ roles: PortRoles, suggested: PortRoles }`, every port listed. A port whose config Orbo cannot read as one role (e.g. tagged on several VLANs) is reported `lan`. |
| `setRoles` | `roles: PortRoles` | `ApplyStatus`. Stages the `network`/`dhcp`/`firewall` changes for the roles as one change set labelled `Port roles`. `invalid` with `fields`: `roles.<device>` `not-found` (no such port), `bad-value`; `roles.<device>` `required` (a board port is missing), `too-many` (a second `wan` or `wan2`); `roles` `no-wan`, or `request-port` when the caller's port would be `off`. Nothing staged on error. Roles the config already has stage nothing (the reply is `orbo.apply status`). Other errors (`conflict` while confirming, `ops.<i>` rejections) come from `orbo.apply stage` unchanged. Roles round-trip: `setRoles(r)` then `getRoles()` gives `r`. |

## `orbo.wan` (#28)

File `router/ucode/orbo-wan.uc`. Read-only: uplinks are configured through `orbo.wizard stage` (and later screens).

| Method | Arguments | Result |
| --- | --- | --- |
| `status` | | `WanOverview`: one `WanStatus` per configured `wan`, `wan2`, `wwan` (netifd, plus the mwan3 tracking state when mwan3 runs), detected modems (ModemManager over ubus, else none), the default rule's policy. |
| `detect` | `device` | `WanDetect`. Sends a DHCP discover (`udhcpc -n -q -t 3` without applying the lease) and a PPPoE discovery on `device`, at most 10 s. `not-found` for an unknown device. Changes no config. |
| `wwanScan` | `radio?` | `{ results: WwanScanResult[] }`: `iwinfo scan` on the radio (or every radio), merged by SSID, strongest first. |

## `orbo.mesh` (#30)

File `router/ucode/orbo-mesh.uc`, pure logic in `router/lib/orbo/mesh.uc`. A pairing code is 6 random digits (from `/dev/urandom`, without modulo bias), valid 600 s on the monotonic clock, single use, kept in `/var/run/orbo/pairing.json` (0600). After 5 wrong codes the pairing is cancelled.

| Method | Arguments | Result |
| --- | --- | --- |
| `createPairing` | | `MeshPairing` (`state: "waiting"`), replacing any earlier code. When the caller's `wireless` (committed + staged) has no 802.11s interface yet, it first stages one through `orbo.apply stage`, label `Mesh backhaul` (see below); errors of that call are passed on. `not-found` with `fields: { feature: "mesh" }` when wpad-mesh is missing (no wpad/wpa_supplicant build with mesh support in the apk database). |
| `pairing` | | `MeshPairing` of the current code (`waiting`, `paired` with `node`, or `expired`); `not-found` when none was created. |
| `cancelPairing` | | Drops the current code. |
| `scan` | | `{ results: MeshNetwork[] }`: Orbo meshes in range, strongest first: `iwinfo scan` on every radio, mesh points (`mode` "Mesh Point") whose mesh id starts with `orbo-`, merged by mesh id. `main.hostname` comes from the mesh id, `main.address` is not known from a beacon. |
| `join` | `mesh_id`, `code`, `backhaul: "wireless" \| "wired"`, `address?` (IPv4 of the main router) | `MeshJoin`. Pairs with the main router of `mesh_id` and fetches its Wi-Fi networks and roaming settings into the ticket (valid 10 min). Stages nothing. `invalid` with `fields: { code: "rejected" }` (wrong code), `{ code: "expired" }`, `{ mesh_id: "not-found" }`, `{ code \| backhaul \| mesh_id \| address: "required" \| "bad-value" }`; `timeout` when the main router does not answer. |

### mesh (#30): backhaul, pairing call and ticket

- **Backhaul (main router).** `wireless.mesh0`: `wifi-iface`, `mode mesh`, `device` = the 5 GHz radio (else the first radio with a band; the radio gets `disabled 0`), `mesh_id` = `orbo-<hostname>-<4 hex>` (at most 32 bytes, fixed once created), `encryption sae`, `key` = 32 random characters, `network lan`, `mesh_fwding 1`. An existing 802.11s interface is reused as it is. Without a radio nothing is staged and the mesh id/key live in the pairing only (wired nodes).
- **Pairing call.** The node calls `orbo.mesh pair` with `{ mesh_id, code, node: { hostname, model?, mac } }` on the main router's `https://<address>:8889/ubus` as rpcd's unauthenticated session (`00000000000000000000000000000000`). `router/acl/orbo-mesh-pair.json` grants that session exactly this one method; it is not in the `orbo` group and the UI never calls it. The code is the only secret: a wrong mesh id answers `{ mesh_id: "not-found" }` and is not counted; once expired every code answers `{ code: "expired" }`; a spent code, no pairing, a wrong code, or a try less than 2 s after a wrong code answer `{ code: "rejected" }`; the 5th wrong code cancels the pairing. Codes are compared in constant time and never logged. On success the pairing becomes `paired` with the sanitised `node`, and the answer is `{ mesh_id, mesh_key, main: { hostname }, wifi }`, where `wifi` is a `WizardWifi` of the main router's committed access points plus `roaming` (`usteer`: the usteer section's options; `ap`: 802.11r/k/v options of the home network's access point, e.g. `ieee80211r`, `mobility_domain`) and `mesh` (`band`, `channel`, `htmode?` of the backhaul radio).
- **Finding the main router (node).** `address` when given, then the IPv4 default gateways of the node's up interfaces (netifd), skipping the node's own addresses, at most 4. Each is tried with `uclient-fetch` (8 s timeout, the request in a 0600 file, never on the command line; TLS without certificate check: protects against passive sniffing, not an active man-in-the-middle on the LAN during the 10 minutes). rpcd is blocked during the call. The first exchange needs an IP path to the main router (a cable to its LAN, or the node's WAN port on the home LAN); with `backhaul: "wireless"` the node then switches to the 802.11s backhaul with the key it received.
- **Ticket (node).** `/var/run/orbo/mesh-join.json` (0600) = `{ mesh_id, ticket, expires, main: { hostname, address }, mesh_key, wifi }`, read by `orbo.wizard stage` for `WizardMesh.ticket`. `ticket` is 16 random bytes in hex, `expires` = now + 600.

## `orbo.traffic` (traffic counters, #41)

File `router/ucode/orbo-traffic.uc`, sampler `router/libexec/orbo-traffic` (installed as `/usr/libexec/orbo-traffic`), pure logic in `router/lib/orbo/traffic.uc`. Types `TrafficSummary`, `TrafficSeries`, `TrafficQuery`, `TrafficSettings`.

| Method | Arguments | Result |
| --- | --- | --- |
| `summary` | `limit?: number` (top clients, default 10, 0 = all, at most 256) | `TrafficSummary`: WAN `rate` (bytes/s, last full minute), `day` (last 24 h, with `busiest_hour`), `month` (last 30 local days, with `days` and `busiest_day`, never today), every `interfaces` entry with its `role`, `day` and `month`, the busiest `clients` (`id` = MAC, or the IP address when no MAC is known), `clients_total`, `source` and `since`. |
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
- Ring buffers in RAM, `/tmp/orbo/traffic` (mode 0700): `m1.json` 24 h at 1 minute (interfaces and total), `m5.json` 24 h at 5 minutes (clients and total), `h1.json` 30 days hourly (everything), and `state.json` (last counters, the buckets not closed yet). A ring is rewritten only when one of its buckets closes. At most 256 client series; a client without traffic for 30 days is dropped.
- Persistence: `orbo.traffic.persist` (default `0`). When `1`, the hourly ring is written to `orbo.traffic.db` (default `/etc/orbo/traffic.json`, only file names under `/etc/orbo/` are accepted, mode 0600) when an hour closes, at most once per `orbo.traffic.save_interval` (default and minimum 3600 s). After a reboot the first run restores it into RAM.

### CPU cost

Bounded by construction: a run is one short-lived ucode process per minute, reads only sysfs/procfs files and small JSON files in tmpfs, starts at most one helper process (`nft` or `nlbw`, two when the nft table or its WAN set must be (re)loaded), never one per client or per interface, and does no work that grows with traffic volume. The rings it rewrites every minute are bounded (1440 slots × interfaces). busybox crond logs each run at its default log level; set `system.@system[0].cronloglevel='9'` to silence it. The measurement on the RBS350 (acceptance: under 1 %) is tracked in #69.

## Later plugins

Each issue adds its methods here and in the contracts: `orbo.clients` (#40), `orbo.wifi` (#45), `orbo.wireguard` (#54), `orbo.dns` (#56), `orbo.schedules` (#58), `orbo.speedtest` (#61), `orbo.events` (#63), `orbo.system` (#66), and the rest of `orbo.packages` (#68).

## Mock backend (demo build, e2e)

`ui/src/mock/` implements the same `Backend` in the browser with the demo home from the design boards. Sign in as `root` with any non-empty password except `wrong`. Safe apply is simulated as above, following `router/ucode/orbo-apply.uc`: checks are `pending` for 5 s then `ok`; a failing check stays `pending` for its grace period, then `fail`, shows `rolling-back` for 3 s and ends with `reason: "check:<id>"`; the countdown rolls back at 0 (`reason: "timeout"`). After a revert or rollback the changes are `staged` again with their labels, and `last` stays until the next change set ends. Keep and revert answer `conflict` when nothing is waiting or the apply belongs to another session. State lives in `sessionStorage` only. The demo build exposes `window.__orboDemo` (`reset`, `expireSession`, `failNextApply(check)`, `downBeforeApply(...checks)`, `applyFromOtherSession(changes?, timeout?)`, `fastForward(seconds)`, `firstRun()`: no root password, not configured) for e2e tests. The v0.2 wizard plugins are simulated in `ui/src/mock/wizard.ts`: `defaults` reads the demo home back as a plan that stages nothing, `stage` turns a plan into ops on the demo config, ports 1–6 are `wan`, `lan1`…`lan5` with port 3 as the request port, `mesh join` accepts the active pairing code or the board code `482913`, and `restore` accepts any gzip data and stages the demo identity.
