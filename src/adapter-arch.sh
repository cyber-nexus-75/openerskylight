#!/usr/bin/env bash
# OpenSkyLight Linux kiosk bring-up for Microsoft Surface devices on CachyOS/Arch.
#
# Arch-family port: pacman + the linux-surface pacman repo, the MOK package for
# Secure Boot enrollment, fuse2 for the AppImage, chromium for the web kiosk,
# SDDM (or LightDM) for autologin.
#
# Targets: CachyOS / Arch Linux, x86_64, X11.

# What varies between distributions: datum, read by the probes in the flow.
ADAPTER_SUPPORTED_IDS="cachyos arch"
ADAPTER_DERIVATIVE_TOKENS="arch archlinux"
ADAPTER_PACKAGE_MANAGER="pacman"
ADAPTER_SURFACE_REPO_URL="https://pkg.surfacelinux.com/arch/"
ADAPTER_SURFACE_PACKAGES=(linux-surface linux-surface-headers iptsd intel-microcode linux-firmware-marvell)
ADAPTER_BROWSER_PACKAGES=(chromium)
ADAPTER_INSTALL_COMMAND=(pacman -S --needed --noconfirm)
ADAPTER_APPIMAGE_RUNTIME_PACKAGES=(fuse2)
# Key material, paths and package names this port needs for itself.
# The test suite supplies the shape through PACMAN_CONF, the way OS_RELEASE_FILE
# overrides /etc/os-release: a machine that already added the repo is not a bug.
PACMAN_CONF="${PACMAN_CONF:-/etc/pacman.conf}"
SURFACE_KEY_ID="56C464BAAC421453"
SURFACE_KEY_TMP="/tmp/linux-surface-key.asc"
SURFACE_REPO_BLOCK="[linux-surface]
Server = https://pkg.surfacelinux.com/arch/"

adapter_add_surface_repo() {
  log "Adding the linux-surface pacman repository"
  if printf '%s\n' "$(machine read "$PACMAN_CONF")" | grep -q '^\[linux-surface\]'; then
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
  install_packages fatal "${ADAPTER_SURFACE_PACKAGES[@]}"
  log "Camera firmware (best effort; Intel camera models):"
  run warn pacman -S --needed --noconfirm linux-firmware-intel
  # libwacom-surface lives in the AUR. AUR helpers must not run as root.
  if [ -n "${SUDO_USER:-}" ] && [ -n "$(machine command paru)" ]; then
    log "Installing libwacom-surface from the AUR (paru, as user '$SUDO_USER')"
    run warn sudo -u "$SUDO_USER" -- paru -S --needed --noconfirm libwacom-surface
  else
    log "warning: paru not found or not run through sudo; libwacom-surface (AUR) skipped"
  fi
  adapter_refresh_bootloader
}

adapter_refresh_bootloader() {
  if [ -n "$(machine command grub-mkconfig)" ] && machine exists /boot/grub/grub.cfg; then
    log "Regenerating GRUB configuration"
    run warn grub-mkconfig -o /boot/grub/grub.cfg
  elif [ -n "$(machine command limine-update)" ]; then
    log "Regenerating Limine entries (limine-update)"
    run warn limine-update
  else
    log "No GRUB/Limine config found; assuming systemd-boot or automatic entries"
    log "Verify at the boot menu that the linux-surface kernel is listed and selected"
  fi
}


adapter_mok_notice() {
  # This port generates no password: the package prints it during install, so all
  # this side can record is where it comes from. The summary says the rest.
  record_fact mok_enrollment manual
  log "Enrollment password: the one the package printed during install (pacman -S $MOK_PACKAGE triggers it again)"
}
