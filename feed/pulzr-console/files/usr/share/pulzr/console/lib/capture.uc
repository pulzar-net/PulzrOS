// Packet capture on a port: tcpdump on one of the gateway's interfaces, for
// as long as somebody watches it, and gone when they stop.
//
// One runner, two ways in:
//
// - stream(): the console's capture dialog (opened from a port's menu, in
//   this console and in Pulzr Cloud's through the management tunnel). The
//   pcap goes to the browser as tcpdump writes it; the browser dissects it
//   and saves it. The file is deleted when the response ends.
// - start()/read()/download(): the MCP tools. An agent starts a capture,
//   reads its summary or its packets, and fetches it. It is kept in RAM for
//   KEEP seconds after it ends, then deleted.
//
// Nothing is stored past that: /tmp is RAM, one capture runs at a time, and
// each is capped in time, packets and bytes, the bytes by what memory is
// free when it starts.

let _m_fs = require('fs');
let auth = loadfile('/usr/share/pulzr/console/lib/auth.uc', { raw_mode: true })();

let readfile = _m_fs.readfile; let stat = _m_fs.stat; let lsdir = _m_fs.lsdir; let open = _m_fs.open;
let popen = _m_fs.popen; let access = _m_fs.access;

// ucode does not hoist function declarations; see util.uc.
let clamp, tcpdump, dir, meta, alive, state, running, interfaces, launch, start, stop, read, ready, stream,
    download, link, remove, keyed;

const DIR = '/tmp/pulzr-capture';
const MAX_SECONDS = 300;
const MAX_PACKETS = 100000;
// Whole frames, the merged ones the kernel hands a router included.
const SNAPLEN = 65535;
const MAX_BYTES = 64 * 1048576;
// What an agent's capture is kept for after it ends; a streamed one is
// deleted by its stream, and this is only the fallback if that is killed.
const KEEP = 600;
const STREAM_KEEP = 60;
const MAX_TEXT = 64 * 1024;
const ID = /^[0-9a-f]{8}$/;

clamp = (n, lo, hi) => n < lo ? lo : (n > hi ? hi : n);

tcpdump = () => access('/usr/sbin/tcpdump') ? '/usr/sbin/tcpdump' : (access('/usr/bin/tcpdump') ? '/usr/bin/tcpdump' : null);

dir = (id) => DIR + '/' + id;

meta = (id) => match(id ?? '', ID) ? auth.readJson(dir(id) + '/meta.json') : null;

alive = function(id) {
    const pid = trim(readfile(dir(id) + '/pid') ?? '');
    return pid != '' && !!stat('/proc/' + pid);
};

// What a capture is doing: running, or ended and why.
state = function(id) {
    const m = meta(id);
    if (!m) return null;
    const pcap = stat(dir(id) + '/capture.pcap');
    const done = !!stat(dir(id) + '/done');
    const err = trim(readfile(dir(id) + '/stderr') ?? '');
    // tcpdump's last line says how many it took and how many the kernel
    // dropped, when it ended on its own.
    const counts = match(err, /([0-9]+) packets? captured/);
    const dropped = match(err, /([0-9]+) packets? dropped by kernel/);
    let reason = trim(readfile(dir(id) + '/reason') ?? '') || null;
    if (done && !reason) reason = counts && int(counts[1]) >= m.packets ? 'packets' : 'ended';
    return {
        id: id, interface: m.interface, filter: m.filter, seconds: m.seconds, packets: m.packets,
        maxBytes: m.maxBytes, started: m.started, by: m.by,
        running: !done, reason: reason, bytes: pcap ? pcap.size : 0,
        captured: counts ? int(counts[1]) : null, dropped: dropped ? int(dropped[1]) : null,
        error: done && !pcap ? (substr(err, -400) || 'tcpdump did not start.') : null,
    };
};

running = function() {
    for (let id in (lsdir(DIR) ?? []))
        if (match(id, ID) && !stat(dir(id) + '/done') && alive(id)) return id;
    return null;
};

// What may be captured on: every interface but loopback, and `any`. Ports
// are named as pulzr-ports names them, which is their Linux device.
interfaces = function() {
    const out = [];
    for (let name in sort(lsdir('/sys/class/net') ?? [])) {
        if (name == 'lo' || !match(name, /^[A-Za-z0-9._-]{1,15}$/)) continue;
        const base = '/sys/class/net/' + name;
        const kind = stat(base + '/bridge') ? 'bridge'
            : (stat(base + '/wireless') || stat(base + '/phy80211')) ? 'wireless'
            : match(name, /^wg/) ? 'tunnel'
            : index(name, '.') > 0 ? 'vlan' : 'device';
        push(out, { name: name, kind: kind, up: trim(readfile(base + '/operstate') ?? '') != 'down' });
    }
    push(out, { name: 'any', kind: 'any', up: true });
    return { interfaces: out, maxSeconds: MAX_SECONDS, maxPackets: MAX_PACKETS };
};

// tcpdump on `interface`, in the background, ended by its packet count, by
// `seconds`, by its size, or by stop(). The filter is tcpdump's own (a BPF
// expression) and reaches it as one quoted argument, never through the shell.
launch = function(args, s, keep) {
    const bin = tcpdump();
    if (!bin) return { error: 'tcpdump is not in this image.', status: 404 };
    const busy = running();
    if (busy) return { error: sprintf('A capture is already running (by %s); stop it first.', meta(busy)?.by ?? 'somebody'),
                       status: 409 };
    const iface = args.interface ?? 'any';
    if (type(iface) != 'string' || !(iface == 'any' || (match(iface, /^[A-Za-z0-9._-]{1,15}$/) && stat('/sys/class/net/' + iface))))
        return { error: 'interface is one of this gateway\'s interfaces, or any.', status: 400 };
    const raw = args.filter ?? '';
    const filter = type(raw) == 'string' ? trim(raw) : null;
    if (filter == null || length(filter) > 500 || match(filter, /[^ -~]/))
        return { error: 'filter is a tcpdump filter of up to 500 characters, on one line.', status: 400 };
    const seconds = clamp(int(args.seconds ?? 60), 1, MAX_SECONDS);
    const packets = clamp(int(args.packets ?? 10000), 1, MAX_PACKETS);
    // /tmp is RAM, and on a small router (the Opal has about 24 MB free
    // idle, 9 with the Bluetooth add-on running) a capture leaves room for
    // everything else, a firmware update's handoff above all: at most a
    // quarter of what is available now, and none below 8 MB, where tcpdump's
    // own few MB would be what tips it over.
    const avail = int(match(readfile('/proc/meminfo') ?? '', /MemAvailable:\s+([0-9]+) kB/)?.[1] ?? 0) * 1024;
    if (avail < 8 * 1048576)
        return { error: sprintf('Only %d MB of memory is free; a capture needs 8.', avail / 1048576), status: 409 };
    const maxBytes = clamp(int(avail / 4), 1048576, MAX_BYTES);
    const id = auth.randomHex(4);
    const d = dir(id);
    system(['/bin/mkdir', '-p', d]);
    auth.writeJson(d + '/meta.json', { id: id, interface: iface, filter: filter || null, seconds: seconds,
                                       packets: packets, maxBytes: maxBytes, started: auth.now(), by: s.subject });
    const cmd = sprintf('%s -i %s -nn -s %d -U -c %d -w %s/capture.pcap%s', bin, auth.shellQuote(iface), SNAPLEN,
                        packets, d, filter ? ' ' + auth.shellQuote(filter) : '');
    // A watcher a second at a time: the time limit, and the size, which
    // tcpdump has no limit for. find -size is in KB and reads nothing.
    const watch = sprintf('t=0; while kill -0 $p 2>/dev/null; do ' +
                          'if [ $t -ge %d ]; then echo time > %s/reason; kill $p; break; fi; ' +
                          'if [ -n "$(find %s/capture.pcap -size +%dk 2>/dev/null)" ]; then echo size > %s/reason; kill $p; break; fi; ' +
                          'sleep 1; t=$((t+1)); done',
                          seconds, d, d, int(maxBytes / 1024), d);
    system(['/bin/sh', '-c', sprintf('(%s 2>%s/stderr & p=$!; echo $p > %s/pid; %s; wait $p; touch %s/done; sleep %d; rm -rf %s) ' +
                                     '</dev/null >/dev/null 2>&1 &', cmd, d, d, watch, d, keep, d)]);
    auth.audit('capture.start', { by: s.subject, id: id, interface: iface, filter: filter || null });
    return { id: id };
};

// Until tcpdump says it is listening, or has died saying why (a filter it
// cannot compile, an interface that went away).
ready = function(id) {
    for (let i = 0; i < 50; i++) {
        const err = readfile(dir(id) + '/stderr') ?? '';
        if (index(err, 'listening on') >= 0) return null;
        if (stat(dir(id) + '/done') || (i > 5 && stat(dir(id) + '/pid') && !alive(id)))
            return trim(replace(err, /tcpdump: /g, '')) || 'tcpdump did not start.';
        sleep(100);
    }
    return null;
};

start = function(args, s) {
    const r = launch(args, s, KEEP);
    if (r.error) return r;
    const why = ready(r.id);
    if (why) { remove(r.id); return { error: why, status: 400 }; }
    return state(r.id);
};

stop = function(args, s) {
    const m = meta(args.id);
    if (!m) return { error: 'No such capture.', status: 404 };
    if (!stat(dir(args.id) + '/done')) {
        _m_fs.writefile(dir(args.id) + '/reason', 'stopped');
        const pid = trim(readfile(dir(args.id) + '/pid') ?? '');
        if (pid) system(['/bin/kill', pid]);
        auth.audit('capture.stop', { by: s.subject, id: args.id });
    }
    return { id: args.id, stopped: true };
};

// A capture's summary, or its packets as tcpdump reads them: a line each,
// with their bytes in hex and ASCII when asked.
read = function(args) {
    const st = state(args.id);
    if (!st) return { error: 'No such capture.', status: 404 };
    if ((args.view ?? 'summary') == 'summary') return st;
    if (!stat(dir(args.id) + '/capture.pcap')) return { error: 'Nothing captured yet.', status: 404 };
    const limit = clamp(int(args.limit ?? 200), 1, 2000);
    const proc = popen(sprintf('%s -r %s/capture.pcap -nn -tt %s -c %d 2>/dev/null', tcpdump(), dir(args.id),
                               args.hex ? '-XX' : '-v', limit), 'r');
    let text = proc?.read(MAX_TEXT + 1) ?? '';
    for (let chunk = proc?.read(65536); chunk != null && length(chunk); chunk = proc.read(65536)) {}
    proc?.close();
    st.text = substr(text, 0, MAX_TEXT);
    st.truncated = length(text) > MAX_TEXT;
    return st;
};

remove = function(id) {
    if (match(id ?? '', ID)) system(['/bin/rm', '-rf', dir(id)]);
};

// The streamed capture: the pcap to the browser as tcpdump writes it, read
// from the file a poll at a time (an exact byte count never blocks, where a
// pipe's read waits for a full buffer). Ends when tcpdump does or when the
// browser goes, and deletes the file either way.
stream = function(args, s) {
    const r = launch(args, s, STREAM_KEEP);
    if (r.error) return r;
    const id = r.id, file = dir(id) + '/capture.pcap';
    const why = ready(id);
    if (why) { remove(id); return { error: why, status: 400 }; }
    uhttpd.send(sprintf('Status: 200 OK\r\nContent-Type: application/vnd.tcpdump.pcap\r\nCache-Control: no-store\r\n' +
                        'X-Content-Type-Options: nosniff\r\nX-Accel-Buffering: no\r\nX-Pulzr-Capture: %s\r\n' +
                        'Access-Control-Expose-Headers: X-Pulzr-Capture\r\n\r\n', id));
    let sent = 0, gone = false;
    while (!gone) {
        const done = !!stat(dir(id) + '/done');
        const size = stat(file)?.size ?? 0;
        if (size > sent) {
            const f = open(file, 'r');
            if (f) {
                f.seek(sent);
                while (sent < size && !gone) {
                    const n = size - sent > 65536 ? 65536 : size - sent;
                    const chunk = f.read(n);
                    if (chunk == null || !length(chunk)) break;
                    // false once the far end has gone: the dialog closed, or
                    // Stop, which also stops tcpdump.
                    if (uhttpd.send(chunk) === false) gone = true;
                    sent += length(chunk);
                }
                f.close();
            }
        }
        if (done && sent >= (stat(file)?.size ?? 0)) break;
        if (!gone) sleep(200);
    }
    if (gone) stop({ id: id }, s);
    remove(id);
    return { streamed: true };
};

// The pcap itself, for an agent's download link or a browser's save.
download = function(args) {
    const m = meta(args.id);
    const st = m ? stat(dir(args.id) + '/capture.pcap') : null;
    if (!st) return { error: 'No such capture.', status: 404 };
    uhttpd.send(sprintf('Status: 200 OK\r\nContent-Type: application/vnd.tcpdump.pcap\r\nCache-Control: no-store\r\n' +
                        'X-Content-Type-Options: nosniff\r\nContent-Length: %d\r\n' +
                        'Content-Disposition: attachment; filename="capture-%s.pcap"\r\n\r\n', st.size, args.id));
    const f = open(dir(args.id) + '/capture.pcap', 'r');
    let left = st.size;
    while (f && left > 0) {
        const chunk = f.read(left > 65536 ? 65536 : left);
        if (chunk == null || !length(chunk) || uhttpd.send(chunk) === false) break;
        left -= length(chunk);
    }
    f?.close();
    return { streamed: true };
};

// A link an agent fetches the pcap from without a session: the capture's id
// and a key made for it, good while the capture is kept.
link = function(args, s, base) {
    const m = meta(args.id);
    if (!m) return { error: 'No such capture.', status: 404 };
    if (!m.key) {
        m.key = auth.randomHex(16);
        auth.writeJson(dir(args.id) + '/meta.json', m);
    }
    return { id: args.id, url: sprintf('%s/api/capture/download?id=%s&key=%s', base, args.id, m.key),
             format: 'pcap', expires: KEEP };
};

// The key in a download link, checked.
keyed = function(id, key) {
    const m = meta(id);
    return !!(m && m.key && type(key) == 'string' && auth.constantTimeEqual(key, m.key));
};

return { interfaces, start, stop, read, stream, download, link, keyed };
