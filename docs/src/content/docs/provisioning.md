---
title: "One-touch provisioning"
description: "Installing a gateway is: power it on, sign in to its console with the password on its label, scan the code, pick the site."
---

Installing a gateway is: power it on, sign in to its console with the
password on its label, scan the code, pick the site.

## The happy path

```
  gateway                    installer's phone              Pulzr Cloud
  ───────                    ─────────────────              ───────────
  first boot
   └ mint claim identity
       claim_id   (public, goes in the QR)
       secret     (private, never leaves the device)
       commitment = sha256(secret)

  register  ──────────────────────────────────────────────▶ pending claim
  show QR   ─────────▶ scan
                       └ open /adopt#<claim_id> ──────────▶ sign in
                                                            pick organization
                                                            ▼
                                                            adopted
  poll (with secret) ────────────────────────────────────▶ verify commitment
       ◀──────────────────────────────────── bundle: MQTT, anchor
   └ adopt itself, disable local login, enroll its WireGuard key
```

Steps 1–3 take about fifteen seconds. The gateway polls every 5s for the first
two minutes, so the console turns green while the installer is still holding
the phone.

## Adding it by its button

A RAK or an Opal has no screen, and its code is behind a sign-in whose first
password only root can read. So it can be added without either: open **Add by
Button** in Pulzr Cloud, press the gateway's reset button once, and it is there
to add.

- One short press of an unadopted gateway's button makes `pulzr-claim press`
  poll with `"pressed": true`. The claim's secret proves which gateway it is.
- The lights flash once a second for five seconds when the manager took it, and
  fast for six when it did not answer. An adopted gateway shows its status, as
  it always has.
- The manager shows it only to somebody who was already waiting, on the same
  internet connection or with the end of its MAC typed in, and to nobody when
  two organizations wait for the same one. That is Wi-Fi's push button rule
  (WPS), and what makes a press on a shared network safe.
- The gateway then polls every five seconds for two minutes, so it is adopted
  while they are still standing there.

A manager that does not know presses ignores the field, and the press shows the
gateway's status.

## The two secrets

| | Where it lives | What knowing it gets you |
|---|---|---|
| `claim_id` | in the QR, behind the console's sign-in and on the gateway's own ports | the ability to *claim* the gateway into any organization one runs |
| `secret` | only on the gateway | the ability to *be* the gateway and collect its credentials |

Whoever holds the claim code can adopt the gateway, which makes it a key, so
it is shown only to somebody who has shown they hold the gateway: a session
(the label's password, on an unadopted gateway) or the serial, HDMI and USB
consoles. It used to be open to anybody on the site's network, and a new
gateway on a shared network was anybody's to take. The secret is what keeps
the claim from being enough to *be* the gateway: its broker credentials and
tunnel key both need the preimage of the commitment, and the commitment is
all Pulzr Cloud ever stores.

A gateway's EUI is random (`10-pulzr-identity`), not its MAC's: Pulzr Cloud
takes a claim for any EUI from anyone, and an EUI read off a label or a
network could have a stranger's claim adopted for it first. One from before
0.4 keeps the EUI it has.

## When the gateway has no internet

Common: a basement, a customer network that will not route yet, a unit
configured on a bench before it is installed.

The QR carries the gateway's identity inline instead of just a claim id:

```
https://app.pulzr.net/adopt#o1.<claim_id>.<eui>.<commitment[:24]>.<board>
```

Pulzr Cloud builds the pending claim from the scan alone. From there:

- **If the gateway later gets an uplink**, it polls, presents the full secret,
  the stored 24-character prefix is checked and upgraded to the full
  commitment, and adoption finishes on its own. Nothing else is needed.

- **If it never will**, Pulzr Cloud produces a *signed adoption bundle* the
  installer pastes into the gateway's own console. The gateway verifies it
  against the fleet public key baked into the image at build time.

That baked-in key is what makes offline adoption safe rather than just
possible. Without a trust anchor on an un-adopted gateway, any bundle a
stranger pasted in would be as good as ours — meaning anyone on the gateway's
LAN could adopt it into their own fleet. See `install_fleet_key` in
`build.sh`; an image built without it warns loudly and can only be adopted
online.

## The manager a bundle names

An image answers to one manager, Pulzr Cloud unless it was built otherwise
(`PULZR_NET_URL`), and trusts that manager's keys: the SSH user CA, the fleet
keys in root's `authorized_keys`, and any console certificate it is handed.
A gateway flashed from a public image and adopted into another operator's
manager would still open to Pulzr's certificates, so a bundle may name its
own:

```json
"manager": {
  "url": "https://manager.example.net",
  "sshUserCAs": ["ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAI… ops-ca-2027"],
  "fleetKeys": ["ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAI… ops-fleet"],
  "consoleCa": "<base64 DER certificate>"
}
```

| Field | | Written to | Replaces |
|---|---|---|---|
| `url` | required, `https://` | `pulzr.manager.url` | `PULZR_NET_URL`: every call to the manager, the console's links, the backhaul probe, the LAN's `pulzr_dst` names |
| `sshUserCAs` | `ssh-ed25519` lines | `pulzr.manager.ssh_ca` | the image's CA (`pulzr-ssh-setup`) |
| `fleetKeys` | `ssh-ed25519`, `ssh-rsa` (3072 bits or more) or `ecdsa-sha2-nistp256` lines | `pulzr.manager.fleet_key` | the image's fleet keys (`pulzr-fleet-keys`) |
| `consoleCa` | optional | `pulzr.manager.console_ca` | nothing: a console certificate is installed only if this CA issued it |
| `tlsCa` | optional | `pulzr.manager.tls_ca` | the public CAs, for this manager's HTTPS |

A missing or empty list is none, not the image's. A bad field refuses the
whole adoption, and nothing is written. Both take effect at once: adoption
recomposes `authorized_keys` and rewrites sshd's CA, restarting it.
`pulzr.edge.firmware_hosts`, unset, becomes `fw.<the manager's host>`, and
the LAN's `pulzr_dst` set takes the manager's domain.

A bundle without `manager` leaves `pulzr.manager` as it is. Pulzr Cloud sends
none, so its gateways behave as they always have; a gateway given a manager
keeps it across re-adoptions by that manager and across `pulzr-adopt
--release`, and every such bundle must carry `recoveryPublicKey`. A factory
reset returns it to the image's.

### Sent there by the image's manager

An organization that runs its own manager can say so to the one the image names.
A gateway claimed there, by any of the ways above, is then not adopted but told
where to go, as the answer to its poll or its code:

```json
{"state": "redirect", "manager": {"url": "https://manager.example.net", "tlsCa": "…"}, "code": "WXYZ-2345-ABCD"}
```

`manager` is the object above, through the same checks. The gateway trusts that
manager's keys and no longer the image's, mints a new claim there and spends
`code` on it, so nobody has to touch it. With no code the new claim waits to be
scanned.

- `tlsCa`, a base64 DER certificate, is the CA that signs the manager's HTTPS
  certificate. The gateway then trusts no other CA for it, the public ones
  included. It is in `pulzr.manager.tls_ca`.
- Only while unadopted, only from the manager the image was built to trust, and
  once: a manager named by a redirect, a seed or a person cannot redirect again.
- A factory reset brings the gateway back to the image's manager, which can send
  it on again.
- The gateway says it can follow with `"features": ["redirect"]` when it
  registers.

### Before the claim

A gateway flashed from the public image claims at the image's manager. To
claim at another, whoever holds it before the claim pastes that manager's
settings, the same `manager` object, into **Use Another Manager** on the
claim page, or runs it through a shell:

```
pulzr-claim manager set manager.json     # or - for stdin
pulzr-claim manager                      # {"url":"…","named":true}
pulzr-claim manager clear                # the image's again
```

Only while unadopted, through the same checks, all or nothing. The keys it
names are trusted at once and the image's are not, the image's recovery key
included: an offline bundle Pulzr signed no longer adopts it. The claim is
minted again for the new manager, and its bundle has to carry the manager's
`recoveryPublicKey`, as every bundle to a gateway with a manager does. Whoever
holds a gateway before its claim already decides whose it becomes; this is
the same person saying where.

## After a factory reset

A reset makes a new EUI and a new claim, and the gateway waits to be added like
a new one. Its hardware serial, which it sends when it registers its claim, is
what says it is not:

- Pulzr Cloud lets nobody but the organization that holds it add it, until they
  remove or transfer it.
- Added again by them, it is the gateway it was. The bundle names the EUI it has
  and, in `restore.eui`, the one it had. It takes that back and restarts once,
  so its page, its history and its LNS record carry on.

A gateway says it can do this with `"features": ["restore"]` when it registers.
Two units can carry one serial, so a manager offers it only when the gateway of
the old EUI has gone quiet.

## When the claim is revoked

Pulzr Cloud revokes every claim a gateway was adopted with when it is
released, or adopted again by code. A transfer to another organization does
not: the claim is the gateway's identity, and the previous owner has no root
to have read the secret with. From then on its reports and tunnel enrolments
are answered 404 `No such gateway.`.

The gateway stays adopted. It keeps forwarding and keeps its tunnel, and after
two such answers a minute apart it mints a second claim beside the first and
registers it. That code is shown where the first one was — a banner after
sign-in, the physical consoles, the status LED at 1Hz — and polled from the report loop: every 30s for fifteen minutes, 5m to an
hour, then hourly, counted from when it was minted. Only the organization that
owns the gateway can adopt it. When it does, the new claim replaces the old
one, the bundle is installed as at first adoption (a new broker password), and
the gateway enrols again, which moves the tunnel to the new owner's hub.

One waiting claim at a time. It is registered once; if Pulzr Cloud later says
it has never heard of it, it is registered again under the same code, and if
Pulzr Cloud refuses it outright, a new one replaces it. A report that is
accepted again drops it.

`pulzr-claim reclaiming` says whether one is waiting; `pulzr-claim status`
shows it, with `state` `reclaiming`.

## Where the code appears

- **The web console**, after sign-in: on an unadopted gateway, the label's
  password. The onboarding screen is what opens.
- **The terminal console**: before sign-in on the serial, HDMI and USB ports,
  which are physical access; after it over `ssh pulzr@`.
- **A root shell's login banner.** `/etc/profile.d/99-pulzr-claim.sh` renders
  the QR as ANSI half-blocks. It prints nothing once the gateway is adopted.
- **An SPI/I²C OLED**, eventually. `pulzr-claim qr` already emits the payload
  on its own, so a display driver is a consumer of that and needs no changes
  here.

## Why the provisioning endpoints are unauthenticated

Three routes answer without a session, and each carries its reasoning at the
route:

| Route | What stands in for auth |
|---|---|
| `POST /claim/register` | nothing, and it grants nothing — it creates a pending row and echoes back the id the caller already sent |
| `POST /claim/poll` | the claim secret, whose hash was registered above |
| `POST /adopt` | a single-use adoption code minted by a net-admin, spent on a claim the caller proves with its secret (`{code, eui, claimId, secret, name?, labels?}`); the answer is the bundle `claim/poll` gives |

On the device side, only `POST /api/claim/apply` is open: an offline bundle is
Pulzr Cloud's signature over this gateway's EUI, which nobody gets without
having adopted it. The rest of `/api/claim/*` needs a session, and every claim
route **stops answering the moment the gateway is adopted** (`PROVISIONING_ONLY`
in `api/index.uc`).

## Claim lifetime

- Claims expire after 90 days. A gateway that sat in a warehouse for a year
  should not still be adoptable by whoever finds the box.
- One live unadopted claim per EUI, enforced by a partial unique index. A
  reflashed gateway registers a new claim and the old one is deleted — its
  secret went with the overlay, and leaving it would be a second live door.
- The poll backs off: 5s for two minutes, 30s to fifteen, 5m to an hour, then
  hourly. The first window is sized for a human standing there; the last is
  sized for a SIM's data allowance, so it applies only on cellular: with the
  wired port or a WiFi uplink up, the poll stays at 30s for as long as the
  gateway is unadopted, and an adoption is picked up within half a minute
  however long after power-on it happens.
