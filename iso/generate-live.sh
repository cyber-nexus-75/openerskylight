#!/usr/bin/env bash
# generate-live.sh — emit the live image's kiosk content and chroot hooks from
# the Flow's own content emitters (ADR-0016).
#
# Usage: generate-live.sh <built-scripts-dir> <includes-chroot-dir> <hooks-dir>
#
# <built-scripts-dir> is a fresh `build.sh --out` directory. Sourcing its
# published scripts defines every content emitter without running anything
# (entry point last), so the bytes placed here are the Flow's bytes by
# construction. The hand-copied hook heredocs that drifted from src/kiosk.sh
# and src/health.sh — rollback by cp over the live file, no DISPLAY wait, the
# wrong LightDM key, a health endpoint that never ran — are deleted with the
# committed hooks; this generator is their only writer.
#
# What lands where:
#   <includes-chroot-dir>  the static files the image carries, at their final
#                          paths: the kiosk launcher, the kiosk and health user
#                          units, the autostart entry, the X session entry, the
#                          LightDM autologin conf, the health server and the
#                          admin helper.
#   <hooks-dir>            three thin chroot adaptations — useradd/chown/
#                          symlinks/linger (0200), apt repo + kernel (0100),
#                          ssh/firewall/payload hand-over (0300). No content
#                          heredocs: everything they touch was placed above.
#
# wall.json facts (WALL_*) are read by the hooks at chroot time from
# /usr/local/lib/openskylight/wall-declarations.sh, as ADR-0015 established;
# facts that live in the Flow's modules rather than wall.json (the health
# unit's name, the surface repo's key URL and package list) are expanded here
# at generation time from the sourced modules — one home each, never a literal
# re-declared in a hook.
#
# Payload mode only: the live image always bakes an AppImage, so the launcher
# is the Flow's payload branch. Browser mode (--kiosk-url) remains a
# flowed-install option.

set -euo pipefail

[ $# -eq 3 ] || {
  printf 'usage: generate-live.sh <built-scripts-dir> <includes-chroot-dir> <hooks-dir>\n' >&2
  exit 2
}
BUILD_OUT="$1"
INCLUDES="$2"
HOOKS="$3"

# The Flow's own modules, defined not run.
. "$BUILD_OUT/setup-linux.sh"
. "$BUILD_OUT/scripts/enable-health.sh"
. "$BUILD_OUT/scripts/enable-admin.sh"

# The payload branch reads the install dir the way the Flow's payload step
# recorded it; the live image's install dir is wall.json's declaration.
INSTALL_DIR="$WALL_INSTALL_DIR"

KIOSK_HOME_REL="home/$WALL_KIOSK_USER"
UNIT_DIR="$INCLUDES/$KIOSK_HOME_REL/.config/systemd/user"

# ── Static content, at its final paths ───────────────────────────────────

# The launcher: the Flow's own composition (src/kiosk.sh kiosk_write_launcher),
# payload branch.
mkdir -p "$INCLUDES$(dirname "$WALL_LAUNCHER")"
{
  printf '#!/bin/sh\n'
  kiosk_authority_lines
  kiosk_payload_exec_lines
  printf '\n'
} > "$INCLUDES$WALL_LAUNCHER"
chmod 755 "$INCLUDES$WALL_LAUNCHER"

# The supervisors' units: the kiosk unit with its DISPLAY wait, and the health
# unit that the old hook never installed at all.
mkdir -p "$UNIT_DIR"
kiosk_unit_lines > "$UNIT_DIR/$WALL_UNIT"
health_unit_lines > "$UNIT_DIR/$UNIT_NAME"
chmod 644 "$UNIT_DIR/$WALL_UNIT" "$UNIT_DIR/$UNIT_NAME"

# The XDG autostart fallback (the Flow's entry) and the X session entry (this
# image's own session; a flowed install reuses an existing one).
mkdir -p "$INCLUDES/$KIOSK_HOME_REL/.config/autostart"
kiosk_autostart_lines > "$INCLUDES/$KIOSK_HOME_REL/.config/autostart/openskylight.desktop"
chmod 644 "$INCLUDES/$KIOSK_HOME_REL/.config/autostart/openskylight.desktop"

mkdir -p "$INCLUDES/usr/share/xsessions"
cat > "$INCLUDES/usr/share/xsessions/openskylight.desktop" <<EOF
[Desktop Entry]
Name=OpenSkyLight Kiosk
Comment=OpenSkyLight family wall display
Exec=$WALL_LAUNCHER
Type=Application
EOF
chmod 644 "$INCLUDES/usr/share/xsessions/openskylight.desktop"

# LightDM autologin in the Flow writer's key vocabulary (autologin-session —
# the old hook wrote user-session, which LightDM ignores) at the Flow writer's
# path; the session is this image's own.
mkdir -p "$INCLUDES/etc/lightdm/lightdm.conf.d"
cat > "$INCLUDES/etc/lightdm/lightdm.conf.d/70-openskylight-kiosk.conf" <<EOF
[Seat:*]
autologin-user=$WALL_KIOSK_USER
autologin-user-timeout=0
autologin-session=openskylight
EOF
chmod 644 "$INCLUDES/etc/lightdm/lightdm.conf.d/70-openskylight-kiosk.conf"

# The two root tools, at the destinations their own modules declare.
mkdir -p "$INCLUDES$(dirname "$SERVER_DEST")" "$INCLUDES$(dirname "$HELPER_DEST")"
install -m 755 "$BUILD_OUT/scripts/openskylight-health" "$INCLUDES$SERVER_DEST"
install -m 755 "$BUILD_OUT/scripts/openskylight-admin" "$INCLUDES$HELPER_DEST"

# ── The chroot hooks: thin adaptations, no content ────────────────────────

mkdir -p "$HOOKS"

# 0100 — the Surface kernel. Key URL, keyring dir, apt line and package list
# expand from the sourced declarations; the MOK package stays unconditional
# here, as ADR-0015 records (gating on the secure_boot Fact is deferred to a
# root build machine).
cat > "$HOOKS/0100-surface-kernel.hook.chroot" <<EOF
#!/bin/sh
# Generated by iso/generate-live.sh from the Flow's declarations — do not edit.
# Hook: add the linux-surface apt repository and install the Surface kernel.
set -e

echo "==> Adding linux-surface repository"
apt-get update -qq
apt-get install -y --no-install-recommends curl gnupg ca-certificates

mkdir -p $APT_KEYRING_DIR
chmod 755 $APT_KEYRING_DIR

curl -fsSL $SURFACE_KEY_URL \\
  | gpg --dearmor --yes -o $APT_KEYRING_DIR/linux-surface.gpg
chmod 644 $APT_KEYRING_DIR/linux-surface.gpg

echo "$SURFACE_APT_LINE" \\
  > /etc/apt/sources.list.d/linux-surface.list

apt-get update -qq

echo "==> Installing linux-surface kernel"
apt-get install -y --no-install-recommends \\
  $(printf '%s ' "${ADAPTER_SURFACE_PACKAGES[@]}")$MOK_PACKAGE

echo "==> Surface kernel installed"
EOF
chmod 755 "$HOOKS/0100-surface-kernel.hook.chroot"

# 0200 — the kiosk account and the user units' enablement. No sudoers grant:
# the kiosk account is never a grant target (SECURITY.md); a human authorizes
# their own account after first boot with scripts/enable-admin.sh.
cat > "$HOOKS/0200-kiosk-user.hook.chroot" <<EOF
#!/bin/sh
# Generated by iso/generate-live.sh — thin chroot adaptation only; every file
# it touches was placed into the image's includes from the Flow's content
# emitters. Do not edit.
set -e

. /usr/local/lib/openskylight/wall-declarations.sh

KIOSK_USER="\$WALL_KIOSK_USER"
KIOSK_HOME="/home/\$KIOSK_USER"

echo "==> Creating kiosk user: \$KIOSK_USER"
if ! id "\$KIOSK_USER" >/dev/null 2>&1; then
  useradd -m -s /bin/bash "\$KIOSK_USER"
fi

# The includes placed the units and autostart entry root-owned; they belong to
# the kiosk account, as the Flow's install leaves them.
echo "==> Handing the kiosk home to \$KIOSK_USER"
chown -R "\$KIOSK_USER":"\$KIOSK_USER" "\$KIOSK_HOME/.config"

echo "==> Enabling the kiosk and health units"
# systemd --user cannot run in a chroot; enable via the wants symlinks, and
# start the user manager at boot through the linger file loginctl would write.
mkdir -p "\$KIOSK_HOME/.config/systemd/user/default.target.wants"
ln -sf "\$KIOSK_HOME/.config/systemd/user/\$WALL_UNIT" \\
  "\$KIOSK_HOME/.config/systemd/user/default.target.wants/\$WALL_UNIT"
ln -sf "\$KIOSK_HOME/.config/systemd/user/$UNIT_NAME" \\
  "\$KIOSK_HOME/.config/systemd/user/default.target.wants/$UNIT_NAME"
mkdir -p /var/lib/systemd/linger
touch "/var/lib/systemd/linger/\$KIOSK_USER"

echo "==> Done"
EOF
chmod 755 "$HOOKS/0200-kiosk-user.hook.chroot"

# 0300 — ssh, the firewall and the payload hand-over. A fresh image has no
# firewall state for the Flow's state machine to respect, so the image enables
# ufw and opens exactly the declared ports plus SSH; the per-command tolerance
# is kept from the hand-written hook because a build chroot's netfilter access
# is unverified on this build machine (same deferral class as live-build
# itself). The payload hand-over matches the Flow's kiosk_hand_over_payload:
# the app replaces its own AppImage, so the install dir belongs to kiosk.
cat > "$HOOKS/0300-system.hook.chroot" <<EOF
#!/bin/sh
# Generated by iso/generate-live.sh — thin chroot adaptation only. Do not edit.
set -e

. /usr/local/lib/openskylight/wall-declarations.sh

echo "==> Enabling SSH server"
systemctl enable ssh 2>/dev/null || true

echo "==> Configuring firewall (ufw)"
ufw --force enable 2>/dev/null || true
ufw allow 22/tcp 2>/dev/null || true
ufw allow "\$WALL_COMPANION_PORT"/tcp 2>/dev/null || true
ufw allow "\$WALL_HEALTH_PORT"/tcp 2>/dev/null || true

echo "==> Handing the payload to \$WALL_KIOSK_USER"
mkdir -p "\$WALL_INSTALL_DIR"
chown -R "\$WALL_KIOSK_USER":"\$WALL_KIOSK_USER" "\$WALL_INSTALL_DIR"

echo "==> Setting hostname"
echo "openskylight" > /etc/hostname

echo "==> Done"
EOF
chmod 755 "$HOOKS/0300-system.hook.chroot"

printf 'generate-live.sh: content and hooks emitted from %s\n' "$BUILD_OUT"
