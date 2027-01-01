#
# Copyright 2026 The Orbo authors
# SPDX-License-Identifier: Apache-2.0
#
# OpenWrt package for Orbo. Written to the openwrt/packages contribution
# guidelines so it can be submitted upstream later. Built with the OpenWrt
# 25.12 SDK, which produces .apk packages only.
#
# The UI is a prebuilt static bundle (ui/dist). The openwrt/packages version
# (contrib/openwrt-packages/net/orbo, #76) installs the same files from the
# release source tarball (PKG_SOURCE) instead of ORBO_ROOT; keep both in sync
# (CI compares what they install).

include $(TOPDIR)/rules.mk

PKG_NAME:=orbo
PKG_VERSION:=1.9.0
PKG_RELEASE:=1

PKG_MAINTAINER:=The Orbo authors <https://github.com/homelabki/Orbo>
PKG_LICENSE:=Apache-2.0
PKG_LICENSE_FILES:=LICENSE

ORBO_ROOT ?= $(CURDIR)/../..

include $(INCLUDE_DIR)/package.mk

define Package/orbo
  SECTION:=net
  CATEGORY:=Network
  SUBMENU:=Web Servers/Proxies
  TITLE:=Orbo, a friendly web interface for OpenWrt
  URL:=https://github.com/homelabki/Orbo
  PKGARCH:=all
  DEPENDS:=+uhttpd +uhttpd-mod-ubus +rpcd +rpcd-mod-ucode +rpcd-mod-file \
	+rpcd-mod-iwinfo +rpcd-mod-luci +rpcd-mod-rpcsys +px5g-mbedtls +ucode-mod-fs \
	+ucode-mod-uci +ucode-mod-ubus +ucode-mod-socket +ucode-mod-digest +uclient-fetch \
	+ucode-mod-uclient +ucode-mod-uloop \
	+pppoe-discovery +umdns
endef

define Package/orbo/description
  Orbo is a static web UI served by its own uhttpd instance on port 8888
  (HTTP) and 8889 (HTTPS). It talks to OpenWrt through ubus and a few rpcd
  ucode plugins, applies every change with automatic rollback, and leaves
  LuCI untouched. On a router the setup wizard adds dual WAN (mwan3), smart
  queue management (sqm-scripts), WireGuard and DNS-over-HTTPS
  (https-dns-proxy); a switch or an access point goes without. umdns answers
  <hostname>.local on the network. It works with the Wi-Fi daemon the image
  already has (e.g. wpad-basic-mbedtls).
endef

# /etc/orbo/ (the generated certificate) is not a package file; listing it
# here adds it to /lib/upgrade/keep.d so sysupgrade keeps it.
# self-update (#225): Orbo's feed and its signing key are conffiles, so an edit
# is kept on upgrade and sysupgrade keeps them (`apk add orbo` works after it).
define Package/orbo/conffiles
/etc/config/orbo
/etc/config/orbo_parental
/etc/config/orbo_notify
/etc/config/orbo_allowance
/etc/orbo/
/etc/apk/keys/orbo.pem
/etc/apk/repositories.d/orbo.list
endef

define Build/Compile
endef

define Package/orbo/install
	$(INSTALL_DIR) $(1)/www/orbo
	$(CP) $(ORBO_ROOT)/ui/dist/. $(1)/www/orbo/
	$(INSTALL_DIR) $(1)/usr/share/rpcd/acl.d
	$(INSTALL_DATA) $(ORBO_ROOT)/router/acl/orbo.json $(1)/usr/share/rpcd/acl.d/orbo.json
	$(INSTALL_DIR) $(1)/usr/share/rpcd/ucode
	$(INSTALL_DATA) $(ORBO_ROOT)/router/ucode/*.uc $(1)/usr/share/rpcd/ucode/
	$(INSTALL_DIR) $(1)/usr/share/ucode/orbo
	$(INSTALL_DATA) $(ORBO_ROOT)/router/lib/orbo/*.uc $(1)/usr/share/ucode/orbo/
	# events (#63): hotplug hooks and the one-shot writer they run (no daemon)
	$(INSTALL_DIR) $(1)/usr/libexec
	$(INSTALL_BIN) $(ORBO_ROOT)/router/libexec/orbo-event $(1)/usr/libexec/orbo-event
	$(INSTALL_DIR) $(1)/etc/hotplug.d/iface $(1)/etc/hotplug.d/dhcp $(1)/etc/hotplug.d/net
	$(INSTALL_DATA) $(ORBO_ROOT)/router/hotplug/iface/90-orbo-events $(1)/etc/hotplug.d/iface/90-orbo-events
	$(INSTALL_DATA) $(ORBO_ROOT)/router/hotplug/dhcp/90-orbo-events $(1)/etc/hotplug.d/dhcp/90-orbo-events
	$(INSTALL_DATA) $(ORBO_ROOT)/router/hotplug/net/90-orbo-events $(1)/etc/hotplug.d/net/90-orbo-events
	# mesh networks (#367): the VXLAN of Guest and Smart home joins its bridge
	$(INSTALL_DATA) $(ORBO_ROOT)/router/hotplug/iface/20-orbo-mesh $(1)/etc/hotplug.d/iface/20-orbo-mesh
	# Orange (#425): the packet priorities of the line, loaded by the DHCP clients' hooks and hotplug (no daemon)
	$(INSTALL_BIN) $(ORBO_ROOT)/router/libexec/orbo-orange $(1)/usr/libexec/orbo-orange
	$(INSTALL_DATA) $(ORBO_ROOT)/router/hotplug/iface/20-orbo-orange $(1)/etc/hotplug.d/iface/20-orbo-orange
	$(INSTALL_DIR) $(1)/etc/udhcpc.user.d $(1)/etc/odhcp6c.user.d
	$(INSTALL_DATA) $(ORBO_ROOT)/router/hotplug/udhcpc/orbo-orange $(1)/etc/udhcpc.user.d/orbo-orange
	$(INSTALL_DATA) $(ORBO_ROOT)/router/hotplug/odhcp6c/orbo-orange $(1)/etc/odhcp6c.user.d/orbo-orange
	# its protocols (#435): DHCP with options that stay out of the system log
	$(INSTALL_DIR) $(1)/lib/netifd/proto
	$(INSTALL_BIN) $(ORBO_ROOT)/router/netifd/orbo-dhcp-client $(1)/lib/netifd/orbo-dhcp-client
	$(INSTALL_BIN) $(ORBO_ROOT)/router/netifd/orbo-dhcp.sh $(1)/lib/netifd/proto/orbo-dhcp.sh
	# Free (#425): keeps its IPv4 tunnel, run by the DHCPv6 client's hook and hotplug (no daemon)
	$(INSTALL_BIN) $(ORBO_ROOT)/router/libexec/orbo-free $(1)/usr/libexec/orbo-free
	$(INSTALL_DATA) $(ORBO_ROOT)/router/hotplug/iface/20-orbo-free $(1)/etc/hotplug.d/iface/20-orbo-free
	$(INSTALL_DATA) $(ORBO_ROOT)/router/hotplug/odhcp6c/orbo-free $(1)/etc/odhcp6c.user.d/orbo-free
	$(INSTALL_DIR) $(1)/etc/uci-defaults
	$(INSTALL_BIN) $(ORBO_ROOT)/router/uci-defaults/90-orbo $(1)/etc/uci-defaults/90-orbo
	$(INSTALL_DIR) $(1)/etc/config
	$(INSTALL_CONF) $(ORBO_ROOT)/router/config/orbo $(1)/etc/config/orbo
	# traffic (#41): the sampler busybox crond runs once a minute (no daemon)
	$(INSTALL_DIR) $(1)/usr/libexec
	$(INSTALL_BIN) $(ORBO_ROOT)/router/libexec/orbo-traffic $(1)/usr/libexec/orbo-traffic
	# dns (#56): blocklist downloads and DNS counters, run by busybox crond once a minute (no daemon)
	$(INSTALL_BIN) $(ORBO_ROOT)/router/libexec/orbo-dns $(1)/usr/libexec/orbo-dns
	# parental (#58): sync run by cron and procd (no daemon), its init script, the fw4 include
	# and the config
	$(INSTALL_BIN) $(ORBO_ROOT)/router/libexec/orbo-parental $(1)/usr/libexec/orbo-parental
	$(INSTALL_DIR) $(1)/etc/init.d
	$(INSTALL_BIN) $(ORBO_ROOT)/router/init.d/orbo-parental $(1)/etc/init.d/orbo-parental
	# settings (#64): Force HTTPS sync, orbo.main.force_https → uhttpd.orbo.redirect_https (no instance)
	$(INSTALL_BIN) $(ORBO_ROOT)/router/init.d/orbo-https $(1)/etc/init.d/orbo-https
	# mdns (#317): <hostname>.local and Orbo's web UI announced by umdns; procd service without
	# instance that keeps umdns on the right networks (bridge mode) and follows hostname changes
	$(INSTALL_BIN) $(ORBO_ROOT)/router/init.d/orbo-mdns $(1)/etc/init.d/orbo-mdns
	$(INSTALL_DIR) $(1)/etc/umdns
	$(INSTALL_DATA) $(ORBO_ROOT)/router/umdns/orbo.json $(1)/etc/umdns/orbo.json
	# casting and printers (#362): avahi as an mDNS reflector, only while turned on (optional package)
	$(INSTALL_BIN) $(ORBO_ROOT)/router/init.d/orbo-reflector $(1)/etc/init.d/orbo-reflector
	$(INSTALL_BIN) $(ORBO_ROOT)/router/libexec/orbo-reflector $(1)/usr/libexec/orbo-reflector
	# TV box port (#425): igmpproxy, only while a port has the role (optional package)
	$(INSTALL_BIN) $(ORBO_ROOT)/router/init.d/orbo-free $(1)/etc/init.d/orbo-free
	$(INSTALL_BIN) $(ORBO_ROOT)/router/init.d/orbo-tv $(1)/etc/init.d/orbo-tv
	$(INSTALL_BIN) $(ORBO_ROOT)/router/libexec/orbo-tv $(1)/usr/libexec/orbo-tv
	$(INSTALL_DIR) $(1)/usr/share/nftables.d/ruleset-post
	$(INSTALL_DATA) $(ORBO_ROOT)/router/nftables.d/ruleset-post/90-orbo-parental.nft \
		$(1)/usr/share/nftables.d/ruleset-post/90-orbo-parental.nft
	$(INSTALL_CONF) $(ORBO_ROOT)/router/config/orbo_parental $(1)/etc/config/orbo_parental
	# wan (#28): print-only udhcpc script for orbo.wan detect
	$(INSTALL_BIN) $(ORBO_ROOT)/router/libexec/orbo-dhcp-probe $(1)/usr/libexec/orbo-dhcp-probe
	# speed test (#61): the one-shot runner orbo.speedtest start launches (no daemon)
	$(INSTALL_BIN) $(ORBO_ROOT)/router/libexec/orbo-speedtest $(1)/usr/libexec/orbo-speedtest
	# scheduled speed tests (#397): run by busybox crond at the chosen time, only while turned on
	$(INSTALL_BIN) $(ORBO_ROOT)/router/libexec/orbo-speedsched $(1)/usr/libexec/orbo-speedsched
	# public address (#426): the one-shot runner orbo.pubip lookup launches; the hooks do nothing unless the
	# automatic lookup is on
	$(INSTALL_BIN) $(ORBO_ROOT)/router/libexec/orbo-pubip $(1)/usr/libexec/orbo-pubip
	$(INSTALL_DATA) $(ORBO_ROOT)/router/hotplug/iface/95-orbo-pubip $(1)/etc/hotplug.d/iface/95-orbo-pubip
	$(INSTALL_DIR) $(1)/etc/hotplug.d/ntp
	$(INSTALL_DATA) $(ORBO_ROOT)/router/hotplug/ntp/95-orbo-pubip $(1)/etc/hotplug.d/ntp/95-orbo-pubip
	# connection check (#357): the one-shot runner orbo.check start / tool launches (never scheduled)
	$(INSTALL_BIN) $(ORBO_ROOT)/router/libexec/orbo-check $(1)/usr/libexec/orbo-check
	# apps (#78): the per-app traffic collector busybox crond runs once a minute (no daemon)
	$(INSTALL_BIN) $(ORBO_ROOT)/router/libexec/orbo-apps $(1)/usr/libexec/orbo-apps
	# connection quality (#254): the pinger busybox crond runs once a minute (no daemon, RAM only)
	$(INSTALL_BIN) $(ORBO_ROOT)/router/libexec/orbo-quality $(1)/usr/libexec/orbo-quality
	# wi-fi quality (#355): signal and rate per device, once a minute by busybox crond (RAM only)
	$(INSTALL_BIN) $(ORBO_ROOT)/router/libexec/orbo-wifiquality $(1)/usr/libexec/orbo-wifiquality
	# storage (#170): SMB users to ksmbd's password file, run by procd on ksmbd changes (no daemon)
	$(INSTALL_BIN) $(ORBO_ROOT)/router/libexec/orbo-smb-users $(1)/usr/libexec/orbo-smb-users
	$(INSTALL_BIN) $(ORBO_ROOT)/router/init.d/orbo-smb-users $(1)/etc/init.d/orbo-smb-users
	# terminal (#202): the per-session ttyd watchdog orbo.terminal open launches (no daemon)
	$(INSTALL_BIN) $(ORBO_ROOT)/router/libexec/orbo-terminal $(1)/usr/libexec/orbo-terminal
	# home assistant (#258): MQTT publisher run by busybox crond and hotplug, and the procd listener
	# for commands (only while turned on), its init script and hotplug hooks
	$(INSTALL_BIN) $(ORBO_ROOT)/router/libexec/orbo-homeassistant $(1)/usr/libexec/orbo-homeassistant
	$(INSTALL_BIN) $(ORBO_ROOT)/router/init.d/orbo-homeassistant $(1)/etc/init.d/orbo-homeassistant
	$(INSTALL_DATA) $(ORBO_ROOT)/router/hotplug/iface/95-orbo-homeassistant $(1)/etc/hotplug.d/iface/95-orbo-homeassistant
	$(INSTALL_DATA) $(ORBO_ROOT)/router/hotplug/dhcp/95-orbo-homeassistant $(1)/etc/hotplug.d/dhcp/95-orbo-homeassistant
	# notifications (#253): sender and periodic checks run by busybox crond and hotplug (no daemon);
	# the settings hold secrets: INSTALL_CONF installs them 0600
	$(INSTALL_BIN) $(ORBO_ROOT)/router/libexec/orbo-notify $(1)/usr/libexec/orbo-notify
	$(INSTALL_BIN) $(ORBO_ROOT)/router/libexec/orbo-weekly $(1)/usr/libexec/orbo-weekly
	$(INSTALL_CONF) $(ORBO_ROOT)/router/config/orbo_notify $(1)/etc/config/orbo_notify
	# wi-fi sync (#354): the access point's job busybox crond runs once a minute (no daemon)
	$(INSTALL_BIN) $(ORBO_ROOT)/router/libexec/orbo-wifisync $(1)/usr/libexec/orbo-wifisync
	# data allowance (#363): counted once a minute by busybox crond (no daemon), saved on a clean
	# restart by its init script
	$(INSTALL_BIN) $(ORBO_ROOT)/router/libexec/orbo-allowance $(1)/usr/libexec/orbo-allowance
	$(INSTALL_BIN) $(ORBO_ROOT)/router/init.d/orbo-allowance $(1)/etc/init.d/orbo-allowance
	$(INSTALL_CONF) $(ORBO_ROOT)/router/config/orbo_allowance $(1)/etc/config/orbo_allowance
	# banip (#364): runs banIP for orbo.banip, by busybox crond and hotplug too (no daemon)
	$(INSTALL_BIN) $(ORBO_ROOT)/router/libexec/orbo-banip $(1)/usr/libexec/orbo-banip
	$(INSTALL_DATA) $(ORBO_ROOT)/router/hotplug/iface/95-orbo-banip $(1)/etc/hotplug.d/iface/95-orbo-banip
	# guest access (#359): its end, checked by busybox crond once a minute (no daemon), and the ntpd hook that
	# says when the clock can be trusted
	$(INSTALL_BIN) $(ORBO_ROOT)/router/libexec/orbo-guestpass $(1)/usr/libexec/orbo-guestpass
	$(INSTALL_DIR) $(1)/etc/hotplug.d/ntp
	$(INSTALL_DATA) $(ORBO_ROOT)/router/hotplug/ntp/90-orbo-clock $(1)/etc/hotplug.d/ntp/90-orbo-clock
	# wi-fi schedules (#360): the job busybox crond runs once a minute (no daemon)
	$(INSTALL_BIN) $(ORBO_ROOT)/router/libexec/orbo-wifischedule $(1)/usr/libexec/orbo-wifischedule
	# cable health (#393): link speed, errors and loops, once a minute by busybox crond (no daemon)
	$(INSTALL_BIN) $(ORBO_ROOT)/router/libexec/orbo-cables $(1)/usr/libexec/orbo-cables
	# two-step sign-in (#395): the way back over SSH, and the hook that keeps its secrets out of backups
	$(INSTALL_BIN) $(ORBO_ROOT)/router/libexec/orbo-twostep $(1)/usr/libexec/orbo-twostep
	$(INSTALL_DIR) $(1)/lib/upgrade
	$(INSTALL_DATA) $(ORBO_ROOT)/router/upgrade/orbo-twostep.sh $(1)/lib/upgrade/orbo-twostep.sh
	# lights (#400): the only writer of /sys/class/leds, run at boot, by orbo.leds and by busybox crond (no daemon)
	$(INSTALL_BIN) $(ORBO_ROOT)/router/libexec/orbo-leds $(1)/usr/libexec/orbo-leds
	$(INSTALL_BIN) $(ORBO_ROOT)/router/init.d/orbo-leds $(1)/etc/init.d/orbo-leds
	# poe (#402): restarts the device on a PoE port, run by orbo.poe and by busybox crond (no daemon)
	$(INSTALL_BIN) $(ORBO_ROOT)/router/libexec/orbo-poe $(1)/usr/libexec/orbo-poe
	# backups (#255): cron, the safe-apply hook and orbo.backup run it.
	$(INSTALL_BIN) $(ORBO_ROOT)/router/libexec/orbo-backup $(1)/usr/libexec/orbo-backup
	# router packages (#403): installs mwan3, sqm-scripts, wireguard-tools and https-dns-proxy on a router,
	# run by orbo.packages and, only while some are missing, by busybox crond once a minute (no daemon)
	$(INSTALL_BIN) $(ORBO_ROOT)/router/libexec/orbo-packages $(1)/usr/libexec/orbo-packages
	# firmware (#252): the one-shot online upgrade runner orbo.firmware check/build launches (no daemon)
	$(INSTALL_BIN) $(ORBO_ROOT)/router/libexec/orbo-asu $(1)/usr/libexec/orbo-asu
	# install space (#251): the one-shot extroot job orbo.storage useDrive / useFlash launch (no daemon)
	$(INSTALL_BIN) $(ORBO_ROOT)/router/libexec/orbo-space $(1)/usr/libexec/orbo-space
	# device approval (#358): the one-shot script procd and hotplug run (no daemon), its init script,
	# hotplug hook and fw4 include; the list of approved devices is /etc/orbo/approved.json
	$(INSTALL_BIN) $(ORBO_ROOT)/router/libexec/orbo-approval $(1)/usr/libexec/orbo-approval
	$(INSTALL_BIN) $(ORBO_ROOT)/router/init.d/orbo-approval $(1)/etc/init.d/orbo-approval
	$(INSTALL_DATA) $(ORBO_ROOT)/router/hotplug/iface/95-orbo-approval $(1)/etc/hotplug.d/iface/95-orbo-approval
	$(INSTALL_DATA) $(ORBO_ROOT)/router/nftables.d/ruleset-post/91-orbo-approval.nft \
		$(1)/usr/share/nftables.d/ruleset-post/91-orbo-approval.nft
	# mesh networks (#419): the VXLAN packets the router must not learn from
	$(INSTALL_DATA) $(ORBO_ROOT)/router/nftables.d/ruleset-post/92-orbo-mesh.nft \
		$(1)/usr/share/nftables.d/ruleset-post/92-orbo-mesh.nft
	# system (#66): sysupgrade keeps the crontab (the scheduled reboot and Orbo's cron lines)
	$(INSTALL_DIR) $(1)/lib/upgrade/keep.d
	$(INSTALL_DATA) $(ORBO_ROOT)/router/keep.d/orbo-crontab $(1)/lib/upgrade/keep.d/orbo-crontab
	# Wi-Fi passwords (#392): the files /etc/config/wireless names. apk del orbo leaves them: the Wi-Fi uses them
	$(INSTALL_DATA) $(ORBO_ROOT)/router/keep.d/orbo-wifi $(1)/lib/upgrade/keep.d/orbo-wifi
	# self-update (#225): Orbo's feed and the key it is signed with (keys/orbo.pem, the release key)
	$(INSTALL_DIR) $(1)/etc/apk/keys $(1)/etc/apk/repositories.d
	$(INSTALL_DATA) $(ORBO_ROOT)/keys/orbo.pem $(1)/etc/apk/keys/orbo.pem
	$(INSTALL_CONF) $(ORBO_ROOT)/router/apk/orbo.list $(1)/etc/apk/repositories.d/orbo.list
	# Whole-line comments are dropped from the installed ucode (about 100 KB of the 1 MB budget);
	# router/tests/unit/run.sh compiles the stripped files.
	$(ORBO_ROOT)/scripts/strip-ucode.sh $(1)/usr/share/rpcd/ucode/*.uc $(1)/usr/share/ucode/orbo/*.uc \
		$(1)/usr/libexec/orbo-*
endef

# apk runs these through its own hooks (include/package-pack.mk):
#   postinst -> post-install and post-upgrade, appended after default_postinst,
#               which has already sourced /etc/uci-defaults/90-orbo and
#               deleted it (the line below is only a fallback)
#   prerm    -> pre-deinstall: removal only, never on upgrade
#   postrm   -> post-deinstall: removal only, after the files are gone
# IPKG_INSTROOT is set when Orbo is built into an image; uci-defaults then
# runs at first boot.

define Package/orbo/postinst
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] && exit 0
[ -f /etc/uci-defaults/90-orbo ] && ( . /etc/uci-defaults/90-orbo ) && rm -f /etc/uci-defaults/90-orbo
/etc/init.d/rpcd reload
/etc/init.d/uhttpd reload
# vpn (#54): netifd loads protocol handlers only when it starts, so the wireguard handler that
# came with wireguard-tools in this transaction is unknown until netifd restarts. Restart the
# network once, only when the handler is missing (a few seconds without LAN, like LuCI asks for).
# Detached and delayed (#187): the LAN drop would otherwise cut the SSH session running
# `apk add` while the transaction is still open; now apk finishes first.
if [ -x /lib/netifd/proto/wireguard.sh ] && ! ubus call network get_proto_handlers 2>/dev/null | grep -q '"wireguard"'; then
	( trap '' HUP; sleep 3; /etc/init.d/network restart ) </dev/null >/dev/null 2>&1 &
fi
# router packages (#403): up to 1.7 orbo depended on mwan3, sqm-scripts, wireguard-tools and
# https-dns-proxy, so apk removes them later in this same transaction. On a router (or where they are in
# use) `keep` downloads them now and `restore` puts them back, asked for by name, once apk is done.
if [ -n "$${PKG_UPGRADE}" ]; then
	/usr/libexec/orbo-packages keep
	( trap '' HUP; /usr/libexec/orbo-packages restore ) </dev/null >/dev/null 2>&1 &
fi
# events (#63): dnsmasq passes leases to hotplug.d/dhcp only if a handler existed when it
# started; a reload restarts it once with --dhcp-script (same config, leases kept).
pidof dnsmasq >/dev/null && /etc/init.d/dnsmasq reload
# parental (#58): enable the procd service (boot sync, reload triggers) and sync once now.
/etc/init.d/orbo-parental enable
/etc/init.d/orbo-parental restart
# settings (#64): register the Force HTTPS reload trigger.
/etc/init.d/orbo-https enable
/etc/init.d/orbo-https start
# mdns (#317): umdns starts before Orbo's files exist in the same transaction; its jail mounts
# /etc/umdns only when that exists at start, so restart it to announce Orbo's web UI. Then the
# service that follows bridge mode and hostname changes.
/etc/init.d/umdns enable
/etc/init.d/umdns restart
/etc/init.d/orbo-mdns enable
/etc/init.d/orbo-mdns restart
# casting and printers (#362): follows orbo.mdns; no instance unless turned on.
/etc/init.d/orbo-reflector enable
/etc/init.d/orbo-reflector restart
# TV box port (#425): no instance unless a port has the role.
/etc/init.d/orbo-tv enable
/etc/init.d/orbo-tv restart
# Free (#425): registers its reload trigger, no instance.
/etc/init.d/orbo-free enable
/etc/init.d/orbo-free restart
# storage (#170): register the ksmbd reload trigger that writes the SMB users.
/etc/init.d/orbo-smb-users enable
/etc/init.d/orbo-smb-users start
# home assistant (#258): boot start of the commands listener (no instance unless turned on).
/etc/init.d/orbo-homeassistant enable
/etc/init.d/orbo-homeassistant restart
# data allowance (#363): count at boot, save on a clean restart.
/etc/init.d/orbo-allowance enable
/etc/init.d/orbo-allowance restart
# mesh networks (#419): their rules now, not at the next firewall start.
[ -e /sys/class/net/orbo_vx_guest ] || [ -e /sys/class/net/orbo_vx_iot ] && nft -f /usr/share/nftables.d/ruleset-post/92-orbo-mesh.nft
# lights (#400): off at boot and at night when they should be; nothing is touched unless turned on.
/etc/init.d/orbo-leds enable
/etc/init.d/orbo-leds restart
# device approval (#358): boot sync and reload triggers; nothing is enforced unless turned on.
/etc/init.d/orbo-approval enable
/etc/init.d/orbo-approval restart
# self-update (#225): the package adds Orbo's feed in repositories.d/orbo.list. When another feed
# list already has it (customfeeds.list from the manual install steps), comment ours out so apk
# does not read the feed twice.
orbo_feed=https://homelabki.github.io/Orbo/feed/packages.adb
orbo_list=/etc/apk/repositories.d/orbo.list
if grep -Eqs "^[[:space:]]*$$orbo_feed([[:space:]]|$$)" "$$orbo_list"; then
	for f in /etc/apk/repositories /etc/apk/repositories.d/*.list; do
		[ "$$f" = "$$orbo_list" ] && continue
		if grep -Eqs "^[[:space:]]*$$orbo_feed([[:space:]]|$$)" "$$f"; then
			sed -i "s|^[[:space:]]*$$orbo_feed|# already in $${f##*/}: &|" "$$orbo_list"
			break
		fi
	done
fi
# small devices (#403): apk cannot refuse a package cleanly (a failing pre-install leaves it half installed),
# so say it as the last line of the install.
orbo_kb=$$(sed -n 's/^MemTotal: *\([0-9]*\).*/\1/p' /proc/meminfo)
if [ "$${orbo_kb:-999999}" -lt 100000 ]; then
	echo "WARNING: this device has $$((orbo_kb / 1024)) MB of usable memory. Orbo needs a device with 128 MB:"
	echo "with less, the system runs out of memory and stops services. To remove it: apk del orbo"
fi
exit 0
endef

define Package/orbo/prerm
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] && exit 0
uci -q delete uhttpd.orbo && uci commit uhttpd
/etc/init.d/uhttpd reload
# parental (#58): no boot link left behind.
/etc/init.d/orbo-parental disable 2>/dev/null
/etc/init.d/orbo-approval disable 2>/dev/null
/etc/init.d/orbo-https disable 2>/dev/null
/etc/init.d/orbo-mdns disable 2>/dev/null
/etc/init.d/orbo-reflector stop 2>/dev/null
/etc/init.d/orbo-reflector disable 2>/dev/null
/etc/init.d/orbo-tv stop 2>/dev/null
/etc/init.d/orbo-tv disable 2>/dev/null
/etc/init.d/orbo-free disable 2>/dev/null
/etc/init.d/orbo-smb-users disable 2>/dev/null
/etc/init.d/orbo-homeassistant stop 2>/dev/null
/etc/init.d/orbo-homeassistant disable 2>/dev/null
/etc/init.d/orbo-allowance stop 2>/dev/null
/etc/init.d/orbo-allowance disable 2>/dev/null
# wi-fi schedules (#360): no network stays off with nothing left to turn it on again.
[ -x /usr/libexec/orbo-wifischedule ] && /usr/libexec/orbo-wifischedule release
# two-step sign-in (#395): /etc/config/rpcd as it was; the secrets stay in /etc/orbo for a reinstall.
[ -x /usr/libexec/orbo-twostep ] && /usr/libexec/orbo-twostep release
# lights (#400): on again, as OpenWrt set them.
/etc/init.d/orbo-leds disable 2>/dev/null
[ -x /usr/libexec/orbo-leds ] && /usr/libexec/orbo-leds release
# public address (#426): the ip rule of a lookup that was killed.
[ -x /usr/libexec/orbo-pubip ] && /usr/libexec/orbo-pubip clean
# poe (#402): a port whose device is being restarted gets its power back.
[ -x /usr/libexec/orbo-poe ] && /usr/libexec/orbo-poe release
# Orange (#435): the line goes on with OpenWrt's own DHCP protocols.
[ -x /usr/libexec/orbo-orange ] && /usr/libexec/orbo-orange release
exit 0
endef

# The certificate in /etc/orbo is kept on removal, like /etc/config/orbo, so
# a reinstall does not bring a new browser warning. Delete /etc/orbo by hand
# to drop it.
define Package/orbo/postrm
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] && exit 0
/etc/init.d/rpcd reload
# Orbo's cron lines go (those holding $$1, which has no '|'); crond restarts once, at the end.
cron_changed=0
orbo_uncron() {
	grep -qsF "$$1" /etc/crontabs/root || return 0
	sed -i "\|$$1|d" /etc/crontabs/root
	cron_changed=1
}
# traffic (#41): the sampler's cron line, its nftables table and its RAM data go.
# /etc/orbo/traffic.json (only there if persistence was turned on) stays, like the certificate.
orbo_uncron '/usr/libexec/orbo-traffic'
nft delete table inet orbo 2>/dev/null
rm -f /tmp/orbo/traffic/*
rmdir /tmp/orbo/traffic/lock /tmp/orbo/traffic 2>/dev/null
# dns (#56): the cron line, the RAM lists and logs, and Orbo's dnsmasq options. DoH stays while
# https-dns-proxy does (#403); else back to the ISP's DNS: 127.0.0.1#5053/#5054 would not answer.
orbo_uncron '/usr/libexec/orbo-dns'
dns_cfg=$$(uci -q show dhcp | sed -n "s/^dhcp\.\([^.=]*\)=dnsmasq$$/\1/p" | head -n1)
if [ -n "$$dns_cfg" ]; then
	case "$$(uci -q get dhcp.$$dns_cfg.serversfile)" in */.orbo-blocklist.servers) uci -q delete dhcp.$$dns_cfg.serversfile ;; esac
	if [ "$$(uci -q get dhcp.$$dns_cfg.logfacility)" = /tmp/orbo-dns-query.log ]; then
		uci -q delete dhcp.$$dns_cfg.logfacility
		uci -q delete dhcp.$$dns_cfg.logqueries
	fi
	if ! grep -q '^https-dns-proxy' /etc/apk/world && uci -q get dhcp.$$dns_cfg.server | grep -q '127\.0\.0\.1#505[34]'; then
		uci -q del_list dhcp.$$dns_cfg.server='127.0.0.1#5053'
		uci -q del_list dhcp.$$dns_cfg.server='127.0.0.1#5054'
		[ -n "$$(uci -q get dhcp.$$dns_cfg.server)" ] || uci -q delete dhcp.$$dns_cfg.noresolv
	fi
	[ -n "$$(uci -q changes dhcp)" ] && uci commit dhcp && /etc/init.d/dnsmasq restart
fi
rm -f /tmp/orbo/dns/lists/* /tmp/orbo/dns/groups/* /tmp/orbo/dns/*.json /tmp/orbo/dns/request
rmdir /tmp/orbo/dns/lists /tmp/orbo/dns/groups /tmp/orbo/dns/lock /tmp/orbo/dns/ulock /tmp/orbo/dns 2>/dev/null
rm -f /tmp/orbo-dns-query.log /tmp/dnsmasq.*.d/.orbo-blocklist.servers
# router packages (#403): the cron line and the list of those still to install go; installed ones stay.
orbo_uncron '/usr/libexec/orbo-packages'
rm -f /etc/orbo/packages.json /tmp/orbo/packages/wanted.json
# events (#63): the RAM event log goes with the package.
rm -f /tmp/orbo/events/log /tmp/orbo/events/log.1 /tmp/orbo/events/seq /tmp/orbo/events/seq.tmp /tmp/orbo/events/lock
rmdir /tmp/orbo/events 2>/dev/null
# parental (#58): the schedule and pause cron lines, the nftables table and the RAM state go
# (the fw4 include in /usr/share/nftables.d is a package file, already removed).
# /etc/config/orbo_parental stays, like /etc/config/orbo.
orbo_uncron '/usr/libexec/orbo-parental'
nft delete table inet orbo_parental 2>/dev/null
rm -f /tmp/orbo/parental/blocked.nft /tmp/orbo/parental/blocked.nft.tmp /tmp/orbo/parental/state.json /tmp/orbo/parental/state.json.tmp
rmdir /tmp/orbo/parental/lock /tmp/orbo/parental 2>/dev/null
# device approval (#358): the nftables table and the RAM state go; the list of approved devices
# (/etc/orbo/approved.json) stays with /etc/config/orbo.
nft delete table inet orbo_approval 2>/dev/null
rm -rf /tmp/orbo/approval
# mesh networks (#419)
nft delete table inet orbo_mesh 2>/dev/null
# change history (#399): the RAM file goes; the history (/etc/orbo/history.log) stays with the settings.
rm -f /var/run/orbo/history.json
# Orange (#425): the settings of the line stay, and its priority rules too while it is in use, until the next
# restart: without them Orange may refuse the line.
uci -q show orbo | grep -q "provider='orange'" || rm -f /var/run/orbo/orange-*
# captive portal (#185): the sign-in access (nftables table, routing rules) goes.
nft delete table inet orbo_portal 2>/dev/null
ip -4 rule del priority 790 2>/dev/null
ip -4 rule del priority 791 2>/dev/null
ip -4 route flush table 790 2>/dev/null
# connection quality (#254): the cron line and the RAM samples go.
orbo_uncron '/usr/libexec/orbo-quality'
rm -rf /tmp/orbo/quality
# wi-fi quality (#355): the cron line and the RAM samples go.
orbo_uncron '/usr/libexec/orbo-wifiquality'
rm -rf /tmp/orbo/wifiquality
# home assistant (#258): the cron line and the RAM files go; the settings, password and CA
# (/etc/config/orbo, /etc/orbo) stay like the certificate.
orbo_uncron '/usr/libexec/orbo-homeassistant'
rm -rf /var/run/orbo/homeassistant
# wi-fi sync (#354): the cron line and the RAM state go; the keys (/etc/orbo/wifisync.json) stay.
orbo_uncron '/usr/libexec/orbo-wifisync'
rm -f /var/run/orbo/wifisync.json /var/run/orbo/wifisync.req /var/run/orbo/wifiplan.json
# access point updates (#394): the queue goes.
rm -f /etc/orbo/apupdate.json
rmdir /var/run/orbo/wifisync.lock 2>/dev/null
# data allowance (#363): the cron line, the cut-off and the RAM count go; the settings and the saved
# count (/etc/orbo/allowance.json) stay.
orbo_uncron '/usr/libexec/orbo-allowance'
nft delete table inet orbo_allowance 2>/dev/null
rm -rf /tmp/orbo/allowance
# banip (#364): the cron line and the RAM state go; banIP (its own package) keeps its settings.
orbo_uncron '/usr/libexec/orbo-banip'
rm -rf /var/run/orbo/banip
# guest access (#359): the cron line and the RAM state go. A pass still running (orbo.guest_pass) stays:
# without Orbo nothing ends it, a reinstall does.
orbo_uncron '/usr/libexec/orbo-guestpass'
rm -f /var/run/orbo/guestpass.json /var/run/orbo/clock
rm -rf /var/run/orbo/guestpass-direct
rmdir /var/run/orbo/guestpass.lock 2>/dev/null
# wi-fi schedules (#360): the cron line and the RAM state go (prerm turned the networks on again).
orbo_uncron '/usr/libexec/orbo-wifischedule'
rm -f /var/run/orbo/wifischedule.json /var/run/orbo/wifischedule.req
rmdir /var/run/orbo/wifischedule.lock 2>/dev/null
# cable health (#393): the cron line and the RAM state go; the usual speeds (/etc/orbo/cables.json) stay.
orbo_uncron '/usr/libexec/orbo-cables'
rm -rf /tmp/orbo/cables
# scheduled speed tests (#397): the cron line goes; the counts (/etc/orbo/speedsched.json) stay.
orbo_uncron '/usr/libexec/orbo-speedsched'
# lights (#400): the cron line and the RAM state go (prerm turned them on again).
orbo_uncron '/usr/libexec/orbo-leds'
rm -f /var/run/orbo/leds.json /var/run/orbo/leds.json.tmp
rmdir /var/run/orbo/leds.lock 2>/dev/null
# poe (#402): the cron line and the RAM state go (prerm gave the power back).
orbo_uncron '/usr/libexec/orbo-poe'
rm -rf /var/run/orbo/poe
# speed test (#61): the RAM results go; /etc/orbo/speedtest.json (only with persist on) stays.
rm -rf /tmp/orbo/speedtest
# public address (#426): what was looked up (RAM only).
rm -rf /tmp/orbo/pubip
# connection check (#357): the last results in RAM go.
rm -rf /tmp/orbo/check
# system (#66): the reboot schedule's cron line and any upload in RAM go; orbo.reboot stays.
orbo_uncron '# orbo-reboot'
rm -rf /tmp/orbo/system
# backups (#255): the cron line and the RAM working files go; the history (/etc/orbo-backups, or
# orbo-backups/ on a USB drive) and orbo.backup stay, like the other settings.
orbo_uncron '# orbo-backup'
rm -rf /tmp/orbo/backup
# firmware (#252): the online upgrade's RAM state goes (a built image is in /tmp/orbo/system).
rm -rf /tmp/orbo/firmware
# procd (#141): procd's respawn retry goes back to its default, only where Orbo set it.
for s in $$(uci -q show system | sed -n 's/^system\.\([^.=]*\)\.orbo_respawn_retry=.*/\1/p'); do
	uci -q delete system.$$s.respawn_retry
	uci -q delete system.$$s.orbo_respawn_retry
	[ "$$s" = orbo_respawn ] && uci -q delete system.$$s
	uci commit system
done
# apps (#78): the collector's cron line and its RAM counters go. netifyd (its own package) stays as
# it is, with Orbo's local-only /etc/netifyd.conf.
orbo_uncron '/usr/libexec/orbo-apps'
rm -rf /tmp/orbo/apps
# notifications (#253): the cron line and the RAM queue go. /etc/config/orbo_notify (secrets, 0600)
# stays once edited (an apk conffile), like the known-device list /etc/orbo/notify-known.
orbo_uncron '/usr/libexec/orbo-notify'
rm -rf /tmp/orbo/notify
# mdns (#317): umdns (when it stays installed) stops announcing Orbo's web UI. orbo-mdns rewrites
# /etc/umdns/orbo.json with the role (#346): apk may keep that edited /etc file, so it goes here.
rm -f /etc/umdns/orbo.json /etc/umdns/orbo.json.apk-new /etc/umdns/orbo.json.tmp
ubus -t 5 call umdns reload >/dev/null 2>&1
# casting and printers (#362): the reflector's setting and its firewall sections go. avahi (its own
# package) stays installed, not running.
uci -q delete orbo.mdns && uci commit orbo
rm -f /var/etc/orbo-avahi.conf /var/run/orbo-reflector.fresh
# TV box port (#425): its network and the TV service stay with the settings of the line; the relay is stopped.
rm -f /var/etc/orbo-igmpproxy.conf
orbo_mdns_fw=$$(uci -q show firewall | sed -n 's/^firewall\.\(orbo_mdns_[A-Za-z0-9_]*\)=.*/\1/p')
if [ -n "$$orbo_mdns_fw" ]; then
	for s in $$orbo_mdns_fw; do uci -q delete firewall.$$s; done
	uci commit firewall
	/etc/init.d/firewall reload >/dev/null 2>&1
fi
[ "$$cron_changed" = 1 ] && [ -x /etc/init.d/cron ] && /etc/init.d/cron restart
exit 0
endef

$(eval $(call BuildPackage,orbo))
