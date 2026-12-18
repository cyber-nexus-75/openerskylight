#!/usr/bin/env bash
# Make this wall reachable over SSH, so neither of us has to stand in front of
# it to read a journal.
#
# Run it once on the Surface, as a user with sudo:
#
#   curl -fsSL https://raw.githubusercontent.com/cyber-nexus-75/openerskylight/main/scripts/enable-ssh.sh | sudo -E bash
#
# It installs openssh-server if it is missing, starts it, keeps it on at boot,
# opens the port in whichever firewall is active, adds the agent's key to your
# own authorized_keys, and then prints the addresses and the exact commands to
# get back in. Re-running it changes nothing (it checks before it writes).
#
# If the wall sits on a different network from the machine the agent runs on,
# inbound SSH may not route. Then run it with the hub instead:
#
#   curl -fsSL …/enable-ssh.sh | sudo -E HUB=cybernexus@10.0.1.148 bash
#
# which also installs a systemd unit that keeps a reverse tunnel open, and
# prints the public key that has to be authorized on the hub.
#
# DRY_RUN=1 prints every privileged command instead of running it.

set -euo pipefail

AGENT_KEY='ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJ9EaptO/ssHd3uCmSfWTIOhNH/gZ8dnsYMFyl7FiCAY vibe-swarm@10.0.1.148 (Surface kiosk bring-up)'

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
  say 'Run this with sudo: it edits /etc, installs a package and starts a service'
  note "sudo -E bash $0"
  exit 1
fi

# The account a human logs in as. Under `curl | sudo -E bash` this is whoever
# typed sudo, which is the account to put the keys on.
TARGET_USER="${SUDO_USER:-${USER:-root}}"
if [ "$TARGET_USER" = 'root' ]; then
  say 'Could not work out which account to authorize (SUDO_USER is empty)'
  note 'Re-run as a normal user with sudo, e.g.  sudo -E bash enable-ssh.sh'
  exit 1
fi
TARGET_HOME=$(getent passwd "$TARGET_USER" 2>/dev/null | cut -d: -f6) || TARGET_HOME=''
if [ -z "$TARGET_HOME" ] || [ ! -d "$TARGET_HOME" ]; then
  say "No such account: $TARGET_USER"
  note 'Re-run with the account you log in with, e.g.  sudo -E SUDO_USER=yourname bash enable-ssh.sh'
  exit 1
fi
TARGET_GROUP=$(id -gn "$TARGET_USER")

say "1/5  Installing the SSH server (if it is missing)"
if command -v sshd >/dev/null 2>&1 || [ -x /usr/sbin/sshd ]; then
  note 'openssh-server is already installed'
elif command -v pacman >/dev/null 2>&1; then
  run pacman -S --needed --noconfirm openssh
elif command -v apt-get >/dev/null 2>&1; then
  run apt-get update -y
  run apt-get install -y openssh-server
elif command -v dnf >/dev/null 2>&1; then
  run dnf install -y openssh-server
else
  say 'No package manager I recognise (pacman, apt-get, dnf) — install openssh-server by hand'
  exit 1
fi

say '2/5  Starting it, and keeping it on at boot'
SSH_UNIT=''
for candidate in ssh sshd; do
  if systemctl list-unit-files "$candidate.service" >/dev/null 2>&1 &&
    systemctl list-unit-files "$candidate.service" | grep -q "^$candidate\.service"; then
    SSH_UNIT=$candidate
    break
  fi
done
if [ -z "$SSH_UNIT" ]; then
  say 'No ssh.service or sshd.service unit found — is this a systemd machine?'
  exit 1
fi
run systemctl enable --now "$SSH_UNIT.service"
note "enabled $SSH_UNIT.service"

say '3/5  Opening the port in the firewall, if one is active'
if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q 'Status: active'; then
  run ufw allow 22/tcp
  note 'ufw: allowed 22/tcp'
elif command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
  run firewall-cmd --permanent --add-service=ssh
  run firewall-cmd --reload
  note 'firewalld: allowed service ssh'
else
  note 'no active ufw/firewalld — nothing to open'
fi

say "4/5  Authorizing the agent's key for $TARGET_USER"
SSH_DIR="$TARGET_HOME/.ssh"
AUTH_KEYS="$SSH_DIR/authorized_keys"
run install -d -m 700 -o "$TARGET_USER" -g "$TARGET_GROUP" "$SSH_DIR"
if [ "${DRY_RUN:-0}" != "1" ]; then
  touch "$AUTH_KEYS"
  chown "$TARGET_USER:$TARGET_GROUP" "$AUTH_KEYS"
  chmod 600 "$AUTH_KEYS"
  if grep -qF "$AGENT_KEY" "$AUTH_KEYS"; then
    note 'already authorized'
  else
    printf '%s\n' "$AGENT_KEY" >>"$AUTH_KEYS"
    note "added to $AUTH_KEYS"
  fi
else
  note "+ append the agent key to $AUTH_KEYS"
fi
note "to add your own key as well:  ssh-copy-id $TARGET_USER@<this machine>"

say '5/5  Confirm it is listening'
if [ "${DRY_RUN:-0}" != "1" ]; then
  if ss -ltn 2>/dev/null | grep -q 'LISTEN.*:22 '; then
    note 'sshd is listening on port 22'
  else
    note 'WARNING: nothing is listening on port 22 yet — check: systemctl status '"$SSH_UNIT"
  fi
else
  note '+ check that something listens on port 22'
fi

# ---------------------------------------------------------------- reverse tunnel
# Only when the wall cannot be dialled into. The wall dials out instead, keeping
# a remote forward on the hub's loopback, so the agent reaches it as
# `ssh -p 2222 <user>@127.0.0.1` without any inbound route to this machine.
if [ -n "${HUB:-}" ]; then
  say "Optional  Reverse tunnel to $HUB"
  TUNNEL_KEY=/root/.ssh/id_ed25519_walltunnel
  if [ ! -f "$TUNNEL_KEY" ]; then
    run install -d -m 700 /root/.ssh
    run ssh-keygen -t ed25519 -N '' -C "wall-tunnel@$(hostname)" -f "$TUNNEL_KEY"
  fi
  SSH_BIN=$(command -v ssh || echo /usr/bin/ssh)
  UNIT_CONTENT=$(cat <<UNIT
[Unit]
Description=Reverse SSH tunnel from the wall to the agent hub
After=network-online.target
Wants=network-online.target

[Service]
ExecStart=$SSH_BIN -NT -o ExitOnForwardFailure=yes -o ServerAliveInterval=30 -o ServerAliveCountMax=3 -o StrictHostKeyChecking=accept-new -i $TUNNEL_KEY -R 2222:localhost:22 $HUB
Restart=always
RestartSec=15

[Install]
WantedBy=multi-user.target
UNIT
)
  if [ "${DRY_RUN:-0}" = "1" ]; then
    note '+ write /etc/systemd/system/wall-tunnel.service'
  else
    printf '%s\n' "$UNIT_CONTENT" >/etc/systemd/system/wall-tunnel.service
    chmod 644 /etc/systemd/system/wall-tunnel.service
  fi
  run systemctl daemon-reload
  run systemctl enable --now wall-tunnel.service
  note 'installed wall-tunnel.service (restarts itself if the link drops)'
  note 'log: journalctl -u wall-tunnel -n 20 --no-pager'
  if [ "${DRY_RUN:-0}" != "1" ]; then
    HUB_HOST=${HUB#*@}
    if timeout 5 bash -c "exec 3<>/dev/tcp/$HUB_HOST/22" 2>/dev/null; then
      note "this machine can reach $HUB_HOST:22"
    else
      note "WARNING: cannot reach $HUB_HOST:22 from here — the tunnel will retry, but routing or a firewall is the problem"
    fi
  fi
  say 'Authorize this key on the hub (~/.ssh/authorized_keys), then check the tunnel:'
  if [ -f "$TUNNEL_KEY.pub" ]; then cat "$TUNNEL_KEY.pub"; else note '+ ssh-keygen was only simulated'; fi
fi

say 'Done. Connection details:'
note "host:      $(hostname)"
note "user:      $TARGET_USER"
for addr in $(hostname -I 2>/dev/null); do
  case "$addr" in *:*) continue ;; esac
  note "from $addr:  ssh $TARGET_USER@$addr"
done
if [ -n "${HUB:-}" ]; then
  note "via hub:   ssh -p 2222 $TARGET_USER@127.0.0.1   (run on the hub)"
fi
note ''
note 'Useful once you are in:'
note '  systemctl --user status openskylight-kiosk.service'
note '  journalctl --user -u openskylight-kiosk.service -n 80 --no-pager'
