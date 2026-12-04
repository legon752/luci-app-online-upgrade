# SPDX-License-Identifier: GPL-2.0-only
#
# Hardened fork of gooyjq/luci-app-online-upgrade.

include $(TOPDIR)/rules.mk

LUCI_TITLE:=Firmware online upgrade from GitHub Releases (verified)
LUCI_DEPENDS:=+luci-base +curl +jsonfilter +ca-bundle
LUCI_PKGARCH:=all

PKG_VERSION:=2.0.0
PKG_RELEASE:=1
PKG_LICENSE:=GPL-2.0-only
PKG_LICENSE_FILES:=LICENSE

define Package/luci-app-online-upgrade/conffiles
/etc/config/online-upgrade
endef

include $(TOPDIR)/feeds/luci/luci.mk

# call BuildPackage - OpenWrt buildroot signature
