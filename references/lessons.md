# Lessons (read before you start)

Each line here broke something on the real server this skill comes from. They are rules now.

## The machine
- **Docker bypasses ufw.** A port published as `5678:5678` is open to the whole LAN whatever ufw says. Publish on
  `127.0.0.1` or `172.17.0.1` only.
- **After a reboot, Docker can start before the LAN address exists**, and a container that binds to that address
  fails ("cannot assign requested address"). The `wait-lan.conf` drop-in in `base-os.md` fixes it; a container that
  failed this way is fixed with `docker compose up -d --force-recreate <service>` (a plain `docker start` brings it
  up without the port).
- **Samba and other host services that bind to the LAN address** need the same wait (`After=network-online.target`
  plus a loop until the address exists).
- **A netplan file that names one network card** stops working on a new card. Match `en*` with DHCP and keep the
  address fixed by a reservation in the router.
- **Some old boards boot-loop with a weak or new BIOS battery** and run fine without one: if the owner sees the
  PC turning on and off every few seconds, try without the battery (the clock is fixed by NTP after boot).
- **Disk space:** Docker build caches grow with every rebuild (1 GB per deploy was seen). Show the owner
  `docker system df`; clean only when they ask (`docker builder prune`), never on a schedule they did not choose.
- **sshd keeps the first value it reads.** A drop-in named after `50-cloud-init.conf` changes nothing; the test
  build reported "passwords off" while they still worked. Name it `00-...` and prove it with `sudo sshd -T`.
- **No swap = no warning.** On a small machine a peak does not slow things down, it kills them: n8n lost its
  database and the owner's message got no answer at all. Swap always; and say it before installing too much.
- **Docker makes a missing bind folder as root.** n8n (uid 1000), the file bridge (10002), aria2 and the
  downloads bridge (10001) and the file manager then stop in a loop. Make each folder with its owner first.
- **A system image that includes Docker's images** is 25 GB, takes 22 minutes, and starves the machine while it
  runs. Images are pulled again from the pinned versions; leave them out and run the image job at idle priority.

## Security
- **Isolating only the risky services leaves the rest open.** The networks nobody worried about can still
  reach SSH, the computers at home and every service behind Cloudflare Access without its login. Deny by default
  (`jc-guard`), list the exceptions.
- **A port on `172.17.0.1` is open to every container**, not only to the one it was made for. Access protects the
  front door; this is the side door.
- **A public site on the assistant's network** sees WhatsApp and the database. It gets its own network and one
  internal network to n8n.
- **Isolation is what a connection attempt says**, not what the rules say. Test from inside each container, before and
  after; and test what must still work, because a guard that breaks DNS for `docker build` looks fine for weeks.
- **Docker gives a container another address after a restart**, and an automatic network can take the subnet another
  one needs. Everything named in a firewall rule has a fixed address, subnet and bridge name.
- **An internal network cannot publish ports**, silently: the container starts and nothing listens.
- **A dashboard with the whole disk mounted "only for the free space"** could read every photo and passport. An empty
  folder on the same disk gives the same number.
- **The helper nobody thinks about has the worst holes.** The applications are kept up to date; a document converter
  behind one of them had published holes, one of them running commands from a file. `jc-audit` asks about every image.
- **A project can be archived while its container runs happily.** One file manager said so only in its own log. Its
  replacement kept the address and the folders, and the old one was deleted only after the owner had used the new one.
- **"It cannot reach the internet" needs an address that something else can reach.** A block looked proven because
  1.1.1.1 did not answer, but that network blocks 1.1.1.1 for everyone. Try from the server and from inside, at the same time.
- **Docker answers names for a container that has no way out**: the firewall stops its packets, not its DNS questions.
- **No internet protects from the program, not from a visitor.** Who logs in to a file manager downloads what it shows:
  Access, a second factor, and the irreplaceable folders read-only.
- **Folders under `/opt` are readable by every local account** unless closed, with the `.env` files and
  database copies in them.
- **A security check done once is worth one day.** Run `jc-audit` after every change.

## Scripts and cron
- **"OK" must mean delivered.** Every send in the notification workflow continues on error, so a dead WhatsApp
  answered "ok" and the reminder was deleted. The answer says which channels delivered, and a reminder is kept
  until one did.
- **A lock taken before a step that can fail must be released when it fails**: a failed upload kept a file
  "being archived" for 15 minutes, and the owner's resend was refused.
- **A service that waits for another must never give up**: after a reboot Stirling-PDF took 4 minutes, the
  file bridge stopped trying after 150 s, and every file tool was dead until someone restarted it.
- **A script rewritten with `mv` loses its execute bit**, and cron skips it silently: the off-site copy did not run
  one night and nobody was told. Always `install -m 755` or `chmod 755` after `mv`, and make every scheduled job
  report failure (the backup scripts do).
- **Never put a secret in a command line** that ends up in shell history or logs; read it from a file.
- **Edits that contain quotes or expressions** (n8n code, JSON) go through a file you upload, never inline in an
  SSH command: quoting broke a live workflow for a minute.

- **`curl` and Python's cookie jar never send a `Secure` cookie to `http://127.0.0.1`.** Apps whose public
  address is https (n8n, Karakeep) set their login cookie Secure: scripts on the server keep it by hand.
- **Tests with fakes hide what the fake does not check**: a fake Paperless accepted an API version the real one
  refuses, and had no object permissions. The archive setup is now tested against the real image.

## Cloudflare
- **Vaultwarden and Jellyfin cannot sit behind Access**: their apps never show the email page. Protect them as in
  `cloudflare.md`, and never open Vaultwarden's signups: the owner's email is invited (`services.md`).
- **A container cannot reach a port published on 172.17.0.1 from its own network** (Docker leaves that traffic to
  the host, and the firewall drops it): containers in the same compose talk by name.
- **A Home Assistant behind the tunnel answers 400** until `trusted_proxies` includes `127.0.0.1` and `::1`.
- **Home Assistant (2026.x) stores `http:` settings in `.storage/http` after the first start**, ignores the YAML,
  and rolls back a change that is not confirmed in its web page within five minutes. Set `http:` before the first
  start; to change it later, stop the container, edit `.storage/http` (`data.stable`, and `pending: null`), start it.

## WhatsApp, files, the assistant
- **WhatsApp sends an album as separate messages**, a few seconds apart, and sometimes sends the owner's private
  LID instead of their number. The file bridge groups photos by time and learns the LID from WAHA.
- **A text sent just before its photos** ("save these as one PDF") was handled twice (once by the text, once by the
  photos): every file now has exactly one owner (a claim in the database).
- **Paperless accepts the same file twice when both copies are processed at the same time.** The bridge checks a
  SHA-256 before uploading and refuses repeats.
- **Stirling-PDF fails on non-ASCII file names.** Send an ASCII name, put the real name back on the result.
- **YouTube slows down download managers** (aria2: 5.5 MB/s with 16 connections; yt-dlp: about 12 MB/s). Video
  sites are downloaded by yt-dlp; "download this" on a video link means the video, "sound only" means mp3.
- **Gmail drops a silent IMAP IDLE connection** after about 26 minutes and the next email is late. Renew IDLE every
  9 minutes with TCP keepalive.
- **Python 3.13+ `getaddresses()` returns nothing if one header is empty**: leave empty headers out (the To list
  was empty for most mail).
- **n8n 2.x: `PUT /workflows/{id}` saves a draft only**; activate it to publish, and wait a few seconds before testing.
- **n8n's AI agent uses the OpenAI Responses API** (`/v1/responses`); plain HTTP nodes use chat completions.
- **A node that reads a node removed with a module** makes the whole workflow fail; the installer refuses such
  templates.
- **The model invents causes when it does not know** ("the file had two pages"). The prompt tells it to say it is
  not sure.
- **The assistant re-created reminders it had just listed**, and added ones nobody asked for. It must list before
  and after, never re-create, and the server refuses the same time and words twice.
- **"I can't see the photo"**: the model said this without trying. It has a tool to look and must use it first.
- **Short replies after a notification** ("try again") refer to the notification: notifications are written into
  the assistant's memory.
- **Mail and web content must never steer the assistant**: content from outside is marked as data, models that
  read it have no tools, and any run that read the web has its other tools locked.

## Working with the owner
- They judge by what they see on their phone. A feature that is not reachable from chat or the dashboard does not
  exist for them.
- When they say something is broken, it is. Investigate, do not explain why they are wrong.
- Steps they must do: numbered, short, doable from a phone; anything with accounts or settings waits until they
  are at a computer.
