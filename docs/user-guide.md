# User guide

Orbo is a web interface for OpenWrt routers. It runs next to LuCI and changes the same settings, so you
can use either one (or both).

## First run

1. Install Orbo ([install.md](install.md)) and open `http://<router-ip>:8888` from a device on your
   home network. `https://<router-ip>:8889` works too; the browser warns once because the certificate
   is made by the router itself (accept it, or keep using 8888 on a trusted network). The router also
   answers to its name over mDNS: `http://<hostname>.local:8888` (for example `http://orbo.local:8888`;
   names are not case-sensitive, lowercase is easiest). Change the name in Settings › Router › Hostname.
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

## Who changed what, and undoing it

**Logs › Changes** lists every change that was applied and kept: when, with which account, what changed,
and the exact lines under *Advanced details*. Changes that were reverted or rolled back are not listed.

**Undo** puts the earlier values back. It goes through safe apply like any change: review, apply, keep.
When it is not possible, the entry says why: the same settings changed again since, or an earlier value
may be a password. Orbo never stores passwords and keys in the history, so it cannot put them back; the
**backup** taken before the change can (link in the entry, or Maintenance › Automatic backups).

*Changed outside Orbo* means that settings are not as Orbo last left them: LuCI, the command line, a
package or an update wrote them. Orbo cannot tell which, nor who; it notices the settings it manages only.
The history keeps the last 60 changes at most, on the router. All accounts see it, except family accounts.

## The screens

Search everything (screens, settings, devices) with **Ctrl+K** or **Cmd+K**.

| Screen | What it is for |
| --- | --- |
| **Dashboard** | One sentence on how things are, live download and upload, quick toggles (guest Wi-Fi, pause kids, ad blocking, VPN by default, up to eight with main Wi-Fi, VPN clients, Tailscale and UPnP; "Customize" picks them and orders them by dragging), the uplinks, the ports, the busiest devices, router health (with the temperature when the hardware has a sensor) and alerts. |
| **Topology** | The network map: the Internet, this router, its ports and Wi-Fi bands, its mesh satellites with the link's signal and rate, and every device behind them. Map or list view. |
| **Clients** | Every device that is or was connected, with search and filters. Open one to rename it, give it a fixed IP, block it, limit its speed, put it on a schedule or wake it (Wake-on-LAN). Access points get a card of their own, with a link to their interface. |
| **Internet** | Your uplinks, dual WAN (failover or load balancing, with health checks), adding an uplink (Wi-Fi, 4G, PPPoE), a VLAN or MAC address your provider asks for, the experimental profiles for Orange, Bouygues Telecom, SFR / RED and Free (France), repeater or bridge mode for a Wi-Fi uplink, signing in to hotel or café Wi-Fi (captive portals), Dynamic DNS and IPv6. |
| **LAN & VLANs** | What each port is for (with Orange or Bouygues Telecom, also one for the TV box, experimental), the local networks (address, DHCP range, lease time), fixed addresses and VLANs. |
| **Wi-Fi** | Your Wi-Fi networks (home, guest, smart home): on/off, password, QR code to join, hours when a network is off, fast roaming (802.11r/k/v), the radios and a channel advisor that scans the neighbourhood. |
| **Firewall** | Who can reach whom, in plain words, port forwarding, UPnP and DMZ. **Known malicious addresses** (optional, installs banIP) blocks addresses that public lists report; pick the lists, see what they blocked, and allow an address a list blocks by mistake. "Casting and printers" (optional) lets Home find the Chromecast, AirPlay devices and printers of the Smart home network. Rules made in LuCI are shown read-only. |
| **What's open** | Everything that can be reached from the Internet: port forwards, DMZ, ports opened by devices (UPnP), firewall rules, IPv6 openings, VPN. For each: where it leads, who opened it, an opinion (fine, check, close it) and a button to close it. Also says when your provider shares your address with other homes (CGNAT). It reads the router's own settings; no outside service scans you. |
| **VPN** | The WireGuard server for your phone and laptop (QR code or config file per device), and VPN clients (WireGuard, OpenVPN) for home devices, with a kill switch. |
| **DNS & filtering** | Encrypted DNS (DNS-over-HTTPS), ad and tracker blocklists, allowlist, top blocked domains and recent lookups. Names for your devices: `nas.lan`, `printer.lan` or a second name for either, and the names DHCP already gives. |
| **Parental** | Groups of devices with offline schedules, Pause now, and adult-content filtering. The router enforces it even when no browser is open. |
| **Traffic** | Usage over the last 24 hours or 30 days, per network and per device. |
| **QoS & speed test** | Smart queue management (SQM) against lag when the line is busy, the bufferbloat grade, and a speed test. |
| **Logs** | Events in plain words (Internet went down, new device, blocked attempt…), the changes made to the settings, with undo, and the live system log. |
| **Settings** | Password and SSH, HTTPS, how long you stay signed in, router name, time zone, theme, language, setup wizard, About. |
| **Integrations** | Home Assistant: the router shows up in Home Assistant by itself through your MQTT broker (presence of your devices, Internet up or down, speeds, connected devices, latency), with optional switches for Wi-Fi, guest Wi-Fi and pausing devices, and a restart button. |
| **Maintenance** | Backup and restore, firmware upgrade (from a file, or online with your packages built into the image), scheduled restart, restart, factory reset, and the device's lights: off always or at night, or blinking for a minute to find it (only on hardware whose lights OpenWrt can drive; some, often the port lights, stay on). To blink an access point, open Orbo on it. |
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
  (192.168.254.1 by default) for a computer set to a fixed address such as 192.168.254.2. The easiest way back to
  Orbo is its name: `http://<hostname>.local:8888` (for example `http://orbo.local:8888`) also works on the box's
  network in bridge mode.

Switching applies with a 5 minute rollback: unplug and plug back your computer's cable (or turn its Wi-Fi off and on)
so it gets a new address, open Orbo at the address shown, and press **Keep changes**. **Back to router mode** on the
Internet screen undoes it.

Bridge mode limits: IPv6 is not relayed (IPv4 only); multicast discovery (mDNS, AirPlay, Chromecast, printers found by
name) may not cross between the box's Wi-Fi and the router's ports; devices with several addresses (virtual machines)
or protocols other than IPv4 may not work; parental controls, traffic and DNS filtering see less, since the box hands
out the addresses. A true Wi-Fi bridge (WDS, 4-address mode) is not offered: most ISP boxes refuse it.

## Orange (France): using the router instead of the Livebox

**Experimental.** Orbo can take the Livebox's place for Internet access. The settings come from what other users published; nobody has tried them with Orbo on a real Orange line yet. Please report what you see.

Before you start:

- **Keep the Livebox.** If it does not work, plug it back in: that is how you get the line back.
- **You need an ONT that Orange accepts**, the small adapter the fiber goes into (for example a Leox LXT-010H-D), in or connected to the router's Internet port. You set it up separately, with the values of your Livebox. Orbo does not configure it.
- **The Livebox's phone stops working.** TV needs a port of its own, see below.
- Have at hand the letter with your login (`fti/…`) and its password, and the MAC address on the Livebox's label.

Then, on **Internet**, open **Edit** on your uplink (or use the setup wizard), pick **Orange (France) · experimental** as the connection type, fill in the three fields, and apply. Orbo keeps a value made from the password, not the password itself. That value is as sensitive as the password, and is in your backups. The first time, the whole network may restart for a few seconds: your devices reconnect by themselves.

If Orange refuses the line, the uplink's card says so, with the reason when Orange gives one: a wrong login or password, a line or box it does not accept, a closed account. Do not try many times in a row.

**Going back**: set the connection type to **DHCP**. Everything the profile added is removed, and the router works behind the Livebox again. Do this before you remove Orbo too: without Orbo, the profile would stop working at the next restart.

Hardware or software flow offloading was not tested with it: turn it off if the line does not work.

### A port for the TV box

**Experimental, and less certain than the Internet part**: it follows what Orange customers published, and has been tried neither on a real line nor with a real TV box.

Once Orange is set up on an uplink, a port can have the role **TV box** (**LAN & VLANs › Edit port roles**, or **Port roles** in the setup wizard):

1. Choose **TV box** for the port the box is plugged into. Several ports can have the role.
2. Type the **serial number of the Livebox** (on its label; not the TV box's own). It is optional, but users report that recent boxes ask for it. The box is told this number, the first half of the Livebox's MAC address and "Livebox 4", as if it were behind the Livebox.
3. Apply and keep. The router then installs the package `igmpproxy` by itself, which live channels need.
4. Restart the TV box.

What to expect:

- The box has a network of its own (192.168.50.x, or the next free one). It reaches the Internet and Orange's TV service. It does not reach your home devices nor the router's pages, and they do not reach it: an app that controls the box from your phone, or casting to the box, may not work. If you need that, this port role is not for you.
- Live channels only go to the TV box's port, never to your home network or your Wi-Fi. Flooding of a home network by TV streams was reported for Bouygues, not for Orange: many Orange users put the box on their home network. Orbo keeps it apart to be safe.
- The box uses Orange's own DNS servers, because the TV service needs them. Ad blocking and encrypted DNS do not apply to it.
- With two Internet lines, dual WAN or not, the box uses the Orange line.

If it does not work, plug the Livebox back in. To remove everything, give the port another role; it also goes when the uplink stops using the Orange profile (the port is then a home port again). Remove the role before you remove Orbo.

## Bouygues Telecom and SFR / RED (France): using the router instead of the box

**Experimental**, like Orange above, and with the same rules: nobody has tried them with Orbo on a real line yet, so **keep the box**, plug it back in if it does not work, and please report what you see. You need an ONT that the provider accepts, set up separately. The phone stops working, and so does SFR's TV. Bouygues' TV needs a port of its own, see below.

On **Internet**, open **Edit** on your uplink (or use the setup wizard) and pick the provider as the connection type.

**Bouygues Telecom** needs the MAC address on the Bbox's label. Some users of other routers report that IPv4 is cut about every two hours since 2024, others that they get IPv6 but no IPv4, and no cause is known. It may happen here too. The router asks for its address again by itself: do not restart it again and again.

**SFR / RED** works with nothing to type for most people who wrote about it. If the line stays down, add the MAC address of the box, then its identifier: what the box sends as DHCP option 60, which starts with `neufbox`. Orbo sends the one of a NB6VAC box. We found no value published for the Box 7 and Box 8.

### Bouygues TV: a port for the TV box

**Experimental, and less certain than the Internet part.** It works like [Orange's](#a-port-for-the-tv-box): give a port the role **TV box**, apply, keep, restart the box. There is nothing to type. The box has its own network, with the Internet and the live channels but not your home devices; live channels go to its port only.

What we know from others' posts:

- Two users described a box on a network of its own (2020 and 2025). It worked, but both had error F3411 or an outage after standby. Restarting the box may help.
- **Replay** may not work: some setups imitate the Bbox's own services for it, or open UDP ports towards the box. Orbo does neither.
- If you installed banIP by hand with a limit on UDP packets, it may drop the channels.

If it does not work, plug the Bbox back in.

Many SFR and RED lines share one IPv4 address between several homes. Orbo then shows **Shared (CGNAT)**, and port forwards and a VPN server cannot be reached over IPv4 until SFR gives you a dedicated IPv4 address: ask them. SFR's TV decoder and app need SFR's own box.

**Going back**: set the connection type to **DHCP**. You can also go from one provider to another directly: nothing of the first one is left (between Orange and Bouygues Telecom, a TV box port keeps its role). For Bouygues, do it before you remove Orbo too.

## Free (France): using the router instead of the Freebox

**Experimental, and the least certain of the four.** It follows what a few users published. Nobody has tried it with Orbo on a real Free line.

**The simple way is to keep the Freebox**: turn on its bridge mode in Freebox OS, and leave this router on **DHCP**. The phone keeps working. Free may have to give you a full IPv4 address before it allows bridge mode. Choose what follows only if you want the Freebox gone.

Before you start:

- **Optical module.** Free's 10 Gbit/s lines (10G-EPON) need Free's own optical module. No GPON adapter (ONT), Leox included, is known to work on a Free line.
- **Never both at once.** The router uses the Freebox's identity: unplug the Freebox from the fiber first, and keep it to go back.
- **The Freebox Player and the phone stop working.**

Then, while the router still has Internet through the Freebox:

1. On **Internet**, open **Edit** on your uplink (or use the setup wizard) and pick **Free**.
2. Press **Install** when asked. Free carries IPv4 inside IPv6, and this needs a small package. It cannot be downloaded later, without Internet. The network restarts once.
3. Type the MAC address on the Freebox Server's label. If Free gave you a full IPv4 address (*IP fixe V4 full-stack* in your Free account), type it too, and install the package it needs.
4. Save, apply, and move the fiber to the router. If Internet does not come, press Revert and put the Freebox back.

**Shared address.** Without a full address, you share one with other homes and only some ports are yours. The uplink's card shows them, and the Firewall screen names the port forwards that cannot work. A VPN server must use one of those ports. Ask Free for a full address to have all of them.

**Full-size packets** gives IPv4 packets of 1500 bytes. The port, the optical module and the line must then carry 1540. If some sites stop loading after you turn it on, turn it off.

If IPv4 does not come, the uplink's card says what is missing. **Going back**: set the connection type to **DHCP** and plug the Freebox in. Do it before you remove Orbo too.

## Home Assistant

Settings › **Integrations** connects the router to Home Assistant through an MQTT broker (for example
the Mosquitto add-on of Home Assistant, with Home Assistant's MQTT integration set up):

1. Install the MQTT client when the card asks (about 100 KB; the TLS one needs about 1.5 MB more).
2. Enter the broker's name or address, its port, and a user name and password made for the router
   (a user of its own, so you can see and limit what it does on the broker).
3. **Test connection**, turn on **Send to Home Assistant**, **Save**. Within a minute, Home
   Assistant lists the router under Settings › Devices & services › MQTT, with its sensors and a
   presence tracker for each device you named in Orbo or gave a fixed IP.

**Allow control from Home Assistant** adds switches (each Wi-Fi network, the guest Wi-Fi, pause a
device or a parental group) and a restart button. Each change goes through safe apply like a change
in Orbo: the router keeps it only when it can still reach the broker afterwards, otherwise it undoes
it within a minute. Anyone allowed to publish on your broker can use these controls.

**Remove from Home Assistant** clears what the router published, and Home Assistant removes the
router. Without a broker, Home Assistant's own OpenWrt (ubus) integration can track presence with a
read-only account of its own (Settings › Accounts); the Integrations screen shows the lines to add.

## Satellites: extending the Wi-Fi with a second Orbo router

A second router running Orbo can extend the Wi-Fi as a satellite (mesh). On the main router, open **Wi-Fi ›
Satellites (mesh)**: install the mesh Wi-Fi package when asked (it replaces the standard one; the Wi-Fi restarts
for a few seconds), pick the radio for the mesh link (5 GHz is faster, 2.4 GHz reaches further) and turn mesh on.
The radio moves to a fixed channel. Once applied, unfold the pairing code and copy it. *Back to router mode* on
a satellite's Internet screen re-runs the wizard's Internet step.

On the satellite, choose **Satellite of another Orbo router** in the setup wizard (Internet step; the
**Internet** screen's *Make this router a satellite* opens it there), paste the code and pick the link: **Wi-Fi mesh** (an 802.11s link on the main router's
channel) or **Cable** (from a LAN port of the main router into any port of the satellite). The satellite then
gets its address from the main router, stops its own DHCP, makes every port a LAN port and serves the main
router's Home Wi-Fi with fast roaming; Guest and Smart home Wi-Fi stay on the main router, unless it shares them
over the cable (below). Like bridge mode, it
applies with a 5 minute rollback and a guide to find Orbo again (the main router's device list, or the fallback
address `192.168.254.1` with a fixed address on the computer). The map shows each satellite with the link's
signal and rate. A radio whose driver cannot mesh is named on the Wi-Fi screen; a cable always works.

### Access point mode: Wi-Fi behind any router

For a big house with several access points on cables (ceiling access points on PoE, for example), each one
running Orbo can be an **access point**: it sits behind any router (an Orbo router, the ISP box, anything) and
only serves Wi-Fi. Choose **Access point (behind another router)** in the setup wizard's Internet step (the
**Internet** screen's *Access point* mode opens it there). Every port becomes a LAN port: plug the cable from
your router into any of them. The access point gets its address from that router and stops its own DHCP; the
Wi-Fi step still sets its Home Wi-Fi (give every access point the same name and password), with fast roaming on
so devices move from one access point to the next. Guest and Smart home Wi-Fi are turned off unless the cable
brings them (below). It applies with a 5 minute rollback and the same reconnection guide: find
the access point in your router's device list, or use the fallback address `192.168.254.1` with a fixed address
on the computer. The dashboard and the Internet screen then show "Access point behind" the router's address;
*Router* mode on the Internet screen re-runs the wizard to make it a router again.

### Switch mode: Orbo on a managed switch

A managed switch that runs OpenWrt can run Orbo too. It stays behind your main router, which gives the addresses and
the internet. On a device with no Internet port and no Wi-Fi, the setup wizard proposes this mode by itself; on any
other device choose **Use this device as a switch** in the wizard's Internet step, or *Switch* on the **Internet**
screen. It applies with a 5 minute rollback and the same reconnection guide as an access point.

Each port then has one use:

| Port | What it carries |
| --- | --- |
| **Home** | Your home network, for computers, TVs and simple switches. |
| **Trunk** | Home, Guest and Smart home together: for the cable to the main router, for access points and other switches. |
| **Guest**, **Smart home** | Only that network. |
| **Off** | Nothing. |

Guest and Smart home come from the main router: on an Orbo router, turn on *Share Guest and Smart home with access
points* first (below), then make the port to the main router a **Trunk** here. Another brand's router must use the same
VLAN tags, 40 (Guest) and 30 (Smart home).

**LAN & VLANs** shows the front panel, up to 52 ports: pick a port to see its speed, its traffic and the devices behind
it. A globe marks the port to the main router, and a highlighted number is the port you are connected through. Orbo asks
before moving either to another network, and if you lose the connection the change undoes itself after 60 seconds.
Screens for things the main router does (firewall, DNS, VPN…) are hidden. To update
Orbo on the switch from an Orbo main router, paste that router's code in **Settings** on the switch and allow it there. Link aggregation is not supported yet.

**Power over Ethernet (PoE).** On a device with PoE ports that OpenWrt can drive (most Realtek PoE switches), the same
screen shows the power used in all against what the device can give, a bolt on each port that gives power, and the
watts of the port you pick. There you can:

- **Restart the device**: cuts the power of the port for about ten seconds, for an access point or a camera that no
  longer answers (not shown when nothing takes power from the port). The power always comes back by itself, even if you close the page.
- **Turn PoE off** or on for good. Like any change it waits for *Review and apply*.

Both ask first, with a warning on the port you are connected through and on the port of the main router. When OpenWrt
does not know how much power the device can give, Orbo says so. Nothing of this shows on a device without PoE.

**Guest and Smart home on access points.** Behind an Orbo router, access points can serve these networks too:

1. On the main router, **LAN & VLANs › VLANs**: turn on *Share Guest and Smart home with access points*. Its LAN
   ports then also carry the two networks, with VLAN tags 40 (Guest) and 30 (Smart home). Do this first.
2. On each access point, in the setup wizard's Internet step, turn on *The cable brings Guest and Smart home*, and
   give these networks the main router's names and passwords in the Wi-Fi step.

The main router still gives the addresses and applies its firewall. The access point has no address on these
networks, so guests cannot open its interface. A switch in between must let VLAN tags through: most unmanaged ones
do, a managed one must be told to. Two guests on the same access point cannot reach each other; guests on different
access points can. Not available behind another brand's router unless it uses the same VLAN tags.

**On a satellite linked by a cable**, only step 1 is needed: the pairing code then holds these networks and the
satellite serves them. Turn the sharing on before copying the code. Later Wi-Fi changes follow with a sync code (below).

**On a satellite on the Wi-Fi mesh link** (experimental: not confirmed on real routers yet, off by default):

1. On the main router, **Wi-Fi › Satellites (mesh)**: install the `vxlan` package when asked (the network restarts
   for a few seconds), then turn on *Guest and Smart home on mesh satellites*.
2. On each satellite, install the same package and pair it again with the new code (**Internet › Make this router a
   satellite**).

The main router still gives the addresses and applies its firewall. Home needs IPv6 on (it is by default; an Internet
provider with IPv6 is not needed). Packets are a little smaller on these networks (1430 bytes): most devices adapt by
themselves. As with VLAN tags on a cable, a device on your Home network could reach into Guest or Smart home, never
the other way round. If something does not work, turn the switch off: everything goes back to how it was.

### Passwords per person or device

**Wi-Fi › Passwords per person or device** gives one Wi-Fi name several passwords: one for the cleaner that leads to
Guest, one for the lamps that leads to Smart home, one for a child that leads to Home. Each has a name; **Show** gives
its QR code, **Revoke** disconnects the devices that use it, and only those.

- The network becomes **WPA2**: with WPA3 a router cannot tell which password a device uses. On 6 GHz, which is WPA3
  only, the network's own password is the only one.
- With a password that leads to another network, **fast roaming** is off on that Wi-Fi name.
- Some Wi-Fi chips (recent Qualcomm ones: the `ath11k` and `ath12k` drivers) cannot send devices of one name to
  different networks. The screen says so, and offers passwords for the network itself only.
- Access points that follow the main router get the passwords too; add and revoke them on the main router.
- Two guests who use such passwords on the same band may be able to reach each other, unlike on the guest Wi-Fi itself.
- LuCI does not show these passwords. The full backup (System) contains them, the history of changes does not.

### Wi-Fi schedules

**Wi-Fi › Wi-Fi schedules** turns a network off at the hours and days you choose, for example the guest Wi-Fi at
night. The router does it by itself, in its own time zone. **On until tomorrow** skips the current or next off time once.
A network you turned off yourself stays off, and one you turn on during its off time stays on until that ends. During a
temporary guest access the guest Wi-Fi stays on, its schedule applies again afterwards; if that access turned the guest
Wi-Fi off, no schedule turns it back on. Orbo warns when a schedule leaves no Home Wi-Fi: it can then be reached only by cable. After a power cut the networks are on
until the router has set its clock from the internet. Access points that follow the main router's Wi-Fi settings
(below) follow its schedules too; if the main router is away in the morning, they turn the network on once it is back.

### One place for the Wi-Fi name and password

Orbo access points and satellites can follow the Wi-Fi settings of the main Orbo router, so a new password is
typed once:

1. On the main router, **Wi-Fi › Access points that follow this Wi-Fi**: give the access point a name and choose
   *Add an access point*. Orbo shows a code, once.
2. On the access point, **Wi-Fi › Wi-Fi of the main router**: paste the code and choose *Follow*.

From then on it asks the main router once a minute and copies the name, password, security, on or off and fast
roaming of Home, and of Guest and Smart home where the cable brings them. Channels and power stay its own. An
access point that was off catches up when it is back. If new settings cut it off from the main router, it goes
back to the earlier ones by itself and tries again later. The card on the main router says which access points
are up to date.

A name or password changed on the access point is put back within a minute: change it on the main router. The
passwords travel encrypted, with a key that only that access point has. Removing an access point on the main
router stops its key; change the Wi-Fi password too if the device was lost or stolen.

**Updating Orbo on the access points.** The main router can start the Orbo update of the devices that follow it (access
points, satellites, switches), from **Settings › Orbo on your access points**:

1. Update each of them by hand once to a version that has this (1.8 or later): **Settings › About** on the device.
2. On each one, **Settings › Updates from the main router**: turn on *Let the main router update Orbo here*. It is off
   until you do.
3. Update the main router first, then choose *Update* or *Update all* there.

They are updated one at a time, about three minutes each, and you can close the page. If one does not come back with the
new version within about 15 minutes, or cannot update, Orbo stops there, says why, and leaves the others as they are. Each
device downloads the signed package itself: the main router can only say "update now". This updates Orbo, not OpenWrt.

**Channel plan.** With at least one access point that follows this Wi-Fi, **Wi-Fi › Channel plan** suggests channels,
widths and transmit power so that your routers do not disturb each other. *Make a plan* has each of them look around
for a few seconds; the answers take about two minutes. Then apply the suggestions one router at a time, or all at
once. Nothing changes before that. An access point goes back to its earlier channel by itself if the new one does not
work. Only channels, widths and powers that your country and the hardware allow are suggested. A radio that carries a
mesh link is left alone, and so is an access point with an Orbo older than this feature: update it first. Power is only
ever lowered; **Wi-Fi › Radios › Use full power**, on the router concerned, undoes that.

Fast roaming (802.11r and k, and v with the mesh package) can also be turned on per network on its own, for
several access points with the same name.

## Guest access for a few hours

**Wi-Fi › Temporary guest access** opens the guest Wi-Fi for 2, 4 or 8 hours, a day or until the end of the weekend,
with a new password. Choose what happens at the end: the **password changes**, or the **guest Wi-Fi turns off** (its
password changes too). Apply and keep like any other change; the card then shows a QR code for your guests, the time
left, and *End now*.

- Making a guest access replaces the guest password: devices that had the earlier one are disconnected.
- It ends by itself, also after a restart or a power cut. When the router starts, its clock can be wrong until it
  reaches a time server: Orbo then counts the time it has been running, so guests are never cut off early. Without
  Internet the end can come later than planned.
- If you have Wi-Fi changes waiting to be applied, the end waits for them, 15 minutes at most.
- Orbo access points that follow this router (above) take the new password, and the end, within about a minute.
- Removing Orbo during a guest access leaves the guest Wi-Fi on: end it first.

## Why isn't it working?

**Internet › Why isn't it working?** tests the connection step by step (cable, address, box, Internet, site names, a
web page) and says in one sentence where it breaks and what to do. It runs only when you press *Check the
connection*. Below it, ping, traceroute and DNS lookup of a host you choose.

A device's page has the same card for that device: is it connected, blocked, paused by parental controls, without an
address, or on a weak Wi-Fi signal?

## Slow or damaged cables, and loops

**LAN & VLANs › Cable health** tells you when a port gets slower than it usually is (an access point that falls from
1 Gbps to 100 Mbps, most often a damaged cable), when a port keeps receiving damaged data, and when two ports are
probably joined in a loop, each with what to do. You also get it in your notifications, once a day at most per port.

Orbo learns the usual speed of a port in 10 minutes. A device that is always 100 Mbps raises nothing, nor does a
computer that slows its link while it sleeps, nor another, slower device plugged into the port. If a slower speed is
fine, press **This speed is normal**. Some switch chips do not report damaged data: then only the speed is checked.

Orbo only tells you about a loop. It does not cut any port and does not turn loop protection (STP) on.

## Is my line as fast as promised?

**Internet › Speed test › Scheduled speed test** (off by default) runs the speed test every day or every week at the
time you choose. For each line, type the speed of your plan. Orbo tells you once, through your notifications and in
**Logs**, when three tests in a row are under 70 % of it.

- Orbo does not blame your provider when the limit is on your side: the smart queue's own speed, a slow port or cable,
  a router whose processor cannot keep up, Wi-Fi in between, or somebody using the line during the test. The card then
  says which one, and the test does not count.
- Each test uses data: up to 1 GB or more each way on a very fast line. The dialog shows how much per test and per
  month. Lines with a data allowance (below) are skipped unless you say otherwise.
- With several lines, testing one other than the main one needs multi-WAN (mwan3).
- At that time the router contacts the speed-test server by itself. A far or busy server also gives low results: try a
  test by hand at another hour before you call your provider.

## Data allowance for 4G and metered lines

**Internet › Data allowance** counts what each Internet line uses per month, download and upload together. Set the
allowance and the day your plan starts again (the last day in shorter months). Orbo tells you at 80 % and at 100 %
through your notifications, and in **Logs**.

*Cut off at 100 %* (off by default) stops the line until the reset day. With dual WAN, traffic moves to the other
line. Orbo and your home network keep working, but remote access through that line stops. *Allow until the reset* on
the Internet screen lifts it at once; it also ends by itself on the reset day.

Your operator's count is the one that is billed and it can differ: rounding, other devices on the same plan, another
reset hour. Type its figure in *Used so far this period* to match it. The count survives restarts; a power cut can
lose up to the last hour. The cut-off comes a minute or two after 100 %, so leave a margin on expensive plans.

## A summary every week

**Notifications › Weekly summary** (off by default) sends one short message a week, on the day and time you choose:
Internet outages and how long they lasted, new devices, data used per line and by the five busiest devices, updates
and the last backup. *Preview* shows the message as it would leave now; *Send it now* sends it.

- What the router has no data for is left out, and a part that does not cover the whole week says since when. The
  first summary after you turn it on is therefore short. A restart clears the data counters, unless *Keep
  history after reboot* is on in **Traffic**.
- An access point or a switch has little to report: turn the summary on at your main router.
- If the router was off or offline at that time, the summary leaves when it is back, within three days.

## Approving new devices

**Clients › Approve new devices** (off by default): a device that joins your network for the first time has no Internet
until you approve it, on the dashboard, in **Clients**, or from the notification, which links to its page.

- When you turn it on, every device the router already knows is approved, also the ones that are off.
- A waiting device still reaches Orbo and your other devices, so you cannot lock yourself out.
- Turning it off gives everybody Internet. Turning it on again approves every device known then, also the ones that
  were waiting.
- Phones and laptops can use a private Wi-Fi address that changes; the device then comes back as a new one. In its
  Wi-Fi settings for your network, choose a fixed address (iPhone) or the device's own address (Android).
- An address can be copied: this keeps unknown devices out, not a determined attacker. If you see a device you do not
  know, change the Wi-Fi password too.
- If the list is lost or damaged, every device has Internet and Orbo says so: press *Start again*.
- On an access point or in bridge mode it is not available: turn it on in the main router.

## Wi-Fi quality of a device

A device's page shows its **Wi-Fi quality** over the last 24 hours: a sentence on what it means, the signal and the
link rate over time, and its moves between bands and access points. **Wi-Fi › Signal of your devices** lists the ones with a weak
signal, that keep switching, or that hold on to a far access point. Orbo reads this once a minute and keeps it in
memory: it is gone after a restart. Orbo access points are included once they follow this router's Wi-Fi (*One place
for the Wi-Fi name and password*, above); others are not.

## Access points in the device list

Orbo recognises the access points on your network and marks them with an access point icon in **Clients** (the
*Access points* filter appears when there is one) and on the **Topology** map: other Orbo routers (a satellite, or
an Orbo in access point mode: each Orbo announces its role on the network), and devices from makers of dedicated
access points (Aruba, Ubiquiti, Ruckus, Meraki, EnGenius, Cambium). Open one: its **Access point** card says what
it is ("Orbo access point", "Ubiquiti access point"…), whether it is online and since when, and how it is linked
(cable or mesh). **Open its interface** opens its own web page (Orbo on port 8888). An access point should keep
its address: when it has no fixed IP yet, the card offers to give it one. Orbo guesses from the maker, so it can
be wrong: the switch *This device is an access point* on any device's page marks or unmarks it.

## Two-step sign-in

Settings › Two-step sign-in asks for a 6-digit code from an authenticator app (Google Authenticator, Aegis,
1Password, the iPhone's Passwords app…) after your password. Turn it on, scan the QR code, type the code the app
shows, and save the ten recovery codes: each one signs you in once without the phone. Each account turns it on for
itself; family accounts do not have it.

**What it protects, and what it does not.** The router itself refuses Orbo to anyone who only has the password. But
**LuCI and SSH still open with the password alone**, and whoever gets in there can change everything, this setting
included. For a real gain, also use a strong password and an SSH key (Settings › SSH with keys only).

- **Lost your phone?** Use a recovery code, then turn two-step sign-in off or on again with the new phone.
- **Lost the codes too?** Another admin can turn it off for you in Settings › Accounts. Or connect over SSH,
  which does not ask for a code, and run `/usr/libexec/orbo-twostep off root` (or your user name).
- **After a power cut without Internet** the router may not know the time yet. It then goes by the clock of your phone
  or computer; a recovery code always works.
- **Backups** do not contain the secret. After a factory reset, or on another router, the password alone works again:
  turn two-step sign-in on once more. A firmware upgrade that keeps the settings keeps it on.
- **Going back to an Orbo older than 1.8**: turn it off first, that version does not know it.

## Themes and language

Orbo follows the light or dark setting of your device; Settings › Appearance can force one. The
language is English by default; Settings › Appearance › Language switches to French (Français).

## Orbo on your phone

Orbo can sit on your phone's home screen like an app: it opens full screen, without the browser's
address bar, with the Orbo icon.

**Add it to the home screen**

- **Android (Chrome):** open Orbo, then the **⋮** menu › **Add to home screen** (or **Install app**).
- **iPhone and iPad (Safari):** open Orbo, then **Share** › **Add to Home Screen**.

This works on both addresses, `http://<router-ip>:8888` and `https://<router-ip>:8889`. The icon opens
the address you added it from, so add it from the one you use.

**The "router unreachable" screen (HTTPS only).** Opened from the https address (8889) with the
router's certificate trusted (below), Orbo keeps its own files on the phone. When the router does not
answer, for example when you are away from home, it shows *Can't reach your router* instead of a
browser error, and tries again every 15 seconds. Your settings, the session and everything Orbo reads
from the router are never kept on the phone; Orbo still only works on your home network. On plain
http (8888) phones do not allow this (browsers keep it to secure pages), so the icon opens the page
like a bookmark and a browser error shows when the router is away. After an update (Settings › About
› Update Orbo) the phone fetches the new version the next time Orbo opens; the old files are deleted.

**Trust the router's certificate.** The router makes its own certificate for 8889, so browsers warn
about it. Accepting the warning is enough to use Orbo, but not for the offline screen: the phone must
trust the certificate. The certificate is in `/etc/orbo/orbo.crt` on the router; copy it to a
computer with `scp -O root@<router-ip>:/etc/orbo/orbo.crt .`, then send it to the phone (mail it to
yourself, or put it in your cloud drive).

- **Android:** Settings › Security (or *Security & privacy*) › *More security settings* ›
  *Encryption & credentials* › **Install a certificate** › **CA certificate**, accept the warning
  and pick `orbo.crt`. The menu names vary between phone brands; search the settings for
  "certificate". Then open `https://<router-ip>:8889` in Chrome: no warning any more.
- **iPhone and iPad:** open `orbo.crt` from Mail or Files, then Settings › *Profile Downloaded* ›
  **Install**. Then Settings › General › About › **Certificate Trust Settings** and turn on full trust
  for it. Open `https://<router-ip>:8889` in Safari.

Trust it only on your own devices: a trusted certificate lets the router prove it is your router.
It lasts 825 days and stays the same across Orbo updates; a reset of the router or deleting
`/etc/orbo` makes a new one, which must be trusted again. To undo, remove it in the same settings
(Android: *Trusted credentials* › *User*; iPhone: Settings › General › VPN & Device Management).

## Try it without a router

The demo (`npm run dev:demo` in `ui/`, or the published demo site) is the same UI with a simulated
router. The password is `demo`. Nothing you do there leaves the browser.

See also [troubleshooting.md](troubleshooting.md).
