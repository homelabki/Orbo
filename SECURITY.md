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

- Orbo authenticates through rpcd `session.login` as root and uses rpcd ACLs scoped to what the UI needs (`router/acl/`).
- The UI is served by a dedicated uhttpd instance on 8888 (HTTP) and 8889 (HTTPS, self-signed certificate generated at install). LuCI's instance is untouched.
- Orbo makes no outbound network calls except the opt-in update check to downloads.openwrt.org.
- Release `.apk` files and the apk repository index are signed; the signing key lives only in GitHub Actions secrets.
