# Troubleshooting

## I changed something and lost the connection

Wait. If you did not press **Keep changes**, the router goes back to the old settings 60 seconds after
**Apply** (sooner if its health check fails). Reconnect to the old Wi-Fi network or address and open
Orbo again. This is the normal safe-apply rollback ([user-guide.md](user-guide.md#safe-apply-you-cannot-lock-yourself-out)).

If you changed the router's address or Wi-Fi name on purpose, Orbo shows the new address to open
during the countdown: open it and press Keep there.

## I pressed Keep and now I cannot reach the router

Orbo never changes LuCI, so try, in order:

1. LuCI: `http://<router-ip>/` (port 80).
2. SSH: `ssh root@<router-ip>`, then look at what changed: `uci changes`, `logread | grep orbo`.
3. Restore the backup you made in Maintenance (`sysupgrade -r backup.tar.gz` over SSH, or LuCI ›
   System › Backup).
4. OpenWrt's failsafe mode (press the reset button briefly while the router boots), then
   `firstboot && reboot` for a factory reset. See the OpenWrt documentation for your device.

## Orbo does not open on port 8888 or 8889

- Orbo answers on the **home network only** (`rfc1918_filter`, and the Internet zone rejects the
  ports). Connect to the router's LAN or Wi-Fi.
- Check the instance over SSH: `uci show uhttpd.orbo` and `/etc/init.d/uhttpd restart`.
- With **Force HTTPS** on, 8888 redirects to 8889. To turn it off from SSH:
  `uci set orbo.main.force_https=0 && uci set uhttpd.orbo.redirect_https=0 && uci commit && /etc/init.d/uhttpd restart`.
- A certificate warning on 8889 is expected (the router signs its own certificate). If the
  certificate is broken, delete `/etc/orbo/orbo.crt` and `/etc/orbo/orbo.key` and reinstall Orbo
  (`apk fix orbo`) to make new ones.

## Sign-in fails

Orbo uses the router's `root` password (the same as LuCI and SSH). Change it over SSH with `passwd`.
After installing Orbo, sessions opened before the install need a new sign-in.

## The two-step code is refused, or I lost my phone

Use one of your recovery codes ("Use a recovery code" under the code field). Without them, connect over SSH, as
usual, and turn two-step sign-in off for your account:

```sh
/usr/libexec/orbo-twostep list       # who has it, and the router's time
/usr/libexec/orbo-twostep off root   # or your user name
```

Then sign in with the password alone. If codes are refused again and again, compare the time `list` shows with your
phone's: codes depend on it.

## A screen says a package is missing

Press **Install** on the screen (or in Packages). The router needs Internet access and free flash.
Over SSH: `apk update && apk add <package>`.

## A hotel or café Wi-Fi is connected but there is no internet

It probably has a sign-in page (captive portal). In **Internet**, press **Check for a sign-in page**,
then **Open the sign-in page** and sign in. Every device behind the router then has access.

- The page does not open: turn off any VPN and "secure DNS" in the browser or on the device, then open
  it again. Use a device on the router's own Wi-Fi or an Ethernet port.
- Orbo stops answering while you sign in: open it by its address (for example `http://192.168.1.1:8888`)
  instead of its name. This ends when you finish or after 10 minutes.
- The sign-in expires after a while on many networks: check again.

## I cannot find Orbo after switching to bridge mode

The computer still has its old address: unplug its cable and plug it back in (or turn its Wi-Fi off and on). Then:

- look for the router's name in the box's list of connected devices and open `http://<that address>:8888`;
- or set the computer to the fixed address `192.168.254.2`, mask `255.255.255.0`, and open `http://192.168.254.1:8888`
  (Orbo's fallback address on the LAN ports; `10.254.254.1` when the box itself uses 192.168.254.x).

If nobody presses **Keep changes** within 5 minutes, the router goes back to router mode by itself.

## Something else

Logs › System log, or `logread` over SSH. Open an issue with what you did, what you expected and the
log lines around it; never paste passwords or private keys.

## Uninstall

```sh
apk del orbo
```

This removes the UI, the plugins, Orbo's uhttpd instance and its cron lines; LuCI keeps working.
Settings Orbo made in the router's normal configuration (Wi-Fi, ports, firewall…) stay, like any
change made in LuCI. `/etc/config/orbo`, `/etc/config/orbo_parental` and `/etc/orbo/` (certificate,
optional saved history) stay too; delete them by hand if you want a clean slate. If DNS-over-HTTPS
was on, DNS goes back to your provider's servers.
