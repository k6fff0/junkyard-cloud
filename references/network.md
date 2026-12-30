# Step 4: the network plan

One rule: a container can reach only what it needs. It is enforced in three layers:

1. **Networks.** Each service has its own. Databases, and helpers that open files from strangers, sit on
   *internal* networks with no way out.
2. **`jc-guard`: default deny.** No container, today's or one installed next year, may open a connection to the
   server, to the ports other containers publish, or to the home network, unless the connection is listed.
3. **`jc-isolate`:** a second lock on the services that open links or read content from strangers.

Without layer 2, isolation covers only the services somebody thought about: every other container can still reach SSH,
the router, and the ports behind Cloudflare Access without its login.

## The networks

| Network | Subnet | Bridge | Who | May reach |
|---|---|---|---|---|
| assistant | 172.30.100.0/24 | br-assistant | n8n (.10), WAHA, filebridge, Paperless (alias `paperless`), Stirling-PDF (alias `stirling`) | internet; n8n also the lines in `guard.allow` |
| n8n-db (internal) | 172.30.101.0/24 | br-n8ndb | n8n, its Postgres | nothing |
| n8n-public (internal) | 172.30.102.0/24 | br-n8npub | n8n, and services open to the internet that call its webhooks (voice) | nothing |
| webtool | 172.30.110.0/24 | br-webtool | search engine, browser | internet only |
| mailwatch | 172.30.111.0/24 | br-mailwatch | mail watcher | internet, n8n |
| karakeep | 172.30.112.0/24 | br-karakeep | link library, its browser | internet only |
| downloads | 172.30.113.0/24 | br-downloads | aria2, yt-dlp bridge (.10) | internet; the bridge also n8n |
| jellyfin | 172.30.114.0/24 | br-jellyfin | media server | internet only |
| voice | 172.30.115.0/24 | br-voice | calls | internet only (and n8n through n8n-public) |
| homepage | 172.30.116.0/24 | br-homepage | dashboard (.10) | internet; the status dots in `guard.allow` |
| files | 172.30.118.0/24 | br-files | file manager | nothing, not even the internet |
| windows | 172.30.119.0/24 | br-windows | a Windows machine and its screen | internet only; with its own address on the home network, the guard does not cover it (`services.md`) |
| paperless (internal) | 172.30.117.0/24 | br-paperless | Paperless, its database, Gotenberg, Tika | nothing |

The compose templates fix these. The services on `assistant` call each other by name (`http://n8n:5678`,
`http://waha:3000`, `http://filebridge:8790`). It is created once, by hand, and compose files join it as external:

```
docker network create --subnet 172.30.100.0/24 --ip-range 172.30.100.128/25 --gateway 172.30.100.1 \
  -o com.docker.network.bridge.name=br-assistant assistant
```

`--ip-range` keeps the addresses Docker hands out by itself above .128, away from the fixed ones below.

For a service you add yourself: its own network with a fixed subnet and a bridge name that starts with `br-`
(an automatic subnet can take one that another service needs at the next restart); its database on a second network
with `internal: true`; and if it is open to the internet, never on `assistant`. An internal network cannot publish
ports, so a service with a published port needs a normal network as well.

## The guard

```
S=/opt/junkyard/src/components
sudo install -m 755 $S/guard/jc-guard $S/isolate/jc-isolate $S/audit/jc-audit /usr/local/sbin/
sudo install -m 644 $S/guard/jc-guard.service $S/isolate/jc-isolate@.service /etc/systemd/system/
sudo install -d -m 755 /etc/junkyard/isolate
sudo install -m 600 $S/guard/guard.allow.example /etc/junkyard/guard.allow     # keep only what is installed
sudo systemctl daemon-reload && sudo systemctl enable --now jc-guard
```

`guard.allow` has one line per connection: who, the address it dials, the ports, and why. Add a line only for
something that failed and that you understand: `journalctl -k -g JC-DENY` shows what was refused (`SRC`, `DST`,
`DPT`). "Who" is a fixed address, given in the compose file (`ipv4_address`): the address Docker picks changes.
After every edit: `sudo systemctl restart jc-guard`. It never touches your SSH from the home network.

A service that holds private files and fetches nothing should not have the internet either: one line,
`172.30.118.0/24|no-internet|-|files: ...`, and `dns: ["127.0.0.1"]` in its compose file (Docker's own DNS answers
from outside the container's network, so the guard cannot see it). An `internal: true` network does the same for a
service that publishes no port.

Then, for each service that opens links or reads content from strangers, its `jc-isolate` file:

```
# one .conf per network, e.g. /etc/junkyard/isolate/downloads.conf (see components/isolate/examples)
sudo systemctl enable --now jc-isolate@downloads && sudo systemctl restart jc-guard
```

(`jc-guard` reads the exceptions in these files too, so they are written once.)

## Prove it, every time

```
sudo jc-audit --offline
```

From inside every container it tries to connect to everything that listens on the server, in the other containers
and on the router, and compares the result with `guard.allow`. "It should be blocked" is not a result; this is. Then
check the other half, that nothing needed was cut: every dashboard dot green, every monitor up, and the assistant
answers, files a photo and opens a link.

## How the pieces reach each other

- **The tunnel → a web service:** ports published on `127.0.0.1:<port>` only.
- **Other containers → a service on another network:** ports published on `172.17.0.1:<port>` (the `docker0`
  address, which always exists when Docker runs), plus a line in `guard.allow`. n8n reaches the web tool at
  `http://172.17.0.1:8787`, the downloads bridge at `:8103`, the link library at `:3010`. The dashboard reads
  status from there too.
- **An isolated container → n8n:** n8n is also published on `172.17.0.1:5678`, and that one port is the
  exception in the network's `jc-isolate` file (`GATEWAY=172.17.0.1`, `ALLOW_HOST="any:5678"`, or the bridge's
  fixed IP instead of `any`).
- **A service open to the internet → n8n:** over `n8n-public`, by name.
- **Uptime Kuma and scripts on the server → n8n:** `http://127.0.0.1:5678/webhook/...`.
- **n8n → the server itself (jc-ops):** SSH to `172.17.0.1:22` with a key that can only run `jc-ops`.
- **`docker build` and one-off `docker run`** use the default bridge, which has no DNS of its own and asks the
  router: the guard lets port 53 through from `docker0` for this, and nothing else.

Containers on the host network (Uptime Kuma, Home Assistant) are outside all of this: keep them few, and never put
a service open to the internet there.

## Ports used

| Port | Service | Bound to |
|---|---|---|
| 5678 | n8n | 127.0.0.1, 172.17.0.1 |
| 3000 | WAHA (never public) | 127.0.0.1 |
| 3001 | Homepage | 127.0.0.1 |
| 3002 | Uptime Kuma (host network) | 127.0.0.1 |
| 2283 | Immich | 127.0.0.1 |
| 3010 | Karakeep | 127.0.0.1, 172.17.0.1 |
| 8010 | Paperless | 127.0.0.1, 172.17.0.1 |
| 8085 | Stirling-PDF | 127.0.0.1 |
| 8096 | Jellyfin | 127.0.0.1, 172.17.0.1 (the dashboard dot) |
| 8102 / 8103 | downloads panel / bridge | 127.0.0.1 / 172.17.0.1 |
| 8222 | Vaultwarden | 127.0.0.1 |
| 8765 | voice bridge | 127.0.0.1 |
| 8787 | web tool | 172.17.0.1 |
| 8123 | Home Assistant (host network) | its own setting; ufw allows the LAN only |
| 8080 | File manager | 127.0.0.1 |
| 8006 / 3389 | Windows: its screen / Remote Desktop | 127.0.0.1 |

Before creating networks, check nothing else uses these subnets: `docker network inspect $(docker network ls -q) --format '{{.Name}} {{range .IPAM.Config}}{{.Subnet}}{{end}}'`.
