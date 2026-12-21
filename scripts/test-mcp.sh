#!/usr/bin/env bash
#
# The gateway's MCP server (lib/mcp.uc) against stand-in routes, a stand-in
# pulzr-edge-ip and a scratch directory:
#
#   UCODE=/path/to/ucode scripts/test-mcp.sh
#
# What this guards: an agent token reaching more than its role (a read token
# changing something, an operate token getting a root shell), a route tool
# not running its route's handler with the caller's session, a token kept or
# answered in a form that would let it be read back, a device request going
# anywhere but through pulzr-edge-ip, the shell offered on an adopted gateway,
# and the JSON-RPC answers an MCP client relies on.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
UCODE="${UCODE:-ucode}"
command -v "${UCODE}" >/dev/null 2>&1 || { echo "ucode not found; set UCODE=/path/to/ucode" >&2; exit 2; }
command -v jq >/dev/null 2>&1 || { echo "jq not found" >&2; exit 2; }
MODULES="$(dirname "$(command -v "${UCODE}")")/*.so"
CONSOLE="${ROOT}/feed/pulzr-console/files/usr/share/pulzr/console"

T="$(mktemp -d)"
trap 'rm -rf "${T}"' EXIT
export T UCI_JSON="${T}/uci.json"
echo '{}' > "${T}/uci.json"
mkdir -p "${T}/lib" "${T}/etc/console" "${T}/run" "${T}/bin" "${T}/fixture" "${T}/skills"

# digest's sha256 from the shell: CI's ucode is built without the module.
cat > "${T}/fixture/digest.uc" <<'EOF'
let fs = require('fs');
function sha256(s) {
    let tmp = getenv('T') + '/sha-input';
    let f = fs.open(tmp, 'w'); f.write(s); f.close();
    let p = fs.popen('(sha256sum 2>/dev/null || shasum -a 256) < ' + tmp, 'r');
    let out = p.read('all'); p.close();
    fs.unlink(tmp);
    return substr(out, 0, 64);
}
return { sha256 };
EOF

# pulzr-edge-ip's one-shot request: port 80 answers HTTP, port 22 a banner,
# anything else is refused, as the LAN fence and a closed port would be.
cat > "${T}/bin/pulzr-edge-ip" <<'STUB'
#!/bin/sh
params="$(cat)"
echo "pulzr-edge-ip $* ${params}" >> "${T}/events"
op="$4"
port="$(echo "${params}" | jq -r '.port // 80')"
case "${op}:${port}" in
    ip.http:80) echo '{"ok":true,"answer":{"status":200,"headers":{"content-type":"text/html"},"body":"<title>Plug</title>"}}' ;;
    ip.tcp:22) printf '{"ok":true,"answer":{"b64":"%s"}}\n' "$(printf 'SSH-2.0-dropbear' | base64)" ;;
    ip.tcp:80) echo '{"ok":true,"answer":{"b64":""}}' ;;
    *) echo '{"ok":false,"status":"failed","reason":"undeliverable","error":"refused"}' ;;
esac
STUB
chmod +x "${T}/bin/pulzr-edge-ip"
touch "${T}/ip.toml"
printf '# Onboarding\n' > "${T}/skills/device-onboarding.md"

for f in "${CONSOLE}"/lib/*.uc; do
    sed -e "s#/usr/share/pulzr/console/lib/#${T}/lib/#g" \
        -e "s#/usr/share/pulzr/console/mcp-tools.json#${CONSOLE}/mcp-tools.json#g" \
        -e "s#/usr/share/pulzr/console/skills#${T}/skills#g" \
        -e "s#/etc/pulzr/console#${T}/etc/console#g" \
        -e "s#/etc/pulzr/#${T}/etc/#g" \
        -e "s#/var/run/pulzr-edge/ip.toml#${T}/ip.toml#g" \
        -e "s#/var/run/#${T}/run/#g" \
        -e "s#/usr/sbin/pulzr-edge-ip#${T}/bin/pulzr-edge-ip#g" \
        -e "s#/usr/sbin/tcpdump#${T}/bin/tcpdump#g" \
        -e "s#/usr/bin/tcpdump#${T}/bin/tcpdump#g" \
        -e "s#/tmp/pulzr-capture#${T}/capture#g" \
        -e "s#/tmp/pulzr-mcp-#${T}/mcp-#g" \
        -e "s#/usr/bin/logger#/usr/bin/true#g" \
        "${f}" > "${T}/lib/$(basename "${f}")"
done

# One JSON-RPC message per run, as `session`, against two stand-in routes.
cat > "${T}/drive.uc" <<EOF
let mcp = loadfile('${T}/lib/mcp.uc', { raw_mode: true })();
let devtools = loadfile('${T}/lib/devtools.uc', { raw_mode: true })();
let capture = loadfile('${T}/lib/capture.uc', { raw_mode: true })();
let call = json(ARGV[0]);
// As api/index.uc answers them.
let answer = (r) => ({ status: r.error ? 400 : 200, body: sprintf('%J', r) });
let routes = {
    'GET  /api/system/summary': (env, req, s) => ({ status: 200, body: '{"model":"bench"}' }),
    'POST /api/lan/reserve': (env, req, s) => ({ status: 200, body: sprintf('%J', { got: req, by: s.subject }) }),
    'POST /api/lan/request': (env, req, s) => answer(devtools.deviceRequest(req.op, req.params)),
    'POST /api/lan/page': (env, req, s) => answer(devtools.fetchPage(req)),
    'POST /api/lan/ports': (env, req, s) => answer(devtools.scanPorts(req)),
    'POST /api/capture/start': (env, req, s) => answer(capture.start(req, s)),
};
let session = call.session;
if (call.bearer) session = mcp.tokenSession(call.bearer);
if (call.make) { print(sprintf('%J', mcp.createToken(call.make, { subject: 'admin' }))); exit(0); }
if (call.revoke) { print(sprintf('%J', mcp.revokeToken({ id: call.revoke }, { subject: 'admin' }))); exit(0); }
if (!session) { print('null'); exit(0); }
let out = mcp.handle(call.msg, { env: {}, session: session, token: null, routes: routes, onBoard: (r) => true });
print(sprintf('%J', out));
EOF
run() { "${UCODE}" -R -L "${T}/fixture/*.uc" -L "${ROOT}/scripts/router-fixture/*.uc" -L "${MODULES}" "${T}/drive.uc" "$1"; }

fail=0
check() {
    local what="$1" expected="$2" actual="$3"
    if [ "${actual}" = "${expected}" ]; then
        echo "ok   ${what}"
    else
        echo "FAIL ${what}"
        echo "     expected: ${expected}"
        echo "     actual:   ${actual}"
        fail=1
    fi
}
ADMIN='{"subject":"admin","kind":"local","shell":false}'
rpc() {
    local params="${3:-}"
    [ -n "${params}" ] || params='{}'
    printf '{"session":%s,"msg":{"jsonrpc":"2.0","id":1,"method":"%s","params":%s}}' "$1" "$2" "${params}"
}
names() { run "$(rpc "$1" tools/list)" | jq -r '[.result.tools[].name] | sort | join(",")'; }
has() { case ",$1," in *",$2,"*) echo yes ;; *) echo no ;; esac; }

out="$(run "$(rpc "${ADMIN}" initialize '{"protocolVersion":"2025-06-18"}')")"
check 'initialize names the server' 'pulzros 2025-06-18' "$(echo "${out}" | jq -r '.result.serverInfo.name + " " + .result.protocolVersion')"

all="$(names "${ADMIN}")"
check 'a console session has the route tools' yes "$(has "${all}" reserve_lan_address)"
check 'and the device tools' 'yes yes yes' "$(has "${all}" device_request) $(has "${all}" capture_start) $(has "${all}" fetch_device_page)"
check 'and the shell on a gateway nobody adopted' yes "$(has "${all}" shell)"
check 'no tool for minting tokens or signing in' 'no no' "$(has "${all}" agent_tokens) $(has "${all}" login)"

out="$(run "$(rpc "${ADMIN}" tools/call '{"name":"system_summary"}')")"
check 'a route tool runs its handler' bench "$(echo "${out}" | jq -r '.result.structuredContent.model')"
out="$(run "$(rpc "${ADMIN}" tools/call '{"name":"reserve_lan_address","arguments":{"mac":"aa:bb:cc:dd:ee:ff","ip":"192.168.64.20"}}')")"
check 'with the arguments as its request and the caller as its session' '192.168.64.20 admin' \
      "$(echo "${out}" | jq -r '.result.structuredContent | .got.ip + " " + .by')"

# Tokens: shown once, kept as a hash, read and operate kept to their role.
made="$(run '{"make":{"name":"bench agent","role":"read"}}')"
read_token="$(echo "${made}" | jq -r .token)"
check 'a token is pzg_ and 48 hex' yes "$(echo "${read_token}" | grep -Eq '^pzg_[0-9a-f]{48}$' && echo yes || echo no)"
check 'and is not kept as itself' no "$(grep -q "${read_token}" "${T}/etc/console/agent-tokens.json" && echo yes || echo no)"
ro="$(run "{\"bearer\":\"${read_token}\",\"msg\":{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/list\"}}" | jq -r '[.result.tools[].name] | join(",")')"
check 'a read token lists read tools only' 'yes no no no' \
      "$(has "${ro}" system_summary) $(has "${ro}" reserve_lan_address) $(has "${ro}" device_request) $(has "${ro}" shell)"
out="$(run "{\"bearer\":\"${read_token}\",\"msg\":{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"reserve_lan_address\",\"arguments\":{}}}}")"
check 'and cannot call a write one' 'true Not for this session.' "$(echo "${out}" | jq -r '"\(.result.isError) \(.result.content[0].text)"')"
check 'a wrong token is nobody' null "$(run '{"bearer":"pzg_000000000000000000000000000000000000000000000000","msg":{}}')"
op_token="$(run '{"make":{"name":"op","role":"operate"}}' | jq -r .token)"
op="$(run "{\"bearer\":\"${op_token}\",\"msg\":{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/list\"}}" | jq -r '[.result.tools[].name] | join(",")')"
check 'an operate token changes things and works with devices, no shell, nothing destructive' 'yes yes no no' \
      "$(has "${op}" reserve_lan_address) $(has "${op}" device_request) $(has "${op}" shell) $(has "${op}" reboot)"
check 'and no capture, which reads anybody'"'"'s traffic' 'no no' "$(has "${op}" capture_start) $(has "${op}" capture_read)"
check 'a role is read, operate or admin' 'The role is read, operate or admin.' "$(run '{"make":{"name":"x","role":"root"}}' | jq -r .error)"
id="$(jq -r '.[0].id' "${T}/etc/console/agent-tokens.json")"
run "$(jq -cn --arg id "${id}" '{revoke: $id}')" >/dev/null
check 'a revoked token is nobody' null "$(run "$(jq -cn --arg t "${read_token}" '{bearer: $t, msg: {}}')")"

# Devices on the LAN, through pulzr-edge-ip only.
out="$(run "$(rpc "${ADMIN}" tools/call '{"name":"fetch_device_page","arguments":{"address":"192.168.64.20"}}')")"
check "a device's page as text" '200 <title>Plug</title>' "$(echo "${out}" | jq -r '.result.structuredContent | "\(.status) \(.body)"')"
check 'asked of pulzr-edge-ip' yes "$(grep -q 'ip request .*ip.http' "${T}/events" && echo yes || echo no)"
out="$(run "$(rpc "${ADMIN}" tools/call '{"name":"scan_device_ports","arguments":{"address":"192.168.64.20","ports":[22,80,6668]}}')")"
check 'open ports, with what each says first' '22:SSH-2.0-dropbear 80:' \
      "$(echo "${out}" | jq -r '[.result.structuredContent.open[] | "\(.port):\(.banner // "")"] | join(" ")')"
out="$(run "$(rpc "${ADMIN}" tools/call '{"name":"device_request","arguments":{"op":"ip.ssh","params":{}}}')")"
check 'a request is one of the three ops' 'op is ip.http, ip.tcp or ip.udp.' "$(echo "${out}" | jq -r '.result.structuredContent.error')"
out="$(run "$(rpc "${ADMIN}" tools/call '{"name":"capture_start","arguments":{"interface":"any"}}')")"
check 'a capture needs tcpdump in the image' 'tcpdump is not in this image.' "$(echo "${out}" | jq -r '.result.structuredContent.error')"

# Adopted: the shell is staff's, as the terminal's `!` is.
echo '{"pulzr":{"adoption":{".type":"adoption","state":"adopted"}}}' > "${T}/uci.json"
check 'an adopted gateway gives the local admin no shell' no "$(has "$(names "${ADMIN}")" shell)"
out="$(run "$(rpc "${ADMIN}" tools/call '{"name":"shell","arguments":{"command":"id"}}')")"
check 'and refuses the call' 'Not for this session.' "$(echo "${out}" | jq -r '.result.content[0].text')"
staff_names="$(names '{"subject":"staff","kind":"sso","shell":true}')"

# JSON-RPC itself.
check 'a notification has no answer' null "$(run '{"session":{"subject":"a","kind":"local"},"msg":{"jsonrpc":"2.0","method":"notifications/initialized"}}')"
check 'an unknown method is -32601' -32601 "$(run "$(rpc "${ADMIN}" 'frobnicate')" | jq -r .error.code)"
check 'skills are resources' 'pulzros://skills/device-onboarding' "$(run "$(rpc "${ADMIN}" resources/list)" | jq -r '.result.resources[0].uri')"
check 'and read as markdown' '# Onboarding' "$(run "$(rpc "${ADMIN}" resources/read '{"uri":"pulzros://skills/device-onboarding"}')" | jq -r '.result.contents[0].text' | head -1)"
check 'staff have the shell anywhere' yes "$(has "${staff_names}" shell)"

# system_processes shows command lines to every reader: secrets come out.
redacted() {
    "${UCODE}" -e "print(join(' ', loadfile('${CONSOLE}/lib/redact.uc', { raw_mode: true })()(json(getenv('ARGS')))))" 2>&1
}
check 'a password after -P is hidden' 'mosquitto_sub -u gw -P *** -k 60' \
    "$(ARGS='["mosquitto_sub","-u","gw","-P","hunter2","-k","60"]' redacted)"
check 'and after --password=' 'x --password=***' "$(ARGS='["x","--password=hunter2"]' redacted)"
check 'and in a URL' 'curl https://u:***@h/x' "$(ARGS='["curl","https://u:hunter2@h/x"]' redacted)"
check 'and in a JSON body' 'curl -d {"claimId":"A","secret":"***"}' \
    "$(ARGS='["curl","-d","{\"claimId\":\"A\",\"secret\":\"hunter2\"}"]' redacted)"
check 'and nothing else' 'sh -c echo hi' "$(ARGS='["sh","-c","echo hi"]' redacted)"

exit "${fail}"
