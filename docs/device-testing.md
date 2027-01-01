# Real-device testing (Netgear RBS350)

Issue #69. A checklist to run on a real router before a release is announced, written for the Netgear RBS350 (Orbi satellite, IPQ6018, arm64, 2 Ethernet ports, no labelled WAN) but usable on any arm64 OpenWrt 25.12 router. The QEMU suite (`tests/integration/`) already covers install, ports, sign-in, LuCI and removal on every change; this pass covers what QEMU cannot: real switch ports, radios, flash, a real uplink, and the speed of a small CPU.

Fill in the [results table](#results) as you go, then file a **Device report** issue (`.github/ISSUE_TEMPLATE/device-report.yml`) with the table pasted in its Notes, and one bug per blocking problem (link them from #69). #69 is closed when the report is filed and every blocking bug is fixed or filed.

Conventions: `R` is the router's LAN address (default `192.168.1.1`). Commands run over SSH as root unless they say "laptop". Keep a laptop on Ethernet **and** know how to reach failsafe mode (power on, press reset when the LED blinks), in case.

## 0. Before you start

- [ ] Note the stock firmware version (to go back if needed) and back up the Netgear config.
- [ ] Get the OpenWrt **25.12.x** image for the device from the [firmware selector](https://firmware-selector.openwrt.org/) (check the target and subtarget it names, e.g. `qualcommax/ipq60xx`; it should be `aarch64_cortex-a53`). Follow the device page on the OpenWrt wiki for the first flash (factory image or TFTP/U-Boot).
- [ ] After the first boot: `cat /etc/openwrt_release`, `apk --version`, `cat /etc/board.json | jsonfilter -e '@.network'`, `ls /sys/class/net`, `free -m`, `df -h /overlay`. Paste into the report (remove MAC addresses).
- [ ] Set a root password in LuCI or with `passwd` (or leave it empty to test the wizard's first-run path, see 3).
- [ ] Give the router Internet on one port (upstream router or modem). Note which physical port.
- [ ] Have ready: a phone on Wi-Fi, a laptop on Ethernet, optionally a USB stick, a second uplink (phone tethering or a second modem) for dual WAN, a WireGuard app on the phone.

## 1. Install

- [ ] Add the feed and install (README / [install.md](install.md)).
  ```sh
  apk update && apk add orbo
  ```
  Expected: no error, no prompt, dependencies pulled (not mwan3, sqm-scripts, wireguard-tools or https-dns-proxy: the wizard installs those on a router, #403), `wpad-basic-mbedtls` left in place (`apk info -e wpad-basic-mbedtls`).
- [ ] Time it: `time apk add orbo` (record it). Free flash before/after: `df -h /overlay`.
- [ ] Ports: `netstat -lnt | grep -E ':(80|443|8888|8889) '` shows 8888 and 8889 next to 80/443.
- [ ] Laptop: `http://R:8888` opens Orbo; `https://R:8889` opens it after accepting the self-signed certificate (check the certificate names the router's hostname and LAN IP).
- [ ] **LuCI untouched**: `http://R/` still opens LuCI and you can sign in; `uci show uhttpd.main` is unchanged (compare with the output from step 0, no 8888/8889, no Orbo option); `ls /usr/share/rpcd/acl.d/` still has LuCI's files unchanged.
- [ ] No CORS: `uci show uhttpd.orbo | grep -i cors` prints nothing (#177).
- [ ] From the WAN side (upstream network), 8888/8889 do **not** answer (`curl -m 5 http://<wan-ip>:8888` from the upstream network times out or is refused).

## 2. Sign-in

- [ ] Wrong password: clear message, no lockout of LuCI.
- [ ] Right password: dashboard. Note the time from pressing Sign in to live numbers (see 9).
- [ ] Leave it idle past the session timeout (Settings): you are sent back to sign-in, nothing breaks.

## 3. Setup wizard, end to end

Run it on a fresh install (`firstboot` + reinstall, or Settings › Run the setup wizard again).

- [ ] Welcome, password (if none was set: the wizard requires one; check the strength meter).
- [ ] **Port roles** ([W3-PortRoles](https://claude.ai/artifact/F3xYHS4LEcNFomcidSBYs9#artboard-W3-PortRoles)): the two ports are drawn as on the device, and plugging/unplugging a cable lights the matching port in the UI. The port you are connected through is marked and cannot be taken away.
- [ ] Pick **either** port as WAN (try the other one on a second run). Expected: the chosen port becomes `wan`, the other stays LAN, your laptop keeps its connection.
- [ ] Internet step: DHCP is detected; also try PPPoE or static if you can.
- [ ] Wi-Fi step: set a network name and password.
- [ ] Review, apply: the countdown appears, checks turn green, **Keep**. Internet works from the laptop and from the phone on the new Wi-Fi.
- [ ] Re-open Orbo afterwards: no wizard again, dashboard shows the right uplink.

### Orange (France) line and TV box port (#425, experimental)

Only with an Orange line of your own, and the Livebox kept at hand. Nobody has done this yet: write down everything, also what works.

- [ ] Internet with the Orange profile works for an hour first (see the user guide), IPv4 and IPv6.
- [ ] **LAN & VLANs › Edit port roles**: the role **TV box** is offered. Give it to a port, type the Livebox's serial number, apply, keep. Packages shows igmpproxy installed within a few minutes.
- [ ] Plug the TV box in and restart it. It gets a 192.168.50.x address, starts, and shows its menus.
- [ ] Live channels play for 10 minutes, and changing channel works. If there is no picture: `logread | grep -e igmpproxy -e orbo-tv` and `ip mroute`, and note the box's model and whether the serial number was given.
- [ ] Replay and video on demand (they use the Internet line, not the TV VLAN).
- [ ] While a channel plays, Wi-Fi and other ports stay quiet (Traffic: no matching load on Home).
- [ ] Give the port back to Home: a computer on it gets a Home address again, and Firewall shows no TV zone.

### Bouygues Telecom line and TV box port (#425, experimental)

Only with a Bouygues line of your own, and the Bbox kept at hand. Same steps as for Orange, without a serial number, and also:

- [ ] Giving the port its role does not cut the Internet.
- [ ] Live channels, an HD and a 4K one, for 10 minutes each. If the picture breaks up: `ethtool -k <Internet port> | grep rx-gro-list` (must be `off`) and `grep ^Ip: /proc/net/snmp` twice (FragFails must not grow).
- [ ] No picture: `logread | grep -e igmpproxy -e orbo-tv`, `ip mroute`, and the sources of the streams there.
- [ ] Put the box in standby for an hour, then wake it: error F3411 or an outage? Does it come back by itself, or after a restart?
- [ ] Which of these work: start-over, replay, recordings, apps.

## 4. Safe apply and rollback (on purpose)

The most important part: "never lock the user out". Do each and write down what happened.

- [ ] **Rollback by not confirming**: change the LAN address (LAN & VLANs) to another subnet, apply, do **not** press Keep (close the tab). After 60 s the router goes back on its own: the old address answers again, `logread | grep -i orbo` shows the rollback, Logs shows the event.
- [ ] **Locking yourself out**: in the Firewall or LAN screen, make a change that cuts your own access (e.g. move your port to another VLAN or switch the port you use to WAN), apply. You lose the connection; within ~60 s it comes back by itself, settings as before.
- [ ] **Unplugging**: start an apply of a Wi-Fi change, then unplug the laptop's cable before Keep; plug back after 90 s. The change was rolled back.
- [ ] **Failing check**: unplug the WAN cable, apply an Internet change: the internet check fails and Orbo offers to revert/rolls back.
- [ ] **Keep**: a normal change, Keep before the end: it stays after a reboot.
- [ ] **Reboot during the countdown**: apply, then pull the power. After boot the router runs the old settings.

## 5. Every screen's key action

Mark each OK / issue. Use real devices for clients.

- [ ] **Dashboard**: live throughput moves while downloading; quick toggles (guest Wi-Fi, pause kids, ad blocking, VPN; also main Wi-Fi, VPN clients, Tailscale, UPnP) work and survive a reload; "Customize" opens a side sheet (drag to reorder with mouse and touch, arrow keys on the handle, remove, add; "Add" waits for a free slot when all eight are used) and the tiles follow live; the choice shows in another browser too.
- [ ] **Topology**: the phone and laptop are drawn on the right band/port.
- [ ] **Clients**: rename a device, give it a fixed IP (renew its lease: it gets it), block it (it loses Internet), unblock, limit speed, Wake-on-LAN a wired PC if you have one.
- [ ] **Internet**: uplink status and IP correct; Dynamic DNS form saves (with a test account if you have one); IPv6 status matches the ISP.
- [ ] **Captive portal** (hotel, café or station Wi-Fi with a sign-in page): in **Internet**, join it as a Wi-Fi uplink, apply and keep. Orbo says it needs a sign-in. If a WAN cable is plugged in too, unplug it first. On a phone or laptop behind the router, press **Open the sign-in page**, sign in, come back to Orbo: it says this Wi-Fi gives Internet access. A second device behind the router has Internet without signing in. Note the message Orbo shows if any step fails ([troubleshooting](troubleshooting.md#a-hotel-or-café-wi-fi-is-connected-but-there-is-no-internet)).
- [ ] **Provider profiles** (#425, only with a real line of Orange, Bouygues Telecom or SFR / RED and a working ONT; keep the box at hand): pick the provider, apply, keep. Note: IPv4 address and prefix received, how long after Apply; still up after 24 h (`logread | grep -c 'lease lost'` prints 0, the Logs screen has no event for each renewal); a reboot; then **DHCP** and the box plugged back in. SFR: with nothing typed first, then with the MAC address; the public address card says "Shared (CGNAT)" for a 10.x address. When it stays down: `logread | grep -E 'udhcpc|odhcp6c' | tail -50` (remove MAC addresses).
- [ ] **Free** (#425, only with a real Free line and Free's optical module; unplug the Freebox from the fiber first and keep it at hand): install the package, pick Free, apply, keep. Note: address, ports and packet size on the uplink's card; a website and a download over IPv4; a port forward inside the ports, from outside, on the first day and after a week without use; `ifdown wan6; ifup wan6` brings IPv4 back; a reboot; **Full-size packets** on, then a large download. Then **DHCP** and the Freebox back. When it stays down: `logread | grep -E 'orbo-free|odhcp6c' | tail -50` and `cat /var/run/orbo/free-wan.json` (remove addresses before posting).
- [ ] **LAN & VLANs**: change the DHCP range, apply, keep; add a fixed address.
- [ ] **Wi-Fi**: change the password and join again with the QR code; turn a band off and on; run the channel advisor (scan finds the neighbours) and apply its advice; guest network isolates guests (a guest cannot reach `R:8888`).
- [ ] **Firewall**: add a port forward to the laptop and test it from outside; toggle UPnP; LuCI-made rules are shown read-only.
- [ ] **VPN**: enable the WireGuard server, add the phone by QR code, connect over mobile data, reach the LAN; remove the peer.
- [ ] **DNS & filtering**: turn on DNS-over-HTTPS (check `nslookup example.com R` works and queries go to 127.0.0.1#5053); add a blocklist, turn filtering on: a known ad domain is blocked; allowlist it; recent lookups show up. Give a name to a device with a fixed address: `nslookup <name>.lan R` answers from another device.
- [ ] **Parental**: put the phone in a group, Pause now (it loses Internet within seconds), resume; a schedule in the next few minutes takes effect with the browser closed.
- [ ] **Traffic**: after an hour, per-device usage is plausible; turn on persistence, reboot, history kept.
- [ ] **QoS & speed test**: run the speed test (numbers close to the line), turn on SQM, bufferbloat grade improves.
- [ ] **Apps**: if netifyd is installed, apps appear after browsing; otherwise the screen offers the install.
- [ ] **Storage (USB)**: plug a stick, mount, share it over SMB (reach it from the laptop with the SMB user), DLNA folder visible on a TV/app, eject.
- [ ] **Terminal** (#202, #284): install orbo-ttyd from the Terminal page (with OpenWrt's ttyd already installed: `apk add orbo-ttyd`; Orbo prefers it), type `uptime` over HTTP (8888) and HTTPS (8889; Firefox: Open in a new tab once to accept the certificate), Close, then `curl http://<router>:8890/` from the laptop is refused; from the WAN side nothing answers on 8890.
- [ ] **Switch mode** (#401, a managed switch such as a Realtek one, behind the main router): first access proposes the switch, without Internet and Wi-Fi steps. After Review, reconnect and Keep: the switch has an address from the main router and gives none itself. The panel shows the right link and speed for every port, *You are here* on the laptop's port, the globe on the main router's, and the right device behind a port (Realtek learns addresses in hardware). Give one port Guest, with a trunk to a main router that shares it: a laptop there gets a Guest address. Move your own port to Guest and do nothing: it is back after 60 s. Note how long an apply takes on 28 or 52 ports.
- [ ] **PoE** (#402, a device where `ubus call poe info` answers): LAN & VLANs shows the total, the budget printed on the power supply, a bolt on the ports that give power, and watts close to `ubus call poe info`. *Restart the device* on a camera or an access point: only that port loses power, it is back in about ten seconds and the device starts; close the browser right after the click, same result. *Turn PoE off*, apply, do nothing: the power is back after 60 s; note whether the devices on other ports kept their power during the apply. On your own port and on the main router's, the warning shows first.
- [ ] **Temporary guest access** (#359): Wi-Fi › Temporary guest access, 2 hours, turn off at the end, apply, keep: a phone joins with the QR code. Reboot the router: the time left goes on from where it was. *End now*: the phone is disconnected within seconds, the guest Wi-Fi is off; turn it on again: the old QR code no longer works. With an access point that follows the main router, the same there within a minute.
- [ ] **Passwords per person or device** (#392): Wi-Fi › Passwords per person or device, add one that leads to Guest (needs a radio that can: mt76, not ath11k; there the screen says so and only Home is offered) and one to Home, apply, keep: a phone joins the Home name with each and gets an address of the right network. Revoke the Guest one: that phone is disconnected within seconds, the others stay. With an access point that follows the main router, the same there within a minute.
- [ ] **Wi-Fi schedules** (#360): Wi-Fi › Wi-Fi schedules, the guest Wi-Fi off from 3 minutes from now for 10 minutes, apply, keep: it disappears from the phone's list within a minute of the time, the Home Wi-Fi hardly notices, *On until tomorrow* brings it back in a few seconds, *Follow the schedule again* turns it off, and it is back at the end. With satellites over the mesh link: they stay connected. Pull the router's power while a network is off by schedule, without Internet: the network is back about 3 minutes after the start.
- [ ] **Terminal in bridge mode** (#284): with the router in bridge mode and the laptop on the box's Wi-Fi, open Orbo at the router's address on the box's network: the terminal opens there (`logread -e orbo-terminal` says `wwan`). If it fails, the error banner now carries ttyd's own last lines.
- [ ] **Notifications** (#253): ntfy app subscribed to a fresh topic; Notifications page: topic, Send a test arrives on the phone. Then join a new phone to the Wi-Fi (notified once; rejoining is silent), unplug the WAN cable for 2 minutes (one "Internet is back, down for 2 min" after replugging), with dual WAN pull the primary line ("Switched to the backup Internet"), Revert-less apply (let a change roll back: "A change was undone"), quiet hours over now (nothing, then one digest after they end). Telegram: bot token + chat ID, Send a test; a wrong token says the token was refused. E-mail: install msmtp from the card (space check), a Gmail/Outlook app password on 587 STARTTLS, Send a test arrives (check spam). `ls -l /etc/config/orbo_notify` is `-rw-------`; the page never shows a saved token.
- [ ] **Scheduled speed test** (#397): Internet page, Speed test › Set up: a time 3 minutes from now, the real speed of the plan. The test runs by itself, the card says "in line with your plan" or why it cannot tell (a small router on a fast line: its processor). Start a big download before the time: the test waits. With dual WAN, each line gets its own speed. Turn it off at the end.
- [ ] **Weekly summary** (#398): Notifications page, turn it on, Preview, Send it now: the phone shows the same text. Set the day to today and the time to two minutes from now, save: it arrives once. Restart the router: it does not come again. Unplug the Internet for 5 minutes, wait an hour: Preview lists the outage.
- [ ] **Data allowance** (#363): Internet page, set a limit on the 4G or backup line with *Used so far* just under 100 % and the cut-off on; use a little data: notification, then "is cut off" within 2 minutes. With dual WAN the traffic moves to the other line; Orbo still opens from the LAN; *Allow until the reset* brings it back. Restart the router: the count is still there. Remove the limit at the end.
- [ ] **Cable health** (#393): after 15 minutes LAN & VLANs › Cable health shows the usual speed of each port in use. Join an access point or a computer in use with a cable that has only two pairs (100 Mbps): the warning and the notification come after about 10 minutes; back on the good cable it goes away. A laptop left asleep for a night raises nothing. On a spare switch only: a cable between two of its ports makes "probably a loop" appear within 2 minutes; unplug it, the message goes after 10. Note the switch chip and whether `cat /sys/class/net/<port>/statistics/rx_crc_errors` ever moves.
- [ ] **Lights** (#400): Maintenance › Lights (absent when `ls /sys/class/leds` shows nothing). Note `for l in /sys/class/leds/*; do echo "$l $(cat $l/brightness) $(grep -o '\[.*\]' $l/trigger)"; done` first. *Blink the lights*: they flash for a minute, then the same command prints the same triggers. *Always off*, save: which lights stay on (ports, power)? Restart: they go off again at the end of the start. *On*: all as before, port and Wi-Fi lights follow traffic. *Off at night* over the current time: off within a minute; pull the power, they go off again once the clock is set. Unplug the power during a blink: normal after the start.
- [ ] **Public address** (#426): Internet › an uplink › *Look up*. The IPv4 (and IPv6) shown is this line's, the provider and country are right, and `ip rule | grep 795` shows nothing afterwards. With two uplinks, each shows its own address. With a VPN carrying the router's own traffic, the card says so and still shows the line's address. Then turn on *Keep public addresses up to date* and reconnect the line: the card has the new address about 20 s later (at most once in 30 minutes).
- [ ] **Logs**: events for what you did today; the live system log scrolls.
- [ ] **Settings**: change the password; SSH key-only (only after adding a key!); Force HTTPS (from the HTTPS page); router name; time zone; theme; language (French).
- [ ] **Maintenance**: download a backup, restore it; firmware upgrade (see 7); scheduled restart saves; restart.
- [ ] **Packages**: list, search the feeds, install and remove a small package (e.g. `tcpdump-mini`).
- [ ] **Search** (Ctrl/Cmd+K): finds a setting, a device and a screen.
- [ ] Phone (360 px wide): open three screens and the wizard in the phone browser; nothing overflows, toggles are easy to hit.

## 6. Dual WAN

- [ ] Add a second uplink (USB tethering, a second port set to WAN, or Wi-Fi uplink).
- [ ] Failover: pull the primary cable; within the health-check interval traffic moves to the second uplink, the dashboard says so, Logs has the event; plug back: it returns.
- [ ] Load balancing: set it, run two downloads, both uplinks carry traffic (Traffic / dashboard).

## 7. Removal and upgrade

- [ ] **apk del**: `apk del orbo`. Ports 8888/8889 close, LuCI still works, `uci show uhttpd` has only `main`, Orbo's cron lines are gone (`cat /etc/crontabs/root`), network still works. `/etc/config/orbo` and `/etc/orbo/` stay (expected). Reinstall: same certificate, settings back.
- [ ] **Orbo upgrade**: install the previous release, then `apk upgrade orbo` (or `apk add` the new `.apk`): settings and sign-in survive, no wizard.
- [ ] **sysupgrade keeping settings**: from Maintenance (or `sysupgrade -v <image>`), same or newer OpenWrt 25.12 image, keep settings. After boot: reinstall Orbo (`apk add orbo`; packages are not kept by sysupgrade), it comes back with its settings, certificate, crontab, parental schedules and traffic history (if persistence was on).
- [ ] **Online upgrade (#252)**: Maintenance › Upgrade online › Check for an upgrade: the plan names the right version and revision, `orbo` (and `orbo-tailscale` if installed) are listed for reinstall, nothing important under "left out". Build the image (1–5 min), Install and restart. After boot: `df /overlay` shows the space the packages used is free again, `apk info` lists the user packages (from `/rom`), and Orbo answers on 8888 within about a minute of the router being online (`logread | grep orbo` shows "reinstalled orbo …", `/etc/init.d/orbo-reinstall` is gone).
- [ ] **Factory reset** from Maintenance: router comes back with OpenWrt defaults (Orbo gone if it was installed on the overlay), LuCI reachable.

## 8. Stability

- [ ] Leave it running 24 h with normal use: `uptime`, `free -m`, `logread | grep -iE 'orbo|rpcd|uhttpd' | tail`, no respawn loop (`logread | grep -i respawn`), DNS and DHCP still work (#141).
- [ ] `top -b -n1 | head -20` while the dashboard is open: rpcd/uhttpd CPU stays low; with the tab closed, near zero (Orbo has no daemon; only the once-a-minute cron scripts run).

## 9. Performance targets

Measure on the laptop over Ethernet, cache emptied (DevTools › Network › Disable cache), page at `http://R:8888`.

| Target | Goal |
| --- | --- |
| Sign-in screen visible | < 1 s |
| Sign in → dashboard with live data | **< 2 s** |
| Any other screen, first open | < 1 s |
| Apply → countdown shown | < 2 s |
| Speed test overhead | no visible stutter in the UI while it runs |
| `.apk` file / installed size | < 1 MB / as reported by CI |

See [performance.md](performance.md) for the QEMU and desktop numbers to compare with.

## Results

Copy this table into the device report.

| # | Area | Result (OK / issue / not tested) | Notes, bug links |
| --- | --- | --- | --- |
| 0 | OpenWrt version, target, flash free | | |
| 1 | `apk add orbo` (time, flash used) | | |
| 1 | Ports 8888/8889, HTTPS certificate | | |
| 1 | LuCI untouched (`uhttpd.main`, ACLs) | | |
| 1 | 8888/8889 closed on WAN | | |
| 2 | Sign-in, session timeout | | |
| 3 | Wizard, port 1 as WAN | | |
| 3 | Wizard, port 2 as WAN | | |
| 4 | Rollback without Keep | | |
| 4 | Locked out on purpose → recovered | | |
| 4 | Unplugged during apply | | |
| 4 | Failing check | | |
| 4 | Power cut during countdown | | |
| 5 | Dashboard and quick toggles | | |
| 5 | Topology, Clients | | |
| 5 | Internet, LAN & VLANs | | |
| 5 | Wi-Fi (password, QR, advisor, guest) | | |
| 5 | Firewall, port forward, UPnP | | |
| 5 | VPN (WireGuard phone) | | |
| 5 | DNS-over-HTTPS, blocklists | | |
| 5 | Parental (pause, schedule) | | |
| 5 | Traffic, QoS, speed test | | |
| 5 | Apps | | |
| 5 | USB storage, SMB, DLNA | | |
| 5 | Logs, Settings, Maintenance, Packages | | |
| 5 | Search, phone layout | | |
| 6 | Dual WAN failover | | |
| 6 | Dual WAN load balancing | | |
| 7 | `apk del orbo`, reinstall | | |
| 7 | Orbo upgrade | | |
| 7 | sysupgrade keep settings | | |
| 7b | online upgrade (#252) | | |
| 7 | Factory reset | | |
| 8 | 24 h stability, memory | | |
| 9 | Sign-in screen (s) | | |
| 9 | Dashboard after sign-in (s, goal < 2) | | |
| 9 | Other screens (s) | | |
