# Changelog

## 1.9.0 (2027-01-01)

[Compare v1.8.0...v1.9.0](https://github.com/homelabki/Orbo/compare/v1.8.0...v1.9.0)

**Orbo can take the place of a French provider's box, and has a port for the TV box. Experimental: nobody has tried any of it on a real line yet.** **Internet:** Orange, Bouygues Telecom, SFR / RED and Free, in the Internet page and the setup wizard. Everything stays off until you pick a provider, and choosing DHCP goes back. **TV:** with Orange or Bouygues, give a port the "TV box" role; the box gets a network of its own, apart from your devices. **Any provider:** a VLAN and a MAC address on a DHCP uplink. **Public address:** each uplink can show its external address, provider, country and approximate city. Nothing is asked until you press "Look up" or turn on automatic updates; the router then asks RIPEstat (RIPE NCC).

**Before you replace your box:** keep it, since plugging it back in is the way back. The fibre adapter (ONT) is set up separately, not by Orbo. The box's phone does not work, nor does TV with SFR and Free; replay may not work with Orange and Bouygues. Free needs its own optical unit on 10G-EPON lines. Some Bouygues users report IPv4 cuts about every two hours with other routers. Many SFR lines share their IPv4 address, and so does Free by default, which limits port forwards. Go back to DHCP **before removing Orbo**. Backups contain the value Orange uses to recognise you: keep them private. **Fixed:** a speed test started right after another could be refused. **If you have one of these lines,** please tell us in [#425](https://github.com/homelabki/Orbo/issues/425) whether it works, without your login, password, serial number or public address.

### Features

- experimental profile for Free, IPv4 in an IPv6 tunnel ([#425](https://github.com/homelabki/Orbo/pull/425)) ([#433](https://github.com/homelabki/Orbo/pull/433))
- **router:** Bouygues Telecom's TV service on the TV box port (experimental) ([#434](https://github.com/homelabki/Orbo/pull/434))
- **router:** experimental Bouygues Telecom and SFR / RED profiles ([#431](https://github.com/homelabki/Orbo/pull/431))
- **router:** a port for the TV box, with Orange's TV service (experimental) ([#432](https://github.com/homelabki/Orbo/pull/432))
- **router:** experimental Orange (France) profile, VLAN and MAC address on DHCP uplinks ([#428](https://github.com/homelabki/Orbo/pull/428))
- **router:** what is known about each uplink's public address ([#426](https://github.com/homelabki/Orbo/pull/426)) ([#427](https://github.com/homelabki/Orbo/pull/427))

### Fixes

- **router:** the Orange authentication value stays out of the system log ([#436](https://github.com/homelabki/Orbo/pull/436))
- **router:** a speed test gives its lock back with its last state ([#437](https://github.com/homelabki/Orbo/pull/437))

## 1.8.0 (2026-12-31)

[Compare v1.7.0...v1.8.0](https://github.com/homelabki/Orbo/compare/v1.7.0...v1.8.0)

**Orbo now runs on switches, access points and small devices, not only on routers.** New features are off until you turn them on unless noted. **Switches:** a switch mode with a network per port and a front panel for up to 52 ports; PoE per port, with a restart for a frozen access point or camera. **Every architecture:** checked in virtual machines on MIPS (both byte orders), 32-bit ARM, arm64 and x86; a device needs OpenWrt 25.12, 128 MB of RAM and 16 MB of flash. **Lighter package:** dual WAN, SQM, WireGuard and encrypted DNS are installed on routers only. **Wi-Fi:** several passwords on one network, one per person or device, each leading to Home, Guest or Smart home (WPA2 only; leading to another network depends on the Wi-Fi chip, and ath11k and ath12k cannot). **Security:** two-step sign-in with a 6-digit code, and a page that lists what is open from the Internet (always there). **Watching over the network:** cable health (on by default), scheduled speed tests, a weekly summary, a history of changes with undo (on by default). **Access points and switches:** updated from the main router, one at a time. **Lights:** off, off at night, or blinking to find a device.

**Before you update a router:** keep it connected to the Internet. The four router packages are removed and put back during the update; if a download fails, Orbo tries again by itself, and dual WAN, SQM, VPN and encrypted DNS wait until then. Do not start this update through the router's own VPN. **Good to know:** two-step sign-in protects Orbo, not LuCI or SSH; turn it off before going back to an older version. Update each access point by hand once to 1.8, then turn on updates from the main router there. Fast roaming is turned off on a network where a password leads elsewhere. **Fixed:** installing the encrypted DNS package could turn it on by itself; Guest and Smart home behind a mesh satellite could stay cut off after a network restart (update both routers). **Not yet tried on real hardware:** all of the above, in particular real switches, PoE, damaged cables, Wi-Fi passwords over the air and updating access points from the main router. Start with one device.

### Features

- **router:** every architecture and small devices, with measured minimums ([#403](https://github.com/homelabki/Orbo/pull/403)) ([#416](https://github.com/homelabki/Orbo/pull/416))
- **router:** PoE per port: power, on/off, restart a frozen device ([#402](https://github.com/homelabki/Orbo/pull/402)) ([#418](https://github.com/homelabki/Orbo/pull/418))
- **router:** Wi-Fi passwords per device or person ([#392](https://github.com/homelabki/Orbo/pull/392)) ([#411](https://github.com/homelabki/Orbo/pull/411))
- **router:** cable health, slow links, errors and loops ([#393](https://github.com/homelabki/Orbo/pull/393)) ([#407](https://github.com/homelabki/Orbo/pull/407))
- **router:** two-step sign-in, enforced by rpcd ([#395](https://github.com/homelabki/Orbo/pull/395)) ([#410](https://github.com/homelabki/Orbo/pull/410))
- **router:** change history with undo ([#399](https://github.com/homelabki/Orbo/pull/399)) ([#412](https://github.com/homelabki/Orbo/pull/412))
- **router:** switch mode, Orbo on a managed switch ([#401](https://github.com/homelabki/Orbo/pull/401)) ([#413](https://github.com/homelabki/Orbo/pull/413))
- **router:** scheduled speed test with an alert under the promised speed ([#405](https://github.com/homelabki/Orbo/pull/405))
- **packaging:** dual WAN, SQM, WireGuard and encrypted DNS packages only on a router ([#403](https://github.com/homelabki/Orbo/pull/403)) ([#414](https://github.com/homelabki/Orbo/pull/414))
- **router:** device lights off, off at night, or blinking to find it ([#400](https://github.com/homelabki/Orbo/pull/400)) ([#404](https://github.com/homelabki/Orbo/pull/404))
- **router:** what is open from the Internet, with an opinion on each ([#396](https://github.com/homelabki/Orbo/pull/396)) ([#409](https://github.com/homelabki/Orbo/pull/409))
- **router:** update access points from the main router, one at a time ([#394](https://github.com/homelabki/Orbo/pull/394)) ([#406](https://github.com/homelabki/Orbo/pull/406))
- **router:** weekly summary by ntfy, Telegram or e-mail ([#398](https://github.com/homelabki/Orbo/pull/398)) ([#408](https://github.com/homelabki/Orbo/pull/408))

### Fixes

- **router:** Guest and Smart home on mesh satellites keep working after a LAN restart ([#419](https://github.com/homelabki/Orbo/issues/419)) ([#422](https://github.com/homelabki/Orbo/pull/422))
- **ci:** retry cut package downloads in the QEMU suite ([#417](https://github.com/homelabki/Orbo/pull/417))

### Other

- **ui:** dev dependencies, Svelte 5.63 with declaration tags ([#421](https://github.com/homelabki/Orbo/pull/421))
- two tests no longer depend on the exact second ([#420](https://github.com/homelabki/Orbo/pull/420))

## 1.7.0 (2026-12-26)

[Compare v1.6.0...v1.7.0](https://github.com/homelabki/Orbo/compare/v1.6.0...v1.7.0)

New, and off until you turn it on unless noted. **Wi-Fi:** temporary guest access with a QR code that ends by itself; schedules that turn a network off at night; a channel plan across your own access points. **Devices:** approve new devices before they get Internet (Clients); find Chromecast, AirPlay and printers on the Smart home network from Home (Firewall); local names such as `nas.lan` (DNS). **Internet:** a monthly data allowance per connection, with alerts at 80% and 100% and an optional cut-off; blocking of known malicious addresses with banIP, installed on demand (Firewall). **Dashboard:** the router's temperature, always shown when the hardware has a sensor. **Experimental:** Guest and Smart home on satellites over the Wi-Fi mesh link. **Fixed:** installing the mesh package from Orbo very likely failed since 1.2.0; a port given the Guest or Smart home role could stay cut off; bridge mode could relay nothing right after its package was installed. **Good to know:** update every access point too, one still on 1.6.0 shows "No answer" in the channel plan; if you use notifications, the new data allowance and temperature alerts are on until you turn them off; the casting feature opens Smart home to Home by default (not the other way), with a switch; banIP downloads its lists from their publishers, and most of them are free for private use only. **Not yet tried on real hardware:** everything that involves real radios, two routers, a 4G modem or casting devices, and approval of new devices with hardware flow offloading. **To get it:** Settings › About › Check for updates, then Update Orbo, on the main router and on each access point.

### Features

- **router:** find casting devices and printers across networks ([#362](https://github.com/homelabki/Orbo/pull/362)) ([#379](https://github.com/homelabki/Orbo/pull/379))
- **router:** Guest and Smart home over the Wi-Fi mesh link, experimental ([#367](https://github.com/homelabki/Orbo/pull/367)) ([#378](https://github.com/homelabki/Orbo/pull/378))
- **router:** monthly data allowance per uplink, with alerts and an optional cut-off ([#363](https://github.com/homelabki/Orbo/pull/363)) ([#385](https://github.com/homelabki/Orbo/pull/385))
- **router:** channel plan across your own access points ([#356](https://github.com/homelabki/Orbo/pull/356)) ([#383](https://github.com/homelabki/Orbo/pull/383))
- **router:** block known malicious addresses with banIP, optional ([#364](https://github.com/homelabki/Orbo/pull/364)) ([#384](https://github.com/homelabki/Orbo/pull/384))
- **router:** approve new devices before they get Internet ([#358](https://github.com/homelabki/Orbo/pull/358)) ([#382](https://github.com/homelabki/Orbo/pull/382))
- **router:** Wi-Fi schedules, turn a network off at night ([#360](https://github.com/homelabki/Orbo/pull/360)) ([#381](https://github.com/homelabki/Orbo/pull/381))
- **router:** local names, nas.lan and printer.lan ([#361](https://github.com/homelabki/Orbo/pull/361)) ([#377](https://github.com/homelabki/Orbo/pull/377))
- **router:** temporary guest access with an expiring QR code ([#359](https://github.com/homelabki/Orbo/pull/359)) ([#380](https://github.com/homelabki/Orbo/pull/380))
- **router:** router temperature in the health card ([#365](https://github.com/homelabki/Orbo/pull/365)) ([#375](https://github.com/homelabki/Orbo/pull/375))

### Fixes

- **router:** guest ports on their own bridge, bridge mode right after installing relayd ([#387](https://github.com/homelabki/Orbo/issues/387), [#388](https://github.com/homelabki/Orbo/issues/388)) ([#389](https://github.com/homelabki/Orbo/pull/389))

### Other

- **ui:** npm audit fix (cross-spawn, minimatch) ([#386](https://github.com/homelabki/Orbo/pull/386))
- **ui:** bump the dev-dependencies group (9 updates) ([#376](https://github.com/homelabki/Orbo/pull/376))

## 1.6.0 (2026-12-14)

[Compare v1.5.0...v1.6.0](https://github.com/homelabki/Orbo/compare/v1.5.0...v1.6.0)

New, for homes with several Orbo routers: **Guest and Smart home Wi-Fi on access points** and satellites linked by a cable, with the main router's addresses and firewall (LAN & VLANs › VLANs). **One place for the Wi-Fi name and password**: an access point or satellite can follow the main router's Wi-Fi settings within about a minute, encrypted with its own key, and goes back by itself if a change cuts it off (Wi-Fi screen). **Wi-Fi quality per device**: signal and speed over 24 hours, moves between bands and access points, and a plain sentence for weak spots. **Why isn't it working?** (Internet screen and device pages): a step-by-step check that says where the connection breaks and what to do, with ping, traceroute and DNS lookup. **Good to know:** an access point that follows the main router also takes its fast roaming setting; and the main router gets one more method reachable without a sign-in on the local network, which answers only to the key of an access point you added. **Not yet tried on real hardware:** everything that involves two routers or real Wi-Fi devices. Start with one access point. **To get it:** Settings › About › Check for updates, then Update Orbo, on the main router and on each access point.

### Features

- **router:** guided connection check, "Why isn't it working?" ([#357](https://github.com/homelabki/Orbo/pull/357)) ([#372](https://github.com/homelabki/Orbo/pull/372))
- **router:** Wi-Fi quality across access points ([#355](https://github.com/homelabki/Orbo/pull/355)) ([#371](https://github.com/homelabki/Orbo/pull/371))
- **router:** Wi-Fi quality per device on this router's own Wi-Fi ([#355](https://github.com/homelabki/Orbo/pull/355)) ([#370](https://github.com/homelabki/Orbo/pull/370))
- **router:** access points follow the main router's Wi-Fi settings ([#354](https://github.com/homelabki/Orbo/pull/354)) ([#369](https://github.com/homelabki/Orbo/pull/369))
- **router:** Guest and Smart home Wi-Fi on wired satellites ([#353](https://github.com/homelabki/Orbo/pull/353)) ([#368](https://github.com/homelabki/Orbo/pull/368))
- **router:** Guest and Smart home Wi-Fi on wired access points ([#353](https://github.com/homelabki/Orbo/pull/353)) ([#366](https://github.com/homelabki/Orbo/pull/366))

## 1.5.0 (2026-12-07)

[Compare v1.4.1...v1.5.0](https://github.com/homelabki/Orbo/compare/v1.4.1...v1.5.0)

New: **Access point mode** (setup wizard › Internet, or the Internet screen): an Orbo router plugged behind any router (another Orbo, the ISP box) only serves its own Wi-Fi, with fast roaming, its address from the upstream router, every port LAN; Guest and Smart home Wi-Fi stay off for now. **Access points in Clients**: other Orbo routers, satellites and Aruba, Ubiquiti, Ruckus, Meraki, EnGenius or Cambium devices get an access point icon, a filter and a card that opens their interface; any device can be marked or unmarked by hand. Release notes now give package sizes in MB. **Not yet tried on real hardware:** access point mode with several APs, and how fast another Orbo shows up as an access point. **To get it:** Settings › About › Check for updates, then Update Orbo.

### Features

- **router:** recognise access points, access point card in Clients ([#350](https://github.com/homelabki/Orbo/pull/350))
- **router:** access point mode, a wired AP behind any router ([#349](https://github.com/homelabki/Orbo/pull/349))

### Other

- **ci:** UI budget 600 KB, package sizes in MB in release notes ([#348](https://github.com/homelabki/Orbo/pull/348))

## 1.4.1 (2026-12-07)

[Compare v1.4.0...v1.4.1](https://github.com/homelabki/Orbo/compare/v1.4.0...v1.4.1)

Maintenance: the web interface is rebuilt with up-to-date tooling (Svelte 5.60, Vite 8.4.1); no behavior change. **To get it:** Settings › About › Check for updates, then Update Orbo.

### Other

- **ui:** Bump the dev-dependencies group in /ui with 8 updates ([#342](https://github.com/homelabki/Orbo/pull/342))

## 1.4.0 (2026-12-06)

[Compare v1.3.0...v1.4.0](https://github.com/homelabki/Orbo/compare/v1.3.0...v1.4.0)

New: a **Family** account role (Settings › Accounts) that can only pause and resume parental-control groups, from a small phone-friendly view, and nothing else in Orbo or LuCI. Fixes: background jobs just started (apk installs, Tailscale login, Terminal stop) are no longer taken for dead. Also a cleanup of the whole repository (shared request and file helpers in the router plugins, dead code and duplicates removed in the UI, docs brought up to date); no behavior change. **To get it:** Settings › About › Check for updates, then Update Orbo.

### Features

- **router:** family account role, pause/resume parental groups only ([#338](https://github.com/homelabki/Orbo/pull/338))

### Fixes

- **router:** one young-job grace for detached jobs (orbo.proc alive) ([#340](https://github.com/homelabki/Orbo/pull/340))

### Other

- **router:** tailscale login state without a race ([#335](https://github.com/homelabki/Orbo/pull/335)) ([#337](https://github.com/homelabki/Orbo/pull/337))
- **ui:** demo's "today" events at any hour of the day ([#333](https://github.com/homelabki/Orbo/pull/333)) ([#336](https://github.com/homelabki/Orbo/pull/336))
- **router:** shared file helpers and ubus caller, cron helpers, dead code ([#334](https://github.com/homelabki/Orbo/pull/334))
- **router:** shared request plumbing for the rpcd plugins (orbo.rpc) ([#329](https://github.com/homelabki/Orbo/pull/329))
- **ui:** split ClientDetail's schedule and usage cards, type readConfigs ([#331](https://github.com/homelabki/Orbo/pull/331))
- date when the repository went public ([#325](https://github.com/homelabki/Orbo/pull/325)) ([#332](https://github.com/homelabki/Orbo/pull/332))
- drop bootstrap checks, share the feed smoke test and runner prerequisites ([#327](https://github.com/homelabki/Orbo/pull/327))
- **ui:** remove dead code and merge duplicated helpers ([#330](https://github.com/homelabki/Orbo/pull/330))
- bring README, CONTRIBUTING, SECURITY and docs in line with 1.3 ([#328](https://github.com/homelabki/Orbo/pull/328))

## 1.3.0 (2026-12-05)

[Compare v1.2.2...v1.3.0](https://github.com/homelabki/Orbo/compare/v1.2.2...v1.3.0)

Feedback from a real RBR350: up to 8 quick toggles (main Wi-Fi, Tailscale, UPnP, VPN clients) reordered by dragging, a live per-second Throughput chart (Live, 1 h, 24 h), Connection quality down to live seconds with dots and tooltips, a speed test on the Internet page, one view of the ports, device names always on the map, and the router reachable as `<hostname>.local` (umdns). Fixes: the Terminal opens again (1.2.2 sent an argument rpcd refused) and offers to install `orbo-ttyd` where OpenWrt's ttyd cannot run; live rates on the uplink panel, per-device "Speed now" and wired devices' addresses in bridge mode. **To get it:** Settings › About › Check for updates, then Update Orbo.

### Features

- **ui:** more quick toggles, drag to reorder ([#307](https://github.com/homelabki/Orbo/pull/307)) ([#319](https://github.com/homelabki/Orbo/pull/319))
- **router:** advertise the router over mDNS so <hostname>.local works ([#324](https://github.com/homelabki/Orbo/pull/324))
- **ui:** connection quality in minutes and live seconds, dots and tooltips ([#308](https://github.com/homelabki/Orbo/pull/308)) ([#320](https://github.com/homelabki/Orbo/pull/320))
- **ui:** live per-second throughput chart with 1 h and 24 h ([#311](https://github.com/homelabki/Orbo/pull/311)) ([#322](https://github.com/homelabki/Orbo/pull/322))
- **ui:** one view of the ports on the dashboard ([#313](https://github.com/homelabki/Orbo/pull/313))
- **ui:** Topology always shows device names ([#315](https://github.com/homelabki/Orbo/pull/315)) ([#318](https://github.com/homelabki/Orbo/pull/318))
- **ui:** speed test button on the Internet page, per line ([#309](https://github.com/homelabki/Orbo/pull/309)) ([#314](https://github.com/homelabki/Orbo/pull/314))

### Fixes

- **router:** Terminal opens again (host argument) and offers orbo-ttyd next to OpenWrt's ttyd ([#321](https://github.com/homelabki/Orbo/pull/321))
- **ui:** live rates on the uplink panel and per-client speed now ([#316](https://github.com/homelabki/Orbo/pull/316)) ([#323](https://github.com/homelabki/Orbo/pull/323))

## 1.2.2 (2026-12-05)

[Compare v1.2.1...v1.2.2](https://github.com/homelabki/Orbo/compare/v1.2.1...v1.2.2)

The Terminal works on the OpenWrt snapshot: Orbo now uses its own `orbo-ttyd` (stock ttyd exits at once there, #271) and works in bridge mode. Also: a router mode selector on the Internet page, the Wi-Fi uplink's link rate, DNS statistics (most looked-up domains, per device), an iPad layout, editing the Wi-Fi uplink in place with a choice of band, one "Devices & ports" card, the sign-in page check only when the Wi-Fi stops working, and quick toggles customized in a side sheet on the dashboard. **On a router that already has stock ttyd:** `apk add orbo-ttyd`.

### Features

- **ui:** router mode selector on the Internet page ([#290](https://github.com/homelabki/Orbo/issues/290)) ([#302](https://github.com/homelabki/Orbo/pull/302))
- **router:** Terminal uses orbo-ttyd, says why ttyd stopped, works in bridge mode ([#284](https://github.com/homelabki/Orbo/issues/284)) ([#295](https://github.com/homelabki/Orbo/pull/295))
- **router:** Wi-Fi uplink link rate when no speed test measured it ([#292](https://github.com/homelabki/Orbo/issues/292)) ([#301](https://github.com/homelabki/Orbo/pull/301))
- **ui:** customize quick toggles in a side sheet, not in Settings ([#287](https://github.com/homelabki/Orbo/issues/287)) ([#300](https://github.com/homelabki/Orbo/pull/300))
- **router:** DNS statistics over 24 h and 7 days, per device ([#294](https://github.com/homelabki/Orbo/issues/294)) ([#304](https://github.com/homelabki/Orbo/pull/304))
- **ui:** Wi-Fi uplink edit in place and band choice ([#286](https://github.com/homelabki/Orbo/issues/286)) ([#298](https://github.com/homelabki/Orbo/pull/298))
- **ui:** one "Devices & ports" card on the dashboard ([#289](https://github.com/homelabki/Orbo/issues/289)) ([#306](https://github.com/homelabki/Orbo/pull/306))
- **router:** sign-in check only when the Wi-Fi uplink fails ([#291](https://github.com/homelabki/Orbo/issues/291)) ([#303](https://github.com/homelabki/Orbo/pull/303))

### Fixes

- **ui:** iPad layout: tablet rail with menu, container-sized dashboard, no sideways scroll ([#288](https://github.com/homelabki/Orbo/issues/288)) ([#299](https://github.com/homelabki/Orbo/pull/299))

## 1.2.1 (2026-12-05)

[Compare v1.2.0...v1.2.1](https://github.com/homelabki/Orbo/compare/v1.2.0...v1.2.1)

Fixes from a real RBR350 on the OpenWrt snapshot (apk-tools 3.0.5): *Check for updates* finds new versions again, the Tailscale install no longer asks for 24 MB, and in bridge mode the dashboard no longer says the internet is down. **To get it:** 1.1.x and 1.2.0 cannot see this update themselves (that is the bug fixed here); run `apk update && apk upgrade orbo` once over SSH. **Known issue:** the Terminal page fails with "ttyd did not start" on the snapshot (#271, #284).

### Fixes

- **router:** detect updates with apk list --upgradable, not --manifest ([#278](https://github.com/homelabki/Orbo/issues/278)) ([#279](https://github.com/homelabki/Orbo/pull/279))
- **router:** count each package once in the install size fallback ([#280](https://github.com/homelabki/Orbo/issues/280)) ([#281](https://github.com/homelabki/Orbo/pull/281))
- **router:** bridge mode: the Wi-Fi uplink is online when netifd says so ([#282](https://github.com/homelabki/Orbo/issues/282)) ([#283](https://github.com/homelabki/Orbo/pull/283))

## 1.2.0 (2026-12-04)

[Compare v1.1.1...v1.2.0](https://github.com/homelabki/Orbo/compare/v1.1.1...v1.2.0)

New: mesh (fast roaming, satellites by Wi-Fi or cable, satellites on the map), notifications (ntfy, Telegram, e-mail), Home Assistant over MQTT, automatic backups, firmware upgrades that keep your packages (Attended Sysupgrade), more room to install packages (extroot, unused flash), a connection quality graph, several accounts shared with LuCI, Orbo as a phone app, and the version in the menu. An Orbo installed from a copied `.apk` now updates from Settings › About too.

**Not yet tried on a real router:** mesh satellites (needs two routers), the online firmware build for your board, real notification delivery, Home Assistant, extroot and the flash volume, the PWA on iOS. **Known issue:** the Terminal page may fail with "ttyd did not start" (#271).

### Features

- **router:** Home Assistant over MQTT discovery ([#258](https://github.com/homelabki/Orbo/pull/258)) ([#273](https://github.com/homelabki/Orbo/pull/273))
- **router:** notifications to ntfy, Telegram and e-mail ([#253](https://github.com/homelabki/Orbo/pull/253)) ([#262](https://github.com/homelabki/Orbo/pull/262))
- **router:** mesh satellites, wired or 802.11s backhaul, satellites on the map ([#250](https://github.com/homelabki/Orbo/pull/250)) ([#272](https://github.com/homelabki/Orbo/pull/272))
- **router:** automatic configuration backups with history ([#265](https://github.com/homelabki/Orbo/pull/265))
- **router:** firmware upgrade that keeps installed packages (Attended Sysupgrade) ([#260](https://github.com/homelabki/Orbo/pull/260))
- **ui:** show the Orbo version in the side navigation ([#269](https://github.com/homelabki/Orbo/pull/269))
- **router:** more room for packages: extroot on a drive or unused flash ([#261](https://github.com/homelabki/Orbo/pull/261))
- **router:** fast roaming 802.11r/k/v, orbo.mesh status ([#250](https://github.com/homelabki/Orbo/pull/250)) ([#266](https://github.com/homelabki/Orbo/pull/266))
- **ui:** install Orbo as an app on the phone (PWA) ([#267](https://github.com/homelabki/Orbo/pull/267))
- **router:** several accounts shared with LuCI, incl. read-only ([#264](https://github.com/homelabki/Orbo/pull/264))
- **router:** connection quality over time per uplink ([#259](https://github.com/homelabki/Orbo/pull/259))

### Fixes

- **packaging:** drop the world pin of a copied .apk before updating Orbo ([#276](https://github.com/homelabki/Orbo/pull/276))

### Other

- **ui:** win back 30 KB of the gzipped bundle ([#274](https://github.com/homelabki/Orbo/pull/274)) ([#275](https://github.com/homelabki/Orbo/pull/275))

## 1.1.1 (2026-12-03)

[Compare v1.1.0...v1.1.1](https://github.com/homelabki/Orbo/compare/v1.1.0...v1.1.1)

Turning a setting on and off again no longer piles up pending changes: the review shows one line per option, and nothing when a value is back to what the router has. From 1.1.0, update from Settings › About.

### Fixes

- **router:** staging is idempotent per option ([#247](https://github.com/homelabki/Orbo/pull/247))

## 1.1.0 (2026-12-03)

[Compare v1.0.1...v1.1.0](https://github.com/homelabki/Orbo/compare/v1.0.1...v1.1.0)

First round of fixes from testing on a real router (Netgear RBR350, Wi-Fi as the Internet uplink). New: a Wi-Fi to Ethernet bridge mode, Tailscale (with a slim `orbo-tailscale` package for small flash), a Terminal page, updates of Orbo from Settings › About, and a storage warning before any install.

**Updating from 1.0.x:** the Orbo feed and key are now installed by the package itself. From 1.0.x, update once by hand (`apk update && apk upgrade orbo` with the feed set up, or `apk add ./orbo-1.1.0-r1.apk`); later updates are a button in Settings › About.

**Not yet tried on a real router:** bridge mode's DHCP relay, Tailscale and `orbo-tailscale`, the Terminal in Firefox/Safari, and the AP + client radio check. **Known issue:** toggling a setting back and forth still adds a pending change per click (the result is right; #245, next release).

### Features

- **ui:** Terminal page, a root shell on the router through a one-shot ttyd ([#202](https://github.com/homelabki/Orbo/pull/202)) ([#231](https://github.com/homelabki/Orbo/pull/231))
- **router:** Wi-Fi to Ethernet bridge mode with relayd ([#232](https://github.com/homelabki/Orbo/pull/232)) ([#235](https://github.com/homelabki/Orbo/pull/235))
- **ui:** Tailscale: install, sign in, status, options and firewall zone ([#209](https://github.com/homelabki/Orbo/pull/209)) ([#227](https://github.com/homelabki/Orbo/pull/227))
- **packaging:** orbo-tailscale, slim Tailscale for small flash ([#233](https://github.com/homelabki/Orbo/pull/233))
- **ui:** one Internet everywhere unless dual WAN ([#234](https://github.com/homelabki/Orbo/pull/234))
- **packaging:** add the Orbo feed at install, update Orbo from Settings › About ([#225](https://github.com/homelabki/Orbo/pull/225)) ([#229](https://github.com/homelabki/Orbo/pull/229))
- **ui:** warn before an install that would fill storage to 90% or more ([#216](https://github.com/homelabki/Orbo/pull/216))
- **ui:** let the user reorder the ports ([#212](https://github.com/homelabki/Orbo/pull/212)) ([#219](https://github.com/homelabki/Orbo/pull/219))
- **ui:** network map with real SVG connectors and arrows ([#215](https://github.com/homelabki/Orbo/pull/215)) ([#224](https://github.com/homelabki/Orbo/pull/224))
- **ui:** dashboard memory and storage like LuCI's status page ([#208](https://github.com/homelabki/Orbo/pull/208)) ([#213](https://github.com/homelabki/Orbo/pull/213))
- **setup:** optional Wi-Fi, upstream band choice, no AP on a radio that cannot (#196, #197, #198) ([#203](https://github.com/homelabki/Orbo/pull/203))

### Fixes

- **ci:** caches saved only from pushes to main; CodeQL alerts ([#243](https://github.com/homelabki/Orbo/pull/243))
- **router:** netifyd running check by executable, not cmdline or pidof ([#244](https://github.com/homelabki/Orbo/pull/244))
- **router:** process liveness by /proc exe everywhere ([#246](https://github.com/homelabki/Orbo/pull/246))
- **router:** one-time reconnect token instead of the session id in the link ([#237](https://github.com/homelabki/Orbo/pull/237)) ([#239](https://github.com/homelabki/Orbo/pull/239))
- **ui:** quick toggles chosen in Settings reach the dashboard ([#211](https://github.com/homelabki/Orbo/pull/211))
- **router:** apply events say what changed, with singular and plural ([#223](https://github.com/homelabki/Orbo/pull/223))
- **ui:** one internet item with live speeds, sane live rates (#199, #214) ([#207](https://github.com/homelabki/Orbo/pull/207))
- **ui:** hide LuCI links when LuCI is not installed, use its real ports ([#222](https://github.com/homelabki/Orbo/pull/222)) ([#226](https://github.com/homelabki/Orbo/pull/226))
- **router:** detect LuCI by its own files, not uhttpd on port 80 ([#201](https://github.com/homelabki/Orbo/pull/201)) ([#206](https://github.com/homelabki/Orbo/pull/206))
- **packaging:** UI shows the release version, not 0.0.0 ([#200](https://github.com/homelabki/Orbo/pull/200)) ([#205](https://github.com/homelabki/Orbo/pull/205))

### Other

- **ui:** win back bundle budget ([#238](https://github.com/homelabki/Orbo/pull/238)) ([#240](https://github.com/homelabki/Orbo/pull/240))
- Tailscale under 10 MB, options and measurements ([#228](https://github.com/homelabki/Orbo/pull/228))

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
