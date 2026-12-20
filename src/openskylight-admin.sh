#!/usr/bin/env bash
# The six things that need root on the wall, and nothing else.
#
# Source file: build.sh publishes this as scripts/openskylight-admin with the
# wall.json declarations (WALL_*) inlined ahead of it, so every fact about the
# wall's layout is declared once, in wall.json, and not re-declared here.
#
# The wall runs its display as the `kiosk` user in a *user* unit, so reading the
# journal and editing settings needs no privilege — but restarting that unit,
# putting a new AppImage in /opt, and reading what the display wrote all sit
# behind root. Handing a remote agent a whole shell as root to do six things is
# a lot of blast radius for a display that a family looks at; this is the six
# things instead. `enable-admin.sh` installs it and authorizes it for one
# account through /etc/sudoers.d.
#
#   openskylight-admin status         what is running, from where, at what version
#   openskylight-admin restart        restart the display service
#   openskylight-admin logs [n]       the unit's journal (default 100 lines)
#   openskylight-admin install PATH   put an AppImage in place, then restart
#   openskylight-admin install-latest download the newest release and do the same
#   openskylight-admin configure PATH install an integrations.env for the boot import
#
# Every argument is checked here rather than trusted from the caller: `install`
# will only write the one payload path, and only from a file that starts with the
# ELF magic the launcher checks — the same magic, from the same wall.json, so
# the two tests cannot drift apart. `configure` will only write the one
# integrations path, and only from a file whose every line is a known
# integration KEY=VALUE — the app imports that file at boot through its own
# connect paths, so the secrets are encrypted inside the kiosk session rather
# than written into its settings database from outside.

set -euo pipefail

KIOSK_USER="$WALL_KIOSK_USER"
PAYLOAD="$WALL_INSTALL_DIR/$WALL_PAYLOAD_FILE"
GOOD="$PAYLOAD$WALL_ROLLBACK_SUFFIX"
UNIT="$WALL_UNIT"
HEALTH="http://127.0.0.1:$WALL_COMPANION_PORT/api/health"
REPO="$WALL_APP_REPO"
INTEGRATIONS="$WALL_INTEGRATIONS_FILE"

say() { printf '\n\033[1m%s\033[0m\n' "$*"; }
note() { printf '  %s\n' "$*"; }
die() {
  printf 'openskylight-admin: %s\n' "$*" >&2
  exit 1
}

[ "$(id -u)" -eq 0 ] || die 'run this through sudo'

# The launcher's own test, from the same declaration: the ELF magic wall.json
# declares is the magic both this check and the generated launcher compare.
elf_ok() { [ "$(head -c 4 "$1" 2>/dev/null | od -An -tx1 | tr -d ' \n')" = "$WALL_ELF_MAGIC" ]; }
sha() { sha256sum "$1" 2>/dev/null | cut -d' ' -f1; }
kiosk_ctl() { systemctl --user --machine="$KIOSK_USER@.host" "$@"; }

# A download in flight, cleaned up however this script exits. Declared here
# rather than inside the command: a trap set on a local variable fires after
# that variable is gone, which is one leaked 160 MB directory per run.
DOWNLOAD_DIR=''
cleanup() { [ -n "$DOWNLOAD_DIR" ] && rm -rf "$DOWNLOAD_DIR"; return 0; }
trap cleanup EXIT

health() {
  curl -fsS --max-time 5 "$HEALTH" 2>/dev/null || printf '{"app":"openskylight","version":"unreachable"}'
}

cmd_status() {
  say 'The display'
  note "health:    $(health)"
  local state
  state=$(kiosk_ctl is-active "$UNIT" 2>/dev/null || echo unknown)
  local restarts
  restarts=$(kiosk_ctl show -p NRestarts --value "$UNIT" 2>/dev/null || echo '?')
  note "unit:      $state ($restarts restarts)"
  say 'The payload it runs from'
  if [ -f "$PAYLOAD" ]; then
    note "file:      $PAYLOAD"
    note "size:      $(stat -c %s "$PAYLOAD") bytes, mtime $(stat -c %y "$PAYLOAD")"
    note "sha256:    $(sha "$PAYLOAD")"
    if elf_ok "$PAYLOAD"; then note 'header:    ELF (the launcher will exec this)'; else note 'header:    NOT ELF — the launcher will refuse and roll back'; fi
  else
    note "missing:   $PAYLOAD"
  fi
  if [ -f "$GOOD" ]; then
    note "rollback:  $(sha "$GOOD")  ($(stat -c %s "$GOOD") bytes)"
  fi
  # The running version and the payload's version are two different facts, and
  # the whole silent-revert failure lived in the gap between them.
  say 'If health is older than the payload'
  note 'the launcher rolled the install back: journalctl | grep "not an AppImage"'
}

cmd_restart() {
  say "Restarting $UNIT"
  kiosk_ctl restart "$UNIT"
  local i
  for i in 1 2 3 4 5 6 7 8 9 10; do
    sleep 2
    local v
    v=$(health)
    case "$v" in
    *unreachable*) note "waiting ($i)" ;;
    *) note "back up: $v"; return 0 ;;
    esac
  done
  note 'nothing answered on the health port after 20s — check:'
  note '  openskylight-admin logs 60'
  return 1
}

cmd_logs() {
  local lines=${1:-100}
  case "$lines" in '' | *[!0-9]*) die "logs takes a line count, not '$lines'" ;; esac
  journalctl --no-pager -n "$lines" "_SYSTEMD_USER_UNIT=$UNIT"
}

cmd_install() {
  local source=${1:-}
  [ -n "$source" ] || die 'install needs the path to an AppImage'
  [ -f "$source" ] || die "no such file: $source"
  elf_ok "$source" ||
    die "$source is not an AppImage (a .deb is a package, not a program) — nothing was changed"
  local size
  size=$(stat -c %s "$source")
  [ "$size" -gt 50000000 ] || die "$source is only $size bytes; that is not a whole build — nothing was changed"

  say "Installing $source"
  note "sha256: $(sha "$source")"
  rm -f "$PAYLOAD$WALL_SWAP_STAGING_SUFFIX" # a previous attempt that died before its rename
  # Beside the target, then a rename: the display's running image keeps its
  # inode, and a half-written copy is never the file the launcher execs.
  install -m 755 -o "$KIOSK_USER" -g "$(id -gn "$KIOSK_USER")" "$source" "$PAYLOAD$WALL_SWAP_STAGING_SUFFIX"
  mv -f "$PAYLOAD$WALL_SWAP_STAGING_SUFFIX" "$PAYLOAD"
  note "in place: $(stat -c %s "$PAYLOAD") bytes, sha256 $(sha "$PAYLOAD")"
  # Keep the rollback copy in step, so a later bad install cannot resurrect this
  # build's predecessor.
  cp -f "$PAYLOAD" "$GOOD"
  printf '%s %s' "$(stat -c %s "$PAYLOAD")" "$(stat -c %Y "$PAYLOAD")" >"$GOOD.stamp"
  note 'rollback copy refreshed'
  cmd_restart
}

cmd_install_latest() {
  command -v curl >/dev/null 2>&1 || die 'curl is needed to download a release'
  say "Asking GitHub for the newest release of $REPO"
  local api url tmp
  api=$(curl -fsSL --max-time 25 "https://api.github.com/repos/$REPO/releases/latest") ||
    die 'could not reach the GitHub API for the newest release'
  url=$(printf '%s' "$api" |
    grep -o '"browser_download_url"[[:space:]]*:[[:space:]]*"[^"]*\.AppImage"' |
    head -1 | sed 's/.*"\(http[^"]*\)"$/\1/')
  [ -n "$url" ] || die 'the newest release has no AppImage asset'
  note "asset:    $(basename "$url")"
  # older runs used a trap on a local, so they left their directory behind
  rm -rf /var/tmp/openskylight-download.*
  DOWNLOAD_DIR=$(mktemp -d /var/tmp/openskylight-download.XXXXXX)
  say 'Downloading it'
  curl -fL --retry 3 --max-time 900 -o "$DOWNLOAD_DIR/update.AppImage" "$url" ||
    die 'the download failed; nothing was changed'
  cmd_install "$DOWNLOAD_DIR/update.AppImage"
}

# The integration keys the app's boot import reads. A file carrying anything
# else is refused whole: this command writes one path, and only from a file
# whose every line it has read.
configure_key_ok() {
  case "$1" in
  CALDAV_URL | CALDAV_USERNAME | CALDAV_PASSWORD | \
  NEXTCLOUD_WEBDAV_URL | NEXTCLOUD_USERNAME | NEXTCLOUD_PASSWORD | \
  IMMICH_URL | IMMICH_API_KEY | \
  HERMES_URL | HERMES_API_KEY | HERMES_MODEL) return 0 ;;
  *) return 1 ;;
  esac
}

cmd_configure() {
  local source=${1:-}
  [ -n "$source" ] || die 'configure needs the path to an integrations.env file'
  [ -f "$source" ] || die "no such file: $source"

  local line key found=0
  while IFS= read -r line || [ -n "$line" ]; do
    # leading whitespace, then blanks and comments are not records
    line="${line#"${line%%[![:space:]]*}"}"
    case "$line" in '' | '#'*) continue ;; esac
    line="${line#export }"
    case "$line" in
    *=*) ;;
    *) die "configure refuses a line that is not KEY=VALUE: '$line' — nothing was changed" ;;
    esac
    key="${line%%=*}"
    configure_key_ok "$key" ||
      die "configure refuses unknown key '$key' — nothing was changed"
    found=1
  done < "$source"
  [ "$found" -eq 1 ] || die 'configure found no integration keys in the file — nothing was changed'

  local group
  group=$(id -gn "$KIOSK_USER" 2>/dev/null || echo "$KIOSK_USER")
  say "Installing integration credentials to $INTEGRATIONS"
  rm -f "$INTEGRATIONS$WALL_SWAP_STAGING_SUFFIX" # a previous attempt that died before its rename
  # Beside the target, then a rename, as with the payload: a half-written file
  # is never the file the boot import reads. Mode 640 group kiosk: root writes
  # it, the display reads it, nobody else does.
  install -D -m 640 -g "$group" "$source" "$INTEGRATIONS$WALL_SWAP_STAGING_SUFFIX"
  mv -f "$INTEGRATIONS$WALL_SWAP_STAGING_SUFFIX" "$INTEGRATIONS"
  note "in place: mode 640, group $group"
  note 'run openskylight-admin restart to load them now (the boot import also reads the file at every start)'
}

case "${1:-}" in
status) cmd_status ;;
restart) cmd_restart ;;
logs) shift; cmd_logs "${1:-}" ;;
install) shift; cmd_install "${1:-}" ;;
install-latest) cmd_install_latest ;;
configure) shift; cmd_configure "${1:-}" ;;
*)
  say 'Usage: openskylight-admin <command>'
  note 'status                  what is running, from where, at what version'
  note 'restart                 restart the display service'
  note 'logs [n]                the unit journal (default 100 lines)'
  note 'install PATH            install an AppImage, then restart'
  note 'install-latest          download the newest release, install it, restart'
  note 'configure PATH          install an integrations.env for the boot import'
  exit 2
  ;;
esac
