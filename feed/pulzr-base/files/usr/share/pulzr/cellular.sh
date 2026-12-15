# The billed uplinks, for every script that has to keep traffic off them.
#
#   . /usr/share/pulzr/cellular.sh
#
# Two netifd interfaces carry cellular data:
#
#   wwan     the modem ModemManager drives, over QMI, MBIM, or AT and PPP
#   usbwan   a modem that presents itself as a USB Ethernet adapter: a HiLink
#            dongle or a tethered phone (pulzr-usb-cellular)
#
# usbwan is a DHCP client on an Ethernet device, which is exactly what the
# wired uplink is, and nothing about the device says otherwise. Every check
# that named wwan alone would have counted it free: the tunnel's keepalives
# and every LoRa uplink on somebody's phone bill. So nothing names wwan any
# more; it asks here.
#
# wwan first: where both are up, it is the SIM Pulzr provisioned.

. /lib/functions/network.sh

PULZR_CELL_IFACES="${PULZR_WAN_CELL_IFACE:-wwan} usbwan"

# "<gateway> <device>" of the first billed interface with a default route.
# The cache is flushed because pulzr-io calls this in a loop, and
# network.sh keeps the first answer for the life of the shell.
cellular_gateway() {
    local iface gw dev
    network_flush_cache
    for iface in ${PULZR_CELL_IFACES}; do
        network_get_gateway gw "${iface}" || continue
        network_get_device dev "${iface}" || continue
        [ -n "${gw}" ] && [ -n "${dev}" ] || continue
        echo "${gw} ${dev}"
        return 0
    done
    return 1
}

# "<gateway> <device>" of usbwan when it has a default route: a billed uplink
# behind a router of its own (a stick in router mode, a HiLink dongle, a
# phone), where the gateway holds a private lease and the SIM's address is the
# router's. The cloud's way in over the SIM provider's network stops at that
# router, so for the management tunnel this is not "a SIM Pulzr already
# reaches" the way wwan is (pulzr-wireguard-route).
routed_cellular_gateway() {
    local gw dev
    network_flush_cache
    network_get_gateway gw usbwan || return 1
    network_get_device dev usbwan || return 1
    [ -n "${gw}" ] && [ -n "${dev}" ] || return 1
    echo "${gw} ${dev}"
}

# Whether this gateway's traffic is going out over a SIM right now: a billed
# interface has a default route and no free one (a usable wired uplink, a WiFi
# that reaches the internet) does. What the cellular profiles key on: the
# LoRa stack's stats interval (pulzr-lora-profile), the management agent's
# keepalive and how often the log is sent.
#
# Not pulzr-uplinks' `metered`: that is the failover package, on the Opal
# alone, and asking it on a RAK or a Pi answered "free" for a SIM-only
# gateway, which then sent its log every minute.
on_cellular() {
    command -v wired_gateway >/dev/null 2>&1 || . "${PULZR_SHARE:-/usr/share/pulzr}/wired.sh"
    command -v wifi_gateway >/dev/null 2>&1 || . "${PULZR_SHARE:-/usr/share/pulzr}/wifi.sh"
    cellular_gateway >/dev/null || return 1
    ! wired_gateway >/dev/null 2>&1 && ! wifi_gateway >/dev/null 2>&1
}

# The device of the first billed interface that is up, gateway or not.
cellular_device() {
    local iface dev
    network_flush_cache
    for iface in ${PULZR_CELL_IFACES}; do
        network_is_up "${iface}" || continue
        network_get_device dev "${iface}" || continue
        [ -n "${dev}" ] && { echo "${dev}"; return 0; }
    done
    return 1
}
