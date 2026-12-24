#!/usr/bin/env bash
# enable-backup.sh — one-run install of automatic OpenSkyLight database backup
# on a wall. Idempotent: re-running changes nothing.
#
#   curl -fsSL https://raw.githubusercontent.com/cyber-nexus-75/openerskylight/main/scripts/enable-backup.sh | sudo -E bash
#
# Environment:
#   OSL_BACKUP_SERVER   user@host of the backup server (required)
#   OSL_BACKUP_PORT     SSH port (default 22)
#   OSL_BACKUP_KEEP     backups to keep per wall (default 30)
#   OSL_BACKUP_INTERVAL systemd timer interval (default "1h")
#   DRY_RUN=1           print every command instead of running it
#
# What it does:
#   1. Installs sqlite3 and openssh-client if missing.
#   2. Installs openskylight-backup and openskylight-restore to /usr/local/bin.
#   3. Generates an SSH keypair for the kiosk user if none exists.
#   4. Installs a systemd user timer that runs the backup on an interval.
#   5. Prints the public key to authorize on the backup server.
#
# After running this, authorize the printed public key on the backup server
# (see scripts/openskylight-backup-server for the server-side setup), then:
#   systemctl --user start openskylight-backup.timer

set -euo pipefail

DRY_RUN="${DRY_RUN:-0}"
BACKUP_SERVER="${OSL_BACKUP_SERVER:-}"
BACKUP_PORT="${OSL_BACKUP_PORT:-22}"
BACKUP_KEEP="${OSL_BACKUP_KEEP:-30}"
BACKUP_INTERVAL="${OSL_BACKUP_INTERVAL:-1h}"
SCRIPT_SRC="${BACKUP_SRC:-https://raw.githubusercontent.com/cyber-nexus-75/openerskylight/main/scripts}"

# ── Helpers ─────────────────────────────────────────────────────────────

run() {
  if [ "$DRY_RUN" = "1" ]; then
    printf 'DRY_RUN: %s\n' "$*"
  else
    "$@"
  fi
}

log() { printf 'enable-backup: %s\n' "$*"; }

# ── Preflight ───────────────────────────────────────────────────────────

[ -n "$BACKUP_SERVER" ] || {
  printf 'enable-backup: OSL_BACKUP_SERVER is required (user@host of the backup server)\n' >&2
  exit 2
}

[ "$(id -u)" -eq 0 ] || {
  printf 'enable-backup: must run as root (sudo -E bash)\n' >&2
  exit 1
}

# The kiosk user is the one that owns the database and the user unit.
KIOSK_USER="${SUDO_USER:-kiosk}"
[ "$KIOSK_USER" = "root" ] && KIOSK_USER="kiosk"
KIOSK_HOME="$(getent passwd "$KIOSK_USER" | cut -d: -f6)"
[ -n "$KIOSK_HOME" ] || {
  printf 'enable-backup: user %s not found\n' "$KIOSK_USER" >&2
  exit 1
}

log "installing backup for kiosk user $KIOSK_USER, server $BACKUP_SERVER"

# ── Packages ────────────────────────────────────────────────────────────

if ! command -v sqlite3 >/dev/null 2>&1; then
  log "installing sqlite3"
  run apt-get install -y sqlite3
fi

if ! command -v ssh >/dev/null 2>&1; then
  log "installing openssh-client"
  run apt-get install -y openssh-client
fi

# ── Install scripts ─────────────────────────────────────────────────────

for script in openskylight-backup openskylight-restore; do
  if [ -f "/usr/local/bin/$script" ]; then
    log "$script already installed"
  else
    log "installing $script"
    run curl -fsSL "$SCRIPT_SRC/$script" -o "/usr/local/bin/$script"
    run chmod 755 "/usr/local/bin/$script"
  fi
done

# ── SSH keypair for the kiosk user ──────────────────────────────────────

SSH_DIR="$KIOSK_HOME/.ssh"
KEY_FILE="$SSH_DIR/id_ed25519_openskylight_backup"

if [ -f "$KEY_FILE" ]; then
  log "SSH key already exists at $KEY_FILE"
else
  log "generating SSH keypair for $KIOSK_USER"
  run mkdir -p "$SSH_DIR"
  run chmod 700 "$SSH_DIR"
  run chown "$KIOSK_USER":"$KIOSK_USER" "$SSH_DIR"
  if [ "$DRY_RUN" = "1" ]; then
    printf 'DRY_RUN: ssh-keygen -t ed25519 -f %s -N "" -C "openskylight-backup@%s"\n' "$KEY_FILE" "$(hostname -s)"
  else
    sudo -u "$KIOSK_USER" ssh-keygen -t ed25519 -f "$KEY_FILE" -N "" -C "openskylight-backup@$(hostname -s)" -q
  fi
fi

PUBKEY="$(cat "$KEY_FILE.pub" 2>/dev/null || printf 'DRY_RUN: <public key would be here>')"

# ── SSH config for the kiosk user ───────────────────────────────────────

SSH_CONFIG="$SSH_DIR/config"
HOST_ALIAS="openskylight-backup-server"

if [ -f "$SSH_CONFIG" ] && grep -q "Host $HOST_ALIAS" "$SSH_CONFIG" 2>/dev/null; then
  log "SSH config already has $HOST_ALIAS entry"
else
  log "adding SSH config entry for $HOST_ALIAS"
  if [ "$DRY_RUN" = "1" ]; then
    printf 'DRY_RUN: append Host %s block to %s\n' "$HOST_ALIAS" "$SSH_CONFIG"
  else
    cat >> "$SSH_CONFIG" <<EOF

Host $HOST_ALIAS
    HostName ${BACKUP_SERVER#*@}
    User ${BACKUP_SERVER%%@*}
    Port $BACKUP_PORT
    IdentityFile $KEY_FILE
    IdentitiesOnly yes
    BatchMode yes
    StrictHostKeyChecking accept-new
EOF
    chown "$KIOSK_USER":"$KIOSK_USER" "$SSH_CONFIG"
    chmod 600 "$SSH_CONFIG"
  fi
fi

# ── Environment file for the backup script ──────────────────────────────

ENV_DIR="$KIOSK_HOME/.config/openskylight"
ENV_FILE="$ENV_DIR/backup.env"

if [ -f "$ENV_FILE" ]; then
  log "backup environment already exists at $ENV_FILE"
else
  log "writing backup environment to $ENV_FILE"
  run mkdir -p "$ENV_DIR"
  if [ "$DRY_RUN" = "1" ]; then
    printf 'DRY_RUN: write %s\n' "$ENV_FILE"
  else
    cat > "$ENV_FILE" <<EOF
OSL_BACKUP_SERVER=$HOST_ALIAS
OSL_BACKUP_PORT=$BACKUP_PORT
OSL_BACKUP_KEEP=$BACKUP_KEEP
EOF
    chown -R "$KIOSK_USER":"$KIOSK_USER" "$ENV_DIR"
    chmod 600 "$ENV_FILE"
  fi
fi

# ── systemd user service + timer ────────────────────────────────────────

UNIT_DIR="$KIOSK_HOME/.config/systemd/user"
SERVICE_FILE="$UNIT_DIR/openskylight-backup.service"
TIMER_FILE="$UNIT_DIR/openskylight-backup.timer"

run mkdir -p "$UNIT_DIR"

if [ -f "$SERVICE_FILE" ]; then
  log "backup service already installed"
else
  log "installing backup service unit"
  if [ "$DRY_RUN" = "1" ]; then
    printf 'DRY_RUN: write %s\n' "$SERVICE_FILE"
  else
    cat > "$SERVICE_FILE" <<EOF
[Unit]
Description=OpenSkyLight database backup
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
EnvironmentFile=%h/.config/openskylight/backup.env
ExecStart=/usr/local/bin/openskylight-backup
EOF
    chown "$KIOSK_USER":"$KIOSK_USER" "$SERVICE_FILE"
  fi
fi

if [ -f "$TIMER_FILE" ]; then
  log "backup timer already installed"
else
  log "installing backup timer unit (every $BACKUP_INTERVAL)"
  if [ "$DRY_RUN" = "1" ]; then
    printf 'DRY_RUN: write %s\n' "$TIMER_FILE"
  else
    cat > "$TIMER_FILE" <<EOF
[Unit]
Description=OpenSkyLight database backup timer

[Timer]
OnBootSec=5min
OnUnitActiveSec=$BACKUP_INTERVAL
Persistent=true

[Install]
WantedBy=default.target
EOF
    chown "$KIOSK_USER":"$KIOSK_USER" "$TIMER_FILE"
  fi
fi

# ── Enable linger so the user timer runs at boot ────────────────────────

if loginctl show-user "$KIOSK_USER" -p Linger 2>/dev/null | grep -q 'Linger=yes'; then
  log "linger already enabled for $KIOSK_USER"
else
  log "enabling linger for $KIOSK_USER"
  run loginctl enable-linger "$KIOSK_USER"
fi

# ── Summary ─────────────────────────────────────────────────────────────

cat <<EOF

enable-backup: done. Next steps:

1. Authorize this public key on the backup server ($BACKUP_SERVER).
   On the server, add it to ~backup/.ssh/authorized_keys with:

   command="/usr/local/bin/openskylight-backup-server",no-pty,no-port-forwarding,no-agent-forwarding,no-X11-forwarding $PUBKEY

2. On the wall, start the backup timer:

   sudo -u $KIOSK_USER XDG_RUNTIME_DIR=/run/user/\$(id -u $KIOSK_USER) systemctl --user daemon-reload
   sudo -u $KIOSK_USER XDG_RUNTIME_DIR=/run/user/\$(id -u $KIOSK_USER) systemctl --user enable --now openskylight-backup.timer

3. Test a manual backup:

   sudo -u $KIOSK_USER /usr/local/bin/openskylight-backup

4. Test a restore (lists available backups):

   sudo -u $KIOSK_USER /usr/local/bin/openskylight-restore --list

EOF
