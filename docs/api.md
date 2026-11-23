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

## Later plugins

Each issue adds its methods here and in the contracts: `orbo.wizard` (#35), `orbo.ports` (#25), `orbo.clients` (#40), `orbo.traffic` (#41), `orbo.wifi` (#45), `orbo.wireguard` (#54), `orbo.dns` (#56), `orbo.schedules` (#58), `orbo.speedtest` (#61), `orbo.events` (#63), `orbo.system` (#66), and the rest of `orbo.packages` (#68).

## Mock backend (demo build, e2e)

`ui/src/mock/` implements the same `Backend` in the browser with the demo home from the design boards. Sign in as `root` with any non-empty password except `wrong`. Safe apply is simulated as above, following `router/ucode/orbo-apply.uc`: checks are `pending` for 5 s then `ok`; a failing check stays `pending` for its grace period, then `fail`, shows `rolling-back` for 3 s and ends with `reason: "check:<id>"`; the countdown rolls back at 0 (`reason: "timeout"`). After a revert or rollback the changes are `staged` again with their labels, and `last` stays until the next change set ends. Keep and revert answer `conflict` when nothing is waiting or the apply belongs to another session. State lives in `sessionStorage` only. The demo build exposes `window.__orboDemo` (`reset`, `expireSession`, `failNextApply(check)`, `downBeforeApply(...checks)`, `applyFromOtherSession(changes?, timeout?)`, `fastForward(seconds)`) for e2e tests.
