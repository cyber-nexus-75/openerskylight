#!/usr/bin/env bash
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
