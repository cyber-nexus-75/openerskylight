#!/usr/bin/env bash
# Generated from src/adapter-arch.sh and src/flow.sh by build.sh. Edit those files, not this one.
set -euo pipefail

# OpenSkyLight Linux kiosk bring-up for Microsoft Surface devices on CachyOS/Arch.
#
# Arch-family adapter: pacman + the linux-surface pacman repo, the firmware
# Secure Boot efivar for enrollment, fuse2 for the AppImage, chromium for the
# web kiosk, SDDM (or LightDM) for autologin.
#
# Targets: CachyOS / Arch Linux, x86_64, X11.

PACMAN_CONF="/etc/pacman.conf"
SURFACE_KEY_ID="56C464BAAC421453"
SURFACE_KEY_TMP="/tmp/linux-surface-key.asc"
SURFACE_REPO_BLOCK="[linux-surface]
Server = https://pkg.surfacelinux.com/arch/"
# linux-firmware-marvell: WiFi firmware for Surface Pro 4/5/6, Book 1/2, Laptop 1/2.
SURFACE_PACKAGES=(linux-surface linux-surface-headers iptsd intel-microcode linux-firmware-marvell)

adapter_guard() {
  local os_release="${OS_RELEASE_FILE:-/etc/os-release}"
  [ -r "$os_release" ] || die "$os_release missing; unsupported system"
  # shellcheck source=/dev/null
  . "$os_release"
  case "${ID:-}" in
    cachyos|arch) : ;;
    *)
      case " ${ID_LIKE:-} " in
        *" arch "*|*" archlinux "*) : ;;
        *) die "unsupported distro: ${ID:-unknown}; this port targets CachyOS / Arch Linux" ;;
      esac
      ;;
  esac
  command -v pacman >/dev/null 2>&1 || die "pacman not found"
}

adapter_add_surface_repo() {
  log "Adding the linux-surface pacman repository"
  if grep -q '^\[linux-surface\]' "$PACMAN_CONF" 2>/dev/null; then
    log "linux-surface repo already present in $PACMAN_CONF"
  else
    append_file "$PACMAN_CONF" <<EOF

$SURFACE_REPO_BLOCK
EOF
  fi
  log "Importing and locally signing the linux-surface signing key"
  run curl -fsSL "$SURFACE_KEY_URL" -o "$SURFACE_KEY_TMP"
  run pacman-key --add "$SURFACE_KEY_TMP"
  run rm -f "$SURFACE_KEY_TMP"
  run pacman-key --finger "$SURFACE_KEY_ID"
  run pacman-key --lsign-key "$SURFACE_KEY_ID"
}

adapter_install_surface_kernel() {
  log "Syncing and upgrading the system, then installing linux-surface kernel and iptsd"
  run pacman -Syu --noconfirm
  run pacman -S --needed --noconfirm "${SURFACE_PACKAGES[@]}"
  log "Camera firmware (best effort; Intel camera models):"
  run pacman -S --needed --noconfirm linux-firmware-intel \
    || log "warning: linux-firmware-intel not available; camera firmware skipped"
  # libwacom-surface lives in the AUR. AUR helpers must not run as root.
  if [ -n "${SUDO_USER:-}" ] && command -v paru >/dev/null 2>&1; then
    log "Installing libwacom-surface from the AUR (paru, as user '$SUDO_USER')"
    run sudo -u "$SUDO_USER" -- paru -S --needed --noconfirm libwacom-surface \
      || log "warning: libwacom-surface install failed; touch/pen still work via iptsd"
  else
    log "warning: paru not found or not run through sudo; libwacom-surface (AUR) skipped"
  fi
  adapter_refresh_bootloader
}

adapter_refresh_bootloader() {
  if command -v grub-mkconfig >/dev/null 2>&1 && [ -e /boot/grub/grub.cfg ]; then
    log "Regenerating GRUB configuration"
    run grub-mkconfig -o /boot/grub/grub.cfg \
      || log "warning: grub-mkconfig failed; verify the linux-surface entry in the boot menu"
  elif command -v limine-update >/dev/null 2>&1; then
    log "Regenerating Limine entries (limine-update)"
    run limine-update \
      || log "warning: limine-update failed; verify /boot/limine.conf lists the linux-surface kernel"
  else
    log "No GRUB/Limine config found; assuming systemd-boot or automatic entries"
    log "Verify at the boot menu that the linux-surface kernel is listed and selected"
  fi
}

adapter_install_package() {
  run pacman -S --needed --noconfirm "$@"
}

adapter_secure_boot_state() {
  if [ "$DRY_RUN" -eq 1 ]; then
    SECURE_BOOT_STATE="unknown"
    return 0
  fi
  local f
  for f in /sys/firmware/efi/efivars/SecureBoot-*; do
    [ -e "$f" ] || continue
    if [ "$(od -An -tu1 -j4 -N1 "$f" 2>/dev/null | tr -d '[:space:]')" = "1" ]; then
      SECURE_BOOT_STATE="enabled"
    else
      SECURE_BOOT_STATE="disabled"
    fi
    return 0
  done
  SECURE_BOOT_STATE="disabled"
}

adapter_mok_notice() {
  log "IMPORTANT: at the next reboot, the blue MOK Manager asks you to enroll the linux-surface key."
  log "Use the one-time enrollment instructions (and password) the package printed during install."
  log "If you missed them: reinstall the package (pacman -S $MOK_PACKAGE) and reboot to trigger it again."
}

adapter_install_appimage_runtime() {
  adapter_install_package fuse2 \
    || log "warning: fuse2 not installable; the AppImage may need --appimage-extract-and-run"
}

adapter_install_browser() {
  adapter_install_package chromium \
    || die "could not install chromium"
  if [ "$DRY_RUN" -eq 1 ]; then
    CHROMIUM_BIN="/usr/bin/chromium"
  else
    CHROMIUM_BIN="$(command -v chromium)"
    [ -n "$CHROMIUM_BIN" ] || die "chromium binary not found after install"
  fi
  log "Chromium at $CHROMIUM_BIN"
}

adapter_configure_autologin() {
  local user="$1" session="" first conf_dir
  # The kiosk runs an X11 session; /usr/share/xsessions contains X11 sessions only.
  if [ -d /usr/share/xsessions ]; then
    first="$(find /usr/share/xsessions -maxdepth 1 -name '*.desktop' -printf '%f\n' | sort | head -n1)"
    if [ -n "$first" ]; then
      session="${first%.desktop}"
    fi
  fi
  if [ -z "$session" ]; then
    if [ "$DRY_RUN" -eq 1 ]; then
      session="plasma-x11"
      log "warning: no X11 session found; dry-run assumes $session"
    else
      die "no X11 session found in /usr/share/xsessions; install one (e.g. plasma-x11-session or xfce4) — the kiosk targets X11, not Wayland"
    fi
  fi
  log "Autologin session: $session"

  if command -v sddm >/dev/null 2>&1 || [ "$DRY_RUN" -eq 1 ]; then
    log "Configuring SDDM autologin"
    conf_dir="/etc/sddm.conf.d"
    run mkdir -p "$conf_dir"
    write_file "$conf_dir/70-openskylight-kiosk.conf" <<EOF
[Autologin]
User=$user
Session=$session
EOF
  elif [ -d /etc/lightdm ]; then
    log "Configuring LightDM autologin"
    conf_dir="/etc/lightdm/lightdm.conf.d"
    run mkdir -p "$conf_dir"
    write_file "$conf_dir/70-openskylight-kiosk.conf" <<EOF
[Seat:*]
autologin-user=$user
autologin-user-timeout=0
autologin-session=$session
EOF
  else
    die "neither SDDM nor LightDM found; install sddm for autologin"
  fi
}

# Shared bring-up flow, concatenated after a port adapter by build.sh.
#
# The adapter supplies the platform half of the seam: adapter_guard,
# adapter_add_surface_repo, adapter_install_surface_kernel,
# adapter_install_package, adapter_secure_boot_state, adapter_mok_notice,
# adapter_install_appimage_runtime, adapter_install_browser and
# adapter_configure_autologin. Everything below is platform-neutral.

SCRIPT_NAME="$(basename "$0")"
SURFACE_KEY_URL="https://raw.githubusercontent.com/linux-surface/linux-surface/master/pkg/keys/surface.asc"
MOK_PACKAGE="linux-surface-secureboot-mok"
INSTALL_DIR="/opt/openskylight"
DEFAULT_KIOSK_USER="kiosk"
DEFAULT_APPIMAGE_REPO="cyber-nexus-75/OpenSkyLight"
GITHUB_API="https://api.github.com"
COMPANION_PORT=8420
APPIMAGE_URL=""
APPIMAGE_REPO=""
KIOSK_URL=""
CHROMIUM_BIN=""
SECURE_BOOT_STATE=""
KIOSK_USER="$DEFAULT_KIOSK_USER"
WITH_KERNEL=1
WITH_MOK=1
WITH_AUTOLOGIN=1
WITH_FIREWALL=1
DRY_RUN=0

log() { printf '[%s] %s\n' "$SCRIPT_NAME" "$*"; }

die() { printf '[%s] ERROR: %s\n' "$SCRIPT_NAME" "$*" >&2; exit 1; }

# Security: APPIMAGE_URL/KIOSK_URL/APPIMAGE_REPO/KIOSK_USER are interpolated
# into generated shell scripts (the kiosk launcher and the systemd unit Exec
# line), where quoting alone is not a sufficient defense. Restrict them to a
# strict safe character set up front (defense in depth against command
# injection through the --appimage/--kiosk-url/--appimage-repo/--kiosk-user
# arguments, e.g. from a copy-pasted command line).
# Allowed: letters, digits and . _ ~ : / ? # @ ! % = -
# (explicitly excludes brackets, quotes, backslash, $, backtick, ;, &, |,
# <, >, ( ), commas, plus signs and all whitespace).
url_is_safe() {
  case "$1" in
    *[!A-Za-z0-9._~:/?#@!%=-]*) return 1 ;;
    *) return 0 ;;
  esac
}

# One machine-readable record per action, so tests assert on argv not prose.
plan() {
  local kind="$1"
  shift
  printf 'plan\t%s' "$kind"
  printf '\t%s' "$@"
  printf '\n'
}

run() {
  if [ "$DRY_RUN" -eq 1 ]; then
    plan exec "$@"
    return 0
  fi
  "$@"
}

# Write stdin to a file, or just print the content in dry-run mode.
write_file() {
  local dest="$1"
  if [ "$DRY_RUN" -eq 1 ]; then
    plan write "$dest"
    sed 's/^/    /'
  else
    cat > "$dest"
  fi
}

# Append stdin to a file, or just print the content in dry-run mode.
append_file() {
  local dest="$1"
  if [ "$DRY_RUN" -eq 1 ]; then
    plan append "$dest"
    sed 's/^/    /'
  else
    cat >> "$dest"
  fi
}

usage() {
  cat <<EOF
Usage: sudo ./$SCRIPT_NAME (--appimage <url> | --appimage-repo <owner/repo> | --kiosk-url <url>) [options]

Payload (exactly one):
  --appimage <url>        https URL of the OpenSkyLight .AppImage (GitHub Releases asset) — run the app locally
  --appimage-repo <r>     owner/repo to auto-resolve the latest .AppImage release from (default: $DEFAULT_APPIMAGE_REPO)
  --kiosk-url <url>       http(s) URL of a server-hosted OpenSkyLight web app (npm run start:server on the server) — the device opens it in a browser kiosk

Options:
  --kiosk-user <name>     Autologin account (default: kiosk, created if missing)
  --skip-kernel           Do not add the linux-surface repo or install the kernel (for an already-converted machine)
  --skip-mok              Do not enroll the linux-surface Secure Boot key
  --skip-autologin        Do not configure the display manager autologin or the autostart entry
  --skip-firewall         Do not open the companion web app port (TCP 8420)
  --dry-run, -n           Print the plan (one tab-separated record per action) without modifying the system
  -h, --help              Show this help
EOF
}

parse_args() {
  while [ $# -gt 0 ]; do
    case "$1" in
      --appimage)
        [ $# -ge 2 ] || die "--appimage needs a URL"
        APPIMAGE_URL="$2"
        shift 2
        ;;
      --appimage-repo)
        [ $# -ge 2 ] || die "--appimage-repo needs owner/repo"
        APPIMAGE_REPO="$2"
        shift 2
        ;;
      --kiosk-url)
        [ $# -ge 2 ] || die "--kiosk-url needs a URL"
        KIOSK_URL="$2"
        shift 2
        ;;
      --kiosk-user)
        [ $# -ge 2 ] || die "--kiosk-user needs a name"
        KIOSK_USER="$2"
        shift 2
        ;;
      --skip-kernel)
        WITH_KERNEL=0
        shift
        ;;
      --skip-mok)
        WITH_MOK=0
        shift
        ;;
      --skip-autologin)
        WITH_AUTOLOGIN=0
        shift
        ;;
      --skip-firewall)
        WITH_FIREWALL=0
        shift
        ;;
      --dry-run|-n)
        DRY_RUN=1
        shift
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      *)
        usage >&2
        die "unknown option: $1"
        ;;
    esac
  done
  if [ -n "$APPIMAGE_URL" ] && [ -n "$APPIMAGE_REPO" ]; then
    die "--appimage and --appimage-repo are mutually exclusive"
  fi
  if { [ -n "$APPIMAGE_URL" ] || [ -n "$APPIMAGE_REPO" ]; } && [ -n "$KIOSK_URL" ]; then
    usage >&2
    die "pass only one of --appimage/--appimage-repo or --kiosk-url"
  fi
  if [ -n "$APPIMAGE_URL" ]; then
    case "$APPIMAGE_URL" in
      https://*.AppImage) : ;;
      *) die "--appimage must be an https URL ending in .AppImage" ;;
    esac
    url_is_safe "$APPIMAGE_URL" \
      || die "--appimage URL contains characters that are not allowed (URL-safe charset only)"
  elif [ -n "$APPIMAGE_REPO" ]; then
    printf '%s' "$APPIMAGE_REPO" | grep -qE '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$' \
      || die "--appimage-repo must be owner/repo (letters, digits, '.', '_', '-' only)"
  elif [ -n "$KIOSK_URL" ]; then
    case "$KIOSK_URL" in
      http://*|https://*) : ;;
      *) die "--kiosk-url must be an http(s) URL" ;;
    esac
    url_is_safe "$KIOSK_URL" \
      || die "--kiosk-url contains characters that are not allowed (URL-safe charset only)"
  else
    usage >&2
    die "one of --appimage, --appimage-repo or --kiosk-url is required"
  fi
  # KIOSK_USER is interpolated into useradd/chown/systemd paths as root.
  printf '%s' "$KIOSK_USER" | grep -qE '^[a-z_][a-z0-9_-]*$' \
    || die "--kiosk-user must be a plain lowercase account name (letters, digits, '_', '-')"
}

require_root() {
  if [ "$DRY_RUN" -eq 1 ]; then
    log "Dry-run mode: no changes will be made"
    return
  fi
  [ "$(id -u)" -eq 0 ] || die "run with sudo (or pass --dry-run to preview changes)"
}

detect_distro() {
  adapter_guard
  log "Detected ${PRETTY_NAME:-$ID}"
}

enroll_mok() {
  if [ "$WITH_MOK" -eq 0 ]; then
    log "Skipping Secure Boot key enrollment (--skip-mok)"
    return
  fi
  adapter_secure_boot_state
  case "$SECURE_BOOT_STATE" in
    enabled)
      log "Secure Boot is enabled; enrolling the linux-surface signing key"
      adapter_install_package "$MOK_PACKAGE" \
        || die "could not install $MOK_PACKAGE; disable Secure Boot in the firmware or enroll the key manually"
      adapter_mok_notice
      ;;
    disabled)
      log "Secure Boot is disabled; skipping MOK enrollment"
      ;;
    *)
      log "Secure Boot state is unreadable without touching the system; would enroll the key if enabled"
      adapter_mok_notice
      ;;
  esac
}

resolve_appimage_url() {
  if [ -n "$APPIMAGE_URL" ]; then
    log "Using explicit AppImage URL"
    return
  fi
  local repo="${APPIMAGE_REPO:-$DEFAULT_APPIMAGE_REPO}"
  log "Resolving latest AppImage from GitHub Releases: $repo"
  if [ "$DRY_RUN" -eq 1 ]; then
    APPIMAGE_URL="https://dry-run.invalid/openskylight.AppImage"
    log "Dry-run: would query $GITHUB_API/repos/$repo/releases/latest for the .AppImage asset"
    return
  fi
  local url
  url="$(curl -fsSL "$GITHUB_API/repos/$repo/releases/latest" \
    | grep -oE '"browser_download_url":\s*"[^"]+\.AppImage"' \
    | head -n1 \
    | sed -E 's/.*"(https:[^"]+)"$/\1/')" || true
  [ -n "$url" ] || die "no .AppImage asset found in the latest release of $repo; build one or pass --appimage"
  APPIMAGE_URL="$url"
  log "Latest AppImage: $APPIMAGE_URL"
}

configure_firewall() {
  if [ "$WITH_FIREWALL" -eq 0 ]; then
    log "Skipping firewall configuration (--skip-firewall)"
    return
  fi
  if command -v ufw >/dev/null 2>&1; then
    log "Allowing companion web app on TCP $COMPANION_PORT (ufw)"
    run ufw allow "$COMPANION_PORT/tcp" comment "OpenSkyLight companion" \
      || log "warning: could not open port $COMPANION_PORT in ufw"
    return
  fi
  if command -v firewall-cmd >/dev/null 2>&1; then
    log "Allowing companion web app on TCP $COMPANION_PORT (firewalld)"
    run firewall-cmd --add-port="$COMPANION_PORT/tcp" \
      && run firewall-cmd --permanent --add-port="$COMPANION_PORT/tcp" \
      || log "warning: could not open port $COMPANION_PORT in firewalld"
    return
  fi
  log "No firewall detected; nothing to open for TCP $COMPANION_PORT"
}

install_appimage() {
  log "Installing AppImage to $INSTALL_DIR"
  adapter_install_appimage_runtime
  run mkdir -p "$INSTALL_DIR"
  run curl -fsSL "$APPIMAGE_URL" -o "$INSTALL_DIR/openskylight.AppImage"
  run chmod 755 "$INSTALL_DIR/openskylight.AppImage"
}

# Server mode: the app runs on another machine (npm run start:server there);
# this device just boots into a fullscreen browser pointed at it.
install_browser_kiosk() {
  log "Installing Chromium for the web kiosk ($KIOSK_URL)"
  adapter_install_browser
}

# Install a systemd user unit that supervises the kiosk process with
# Restart=always, so a crashed display comes back on its own.
# Returns non-zero if the user manager is unavailable, so the caller can
# fall back to the XDG autostart entry.
install_kiosk_unit() {
  local unit_dir="/home/$KIOSK_USER/.config/systemd/user"
  local kiosk_group uid
  kiosk_group="$(id -gn "$KIOSK_USER" 2>/dev/null || echo "$KIOSK_USER")"
  uid="$(id -u "$KIOSK_USER" 2>/dev/null || echo 1000)"
  run mkdir -p "$unit_dir"
  write_file "$unit_dir/openskylight-kiosk.service" <<EOF
[Unit]
Description=OpenSkyLight Kiosk
After=graphical-session.target

[Service]
Type=simple
ExecStart=/usr/local/bin/openskylight-kiosk
Restart=always
RestartSec=3

[Install]
WantedBy=default.target
EOF
  run chown -R "$KIOSK_USER:$kiosk_group" "/home/$KIOSK_USER/.config"
  run loginctl enable-linger "$KIOSK_USER"
  run runuser -u "$KIOSK_USER" -- env XDG_RUNTIME_DIR="/run/user/$uid" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" systemctl --user enable openskylight-kiosk.service
}

configure_kiosk() {
  if [ "$WITH_AUTOLOGIN" -eq 0 ]; then
    log "Skipping autologin and autostart (--skip-autologin)"
    return
  fi

  if ! id "$KIOSK_USER" >/dev/null 2>&1; then
    log "Creating kiosk user '$KIOSK_USER'"
    run useradd -m -s /bin/bash "$KIOSK_USER"
    run usermod -aG video,audio,input "$KIOSK_USER" || log "warning: could not add all auxiliary groups"
  fi

  local exec_line
  if [ -n "$KIOSK_URL" ]; then
    # If the server has OSL_SERVER_TOKEN set, point at the login URL once:
    # it sets the session cookie and redirects to the app.
    exec_line="$CHROMIUM_BIN --kiosk --noerrdialogs --disable-infobars --disable-session-crashed-bubble --touch-events=enabled --autoplay-policy=no-user-gesture-required $KIOSK_URL"
  else
    exec_line="$INSTALL_DIR/openskylight.AppImage --kiosk"
  fi

  log "Writing kiosk launcher /usr/local/bin/openskylight-kiosk"
  write_file /usr/local/bin/openskylight-kiosk <<EOF
#!/bin/sh
exec $exec_line
EOF
  run chmod 755 /usr/local/bin/openskylight-kiosk

  if install_kiosk_unit; then
    log "Kiosk supervised by systemd user unit openskylight-kiosk.service (Restart=always)"
  else
    log "Systemd user unit could not be enabled; falling back to XDG autostart for '$KIOSK_USER'"
    local autostart_dir="/home/$KIOSK_USER/.config/autostart"
    run mkdir -p "$autostart_dir"
    write_file "$autostart_dir/openskylight.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=OpenSkyLight Kiosk
Exec=/usr/local/bin/openskylight-kiosk
EOF
    local kiosk_group
    kiosk_group="$(id -gn "$KIOSK_USER" 2>/dev/null || echo "$KIOSK_USER")"
    run chown -R "$KIOSK_USER:$kiosk_group" "/home/$KIOSK_USER/.config"
  fi

  adapter_configure_autologin "$KIOSK_USER"

  run groupadd -f autologin
  run usermod -aG autologin "$KIOSK_USER" || log "warning: could not add '$KIOSK_USER' to the autologin group"
}

main() {
  parse_args "$@"
  require_root
  detect_distro
  if [ "$WITH_KERNEL" -eq 1 ]; then
    adapter_add_surface_repo
    adapter_install_surface_kernel
    enroll_mok
  else
    log "Skipping kernel installation (--skip-kernel)"
  fi
  if [ -n "$KIOSK_URL" ]; then
    install_browser_kiosk
  else
    resolve_appimage_url
    install_appimage
  fi
  configure_kiosk
  configure_firewall
  log "Done. Reboot to activate the surface kernel and start the kiosk."
  log "After reboot, verify the kernel with: uname -r   (output must contain 'surface')"
}

main "$@"
