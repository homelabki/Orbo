#!/bin/sh
# Copyright 2026 The Orbo authors
# SPDX-License-Identifier: Apache-2.0
#
# Protocols `orbo_dhcp` and `orbo_dhcpv6` (#435), installed as /lib/netifd/proto/orbo-dhcp.sh: OpenWrt's own
# `dhcp` and `dhcpv6`, for a line whose DHCP options hold a secret (Orange's authentication value).
#
# netifd starts a DHCP client when the protocol's setup script hands it the whole command line, with `ubus call`.
# When the interface goes down at that moment the call is refused, `ubus` prints its arguments and netifd writes
# them to the system log: options given with `sendopts` are then in the log. Here they are in the list
# `secretopts` (same form as `sendopts`), which OpenWrt's scripts know nothing about, and the command handed to
# netifd is orbo-dhcp-client, which reads them from the configuration.
#
# netifd loads protocols only when it starts: see `orbo-orange protocols`.

. ./dhcp.sh >/dev/null
[ -r ./dhcpv6.sh ] && . ./dhcpv6.sh >/dev/null

# In place of netifd-proto.sh's, which is loaded again to do the work.
proto_run_command() {
	local interface="$1"
	shift

	. ../netifd-proto.sh
	proto_run_command "$interface" /lib/netifd/orbo-dhcp-client "$interface" "$@"
}

proto_orbo_dhcp_init_config() {
	proto_dhcp_init_config
	proto_config_add_array 'secretopts:list(string)'
}
proto_orbo_dhcp_setup() { proto_dhcp_setup "$@"; }
proto_orbo_dhcp_renew() { proto_dhcp_renew "$@"; }
proto_orbo_dhcp_teardown() { proto_dhcp_teardown "$@"; }

proto_orbo_dhcpv6_init_config() {
	proto_dhcpv6_init_config
	proto_config_add_array 'secretopts:list(string)'
}
proto_orbo_dhcpv6_setup() { proto_dhcpv6_setup "$@"; }
proto_orbo_dhcpv6_renew() { proto_dhcpv6_renew "$@"; }
proto_orbo_dhcpv6_teardown() { proto_dhcpv6_teardown "$@"; }

add_protocol orbo_dhcp
[ -r ./dhcpv6.sh ] && add_protocol orbo_dhcpv6
