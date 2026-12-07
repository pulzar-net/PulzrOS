// The physical ports' lock, through pulzr-lock: USB ports open, locked to
// the allowlist or off; Ethernet ports open, held to a MAC allowlist or off;
// the SIM pinned. A change is one `pulzr-lock set`, which checks every part
// against the gateway before it writes any, so a refusal changed nothing.
// The API arms pulzr-apply's window around it: a lock that cuts off whoever
// made it is undone unless confirmed.

let _m_fs = require('fs');

// ucode does not hoist function declarations; see util.uc.
let lock, status, set;

const TOOL = '/usr/sbin/pulzr-lock';

lock = function(args, by) {
    const quoted = join(' ', map(args, (a) => "'" + replace(a, "'", "'\\''") + "'"));
    const env = by ? "BY='" + replace(by, /[^A-Za-z0-9@._+-]/g, '') + "' " : '';
    const proc = _m_fs.popen(env + TOOL + ' ' + quoted + ' 2>&1', 'r');
    if (!proc) return { error: 'pulzr-lock is not on this gateway.' };
    const out = trim(proc.read('all') ?? '');
    const rc = proc.close();
    if (rc != 0) return { error: out || 'The lock could not be changed.' };
    try { return json(out); } catch (e) { return { error: out }; }
};

status = function() {
    return lock(['status']);
};

// {usb: {ports: {port: mode}, allow: [id], deny: [id]},
//  ethernet: {ports: {port: {mode, allow: [mac]}}}, sim: {pin}}
set = function(req, session) {
    const args = [];
    const usb = req?.usb ?? {}, eth = req?.ethernet ?? {};
    for (let port, mode in usb.ports ?? {}) push(args, 'usb', port, '' + mode);
    for (let id in usb.allow ?? []) push(args, 'allow', '' + id);
    for (let id in usb.deny ?? []) push(args, 'deny', '' + id);
    for (let port, p in eth.ports ?? {}) {
        if (p?.mode == 'allowlist') {
            if (type(p.allow) != 'array' || !length(p.allow)) return { error: 'An allowlist names at least one address.' };
            push(args, 'eth', port, join(',', map(p.allow, (m) => '' + m)));
        } else
            push(args, 'eth', port, '' + p?.mode);
    }
    if (req?.sim != null) push(args, 'sim', req.sim.pin ? 'pin' : 'unpin');
    if (!length(args)) return { error: 'Nothing to change.' };
    return lock(['set', ...args], session?.subject);
};

// ── module exports ──────────────────────────────────────────────────────────
//
// A returned object, not `export` statements; see the header of
// api/index.uc.
return { set, status };
