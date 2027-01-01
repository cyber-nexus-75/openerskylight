#!/usr/bin/env bash
# Generated from src/adapter-arch.sh, src/flow-seam.sh, src/release-asset.sh, src/flow.sh, src/kiosk.sh and wall.json by build.sh. Edit those files, not this one.
WALL_INSTALL_DIR='/opt/openskylight'
WALL_PAYLOAD_FILE='openskylight.AppImage'
WALL_UNIT='openskylight-kiosk.service'
WALL_LAUNCHER='/usr/local/bin/openskylight-kiosk'
WALL_KIOSK_USER='kiosk'
WALL_APP_REPO='cyber-nexus-75/OpenSkyLight'
WALL_COMPANION_PORT=8420
WALL_HEALTH_PORT=8421
WALL_ELF_MAGIC='7f454c46'
WALL_ROLLBACK_SUFFIX='.good'
WALL_SWAP_STAGING_SUFFIX='.new'
WALL_INTEGRATIONS_FILE='/etc/openskylight/integrations.env'
WALL_DB_PATH='~/.config/openskylight/openskylight.db'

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

#
# The seam half of the Flow: everything a seam-crossing Published script needs
# to ask the machine and record what it did, without the Flow's depth. build.sh
# emits this module after a Port adapter and before flow.sh, whose check table
# calls log and die at source time (ADR-0005), and alone with reachability.sh,
# health.sh or admin.sh for the one-run scripts, so they ship the seam and not
# the bring-up depth they never call (ADR-0009, ADR-0010). The generated admin helper is a
# separate root tool and does not cross this seam; the admin installer does.
#
# What lives here: the Machine question and its real adapter (the fixture
# adapter is emitted separately into test builds), the run record and the plan,
# run/step_write with their policy words, log/die, require_root, the
# shared flags, the shared sign-off, the shared firewall action, and package
# installation for scripts that have no Port adapter to declare one.
#
# What stays in flow.sh: the adapter contract, the Fact store, the Check and
# step tables, the Probes and judges, the steps, and main.

# The flow carries its own shell flags: a sourced test and the published script
# must fail the same way, so this is not the generator's business.
set -euo pipefail

# BASH_SOURCE[0] is this file even when it is sourced, so the prefix names the
# script rather than the shell that sourced it.
SCRIPT_NAME="$(basename "${BASH_SOURCE[0]}")"

# ── The machine ─────────────────────────────────────────────────────────
# Everything the run learns about the machine goes through the questions below,
# and one of two adapters answers them: the real machine, or a fixture machine
# assembled from a directory. A Probe asks a question instead of running
# command -v, df or id itself, so the same Probe can be exercised on a laptop, on
# the Surface and in CI without a second code path, and "which machine is this"
# is one answer rather than six overrides.
#
# Questions that produce a value read empty when there is nothing to answer, so a
# caller never trips `set -e` on a machine that simply lacks the file:
#   read <path>              the file's contents
#   list <dir> <glob>        matching entries, one per line
#   link <path>              what the symlink points at
#   byte <path> <offset>     that byte as a decimal number
#   command <name>           where the command resolves to
#   free-mb <path>           megabytes free on that filesystem
#   fetch <url> [timeout]       the response body (default 15s)
#   home <name>              the account's home directory
#   firewall                 the firewall's state: none, <name>-inactive, <name>-active
#   addresses                the machine's IP addresses, one per line
#   hostname                 the machine's hostname
# Questions that are a yes or no return a status instead:
#   exists <path>            the path is there
#   user <name>              the account exists
#   same-file <a> <b>        two paths have identical bytes
#   linger <user>            the account's user manager starts at boot
#   unit-active <user> <unit>  that account's user unit is active
#   reachable <url>          the host answered
#   listening <port>         something listens on that TCP port
#   tcp-reachable <host> <port>  the host answers on that TCP port
#   package-manager          the package manager binary: pacman, apt-get, dnf or none
#
# MACHINE_ROOT points the run at a fixture machine instead. The fixture adapter
# lives in src/machine-fixture.sh, which build.sh emits only into test builds
# (--fixtures): the published artifact never carries it, and require_machine_adapter
# refuses the name in a build that does not, so the suite is its only caller by
# construction rather than by comment.
MACHINE_ADAPTER="${MACHINE_ADAPTER:-${MACHINE_ROOT:+fixture}}"
MACHINE_ADAPTER="${MACHINE_ADAPTER:-real}"

machine() { "machine_$MACHINE_ADAPTER" "$@"; }

machine_real() {
  local question="$1" path
  shift
  case "$question" in
    read) cat "$1" 2>/dev/null || true ;;
    exists) [ -e "$1" ] ;;
    same-file) cmp -s "$1" "$2" ;;
    list) for path in "$1"/$2; do [ -e "$path" ] && basename "$path"; done; return 0 ;;
    link) [ -L "$1" ] && readlink "$1" || true ;;
    byte) od -An -tu1 -j"$2" -N1 "$1" 2>/dev/null | tr -d '[:space:]' || true ;;
    command) command -v "$1" 2>/dev/null || true ;;
    free-mb) df -Pm "$1" 2>/dev/null | awk 'NR==2 {print $4}' || true ;;
    user) id "$1" >/dev/null 2>&1 ;;
    fetch) curl -q -fsSL --max-time "${2:-15}" "$1" 2>/dev/null || true ;;
    reachable) http_reachable "$1" ;;
    home) getent passwd "$1" 2>/dev/null | cut -d: -f6 || true ;;
    linger) [ "$(loginctl show-user "$1" -p Linger --value 2>/dev/null || true)" = "yes" ] ;;
    firewall)
      # The state, not the binary: installed-but-inactive opens nothing now,
      # though ufw persists a rule added while inactive. Asked through systemd
      # so a dry run needs no root to answer it.
      if [ -n "$(command -v ufw 2>/dev/null)" ]; then
        if systemctl is-active --quiet ufw 2>/dev/null; then printf 'ufw-active\n'; else printf 'ufw-inactive\n'; fi
      elif [ -n "$(command -v firewall-cmd 2>/dev/null)" ]; then
        if systemctl is-active --quiet firewalld 2>/dev/null; then printf 'firewalld-active\n'; else printf 'firewalld-inactive\n'; fi
      else
        printf 'none\n'
      fi
      ;;
    addresses) hostname -I 2>/dev/null || true ;;
    hostname) hostname 2>/dev/null || true ;;
    listening) ss -ltn 2>/dev/null | grep "LISTEN.*:$1 " >/dev/null ;;
    unit-active) systemctl --user --machine="$1@.host" is-active "$2" >/dev/null 2>&1 ;;
    tcp-reachable) tcp_reachable "$1" "$2" ;;
    package-manager)
      # The binary name, not a declaration: a one-run script has no Port adapter
      # to declare one (ADR-0009), so the machine answers. Ordered preference,
      # the same shape as everywhere else.
      if [ -n "$(command -v pacman 2>/dev/null)" ]; then printf 'pacman\n'
      elif [ -n "$(command -v apt-get 2>/dev/null)" ]; then printf 'apt-get\n'
      elif [ -n "$(command -v dnf 2>/dev/null)" ]; then printf 'dnf\n'
      else printf 'none\n'
      fi
      ;;
    *) die "unknown machine question '$question'" ;;
  esac
}

# The machine seam dispatches on a name built from the environment
# ("machine_$MACHINE_ADAPTER"), so the name is proved before the first question
# is asked — the same declare -F idiom the port's contract uses. An adapter this
# build does not carry refuses the run here, naming itself and listing what the
# build does carry, instead of failing at the first Probe with "command not
# found". In particular the fixture adapter exists only in test builds
# (build.sh --fixtures): a published script that inherits MACHINE_ROOT — a root
# run on the wall, say — stops here rather than reading a fixture machine while
# its side effects land on the real one.
require_machine_adapter() {
  local name="machine_$MACHINE_ADAPTER" carried
  if ! declare -F "$name" >/dev/null 2>&1; then
    carried="$(compgen -A function | grep '^machine_' | grep -v '^machine$' | tr '\n' ' ')"
    die "unknown machine adapter '$MACHINE_ADAPTER'; this build carries: ${carried% }"
  fi
}

# An HTTP response of any code means the host answered; 000 means it did not.
http_reachable() {
  local code
  code="$(curl -q -sS -o /dev/null -w '%{http_code}' --max-time 10 "$1" 2>/dev/null)" || return 1
  [ -n "$code" ] && [ "$code" != "000" ]
}

# Whether a host answers on a bare TCP port — the question the tunnel's hub
# check asks, where no HTTP speaks.
tcp_reachable() {
  timeout 5 bash -c "exec 3<>/dev/tcp/$1/$2" 2>/dev/null
}

# Preserve a legacy one-run script's env value before initializing the shared
# flag. A one-run module must explicitly honor or refuse it; silently erasing
# DRY_RUN=1 could turn an expected dry run into a real root install.
# shellcheck disable=SC2034 # only the one-run modules read this; the Flow does not.
OSL_DRY_RUN_ENV="${DRY_RUN:-0}"
DRY_RUN=0
PLAN_FAIL_WORDS="${OSL_PLAN_FAIL:-}"

log() { printf '[%s] %s\n' "$SCRIPT_NAME" "$*"; }

die() { printf '[%s] ERROR: %s\n' "$SCRIPT_NAME" "$*" >&2; exit 1; }

# One predicate for words interpolated into generated, executed text: quoting
# alone is not a sufficient defense. Allowed: letters, digits and . _ ~ : / ? #
# @ ! % = - (explicitly excludes brackets, quotes, backslash, $, backtick, ;, &,
# |, <, >, ( ), commas, plus signs and all whitespace). URL callers use this
# charset; ExecStart callers reject % as well, below.
word_is_safe() {
  case "$1" in
    *[!A-Za-z0-9._~:/?#@!%=-]*) return 1 ;;
    *) return 0 ;;
  esac
}

# ── The run record ──────────────────────────────────────────────────────
# One machine-readable line per act, so tests assert on argv not prose. A dry run
# prints the record — that print is the plan — and every run keeps it, so the
# summary at the end reads what the run actually did. Lines are
# "kind<TAB>words<TAB>...": exec, write and append for work done, fail for a step
# that failed, skip for one the run declined.
#
# The record is a file rather than an array because a record must survive the
# process that writes it: kiosk_write_launcher builds the launcher's content in a
# pipeline, and an append there lands in a copy the run throws away. Where a
# caller runs is not something a caller should have to know, so the store does not
# care which process appends — only that every one of them means the same file.
#
# The name is decided once, when this module is read, so a subshell, a pipeline
# element and a command substitution all inherit it: the record is one stream
# rather than one per process, and any of them can name it for cleanup. RANDOM
# keeps a file left by a crashed run from being appended to by the next one.
RUN_RECORD_NAME="openskylight-record.$$-$RANDOM$RANDOM"
RUN_RECORD_FILE=""

run_record_path() { printf '%s/%s' "${TMPDIR:-/tmp}" "$RUN_RECORD_NAME"; }

run_record_open() {
  [ -n "$RUN_RECORD_FILE" ] && return 0
  RUN_RECORD_FILE="$(run_record_path)"
  : 2>/dev/null >> "$RUN_RECORD_FILE" || die "could not create the run record"
}

# One home for the file's lifetime, and it does not depend on having opened it: a
# run whose only record came from a subshell still cleans up after itself.
run_record_close() { rm -f "$(run_record_path)"; }

trap run_record_close EXIT

# One line per act, appended. The text is the plan record without its `plan`
# prefix, so the plan a dry run prints is the record rather than a second
# rendering of it: a caller that loses a line to a subshell loses it visibly.
record() {
  run_record_open
  printf '%s\n' "$1" >> "$RUN_RECORD_FILE"
}

plan() {
  local kind="$1" line word
  shift
  # One field per word, so the record is exactly the line a dry run prints with
  # its `plan` prefix; run_records_of space-joins them again for prose.
  line="$kind"
  for word in "$@"; do
    line="$line"$'\t'"$word"
  done
  record "$line"
  [ "$DRY_RUN" -eq 1 ] || return 0
  printf 'plan\t%s\n' "$line"
}

# Every record of one kind, one per line, fields tab-separated: the reader the
# summary is built from, faithful to the stream so a caller can name a field. A
# reader that joins on the way out turns every record into one opaque string, and
# the policy a failure carries is a field. Empty under `set -u` before the first
# record, like fact.
run_records_of() {
  local prefix line
  prefix="$1"$'\t'
  [ -n "$RUN_RECORD_FILE" ] || return 0
  while IFS= read -r line; do
    case "$line" in
      "$prefix"*) printf '%s\n' "${line#"$prefix"}" ;;
    esac
  done < "$RUN_RECORD_FILE"
  return 0
}

# A side effect, and what happens when it fails. Every step crosses this seam,
# either as argv (here) or as content on stdin (step_write below), so the failure
# rule is one word at the call rather than a `|| log` at each of fifty of them:
#   fatal     the run stops (the default: the bring-up cannot do without it),
#             in both modes: a dry run dies where a real run dies, so an `if`
#             condition around a step catches only warn and fallback returns
#   warn      log it and carry on (nice-to-have, e.g. camera firmware)
#   fallback  report the failure to the caller, which has an alternative
# A dry run cannot fail a step on its own, so --plan-fail <word> fails any step
# whose argv contains that word: the alternative branch is then planned, which
# is the only way a test can reach it.
run() {
  local policy n
  n=0
  policy="$(take_policy "$@")" || n=$?
  if [ "$n" -gt 0 ]; then
    shift "$n"
  fi
  if [ "${1:-}" = "--" ]; then
    shift
  fi
  if [ "$DRY_RUN" -eq 1 ]; then
    if plan_fails "$@"; then
      plan fail "$policy" "$@"
      case "$policy" in
        warn)
          log "  warning: $* would fail (continuing)"
          return 0
          ;;
        fatal) die "step would fail: $*" ;;
        *) return 1 ;;
      esac
    fi
    plan exec "$@"
    return 0
  fi
  if "$@"; then
    plan exec "$@"
    return 0
  fi
  plan fail "$policy" "$@"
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

# Writing a file is a side effect, so it crosses the same seam `run` is: the
# policy word, the Plan record, the --plan-fail word and the error prefix are one
# vocabulary for both shapes, and the content arrives on stdin. Inlining either
# branch at the seven writes would re-derive the dry-run case, the content indent
# and the failure policy at each of them.
step_write() {
  local verb="$1" dest rc=0 policy n
  shift
  n=0
  policy="$(take_policy "$@")" || n=$?
  if [ "$n" -gt 0 ]; then
    shift "$n"
  fi
  dest="${1:-}"
  [ -n "$dest" ] || die "a write step needs a destination path"
  if [ "$DRY_RUN" -eq 1 ]; then
    if plan_fails "$dest"; then
      plan fail "$policy" "$dest"
      case "$policy" in
        warn)
          log "  warning: $verb $dest would fail (continuing)"
          return 0
          ;;
        fatal) die "step would fail: $verb $dest" ;;
        *) return 1 ;;
      esac
    fi
    plan "$verb" "$dest"
    sed 's/^/    /'
    return 0
  fi
  if [ "$verb" = "append" ]; then
    cat >> "$dest" || rc=$?
  else
    cat > "$dest" || rc=$?
  fi
  if [ "$rc" -eq 0 ]; then
    plan "$verb" "$dest"
    return 0
  fi
  plan fail "$policy" "$dest"
  case "$policy" in
    warn)
      log "warning: $verb $dest failed (continuing)"
      return 0
      ;;
    fatal) die "step failed: $verb $dest" ;;
    *) return 1 ;;
  esac
}

# Write stdin to a file, or just print the content in dry-run mode.
write_file() { step_write write "$@"; }

# Append stdin to a file, or just print the content in dry-run mode.
append_file() { step_write append "$@"; }

require_root() {
  if [ "$DRY_RUN" -eq 1 ]; then
    log "Dry-run mode: no changes will be made"
    return
  fi
  [ "$(id -u)" -eq 0 ] || die "run with sudo (or pass --dry-run to preview changes)"
}

# ── The flags every seam-crossing script shares ─────────────────────────
# parse_common_flags parses one shared flag per call, so each script's own
# parser can hand the shared vocabulary here and keep only its own options. It
# returns the number of arguments consumed (1 or 2), or 0 when $1 is not a
# shared flag; the count travels as the return status because a command
# substitution would run the parser in a subshell and lose the globals it sets.
# --plan-fail appends — and OSL_PLAN_FAIL seeds the list above — so the flag is
# repeatable and every script crossing this seam means the same thing by it.
parse_common_flags() {
  case "${1:-}" in
    --dry-run|-n)
      DRY_RUN=1
      return 1
      ;;
    --plan-fail)
      [ $# -ge 2 ] || die "--plan-fail needs a word"
      PLAN_FAIL_WORDS="${PLAN_FAIL_WORDS:+$PLAN_FAIL_WORDS }$2"
      return 2
      ;;
    *)
      return 0
      ;;
  esac
}

# ── The argument scaffold every one-run script shares ────────────────────
# parse_one_run_args <usage-fn> [args…]
# Reachability, Health and Admin each carried this scaffold by hand — the
# legacy-DRY_RUN capture, the shared-flag loop, -h — and ADR-0010's promotion
# rule (a procedure moves into the seam when a second consumer makes it real)
# is met three times over. The fail-closed rule is a security property:
# silently erasing DRY_RUN=1 could turn an expected dry run into a real root
# install (the PR #45 incident), so it now has one writer. A one-run module
# keeps only its own options; these three have none beyond the shared flags
# and -h, so their mains call this directly and their hand-rolled parsers are
# deleted. The usage function is called by name, directly.
parse_one_run_args() {
  local usage_fn="$1"
  shift
  local n
  case "${OSL_DRY_RUN_ENV:-0}" in
    0) ;;
    1) DRY_RUN=1 ;;
    *) die "DRY_RUN must be 0 or 1 (use --dry-run/-n)" ;;
  esac
  while [ $# -gt 0 ]; do
    n=0
    parse_common_flags "$@" || n=$?
    if [ "$n" -gt 0 ]; then
      shift "$n"
      continue
    fi
    case "$1" in
      -h|--help) "$usage_fn"; exit 0 ;;
      *) die "unknown argument $1 (try --help)" ;;
    esac
  done
}

# take_policy — read a leading policy word off a step's arguments. Prints the
# policy (fatal, warn or fallback; fatal when the first word is not a policy
# word) and returns the number of arguments consumed (0 or 1) as the status —
# the same convention as parse_common_flags, so the count travels without a
# subshell losing anything. One writer for the policy vocabulary: run,
# step_write, machine_install and install_packages each parsed the leading
# word by hand before this.
take_policy() {
  case "${1:-}" in
    fatal|warn|fallback)
      printf '%s' "$1"
      return 1
      ;;
    *)
      printf 'fatal'
      return 0
      ;;
  esac
}

# ── The sign-off every seam-crossing script shares ───────────────────────
# The sign-off is a report, so it derives from the run's own record stream:
# what the run did, what failed and what it declined. A failure carries the
# policy that produced it, and the policy is the outcome: `fallback` means the
# caller had an alternative, so in a run that finished it is a recovery; `warn`
# means the run went on without it; `fatal` stops the run, so seeing one here
# is a dry-run finding. The Flow's summary composes this with what only the
# Flow knows — the step table's next actions and the facts the run left behind.
summarize_records() {
  local acted skipped entry policy
  local failed=0 recovered=0 degraded=0
  local verb="performed" faillabel="failed" recoverlabel="recovered" degradelabel="degraded"
  if [ "$DRY_RUN" -eq 1 ]; then
    verb="planned" faillabel="would fail" recoverlabel="would recover" degradelabel="would degrade"
  fi
  acted="$( { run_records_of exec; run_records_of write; run_records_of append; } | wc -l | tr -d ' ')"
  skipped="$(run_records_of skip | wc -l | tr -d ' ')"
  while IFS= read -r entry; do
    case "${entry%%$'\t'*}" in
      fallback) recovered=$((recovered + 1)) ;;
      warn) degraded=$((degraded + 1)) ;;
      *) failed=$((failed + 1)) ;;
    esac
  done < <(run_records_of fail)
  log "Summary: $acted $verb, $failed $faillabel, $recovered $recoverlabel, $degraded $degradelabel, $skipped skipped"
  while IFS= read -r entry; do
    policy="${entry%%$'\t'*}"
    entry="${entry#*$'\t'}"
    case "$policy" in
      fallback) log "  recovered: ${entry//$'\t'/ }" ;;
      warn) log "  degraded: ${entry//$'\t'/ }" ;;
      *) log "  $faillabel: ${entry//$'\t'/ }" ;;
    esac
  done < <(run_records_of fail)
  while IFS= read -r entry; do
    log "  skipped: ${entry//$'\t'/ }"
  done < <(run_records_of skip)
}

# ── The firewall action every seam-crossing script shares ────────────────
# Open a TCP port in the firewall the machine answers, from a state word: the
# Flow passes the firewall fact its Check recorded, a one-run script asks the
# machine directly. One mapping for every seam-crossing script — the copies that
# lived in configure_firewall and reachability_firewall had already diverged
# (fatal vs warn on an active ufw, --add-service vs --add-port on firewalld,
# reload vs no reload). The caller owns the policy for an ACTIVE firewall; an
# installed-but-inactive firewall always plans the allow under warn, because
# ufw persists a rule added while inactive and firewalld keeps its permanent
# configuration (ADR-0009). firewalld reloads only when active: a reload applies
# the permanent configuration to the running firewall, and an inactive one has
# nothing to apply it to yet.
#   firewall_open <state> <port> <policy> [comment]
firewall_open() {
  local state="$1" port="$2" policy="$3" comment="${4:-}"
  case "$state" in
    ufw-active)
      log "opening TCP $port (ufw)"
      if [ -n "$comment" ]; then
        run "$policy" ufw allow "$port/tcp" comment "$comment"
      else
        run "$policy" ufw allow "$port/tcp"
      fi
      ;;
    ufw-inactive)
      log "ufw is installed but inactive; the rule is persisted and takes effect if ufw is enabled"
      if [ -n "$comment" ]; then
        run warn ufw allow "$port/tcp" comment "$comment"
      else
        run warn ufw allow "$port/tcp"
      fi
      ;;
    firewalld-active)
      log "opening TCP $port (firewalld)"
      run "$policy" firewall-cmd --permanent --add-port="$port/tcp"
      run "$policy" firewall-cmd --reload
      ;;
    firewalld-inactive)
      log "firewalld is installed but inactive; the allow is planned under warn and may degrade"
      run warn firewall-cmd --permanent --add-port="$port/tcp"
      ;;
    *)
      log "no firewall detected; nothing to open for TCP $port"
      ;;
  esac
}

# ── Package installation for scripts with no Port adapter ───────────────
# A one-run script has no adapter to declare ADAPTER_INSTALL_COMMAND, so the
# machine answers which package manager it has and this table owns the argv.
# The caller owns which package provides what it needs — that name genuinely
# differs per manager (openssh vs openssh-server) and is not a seam concern.
machine_install() {
  local policy n pm
  n=0
  policy="$(take_policy "$@")" || n=$?
  if [ "$n" -gt 0 ]; then
    shift "$n"
  fi
  pm="$(machine package-manager)"
  case "$pm" in
    pacman)
      run "$policy" pacman -S --needed --noconfirm "$@"
      ;;
    apt-get)
      run "$policy" apt-get update -y
      run "$policy" apt-get install -y "$@"
      ;;
    dnf)
      run "$policy" dnf install -y "$@"
      ;;
    *)
      die "no package manager I recognise (pacman, apt-get, dnf) — install $* by hand"
      ;;
  esac
}

# Words interpolated into a systemd unit's ExecStart must also exclude %:
# systemd expands percent specifiers, while URL percent-encoding is legal. The
# common charset predicate is word_is_safe; this wrapper dies by name.
require_safe_words() {
  if ! word_is_safe "$1"; then
    die "$2 contains characters that are not allowed (safe charset only)"
  fi
  case "$1" in
    *"%"*) die "$2 contains characters that are not allowed (systemd ExecStart expands % specifiers)" ;;
  esac
  return 0
}

# ── Shared account and staged-install procedures ────────────────────────
# Admin became the second consumer of Health's staged installs and sudoers
# staging. These procedures live at the seam now; callers keep their own rule
# text, validation choice and proof policy rather than passing a bag of options.

require_account_name() {
  printf '%s' "$1" | grep -qE '^[a-z_][a-z0-9_-]*$' \
    || die "$2 must be a plain lowercase account name (letters, digits, '_', '-')"
}

# install_staged <staging> <dest> <mode> <owner> [validator argv…]
# Install an already-staged file atomically, with byte-exact idempotence. An
# optional validator runs before ownership or rename; failure removes the
# staging file and dies before the destination can change. The owner's login
# group is resolved on the target by chown owner:. A same-file answer records a
# skip; different bytes are replaced, because existence is not idempotence. A
# real-machine dry run wrote no staging file, so it conservatively plans
# replacement; fixture shapes can supply both files to prove the skip.
install_staged() {
  local staging="$1" dest="$2" mode="$3" owner="$4"
  shift 4
  if [ "$#" -gt 0 ]; then
    if ! run fallback "$@" "$staging"; then
      run rm -f "$staging"
      die "staged file failed validation: $*"
    fi
  fi
  run chown "$owner": "$staging"
  run chmod "$mode" "$staging"
  if machine exists "$dest" && machine same-file "$staging" "$dest"; then
    plan skip "install $dest (identical)"
    log "already in place, identical — keeping it: $dest"
    run rm -f "$staging"
    return 0
  fi
  run mv -f "$staging" "$dest"
  if [ "$DRY_RUN" -eq 1 ]; then
    log "planned: $dest"
  else
    log "in place: $dest"
  fi
}

# fetch_and_install <url> <dest> <mode> <owner> [validator argv…]
# Fetch to the declared staging suffix, then cross install_staged. Validation
# stays before ownership and rename, for local and fetched files alike.
fetch_and_install() {
  local url="$1" dest="$2" mode="$3" owner="$4"
  shift 4
  local staging="$dest$WALL_SWAP_STAGING_SUFFIX"
  run curl -fsSL --max-time 30 -o "$staging" "$url"
  install_staged "$staging" "$dest" "$mode" "$owner" "$@"
}

# install_sudoers <account> <dest> < rule-on-stdin
# Stage and validate a caller-supplied rule before the atomic rename. Health
# and Admin keep their own rule text and proof; this module owns the shared
# safety properties: a valid account, a private staging file, visudo, and an
# atomic mode-440 install. The staging name is dotted, so sudo ignores it.
install_sudoers() {
  local account="$1" dest="$2"
  local staging="$dest$WALL_SWAP_STAGING_SUFFIX"
  require_account_name "$account" "account"
  require_safe_words "$dest" "the sudoers path"
  write_file "$staging"
  run chmod 600 "$staging"
  if ! run fallback visudo -c -f "$staging"; then
    run rm -f "$staging"
    die "sudoers syntax check failed — no grant was written"
  fi
  install_staged "$staging" "$dest" 440 root
}

# latest_appimage_url — one writer for a security-relevant parse.
#
# Read a GitHub "releases/latest" body on stdin and print the
# browser_download_url of its first .AppImage asset — https only, or
# nothing. The URL is later fetched and, on a wall, installed and executed
# as root, so the scheme policy is part of the answer: plain http is
# refused everywhere.
#
# The Flow, the admin helper and the live-ISO builder each answered this
# question with their own regex and their own scheme acceptance — the helper
# accepted http, the builder matched on the asset name — and real bugs hid
# in the differences. They now share this module: build.sh inlines it into
# the Port scripts and the admin helper, and iso/build-live.sh sources it.
# It is a pure parse, not a Flow-seam procedure: it asks the Machine
# nothing, so the helper stays a non-consumer of the seam (GLOSSARY Admin).
latest_appimage_url() {
  grep -oE '"browser_download_url":[[:space:]]*"https:[^"]+\.AppImage"' \
    | head -n 1 \
    | sed -E 's/.*"(https:[^"]+)"$/\1/'
}

#
# The flow carries its own shell flags: a sourced test and the published script
# must fail the same way, so this is not the generator's business.
set -euo pipefail

# The Flow's depth half, concatenated after the seam half (flow-seam.sh) and
# before the kiosk session by build.sh, which also appends the entry point at
# the end. Everything a Published script needs to ask the machine and record
# what it did lives in the seam half; what lives here is the bring-up itself.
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
ADAPTER_CONTRACT_DECLARATIONS="ADAPTER_SUPPORTED_IDS ADAPTER_DERIVATIVE_TOKENS ADAPTER_PACKAGE_MANAGER ADAPTER_SURFACE_REPO_URL ADAPTER_SURFACE_PACKAGES ADAPTER_BROWSER_PACKAGES ADAPTER_APPIMAGE_RUNTIME_PACKAGES ADAPTER_INSTALL_COMMAND"
ADAPTER_CONTRACT_FUNCTIONS="adapter_add_surface_repo adapter_install_surface_kernel adapter_mok_notice"

SURFACE_KEY_URL="https://raw.githubusercontent.com/linux-surface/linux-surface/master/pkg/keys/surface.asc"
MOK_PACKAGE="linux-surface-secureboot-mok"
# The wall's layout is declared once, in wall.json, and inlined into every
# published script by build.sh as WALL_* variables; these names are the flow's
# own vocabulary for the same facts, so no reader depends on the emission.
INSTALL_DIR="$WALL_INSTALL_DIR"
DEFAULT_KIOSK_USER="$WALL_KIOSK_USER"
DEFAULT_APPIMAGE_REPO="$WALL_APP_REPO"
# Overridable so a case can point the release lookup at an endpoint it controls
# instead of depending on the state of a real repository.
GITHUB_API="${GITHUB_API:-https://api.github.com}"
# electron-builder's update metadata for the Linux AppImage: the file the app
# reads to find its next version. A release that publishes the asset without it
# installs a kiosk that cannot update itself.
UPDATE_METADATA_ASSET="latest-linux.yml"
COMPANION_PORT="$WALL_COMPANION_PORT"
# Display managers a machine can plausibly run. greetd is deliberately absent:
# it is Wayland-first, and its binary's presence does not imply an X11 session
# this kiosk can autologin into.
KNOWN_DISPLAY_MANAGERS="sddm lightdm gdm3 xdm lxdm"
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

# ── The check table ─────────────────────────────────────────────────────
# A preflight report is a list of named checks, one plan record each. A check is
# written down once, as a call: the label the record prints, how it behaves in a
# dry run, the step whose gate decides whether it is asked, the facts it records,
# the facts it reads, and the remedy a failure prints. One call writes all six
# columns, so a column cannot be forgotten — `-` is how a row declares it has
# none, which is a statement rather than a default.
#
# The question and the verdict are not columns: they are named after the label
# (probe_<label>, judge_<label>), because a second spelling of one name is the
# list this table replaced. A judge answers through verdict(), so the status
# vocabulary exists once. require_check_table proves the members agree, the words
# are known, and no row reads a fact that is recorded below it.
#
# A row reads the facts of the rows above it because the run asks them in this
# order: `curl` is third for that reason alone, and the guard is what holds it
# there.

check_row() {
  # The arity is checked before the columns are expanded: under `set -u` a short
  # row would otherwise die as "unbound variable" and name no column at all.
  [ $# -eq 6 ] || die "check_row needs label, dry policy, gate, records, reads and remedy; got $# for '${1:-?}'"
  local label="$1" dry="$2" needs="$3" records="$4" reads="$5" remedy="$6"
  CHECK_ORDER="${CHECK_ORDER:+$CHECK_ORDER }$label"
  CHECK_DRY["$label"]="$dry"
  CHECK_NEEDS["$label"]="$needs"
  CHECK_RECORDS["$label"]="$records"
  CHECK_READS["$label"]="$reads"
  CHECK_REMEDY["$label"]="$remedy"
}

CHECK_ORDER=""
declare -A CHECK_DRY=() CHECK_NEEDS=() CHECK_RECORDS=() CHECK_READS=() CHECK_REMEDY=()

# The columns, in order: label, dry-run policy, the step whose gate decides
# whether the question is asked (`-` for every machine in every mode), the facts
# the Probe records, the facts the judge reads, and the remedy a failure prints.
#
# target: the machine the kiosk will run on, and a --dry-run often runs
# somewhere else (a CI runner, a laptop), so a failure there is reported as a
# warning. local: a truth about this machine either way, so it stays fatal.
#
# The remedy is only for a check whose judge can fail: secure-boot, firewall and
# kiosk-user report ok or warn, so a remedy for them would be text nothing can
# print, and check_remedy says so by name rather than printing a fallback.
check_row distro local - "distro_name distro_support" - \
  "the ports target Debian 13+ / Ubuntu 22.04+ and CachyOS / Arch; the package-manager check is the real blocker"
check_row package-manager local - package_manager - \
  "install apt-get (Debian port) or pacman (Arch port), or run the port that matches this machine"
check_row curl local - curl - \
  "install curl (apt-get install curl, or pacman -S curl) and rerun"
check_row x11-session target autologin x11_session - \
  "install an X11 session, e.g. xfce4-session, and rerun"
check_row display-manager target autologin "display_manager display_managers_installed" - \
  "switch to a display manager the check record lists, or configure autologin for this one by hand"
check_row surface-repo local kernel surface_repo curl \
  "the linux-surface mirror did not answer; check the network and rerun"
check_row secure-boot local - secure_boot - -
check_row disk-boot target kernel disk_boot_mb - \
  "/boot needs at least $DISK_BOOT_MIN_MB MB free for the surface kernel"
check_row disk-payload target payload disk_payload_mb - \
  "free at least $DISK_PAYLOAD_MIN_MB MB for the AppImage"
check_row payload target payload "payload payload_url payload_update_metadata" curl \
  "pass --appimage <url> with a release asset, or publish an .AppImage release in the repo"
check_row kiosk-url target browser "kiosk_url kiosk_url_origin" curl \
  "the kiosk URL did not answer; check the server is running and the address is reachable"
check_row firewall local firewall firewall - -
check_row kiosk-user local autologin kiosk_user - -

# The status vocabulary, in one place: a judge answers through this, so a word
# the report does not know is a failure at start-up rather than a record that
# means nothing. "<status><TAB><detail>", which is what plan check prints.
verdict() {
  local status="$1" detail="${2:-}"
  case "$status" in
    ok|warn|fail) : ;;
    *) die "unknown verdict '$status': a judge answers ok, warn or fail" ;;
  esac
  if [ -n "$detail" ]; then
    printf '%s\t%s' "$status" "$detail"
  else
    printf '%s' "$status"
  fi
}

# The remedy a failed check prints. A row that declares none is a row whose judge
# cannot fail, so this is reached only by a judge and a table that disagree.
check_remedy() {
  local remedy="${CHECK_REMEDY[$1]:-}"
  [ -n "$remedy" ] || die "no check row for '$1'"
  [ "$remedy" != - ] \
    || die "the '$1' check declares no remedy, so it cannot fail; judge_${1//-/_} failed anyway"
  printf '%s' "$remedy"
}

# The step whose gate decides whether a Check is asked, or empty for a row that
# declares none. One reader, so `-` is spelled in one place and a label that is
# not a row is named rather than quietly treated as always-asked.
check_gate() {
  local gate="${CHECK_NEEDS[$1]:-}"
  [ -n "$gate" ] || die "no check row for '$1'"
  [ "$gate" != - ] || gate=""
  printf '%s' "$gate"
}

# Whether a Check is asked, and therefore reported: the step its row names has
# to be on. Both passes over the table ask this one function, so the record and
# the Probe behind it cannot disagree about whether the run asked.
check_enabled() {
  local gate
  gate="$(check_gate "$1")"
  [ -z "$gate" ] || step_enabled "$gate"
}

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

# ── The step table ──────────────────────────────────────────────────────
# One row per step of the bring-up, in the order the run performs them: the flag
# that turns it off, the state that flag clears, the mode that selects it, the
# step it needs, the line it logs when it does not run, the usage text and the
# procedure that performs it. Every reader — step_enabled, parse_args, usage,
# probe_all and main — asks this table, so a new gated step is one row here and
# the flag's spelling, default, gate, skip line and help text cannot drift apart.
STEP_ORDER="kernel mok payload browser autologin firewall"

declare -A STEP_FLAG=(
  [kernel]=--skip-kernel [mok]=--skip-mok [payload]="" [browser]=""
  [autologin]=--skip-autologin [firewall]=--skip-firewall
)

# The state the flag clears. Empty for a step the payload mode selects instead.
declare -A STEP_STATE=(
  [kernel]=WITH_KERNEL [mok]=WITH_MOK [payload]=""
  [browser]="" [autologin]=WITH_AUTOLOGIN [firewall]=WITH_FIREWALL
)

declare -A STEP_MODE=( [payload]=appimage [browser]=browser )

# A step that cannot run unless another one does: the MOK package enrols a key
# the kernel step installed, so it is off whenever the kernel step is.
declare -A STEP_NEEDS=( [mok]=kernel )

# What a skipped step says, without the verb: skip() adds "Skipping" and records
# the rest, so the same words reach the operator and the summary.
declare -A STEP_SKIP=(
  [kernel]="kernel installation (--skip-kernel)"
  [mok]="Secure Boot key enrollment (--skip-mok)"
  [payload]="AppImage installation (browser mode)"
  [browser]="the browser kiosk (AppImage mode)"
  [autologin]="autologin and autostart (--skip-autologin)"
  [firewall]="firewall configuration (--skip-firewall)"
)

declare -A STEP_USAGE=(
  [kernel]="Do not add the linux-surface repo or install the kernel (for an already-converted machine)"
  [mok]="Do not enroll the linux-surface Secure Boot key"
  [autologin]="Do not configure the display manager autologin or the autostart entry"
  [firewall]="Do not open the companion web app port (TCP $COMPANION_PORT)"
)

declare -A STEP_RUN=(
  [kernel]=run_kernel_step [mok]=enroll_mok [payload]=install_appimage
  [browser]=install_browser_kiosk [autologin]=install_kiosk_session
  [firewall]=configure_firewall
)

# Whether a step runs. One gate, read by preflight and main alike, so a check and
# the step it gates cannot disagree about whether something will happen.
step_enabled() {
  local step="$1" state mode needs
  case " $STEP_ORDER " in
    *" $step "*) : ;;
    *) die "unknown step '$step'" ;;
  esac
  state="${STEP_STATE[$step]:-}"
  if [ -n "$state" ] && [ "${!state}" -eq 0 ]; then
    return 1
  fi
  mode="${STEP_MODE[$step]:-}"
  if [ -n "$mode" ] && ! payload_mode_is "$mode"; then
    return 1
  fi
  needs="${STEP_NEEDS[$step]:-}"
  if [ -n "$needs" ] && ! step_enabled "$needs"; then
    return 1
  fi
  return 0
}

# Why a step does not run, in the terms the table records: the step it depends
# on, or the mode that selects it, or the flag the operator passed.
step_skip_line() {
  local step="$1" needs
  needs="${STEP_NEEDS[$step]:-}"
  if [ -n "$needs" ] && ! step_enabled "$needs"; then
    printf '%s (%s step is off)' "$step" "$needs"
    return 0
  fi
  printf '%s' "${STEP_SKIP[$step]:-}"
}

# A step the run declined, by name. It is an act like any other, so it goes
# through plan: the operator reads it, the summary counts it, and a dry run prints
# it with the rest — a plan that lists what a run would do and silently omits what
# it would decline is a plan you cannot review.
skip() {
  plan skip "$*"
  log "Skipping $*"
}

# The step a --skip-* flag turns off, so parse_args carries no copy of the flag
# vocabulary and an unknown --skip-* is refused like any other unknown option.
step_for_flag() {
  local flag="$1" step
  for step in $STEP_ORDER; do
    if [ -n "${STEP_FLAG[$step]:-}" ] && [ "${STEP_FLAG[$step]}" = "$flag" ]; then
      printf '%s' "$step"
      return 0
    fi
  done
}

# A row with no procedure, no skip line, a state that is not declared or a flag
# with no help text would make main log nothing or fail at the last moment, so
# the table proves itself before the run starts, as the check table does.
require_step_table() {
  local step state needs missing="" seen=""
  for step in $STEP_ORDER; do
    declare -F "${STEP_RUN[$step]:-}" >/dev/null 2>&1 \
      || missing="$missing STEP_RUN[$step]=${STEP_RUN[$step]:-}"
    [ -n "${STEP_SKIP[$step]:-}" ] || missing="$missing STEP_SKIP[$step]"
    state="${STEP_STATE[$step]:-}"
    [ -z "$state" ] || declare -p "$state" >/dev/null 2>&1 || missing="$missing $state"
    [ -z "${STEP_FLAG[$step]:-}" ] || [ -n "${STEP_USAGE[$step]:-}" ] \
      || missing="$missing STEP_USAGE[$step]"
    # A step may only need a step above it: main runs the table in this order.
    needs="${STEP_NEEDS[$step]:-}"
    if [ -n "$needs" ]; then
      case " $seen " in
        *" $needs "*) : ;;
        *) missing="$missing STEP_NEEDS[$step]='$needs' (not a step above $step)" ;;
      esac
    fi
    seen="${seen:+$seen }$step"
  done
  # The reverse direction: a need declared for a step the table does not run is
  # never read, and the step it meant to gate runs ungated.
  for step in "${!STEP_NEEDS[@]}"; do
    case " $STEP_ORDER " in
      *" $step "*) : ;;
      *) missing="$missing STEP_NEEDS[$step] (not a step)" ;;
    esac
  done
  [ -z "$missing" ] || die "the step table is incomplete; missing:$missing"
}

# A row that names a missing Probe or judge, a dry-run policy that is not one of
# the two, a gate that is not a step, a Fact nobody records, or a read of a Fact
# recorded below it would put a record in the plan that means nothing — or ask a
# question of a Fact the run has not discovered yet, which is the order bug this
# column exists to stop. Everything here is proved before preflight.
require_check_table() {
  local label missing="" name word seen="" policy gate records reads remedy
  for label in $CHECK_ORDER; do
    name="judge_${label//-/_}"
    declare -F "$name" >/dev/null 2>&1 || missing="$missing $name"
    name="probe_${label//-/_}"
    declare -F "$name" >/dev/null 2>&1 || missing="$missing $name"
    policy="${CHECK_DRY[$label]:-}"
    case "$policy" in
      local|target) : ;;
      *) missing="$missing CHECK_DRY[$label]='$policy'" ;;
    esac
    gate="${CHECK_NEEDS[$label]:--}"
    case "$gate" in
      -) : ;;
      *)
        case " $STEP_ORDER " in
          *" $gate "*) : ;;
          *) missing="$missing CHECK_NEEDS[$label]='$gate' (not a step)" ;;
        esac
        ;;
    esac
    records="${CHECK_RECORDS[$label]:-}"
    [ -n "$records" ] || missing="$missing CHECK_RECORDS[$label]"
    reads="${CHECK_READS[$label]:-}"
    [ -n "$reads" ] || missing="$missing CHECK_READS[$label]"
    remedy="${CHECK_REMEDY[$label]:-}"
    [ -n "$remedy" ] || missing="$missing CHECK_REMEDY[$label]"
    # A row may only read what a row above it records: preflight asks the rows in
    # this order, so a reader above its writer asks an empty store.
    for word in $reads; do
      [ "$word" = - ] && continue
      case " $seen " in
        *" $word "*) : ;;
        *) missing="$missing CHECK_READS[$label] reads '$word', recorded by no row above it" ;;
      esac
    done
    for word in $records; do
      [ "$word" = - ] || seen="${seen:+$seen }$word"
    done
  done
  for name in $(compgen -A function | grep '^judge_' | tr '\n' ' '); do
    label="${name#judge_}"
    label="${label//_/-}"
    case " $CHECK_ORDER " in
      *" $label "*) : ;;
      *) missing="$missing $name (no row)" ;;
    esac
  done
  # The reverse direction for Probes too: probe_all is the loop over the table,
  # not a question, so it is the one name here that needs no row.
  for name in $(compgen -A function | grep '^probe_' | grep -v '^probe_all$' | tr '\n' ' '); do
    label="${name#probe_}"
    label="${label//_/-}"
    case " $CHECK_ORDER " in
      *" $label "*) : ;;
      *) missing="$missing $name (no row)" ;;
    esac
  done
  [ -z "$missing" ] || die "the check table is incomplete; missing:$missing"
}

# A port whose adapter is incomplete must not reach the first side effect. A
# missing procedure is "command not found" halfway through the bring-up, once
# the kernel and the payload are installed; a missing declaration is worse,
# because the probe answers a wrong fact and the plan lies instead of stopping.
require_adapter_contract() {
  local missing="" name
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
}

# Install packages by name with the port's command. The command is the
# adapter's declaration and the policy is this side's, so a port cannot decide
# what happens when an install fails.
install_packages() {
  local policy n
  n=0
  policy="$(take_policy "$@")" || n=$?
  if [ "$n" -gt 0 ]; then
    shift "$n"
  fi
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

# One verdict per row of the check table, in the same order. A judge reads the
# facts its row declares and answers through verdict(), so it cannot print a
# status the report does not know and cannot decide whether its own question is
# asked — that is the row's gate. A judge is still a pure reader, so the decision
# for a check can be tested on its own, without a machine and without a plan.
judge_distro() {
  case "$(fact distro_support)" in
    supported) verdict ok "$(fact distro_name)" ;;
    derivative) verdict warn "$(fact distro_name) (derivative; this port assumes its tooling)" ;;
    *) verdict warn "$(fact distro_name) (unrecognised; the toolchain checks below are the blocker)" ;;
  esac
}

judge_package_manager() {
  local pm
  pm="$(fact package_manager)"
  if [ -n "$pm" ]; then
    verdict ok "$pm"
  else
    verdict fail 'no package manager found'
  fi
}

judge_curl() {
  local bin
  bin="$(fact curl)"
  if [ -n "$bin" ]; then
    verdict ok "$bin"
  else
    verdict fail 'curl not found; the surface key and the payload are fetched with it'
  fi
}

judge_x11_session() {
  local session
  session="$(fact x11_session)"
  if [ -n "$session" ]; then
    verdict ok "$session"
  else
    verdict fail 'no X11 session in /usr/share/xsessions'
  fi
}

judge_display_manager() {
  local dm installed
  dm="$(fact display_manager)"
  installed="$(fact display_managers_installed)"
  if [ -z "$dm" ]; then
    if [ -n "$installed" ]; then
      verdict warn "no display manager active; installed: $installed"
    else
      verdict fail 'no display manager found'
    fi
    return 0
  fi
  if autologin_writer_exists "$dm"; then
    verdict ok "$dm (active)"
  else
    verdict fail "$dm is active; this flow writes autologin for $(autologin_writers)"
  fi
}

judge_surface_repo() {
  case "$(fact surface_repo)" in
    reachable) verdict ok 'mirror answered' ;;
    *) verdict warn 'the linux-surface mirror did not answer' ;;
  esac
}

judge_secure_boot() {
  case "$(fact secure_boot)" in
    enabled) verdict ok 'enabled' ;;
    disabled) verdict ok 'disabled' ;;
    *) verdict warn 'unreadable (no efivars); verify after reboot' ;;
  esac
}

judge_disk_boot() {
  local mb
  mb="$(fact disk_boot_mb)"
  if [ -z "$mb" ]; then
    verdict warn 'could not measure free space on /boot'
  elif [ "$mb" -ge "$DISK_BOOT_MIN_MB" ]; then
    verdict ok "$mb MB free"
  else
    verdict fail "$mb MB free, need $DISK_BOOT_MIN_MB MB"
  fi
}

judge_disk_payload() {
  local mb
  mb="$(fact disk_payload_mb)"
  if [ -z "$mb" ]; then
    verdict warn 'could not measure free space for the payload'
  elif [ "$mb" -ge "$DISK_PAYLOAD_MIN_MB" ]; then
    verdict ok "$mb MB free"
  else
    verdict fail "$mb MB free, need $DISK_PAYLOAD_MIN_MB MB"
  fi
}

judge_payload() {
  local url
  url="$(fact payload_url)"
  case "$(fact payload)" in
    ready)
      # A release without the update metadata installs a kiosk that can never
      # replace itself, so the record names it while the operator is still here
      # rather than leaving an updater that fails quietly at 3am.
      if [ "$(fact payload_update_metadata)" = absent ]; then
        verdict warn "$url (that release publishes no $UPDATE_METADATA_ASSET, so the kiosk cannot update itself)"
      else
        verdict ok "$url"
      fi
      ;;
    unresolved) verdict fail "no .AppImage asset in the latest release of ${APPIMAGE_REPO:-$DEFAULT_APPIMAGE_REPO}" ;;
    unknown) verdict warn 'not checked (curl missing)' ;;
  esac
}

judge_kiosk_url() {
  local origin
  origin="$(fact kiosk_url_origin)"
  case "$(fact kiosk_url)" in
    reachable) verdict ok "${origin:-the server} answered" ;;
    unknown) verdict warn 'not checked (could not derive a probe endpoint)' ;;
    *) verdict warn "${origin:-the server} did not answer" ;;
  esac
}

judge_firewall() {
  local fw
  fw="$(fact firewall)"
  case "$fw" in
    none) verdict warn "no ufw or firewalld; nothing to open for TCP $COMPANION_PORT" ;;
    *-active) verdict ok "$fw" ;;
    *) verdict warn "$fw (installed but inactive; TCP $COMPANION_PORT is not open now)" ;;
  esac
}

# The kiosk user is a fact, not a session question: with --skip-autologin the row's
# gate keeps the whole check out of the run (ADR-0003), so this judge answers the
# one question it has left — does the account exist, or will the run create it.
judge_kiosk_user() {
  case "$(fact kiosk_user)" in
    exists) verdict ok "$KIOSK_USER (existing account)" ;;
    *) verdict ok "$KIOSK_USER (will be created)" ;;
  esac
}

# One check record: the verdict from the judge, the dry-run policy and the
# wording from the table. A caller decides nothing, so there is no third status
# for it to get wrong — not even a skipped one: a Check the run did not ask has
# no verdict, so preflight never calls this for one (ADR-0003).
report_check() {
  local label="$1" record status detail policy
  record="$("judge_${label//-/_}")"
  if [ -z "$record" ]; then
    die "the '$label' check produced no verdict; judge_${label//-/_} does not cover the fact it was given"
  fi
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

# The facts below are read from the machine the same way on every port; only the
# datum the adapter declares differs, so the discovery lives here, and each Probe
# asks the machine a question instead of reading the machine itself.
# A distribution's release file is machine text, and the flow's rule is that a
# seam takes argv and never a string to execute — so this reads the assignments
# it needs instead of sourcing the file. A line that is not KEY=value matches
# nothing, so a malformed file is a distro the run reports rather than a line it
# runs, and a fixture can express a computed ID without the run computing it.
# An absent key reads empty, the way fact does, so `set -e` is not a trap for a
# file that simply omits one.
os_release_value() {
  local release="$1" key="$2" line
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      "$key="*) : ;;
      *) continue ;;
    esac
    line="${line#*=}"
    # One layer of matching quotes, the way the shell's own reader would.
    case "$line" in
      \"*\") line="${line#\"}" ; line="${line%\"}" ;;
      \'*\') line="${line#\'}" ; line="${line%\'}" ;;
    esac
    printf '%s' "$line"
    return 0
  done <<< "$release"
  return 0
}

probe_distro() {
  local os_release="/etc/os-release" token id id_like release
  local name="unknown" support="unsupported"
  release="$(machine read "$os_release")"
  if [ -n "$release" ]; then
    id="$(os_release_value "$release" ID)"
    id_like="$(os_release_value "$release" ID_LIKE)"
    name="$(os_release_value "$release" PRETTY_NAME)"
    [ -n "$name" ] || name="${id:-unknown}"
    case " ${ADAPTER_SUPPORTED_IDS:-} " in
      *" $id "*) support="supported" ;;
      *)
        for token in ${ADAPTER_DERIVATIVE_TOKENS:-}; do
          case " $id_like " in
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
  # The port names the manager; the machine says whether it is installed, and the
  # fact keeps the name the port declared.
  if [ -n "${ADAPTER_PACKAGE_MANAGER:-}" ] \
    && [ -n "$(machine command "$ADAPTER_PACKAGE_MANAGER")" ]; then
    found="$ADAPTER_PACKAGE_MANAGER"
  fi
  record_fact package_manager "$found"
}

# First .desktop session in the directory, alphabetically, as autologin needs a
# session name and not a path. The directory is the machine's, so a fixture
# machine answers it too.
probe_x11_session() {
  local entry session=""
  for entry in $(machine list /usr/share/xsessions '*.desktop'); do
    session="${entry%.desktop}"
    break
  done
  record_fact x11_session "$session"
}

# The display manager that will start the session is the one systemd points
# display-manager.service at, which is the same symlink on every port. The
# installed managers are reported beside it: a machine with a manager installed
# but not active cannot be autologged into, and saying so beats picking one and
# writing a file nothing reads.
probe_display_manager() {
  local active="" installed="" dm
  active="$(machine link /etc/systemd/system/display-manager.service)"
  case "$active" in
    # A manager masked with `systemctl mask` points at /dev/null: nothing will
    # start the session, so it is not an active manager either.
    ""|/dev/null) active="" ;;
    *) active="${active##*/}" ; active="${active%.service}" ;;
  esac
  for dm in $KNOWN_DISPLAY_MANAGERS; do
    if [ -n "$(machine command "$dm")" ]; then
      installed="${installed:+$installed }$dm"
    fi
  done
  record_fact display_manager "$active"
  record_fact display_managers_installed "$installed"
}

probe_surface_repo() {
  local state="unreachable"
  if [ -n "${ADAPTER_SURFACE_REPO_URL:-}" ] && [ -n "$(fact curl)" ] \
    && machine reachable "$ADAPTER_SURFACE_REPO_URL"; then
    state="reachable"
  fi
  record_fact surface_repo "$state"
}

probe_curl() {
  record_fact curl "$(machine command curl)"
}

# Secure Boot state lives in the same efivars on every distro, so this probe is
# platform-neutral and needs no extra package to answer.
probe_secure_boot() {
  local f value state="unknown"
  for f in $(machine list /sys/firmware/efi/efivars 'SecureBoot-*'); do
    value="$(machine byte "/sys/firmware/efi/efivars/$f" 4)"
    case "$value" in
      1) state="enabled" ;;
      0) state="disabled" ;;
    esac
    break
  done
  record_fact secure_boot "$state"
}

# Where the payload will land: the install directory, or the nearest directory
# above it that exists. Only the payload's disk Check asks this.
payload_dir() {
  local dir="$INSTALL_DIR"
  while ! machine exists "$dir" && [ "$dir" != "/" ]; do
    dir="$(dirname "$dir")"
  done
  printf '%s' "$dir"
}

# Two Checks ask about free space, one per path: the question is the same, so the
# Probes are too, and each answers only its own Fact.
probe_disk_boot() {
  if machine exists /boot; then
    record_fact disk_boot_mb "$(machine free-mb /boot)"
  fi
}

probe_disk_payload() {
  record_fact disk_payload_mb "$(machine free-mb "$(payload_dir)")"
}

# One release lookup, asked once per run rather than once per step. The URL
# recorded here is the one the download uses, and no step writes it again: a
# plan that cannot resolve an asset says so instead of inventing one. Browser
# mode runs no AppImage, and its row's gate is what keeps this question out of it.
#
# That one answer also says whether the release can update itself: an AppImage
# finds its next version through `latest-linux.yml`, so an asset published
# without it installs a kiosk that never updates and never says why. An explicit
# --appimage URL is a bare asset with no release behind it to ask, so its answer
# stays unknown rather than guessed.
probe_payload() {
  local repo body url
  record_fact payload_url ""
  if [ -n "$APPIMAGE_URL" ]; then
    record_fact payload ready
    record_fact payload_url "$APPIMAGE_URL"
    record_fact payload_update_metadata unknown
    return 0
  fi
  if [ -z "$(fact curl)" ]; then
    record_fact payload unknown
    return 0
  fi
  repo="${APPIMAGE_REPO:-$DEFAULT_APPIMAGE_REPO}"
  log "Checking $GITHUB_API/repos/$repo/releases/latest for a .AppImage asset"
  body="$(machine fetch "$GITHUB_API/repos/$repo/releases/latest")"
  # One resolver shared with the admin helper and the live builder
  # (src/release-asset.sh): https only, first .AppImage asset.
  url="$(printf '%s\n' "$body" | latest_appimage_url)" || true
  if [ -n "$url" ]; then
    record_fact payload ready
    record_fact payload_url "$url"
    if printf '%s\n' "$body" | grep -qF -- "$UPDATE_METADATA_ASSET"; then
      record_fact payload_update_metadata present
    else
      record_fact payload_update_metadata absent
    fi
  else
    record_fact payload unresolved
  fi
}

# The origin, not the URL: the kiosk URL can carry OSL_SERVER_TOKEN in its query
# string, and a probe must not replay it to the server nor print it in a record.
# AppImage mode has no kiosk URL to ask about, and its row's gate keeps this
# question out of that mode.
probe_kiosk_url() {
  local origin state="unknown"
  record_fact kiosk_url_origin ""
  if [ -n "$(fact curl)" ]; then
    origin="$(url_origin "$KIOSK_URL")" || origin=""
    if [ -n "$origin" ]; then
      record_fact kiosk_url_origin "$origin"
      if machine reachable "$origin"; then
        state="reachable"
      else
        state="unreachable"
      fi
    fi
  fi
  record_fact kiosk_url "$state"
}

probe_firewall() {
  # One question, one answer: the seam states the firewall's condition, and
  # every reader — this Check and Reachability alike — reads the same word.
  record_fact firewall "$(machine firewall)"
}

probe_kiosk_user() {
  local state="missing"
  if machine user "$KIOSK_USER"; then
    state="exists"
  fi
  record_fact kiosk_user "$state"
}

# Every question is asked here, before the first side effect, so a run reports
# all of its problems at once instead of one per attempt. The order is the check
# table's, which is why a row may only read facts from rows above it: `curl` is
# asked before the two Checks that fetch with it.
probe_all() {
  local label
  for label in $CHECK_ORDER; do
    check_enabled "$label" || continue
    "probe_${label//-/_}"
  done
}

preflight() {
  local label failed
  log "Preflight: checking this machine before changing anything"
  probe_all
  # A Check whose step is off is not asked, so it has no verdict to report: the
  # run says which question it did not put, and why.
  for label in $CHECK_ORDER; do
    if check_enabled "$label"; then
      report_check "$label"
    else
      log "  skip  $label ($(check_gate "$label") step is off)"
    fi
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
  local step flag
  cat <<EOF
Usage: sudo ./$SCRIPT_NAME (--appimage <url> | --appimage-repo <owner/repo> | --kiosk-url <url>) [options]

Payload (exactly one):
  --appimage <url>        https URL of the OpenSkyLight .AppImage (GitHub Releases asset) — run the app locally
  --appimage-repo <r>     owner/repo to auto-resolve the latest .AppImage release from (default: $DEFAULT_APPIMAGE_REPO)
  --kiosk-url <url>       http(s) URL of a server-hosted OpenSkyLight web app (npm run start:server on the server) — the device opens it in a browser kiosk

Options:
  --kiosk-user <name>     Autologin account (default: kiosk, created if missing)
EOF
  # One line per step that has a flag, in the step table's order.
  for step in $STEP_ORDER; do
    flag="${STEP_FLAG[$step]:-}"
    [ -n "$flag" ] || continue
    printf '  %-23s %s\n' "$flag" "${STEP_USAGE[$step]}"
  done
  cat <<EOF
  --dry-run, -n           Print the plan (one tab-separated record per action) without modifying the system
  --plan-fail <word>      In a dry run, fail any planned step whose argv or write destination contains <word> (repeatable; also OSL_PLAN_FAIL)
  -h, --help              Show this help
EOF
}

# Security: APPIMAGE_URL and KIOSK_URL are interpolated into generated shell
# scripts, where quoting alone is not a sufficient defense. The common predicate
# lives in the seam; this wrapper keeps URL policy in the Flow's depth. Percent-
# encoding is allowed here, unlike in require_safe_words for ExecStart.
url_is_safe() { word_is_safe "$1"; }

parse_args() {
  local step n
  while [ $# -gt 0 ]; do
    # The shared flags first, so every Published script means the same thing by
    # them; what remains is this script's own vocabulary.
    n=0
    parse_common_flags "$@" || n=$?
    if [ "$n" -gt 0 ]; then
      shift "$n"
      continue
    fi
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
      --skip-*)
        # One arm for every gated step: the table says which state the flag
        # clears, so a new step needs no line here.
        step="$(step_for_flag "$1")"
        if [ -z "$step" ]; then
          usage >&2
          die "unknown option: $1"
        fi
        printf -v "${STEP_STATE[$step]}" '%s' 0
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

detect_distro() {
  log "Detected $(fact distro_name)"
}

enroll_mok() {
  case "$(fact secure_boot)" in
    enabled)
      log "Secure Boot is enabled; enrolling the linux-surface signing key"
      install_packages fallback "$MOK_PACKAGE" \
        || die "could not install $MOK_PACKAGE; disable Secure Boot in the firmware or enroll the key manually"
      # A dry run enrols nothing, so it has no password to record and no notice to
      # give: the enrollment happens in the run, and the summary prints it.
      if [ "$DRY_RUN" -eq 0 ]; then
        adapter_mok_notice
      fi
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

configure_firewall() {
  # The state comes from the firewall fact the Check recorded, so the plan and
  # the check record can never disagree about what the machine answered. The
  # mapping itself is the seam's, shared with every one-run script.
  firewall_open "$(fact firewall)" "$COMPANION_PORT" warn "OpenSkyLight companion"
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

# The download target is the payload_url fact and nothing else, so what the
# payload check record reported is what this step fetches. A run that resolved
# no asset has nothing to fetch: it says so by name, and plans no download,
# rather than inventing a URL the check record never reported.
install_appimage() {
  local url tmp payload
  url="$(fact payload_url)"
  if [ -z "$url" ]; then
    if [ "$DRY_RUN" -eq 1 ]; then
      skip "install_appimage: no .AppImage asset resolved (pass --appimage, or publish a release)"
      return 0
    fi
    die "no .AppImage asset found in the latest release of ${APPIMAGE_REPO:-$DEFAULT_APPIMAGE_REPO}; build one or pass --appimage"
  fi
  if [ -n "$APPIMAGE_URL" ]; then
    log "Using explicit AppImage URL"
  else
    log "Latest AppImage: $url"
  fi
  log "Installing AppImage to $INSTALL_DIR"
  install_appimage_runtime
  run mkdir -p "$INSTALL_DIR"
  # The payload is replaced by rename, never by writing over the file. A running
  # kiosk keeps its AppImage both executing and FUSE-mounted, and writing to a
  # busy executable fails with ETXTBSY (curl: (23) client returned ERROR on
  # write) — which is what a second run used to hit. A rename swaps the directory
  # entry, so the running instance keeps the old inode and the next start, or the
  # next boot, gets the new one. The staging name is the one wall.json declares,
  # so the flow, the admin helper and the app's own updater stage the same way.
  payload="$INSTALL_DIR/$WALL_PAYLOAD_FILE"
  tmp="$payload$WALL_SWAP_STAGING_SUFFIX"
  run curl -fsSL "$url" -o "$tmp"
  run chmod 755 "$tmp"
  run mv -f "$tmp" "$payload"
  # The rollback copy the launcher restores from when a payload turns out not to
  # be an AppImage: refreshed to the build just installed, so a later bad install
  # cannot resurrect this build's predecessor. The stamp's values only the
  # target knows (size, mtime), so they resolve there, not in the plan.
  run cp -f "$payload" "$payload$WALL_ROLLBACK_SUFFIX"
  run sh -c 'printf "%s %s" "$(stat -c %s "$1")" "$(stat -c %Y "$1")" > "$2"' \
    _ "$payload" "$payload$WALL_ROLLBACK_SUFFIX.stamp"
}

# Ordered preference again, and the install is the same shape on both ports
# (only the package names differ), so it happens once here. The binary path is
# not recorded: the launcher resolves it when the kiosk starts, on the machine
# that has it, so nothing here guesses one.
install_browser() {
  install_first browser_package "${ADAPTER_BROWSER_PACKAGES[@]}" \
    || die "no browser package installed from: ${ADAPTER_BROWSER_PACKAGES[*]}"
  log "Browser package: $(fact browser_package)"
  # A dry run installs nothing, so this belongs to a real run: it stops the run
  # now rather than leaving a kiosk that restarts forever.
  if [ "$DRY_RUN" -eq 0 ] \
    && [ -z "$(machine command chromium)" ] \
    && [ -z "$(machine command chromium-browser)" ]; then
    die "no chromium binary after install; the web kiosk needs one"
  fi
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


# ── The summary ─────────────────────────────────────────────────────────
# The sign-off is a report, so it derives from the run like every other report.
# The record-derived half — what the run did, what failed and what it declined —
# is the seam's summarize_records, shared with every Published script; what
# remains here is what only the Flow knows: the step table's next actions and
# the facts the run left behind. It used to be two unconditional lines, so a
# --skip-kernel run told the operator to reboot to activate the kernel it had
# just declined to install, and the MOK password was printed halfway up the
# output instead of where the operator is looking when the run ends.
summary() {
  summarize_records
  if step_enabled kernel; then
    log "Next: reboot to activate the surface kernel, then verify: uname -r   (output must contain 'surface')"
  elif step_enabled autologin; then
    log "Next: reboot when convenient; the kiosk session starts on its own from the next boot"
  else
    log "Next: this run installed no kernel and configured no session; there is nothing to reboot for"
  fi
  case "$(fact mok_enrollment)" in
    password)
      log "Secure Boot: at the next reboot, MOK Manager asks for this one-time password: $(fact mok_password)"
      ;;
    manual)
      log "Secure Boot: at the next reboot, enroll the linux-surface key with the one-time password the package printed during install"
      ;;
  esac
}

# The kernel step is the only one a port performs in two procedures: the
# repository has to exist before the packages can be installed from it.
run_kernel_step() {
  adapter_add_surface_repo
  adapter_install_surface_kernel
}

main() {
  local step
  parse_args "$@"
  require_adapter_contract
  require_machine_adapter
  require_check_table
  require_step_table
  preflight
  require_root
  detect_distro
  # The run is the step table, in order: the row that says whether a step runs is
  # the same row that says how to perform it and what a skipped one logs.
  for step in $STEP_ORDER; do
    if step_enabled "$step"; then
      "${STEP_RUN[$step]}"
    else
      skip "$(step_skip_line "$step")"
    fi
  done
  summary
}


#
# The Kiosk session: everything between "this machine has an X11 session and an
# active display manager" and "the display comes up on its own and comes back
# after a crash". Concatenated after the flow by build.sh, because it reads
# facts the flow records and crosses the flow's side-effect seam.
#
# install_kiosk_session is the interface. It reads the facts the preflight
# recorded and the payload mode, and performs the session: the kiosk user, the
# launcher, one supervisor, and the autologin entry. No caller decides which
# display manager or which supervisor to use, and nothing here prints a value
# the run would not produce: a step that cannot be described is skipped by name,
# and a step whose value only the target machine can know resolves it there.

KIOSK_LAUNCHER="$WALL_LAUNCHER"

# The command the launcher runs. The browser is resolved on the target when the
# kiosk starts, not guessed here: a dry run on a laptop has no chromium, and the
# package that wins the install is not the same path on every port.
kiosk_exec_line() {
  if payload_mode_is browser; then
    printf 'chromium="$(command -v chromium || command -v chromium-browser)"\n'
    printf '[ -n "$chromium" ] || exit 1\n'
    printf 'exec "$chromium" --kiosk --noerrdialogs --disable-infobars --disable-session-crashed-bubble --touch-events=enabled --autoplay-policy=no-user-gesture-required %s' "$KIOSK_URL"
  else
    kiosk_payload_exec_lines
  fi
}

# The AppImage branch of the launcher, and the rollback the wall's comments have
# always described: a payload that is not an AppImage — a .deb an update handed
# over, a half-written download — is never exec'd. The launcher says so in the
# journal ("not an AppImage", the line openskylight-admin status tells the
# operator to grep), restores the rollback copy the payload step and the admin
# helper keep in step, and exits non-zero when there is no valid copy. The ELF
# magic is wall.json's declaration, the same one the admin helper's elf_ok
# compares, so the two tests cannot drift apart.
kiosk_payload_exec_lines() {
  local payload="$INSTALL_DIR/$WALL_PAYLOAD_FILE"
  printf 'payload="%s"\n' "$payload"
  printf 'rollback="%s"\n' "$payload$WALL_ROLLBACK_SUFFIX"
  printf 'elf_magic="%s"\n' "$WALL_ELF_MAGIC"
  cat <<'LAUNCHER'
elf() { [ "$(head -c 4 "$1" 2>/dev/null | od -An -tx1 | tr -d ' \n')" = "$elf_magic" ]; }
if ! elf "$payload"; then
  echo "not an AppImage: $payload; restoring the rollback copy" >&2
  payload="$rollback"
  if ! elf "$payload"; then
    echo "not an AppImage: $payload; no rollback copy to restore" >&2
    exit 1
  fi
fi
exec "$payload" --kiosk
LAUNCHER
}

kiosk_ensure_user() {
  case "$(fact kiosk_user)" in
    exists) return 0 ;;
  esac
  log "Creating kiosk user '$KIOSK_USER'"
  run useradd -m -s /bin/bash "$KIOSK_USER"
  run warn usermod -aG video,audio,input "$KIOSK_USER"
}

# The authority file belongs to the session manager, not to this flow: LightDM
# leaves it in $HOME, GDM under the user's runtime directory. The unit names one
# as a default, so a file that is not there gives way to the one that is —
# resolved here, where only the target can answer.
kiosk_authority_lines() {
  printf '%s\n' '# The display belongs to the session, not to this flow. A Wayland session'
  printf '%s\n' '# gives Xwayland a display number that is not :0 and an authority file with a'
  printf '%s\n' '# random name, and a unit started at boot has neither until the session'
  printf '%s\n' '# imports them, which every desktop does on login. So they are read from the'
  printf '%s\n' '# user manager rather than written down here.'
  printf '%s\n' '# The user manager is the only source that knows this session: an inherited or'
  printf '%s\n' '# guessed value is overridden whenever the manager has one, because on a machine'
  printf '%s\n' '# with several sessions another session also owns an X socket.'
  printf '%s\n' 'for _osl_var in DISPLAY XAUTHORITY WAYLAND_DISPLAY; do'
  printf '%s\n' '  _osl_val="$(systemctl --user show-environment 2>/dev/null | sed -n "s/^${_osl_var}=//p")"'
  printf '%s\n' '  if [ -n "$_osl_val" ]; then export "${_osl_var}=${_osl_val}"; fi'
  printf '%s\n' 'done'
  printf '%s\n' '# Last resort when the manager has nothing: the conventional paths.'
  printf '%s\n' 'if [ -z "${XAUTHORITY:-}" ] || [ ! -r "${XAUTHORITY:-/nonexistent}" ]; then'
  printf '%s\n' '  for candidate in "$HOME/.Xauthority" "${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/gdm/Xauthority"; do'
  printf '%s\n' '    if [ -r "$candidate" ]; then XAUTHORITY="$candidate"; export XAUTHORITY; break; fi'
  printf '%s\n' '  done'
  printf '%s\n' 'fi'
}

kiosk_write_launcher() {
  log "Writing kiosk launcher $KIOSK_LAUNCHER"
  # The content is built in a subshell here, which is why the run record is a
  # file: an append made on the right of a pipe lands in a copy the run discards,
  # and the launcher is the one write the unit and the autostart entry both run.
  {
    printf '#!/bin/sh\n'
    kiosk_authority_lines
    kiosk_exec_line
    printf '\n'
  } | write_file "$KIOSK_LAUNCHER"
  run chmod 755 "$KIOSK_LAUNCHER"
}

# The app updates itself: it downloads the next release and replaces its own
# AppImage in place, writing the new one beside it. The payload step installed
# that file as root and the kiosk runs as the kiosk user, so a root-owned install
# directory is an updater that fails to write — the display then stays on
# whatever version was installed here, silently.
#
# The handover belongs where the account exists, which is this step: the payload
# step runs before the kiosk user may be created, and a second writer would let
# the two disagree about whose account an update lands in. A run that resolved no
# payload has nothing to hand over, and the payload step has already said so by
# name — the fact is what this reads, not a path it hopes is there.
kiosk_hand_over_payload() {
  [ "$(fact payload)" = ready ] || return 0
  log "Handing $INSTALL_DIR to '$KIOSK_USER' so the app can replace its own AppImage"
  run chown -R "$KIOSK_USER:" "$INSTALL_DIR"
}

# The default supervisor. A user unit gives Restart=always, which the XDG
# autostart entry below cannot, so it is tried first.
#
# The unit names no display on purpose. A unit is not started by the session, so
# a value written down here is a guess: on a Wayland session Xwayland's display
# is not :0 and its authority file is randomly named, and a hardcoded :0 starts
# the app on an X server nobody displays. ExecStartPre waits for the session to
# publish one and the launcher reads it from the user manager, so Restart=always
# covers a first run that is still too early.
# The unit's content, emitted pure so the live-image generator
# (iso/generate-live.sh) can bake the same bytes into the image's includes —
# one writer for what the supervisor unit says, whether a flowed install writes
# it or a live build places it.
kiosk_unit_lines() {
  cat <<EOF
[Unit]
Description=OpenSkyLight Kiosk
After=graphical-session.target

[Service]
Type=simple
; The display is the session's, not this unit's: on a Wayland session the
; Xwayland display is not :0 and its authority file is randomly named, so the
; launcher reads both from the user manager. This waits for them to appear, which
; is after login; Restart=always covers a run that starts before that.
ExecStartPre=/bin/sh -c 'for i in \$(seq 1 300); do systemctl --user show-environment 2>/dev/null | grep -q "^DISPLAY=" && exit 0; sleep 2; done; exit 1'
ExecStart=$KIOSK_LAUNCHER
Restart=always
RestartSec=3

[Install]
WantedBy=default.target
EOF
}

kiosk_install_unit() {
  local unit_dir="/home/$KIOSK_USER/.config/systemd/user"
  run mkdir -p "$unit_dir"
  # Process substitution, not a pipe: write_file must run in this shell so a
  # fatal write still dies the run (a pipe would strand die in a subshell).
  write_file "$unit_dir/$WALL_UNIT" < <(kiosk_unit_lines)
  # The group is the kiosk user's login group, which chown resolves on the
  # target: a plan has no business naming a group it cannot know.
  run chown -R "$KIOSK_USER:" "/home/$KIOSK_USER/.config"
  # Only these two decide whether the unit will ever start, so only these two
  # are fallback: the caller has an alternative supervisor. A unit left behind
  # after a failed enable would be a second supervisor beside the autostart
  # entry, so it goes with the failure.
  if ! run fallback loginctl enable-linger "$KIOSK_USER" \
    || ! run fallback systemctl --user --machine="$KIOSK_USER@.host" enable "$WALL_UNIT"; then
    run rm -f "$unit_dir/$WALL_UNIT"
    return 1
  fi
}

# The fallback supervisor: launched by the running session, so it inherits the
# X environment, but nothing restarts it.
# The fallback supervisor's entry, emitted pure for the same reason as
# kiosk_unit_lines: the live-image generator bakes these bytes too.
kiosk_autostart_lines() {
  cat <<EOF
[Desktop Entry]
Type=Application
Name=OpenSkyLight Kiosk
Exec=$KIOSK_LAUNCHER
EOF
}

kiosk_install_autostart() {
  local autostart_dir="/home/$KIOSK_USER/.config/autostart"
  run mkdir -p "$autostart_dir"
  write_file "$autostart_dir/openskylight.desktop" < <(kiosk_autostart_lines)
  run chown -R "$KIOSK_USER:" "/home/$KIOSK_USER/.config"
}

kiosk_install_supervisor() {
  if kiosk_install_unit; then
    log "Kiosk supervised by systemd user unit $WALL_UNIT (Restart=always)"
  else
    log "Systemd user unit could not be enabled; falling back to XDG autostart for '$KIOSK_USER'"
    kiosk_install_autostart
  fi
}

# One writer per display manager. The function's existence is the capability, so
# autologin_writer_exists is the only membership test in the flow: a port no
# longer declares which managers it supports, and the flow's writers are what it
# can actually configure.
write_autologin_lightdm() {
  local user="$1" session="$2"
  log "Configuring LightDM autologin"
  log "Autologin session: $session"
  run mkdir -p /etc/lightdm/lightdm.conf.d
  write_file /etc/lightdm/lightdm.conf.d/70-openskylight-kiosk.conf <<EOF
[Seat:*]
autologin-user=$user
autologin-user-timeout=0
autologin-session=$session
EOF
}

write_autologin_sddm() {
  local user="$1" session="$2"
  log "Configuring SDDM autologin"
  log "Autologin session: $session"
  run mkdir -p /etc/sddm.conf.d
  write_file /etc/sddm.conf.d/70-openskylight-kiosk.conf <<EOF
[Autologin]
User=$user
Session=$session
EOF
}

# GDM keeps a single file and offers no drop-in directory, so its entry is
# merged into the existing [daemon] section rather than replacing the file: the
# [security] and [debug] sections beside it belong to whoever runs this machine.
#
# These are the paths on the machine being configured, so they go through the
# machine seam rather than through an override of their own: a fixture machine
# answers them from its own tree, the way it answers every other question about
# the machine.
GDM_CUSTOM_CONF=/etc/gdm/custom.conf
ACCOUNTS_SERVICE_DIR=/var/lib/AccountsService/users

# The whole file as it must end up: our keys immediately under [daemon], any
# AutomaticLogin*/FallbackSession already there dropped so they cannot contradict
# them, and every other line and section kept in place. A file with no [daemon]
# section gets one appended, and so does a missing file; the reader is GKeyFile,
# so position does not matter.
#
# FallbackSession is what makes autologin land in the X11 session: GDM prefers
# the session accountsservice remembers for the account and falls back to this
# one, so a stale or missing record cannot put the kiosk in a Wayland session
# that has no DISPLAY for the unit.
gdm_merge() {
  awk -v user="$1" -v session="$2" '
    { line = $0 }
    line ~ /^[[:space:]]*\[/ {
      section = tolower(line)
      gsub(/[^a-z0-9]/, "", section)
      in_daemon = (section == "daemon")
      print line
      if (in_daemon) {
        print "AutomaticLoginEnable=True"
        print "AutomaticLogin=" user
        print "FallbackSession=" session
        saw_daemon = 1
      }
      next
    }
    in_daemon && line ~ /^[[:space:]]*AutomaticLogin(Enable)?[[:space:]]*=/ { next }
    in_daemon && line ~ /^[[:space:]]*FallbackSession[[:space:]]*=/ { next }
    { print line }
    END {
      if (!saw_daemon) {
        print ""
        print "[daemon]"
        print "AutomaticLoginEnable=True"
        print "AutomaticLogin=" user
        print "FallbackSession=" session
      }
    }
  '
}

# GDM reads the account's session from accountsservice, not from its own
# configuration, so the kiosk account is given the probed session there. Both
# keys are written because that is the pair the session picker leaves behind,
# and a box without the daemon treats an unread file as no answer, not as a
# wrong one.
gdm_pin_session() {
  local user="$1" session="$2"
  run mkdir -p "$ACCOUNTS_SERVICE_DIR"
  write_file "$ACCOUNTS_SERVICE_DIR/$user" <<EOF
[User]
Session=$session
XSession=$session
EOF
  # The file is not enough on its own: accounts-daemon caches what it read, and
  # GDM asks the daemon, not the file. Without the reload a kiosk account that
  # logged into a Wayland session once keeps being offered that session, and the
  # FallbackSession above never applies. Not fatal: a machine without the daemon
  # reads the file directly.
  run warn systemctl try-restart accounts-daemon
}

write_autologin_gdm() {
  local user="$1" session="$2" merged
  log "Configuring GDM autologin"
  log "Autologin session: $session"
  run mkdir -p "${GDM_CUSTOM_CONF%/*}"
  # Captured before the write: write_file truncates its destination, and the
  # merge reads that same file. The read goes through the machine seam, so a
  # fixture machine merges into the conf its case supplied rather than into this
  # host's, and a machine with no such file merges into nothing.
  merged="$(machine read "$GDM_CUSTOM_CONF" | gdm_merge "$user" "$session")"
  write_file "$GDM_CUSTOM_CONF" <<EOF
$merged
EOF
  gdm_pin_session "$user" "$session"
}

# Ubuntu's manager is gdm3: the same file and the same keys, and the probe names
# a manager after the unit it found, so one writer answers to both names.
write_autologin_gdm3() { write_autologin_gdm "$@"; }

autologin_writers() { compgen -A function | sed -n 's/^write_autologin_//p' | sort | tr '\n' ' ' | sed 's/ *$//'; }

autologin_writer_exists() { declare -F "write_autologin_${1//-/_}" >/dev/null 2>&1; }

write_autologin() {
  local dm="$1" user="$2" session="$3" writer="write_autologin_${1//-/_}"
  autologin_writer_exists "$dm" \
    || die "no autologin writer for '$dm' (this flow writes: $(autologin_writers))"
  "$writer" "$user" "$session"
}

# The entry is for the display manager that is actually running, the one the
# preflight found active. A machine with no active manager, or with one this
# flow has no writer for, gets no entry and a line saying so — never a manager
# name the machine does not have. The preflight has already reported that as a
# check record, so this is the plan agreeing with it rather than guessing.
kiosk_write_autologin() {
  local session dm
  session="$(fact x11_session)"
  dm="$(fact display_manager)"
  # A declined entry is a step the run did not take, so it is recorded as one and
  # the summary can say what the operator still has to do by hand.
  if [ -z "$session" ]; then
    skip "the autologin entry: no X11 session found"
    return 0
  fi
  if [ -z "$dm" ]; then
    skip "the autologin entry: no display manager active"
    return 0
  fi
  if ! autologin_writer_exists "$dm"; then
    skip "the autologin entry: no writer for $dm (this flow writes: $(autologin_writers))"
    return 0
  fi
  write_autologin "$dm" "$KIOSK_USER" "$session"
}

# A kiosk must never lock itself. GNOME locks a session on idle, and an account
# created without a password cannot satisfy the lock screen, so the display would
# sit asking for a password nobody has until someone reboots it. This runs in the
# session at login and turns locking off for this account only; the app owns the
# sleep behaviour (its own sleep schedule and screensaver), not the desktop.
kiosk_write_nolock_autostart() {
  local dir="/home/$KIOSK_USER/.config/autostart"
  # The question goes through the machine seam like every other look at the host,
  # so a fixture can answer it: `command -v` here reads the machine the run is
  # running on rather than the one it is bringing up, which is green on a CI
  # runner that happens to have gsettings and false on a fresh install.
  if [ -z "$(machine command gsettings)" ]; then
    log "No gsettings on this machine; leaving the screen lock alone"
    return 0
  fi
  run mkdir -p "$dir"
  write_file "$dir/osl-disable-screen-lock.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=OpenSkyLight: keep the kiosk unlocked
Comment=A kiosk account has no password to satisfy a lock screen with
Exec=sh -c 'gsettings set org.gnome.desktop.screensaver lock-enabled false; gsettings set org.gnome.desktop.screensaver idle-activation-enabled false; gsettings set org.gnome.desktop.session idle-delay 0; gsettings set org.gnome.desktop.lockdown disable-lock-screen true'
X-GNOME-Autostart-enabled=true
NoDisplay=true
EOF
  run chown -R "$KIOSK_USER:" "$dir"
}

# The interface: the kiosk user, the launcher, one supervisor, the autologin
# entry, and the group that lets the account log in without a password prompt.
install_kiosk_session() {
  kiosk_ensure_user
  kiosk_hand_over_payload
  kiosk_write_launcher
  kiosk_install_supervisor
  kiosk_write_nolock_autostart
  kiosk_write_autologin
  run groupadd -f autologin
  run warn usermod -aG autologin "$KIOSK_USER"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
