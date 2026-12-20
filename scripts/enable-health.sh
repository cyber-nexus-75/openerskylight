#!/usr/bin/env bash
# Give the monitor something to watch that is not the app itself.
#
# The app answers /api/health on 8420 only while it runs — a wall that is off
# or crash-looping answers nothing, which is exactly when you want to know.
# This installs `openskylight-health`, a small read-only status server that
# runs as the `kiosk` user in its own user unit (kept up at boot through
# linger, so it does not depend on the display session), and answers on
# port 8421 with the wall's own facts: display unit state, restarts, payload
# sha, uptime, time sync. Point Uptime Kuma or Nestwatch at it:
#
#   curl -fsSL https://raw.githubusercontent.com/cyber-nexus-75/openerskylight/main/scripts/enable-health.sh | sudo -E bash
#
# It answers 200 only when the display unit is active and its process is
# alive, and 503 otherwise — so a monitor alerts on the status code alone,
# with the JSON explaining why. Read-only, no authentication, no secrets; the
# same LAN threat model as the companion port 8420 (see SECURITY.md). It runs
# as `kiosk`, never root.
#
# Re-running it changes nothing (it checks before it writes).
# DRY_RUN=1 prints every privileged command instead of running it.
# HEALTH_SRC=./openskylight-health installs a local copy instead of fetching.
# HEALTH_PORT=8421 changes the port (default 8421); KIOSK_USER=kiosk changes
# the account the server runs as.

set -euo pipefail

RAW_BASE="${RAW_BASE:-https://raw.githubusercontent.com/cyber-nexus-75/openerskylight/main/scripts}"
SERVER_DEST=/usr/local/sbin/openskylight-health
UNIT_NAME=openskylight-health.service
HEALTH_PORT="${HEALTH_PORT:-8421}"
KIOSK_USER="${KIOSK_USER:-kiosk}"

say() { printf '\n\033[1m%s\033[0m\n' "$*"; }
note() { printf '  %s\n' "$*"; }
run() {
  if [ "${DRY_RUN:-0}" = "1" ]; then
    printf '  + %s\n' "$*"
  else
    "$@"
  fi
}

if [ "${EUID:-$(id -u)}" -ne 0 ] && [ "${DRY_RUN:-0}" != "1" ]; then
  say 'Run this with sudo: it writes to /usr/local/sbin and opens a firewall port'
  note "sudo -E bash $0"
  exit 1
fi

say '1/5  Checking the pieces this connects to'
HAVE_KIOSK=0
KIOSK_HOME=''
KIOSK_GROUP=''
if getent passwd "$KIOSK_USER" >/dev/null; then
  HAVE_KIOSK=1
  KIOSK_HOME=$(getent passwd "$KIOSK_USER" | cut -d: -f6)
  KIOSK_GROUP=$(id -gn "$KIOSK_USER")
  note "kiosk account: $KIOSK_USER (home $KIOSK_HOME)"
else
  note "WARNING: no '$KIOSK_USER' account — is this the wall that runs the display?"
fi
if [ -d /opt/openskylight ]; then
  note 'payload directory: /opt/openskylight (exists)'
else
  note 'payload directory: /opt/openskylight is missing — fine on a browser-mode wall, the endpoint reports "present": false'
fi
if command -v python3 >/dev/null 2>&1; then
  note "python3: $(command -v python3)"
elif command -v pacman >/dev/null 2>&1; then
  run pacman -S --needed --noconfirm python
elif command -v apt-get >/dev/null 2>&1; then
  run apt-get update -y
  run apt-get install -y python3
elif command -v dnf >/dev/null 2>&1; then
  run dnf install -y python3
else
  say 'No python3 and no package manager I recognise (pacman, apt-get, dnf) — install python3 by hand'
  exit 1
fi
if [ "${DRY_RUN:-0}" != "1" ] && ss -ltn 2>/dev/null | grep -q ":$HEALTH_PORT "; then
  note "WARNING: something is already listening on port $HEALTH_PORT — the unit will fail to bind"
fi

say '2/5  Installing the server'
if [ -n "${HEALTH_SRC:-}" ]; then
  note "from $HEALTH_SRC"
  run install -m 755 -o root -g root "$HEALTH_SRC" "$SERVER_DEST"
else
  note "from $RAW_BASE/openskylight-health"
  run curl -fsSL --max-time 30 -o "$SERVER_DEST.new" "$RAW_BASE/openskylight-health"
  run chown root:root "$SERVER_DEST.new"
  run chmod 755 "$SERVER_DEST.new"
  if [ "${DRY_RUN:-0}" != "1" ] && [ -f "$SERVER_DEST" ] && cmp -s "$SERVER_DEST.new" "$SERVER_DEST"; then
    note 'already in place, identical — keeping it'
    rm -f "$SERVER_DEST.new"
  else
    run mv -f "$SERVER_DEST.new" "$SERVER_DEST"
    note "in place: $SERVER_DEST"
  fi
fi

say '3/5  Keeping it on at boot, as the kiosk user'
# Linger starts the kiosk user's manager at boot and keeps it up with no
# session — without it the endpoint would die whenever the display session
# does, which is the very failure it exists to report.
if [ "${DRY_RUN:-0}" != "1" ] && [ "$(loginctl show-user "$KIOSK_USER" -p Linger --value 2>/dev/null)" = "yes" ]; then
  note "linger: already on for $KIOSK_USER"
else
  run loginctl enable-linger "$KIOSK_USER"
  note "linger: on for $KIOSK_USER (user manager starts at boot)"
fi
if [ "$HAVE_KIOSK" = "0" ] && [ "${DRY_RUN:-0}" != "1" ]; then
  say "No '$KIOSK_USER' account — nothing was installed as a unit"
  note 'Run the bring-up script first, then re-run this'
  exit 1
fi
if [ "$HAVE_KIOSK" = "0" ]; then
  # A dry run on a machine that is not the wall still previews the shape.
  KIOSK_HOME="/home/$KIOSK_USER"
  KIOSK_GROUP="$KIOSK_USER"
  note "(dry run: previewing with placeholder paths for $KIOSK_USER)"
fi
UNIT_DIR="$KIOSK_HOME/.config/systemd/user"
UNIT_CONTENT=$(cat <<UNIT
[Unit]
Description=OpenSkyLight wall health endpoint (read-only status for the LAN monitor)
After=network-online.target

[Service]
Environment=OSL_HEALTH_PORT=$HEALTH_PORT
ExecStart=$SERVER_DEST
Restart=always
RestartSec=5

[Install]
WantedBy=default.target
UNIT
)
run install -d -m 755 -o "$KIOSK_USER" -g "$KIOSK_GROUP" "$UNIT_DIR"
if [ "${DRY_RUN:-0}" = "1" ]; then
  note "+ write $UNIT_DIR/$UNIT_NAME:"
  printf '%s\n' "$UNIT_CONTENT" | sed 's/^/    /'
else
  TMP_UNIT=$(mktemp)
  printf '%s\n' "$UNIT_CONTENT" >"$TMP_UNIT"
  if [ -f "$UNIT_DIR/$UNIT_NAME" ] && cmp -s "$TMP_UNIT" "$UNIT_DIR/$UNIT_NAME"; then
    note 'unit file already in place, identical — keeping it'
    rm -f "$TMP_UNIT"
  else
    install -m 644 -o "$KIOSK_USER" -g "$KIOSK_GROUP" "$TMP_UNIT" "$UNIT_DIR/$UNIT_NAME"
    rm -f "$TMP_UNIT"
    note "written: $UNIT_DIR/$UNIT_NAME"
  fi
fi
run systemctl --user --machine="$KIOSK_USER@.host" daemon-reload
run systemctl --user --machine="$KIOSK_USER@.host" enable --now "$UNIT_NAME"
note "enabled $UNIT_NAME as $KIOSK_USER (restarts itself if it ever exits)"

say '4/5  Opening the port in the firewall, if one is active'
if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q 'Status: active'; then
  run ufw allow "$HEALTH_PORT/tcp"
  note "ufw: allowed $HEALTH_PORT/tcp"
elif command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
  run firewall-cmd --permanent --add-port="$HEALTH_PORT/tcp"
  run firewall-cmd --reload
  note "firewalld: allowed $HEALTH_PORT/tcp"
else
  note 'no active ufw/firewalld — nothing to open'
fi

say '5/5  Proving it answers'
if [ "${DRY_RUN:-0}" = "1" ]; then
  note "+ curl -fsS http://127.0.0.1:$HEALTH_PORT/health"
else
  answered=''
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    if answered=$(curl -fsS --max-time 3 "http://127.0.0.1:$HEALTH_PORT/health" 2>/dev/null); then
      break
    fi
    sleep 1
  done
  if [ -n "$answered" ]; then
    note 'PASS — the endpoint answers:'
    printf '%s\n' "$answered" | sed 's/^/    /' | head -20
  else
    note "FAIL — nothing answered on port $HEALTH_PORT after 10s — check:"
    note "  systemctl --user --machine=$KIOSK_USER@.host status $UNIT_NAME"
    note "  journalctl --user --machine=$KIOSK_USER@.host -u $UNIT_NAME -n 20 --no-pager"
    exit 1
  fi
fi

say 'Done. Point the monitor at it:'
for addr in $(hostname -I 2>/dev/null); do
  case "$addr" in *:*) continue ;; esac
  note "http://$addr:$HEALTH_PORT/health"
done
note ''
note 'Uptime Kuma: add an HTTP monitor on that URL — it alerts on any answer'
note 'that is not 200, and the JSON says which fact is wrong.'
note 'Nestwatch: poll the same URL; "status" is ok / degraded / down / unknown.'
