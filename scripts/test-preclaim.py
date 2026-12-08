#!/usr/bin/env python3
"""Self-check for scripts/preclaim against a mock gateway console, Pulzar and
Keycloak, all on one local HTTP server. Run: python3 scripts/test-preclaim.py"""

import io
import json
import os
import sys
import threading
from contextlib import redirect_stdout
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from importlib.machinery import SourceFileLoader
from pathlib import Path

CLAIM, EUI, PREFIX = 'ABCD-EFGH-JKMN', '0123456789abcdef', 'a' * 24
PASSWORD = 'label-password-1234'


class World:
    def reset(self, *, online=False, adoption='unadopted', pulzar_eui=EUI):
        self.calls, self.online, self.adoption, self.pulzar_eui = [], online, adoption, pulzar_eui
        self.token_polls = 0
        self.claim_state = 'pending'
        self.seen = None
        self.not_admin = False


W = World()


class Mock(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def reply(self, status, body, headers=()):
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header('Content-Type', 'application/json')
        for k, v in headers:
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(data)

    def handle_any(self):
        path = self.path
        raw = self.rfile.read(int(self.headers.get('Content-Length') or 0)).decode()
        body = json.loads(raw) if raw.startswith('{') else raw
        W.calls.append((self.command, path, body, dict(self.headers)))
        route = f'{self.command} {path}'
        authed = self.headers.get('Authorization') == 'Bearer tok'
        # ── console ──
        if route == 'GET /console/api/health':
            return self.reply(200, {'ok': True})
        if route == 'POST /console/api/auth/login':
            if body == {'username': 'pulzr', 'password': PASSWORD}:
                return self.reply(200, {'csrf': 'c1'}, [('Set-Cookie', 'pulzr_session=s1; Path=/')])
            return self.reply(401, {'error': 'Incorrect username or password.'})
        if route == 'GET /console/api/claim/status':
            if 'pulzr_session=s1' not in (self.headers.get('Cookie') or ''):
                return self.reply(401, {'error': 'Sign in.'})
            url = (f'https://app.pulzr.net/adopt#{CLAIM}' if W.online
                   else f'https://app.pulzr.net/adopt#o1.{CLAIM}.{EUI}.{PREFIX}.rpi4')
            return self.reply(200, {'claimId': CLAIM, 'adoption': W.adoption, 'online': W.online,
                                    'url': url, 'gatewayEui': EUI, 'board': 'rpi4',
                                    'hostname': 'pulzr-1234', 'org': 'other' if W.adoption != 'unadopted' else None})
        if route == 'POST /console/api/claim/apply':
            inner = json.loads(body['bundle'])
            ok = inner == {'bundle': 'B', 'signature': 'S'} and self.headers.get('X-Pulzr-Csrf') == 'c1'
            return self.reply(200 if ok else 400, {'ok': True} if ok else {'error': 'rejected'})
        if route == 'POST /console/api/auth/logout':
            return self.reply(200, {})
        # ── Keycloak ──
        if route == 'POST /kc/realms/admin/protocol/openid-connect/auth/device':
            return self.reply(200, {'device_code': 'd', 'user_code': 'WXYZ', 'interval': 0,
                                    'verification_uri': 'https://auth.example/device'})
        if route == 'POST /kc/realms/admin/protocol/openid-connect/token':
            W.token_polls += 1
            if W.token_polls == 1:
                return self.reply(400, {'error': 'authorization_pending'})
            return self.reply(200, {'access_token': 'tok'})
        # ── Pulzar ──
        if not authed or self.headers.get('X-Active-Org') not in ('yc-demo', 'mine'):
            return self.reply(401, {'error': 'unauthenticated'})
        if route == 'POST /api/v1/gateway-ops/claim/from-scan':
            return self.reply(200, {'claimId': CLAIM, 'state': 'pending'})
        if route == f'GET /api/v1/gateway-ops/claim/{CLAIM}':
            return self.reply(200, {'claimId': CLAIM, 'eui': W.pulzar_eui, 'state': W.claim_state})
        if route == f'POST /api/v1/gateway-ops/claim/{CLAIM}/adopt':
            W.claim_state = 'adopted'
            if self.headers.get('X-Active-Org') == 'yc-demo' and W.not_admin:
                return self.reply(403, {'error': 'Organization admin role required'})
            out = {'needsOfflineBundle': not W.online}
            if body.get('toOrg'):
                out['transfer'] = {'status': 'offered', 'to': {'alias': body['toOrg']}}
            return self.reply(200, out)
        if route == f'POST /api/v1/gateway-ops/claim/{CLAIM}/bundle':
            return self.reply(200, {'bundle': 'B', 'signature': 'S'})
        if route == f'PUT /api/v1/gateways/{EUI}':
            return self.reply(200, {})
        if route == 'GET /api/v1/gateways':
            # Online on the second look, so the wait loop runs once.
            row = {'gatewayId': EUI, 'lastSeenAt': W.seen}
            W.seen = 'Mon, 07 Dec 2099 00:00:00 GMT'
            return self.reply(200, {'result': [row]})
        return self.reply(404, {'error': f'mock has no {route}'})

    do_GET = do_POST = do_PUT = handle_any


server = ThreadingHTTPServer(('127.0.0.1', 0), Mock)
threading.Thread(target=server.serve_forever, daemon=True).start()
base = f'http://127.0.0.1:{server.server_port}'
os.environ.update(PULZR_URL=base, KEYCLOAK_URL=f'{base}/kc', PRECLAIM_CONSOLE=f'{base}/console')

preclaim = SourceFileLoader('preclaim', str(Path(__file__).with_name('preclaim'))).load_module()
preclaim.getpass.getpass = lambda prompt='': PASSWORD
preclaim.webbrowser.open = lambda url: None

failures = 0


def check(what, got, want):
    global failures
    ok = got == want
    failures += not ok
    print(f"{'ok  ' if ok else 'FAIL'} {what}" + ('' if ok else f': got {got!r}, want {want!r}'))


def run(*argv, answer='y'):
    preclaim.input = lambda prompt='': answer
    out = io.StringIO()
    with redirect_stdout(out):
        code = preclaim.main(['--org', 'yc-demo', '--poll', '0', '--wait', '1', *argv])
    return code, out.getvalue()


def routes():
    return [f'{m} {p}' for m, p, _, _ in W.calls if not p.startswith('/kc/')]


# An offline gateway: from-scan, adopt, bundle over the cable, location.
W.reset(online=False)
code, out = run('--name', 'Bench Pi 4', '--location', '34.02,-118.28')
check('offline: exits 0', code, 0)
check('offline: calls in order', routes(), [
    'GET /console/api/health', 'POST /console/api/auth/login', 'GET /console/api/claim/status',
    'POST /api/v1/gateway-ops/claim/from-scan', f'GET /api/v1/gateway-ops/claim/{CLAIM}',
    f'POST /api/v1/gateway-ops/claim/{CLAIM}/adopt', f'POST /api/v1/gateway-ops/claim/{CLAIM}/bundle',
    'POST /console/api/claim/apply', 'POST /console/api/auth/logout', f'PUT /api/v1/gateways/{EUI}'])
calls = {f'{m} {p}': b for m, p, b, _ in W.calls}
check('offline: from-scan carries the QR fields', calls['POST /api/v1/gateway-ops/claim/from-scan'],
      {'claimId': CLAIM, 'eui': EUI, 'commitmentPrefix': PREFIX, 'board': 'rpi4'})
check('offline: adopt carries the name', calls[f'POST /api/v1/gateway-ops/claim/{CLAIM}/adopt'],
      {'name': 'Bench Pi 4'})
check('offline: location', calls[f'PUT /api/v1/gateways/{EUI}'], {'latitude': 34.02, 'longitude': -118.28})
check('offline: the claim code is never printed', CLAIM in out, False)
check('offline: the token is never printed', 'tok' in out.replace('token', ''), False)
check('offline: prints the gateway page', f'{base}/gateways?gateway={EUI}' in out, True)

# An online gateway: no from-scan, no bundle; waits until Pulzar sees it.
W.reset(online=True)
code, out = run()
check('online: exits 0', code, 0)
check('online: no from-scan, no bundle',
      [r for r in routes() if 'from-scan' in r or 'bundle' in r or 'apply' in r], [])
check('online: polled Pulzar until online', routes().count('GET /api/v1/gateways'), 2)

# Already adopted: stops before Pulzar is asked anything.
W.reset(adoption='adopted')
code, _ = run()
check('adopted: exits 1', code, 1)
check('adopted: no Pulzar call', [r for r in routes() if r.startswith(('POST /api', 'GET /api', 'PUT'))], [])

# Declined at the prompt: nothing claimed.
W.reset()
code, _ = run(answer='n')
check('declined: exits 1', code, 1)
check('declined: no adopt', any('adopt' in r for r in routes()), False)
check('declined: signed out of the console', routes()[-1], 'POST /console/api/auth/logout')

# Pulzar holds the claim for a different EUI: stop before adopting.
W.reset(pulzar_eui='ffffffffffffffff')
code, _ = run('--yes')
check('mismatch: exits 1', code, 1)
check('mismatch: no adopt', any(r.endswith('/adopt') for r in routes()), False)

# Not an admin of the target org: the server refuses, and the error says --via.
W.reset(online=True)
W.not_admin = True
code, _ = run('--yes')
check('not admin: exits 1', code, 1)

# --via: claimed into the person's own org and offered to the target.
W.reset(online=True)
code, out = run('--via', 'mine')
adopt = [(b, h) for m, p, b, h in W.calls if p.endswith('/adopt')]
check('via: exits 0', code, 0)
check('via: adopt is made in the own org, for the target',
      (adopt[0][1].get('X-Active-Org'), adopt[0][0].get('toOrg')), ('mine', 'yc-demo'))
check('via: says it waits on the target org', 'Offered to yc-demo' in out, True)

server.shutdown()
sys.exit(1 if failures else 0)
