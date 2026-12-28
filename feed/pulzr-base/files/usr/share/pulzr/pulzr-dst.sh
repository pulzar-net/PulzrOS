# The names behind the pulzr_dst set: what a LAN client on the parkeze policy
# may reach (25-pulzr-lan). Sourced, with board.conf already sourced.
#
# One list for two writers. 25-pulzr-lan writes the set at first boot and
# after every upgrade; pulzr-adopt writes it again when an adoption names a
# manager, which would otherwise wait for the next upgrade to be reachable.
# pulzr-dns works out the same list for itself.

_pulzr_dst_add() {
	case " ${_pulzr_dst} " in *" $1 "*) ;; *) _pulzr_dst="${_pulzr_dst} $1" ;; esac
}

_pulzr_dst_host() {
	local host="${1#*://}"
	host="${host%%/*}"
	echo "${host%%:*}"
}

# The registrable domain of each of the image's endpoints and of the broker
# the gateway was given, taken as the last two labels. Once an adoption named
# a manager, its host and its broker's go in whole instead: they may be
# anybody's, and their last two labels could be co.uk or herokuapp.com.
# dnsmasq matches a name's subdomains too.
pulzr_dst_domains() {
	local host domain manager broker
	_pulzr_dst=""
	manager="$(_pulzr_dst_host "$(uci -q get pulzr.manager.url)")"
	broker="$(uci -q get pulzr.mqtt.host)"
	set -- "${PULZR_NET_URL:-}" "${PULZR_MQTT_HOST:-}"
	[ -n "${manager}" ] || set -- "$@" "${broker}"
	for host in "$@"; do
		[ -n "${host}" ] || continue
		domain="$(_pulzr_dst_host "${host}" | awk -F. 'NF >= 2 { print $(NF-1) "." $NF }')"
		[ -z "${domain}" ] || _pulzr_dst_add "${domain}"
	done
	if [ -n "${manager}" ]; then
		for host in "${manager}" "$(_pulzr_dst_host "${broker}")"; do
			case "${host}" in *.*) _pulzr_dst_add "${host}" ;; esac
		done
	fi
	echo "${_pulzr_dst# }"
}

# Rewrites the set's names on a gateway that has it (pulzr-lan), and has
# dnsmasq fill it from them.
pulzr_dst_refresh() {
	local domain
	uci -q get dhcp.pulzr_dst >/dev/null || return 0
	# || true: a caller may run under set -e, and an empty list is not there
	# to delete.
	uci -q delete dhcp.pulzr_dst.domain || true
	for domain in $(pulzr_dst_domains); do
		uci -q add_list dhcp.pulzr_dst.domain="${domain}" || true
	done
	uci commit dhcp || true
	/etc/init.d/dnsmasq reload >/dev/null 2>&1 || true
	return 0
}
