#!/usr/bin/env bash
# OpenSkyLight kiosk bring-up for Microsoft Surface devices on CachyOS/Arch.
#
# Arch-family port of setup-linux.sh. Adds the linux-surface pacman repo and
# installs the linux-surface kernel + iptsd (touch support), optionally
# enrolls the linux-surface Secure Boot key, then either installs the
# OpenSkyLight AppImage or points a browser kiosk at a server-hosted
# OpenSkyLight web app (--kiosk-url), and configures SDDM (or LightDM)
# autologin + XDG autostart for the kiosk user.
#
# Targets: CachyOS / Arch Linux, x86_64, X11.
# Usage:
#   sudo ./setup-cachyos.sh                    # latest AppImage from GitHub Releases
#   sudo ./setup-cachyos.sh --kiosk-url <url>  # server-hosted web app kiosk

set -euo pipefail

SCRIPT_NAME="$(basename "$0")"
PACMAN_CONF="/etc/pacman.conf"
SURFACE_KEY_URL="https://raw.githubusercontent.com/linux-surface/linux-surface/master/pkg/keys/surface.asc"
SURFACE_KEY_ID="56C464BAAC421453"
SURFACE_REPO_BLOCK="[linux-surface]
Server = https://pkg.surfacelinux.com/arch/"
# linux-firmware-marvell: WiFi firmware for Surface Pro 4/5/6, Book 1/2, Laptop 1/2.
SURFACE_PACKAGES=(linux-surface linux-surface-headers iptsd intel-microcode linux-firmware-marvell)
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
KIOSK_USER="$DEFAULT_KIOSK_USER"
WITH_KERNEL=1
WITH_MOK=1
WITH_AUTOLOGIN=1
WITH_FIREWALL=1

log() { printf '[%s] %s\n' "$SCRIPT_NAME" "$*"; }

die() { printf '[%s] ERROR: %s\n' "$SCRIPT_NAME" "$*" >&2; exit 1; }

# Security: APPIMAGE_URL/KIOSK_URL/APPIMAGE_REPO/KIOSK_USER are interpolated
# into root-run shell commands and into autostart Exec lines, where quoting
# alone is not a sufficient defense. Restrict them to a strict safe character
# set up front (defense in depth against command injection through the
# --appimage/--kiosk-url/--appimage-repo/--kiosk-user arguments, e.g. from a
# copy-pasted command line).
# Allowed: letters, digits and . _ ~ : / ? # @ ! % = -
# (explicitly excludes brackets, quotes, backslash, $, backtick, ;, &, |,
# <, >, ( ), commas, plus signs and all whitespace).
url_is_safe() {
  case "$1" in
    *[!A-Za-z0-9._~:/?#@!%=-]*) return 1 ;;
    *) return 0 ;;
  esac
}

usage() {
  cat <<EOF
Usage: sudo ./setup-cachyos.sh [--appimage <https-url> | --appimage-repo <owner/repo> | --kiosk-url <url>] [options]

Payload (at most one; default: latest .AppImage from $DEFAULT_APPIMAGE_REPO):
  --appimage <url>        https URL of the OpenSkyLight .AppImage (GitHub Releases asset) — run the app locally
  --appimage-repo <r>     owner/repo to auto-resolve the latest .AppImage release from (default: $DEFAULT_APPIMAGE_REPO)
  --kiosk-url <url>       http(s) URL of a server-hosted OpenSkyLight web app (npm run start:server on the server) — the device opens it in a browser kiosk

Options:
  --kiosk-user <name>     Autologin account (default: kiosk, created if missing)
  --skip-kernel           Do not add the linux-surface repo or install the kernel (for an already-converted machine)
  --skip-mok              Do not enroll the linux-surface Secure Boot key
  --skip-autologin        Do not configure SDDM/LightDM autologin or the autostart entry
  --skip-firewall         Do not open the companion web app port (TCP 8420)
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
  fi
  # KIOSK_USER is interpolated into useradd/chown/autostart paths as root.
  printf '%s' "$KIOSK_USER" | grep -qE '^[a-z_][a-z0-9_-]*$' \
    || die "--kiosk-user must be a plain lowercase account name (letters, digits, '_', '-')"
  # No payload flag given: fall back to the latest AppImage from the default repo.
}

require_root() {
  [ "$(id -u)" -eq 0 ] || die "run with sudo"
}

detect_distro() {
  [ -r /etc/os-release ] || die "/etc/os-release missing; unsupported system"
  # shellcheck source=/dev/null
  . /etc/os-release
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
  log "Detected ${PRETTY_NAME:-$ID}"
}

# Firmware Secure Boot state from the efivar (works under any bootloader).
secure_boot_enabled() {
  local f
  for f in /sys/firmware/efi/efivars/SecureBoot-*; do
    [ -e "$f" ] || continue
    [ "$(od -An -tu1 -j4 -N1 "$f" 2>/dev/null | tr -d '[:space:]')" = "1" ] && return 0
    return 1
  done
  return 1
}

add_surface_repo() {
  log "Adding the linux-surface pacman repository"
  if grep -q '^\[linux-surface\]' "$PACMAN_CONF"; then
    log "linux-surface repo already present in $PACMAN_CONF"
  else
    printf '\n%s\n' "$SURFACE_REPO_BLOCK" >> "$PACMAN_CONF"
  fi
  log "Importing and locally signing the linux-surface signing key"
  curl -fsSL "$SURFACE_KEY_URL" | pacman-key --add - \
    || die "could not import the linux-surface key"
  pacman-key --finger "$SURFACE_KEY_ID" >/dev/null 2>&1 \
    || die "could not verify the linux-surface key $SURFACE_KEY_ID"
  pacman-key --lsign-key "$SURFACE_KEY_ID" >/dev/null 2>&1 \
    || die "could not locally sign the linux-surface key"
}

install_surface_kernel() {
  log "Syncing and upgrading the system, then installing linux-surface kernel and iptsd"
  pacman -Syu --noconfirm
  pacman -S --needed --noconfirm "${SURFACE_PACKAGES[@]}"
  log "Camera firmware (best effort; Intel camera models):"
  pacman -S --needed --noconfirm linux-firmware-intel 2>/dev/null \
    || log "warning: linux-firmware-intel not available; camera firmware skipped"
  # libwacom-surface lives in the AUR. AUR helpers must not run as root.
  if [ -n "${SUDO_USER:-}" ] && command -v paru >/dev/null 2>&1; then
    log "Installing libwacom-surface from the AUR (paru, as user '$SUDO_USER')"
    sudo -u "$SUDO_USER" -- paru -S --needed --noconfirm libwacom-surface \
      || log "warning: libwacom-surface install failed; touch/pen still work via iptsd"
  else
    log "warning: paru not found or not run through sudo; libwacom-surface (AUR) skipped"
  fi
}

# Make sure the new kernel is visible to the bootloader.
refresh_bootloader() {
  if command -v grub-mkconfig >/dev/null 2>&1 && [ -e /boot/grub/grub.cfg ]; then
    log "Regenerating GRUB configuration"
    grub-mkconfig -o /boot/grub/grub.cfg \
      || log "warning: grub-mkconfig failed; verify the linux-surface entry in the boot menu"
  elif command -v limine-update >/dev/null 2>&1; then
    log "Regenerating Limine entries (limine-update)"
    limine-update \
      || log "warning: limine-update failed; verify /boot/limine.conf lists the linux-surface kernel"
  else
    log "No GRUB/Limine config found; assuming systemd-boot or automatic entries"
    log "Verify at the boot menu that the linux-surface kernel is listed and selected"
  fi
}

enroll_mok() {
  if [ "$WITH_MOK" -eq 0 ]; then
    log "Skipping Secure Boot key enrollment (--skip-mok)"
    return
  fi
  if ! secure_boot_enabled; then
    log "Secure Boot is disabled; skipping MOK enrollment"
    return
  fi
  log "Secure Boot is enabled; installing $MOK_PACKAGE"
  pacman -S --needed --noconfirm "$MOK_PACKAGE" \
    || die "could not install $MOK_PACKAGE; disable Secure Boot in the firmware or set up signing with sbctl"
  log "IMPORTANT: at the next reboot, the blue MOK Manager asks you to enroll the linux-surface key."
  log "Use the one-time enrollment instructions (and password) the package printed during install."
  log "If you missed them: reinstall the package (pacman -S $MOK_PACKAGE) and reboot to trigger it again."
}

resolve_appimage_url() {
  if [ -n "$APPIMAGE_URL" ]; then
    log "Using explicit AppImage URL"
    return
  fi
  local repo="${APPIMAGE_REPO:-$DEFAULT_APPIMAGE_REPO}"
  log "Resolving latest AppImage from GitHub Releases: $repo"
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
    ufw allow "$COMPANION_PORT/tcp" comment 'OpenSkyLight companion' \
      || log "warning: could not open port $COMPANION_PORT in ufw"
    return
  fi
  if command -v firewall-cmd >/dev/null 2>&1; then
    log "Allowing companion web app on TCP $COMPANION_PORT (firewalld)"
    firewall-cmd --add-port="$COMPANION_PORT/tcp" \
      && firewall-cmd --permanent --add-port="$COMPANION_PORT/tcp" \
      || log "warning: could not open port $COMPANION_PORT in firewalld"
    return
  fi
  log "No firewall detected; nothing to open for TCP $COMPANION_PORT"
}

install_appimage() {
  log "Installing AppImage to $INSTALL_DIR"
  pacman -S --needed --noconfirm fuse2 \
    || log "warning: fuse2 not installable; the AppImage may need --appimage-extract-and-run"
  mkdir -p "$INSTALL_DIR"
  curl -fsSL "$APPIMAGE_URL" -o "$INSTALL_DIR/openskylight.AppImage"
  chmod 755 "$INSTALL_DIR/openskylight.AppImage"
}

# Server mode: the app runs on another machine (npm run start:server there);
# this device just boots into a fullscreen browser pointed at it.
install_browser_kiosk() {
  log "Installing Chromium for the web kiosk ($KIOSK_URL)"
  pacman -S --needed --noconfirm chromium \
    || die "could not install chromium"
  CHROMIUM_BIN="$(command -v chromium)"
  [ -n "$CHROMIUM_BIN" ] || die "chromium binary not found after install"
  log "Chromium at $CHROMIUM_BIN"
}

configure_kiosk() {
  if [ "$WITH_AUTOLOGIN" -eq 0 ]; then
    log "Skipping autologin and autostart (--skip-autologin)"
    return
  fi

  if ! id "$KIOSK_USER" >/dev/null 2>&1; then
    log "Creating kiosk user '$KIOSK_USER'"
    useradd -m -s /bin/bash "$KIOSK_USER"
    usermod -aG video,audio,input "$KIOSK_USER" || log "warning: could not add all auxiliary groups"
  fi

  log "Configuring XDG autostart for '$KIOSK_USER'"
  local autostart_dir="/home/$KIOSK_USER/.config/autostart"
  local exec_line
  if [ -n "$KIOSK_URL" ]; then
    # If the server has OSL_SERVER_TOKEN set, point at the login URL once:
    # it sets the session cookie and redirects to the app.
    exec_line="$CHROMIUM_BIN --kiosk --noerrdialogs --disable-infobars --disable-session-crashed-bubble --touch-events=enabled --autoplay-policy=no-user-gesture-required $KIOSK_URL"
  else
    exec_line="$INSTALL_DIR/openskylight.AppImage --kiosk"
  fi
  mkdir -p "$autostart_dir"
  cat > "$autostart_dir/openskylight.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=OpenSkyLight Kiosk
Exec=$exec_line
EOF
  chown -R "$KIOSK_USER":"$(id -gn "$KIOSK_USER")" "/home/$KIOSK_USER/.config"

  # The kiosk runs an X11 session; /usr/share/xsessions contains X11 sessions only.
  local session=""
  if [ -d /usr/share/xsessions ]; then
    local first
    first="$(find /usr/share/xsessions -maxdepth 1 -name '*.desktop' -printf '%f\n' | sort | head -n1)"
    [ -n "$first" ] && session="${first%.desktop}"
  fi
  [ -n "$session" ] || die "no X11 session found in /usr/share/xsessions; install one (e.g. plasma-x11-session or xfce4) — the kiosk targets X11, not Wayland"
  log "Autologin session: $session"

  if command -v sddm >/dev/null 2>&1; then
    log "Configuring SDDM autologin"
    mkdir -p /etc/sddm.conf.d
    cat > /etc/sddm.conf.d/70-openskylight-kiosk.conf <<EOF
[Autologin]
User=$KIOSK_USER
Session=$session
EOF
  elif [ -d /etc/lightdm ]; then
    log "Configuring LightDM autologin"
    mkdir -p /etc/lightdm/lightdm.conf.d
    cat > /etc/lightdm/lightdm.conf.d/70-openskylight-kiosk.conf <<EOF
[Seat:*]
autologin-user=$KIOSK_USER
autologin-user-timeout=0
autologin-session=$session
EOF
  else
    die "neither SDDM nor LightDM found; install sddm for autologin"
  fi
  groupadd -f autologin
  usermod -aG autologin "$KIOSK_USER" || log "warning: could not add '$KIOSK_USER' to the autologin group"
}

main() {
  parse_args "$@"
  require_root
  detect_distro
  if [ "$WITH_KERNEL" -eq 1 ]; then
    add_surface_repo
    install_surface_kernel
    refresh_bootloader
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
