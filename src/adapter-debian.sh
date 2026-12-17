#!/usr/bin/env bash
# OpenSkyLight Linux kiosk bring-up for Microsoft Surface devices on Debian/Ubuntu.
#
# Debian-family port: apt + the linux-surface apt repo, the MOK package for
# Secure Boot enrollment, libfuse2(t64) for the AppImage, chromium for the web
# kiosk, LightDM for autologin.
#
# Targets: Debian 13 (trixie), Ubuntu 22.04/24.04+, amd64, X11.

# What varies between distributions: datum, read by the probes in the flow.
ADAPTER_SUPPORTED_IDS="debian ubuntu"
ADAPTER_DERIVATIVE_TOKENS="debian ubuntu"
ADAPTER_PACKAGE_MANAGER="apt-get"
ADAPTER_SURFACE_REPO_URL="https://pkg.surfacelinux.com/debian/dists/release/"
ADAPTER_SURFACE_PACKAGES=(linux-image-surface linux-headers-surface libwacom-surface iptsd)
ADAPTER_BROWSER_PACKAGES=(chromium chromium-browser)
ADAPTER_INSTALL_COMMAND=(env DEBIAN_FRONTEND=noninteractive apt-get install -y)
ADAPTER_APPIMAGE_RUNTIME_PACKAGES=(libfuse2 libfuse2t64)
# Key material, paths and package names this port needs for itself.
APT_KEYRING_DIR="/etc/apt/keyrings"
SURFACE_APT_LIST="/etc/apt/sources.list.d/linux-surface.list"
SURFACE_KEY_TMP="/tmp/linux-surface-key.asc"
SURFACE_APT_LINE="deb [arch=amd64 signed-by=/etc/apt/keyrings/linux-surface.gpg] https://pkg.surfacelinux.com/debian release main"

adapter_add_surface_repo() {
  log "Adding the linux-surface apt repository"
  run apt-get update -qq
  install_packages fatal curl gnupg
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
  install_packages fatal "${ADAPTER_SURFACE_PACKAGES[@]}"
  log "Kernel installed; it becomes active at the next reboot"
}


adapter_mok_notice() {
  local password
  # MOK Manager asks for whatever password this run printed, so it is generated
  # here, at the point of use: -h and a dry run that enrols nothing need none.
  # It is a fact, not a line: the summary prints it once, at the end, where the
  # operator is looking when the run finishes.
  password="$(head -c 32 /dev/urandom | base64 | tr -dc 'a-zA-Z0-9' | head -c 16 || true)"
  [ -n "$password" ] || die "could not generate the MOK enrollment password"
  record_fact mok_enrollment password
  record_fact mok_password "$password"
  log "One-time MOK enrollment password generated; the summary prints it at the end"
}
