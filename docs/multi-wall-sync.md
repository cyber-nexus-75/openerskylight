# Multi-Wall Sync

Running more than one OpenSkyLight wall (kitchen + garage + porch, say) and
keeping them in sync. Two approaches, depending on how live you need it.

## Approach 1: Server mode (live sync)

One machine runs OpenSkyLight in **server mode** — headless, no display. Every
wall opens the server's web app in a browser kiosk. All walls share one
database, so an edit on any screen appears everywhere immediately.

### On the server

```bash
# After npm run build in the OpenSkyLight repo:
OSL_DATA_DIR=/var/lib/openskylight \
OSL_PORT=8080 \
OSL_HOST=0.0.0.0 \
OSL_SERVER_TOKEN=<generate-a-long-random-string> \
node out/server/index.js
```

Run it under systemd so it survives reboots:

```ini
# /etc/systemd/system/openskylight-server.service
[Unit]
Description=OpenSkyLight server mode
After=network.target

[Service]
Type=simple
Environment=OSL_DATA_DIR=/var/lib/openskylight
Environment=OSL_PORT=8080
Environment=OSL_HOST=0.0.0.0
Environment=OSL_SERVER_TOKEN=<your-token>
ExecStart=/usr/bin/node /opt/openskylight/out/server/index.js
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
```

### On each wall

Use the bring-up script in browser-kiosk mode, pointing at the server:

```bash
sudo ./setup-linux.sh --kiosk-url 'http://<server-ip>:8080/api/login?t=<your-token>'
```

The login URL sets the session cookie and redirects into the app. Each wall
needs the same URL — the token authenticates all of them to the same server.

### Firewall

Open TCP 8080 (or whatever `OSL_PORT` you chose) on the server. The walls need
to reach it; nothing else does.

```
sudo ufw allow from <lan-subnet> to any port 8080 proto tcp
```

### Backups

Server mode schedules the same built-in WebDAV auto-backup as the desktop
app: configure a WebDAV folder (Settings → WebDAV) and every 24 hours a
backup is uploaded to its `backups/` subfolder, named for the server's
hostname. See Approach 2 for the format, retention, and restore flow — they
are identical here. The server's database itself lives at
`$OSL_DATA_DIR/openskylight.db`; the JSON backup, not a raw copy of that
file, is the supported backup path.

## Approach 2: Independent walls + backup/restore (periodic sync)

Each wall runs its own AppImage with its own database. The app's built-in
backup module copies data between them through a shared WebDAV folder (a
Nextcloud, say) — no SSH scripts and no installer are involved. The
raw-SQLite SSH scripts elsewhere in this repo are rejected by
[ADR-0011](adr/0011-multi-wall-backup-reuses-the-app-json-module.md) and are
not part of this flow.

### The format

A backup is one versioned JSON file: the family's domain tables plus the
portable settings. **Credentials, the parental PIN, pairing tokens, and
webhook hashes are never included** — a backup must not be a way to
transplant trust between machines. Files are named
`openskylight-backup-<wall>-<YYYY-MM-DDTHH-MM-SS>.json`, where `<wall>` is
the wall's hostname sanitized to a filename-safe tag (letters, digits,
hyphen and dot kept; anything else becomes `-`), and they sort
chronologically. Two hostnames that sanitize to the same tag — `wall_a` vs
`wall-a` — are indistinguishable and share a retention pool; ordinary
RFC-1123 hostnames never collide.

### On each wall

1. Configure the same WebDAV account in **Settings → WebDAV** on every wall.
2. Backups upload automatically every **24 hours**; **Back up now** in
   Settings → Backup uploads one immediately.
3. Retention is automatic: the newest **30 backups per wall** are kept and
   older ones pruned after each successful upload. A wall only ever prunes
   files whose captured wall tag equals its own — compared exactly, not by
   prefix, so `kitchen` never touches `kitchen-2`'s files. The one exception
   is the sanitized-tag collision described above.

### Restoring one wall from another

On wall B, open **Settings → Backup**: the remote list shows the newest
**30 backups across all walls** (newest first), so with several walls an
older file can fall outside that window. Pick wall A's file from what is
listed and restore — the parent PIN gate applies. A headless caller that
knows the exact filename can restore outside the listed window through
`backup:restoreFromRemote`, which fetches by name. The restore runs in one
transaction: the domain tables are rebuilt and the portable settings
applied, and a failure mid-restore rolls everything back.

After a cross-wall restore, re-enter the machine-local secrets the backup
deliberately excludes: CalDAV/WebDAV passwords, the parental PIN if you want
it changed, and companion pairing (pair each phone again).

Headless walls and server mode expose the same flow over RPC:
`backup:uploadNow`, `backup:listRemote`, and `backup:restoreFromRemote`
(the last two move a backup *name*; the bytes come from WebDAV), behind the
usual session/PIN gating of `POST /api/rpc/:channel`.

### When to use which

| | Server mode | Backup/restore |
|---|---|---|
| **Sync latency** | Instant | Up to 24h (auto-backup cadence) |
| **Conflict handling** | None needed — one database | Last-restore-wins |
| **Wall goes offline** | Loses display until server reachable | Keeps working independently |
| **Setup complexity** | Higher (server + systemd) | A WebDAV account shared by the walls |
| **Best for** | Walls that are always on the same LAN | Walls that roam or need independence |

## Migrating an existing wall to server mode

1. On the wall, configure WebDAV and run **Back up now** (Settings → Backup).
2. Start the server with its `OSL_DATA_DIR` (see Approach 1).
3. On the server, configure the same WebDAV account and restore the wall's
   backup through `backup:restoreFromRemote` (or Settings → Backup if the
   server has a display). Machine-local secrets are not in the file —
   re-enter CalDAV/WebDAV credentials and re-pair companions afterward.
4. Re-run `setup-linux.sh --kiosk-url` on the wall to switch it to browser
   mode.
