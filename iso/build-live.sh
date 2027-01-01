#!/usr/bin/env bash
# build-live.sh — build the OpenSkyLight live-boot kiosk ISO.
#
# Produces a bootable Debian 13 (trixie) live image with:
#   - linux-surface kernel (touch + pen on Surface hardware)
#   - LightDM autologin into a minimal X kiosk session
#   - OpenSkyLight AppImage at /opt/openskylight/
#   - SSH server enabled (port 22)
#   - Firewall open on the declared companion and health ports
#   - Health endpoint and admin helper pre-installed
#
# Requirements: Debian 13 (trixie) build machine with live-build installed:
#   sudo apt install live-build
#
# Usage:
#   ./build-live.sh [--appimage URL] [--appimage-repo owner/repo] [--out DIR]
#
# Environment:
#   APPIMAGE_URL    explicit AppImage URL (overrides --appimage)
#   APPIMAGE_REPO   GitHub repo to resolve latest release from
#   BUILD_DIR       working directory (default: ./build-live)
#   OUT_DIR         where to put the finished ISO (default: ./dist)

set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
TREE="$(cd "$HERE/.." && pwd)"
BUILD_DIR="${BUILD_DIR:-$HERE/build-live}"
OUT_DIR="${OUT_DIR:-$HERE/dist}"
APPIMAGE_URL="${APPIMAGE_URL:-}"
# The app repo is wall.json's declaration, not a literal here (ADR-0015).
APPIMAGE_REPO="${APPIMAGE_REPO:-$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["app_repo"])' "$TREE/wall.json")}"

# ── Argument parsing ────────────────────────────────────────────────────

while [ "$#" -gt 0 ]; do
  case "$1" in
    --appimage)      APPIMAGE_URL="$2";  shift 2 ;;
    --appimage-repo) APPIMAGE_REPO="$2"; shift 2 ;;
    --out)           OUT_DIR="$2";       shift 2 ;;
    -h|--help)
      sed -n '2,20p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      printf 'build-live.sh: unknown argument %s\n' "$1" >&2
      exit 2
      ;;
  esac
done

# ── Preflight ───────────────────────────────────────────────────────────

command -v lb >/dev/null 2>&1 || {
  printf 'build-live.sh: live-build not installed. Run: sudo apt install live-build\n' >&2
  exit 1
}
command -v python3 >/dev/null 2>&1 || {
  printf 'build-live.sh: python3 not installed (needed to read wall.json)\n' >&2
  exit 1
}

[ "$(id -u)" -eq 0 ] || {
  printf 'build-live.sh: must run as root (live-build needs root for chroot)\n' >&2
  exit 1
}

# ── Resolve the AppImage ────────────────────────────────────────────────

if [ -z "$APPIMAGE_URL" ]; then
  printf 'build-live.sh: resolving latest AppImage from %s\n' "$APPIMAGE_REPO"
  # One resolver shared with the Flow and the admin helper
  # (src/release-asset.sh): https only, first .AppImage asset.
  . "$TREE/src/release-asset.sh"
  APPIMAGE_URL="$(curl -fsSL "https://api.github.com/repos/$APPIMAGE_REPO/releases/latest" \
    | latest_appimage_url)" || APPIMAGE_URL=""
  [ -n "$APPIMAGE_URL" ] || {
    printf 'build-live.sh: no AppImage found in %s releases\n' "$APPIMAGE_REPO" >&2
    exit 1
  }
fi

printf 'build-live.sh: AppImage URL: %s\n' "$APPIMAGE_URL"

# ── Stage the build tree ────────────────────────────────────────────────

printf 'build-live.sh: staging build tree at %s\n' "$BUILD_DIR"
rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR"
cp -r "$HERE/live/." "$BUILD_DIR/"

# A fresh build at the point of use — the same contract build-installer.sh
# verifies — because the generator sources these scripts: a stale committed
# script can never bake stale content into the image.
FRESH_OUT="$(mktemp -d)"
trap 'rm -rf "$FRESH_OUT"' EXIT
bash "$TREE/build.sh" --out "$FRESH_OUT" >/dev/null

# The image's kiosk content and chroot hooks, emitted from the Flow's own
# content emitters (ADR-0016): the launcher, the kiosk and health units, the
# autostart and session entries, the LightDM conf, the two root tools, and
# three thin hooks. The committed hand-copied hooks are gone — this is their
# only writer.
bash "$HERE/generate-live.sh" "$FRESH_OUT" "$BUILD_DIR/includes/chroot" "$BUILD_DIR/hooks/normal"

# The wall's declarations as a sourced file, so the chroot hooks read facts
# (ports, user, paths, ELF magic) instead of re-declaring them as literals
# (ADR-0015). Emitted by build.sh's one declarations emitter
# (--emit-declarations), so the emission format — quoting, escaping — has one
# home instead of a copy inlined here.
mkdir -p "$BUILD_DIR/includes/chroot/usr/local/lib/openskylight"
{
  printf '# Generated from wall.json by build.sh --emit-declarations. Do not edit.\n'
  bash "$TREE/build.sh" --emit-declarations bash
} > "$BUILD_DIR/includes/chroot/usr/local/lib/openskylight/wall-declarations.sh"

# The same declarations answer the builder's own questions: where the payload
# lands in the chroot comes from wall.json, not from a literal re-declared
# here.
. "$BUILD_DIR/includes/chroot/usr/local/lib/openskylight/wall-declarations.sh"

# Download the AppImage into the chroot.
printf 'build-live.sh: downloading AppImage...\n'
mkdir -p "$BUILD_DIR/includes/chroot$WALL_INSTALL_DIR"
curl -fsSL "$APPIMAGE_URL" -o "$BUILD_DIR/includes/chroot$WALL_INSTALL_DIR/$WALL_PAYLOAD_FILE"
chmod 755 "$BUILD_DIR/includes/chroot$WALL_INSTALL_DIR/$WALL_PAYLOAD_FILE"

# The rollback copy the launcher and the admin helper keep in step: baked at
# build time so the launcher's rollback path is live from first boot. A flowed
# install writes it in the payload step; the live image bakes it here.
cp "$BUILD_DIR/includes/chroot$WALL_INSTALL_DIR/$WALL_PAYLOAD_FILE" \
   "$BUILD_DIR/includes/chroot$WALL_INSTALL_DIR/$WALL_PAYLOAD_FILE$WALL_ROLLBACK_SUFFIX"

# ── Build ───────────────────────────────────────────────────────────────

printf 'build-live.sh: starting live-build (this takes a while)\n'
cd "$BUILD_DIR"

lb config 2>&1
lb bootstrap 2>&1
lb chroot 2>&1
lb binary 2>&1

# ── Collect output ──────────────────────────────────────────────────────

mkdir -p "$OUT_DIR"
ISO="$(find "$BUILD_DIR" -maxdepth 1 -name '*.iso' -o -name '*.hybrid.iso' | head -1)"
if [ -n "$ISO" ]; then
  cp "$ISO" "$OUT_DIR/"
  printf 'build-live.sh: ISO written to %s/%s\n' "$OUT_DIR" "$(basename "$ISO")"
else
  printf 'build-live.sh: no ISO found in %s\n' "$BUILD_DIR" >&2
  exit 1
fi
