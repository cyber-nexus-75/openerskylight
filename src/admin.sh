# shellcheck shell=bash
# ── Admin installer ──────────────────────────────────────────────────────
# The six privileged wall jobs, installed for one login account as a seam-only
# Published script. admin_main is the interface; build.sh emits this module
# after flow-seam.sh as scripts/enable-admin.sh, preserving the existing raw
# URL. The generated openskylight-admin helper remains a separate root tool.
#
# Admin is the second consumer of the seam's staged-install and sudoers
# procedures. Its interface keeps what is genuinely Admin's: the target
# account, warning-based preflight, argument-bearing rule and nonfatal proof.

RAW_BASE="${RAW_BASE:-https://raw.githubusercontent.com/cyber-nexus-75/openerskylight/main/scripts}"
HELPER_DEST=/usr/local/sbin/openskylight-admin
SUDOERS_DEST=/etc/sudoers.d/openskylight-admin
KIOSK_USER="$WALL_KIOSK_USER"
TARGET_USER=""

admin_usage() {
  cat <<USAGE
Usage: sudo $SCRIPT_NAME [-n|--dry-run] [--plan-fail <word>]

Install openskylight-admin and authorize the invoking account for that one file.

Environment (all optional):
  ADMIN_SRC=PATH       install a local helper copy instead of fetching it
  RAW_BASE=URL         override the published-file base URL
  SUDO_USER=NAME       override the account to authorize (default: sudo invoker)

DRY_RUN=0 selects a real run; DRY_RUN=1 remains an alias for --dry-run/-n.
Values other than 0 or 1 are refused. --plan-fail is repeatable and appends,
like every script crossing this seam.
USAGE
}

parse_admin_args() {
  local n
  case "${OSL_DRY_RUN_ENV:-0}" in
    0) ;;
    1) DRY_RUN=1 ;;
    *) die "DRY_RUN must be 0 or 1 (use --dry-run/-n)" ;;
  esac
  while [ $# -gt 0 ]; do
    n=0
    parse_common_flags "$@" || n=$?
    if [ "$n" -gt 0 ]; then
      shift "$n"
      continue
    fi
    case "$1" in
      -h|--help) admin_usage; exit 0 ;;
      *) die "unknown argument $1 (try --help)" ;;
    esac
  done
}

admin_preflight() {
  # The account that logs in and runs the agent's SSH session. Under
  # `curl | sudo -E bash` this is whoever typed sudo. Every refusal happens
  # before the helper or sudoers file can change.
  TARGET_USER="${SUDO_USER:-${USER:-root}}"
  require_account_name "$TARGET_USER" "SUDO_USER"
  case "$TARGET_USER" in
    root)
      if [ -n "${SUDO_USER:-}" ]; then
        die "Refusing SUDO_USER=root: root needs no grant"
      fi
      die "could not work out which account to authorize (SUDO_USER is empty); re-run as a normal user with sudo"
      ;;
    kiosk|"$KIOSK_USER")
      die "Refusing SUDO_USER=$TARGET_USER: the kiosk account must never hold sudo rights"
      ;;
  esac
  machine user "$TARGET_USER" \
    || die "SUDO_USER=$TARGET_USER: no such account — nothing will be granted"
  require_safe_words "$HELPER_DEST" "the helper path"
  require_safe_words "$SUDOERS_DEST" "the sudoers path"
  log "target account: $TARGET_USER"

  # These are warnings, not Health's fatal preflight: the helper can be installed
  # before the display exists, and its restart command retries later.
  if machine user "$KIOSK_USER"; then
    log "kiosk account: $KIOSK_USER (exists)"
  else
    log "WARNING: no '$KIOSK_USER' account — is this the wall that runs the display?"
  fi
  if machine exists "$WALL_INSTALL_DIR"; then
    log "payload directory: $WALL_INSTALL_DIR (exists)"
  else
    log "WARNING: $WALL_INSTALL_DIR is missing — install the AppImage there first"
  fi
  if machine unit-active "$KIOSK_USER" "$WALL_UNIT"; then
    log "display unit: active (restart will work)"
  else
    # A non-root dry run may not be allowed to read the kiosk user's manager.
    # Lack of an affirmative answer is not proof that the unit is inactive.
    log "display unit: not active or not readable — restart will retry"
  fi
}

admin_install_helper() {
  local staging="$HELPER_DEST$WALL_SWAP_STAGING_SUFFIX"
  if [ -n "${ADMIN_SRC:-}" ]; then
    log "from $ADMIN_SRC"
    run cp "$ADMIN_SRC" "$staging"
    install_staged "$staging" "$HELPER_DEST" 755 root bash -n
  else
    log "from $RAW_BASE/openskylight-admin"
    fetch_and_install "$RAW_BASE/openskylight-admin" "$HELPER_DEST" 755 root bash -n
  fi
  log "helper: $HELPER_DEST (status, restart, logs, install, install-latest, configure)"
}

admin_grant() {
  # Argument patterns are listed zero, one and two deep because sudo matches
  # the arguments of the command as written: a bare rule allows no arguments.
  # The helper validates every command and argument itself.
  install_sudoers "$TARGET_USER" "$SUDOERS_DEST" <<EOF
# Installed by openerskylight scripts/enable-admin.sh.
# $TARGET_USER may run the wall's admin helper as root without a password.
# Nothing else in this file: no shell, no package manager, no general sudo.
$TARGET_USER ALL=(root) NOPASSWD: $HELPER_DEST, $HELPER_DEST *, $HELPER_DEST * *
EOF
}

admin_proof() {
  local before after
  if [ "$DRY_RUN" -eq 1 ]; then
    run warn sudo -u "$TARGET_USER" sudo -n "$HELPER_DEST" status
    log "dry run: the status proof is planned above; run it on the wall to verify the grant"
    return 0
  fi

  # warn deliberately carries on, so its return status cannot distinguish the
  # proof's outcome. Read the same run record the sign-off reads: a new failure
  # record means FAIL; no new failure means the command answered successfully.
  before="$(run_records_of fail | wc -l | tr -d ' ')"
  run warn sudo -u "$TARGET_USER" sudo -n "$HELPER_DEST" status
  after="$(run_records_of fail | wc -l | tr -d ' ')"
  if [ "$after" -eq "$before" ]; then
    log "PASS — $TARGET_USER can read status without a password"
  else
    log "FAIL — the sudo rule did not allow the status proof"
    log "check: sudo -l -U $TARGET_USER"
  fi
}

admin_summary() {
  log "can:      $HELPER_DEST status|restart|logs|install|install-latest|configure"
  log "cannot:   run any other command as root, edit the display database as root,"
  log "          or read the kiosk account’s files"
  log ""
  log "Undo, whenever you want it:"
  log "  sudo rm -f $SUDOERS_DEST $HELPER_DEST"
}

admin_main() {
  parse_admin_args "$@"
  require_machine_adapter
  require_root

  log "1/5  Checking the pieces this connects to"
  admin_preflight
  log "2/5  Installing the helper"
  admin_install_helper
  log "3/5  Authorizing $TARGET_USER for that file only"
  admin_grant
  log "4/5  Proving it works as the account that will use it"
  admin_proof
  log "5/5  What the agent can now do (and what it still cannot)"
  admin_summary
  summarize_records
}
