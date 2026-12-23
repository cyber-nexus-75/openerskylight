# shellcheck shell=bash
# ── Reachability ─────────────────────────────────────────────────────────
# Making the wall reachable over SSH (GLOSSARY: Reachability, Tunnel): a one-run,
# idempotent procedure a human performs, not a step of the bring-up (ADR-0009).
# Seam-only by decision — every host read is a Machine question, every side
# effect crosses run/step_write with a policy word, and the Plan records are the
# review surface the suite pins. No Check table, no Fact store, no step table:
# those are the Flow's depth for a repeatable bring-up, and this is five
# procedural steps plus an optional Tunnel. The seam itself is flow-seam.sh,
# emitted before this module by build.sh (ADR-0010).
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

DRY_RUN=0 selects a real run; DRY_RUN=1 remains an alias for --dry-run/-n.
Values other than 0 or 1 are refused.
USAGE
}

parse_reachability_args() {
  local n
  case "${OSL_DRY_RUN_ENV:-0}" in
    0) ;;
    1) DRY_RUN=1 ;;
    *) die "DRY_RUN must be 0 or 1 (use --dry-run/-n)" ;;
  esac
  while [ $# -gt 0 ]; do
    # The shared flags come from the seam, so --plan-fail means here what it
    # means in the Flow: repeatable, appending.
    n=0
    parse_common_flags "$@" || n=$?
    if [ "$n" -gt 0 ]; then
      shift "$n"
      continue
    fi
    case "$1" in
      -h|--help) reachability_usage; exit 0 ;;
      *) die "unknown argument $1 (try --help)" ;;
    esac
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
    return 0
  fi
  # Which package provides the server differs per manager; the argv does not —
  # machine_install owns it, and the machine answers which manager there is.
  case "$(machine package-manager)" in
    pacman) machine_install fatal openssh ;;
    *)      machine_install fatal openssh-server ;;
  esac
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
  # The state→action mapping is the seam's firewall_open, shared with the Flow's
  # configure_firewall — the two copies had already diverged. Reachability owns
  # the policy for an active firewall: without the port open, the run has not
  # done the one thing it exists to do.
  firewall_open "$(machine firewall)" 22 fatal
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
  # HUB and the ssh binary are interpolated into the unit's ExecStart, which
  # systemd executes: the seam's charset guard applies before anything is written.
  require_safe_words "$HUB" "HUB"
  log "reverse tunnel to $HUB"
  if ! machine exists "$tunnel_key"; then
    run install -d -m 700 /root/.ssh
    run ssh-keygen -t ed25519 -N '' -C "wall-tunnel" -f "$tunnel_key"
  fi
  ssh_bin="$(machine command ssh)"
  [ -n "$ssh_bin" ] || ssh_bin=/usr/bin/ssh
  require_safe_words "$ssh_bin" "the ssh binary path"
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
  # The sign-off derives from the run's own record, like every Published
  # script's: what was performed, what degraded, what was declined.
  summarize_records
}
