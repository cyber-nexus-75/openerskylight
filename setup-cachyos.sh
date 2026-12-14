#!/usr/bin/env bash
# Generated from src/adapter-arch.sh and src/flow.sh by build.sh. Edit those files, not this one.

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
  install_packages fatal "${ADAPTER_SURFACE_PACKAGES[@]}"
  log "Camera firmware (best effort; Intel camera models):"
  run warn pacman -S --needed --noconfirm linux-firmware-intel
  # libwacom-surface lives in the AUR. AUR helpers must not run as root.
  if [ -n "${SUDO_USER:-}" ] && command -v paru >/dev/null 2>&1; then
    log "Installing libwacom-surface from the AUR (paru, as user '$SUDO_USER')"
    run warn sudo -u "$SUDO_USER" -- paru -S --needed --noconfirm libwacom-surface
  else
    log "warning: paru not found or not run through sudo; libwacom-surface (AUR) skipped"
  fi
  adapter_refresh_bootloader
}

adapter_refresh_bootloader() {
  if command -v grub-mkconfig >/dev/null 2>&1 && [ -e /boot/grub/grub.cfg ]; then
    log "Regenerating GRUB configuration"
    run warn grub-mkconfig -o /boot/grub/grub.cfg
  elif command -v limine-update >/dev/null 2>&1; then
    log "Regenerating Limine entries (limine-update)"
    run warn limine-update
  else
    log "No GRUB/Limine config found; assuming systemd-boot or automatic entries"
    log "Verify at the boot menu that the linux-surface kernel is listed and selected"
  fi
}


adapter_mok_notice() {
  log "IMPORTANT: at the next reboot, the blue MOK Manager asks you to enroll the linux-surface key."
  log "Use the one-time enrollment instructions (and password) the package printed during install."
  log "If you missed them: reinstall the package (pacman -S $MOK_PACKAGE) and reboot to trigger it again."
}

#
# The flow carries its own shell flags: a sourced test and the published script
# must fail the same way, so this is not the generator's business.
set -euo pipefail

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
#   ADAPTER_INSTALL_COMMAND            argv that installs packages named after it
#
# Procedures: what a port does differently, and cannot be declared.
#   adapter_add_surface_repo           add the repository and its signing key
#   adapter_install_surface_kernel     install the kernel, headers and touch support
#   adapter_mok_notice                 tell the operator how Secure Boot enrollment happens
#
# Everything below is platform-neutral.

# The adapter interface as data. require_adapter_contract checks every name here
# is defined before the first side effect, so keep it in step with the two
# halves listed above and with the adapters in src/.
ADAPTER_CONTRACT_DECLARATIONS="ADAPTER_SUPPORTED_IDS ADAPTER_DERIVATIVE_TOKENS ADAPTER_PACKAGE_MANAGER ADAPTER_SURFACE_REPO_URL ADAPTER_SURFACE_PACKAGES ADAPTER_BROWSER_PACKAGES ADAPTER_APPIMAGE_RUNTIME_PACKAGES ADAPTER_AUTOLOGIN_MANAGERS ADAPTER_INSTALL_COMMAND"
ADAPTER_CONTRACT_FUNCTIONS="adapter_add_surface_repo adapter_install_surface_kernel adapter_mok_notice"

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
PLAN_FAIL_WORDS="${OSL_PLAN_FAIL:-}"

# ── The check table ─────────────────────────────────────────────────────
# A preflight report is a list of named checks, one plan record each. A check
# is written down once: the label the record prints, the step whose gate
# decides whether it runs at all, how it behaves in a dry run, and the remedy a
# failure prints. The verdict is judge_<label>, which reads the facts it needs
# and prints "<status><TAB><detail>" — a pure reader of the store, so a test can
# exercise a check without running a preflight. require_check_table proves the
# three agree before the run starts.
CHECK_LABELS="distro package-manager curl x11-session display-manager surface-repo secure-boot disk-boot disk-payload payload kiosk-url firewall kiosk-user"

# target: the machine the kiosk will run on, and a --dry-run often runs
# somewhere else (a CI runner, a laptop), so a failure there is reported as a
# warning. local: a truth about this machine either way, so it stays fatal.
declare -A CHECK_DRY=(
  [distro]=local [package-manager]=local [curl]=local
  [x11-session]=target [display-manager]=target [surface-repo]=local
  [secure-boot]=local [disk-boot]=target [disk-payload]=target
  [payload]=target [kiosk-url]=target [firewall]=local [kiosk-user]=local
)

# The step whose gate decides whether the check runs (see step_enabled). Empty
# means the check runs on every machine, in every mode.
declare -A CHECK_NEEDS=(
  [distro]="" [package-manager]="" [curl]=""
  [x11-session]=autologin [display-manager]=autologin [surface-repo]=kernel
  [secure-boot]="" [disk-boot]=kernel [disk-payload]=payload
  [payload]=payload [kiosk-url]=browser [firewall]=firewall [kiosk-user]=""
)

# What a failure tells the operator to do. Only the checks a judge can fail
# need an entry: secure-boot, firewall and kiosk-user report ok or warn and
# never fail, so a remedy for them would be text nothing can print.
declare -A CHECK_REMEDY=(
  [distro]="the ports target Debian 13+ / Ubuntu 22.04+ and CachyOS / Arch; the package-manager check is the real blocker"
  [package-manager]="install apt-get (Debian port) or pacman (Arch port), or run the port that matches this machine"
  [curl]="install curl (apt-get install curl, or pacman -S curl) and rerun"
  [x11-session]="install an X11 session, e.g. xfce4-session, and rerun"
  [display-manager]="install one of: ${ADAPTER_AUTOLOGIN_MANAGERS:-lightdm}"
  [surface-repo]="the linux-surface mirror did not answer; check the network and rerun"
  [disk-boot]="/boot needs at least $DISK_BOOT_MIN_MB MB free for the surface kernel"
  [disk-payload]="free at least $DISK_PAYLOAD_MIN_MB MB for the AppImage"
  [payload]="pass --appimage <url> with a release asset, or publish an .AppImage release in the repo"
  [kiosk-url]="the kiosk URL did not answer; check the server is running and the address is reachable"
)

check_remedy() { printf '%s' "${CHECK_REMEDY[$1]:-see the README}"; }

# What the kiosk shows: an OpenSkyLight AppImage, or a server-hosted web app in
# a browser. The two are exclusive, so the mode is one answer, not a pair of
# globals each step re-tests.
payload_mode() {
  if [ -n "$KIOSK_URL" ]; then
    printf 'browser'
  else
    printf 'appimage'
  fi
}

payload_mode_is() { [ "$(payload_mode)" = "$1" ]; }

# Whether a step runs in this mode. The steps are the ones main performs, and a
# gate is read here and nowhere else, so preflight and main cannot disagree
# about whether something will happen.
step_enabled() {
  case "$1" in
    kernel) [ "$WITH_KERNEL" -eq 1 ] ;;
    mok) [ "$WITH_KERNEL" -eq 1 ] && [ "$WITH_MOK" -eq 1 ] ;;
    payload) payload_mode_is appimage ;;
    browser) payload_mode_is browser ;;
    autologin) [ "$WITH_AUTOLOGIN" -eq 1 ] ;;
    firewall) [ "$WITH_FIREWALL" -eq 1 ] ;;
    *) die "unknown step '$1'" ;;
  esac
}

# A check with no judge, no dry-run policy, or a judge with no row would put a
# record in the plan that means nothing, so the run stops before preflight.
require_check_table() {
  local label missing="" name
  for label in $CHECK_LABELS; do
    name="judge_${label//-/_}"
    declare -F "$name" >/dev/null 2>&1 || missing="$missing $name"
    [ -n "${CHECK_DRY[$label]:-}" ] || missing="$missing CHECK_DRY[$label]"
  done
  for name in $(compgen -A function | grep '^judge_' | tr '\n' ' '); do
    label="${name#judge_}"
    label="${label//_/-}"
    case " $CHECK_LABELS " in
      *" $label "*) : ;;
      *) missing="$missing $name (no row)" ;;
    esac
  done
  [ -z "$missing" ] || die "the check table is incomplete; missing:$missing"
}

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
  # declare -p is satisfied by an empty array, and an install command with no
  # words in it would plan a step that installs nothing.
  [ -n "${ADAPTER_INSTALL_COMMAND[*]:-}" ] \
    || die "ADAPTER_INSTALL_COMMAND is empty; this port declares no way to install a package"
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

# A side effect, and what happens when it fails. Every step crosses this seam,
# so the failure rule is one word at the call rather than a `|| log` at each of
# forty of them:
#   fatal     the run stops (the default: the bring-up cannot do without it)
#   warn      log it and carry on (nice-to-have, e.g. camera firmware)
#   fallback  report the failure to the caller, which has an alternative
# A dry run cannot fail a step on its own, so --plan-fail <word> fails any step
# whose argv contains that word: the alternative branch is then planned, which
# is the only way a test can reach it.
run() {
  local policy=fatal
  case "${1:-}" in
    fatal|warn|fallback)
      policy="$1"
      shift
      ;;
  esac
  if [ "${1:-}" = "--" ]; then
    shift
  fi
  if [ "$DRY_RUN" -eq 1 ]; then
    if plan_fails "$@"; then
      plan fail "$@"
      if [ "$policy" = "warn" ]; then
        log "  warning: $* would fail (continuing)"
        return 0
      fi
      return 1
    fi
    plan exec "$@"
    return 0
  fi
  if "$@"; then
    return 0
  fi
  case "$policy" in
    warn)
      log "warning: $* failed (continuing)"
      return 0
      ;;
    fatal) die "step failed: $*" ;;
    *) return 1 ;;
  esac
}

# Does any word of this step appear in --plan-fail? Word-exact, so `libfuse2`
# fails the install of libfuse2 and nothing else.
plan_fails() {
  local word candidate
  for word in "$@"; do
    for candidate in $PLAN_FAIL_WORDS; do
      if [ "$word" = "$candidate" ]; then
        return 0
      fi
    done
  done
  return 1
}

# Install packages by name with the port's command. The command is the
# adapter's declaration and the policy is this side's, so a port cannot decide
# what happens when an install fails.
install_packages() {
  local policy=fatal
  case "${1:-}" in
    fatal|warn|fallback)
      policy="$1"
      shift
      ;;
  esac
  run "$policy" "${ADAPTER_INSTALL_COMMAND[@]}" "$@"
}

# Try the port's ordered list until one installs, and record which one won as a
# fact. Ordered preference is the same shape wherever it appears, so it is not
# a port's business.
install_first() {
  local winner="$1" pkg
  shift
  for pkg in "$@"; do
    if install_packages fallback "$pkg"; then
      record_fact "$winner" "$pkg"
      return 0
    fi
  done
  return 1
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

# One verdict per row of the check table, in the same order: "<status><TAB>
# <detail>". A judge only reads facts, so the decision for a check can be
# tested on its own, without a machine and without a plan.
judge_distro() {
  case "$(fact distro_support)" in
    supported) printf 'ok\t%s' "$(fact distro_name)" ;;
    derivative) printf 'warn\t%s (derivative; this port assumes its tooling)' "$(fact distro_name)" ;;
    *) printf 'warn\t%s (unrecognised; the toolchain checks below are the blocker)' "$(fact distro_name)" ;;
  esac
}

judge_package_manager() {
  local pm
  pm="$(fact package_manager)"
  if [ -n "$pm" ]; then
    printf 'ok\t%s' "$pm"
  else
    printf 'fail\tno package manager found'
  fi
}

judge_curl() {
  local bin
  bin="$(fact curl)"
  if [ -n "$bin" ]; then
    printf 'ok\t%s' "$bin"
  else
    printf 'fail\tcurl not found; the surface key and the payload are fetched with it'
  fi
}

judge_x11_session() {
  local session
  session="$(fact x11_session)"
  if [ -n "$session" ]; then
    printf 'ok\t%s' "$session"
  else
    printf 'fail\tno X11 session in %s' "${XSESSIONS_DIR:-/usr/share/xsessions}"
  fi
}

judge_display_manager() {
  local dm
  dm="$(fact display_manager)"
  if [ -z "$dm" ]; then
    printf 'fail\tno display manager found'
    return 0
  fi
  case " ${ADAPTER_AUTOLOGIN_MANAGERS:-} " in
    *" $dm "*) printf 'ok\t%s' "$dm" ;;
    *) printf 'fail\t%s found; this port configures %s' "$dm" "${ADAPTER_AUTOLOGIN_MANAGERS:-none}" ;;
  esac
}

judge_surface_repo() {
  case "$(fact surface_repo)" in
    reachable) printf 'ok\tmirror answered' ;;
    *) printf 'warn\tthe linux-surface mirror did not answer' ;;
  esac
}

judge_secure_boot() {
  case "$(fact secure_boot)" in
    enabled) printf 'ok\tenabled' ;;
    disabled) printf 'ok\tdisabled' ;;
    *) printf 'warn\tunreadable (no efivars); verify after reboot' ;;
  esac
}

judge_disk_boot() {
  local mb
  mb="$(fact disk_boot_mb)"
  if [ -z "$mb" ]; then
    printf 'warn\tcould not measure free space on /boot'
  elif [ "$mb" -ge "$DISK_BOOT_MIN_MB" ]; then
    printf 'ok\t%s MB free' "$mb"
  else
    printf 'fail\t%s MB free, need %s MB' "$mb" "$DISK_BOOT_MIN_MB"
  fi
}

judge_disk_payload() {
  local mb
  mb="$(fact disk_payload_mb)"
  if [ -z "$mb" ]; then
    printf 'warn\tcould not measure free space for the payload'
  elif [ "$mb" -ge "$DISK_PAYLOAD_MIN_MB" ]; then
    printf 'ok\t%s MB free' "$mb"
  else
    printf 'fail\t%s MB free, need %s MB' "$mb" "$DISK_PAYLOAD_MIN_MB"
  fi
}

judge_payload() {
  case "$(fact payload)" in
    ready) printf 'ok\t%s' "$(fact payload_url)" ;;
    unresolved) printf 'fail\tno .AppImage asset in the latest release of %s' "${APPIMAGE_REPO:-$DEFAULT_APPIMAGE_REPO}" ;;
    unknown) printf 'warn\tnot checked (curl missing)' ;;
    *) printf 'ok\texplicit --appimage URL' ;;
  esac
}

judge_kiosk_url() {
  local origin
  origin="$(fact kiosk_url_origin)"
  case "$(fact kiosk_url)" in
    reachable) printf 'ok\t%s answered' "${origin:-the server}" ;;
    unknown) printf 'warn\tnot checked (could not derive a probe endpoint)' ;;
    *) printf 'warn\t%s did not answer' "${origin:-the server}" ;;
  esac
}

judge_firewall() {
  local fw
  fw="$(fact firewall)"
  if [ "$fw" = "none" ]; then
    printf 'warn\tno ufw or firewalld; nothing to open for TCP %s' "$COMPANION_PORT"
  else
    printf 'ok\t%s' "$fw"
  fi
}

judge_kiosk_user() {
  if ! step_enabled autologin; then
    printf 'ok\t%s (not used with --skip-autologin)' "$KIOSK_USER"
    return 0
  fi
  case "$(fact kiosk_user)" in
    exists) printf 'ok\t%s (existing account)' "$KIOSK_USER" ;;
    *) printf 'ok\t%s (will be created)' "$KIOSK_USER" ;;
  esac
}

# One check record: the verdict from the judge, the dry-run policy and the
# wording from the table. A caller decides nothing, so there is no third status
# for it to get wrong.
report_check() {
  local label="$1" needs record status detail policy
  needs="${CHECK_NEEDS[$label]:-}"
  if [ -n "$needs" ] && ! step_enabled "$needs"; then
    log "  skip  $label ($needs step is off)"
    return 0
  fi
  record="$("judge_${label//-/_}")"
  status="${record%%$'\t'*}"
  if [ "$status" = "$record" ]; then
    detail=""
  else
    detail="${record#*$'\t'}"
  fi
  policy="${CHECK_DRY[$label]}"
  if [ "$status" = "fail" ] && [ "$DRY_RUN" -eq 1 ] && [ "$policy" = "target" ]; then
    status="warn"
    detail="$detail (dry-run: not fatal on this machine)"
  fi
  case "$status" in
    warn) CHECK_WARNINGS=$((CHECK_WARNINGS + 1)) ;;
    fail)
      CHECK_FAILURES=$((CHECK_FAILURES + 1))
      CHECK_FAILED_FACTS="$CHECK_FAILED_FACTS $label"
      ;;
  esac
  if [ "$DRY_RUN" -eq 1 ]; then
    if [ -n "$detail" ]; then
      plan check "$status" "$label" "$detail"
    else
      plan check "$status" "$label"
    fi
    return 0
  fi
  case "$status" in
    ok) log "  ok    $label${detail:+: $detail}" ;;
    warn) log "  warn  $label${detail:+: $detail}" ;;
    *) log "  FAIL  $label${detail:+: $detail}" ;;
  esac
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
  if payload_mode_is browser; then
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
  if payload_mode_is browser; then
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
probe_all() {
  probe_curl
  probe_distro
  probe_package_manager
  probe_x11_session
  probe_display_manager
  if step_enabled kernel; then
    probe_surface_repo
  fi
  probe_secure_boot
  probe_disk
  probe_payload
  probe_kiosk_url
  probe_firewall
  probe_kiosk_user
}

preflight() {
  local label failed
  log "Preflight: checking this machine before changing anything"
  probe_all
  for label in $CHECK_LABELS; do
    report_check "$label"
  done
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
  --plan-fail <word>      In a dry run, fail any planned step whose argv contains <word> (repeatable; also OSL_PLAN_FAIL)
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
      --plan-fail)
        [ $# -ge 2 ] || die "--plan-fail needs a word"
        PLAN_FAIL_WORDS="${PLAN_FAIL_WORDS:+$PLAN_FAIL_WORDS }$2"
        shift 2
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
  case "$(fact secure_boot)" in
    enabled)
      log "Secure Boot is enabled; enrolling the linux-surface signing key"
      install_packages fallback "$MOK_PACKAGE" \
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
  case "$(fact firewall)" in
    ufw)
      log "Allowing companion web app on TCP $COMPANION_PORT (ufw)"
      run warn ufw allow "$COMPANION_PORT/tcp" comment "OpenSkyLight companion"
      ;;
    firewalld)
      log "Allowing companion web app on TCP $COMPANION_PORT (firewalld)"
      run warn firewall-cmd --add-port="$COMPANION_PORT/tcp"
      run warn firewall-cmd --permanent --add-port="$COMPANION_PORT/tcp"
      ;;
    *)
      log "No firewall detected; nothing to open for TCP $COMPANION_PORT"
      ;;
  esac
}

# Ordered preference: the first FUSE 2 runtime that installs wins. A dry run
# cannot fail a step, so the plan shows the port's first choice.
install_appimage_runtime() {
  if install_first fuse_runtime "${ADAPTER_APPIMAGE_RUNTIME_PACKAGES[@]}"; then
    log "FUSE 2 runtime: $(fact fuse_runtime)"
    return 0
  fi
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
  if install_first browser_package "${ADAPTER_BROWSER_PACKAGES[@]}"; then
    log "Browser package: $(fact browser_package)"
  else
    log "warning: no browser package installed from: ${ADAPTER_BROWSER_PACKAGES[*]}"
  fi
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
  # Only these two decide whether the unit will ever start, so only these two
  # are fallback: anything else failing is this step failing. A unit left behind
  # after a failed enable would be a second supervisor beside the autostart
  # entry, so it goes with the failure.
  if ! run fallback loginctl enable-linger "$KIOSK_USER" \
    || ! run fallback runuser -u "$KIOSK_USER" -- env XDG_RUNTIME_DIR="/run/user/$uid" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" systemctl --user enable openskylight-kiosk.service; then
    run rm -f "$unit_dir/openskylight-kiosk.service"
    return 1
  fi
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
  if ! id "$KIOSK_USER" >/dev/null 2>&1; then
    log "Creating kiosk user '$KIOSK_USER'"
    run useradd -m -s /bin/bash "$KIOSK_USER"
    run warn usermod -aG video,audio,input "$KIOSK_USER"
  fi

  local exec_line
  if payload_mode_is browser; then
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
  run warn usermod -aG autologin "$KIOSK_USER"
}

main() {
  parse_args "$@"
  require_adapter_contract
  require_check_table
  preflight
  require_root
  detect_distro
  if step_enabled kernel; then
    adapter_add_surface_repo
    adapter_install_surface_kernel
    if step_enabled mok; then
      enroll_mok
    else
      log "Skipping Secure Boot key enrollment (--skip-mok)"
    fi
  else
    log "Skipping kernel installation (--skip-kernel)"
  fi
  if step_enabled browser; then
    install_browser_kiosk
  else
    resolve_payload_url
    install_appimage
  fi
  if step_enabled autologin; then
    configure_kiosk
  else
    log "Skipping autologin and autostart (--skip-autologin)"
  fi
  if step_enabled firewall; then
    configure_firewall
  else
    log "Skipping firewall configuration (--skip-firewall)"
  fi
  log "Done. Reboot to activate the surface kernel and start the kiosk."
  log "After reboot, verify the kernel with: uname -r   (output must contain 'surface')"
}

# Sourcing this script (which CI does to exercise the fact store and the plan)
# must not run it.
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
