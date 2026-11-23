# API contracts

The UI talks to the router only through `POST /ubus` (JSON-RPC 2.0, uhttpd-mod-ubus) on the Orbo uhttpd instance. Every call is listed here. TypeScript types live in [`ui/src/api/types.ts`](../ui/src/api/types.ts), the `Backend` interface in [`ui/src/api/contract.ts`](../ui/src/api/contract.ts).

Rules:

- Screens use `backend` from `$api`, never raw ubus calls.
- Every method resolves to `Result<T>`: `{ ok: true, data }` or `{ ok: false, error: { kind, message, call, code, fields } }`. `kind` is one of `session-expired`, `permission-denied`, `not-found`, `invalid`, `conflict`, `timeout`, `network`, `unknown`.
- Orbo plugins report errors as a non-zero ubus status **with a body** `{ "error": { "kind", "message", "fields"? } }`: `invalid` → status 2, `permission-denied` → 6, `not-found` → 4, `timeout` → 7, `conflict` and `unknown` → 9. The client (`ui/src/api/rpc.ts`) takes `kind`, `message` and `fields` from the body and falls back to the status code for plain rpcd errors. Field paths name the argument, e.g. `ops.2.section`; values are i18n key suffixes (`required`, `bad-name`, `bad-value`, `not-allowed`, `not-found`, `exists`, `too-many`, `too-long`, `unknown-op`, `rejected`, `out-of-range`, `none`).
- `session-expired` (JSON-RPC `-32002` with a session) clears the session and fires `backend.session.onExpired` handlers.
- uhttpd-mod-ubus adds `ubus_rpc_session` to the arguments of every call, so `orbo.*` plugins know the caller's session and can call `uci` on its behalf.
- Adding a method: extend `contract.ts` and `types.ts`, list it here, implement it in both backends, and add the narrowest ACL entry to `router/acl/orbo.json` (`ui/src/api/acl.test.ts` checks that this table and the ACL match exactly).
- UCI configs the UI may read and write (ACL `uci` scope): `dhcp`, `firewall`, `https-dns-proxy` (dns, #56), `mwan3`, `network`, `orbo`, `system`, `wireless`. A feature that edits another config adds it there.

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
| `features` | | `{ features: Feature[] }`: `mwan3`, `sqm` (sqm-scripts), `wireguard` (wireguard-tools), `nlbwmon`, each with `installed`, `packages`, sizes when the index is cached. |
| `install` | `feature: FeatureId` | `PackageJob`. Runs `apk add` in a detached one-shot process (no daemon), refuses when free flash is below the installed size plus 10%. |
| `job` | `id` | `PackageJob` with `state`, `progress`, the last log lines and `error`. |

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
| `/etc/hotplug.d/iface/90-orbo-events` (netifd) | `interface`: `events.iface.up` (success on `wan*`), `events.iface.down` (warning on `wan*`), `events.iface.failed`. `ifupdate` is not recorded. |
| `/etc/hotplug.d/dhcp/90-orbo-events` (dnsmasq `dhcp-script` → procd `hotplug.dhcp`) | `dhcp`: `events.dhcp.lease` / `events.dhcp.lease-unnamed` for a new lease. Renewals and expiries are not recorded. The package reloads dnsmasq once at install so it starts calling the script. |
| `/etc/hotplug.d/net/90-orbo-events` (kernel) | `device`: `events.net.added`, `events.net.removed`; virtual devices (`lo`, `ifb*`, `veth*`, …) are skipped. |
| `orbo.apply` (state-file transitions) | `apply`: `events.apply.started`, `kept` (success), `reverted`, `rolled-back` (warning, `params.reason`), `failed` (error). |
| logd, read with `log read` on each call | `firewall-block` (fw4 zone logging `drop\|reject <zone> in: … SRC= PROTO= DPT=`; the same source, port and protocol within 10 min is one event with `count`), `wan-failover` (mwan3track `Interface <if> (<dev>) is offline\|online`). |
| `/usr/libexec/orbo-event record '<json>'` | Any other producer (cron jobs such as update checks, `update`). |

The buffer lives in `/tmp/orbo/events` (mode 0700): `log` and `log.1`, JSON lines, at most 32 KiB each (a few hundred events in 64 KiB), rotated atomically by rename under an `flock` that serialises concurrent hotplug writers. It is cleared on reboot and removed with the package.

<!-- /events (#63) -->

## v0.2 First run (setup wizard)

Contracts for #21–#35. Types (`WizardPlan`, `PortInfo`, `WanStatus`, …) are in the "v0.2 First run" block of `types.ts`. The four plugins below follow the same rules as `orbo.apply`: errors are `{ "error": { "kind", "message", "fields"? } }`, nothing outside `orbo.wizard stage`, `orbo.wizard restore` and `orbo.ports setRoles` changes UCI, and those three only stage into the caller's session through the safe-apply library (`router/lib/orbo/safeapply.uc`), so the change then goes through `orbo.apply apply` → `keep` like any other. `mwan3` is a writable config for this milestone.

Flow: `wizard status` (show the wizard? "Skip"?) → `wizard defaults` (prefill) → the steps, calling `wizard validate` with the plan so far when leaving a step → `wizard stage` on "Apply" → `apply apply` (60 s) → `apply keep` → `wizard finish`. The plan stays in the browser (sessionStorage) until `stage`; nothing is sent to the router before the review step except reads and probes.

Field paths in `fields` and in `WizardIssue.field` are paths into the plan (`lan.dhcp.end`, `wifi.networks.0.key`, `ports.roles.lan2`, `internet.uplinks.1.pppoe.vlan`). The step is the first segment, and `WizardIssue.step` says it explicitly. Codes are i18n key suffixes: the common ones above, plus `weak` (password), `bad-key` (SSH key), `no-key` (key-only without a key), `no-wan` (no port is WAN), `request-port` (the browser's port would lose its LAN role; a warning, or an error when it would end up `off`), `outside-subnet`, `overlap` (two subnets overlap), `no-radio`, `no-modem`.

## `orbo.wizard` (#35)

File `router/ucode/orbo-wizard.uc`.

| Method | Arguments | Result |
| --- | --- | --- |
| `status` | | `WizardStatus`: `configured` (`orbo.main.configured = 1`, or a root password exists and the wizard never ran), `password_set` (`/etc/shadow`), `steps`, `radios` (from `network.wireless status`), `pending`, `finished_at`. |
| `defaults` | | `{ plan: WizardPlan }` from the current config: roles from `orbo.ports getRoles`, uplinks from `network`, mwan3 policy, LAN, Wi-Fi (`band_ssids` only when the bands differ), system. `admin.password` is absent; `admin.ssh.keys` lists `/etc/dropbear/authorized_keys`. |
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
  "system": { "hostname": "orbo-home", "zonename": "Europe/Paris", "update_check": false, "theme": "system" }
}
```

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
- Not yet on the router: the request port (`orbo.ports`, #25) and modem detection (`orbo.wan`, #28), so `request-port` is never reported and `proto: "modem"` is `no-modem`.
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

## `orbo.dns` (DNS-over-HTTPS and blocklists, #56)

File `router/ucode/orbo-dns.uc`, cron job `router/libexec/orbo-dns` (installed as `/usr/libexec/orbo-dns`), pure logic in `router/lib/orbo/dns.uc` (imported as `orbo.dns`; the wizard uses it for `lan.dns.mode = encrypted`). Types `DnsStatus`, `DnsLog`, `DnsUpstreamSet`, `DnsFilteringSet`, `BlocklistSet`. Every `set*` method stages through `orbo.apply stage` with the label `DNS` and returns `ApplyStatus` (a request that changes nothing stages nothing and returns `orbo.apply status`); validation errors are `invalid` with `fields`, nothing staged; `conflict` and `ops.<i>` rejections come from `orbo.apply` unchanged. The `set*` methods need the caller's `ubus_rpc_session`.

| Method | Arguments | Result |
| --- | --- | --- |
| `status` | | `DnsStatus`: settings (`filtering`, `schedule`, `update_at`, `allow`, `query_log`, `rebind_protection`, `max_domains`), every list with its download state (`status`: `ok`, `pending`, `error` with `error`, or `off` when neither filtering nor a group uses it; `domains`, `updated_at`, `checked_at`), `groups`, `domains` compiled into dnsmasq (`capped` when `max_domains` cut some), `upstream` (`mode`, `servers`, `doh` instances, `doh_available`, `doh_running`), today's `stats`, `updating`, `queued`, `last_update`, `next_update`, `cron`. UCI values are the caller's view (committed + staged); download state and counters are what the router runs. |
| `log` | `limit?: number` (1–200, default 50) | `DnsLog`: `enabled` (query log on), recent lookups newest first (`t`, `client` address, `type`, `domain`, `result`: `blocked`, `allowed`, `cached`, `local`), `top_blocked` today (10, with the client that asked most). `fields: { limit: "out-of-range" }`. |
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

`https-dns-proxy` is a dependency of `orbo` and Orbo owns its config. `uci-defaults/90-orbo` (every install and upgrade) undoes what the package's own defaults do on install (point every dnsmasq at the proxy, `dnsmasq_config_update '*'`, through its `doh_backup_*` options), sets `dnsmasq_config_update '-'`, `force_dns '0'` (no DNS redirect firewall rules) and `heartbeat_domain '-'` (no lookup of the package's heartbeat domain), and deletes every instance unless dnsmasq already forwards to 127.0.0.1#5053/#5054. With no instance nothing runs, so the proxy makes no request until DoH is turned on (wizard `encrypted` or `setUpstream`). The init script stays enabled so procd keeps its config trigger: applying a DoH change through `orbo.apply` starts or stops the instances, and `dhcp`'s trigger restarts dnsmasq. `apk del orbo` (postrm) moves dnsmasq off 127.0.0.1#5053/#5054 back to the ISP's servers, since apk removes the proxy with Orbo.

### Blocklists (no daemon)

- `uci-defaults/90-orbo` adds `* * * * * /usr/libexec/orbo-dns tick` to `/etc/crontabs/root` once (never twice); `apk del orbo` removes it, the RAM files and Orbo's dnsmasq options.
- Downloads are user-configured runtime requests: none happen until the user adds a list and turns filtering on (or a group uses it). A list is downloaded when it is in use and: never downloaded or its URL changed, its file is gone (after a reboot, lists live in RAM only), the schedule slot passed since the last attempt, "Update now" (`update`), or an hour after a failed attempt. Download: `uclient-fetch -T 30` piped through `head -c max_list_bytes+1`; a download that is too long (`too-large`), fails (`download-failed`), or has no domain (`empty`) is refused and **the previous list stays in use**.
- Parsing: hosts files (`0.0.0.0 a.example b.example`), plain domain lists, Adblock `||a.example^` (rules with options or paths are skipped), dnsmasq `address=/…/`, `local=/…/`, `server=/…/`; comments, IPs and `localhost`-style names are dropped; lower-cased, deduplicated, at most `max_domains` per list. Each list becomes `/tmp/orbo/dns/lists/<id>.txt` (one domain per line); state in `/tmp/orbo/dns/lists.json`.
- Compiling: the enabled lists, deduplicated and capped at `max_domains`, minus allowlisted domains (and their subdomains), become a dnsmasq servers-file: `server=/d/` per blocked domain (NXDOMAIN for it and its subdomains) and `server=/a/#` per allowlisted domain (forwarded as usual even under a blocked parent). The file is `<conf-dir>/.orbo-blocklist.servers` of the first dnsmasq section (default conf-dir `/tmp/dnsmasq.<section>.d`, which the init script creates and mounts into dnsmasq's jail; the dot keeps conf-dir from reading it as a config file), named by `dhcp.<section>.serversfile` while filtering is on, so turning filtering on or off goes through safe apply like any dnsmasq option. It is rewritten in place (the jail may bind-mount the file itself) only when its inputs change, then dnsmasq gets SIGHUP through procd (`service signal`), which re-reads a servers-file without a restart.
- Memory (512 MB devices): at most `max_list_bytes` (20 MiB) of download in `/tmp` at a time, list files hold only domains, and dnsmasq holds at most `max_domains` (300 000) entries, roughly 30 MB. The job reads files line by line and writes in 2000-line chunks.

### Counters and the query log

- Queries: `ubus call dnsmasq metrics` (dnsmasq's own ubus object, no signal): `dns_queries_forwarded + dns_local_answered + dns_auth_answered + dns_stale_answered`, i.e. every query answered (local answers include the cache, local names and blocked domains). These counters are cumulative since dnsmasq started; the job samples them once a minute into today's count (`/tmp/orbo/dns/stats.json`), counting from zero after a dnsmasq restart and starting over at local midnight. `status` adds what dnsmasq answered since the last sample. SIGUSR1 is not used: it only writes the statistics to syslog.
- Blocked: dnsmasq has no counter for them, so they come from the query log, only while the user turns it on (`blocked: null` otherwise; `blocked_since` when it started today). `query_log: true` sets `dhcp.<dnsmasq>.logqueries '1'` (`--log-queries=extra`) and `logfacility '/tmp/orbo-dns-query.log'`: dnsmasq then writes its log (DHCP messages included) to that file instead of syslog. Each minute the job reads the new lines (the last 1 MiB when the file grew past 2 MiB), then truncates the file (dnsmasq opened it `O_APPEND`). A query is matched to its answer by the serial number of the extra format; `config <d> is NXDOMAIN` (or `0.0.0.0`, `::`, `NODATA`) counts as blocked. Kept in `/tmp/orbo/dns/log.json`: the last 200 lookups, the day's top blocked domains (1000 at most, with up to 8 clients each), and at most 256 queries waiting for their answer. Turning the log off removes both options; the job deletes the file and the ring.

### Groups (parental controls, #58)

dnsmasq cannot filter per client or per DHCP tag: `dhcp-option` tags only change DHCP answers. A group is a set of extra lists for the devices that parental controls tag `<tag>`. The job compiles each group's lists (downloaded even when disabled globally) with the allowlist into `/tmp/orbo/dns/groups/<tag>.servers` (same format, same caps) and sends SIGHUP to every dnsmasq instance when one changes. To apply it, #58 runs a second dnsmasq instance for the tag, `dhcp.orbo_<tag>` with `serversfile '/tmp/orbo/dns/groups/<tag>.servers'`, `noresolv '1'`, `server '127.0.0.1#53'` (so the main instance's filtering and upstream still apply), its own `port`, and no DHCP (the `dhcp` sections need `instance` set to the main one); the tagged devices' DNS is steered to it (a firewall `redirect` of port 53 by `src_mac` to that port). `setGroup` and `group_path(tag)` / `groups_of()` in `orbo.dns` are the hook; the instance and redirect belong to #58.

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

### How a test runs (no daemon, never scheduled)

- **Only on explicit user action.** Nothing schedules a test: no cron line, no hotplug hook. `start` takes a lock (`/tmp/orbo/speedtest/lock`), writes the initial state and launches `/usr/libexec/orbo-speedtest run <iface>` through `sh -c '… &'`, so the ubus call returns at once. The runner releases the lock when it ends; a lock whose runner died (checked through `/proc/<pid>`) is taken over by the next `start`, and `status` then reports the dead run as `failed` / `interrupted`.
- A run (about 25 s with the defaults): 5 pings for idle latency, then download and upload for `duration` seconds each. Each direction runs in rounds of `streams` parallel `uclient-fetch` requests (download: GET `download_url` with `{bytes}` replaced by the request size; upload: POST of a file of zeros in `/tmp/orbo/speedtest`) while `ping` runs alongside for loaded latency. Request sizes adapt so a round takes about 2 s (64 KiB up to 50 MiB down, up to 8 MiB up and at most an eighth of the free memory for all upload streams, since `uclient-fetch` holds a POST body in memory). The first round is left out of the speed when the others cover a second. A direction stops at `limit_mb` MB.
- Progress and live speeds go to `/tmp/orbo/speedtest/state.json` after every round; `cancel` drops a flag file the runner checks between rounds.
- When a test ends, `/usr/libexec/orbo-event record` adds an event (#63): type `system`, `events.speedtest.done` (`iface`, `down` and `up` in Mbit/s, `grade`) or, as a warning, `events.speedtest.failed` (`iface`, `reason`). A cancelled test records nothing.
- A backup line (not the one with the lowest-metric default route) is tested with `mwan3 use <iface>` around each request and `ping -I <device>`.
- Results: the last 30 in RAM (`/tmp/orbo/speedtest/history.json`, mode 0600 in a 0700 directory). Persistence: `orbo.speedtest.persist` (default `0`); when `1`, the list is also written to `orbo.speedtest.db` (default `/etc/orbo/speedtest.json`, only file names under `/etc/orbo/` are accepted, mode 0600) after each test, so at most one flash write per test the user started. After a reboot the saved list is the history. `apk del orbo` removes the RAM data; the flash file stays, like the certificate.

### The speed test server: the one exception to "no runtime external requests"

Orbo makes no request to the internet on its own. The speed test is the **single exception**, and only because the user starts it (the UI shows the server and the data estimate before the run): during a test the router contacts the configured server. Defaults, in `/etc/config/orbo`:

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

## Later plugins

Each issue adds its methods here and in the contracts: `orbo.clients` (#40), `orbo.wifi` (#45), `orbo.wireguard` (#54), `orbo.schedules` (#58), `orbo.system` (#66), and the rest of `orbo.packages` (#68).

## Mock backend (demo build, e2e)

`ui/src/mock/` implements the same `Backend` in the browser with the demo home from the design boards. Sign in as `root` with any non-empty password except `wrong`. Safe apply is simulated as above, following `router/ucode/orbo-apply.uc`: checks are `pending` for 5 s then `ok`; a failing check stays `pending` for its grace period, then `fail`, shows `rolling-back` for 3 s and ends with `reason: "check:<id>"`; the countdown rolls back at 0 (`reason: "timeout"`). After a revert or rollback the changes are `staged` again with their labels, and `last` stays until the next change set ends. Keep and revert answer `conflict` when nothing is waiting or the apply belongs to another session. State lives in `sessionStorage` only. The demo build exposes `window.__orboDemo` (`reset`, `expireSession`, `failNextApply(check)`, `downBeforeApply(...checks)`, `applyFromOtherSession(changes?, timeout?)`, `fastForward(seconds)`, `firstRun()`: no root password, not configured) for e2e tests. The v0.2 wizard plugins are simulated in `ui/src/mock/wizard.ts`: `defaults` reads the demo home back as a plan that stages nothing, `stage` turns a plan into ops on the demo config, ports 1–6 are `wan`, `lan1`…`lan5` with port 3 as the request port, and `restore` accepts any gzip data and stages the demo identity.
