# The names behind the pulzr_dst set: what a LAN client on the parkeze policy
# may reach (25-pulzr-lan). Sourced, with board.conf already sourced.
#
# One list for two writers. 25-pulzr-lan writes the set at first boot and
# after every upgrade; pulzr-adopt writes it again when an adoption names a
# manager, which would otherwise wait for the next upgrade to be reachable.
# pulzr-dns works out the same list for itself.

# The registrable domain of each endpoint: the image's, the broker the
# gateway was given, and the manager adoption named. dnsmasq matches a
# domain's subdomains too.
pulzr_dst_domains() {
	local host domain domains=""
	for host in "${PULZR_NET_URL:-}" "${PULZR_MQTT_HOST:-}" \
	            "$(uci -q get pulzr.mqtt.host)" "$(uci -q get pulzr.manager.url)"; do
		[ -n "${host}" ] || continue
		host="${host#*://}"; host="${host%%/*}"; host="${host%%:*}"
		domain="$(echo "${host}" | awk -F. 'NF >= 2 { print $(NF-1) "." $NF }')"
		[ -n "${domain}" ] || continue
		case " ${domains} " in *" ${domain} "*) ;; *) domains="${domains} ${domain}" ;; esac
	done
	echo "${domains# }"
}

# Rewrites the set's names on a gateway that has it (pulzr-lan), and has
# dnsmasq fill it from them.
pulzr_dst_refresh() {
	local domain
	uci -q get dhcp.pulzr_dst >/dev/null || return 0
	uci -q delete dhcp.pulzr_dst.domain
	for domain in $(pulzr_dst_domains); do
		uci -q add_list dhcp.pulzr_dst.domain="${domain}"
	done
	uci commit dhcp
	/etc/init.d/dnsmasq reload >/dev/null 2>&1
	return 0
}
