---
title: "Agents and MCP"
description: "Every PulzrOS gateway is an MCP server: an AI agent can do anything the console can, and work with the devices on its LAN, with nothing else installed."
---

Every PulzrOS gateway is an [MCP](https://modelcontextprotocol.io) server at
`https://<gateway>/api/mcp`. An agent connected to it can do anything the
console can, through the same handlers, and work with the devices on the
gateway's LAN: send them requests, read their web pages, find their open
ports and capture their traffic. It works on a gateway nobody has adopted, so
an open-source install needs nothing but the gateway.

## Connecting an agent

1. **System > Agent Access**, **Add**: a name, a role and when it expires.
2. Copy the token. It is shown once; the gateway keeps only its hash.
3. Give the agent the endpoint and the token. Claude Code:

   ```sh
   claude mcp add --transport http pulzros https://192.168.64.1/api/mcp \
     --header "Authorization: Bearer pzg_..."
   ```

   Any MCP client that speaks streamable HTTP (MCP 2025-06-18) takes the
   same URL and header.

The console's own certificate is the gateway's; a client that refuses it
needs the gateway's address added as trusted, or the console's certificate
([Console certificates](/PulzrOS/console/)).

| Role | What it reaches |
|---|---|
| **Read** | Every read tool: status, interfaces, the LAN, logs, radios, uplinks |
| **Operate** | Read, every change that is not destructive, and the device tools: requests to LAN devices, their pages and ports |
| **Admin** | Everything, including changes that can cut the gateway off (ports, uplinks, Wi-Fi, a reboot) and packet captures, which read whatever crosses a port |

The **shell** tool, a root shell, is Pulzr staff's on an adopted gateway, as
the terminal's root shell is, and an Admin token's or the local admin's on a
gateway nobody has adopted. Every token can be revoked on the same page, and
every change an agent makes is in the audit log under `agent:<name>`.

A network change through MCP waits to be confirmed, as one in the console
does: the agent calls `confirm_change` once the gateway is still reachable,
or the change is undone when its window runs out.

## The tools

Every console API route is a tool, generated from the API itself
(`scripts/gen-mcp-tools.py` writes `mcp-tools.json`; CI fails when a route has
neither a tool nor a reason it has none). Signing in, adoption, the console's
password and the agent tokens themselves are the routes without one.

The device tools:

| Tool | What it does |
|---|---|
| `device_request` | One request to a LAN device exactly as its codec makes one (`ip.http`, `ip.tcp`, `ip.udp`), through pulzr-edge-ip, only to an address on the LAN |
| `fetch_device_page` | A device's web page or API over HTTP, as text |
| `scan_device_ports` | Which TCP ports a device accepts, and what each says first |
| `shell` | A command in the root shell, up to 120 s, where the gateway gives one |

The capture tools, an Admin token's:

| Tool | What it does |
|---|---|
| `capture_interfaces` | What a capture runs on: each port by its name (`lan1`, `wan`), the bridges, the radios' interfaces, and `any` |
| `capture_start` | tcpdump on one of them with a tcpdump filter, up to 300 s and 100,000 packets, one at a time, and never more than a quarter of the memory free when it starts (none below 8 MB, so a firmware update keeps its room) |
| `capture_read` | Its summary, or its packets as tcpdump reads them (`hex: true` for their bytes) |
| `capture_link` | A link to download it as a pcap, for Wireshark or tshark |
| `capture_stop` | Stop it before its limits do |

A capture is kept in memory for 10 minutes after it ends, then deleted;
nothing is stored. In the console a capture is run from a port: right-click
it (or hold it) and **Capture Packets**, and its packets show as they arrive, with
Download for the pcapng.

## Bringing a device into Pulzr

The server carries a skill, `pulzros://skills/device-onboarding` (an MCP
resource): find the device, learn how it is driven from its web UI, its ports
and its traffic, write its codec, test it, and publish it to
[community-ip-codecs](https://github.com/pulzar-net/community-ip-codecs).
An agent reads it before it starts.

## Through Pulzr

An adopted gateway's tools are Pulzr's too: app.pulzr.net's MCP server lists
a gateway's tools (`gateway_tools`) and calls one (`call_gateway_tool`)
through the management tunnel, signed in as the person it acts for. They are
the gateway's own list, so they are always what its firmware has.
