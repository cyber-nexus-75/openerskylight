#!/usr/bin/env bash
# build-installer.sh — build the OpenSkyLight automated-install ISO.
#
# Takes the stock Debian 13 (trixie) netinst ISO, places the preseed on the
# ISO filesystem, patches the boot configs to auto-load it via
# file=/cdrom/preseed.cfg, and rebuilds a hybrid (BIOS + UEFI, USB-bootable)
# ISO. No initrd modification and no root needed — the Debian installer reads
# the preseed from the CD. The old initrd-injection mechanism needed root for
# device nodes when repacking the initrd archive, and its sed boot patching
# duplicated kernel arguments; both are gone (ADR-0014) — patch-boot-config.py
# adds only missing args.
#
# Usage:
#   ./build-installer.sh [--netinst URL] [--out DIR]
#
# Environment:
#   NETINST_URL   URL to download the netinst from when it is not cached
#                 (default: the current Debian 13.8 amd64 netinst; point
#                 --netinst at a newer point release when Debian moves on)
#   NETINST_ISO   path of an already-downloaded netinst (skips the download)
#   BUILD_DIR     working directory (default: ./build-installer)
#   OUT_DIR       where to put the finished ISO (default: ./dist)
#   XORRISO       xorriso binary (default: PATH, then $TOOLS_ROOT/usr/bin)
#   ISOHYBRID     isohybrid binary (default: PATH, then $TOOLS_ROOT/usr/bin;
#                 optional — the ISO is still BIOS+UEFI bootable without it,
#                 just not USB-hybrid)
#   TOOLS_ROOT    an extracted-tools root (dpkg-deb -x of the xorriso and
#                 syslinux-utils packages) for machines without root; its
#                 library directory is added to LD_LIBRARY_PATH

set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
TREE="$(cd "$HERE/.." && pwd)"
BUILD_DIR="${BUILD_DIR:-$HERE/build-installer}"
OUT_DIR="${OUT_DIR:-$HERE/dist}"
NETINST_URL="${NETINST_URL:-https://cdimage.debian.org/debian-cd/current/amd64/iso-cd/debian-13.8.0-amd64-netinst.iso}"
NETINST_ISO="${NETINST_ISO:-}"
PRESEED="$HERE/installer/preseed.cfg"
PATCHER="$HERE/patch-boot-config.py"
TOOLS_ROOT="${TOOLS_ROOT:-}"

# ── Argument parsing ────────────────────────────────────────────────────

while [ "$#" -gt 0 ]; do
  case "$1" in
    --netinst) NETINST_URL="$2"; shift 2 ;;
    --out)     OUT_DIR="$2";     shift 2 ;;
    -h|--help)
      sed -n '2,32p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      printf 'build-installer.sh: unknown argument %s\n' "$1" >&2
      exit 2
      ;;
  esac
done

# ── Tool resolution ─────────────────────────────────────────────────────

# PATH first, then an extracted-tools root for machines without root.
if [ -n "$TOOLS_ROOT" ]; then
  export LD_LIBRARY_PATH="$TOOLS_ROOT/usr/lib/x86_64-linux-gnu:${LD_LIBRARY_PATH:-}"
fi
XORRISO="${XORRISO:-$(command -v xorriso || true)}"
[ -n "$XORRISO" ] || XORRISO="$TOOLS_ROOT/usr/bin/xorriso"
ISOHYBRID="${ISOHYBRID:-$(command -v isohybrid || true)}"
[ -n "$ISOHYBRID" ] || ISOHYBRID="$TOOLS_ROOT/usr/bin/isohybrid"

# ── Preflight ───────────────────────────────────────────────────────────

[ -x "$XORRISO" ] || {
  printf 'build-installer.sh: xorriso not found (install it, or set TOOLS_ROOT)\n' >&2
  exit 1
}
[ -f "$PRESEED" ] || {
  printf 'build-installer.sh: preseed not found at %s\n' "$PRESEED" >&2
  exit 1
}
[ -f "$PATCHER" ] || {
  printf 'build-installer.sh: boot patcher not found at %s\n' "$PATCHER" >&2
  exit 1
}
[ -f "$TREE/setup-linux.sh" ] || {
  printf 'build-installer.sh: %s not found — run ./build.sh first\n' "$TREE/setup-linux.sh" >&2
  exit 1
}
# Freshness is verified here, at the point of use, before anything is
# downloaded: the builder rebuilds the Published scripts into a scratch
# directory and refuses to bake a committed script that differs from the
# current src/. Until now the guarantee lived only in the suite's freshness
# case — which may not have run since the last src/ edit, on a different
# artifact than the one that consumes it (ADR-0015: the install runs what was
# built). The scratch build is also what gets baked, below.
FRESH_OUT="$(mktemp -d)"
trap 'rm -rf "$FRESH_OUT"' EXIT
if ! bash "$TREE/build.sh" --out "$FRESH_OUT" >/dev/null; then
  printf 'build-installer.sh: the build failed — nothing was baked\n' >&2
  exit 1
fi
if ! cmp -s "$TREE/setup-linux.sh" "$FRESH_OUT/setup-linux.sh"; then
  printf 'build-installer.sh: %s is stale — run ./build.sh and commit the result\n' \
    "$TREE/setup-linux.sh" >&2
  exit 1
fi
[ -f "$TREE/wall.json" ] || {
  printf 'build-installer.sh: wall.json not found at %s\n' "$TREE/wall.json" >&2
  exit 1
}
command -v python3 >/dev/null 2>&1 || {
  printf 'build-installer.sh: python3 not installed\n' >&2
  exit 1
}

# ── The netinst ISO ─────────────────────────────────────────────────────

printf 'build-installer.sh: staging at %s\n' "$BUILD_DIR"
mkdir -p "$BUILD_DIR"

if [ -z "$NETINST_ISO" ]; then
  NETINST_ISO="$BUILD_DIR/netinst.iso"
  if [ ! -f "$NETINST_ISO" ]; then
    printf 'build-installer.sh: downloading netinst ISO...\n'
    curl -fsSL "$NETINST_URL" -o "$NETINST_ISO"
  fi
fi
[ -f "$NETINST_ISO" ] || {
  printf 'build-installer.sh: netinst ISO not found at %s\n' "$NETINST_ISO" >&2
  exit 1
}

# ── Extract ─────────────────────────────────────────────────────────────

printf 'build-installer.sh: extracting ISO...\n'
EXTRACT_DIR="$BUILD_DIR/extract"
rm -rf "$EXTRACT_DIR"
mkdir -p "$EXTRACT_DIR"
"$XORRISO" -osirrox on -indev "$NETINST_ISO" -extract / "$EXTRACT_DIR" 2>/dev/null
chmod -R u+w "$EXTRACT_DIR"

# ── Place the preseed on the ISO filesystem ─────────────────────────────
# The committed preseed carries a placeholder root password; each build
# generates a fresh one, substitutes it into the ISO's copy, and prints it once
# to the build log. The repo never carries a password (ADR-0015).
ROOT_PASSWORD="$(head -c 18 /dev/urandom | od -An -tx1 | tr -d ' \n' | cut -c1-24)"
[ -n "$ROOT_PASSWORD" ] || {
  printf 'build-installer.sh: could not generate a root password\n' >&2
  exit 1
}
sed "s/__OSL_ROOT_PASSWORD__/$ROOT_PASSWORD/g" "$PRESEED" > "$EXTRACT_DIR/preseed.cfg"
if grep -q '__OSL_ROOT_PASSWORD__' "$EXTRACT_DIR/preseed.cfg"; then
  printf 'build-installer.sh: root password placeholder was not substituted\n' >&2
  exit 1
fi
printf 'build-installer.sh: root password for this install: %s\n' "$ROOT_PASSWORD"
printf 'build-installer.sh: (printed once — change it after first login)\n'

# ── Bake the bring-up script and its arguments ──────────────────────────
# The install runs what was built, not what main says that day (ADR-0015): the
# Published script verified fresh in preflight (baked from the scratch build,
# not the committed copy) and an arguments file generated from wall.json, so
# the preseed carries no repo literal.
cp "$FRESH_OUT/setup-linux.sh" "$EXTRACT_DIR/setup-linux.sh"
APP_REPO="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["app_repo"])' "$TREE/wall.json")"
case "$APP_REPO" in
  *[!A-Za-z0-9_./-]*)
    printf 'build-installer.sh: app_repo fails the charset guard: %s\n' "$APP_REPO" >&2
    exit 1
    ;;
esac
printf 'OSL_SETUP_ARGS="--appimage-repo %s"\n' "$APP_REPO" > "$EXTRACT_DIR/openskylight-install.env"

# ── Patch the boot configs ──────────────────────────────────────────────

printf 'build-installer.sh: patching boot configs...\n'

# ISOLINUX configs (BIOS boot).
for cfg in "$EXTRACT_DIR/isolinux/gtk.cfg" "$EXTRACT_DIR/isolinux/txt.cfg" \
           "$EXTRACT_DIR/isolinux/adgtk.cfg" "$EXTRACT_DIR/isolinux/adtxt.cfg"; do
  [ -f "$cfg" ] && python3 "$PATCHER" "$cfg" isolinux
done

# GRUB config (UEFI boot). Unrolled: shellcheck SC2066.
grub_cfg="$EXTRACT_DIR/boot/grub/grub.cfg"
[ -f "$grub_cfg" ] && python3 "$PATCHER" "$grub_cfg" grub

# ── Update md5sum.txt ──────────────────────────────────────────────────

# The installer verifies the media against it; a stale list fails the boot.
(
  cd "$EXTRACT_DIR"
  rm -f md5sum.txt
  find . -type f ! -name md5sum.txt ! -path './isolinux/boot.cat' \
    -exec md5sum {} + 2>/dev/null | sed 's| \./| |' > md5sum.txt
)

# ── Rebuild the ISO ─────────────────────────────────────────────────────

printf 'build-installer.sh: rebuilding ISO...\n'
mkdir -p "$OUT_DIR"
OUTPUT_ISO="$OUT_DIR/openskylight-installer-amd64.iso"

BOOT_ARGS=()
# BIOS boot (isolinux).
[ -f "$EXTRACT_DIR/isolinux/isolinux.bin" ] && BOOT_ARGS+=(
  -b isolinux/isolinux.bin
  -c isolinux/boot.cat
  -no-emul-boot
  -boot-load-size 4
  -boot-info-table
)
# UEFI boot (either efi image name Debian has used).
EFI_IMG="$(find "$EXTRACT_DIR" -name 'efi.img' -o -name 'efiboot.img' 2>/dev/null | head -1)"
[ -n "$EFI_IMG" ] && BOOT_ARGS+=(
  -eltorito-alt-boot
  -e "${EFI_IMG#"$EXTRACT_DIR"/}"
  -no-emul-boot
)

(
  cd "$EXTRACT_DIR"
  "$XORRISO" -as mkisofs \
    -o "$OUTPUT_ISO" \
    -V "OSL INSTALL" \
    -J -R \
    "${BOOT_ARGS[@]}" \
    . 2>/dev/null
)

# Make it hybrid (bootable from USB on both BIOS and UEFI) when available.
if [ -x "$ISOHYBRID" ]; then
  "$ISOHYBRID" "$OUTPUT_ISO" 2>/dev/null || true
fi

printf 'build-installer.sh: ISO written to %s\n' "$OUTPUT_ISO"
printf 'build-installer.sh: size: %s\n' "$(du -h "$OUTPUT_ISO" | cut -f1)"
