// Working with a device on the gateway's LAN: one request to it as its
// codec would make one (through pulzr-edge-ip, fenced to the LAN), its web
// page as text, its open ports, and a packet capture of its traffic. The
// console's Devices on LAN and Captures pages use these through their routes
// (api/index.uc /api/lan/...), and so does the MCP server, whose tools are
// those routes (mcp-tools.json): one implementation for both.

let _m_fs = require('fs');
let auth = loadfile('/usr/share/pulzr/console/lib/auth.uc', { raw_mode: true })();

let readfile = _m_fs.readfile; let writefile = _m_fs.writefile; let popen = _m_fs.popen;
let stat = _m_fs.stat; let unlink = _m_fs.unlink; let lsdir = _m_fs.lsdir;

// ucode does not hoist function declarations; see util.uc.
let clamp, run, b64text, deviceRequest, fetchPage, scanPorts, lanInterface, captureDir, captures,
    captureStart, captureStop, captureRead, capturePcap, captureDelete, captureFile;

const CAPTURES = '/tmp/pulzr-captures';
const IP_TOOL = '/usr/sbin/pulzr-edge-ip';
const IP_CONFIG = '/var/run/pulzr-edge/ip.toml';
const MAX_TEXT = 64 * 1024;
// Ports a device on a LAN is usually found on: web UIs, RTSP, MQTT, UPnP,
// Tuya's 6668, ONVIF, vendor APIs.
const COMMON_PORTS = [21, 22, 23, 53, 80, 81, 443, 554, 1883, 1900, 5000, 6668, 7000, 8000, 8008, 8080,
                      8081, 8443, 8554, 8883, 8899, 9000, 9999, 37777, 49152];
// /tmp is RAM: one capture at a time, and a ceiling on what it may hold.
const CAPTURE_MAX_PACKETS = 10000;
const CAPTURE_MAX_SECONDS = 600;
// Bytes kept of each packet: whole frames on an Ethernet or Wi-Fi LAN.
const SNAPLEN = 2048;

clamp = (n, lo, hi) => n < lo ? lo : (n > hi ? hi : n);

// A command's output and exit code, the output cut at MAX_TEXT.
run = function(cmd) {
    const proc = popen(cmd + ' 2>&1', 'r');
    if (!proc) return { code: -1, out: '' };
    let out = proc.read(MAX_TEXT + 1) ?? '';
    // Drain what is left, so the command is not killed by a full pipe.
    for (let chunk = proc.read(65536); chunk != null && length(chunk); chunk = proc.read(65536)) {}
    const code = proc.close();
    return { code: code, out: out, truncated: length(out) > MAX_TEXT };
};

b64text = function(s) {
    const raw = b64dec(s ?? '');
    return raw ?? '';
};

// One request as a codec makes it: ip.http, ip.tcp or ip.udp, to a device on
// the LAN and nowhere else (pulzr-edge-ip's fence).
deviceRequest = function(op, params) {
    if (!(op in ['ip.http', 'ip.tcp', 'ip.udp'])) return { error: 'op is ip.http, ip.tcp or ip.udp.' };
    if (type(params) != 'object') return { error: 'params is an object: the request, as pulzr-protocol "IP requests" has it.' };
    if (!stat(IP_TOOL)) return { error: 'The pulzr-ip add-on is not installed on this gateway.' };
    if (!stat(IP_CONFIG)) return { error: 'pulzr-edge-ip is not running, or this gateway has no LAN.' };
    const file = sprintf('/tmp/pulzr-mcp-%s.json', auth.randomHex(6));
    writefile(file, sprintf('%J', params));
    const r = run(sprintf('%s ip request %s %s < %s', IP_TOOL, IP_CONFIG, auth.shellQuote(op), file));
    unlink(file);
    try { return json(r.out); } catch (e) { return { error: trim(r.out) || 'The request did not run.' }; }
};

// A device's web page over plain HTTP, as text an agent can read.
fetchPage = function(args) {
    const params = { address: args.address, port: int(args.port ?? 80), method: uc(args.method ?? 'GET'),
                     path: args.path ?? '/', headers: args.headers ?? {}, timeout_ms: 8000,
                     max_bytes: 262144 };
    if (args.body != null) params.body = args.body;
    const r = deviceRequest('ip.http', params);
    if (!r.ok) return r;
    const a = r.answer;
    let text = a.body ?? null, binary = false;
    if (text == null && a.body_b64 != null) { text = null; binary = true; }
    const out = { status: a.status, headers: a.headers };
    if (binary) {
        out.bodyBase64 = substr(a.body_b64, 0, MAX_TEXT);
        out.note = 'Not text; the first bytes, base64.';
    } else {
        out.body = substr(text ?? '', 0, MAX_TEXT);
        out.truncated = length(text ?? '') > MAX_TEXT;
    }
    return out;
};

// Which of `ports` a device accepts a TCP connection on, with what it says
// first when it says anything.
scanPorts = function(args) {
    const ports = type(args.ports) == 'array' && length(args.ports) ? slice(args.ports, 0, 64) : COMMON_PORTS;
    const open = [];
    for (let p in ports) {
        const r = deviceRequest('ip.tcp', { address: args.address, port: int(p), timeout_ms: 600, max_bytes: 256 });
        if (r.ok) {
            const banner = b64text(r.answer.b64);
            push(open, { port: int(p), banner: length(banner) ? substr(banner, 0, 200) : null });
        }
        else if (r.reason == 'invalid') return { error: r.error };
    }
    return { address: args.address, scanned: length(ports), open: open };
};

// ── packet capture ──────────────────────────────────────────────────────────

lanInterface = function(asked) {
    if (asked) return match(asked, /^[A-Za-z0-9._-]{1,15}$/) || asked == 'any' ? asked : null;
    for (let i in ['br-devlan', 'br-lan'])
        if (stat('/sys/class/net/' + i)) return i;
    return 'any';
};

captureDir = (id) => CAPTURES + '/' + id;

captures = function() {
    const out = [];
    for (let id in (lsdir(CAPTURES) ?? [])) {
        const meta = auth.readJson(captureDir(id) + '/meta.json');
        if (!meta) continue;
        const pcap = stat(captureDir(id) + '/capture.pcap');
        meta.bytes = pcap ? pcap.size : 0;
        meta.running = !stat(captureDir(id) + '/done');
        const err = trim(readfile(captureDir(id) + '/stderr') ?? '');
        if (err) meta.tcpdump = substr(err, -400);
        push(out, meta);
    }
    return { captures: sort(out, (a, b) => b.started - a.started) };
};

// tcpdump on the LAN, for a device's traffic. The filter is built from what
// is asked, never taken as text, so nothing reaches the shell.
captureStart = function(args, s) {
    if (!stat('/usr/sbin/tcpdump') && !stat('/usr/bin/tcpdump'))
        return { error: 'tcpdump is not in this image.' };
    for (let c in captures().captures)
        if (c.running) return { error: sprintf('Capture %s is still running; stop it first.', c.id) };
    const iface = lanInterface(args.interface);
    if (!iface) return { error: 'interface is a name like br-lan, or any.' };
    const expr = [];
    if (args.address) {
        if (!match(args.address, /^[0-9]{1,3}(\.[0-9]{1,3}){3}$/) && !match(args.address, /^([0-9a-f]{2}:){5}[0-9a-f]{2}$/))
            return { error: 'address is an IPv4 address or a MAC.' };
        push(expr, index(args.address, ':') >= 0 ? 'ether host ' + args.address : 'host ' + args.address);
    }
    if (args.port != null) push(expr, sprintf('port %d', int(args.port)));
    if (args.protocol) {
        if (!(args.protocol in ['tcp', 'udp', 'icmp', 'arp'])) return { error: 'protocol is tcp, udp, icmp or arp.' };
        push(expr, args.protocol);
    }
    const seconds = clamp(int(args.seconds ?? 60), 5, CAPTURE_MAX_SECONDS);
    // /tmp is RAM, and on a small router (the Opal has about 24 MB free idle)
    // a capture must leave room for everything else, a firmware update's
    // handoff above all: at most a quarter of what is available now (about
    // 6 MB, 3,000 full packets, on an idle Opal), and none below 16 MB.
    const avail = int(match(readfile('/proc/meminfo') ?? '', /MemAvailable:\s+([0-9]+) kB/)?.[1] ?? 0) * 1024;
    if (avail < 16 * 1024 * 1024)
        return { error: sprintf('Only %d MB of memory is free; a capture needs 16.', avail / 1048576) };
    const fits = int(avail / 4 / SNAPLEN);
    const packets = clamp(int(args.packets ?? 5000), 10, fits < CAPTURE_MAX_PACKETS ? fits : CAPTURE_MAX_PACKETS);
    const id = auth.randomHex(4);
    const dir = captureDir(id);
    system(['/bin/mkdir', '-p', dir]);
    const filter = join(' and ', expr);
    auth.writeJson(dir + '/meta.json', { id: id, interface: iface, filter: filter || null, seconds: seconds,
                                         packets: packets, started: auth.now(), by: s.subject });
    const tcpdump = sprintf("tcpdump -i %s -nn -s %d -U -c %d -w %s/capture.pcap%s",
                            auth.shellQuote(iface), SNAPLEN, packets, dir, filter ? ' ' + auth.shellQuote(filter) : '');
    // Stopped by its packet count, by `seconds`, or by capture_stop.
    const script = sprintf("(%s 2>%s/stderr & p=$!; echo $p > %s/pid; (sleep %d; kill $p 2>/dev/null) & wait $p; touch %s/done) </dev/null >/dev/null 2>&1 &",
                           tcpdump, dir, dir, seconds, dir);
    system(['/bin/sh', '-c', script]);
    auth.audit('mcp.capture', { by: s.subject, id: id, interface: iface, filter: filter });
    return { id: id, interface: iface, filter: filter || null, seconds: seconds, packets: packets };
};

captureStop = function(args) {
    const pid = trim(readfile(captureDir(args.id ?? '') + '/pid') ?? '');
    if (!match(args.id ?? '', /^[0-9a-f]{8}$/) || !pid) return { error: 'No such capture.' };
    system(['/bin/kill', pid]);
    return { id: args.id, stopped: true };
};

// The capture as text, tcpdump's own reading of it: one line a packet, with
// its bytes in hex and ASCII when asked.
captureRead = function(args) {
    if (!match(args.id ?? '', /^[0-9a-f]{8}$/) || !stat(captureDir(args.id) + '/capture.pcap'))
        return { error: 'No such capture.' };
    const limit = clamp(int(args.limit ?? 200), 1, 2000);
    const r = run(sprintf('tcpdump -r %s/capture.pcap -nn -tt %s -c %d', captureDir(args.id),
                          args.hex ? '-XX' : '-v', limit));
    return { id: args.id, text: substr(r.out, 0, MAX_TEXT), truncated: r.truncated };
};

// The pcap itself, for Wireshark or tshark on the agent's side.
capturePcap = function(args) {
    const file = captureDir(args.id ?? '') + '/capture.pcap';
    const st = match(args.id ?? '', /^[0-9a-f]{8}$/) ? stat(file) : null;
    if (!st) return { error: 'No such capture.' };
    if (st.size > 3 * 1024 * 1024) return { error: 'Over 3 MB; read it with capture_read, or capture less.' };
    return { id: args.id, bytes: st.size, pcapBase64: b64enc(readfile(file) ?? '') };
};

captureDelete = function(args) {
    if (!match(args.id ?? '', /^[0-9a-f]{8}$/) || !stat(captureDir(args.id))) return { error: 'No such capture.' };
    captureStop(args);
    system(['/bin/rm', '-rf', captureDir(args.id)]);
    return { id: args.id, deleted: true };
};

// The pcap's path, for the console's download; null for no such capture.
captureFile = function(id) {
    if (!match(id ?? '', /^[0-9a-f]{8}$/)) return null;
    const file = captureDir(id) + '/capture.pcap';
    return stat(file) ? file : null;
};

return { captureDelete, captureFile, capturePcap, captureRead, captureStart, captureStop, captures,
         deviceRequest, fetchPage, scanPorts };
