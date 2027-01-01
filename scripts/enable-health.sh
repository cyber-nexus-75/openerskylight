#!/usr/bin/env bash
# Generated from src/flow-seam.sh, src/health.sh and wall.json by build.sh. Edit those files, not this one.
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

# ── Health endpoint ──────────────────────────────────────────────────────
# The wall's read-only status server, installed as a seam-only Published
# script. health_main is the interface; build.sh emits this module after
# flow-seam.sh as scripts/enable-health.sh, preserving the existing raw URL.
#
# kiosk_user and ensure_linger start in this first consumer's module. The
# staged-install and sudoers procedures moved into the shared seam when Admin
# became their second consumer; Health keeps only its own rule and proof here.

RAW_BASE="${RAW_BASE:-https://raw.githubusercontent.com/cyber-nexus-75/openerskylight/main/scripts}"
SERVER_DEST=/usr/local/sbin/openskylight-health
UNIT_NAME=openskylight-health.service
INSTALLER_DEST=/usr/local/sbin/openskylight-health-install
SUDOERS_DEST=/etc/sudoers.d/openskylight-health-install
HEALTH_PORT="${HEALTH_PORT:-$WALL_HEALTH_PORT}"
KIOSK_USER="${KIOSK_USER:-$WALL_KIOSK_USER}"
KIOSK_HOME=""

health_usage() {
  cat <<USAGE
Usage: sudo $SCRIPT_NAME [-n|--dry-run] [--plan-fail <word>]

Install the read-only wall health endpoint as $KIOSK_USER, on TCP $HEALTH_PORT.

Environment (all optional):
  HEALTH_SRC=PATH       install a local server copy instead of fetching it
  HEALTH_PORT=PORT      override the declared $WALL_HEALTH_PORT
  KIOSK_USER=NAME       override the declared $WALL_KIOSK_USER account
  RAW_BASE=URL          override the published-file base URL
  GRANT_USER=NAME       additionally grant NAME one no-argument root installer

DRY_RUN=0 selects a real run; DRY_RUN=1 remains an alias for --dry-run/-n.
Values other than 0 or 1 are refused. --plan-fail is repeatable and appends,
like every script crossing this seam.
USAGE
}

# The argument scaffold — legacy-DRY_RUN capture, shared flags, -h — is the
# seam's parse_one_run_args; this module has no options of its own beyond them.

# Resolve the account through the Machine, never through a placeholder path.
# The login group is deliberately resolved on the target by chown user:, so no
# group question or guessed group name crosses the seam.
kiosk_user() {
  KIOSK_HOME=""
  machine user "$1" || return 1
  KIOSK_HOME="$(machine home "$1")"
  [ -n "$KIOSK_HOME" ] || return 1
  case "$KIOSK_HOME" in
    /*) return 0 ;;
    *) KIOSK_HOME=""; return 1 ;;
  esac
}

ensure_linger() {
  if machine linger "$1"; then
    log "linger: already on for $1"
    return 0
  fi
  run loginctl enable-linger "$1"
  if [ "$DRY_RUN" -eq 1 ]; then
    log "linger: enable planned for $1 (user manager starts at boot)"
  else
    log "linger: on for $1 (user manager starts at boot)"
  fi
}

# grant_sudoers <account> <installer> <sudoers-dest>
# Health owns this rule and proof; the seam owns staging, visudo and the atomic
# install. The rule names one root-owned file and no arguments.
grant_sudoers() {
  local account="$1" installer="$2" dest="$3"
  require_account_name "$account" "GRANT_USER"
  require_safe_words "$installer" "the installer path"
  install_sudoers "$account" "$dest" <<EOF
# Installed by openerskylight scripts/enable-health.sh (GRANT_USER=$account).
# $account may re-run the wall's health-endpoint installer as root without
# a password. The command is a root-owned copy of the published script and
# takes no arguments — this grants no general root and no shell.
$account ALL=(root) NOPASSWD: $installer ""
EOF
  run sudo -u "$account" sudo -n -l "$installer"
  if [ "$DRY_RUN" -eq 1 ]; then
    log "dry run: the grant proof is planned above; run it on the wall to verify the grant"
  else
    log "PASS — $account can re-run the installer over SSH with no password:"
    log "  ssh <wall> 'sudo -n $installer'"
  fi
  log "to remove the grant: sudo rm -f $dest $installer"
}

health_preflight() {
  local python
  require_account_name "$KIOSK_USER" "KIOSK_USER"
  if [ "$KIOSK_USER" = root ]; then
    die "KIOSK_USER=root is refused: the health endpoint must never run as root"
  fi
  require_safe_words "$HEALTH_PORT" "HEALTH_PORT"
  case "$HEALTH_PORT" in
    ''|*[!0-9]*) die "HEALTH_PORT must be an integer between 1 and 65535" ;;
  esac
  if [ "$HEALTH_PORT" -lt 1 ] || [ "$HEALTH_PORT" -gt 65535 ]; then
    die "HEALTH_PORT must be an integer between 1 and 65535"
  fi

  # Both account checks happen before the first write, including package
  # installation. A dry run refuses a missing account too: placeholder paths
  # would print a plan the real run could never perform (ADR-0002).
  if ! kiosk_user "$KIOSK_USER"; then
    die "no '$KIOSK_USER' account or home — run the bring-up script first, then re-run this"
  fi
  log "kiosk account: $KIOSK_USER (home $KIOSK_HOME)"

  if [ -n "${GRANT_USER:-}" ]; then
    require_account_name "$GRANT_USER" "GRANT_USER"
    case "$GRANT_USER" in
      root)
        die "Refusing GRANT_USER=root: root needs no grant (see SECURITY.md)"
        ;;
      kiosk)
        die "Refusing GRANT_USER=kiosk: the literal kiosk account must never hold sudo rights (see SECURITY.md)"
        ;;
      "$KIOSK_USER")
        die "Refusing GRANT_USER=$GRANT_USER: the service account must not grant itself sudo rights (see SECURITY.md)"
        ;;
    esac
    machine user "$GRANT_USER" \
      || die "GRANT_USER=$GRANT_USER: no such account — nothing will be granted"
    log "remote deploy path: will grant $GRANT_USER one root-owned installer, no arguments"
  fi

  if machine exists "$WALL_INSTALL_DIR"; then
    log "payload directory: $WALL_INSTALL_DIR (exists)"
  else
    log "payload directory: $WALL_INSTALL_DIR is missing — fine on a browser-mode wall"
  fi

  python="$(machine command python3)"
  if [ -n "$python" ]; then
    log "python3: $python"
  else
    log "python3 is missing; installing it"
    case "$(machine package-manager)" in
      pacman) machine_install fatal python ;;
      *) machine_install fatal python3 ;;
    esac
  fi

  if machine listening "$HEALTH_PORT"; then
    log "WARNING: something is already listening on port $HEALTH_PORT — the unit will fail to bind"
  fi
}

health_install_server() {
  local staging="$SERVER_DEST$WALL_SWAP_STAGING_SUFFIX"
  if [ -n "${HEALTH_SRC:-}" ]; then
    log "from $HEALTH_SRC"
    run cp "$HEALTH_SRC" "$staging"
    install_staged "$staging" "$SERVER_DEST" 755 root python3 -m py_compile
  else
    log "from $RAW_BASE/openskylight-health"
    fetch_and_install "$RAW_BASE/openskylight-health" "$SERVER_DEST" 755 root python3 -m py_compile
  fi
}

# The unit's content, emitted pure so the live-image generator
# (iso/generate-live.sh) bakes the same bytes into the image's includes — one
# writer for what the health unit says, whether enable-health.sh installs it on
# a flowed wall or a live build places it.
health_unit_lines() {
  cat <<UNIT
[Unit]
Description=OpenSkyLight wall health endpoint (read-only status for the LAN monitor)
After=network-online.target

[Service]
Environment=OSL_HEALTH_PORT=$HEALTH_PORT
ExecStart=$SERVER_DEST
Restart=always
RestartSec=5

[Install]
WantedBy=default.target
UNIT
}

health_user_unit() {
  local config_dir="$KIOSK_HOME/.config"
  local systemd_dir="$config_dir/systemd"
  local unit_dir="$systemd_dir/user"
  local staging="$unit_dir/$UNIT_NAME$WALL_SWAP_STAGING_SUFFIX"
  ensure_linger "$KIOSK_USER"
  require_safe_words "$SERVER_DEST" "the health server path"
  require_safe_words "$KIOSK_HOME" "the kiosk home"

  # Name only the directories this installer owns; never reown the kiosk
  # user's whole .config tree or force modes on existing, hardened directories.
  # The login group resolves on the target.
  run mkdir -p "$config_dir" "$systemd_dir" "$unit_dir"
  run chown "$KIOSK_USER": "$config_dir" "$systemd_dir" "$unit_dir"
  # Process substitution, not a pipe: write_file must run in this shell so a
  # fatal write still dies the run.
  write_file "$staging" < <(health_unit_lines)
  install_staged "$staging" "$unit_dir/$UNIT_NAME" 644 "$KIOSK_USER"
  run systemctl --user --machine="$KIOSK_USER@.host" daemon-reload
  run systemctl --user --machine="$KIOSK_USER@.host" enable --now "$UNIT_NAME"
  if [ "$DRY_RUN" -eq 1 ]; then
    log "dry run: enable $UNIT_NAME as $KIOSK_USER on the wall"
  else
    log "enabled $UNIT_NAME as $KIOSK_USER (restarts itself if it ever exits)"
  fi
}

health_firewall() {
  # Active-firewall failure is fatal: without the port open, the endpoint this
  # script exists to publish is not reachable. Installed-but-inactive always
  # plans the allow under warn inside firewall_open, fixing the old ufw-status
  # prose check that planned nothing.
  firewall_open "$(machine firewall)" "$HEALTH_PORT" fatal
}

health_prove() {
  local answered="" attempt
  if [ "$DRY_RUN" -eq 1 ]; then
    log "dry run: check on the wall that $UNIT_NAME is active and http://127.0.0.1:$HEALTH_PORT/health answers 200"
    return 0
  fi
  if ! machine unit-active "$KIOSK_USER" "$UNIT_NAME"; then
    die "$UNIT_NAME is not active — check: systemctl --user --machine=$KIOSK_USER@.host status $UNIT_NAME"
  fi
  for attempt in 1 2 3 4 5 6 7 8 9 10; do
    answered="$(machine fetch "http://127.0.0.1:$HEALTH_PORT/health" 3)"
    if [ -n "$answered" ]; then
      break
    fi
    sleep 1
  done
  if [ -z "$answered" ]; then
    die "nothing answered on port $HEALTH_PORT after 10 attempts — check: systemctl --user --machine=$KIOSK_USER@.host status $UNIT_NAME; journalctl --user --machine=$KIOSK_USER@.host -u $UNIT_NAME -n 20 --no-pager"
  fi
  log "PASS — the endpoint answers:"
  printf '%s\n' "$answered" | sed 's/^/    /' | head -20
}

health_grant() {
  fetch_and_install "$RAW_BASE/enable-health.sh" "$INSTALLER_DEST" 755 root bash -n
  grant_sudoers "$GRANT_USER" "$INSTALLER_DEST" "$SUDOERS_DEST"
}

health_summary() {
  local addr
  log "Done. Point the monitor at it:"
  for addr in $(machine addresses); do
    case "$addr" in *:*) continue ;; esac
    log "http://$addr:$HEALTH_PORT/health"
  done
  log ""
  log "Uptime Kuma: add an HTTP monitor on that URL — it alerts on any answer"
  log "that is not 200, and the JSON says which fact is wrong."
  log "Nestwatch: poll the same URL; 'status' is ok / degraded / down / unknown."
}

health_main() {
  parse_one_run_args health_usage "$@"
  require_machine_adapter
  require_root

  log "1/5  Checking the pieces this connects to"
  health_preflight
  log "2/5  Installing the server"
  health_install_server
  log "3/5  Keeping it on at boot, as the kiosk user"
  health_user_unit
  log "4/5  Opening the port in the firewall"
  health_firewall
  log "5/5  Proving it answers"
  health_prove

  if [ -n "${GRANT_USER:-}" ]; then
    log "Optional  Remote deploy path for $GRANT_USER"
    health_grant
  fi
  health_summary
  summarize_records
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  health_main "$@"
fi
