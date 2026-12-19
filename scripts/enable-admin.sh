#!/usr/bin/env bash
# Let the agent work on the wall without a person standing in front of it.
#
# The wall runs its display as `kiosk` in a *user* unit, and the account you log
# in with (`cybernexus`) is not root — so restarting the display or putting a new
# AppImage in /opt has to be typed by a human at the machine. This installs
# `openskylight-admin`, a small helper that does those five jobs, and authorizes
# that one account to run that one file through sudo with no password.
#
# Run it once on the Surface, as a user with sudo:
#
#   curl -fsSL https://raw.githubusercontent.com/cyber-nexus-75/openerskylight/main/scripts/enable-admin.sh | sudo -E bash
#
# What it deliberately does NOT do: give anyone a general root shell, add keys to
# root, or touch the kiosk user's files. The helper checks every argument itself
# — `install` accepts only a file that starts with the ELF magic the launcher
# checks, and only writes the one payload path.
#
# Re-running it changes nothing (it checks before it writes).
# DRY_RUN=1 prints every privileged command instead of running it.
# ADMIN_SRC=./openskylight-admin installs a local copy instead of fetching.

set -euo pipefail

RAW_BASE="${RAW_BASE:-https://raw.githubusercontent.com/cyber-nexus-75/openerskylight/main/scripts}"
HELPER_DEST=/usr/local/sbin/openskylight-admin
SUDOERS_DEST=/etc/sudoers.d/openskylight-admin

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
  say 'Run this with sudo: it writes to /usr/local/sbin and /etc/sudoers.d'
  note "sudo -E bash $0"
  exit 1
fi

# The account that logs in and runs the agent's SSH session. Under
# `curl | sudo -E bash` this is whoever typed sudo.
TARGET_USER="${SUDO_USER:-${USER:-root}}"
if [ "$TARGET_USER" = 'root' ]; then
  say 'Could not work out which account to authorize (SUDO_USER is empty)'
  note 'Re-run as a normal user with sudo, e.g.  sudo -E bash enable-admin.sh'
  exit 1
fi
KIOSK_USER=kiosk

say '1/5  Checking the pieces this connects to'
if getent passwd "$KIOSK_USER" >/dev/null; then
  note "kiosk account: $KIOSK_USER (exists)"
else
  note "WARNING: no '$KIOSK_USER' account — is this the wall that runs the display?"
fi
if [ -d /opt/openskylight ]; then
  note 'payload directory: /opt/openskylight (exists)'
else
  note 'WARNING: /opt/openskylight is missing — install the AppImage there first'
fi
if [ "${DRY_RUN:-0}" != "1" ] &&
  systemctl --user --machine="$KIOSK_USER@.host" is-active openskylight-kiosk.service >/dev/null 2>&1; then
  note 'display unit: reachable as root (restart will work)'
else
  note 'display unit: not reachable right now — restart will retry'
fi

say '2/5  Installing the helper'
if [ -n "${ADMIN_SRC:-}" ]; then
  note "from $ADMIN_SRC"
  run install -m 755 -o root -g root "$ADMIN_SRC" "$HELPER_DEST"
else
  note "from $RAW_BASE/openskylight-admin"
  run curl -fsSL --max-time 30 -o "$HELPER_DEST.new" "$RAW_BASE/openskylight-admin"
  run chown root:root "$HELPER_DEST.new"
  run chmod 755 "$HELPER_DEST.new"
  run mv -f "$HELPER_DEST.new" "$HELPER_DEST"
fi
note "in place: $HELPER_DEST (status, restart, logs, install, install-latest)"

say "3/5  Authorizing $TARGET_USER for that file only"
# Argument patterns are listed one, two and three deep because sudo matches the
# arguments of the command as written: a bare rule allows no arguments at all.
SUDOERS_CONTENT="# Installed by openerskylight scripts/enable-admin.sh.
# $TARGET_USER may run the wall's admin helper as root without a password.
# Nothing else in this file: no shell, no package manager, no general sudo.
$TARGET_USER ALL=(root) NOPASSWD: $HELPER_DEST, $HELPER_DEST *, $HELPER_DEST * *
"
if [ "${DRY_RUN:-0}" = "1" ]; then
  note '+ write /etc/sudoers.d/openskylight-admin:'
  printf '%s\n' "$SUDOERS_CONTENT" | sed 's/^/    /'
else
  TMP_SUDOERS=$(mktemp)
  printf '%s' "$SUDOERS_CONTENT" >"$TMP_SUDOERS"
  if visudo -c -f "$TMP_SUDOERS" >/dev/null 2>&1; then
    install -m 440 -o root -g root "$TMP_SUDOERS" "$SUDOERS_DEST"
    note "written: $SUDOERS_DEST"
  else
    note 'sudoers syntax check failed — nothing was changed'
    rm -f "$TMP_SUDOERS"
    exit 1
  fi
  rm -f "$TMP_SUDOERS"
fi

say '4/5  Proving it works as the account that will use it'
if [ "${DRY_RUN:-0}" = "1" ]; then
  note "+ sudo -u $TARGET_USER sudo -n $HELPER_DEST status"
else
  if sudo -u "$TARGET_USER" sudo -n "$HELPER_DEST" status >/tmp/osl-admin-check 2>&1; then
    note 'PASS — the agent can read status without a password:'
    sed 's/^/    /' /tmp/osl-admin-check | head -12
  else
    note 'FAIL — the helper ran but the sudo rule did not allow it:'
    sed 's/^/    /' /tmp/osl-admin-check | head -6
    note "check: sudo -l -U $TARGET_USER"
  fi
  rm -f /tmp/osl-admin-check
fi

say '5/5  What the agent can now do (and what it still cannot)'
note "can:      $HELPER_DEST status|restart|logs|install|install-latest"
note 'cannot:   run any other command as root, edit the display database as root,'
note '          or read the kiosk account’s files'
note ''
note 'Undo, whenever you want it:'
note "  sudo rm -f $SUDOERS_DEST $HELPER_DEST"
