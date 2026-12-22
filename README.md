<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/pulzros-dark.svg">
    <img src="docs/assets/pulzros-light.svg" alt="PulzrOS" width="352">
  </picture>
</p>

<p align="center">
  The open gateway OS for LoRaWAN, Bluetooth LE and IP devices, built on OpenWrt.
</p>

<p align="center">
  <a href="https://github.com/pulzar-net/PulzrOS/actions/workflows/build.yml"><img src="https://github.com/pulzar-net/PulzrOS/actions/workflows/build.yml/badge.svg?branch=main" alt="Build"></a>
  <a href="https://github.com/pulzar-net/PulzrOS/releases"><img src="https://img.shields.io/github/v/release/pulzar-net/PulzrOS?include_prereleases&sort=semver" alt="Release"></a>
  <a href="LICENSE"><img src="https://img.shields.io/github/license/pulzar-net/PulzrOS" alt="License: Apache-2.0"></a>
  <a href="https://oss.pulzr.net/PulzrOS/"><img src="https://img.shields.io/badge/docs-oss.pulzr.net-047857" alt="Docs"></a>
</p>

<p align="center">
  <a href="https://oss.pulzr.net/PulzrOS/"><b>Documentation</b></a> ·
  <a href="https://oss.pulzr.net/PulzrOS/getting-started">Quick start</a> ·
  <a href="https://oss.pulzr.net/PulzrOS/hardware/">Hardware</a> ·
  <a href="https://github.com/pulzar-net/pulzros-manager">Manage gateways</a> ·
  <a href="https://github.com/pulzar-net/PulzrOS/releases">Releases</a>
</p>

---

PulzrOS turns a Raspberry Pi, a RAK WisGate or a GL.iNet router into a managed gateway. It runs the LoRa packet forwarders, forwards Bluetooth LE, routes for IP devices, and fails over between ethernet, WiFi and cellular. A gateway adopts itself into the cloud when somebody scans its code, takes signed firmware updates, and is managed from a web console it serves itself or the same pages in a terminal over serial, SSH, HDMI or USB.

## Hardware

| Board | Radio | Install |
|---|---|---|
| Raspberry Pi 3, 4, 5 | any SPI, USB or UART concentrator, probed | SD card |
| RAK7391 WisGate Connect | two mPCIe slots, probed | SD card |
| RAK7268V2 / CV2 WisGate Edge Lite 2 | 8 channels | `sysupgrade` |
| RAK7289V2 / CV2 WisGate Edge Pro | 16 channels | `sysupgrade` |
| RAK7266, RAK7267 | 8 channels | `sysupgrade` |
| GL.iNet GL-SFT1200 Opal | none: a router for IP devices | `sysupgrade` |

Every board, with what is verified on hardware, is on the [hardware pages](https://oss.pulzr.net/PulzrOS/hardware/).

## Quick start

1. **Download** the image for your board from the [latest release](https://github.com/pulzar-net/PulzrOS/releases).
2. **Flash** it with Raspberry Pi Imager (*Use custom*), Etcher or `./flash.sh --download rpi4`.
3. **Open the console**: plug a laptop into the gateway's ethernet port and browse to `https://pulzr-<serial>.local`. Scan the claim code to adopt it.

The full walk-through is in [Getting started](https://oss.pulzr.net/PulzrOS/getting-started).

### Pre-adopt on a bench Mac

Cable the gateway's uplink (WAN) port to the Mac's spare Ethernet port, then:

```bash
scripts/preclaim --org yc-demo --name "Bench Pi 4" --location 34.02,-118.28
```

| Step | What happens |
|---|---|
| Port | The Mac takes `192.168.61.250` on the one spare wired port that is up and has no DHCP lease (`--port en5` to name it); sudo asks for the Mac's password. Removed at the end. |
| Gateway | You type the label password at a hidden prompt; board and EUI are shown for you to confirm. |
| Pulzar | You sign in in a browser (device code). The token stays in memory. |
| Claim | The same calls as the console's Adopt page. A gateway with no internet gets the signed offline bundle over the cable. |
| Done | It waits until Pulzar sees the gateway, sets the location, and prints its page. |

Pulzar takes the claim only into an org you are an admin of, and refuses a gateway that is already adopted. For an org you do not run, `--via <your org>` claims it into yours and offers it; it moves once one of that org's admins accepts. `--flash rpi4` runs `flash.sh` first. Staff sign in with the default `--realm admin`; an org's admins use `--realm net`. To come online during the run, put the gateway and the Mac on a switch with a DHCP router: the console still answers at `192.168.61.1` on the same cable. `python3 scripts/test-preclaim.py` runs it against a mock console.

## Manage gateways

A gateway needs no manager: its console holds every setting. To run a fleet, a manager adopts gateways, pushes their config and takes their reports over the protocol in [pulzros-manager](https://github.com/pulzar-net/pulzros-manager). That repo has the protocol as OpenAPI and AsyncAPI, a Python library with the pieces every manager needs, and a reference server you can run yourself. Pulzr Cloud is built on the same library. See its [docs](https://oss.pulzr.net/pulzros-manager/).

## Build from source

```bash
./build.sh rpi4
```

Needs Node 20+, `curl`, `jq`, `zstd`, and Linux or Docker for image assembly. See [Building from source](https://oss.pulzr.net/PulzrOS/building).

## Contributing

Board support, fixes and documentation are welcome. Read [CONTRIBUTING.md](CONTRIBUTING.md) and the [contributor guide](https://oss.pulzr.net/PulzrOS/contributing). Commits are signed off under the DCO.

## Security

Report vulnerabilities to **security@pulzr.net**, not in an issue. See [SECURITY.md](SECURITY.md).

## License

PulzrOS is [Apache-2.0](LICENSE). Images also contain OpenWrt and its packages and the ChirpStack gateway binaries, each under its own license: see [NOTICE](NOTICE) and [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).
