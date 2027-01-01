# shellcheck shell=bash
# ── Health endpoint ──────────────────────────────────────────────────────
# The wall's read-only status server, installed as a seam-only Published
# script. health_main is the interface; build.sh emits this module after
# flow-seam.sh as scripts/enable-health.sh, preserving the existing raw URL.
#
# kiosk_user and ensure_linger start in this first consumer's module. The
# staged-install and sudoers procedures moved into the shared seam when Admin
# became their second consumer; Health keeps only its own rule and proof here.

RAW_BASE="${RAW_BASE:-https://raw.githubusercontent.com/cyber-nexus-75/openerskylight/main/scripts}"
SERVER_DEST=/usr/local/sbin/openskylight-health
UNIT_NAME=openskylight-health.service
INSTALLER_DEST=/usr/local/sbin/openskylight-health-install
SUDOERS_DEST=/etc/sudoers.d/openskylight-health-install
HEALTH_PORT="${HEALTH_PORT:-$WALL_HEALTH_PORT}"
KIOSK_USER="${KIOSK_USER:-$WALL_KIOSK_USER}"
KIOSK_HOME=""

health_usage() {
  cat <<USAGE
Usage: sudo $SCRIPT_NAME [-n|--dry-run] [--plan-fail <word>]

Install the read-only wall health endpoint as $KIOSK_USER, on TCP $HEALTH_PORT.

Environment (all optional):
  HEALTH_SRC=PATH       install a local server copy instead of fetching it
  HEALTH_PORT=PORT      override the declared $WALL_HEALTH_PORT
  KIOSK_USER=NAME       override the declared $WALL_KIOSK_USER account
  RAW_BASE=URL          override the published-file base URL
  GRANT_USER=NAME       additionally grant NAME one no-argument root installer

DRY_RUN=0 selects a real run; DRY_RUN=1 remains an alias for --dry-run/-n.
Values other than 0 or 1 are refused. --plan-fail is repeatable and appends,
like every script crossing this seam.
USAGE
}

# The argument scaffold — legacy-DRY_RUN capture, shared flags, -h — is the
# seam's parse_one_run_args; this module has no options of its own beyond them.

# Resolve the account through the Machine, never through a placeholder path.
# The login group is deliberately resolved on the target by chown user:, so no
# group question or guessed group name crosses the seam.
kiosk_user() {
  KIOSK_HOME=""
  machine user "$1" || return 1
  KIOSK_HOME="$(machine home "$1")"
  [ -n "$KIOSK_HOME" ] || return 1
  case "$KIOSK_HOME" in
    /*) return 0 ;;
    *) KIOSK_HOME=""; return 1 ;;
  esac
}

ensure_linger() {
  if machine linger "$1"; then
    log "linger: already on for $1"
    return 0
  fi
  run loginctl enable-linger "$1"
  if [ "$DRY_RUN" -eq 1 ]; then
    log "linger: enable planned for $1 (user manager starts at boot)"
  else
    log "linger: on for $1 (user manager starts at boot)"
  fi
}

# grant_sudoers <account> <installer> <sudoers-dest>
# Health owns this rule and proof; the seam owns staging, visudo and the atomic
# install. The rule names one root-owned file and no arguments.
grant_sudoers() {
  local account="$1" installer="$2" dest="$3"
  require_account_name "$account" "GRANT_USER"
  require_safe_words "$installer" "the installer path"
  install_sudoers "$account" "$dest" <<EOF
# Installed by openerskylight scripts/enable-health.sh (GRANT_USER=$account).
# $account may re-run the wall's health-endpoint installer as root without
# a password. The command is a root-owned copy of the published script and
# takes no arguments — this grants no general root and no shell.
$account ALL=(root) NOPASSWD: $installer ""
EOF
  run sudo -u "$account" sudo -n -l "$installer"
  if [ "$DRY_RUN" -eq 1 ]; then
    log "dry run: the grant proof is planned above; run it on the wall to verify the grant"
  else
    log "PASS — $account can re-run the installer over SSH with no password:"
    log "  ssh <wall> 'sudo -n $installer'"
  fi
  log "to remove the grant: sudo rm -f $dest $installer"
}

health_preflight() {
  local python
  require_account_name "$KIOSK_USER" "KIOSK_USER"
  if [ "$KIOSK_USER" = root ]; then
    die "KIOSK_USER=root is refused: the health endpoint must never run as root"
  fi
  require_safe_words "$HEALTH_PORT" "HEALTH_PORT"
  case "$HEALTH_PORT" in
    ''|*[!0-9]*) die "HEALTH_PORT must be an integer between 1 and 65535" ;;
  esac
  if [ "$HEALTH_PORT" -lt 1 ] || [ "$HEALTH_PORT" -gt 65535 ]; then
    die "HEALTH_PORT must be an integer between 1 and 65535"
  fi

  # Both account checks happen before the first write, including package
  # installation. A dry run refuses a missing account too: placeholder paths
  # would print a plan the real run could never perform (ADR-0002).
  if ! kiosk_user "$KIOSK_USER"; then
    die "no '$KIOSK_USER' account or home — run the bring-up script first, then re-run this"
  fi
  log "kiosk account: $KIOSK_USER (home $KIOSK_HOME)"

  if [ -n "${GRANT_USER:-}" ]; then
    require_account_name "$GRANT_USER" "GRANT_USER"
    case "$GRANT_USER" in
      root)
        die "Refusing GRANT_USER=root: root needs no grant (see SECURITY.md)"
        ;;
      kiosk)
        die "Refusing GRANT_USER=kiosk: the literal kiosk account must never hold sudo rights (see SECURITY.md)"
        ;;
      "$KIOSK_USER")
        die "Refusing GRANT_USER=$GRANT_USER: the service account must not grant itself sudo rights (see SECURITY.md)"
        ;;
    esac
    machine user "$GRANT_USER" \
      || die "GRANT_USER=$GRANT_USER: no such account — nothing will be granted"
    log "remote deploy path: will grant $GRANT_USER one root-owned installer, no arguments"
  fi

  if machine exists "$WALL_INSTALL_DIR"; then
    log "payload directory: $WALL_INSTALL_DIR (exists)"
  else
    log "payload directory: $WALL_INSTALL_DIR is missing — fine on a browser-mode wall"
  fi

  python="$(machine command python3)"
  if [ -n "$python" ]; then
    log "python3: $python"
  else
    log "python3 is missing; installing it"
    case "$(machine package-manager)" in
      pacman) machine_install fatal python ;;
      *) machine_install fatal python3 ;;
    esac
  fi

  if machine listening "$HEALTH_PORT"; then
    log "WARNING: something is already listening on port $HEALTH_PORT — the unit will fail to bind"
  fi
}

health_install_server() {
  local staging="$SERVER_DEST$WALL_SWAP_STAGING_SUFFIX"
  if [ -n "${HEALTH_SRC:-}" ]; then
    log "from $HEALTH_SRC"
    run cp "$HEALTH_SRC" "$staging"
    install_staged "$staging" "$SERVER_DEST" 755 root python3 -m py_compile
  else
    log "from $RAW_BASE/openskylight-health"
    fetch_and_install "$RAW_BASE/openskylight-health" "$SERVER_DEST" 755 root python3 -m py_compile
  fi
}

# The unit's content, emitted pure so the live-image generator
# (iso/generate-live.sh) bakes the same bytes into the image's includes — one
# writer for what the health unit says, whether enable-health.sh installs it on
# a flowed wall or a live build places it.
health_unit_lines() {
  cat <<UNIT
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
}

health_user_unit() {
  local config_dir="$KIOSK_HOME/.config"
  local systemd_dir="$config_dir/systemd"
  local unit_dir="$systemd_dir/user"
  local staging="$unit_dir/$UNIT_NAME$WALL_SWAP_STAGING_SUFFIX"
  ensure_linger "$KIOSK_USER"
  require_safe_words "$SERVER_DEST" "the health server path"
  require_safe_words "$KIOSK_HOME" "the kiosk home"

  # Name only the directories this installer owns; never reown the kiosk
  # user's whole .config tree or force modes on existing, hardened directories.
  # The login group resolves on the target.
  run mkdir -p "$config_dir" "$systemd_dir" "$unit_dir"
  run chown "$KIOSK_USER": "$config_dir" "$systemd_dir" "$unit_dir"
  # Process substitution, not a pipe: write_file must run in this shell so a
  # fatal write still dies the run.
  write_file "$staging" < <(health_unit_lines)
  install_staged "$staging" "$unit_dir/$UNIT_NAME" 644 "$KIOSK_USER"
  run systemctl --user --machine="$KIOSK_USER@.host" daemon-reload
  run systemctl --user --machine="$KIOSK_USER@.host" enable --now "$UNIT_NAME"
  if [ "$DRY_RUN" -eq 1 ]; then
    log "dry run: enable $UNIT_NAME as $KIOSK_USER on the wall"
  else
    log "enabled $UNIT_NAME as $KIOSK_USER (restarts itself if it ever exits)"
  fi
}

health_firewall() {
  # Active-firewall failure is fatal: without the port open, the endpoint this
  # script exists to publish is not reachable. Installed-but-inactive always
  # plans the allow under warn inside firewall_open, fixing the old ufw-status
  # prose check that planned nothing.
  firewall_open "$(machine firewall)" "$HEALTH_PORT" fatal
}

health_prove() {
  local answered="" attempt
  if [ "$DRY_RUN" -eq 1 ]; then
    log "dry run: check on the wall that $UNIT_NAME is active and http://127.0.0.1:$HEALTH_PORT/health answers 200"
    return 0
  fi
  if ! machine unit-active "$KIOSK_USER" "$UNIT_NAME"; then
    die "$UNIT_NAME is not active — check: systemctl --user --machine=$KIOSK_USER@.host status $UNIT_NAME"
  fi
  for attempt in 1 2 3 4 5 6 7 8 9 10; do
    answered="$(machine fetch "http://127.0.0.1:$HEALTH_PORT/health" 3)"
    if [ -n "$answered" ]; then
      break
    fi
    sleep 1
  done
  if [ -z "$answered" ]; then
    die "nothing answered on port $HEALTH_PORT after 10 attempts — check: systemctl --user --machine=$KIOSK_USER@.host status $UNIT_NAME; journalctl --user --machine=$KIOSK_USER@.host -u $UNIT_NAME -n 20 --no-pager"
  fi
  log "PASS — the endpoint answers:"
  printf '%s\n' "$answered" | sed 's/^/    /' | head -20
}

health_grant() {
  fetch_and_install "$RAW_BASE/enable-health.sh" "$INSTALLER_DEST" 755 root bash -n
  grant_sudoers "$GRANT_USER" "$INSTALLER_DEST" "$SUDOERS_DEST"
}

health_summary() {
  local addr
  log "Done. Point the monitor at it:"
  for addr in $(machine addresses); do
    case "$addr" in *:*) continue ;; esac
    log "http://$addr:$HEALTH_PORT/health"
  done
  log ""
  log "Uptime Kuma: add an HTTP monitor on that URL — it alerts on any answer"
  log "that is not 200, and the JSON says which fact is wrong."
  log "Nestwatch: poll the same URL; 'status' is ok / degraded / down / unknown."
}

health_main() {
  parse_one_run_args health_usage "$@"
  require_machine_adapter
  require_root

  log "1/5  Checking the pieces this connects to"
  health_preflight
  log "2/5  Installing the server"
  health_install_server
  log "3/5  Keeping it on at boot, as the kiosk user"
  health_user_unit
  log "4/5  Opening the port in the firewall"
  health_firewall
  log "5/5  Proving it answers"
  health_prove

  if [ -n "${GRANT_USER:-}" ]; then
    log "Optional  Remote deploy path for $GRANT_USER"
    health_grant
  fi
  health_summary
  summarize_records
}
