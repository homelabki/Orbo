# Changelog

## 1.0.1 (2026-12-03)

[Compare v1.0.0...v1.0.1](https://github.com/homelabki/Orbo/compare/v1.0.0...v1.0.1)

No change to Orbo on the router. v1.0.0 could not publish its apk feed; this release does, so `apk update && apk add orbo` from [the feed](https://github.com/homelabki/Orbo/blob/v1.0.1/docs/install.md) works.

### Fixes

- **ci:** publish-pages.sh finds gh-pages with actions/checkout v7 ([#194](https://github.com/homelabki/Orbo/pull/194))

## 1.0.0 (2026-12-03)

First release. Orbo is a web interface for OpenWrt 25.12 routers that installs next to LuCI as one `apk` package and answers on ports 8888 (HTTP) and 8889 (HTTPS), LAN only.

### Features

- **Setup wizard**: admin password and SSH key-only access, port roles on the front panel, single or dual WAN, Wi-Fi uplink or repeater mode, LAN, Wi-Fi, restore from a backup.
- **Safe apply** on every change: review, apply, health check, automatic rollback after 60 s unless you keep it.
- **Dashboard and network map**: live throughput, ports, top clients, alerts.
- **Clients**: rename, fixed IP, block, speed limits, schedules and pause, Wake-on-LAN.
- **Internet**: dual WAN with failover or load balancing (mwan3), Wi-Fi uplink with captive portal sign-in, 4G and PPPoE, Dynamic DNS, IPv6.
- **LAN and VLANs** with the port roles editor; **Wi-Fi** with QR codes, a scan and a channel advisor.
- **Firewall**: zones, port forwarding, UPnP, DMZ. **WireGuard VPN** server with QR codes, and client tunnels.
- **DNS**: DNS-over-HTTPS, blocklists and allowlist, recent lookups. **Parental controls**: groups, schedules, pause.
- **Traffic** history per device, **apps** (with netifyd), **smart queue (SQM)** and a **speed test** with a bufferbloat grade.
- **USB storage** sharing over SMB and DLNA, **packages**, **logs and events**, **backup, restore, firmware upgrade** and scheduled restart.
- Search with Ctrl/Cmd+K, light and dark themes, phone to desktop, keyboard accessible, English and French.

### Install

See [docs/install.md](https://github.com/homelabki/Orbo/blob/v1.0.0/docs/install.md): trust the signing key (fingerprint below), add the feed, `apk add orbo`.

### Known limits

- Tested in QEMU on every change (OpenWrt 25.12 armsr/armv8 and x86/64), not yet on a real router ([#69](https://github.com/homelabki/Orbo/issues/69)).
- Captive portal sign-in has not been tried on a real hotspot.
