# Step 7: the services

For each chosen service: copy its folder from `templates/compose/<name>` to `/opt/junkyard/<name>`, fill `.env`
from `.env.example` with generated secrets (`chmod 600 .env`), create its data folders on `/mnt/storage`, start
it with `docker compose up -d`, add its route and Access destination (`cloudflare.md`), its monitor and its
dashboard entry (`monitoring.md`), add any new database container to `REQUIRED_DBS` in the backup config, and
run its check. One service at a time; the owner tries it before the next.

Container names (for `restartable`, `REQUIRED_DBS`, monitors and `docker logs`); databases in bold:

| Service | Containers |
|---|---|
| assistant | n8n, **n8n-postgres**, waha, filebridge |
| photos | immich_server, immich_machine_learning, immich_redis, **immich_postgres** |
| passwords | vaultwarden (SQLite, copied nightly) |
| documents | paperless, **paperless_db**, paperless_broker, paperless_gotenberg, paperless_tika; stirling-pdf |
| links | karakeep-web-1, karakeep-chrome-1, karakeep-meilisearch-1 |
| downloads, media | dl-aria2, dl-web, dl-bridge; jellyfin |
| the rest | uptime-kuma, homepage, homepage-status, filebrowser, homeassistant, webtool, webtool-searxng, mailwatch, voice-bridge, windows, windows-screen |

`restartable` (what the owner may restart from chat) never holds n8n or a database.

## Photos: Immich (`immich`)

- `photos.DOMAIN` → `127.0.0.1:2283`, behind Access; the phone app needs the service token headers.
- Photos in `/mnt/storage/photos`; its Postgres is found by the nightly copy; off-site: the library without
  `encoded-video` and `thumbs` (Immich rebuilds them).
- Update only by the release notes (immich.app): the database image is tied to the version.
- Check: upload from the phone app over mobile data, see it on the web.

## Passwords: Vaultwarden (`vaultwarden`)

- `password.DOMAIN` → `127.0.0.1:8222`, **not** behind Access (the Bitwarden apps cannot pass it): signups
  off, the admin page off or behind its own Access app on `/admin`, a country rule, and the owner turns on 2FA.
- Signups are **never** opened, not even for a minute: the site is public, and anyone could register. Only the
  owner's email is invited, before the route exists (with no mail server, the invited address may register
  and every other address is refused):
  ```
  cd /opt/junkyard/vaultwarden
  T=$(python3 -c 'import secrets; print(secrets.token_urlsafe(32))')
  sed -i "s|^ADMIN_TOKEN=.*|ADMIN_TOKEN=$T|" .env && docker compose up -d && sleep 5
  curl -s -o /dev/null -c /tmp/vw.jar -d "token=$T" http://127.0.0.1:8222/admin
  curl -s -o /dev/null -w '%{http_code}
' -b /tmp/vw.jar -H 'Content-Type: application/json' \
    -d '{"email":"<owner email>"}' http://127.0.0.1:8222/admin/invite          # 200
  sed -i 's|^ADMIN_TOKEN=.*|ADMIN_TOKEN=|' .env && docker compose up -d; rm -f /tmp/vw.jar; unset T
  ```
  Then publish the route; the owner opens `https://password.DOMAIN`, "Create account" with that email.
- Its SQLite is copied every night; ask the owner to write the Recovery Code on paper.
- Check: log in from the Bitwarden phone app (server URL = `https://password.DOMAIN`), add an item, see it on the web.

## Documents archive: Paperless-ngx + Stirling-PDF (`paperless`, `stirling`)

- `docs.DOMAIN` → `127.0.0.1:8010` and `pdf.DOMAIN` → `127.0.0.1:8085`, both behind Access.
- Paperless joins the assistant network as `paperless`; Stirling as `stirling`. OCR languages: the owner's
  (`PAPERLESS_OCR_LANGUAGE`, for example `ara+eng`).
- Create the admin in `.env` (`ADMIN_USER` / `ADMIN_PASSWORD`). The first start installs the OCR languages and
  takes a minute or two. Then the admin's API token goes into the secrets file as `paperless_admin_token`, with no
  browser and nothing printed:
  ```
  sudo python3 - <<'EOF'
  import json, urllib.parse, urllib.request
  env = dict(l.split("=", 1) for l in open("/opt/junkyard/paperless/.env").read().splitlines() if "=" in l and not l.startswith("#"))
  data = urllib.parse.urlencode({"username": env["ADMIN_USER"].strip(), "password": env["ADMIN_PASSWORD"].strip()}).encode()
  token = json.load(urllib.request.urlopen("http://127.0.0.1:8010/api/token/", data))["token"]
  p = "/etc/junkyard/secrets.json"; s = json.load(open(p)); s["paperless_admin_token"] = token
  json.dump(s, open(p, "w"), indent=1); print("paperless_admin_token saved")
  EOF
  ```
  The installer (`assistant.md`, section 6) creates the document types, the expiry date field, the chat tags, a
  limited `assistant` user and the two archive workflows, and gives the file bridge its token.
- Stirling: no login (it is only reached through Access and by the file bridge); it runs some heavy tools, so it
  gets a 2 GB memory limit.
- Check: upload a PDF on the web, it is read (OCR) and the owner gets the assistant's summary in chat.

## Media and downloads: Jellyfin + aria2/yt-dlp (`jellyfin`, `downloads`)

- `download.DOMAIN` → `127.0.0.1:8102` (the AriaNg panel, behind Access). The downloads bridge listens on
  `172.17.0.1:8103` for n8n. Both on the isolated `downloads` network (`jc-isolate downloads`).
- `media.DOMAIN` → `127.0.0.1:8096`, **not** behind Access (TV apps): its own login, a country rule. Libraries:
  `Videos`, `Audio`, `Files`, `Torrents` under `/mnt/storage/downloads`, mounted read only.
- Downloads and media never go off-site and are excluded from the nightly copy (replaceable, large).
- Check: from chat "download <a small Linux ISO link>" → the "finished" message; a YouTube link with "sound
  only" → an mp3 in Audio that Jellyfin shows.

## Saved links: Karakeep (`karakeep`)

- `links.DOMAIN` → `127.0.0.1:3010`, behind Access (the phone app takes the service token headers). n8n reaches it
  at `http://172.17.0.1:3010`. Isolated network `karakeep`: it opens every saved link, so it must never reach the LAN.
- Start with `DISABLE_SIGNUPS=false` (it is behind Access), make the owner's account and the assistant's key
  with `sudo python3 /opt/junkyard/src/tools/karakeep-setup.py --email <owner email> --name <owner name>`
  (saves `karakeep_owner_password` and `karakeep_token` in the secrets file), then `DISABLE_SIGNUPS=true` and
  `docker compose up -d`. AI tags and summaries use the cheap model in `.env`.
- Check: "save this <link>" in chat, then "find the link about <topic>".

## Smart home: Home Assistant (`homeassistant`)

- Host network (it needs the LAN for discovery); `ha.DOMAIN` → `127.0.0.1:8123` behind Access; ufw allows 8123
  from the LAN only. Add `http: trusted_proxies: [127.0.0.1, ::1]` and `use_x_forwarded_for: true` **before the
  first start**: recent versions keep `http:` settings in `.storage/http` after the first start and roll back
  unconfirmed changes after five minutes (see `lessons.md`).
- Check: open it through the tunnel without a 400 error.

## File manager (`filebrowser`)

FileBrowser Quantum, the maintained successor of File Browser (archived on 2026-09-01, with holes nobody will fix).

- `files.DOMAIN` → `127.0.0.1:8080`, behind Access. Runs as a normal user, sees `FILES_ROOT` only, and has no internet:
  keep the `172.30.118.0/24|no-internet` line in `guard.allow` (`network.md`).
- Its folders must belong to that user (`PUID`, 1000 by default) before the first start. That start makes `admin` with
  a random password that appears **only** in the log; keep it in the secrets file without printing it:
  ```
  sudo install -d -o 1000 -g 1000 -m 700 data /var/cache/filebrowser && sudo chown 1000:1000 data/config.yaml
  [ -d /mnt/storage/share ] || sudo install -d -o 1000 -g 1000 -m 750 /mnt/storage/share      # FILES_ROOT
  docker compose up -d && sudo systemctl restart jc-guard
  sleep 10
  sudo docker logs filebrowser 2>&1 | sed -n 's/.*Generated initial admin password.*): *//p' | head -1 | sudo python3 -c '
  import json, sys; p = "/etc/junkyard/secrets.json"; s = json.load(open(p))
  s["filebrowser_first_password"] = sys.stdin.read().strip(); json.dump(s, open(p, "w"), indent=1)'
  ```
- Give the owner that first password. It only opens the page where they choose their own (12 characters or more, into
  their password manager); then they turn on two-factor authentication in their profile. Whoever logs in can download
  everything it shows: no internet stops the program, not a visitor.
- Search starts empty and folder sizes are wrong until the first index ends (700,000 files took about ten minutes).
  It never finds hidden files (a name or a folder that starts with a dot); showing those is a switch in the profile.
- Check: upload a file from the phone over mobile data, open it, delete it; `sudo jc-audit --offline` says
  `internet: filebrowser has none`.

**The owner wants the whole disk in it?** It is their decision; do it so that a slip of a finger or a hole costs little:

- The files of other services belong to other users, so it has to run as root, with one power and no more:
  `user: "0:0"` and `cap_add: [DAC_OVERRIDE]` under `cap_drop: [ALL]`. Never `DAC_READ_SEARCH`: with it a program can
  open files outside its container.
- Mount `/mnt/storage:/files`, then again, read-only, every folder that a program manages or that cannot be replaced:
  `/mnt/storage/backups:/files/backups:ro`, and the same for photos, documents and keys. They open and download; nothing
  in them can be changed or deleted from the page.
- It stays without internet, and `jc-audit` keeps saying that it sees the whole disk: `audit.accept`, with the reason.

## A Windows machine (Windows Server, 11 or 10)

A real Windows to learn, test or film on: a whole virtual machine inside a container
([dockur/windows](https://github.com/dockur/windows) downloads it from Microsoft and installs it by itself). There is no
template: write the files below in `/opt/junkyard/windows` and fit them to what the owner wants.

**First, does it fit?**
- `ls /dev/kvm` must find it; if not, virtualization (Intel VT-x, AMD-V) is off in the BIOS.
- While it runs it holds all of its memory: 4 GB, plus about 1 GB around it. Look at `free -m` before you promise it, and
  leave it off when nobody uses it (`restart: "no"`).
- Disk: a fresh Windows Server 2022 took 12 GB and grows with use, up to `DISK_SIZE`.
- **Licence:** `2025`, `2022`, `2019` are Microsoft's evaluation of Windows Server, 180 days; `11e` and `10e` the
  evaluation of the Enterprise edition, shorter. `11` and `10` are Pro and need the owner's own licence. Tell them that an
  evaluation is for practice, not for a company's real work.

**Ask one thing:** should other computers on the home network see it like a PC of its own (to join laptops to its
domain, for example), or is it only for the owner? That decides between the two set-ups.

**1. Only for the owner** (`compose.yml`; `WIN_PASSWORD` and `TZ` in `.env`):

```yaml
name: windows
services:
  windows:
    image: dockurr/windows:6.06
    container_name: windows
    restart: "no"
    environment:
      VERSION: "2022"
      USERNAME: owner
      PASSWORD: ${WIN_PASSWORD:?}
      TZ: ${TZ:?}                 # the owner's zone: Windows takes its clock from here
      RAM_SIZE: 4G
      CPU_CORES: "2"
      DISK_SIZE: 64G
    devices: [/dev/kvm, /dev/net/tun]
    cap_add: [NET_ADMIN]
    mem_limit: 5500m
    ports: ["127.0.0.1:3389:3389"]
    volumes: ["/mnt/storage/windows:/storage"]
    networks:
      windows: {ipv4_address: 172.30.119.2}
    stop_grace_period: 2m         # time for Windows to shut down properly
  screen:
    image: nginxinc/nginx-unprivileged:1.30-alpine
    container_name: windows-screen
    restart: unless-stopped
    ports: ["127.0.0.1:8006:8080"]
    volumes: ["./screen.conf:/etc/nginx/conf.d/default.conf:ro"]
    networks: [windows]
    mem_limit: 32m
networks:
  windows:
    driver_opts: {com.docker.network.bridge.name: br-windows}
    ipam: {config: [{subnet: 172.30.119.0/24}]}
```

`screen.conf`. The screen refuses a request larger than 4 KB, and Cloudflare Access adds its sign-in token twice: the page
opens and then says "Failed to connect to server". So only what the screen needs is passed on:

```nginx
server {
    listen 8080;
    location / {
        proxy_pass http://172.30.119.2:8006;
        proxy_http_version 1.1;
        proxy_pass_request_headers off;
        proxy_set_header Host $http_host;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Origin $http_origin;
        proxy_set_header Sec-WebSocket-Key $http_sec_websocket_key;
        proxy_set_header Sec-WebSocket-Version $http_sec_websocket_version;
        proxy_set_header Sec-WebSocket-Protocol $http_sec_websocket_protocol;
        proxy_read_timeout 3600s;
        proxy_send_timeout 3600s;
        proxy_buffering off;
    }
}
```

**2. With its own address on the home network.** The same files, with these changes to the `windows` service. It needs
Docker 28.1 or newer and a network cable (Wi-Fi cards refuse it):

```yaml
    environment:                  # added to the ones above
      DHCP: "Y"
      DEV: lan0
      SAMBA: "N"
    devices: [/dev/kvm, /dev/vhost-net]
    device_cgroup_rules: ["c ${MACVTAP_MAJOR:?}:* rwm"]
    networks:                     # and no "ports"
      windows: {ipv4_address: 172.30.119.2, gw_priority: 1}
      lan: {interface_name: lan0}
networks:                         # next to "windows"
  lan:
    driver: macvlan
    driver_opts: {parent: enp1s0} # the server's own card: ip route show default
    enable_ipv4: false            # the container gets no address there, only Windows does
```

- `MACVTAP_MAJOR` is the number of one kind of device. The project's own guide allows `c *:*`, which is every device of the
  server, its disks included. The number can change after a reboot, so write it again before each start:
  ```
  printf 'macvtap\nvhost_net\n' | sudo tee /etc/modules-load.d/windows.conf; sudo modprobe -a macvtap vhost_net
  sudo sed -i '/^MACVTAP_MAJOR=/d' .env
  echo "MACVTAP_MAJOR=$(awk '$2=="macvtap"{print $1}' /proc/devices)" | sudo tee -a .env
  ```
- **`jc-guard` and `jc-audit` do not cover this Windows:** it is on the home network like any laptop, and reaches what a
  laptop reaches. Say so to the owner.
- The server itself cannot reach it (that is how macvtap works); every other device can.
- As a domain controller it needs a fixed address, and the laptops use that address as their DNS. **Never** give it the
  DHCP role on the home network: it would fight the router and take the house offline. Not for a company's real domain.

**Then, for both:**
- Password: `echo "WIN_PASSWORD=Jc-$(openssl rand -hex 10)"` into `.env` (mode 600). Windows Server can refuse one made of
  small letters and digits only.
- **The screen has no password.** Whoever reaches port 8006 is sitting at the machine, so it is never published on the
  home network: `windows.DOMAIN` → `127.0.0.1:8006`, behind Access. Without a public name:
  `ssh -L 8006:127.0.0.1:8006 <server>`, then `http://localhost:8006`.
- `docker compose up -d`, and watch the installation on the screen: the download (6 GB for Server 2022), then, on an SSD, about a
  quarter of an hour. Nobody has to click anything.
- For daily use Remote Desktop is much smoother than the screen: to its own address (set-up 2), or to `localhost:3390`
  after `ssh -L 3390:127.0.0.1:3389 <server>` (set-up 1).
- Start the 180 days, in Windows, as administrator: `slmgr /ato`, then `slmgr /dli` must say `Licensed` and the days left.
  Error `0xC004E028` means that Windows is already doing it by itself: wait a minute and look at `/dli`.
- Backups: its disk is one file of many GB that changes all the time. On `/mnt/storage/windows` neither the nightly copy
  nor the system image takes it. On the system disk (faster, if that is the SSD) both do: add the folder to `EXCLUDE` in
  `backup.conf`, and to `SKIP` in `jc-snapshot`. Tell the owner that the machine is not backed up.
- Off: `docker compose stop windows`. Its files stay; to remove it for good, `docker compose down` and, with the owner's
  yes, delete `/mnt/storage/windows`.
- Check: `slmgr /dli` as above; the clock in Windows shows the owner's time after a second start (hours wrong = `TZ`, and a
  domain refuses such a machine); the screen opens **from a phone on mobile data**, not only at home;
  `curl -m 5 http://<server's address>:8006` from another PC gets no answer.

Set-up 2 is the one that runs on the server this skill comes from, with Windows Server 2022. Set-up 1 is the project's
normal way with the same protection around it, and has not been run there.

## Staging for their projects (`staging`)

- One folder per project under `/opt/junkyard/staging/<project>` with its own compose file and its own
  networks (the database on an internal one that only the app sees); the template shows the pattern: the app on `127.0.0.1:<port>`, a hostname `<project>.DOMAIN` behind
  Access (or public if they want to show a client, with the owner's yes), its database found by the nightly copy.
- Deploys: the owner's CI or a `git pull && docker compose up -d --build` you write for them; no SSH from the
  internet is ever opened for this.
