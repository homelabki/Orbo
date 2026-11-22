# API contracts

The UI talks to the router only through `POST /ubus` (JSON-RPC 2.0, uhttpd-mod-ubus) on the Orbo uhttpd instance. Every call is listed here. TypeScript types live in [`ui/src/api/types.ts`](../ui/src/api/types.ts), the `Backend` interface in [`ui/src/api/contract.ts`](../ui/src/api/contract.ts).

Rules:

- Screens use `backend` from `$api`, never raw ubus calls.
- Every method resolves to `Result<T>`: `{ ok: true, data }` or `{ ok: false, error: { kind, message, call, code, fields } }`. `kind` is one of `session-expired`, `permission-denied`, `not-found`, `invalid`, `conflict`, `timeout`, `network`, `unknown`.
- `session-expired` (JSON-RPC `-32002` with a session) clears the session and fires `backend.session.onExpired` handlers.
- uhttpd-mod-ubus adds `ubus_rpc_session` to the arguments of every call, so `orbo.*` plugins know the caller's session and can call `uci` on its behalf.
- Adding a method: extend `contract.ts` and `types.ts`, list it here, implement it in both backends, and add the narrowest ACL entry to `router/acl/orbo.json` (`ui/src/api/acl.test.ts` checks that this table and the ACL match exactly).
- UCI configs the UI may read and write (ACL `uci` scope): `dhcp`, `firewall`, `network`, `orbo`, `system`, `wireless`. A feature that edits another config adds it there.

## OpenWrt objects

| Backend method | ubus call | Arguments | Result |
| --- | --- | --- | --- |
| `session.login` | `session login` | `username`, `password`, `timeout: 1800` | `Session` |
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

File `router/ucode/orbo-apply.uc`. All methods return `ApplyStatus` unless noted.

| Method | Arguments | Behaviour |
| --- | --- | --- |
| `stage` | `ops: ChangeOp[]`, `label?: string` | Applies the ops to the caller's rpcd UCI delta (same as `uci set/add/delete/order`). Validates all ops first; nothing is staged if one fails (`invalid` with `fields`). Remembers `label` for `diff`. Fails with `conflict` while `state` is `applying` or `confirming`. |
| `diff` | | `{ changes: PendingChange[] }`: `uci changes` for every config, with labels. |
| `discard` | | `uci revert` on every changed config. |
| `apply` | `timeout?: number` (default 60, 30–300) | `uci apply` with `rollback: true` and `timeout`, then starts the health checks. Returns `state: "confirming"` with `seconds_left`. |
| `status` | | Current state. While confirming: `seconds_left` from the router clock and the `checks` (`wan`, `lan`, `ui`, `dns`). If a required check fails, the plugin calls `uci rollback` before the timer ends and `last.outcome` becomes `rolled-back` with `reason: "check:<id>"`. |
| `keep` | | `uci confirm`. `last.outcome = "kept"`. |
| `revert` | | `uci rollback`. `last.outcome = "reverted"`. |

Validation errors from `stage` put one entry per bad option in `fields`, keyed `config.section.option` (or `config.section` / `config` for a missing section or config), with i18n key suffixes as values: `{ "wireless.home_5g.key": "too-short" }`.

The state lives in `/var/run/orbo/apply.json` so a page reload (same session) or a second tab reads it back. If nobody calls `keep`, rpcd's own rollback timer reverts the change (`last.outcome = "rolled-back"`, `reason: "timeout"`).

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

## Later plugins

Each issue adds its methods here and in the contracts: `orbo.wizard` (#35), `orbo.ports` (#25), `orbo.clients` (#40), `orbo.traffic` (#41), `orbo.wifi` (#45), `orbo.wireguard` (#54), `orbo.dns` (#56), `orbo.schedules` (#58), `orbo.speedtest` (#61), `orbo.events` (#63), `orbo.system` (#66), and the rest of `orbo.packages` (#68).

## Mock backend (demo build, e2e)

`ui/src/mock/` implements the same `Backend` in the browser with the demo home from the design boards. Sign in as `root` with any non-empty password except `wrong`. Safe apply is simulated as above: checks turn `ok` over about 3 s, the countdown rolls back at 0 (`reason: "timeout"`), and a failed check shows `rolling-back` for 3 s before `reason: "check:<id>"`. State lives in `sessionStorage` only. The demo build exposes `window.__orboDemo` (`reset`, `expireSession`, `failNextApply(check)`, `fastForward(seconds)`) for e2e tests.
