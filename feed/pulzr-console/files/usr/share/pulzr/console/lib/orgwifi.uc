// The organization's Wi-Fi networks on this gateway: the ones Pulzr Cloud
// grants it, kept with the saved networks access.uc joins and roams on, and
// the networks joined here that are sent there to keep.
//
// ── WHERE THEY COME FROM ───────────────────────────────────────────────────
//
// `pulzr-claim wifi-networks` asks Pulzr Cloud for this gateway's list over
// HTTPS with the claim secret, as a report is made, when the report's answer
// names a revision other than the one held or the MQTT agent is told to
// (op wifi-networks; the message carries nothing else). The answer goes to a
// root-only file and from there to apply() below, never through a command
// line or a log. Nothing is ever fetched over MQTT.
//
// Each becomes a `wifi_network` section in /etc/config/pulzr like any saved
// network, with `org` set to the network's id in Pulzr. That list is the
// organization's word: a section whose id is no longer in it was revoked or
// removed and is deleted, and a network it lists replaces what was saved
// under that SSID. The station joined now is left as it is either way: a
// revocation does not take a working gateway offline, and a changed key is
// applied only when the uplink is down (the access point's key changed and
// this one cannot connect).
//
// ── WHAT GOES THE OTHER WAY ────────────────────────────────────────────────
//
// A network joined here with Save to Organization on is queued as a file in
// SAVE_DIR naming only the SSID and who joined it. `pulzr-claim wifi-save`
// sends it once the gateway is adopted and the network is up, reading the
// secret from its saved section into a root-only body (body() below). Pulzr
// Cloud adds it for this gateway alone, or grants it this gateway if the
// organization already has it with the same secret; it never changes one.
// A join from the setup wizard, before adoption, is sent after it.
//
// A network this gateway hosts (an access point of the Wi-Fi page, Save to
// Organization) goes the same way marked `hosted`, its secret read from the
// access point's section: Pulzr Cloud keeps it and grants it to no gateway,
// so this one never joins its own network as an uplink.

let fs = require('fs');
let _m_uci = require('uci');
let cursor = _m_uci.cursor;
let _m_util = loadfile('/usr/share/pulzr/console/lib/util.uc', { raw_mode: true })();
let access = loadfile('/usr/share/pulzr/console/lib/access.uc', { raw_mode: true })();

let apply, body, queueSave, pending, check, fromOrg, sameCredentials, hostedAp;

let run = _m_util.run;; let runJson = _m_util.runJson;

const SAVED = 'wifi_network';
const SAVE_DIR = '/etc/pulzr/wifi-save';
const ID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const HASH = /^[0-9a-f]{64}$/;
// The options a saved section holds about the network itself, as access.uc
// writes them; org-only ones beside.
const CREDENTIALS = ['security', 'encryption', 'key', 'eap_type', 'auth', 'identity',
                     'anonymous_identity', 'password', 'cert_hash', 'cert_subject'];

// One network of the answer, as a saved section's options, or null when it is
// not one this gateway can join.
fromOrg = function(n) {
    if (type(n) != 'object' || !match(n.id ?? '', ID)) return null;
    if (type(n.ssid) != 'string' || !length(n.ssid) || length(n.ssid) > 32) return null;
    const out = { ssid: n.ssid, org: n.id, hidden: n.hidden === true ? '1' : null };
    if (n.security == 'none') return { ...out, security: 'open' };
    if (n.security == 'eap') {
        const e = n.eap;
        if (type(e) != 'object' || !(e.method in ['peap', 'ttls']) || !(e.phase2 in ['MSCHAPV2', 'PAP'])
            || type(e.identity) != 'string' || !length(e.identity) || length(e.identity) > 128
            || type(e.password) != 'string' || !length(e.password) || length(e.password) > 128
            || !match(e.certHash ?? '', HASH))
            return null;
        return { ...out, security: 'eap', eap_type: e.method, auth: e.phase2, identity: e.identity,
                 anonymous_identity: type(e.anonymousIdentity) == 'string' ? substr(e.anonymousIdentity, 0, 128) : null,
                 password: e.password, cert_hash: e.certHash,
                 cert_subject: type(e.certSubject) == 'string' ? substr(e.certSubject, 0, 256) : null };
    }
    if (!(n.security in ['psk2', 'sae-mixed', 'sae'])) return null;
    if (type(n.key) != 'string' || length(n.key) < 8 || length(n.key) > 63) return null;
    return { ...out, security: 'psk', encryption: n.security, key: n.key };
};

sameCredentials = function(section, net) {
    for (let o in CREDENTIALS)
        if ((section[o] ?? null) != (net[o] ?? null)) return false;
    return true;
};

// The answer of POST /api/v1/gateway-ops/wifi-networks, applied. Returns
// {added, changed, removed, kept} or {error}.
apply = function(doc) {
    if (type(doc) != 'object' || type(doc.networks) != 'array' || type(doc.revision) != 'string'
        || !match(doc.revision, /^[0-9a-f]{16}$/))
        return { error: 'not a list of networks' };
    const uci = cursor();
    const given = {};
    for (let n in doc.networks) {
        const net = fromOrg(n);
        if (net) given[net.ssid] = net;
    }
    const active = uci.get('wireless', 'pulzr_sta', 'ssid');
    const counts = { added: 0, changed: 0, removed: 0, kept: 0 };
    let rejoin = null;

    // Revoked or removed: what was the organization's and no longer is.
    const ids = {};
    for (let k in keys(given)) ids[given[k].org] = true;
    for (let s in access.savedNetworks(uci))
        if (s.org && !ids[s.org] && !(given[s.ssid])) {
            uci.delete('pulzr', s['.name']);
            counts.removed++;
        }

    for (let ssid in keys(given)) {
        const net = given[ssid];
        const existing = access.findSaved(uci, ssid);
        if (existing && existing.org == net.org && sameCredentials(existing, net)
            && (existing.hidden ?? null) == (net.hidden ?? null)) {
            counts.kept++;
            continue;
        }
        const name = existing ? existing['.name'] : uci.add('pulzr', SAVED);
        for (let o in [...CREDENTIALS, 'hidden'])
            uci.delete('pulzr', name, o);
        for (let o in keys(net))
            if (net[o] != null) uci.set('pulzr', name, o, '' + net[o]);
        counts[existing ? 'changed' : 'added']++;
        if (existing && ssid == active && !sameCredentials(existing, net)) rejoin = net;
    }
    uci.set('pulzr', 'wifi_org', 'wifi_org');
    uci.set('pulzr', 'wifi_org', 'revision', doc.revision);
    uci.set('pulzr', 'wifi_org', 'fetched_at', '' + time());
    uci.commit('pulzr');

    // The network joined now has other credentials in Pulzr: put them on the
    // station only while it cannot connect with the ones it has.
    if (rejoin) {
        const link = runJson('ubus call network.interface.wwifi status') || {};
        if (!link.up) {
            const radio = access.radioName();
            if (radio) {
                access.applyNetwork(uci, radio, rejoin);
                access.commitAndReload(uci);
                counts.rejoined = true;
            }
        }
    }
    return counts;
};

// The access point the console made that hosts `ssid`, enabled, or null.
hostedAp = function(ssid, uci) {
    uci ??= cursor();
    let found = null;
    uci.foreach('wireless', 'wifi-iface', (s) => {
        if (!found && match(s['.name'], /^pulzr_ap_/) && (s.mode ?? 'ap') == 'ap' && s.ssid == ssid && s.disabled != '1')
            found = s;
    });
    return found;
};

// Remember to send this network once it can be: a file naming it and who
// joined it, nothing secret. `by` is the console session's subject; `hosted`,
// a network an access point here hosts rather than one it joined.
queueSave = function(ssid, by, hosted) {
    if (type(ssid) != 'string' || !length(ssid) || length(ssid) > 32) return false;
    fs.mkdir(SAVE_DIR, 0o700);
    const name = sprintf('%s/%d-%09d.json', SAVE_DIR, time(), clock()[1]);
    const fd = fs.open(name, 'w', 0o600);
    const ok = fd && fd.write(sprintf('%J', { ssid, by: type(by) == 'string' ? substr(by, 0, 128) : null,
                                             hosted: hosted === true }));
    if (fd) fd.close();
    // Now, in the background, if it can go now; else the next report sends it.
    if (ok && cursor().get('pulzr', 'adoption', 'state') == 'adopted')
        run('(sleep 20; /usr/sbin/pulzr-claim wifi-save) >/dev/null 2>&1 &');
    return !!ok;
};

// The queued saves, oldest first: [{file, ssid, by}].
pending = function() {
    const out = [];
    for (let f in sort(fs.lsdir(SAVE_DIR) ?? [])) {
        if (!match(f, /^[0-9]+-[0-9]+\.json$/)) continue;
        const path = SAVE_DIR + '/' + f;
        let doc = null;
        try { doc = json(fs.readfile(path) ?? 'null'); } catch (e) { doc = null; }
        if (type(doc) != 'object' || type(doc.ssid) != 'string') { fs.unlink(path); continue; }
        push(out, { file: path, ssid: doc.ssid, by: doc.by, hosted: doc.hosted === true });
    }
    return out;
};

// Whether a queued network can be sent now: saved, and up on a station, or
// hosted by an access point here. 'drop' when it never will be (forgotten
// since); an access point not there yet may be inside its apply window.
check = function(ssid, hosted) {
    const uci = cursor();
    if (hosted) return hostedAp(ssid, uci) ? 'ready' : 'wait';
    if (!access.findSaved(uci, ssid)) return 'drop';
    for (let slot in [{ section: 'pulzr_sta', iface: 'wwifi' }, { section: 'pulzr_sta2', iface: 'wwifi2' }]) {
        if (uci.get('wireless', slot.section, 'ssid') != ssid) continue;
        const link = runJson(sprintf('ubus call network.interface.%s status', slot.iface)) || {};
        if (link.up) return 'ready';
    }
    return 'wait';
};

// The body of a save, from the saved section (or the access point's): the
// network and its secret, as POST /api/v1/gateway-ops/wifi-networks/save
// takes it (without the claim, which pulzr-claim puts in front). Null when it
// is not saved, or hosted with a security Pulzr Cloud does not keep.
body = function(ssid, by, hosted) {
    if (hosted) {
        const ap = hostedAp(ssid);
        const enc = ap?.encryption ?? 'none';
        const security = enc == 'none' ? 'none' : enc in ['sae', 'sae-mixed'] ? enc
            : match(enc, /^psk2(\+|$)/) ? 'psk2' : null;
        if (!ap || !security || (security != 'none' && !ap.key)) return null;
        const network = { ssid: ap.ssid, hidden: ap.hidden == '1', security, hosted: true };
        if (security != 'none') network.key = ap.key;
        return { network, by: by ?? null };
    }
    const s = access.findSaved(cursor(), ssid);
    if (!s) return null;
    const network = { ssid: s.ssid, hidden: s.hidden == '1' };
    if (s.security == 'eap')
        network.eap = { method: s.eap_type, phase2: s.auth || 'MSCHAPV2', identity: s.identity,
                        anonymousIdentity: s.anonymous_identity || null, password: s.password,
                        certHash: s.cert_hash, certSubject: s.cert_subject || null };
    else if (s.key) network.key = s.key;
    network.security = s.security == 'eap' ? 'eap' : s.key ? (s.encryption || 'psk2') : 'none';
    return { network, by: by ?? null };
};

return { apply, body, check, hostedAp, pending, queueSave, SAVE_DIR };
