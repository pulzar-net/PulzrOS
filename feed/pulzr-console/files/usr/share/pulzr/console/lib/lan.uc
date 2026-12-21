// The devlan zone, through pulzr-lan: what the console reads and what it
// may change per client (policy, reservation, cellular rule), the ports
// exposed on the wired and WiFi uplinks, and the tunnels out to a customer's
// servers.
//
// Tunnel forwards are not here: they are the cloud's, opened over MQTT
// (lan-forward), and the console reads the open ones in status and nothing
// more. An exposed port is the site's, made at the gateway by somebody
// standing at it, and never reaches the tunnel (see pulzr-lan).
//
// Everything changed here lands in pulzr-lan's own state (UCI dhcp and
// pulzr), which `pulzr-lan status` reads back, so Pulzr Cloud's `lan` op
// sees a reservation made at the gateway exactly as one it made itself.

let _m_util = loadfile('/usr/share/pulzr/console/lib/util.uc', { raw_mode: true })();

// ucode does not hoist function declarations; see util.uc.
let lan, status, setPolicy, reserve, ignore, setCellular, expose, tunnel;

let runJson = _m_util.runJson;

const MAC = /^[0-9a-fA-F]{2}(:[0-9a-fA-F]{2}){5}$/;
const IPV4 = /^[0-9]{1,3}(\.[0-9]{1,3}){3}$/;
const NAME = /^[A-Za-z0-9-]{1,63}$/;
const TUNNEL = /^[a-z][a-z0-9]{0,9}$/;

// pulzr-lan with arguments already checked against the patterns above.
lan = (args) => _m_util.tool('/usr/sbin/pulzr-lan', args);

// Each port's link comes with it (pulzr-lan's portLinks), as it does over
// MQTT, so the cloud sees what this page does.
status = function() {
    return runJson('/usr/sbin/pulzr-lan status') ?? { configured: false };
};

setPolicy = function(req) {
    const mac = req.mac ?? '';
    if (!match(mac, MAC)) return { error: 'A MAC address, like 00:11:22:33:44:55.' };
    // Compat: `parkeze` is the policy value the cloud sends and reads.
    if (req.policy != 'parkeze' && req.policy != 'internet')
        return { error: 'Policy is parkeze or internet.' };
    return lan(['policy', mac, req.policy]);
};

// No ip releases the reservation, as lan-reserve does over MQTT.
reserve = function(req) {
    const mac = req.mac ?? '';
    if (!match(mac, MAC)) return { error: 'A MAC address, like 00:11:22:33:44:55.' };
    if (req.ip == null || req.ip == '') return lan(['unreserve', mac]);
    if (!match(req.ip, IPV4)) return { error: 'An IPv4 address on the LAN.' };
    if (req.name != null && req.name != '' && !match(req.name, NAME))
        return { error: 'A name is letters, digits and hyphens.' };
    const args = ['reserve', mac, req.ip];
    if (req.name) push(args, req.name);
    return lan(args);
};

// Hides a client that is gone for good from Clients until it is heard again,
// here and in Pulzr Cloud (its report's ignoredAt), as lan-ignore does over
// MQTT. Listing is @pulzr/ui clientActive in both consoles.
ignore = function(req) {
    const mac = req.mac ?? '';
    if (!match(mac, MAC)) return { error: 'A MAC address, like 00:11:22:33:44:55.' };
    return lan(['ignore', mac]);
};

// allow with no ports is the default; allow with ports blocks those on
// cellular; block keeps the client off cellular altogether.
setCellular = function(req) {
    const mac = req.mac ?? '';
    if (!match(mac, MAC)) return { error: 'A MAC address, like 00:11:22:33:44:55.' };
    if (req.mode != 'allow' && req.mode != 'block') return { error: 'Cellular is allow or block.' };
    const blocks = type(req.blocks) == 'array' ? req.blocks : [];
    return lan(['cellular', mac, req.mode, ...(req.mode == 'allow' ? blocks : [])]);
};

// No ip removes it; `enabled` alone switches it on or off and keeps it.
expose = function(req) {
    const proto = req.proto ?? '', port = sprintf('%d', int(req.port ?? 0));
    if (proto != 'tcp' && proto != 'udp') return { error: 'TCP or UDP.' };
    if (type(req.enabled) == 'bool' && (req.ip == null || req.ip == ''))
        return lan(['expose-state', proto, port, req.enabled ? 'on' : 'off']);
    if (req.ip == null || req.ip == '') return lan(['unexpose', proto, port]);
    if (!match(req.ip, IPV4)) return { error: 'An IPv4 address on the LAN.' };
    const args = ['expose', proto, port, req.ip];
    if (req.dport) push(args, sprintf('%d', int(req.dport)));
    return lan(args);
};

// One change a request, as lan-tunnel is over MQTT: remove it, switch the
// internet through it, set what its server reaches, or set the server.
tunnel = function(req) {
    const name = req.name ?? '';
    if (!match(name, TUNNEL)) return { error: 'A name: a lowercase letter, then up to nine letters or digits.' };
    if (req.remove === true) return lan(['tunnel', 'remove', name]);
    if (type(req.internet) == 'bool') return lan(['tunnel', 'internet', name, req.internet ? 'on' : 'off']);
    if (req.reach == 'none' || req.reach == 'lan') return lan(['tunnel', 'reach', name, req.reach]);
    if (req.reach == 'devices') {
        const devices = type(req.devices) == 'array' ? req.devices : [];
        if (!length(devices)) return { error: 'Pick a device.' };
        for (let ip in devices)
            if (type(ip) != 'string' || !match(ip, IPV4)) return { error: 'An IPv4 address on the LAN.' };
        return lan(['tunnel', 'reach', name, join(',', devices)]);
    }
    if (!req.endpoint || !req.publicKey) return { error: 'The server\'s endpoint and public key.' };
    const args = ['tunnel', 'set', name, req.endpoint, req.publicKey];
    if (req.address) push(args, req.address);
    return lan(args);
};

return { expose, ignore, reserve, setCellular, setPolicy, status, tunnel };
