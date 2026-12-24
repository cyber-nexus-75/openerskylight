#!/usr/bin/env bash
# build-installer.sh — build the OpenSkyLight automated-install ISO.
#
# Takes the stock Debian 13 (trixie) netinst ISO and injects the preseed file
# into the initrd, so booting the result installs Debian + OpenSkyLight kiosk
# with zero interaction.
#
# Requirements: Debian build machine with:
#   sudo apt install genisoimage xorriso cpio gzip
#
# Usage:
#   ./build-installer.sh [--netinst URL] [--out DIR]
#
# Environment:
#   NETINST_URL   URL of the Debian netinst ISO to use as the base
#   BUILD_DIR     working directory (default: ./build-installer)
#   OUT_DIR       where to put the finished ISO (default: ./dist)

set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
BUILD_DIR="${BUILD_DIR:-$HERE/build-installer}"
OUT_DIR="${OUT_DIR:-$HERE/dist}"
NETINST_URL="${NETINST_URL:-https://cdimage.debian.org/debian-cd/current/amd64/iso-cd/debian-13.6.0-amd64-netinst.iso}"
PRESEED="$HERE/installer/preseed.cfg"

# ── Argument parsing ────────────────────────────────────────────────────

while [ "$#" -gt 0 ]; do
  case "$1" in
    --netinst) NETINST_URL="$2"; shift 2 ;;
    --out)     OUT_DIR="$2";     shift 2 ;;
    -h|--help)
      sed -n '2,20p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      printf 'build-installer.sh: unknown argument %s\n' "$1" >&2
      exit 2
      ;;
  esac
done

# ── Preflight ───────────────────────────────────────────────────────────

for cmd in xorriso cpio gzip curl; do
  command -v "$cmd" >/dev/null 2>&1 || {
    printf 'build-installer.sh: %s not installed\n' "$cmd" >&2
    exit 1
  }
done

[ -f "$PRESEED" ] || {
  printf 'build-installer.sh: preseed not found at %s\n' "$PRESEED" >&2
  exit 1
}

# ── Download the netinst ISO ────────────────────────────────────────────

printf 'build-installer.sh: staging at %s\n' "$BUILD_DIR"
rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR"

NETINST_FILE="$BUILD_DIR/netinst.iso"
if [ ! -f "$NETINST_FILE" ]; then
  printf 'build-installer.sh: downloading netinst ISO...\n'
  curl -fsSL "$NETINST_URL" -o "$NETINST_FILE"
fi

# ── Extract the ISO ─────────────────────────────────────────────────────

printf 'build-installer.sh: extracting ISO...\n'
EXTRACT_DIR="$BUILD_DIR/extract"
mkdir -p "$EXTRACT_DIR"
xorriso -osirrox on -indev "$NETINST_FILE" -extract / "$EXTRACT_DIR" 2>/dev/null

# ── Inject the preseed into the initrd ─────────────────────────────────

printf 'build-installer.sh: injecting preseed into initrd...\n'
INITRD_DIR="$BUILD_DIR/initrd"
mkdir -p "$INITRD_DIR"

# Find the initrd (could be .gz or .cfio or uncompressed)
INITRD="$(find "$EXTRACT_DIR/install.amd64" -name 'initrd.gz' | head -1)"
[ -n "$INITRD" ] || {
  printf 'build-installer.sh: initrd.gz not found in extracted ISO\n' >&2
  exit 1
}

cd "$INITRD_DIR"
gzip -dc "$INITRD" | cpio -idmv 2>/dev/null

# Place the preseed where the installer will find it.
cp "$PRESEED" "$INITRD_DIR/preseed.cfg"

# Repack the initrd.
find . | cpio -o -H newc 2>/dev/null | gzip -9 > "$INITRD"
cp "$INITRD" "$EXTRACT_DIR/install.amd64/initrd.gz"

# Also place the preseed on the ISO filesystem for URL-based loading.
cp "$PRESEED" "$EXTRACT_DIR/preseed.cfg"

# ── Modify boot menus to auto-select the install ───────────────────────

printf 'build-installer.sh: patching boot menus...\n'

# GRUB config: append preseed/file to the linux line.
for cfg in "$EXTRACT_DIR/boot/grub/grub.cfg" "$EXTRACT_DIR/boot/grub/loopback.cfg"; do
  [ -f "$cfg" ] && {
    sed -i 's|\(linux.*\)$|\1 auto=true priority=critical file=/cdrom/preseed.cfg|' "$cfg" 2>/dev/null || true
  }
done

# ISOLINUX config (BIOS boot).
for cfg in "$EXTRACT_DIR/isolinux/isolinux.cfg" "$EXTRACT_DIR/isolinux/gtk.cfg"; do
  [ -f "$cfg" ] && {
    sed -i 's|\(append.*\)$|\1 auto=true priority=critical file=/cdrom/preseed.cfg|' "$cfg" 2>/dev/null || true
  }
done

# ── Rebuild the ISO ─────────────────────────────────────────────────────

printf 'build-installer.sh: rebuilding ISO...\n'
mkdir -p "$OUT_DIR"
OUTPUT_ISO="$OUT_DIR/openskylight-installer-amd64.iso"

cd "$EXTRACT_DIR"

# Detect whether the original was BIOS, UEFI, or both.
BOOT_ARGS=()
[ -f "isolinux/isolinux.bin" ] && BOOT_ARGS+=(
  -b isolinux/isolinux.bin
  -c isolinux/boot.cat
  -no-emul-boot
  -boot-load-size 4
  -boot-info-table
)
[ -d "boot/grub" ] && [ -f "boot/grub/efi.img" ] && BOOT_ARGS+=(
  -eltorito-alt-boot
  -e boot/grub/efi.img
  -no-emul-boot
)

xorriso -as mkisofs \
  -o "$OUTPUT_ISO" \
  -V "OSL INSTALL" \
  -J -R \
  "${BOOT_ARGS[@]}" \
  . 2>/dev/null

# Make it hybrid (bootable from USB on both BIOS and UEFI).
if command -v isohybrid >/dev/null 2>&1; then
  isohybrid "$OUTPUT_ISO" 2>/dev/null || true
fi

printf 'build-installer.sh: ISO written to %s\n' "$OUTPUT_ISO"
printf 'build-installer.sh: size: %s\n' "$(du -h "$OUTPUT_ISO" | cut -f1)"
