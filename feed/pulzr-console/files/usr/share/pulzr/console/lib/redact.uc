// A process's arguments with what would let someone in taken out, for the
// process list (GET /api/system/processes, MCP system_processes), which
// anyone who may read the gateway sees. Pulzr's own scripts keep secrets off
// command lines; this is for what they missed and for anything else running.

// A flag whose next argument is a secret. -P is mosquitto's password; -k and
// -p are not secrets (keepalive, port) and are left alone.
const FLAG = /^(-P|--pw|--pass|--password|--passwd|--secret|--token|--psk|--api-key|--auth|--key-password)$/;
const INLINE = /^(--pw|--pass|--password|--passwd|--secret|--token|--psk|--api-key|--auth|--key-password)=/;
const HIDDEN = '***';

return function(args) {
    let out = [], next = false;
    for (let a in args) {
        if (next) { push(out, HIDDEN); next = false; continue; }
        if (match(a, FLAG)) { push(out, a); next = true; continue; }
        let m = match(a, INLINE);
        if (m) { push(out, m[0] + HIDDEN); continue; }
        // user:password@ in a URL, and a JSON body's secret, password or token.
        a = replace(a, /(:\/\/[^\/:@\s]*:)[^@\s\/]+@/g, '$1' + HIDDEN + '@');
        a = replace(a, /("(secret|password|passwd|token|psk|key)"\s*:\s*")[^"]*"/gi, '$1' + HIDDEN + '"');
        push(out, a);
    }
    return out;
};
