// Working with a device on the gateway's LAN: one request to it as its
// codec would make one (through pulzr-edge-ip, fenced to the LAN), its web
// page as text and its open ports. The console's Devices on LAN page uses
// these through their routes (api/index.uc /api/lan/...), and so does the MCP
// server, whose tools are those routes (mcp-tools.json): one implementation
// for both. Its traffic is a capture on its port: lib/capture.uc.

let _m_fs = require('fs');
let auth = loadfile('/usr/share/pulzr/console/lib/auth.uc', { raw_mode: true })();

let writefile = _m_fs.writefile; let popen = _m_fs.popen; let stat = _m_fs.stat; let unlink = _m_fs.unlink;

// ucode does not hoist function declarations; see util.uc.
let run, b64text, deviceRequest, fetchPage, scanPorts;

const IP_TOOL = '/usr/sbin/pulzr-edge-ip';
const IP_CONFIG = '/var/run/pulzr-edge/ip.toml';
const MAX_TEXT = 64 * 1024;
// Ports a device on a LAN is usually found on: web UIs, RTSP, MQTT, UPnP,
// Tuya's 6668, ONVIF, vendor APIs.
const COMMON_PORTS = [21, 22, 23, 53, 80, 81, 443, 554, 1883, 1900, 5000, 6668, 7000, 8000, 8008, 8080,
                      8081, 8443, 8554, 8883, 8899, 9000, 9999, 37777, 49152];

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

return { deviceRequest, fetchPage, scanPorts };
