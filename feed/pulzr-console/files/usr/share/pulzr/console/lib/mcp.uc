// The gateway's MCP server: POST /api/mcp, JSON-RPC 2.0 over streamable HTTP
// (MCP 2025-06-18, stateless). docs/mcp.md says how to connect.
//
// Two kinds of tool:
//
// - Route tools, one per console API route (mcp-tools.json, written by
//   scripts/gen-mcp-tools.py from api/index.uc, checked in CI). A call runs
//   the route's own handler with the caller's session, so an agent can do
//   what the console can and nothing it cannot, and a route added to the
//   console is a tool, or excluded with a reason, before it ships.
// - Native tools, for working with a device on the LAN: a request to it as a
//   codec makes one (pulzr-edge-ip, fenced to the LAN), its web page, its
//   open ports, and a root shell where this gateway gives one.
//
// Who: a console session (a person signed in, or Pulzr Cloud signed in as one
// through the management tunnel, cookie and CSRF header as the SPA sends), or
// an agent token made on the console's Agent Access page (Bearer pzg_...).
// A token is read, operate or admin: read reaches the read tools; operate
// also changes what is not destructive and works with LAN devices (requests,
// pages, ports); admin reaches everything, packet captures among it: a
// capture reads whatever crosses a port. A root shell is staff's
// on an adopted gateway, as the terminal's `!` is, and the local admin's on a
// gateway nobody has adopted: an open-source install is its owner's.

let _m_fs = require('fs');
let digest = require('digest');
let auth = loadfile('/usr/share/pulzr/console/lib/auth.uc', { raw_mode: true })();
let claim = loadfile('/usr/share/pulzr/console/lib/claim.uc', { raw_mode: true })();

let readfile = _m_fs.readfile; let writefile = _m_fs.writefile; let popen = _m_fs.popen;
let stat = _m_fs.stat; let unlink = _m_fs.unlink; let lsdir = _m_fs.lsdir;

// ucode does not hoist function declarations; see util.uc.
let manifest, tokens, saveTokens, tokenSession, createToken, listTokens, revokeToken, allowed, mayShell,
    run, shell, NATIVE, toolList, result, failure, callTool, skills, handle, clamp;

const PROTOCOL = '2025-06-18';
const MANIFEST = '/usr/share/pulzr/console/mcp-tools.json';
const SKILLS_DIR = '/usr/share/pulzr/console/skills';
const TOKENS = '/etc/pulzr/console/agent-tokens.json';
const MAX_TEXT = 64 * 1024;
const ROLES = ['read', 'operate', 'admin'];

clamp = (n, lo, hi) => n < lo ? lo : (n > hi ? hi : n);

manifest = function() {
    const raw = readfile(MANIFEST);
    try { return raw ? json(raw).tools : []; } catch (e) { return []; }
};

// ── agent tokens ────────────────────────────────────────────────────────────

tokens = function() {
    return auth.readJson(TOKENS) ?? [];
};

saveTokens = function(list) {
    system(['/bin/mkdir', '-p', '/etc/pulzr/console']);
    auth.writeJson(TOKENS, list);
    system(['/bin/chmod', '600', TOKENS]);
};

// The session a Bearer token stands for, or null.
tokenSession = function(bearer) {
    if (type(bearer) != 'string' || !match(bearer, /^pzg_[0-9a-f]{48}$/)) return null;
    const hash = digest.sha256(bearer);
    const list = tokens();
    for (let t in list) {
        if (!auth.constantTimeEqual(t.hash, hash)) continue;
        if (t.expires && t.expires < auth.now()) return null;
        // Last use to the minute, not every call: the file is on flash.
        if (!t.used || t.used < auth.now() - 60) {
            t.used = auth.now();
            saveTokens(list);
        }
        return { subject: 'agent:' + t.name, kind: 'agent', role: t.role, shell: false, token: t.id };
    }
    return null;
};

createToken = function(req, s) {
    const name = trim(req.name ?? '');
    if (!match(name, /^[A-Za-z0-9 ._-]{1,40}$/)) return { error: 'A name of up to 40 letters, digits, spaces and . _ -.' };
    const role = req.role ?? 'operate';
    if (!(role in ROLES)) return { error: 'The role is read, operate or admin.' };
    const days = int(req.days ?? 0);
    const secret = 'pzg_' + auth.randomHex(24);
    const list = tokens();
    if (length(list) >= 20) return { error: 'At most 20 agent tokens; revoke one first.' };
    const t = { id: auth.randomHex(6), name: name, role: role, hash: digest.sha256(secret),
                created: auth.now(), by: s.subject, expires: days > 0 ? auth.now() + days * 86400 : null };
    push(list, t);
    saveTokens(list);
    auth.audit('mcp.token.create', { by: s.subject, id: t.id, name: name, role: role });
    // The only time the token itself is shown.
    return { id: t.id, name: name, role: role, token: secret, expires: t.expires };
};

listTokens = function() {
    return { tokens: map(tokens(), (t) => ({ id: t.id, name: t.name, role: t.role, created: t.created,
                                             by: t.by, used: t.used ?? null, expires: t.expires ?? null })) };
};

revokeToken = function(req, s) {
    const list = tokens();
    const kept = filter(list, (t) => t.id != req.id);
    if (length(kept) == length(list)) return { error: 'No such agent token.' };
    saveTokens(kept);
    auth.audit('mcp.token.revoke', { by: s.subject, id: req.id });
    return { ok: true };
};

// ── who may do what ─────────────────────────────────────────────────────────

// A tool's kind (read, write, destructive, or a native tool's) against the
// caller. A console session is the gateway's administrator.
allowed = function(session, kind) {
    const role = session.kind == 'agent' ? session.role : 'admin';
    if (kind == 'read') return true;
    if (kind == 'device' || kind == 'write') return role == 'operate' || role == 'admin';
    return role == 'admin';
};

mayShell = function(session) {
    if (session.shell === true) return true;
    const role = session.kind == 'agent' ? session.role : 'admin';
    return role == 'admin' && !claim.isAdopted() && (session.kind == 'local' || session.kind == 'agent');
};

// ── running things ──────────────────────────────────────────────────────────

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

// ── shell ───────────────────────────────────────────────────────────────────

shell = function(args, s) {
    if (type(args.command) != 'string' || !length(args.command)) return { error: 'command is the shell command to run.' };
    const seconds = clamp(int(args.timeout ?? 30), 1, 120);
    auth.audit('mcp.shell', { by: s.subject, command: substr(args.command, 0, 500) });
    const r = run(sprintf('timeout %d /bin/sh -c %s', seconds, auth.shellQuote(args.command)));
    return { exitCode: r.code, output: substr(r.out, 0, MAX_TEXT), truncated: r.truncated };
};

// ── the native tools ────────────────────────────────────────────────────────

NATIVE = [
    { name: 'shell', kind: 'shell',
      description: "Run a command in the gateway's root shell (up to 120 s, 64 KB of output), audited. Staff's on an " +
                   "adopted gateway; the local admin's on one nobody has adopted.",
      inputSchema: { type: 'object', required: ['command'], properties: {
          command: { type: 'string' }, timeout: { type: 'integer', default: 30 } } },
      run: (a, s) => shell(a, s) },
];

const KIND_HINTS = {
    read: { readOnlyHint: true, destructiveHint: false, openWorldHint: false },
    write: { readOnlyHint: false, destructiveHint: false, openWorldHint: false },
    destructive: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    device: { readOnlyHint: false, destructiveHint: false, openWorldHint: true },
    shell: { readOnlyHint: false, destructiveHint: true, openWorldHint: true },
    // Not read-only even to read one: Pulzr Cloud gives a tool not marked
    // read-only to org admins alone, and a capture holds anybody's traffic.
    capture: { readOnlyHint: false, destructiveHint: false, openWorldHint: false },
};

// What the caller may call on this board.
toolList = function(session, onBoard) {
    const out = [];
    for (let t in manifest())
        if (allowed(session, t.kind) && onBoard(t.route))
            push(out, { name: t.name, description: t.description, inputSchema: t.inputSchema,
                        annotations: KIND_HINTS[t.kind] });
    for (let t in NATIVE) {
        if (t.kind == 'shell' ? !mayShell(session) : !allowed(session, t.kind)) continue;
        push(out, { name: t.name, description: t.description, inputSchema: t.inputSchema,
                    annotations: KIND_HINTS[t.kind] });
    }
    return out;
};

result = (value) => ({ content: [{ type: 'text', text: sprintf('%J', value) }], structuredContent: value,
                       isError: !!(type(value) == 'object' && value.error) });
failure = (message) => ({ content: [{ type: 'text', text: message }], isError: true });

// ctx: {env, session, token, routes, onBoard}
callTool = function(params, ctx) {
    const name = params?.name, args = type(params?.arguments) == 'object' ? params.arguments : {};
    for (let t in NATIVE) {
        if (t.name != name) continue;
        if (t.kind == 'shell' ? !mayShell(ctx.session) : !allowed(ctx.session, t.kind))
            return failure('Not for this session.');
        return result(t.run(args, ctx.session));
    }
    for (let t in manifest()) {
        if (t.name != name) continue;
        if (!allowed(ctx.session, t.kind)) return failure('Not for this session.');
        if (!ctx.onBoard(t.route)) return failure('Not on this board.');
        const parts = split(t.route, ' ');
        const method = parts[0], path = parts[length(parts) - 1];
        // The route table pads its methods to four characters.
        const handler = ctx.routes[sprintf('%-4s %s', method, path)];
        if (!handler) return failure('This firmware has no such route.');
        const env = {};
        for (let k in ctx.env) env[k] = ctx.env[k];
        env.REQUEST_METHOD = method;
        env.QUERY_STRING = type(args.query) == 'string' ? args.query : '';
        env.PATH_INFO = substr(path, 4);
        const body = {};
        for (let k in args) if (k != 'query') body[k] = args[k];
        const r = handler(env, body, ctx.session, ctx.token);
        let value;
        try { value = json(r.body ?? 'null'); } catch (e) { value = { text: r.body }; }
        if (r.status >= 400 && type(value) == 'object' && !value.error) value.error = sprintf('HTTP %d', r.status);
        return result(value);
    }
    return failure('No such tool: ' + name);
};

skills = function() {
    const out = [];
    for (let f in (lsdir(SKILLS_DIR) ?? []))
        if (match(f, /^[a-z0-9-]+\.md$/))
            push(out, { uri: 'pulzros://skills/' + substr(f, 0, -3), name: substr(f, 0, -3), mimeType: 'text/markdown' });
    return out;
};

// One JSON-RPC message; null for a notification, which has no answer.
handle = function(msg, ctx) {
    if (type(msg) != 'object' || msg.jsonrpc != '2.0' || type(msg.method) != 'string')
        return { jsonrpc: '2.0', id: null, error: { code: -32600, message: 'Not a JSON-RPC 2.0 request.' } };
    if (!('id' in msg)) return null;
    const ok = (value) => ({ jsonrpc: '2.0', id: msg.id, result: value });
    switch (msg.method) {
    case 'initialize':
        return ok({ protocolVersion: msg.params?.protocolVersion ?? PROTOCOL,
                    capabilities: { tools: { listChanged: false }, resources: { listChanged: false } },
                    serverInfo: { name: 'pulzros', title: 'PulzrOS gateway', version: trim(readfile('/etc/pulzr/version') ?? '') || 'unknown' },
                    instructions: 'A PulzrOS gateway. Read the pulzros://skills/device-onboarding resource before ' +
                                  'working with a device on its LAN. Network changes wait to be confirmed: call ' +
                                  'confirm_change once the gateway is still reachable, or they are undone.' });
    case 'ping':
        return ok({});
    case 'tools/list':
        return ok({ tools: toolList(ctx.session, ctx.onBoard) });
    case 'tools/call':
        return ok(callTool(msg.params, ctx));
    case 'resources/list':
        return ok({ resources: skills() });
    case 'resources/read': {
        const m = match(msg.params?.uri ?? '', /^pulzros:\/\/skills\/([a-z0-9-]+)$/);
        const text = m ? readfile(SKILLS_DIR + '/' + m[1] + '.md') : null;
        if (!text) return { jsonrpc: '2.0', id: msg.id, error: { code: -32002, message: 'No such resource.' } };
        return ok({ contents: [{ uri: msg.params.uri, mimeType: 'text/markdown', text: text }] });
    }
    case 'prompts/list':
        return ok({ prompts: [] });
    default:
        return { jsonrpc: '2.0', id: msg.id, error: { code: -32601, message: 'No such method: ' + msg.method } };
    }
};

return { handle, tokenSession, createToken, listTokens, revokeToken, toolList, mayShell };
