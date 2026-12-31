# Copyright 2026 The Orbo authors
# SPDX-License-Identifier: Apache-2.0
#
# two-step sign-in (#395): installed in /lib/upgrade/, which sysupgrade sources. /etc/orbo/ is kept by
# sysupgrade; the secrets of two-step sign-in stay on the router through an upgrade but never go into a
# backup file (`sysupgrade -b`: Orbo's backups and LuCI's alike).

orbo_twostep_conffiles() {
	[ -n "$CONF_BACKUP" ] || [ "$CONF_BACKUP_LIST" = 1 ] || return 0
	sed -i -e '\,^/etc/orbo/twostep\.json,d' "$1"
}

sysupgrade_init_conffiles="$sysupgrade_init_conffiles orbo_twostep_conffiles"
