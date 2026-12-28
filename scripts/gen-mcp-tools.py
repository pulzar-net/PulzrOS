#!/usr/bin/env python3
"""Writes the console's MCP tool manifest from its own API.

    python3 scripts/gen-mcp-tools.py           write it
    python3 scripts/gen-mcp-tools.py --check   fail when it is out of date

Every route of the console API (api/index.uc) is a tool of the gateway's MCP
server (lib/mcp.uc), or named in EXCLUDED with why: what the console can do,
an agent can do, through the same handler and the same session rules. A new
route without an entry below fails CI here, so nothing is added to the
console that agents cannot reach without somebody deciding it.

A tool's arguments are the fields its route's request reads (`req.<field>`
in the handler and in the lib/actions.uc function it calls); a GET route's
are its query string. app.pulzr.net reads this same list from each gateway
(tools/list through its management tunnel), so the platform's MCP offers
exactly what the gateway's version has.
"""

import json
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
CONSOLE = ROOT / 'feed/pulzr-console/files/usr/share/pulzr/console'
OUT = CONSOLE / 'mcp-tools.json'

# Not tools, and why.
EXCLUDED = {
    'POST /api/announce': 'an SDK device announcing itself from the LAN',
    'GET /api/health': 'a liveness probe',
    'GET /api/auth/methods': 'signing in',
    'POST /api/auth/login': 'signing in',
    'POST /api/auth/sso': 'signing in',
    'POST /api/auth/ticket': 'signing in',
    'POST /api/auth/recovery/challenge': 'signing in',
    'POST /api/auth/recovery/verify': 'signing in',
    'POST /api/auth/logout': 'signing out',
    'GET /api/auth/session': "the caller's own session",
    'POST /api/auth/password': "the console's password is a person's to set",
    'POST /api/system/firmware': 'an image upload; update firmware from Pulzr or the console',
    'GET /api/claim/status': 'adoption, done by a person with the claim code',
    'GET /api/claim/qr': 'adoption, done by a person with the claim code',
    'POST /api/claim/poll': 'adoption, done by a person with the claim code',
    'POST /api/claim/apply': 'adoption, done by a person with the claim code',
    'POST /api/claim/check-adoption': 'adoption, done by a person with the claim code',
    'GET /api/claim/check-adoption': 'adoption, done by a person with the claim code',
    'POST /api/claim/manager': 'which manager a gateway trusts is a person\'s to choose, before adoption',
    'POST /api/claim/seed': 'a seed names the manager to trust and a code to spend: a person\'s, before adoption',
    'GET /api/setup/identity': 'setup from the Pulzar app, before adoption',
    'GET /api/setup/state': 'setup from the Pulzar app, before adoption',
    'GET /api/setup/wifi/scan': 'setup from the Pulzar app, before adoption',
    'POST /api/setup/hello': 'setup from the Pulzar app, before adoption',
    'POST /api/setup/wifi': 'setup from the Pulzar app, before adoption',
    'GET /api/access/key': "the setup access point's password",
    'POST /api/access/wifi/signin': "a captive portal's sign-in page, for a person's browser",
    'GET /api/agent-tokens': "an agent's access is a person's to grant",
    'POST /api/agent-tokens': "an agent's access is a person's to grant",
    'POST /api/agent-tokens/revoke': "an agent's access is a person's to grant",
    'GET /api/agent-access': 'the Agent Access page',
    'POST /api/capture': "the capture dialog's live stream; capture_start is an agent's",
    'GET /api/capture/download': "the pcap's download, with a session or capture_link's key",
}

# (tool name, what it does, kind): kind is read, write, destructive for a
# change that can cut the gateway off or lose state, device for working with
# a device on the LAN (its requests, page and ports), or capture for a packet
# capture, an admin's alone since it reads whatever crosses a port.
TOOLS = {
    'GET /api/system/summary': ('system_summary', 'Model, board, firmware, uptime, adoption and the radios this gateway has', 'read'),
    'GET /api/system/features': ('system_features', 'What this board and image can do (lorawan, wifi, cellular, lan, thread, ...)', 'read'),
    'GET /api/system/stats': ('system_stats', 'CPU, memory, storage, load and temperature now', 'read'),
    'GET /api/system/history': ('system_history', 'CPU, memory and traffic over time; query: range like 1h, 24h, 7d', 'read'),
    'GET /api/system/processes': ('system_processes', 'Running processes with their CPU and memory', 'read'),
    'GET /api/system/logs': ('system_logs', 'The system log, newest last; query: lines, topic (wifi, cellular, tunnel, lan, ...), level', 'read'),
    'POST /api/system/reboot': ('reboot', 'Reboot the gateway. It is offline for about a minute', 'destructive'),
    'GET /api/system/uart': ('serial_port', "The board's serial port and what it is used for", 'read'),
    'POST /api/system/uart': ('set_serial_port', "Use the board's serial port as a console or for a device (role)", 'write'),
    'GET /api/system/addons': ('addons', 'Add-on packages: installed, offered for detected hardware, and denied', 'read'),
    'POST /api/system/addons': ('install_addon', 'Install an offered add-on package', 'write'),
    'POST /api/system/addons/deny': ('deny_addon', 'Stop offering an add-on (deny, reason)', 'write'),
    'GET /api/system/thread': ('thread_status', 'The Thread radio and network, if this gateway has one', 'read'),
    'POST /api/system/thread/use': ('thread_use', 'Take the Thread radio into use', 'write'),
    'POST /api/system/thread/release': ('thread_release', 'Release the Thread radio', 'destructive'),
    'POST /api/system/thread/scan': ('thread_scan', 'Scan for Thread networks', 'write'),
    'POST /api/system/thread/form': ('thread_form', 'Form a Thread network', 'write'),
    'POST /api/system/thread/join': ('thread_join', 'Join a Thread network with its dataset', 'write'),
    'POST /api/system/thread/leave': ('thread_leave', 'Leave the Thread network', 'destructive'),
    'POST /api/system/thread/permit': ('thread_permit', 'Let devices join the Thread network for a while', 'write'),
    'POST /api/system/thread/permit-stop': ('thread_permit_stop', 'Stop letting devices join the Thread network', 'write'),
    'POST /api/system/thread/dataset': ('thread_dataset', "The Thread network's active dataset", 'write'),
    'GET /api/system/radio': ('radio_status', 'The Zigbee or Z-Wave radio, its network and its devices', 'read'),
    'POST /api/system/radio/use': ('radio_use', 'Take the Zigbee or Z-Wave radio into use', 'write'),
    'POST /api/system/radio/release': ('radio_release', 'Release the Zigbee or Z-Wave radio', 'destructive'),
    'POST /api/system/radio/scan': ('radio_scan', 'Scan the radio channels', 'write'),
    'POST /api/system/radio/form': ('radio_form', 'Form a Zigbee network or start a Z-Wave one', 'write'),
    'POST /api/system/radio/restore': ('radio_restore', "Restore the radio's network from a backup", 'destructive'),
    'POST /api/system/radio/backup': ('radio_backup', "Back up the radio's network", 'write'),
    'POST /api/system/radio/leave': ('radio_leave', 'Leave the radio network', 'destructive'),
    'POST /api/system/radio/permit': ('radio_permit', 'Let devices join for a while (pairing)', 'write'),
    'POST /api/system/radio/permit-stop': ('radio_permit_stop', 'Stop pairing', 'write'),
    'POST /api/system/radio/provision': ('radio_provision', 'Add a Z-Wave SmartStart entry', 'write'),
    'POST /api/system/radio/grant': ('radio_grant', 'Grant the security classes a joining Z-Wave device asked for', 'write'),
    'POST /api/system/radio/dsk': ('radio_dsk', "Confirm a joining Z-Wave device's DSK PIN", 'write'),
    'POST /api/system/radio/abort': ('radio_abort', 'Abort an inclusion or exclusion in progress', 'write'),
    'POST /api/system/radio/remove': ('radio_remove_device', 'Remove a device from the radio network', 'destructive'),
    'POST /api/system/radio/replace': ('radio_replace_device', 'Replace a failed Z-Wave node', 'destructive'),
    'POST /api/system/radio/channel': ('radio_channel', 'Move the Zigbee network to another channel', 'write'),
    'POST /api/system/radio/map': ('radio_map', 'Map the mesh: who hears whom', 'write'),
    'POST /api/system/radio/region': ('radio_region', "Set the Z-Wave radio's region", 'write'),
    'GET /api/bluetooth/status': ('bluetooth_status', 'The Bluetooth radio and what it hears', 'read'),
    'POST /api/bluetooth': ('set_bluetooth', 'Bluetooth: on or off (enabled), active scanning (active), address prefixes to send (oui; empty sends all), the registered MACs to send (macs)', 'write'),
    'GET /api/lock/status': ('lock_status', "Port lock: the USB ports, Ethernet ports and SIM locked, their allowlists, and what was kept off", 'read'),
    'POST /api/lock': ('set_lock', 'Port lock: lock or unlock USB ports (allowlisted VID:PID:serial), Ethernet ports (MAC allowlist) and the SIM (pinned ICCID); refuses what would lock the gateway out', 'destructive'),
    'GET /api/network/status': ('network_status', 'Every interface: link, addresses, traffic, and the default route', 'read'),
    'GET /api/network/backhaul': ('backhaul', 'What carries the gateway to the internet now, and the ones waiting', 'read'),
    'POST /api/network/cellular': ('set_cellular', 'The cellular uplink: APN, PIN, roaming, on or off', 'destructive'),
    'POST /api/network/cellular/slot': ('set_sim_slot', 'Use the other SIM slot (slot)', 'destructive'),
    'GET /api/apply/status': ('pending_change', 'A network change waiting to be confirmed, and how long until it is undone', 'read'),
    'POST /api/apply/confirm': ('confirm_change', 'Keep the pending network change. Without this it is undone when its window runs out', 'write'),
    'POST /api/apply/revert': ('revert_change', 'Undo the pending network change now', 'write'),
    'GET /api/ports/status': ('ports', 'The Ethernet ports: link, speed, and whether each is WAN or LAN', 'read'),
    'POST /api/ports': ('set_ports', 'Make each Ethernet port WAN or LAN (ports). Confirm it with confirm_ports', 'destructive'),
    'POST /api/ports/addressing': ('set_wan_addressing', "A WAN port's addressing: DHCP, static, PPPoE, VLAN (port, addressing, vid)", 'destructive'),
    'GET /api/interfaces': ('interfaces', 'Everything that can be switched on or off: Ethernet jacks (port:<name>), uplinks (wan, wwifi, wwan: cellular), Wi-Fi radios, lorawan, bluetooth', 'read'),
    'POST /api/interfaces': ('set_interface', 'Switch a jack, uplink or radio on or off (name from interfaces, or cellular; enabled; seconds 30-600 for a timed test that comes back on its own). Refused when it would take down the last uplink up; confirm_change keeps an untimed one, revert_change ends either', 'destructive'),
    'POST /api/ports/failover': ('test_failover', 'Take an uplink down to test failover, then bring it back on its own (uplink: wan, wan_<port>, wwifi or wwifi2; seconds, 30-600). Refused unless another uplink is up; revert_change ends it early', 'destructive'),
    'POST /api/ports/confirm': ('confirm_ports', 'Keep the port change', 'write'),
    'POST /api/ports/revert': ('revert_ports', 'Undo the port change', 'write'),
    'GET /api/access/status': ('setup_access_point', 'The setup access point and whether it is up', 'read'),
    'GET /api/access/scan': ('wifi_scan', 'Wi-Fi networks in range', 'read'),
    'GET /api/radios/scan': ('radio_wifi_scan', 'Wi-Fi networks one radio hears; query: radio', 'read'),
    'POST /api/access/ap': ('set_setup_access_point', 'The setup access point: name and password', 'write'),
    'POST /api/access/ap/up': ('raise_setup_access_point', 'Raise the setup access point', 'write'),
    'POST /api/access/ap/down': ('lower_setup_access_point', 'Lower the setup access point', 'write'),
    'POST /api/access/wifi/forget': ('forget_wifi', 'Forget a Wi-Fi uplink network (ssid)', 'destructive'),
    'POST /api/access/wifi': ('join_wifi', 'Join a Wi-Fi network as the uplink (ssid, key, eap). Confirm with confirm_change', 'destructive'),
    'GET /api/access/wifi': ('wifi_uplink', 'The Wi-Fi uplink: network, signal, rate, and why it last failed', 'read'),
    'POST /api/access/wifi/probe': ('probe_wifi', 'Try a Wi-Fi network without keeping it (ssid)', 'write'),
    'GET /api/access/wifi/probe': ('wifi_probe_result', 'How the last probe went', 'read'),
    'POST /api/access/wifi/check': ('check_wifi', 'Check the Wi-Fi uplink reaches the internet', 'write'),
    'GET /api/radios': ('wifi_radios', 'Each Wi-Fi radio: band, channel, power, its access points and uplinks', 'read'),
    'POST /api/radios/radio': ('set_wifi_radio', 'A Wi-Fi radio: enabled, channel, width, txpower, country', 'destructive'),
    'POST /api/radios/ap': ('set_access_point', 'Add or change an access point (id to change; radio, ssid, security, network)', 'write'),
    'POST /api/radios/ap/remove': ('remove_access_point', 'Remove an access point (id)', 'destructive'),
    'POST /api/radios/ap/save': ('save_access_point_network', "Keep an access point's network in the organization's Wi-Fi networks (ssid)", 'write'),
    'POST /api/radios/uplink': ('set_radio_uplink', 'Make a radio a Wi-Fi uplink or repeater (radio, ssid, key)', 'destructive'),
    'POST /api/radios/uplink/remove': ('remove_radio_uplink', "Stop a radio's Wi-Fi uplink (radio)", 'destructive'),
    'GET /api/lan/status': ('lan', 'Every device on the LAN: MAC, address, hostname, vendor, traffic, and its policy', 'read'),
    'POST /api/lan/cellular': ('set_lan_cellular', "Whether a LAN device may use the cellular uplink (mac, mode)", 'write'),
    'POST /api/lan/expose': ('expose_lan_port', 'Forward a port on the WAN to a LAN device (ip, port, dport, proto); no ip removes it; enabled alone switches it on or off', 'write'),
    'POST /api/lan/ignore': ('ignore_lan_client', 'Hide a LAN device that is gone from Clients until it is heard again (mac)', 'write'),
    'POST /api/lan/policy': ('set_lan_policy', "A LAN device's internet access: internet, pulzr-only or blocked (mac, policy)", 'write'),
    'POST /api/lan/reserve': ('reserve_lan_address', 'Keep a LAN device on one address (mac, ip, name)', 'write'),
    'POST /api/lan/tunnel': ('set_lan_tunnel', 'A site-to-site tunnel for LAN devices', 'write'),
    'POST /api/lan/request': ('device_request', 'One request to a device on the LAN, exactly as its codec makes it '
                              '(pulzr-protocol "IP requests"): op ip.http {address, port, method, path, headers, body}, '
                              'ip.tcp {address, port, send_b64, until_b64, max_bytes, timeout_ms} or ip.udp {address, '
                              'port, send_b64, response}. Only to an address on the LAN. Answers {ok, answer}', 'device'),
    'POST /api/lan/page': ('fetch_device_page', "A device's own web page or API over HTTP, as text: its web UI, a JSON "
                           'endpoint, a login form. Learn how the device is driven before writing its codec', 'device'),
    'POST /api/lan/ports': ('scan_device_ports', 'Which TCP ports a device on the LAN accepts, with the first thing each '
                            'says. Without ports, the ones devices are usually on (web, RTSP, MQTT, Tuya 6668, ONVIF)', 'device'),
    'GET /api/capture/interfaces': ('capture_interfaces', 'What a capture can run on: each port and interface, and any',
                                     'capture'),
    'POST /api/capture/start': ('capture_start', 'Capture packets on an interface (a port by its name, a bridge, any) with '
                                'tcpdump while something happens: a tcpdump filter, up to 300 s and 100,000 packets, '
                                'and a size cap from free memory. One at a time; kept 10 minutes after it ends, then '
                                'deleted', 'capture'),
    'POST /api/capture/stop': ('capture_stop', 'Stop a running capture (id)', 'capture'),
    'POST /api/capture/read': ('capture_read', "A capture's summary (view: summary), or its packets as tcpdump reads "
                               "them (view: packets; limit; hex: true adds each packet's bytes)", 'capture'),
    'POST /api/capture/link': ('capture_link', 'A link to download the capture as a pcap file, for Wireshark or tshark, '
                               'good while the capture is kept (id)', 'capture'),
    'GET /api/dns/status': ('dns', 'DNS: upstream servers, local names, rebind protection, dynamic DNS', 'read'),
    'POST /api/dns/upstream': ('set_dns_upstream', 'Upstream DNS servers (servers)', 'write'),
    'POST /api/dns/host': ('set_dns_host', 'A local name for an address (name, ip)', 'write'),
    'POST /api/dns/rebind': ('set_dns_rebind', 'DNS rebind protection and the names allowed through it', 'write'),
    'POST /api/dns/ddns': ('set_dynamic_dns', 'Dynamic DNS for the uplink', 'write'),
    'GET /api/uplinks/status': ('uplinks', 'The uplinks in priority order, each with its health check', 'read'),
    'POST /api/uplinks/order': ('set_uplink_order', 'The uplinks in priority order (order). Confirm with confirm_change', 'destructive'),
    'POST /api/uplinks/track': ('set_uplink_check', "Turn an uplink's health check on or off (iface, on)", 'write'),
    'POST /api/uplinks/tracking': ('set_uplink_checks', 'How uplinks are checked: addresses, interval, up and down counts', 'write'),
    'GET /api/speedtest/status': ('speedtest', 'The last speed tests and the schedule', 'read'),
    'POST /api/speedtest/run': ('run_speedtest', 'Run a speed test on an uplink (iface; metered to allow cellular)', 'write'),
    'POST /api/speedtest/schedule': ('set_speedtest_schedule', 'How often to test (every)', 'write'),
    'GET /api/io/status': ('io', "The board's digital inputs and outputs", 'read'),
    'POST /api/io/test': ('test_io', 'Cycle the outputs to check the wiring', 'write'),
    'GET /api/lorawan/status': ('lorawan', 'The LoRaWAN concentrator, its packet forwarder and its traffic', 'read'),
    'GET /api/lorawan/concentrator': ('lorawan_concentrator', "The concentrator's settings: region, channel plan, slots", 'read'),
    'POST /api/lorawan/concentrator': ('set_lorawan_concentrator', "The concentrator's settings", 'destructive'),
    'POST /api/lorawan/detect': ('detect_lorawan', 'Detect the LoRa concentrator', 'write'),
    'GET /api/lorawan/forwarders': ('lorawan_forwarders', 'The packet forwarders and where each sends', 'read'),
    'GET /api/gnss': ('gnss', 'The GNSS receiver: fix, position and time', 'read'),
    'POST /api/gnss/source': ('set_gnss_source', 'Where position and time come from (source, device, slot)', 'write'),
    'POST /api/gnss/detect': ('detect_gnss', 'Detect a GNSS receiver', 'write'),
    'POST /api/gnss/sync': ('sync_gnss_time', "Set the clock from GNSS", 'write'),
    'POST /api/lorawan/backhaul': ('set_lorawan_backhaul', 'LoRaWAN over cellular, and how much to buffer offline (allowCellular, buffer)', 'write'),
    'POST /api/lorawan/restart': ('restart_lorawan', 'Restart the packet forwarder', 'destructive'),
}


def routes():
    idx = (CONSOLE / 'api/index.uc').read_text()
    acts = (CONSOLE / 'lib/actions.uc').read_text()
    bodies = {}
    for m in re.finditer(r'^    ([a-zA-Z]+): \(req', acts, re.M):
        nxt = re.search(r'^    [a-zA-Z]+: \(', acts[m.end():], re.M)
        bodies[m.group(1)] = acts[m.start(): m.end() + (nxt.start() if nxt else 0)]
    # The lib functions a route hands its request to, as `args`, and the
    # ones they hand it on to (capture.start to launch).
    libs = {}
    for lib in ('devtools', 'capture'):
        src = (CONSOLE / f'lib/{lib}.uc').read_text()
        fns = {}
        for m in re.finditer(r'^([a-zA-Z]+) = function\(', src, re.M):
            nxt = re.search(r'^[a-zA-Z]+ = (function|\()', src[m.end():], re.M)
            fns[m.group(1)] = src[m.start(): m.end() + (nxt.start() if nxt else len(src))]
        libs[lib] = fns

    def lib_fields(lib, fn, seen=()):
        body = libs[lib].get(fn, '')
        out = set(re.findall(r'\bargs\.([a-zA-Z_]+)', body))
        for inner in re.findall(r'\b([a-zA-Z]+)\(args\b', body):
            if inner in libs[lib] and inner not in seen and inner != fn:
                out |= lib_fields(lib, inner, seen + (fn,))
        return out
    table = idx[idx.index('const ROUTES'):]
    found = {}
    for m in re.finditer(r"^    '((?:GET |POST) +/api/[^']+)':", table, re.M):
        method, path = m.group(1).split()
        rest = table[m.start():]
        nxt = re.search(r"\n    '(?:GET |POST)", rest[5:])
        handler = rest[: nxt.start() + 5] if nxt else rest
        fields = set(re.findall(r'\breq\.([a-zA-Z_]+)', handler))
        for action in re.findall(r'actions\.([a-zA-Z]+)\(', handler):
            fields |= set(re.findall(r'\breq\.([a-zA-Z_]+)', bodies.get(action, '')))
        for lib, fn in re.findall(r'\b(devtools|capture)\.([a-zA-Z]+)\(req', handler):
            fields |= lib_fields(lib, fn)
        found[f'{method} {path}'] = {'method': method, 'path': path, 'fields': sorted(fields - {'index'}),
                                     'query': 'QUERY_STRING' in handler}
    return found


def manifest():
    found = routes()
    missing = sorted(set(found) - set(TOOLS) - set(EXCLUDED))
    stale = sorted((set(TOOLS) | set(EXCLUDED)) - set(found))
    if missing or stale:
        raise SystemExit('console routes and the MCP manifest disagree:\n'
                         + ''.join(f'  no tool or exclusion: {k}\n' for k in missing)
                         + ''.join(f'  no such route: {k}\n' for k in stale))
    tools = []
    for key, (name, description, kind) in TOOLS.items():
        r = found[key]
        props = {f: {} for f in r['fields']}
        if r['query']:
            props['query'] = {'type': 'string', 'description': 'The query string, e.g. lines=200&topic=wifi'}
        schema = {'type': 'object', 'properties': props}
        # A handler that hands its whole request on takes fields this cannot see.
        schema['additionalProperties'] = r['method'] == 'POST' and not r['fields']
        tools.append({'name': name, 'route': key, 'description': description, 'kind': kind, 'inputSchema': schema})
    return {'version': 1, 'tools': sorted(tools, key=lambda t: t['name'])}


def main():
    text = json.dumps(manifest(), indent=1) + '\n'
    if '--check' in sys.argv:
        if not OUT.exists() or OUT.read_text() != text:
            raise SystemExit(f'{OUT.relative_to(ROOT)} is out of date; run scripts/gen-mcp-tools.py')
        print(f'mcp tools: {text.count(chr(34) + "route" + chr(34))} route tools, manifest current')
        return
    OUT.write_text(text)
    print(f'wrote {OUT.relative_to(ROOT)}')


if __name__ == '__main__':
    main()
