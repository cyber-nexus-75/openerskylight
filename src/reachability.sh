# shellcheck shell=bash
# ── Reachability ─────────────────────────────────────────────────────────
# Making the wall reachable over SSH (GLOSSARY: Reachability, Tunnel): a one-run,
# idempotent procedure a human performs, not a step of the bring-up (ADR-0009).
# Seam-only by decision — every host read is a Machine question, every side
# effect crosses run/step_write with a policy word, and the Plan records are the
# review surface the suite pins. No Check table, no Fact store, no step table:
# those are the Flow's depth for a repeatable bring-up, and this is five
# procedural steps plus an optional Tunnel.
#
# The entry point is reachability_main, emitted last by build.sh, so sourcing the
# Published script defines this module without running anything.

reachability_usage() {
  cat <<USAGE
Usage: sudo ./${SCRIPT_NAME} [-n|--dry-run] [--plan-fail <word>]

Makes this wall reachable over SSH: installs and enables the SSH server, opens
TCP 22 in the firewall, and authorizes the agent's key for the account that ran
sudo. Re-running changes nothing. With HUB set, also keeps a reverse tunnel open
so the agent can reach the wall through the hub when inbound routing fails.

Environment:
  AGENT_KEY   (required) the public key to authorize
  SUDO_USER   the account to authorize (default: whoever ran sudo)
  HUB         user@host — the hub to dial out to

USAGE
}

parse_reachability_args() {
  while [ $# -gt 0 ]; do
    case "$1" in
      --dry-run|-n) DRY_RUN=1 ;;
      --plan-fail) PLAN_FAIL_WORDS="${PLAN_FAIL_WORDS:+$PLAN_FAIL_WORDS }$2"; shift ;;
      -h|--help) reachability_usage; exit 0 ;;
      *) die "unknown argument $1 (try --help)" ;;
    esac
    shift
  done
}

# The account a human logs in as, asked through the seam: under `curl | sudo -E
# bash` it is whoever typed sudo, which is the account to put the key on.
reachability_account() {
  TARGET_USER="${SUDO_USER:-${USER:-root}}"
  if [ "$TARGET_USER" = "root" ]; then
    die "could not work out which account to authorize (SUDO_USER is empty); re-run as a normal user with sudo"
  fi
  if ! machine user "$TARGET_USER"; then
    die "no such account: $TARGET_USER"
  fi
  TARGET_HOME="$(machine home "$TARGET_USER")"
  if [ -z "$TARGET_HOME" ] || ! machine exists "$TARGET_HOME"; then
    die "no home directory for $TARGET_USER"
  fi
}

reachability_ssh_server() {
  if [ -n "$(machine command sshd)" ] || machine exists /usr/sbin/sshd; then
    log "openssh-server is already installed"
  elif [ -n "$(machine command pacman)" ]; then
    run pacman -S --needed --noconfirm openssh
  elif [ -n "$(machine command apt-get)" ]; then
    run apt-get update -y
    run apt-get install -y openssh-server
  elif [ -n "$(machine command dnf)" ]; then
    run dnf install -y openssh-server
  else
    die "no package manager I recognise (pacman, apt-get, dnf) — install openssh-server by hand"
  fi
}

reachability_ssh_enabled() {
  # Ordered preference, the payload's FUSE runtime pattern: the first choice is
  # planned, and the alternative is reached by a real failure or by --plan-fail.
  if run fallback systemctl enable --now ssh.service; then
    log "enabled ssh.service"
  else
    run systemctl enable --now sshd.service
    log "enabled sshd.service"
  fi
}

reachability_firewall() {
  case "$(machine firewall)" in
    ufw-active)
      log "opening TCP 22 (ufw)"
      run ufw allow 22/tcp
      ;;
    ufw-inactive)
      # Not open now, but ufw persists a rule added while inactive: plan the
      # allow under warn, so the sign-off reports the degradation.
      log "ufw is installed but inactive; the rule is persisted and takes effect if ufw is enabled"
      run warn ufw allow 22/tcp
      ;;
    firewalld-active)
      log "opening SSH (firewalld)"
      run firewall-cmd --permanent --add-service=ssh
      run firewall-cmd --reload
      ;;
    firewalld-inactive)
      log "firewalld is installed but inactive; the allow is planned under warn and may degrade"
      run warn firewall-cmd --permanent --add-service=ssh
      run warn firewall-cmd --reload
      ;;
    *)
      log "no active firewall; nothing to open for TCP 22"
      ;;
  esac
}

reachability_authorize() {
  local ssh_dir="$TARGET_HOME/.ssh" auth_keys="$TARGET_HOME/.ssh/authorized_keys"
  run install -d -m 700 -o "$TARGET_USER" "$ssh_dir"
  # The login group is resolved on the target, where only it is known (ADR-0002).
  run chown "$TARGET_USER": "$ssh_dir"
  if ! machine exists "$auth_keys"; then
    run touch "$auth_keys"
  fi
  run chown "$TARGET_USER": "$auth_keys"
  run chmod 600 "$auth_keys"
  if machine read "$auth_keys" | grep -F "$AGENT_KEY" >/dev/null; then
    log "already authorized"
  else
    printf '%s\n' "$AGENT_KEY" | append_file "$auth_keys"
    log "added to $auth_keys"
  fi
}

reachability_listening() {
  if [ "$DRY_RUN" -eq 1 ]; then
    log "dry run: check on the machine that something listens on TCP 22"
  elif machine listening 22; then
    log "sshd is listening on port 22"
  else
    log "WARNING: nothing is listening on port 22 yet — check: systemctl status ssh"
  fi
}

reachability_tunnel() {
  local tunnel_key=/root/.ssh/id_ed25519_walltunnel hub_host ssh_bin unit_content pub
  hub_host="${HUB#*@}"
  log "reverse tunnel to $HUB"
  if ! machine exists "$tunnel_key"; then
    run install -d -m 700 /root/.ssh
    run ssh-keygen -t ed25519 -N '' -C "wall-tunnel" -f "$tunnel_key"
  fi
  ssh_bin="$(machine command ssh)"
  [ -n "$ssh_bin" ] || ssh_bin=/usr/bin/ssh
  unit_content="$(cat <<UNIT
[Unit]
Description=Reverse SSH tunnel from the wall to the agent hub
After=network-online.target
Wants=network-online.target

[Service]
ExecStart=$ssh_bin -NT -o ExitOnForwardFailure=yes -o ServerAliveInterval=30 -o ServerAliveCountMax=3 -o StrictHostKeyChecking=accept-new -i $tunnel_key -R 2222:localhost:22 $HUB
Restart=always
RestartSec=15

[Install]
WantedBy=multi-user.target
UNIT
)"
  printf '%s\n' "$unit_content" | write_file /etc/systemd/system/wall-tunnel.service
  run chmod 644 /etc/systemd/system/wall-tunnel.service
  run systemctl daemon-reload
  run systemctl enable --now wall-tunnel.service
  log "installed wall-tunnel.service (restarts itself if the link drops)"
  if [ "$DRY_RUN" -eq 0 ]; then
    if machine tcp-reachable "$hub_host" 22; then
      log "this machine can reach $hub_host:22"
    else
      log "WARNING: cannot reach $hub_host:22 from here — the tunnel will retry, but routing or a firewall is the problem"
    fi
  fi
  log "authorize this key on the hub (~/.ssh/authorized_keys), then check the tunnel:"
  pub="$(machine read "$tunnel_key.pub")"
  if [ -n "$pub" ]; then
    printf '%s\n' "$pub"
  else
    log "+ ssh-keygen was only simulated"
  fi
}

reachability_summary() {
  local addr
  log "Done. Connection details:"
  log "host: $(machine hostname)"
  log "user: $TARGET_USER"
  for addr in $(machine addresses); do
    case "$addr" in *:*) continue ;; esac
    log "from $addr:  ssh $TARGET_USER@$addr"
  done
  if [ -n "${HUB:-}" ]; then
    log "via hub:   ssh -p 2222 $TARGET_USER@127.0.0.1   (run on the hub)"
  fi
  log "useful once you are in:"
  log "  systemctl --user status openskylight-kiosk.service"
  log "  journalctl --user -u openskylight-kiosk.service -n 80 --no-pager"
}

reachability_main() {
  parse_reachability_args "$@"
  [ -n "${AGENT_KEY:-}" ] || die "AGENT_KEY is required: pass the public key to authorize, e.g. AGENT_KEY='ssh-ed25519 …' sudo -E ./$SCRIPT_NAME"
  # The seam dispatches on a name built from the environment, so the adapter is
  # proved before the first question — the same guard the Flow's main runs. A
  # published build that inherits MACHINE_ROOT stops here rather than reading a
  # fixture machine while its side effects land on the real one.
  require_machine_adapter
  require_root
  reachability_account
  reachability_ssh_server
  reachability_ssh_enabled
  reachability_firewall
  reachability_authorize
  reachability_listening
  if [ -n "${HUB:-}" ]; then
    reachability_tunnel
  fi
  reachability_summary
}
