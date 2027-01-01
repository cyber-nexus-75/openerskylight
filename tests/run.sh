#!/usr/bin/env bash
# The suite for the bring-up. One case per behaviour, and each assertion reads a
# plan record (tab-separated, one per action) rather than a log line, so the
# prose can be rewritten without breaking a test.
#
#   bash tests/run.sh            # every case
#   bash tests/run.sh fuse       # only cases whose name contains "fuse"
#
# Adding or renaming a case updates the discovery pin in
# case_the_case_discovery_is_pinned — the suite fails until you do, so a case
# cannot silently stop running.
#
# The subject is the Published scripts, built from src/ once per run, so an edit
# to src/ reaches every case whether or not anybody remembered to run build.sh.
# Nothing here needs root, a Surface, or a network: the machine comes from a
# fixture tree under tests/fixtures/machine, and a dry run cannot fail a step
# unless --plan-fail names it.
set -uo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1

# ── the subject ─────────────────────────────────────────────────────────
# One suite, two builds. The alternative — running the committed file — is a
# green run that describes the last commit: nine cases built from src/ and the
# rest did not. A build that fails stops the run, because every case below is
# meaningless against a file that does not exist.
#
# PUBLISHED is the plain build — the artifact a user downloads, which never
# carries the fixture machine adapter. PUBLISHED_FIXTURES is the test build
# (build.sh --fixtures), which does. Cases that ask the Machine run the test
# build; cases that never ask it — the fact store, the judges, the run and
# write policies, the summary — run the plain build, so the artifact a user
# downloads is executed, not only diffed ([ADR-0008](docs/adr/0008-the-suite-tests-two-builds.md)).
PUBLISHED=""
PUBLISHED_FIXTURES=""
# The artifact registry build.sh declares (--list), cached once per run: the
# suite derives the freshness case and entry_of from it instead of
# re-declaring the list of what the repo ships.
ARTIFACT_LIST=""

cleanup_published() {
  [ -z "$PUBLISHED" ] || rm -rf "$PUBLISHED"
  [ -z "$PUBLISHED_FIXTURES" ] || rm -rf "$PUBLISHED_FIXTURES"
}
trap cleanup_published EXIT

build_the_subject() {
  PUBLISHED="$(mktemp -d)"
  PUBLISHED_FIXTURES="$(mktemp -d)"
  if ! bash build.sh --out "$PUBLISHED" >/dev/null \
    || ! bash build.sh --fixtures --out "$PUBLISHED_FIXTURES" >/dev/null; then
    printf 'the build failed, so there is nothing to test\n' >&2
    exit 1
  fi
  # Exported, so a case that runs `bash -c 'source ...'` can name the same file.
  export PUBLISHED PUBLISHED_FIXTURES
  ARTIFACT_LIST="$(bash build.sh --list)"
}

# Every invocation whose whole plan is pinned, one line each — name, port, args.
# The case below and `--plans` read the same list, so a fixture cannot describe an
# invocation nobody runs. Records only: prose is free to change, and the content of
# a written file is pinned by assert_written.
PLANS_LIST=tests/plans.list
PLANS_DIR=tests/fixtures/plans

FILTER="${1:-}"
case "$FILTER" in
  --plans) RECORD_PLANS=1; FILTER="" ;;
esac
RECORD_PLANS="${RECORD_PLANS:-0}"
TAB=$'\t'
PASSED=0
FAILED=0
out=""
rc=0

# Run a port against a fixture machine and capture its merged output and status.
# The machine is assembled in one place: a base tree (Debian 13, lightdm, xfce,
# apt-get, a login account, a host that answers the kiosk URL) that a case
# rewrites with the few files that make its point, by naming shape functions in
# MACHINE_SHAPE.
MACHINE_BASE=tests/fixtures/machine
MACHINE_SHAPE=""

capture() {
  local root shape
  root="$(mktemp -d)"
  cp -a "$MACHINE_BASE"/. "$root"/
  for shape in $MACHINE_SHAPE; do
    "$shape" "$root"
  done
  MACHINE_SHAPE=""
  rc=0
  out="$(env MACHINE_ROOT="$root" "$@" 2>&1)" || rc=$?
  rm -rf "$root"
}

# Cases that ask the Machine run the test build, which carries the fixture
# adapter; the plain build would refuse MACHINE_ROOT at start-up.
capture_linux() { capture bash "$PUBLISHED_FIXTURES/setup-linux.sh" "$@"; }
capture_arch() {
  MACHINE_SHAPE="${MACHINE_SHAPE:+$MACHINE_SHAPE }shape_arch"
  capture bash "$PUBLISHED_FIXTURES/setup-cachyos.sh" "$@"
}

# Reachability runs as the sudo invoker with the agent's key in the environment
# (ADR-0009). The fixture machine carries that account; the key is the suite's
# own, not a real one. HUB, when set, adds the tunnel. It asks the Machine, so
# it runs the test build, which carries the fixture adapter.
AGENT_KEY_FIXTURE='ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFixtureKeyMaterialForTheSuiteOnly vibe-swarm@fixture (suite)'

capture_reachability() {
  capture env AGENT_KEY="$AGENT_KEY_FIXTURE" SUDO_USER=cybernexus ${HUB:+HUB="$HUB"} bash "$PUBLISHED_FIXTURES/enable-ssh.sh" "$@"
}

# Health keeps its public scripts/ path and its env configuration. Every case
# starts with a kiosk account and python3; case-specific shapes come after, so
# they can remove or change what the base health shape added.
capture_health() {
  MACHINE_SHAPE="shape_health${MACHINE_SHAPE:+ $MACHINE_SHAPE}"
  capture env ${GRANT_USER:+GRANT_USER="$GRANT_USER"} ${HEALTH_SRC:+HEALTH_SRC="$HEALTH_SRC"} \
    ${HEALTH_PORT:+HEALTH_PORT="$HEALTH_PORT"} ${KIOSK_USER:+KIOSK_USER="$KIOSK_USER"} \
    ${RAW_BASE:+RAW_BASE="$RAW_BASE"} bash "$PUBLISHED_FIXTURES/scripts/enable-health.sh" "$@"
}

# Admin keeps its public scripts/ path and sudo-invoker account. ADMIN_USER is
# the case's override; the Published script still reads SUDO_USER itself.
capture_admin() {
  MACHINE_SHAPE="shape_admin${MACHINE_SHAPE:+ $MACHINE_SHAPE}"
  capture env SUDO_USER="${ADMIN_USER:-cybernexus}" \
    ${ADMIN_SRC:+ADMIN_SRC="$ADMIN_SRC"} ${RAW_BASE:+RAW_BASE="$RAW_BASE"} \
    bash "$PUBLISHED_FIXTURES/scripts/enable-admin.sh" "$@"
}

# The entry point a Published script runs when executed: the Flow's main, or a
# one-run script's own (Reachability, Health endpoint, Admin).
# The entry point of a published script, looked up in build.sh's registry
# (--list) rather than re-declared here. Names the registry does not carry
# default to main, as the Flow's ports do.
entry_of() {
  local name kind entry modules
  while IFS='|' read -r name kind entry modules; do
    if [ "$name" = "$1" ]; then
      printf '%s' "$entry"
      return
    fi
  done <<< "$ARTIFACT_LIST"
  printf 'main'
}

# Run a port in the same shell as the case, so the run's record stream can be
# read after main returns: the one thing a child process cannot show. The records
# come back behind a `record` prefix, so they cannot be mistaken for the plan
# lines the run printed.
in_process() {
  local script="$1" root shape
  shift
  root="$(mktemp -d)"
  cp -a "$MACHINE_BASE"/. "$root"/
  for shape in $MACHINE_SHAPE; do
    "$shape" "$root"
  done
  MACHINE_SHAPE=""
  rc=0
  out="$(env MACHINE_ROOT="$root" bash -c '
    source "$1" || exit 1
    entry="$2"
    shift 2
    "$entry" "$@"
    while IFS= read -r line; do printf "record\t%s\n" "$line"; done < "$RUN_RECORD_FILE"
  ' _ "$PUBLISHED_FIXTURES/$script" "$(entry_of "$script")" "$@" 2>&1)" || rc=$?
  rm -rf "$root"
}

# A tree copy for a case that breaks something on purpose: the whole tree
# contract, not just src/ — build.sh reads wall.json too, so a copy without it
# is a tree that cannot build for a reason the case did not choose.
copy_tree() {
  cp -r src wall.json "$1"/
}

# The files a plan writes, named once so an assertion says which file it means.
KIOSK_UNIT=/home/kiosk/.config/systemd/user/openskylight-kiosk.service
KIOSK_LAUNCHER=/usr/local/bin/openskylight-kiosk
LIGHTDM_CONF=/etc/lightdm/lightdm.conf.d/70-openskylight-kiosk.conf
SDDM_CONF=/etc/sddm.conf.d/70-openskylight-kiosk.conf
GDM_CONF=/etc/gdm/custom.conf
ACCOUNTS_FILE=/var/lib/AccountsService/users/kiosk
NOLOCK_ENTRY=/home/kiosk/.config/autostart/osl-disable-screen-lock.desktop
HEALTH_SERVER=/usr/local/sbin/openskylight-health
HEALTH_SERVER_STAGING=/usr/local/sbin/openskylight-health.new
HEALTH_UNIT=/home/kiosk/.config/systemd/user/openskylight-health.service
HEALTH_UNIT_STAGING=/home/kiosk/.config/systemd/user/openskylight-health.service.new
HEALTH_INSTALLER=/usr/local/sbin/openskylight-health-install
HEALTH_INSTALLER_STAGING=/usr/local/sbin/openskylight-health-install.new
HEALTH_SUDOERS=/etc/sudoers.d/openskylight-health-install
HEALTH_SUDOERS_STAGING=/etc/sudoers.d/openskylight-health-install.new
ADMIN_HELPER=/usr/local/sbin/openskylight-admin
ADMIN_HELPER_STAGING=/usr/local/sbin/openskylight-admin.new
ADMIN_SUDOERS=/etc/sudoers.d/openskylight-admin
ADMIN_SUDOERS_STAGING=/etc/sudoers.d/openskylight-admin.new

# ── machine shapes ──────────────────────────────────────────────────────
# The machines the cases need, each a rewrite of the base tree. A shape takes the
# machine's root and changes only what its case is about.

shape_arch() {
  local root="$1"
  sed -e 's/^ID=debian$/ID=cachyos/' -e 's/^ID_LIKE=debian$/ID_LIKE=arch/' \
    -e 's/^PRETTY_NAME=.*/PRETTY_NAME="CachyOS Linux (dry-run fixture)"/' \
    "$MACHINE_BASE/etc/os-release" > "$root/etc/os-release"
  ln -sfn /usr/lib/systemd/system/sddm.service "$root/etc/systemd/system/display-manager.service"
  printf '#!/bin/sh\nexit 0\n' > "$root/bin/pacman"
  chmod 755 "$root/bin/pacman"
  # gsettings arrives with GNOME on CachyOS, and the no-lock entry needs it
  printf '#!/bin/sh\nexit 0\n' > "$root/bin/gsettings"
  chmod 755 "$root/bin/gsettings"
  : > "$root/etc/pacman.conf"
}

shape_fedora() {
  sed -e 's/^ID=debian$/ID=fedora/' -e 's/^ID_LIKE=debian$/ID_LIKE="fedora"/' \
    -e 's/^PRETTY_NAME=.*/PRETTY_NAME="Fedora Linux 41 (dry-run fixture)"/' \
    "$MACHINE_BASE/etc/os-release" > "$1/etc/os-release"
}

shape_hostile() {
  sed -e 's/^ID=debian$/ID=$(touch \/tmp\/osl-os-release-executed)/' \
    -e 's/^ID_LIKE=debian$/ID_LIKE="$(touch \/tmp\/osl-os-release-executed)"/' \
    -e 's/^PRETTY_NAME=.*/PRETTY_NAME="Hostile Fixture"/' \
    "$MACHINE_BASE/etc/os-release" > "$1/etc/os-release"
  printf 'not an assignment at all\n' >> "$1/etc/os-release"
}

shape_gdm3() { ln -sfn /usr/lib/systemd/system/gdm3.service "$1/etc/systemd/system/display-manager.service"; }

shape_gdm() { ln -sfn /usr/lib/systemd/system/gdm.service "$1/etc/systemd/system/display-manager.service"; }

shape_lxdm() { ln -sfn /usr/lib/systemd/system/lxdm.service "$1/etc/systemd/system/display-manager.service"; }

# GDM's own file, with the sections that are not ours and the keys we overwrite
# already in it: the merge has to keep the former and replace the latter.
shape_gdm_conf() {
  mkdir -p "$1/etc/gdm"
  cat > "$1/etc/gdm/custom.conf" <<'CONF'
# GDM configuration storage

[daemon]
AutomaticLoginEnable=False
FallbackSession=gnome

[security]

[debug]
# Uncomment the line below to turn on debugging
#Enable=true
CONF
}

shape_sddm() { ln -sfn /usr/lib/systemd/system/sddm.service "$1/etc/systemd/system/display-manager.service"; }

shape_no_dm() { rm -f "$1/etc/systemd/system/display-manager.service"; }

shape_no_x11() { rm -f "$1"/usr/share/xsessions/*.desktop; }

shape_small_boot() { printf '/boot 50\n/ 90000\n' > "$1/df"; }

# A machine with ufw installed and active — and one where it is installed but
# inactive. The fixture answers the firewall question from its state file, the
# way machine_real asks the machine itself.
shape_ufw() { printf 'ufw-active\n' > "$1/firewall"; }
shape_ufw_inactive() { printf 'ufw-inactive\n' > "$1/firewall"; }
shape_firewalld() { printf 'firewalld-active\n' > "$1/firewall"; }
shape_firewalld_inactive() { printf 'firewalld-inactive\n' > "$1/firewall"; }

# The login account the fixture machine carries, removed or pre-authorized.
shape_no_account() { rm -f "$1/users/cybernexus"; rm -rf "$1/home/cybernexus"; }
shape_key_authorized() { printf '%s\n' "$AGENT_KEY_FIXTURE" > "$1/home/cybernexus/.ssh/authorized_keys"; }

# Health cases never add kiosk to the shared base: the Flow's own kiosk-user
# check reads that base and its pinned plans must not move. These shapes are
# applied only by capture_health, before any case-specific rewrite.
shape_health() {
  local root="$1"
  mkdir -p "$root/users" "$root/home/kiosk" "$root/bin" "$root/linger" "$root/units/kiosk"
  : > "$root/users/kiosk"
  printf '#!/bin/sh\nexit 0\n' > "$root/bin/python3"
  chmod 755 "$root/bin/python3"
  printf '10.0.1.50\nfe80::1\n' > "$root/addresses"
}
shape_health_no_kiosk() { rm -f "$1/users/kiosk"; rm -rf "$1/home/kiosk"; }
shape_health_no_python() { rm -f "$1/bin/python3"; }
shape_linger_on() { mkdir -p "$1/linger"; : > "$1/linger/kiosk"; }
shape_health_port_busy() { printf '8421\n' > "$1/listening"; }
shape_health_unit_active() {
  mkdir -p "$1/units/kiosk"
  : > "$1/units/kiosk/openskylight-health.service"
}
shape_health_identical_server() {
  mkdir -p "$1/usr/local/sbin"
  printf 'identical\n' > "$1/usr/local/sbin/openskylight-health"
  printf 'identical\n' > "$1/usr/local/sbin/openskylight-health.new"
}
shape_health_changed_server() {
  mkdir -p "$1/usr/local/sbin"
  printf 'old\n' > "$1/usr/local/sbin/openskylight-health"
  printf 'new\n' > "$1/usr/local/sbin/openskylight-health.new"
}
shape_health_identical_unit() {
  local dir="$1/home/kiosk/.config/systemd/user"
  mkdir -p "$dir"
  printf 'identical\n' > "$dir/openskylight-health.service"
  printf 'identical\n' > "$dir/openskylight-health.service.new"
}
shape_health_same_files() {
  mkdir -p "$1/etc"
  printf 'same\n' > "$1/etc/health-a"
  printf 'same\n' > "$1/etc/health-b"
}

# Admin starts with the kiosk account, an active display unit and the payload
# directory. Case shapes remove one fact or pre-stage helper bytes; like Health,
# these shapes never alter the shared base used by the Flow's pinned plans.
shape_admin() {
  local root="$1"
  mkdir -p "$root/users" "$root/home/kiosk" "$root/units/kiosk" "$root/opt/openskylight"
  : > "$root/users/kiosk"
  : > "$root/units/kiosk/openskylight-kiosk.service"
}
shape_admin_no_kiosk() { rm -f "$1/users/kiosk"; rm -rf "$1/home/kiosk" "$1/units/kiosk"; }
shape_admin_no_payload() { rm -rf "$1/opt/openskylight"; }
shape_admin_display_inactive() { rm -f "$1/units/kiosk/openskylight-kiosk.service"; }
shape_admin_identical_helper() {
  mkdir -p "$1/usr/local/sbin"
  printf 'identical\n' > "$1/usr/local/sbin/openskylight-admin"
  printf 'identical\n' > "$1/usr/local/sbin/openskylight-admin.new"
}
shape_admin_changed_helper() {
  mkdir -p "$1/usr/local/sbin"
  printf 'old\n' > "$1/usr/local/sbin/openskylight-admin"
  printf 'new\n' > "$1/usr/local/sbin/openskylight-admin.new"
}

# What a published release looks like from the API: the AppImage, and — unless
# the shape says otherwise — the update metadata that lets an AppImage find its
# next version.
RELEASE_FIXTURE="https___api.github.com_repos_cyber-nexus-75_OpenSkyLight_releases_latest"

shape_release() {
  local root="$1" metadata="$2" entry sep=""
  mkdir -p "$root/http"
  {
    printf '{"tag_name": "v1.0.0", "assets": ['
    for entry in OpenSkyLight-1.0.0.AppImage ${metadata:+"$metadata"}; do
      printf '%s{"name": "%s", "browser_download_url": "https://example.com/%s"}' \
        "$sep" "$entry" "$entry"
      sep=", "
    done
    printf ']}\n'
  } > "$root/http/$RELEASE_FIXTURE"
}

shape_release_self_updating() { shape_release "$1" latest-linux.yml; }

shape_release_without_update_metadata() { shape_release "$1" ''; }

# Only the records, so a prose change cannot pass or fail an assertion.
records() { printf '%s\n' "$out" | grep -a "^plan${TAB}"; }

pass() { PASSED=$((PASSED + 1)); }

fail() {
  FAILED=$((FAILED + 1))
  printf '  FAIL  %s\n' "$*"
}

# Does this text contain that fragment, verbatim? Not `printf … | grep -q`: the
# suite runs under `pipefail`, so a grep that leaves as soon as it matches makes
# the pipeline report the writer's SIGPIPE as a failure. A run whose plan crossed
# the pipe buffer failed once for exactly that reason, and no case could explain
# it; the assertions are pure now, so a failure means the thing is missing.
has() {
  case "$1" in
    *"$2"*) return 0 ;;
    *) return 1 ;;
  esac
}

assert_planned() {
  local needle="$1" msg="${2:-a record matching [$1]}"
  if has "$(records)" "$needle"; then
    pass
  else
    fail "$msg"
  fi
}

assert_not_planned() {
  local needle="$1" msg="${2:-no record matching [$1]}"
  if has "$(records)" "$needle"; then
    fail "$msg"
  else
    pass
  fi
}

# assert_check <label> <status> [detail fragment]
assert_check() {
  local label="$1" status="$2" detail="${3:-}"
  assert_planned "check${TAB}${status}${TAB}${label}${detail:+${TAB}${detail}}" \
    "check $label is $status${detail:+ ($detail)}"
}

assert_no_status() {
  local status="$1" msg="${2:-no $1 check record}"
  if has "$(records)" "${TAB}check${TAB}${status}${TAB}"; then
    fail "$msg"
  else
    pass
  fi
}

assert_ok() {
  local msg="${1:-the run should succeed}"
  if [ "$rc" -eq 0 ]; then pass; else fail "$msg (rc=$rc)"; fi
}

assert_died() {
  local fragment="$1" msg="${2:-the run should refuse}"
  if [ "$rc" -ne 0 ] && has "$out" "$fragment"; then
    pass
  else
    fail "$msg (rc=$rc)"
  fi
}

assert_contains() {
  local fragment="$1" msg="${2:-output should mention [$1]}"
  if has "$out" "$fragment"; then pass; else fail "$msg"; fi
}

assert_lacks() {
  local fragment="$1" msg="${2:-output should not mention [$1]}"
  if has "$out" "$fragment"; then fail "$msg"; else pass; fi
}

# The content of one file, as a dry run prints it: the lines that follow the
# file's write record, which step_write indents by four spaces, up to the first
# line that is not content. $out is one merged string — prose, records and every
# written file — so an assertion that does not name its file is satisfied by
# whichever copy of the words survives, and two of them did.
written_content() {
  local verb="$1" path="$2" record line found=0
  record="plan${TAB}${verb}${TAB}${path}"
  while IFS= read -r line; do
    if [ "$found" -eq 0 ]; then
      [ "$line" = "$record" ] && found=1
      continue
    fi
    case "$line" in
      "    "*) printf '%s\n' "${line:4}" ;;
      *) return 0 ;;
    esac
  done <<< "$out"
  return 0
}

# assert_written <path> <fragment> [message]: the file this run would write says
# this, and no other file or log line is allowed to answer for it.
assert_written() {
  local path="$1" fragment="$2" msg="${3:-$1 should contain [$2]}"
  if has "$(written_content write "$path")" "$fragment"; then
    pass
  else
    fail "$msg"
  fi
}

assert_not_written() {
  local path="$1" fragment="$2" msg="${3:-$1 should not contain [$2]}"
  if has "$(written_content write "$path")" "$fragment"; then
    fail "$msg"
  else
    pass
  fi
}

# assert_appended <path> <fragment> [message]: the append record's content says
# this — the same naming discipline as assert_written, for the append verb.
assert_appended() {
  local path="$1" fragment="$2" msg="${3:-$1 should append [$2]}"
  if has "$(written_content append "$path")" "$fragment"; then
    pass
  else
    fail "$msg"
  fi
}

# Nothing may be planned between the last preflight check and the first action:
# the machine is checked before it is changed.
assert_checks_before_actions() {
  local last first
  last="$(records | grep -n "^plan${TAB}check${TAB}" | tail -n1 | cut -d: -f1)"
  first="$(records | grep -nE "^plan${TAB}(exec|write|append|fail)${TAB}" | head -n1 | cut -d: -f1)"
  if [ -z "$last" ] || [ -z "$first" ] || [ "$last" -lt "$first" ]; then
    pass
  else
    fail "an action is planned before the preflight checks finish"
  fi
}

# The plan a dry run prints and the records it keeps are one list: same lines,
# same order, same count. That equality is what lets the plan stand in for the
# run, and it is the assertion the launcher write slipped past — the plan showed
# the write while the record, built in a subshell, did not have it.
assert_plan_is_the_record() {
  local label="${1:-this run}" printed kept
  printed="$(printf '%s\n' "$out" | grep -a '^plan' || true)"
  kept="$(printf '%s\n' "$out" | sed -n "s/^record${TAB}/plan${TAB}/p")"
  if [ "$printed" = "$kept" ]; then
    pass
  else
    fail "$label: the plan and the run record disagree ($(printf '%s\n' "$printed" | grep -c . || true) printed, $(printf '%s\n' "$kept" | grep -c . || true) kept)"
  fi
}

# The plan of the last capture, records only: what a fixture holds and what a case
# compares. Same reader the summary uses on the run's own stream.
plan_of() { printf '%s\n' "$out" | grep -a '^plan' || true; }

# Run one line of the matrix. The port decides the machine and the Published
# script; the rest are the invocation's own arguments.
run_plan_row() {
  local port="$1"
  shift
  case "$port" in
    arch) capture_arch "$@" ;;
    linux) capture_linux "$@" ;;
    ssh) capture_reachability "$@" ;;
    ssh-hub) HUB=agent@10.0.1.148 capture_reachability "$@"; unset HUB ;;
    health) capture_health "$@" ;;
    health-grant) GRANT_USER=cybernexus capture_health "$@"; unset GRANT_USER ;;
    health-ufw-inactive) MACHINE_SHAPE=shape_ufw_inactive capture_health "$@" ;;
    health-firewalld-inactive) MACHINE_SHAPE=shape_firewalld_inactive capture_health "$@" ;;
    admin) capture_admin "$@" ;;
    admin-local) ADMIN_SRC=/tmp/openskylight-admin-local capture_admin "$@"; unset ADMIN_SRC ;;
    *) die_plan "$port" ;;
  esac
}

die_plan() {
  printf 'plans: unknown port %s in %s\n' "$1" "$PLANS_LIST" >&2
  exit 2
}

# `--plans` rewrites every fixture from the tree as it is now, and exits. The
# suite never writes one: recording is a decision somebody makes, and it prints
# what it changed so the diff can be read before it is committed.
record_plans() {
  local name port args
  mkdir -p "$PLANS_DIR"
  while IFS=$TAB read -r name port args; do
    [ -n "$name" ] || continue
    # shellcheck disable=SC2086 # the row's arguments, one word each
    run_plan_row "$port" $args
    plan_of > "$PLANS_DIR/$name.plan"
    printf 'recorded %s: %s record(s)\n' "$name" "$(wc -l < "$PLANS_DIR/$name.plan" | tr -d ' ')"
  done < "$PLANS_LIST"
}

# ── cases ───────────────────────────────────────────────────────────────

# The committed Published scripts are the ones a device downloads, so a stale one
# is a defect: the same build the cases just ran produced these bytes.
case_the_published_scripts_are_current() {
  local name kind entry modules stale=""
  # The list of what to compare comes from build.sh's registry (--list), not
  # from a hand-copied name list here: a new artifact is compared by default.
  while IFS='|' read -r name kind entry modules; do
    cmp -s "$PUBLISHED/$name" "$name" || stale="$stale $name"
  done <<< "$ARTIFACT_LIST"
  if [ -z "$stale" ]; then
    pass
  else
    fail "stale Published script(s):$stale — run build.sh and commit the result"
  fi
}

# The plain build — the artifact a user downloads — never carries the fixture
# adapter, so a run that inherits MACHINE_ROOT stops at start-up naming the
# adapter, instead of reading a fixture machine while its side effects land on
# the real one. This is the guard the old comment only asserted.
case_plain_build_refuses_the_fixture_machine() {
  capture bash "$PUBLISHED/setup-linux.sh" -n --kiosk-url http://127.0.0.1:8420/
  assert_died "unknown machine adapter 'fixture'" \
    'the plain build accepted a fixture machine'
  assert_not_planned "check${TAB}" 'the run planned before the adapter guard fired'
}

# The dispatch builds a command name from the environment, so the name is
# proved at start-up: a bogus adapter is named, with what the build carries,
# instead of failing at the first Probe with "command not found".
case_machine_adapter_name_is_proved() {
  capture env MACHINE_ADAPTER=bogus bash "$PUBLISHED_FIXTURES/setup-linux.sh" \
    -n --kiosk-url http://127.0.0.1:8420/
  assert_died "unknown machine adapter 'bogus'" 'a bogus adapter was not named at start-up'
  assert_contains "this build carries:" 'the refusal did not say what the build carries'
  assert_contains "machine_real" 'the refusal did not list the real adapter'
}

# The test build is the published artifact plus the fixture adapter and nothing
# else: strip the marked block and the two builds are the same bytes. CI runs
# the suite, so this check runs on every push ([ADR-0008](docs/adr/0008-the-suite-tests-two-builds.md)).
case_test_build_differs_only_by_the_fixture_adapter() {
  local name problem=""
  for name in setup-linux.sh setup-cachyos.sh enable-ssh.sh scripts/enable-health.sh scripts/enable-admin.sh; do
    grep -q 'fixture adapter (test builds only)' "$PUBLISHED_FIXTURES/$name" \
      || problem="$problem $name:no-fixture-adapter"
    grep -q 'fixture adapter (test builds only)' "$PUBLISHED/$name" \
      && problem="$problem $name:plain-build-carries-fixture"
    sed '/# ── fixture adapter (test builds only) ──/,/# ── end fixture adapter ──/d' \
      "$PUBLISHED_FIXTURES/$name" | cmp -s - "$PUBLISHED/$name" \
      || problem="$problem $name:differs-by-more-than-the-adapter"
  done
  if [ -z "$problem" ]; then
    pass
  else
    fail "the two builds differ by more than the fixture adapter:$problem"
  fi
}

# wall.json is the one home for the wall's layout: change a declaration in a
# tree copy and the build, and every plan it produces, follows it.
case_wall_json_drives_the_build() {
  local tmp
  tmp="$(mktemp -d)"
  copy_tree "$tmp"
  sed -i 's|"install_dir": "/opt/openskylight"|"install_dir": "/srv/wall"|' "$tmp/wall.json"
  bash build.sh --tree "$tmp" --fixtures >/dev/null
  capture bash "$tmp/setup-linux.sh" -n --appimage https://example.com/OpenSkyLight-1.0.0.AppImage
  rm -rf "$tmp"
  assert_ok
  assert_planned "exec${TAB}mkdir${TAB}-p${TAB}/srv/wall" \
    'a changed declaration did not reach the plan'
  assert_planned "exec${TAB}mv${TAB}-f${TAB}/srv/wall/openskylight.AppImage.new${TAB}/srv/wall/openskylight.AppImage" \
    'the payload path did not follow the declaration'
}

# The health server is generated now (ADR-0012), so its facts follow wall.json
# the way every published script's do: change the declaration and the artifact
# moves, and the source carries no literal of its own.
case_the_health_server_follows_wall_json() {
  local tmp hits
  tmp="$(mktemp -d)"
  copy_tree "$tmp"
  sed -i 's|"health_port": 8421|"health_port": 9521|' "$tmp/wall.json"
  bash build.sh --tree "$tmp" >/dev/null
  hits="$(grep -n 'WALL_HEALTH_PORT = 9521' "$tmp/scripts/openskylight-health" || true)"
  if python3 -m py_compile "$tmp/scripts/openskylight-health" 2>/dev/null; then
    :
  else
    hits="$hits py_compile failed"
  fi
  rm -rf "$tmp"
  if [ -n "$hits" ]; then
    pass
  else
    fail 'a changed health_port did not reach the generated health server'
  fi
  if grep -q '8421' src/health-server.py; then
    fail 'the health server source still re-declares the port as a literal'
  else
    pass
  fi
}

# verdict()'s comment promises every branch is testable without a machine;
# these cases keep that promise against the generated artifact (ADR-0012's
# completion): the pure decision table, probe_display with a stubbed _run,
# and gather()'s wiring of the two.
case_the_health_server_decisions_are_behavioral() {
  local tmp rc
  tmp="$(mktemp -d)"
  cat > "$tmp/driver.py" <<'PY'
import importlib.machinery, importlib.util, os, sys

path = sys.argv[1]
os.environ["OSL_HEALTH_APP_URL"] = ""
loader = importlib.machinery.SourceFileLoader("healthsvr", path)
spec = importlib.util.spec_from_loader("healthsvr", loader)
m = importlib.util.module_from_spec(spec)
loader.exec_module(m)

fails = []

def check(name, got, want):
    if got != want:
        fails.append("%s: got %r want %r" % (name, got, want))

check("active+alive", m.verdict({"unit": "active", "pid_alive": True}), ("ok", 200))
check("active+dead", m.verdict({"unit": "active", "pid_alive": False}), ("degraded", 503))
check("activating", m.verdict({"unit": "activating"}), ("degraded", 503))
check("deactivating", m.verdict({"unit": "deactivating"}), ("degraded", 503))
check("inactive", m.verdict({"unit": "inactive"}), ("down", 503))
check("failed", m.verdict({"unit": "failed"}), ("down", 503))
check("other-state", m.verdict({"unit": "weird"}), ("unknown", 503))
check("missing-unit", m.verdict({}), ("unknown", 503))

def fake_run(argv, timeout=5):
    if "is-active" in argv:
        return "active"
    if "NRestarts" in argv:
        return "3"
    if "MainPID" in argv:
        return str(os.getpid())
    return None

m._run = fake_run
d = m.probe_display()
check("unit", d["unit"], "active")
check("restarts", d["restarts"], 3)
check("pid-alive-self", d["pid_alive"], True)

def fake_run_dead(argv, timeout=5):
    if "is-active" in argv:
        return "active"
    if "MainPID" in argv:
        return "0"
    return None

m._run = fake_run_dead
d = m.probe_display()
check("pid-zero", d["pid"], 0)
check("pid-zero-not-alive", d["pid_alive"], False)

m._run = lambda argv, timeout=5: None
d = m.probe_display()
check("no-answer-unit", d["unit"], "unknown")
check("no-answer-pid", d["pid"], None)

m._run = fake_run
m.probe_wall = lambda: {"host": "fixture"}
m.probe_payload = lambda: {"present": False}
code, facts = m.gather()
check("gather-code", code, 200)
check("gather-status", facts["status"], "ok")

if fails:
    print("FAIL " + "; ".join(fails))
    sys.exit(1)
print("OK")
PY
  rc=0
  out="$(python3 "$tmp/driver.py" "$PUBLISHED/scripts/openskylight-health" 2>&1)" || rc=$?
  rm -rf "$tmp"
  if [ "$rc" -eq 0 ] && has "$out" "OK"; then
    pass
  else
    fail "the health server's decision logic regressed: $out"
  fi
}

# The generated server, run as a real process on an ephemeral port: the
# monitor's alerting contract end to end — / answers, /health answers 503
# with explanatory JSON while no display is up, unknown paths 404, POST 405,
# and an absent payload (browser mode) reports present:false, not a failure.
case_the_health_server_answers_on_a_live_port() {
  local tmp rc
  tmp="$(mktemp -d)"
  cat > "$tmp/driver.py" <<'PY'
import json, os, socket, subprocess, sys, time
import urllib.error, urllib.request

path = sys.argv[1]
s = socket.socket()
s.bind(("127.0.0.1", 0))
port = s.getsockname()[1]
s.close()

env = dict(os.environ)
env.update({
    "OSL_HEALTH_BIND": "127.0.0.1",
    "OSL_HEALTH_PORT": str(port),
    "OSL_HEALTH_APP_URL": "",
    "OSL_HEALTH_UNIT": "osl-suite-nonexistent.service",
    "OSL_HEALTH_PAYLOAD": "/nonexistent/payload.AppImage",
})
proc = subprocess.Popen([sys.executable, path], env=env,
                        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
fails = []
try:
    base = "http://127.0.0.1:%d" % port
    up = False
    for _ in range(50):
        try:
            urllib.request.urlopen(base + "/", timeout=1)
            up = True
            break
        except Exception:
            time.sleep(0.1)
    if not up:
        fails.append("server did not come up")
    else:
        def get(p):
            try:
                r = urllib.request.urlopen(base + p, timeout=3)
                return r.status, r.read().decode()
            except urllib.error.HTTPError as e:
                return e.code, e.read().decode()

        code, _ = get("/")
        if code != 200:
            fails.append("GET / -> %d" % code)
        code, body = get("/health")
        if code != 503:
            fails.append("GET /health -> %d, want 503 with no display up" % code)
        try:
            facts = json.loads(body)
            if facts.get("status") == "ok":
                fails.append("status ok with no display up")
            if facts.get("payload", {}).get("present") is not False:
                fails.append("absent payload must report present:false")
        except ValueError:
            fails.append("health body is not JSON")
        code, _ = get("/nope")
        if code != 404:
            fails.append("GET /nope -> %d" % code)
        req = urllib.request.Request(base + "/health", data=b"{}", method="POST")
        try:
            urllib.request.urlopen(req, timeout=3)
            fails.append("POST was accepted")
        except urllib.error.HTTPError as e:
            if e.code != 405:
                fails.append("POST -> %d" % e.code)
finally:
    proc.terminate()
    proc.wait()

if fails:
    print("FAIL " + "; ".join(fails))
    sys.exit(1)
print("OK")
PY
  rc=0
  out="$(python3 "$tmp/driver.py" "$PUBLISHED/scripts/openskylight-health" 2>&1)" || rc=$?
  rm -rf "$tmp"
  if [ "$rc" -eq 0 ] && has "$out" "OK"; then
    pass
  else
    fail "the health server's live endpoint regressed: $out"
  fi
}

# The Skylight importer is generated now (ADR-0013): its database path follows
# wall.json, the artifact parses, and a dry run over a fixture dump plans the
# rows the mapping promises — without touching a real database (--db points at
# a tmp path; connect() opens the file even in a dry run).
case_the_skylight_importer_is_generated_and_runs() {
  local tmp out
  tmp="$(mktemp -d)"
  copy_tree "$tmp"
  sed -i 's|"db_path": "~/.config/openskylight/openskylight.db"|"db_path": "/srv/wall/openskylight.db"|' "$tmp/wall.json"
  bash build.sh --tree "$tmp" >/dev/null
  out="$(grep -n "WALL_DB_PATH = '/srv/wall/openskylight.db'" "$tmp/scripts/openskylight-import-skylight" || true)"
  if python3 -m py_compile "$tmp/scripts/openskylight-import-skylight" 2>/dev/null; then
    :
  else
    out="$out py_compile failed"
  fi
  out="$out$(python3 "$tmp/scripts/openskylight-import-skylight" --dump tests/fixtures/skylight-dump.json --db "$tmp/x.db" --dry-run 2>&1 | grep -c 'people: 1 rows' || true)"
  rm -rf "$tmp"
  if printf '%s' "$out" | grep -q 'WALL_DB_PATH' && printf '%s' "$out" | grep -q '1$'; then
    pass
  else
    fail "the generated importer did not follow wall.json or plan the fixture row: $out"
  fi
}

# The boot patcher is the one mechanism for preseed boot args (ADR-0014): it
# adds only the arguments a line is missing, keeps the ' ---' separator, and is
# idempotent — the old sed patching duplicated args on re-runs.
case_the_boot_patcher_adds_only_missing_args() {
  local tmp out
  tmp="$(mktemp -d)"
  cp tests/fixtures/boot/grub.cfg tests/fixtures/boot/isolinux.cfg "$tmp/"
  python3 iso/patch-boot-config.py "$tmp/grub.cfg" grub >/dev/null
  python3 iso/patch-boot-config.py "$tmp/isolinux.cfg" isolinux >/dev/null
  # a second run must change nothing
  python3 iso/patch-boot-config.py "$tmp/grub.cfg" grub >/dev/null
  python3 iso/patch-boot-config.py "$tmp/isolinux.cfg" isolinux >/dev/null
  out=""
  grep -qF 'vga=788 auto=true priority=critical file=/cdrom/preseed.cfg --- quiet' "$tmp/grub.cfg" \
    || out="$out grub-line-not-patched;"
  grep -qF 'initrd=/install.amd/initrd.gz auto=true priority=critical file=/cdrom/preseed.cfg --- quiet' "$tmp/isolinux.cfg" \
    || out="$out isolinux-line-not-patched;"
  # the already-patched line must not gain duplicate arguments
  grep -qF 'file=/cdrom/preseed.cfg file=/cdrom/preseed.cfg' "$tmp/grub.cfg" \
    && out="$out duplicate-args;"
  grep -qF 'auto=true auto=true' "$tmp/grub.cfg" "$tmp/isolinux.cfg" \
    && out="$out duplicate-auto;"
  rm -rf "$tmp"
  if [ -z "$out" ]; then
    pass
  else
    fail "boot patcher misbehaved: $out"
  fi
}

# One installer builder, one mechanism (ADR-0014): the ISO-filesystem preseed
# with patch-boot-config.py, no initrd repack, no maintainer-absolute paths,
# and the old -local duplicate gone.
case_the_installer_builder_is_one_mechanism() {
  local hits
  hits="$(grep -n '/home/\|/tmp/osl' iso/build-installer.sh || true)"
  [ -f iso/build-installer-local.sh ] && hits="$hits local-builder-still-exists;"
  hits="$hits$(grep -n 'cpio' iso/build-installer.sh || true)"
  bash iso/build-installer.sh -h >/dev/null 2>&1 || hits="$hits help-failed;"
  if [ -z "$hits" ]; then
    pass
  else
    fail "installer builder drifted: $hits"
  fi
}

# The committed preseed carries a placeholder, never a password, and runs the
# script baked onto the ISO filesystem — nothing is fetched from a repo main
# branch at install time (ADR-0015). build-installer.sh substitutes a
# per-build random root password and refuses to build if the placeholder
# survives, so the committed file is safe to publish.
case_the_installer_preseed_carries_no_secrets() {
  local hits=""
  grep -qF '__OSL_ROOT_PASSWORD__' iso/installer/preseed.cfg \
    || hits="placeholder-missing;"
  grep -qF 'password openskylight' iso/installer/preseed.cfg \
    && hits="${hits}committed-password;"
  grep -qF 'raw.githubusercontent.com' iso/installer/preseed.cfg \
    && hits="${hits}fetches-from-main;"
  grep -qF 'cyber-nexus-75' iso/installer/preseed.cfg \
    && hits="${hits}repo-literal;"
  grep -qF '/cdrom/setup-linux.sh' iso/installer/preseed.cfg \
    || hits="${hits}baked-script-not-referenced;"
  if [ -z "$hits" ]; then
    pass
  else
    fail "preseed drifted: $hits"
  fi
}

# The installer bakes what was built (ADR-0015), and freshness is now verified
# at the point of use: the builder rebuilds the Published scripts into a
# scratch directory and refuses a committed setup-linux.sh that differs from
# the current src/ — before any netinst download. A maintainer who edits src/
# and runs the builder directly cannot bake a stale bring-up into the artifact
# that gets flashed to walls; until now the guarantee lived only in the
# suite's freshness case, which may not have run.
case_the_installer_refuses_a_stale_bring_up_script() {
  local tmp rc out
  tmp="$(mktemp -d)"
  cp -r src wall.json build.sh iso setup-linux.sh "$tmp"/
  # Break freshness the way a maintainer would: edit a Flow module without
  # rebuilding the committed script.
  printf '# stale-marker\n' >> "$tmp/src/flow.sh"
  rc=0
  out="$(XORRISO=/bin/true NETINST_ISO=/nonexistent bash "$tmp/iso/build-installer.sh" 2>&1)" || rc=$?
  if [ "$rc" -ne 0 ] && has "$out" "is stale"; then
    pass
  else
    fail "a stale setup-linux.sh was not refused: rc=$rc out=$out"
  fi
  rm -rf "$tmp"
  # A fresh tree passes the check and fails later, on the missing netinst —
  # proof the refusal above is the freshness check and not a broken build.
  tmp="$(mktemp -d)"
  cp -r src wall.json build.sh iso setup-linux.sh "$tmp"/
  rc=0
  out="$(XORRISO=/bin/true NETINST_ISO=/nonexistent bash "$tmp/iso/build-installer.sh" 2>&1)" || rc=$?
  if [ "$rc" -ne 0 ] && has "$out" "netinst ISO not found" && ! has "$out" "is stale"; then
    pass
  else
    fail "a fresh tree did not pass the freshness check: rc=$rc out=$out"
  fi
  rm -rf "$tmp"
}

# The declarations emission format has one home: build.sh's emit_declarations.
# --emit-declarations prints exactly the block the published scripts and the
# Python artifacts carry (byte-identical, both formats), and no consumer
# inlines a copy of the format — iso/build-live.sh calls the mode for the
# chroot's wall-declarations.sh instead of heredoc-ing its own python emitter,
# which is how the format drifted before (ADR-0015's declarations, one writer).
case_the_declarations_emitter_is_one_mechanism() {
  local tmp hits=""
  tmp="$(mktemp -d)"
  bash build.sh --emit-declarations bash > "$tmp/emitted-bash.txt"
  grep -E '^WALL_' "$PUBLISHED/setup-linux.sh" > "$tmp/carried-bash.txt"
  cmp -s "$tmp/emitted-bash.txt" "$tmp/carried-bash.txt" \
    || hits="bash-emitter-differs-from-carried-block;"
  bash build.sh --emit-declarations py > "$tmp/emitted-py.txt"
  grep -E '^WALL_' "$PUBLISHED/scripts/openskylight-health" > "$tmp/carried-py.txt"
  cmp -s "$tmp/emitted-py.txt" "$tmp/carried-py.txt" \
    || hits="py-emitter-differs-from-carried-block;"
  grep -q 'emit-declarations' iso/build-live.sh \
    || hits="live-builder-not-using-the-emitter;"
  grep -q 'decls = json.load' iso/build-live.sh \
    && hits="${hits}live-builder-inlines-its-own-emitter;"
  rm -rf "$tmp"
  if [ -z "$hits" ]; then
    pass
  else
    fail "the declarations emitter drifted: $hits"
  fi
}

# The live image's content comes from the Flow's own emitters (ADR-0016): the
# generator sources a fresh build and places the Flow's bytes, so the launcher
# keeps the Flow's rollback semantics, the kiosk unit keeps its DISPLAY wait,
# and the health unit exists at all — the hand-copied hooks that drifted from
# all three are deleted. This case runs the generator (no root needed) and
# compares its output against the emitters called directly, then checks the
# thin hooks and the rollback copy the builder bakes.
case_the_live_image_content_comes_from_the_flow() {
  local tmp rc out hits=""
  tmp="$(mktemp -d)"
  rc=0
  out="$(bash iso/generate-live.sh "$PUBLISHED" "$tmp/includes" "$tmp/hooks" 2>&1)" || rc=$?
  if [ "$rc" -ne 0 ]; then
    rm -rf "$tmp"
    fail "the live generator failed: $out"
    return
  fi
  bash -c '. "$1"; INSTALL_DIR="$WALL_INSTALL_DIR"; { printf "#!/bin/sh\n"; kiosk_authority_lines; kiosk_payload_exec_lines; printf "\n"; }' \
    _ "$PUBLISHED/setup-linux.sh" > "$tmp/expected-launcher"
  cmp -s "$tmp/expected-launcher" "$tmp/includes$KIOSK_LAUNCHER" \
    || hits="${hits}launcher-differs-from-the-flow;"
  bash -c '. "$1"; kiosk_unit_lines' _ "$PUBLISHED/setup-linux.sh" > "$tmp/expected-unit"
  cmp -s "$tmp/expected-unit" "$tmp/includes$KIOSK_UNIT" \
    || hits="${hits}kiosk-unit-differs-from-the-flow;"
  bash -c '. "$1"; health_unit_lines' _ "$PUBLISHED/scripts/enable-health.sh" > "$tmp/expected-health-unit"
  cmp -s "$tmp/expected-health-unit" "$tmp/includes$HEALTH_UNIT" \
    || hits="${hits}health-unit-differs-from-the-flow;"
  [ "$(stat -c %a "$tmp/includes$KIOSK_LAUNCHER")" = 755 ] \
    || hits="${hits}launcher-mode;"
  [ "$(stat -c %a "$tmp/includes$KIOSK_UNIT")" = 644 ] \
    || hits="${hits}unit-mode;"
  [ -x "$tmp/includes$HEALTH_SERVER" ] \
    || hits="${hits}health-server-not-at-its-destination;"
  [ -x "$tmp/includes/usr/local/sbin/openskylight-admin" ] \
    || hits="${hits}admin-helper-not-at-its-destination;"
  # The hooks are thin: no launcher body, no unit content inside them.
  grep -lq 'not an AppImage' "$tmp/hooks"/*.chroot 2>/dev/null \
    && hits="${hits}hook-carries-launcher-content;"
  grep -lq 'ExecStartPre' "$tmp/hooks"/*.chroot 2>/dev/null \
    && hits="${hits}hook-carries-unit-content;"
  # The LightDM conf uses the Flow writer's key vocabulary.
  grep -q 'autologin-session=openskylight' \
    "$tmp/includes/etc/lightdm/lightdm.conf.d/70-openskylight-kiosk.conf" \
    || hits="${hits}lightdm-conf-missing-flow-keys;"
  # The committed hand-copied hooks are gone; the generator is the only writer.
  [ -n "$(find iso/live/hooks -type f 2>/dev/null)" ] \
    && hits="${hits}committed-hooks-remain;"
  # The builder bakes the rollback copy so the launcher's rollback path is live.
  grep -q 'WALL_ROLLBACK_SUFFIX' iso/build-live.sh \
    || hits="${hits}builder-bakes-no-rollback-copy;"
  rm -rf "$tmp"
  if [ -z "$hits" ]; then
    pass
  else
    fail "the live image content drifted from the Flow: $hits"
  fi
}

# wall.json is the one declaration point for wall facts (ADR-0015, extended by
# ADR-0016): no hand-written code re-declares a declared value as a literal.
# The literal list is derived from wall.json itself, so adding a fact extends
# the guard automatically — the old hand-written list proved only 3 of the 13
# facts and two drifts (the unit name in reachability's summary, the install
# dir in build-live.sh) sat invisible until the derived list caught them.
# Stated exclusions: docs (*.md) and comment lines are prose and may name
# facts; and values that are plain lowercase words (kiosk_user's "kiosk") are
# indistinguishable from the English word by grep — their declaration-once
# property is carried by the WALL_* variable every consumer reads.
case_the_wall_facts_are_declared_once() {
  local hits="" value
  while IFS= read -r value; do
    [ -n "$value" ] || continue
    hits="$hits$(grep -rnF -- "$value" src/ iso/ build.sh 2>/dev/null \
      | grep -v '\.md:' \
      | grep -vE '^[^:]+:[0-9]+:[[:space:]]*#' || true)"
  done < <(python3 -c '
import json
for v in json.load(open("wall.json")).values():
    s = str(v)
    if s.isalpha() and s.islower():
        continue
    print(s)
')
  if [ -z "$hits" ]; then
    pass
  else
    fail "a wall fact is re-declared as a literal: $hits"
  fi
}

# The kiosk account is never a sudo grant target (SECURITY.md: autologin
# means physical access = full session access; GLOSSARY Admin). Every
# seam-crossing script refuses it in preflight; this case keeps the ISO
# workstream inside the same posture: no hand-written file under iso/
# writes a sudoers rule at all (a human authorizes their own account after
# install via enable-admin.sh), and no hand-written file anywhere writes a
# NOPASSWD rule naming the kiosk account.
case_no_handwritten_file_grants_the_kiosk_account_sudo() {
  local hits=""
  hits="$(grep -rnE 'sudoers\.d|/etc/sudoers' iso/ 2>/dev/null || true)"
  hits="$hits$(grep -rniE 'NOPASSWD.*kiosk|kiosk.*NOPASSWD' \
    src/ build.sh iso/ 2>/dev/null || true)"
  if [ -z "$hits" ]; then
    pass
  else
    fail "a hand-written file grants the kiosk account sudo: $hits"
  fi
}

# The app_repo charset guard must accept hyphens — repo names are full of
# them — while rejecting shell metacharacters. The pattern is pinned verbatim
# because a hyphen placed before the closing bracket reads as the start of a
# range (`.` to `/`), which bans `-` itself; the end-to-end build caught
# exactly that (ADR-0015).
case_the_app_repo_charset_guard_accepts_hyphens() {
  local hits="" name
  grep -qF '*[!A-Za-z0-9_./-]*' iso/build-installer.sh \
    || hits="guard-pattern-drifted;"
  for name in "cyber-nexus-75/OpenSkyLight" "my-fork/OpenSkyLight" "user/name-2"; do
    case "$name" in
      *[!A-Za-z0-9_./-]*) hits="$hits wrongly-rejected:$name;" ;;
    esac
  done
  for name in "bad;name" "bad name" 'bad$(name)'; do
    case "$name" in
      *[!A-Za-z0-9_./-]*) : ;;
      *) hits="$hits wrongly-accepted:$name;" ;;
    esac
  done
  if [ -z "$hits" ]; then
    pass
  else
    fail "app_repo charset guard misbehaves: $hits"
  fi
}

# The launcher refuses a payload that is not an AppImage and restores the
# rollback copy, in the journal words openskylight-admin status tells the
# operator to grep — the rollback both repos' comments described before any
# code performed it.
case_launcher_restores_the_rollback_copy() {
  capture_linux -n --appimage https://example.com/OpenSkyLight-1.0.0.AppImage
  assert_ok
  assert_written "$KIOSK_LAUNCHER" 'not an AppImage' \
    'the launcher does not say why it refuses a payload'
  assert_written "$KIOSK_LAUNCHER" 'elf_magic="7f454c46"' \
    'the launcher does not carry the declared ELF magic'
  assert_written "$KIOSK_LAUNCHER" 'payload="$rollback"' \
    'the launcher does not restore the rollback copy'
  assert_written "$KIOSK_LAUNCHER" 'no rollback copy to restore' \
    'the launcher does not refuse when there is nothing to restore'
}

# The payload step writes the first rollback copy and its stamp, so a wall
# brought up by the flow has something to restore before any admin install.
case_payload_step_writes_the_rollback_copy() {
  capture_linux -n --appimage https://example.com/OpenSkyLight-1.0.0.AppImage
  assert_ok
  assert_planned "exec${TAB}cp${TAB}-f${TAB}/opt/openskylight/openskylight.AppImage${TAB}/opt/openskylight/openskylight.AppImage.good" \
    'the rollback copy was not planned'
  assert_planned "stat -c %s" 'the stamp was not planned'
}

# A side effect is an argv, never a string handed to eval, so nothing in the seam
# can run code that a probe did not choose. The equality case above means src/ is
# the whole surface; the iso builders and chroot hooks are held to the same rule
# (ADR-0015) — the 0200 launcher reads the session environment as data. The
# generated top-level scripts derive from src/ and are covered through it.
case_the_side_effect_seam_takes_argv() {
  local hits
  hits="$(grep -rn 'eval' src/*.sh \
    iso/build-installer.sh iso/build-live.sh iso/live/hooks/ || true)"
  if [ -z "$hits" ]; then
    pass
  else
    fail "eval in the side-effect seam: $hits"
  fi
}

# A release file is machine text. Sourced, a line that reads as shell would run
# before the first check record exists; read with os_release_value it is a string
# that matches no distro.
case_a_release_file_is_read_not_sourced() {
  local hits
  hits="$(grep -rnE '(^|[[:space:]])(\.|source)[[:space:]]+[^[:space:]]*os.release' src/*.sh || true)"
  if [ -z "$hits" ]; then
    pass
  else
    fail "a release file is sourced: $hits"
  fi
}

# ADR-0011 rejected the raw-SQLite backup scripts (a raw dump carries the
# parental PIN and pairing tokens in plaintext); their removal was deferred
# only until the ISO workstream stopped referencing them, which this pass did.
# The deferral now has an owner: none of the four may exist, and no shipped or
# user-facing file may name them — only the historical record in docs/ may.
# `openskylight-backup` alone also matches the app's backup *filename* pattern
# (openskylight-backup-<wall>-<ts>.json), so it is matched as a command word.
case_the_rejected_backup_scripts_stay_deleted() {
  local f hits
  for f in scripts/enable-backup.sh scripts/openskylight-backup scripts/openskylight-restore scripts/openskylight-backup-server; do
    if [ -e "$f" ]; then
      fail "rejected backup script still exists: $f"
      return
    fi
  done
  hits="$(grep -rn 'openskylight-restore\|openskylight-backup-server\|enable-backup\.sh' iso src scripts README.md 2>/dev/null || true)"
  hits="$hits$(grep -rnE 'openskylight-backup([^-a-zA-Z0-9_]|$)' iso src scripts README.md 2>/dev/null || true)"
  if [ -z "$hits" ]; then
    pass
  else
    fail "a rejected backup script is referenced outside docs/: $hits"
  fi
}

# Every look at the host crosses the machine seam, so a Probe cannot grow a
# private one. The adapters themselves may ask the machine as often as their
# questions need — what is forbidden is a hit outside an adapter's body. A line
# that builds generated shell text with printf is not the run asking the machine —
# the launcher's browser lookup happens on the target, where a value may be
# resolved ([ADR-0002](../docs/adr/0002-a-plan-never-invents-a-value.md)).
case_the_machine_is_read_through_one_seam() {
  # The seam governs the bring-up's modules — the flow, the kiosk session, the
  # port adapters and the one-run installers, the modules build.sh publishes into
  # the Published scripts. The scan covers every bash module under src/ — a new
  # module is scanned by default, not invisible until someone remembers to add
  # it to a list (release-asset.sh once was). The one exclusion is the admin
  # helper's own module: a root tool that answers the host directly by design,
  # not a seam consumer (GLOSSARY Admin). The adapters themselves may ask the
  # machine as often as their questions need — what is forbidden is a hit
  # outside an adapter's body.
  local bad f
  local files=()
  while IFS= read -r f; do
    files+=("$f")
  done < <(find src -name '*.sh' ! -name 'openskylight-admin.sh' | sort)
  bad="$(awk '
    /^machine_[a-z-]+\(\) \{/ { inseam = 1; next }
    /^}/ { inseam = 0; next }
    (/command -v / || /df -Pm /) && !/printf/ && !inseam { print FILENAME ":" FNR ": " $0 }
  ' "${files[@]}")"
  if [ -z "$bad" ]; then
    pass
  else
    fail "a host read outside the machine adapters under src/: $bad"
  fi
}

# machine_real and machine_fixture are two hand-synced case statements; a
# question added to one and not the other used to fail only when a Probe
# asked it — after the run that needed it. This case compares the two
# question sets directly, so the parity is proved, not assumed.
case_the_machine_adapters_answer_the_same_questions() {
  local real fixture
  real="$(awk '/^machine_real\(\) \{/,/^\}/' src/flow-seam.sh \
    | grep -oE '^ {4}[a-z-]+\)' | tr -d ' )' | sort)"
  fixture="$(awk '/^machine_fixture\(\) \{/,/^\}/' src/machine-fixture.sh \
    | grep -oE '^ {4}[a-z-]+\)' | tr -d ' )' | sort)"
  if [ -n "$real" ] && [ "$real" = "$fixture" ]; then
    pass
  else
    fail "the machine adapters answer different questions — real: [$real] fixture: [$fixture]"
  fi
}

# The policy vocabulary (fatal|warn|fallback) has one writer — take_policy in
# the seam. run, step_write, machine_install and install_packages each parsed
# the leading policy word by hand before it; a divergence between the copies
# would mean two different meanings for the same word.
case_the_policy_word_has_one_writer() {
  local seam flow
  seam="$(grep -c 'fatal|warn|fallback' src/flow-seam.sh)"
  flow="$(grep -c 'fatal|warn|fallback' src/flow.sh)"
  if [ "$seam" -eq 1 ] && [ "$flow" -eq 0 ]; then
    pass
  else
    fail "the policy word is parsed outside take_policy: flow-seam.sh=$seam flow.sh=$flow"
  fi
}

# A case whose name typo breaks the ^case_ prefix is defined but never
# discovered — it silently stops running. The discovered count is pinned:
# adding or renaming a case fails here until the pin is updated, so no case
# can quietly leave the suite.
case_the_case_discovery_is_pinned() {
  local discovered pin=111
  discovered="$(compgen -A function | grep -c '^case_')"
  if [ "$discovered" -eq "$pin" ]; then
    pass
  else
    fail "case discovery found $discovered cases but the pin says $pin — update the pin, or fix the case name that stopped matching ^case_"
  fi
}

# The plan and the run's own memory are the same list, for every invocation the
# suite makes: both Ports, the payload mode that resolves a release, and a run
# that declines two steps. A record that a subshell swallowed shows up here as a
# missing line instead of a plan that quietly disagrees with the sign-off.
case_the_plan_is_the_run_record() {
  in_process setup-linux.sh --dry-run --kiosk-url http://127.0.0.1:8420/
  assert_ok
  assert_plan_is_the_record "kiosk-url on the debian port"

  in_process setup-linux.sh --dry-run --appimage https://example.com/OpenSkyLight-1.0.0.AppImage
  assert_ok
  assert_plan_is_the_record "the appimage on the debian port"

  MACHINE_SHAPE=shape_arch
  in_process setup-cachyos.sh --dry-run --kiosk-url http://127.0.0.1:8420/
  assert_ok
  assert_plan_is_the_record "kiosk-url on the arch port"

  in_process setup-linux.sh --dry-run --kiosk-url http://127.0.0.1:8420/ --skip-kernel --skip-firewall
  assert_ok
  assert_plan_is_the_record "a run that declines two steps"
}

# The policy a failure carries decides how the sign-off reads it: `fallback` means
# the caller had an alternative, so in a run that went on it is a recovery, and a
# `warn` failure is a degradation the operator can act on. Counting all three as
# "failed" signed off a working bring-up as a broken one.
case_a_recovered_step_is_not_a_failure() {
  capture_linux -n --appimage https://example.com/OpenSkyLight-1.0.0.AppImage --plan-fail libfuse2
  assert_ok
  assert_contains "0 would fail, 1 would recover, 0 would degrade" \
    'a step that fell back to its alternative was signed off as a failure'
  assert_contains "  recovered: env DEBIAN_FRONTEND=noninteractive apt-get install -y libfuse2" \
    'the recovery was not reported with the argv it failed on'

  capture_linux -n --kiosk-url http://127.0.0.1:8420/ --plan-fail usermod
  assert_ok
  assert_contains "0 would fail, 0 would recover, 2 would degrade" \
    'a step the run went on without was signed off as a failure'
  assert_contains "  degraded: usermod -aG autologin kiosk" 'the degradation was not reported'

  capture_linux -n --kiosk-url http://127.0.0.1:8420/ --plan-fail loginctl
  assert_ok
  assert_contains "0 would fail, 1 would recover, 0 would degrade" \
    'the supervisor fallback was signed off as a failure'
}

# A plan is the review surface, so a whole one is asserted: for each invocation in
# the matrix, the records it printed are the records pinned for it. A side effect
# added anywhere is a diff here instead of a fact nobody wrote down — two were
# added to install_browser with the suite green before this case existed.
case_each_pinned_plan_is_the_plan() {
  local name port args got want
  while IFS=$TAB read -r name port args; do
    [ -n "$name" ] || continue
    # shellcheck disable=SC2086 # the row's arguments, one word each
    run_plan_row "$port" $args
    assert_ok "$name should plan"
    got="$(plan_of)"
    want="$(cat "$PLANS_DIR/$name.plan")"
    if [ "$got" = "$want" ]; then
      pass
    else
      fail "$name: the plan differs from $PLANS_DIR/$name.plan"
      diff <(printf '%s\n' "$want") <(printf '%s\n' "$got") | sed 's/^/        /' || true
    fi
  done < "$PLANS_LIST"
}

case_browser_kiosk() {
  capture_linux --dry-run --kiosk-url http://127.0.0.1:8420/
  assert_ok
  assert_planned "exec${TAB}env${TAB}DEBIAN_FRONTEND=noninteractive${TAB}apt-get${TAB}install${TAB}-y${TAB}chromium" \
    'chromium install not planned'
  assert_planned "write${TAB}/usr/local/bin/openskylight-kiosk" 'kiosk launcher not planned'
  assert_planned "exec${TAB}chmod${TAB}755${TAB}/usr/local/bin/openskylight-kiosk" 'launcher not made executable'
  assert_planned "write${TAB}/home/kiosk/.config/systemd/user/openskylight-kiosk.service" 'systemd unit not planned'
  assert_written "$KIOSK_UNIT" "Restart=always" 'unit lacks Restart=always'
  # A unit is not started by the session, so a display written into it is a
  # guess: on a Wayland session Xwayland's display is not :0 and its authority
  # file is randomly named. The unit waits for the session to publish one and
  # the launcher reads both from the user manager, so neither is written down.
  assert_not_written "$KIOSK_UNIT" "Environment=DISPLAY=:0" 'the unit hardcoded the :0 seat'
  assert_not_written "$KIOSK_UNIT" "Environment=XAUTHORITY=" 'the unit hardcoded an authority file'
  assert_written "$KIOSK_UNIT" "show-environment" 'nothing waits for the session to publish a display'
  # The binary is resolved on the target at start time, not guessed in the plan.
  assert_written "$KIOSK_LAUNCHER" 'command -v chromium' 'the launcher does not resolve the browser on the target'
  assert_not_written "$KIOSK_LAUNCHER" "/usr/bin/chromium" 'the plan invented a browser path'
  assert_planned "write${TAB}/etc/lightdm/lightdm.conf.d/70-openskylight-kiosk.conf" 'LightDM conf not planned'
  assert_written "$LIGHTDM_CONF" "autologin-user=kiosk" 'autologin user missing'
  assert_written "$LIGHTDM_CONF" "autologin-session=xfce" 'the probed session name did not reach the entry'
  assert_check display-manager ok "lightdm (active)"
  # a browser kiosk installs no AppImage, so it must not be gated on one
  assert_not_planned "check${TAB}ok${TAB}payload" 'browser mode checked the payload it never installs'
  assert_not_planned "check${TAB}warn${TAB}payload" 'browser mode checked the payload it never installs'
  assert_not_planned "check${TAB}ok${TAB}disk-payload" 'browser mode gated on AppImage disk space'
  assert_no_status fail 'dry-run reported a fatal fact for a machine that is not the target'
  assert_checks_before_actions
}

case_token_stays_in_the_file() {
  # A token-bearing kiosk URL may only appear inside written file content (the
  # launcher needs it); never in a check record or a log line.
  capture_linux -n --kiosk-url 'http://127.0.0.1:8420/api/login?t=SECRET'
  assert_ok
  local outside
  outside="$(printf '%s\n' "$out" | grep -v '^    ' || true)"
  if has "$outside" 'SECRET'; then
    fail 'the kiosk login token leaked outside written file content'
  else
    pass
  fi
  assert_planned "kiosk-url${TAB}http://127.0.0.1:8420/" 'the kiosk check did not report the credential-free endpoint'
  assert_lacks "check${TAB}ok${TAB}kiosk-url${TAB}http://127.0.0.1:8420/api/login" 'the kiosk check replayed the login URL' 
}

case_os_release_is_data_not_code() {
  # A release file is machine text. Read as data, a line that would run as shell
  # is a string that matches no distro and the run reports what it found; sourced,
  # it would execute before the first check record.
  local marker=/tmp/osl-os-release-executed executed=0
  rm -f "$marker"
  MACHINE_SHAPE=shape_hostile
  capture_linux -n --kiosk-url http://127.0.0.1:8420/ --skip-kernel --skip-autologin --skip-firewall
  [ -e "$marker" ] && executed=1
  rm -f "$marker"
  assert_ok 'a malformed release file stopped the run'
  if [ "$executed" -eq 0 ]; then pass; else fail 'the release file was executed, not read'; fi
  assert_check distro warn "Hostile Fixture"
  assert_lacks "command not found" 'a malformed release line leaked a shell error'
}

case_unknown_distro_warns() {
  # The distro is not the blocker: the toolchain checks are.
  MACHINE_SHAPE=shape_fedora
  capture_linux -n --kiosk-url http://127.0.0.1:8420/ --skip-kernel --skip-autologin --skip-firewall
  assert_ok
  assert_check distro warn "Fedora Linux 41 (dry-run fixture)"
  assert_check package-manager ok apt-get
  assert_contains "Preflight:" 'preflight summary missing'
  assert_lacks "ERROR:" 'an unknown distro stopped the run'
  assert_not_planned "check${TAB}ok${TAB}disk-boot" '--skip-kernel still gated on /boot space'
}

case_appimage_mode_skips() {
  capture_linux -n --appimage-repo cyber-nexus-75/OpenSkyLight --skip-mok --skip-firewall --skip-autologin
  assert_ok
  assert_planned "exec${TAB}" 'no exec record printed'
  assert_contains "api.github.com/repos/cyber-nexus-75/OpenSkyLight/releases/latest" 'release resolution not planned'
  assert_contains "Skipping firewall configuration" '--skip-firewall not honored'
  assert_contains "Skipping Secure Boot key enrollment" '--skip-mok not honored'
  assert_not_planned "write${TAB}/etc/lightdm/lightdm.conf.d/70-openskylight-kiosk.conf" '--skip-autologin not honored'
  assert_not_planned "check${TAB}ok${TAB}kiosk-url" 'appimage mode checked a kiosk URL that was not given'
}

case_arch_port() {
  capture_arch --dry-run --kiosk-url http://127.0.0.1:8420/
  assert_ok
  assert_planned "append${TAB}/etc/pacman.conf" 'pacman repo not planned'
  assert_planned "exec${TAB}pacman${TAB}-Syu${TAB}--noconfirm" 'system upgrade not planned'
  assert_planned "exec${TAB}pacman${TAB}-S${TAB}--needed${TAB}--noconfirm${TAB}linux-surface" 'surface kernel not planned'
  assert_planned "exec${TAB}pacman${TAB}-S${TAB}--needed${TAB}--noconfirm${TAB}chromium" 'chromium not planned'
  assert_planned "write${TAB}/etc/sddm.conf.d/70-openskylight-kiosk.conf" 'SDDM conf not planned'
  assert_planned "write${TAB}/home/kiosk/.config/systemd/user/openskylight-kiosk.service" 'systemd unit not planned'
  assert_check package-manager ok pacman
  assert_check distro ok "CachyOS Linux (dry-run fixture)"
  assert_not_planned "write${TAB}/etc/apt/sources.list.d/linux-surface.list" 'the arch port planned an apt list'
}

# What a dry run must leave alone. A run that already happened on this machine
# is the normal case, not an exception, so "changed nothing" cannot be spelled
# "these paths do not exist": it is spelled "every one of them is as it was".
DRY_RUN_TARGETS="/tmp/linux-surface-key.asc
/etc/pacman.conf
/etc/sddm.conf.d/70-openskylight-kiosk.conf
/etc/apt/sources.list.d/linux-surface.list
/usr/local/bin/openskylight-kiosk
/etc/lightdm/lightdm.conf.d/70-openskylight-kiosk.conf
/etc/gdm/custom.conf
/var/lib/AccountsService/users/kiosk
/usr/local/sbin/openskylight-health
/usr/local/sbin/openskylight-health.new
/usr/local/sbin/openskylight-health-install
/usr/local/sbin/openskylight-health-install.new
/etc/sudoers.d/openskylight-health-install
/etc/sudoers.d/openskylight-health-install.new
/home/kiosk/.config/systemd/user/openskylight-health.service
/home/kiosk/.config/systemd/user/openskylight-health.service.new
/usr/local/sbin/openskylight-admin
/usr/local/sbin/openskylight-admin.new
/etc/sudoers.d/openskylight-admin
/etc/sudoers.d/openskylight-admin.new"

# A path's state, without reading it: whether it is there at all, and its size
# and mtime when it is. Enough to notice a write, and it works on files this
# user cannot read.
path_state() {
  local path="$1"
  if [ -e "$path" ]; then
    printf '%s\t%s\n' "$path" "$(stat -c '%s %Y' "$path" 2>/dev/null || printf present)"
  else
    printf '%s\t%s\n' "$path" absent
  fi
}

case_dry_run_changes_nothing() {
  # Both ports, because both write: the Arch repo file and the launcher belong
  # to the Arch port, the apt source and LightDM entry to the Debian one.
  local dir path
  dir="$(mktemp -d)"
  for path in $DRY_RUN_TARGETS; do path_state "$path"; done > "$dir/before"
  capture_linux --dry-run --appimage https://example.com/OpenSkyLight-1.0.0.AppImage
  assert_ok
  capture_arch --dry-run --appimage https://example.com/OpenSkyLight-1.0.0.AppImage
  assert_ok
  GRANT_USER=cybernexus capture_health --dry-run
  assert_ok
  unset GRANT_USER
  capture_admin --dry-run
  assert_ok
  for path in $DRY_RUN_TARGETS; do path_state "$path"; done > "$dir/after"
  if cmp -s "$dir/before" "$dir/after"; then
    pass
  else
    fail "a dry run changed the machine: $(diff "$dir/before" "$dir/after" | sed -n 's/^> //p' | cut -f1 | tr '\n' ' ')"
  fi
  rm -rf "$dir"
}

case_no_x11_session_plans_no_autologin() {
  local port
  for port in setup-linux.sh setup-cachyos.sh; do
    MACHINE_SHAPE=shape_no_x11
    case "$port" in
      setup-cachyos.sh) capture_arch -n --kiosk-url http://127.0.0.1:8420/ ;;
      *) capture_linux -n --kiosk-url http://127.0.0.1:8420/ ;;
    esac
    assert_ok "$port should still plan a browser kiosk"
    assert_not_planned "write${TAB}/etc/lightdm/lightdm.conf.d/70-openskylight-kiosk.conf" \
      "$port planned an autologin conf for a machine with no X11 session"
    assert_not_planned "write${TAB}/etc/sddm.conf.d/70-openskylight-kiosk.conf" \
      "$port planned an autologin conf for a machine with no X11 session"
    assert_check x11-session warn
    assert_not_written "$LIGHTDM_CONF" "lightdm-xsession" "$port invented a session name"
    assert_not_written "$LIGHTDM_CONF" "plasma-x11" "$port invented a session name"
  done
}

case_display_manager_without_writer() {
  # The machine's active manager decides, and a manager this flow has no writer
  # for is reported by name instead of being swapped for one that is not
  # running: the check says so, and no entry is planned. GDM has a writer now,
  # so lxdm is the machine this case needs.
  MACHINE_SHAPE=shape_lxdm
  capture_linux -n --kiosk-url http://127.0.0.1:8420/
  assert_ok
  assert_check display-manager warn "lxdm is active; this flow writes autologin for gdm gdm3 lightdm sddm"
  assert_not_planned "write${TAB}/etc/lightdm/lightdm.conf.d/70-openskylight-kiosk.conf" \
    'planned an entry for a manager the machine is not running'
  assert_lacks "Configuring LightDM autologin" 'configured a manager the machine is not running'
}

case_sddm_on_the_debian_port() {
  # A display manager is not a port's property: SDDM is what CachyOS ships and
  # it runs on Debian too, so the entry follows the machine, not the port.
  MACHINE_SHAPE=shape_sddm
  capture_linux -n --kiosk-url http://127.0.0.1:8420/
  assert_ok
  assert_check display-manager ok "sddm (active)"
  assert_planned "write${TAB}/etc/sddm.conf.d/70-openskylight-kiosk.conf" 'sddm entry not planned'
  assert_written "$SDDM_CONF" "User=kiosk" 'sddm autologin user missing'
  assert_not_planned "write${TAB}/etc/lightdm/lightdm.conf.d/70-openskylight-kiosk.conf" \
    'planned an entry for a manager the machine is not running'
}

case_no_active_display_manager() {
  # Installed but not active is not a manager the kiosk can autologin into, so
  # the plan names what it found and writes nothing.
  MACHINE_SHAPE=shape_no_dm
  capture_linux -n --kiosk-url http://127.0.0.1:8420/
  assert_ok
  assert_not_planned "write${TAB}/etc/lightdm/lightdm.conf.d/70-openskylight-kiosk.conf" 'invented a display manager'
  assert_lacks "Configuring LightDM autologin" 'configured a manager the machine is not running'
  assert_contains "no display manager active" 'the plan did not say why it wrote no entry'
}

case_unknown_payload_is_skipped_not_invented() {
  # Offline, no release asset resolves, so there is nothing to download and the
  # plan says so by name. It used to plan a placeholder URL that the check
  # record never reported, so the record and the download disagreed.
  capture_linux -n --appimage-repo cyber-nexus-75/OpenSkyLight --skip-kernel --skip-autologin --skip-firewall
  assert_ok
  assert_contains "Skipping install_appimage" 'the unresolved payload was not skipped by name'
  assert_not_planned "dry-run.invalid" 'the plan invented a download URL'
  assert_not_planned "openskylight.AppImage" 'the plan described a download it cannot make'
}

case_the_install_belongs_to_the_account_that_updates_it() {
  # The app updates itself by replacing its own AppImage, and it runs as the
  # kiosk user. Installed by root, the write fails and the display stays on
  # whatever version was installed here, so the kiosk user has to own the
  # install directory.
  capture_linux -n --appimage https://example.com/OpenSkyLight-1.0.0.AppImage
  assert_ok
  assert_planned "exec${TAB}chown${TAB}-R${TAB}kiosk:${TAB}/opt/openskylight" \
    'the install directory was not handed to the kiosk user'
  # A browser kiosk displays a server, so there is no file to hand over.
  capture_linux -n --kiosk-url http://127.0.0.1:8420/
  assert_ok
  assert_not_planned "${TAB}/opt/openskylight" 'browser mode chowned an AppImage it never installs'
  # A payload that never resolved has nothing to hand over either: the plan must
  # not name a directory no step creates.
  capture_linux -n --appimage-repo cyber-nexus-75/OpenSkyLight
  assert_ok
  assert_not_planned "${TAB}/opt/openskylight" 'the plan chowned an install the run never made'
}

case_a_release_that_cannot_update_itself_says_so() {
  # An AppImage finds its next version through latest-linux.yml, so a release
  # that publishes the asset without it installs a kiosk that never updates. The
  # payload Check reports the release the operator is about to install.
  MACHINE_SHAPE=shape_release_self_updating
  capture_linux -n --appimage-repo cyber-nexus-75/OpenSkyLight
  assert_ok
  assert_check payload ok https://example.com/OpenSkyLight-1.0.0.AppImage
  assert_lacks "cannot update itself" 'a release with update metadata was reported as unable to update'
  MACHINE_SHAPE=shape_release_without_update_metadata
  capture_linux -n --appimage-repo cyber-nexus-75/OpenSkyLight
  assert_ok
  assert_check payload warn https://example.com/OpenSkyLight-1.0.0.AppImage
  assert_contains "cannot update itself" 'the release without update metadata was not reported'
  # An explicit --appimage URL is a bare asset with no release behind it to ask,
  # so the run does not claim that release publishes nothing.
  capture_linux -n --appimage https://example.com/OpenSkyLight-1.0.0.AppImage
  assert_ok
  assert_lacks "cannot update itself" 'an explicit asset URL was judged as a release'
}

# One writer for a security-relevant parse: the AppImage asset URL is fetched
# and, on a wall, installed and executed as root. The Flow, the admin helper
# and the live builder each answered "what is the newest AppImage URL" with
# their own regex and scheme acceptance — the helper accepted plain http, the
# builder matched on the asset name — and real bugs hid in the differences.
# src/release-asset.sh is now inlined into every consumer; this case drives
# the generated artifact's copy of the resolver and proves no consumer keeps
# a parse of its own.
case_the_appimage_url_resolver_is_one_writer() {
  local root rc out hits=""
  root="$(mktemp -d)"
  cp -a "$MACHINE_BASE"/. "$root"/
  rc=0
  out="$(env MACHINE_ROOT="$root" bash -c '
    source "$1" || exit 1
    resolve() { printf "%s" "$1" | latest_appimage_url || true; }
    body="{\"assets\":[{\"name\":\"latest-linux.yml\",\"browser_download_url\":\"https://example.com/latest-linux.yml\"},{\"name\":\"OpenSkyLight-1.0.0.AppImage\",\"browser_download_url\":\"https://example.com/OpenSkyLight-1.0.0.AppImage\"}]}"
    [ "$(resolve "$body")" = "https://example.com/OpenSkyLight-1.0.0.AppImage" ] || echo "FAIL https-asset"
    body="{\"assets\":[{\"name\":\"OpenSkyLight-1.0.0.AppImage\",\"browser_download_url\":\"http://example.com/OpenSkyLight-1.0.0.AppImage\"}]}"
    [ -z "$(resolve "$body")" ] || echo "FAIL http-refused"
    body="{\"assets\":[{\"name\":\"latest-linux.yml\",\"browser_download_url\":\"https://example.com/latest-linux.yml\"}]}"
    [ -z "$(resolve "$body")" ] || echo "FAIL no-asset"
  ' _ "$PUBLISHED_FIXTURES/setup-linux.sh" 2>&1)" || rc=$?
  rm -rf "$root"
  if [ "$rc" -ne 0 ] || [ -n "$out" ]; then
    hits="resolver-behavior(rc=$rc):$out;"
  fi
  local f
  for f in "$PUBLISHED/setup-linux.sh" "$PUBLISHED/setup-cachyos.sh" "$PUBLISHED/scripts/openskylight-admin"; do
    grep -q 'latest_appimage_url() {' "$f" \
      || hits="${hits}missing-resolver-in-$(basename "$f");"
  done
  hits="$hits$(grep -ln 'browser_download_url' \
    src/flow.sh src/openskylight-admin.sh iso/build-live.sh 2>/dev/null || true)"
  grep -q 'latest_appimage_url' src/flow.sh \
    || hits="${hits}flow-keeps-its-own-parse;"
  grep -q 'latest_appimage_url' src/openskylight-admin.sh \
    || hits="${hits}helper-keeps-its-own-parse;"
  grep -q 'release-asset.sh' iso/build-live.sh \
    || hits="${hits}live-builder-keeps-its-own-parse;"
  if [ -z "$hits" ]; then
    pass
  else
    fail "the AppImage URL resolver drifted: $hits"
  fi
}

case_incomplete_adapter() {
  local tmp
  tmp="$(mktemp -d)"
  copy_tree "$tmp"
  # Drop one procedure and one declaration from the Debian adapter.
  sed -i '/^adapter_install_surface_kernel() {/,/^}/d; /^ADAPTER_SUPPORTED_IDS=/d' "$tmp/src/adapter-debian.sh"
  bash build.sh --tree "$tmp" --fixtures >/dev/null
  capture bash "$tmp/setup-linux.sh" -n --kiosk-url http://127.0.0.1:8420/
  rm -rf "$tmp"
  assert_died "adapter_install_surface_kernel" 'an incomplete adapter did not stop the run'
  assert_contains "ADAPTER_SUPPORTED_IDS" 'the guard did not name the missing declaration'
  assert_not_planned "check${TAB}" 'the run planned before the adapter guard fired'
}

case_empty_install_command() {
  # declare -p is satisfied by an empty array, and an install command with no
  # words would plan a step that installs nothing.
  local tmp
  tmp="$(mktemp -d)"
  copy_tree "$tmp"
  sed -i 's/^ADAPTER_INSTALL_COMMAND=(.*)$/ADAPTER_INSTALL_COMMAND=()/' "$tmp/src/adapter-debian.sh"
  bash build.sh --tree "$tmp" --fixtures >/dev/null
  capture bash "$tmp/setup-linux.sh" -n --kiosk-url http://127.0.0.1:8420/
  rm -rf "$tmp"
  assert_died "ADAPTER_INSTALL_COMMAND" 'an empty install command was accepted'
}

case_check_table_guard() {
  # A check with no judge would put a record in the plan that means nothing.
  local tmp
  tmp="$(mktemp -d)"
  copy_tree "$tmp"
  sed -i 's/^judge_curl() {/judge_curl_gone() {/' "$tmp/src/flow.sh"
  bash build.sh --tree "$tmp" --fixtures >/dev/null
  capture bash "$tmp/setup-linux.sh" -n --kiosk-url http://127.0.0.1:8420/
  rm -rf "$tmp"
  assert_died "judge_curl" 'a check with no judge was accepted'
  assert_not_planned "check${TAB}" 'the run reported checks with a broken check table'
}

case_probe_table_guard() {
  # The table proves both directions for Probes as it does for judges: a row
  # with no Probe would report a Fact nothing asked, and a Probe with no row
  # would ask a question nothing reports.
  local tmp
  tmp="$(mktemp -d)"
  copy_tree "$tmp"
  sed -i 's/^probe_firewall() {/probe_firewall_gone() {/' "$tmp/src/flow.sh"
  bash build.sh --tree "$tmp" --fixtures >/dev/null
  capture bash "$tmp/setup-linux.sh" -n --kiosk-url http://127.0.0.1:8420/
  rm -rf "$tmp"
  assert_died "probe_firewall" 'a row with no Probe was accepted'
  assert_died "probe_firewall_gone (no row)" 'a Probe with no row was accepted'
  assert_not_planned "check${TAB}" 'the run reported checks with a broken check table'
}

case_gate_reaches_the_probe() {
  # The row's gate decides whether the question is asked, not only whether the
  # record prints: a gated-off Probe leaves its Facts undiscovered, where it used
  # to record a `skipped` state that no judge reported.
  capture bash -c '
    source "$PUBLISHED_FIXTURES/setup-linux.sh"
    KIOSK_URL=http://127.0.0.1:8420/
    probe_all
    printf "browser-payload=[%s]\n" "$(fact payload)"
    printf "browser-kiosk=[%s]\n" "$(fact kiosk_url)"
  '
  assert_ok
  assert_contains 'browser-payload=[]' 'browser mode asked about an AppImage payload it never installs'
  assert_contains 'browser-kiosk=[reachable]' 'browser mode did not ask about the kiosk URL it was given'
  capture bash -c '
    source "$PUBLISHED_FIXTURES/setup-linux.sh"
    APPIMAGE_URL=https://example.com/OpenSkyLight-1.0.0.AppImage
    probe_all
    printf "appimage-payload=[%s]\n" "$(fact payload)"
    printf "appimage-kiosk=[%s]\n" "$(fact kiosk_url)"
  '
  assert_ok
  assert_contains 'appimage-payload=[ready]' 'appimage mode did not resolve the payload it was given'
  assert_contains 'appimage-kiosk=[]' 'appimage mode asked about a kiosk URL that was not given'
}

case_step_table_is_the_only_home() {
  # A step's row holds its gate, its skip line and its help text. The skip line
  # follows the reason, so a step that is off because another step is off says
  # so instead of naming a flag the operator never passed.
  capture_linux -n --kiosk-url http://127.0.0.1:8420/ --skip-kernel
  assert_ok
  assert_contains "Skipping mok (kernel step is off)" \
    'the MOK skip line vanished when the kernel step was the reason'
  assert_lacks "Skipping Secure Boot key enrollment (--skip-mok)" \
    'the run named a flag the operator did not pass'
  assert_lacks "Skipping firewall configuration" 'a step that runs was reported as skipped'
}

case_step_table_drives_usage() {
  capture_linux -h
  assert_ok
  local flag count
  for flag in --skip-kernel --skip-mok --skip-autologin --skip-firewall; do
    count="$(printf '%s\n' "$out" | grep -c -- "^  $flag ")"
    if [ "$count" -eq 1 ]; then pass; else fail "$flag appears $count time(s) in --help"; fi
  done
  assert_lacks "--skip-payload" 'the help invented a flag for a mode-selected step'
  assert_lacks "--skip-browser" 'the help invented a flag for a mode-selected step'
}

case_step_table_guard() {
  # A row whose procedure does not exist would make main fail at the last moment,
  # after the kernel and the payload are installed.
  local tmp
  tmp="$(mktemp -d)"
  copy_tree "$tmp"
  sed -i 's/\[kernel\]=run_kernel_step /[kernel]=run_kernel_step_gone /' "$tmp/src/flow.sh"
  bash build.sh --tree "$tmp" --fixtures >/dev/null
  capture bash "$tmp/setup-linux.sh" -n --kiosk-url http://127.0.0.1:8420/
  rm -rf "$tmp"
  assert_died "run_kernel_step_gone" 'a step row with no procedure was accepted'
  assert_not_planned "check${TAB}" 'the run reported checks with a broken step table'
}

case_fact_store() {
  capture bash -c '
    source "$PUBLISHED/setup-linux.sh"
    printf "absent=[%s]\n" "$(fact never_probed)"
    record_fact x11_session "xfce session"
    printf "read=[%s]\n" "$(fact x11_session)"
    printf "refused=[%s]\n" "$( ( require_fact never_probed ) 2>&1 || true )"
  '
  assert_ok
  assert_contains 'absent=[]' 'an undiscovered fact must read empty'
  assert_contains 'read=[xfce session]' 'a recorded fact must read back, spaces included'
  assert_contains 'refused=[' 'require_fact did not run'
  assert_contains 'never_probed' 'require_fact did not name the missing fact'
  assert_lacks 'Preflight:' 'sourcing the script ran it'
}

case_judge_is_a_pure_reader() {
  # The verdict for a check is a function of the fact store, so it can be
  # exercised without a machine and without a plan.
  capture bash -c '
    source "$PUBLISHED/setup-linux.sh"
    record_fact distro_support supported
    record_fact distro_name "Debian GNU/Linux 13 (trixie)"
    printf "distro=[%s]\n" "$(judge_distro)"
    record_fact distro_support unsupported
    printf "unknown=[%s]\n" "$(judge_distro)"
    record_fact disk_boot_mb 50
    printf "disk=[%s]\n" "$(judge_disk_boot)"
    record_fact display_manager lightdm
    printf "dm=[%s]\n" "$(judge_display_manager)"
    record_fact display_manager lxdm
    printf "dm-nowriter=[%s]\n" "$(judge_display_manager)"
    record_fact display_manager ""
    record_fact display_managers_installed "sddm lightdm"
    printf "dm-inactive=[%s]\n" "$(judge_display_manager)"
  '
  assert_ok
  assert_contains "distro=[ok${TAB}Debian GNU/Linux 13 (trixie)]" 'a supported distro should be ok'
  assert_contains "unknown=[warn${TAB}" 'an unrecognised distro should warn'
  assert_contains "disk=[fail${TAB}50 MB free, need 200 MB]" 'a small /boot should fail'
  assert_contains "dm=[ok${TAB}lightdm (active)]" 'an active manager with a writer should be ok'
  assert_contains "dm-nowriter=[fail${TAB}lxdm is active" 'an active manager with no writer should fail'
  assert_contains "dm-inactive=[warn${TAB}no display manager active; installed: sddm lightdm]" \
    'installed-but-inactive should warn by name'
}

case_run_policy() {
  # warn carries on, fallback reports to the caller, fatal stops the run.
  capture bash -c '
    source "$PUBLISHED/setup-linux.sh"
    DRY_RUN=0
    run warn false; printf "warn=%s\n" "$?"
    if run fallback false; then printf "fallback=0\n"; else printf "fallback=1\n"; fi
    ( run fatal false ) 2>&1 | sed "s/^/fatal: /"
  '
  assert_contains 'warn=0' 'a warn step should carry on'
  assert_contains 'fallback=1' 'a fallback step should report to the caller'
  assert_contains 'fatal: [' 'a fatal step should stop the run with the script prefix'
  assert_contains 'step failed: false' 'a fatal step should name what failed'
}

case_write_crosses_the_seam() {
  # A write is a side effect like any other: --plan-fail reaches it by its
  # destination, the failure is recorded as a Plan record, and the fatal policy
  # stops the run through the seam instead of a raw redirect error naming a line
  # in the generated file.
  capture_linux -n --kiosk-url http://127.0.0.1:8420/ --plan-fail /usr/local/bin/openskylight-kiosk
  if [ "$rc" -ne 0 ]; then pass; else fail 'a fatal write failure did not stop the dry run'; fi
  assert_planned "fail${TAB}fatal${TAB}/usr/local/bin/openskylight-kiosk" 'the failing write was not recorded'
  assert_not_planned "write${TAB}/usr/local/bin/openskylight-kiosk" 'the plan claimed a write that failed'
}

case_fatal_stops_inside_an_if_condition() {
  # The unit write sits in kiosk_install_unit, which kiosk_install_supervisor
  # invokes as an if condition: set -e is suspended for the whole body, so a dry
  # run fatal used to be recorded and then logged as success — the plan said
  # fatal (a stop) and the run went on. fatal dies in both modes now, so the dry
  # run stops where the real run stops.
  capture_linux -n --kiosk-url http://127.0.0.1:8420/ --plan-fail "$KIOSK_UNIT"
  if [ "$rc" -ne 0 ]; then pass; else fail 'a fatal write inside an if condition did not stop the dry run'; fi
  assert_planned "fail${TAB}fatal${TAB}$KIOSK_UNIT" 'the failing write was not recorded'
  assert_lacks "Kiosk supervised by systemd user unit" 'the run claimed supervision after a fatal write'
  assert_lacks "Summary:" 'the run signed off after a fatal write'
}

case_write_failure_mode() {
  # The error mode is the seam's, so it names the script and the step; a warn
  # write carries on, which is what a policy word at the call buys.
  capture bash -c '
    source "$PUBLISHED/setup-linux.sh"
    DRY_RUN=0
    ( write_file /nonexistent-dir/x <<<content ) 2>&1 | sed "s/^/fatal: /" || true
    write_file warn /nonexistent-dir/x <<<content
    printf "warn=%s\n" "$?"
  '
  assert_contains "fatal: [" 'a failed write did not carry the script prefix'
  assert_contains "ERROR: step failed: write /nonexistent-dir/x" 'a failed write was not named by the seam'
  assert_contains "warn=0" 'a warn write did not carry on'
}

case_plan_can_fail_a_step() {
  # Without --plan-fail a dry run plans the port's first choice and nothing else.
  capture_linux -n --appimage https://example.com/OpenSkyLight-1.0.0.AppImage
  assert_ok
  assert_planned "install${TAB}-y${TAB}libfuse2" 'the FUSE runtime was not planned'
  assert_not_planned "install${TAB}-y${TAB}libfuse2t64" 'a step that cannot fail planned its own fallback'
}

case_fuse_runtime_fallback() {
  # Debian 13 calls the package libfuse2t64, and the declared list has to be
  # tried in full: the second element was unreachable while the list was
  # expanded as a scalar.
  capture_linux -n --appimage https://example.com/OpenSkyLight-1.0.0.AppImage --plan-fail libfuse2
  assert_ok
  assert_planned "fail${TAB}fallback${TAB}env${TAB}DEBIAN_FRONTEND=noninteractive${TAB}apt-get${TAB}install${TAB}-y${TAB}libfuse2" \
    'the failing step was not recorded'
  assert_planned "exec${TAB}env${TAB}DEBIAN_FRONTEND=noninteractive${TAB}apt-get${TAB}install${TAB}-y${TAB}libfuse2t64" \
    'the declared alternative was never tried'
}

case_browser_fallback() {
  capture_linux -n --kiosk-url http://127.0.0.1:8420/ --plan-fail chromium
  assert_ok
  assert_planned "install${TAB}-y${TAB}chromium-browser" 'the declared browser alternative was never tried'
  assert_planned "write${TAB}/usr/local/bin/openskylight-kiosk" 'the launcher should still be planned'
}

case_unit_fallback() {
  # When the user manager cannot enable the unit, the autostart entry is the
  # supervisor — and the unit it just wrote goes, so the kiosk cannot start
  # twice.
  capture_linux -n --kiosk-url http://127.0.0.1:8420/ --plan-fail loginctl
  assert_ok
  assert_planned "fail${TAB}fallback${TAB}loginctl${TAB}enable-linger${TAB}kiosk" 'the failing step was not recorded'
  assert_planned "exec${TAB}rm${TAB}-f${TAB}/home/kiosk/.config/systemd/user/openskylight-kiosk.service" \
    'the unit was left behind beside the autostart entry'
  assert_planned "write${TAB}/home/kiosk/.config/autostart/openskylight.desktop" 'the fallback supervisor was not planned'
  assert_lacks "Kiosk supervised by systemd user unit" 'the run claimed supervision it does not have'
}

case_warn_step_carries_on() {
  capture_linux -n --kiosk-url http://127.0.0.1:8420/ --plan-fail usermod
  assert_ok
  assert_planned "fail${TAB}warn${TAB}usermod${TAB}-aG${TAB}autologin${TAB}kiosk" 'the failing step was not recorded'
  assert_planned "write${TAB}/etc/lightdm/lightdm.conf.d/70-openskylight-kiosk.conf" \
    'a warn step stopped the run'
}

case_summary_reads_the_run() {
  # The sign-off is a report, so it counts what the run did and lists what it
  # declined: a --skip-kernel run used to end by telling the operator to reboot to
  # activate the kernel it had just declined to install.
  capture_linux -n --kiosk-url http://127.0.0.1:8420/ --skip-kernel
  assert_ok
  assert_contains "Summary:" 'the run ended without a summary'
  assert_contains "skipped: kernel installation (--skip-kernel)" \
    'the summary did not list the step the run declined'
  assert_lacks "uname -r" 'the sign-off advised verifying a kernel this run did not install'
  assert_contains "reboot when convenient" 'the sign-off dropped the session this run did configure'
  assert_lacks "one-time password" 'a dry run printed an enrollment password it never generated'

  capture_linux -n --kiosk-url http://127.0.0.1:8420/ --skip-kernel --skip-autologin --skip-firewall
  assert_ok
  assert_contains "nothing to reboot for" 'a run that configured no session still asked for a reboot'
  assert_lacks "uname -r" 'the sign-off advised verifying a kernel this run did not install'
}

case_summary_advises_the_reboot_it_earned() {
  capture_linux -n --appimage https://example.com/OpenSkyLight-1.0.0.AppImage
  assert_ok
  assert_contains "reboot to activate the surface kernel" 'the sign-off dropped the reboot the run earned'
  assert_contains "uname -r" 'the sign-off dropped the kernel verification'
}

case_summary_prints_the_mok_password() {
  # The password is a fact the install turns up, so the summary prints it where
  # the operator is looking when the run ends — and only where there is one.
  capture bash -c '
    source "$PUBLISHED/setup-linux.sh"
    WITH_KERNEL=0
    record_fact mok_enrollment password
    record_fact mok_password SECRETPW
    summary
    KIOSK_URL=http://127.0.0.1:8420/
    record_fact mok_enrollment manual
    summary
  '
  assert_ok
  assert_contains "one-time password: SECRETPW" 'the summary did not print the enrollment password'
  assert_contains "password the package printed during install" \
    'a port that generates no password was not told where the password comes from'
}

# A row is a call with six columns, so a row that drops one is refused before
# preflight instead of falling back to a default: the columns are the point.
case_check_row_needs_every_column() {
  local tmp
  tmp="$(mktemp -d)"
  copy_tree "$tmp"
  sed -i 's/^check_row firewall local firewall firewall - -/check_row firewall local firewall/' "$tmp/src/flow.sh"
  bash build.sh --tree "$tmp" --fixtures >/dev/null
  capture bash "$tmp/setup-linux.sh" -n --kiosk-url http://127.0.0.1:8420/
  rm -rf "$tmp"
  assert_died "check_row needs label, dry policy, gate, records, reads and remedy" \
    'a row with a column missing was accepted'
  assert_not_planned "check${TAB}" 'the run planned before the check table was proved'
}

# The gate is a row's column, not a branch inside its judge: --skip-autologin does
# not ask about the kiosk user at all (ADR-0003), and the row says which step was
# off rather than the verdict wearing a "not used" disclaimer.
case_skipped_step_asks_nothing() {
  capture_linux -n --kiosk-url http://127.0.0.1:8420/ --skip-autologin
  assert_ok
  assert_not_planned "check${TAB}ok${TAB}kiosk-user" 'a skipped step still produced a verdict'
  assert_contains "skip  kiosk-user (autologin step is off)" 'the row did not name the step that was off'
}

# A row reads the facts of the rows above it, and preflight asks them in this
# order, so a reader above its writer would ask an empty store and report a
# machine that contradicts itself.
case_a_row_may_only_read_above_itself() {
  local tmp
  tmp="$(mktemp -d)"
  copy_tree "$tmp"
  sed -i 's/^check_row curl local - curl - /check_row curl local - curl payload_url /' "$tmp/src/flow.sh"
  bash build.sh --tree "$tmp" --fixtures >/dev/null
  capture bash "$tmp/setup-linux.sh" -n --kiosk-url http://127.0.0.1:8420/
  rm -rf "$tmp"
  assert_died "CHECK_READS[curl] reads 'payload_url', recorded by no row above it" \
    'a row reading a fact recorded below it was accepted'
}

# A step may only need a step above it, and the table proves it before the run
# starts: the first read of a need used to happen when main reached the step,
# after the steps above had already run.
case_step_needs_proven_before_the_run() {
  local tmp
  tmp="$(mktemp -d)"
  copy_tree "$tmp"
  sed -i 's/\[mok\]=kernel/[mok]=kernl/' "$tmp/src/flow.sh"
  bash build.sh --tree "$tmp" --fixtures >/dev/null
  capture bash "$tmp/setup-linux.sh" -n --kiosk-url http://127.0.0.1:8420/
  rm -rf "$tmp"
  assert_died "STEP_NEEDS[mok]='kernl' (not a step above mok)" \
    'a need naming no step was accepted'
  assert_not_planned "check${TAB}" 'the run planned before the step table was proved'
}

case_step_needs_only_above() {
  local tmp
  tmp="$(mktemp -d)"
  copy_tree "$tmp"
  sed -i 's/\[mok\]=kernel/[mok]=payload/' "$tmp/src/flow.sh"
  bash build.sh --tree "$tmp" --fixtures >/dev/null
  capture bash "$tmp/setup-linux.sh" -n --kiosk-url http://127.0.0.1:8420/
  rm -rf "$tmp"
  assert_died "STEP_NEEDS[mok]='payload' (not a step above mok)" \
    'a need pointing below its step was accepted'
}

case_step_needs_key_is_a_step() {
  local tmp
  tmp="$(mktemp -d)"
  copy_tree "$tmp"
  sed -i 's/\[mok\]=kernel/[mokk]=kernel/' "$tmp/src/flow.sh"
  bash build.sh --tree "$tmp" --fixtures >/dev/null
  capture bash "$tmp/setup-linux.sh" -n --kiosk-url http://127.0.0.1:8420/
  rm -rf "$tmp"
  assert_died "STEP_NEEDS[mokk] (not a step)" \
    'a need declared for a step the table does not run was accepted'
}

# One vocabulary for a verdict, so a word the report does not know cannot reach
# the plan as a status: it stops at the judge that wrote it.
case_verdict_vocabulary() {
  local tmp
  tmp="$(mktemp -d)"
  copy_tree "$tmp"
  sed -i 's/^    verdict ok "\$bin"$/    verdict OK "$bin"/' "$tmp/src/flow.sh"
  bash build.sh --tree "$tmp" --fixtures >/dev/null
  capture bash "$tmp/setup-linux.sh" -n --kiosk-url http://127.0.0.1:8420/
  rm -rf "$tmp"
  assert_died "unknown verdict 'OK'" 'a judge printed a status the report does not know'
}

# The other half of a declared absence: a row with no remedy is a row whose judge
# cannot fail, so a judge that fails anyway is named instead of printing a
# fallback remedy nothing wrote.
case_a_failure_needs_a_remedy() {
  local tmp
  tmp="$(mktemp -d)"
  copy_tree "$tmp"
  sed -i 's/verdict ok "\$fw"/verdict fail "firewall broke"/' "$tmp/src/flow.sh"
  bash build.sh --tree "$tmp" --fixtures >/dev/null
  # a firewall the run would open, so the Check has a verdict to fail
  MACHINE_SHAPE=shape_ufw capture bash "$tmp/setup-linux.sh" -n --kiosk-url http://127.0.0.1:8420/
  rm -rf "$tmp"
  assert_died "the 'firewall' check declares no remedy, so it cannot fail" \
    'a failing judge printed a remedy its row never declared'
}

# ── GDM ─────────────────────────────────────────────────────────────────
# GDM has no drop-in directory: it keeps one file, and the account's session
# lives in accountsservice. Both writers have to keep what they do not own.

case_gdm_autologin() {
  # The merge keeps the sections that are not ours, replaces the keys that are,
  # and pins the probed X11 session where GDM actually reads it.
  MACHINE_SHAPE="shape_gdm3 shape_gdm_conf"
  capture_linux -n --kiosk-url http://127.0.0.1:8420/
  assert_ok
  assert_check display-manager ok "gdm3 (active)"
  assert_planned "write${TAB}/etc/gdm/custom.conf" 'GDM conf not planned'
  assert_written "$GDM_CONF" "AutomaticLogin=kiosk" 'GDM autologin user missing'
  assert_written "$GDM_CONF" "AutomaticLoginEnable=True" 'GDM autologin not enabled'
  assert_not_written "$GDM_CONF" "AutomaticLoginEnable=False" 'the disabled key was not replaced'
  assert_written "$GDM_CONF" "FallbackSession=xfce" 'autologin is not pinned to the X11 session'
  assert_not_written "$GDM_CONF" "FallbackSession=gnome" 'a stale FallbackSession was left behind'
  assert_written "$GDM_CONF" "[security]" 'the merge dropped a section that is not ours'
  assert_planned "write${TAB}/var/lib/AccountsService/users/kiosk" 'GDM session not pinned'
  assert_written "$ACCOUNTS_FILE" "XSession=xfce" 'the probed session name did not reach the pin'
  assert_not_planned "write${TAB}/etc/lightdm/lightdm.conf.d/70-openskylight-kiosk.conf" \
    'planned a LightDM entry on a GDM machine'
  assert_not_planned "write${TAB}/etc/sddm.conf.d/70-openskylight-kiosk.conf" \
    'planned an SDDM entry on a GDM machine'
}

case_gdm_without_a_custom_conf() {
  # A machine whose /etc/gdm/custom.conf does not exist gets the [daemon]
  # section appended, not an empty file. gdm is the unit Arch ships and gdm3
  # Ubuntu's: both names reach this one writer.
  MACHINE_SHAPE=shape_gdm
  capture_linux -n --kiosk-url http://127.0.0.1:8420/
  assert_ok
  assert_check display-manager ok "gdm (active)"
  assert_planned "write${TAB}/etc/gdm/custom.conf" 'GDM conf not planned'
  assert_written "$GDM_CONF" "[daemon]" 'the missing file got no [daemon] section'
  assert_written "$GDM_CONF" "AutomaticLogin=kiosk" 'GDM autologin user missing'
  assert_written "$GDM_CONF" "FallbackSession=xfce" 'the new section did not pin the X11 session'
}

case_launcher_finds_the_authority() {
  # The display belongs to the session: a Wayland session gives Xwayland a
  # display that is not :0 and an authority file with a random name, so the
  # launcher reads both from the user manager and keeps the conventional paths
  # only as a last resort.
  capture_arch --dry-run --appimage https://example.com/OpenSkyLight-1.0.0.AppImage
  assert_ok
  assert_planned "write${TAB}/usr/local/bin/openskylight-kiosk" 'launcher not planned'
  assert_written "$KIOSK_LAUNCHER" "show-environment" 'the launcher does not read the display from the user manager'
  assert_written "$KIOSK_LAUNCHER" "WAYLAND_DISPLAY" 'the launcher does not carry the Wayland display name'
  assert_written "$KIOSK_LAUNCHER" '$HOME/.Xauthority' 'the launcher does not keep the conventional authority fallback'
  assert_written "$KIOSK_LAUNCHER" "gdm/Xauthority" 'the launcher does not keep the GDM authority fallback'
  assert_written "$KIOSK_LAUNCHER" 'exec "$payload" --kiosk' 'the launcher does not start the payload in kiosk mode'
}

case_no_lock_autostart() {
  # A locked kiosk session cannot be unlocked by an account without a password,
  # so the session is told at login to stop locking itself.
  capture_arch --dry-run --kiosk-url http://127.0.0.1:8420/
  assert_ok
  assert_planned "write${TAB}/home/kiosk/.config/autostart/osl-disable-screen-lock.desktop" \
    'the no-lock autostart entry is not planned'
  assert_written "$NOLOCK_ENTRY" "disable-lock-screen true" 'the entry does not disable the lock screen'
  assert_written "$NOLOCK_ENTRY" "idle-delay 0" 'the entry does not disable idle blanking'
}

# ── Reachability (ADR-0009) ─────────────────────────────────────────────
# One run, seam-only: every read is a Machine question, every side effect a
# plan record, and the whole plan is pinned in tests/fixtures/plans/.

case_reachability_plans_the_whole_run() {
  capture_reachability -n
  assert_ok
  assert_planned "exec${TAB}apt-get${TAB}update${TAB}-y" 'the package index update is not planned'
  assert_planned "exec${TAB}apt-get${TAB}install${TAB}-y${TAB}openssh-server" 'openssh-server is not planned'
  assert_planned "exec${TAB}systemctl${TAB}enable${TAB}--now${TAB}ssh.service" 'the SSH unit is not enabled'
  assert_planned "exec${TAB}install${TAB}-d${TAB}-m${TAB}700${TAB}-o${TAB}cybernexus${TAB}/home/cybernexus/.ssh" 'the .ssh directory is not planned'
  assert_planned "append${TAB}/home/cybernexus/.ssh/authorized_keys" 'the key append is not planned'
  assert_appended /home/cybernexus/.ssh/authorized_keys "$AGENT_KEY_FIXTURE" 'the appended key is not the agent key'
}

case_reachability_legacy_dry_run_env() {
  # The pre-seam script honored this env interface. Losing it under sudo could
  # turn an expected preview into a real SSH installation and key write.
  DRY_RUN=1 capture_reachability
  assert_ok
  assert_contains 'Dry-run mode' 'legacy DRY_RUN=1 no longer selects a Reachability dry run'
  assert_planned "exec${TAB}apt-get" 'legacy DRY_RUN=1 did not produce a Reachability plan'

  DRY_RUN=maybe capture_reachability -n
  assert_died 'DRY_RUN must be 0 or 1' 'an invalid Reachability DRY_RUN value was accepted'
  assert_not_planned "exec${TAB}" 'an invalid Reachability DRY_RUN value reached side effects'
  unset DRY_RUN
}

case_reachability_plan_is_the_record() {
  export AGENT_KEY="$AGENT_KEY_FIXTURE" SUDO_USER=cybernexus
  in_process enable-ssh.sh --dry-run
  assert_ok
  assert_plan_is_the_record "reachability base run"
  unset AGENT_KEY SUDO_USER
}

case_reachability_firewall_states() {
  MACHINE_SHAPE=shape_ufw capture_reachability -n
  assert_ok
  assert_planned "exec${TAB}ufw${TAB}allow${TAB}22/tcp" 'an active ufw is not opened'

  MACHINE_SHAPE=shape_firewalld capture_reachability -n
  assert_ok
  assert_planned "exec${TAB}firewall-cmd${TAB}--permanent${TAB}--add-port=22/tcp" 'an active firewalld is not opened'
  assert_planned "exec${TAB}firewall-cmd${TAB}--reload" 'an active firewalld is not reloaded to apply the rule'

  MACHINE_SHAPE=shape_ufw_inactive capture_reachability -n --plan-fail ufw
  assert_ok
  assert_planned "fail${TAB}warn${TAB}ufw${TAB}allow${TAB}22/tcp" 'an inactive ufw does not degrade under warn'
  assert_contains "installed but inactive" 'the inactive firewall is not reported'

  capture_reachability -n
  assert_not_planned "ufw${TAB}allow" 'a machine with no firewall plans an allow'
  assert_not_planned "firewall-cmd" 'a machine with no firewall plans a firewalld command'
}

case_reachability_unit_fallback() {
  capture_reachability -n --plan-fail ssh.service
  assert_ok
  assert_planned "fail${TAB}fallback${TAB}systemctl${TAB}enable${TAB}--now${TAB}ssh.service" 'the first unit choice is not a fallback'
  assert_planned "exec${TAB}systemctl${TAB}enable${TAB}--now${TAB}sshd.service" 'the alternative unit is not planned'
}

case_reachability_tunnel() {
  HUB=agent@10.0.1.148 capture_reachability -n
  assert_ok
  assert_planned "exec${TAB}ssh-keygen${TAB}-t${TAB}ed25519" 'the tunnel key is not generated'
  assert_planned "write${TAB}/etc/systemd/system/wall-tunnel.service" 'the tunnel unit is not written'
  assert_written /etc/systemd/system/wall-tunnel.service "StrictHostKeyChecking=accept-new" 'the tunnel unit does not carry its host-key policy'
  assert_written /etc/systemd/system/wall-tunnel.service "-R 2222:localhost:22 agent@10.0.1.148" 'the tunnel forward is wrong'
  assert_planned "exec${TAB}systemctl${TAB}enable${TAB}--now${TAB}wall-tunnel.service" 'the tunnel unit is not enabled'
  unset HUB
}

case_reachability_tunnel_refuses_unsafe_exec_words() {
  HUB='agent;hub$(id)' capture_reachability -n
  assert_died "HUB contains characters that are not allowed" 'shell metacharacters in HUB were accepted'
  assert_not_planned "write${TAB}/etc/systemd/system/wall-tunnel.service" 'an unsafe HUB reached the unit write'

  HUB='agent%h@10.0.1.148' capture_reachability -n
  assert_died "HUB contains characters that are not allowed" 'a systemd percent specifier in HUB was accepted'
  assert_not_planned "write${TAB}/etc/systemd/system/wall-tunnel.service" 'a percent specifier reached the unit write'
  unset HUB
}

case_reachability_refuses_without_a_key() {
  capture env SUDO_USER=cybernexus bash "$PUBLISHED/enable-ssh.sh" -n
  assert_died "AGENT_KEY is required" 'a run without AGENT_KEY was accepted'
}

case_reachability_refuses_an_unknown_account() {
  MACHINE_SHAPE=shape_no_account capture_reachability -n
  assert_died "no such account: cybernexus" 'an unknown account was accepted'
}

case_reachability_is_idempotent() {
  MACHINE_SHAPE=shape_key_authorized capture_reachability -n
  assert_ok
  assert_not_planned "append${TAB}/home/cybernexus/.ssh/authorized_keys" 'a second run appends the key again'
  assert_contains "already authorized" 'the existing key is not recognized'
}

# The firewall question is one question with one answer (ADR-0009): the Flow's
# Check reads the same state word Reachability reads.
case_firewall_state_is_the_checks_question() {
  MACHINE_SHAPE=shape_ufw capture_linux -n --kiosk-url http://127.0.0.1:8420/ --skip-kernel --skip-autologin
  assert_ok
  assert_check firewall ok "ufw-active" 'an active firewall does not read ok'
  assert_planned "exec${TAB}ufw${TAB}allow${TAB}8420/tcp" 'the active firewall is not opened'

  MACHINE_SHAPE=shape_ufw_inactive capture_linux -n --kiosk-url http://127.0.0.1:8420/ --skip-kernel --skip-autologin
  assert_ok
  assert_check firewall warn "ufw-inactive (installed but inactive" 'an installed-but-inactive firewall is not warned about'
  assert_planned "exec${TAB}ufw${TAB}allow${TAB}8420/tcp" 'the allow is not still planned under warn'
}

# ── Health endpoint (ADR-0010) ───────────────────────────────────────────

case_health_plans_the_whole_run() {
  capture_health -n
  assert_ok
  assert_planned "exec${TAB}curl${TAB}-fsSL${TAB}--max-time${TAB}30${TAB}-o${TAB}${HEALTH_SERVER_STAGING}${TAB}https://raw.githubusercontent.com/cyber-nexus-75/openerskylight/main/scripts/openskylight-health" \
    'the health server fetch is not planned'
  assert_planned "write${TAB}${HEALTH_UNIT_STAGING}" 'the health unit is not written through the seam'
  assert_written "$HEALTH_UNIT_STAGING" 'Environment=OSL_HEALTH_PORT=8421' 'the unit does not carry the declared port'
  assert_written "$HEALTH_UNIT_STAGING" 'ExecStart=/usr/local/sbin/openskylight-health' 'the unit does not start the server'
  assert_planned "exec${TAB}loginctl${TAB}enable-linger${TAB}kiosk" 'linger is not enabled'
  assert_planned "exec${TAB}systemctl${TAB}--user${TAB}--machine=kiosk@.host${TAB}enable${TAB}--now${TAB}openskylight-health.service" \
    'the health unit is not enabled'
  assert_not_planned "exec${TAB}ufw" 'a machine with no firewall plans a ufw command'
  assert_not_planned "exec${TAB}firewall-cmd" 'a machine with no firewall plans a firewalld command'
  assert_not_planned "chown${TAB}-R" 'the installer reowns the whole .config tree'
  assert_planned "exec${TAB}mkdir${TAB}-p${TAB}/home/kiosk/.config${TAB}/home/kiosk/.config/systemd${TAB}/home/kiosk/.config/systemd/user" \
    'the explicit unit directories are not created without mode-forcing'
  assert_not_planned "install${TAB}-d${TAB}-m${TAB}755${TAB}/home/kiosk/.config" \
    'the installer resets modes on existing config directories'
  assert_contains 'http://10.0.1.50:8421/health' 'the monitor URL does not come from Machine addresses'
  assert_contains 'Summary:' 'the health run has no record-derived sign-off'
}

case_health_plan_is_the_record() {
  MACHINE_SHAPE=shape_health in_process scripts/enable-health.sh -n
  assert_ok
  assert_plan_is_the_record 'health base run'
}

case_health_legacy_dry_run_env() {
  # The legacy one-run interface must never be erased by the shared default:
  # DRY_RUN=1 without a flag still plans, and an invalid value fails closed.
  DRY_RUN=1 capture_health
  assert_ok
  assert_contains 'Dry-run mode' 'legacy DRY_RUN=1 no longer selects a dry run'
  assert_planned "exec${TAB}curl" 'legacy DRY_RUN=1 did not produce a plan'

  DRY_RUN=0 capture_health -n
  assert_ok

  DRY_RUN=maybe capture_health -n
  assert_died 'DRY_RUN must be 0 or 1' 'an invalid legacy DRY_RUN value was accepted'
  assert_not_planned "exec${TAB}" 'an invalid legacy DRY_RUN value reached side effects'
  unset DRY_RUN
}

case_health_firewall_states() {
  MACHINE_SHAPE=shape_ufw capture_health -n
  assert_ok
  assert_planned "exec${TAB}ufw${TAB}allow${TAB}8421/tcp" 'an active ufw is not opened'

  # The old script parsed ufw status prose and planned nothing while inactive.
  # The shared mapping still plans the persisted allow, and a failed allow is
  # a degradation rather than a silent success.
  MACHINE_SHAPE=shape_ufw_inactive capture_health -n --plan-fail ufw
  assert_ok
  assert_planned "fail${TAB}warn${TAB}ufw${TAB}allow${TAB}8421/tcp" \
    'an inactive ufw does not plan its persisted allow under warn'
  assert_contains '1 would degrade' 'the inactive-firewall degradation is not signed off'

  MACHINE_SHAPE=shape_firewalld capture_health -n
  assert_ok
  assert_planned "exec${TAB}firewall-cmd${TAB}--permanent${TAB}--add-port=8421/tcp" \
    'an active firewalld is not opened by port'
  assert_planned "exec${TAB}firewall-cmd${TAB}--reload" 'an active firewalld is not reloaded'

  MACHINE_SHAPE=shape_firewalld_inactive capture_health -n --plan-fail firewall-cmd
  assert_ok
  assert_planned "fail${TAB}warn${TAB}firewall-cmd${TAB}--permanent${TAB}--add-port=8421/tcp" \
    'an inactive firewalld failure is not recorded under warn'
  assert_not_planned "exec${TAB}firewall-cmd${TAB}--reload" 'an inactive firewalld is reloaded'
  assert_contains '1 would degrade' 'the inactive-firewalld degradation is not signed off'
}

case_health_linger_and_content_idempotence() {
  MACHINE_SHAPE=shape_linger_on capture_health -n
  assert_ok
  assert_not_planned "exec${TAB}loginctl${TAB}enable-linger" 'linger is enabled when it is already on'
  assert_contains 'linger: already on for kiosk' 'the existing linger state is not read'

  MACHINE_SHAPE=shape_health_identical_server capture_health -n
  assert_ok
  assert_planned "skip${TAB}install ${HEALTH_SERVER} (identical)" 'identical bytes are not recorded as a skip'
  assert_not_planned "exec${TAB}mv${TAB}-f${TAB}${HEALTH_SERVER_STAGING}" 'an identical server is replaced'
  assert_planned "exec${TAB}rm${TAB}-f${TAB}${HEALTH_SERVER_STAGING}" 'the identical staging file is not removed'

  MACHINE_SHAPE=shape_health_changed_server capture_health -n
  assert_ok
  assert_planned "exec${TAB}mv${TAB}-f${TAB}${HEALTH_SERVER_STAGING}${TAB}${HEALTH_SERVER}" \
    'a different server is not replaced'
  assert_not_planned "skip${TAB}install ${HEALTH_SERVER} (identical)" 'different bytes are called identical'

  MACHINE_SHAPE=shape_health_identical_unit capture_health -n
  assert_ok
  assert_planned "skip${TAB}install ${HEALTH_UNIT} (identical)" 'an identical unit is not recorded as a skip'
  assert_not_planned "exec${TAB}mv${TAB}-f${TAB}${HEALTH_UNIT_STAGING}" 'an identical unit is replaced'
}

case_health_refuses_invalid_accounts_before_writing() {
  MACHINE_SHAPE=shape_health_no_kiosk capture_health -n
  assert_died "no 'kiosk' account or home" 'a missing kiosk account was accepted'
  assert_not_planned "exec${TAB}" 'a missing kiosk account did not stop before side effects'
  assert_not_planned "write${TAB}" 'a missing kiosk account planned a write'

  GRANT_USER=root capture_health -n
  assert_died 'Refusing GRANT_USER=root' 'root was granted a sudo rule'
  assert_not_planned "exec${TAB}" 'a refused root grant did not stop before side effects'

  GRANT_USER=kiosk capture_health -n
  assert_died 'Refusing GRANT_USER=kiosk' 'the kiosk account was granted sudo rights'
  assert_not_planned "write${TAB}" 'a refused kiosk grant planned a write'

  KIOSK_USER=cybernexus GRANT_USER=kiosk capture_health -n
  assert_died 'Refusing GRANT_USER=kiosk' 'the literal kiosk account was granted when KIOSK_USER was overridden'
  unset KIOSK_USER GRANT_USER

  KIOSK_USER=cybernexus GRANT_USER=cybernexus capture_health -n
  assert_died 'the service account must not grant itself sudo rights' 'the service account granted itself sudo rights'
  assert_not_planned "exec${TAB}" 'a self-grant did not stop before side effects'
  unset KIOSK_USER GRANT_USER

  GRANT_USER=ghost capture_health -n
  assert_died 'GRANT_USER=ghost: no such account' 'an unknown grant account was accepted'
  assert_not_planned "exec${TAB}" 'an unknown grant account did not stop before side effects'
  unset GRANT_USER
}

case_health_grant_plan_and_validation() {
  GRANT_USER=cybernexus capture_health -n
  assert_ok
  assert_planned "exec${TAB}curl${TAB}-fsSL${TAB}--max-time${TAB}30${TAB}-o${TAB}${HEALTH_INSTALLER_STAGING}${TAB}https://raw.githubusercontent.com/cyber-nexus-75/openerskylight/main/scripts/enable-health.sh" \
    'the published installer is not fetched from the stable URL'
  assert_planned "exec${TAB}bash${TAB}-n${TAB}${HEALTH_INSTALLER_STAGING}" 'the fetched installer is not validated'
  assert_written "$HEALTH_SUDOERS_STAGING" \
    'cybernexus ALL=(root) NOPASSWD: /usr/local/sbin/openskylight-health-install ""' \
    'the sudoers rule does not name exactly one no-argument installer'
  assert_planned "exec${TAB}chmod${TAB}600${TAB}${HEALTH_SUDOERS_STAGING}" 'the sudoers staging file is not private before validation'
  assert_planned "exec${TAB}visudo${TAB}-c${TAB}-f${TAB}${HEALTH_SUDOERS_STAGING}" 'the sudoers staging file is not validated'
  assert_planned "exec${TAB}chmod${TAB}440${TAB}${HEALTH_SUDOERS_STAGING}" 'the sudoers file is not mode 440'
  assert_planned "exec${TAB}sudo${TAB}-u${TAB}cybernexus${TAB}sudo${TAB}-n${TAB}-l${TAB}${HEALTH_INSTALLER}" \
    'the grant is not proven'
  assert_lacks 'PASS — cybernexus' 'a dry run claimed the grant proof had passed'

  GRANT_USER=cybernexus capture_health -n --plan-fail visudo
  assert_died 'sudoers syntax check failed' 'a failed visudo check did not stop the grant'
  assert_planned "fail${TAB}fallback${TAB}visudo${TAB}-c${TAB}-f${TAB}${HEALTH_SUDOERS_STAGING}" \
    'the visudo failure is not recorded'
  assert_not_planned "exec${TAB}mv${TAB}-f${TAB}${HEALTH_SUDOERS_STAGING}" 'a failed sudoers validation reached the rename'
  assert_not_planned "exec${TAB}sudo${TAB}-u${TAB}cybernexus" 'a failed sudoers validation reached the proof'

  GRANT_USER=cybernexus capture_health -n --plan-fail bash
  assert_died 'staged file failed validation: bash -n' 'a fetched installer that failed bash -n was installed'
  assert_planned "fail${TAB}fallback${TAB}bash${TAB}-n${TAB}${HEALTH_INSTALLER_STAGING}" \
    'the fetched-installer validation failure is not recorded'
  assert_not_planned "exec${TAB}mv${TAB}-f${TAB}${HEALTH_INSTALLER_STAGING}" 'an invalid fetched installer reached the rename'
  assert_not_planned "write${TAB}${HEALTH_SUDOERS_STAGING}" 'an invalid fetched installer reached the sudoers write'
  assert_not_planned "exec${TAB}sudo${TAB}-u${TAB}cybernexus" 'an invalid fetched installer reached the proof'
  unset GRANT_USER
}

case_health_local_source_python_and_port_busy() {
  HEALTH_SRC=/tmp/health-server-local capture_health -n
  assert_ok
  assert_planned "exec${TAB}cp${TAB}/tmp/health-server-local${TAB}${HEALTH_SERVER_STAGING}" \
    'HEALTH_SRC is not staged locally'
  assert_not_planned "exec${TAB}curl" 'HEALTH_SRC still fetched the server'
  unset HEALTH_SRC

  MACHINE_SHAPE=shape_health_no_python capture_health -n
  assert_ok
  assert_planned "exec${TAB}apt-get${TAB}update${TAB}-y" 'a missing python3 does not update apt-get'
  assert_planned "exec${TAB}apt-get${TAB}install${TAB}-y${TAB}python3" 'a missing python3 is not installed'

  MACHINE_SHAPE=shape_health_port_busy capture_health -n
  assert_ok
  assert_contains 'already listening on port 8421' 'a busy health port does not warn'
}

case_health_refuses_unsafe_configuration() {
  HEALTH_PORT='8421;id' capture_health -n
  assert_died 'HEALTH_PORT contains characters that are not allowed' 'shell metacharacters in HEALTH_PORT were accepted'
  assert_not_planned "exec${TAB}" 'an unsafe port did not stop before side effects'

  HEALTH_PORT='8421%h' capture_health -n
  assert_died 'systemd ExecStart expands % specifiers' 'a systemd percent specifier in HEALTH_PORT was accepted'
  assert_not_planned "write${TAB}" 'an unsafe port planned a write'

  HEALTH_PORT=70000 capture_health -n
  assert_died 'HEALTH_PORT must be an integer between 1 and 65535' 'an out-of-range port was accepted'

  KIOSK_USER='bad;user' capture_health -n
  assert_died 'KIOSK_USER must be a plain lowercase account name' 'an unsafe kiosk account was accepted'

  KIOSK_USER=root capture_health -n
  assert_died 'KIOSK_USER=root is refused' 'the health endpoint accepted a root service account'
  assert_not_planned "exec${TAB}" 'a root service account did not stop before side effects'
  unset HEALTH_PORT KIOSK_USER
}

case_health_machine_questions() {
  MACHINE_SHAPE='shape_health shape_linger_on shape_health_unit_active shape_health_same_files' \
    capture bash -c '
      source "$1"
      machine linger kiosk
      machine unit-active kiosk openskylight-health.service
      machine same-file /etc/health-a /etc/health-b
    ' _ "$PUBLISHED_FIXTURES/scripts/enable-health.sh"
  assert_ok

  MACHINE_SHAPE=shape_health capture bash -c '
    source "$1"
    ! machine linger kiosk
    ! machine unit-active kiosk openskylight-health.service
  ' _ "$PUBLISHED_FIXTURES/scripts/enable-health.sh"
  assert_ok

  local tmp
  tmp="$(mktemp -d)"
  cat > "$tmp/curl" <<'EOF'
#!/bin/sh
printf '%s\n' "$*"
EOF
  chmod 755 "$tmp/curl"
  capture env PATH="$tmp:$PATH" bash -c '
    source "$1"
    MACHINE_ADAPTER=real machine fetch http://example.test 3
  ' _ "$PUBLISHED_FIXTURES/scripts/enable-health.sh"
  assert_ok
  assert_contains '-q -fsSL --max-time 3 http://example.test' 'the real fetch question did not preserve the proof timeout'
  rm -rf "$tmp"
}

case_health_plain_build_refuses_fixture() {
  capture bash "$PUBLISHED/scripts/enable-health.sh" -n
  assert_died "unknown machine adapter 'fixture'" 'the plain health build accepted a fixture machine'
  assert_not_planned "exec${TAB}" 'the plain health build planned before the adapter guard'
}

# ── Admin installer (ADR-0010) ───────────────────────────────────────────

case_admin_plans_the_whole_run() {
  capture_admin -n
  assert_ok
  assert_contains 'target account: cybernexus' 'the sudo invoker is not the grant target'
  assert_contains 'kiosk account: kiosk (exists)' 'the kiosk account is not read through the Machine'
  assert_contains 'payload directory: /opt/openskylight (exists)' 'the payload directory does not come from wall.json'
  assert_contains 'display unit: active' 'the active display unit is not reported'
  assert_planned "exec${TAB}curl${TAB}-fsSL${TAB}--max-time${TAB}30${TAB}-o${TAB}${ADMIN_HELPER_STAGING}${TAB}https://raw.githubusercontent.com/cyber-nexus-75/openerskylight/main/scripts/openskylight-admin" \
    'the helper is not fetched from its stable URL'
  assert_planned "exec${TAB}bash${TAB}-n${TAB}${ADMIN_HELPER_STAGING}" 'the fetched helper is not validated'
  assert_planned "exec${TAB}chown${TAB}root:${TAB}${ADMIN_HELPER_STAGING}" 'the helper staging file is not root-owned'
  assert_planned "exec${TAB}chmod${TAB}755${TAB}${ADMIN_HELPER_STAGING}" 'the helper is not executable'
  assert_planned "exec${TAB}mv${TAB}-f${TAB}${ADMIN_HELPER_STAGING}${TAB}${ADMIN_HELPER}" 'the helper is not atomically installed'
  assert_written "$ADMIN_SUDOERS_STAGING" \
    'cybernexus ALL=(root) NOPASSWD: /usr/local/sbin/openskylight-admin, /usr/local/sbin/openskylight-admin *, /usr/local/sbin/openskylight-admin * *' \
    'the sudoers rule does not preserve the helper argument patterns'
  assert_planned "exec${TAB}chmod${TAB}600${TAB}${ADMIN_SUDOERS_STAGING}" 'the sudoers staging file is not private before validation'
  assert_planned "exec${TAB}visudo${TAB}-c${TAB}-f${TAB}${ADMIN_SUDOERS_STAGING}" 'the sudoers staging file is not validated'
  assert_planned "exec${TAB}chmod${TAB}440${TAB}${ADMIN_SUDOERS_STAGING}" 'the sudoers file is not mode 440'
  assert_planned "exec${TAB}mv${TAB}-f${TAB}${ADMIN_SUDOERS_STAGING}${TAB}${ADMIN_SUDOERS}" 'the sudoers file is not atomically installed'
  assert_planned "exec${TAB}sudo${TAB}-u${TAB}cybernexus${TAB}sudo${TAB}-n${TAB}${ADMIN_HELPER}${TAB}status" \
    'the grant is not proven as the target account'
  assert_lacks 'PASS —' 'a dry run claimed the admin proof had passed'
  assert_contains 'Summary:' 'the admin run has no record-derived sign-off'
}

case_admin_plan_is_the_record() {
  SUDO_USER=cybernexus MACHINE_SHAPE=shape_admin in_process scripts/enable-admin.sh -n
  assert_ok
  assert_plan_is_the_record 'admin base run'
}

case_admin_local_source_and_idempotence() {
  ADMIN_SRC=/tmp/openskylight-admin-local capture_admin -n
  assert_ok
  assert_planned "exec${TAB}cp${TAB}/tmp/openskylight-admin-local${TAB}${ADMIN_HELPER_STAGING}" \
    'ADMIN_SRC is not staged locally'
  assert_planned "exec${TAB}bash${TAB}-n${TAB}${ADMIN_HELPER_STAGING}" 'the local helper is not validated'
  assert_not_planned "exec${TAB}curl" 'ADMIN_SRC still fetched the helper'
  unset ADMIN_SRC

  MACHINE_SHAPE=shape_admin_identical_helper capture_admin -n
  assert_ok
  assert_planned "skip${TAB}install ${ADMIN_HELPER} (identical)" 'identical helper bytes are not recorded as a skip'
  assert_not_planned "exec${TAB}mv${TAB}-f${TAB}${ADMIN_HELPER_STAGING}" 'an identical helper is replaced'
  assert_planned "exec${TAB}rm${TAB}-f${TAB}${ADMIN_HELPER_STAGING}" 'the identical helper staging file is not removed'

  MACHINE_SHAPE=shape_admin_changed_helper capture_admin -n
  assert_ok
  assert_planned "exec${TAB}mv${TAB}-f${TAB}${ADMIN_HELPER_STAGING}${TAB}${ADMIN_HELPER}" \
    'a changed helper is not replaced'
  assert_not_planned "skip${TAB}install ${ADMIN_HELPER} (identical)" 'different helper bytes are called identical'
}

case_admin_preflight_warnings() {
  MACHINE_SHAPE=shape_admin_no_kiosk capture_admin -n
  assert_ok
  assert_contains "WARNING: no 'kiosk' account" 'a missing kiosk account is not a warning'
  assert_planned "exec${TAB}curl" 'a missing kiosk account stopped the helper install instead of warning'

  MACHINE_SHAPE=shape_admin_no_payload capture_admin -n
  assert_ok
  assert_contains 'WARNING: /opt/openskylight is missing' 'a missing payload directory is not a warning'

  MACHINE_SHAPE=shape_admin_display_inactive capture_admin -n
  assert_ok
  assert_contains 'display unit: not active or not readable' 'an inactive or unreadable display unit is not reported honestly'
}

case_admin_refuses_invalid_accounts_before_writing() {
  ADMIN_USER=root capture_admin -n
  assert_died 'Refusing SUDO_USER=root' 'explicit root was accepted as the grant target'
  assert_not_planned "exec${TAB}" 'a refused root target did not stop before side effects'
  assert_not_planned "write${TAB}" 'a refused root target planned a write'

  MACHINE_SHAPE=shape_admin capture env -u SUDO_USER USER=root \
    bash "$PUBLISHED_FIXTURES/scripts/enable-admin.sh" -n
  assert_died 'SUDO_USER is empty' 'an unset sudo invoker did not get the legacy remedy'
  assert_not_planned "exec${TAB}" 'an unset sudo invoker did not stop before side effects'

  ADMIN_USER=kiosk capture_admin -n
  assert_died 'Refusing SUDO_USER=kiosk' 'the kiosk account was granted sudo rights'
  assert_not_planned "exec${TAB}" 'a refused kiosk target did not stop before side effects'

  ADMIN_USER='bad;user' capture_admin -n
  assert_died 'SUDO_USER must be a plain lowercase account name' 'an unsafe target account was accepted'
  assert_not_planned "write${TAB}" 'an unsafe target account reached the sudoers write'

  ADMIN_USER=ghost capture_admin -n
  assert_died 'SUDO_USER=ghost: no such account' 'an unknown target account was accepted'
  assert_not_planned "exec${TAB}" 'an unknown target account did not stop before side effects'
  unset ADMIN_USER
}

case_admin_grant_validation_and_proof() {
  capture_admin -n --plan-fail visudo
  assert_died 'sudoers syntax check failed' 'a failed visudo check did not stop the grant'
  assert_planned "fail${TAB}fallback${TAB}visudo${TAB}-c${TAB}-f${TAB}${ADMIN_SUDOERS_STAGING}" \
    'the visudo failure is not recorded'
  assert_not_planned "exec${TAB}mv${TAB}-f${TAB}${ADMIN_SUDOERS_STAGING}" 'a failed sudoers validation reached the rename'
  assert_not_planned "exec${TAB}sudo${TAB}-u${TAB}cybernexus" 'a failed sudoers validation reached the proof'

  capture_admin -n --plan-fail bash
  assert_died 'staged file failed validation: bash -n' 'a helper that failed bash -n was installed'
  assert_planned "fail${TAB}fallback${TAB}bash${TAB}-n${TAB}${ADMIN_HELPER_STAGING}" \
    'the helper validation failure is not recorded'
  assert_not_planned "exec${TAB}mv${TAB}-f${TAB}${ADMIN_HELPER_STAGING}" 'an invalid helper reached the rename'
  assert_not_planned "write${TAB}${ADMIN_SUDOERS_STAGING}" 'an invalid helper reached the sudoers write'
  assert_not_planned "exec${TAB}sudo${TAB}-u${TAB}cybernexus" 'an invalid helper reached the proof'

  capture_admin -n --plan-fail sudo
  assert_ok
  assert_planned "fail${TAB}warn${TAB}sudo${TAB}-u${TAB}cybernexus${TAB}sudo${TAB}-n${TAB}${ADMIN_HELPER}${TAB}status" \
    'the nonfatal proof failure is not recorded under warn'
  assert_contains '1 would degrade' 'the proof degradation is not signed off'
  assert_lacks 'PASS —' 'a failed proof claimed it had passed'
}

case_admin_proof_outcome_comes_from_the_record() {
  local tmp
  tmp="$(mktemp -d)"
  cat > "$tmp/sudo" <<'EOF'
#!/bin/sh
exit "${FAKE_SUDO_STATUS:-0}"
EOF
  chmod 755 "$tmp/sudo"

  # Call the proof directly with the real run seam and a fake sudo, so the real
  # (non-dry-run) branch needs neither root nor a wall. Failure stays nonfatal.
  capture env PATH="$tmp:$PATH" FAKE_SUDO_STATUS=1 bash -c '
    source "$1"
    DRY_RUN=0
    TARGET_USER=cybernexus
    admin_proof
    summarize_records
  ' _ "$PUBLISHED_FIXTURES/scripts/enable-admin.sh"
  assert_ok
  assert_contains 'FAIL — the sudo rule did not allow the status proof' 'a real proof failure was not reported'
  assert_lacks 'PASS —' 'a real proof failure claimed PASS'
  assert_contains '1 degraded' 'the real proof failure is not derived from the run record'

  capture env PATH="$tmp:$PATH" FAKE_SUDO_STATUS=0 bash -c '
    source "$1"
    DRY_RUN=0
    TARGET_USER=cybernexus
    admin_proof
    summarize_records
  ' _ "$PUBLISHED_FIXTURES/scripts/enable-admin.sh"
  assert_ok
  assert_contains 'PASS — cybernexus can read status without a password' 'a real proof success was not reported'
  assert_lacks 'FAIL —' 'a real proof success claimed FAIL'
  assert_contains '0 degraded' 'the real proof success left a degradation in the record'
  rm -rf "$tmp"
}

case_admin_legacy_dry_run_env() {
  DRY_RUN=1 capture_admin
  assert_ok
  assert_contains 'Dry-run mode' 'legacy DRY_RUN=1 no longer selects an Admin dry run'
  assert_planned "exec${TAB}curl" 'legacy DRY_RUN=1 did not produce an Admin plan'

  DRY_RUN=0 capture_admin -n
  assert_ok

  DRY_RUN=maybe capture_admin -n
  assert_died 'DRY_RUN must be 0 or 1' 'an invalid Admin DRY_RUN value was accepted'
  assert_not_planned "exec${TAB}" 'an invalid Admin DRY_RUN value reached side effects'
  unset DRY_RUN
}

case_admin_plain_build_refuses_fixture() {
  capture bash "$PUBLISHED/scripts/enable-admin.sh" -n
  assert_died "unknown machine adapter 'fixture'" 'the plain Admin build accepted a fixture machine'
  assert_not_planned "exec${TAB}" 'the plain Admin build planned before the adapter guard'
}

# ── the admin helper's configure command ────────────────────────────────
# openskylight-admin demands root, which the suite cannot be, so the case
# builds a copy of the tree whose integrations file lives in a tmp dir and
# puts a fake `id` first on PATH: -u answers 0 (the root gate passes) and
# -gn answers the runner's own group, so `install -g` needs no privilege.
# The file lands for real, so its mode and bytes are asserted, not a plan.
case_configure_installs_only_known_integration_keys() {
  local tmp
  tmp="$(mktemp -d)"
  copy_tree "$tmp"
  sed -i "s|\"integrations_file\": \"/etc/openskylight/integrations.env\"|\"integrations_file\": \"$tmp/integrations.env\"|" "$tmp/wall.json"
  bash build.sh --tree "$tmp" >/dev/null
  mkdir -p "$tmp/bin"
  cat > "$tmp/bin/id" <<'EOF'
#!/bin/sh
case "$1" in
  -u) echo 0 ;;
  -gn) echo "$FAKE_ID_GROUP" ;;
  *) exec /usr/bin/id "$@" ;;
esac
EOF
  chmod 755 "$tmp/bin/id"
  local run=(env "PATH=$tmp/bin:$PATH" "FAKE_ID_GROUP=$(id -gn)" bash "$tmp/scripts/openskylight-admin")
  local target="$tmp/integrations.env"

  # an unknown key is refused whole, and nothing lands
  printf 'HERMES_URL=http://10.0.1.20:8642\nEVIL_KEY=1\n' > "$tmp/bad-key.env"
  capture "${run[@]}" configure "$tmp/bad-key.env"
  assert_died "unknown key 'EVIL_KEY'" 'an unknown key was not refused'
  if [ ! -e "$target" ]; then pass; else fail 'a refused file still landed'; fi

  # a line that is not KEY=VALUE is refused whole
  printf 'HERMES_URL=http://10.0.1.20:8642\nnot an assignment\n' > "$tmp/bad-line.env"
  capture "${run[@]}" configure "$tmp/bad-line.env"
  assert_died 'not KEY=VALUE' 'a non-assignment line was not refused'
  if [ ! -e "$target" ]; then pass; else fail 'a refused file still landed'; fi

  # a file with no integration keys at all is refused
  printf '# only a comment\n\n' > "$tmp/empty.env"
  capture "${run[@]}" configure "$tmp/empty.env"
  assert_died 'no integration keys' 'a keyless file was not refused'
  if [ ! -e "$target" ]; then pass; else fail 'a refused file still landed'; fi

  # a good file lands at the declared path, mode 640, byte-identical
  printf 'HERMES_URL=http://10.0.1.20:8642\nHERMES_API_KEY=secret\nCALDAV_URL=https://radicale.example.com\nCALDAV_USERNAME=family\nCALDAV_PASSWORD="quoted secret"\n' > "$tmp/good.env"
  capture "${run[@]}" configure "$tmp/good.env"
  assert_ok
  if [ -f "$target" ] && [ "$(stat -c %a "$target")" = 640 ] && cmp -s "$tmp/good.env" "$target"; then
    pass
  else
    fail 'the integrations file did not land at the declared path with mode 640 and the same bytes'
  fi
  assert_contains 'openskylight-admin restart' 'the install did not say how to load the credentials'

  # a second configure replaces the file (the boot import re-reads on change)
  printf 'IMMICH_URL=http://10.0.1.60:2283\nIMMICH_API_KEY=key2\n' > "$tmp/second.env"
  capture "${run[@]}" configure "$tmp/second.env"
  assert_ok
  if cmp -s "$tmp/second.env" "$target"; then pass; else fail 'a second configure did not replace the file'; fi

  # the usage line names the command
  capture "${run[@]}"
  assert_died 'configure PATH' 'the usage does not name configure'

  rm -rf "$tmp"
}

# ── runner ──────────────────────────────────────────────────────────────

main() {
  local name
  build_the_subject
  if [ "$RECORD_PLANS" -eq 1 ]; then
    record_plans
    return 0
  fi
  for name in $(compgen -A function | grep '^case_' | sort); do
    if [ -n "$FILTER" ]; then
      case "$name" in
        *"$FILTER"*) : ;;
        *) continue ;;
      esac
    fi
    out=""
    rc=0
    printf '== %s\n' "${name#case_}"
    "$name"
  done
  printf '\n%s passed, %s failed\n' "$PASSED" "$FAILED"
  [ "$FAILED" -eq 0 ] || exit 1
  [ "$PASSED" -gt 0 ] || { printf 'no case matched %s\n' "$FILTER" >&2; exit 1; }
}

main "$@"
