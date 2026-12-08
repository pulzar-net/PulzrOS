// Adding this gateway from the Pulzar app, while it is unadopted.
//
// The app reaches an unadopted gateway three ways besides its QR: Bluetooth
// (pulzr-edge-ble's setup service, through /usr/sbin/pulzr-setup), the
// gateway's own setup Wi-Fi (the /api/setup routes and POST /api/claim/apply)
// and this Wi-Fi (the `_pulzar-setup._tcp` advert, `pulzr-claim advert`).
// Every one of them lands here, and here hands on to what the console already
// does: pulzr-claim for the identity, pulzr-adopt for a bundle (claim.uc's
// applyBundle) and access.uc's join for Wi-Fi. Nothing is decided twice.
//
// All of it refuses once the gateway is adopted, the rule pulzr-ap keeps for
// its open AP: an unadopted gateway holds nothing to lose.

let _m_uci = require('uci');
let _m_fs = require('fs');
let _m_util = loadfile('/usr/share/pulzr/console/lib/util.uc', { raw_mode: true })();
let claim = loadfile('/usr/share/pulzr/console/lib/claim.uc', { raw_mode: true })();
let access = loadfile('/usr/share/pulzr/console/lib/access.uc', { raw_mode: true })();

let identity, state, status, bundle, wifiScan, wifiSet, fromSetupAp, board, noted;

let run = _m_util.run;; let runJson = _m_util.runJson;

const ADOPTED = { error: 'This gateway is already adopted.' };

// Why the last bundle or Wi-Fi network the app sent was refused, for
// `state`: over Bluetooth that is the only way the phone hears it.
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

// Who this is: the EUI the label shows, the board, and the claim the app
// claims it by (the QR's URL, short or o1, so the app needs nothing else).
identity = function() {
    if (claim.isAdopted()) return ADOPTED;
    const st = claim.status();
    if (st.error) return st;
    return { eui: st.gatewayEui, board: board(), model: st.board,
             claim: st.claimId, url: st.url, state: st.adoption, online: st.online };
};

// Where adoption stands, and the Wi-Fi uplink's last word on its network
// (pulzr-wifi-uplink: open, portal, offline...).
state = function() {
    const st = runJson('/usr/sbin/pulzr-claim status');
    if (!st) return { error: 'Claim subsystem is not responding.' };
    let wifi = null;
    try { wifi = json(_m_fs.readfile('/var/run/pulzr/wifi-uplink.json') ?? 'null'); } catch (e) {}
    const ssid = _m_uci.cursor().get('wireless', 'pulzr_sta', 'ssid');
    const r = { state: st.state, online: st.online,
                wifi: ssid ? { ssid: ssid, state: wifi?.ssid == ssid ? wifi.state : 'joining' } : null };
    const refused = _m_fs.readfile(REFUSED);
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
    if (r.networks) r.networks = sort(r.networks, (a, b) => b.signal - a.signal);
    return r;
};

// {ssid, key} (or {ssid, allowOpen: true}): access.uc's join, as the console's
// Wi-Fi page does it. pulzr-ap gives the radio back to the AP if it does not
// associate within two minutes, so a wrong password is not a lost gateway.
wifiSet = function(req) {
    if (claim.isAdopted()) return ADOPTED;
    if (type(req) != 'object') return noted({ error: 'Give the network a name.' });
    const r = noted(access.joinWifi({ ssid: req.ssid, key: req.key, allowOpen: req.allowOpen }));
    if (r.ok) run(sprintf("logger -t setup 'joining Wi-Fi %s from the Pulzar app'", replace(req.ssid, /[^A-Za-z0-9 ._-]/g, '?')));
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

return { bundle, fromSetupAp, identity, state, status, wifiScan, wifiSet };
