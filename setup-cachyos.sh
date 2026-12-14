#!/usr/bin/env bash
# Generated from src/adapter-arch.sh and src/flow.sh by build.sh. Edit those files, not this one.
set -euo pipefail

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
ADAPTER_APPIMAGE_RUNTIME_PACKAGES=(fuse2)
# SDDM first: it is what a CachyOS install brings, and the probe prefers it.
ADAPTER_AUTOLOGIN_MANAGERS="sddm lightdm"

# Key material, paths and package names this port needs for itself.
PACMAN_CONF="/etc/pacman.conf"
SURFACE_KEY_ID="56C464BAAC421453"
SURFACE_KEY_TMP="/tmp/linux-surface-key.asc"
SURFACE_REPO_BLOCK="[linux-surface]
Server = https://pkg.surfacelinux.com/arch/"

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
  run pacman -S --needed --noconfirm "${ADAPTER_SURFACE_PACKAGES[@]}"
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

adapter_mok_notice() {
  log "IMPORTANT: at the next reboot, the blue MOK Manager asks you to enroll the linux-surface key."
  log "Use the one-time enrollment instructions (and password) the package printed during install."
  log "If you missed them: reinstall the package (pacman -S $MOK_PACKAGE) and reboot to trigger it again."
}

# Shared bring-up flow, concatenated after a port adapter by build.sh.
#
# The flow probes the machine, plans, and performs the bring-up. The adapter is
# what differs between distributions, in two halves.
#
# Declarations: the datum that varies. The probes below read it, so a fact is
# discovered here exactly once.
#   ADAPTER_SUPPORTED_IDS              distro IDs this port supports outright
#   ADAPTER_DERIVATIVE_TOKENS          ID_LIKE tokens whose tooling this port assumes
#   ADAPTER_PACKAGE_MANAGER            the package manager this port expects
#   ADAPTER_SURFACE_REPO_URL           endpoint that must answer before the kernel step
#   ADAPTER_SURFACE_PACKAGES           packages that make up the Surface kernel step
#   ADAPTER_BROWSER_PACKAGES           browser packages, in order of preference
#   ADAPTER_APPIMAGE_RUNTIME_PACKAGES  FUSE 2 runtime packages, in order of preference
#   ADAPTER_AUTOLOGIN_MANAGERS         display managers this port can configure autologin for
#
# Procedures: what a port does differently, and cannot be declared.
#   adapter_add_surface_repo           add the repository and its signing key
#   adapter_install_surface_kernel     install the kernel, headers and touch support
#   adapter_install_package            install packages by name
#   adapter_mok_notice                 tell the operator how Secure Boot enrollment happens
#
# Everything below is platform-neutral.

# The adapter interface as data. require_adapter_contract checks every name here
# is defined before the first side effect, so keep it in step with the two
# halves listed above and with the adapters in src/.
ADAPTER_CONTRACT_DECLARATIONS="ADAPTER_SUPPORTED_IDS ADAPTER_DERIVATIVE_TOKENS ADAPTER_PACKAGE_MANAGER ADAPTER_SURFACE_REPO_URL ADAPTER_SURFACE_PACKAGES ADAPTER_BROWSER_PACKAGES ADAPTER_APPIMAGE_RUNTIME_PACKAGES ADAPTER_AUTOLOGIN_MANAGERS"
ADAPTER_CONTRACT_FUNCTIONS="adapter_add_surface_repo adapter_install_surface_kernel adapter_install_package adapter_mok_notice"

# BASH_SOURCE[0] is this file even when it is sourced, so the prefix names the
# script rather than the shell that sourced it.
SCRIPT_NAME="$(basename "${BASH_SOURCE[0]}")"
SURFACE_KEY_URL="https://raw.githubusercontent.com/linux-surface/linux-surface/master/pkg/keys/surface.asc"
MOK_PACKAGE="linux-surface-secureboot-mok"
INSTALL_DIR="/opt/openskylight"
DEFAULT_KIOSK_USER="kiosk"
DEFAULT_APPIMAGE_REPO="cyber-nexus-75/OpenSkyLight"
GITHUB_API="https://api.github.com"
COMPANION_PORT=8420
# Display managers a machine can plausibly run. greetd is deliberately absent:
# it is Wayland-first, and its binary's presence does not imply an X11 session
# this kiosk can autologin into.
KNOWN_DISPLAY_MANAGERS="sddm lightdm gdm3 xdm lxdm"
# Display managers write_autologin has a writer for. require_adapter_contract
# checks a port's ADAPTER_AUTOLOGIN_MANAGERS against this, so a port cannot
# declare a display manager the flow has no entry for.
AUTOLOGIN_WRITERS="lightdm sddm"
APPIMAGE_URL=""
APPIMAGE_REPO=""
KIOSK_URL=""
KIOSK_USER="$DEFAULT_KIOSK_USER"

# Facts discovered during the run, in one channel. A probe or an install records
# a fact, and every reader asks for it by name, so each fact has exactly one
# writer and no reader depends on the order of main. Options are inputs and stay
# plain globals above; what lives here is what the run finds out.
declare -A FACTS=()

record_fact() { FACTS["$1"]="$2"; }

# Empty for a fact the run has not discovered, so `set -u` stays quiet and a
# caller can ask before deciding.
fact() { printf '%s' "${FACTS[$1]:-}"; }

# A fact the next step cannot proceed without: die by name rather than expand to
# nothing and build a broken command line out of it.
require_fact() {
  local value
  value="$(fact "$1")"
  [ -n "$value" ] || die "the run never discovered the '$1' fact this step needs"
  printf '%s' "$value"
}

CHECK_WARNINGS=0
CHECK_FAILURES=0
CHECK_FAILED_FACTS=""
DISK_BOOT_MIN_MB=200
DISK_PAYLOAD_MIN_MB=1024
WITH_KERNEL=1
WITH_MOK=1
WITH_AUTOLOGIN=1
WITH_FIREWALL=1
DRY_RUN=0

log() { printf '[%s] %s\n' "$SCRIPT_NAME" "$*"; }

die() { printf '[%s] ERROR: %s\n' "$SCRIPT_NAME" "$*" >&2; exit 1; }

# A port whose adapter is incomplete must not reach the first side effect. A
# missing procedure is "command not found" halfway through the bring-up, once
# the kernel and the payload are installed; a missing declaration is worse,
# because the probe answers a wrong fact and the plan lies instead of stopping.
require_adapter_contract() {
  local missing="" name dm
  for name in $ADAPTER_CONTRACT_FUNCTIONS; do
    declare -F "$name" >/dev/null 2>&1 || missing="$missing $name"
  done
  for name in $ADAPTER_CONTRACT_DECLARATIONS; do
    declare -p "$name" >/dev/null 2>&1 || missing="$missing $name"
  done
  if [ -n "$missing" ]; then
    die "the adapter for this port is incomplete; missing:$missing (edit the adapter in src/, then run build.sh)"
  fi
  for dm in ${ADAPTER_AUTOLOGIN_MANAGERS:-}; do
    case " $AUTOLOGIN_WRITERS " in
      *" $dm "*) : ;;
      *) die "ADAPTER_AUTOLOGIN_MANAGERS names '$dm', which the flow has no writer for (writers: ${AUTOLOGIN_WRITERS})" ;;
    esac
  done
}

# Security: APPIMAGE_URL/KIOSK_URL/APPIMAGE_REPO/KIOSK_USER are interpolated
# into generated shell scripts (the kiosk launcher and the systemd unit Exec
# line), where quoting alone is not a sufficient defense. Restrict them to a
# strict safe character set up front (defense in depth against command
# injection through the --appimage/--kiosk-url/--appimage-repo/--kiosk-user
# arguments, e.g. from a copy-pasted command line).
# Allowed: letters, digits and . _ ~ : / ? # @ ! % = -
# (explicitly excludes brackets, quotes, backslash, $, backtick, ;, &, |,
# <, >, ( ), commas, plus signs and all whitespace).
url_is_safe() {
  case "$1" in
    *[!A-Za-z0-9._~:/?#@!%=-]*) return 1 ;;
    *) return 0 ;;
  esac
}

# One machine-readable record per action, so tests assert on argv not prose.
plan() {
  local kind="$1"
  shift
  printf 'plan\t%s' "$kind"
  printf '\t%s' "$@"
  printf '\n'
}

run() {
  if [ "$DRY_RUN" -eq 1 ]; then
    plan exec "$@"
    return 0
  fi
  "$@"
}

# Write stdin to a file, or just print the content in dry-run mode.
write_file() {
  local dest="$1"
  if [ "$DRY_RUN" -eq 1 ]; then
    plan write "$dest"
    sed 's/^/    /'
  else
    cat > "$dest"
  fi
}

# Append stdin to a file, or just print the content in dry-run mode.
append_file() {
  local dest="$1"
  if [ "$DRY_RUN" -eq 1 ]; then
    plan append "$dest"
    sed 's/^/    /'
  else
    cat >> "$dest"
  fi
}

# Preflight policy. Target-shape facts describe the machine the kiosk will run
# on; a --dry-run often runs somewhere else (a CI runner, a laptop), so they
# are reported there but never fatal. Toolchain facts are local truths in
# either mode and stay fatal.
target_shape_fact() {
  case "$1" in
    x11-session|display-manager|payload|kiosk-url|disk-boot|disk-payload) return 0 ;;
    *) return 1 ;;
  esac
}

check_remedy() {
  case "$1" in
    distro) printf 'the ports target Debian 13+ / Ubuntu 22.04+ and CachyOS / Arch; the package-manager check is the real blocker' ;;
    package-manager) printf 'install apt-get (Debian port) or pacman (Arch port), or run the port that matches this machine' ;;
    curl) printf 'install curl (apt-get install curl, or pacman -S curl) and rerun' ;;
    x11-session) printf 'install an X11 session, e.g. xfce4-session or plasma-x11-session, and rerun' ;;
    display-manager) printf 'install one of: %s' "${ADAPTER_AUTOLOGIN_MANAGERS:-lightdm}" ;;
    surface-repo) printf 'the linux-surface mirror did not answer; check the network and rerun' ;;
    payload) printf 'pass --appimage <url> with a release asset, or publish an .AppImage release in the repo' ;;
    kiosk-url) printf 'the kiosk URL did not answer; check the server is running and the address is reachable' ;;
    disk-boot) printf '/boot needs at least %s MB free for the surface kernel' "$DISK_BOOT_MIN_MB" ;;
    disk-payload) printf 'free at least %s MB for the AppImage' "$DISK_PAYLOAD_MIN_MB" ;;
    firewall) printf 'install ufw or firewalld if you want the companion port opened' ;;
    *) printf 'see the README' ;;
  esac
}

check() {
  local fact="$1" status="$2" detail="${3:-}" label
  if [ "$status" = fail ] && [ "$DRY_RUN" -eq 1 ] && target_shape_fact "$fact"; then
    status="warn"
    detail="$detail (dry-run: not fatal on this machine)"
  fi
  case "$status" in
    warn) CHECK_WARNINGS=$((CHECK_WARNINGS + 1)) ;;
    fail)
      CHECK_FAILURES=$((CHECK_FAILURES + 1))
      CHECK_FAILED_FACTS="$CHECK_FAILED_FACTS $fact"
      ;;
  esac
  if [ "$DRY_RUN" -eq 1 ]; then
    if [ -n "$detail" ]; then
      plan check "$status" "$fact" "$detail"
    else
      plan check "$status" "$fact"
    fi
    return 0
  fi
  case "$status" in
    ok) label="ok  " ;;
    warn) label="warn" ;;
    *) label="FAIL" ;;
  esac
  log "  $label  $fact${detail:+: $detail}"
}

# An HTTP response of any code means the host answered; 000 means it did not.
http_reachable() {
  local code
  code="$(curl -q -sS -o /dev/null -w '%{http_code}' --max-time 10 "$1" 2>/dev/null)" || return 1
  [ -n "$code" ] && [ "$code" != "000" ]
}

# scheme://host[:port]/ from a URL, with path, query and fragment dropped.
# The kiosk URL can carry OSL_SERVER_TOKEN in its query string, and a probe must
# not replay it to the server nor print it in a check record.
url_origin() {
  local url="$1" rest scheme
  url="${url%%#*}"
  url="${url%%\?*}"
  case "$url" in
    https://*) scheme="https://" ; rest="${url#https://}" ;;
    http://*) scheme="http://" ; rest="${url#http://}" ;;
    *) return 1 ;;
  esac
  rest="${rest%%/*}"
  [ -n "$rest" ] || return 1
  printf '%s%s/' "$scheme" "$rest"
}

free_mb() {
  df -Pm "$1" 2>/dev/null | awk 'NR==2 {print $4}'
}

# The five facts below are read from the machine the same way on every port;
# only the datum the adapter declares differs, so the discovery lives here.
probe_distro() {
  local os_release="${OS_RELEASE_FILE:-/etc/os-release}" token
  local name="unknown" support="unsupported"
  if [ -r "$os_release" ]; then
    # shellcheck source=/dev/null
    . "$os_release"
    name="${PRETTY_NAME:-${ID:-unknown}}"
    case " ${ADAPTER_SUPPORTED_IDS:-} " in
      *" ${ID:-} "*) support="supported" ;;
      *)
        for token in ${ADAPTER_DERIVATIVE_TOKENS:-}; do
          case " ${ID_LIKE:-} " in
            *" $token "*) support="derivative"; break ;;
          esac
        done
        ;;
    esac
  fi
  record_fact distro_name "$name"
  record_fact distro_support "$support"
}

probe_package_manager() {
  local found=""
  if [ -n "${ADAPTER_PACKAGE_MANAGER:-}" ] \
    && command -v "$ADAPTER_PACKAGE_MANAGER" >/dev/null 2>&1; then
    found="$ADAPTER_PACKAGE_MANAGER"
  fi
  record_fact package_manager "$found"
}

# First .desktop session in the directory, alphabetically, as autologin needs a
# session name and not a path. XSESSIONS_DIR overrides the directory the way
# OS_RELEASE_FILE overrides /etc/os-release, so a test can supply the shape.
probe_x11_session() {
  local dir="${XSESSIONS_DIR:-/usr/share/xsessions}" entry session=""
  if [ -d "$dir" ]; then
    for entry in "$dir"/*.desktop; do
      [ -e "$entry" ] || continue
      session="$(basename "$entry")"
      session="${session%.desktop}"
      break
    done
  fi
  record_fact x11_session "$session"
}

# A display manager this port can configure wins over one it merely found, so a
# Debian machine running both LightDM and SDDM is not reported as unconfigurable.
probe_display_manager() {
  local dm found=""
  for dm in ${ADAPTER_AUTOLOGIN_MANAGERS:-} $KNOWN_DISPLAY_MANAGERS; do
    if command -v "$dm" >/dev/null 2>&1; then
      found="$dm"
      break
    fi
  done
  record_fact display_manager "$found"
}

probe_surface_repo() {
  local state="unreachable"
  if [ -n "${ADAPTER_SURFACE_REPO_URL:-}" ] && [ -n "$(fact curl)" ] \
    && http_reachable "$ADAPTER_SURFACE_REPO_URL"; then
    state="reachable"
  fi
  record_fact surface_repo "$state"
}

probe_curl() {
  record_fact curl "$(command -v curl 2>/dev/null || true)"
}

# Secure Boot state lives in the same efivars on every distro, so this probe is
# platform-neutral and needs no extra package to answer.
probe_secure_boot() {
  local f value state="unknown"
  for f in /sys/firmware/efi/efivars/SecureBoot-*; do
    [ -e "$f" ] || continue
    if value="$(od -An -tu1 -j4 -N1 "$f" 2>/dev/null | tr -d '[:space:]')"; then
      case "$value" in
        1) state="enabled" ;;
        0) state="disabled" ;;
      esac
    fi
    break
  done
  record_fact secure_boot "$state"
}

probe_disk() {
  local dir="$INSTALL_DIR"
  while [ ! -d "$dir" ] && [ "$dir" != "/" ]; do
    dir="$(dirname "$dir")"
  done
  if [ -d /boot ]; then
    record_fact disk_boot_mb "$(free_mb /boot)"
  fi
  record_fact disk_payload_mb "$(free_mb "$dir")"
}

# One release lookup, reused by resolve_payload_url, so the API is queried once
# per run rather than once per step. The URL recorded here is the one the
# download uses: no second variable holds it.
probe_payload() {
  local repo url
  record_fact payload skipped
  record_fact payload_url ""
  # Browser mode runs no AppImage, so a missing release must never block it.
  if [ -n "$KIOSK_URL" ]; then
    return 0
  fi
  if [ -n "$APPIMAGE_URL" ]; then
    record_fact payload ready
    record_fact payload_url "$APPIMAGE_URL"
    return 0
  fi
  if [ -z "$(fact curl)" ]; then
    record_fact payload unknown
    return 0
  fi
  repo="${APPIMAGE_REPO:-$DEFAULT_APPIMAGE_REPO}"
  log "Checking $GITHUB_API/repos/$repo/releases/latest for a .AppImage asset"
  url="$(curl -q -fsSL --max-time 15 "$GITHUB_API/repos/$repo/releases/latest" \
    | grep -oE '"browser_download_url":\s*"[^"]+\.AppImage"' \
    | head -n1 \
    | sed -E 's/.*"(https:[^"]+)"$/\1/')" || true
  if [ -n "$url" ]; then
    record_fact payload ready
    record_fact payload_url "$url"
  else
    record_fact payload unresolved
  fi
}

probe_kiosk_url() {
  local origin state="skipped"
  record_fact kiosk_url_origin ""
  if [ -n "$KIOSK_URL" ]; then
    if [ -z "$(fact curl)" ]; then
      state="unknown"
    else
      origin="$(url_origin "$KIOSK_URL")" || origin=""
      if [ -z "$origin" ]; then
        state="unknown"
      else
        record_fact kiosk_url_origin "$origin"
        if http_reachable "$origin"; then
          state="reachable"
        else
          state="unreachable"
        fi
      fi
    fi
  fi
  record_fact kiosk_url "$state"
}

probe_firewall() {
  local state="none"
  if command -v ufw >/dev/null 2>&1; then
    state="ufw"
  elif command -v firewall-cmd >/dev/null 2>&1; then
    state="firewalld"
  fi
  record_fact firewall "$state"
}

probe_kiosk_user() {
  local state="missing"
  if id "$KIOSK_USER" >/dev/null 2>&1; then
    state="exists"
  fi
  record_fact kiosk_user "$state"
}

# Every fact is gathered here, before the first side effect, so a run reports
# all of its problems at once instead of one per attempt.
preflight() {
  local distro_name distro_support package_manager curl_bin x11_session display_manager
  local surface_repo secure_boot disk_boot_mb disk_payload_mb payload payload_url
  local kiosk_state kiosk_origin firewall kiosk_user failed
  log "Preflight: checking this machine before changing anything"
  probe_curl
  probe_distro
  probe_package_manager
  probe_x11_session
  probe_display_manager
  if [ "$WITH_KERNEL" -eq 1 ]; then
    probe_surface_repo
  fi
  probe_secure_boot
  probe_disk
  probe_payload
  probe_kiosk_url
  probe_firewall
  probe_kiosk_user

  distro_name="$(fact distro_name)"
  distro_support="$(fact distro_support)"
  package_manager="$(fact package_manager)"
  curl_bin="$(fact curl)"
  x11_session="$(fact x11_session)"
  display_manager="$(fact display_manager)"
  surface_repo="$(fact surface_repo)"
  secure_boot="$(fact secure_boot)"
  disk_boot_mb="$(fact disk_boot_mb)"
  disk_payload_mb="$(fact disk_payload_mb)"
  payload="$(fact payload)"
  payload_url="$(fact payload_url)"
  kiosk_state="$(fact kiosk_url)"
  kiosk_origin="$(fact kiosk_url_origin)"
  firewall="$(fact firewall)"
  kiosk_user="$(fact kiosk_user)"

  case "$distro_support" in
    supported) check distro ok "$distro_name" ;;
    derivative) check distro warn "$distro_name (derivative; this port assumes its tooling)" ;;
    *) check distro warn "$distro_name (unrecognised; the toolchain checks below are the blocker)" ;;
  esac

  if [ -n "$package_manager" ]; then
    check package-manager ok "$package_manager"
  else
    check package-manager fail "no package manager found"
  fi

  if [ -n "$curl_bin" ]; then
    check curl ok "$curl_bin"
  else
    check curl fail "curl not found; the surface key and the payload are fetched with it"
  fi

  if [ "$WITH_AUTOLOGIN" -eq 1 ]; then
    if [ -n "$x11_session" ]; then
      check x11-session ok "$x11_session"
    else
      check x11-session fail "no X11 session in ${XSESSIONS_DIR:-/usr/share/xsessions}"
    fi
    if [ -z "$display_manager" ]; then
      check display-manager fail "no display manager found"
    else
      case " ${ADAPTER_AUTOLOGIN_MANAGERS:-} " in
        *" $display_manager "*)
          check display-manager ok "$display_manager"
          ;;
        *)
          check display-manager fail "$display_manager found; this port configures ${ADAPTER_AUTOLOGIN_MANAGERS:-none}"
          ;;
      esac
    fi
  fi

  if [ "$WITH_KERNEL" -eq 0 ]; then
    log "Kernel installation skipped; not checking the linux-surface mirror"
  else
    case "$surface_repo" in
      reachable) check surface-repo ok "mirror answered" ;;
      *) check surface-repo warn "the linux-surface mirror did not answer" ;;
    esac
  fi

  case "$secure_boot" in
    enabled) check secure-boot ok "enabled" ;;
    disabled) check secure-boot ok "disabled" ;;
    *) check secure-boot warn "unreadable (no efivars); verify after reboot" ;;
  esac

  if [ "$WITH_KERNEL" -eq 1 ]; then
    if [ -z "$disk_boot_mb" ]; then
      check disk-boot warn "could not measure free space on /boot"
    elif [ "$disk_boot_mb" -ge "$DISK_BOOT_MIN_MB" ]; then
      check disk-boot ok "${disk_boot_mb} MB free"
    else
      check disk-boot fail "${disk_boot_mb} MB free, need ${DISK_BOOT_MIN_MB} MB"
    fi
  fi
  if [ -z "$KIOSK_URL" ]; then
    if [ -z "$disk_payload_mb" ]; then
      check disk-payload warn "could not measure free space for the payload"
    elif [ "$disk_payload_mb" -ge "$DISK_PAYLOAD_MIN_MB" ]; then
      check disk-payload ok "${disk_payload_mb} MB free"
    else
      check disk-payload fail "${disk_payload_mb} MB free, need ${DISK_PAYLOAD_MIN_MB} MB"
    fi
  fi

  if [ -z "$KIOSK_URL" ]; then
    case "$payload" in
      ready) check payload ok "$payload_url" ;;
      unresolved)
        check payload fail "no .AppImage asset in the latest release of ${APPIMAGE_REPO:-$DEFAULT_APPIMAGE_REPO}"
        ;;
      unknown) check payload warn "not checked (curl missing)" ;;
      *) check payload ok "explicit --appimage URL" ;;
    esac
  fi

  if [ -n "$KIOSK_URL" ]; then
    case "$kiosk_state" in
      reachable) check kiosk-url ok "${kiosk_origin:-the server} answered" ;;
      unknown) check kiosk-url warn "not checked (could not derive a probe endpoint)" ;;
      *) check kiosk-url warn "${kiosk_origin:-the server} did not answer" ;;
    esac
  fi

  if [ "$WITH_FIREWALL" -eq 0 ]; then
    log "Firewall configuration skipped; not checking for ufw or firewalld"
  elif [ "$firewall" = "none" ]; then
    check firewall warn "no ufw or firewalld; nothing to open for TCP $COMPANION_PORT"
  else
    check firewall ok "$firewall"
  fi

  if [ "$WITH_AUTOLOGIN" -eq 0 ]; then
    check kiosk-user ok "$KIOSK_USER (not used with --skip-autologin)"
  else
    case "$kiosk_user" in
      exists) check kiosk-user ok "$KIOSK_USER (existing account)" ;;
      *) check kiosk-user ok "$KIOSK_USER (will be created)" ;;
    esac
  fi

  log "Preflight: ${CHECK_WARNINGS} warning(s), ${CHECK_FAILURES} failure(s)"
  if [ "$CHECK_FAILURES" -gt 0 ]; then
    for failed in $CHECK_FAILED_FACTS; do
      log "  fix $failed: $(check_remedy "$failed")"
    done
    die "$CHECK_FAILURES preflight failure(s); fix them and rerun"
  fi
}

usage() {
  cat <<EOF
Usage: sudo ./$SCRIPT_NAME (--appimage <url> | --appimage-repo <owner/repo> | --kiosk-url <url>) [options]

Payload (exactly one):
  --appimage <url>        https URL of the OpenSkyLight .AppImage (GitHub Releases asset) — run the app locally
  --appimage-repo <r>     owner/repo to auto-resolve the latest .AppImage release from (default: $DEFAULT_APPIMAGE_REPO)
  --kiosk-url <url>       http(s) URL of a server-hosted OpenSkyLight web app (npm run start:server on the server) — the device opens it in a browser kiosk

Options:
  --kiosk-user <name>     Autologin account (default: kiosk, created if missing)
  --skip-kernel           Do not add the linux-surface repo or install the kernel (for an already-converted machine)
  --skip-mok              Do not enroll the linux-surface Secure Boot key
  --skip-autologin        Do not configure the display manager autologin or the autostart entry
  --skip-firewall         Do not open the companion web app port (TCP 8420)
  --dry-run, -n           Print the plan (one tab-separated record per action) without modifying the system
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
      --dry-run|-n)
        DRY_RUN=1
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
  else
    usage >&2
    die "one of --appimage, --appimage-repo or --kiosk-url is required"
  fi
  # KIOSK_USER is interpolated into useradd/chown/systemd paths as root.
  printf '%s' "$KIOSK_USER" | grep -qE '^[a-z_][a-z0-9_-]*$' \
    || die "--kiosk-user must be a plain lowercase account name (letters, digits, '_', '-')"
}

require_root() {
  if [ "$DRY_RUN" -eq 1 ]; then
    log "Dry-run mode: no changes will be made"
    return
  fi
  [ "$(id -u)" -eq 0 ] || die "run with sudo (or pass --dry-run to preview changes)"
}

detect_distro() {
  log "Detected $(fact distro_name)"
}

enroll_mok() {
  if [ "$WITH_MOK" -eq 0 ]; then
    log "Skipping Secure Boot key enrollment (--skip-mok)"
    return
  fi
  case "$(fact secure_boot)" in
    enabled)
      log "Secure Boot is enabled; enrolling the linux-surface signing key"
      adapter_install_package "$MOK_PACKAGE" \
        || die "could not install $MOK_PACKAGE; disable Secure Boot in the firmware or enroll the key manually"
      adapter_mok_notice
      ;;
    disabled)
      log "Secure Boot is disabled; skipping MOK enrollment"
      ;;
    *)
      log "Secure Boot state is unreadable (no efivars); no enrollment was staged for this run"
      log "Verify after reboot: if firmware has Secure Boot on and the surface kernel does not boot, enroll the key manually"
      ;;
  esac
}

# The download target is the payload_url fact and nothing else, so what the
# payload check record reported is what install_appimage fetches.
resolve_payload_url() {
  local url
  url="$(fact payload_url)"
  if [ -n "$APPIMAGE_URL" ]; then
    log "Using explicit AppImage URL"
    return 0
  fi
  if [ -n "$url" ]; then
    log "Latest AppImage: $url"
    return 0
  fi
  if [ "$DRY_RUN" -eq 1 ]; then
    record_fact payload_url "https://dry-run.invalid/openskylight.AppImage"
    log "Dry-run: no release asset resolved; planning against a placeholder URL"
    return 0
  fi
  die "no .AppImage asset found in the latest release of ${APPIMAGE_REPO:-$DEFAULT_APPIMAGE_REPO}; build one or pass --appimage"
}

configure_firewall() {
  if [ "$WITH_FIREWALL" -eq 0 ]; then
    log "Skipping firewall configuration (--skip-firewall)"
    return
  fi
  case "$(fact firewall)" in
    ufw)
      log "Allowing companion web app on TCP $COMPANION_PORT (ufw)"
      run ufw allow "$COMPANION_PORT/tcp" comment "OpenSkyLight companion" \
        || log "warning: could not open port $COMPANION_PORT in ufw"
      ;;
    firewalld)
      log "Allowing companion web app on TCP $COMPANION_PORT (firewalld)"
      run firewall-cmd --add-port="$COMPANION_PORT/tcp" \
        && run firewall-cmd --permanent --add-port="$COMPANION_PORT/tcp" \
        || log "warning: could not open port $COMPANION_PORT in firewalld"
      ;;
    *)
      log "No firewall detected; nothing to open for TCP $COMPANION_PORT"
      ;;
  esac
}

# Ordered preference: the first FUSE 2 runtime that installs wins. A dry run
# cannot fail a step, so the plan shows the port's first choice.
install_appimage_runtime() {
  local pkg
  for pkg in ${ADAPTER_APPIMAGE_RUNTIME_PACKAGES:-}; do
    if adapter_install_package "$pkg"; then
      return 0
    fi
  done
  log "warning: no FUSE 2 runtime available; the AppImage may need --appimage-extract-and-run"
  return 0
}

install_appimage() {
  local url
  url="$(require_fact payload_url)"
  log "Installing AppImage to $INSTALL_DIR"
  install_appimage_runtime
  run mkdir -p "$INSTALL_DIR"
  run curl -fsSL "$url" -o "$INSTALL_DIR/openskylight.AppImage"
  run chmod 755 "$INSTALL_DIR/openskylight.AppImage"
}

# Ordered preference again, and the discovery of the binary is the same on both
# ports (only the package names differ), so it happens once here.
install_browser() {
  local pkg
  for pkg in ${ADAPTER_BROWSER_PACKAGES:-}; do
    if adapter_install_package "$pkg"; then
      break
    fi
  done
  local binary
  if [ "$DRY_RUN" -eq 1 ]; then
    binary="/usr/bin/chromium"
  else
    binary="$(command -v chromium || command -v chromium-browser || true)"
    [ -n "$binary" ] || die "no chromium binary after install; the web kiosk needs one"
  fi
  record_fact chromium_bin "$binary"
  log "Chromium at $binary"
}

# Server mode: the app runs on another machine (npm run start:server there);
# this device just boots into a fullscreen browser pointed at it.
install_browser_kiosk() {
  local origin=""
  # The URL can carry OSL_SERVER_TOKEN; log the endpoint, not the credential.
  origin="$(url_origin "$KIOSK_URL")" || origin=""
  log "Installing Chromium for the web kiosk (${origin:-the configured URL})"
  install_browser
}

# Install a systemd user unit that supervises the kiosk process with
# Restart=always, so a crashed display comes back on its own.
# Returns non-zero if the user manager is unavailable, so the caller can
# fall back to the XDG autostart entry.
install_kiosk_unit() {
  local unit_dir="/home/$KIOSK_USER/.config/systemd/user"
  local kiosk_group uid
  kiosk_group="$(id -gn "$KIOSK_USER" 2>/dev/null || echo "$KIOSK_USER")"
  uid="$(id -u "$KIOSK_USER" 2>/dev/null || echo 1000)"
  run mkdir -p "$unit_dir"
  write_file "$unit_dir/openskylight-kiosk.service" <<EOF
[Unit]
Description=OpenSkyLight Kiosk
After=graphical-session.target

[Service]
Type=simple
ExecStart=/usr/local/bin/openskylight-kiosk
Restart=always
RestartSec=3

[Install]
WantedBy=default.target
EOF
  run chown -R "$KIOSK_USER:$kiosk_group" "/home/$KIOSK_USER/.config"
  run loginctl enable-linger "$KIOSK_USER"
  run runuser -u "$KIOSK_USER" -- env XDG_RUNTIME_DIR="/run/user/$uid" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" systemctl --user enable openskylight-kiosk.service
}

# The display manager configuration files are the same file content on every
# port, so they live here; which display managers a port can configure is the
# adapter's ADAPTER_AUTOLOGIN_MANAGERS.
write_autologin() {
  local dm="$1" user="$2" session="$3"
  case "$dm" in
    lightdm)
      log "Configuring LightDM autologin"
      log "Autologin session: $session"
      run mkdir -p /etc/lightdm/lightdm.conf.d
      write_file /etc/lightdm/lightdm.conf.d/70-openskylight-kiosk.conf <<EOF
[Seat:*]
autologin-user=$user
autologin-user-timeout=0
autologin-session=$session
EOF
      ;;
    sddm)
      log "Configuring SDDM autologin"
      log "Autologin session: $session"
      run mkdir -p /etc/sddm.conf.d
      write_file /etc/sddm.conf.d/70-openskylight-kiosk.conf <<EOF
[Autologin]
User=$user
Session=$session
EOF
      ;;
    *)
      die "this port configures no autologin for '$dm'; install one of: ${ADAPTER_AUTOLOGIN_MANAGERS:-lightdm}"
      ;;
  esac
}

# Which display manager the entry is for: the probed one when this port can
# configure it, otherwise the port's first preference. The preflight has already
# reported a display manager this port cannot configure, and a real run stops
# there, so the fallback exists only to keep a dry run's plan showing the shape
# the port would install.
kiosk_display_manager() {
  local dm
  dm="$(fact display_manager)"
  case " ${ADAPTER_AUTOLOGIN_MANAGERS:-} " in
    *" $dm "*) printf '%s' "$dm" ;;
    *) printf '%s' "${ADAPTER_AUTOLOGIN_MANAGERS%% *}" ;;
  esac
}

configure_kiosk() {
  if [ "$WITH_AUTOLOGIN" -eq 0 ]; then
    log "Skipping autologin and autostart (--skip-autologin)"
    return
  fi

  if ! id "$KIOSK_USER" >/dev/null 2>&1; then
    log "Creating kiosk user '$KIOSK_USER'"
    run useradd -m -s /bin/bash "$KIOSK_USER"
    run usermod -aG video,audio,input "$KIOSK_USER" || log "warning: could not add all auxiliary groups"
  fi

  local exec_line
  if [ -n "$KIOSK_URL" ]; then
    # If the server has OSL_SERVER_TOKEN set, point at the login URL once:
    # it sets the session cookie and redirects to the app.
    exec_line="$(require_fact chromium_bin) --kiosk --noerrdialogs --disable-infobars --disable-session-crashed-bubble --touch-events=enabled --autoplay-policy=no-user-gesture-required $KIOSK_URL"
  else
    exec_line="$INSTALL_DIR/openskylight.AppImage --kiosk"
  fi

  log "Writing kiosk launcher /usr/local/bin/openskylight-kiosk"
  write_file /usr/local/bin/openskylight-kiosk <<EOF
#!/bin/sh
exec $exec_line
EOF
  run chmod 755 /usr/local/bin/openskylight-kiosk

  if install_kiosk_unit; then
    log "Kiosk supervised by systemd user unit openskylight-kiosk.service (Restart=always)"
  else
    log "Systemd user unit could not be enabled; falling back to XDG autostart for '$KIOSK_USER'"
    local autostart_dir="/home/$KIOSK_USER/.config/autostart"
    run mkdir -p "$autostart_dir"
    write_file "$autostart_dir/openskylight.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=OpenSkyLight Kiosk
Exec=/usr/local/bin/openskylight-kiosk
EOF
    local kiosk_group
    kiosk_group="$(id -gn "$KIOSK_USER" 2>/dev/null || echo "$KIOSK_USER")"
    run chown -R "$KIOSK_USER:$kiosk_group" "/home/$KIOSK_USER/.config"
  fi

  # The preflight refuses a real run that has no X11 session, so the session is
  # known here except in a dry-run on a machine that is not the target. Never
  # invent a session name: a plan that names one the machine does not have is a
  # plan that misdescribes the run.
  local session
  session="$(fact x11_session)"
  if [ -z "$session" ]; then
    log "No X11 session found; not planning a display-manager autologin entry"
  else
    write_autologin "$(kiosk_display_manager)" "$KIOSK_USER" "$session"
  fi

  run groupadd -f autologin
  run usermod -aG autologin "$KIOSK_USER" || log "warning: could not add '$KIOSK_USER' to the autologin group"
}

main() {
  parse_args "$@"
  require_adapter_contract
  preflight
  require_root
  detect_distro
  if [ "$WITH_KERNEL" -eq 1 ]; then
    adapter_add_surface_repo
    adapter_install_surface_kernel
    enroll_mok
  else
    log "Skipping kernel installation (--skip-kernel)"
  fi
  if [ -n "$KIOSK_URL" ]; then
    install_browser_kiosk
  else
    resolve_payload_url
    install_appimage
  fi
  configure_kiosk
  configure_firewall
  log "Done. Reboot to activate the surface kernel and start the kiosk."
  log "After reboot, verify the kernel with: uname -r   (output must contain 'surface')"
}

# Sourcing this script (which CI does to exercise the fact store and the plan)
# must not run it.
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
