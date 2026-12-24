#!/usr/bin/env bash
# build-installer-local.sh — build the OpenSkyLight installer ISO without root.
#
# Takes the stock Debian netinst ISO, places the preseed on the ISO filesystem,
# patches boot configs to auto-load it via file=/cdrom/preseed.cfg, and rebuilds.
# No initrd modification needed — the Debian installer reads the preseed from CD.
#
# Usage: ./build-installer-local.sh

set -euo pipefail

# ── Configuration ───────────────────────────────────────────────────────

TOOLS_ROOT="${TOOLS_ROOT:-/tmp/osl-tools/root}"
BUILD_DIR="${BUILD_DIR:-/tmp/osl-build}"
PRESEED_SRC="${PRESEED_SRC:-/home/cybernexus/gh/web/openerskylight/iso/installer/preseed.cfg}"
NETINST_ISO="${NETINST_ISO:-$BUILD_DIR/netinst.iso}"
OUTPUT_ISO="${OUTPUT_ISO:-/home/cybernexus/gh/web/openerskylight/iso/dist/openskylight-installer-amd64.iso}"

export LD_LIBRARY_PATH="$TOOLS_ROOT/usr/lib/x86_64-linux-gnu:${LD_LIBRARY_PATH:-}"
XORRISO="$TOOLS_ROOT/usr/bin/xorriso"
ISOHYBRID="$TOOLS_ROOT/usr/bin/isohybrid"

# ── Preflight ───────────────────────────────────────────────────────────

[ -f "$XORRISO" ] || { echo "xorriso not found at $XORRISO" >&2; exit 1; }
[ -f "$NETINST_ISO" ] || { echo "netinst ISO not found at $NETINST_ISO" >&2; exit 1; }
[ -f "$PRESEED_SRC" ] || { echo "preseed not found at $PRESEED_SRC" >&2; exit 1; }

# ── Step 1: Extract the ISO ─────────────────────────────────────────────

echo "=== Step 1: Extracting ISO ==="
EXTRACT_DIR="$BUILD_DIR/extract"
rm -rf "$EXTRACT_DIR"
mkdir -p "$EXTRACT_DIR"
"$XORRISO" -osirrox on -indev "$NETINST_ISO" -extract / "$EXTRACT_DIR" 2>&1 | tail -3
chmod -R u+w "$EXTRACT_DIR"

# ── Step 2: Place preseed on ISO filesystem ────────────────────────────

echo "=== Step 2: Placing preseed on ISO ==="
cp "$PRESEED_SRC" "$EXTRACT_DIR/preseed.cfg"
echo "  Added: preseed.cfg"

# ── Step 3: Patch boot configs ─────────────────────────────────────────

echo "=== Step 3: Patching boot configs ==="

PATCHER="$BUILD_DIR/patch-boot-config.py"

# Patch ISOLINUX configs (BIOS boot)
for cfg in "$EXTRACT_DIR/isolinux/gtk.cfg" "$EXTRACT_DIR/isolinux/txt.cfg" \
           "$EXTRACT_DIR/isolinux/adgtk.cfg" "$EXTRACT_DIR/isolinux/adtxt.cfg"; do
  [ -f "$cfg" ] && {
    echo "  Patching $(basename "$cfg")"
    python3 "$PATCHER" "$cfg" isolinux
  }
done

# Patch GRUB config (UEFI boot)
for grub_cfg in "$EXTRACT_DIR/boot/grub/grub.cfg"; do
  [ -f "$grub_cfg" ] && {
    echo "  Patching boot/grub/grub.cfg"
    python3 "$PATCHER" "$grub_cfg" grub
  }
done

# ── Step 4: Update md5sum.txt ──────────────────────────────────────────

echo "=== Step 4: Updating md5sum.txt ==="
cd "$EXTRACT_DIR"
rm -f md5sum.txt
find . -type f ! -name md5sum.txt ! -path './isolinux/boot.cat' \
  -exec md5sum {} + 2>/dev/null | sed 's| \./| |' > md5sum.txt
cd "$BUILD_DIR"

# ── Step 5: Rebuild the ISO ────────────────────────────────────────────

echo "=== Step 5: Rebuilding ISO ==="
mkdir -p "$(dirname "$OUTPUT_ISO")"
cd "$EXTRACT_DIR"

# Detect boot configuration
BOOT_ARGS=()

# BIOS boot (isolinux)
if [ -f "isolinux/isolinux.bin" ]; then
  BOOT_ARGS+=(
    -b isolinux/isolinux.bin
    -c isolinux/boot.cat
    -no-emul-boot
    -boot-load-size 4
    -boot-info-table
  )
  echo "  BIOS boot: isolinux"
fi

# UEFI boot
EFI_IMG=$(find . -name 'efi.img' -o -name 'efiboot.img' 2>/dev/null | head -1)
if [ -n "$EFI_IMG" ]; then
  BOOT_ARGS+=(
    -eltorito-alt-boot
    -e "${EFI_IMG#./}"
    -no-emul-boot
  )
  echo "  UEFI boot: ${EFI_IMG#./}"
fi

"$XORRISO" -as mkisofs \
  -o "$OUTPUT_ISO" \
  -V "OSL INSTALL" \
  -J -R \
  "${BOOT_ARGS[@]}" \
  . 2>&1 | tail -5

# Make it hybrid bootable (USB stick)
[ -f "$ISOHYBRID" ] && {
  echo "  Making hybrid (USB-bootable)..."
  "$ISOHYBRID" "$OUTPUT_ISO" 2>&1 || true
}

echo ""
echo "=== Done ==="
echo "Output: $OUTPUT_ISO"
echo "Size: $(du -h "$OUTPUT_ISO" | cut -f1)"
