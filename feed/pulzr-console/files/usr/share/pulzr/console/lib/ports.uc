// The port layout, through pulzr-ports: each port's role, its VLANs, and
// each uplink's addressing.
//
// Every change is a whole layout handed to `pulzr-ports set`, which applies
// it and undoes it unless `confirm` follows inside its window. The console
// confirms from the browser once it reaches the gateway again after the
// change, so a layout that cuts off the person making it comes back on its
// own. Addressing for one uplink is a layout too: the uplink carrying the
// tunnel is the one a wrong static address takes away from somebody working
// through Pulzr Cloud.

let _m_fs = require('fs');
let popen = _m_fs.popen;
let writefile = _m_fs.writefile;
let unlink = _m_fs.unlink;
let readfile = _m_fs.readfile;
let _m_util = loadfile('/usr/share/pulzr/console/lib/util.uc', { raw_mode: true })();

// ucode does not hoist function declarations; see util.uc.
let ports, status, set, confirm, revert, setAddressing, layoutOf, failover, switches, setEnabled;

const TOOL = '/usr/sbin/pulzr-ports';

// The tool's JSON answer, or its one line on stderr as the error.
ports = function(args, input, by) {
    let path = null;
    if (input != null) {
        path = sprintf('/tmp/pulzr-ports.%s.json', trim(readfile('/proc/sys/kernel/random/uuid') ?? sprintf('%d', time())));
        writefile(path, sprintf('%J', input));
        push(args, path);
        if (by) push(args, by);
    }
    const quoted = join(' ', map(args, (a) => "'" + replace(a, "'", "'\\''") + "'"));
    const proc = popen(TOOL + ' ' + quoted + ' 2>&1', 'r');
    if (!proc) {
        if (path) unlink(path);
        return { error: 'pulzr-ports is not on this gateway.' };
    }
    const out = trim(proc.read('all') ?? '');
    const rc = proc.close();
    if (path) unlink(path);
    if (rc != 0) return { error: out || 'The ports could not be changed.' };
    try { return json(out); } catch (e) { return { error: out }; }
};

status = function() {
    return ports(['status']);
};

// The layout `set` takes, from what `status` reports.
layoutOf = function(st) {
    return {
        ports: map(st.ports ?? [], (p) => ({
            name: p.name, role: p.role, addressing: p.addressing,
            vlans: map(p.vlans ?? [], (v) => ({ vid: v.vid, role: v.role, addressing: v.addressing })),
        })),
    };
};

set = function(req, session) {
    if (type(req?.ports) != 'array') return { error: 'A layout is a list of ports.' };
    return ports(['set'], { ports: req.ports }, session?.subject);
};

// One uplink's addressing, by port and VLAN (none for untagged), with the
// rest of the layout as it is.
setAddressing = function(req, session) {
    const st = status();
    if (st.error) return st;
    const layout = layoutOf(st);
    let found = false;
    for (let p in layout.ports) {
        if (p.name != req.port) continue;
        if (req.vid == null) {
            if (p.role != 'uplink') return { error: 'That port is not an uplink.' };
            p.addressing = req.addressing;
            found = true;
        }
        for (let v in p.vlans)
            if (v.vid == req.vid) {
                if (v.role != 'uplink') return { error: 'That VLAN is not an uplink.' };
                v.addressing = req.addressing;
                found = true;
            }
    }
    if (!found) return { error: 'No such uplink.' };
    return ports(['set'], layout, session?.subject);
};

confirm = function() {
    return ports(['confirm']);
};

// One uplink taken down for `seconds` and brought back by pulzr-apply's
// timer, to test failover from afar; see pulzr-ports (A FAILOVER TEST).
// revert_change ends it early.
failover = function(req, session) {
    if (type(req?.uplink) != 'string') return { error: 'Which uplink: wan, wan_<port>, wwifi or wwifi2.' };
    const seconds = int(req?.seconds ?? 0);
    if (!(seconds > 0)) return { error: 'seconds is a number, 30 to 600.' };
    return ports(['failover', req.uplink, sprintf('%d', seconds), ...(session?.subject ? [session.subject] : [])]);
};

revert = function() {
    return ports(['revert']);
};

// One switch for jacks, uplinks and radios; see pulzr-ports (ON AND OFF).
switches = function() {
    return ports(['switches']);
};

setEnabled = function(req, session) {
    if (type(req?.name) != 'string' || !match(req.name, /^[A-Za-z0-9:_-]{1,32}$/))
        return { error: 'Which one: a name from interfaces (port:lan1, wan, cellular, radio0, lorawan, bluetooth).' };
    if (type(req?.enabled) != 'bool') return { error: 'enabled is true or false.' };
    let seconds = '';
    if (req.seconds != null) {
        const s = int(req.seconds);
        if (!(s > 0)) return { error: 'seconds is a number, 30 to 600.' };
        seconds = sprintf('%d', s);
    }
    return ports(['enable', req.name, req.enabled ? 'on' : 'off', seconds, ...(session?.subject ? [session.subject] : [])]);
};

// ── module exports ──────────────────────────────────────────────────────────
//
// A returned object, not `export` statements; see the header of
// api/index.uc.
return { confirm, failover, layoutOf, revert, set, setAddressing, setEnabled, status, switches };
