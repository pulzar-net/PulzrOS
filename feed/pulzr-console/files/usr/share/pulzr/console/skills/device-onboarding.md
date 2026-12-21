---
name: device-onboarding
description: Bring a device on this gateway's LAN into Pulzr - find it, learn how it is driven from its web UI, its open ports and its traffic, and write, test and publish its codec. Use when someone plugs in a smart plug, light, camera or controller and wants it supported.
---

# Onboarding a device on the LAN

A device that speaks its own protocol over IP is driven by a **codec**: a
package of `device.json`, `commands.json` and `decoder.js` that turns each
command into requests the gateway makes to the device (`ip.http`, `ip.tcp`,
`ip.udp`). Nothing device-specific runs on the gateway. Everything below is
done through this gateway's tools; nothing needs a tool of its own.

## 1. Find it

`lan` lists every device on the LAN: MAC, address, hostname, vendor (from its
MAC), traffic. The new one is usually the newest, or the one whose vendor
matches. Keep it on one address with `reserve_lan_address` before going on,
so its codec keeps finding it.

## 2. Ask the community first

On Pulzr (its MCP), `community_codecs` with the vendor or kind. A listed codec
is added with `add_community_codec` and needs none of the rest. A library may
cover the vendor even when no type covers the model (pulzr-tuya's modules for
plugs and lights): then the codec is a few lines that require its modules.

## 3. Learn how it is driven

- `scan_device_ports`: what it listens on, and what each port says first. A
  web UI (80, 8080), RTSP (554), MQTT (1883), Tuya's local protocol (6668),
  ONVIF, a vendor port.
- `fetch_device_page`: its web UI and the scripts and JSON endpoints that UI
  calls. The UI's own requests are usually the API.
- `capture_start` on the port it is plugged into (`capture_interfaces` names
  them) with a filter for its address (`host 192.168.64.20`), then have the
  person use the vendor's app or the device's button, then `capture_stop` and
  `capture_read` (view: packets, hex: true for the bytes). What the app sends
  is what the codec must send. Needs an Admin token; `capture_link` gives the
  pcap for Wireshark.
- `device_request` tries one request exactly as the codec will make it, and
  answers what the device sent back. Try each command by hand before writing it.
- `shell`, where this gateway gives one, for anything else (`nmap` is not
  there; `ip neigh`, `logread`, `ping` are).

Ask the person before anything that changes the device (a firmware update, a
factory reset, a pairing).

## 4. Write the codec

```js
// decoder.js
function encodeDownlink(input) {
  var ip = input.ip;                  // {command, params, device: {address, name, credentials}, results, memo}
  var r = (ip.results || [])[0];      // the answer to the first request, once made
  if (!r) return { data: { status: 'pending', intents: [
    { op: 'ip.http', method: 'GET', path: '/status', port: 80 } ] } };
  if (!r.ok) return { data: { status: 'failed', reason: 'undeliverable', error: r.error } };
  return { data: { status: 'done', data: JSON.parse(r.body) } };
}
```

The codec is called again with each answer appended to `results`, from the
start, until it says done or failed. `memo` keeps what it learned between
commands; `credentials` is the device's login, which Pulzr keeps sealed.
Crypto, hashes, CRCs and XML are host calls (`pulzr.encrypt`, `pulzr.hmac`,
`pulzr.sha256`, `pulzr.crc`, `pulzr.xml`): never carry them in plain JS. When
a call is missing, ask Pulzr for it (`request_host_call`, with the use case).

`device.json` names the vendor and model, `"transport": "ip"`, `"enroll":
"lan"`, a library it requires (`"libraries": {"tuya": {"repo": ..., "ref":
...}}`), and `cloud.hosts` when the codec must reach a vendor's cloud (for a
key, never for telemetry). `commands.json` lists each command with its title
in Title Case, its params as JSON Schema, and the role that may send it.

## 5. Test it

Record what the device answered into `examples/*.json`, one command each:
`{"fn": "encodeDownlink", "input": {"ip": {...}}, "expect": {...}}`, where
`expect` states only what matters. Never a real key or password: replace them
in the recording. `pulzr-codec test <dir>` runs them as Pulzr does.

## 6. Publish it

Put the package in the person's own public repository (MIT unless they say
otherwise), tag a release, and open a pull request on
pulzar-net/community-ip-codecs adding its listing. Until it is merged, the
package can be uploaded to their own organization as a device type
(`publish_device_package` on Pulzr, with decoder.js). Then add the device: Pulzr's
`add_adapter_device` with the type, from `list_lan_clients`.

## Reporting

End with what the device is, how it is driven, which commands work, what the
codec could not do and why, and the pull request or the type it became.
