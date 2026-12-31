# Security policy

Orbo runs on routers with root privileges, so security reports get priority.

## Reporting a vulnerability

Please **do not open a public issue**. Report privately through [GitHub security advisories](https://github.com/homelabki/Orbo/security/advisories/new). Include the Orbo and OpenWrt versions, the device, steps to reproduce and the impact.

We aim to acknowledge within 3 days and to ship a fix or mitigation within 30 days for high-severity issues. We credit reporters unless they prefer otherwise.

## Supported versions

| Version | Supported |
| --- | --- |
| latest release | yes |
| older releases | no, please upgrade |

## Scope and design notes

- Orbo signs in through rpcd `session.login` (root, or an account from Settings › Accounts, admin or read-only, shared with LuCI) and uses rpcd ACLs scoped to what the UI needs (`router/acl/`).
- Two-step sign-in (optional, per account) is enforced by rpcd's ACLs for everything of Orbo's, not by the UI. It does not cover LuCI or SSH, which keep the password alone and can turn it off ([docs/api.md](docs/api.md)).
- The UI is served by a dedicated uhttpd instance on 8888 (HTTP) and 8889 (HTTPS, self-signed certificate generated at install). LuCI's instance is untouched.
- No telemetry. The router reaches the Internet for Orbo only for what the user starts or turns on (packages, firmware upgrade, blocklists, notifications, remote backups, Home Assistant, Tailscale, the speed test, the public address lookup and the captive portal check); see the end of the [README](README.md).
- Release `.apk` files and the apk repository index are signed; the private key lives only in GitHub Actions secrets, the public key is `keys/orbo.pem`.
