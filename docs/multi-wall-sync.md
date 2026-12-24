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

The server's database lives at `$OSL_DATA_DIR/openskylight.db`. Back it up with
the same `openskylight-backup` script used for walls — point `OSL_DB_PATH` at
the server's database file.

## Approach 2: Independent walls + backup/restore (periodic sync)

Each wall runs its own AppImage with its own database. Use the backup/restore
scripts to copy data between them on a schedule.

### On each wall

```bash
# Install the backup scripts (one-time, as root):
curl -fsSL https://raw.githubusercontent.com/cyber-nexus-75/openerskylight/main/scripts/enable-backup.sh | sudo bash
```

This sets up hourly SQLite dumps pushed over SSH to a backup server.

### On the backup server (a Proxmox CT or any Linux box)

```bash
# Create a dedicated user with a forced-command wrapper:
sudo useradd -m -s /usr/local/bin/openskylight-backup-server backup
sudo mkdir -p /home/backup/backups
sudo chown backup:backup /home/backup/backups

# Add each wall's SSH public key to /home/backup/.ssh/authorized_keys
# (the enable-backup.sh installer generates one per wall)
```

### Restoring one wall from another

```bash
# On wall B, list available backups from wall A:
openskylight-restore --list --server backup@<server-ip>

# Restore wall A's latest backup onto wall B:
openskylight-restore --server backup@<server-ip> --backup <hostname-of-wall-A>
```

The restore stops the kiosk app, swaps the database (keeping a
`.pre-restore.<timestamp>` copy), and restarts. Wall B now has wall A's data.

### When to use which

| | Server mode | Backup/restore |
|---|---|---|
| **Sync latency** | Instant | Hours (timer interval) |
| **Conflict handling** | None needed — one database | Last-restore-wins |
| **Wall goes offline** | Loses display until server reachable | Keeps working independently |
| **Setup complexity** | Higher (server + systemd) | Lower (SSH + scripts) |
| **Best for** | Walls that are always on the same LAN | Walls that roam or need independence |

## Migrating an existing wall to server mode

1. Back up the wall's database: `openskylight-backup`
2. Stop the wall's app
3. Copy the database to the server's `$OSL_DATA_DIR/openskylight.db`
4. Start the server
5. Re-run `setup-linux.sh --kiosk-url` on the wall to switch it to browser mode
