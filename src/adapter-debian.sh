#!/usr/bin/env bash
# OpenSkyLight Linux kiosk bring-up for Microsoft Surface devices on Debian/Ubuntu.
#
# Debian-family adapter: apt + the linux-surface apt repo, mokutil for Secure
# Boot, libfuse2(t64) for the AppImage, chromium for the web kiosk, LightDM for
# autologin.
#
# Targets: Debian 13 (trixie), Ubuntu 22.04/24.04+, amd64, X11.

APT_KEYRING_DIR="/etc/apt/keyrings"
SURFACE_APT_LIST="/etc/apt/sources.list.d/linux-surface.list"
SURFACE_KEY_TMP="/tmp/linux-surface-key.asc"
SURFACE_APT_LINE="deb [arch=amd64 signed-by=/etc/apt/keyrings/linux-surface.gpg] https://pkg.surfacelinux.com/debian release main"
SURFACE_PACKAGES=(linux-image-surface linux-headers-surface libwacom-surface iptsd)
# One-time MOK enrollment password: generated fresh per run. Never hardcode it.
MOK_PASSWORD="$(head -c 32 /dev/urandom | base64 | tr -dc 'a-zA-Z0-9' | head -c 16)"

adapter_guard() {
  local os_release="${OS_RELEASE_FILE:-/etc/os-release}"
  [ -r "$os_release" ] || die "$os_release missing; unsupported system"
  # shellcheck source=/dev/null
  . "$os_release"
  case "${ID:-}" in
    debian|ubuntu) : ;;
    *) die "unsupported distro: ${ID:-unknown}; this port targets Debian 13+ and Ubuntu 22.04+" ;;
  esac
  command -v apt-get >/dev/null 2>&1 || die "apt-get not found"
}

adapter_add_surface_repo() {
  log "Adding the linux-surface apt repository"
  run apt-get update -qq
  adapter_install_package curl gnupg
  run mkdir -p "$APT_KEYRING_DIR"
  run chmod 755 "$APT_KEYRING_DIR"
  run curl -fsSL "$SURFACE_KEY_URL" -o "$SURFACE_KEY_TMP"
  run gpg --dearmor --yes -o "$APT_KEYRING_DIR/linux-surface.gpg" "$SURFACE_KEY_TMP"
  run rm -f "$SURFACE_KEY_TMP"
  run chmod 644 "$APT_KEYRING_DIR/linux-surface.gpg"
  write_file "$SURFACE_APT_LIST" <<EOF
$SURFACE_APT_LINE
EOF
  run apt-get update -qq
}

adapter_install_surface_kernel() {
  log "Installing linux-surface kernel and iptsd"
  adapter_install_package "${SURFACE_PACKAGES[@]}"
  log "Kernel installed; it becomes active at the next reboot"
}

adapter_install_package() {
  run env DEBIAN_FRONTEND=noninteractive apt-get install -y "$@"
}

adapter_secure_boot_state() {
  adapter_install_package mokutil
  if [ "$DRY_RUN" -eq 1 ]; then
    SECURE_BOOT_STATE="unknown"
    return 0
  fi
  if [ "$(mokutil --sb-state 2>/dev/null || true)" = "SecureBoot enabled" ]; then
    SECURE_BOOT_STATE="enabled"
  else
    SECURE_BOOT_STATE="disabled"
  fi
}

adapter_mok_notice() {
  log "IMPORTANT: at the next reboot, MOK Manager asks for a one-time password: $MOK_PASSWORD"
}

adapter_install_appimage_runtime() {
  if ! adapter_install_package libfuse2; then
    # Debian 13 (trixie) ships the FUSE 2 runtime as libfuse2t64.
    adapter_install_package libfuse2t64 \
      || log "warning: FUSE 2 runtime not found; the AppImage may fail to launch"
  fi
}

adapter_install_browser() {
  if ! adapter_install_package chromium; then
    # Ubuntu ships chromium as a snap via the chromium-browser package.
    adapter_install_package chromium-browser \
      || die "could not install chromium (or chromium-browser)"
  fi
  if [ "$DRY_RUN" -eq 1 ]; then
    CHROMIUM_BIN="/usr/bin/chromium"
  else
    CHROMIUM_BIN="$(command -v chromium || command -v chromium-browser)"
    [ -n "$CHROMIUM_BIN" ] || die "chromium binary not found after install"
  fi
  log "Chromium at $CHROMIUM_BIN"
}

adapter_configure_autologin() {
  local user="$1" session="lightdm-xsession" first
  if [ -d /usr/share/xsessions ]; then
    first="$(find /usr/share/xsessions -maxdepth 1 -name '*.desktop' -printf '%f\n' | sort | head -n1)"
    if [ -n "$first" ]; then
      session="${first%.desktop}"
    fi
  fi
  log "Configuring LightDM autologin"
  log "Autologin session: $session"
  run mkdir -p /etc/lightdm/lightdm.conf.d
  write_file /etc/lightdm/lightdm.conf.d/70-openskylight-kiosk.conf <<EOF
[Seat:*]
autologin-user=$user
autologin-user-timeout=0
autologin-session=$session
EOF
}
