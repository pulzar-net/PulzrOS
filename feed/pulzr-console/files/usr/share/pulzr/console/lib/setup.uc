// Adding this gateway from the Pulzar app, while it is unadopted.
//
// The app reaches an unadopted gateway three ways besides its QR: Bluetooth
// (pulzr-edge-ble's setup service, through /usr/sbin/pulzr-setup), the
// gateway's own setup Wi-Fi (the /api/setup routes and POST /api/claim/apply)
// and this Wi-Fi (the `_pulzar-setup._tcp` advert, `pulzr-claim advert`).
// Every one of them lands here, and here hands on to what the console already
// does: pulzr-claim for the identity and the hello, pulzr-adopt for a bundle
// (claim.uc's applyBundle), access.uc for Wi-Fi and ports.uc for Ethernet.
// Nothing is decided twice.
//
// Never the claim id: whoever holds it can adopt the gateway, and Bluetooth
// and the setup Wi-Fi answer anybody in range. The app proves it is talking
// to this gateway with the hello instead (pulzr-claim hello), and Pulzr Cloud
// answers it with the claim (net-api claim/hello).
//
// All of it refuses once the gateway is adopted, the rule pulzr-ap keeps for
// its open AP: an unadopted gateway holds nothing to lose.

let _m_uci = require('uci');
let _m_fs = require('fs');
let _m_util = loadfile('/usr/share/pulzr/console/lib/util.uc', { raw_mode: true })();
let claim = loadfile('/usr/share/pulzr/console/lib/claim.uc', { raw_mode: true })();
let access = loadfile('/usr/share/pulzr/console/lib/access.uc', { raw_mode: true })();
let orgwifi = loadfile('/usr/share/pulzr/console/lib/orgwifi.uc', { raw_mode: true })();
let ports = loadfile('/usr/share/pulzr/console/lib/ports.uc', { raw_mode: true })();
let wififail = loadfile('/usr/share/pulzr/console/lib/wififail.uc', { raw_mode: true })();

let identity, hello, refuse, state, status, bundle, wifiScan, wifiSet, fromSetupAp, board, noted, macs, uplink, probe, ethernet, certSha256;

let run = _m_util.run;; let runJson = _m_util.runJson;; let readfile = _m_fs.readfile;

const ADOPTED = { error: 'This gateway is already adopted.' };

// Why the last bundle or network the app sent was refused, for `state`: over
// Bluetooth that is the only way the phone hears it.
const REFUSED = '/var/run/pulzr-setup-refused';

noted = function(r) {
    if (r?.error) _m_fs.writefile(REFUSED, r.error);
    else _m_fs.unlink(REFUSED);
    return r;
};

// BOARD_ID from board.conf (rpi3, gl-sft1200): what the claim's QR and
// adoption carry as `board`, and what the app picks a picture by.
board = function() {
    return trim(run("sed -n 's/^BOARD_ID=\"\\{0,1\\}\\([^\"]*\\)\"\\{0,1\\}$/\\1/p' /etc/pulzr/board.conf") ?? '');
};

// The hardware addresses a campus registers a device by ("Send to IT"):
// each wired NIC, and each Wi-Fi radio (the station uses the radio's).
macs = function() {
    const out = { ethernet: [], wifi: [] };
    for (let dev in sort(_m_fs.lsdir('/sys/class/net') ?? [])) {
        const at = '/sys/class/net/' + dev;
        if (!_m_fs.stat(at + '/device') || _m_fs.stat(at + '/phy80211') || _m_fs.stat(at + '/wireless')) continue;
        const mac = trim(readfile(at + '/address') ?? '');
        if (length(mac) && !(mac in out.ethernet)) push(out.ethernet, mac);
    }
    for (let phy in sort(_m_fs.lsdir('/sys/class/ieee80211') ?? [])) {
        const mac = trim(readfile(sprintf('/sys/class/ieee80211/%s/macaddress', phy)) ?? '');
        if (length(mac)) push(out.wifi, mac);
    }
    return out;
};

// Who this is: the EUI the label shows, the board, what IT needs to let it on
// the network, and whether Pulzr Cloud already knows its claim (registered:
// a hello claims it; not: only the label's QR can, see hello).
identity = function() {
    if (claim.isAdopted()) return ADOPTED;
    const st = claim.status();
    if (st.error) return st;
    return { eui: st.gatewayEui, board: board(), model: st.board, hostname: st.hostname,
             macs: macs(), registered: st.registered, state: st.adoption, online: st.online };
};

// The console certificate the app is about to trust on the setup Wi-Fi, as
// SHA-256 of its DER, so the hello can vouch for it.
certSha256 = function() {
    const path = _m_uci.cursor().get('uhttpd', 'main', 'cert');
    if (!path || !match(path, /^[A-Za-z0-9._\/-]+$/)) return '';
    const out = run(sprintf("openssl x509 -in '%s' -outform DER 2>/dev/null | sha256sum", path)) ?? '';
    return match(out, /^[0-9a-f]{64}/) ? substr(out, 0, 64) : '';
};

// pulzr-claim's proof that the app is talking to this gateway, over the app's
// nonce and what binds the hello to this channel: on the setup Wi-Fi the
// certificate the app is about to pin, over Bluetooth the hash of both sides'
// key-agreement keys (pulzr-edge's setup service), empty for neither.
hello = function(nonce, binding) {
    if (claim.isAdopted()) return ADOPTED;
    if (type(nonce) != 'string' || !match(nonce, /^[A-Za-z0-9._][A-Za-z0-9._-]{0,63}$/))
        return { error: 'That is not a nonce.' };
    if (binding && !match(binding, /^[0-9a-f]{64}$/)) return { error: 'That is not a binding.' };
    return runJson(sprintf("/usr/sbin/pulzr-claim hello '%s' '%s'", nonce, binding ?? ''))
        ?? { error: 'Claim subsystem is not responding.' };
};

// A write pulzr-edge's setup service could not use (a bundle not sealed for
// this connection), said where the phone will look: state.error.
refuse = function(why) {
    return noted({ error: substr(why ?? 'That was refused.', 0, 200) });
};

// Which hop stands between this gateway and Pulzr Cloud, on the uplink that
// matters: the Wi-Fi network the app gave it, else the cable. `hop` is null
// once Pulzr Cloud answers; else link (nothing plugged in, or the network is
// not on the air), auth (the network refused it: detail is wififail.uc's
// code), dhcp, dns, portal (a registration or sign-in page: detail its URL),
// internet (the internet does not answer), reach (the internet does, Pulzr
// Cloud does not: a firewall).
const WIFI_HOPS = {
    no_gateway: 'dhcp', no_dns: 'dhcp', dns: 'dns', dns_noaddress: 'dns', dns_hijack: 'portal',
    portal: 'portal',
};

uplink = function(online) {
    const ssid = _m_uci.cursor().get('wireless', 'pulzr_sta', 'ssid');
    if (ssid) {
        if (online) return { via: 'wifi', hop: null };
        const ww = _m_util.ubus('network.interface.wwifi', 'status');
        if (!ww?.up) {
            const f = wififail.last();
            return f && f.code != 'not_found' ? { via: 'wifi', hop: 'auth', detail: f.code }
                                              : { via: 'wifi', hop: 'link' };
        }
        let u = null;
        try { u = json(readfile('/var/run/pulzr/wifi-uplink.json') ?? 'null'); } catch (e) {}
        if (u?.ssid != ssid || u?.state == 'unchecked') return { via: 'wifi', hop: 'checking' };
        if (u.state == 'open') return { via: 'wifi', hop: 'reach' };
        const hop = WIFI_HOPS[u.step] ?? (u.state == 'portal' ? 'portal' : 'internet');
        return { via: 'wifi', hop, detail: hop == 'portal' ? u.url : u.step };
    }
    const wan = _m_util.ubus('network.interface.wan', 'status');
    const dev = wan?.l3_device ?? wan?.device;
    const carrier = dev && match(dev, /^[A-Za-z0-9._-]+$/) ? trim(readfile(sprintf('/sys/class/net/%s/carrier', dev)) ?? '') : '';
    if (online) return { via: 'ethernet', hop: null };
    if (carrier != '1') return { via: 'ethernet', hop: 'link' };
    if (!length(wan?.['ipv4-address'] ?? [])) return { via: 'ethernet', hop: 'dhcp' };
    return { via: 'ethernet', hop: 'reach' };
};

// The last enterprise network's certificate (access.uc's probe), for the
// app to show before it joins with that certificate pinned.
probe = function() {
    const r = access.probeResult();
    if (r.state == 'none') return null;
    const leaf = r.chain?.[0];
    return { state: r.state, ssid: r.ssid, subject: leaf?.subject, certHash: leaf?.hash, error: r.error };
};

// Where adoption stands and why it has not got further.
state = function() {
    const st = runJson('/usr/sbin/pulzr-claim status');
    if (!st) return { error: 'Claim subsystem is not responding.' };
    let wifi = null;
    try { wifi = json(readfile('/var/run/pulzr/wifi-uplink.json') ?? 'null'); } catch (e) {}
    const ssid = _m_uci.cursor().get('wireless', 'pulzr_sta', 'ssid');
    const r = { state: st.state, online: st.online, uplink: uplink(st.online),
                wifi: ssid ? { ssid: ssid, state: wifi?.ssid == ssid ? wifi.state : 'joining' } : null };
    const p = probe();
    if (p) r.probe = p;
    const refused = readfile(REFUSED);
    if (refused) r.error = refused;
    return r;
};

// What pulzr-edge-ble's setup service asks every few seconds: whether to
// offer itself, the scan response's service data (the EUI's 8 bytes and the
// first 5 of the board, the most a legacy scan response has room for beside
// the 128-bit UUID), and the `identity` and `state` values.
status = function() {
    if (claim.isAdopted())
        return { advertise: false, state: { state: 'adopted' } };
    const id = identity();
    if (id.error) return { advertise: false, state: { state: 'error', error: id.error } };
    return { advertise: true,
             service_data: lc(id.eui ?? '') + hexenc(substr(id.board, 0, 5)),
             identity: id, state: state() };
};

// The signed bundle the app fetched with POST /claim/<id>/bundle, verbatim.
bundle = function(text) {
    return noted(claim.applyBundle({ bundle: text }));
};

// The networks this gateway hears, strongest first.
wifiScan = function() {
    if (claim.isAdopted()) return ADOPTED;
    const r = access.scan();
    // Not the console's known/org marks: the app does not use them, and every
    // byte is one fewer network in the characteristic.
    if (r.networks) r.networks = sort(map(r.networks, (n) => {
        delete n.known;
        delete n.org;
        return n;
    }), (a, b) => b.signal - a.signal);
    return r;
};

// The board's uplink port, or a VLAN on it, as DHCP or a static address
// (pulzr-ports' layout). Kept at once rather than held for a confirmation:
// unadopted, a wrong address costs nothing the app cannot set again.
ethernet = function(req) {
    if (type(req.addressing) != 'object') return { error: 'Say DHCP or a static address.' };
    const st = ports.status();
    if (st.error) return st;
    const layout = ports.layoutOf(st);
    const port = filter(layout.ports, (p) => p.role == 'uplink')[0];
    if (!port) return { error: 'This gateway has no Ethernet uplink.' };
    if (req.vid == null) port.addressing = req.addressing;
    else {
        if (type(req.vid) != 'int' || req.vid < 1 || req.vid > 4094) return { error: 'A VLAN is 1 to 4094.' };
        const v = filter(port.vlans, (v) => v.vid == req.vid)[0];
        if (v) { v.role = 'uplink'; v.addressing = req.addressing; }
        else push(port.vlans, { vid: req.vid, role: 'uplink', addressing: req.addressing });
    }
    const r = ports.set({ ports: layout.ports });
    if (!r.error) ports.confirm();
    return r.error ? r : { ok: true, message: 'Ethernet set.' };
};

// The network to reach Pulzr Cloud by, one JSON object:
//   {ssid, key} | {ssid, allowOpen: true}      personal Wi-Fi
//   {ssid, eap: {method: peap|ttls, phase2, identity, anonymousIdentity,
//                password, certHash, certSubject}}   enterprise, its server
//                certificate pinned by the hash a probe showed
//   {probe: {ssid, method, identity, anonymousIdentity}}   fetch that
//                certificate; it comes back in state.probe
//   {ethernet: {vid, addressing: {mode: dhcp | static, address, netmask,
//                gateway, dns: []}}}
// access.uc joins as the console's Wi-Fi page does; pulzr-ap gives the radio
// back to the AP if it does not associate within two minutes, so a wrong
// password is not a lost gateway.
wifiSet = function(req) {
    if (claim.isAdopted()) return ADOPTED;
    if (type(req) != 'object') return noted({ error: 'Give the network a name.' });
    if (type(req.probe) == 'object') return noted(access.probeWifi(req.probe));
    if (type(req.ethernet) == 'object') return noted(ethernet(req.ethernet));
    const r = noted(access.joinWifi({ ssid: req.ssid, key: req.key, allowOpen: req.allowOpen, eap: req.eap }));
    if (r.ok) run(sprintf("logger -t setup 'joining Wi-Fi %s from the Pulzar app'", replace(req.ssid, /[^A-Za-z0-9 ._-]/g, '?')));
    // Saved to the organization this gateway is adopted into, on by default
    // as everywhere else; sent after adoption (pulzr-claim report).
    if (r.ok && req.saveToOrg !== false) orgwifi.queueSave(req.ssid, 'setup');
    return r;
};

// A caller on the setup AP's network (60-pulzr-ap: a /24). The /api/setup
// routes answer nobody else: on a site's LAN the app has the mDNS advert, and
// a stranger there has no business with this gateway's Wi-Fi.
fromSetupAp = function(addr) {
    const ip = _m_uci.cursor().get('network', 'setup', 'ipaddr');
    if (!ip || !addr) return false;
    const net = (s) => join('.', slice(split(s, '.'), 0, 3));
    return net(ip) == net(addr) && addr != ip;
};

return { bundle, certSha256, fromSetupAp, hello, identity, refuse, state, status, wifiScan, wifiSet };
