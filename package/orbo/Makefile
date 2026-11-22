#
# Copyright 2026 The Orbo authors
# SPDX-License-Identifier: Apache-2.0
#
# OpenWrt package for Orbo. Written to the openwrt/packages contribution
# guidelines so it can be submitted upstream later. Built with the OpenWrt
# 25.12 SDK, which produces .apk packages only.
#
# The UI is a prebuilt static bundle (ui/dist). For an upstream submission it
# will come from a release tarball (PKG_SOURCE) instead of ORBO_ROOT.

include $(TOPDIR)/rules.mk

PKG_NAME:=orbo
# x-release-please-start-version
PKG_VERSION:=0.0.0
# x-release-please-end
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
	+ucode-mod-uci +ucode-mod-ubus
endef

define Package/orbo/description
  Orbo is a static web UI served by its own uhttpd instance on port 8888
  (HTTP) and 8889 (HTTPS). It talks to OpenWrt through ubus and a few rpcd
  ucode plugins, applies every change with automatic rollback, and leaves
  LuCI untouched.
endef

define Package/orbo/conffiles
/etc/config/orbo
endef

define Package/orbo-full
  SECTION:=net
  CATEGORY:=Network
  SUBMENU:=Web Servers/Proxies
  TITLE:=Orbo with dual WAN, mesh Wi-Fi, SQM and WireGuard
  URL:=https://github.com/homelabki/Orbo
  PKGARCH:=all
  DEPENDS:=+orbo +mwan3 +wpad-mesh-mbedtls +usteer +sqm-scripts +wireguard-tools
endef

define Package/orbo-full/description
  Meta package that installs Orbo with the optional dependencies for dual
  WAN (mwan3), mesh Wi-Fi with roaming (wpad-mesh, usteer), smart queue
  management (sqm-scripts) and WireGuard. Features whose dependency is
  missing show an Install button in Orbo instead.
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
	$(INSTALL_DIR) $(1)/etc/uci-defaults
	$(INSTALL_BIN) $(ORBO_ROOT)/router/uci-defaults/90-orbo $(1)/etc/uci-defaults/90-orbo
	$(INSTALL_DIR) $(1)/etc/config
	$(INSTALL_CONF) $(ORBO_ROOT)/router/config/orbo $(1)/etc/config/orbo
endef

define Package/orbo/postinst
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] && exit 0
[ -f /etc/uci-defaults/90-orbo ] && ( . /etc/uci-defaults/90-orbo ) && rm -f /etc/uci-defaults/90-orbo
/etc/init.d/rpcd reload
/etc/init.d/uhttpd reload
exit 0
endef

define Package/orbo/prerm
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] && exit 0
uci -q delete uhttpd.orbo && uci commit uhttpd
/etc/init.d/uhttpd reload
exit 0
endef

define Package/orbo-full/install
	:
endef

$(eval $(call BuildPackage,orbo))
$(eval $(call BuildPackage,orbo-full))
