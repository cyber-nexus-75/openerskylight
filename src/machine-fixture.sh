# shellcheck shell=bash
# The fixture machine: the same questions answered from one directory, so the
# suite assembles a machine in one place. Files sit at their real paths under
# MACHINE_ROOT, except the three questions a tree cannot express — which command
# exists (bin/), what the filesystem reports (df) and which hosts answer
# (network) — and a fetched URL's body (http/, named after the URL).
#
# This module is emitted only into test builds (build.sh --fixtures), between
# markers the suite's diff case strips: the published artifact a user downloads
# never carries it, and require_machine_adapter refuses the fixture name in a
# build that does not carry it, so a run that inherits MACHINE_ROOT stops at
# start-up instead of reading a fixture while its side effects land on the real
# machine.
machine_fixture() {
  local question="$1" root="${MACHINE_ROOT:-}" path
  shift
  [ -n "$root" ] || die "a fixture machine needs MACHINE_ROOT: the directory to read the machine from"
  root="${root%/}"
  case "$question" in
    read) cat "$root$1" 2>/dev/null || true ;;
    exists) [ -e "$root$1" ] ;;
    list) for path in "$root$1"/$2; do [ -e "$path" ] && basename "$path"; done; return 0 ;;
    link) [ -L "$root$1" ] && readlink "$root$1" || true ;;
    byte) od -An -tu1 -j"$2" -N1 "$root$1" 2>/dev/null | tr -d '[:space:]' || true ;;
    command) [ -x "$root/bin/$1" ] && printf '%s' "$1" || true ;;
    free-mb) awk -v want="$1" '$1 == want {print $2}' "$root/df" 2>/dev/null || true ;;
    user) [ -e "$root/users/$1" ] ;;
    fetch) cat "$root/http/$(printf '%s' "$1" | tr -c 'A-Za-z0-9._-' '_')" 2>/dev/null || true ;;
    reachable) awk -v want="$1" '$1 == want {found = 1} END {exit !found}' "$root/network" 2>/dev/null ;;
    *) die "unknown machine question '$question'" ;;
  esac
}
