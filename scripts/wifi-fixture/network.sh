# /lib/functions/network.sh for scripts/test-wifi-uplink.sh: netifd's view of
# wwifi from the environment ($WIFI_DEV, $WIFI_GW, $WIFI_DNS).
# $WIFI_DEV_<iface>, when set (even empty), is that interface's device.
network_get_device() { eval "_d=\${WIFI_DEV_$2-\${WIFI_DEV}}"; [ -n "${_d}" ] || return 1; eval "$1=\${_d}"; }
network_get_gateway() { [ -n "${WIFI_GW}" ] || return 1; eval "$1=\${WIFI_GW}"; }
network_get_dnsserver() { eval "$1=\${WIFI_DNS}"; [ -n "${WIFI_DNS}" ]; }
