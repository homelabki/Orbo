# User guide

Orbo is a web interface for OpenWrt routers. It runs next to LuCI and changes the same settings, so you
can use either one (or both).

## First run

1. Install Orbo ([install.md](install.md)) and open `http://<router-ip>:8888` from a device on your
   home network. `https://<router-ip>:8889` works too; the browser warns once because the certificate
   is made by the router itself (accept it, or keep using 8888 on a trusted network).
2. Sign in with the router's `root` password (the same as SSH and LuCI). A fresh OpenWrt has none
   yet: set one first with `passwd` over SSH or in LuCI. The wizard's Password step lets you change
   it again.
3. The **setup wizard** opens on a router that has not been set up with Orbo. Eight short steps:
   Welcome, Password, Ports (what each Ethernet port is for: Internet, home, guest, smart home or
   off), Internet (DHCP, PPPoE, static, a second uplink for dual WAN, or Wi-Fi as the uplink), Local
   network, Wi-Fi, Time zone and name, Review. Nothing changes until you press **Apply** on Review,
   and even then the change is safe-applied (below). You can leave and come back: your answers stay
   until you finish. Settings › Setup wizard runs it again later.

## Safe apply: you cannot lock yourself out

Every change that touches the network is **staged** first: a banner says how many changes are
pending, and **Review** lists them in plain words. **Apply** sends them to the router, which keeps the
old settings for 60 seconds:

- The router checks itself (Internet up, home network up, Orbo reachable, DNS answering). If a check
  that worked before fails, it **rolls back by itself** right away.
- Orbo shows a countdown with **Keep changes** and **Revert now**. Press Keep once you see that
  everything still works.
- If nobody presses Keep (you lost the connection, closed the tab, changed the router's address),
  the router goes back to the old settings when the 60 seconds are over.

Reloading the page during the countdown is fine: Orbo reads the countdown back from the router.

## The screens

Search everything (screens, settings, devices) with **Ctrl+K** or **Cmd+K**.

| Screen | What it is for |
| --- | --- |
| **Dashboard** | One sentence on how things are, live download and upload, quick toggles (guest Wi-Fi, pause kids, ad blocking, VPN), the uplinks, the ports, the busiest devices, router health and alerts. |
| **Topology** | The network map: the Internet, this router, its ports and Wi-Fi bands, its mesh satellites with the link's signal and rate, and every device behind them. Map or list view. |
| **Clients** | Every device that is or was connected, with search and filters. Open one to rename it, give it a fixed IP, block it, limit its speed, put it on a schedule or wake it (Wake-on-LAN). |
| **Internet** | Your uplinks, dual WAN (failover or load balancing, with health checks), adding an uplink (Wi-Fi, 4G, PPPoE), repeater or bridge mode for a Wi-Fi uplink, signing in to hotel or café Wi-Fi (captive portals), Dynamic DNS and IPv6. |
| **LAN & VLANs** | What each port is for, the local networks (address, DHCP range, lease time), fixed addresses and VLANs. |
| **Wi-Fi** | Your Wi-Fi networks (home, guest, smart home): on/off, password, QR code to join, fast roaming (802.11r/k/v), the radios and a channel advisor that scans the neighbourhood. |
| **Firewall** | Who can reach whom, in plain words, port forwarding, UPnP and DMZ. Rules made in LuCI are shown read-only. |
| **VPN** | The WireGuard server for your phone and laptop (QR code or config file per device), and VPN clients (WireGuard, OpenVPN) for home devices, with a kill switch. |
| **DNS & filtering** | Encrypted DNS (DNS-over-HTTPS), ad and tracker blocklists, allowlist, top blocked domains and recent lookups. |
| **Parental** | Groups of devices with offline schedules, Pause now, and adult-content filtering. The router enforces it even when no browser is open. |
| **Traffic** | Usage over the last 24 hours or 30 days, per network and per device. |
| **QoS & speed test** | Smart queue management (SQM) against lag when the line is busy, the bufferbloat grade, and a speed test. |
| **Logs** | Events in plain words (Internet went down, new device, blocked attempt…) and the live system log. |
| **Settings** | Password and SSH, HTTPS, how long you stay signed in, router name, time zone, theme, language, quick toggles, setup wizard, About. |
| **Maintenance** | Backup and restore, firmware upgrade, scheduled restart, restart, factory reset. |
| **Packages** | Installed packages, updates, search and install from the OpenWrt feeds, Orbo's optional features. |

If a feature's package is missing (removed by hand, or optional like per-device traffic history),
its screen shows what the package does, its size and an **Install** button instead of an error.

## Repeater or bridge: sharing a Wi-Fi uplink

When the router gets its internet from another Wi-Fi (the ISP box's, a neighbour's), it can share it in two ways.
Choose in the setup wizard (Internet › Join a Wi-Fi network) or on the **Internet** screen.

- **Repeater** (the router's own network): the router keeps its own addresses (for example 192.168.1.x), hands them
  out and shares the internet with NAT. Every Orbo feature works.
- **Bridge** (the box's network): devices on the router's Ethernet ports and Wi-Fi get their addresses from the box,
  as if plugged into it; the box sees them and they see its devices. The router uses relayd, a pseudo-bridge that
  works with any box (Orbo offers to install it). Orbo's own address on the box's network comes from the box: find
  the router's name in the box's list of connected devices. Orbo also keeps a fallback address on the LAN ports
  (192.168.254.1 by default) for a computer set to a fixed address such as 192.168.254.2.

Switching applies with a 5 minute rollback: unplug and plug back your computer's cable (or turn its Wi-Fi off and on)
so it gets a new address, open Orbo at the address shown, and press **Keep changes**. **Back to router mode** on the
Internet screen undoes it.

Bridge mode limits: IPv6 is not relayed (IPv4 only); multicast discovery (mDNS, AirPlay, Chromecast, printers found by
name) may not cross between the box's Wi-Fi and the router's ports; devices with several addresses (virtual machines)
or protocols other than IPv4 may not work; parental controls, traffic and DNS filtering see less, since the box hands
out the addresses. A true Wi-Fi bridge (WDS, 4-address mode) is not offered: most ISP boxes refuse it.

## Satellites: extending the Wi-Fi with a second Orbo router

A second router running Orbo can extend the Wi-Fi as a satellite (mesh). On the main router, open **Wi-Fi ›
Satellites (mesh)**: install the mesh Wi-Fi package when asked (it replaces the standard one; the Wi-Fi restarts
for a few seconds), pick the radio for the mesh link (5 GHz is faster, 2.4 GHz reaches further) and turn mesh on.
The radio moves to a fixed channel. Once applied, copy the pairing code.

On the satellite, choose **Satellite of another Orbo router** in the setup wizard (Internet step) or on the
**Internet** screen, paste the code and pick the link: **Wi-Fi mesh** (an 802.11s link on the main router's
channel) or **Cable** (from a LAN port of the main router into any port of the satellite). The satellite then
gets its address from the main router, stops its own DHCP, makes every port a LAN port and serves the main
router's Home Wi-Fi with fast roaming; Guest and Smart home Wi-Fi stay on the main router. Like bridge mode, it
applies with a 5 minute rollback and a guide to find Orbo again (the main router's device list, or the fallback
address `192.168.254.1` with a fixed address on the computer). The map shows each satellite with the link's
signal and rate. A radio whose driver cannot mesh is named on the Wi-Fi screen; a cable always works.

Fast roaming (802.11r and k, and v with the mesh package) can also be turned on per network on its own, for
several access points with the same name.

## Themes and language

Orbo follows the light or dark setting of your device; Settings › Appearance can force one. The
language is English by default; Settings › Appearance › Language switches to French (Français).

## Try it without a router

The demo (`npm run dev:demo` in `ui/`, or the published demo site) is the same UI with a simulated
router. The password is `demo`. Nothing you do there leaves the browser.

See also [troubleshooting.md](troubleshooting.md).
