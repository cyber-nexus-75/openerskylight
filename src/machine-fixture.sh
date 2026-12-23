# shellcheck shell=bash
# The fixture machine: the same questions answered from one directory, so the
# suite assembles a machine in one place. Files sit at their real paths under
# MACHINE_ROOT, except the questions a tree cannot express — which command
# exists (bin/), what the filesystem reports (df), which hosts answer (network,
# one URL or host:port per line), the firewall's state (firewall, one state word),
# what listens (listening, one port per line), the machine's names (hostname,
# addresses) and an account's home (users/<name> exists, answered /home/<name>).
# Linger is linger/<name>, an active user unit is units/<user>/<unit>, and
# same-file compares both named paths under the root. A fetched URL's body is
# http/, named after the URL.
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
    same-file) cmp -s "$root$1" "$root$2" ;;
    list) for path in "$root$1"/$2; do [ -e "$path" ] && basename "$path"; done; return 0 ;;
    link) [ -L "$root$1" ] && readlink "$root$1" || true ;;
    byte) od -An -tu1 -j"$2" -N1 "$root$1" 2>/dev/null | tr -d '[:space:]' || true ;;
    command) [ -x "$root/bin/$1" ] && printf '%s' "$1" || true ;;
    free-mb) awk -v want="$1" '$1 == want {print $2}' "$root/df" 2>/dev/null || true ;;
    user) [ -e "$root/users/$1" ] ;;
    fetch) cat "$root/http/$(printf '%s' "$1" | tr -c 'A-Za-z0-9._-' '_')" 2>/dev/null || true ;;
    reachable) awk -v want="$1" '$1 == want {found = 1} END {exit !found}' "$root/network" 2>/dev/null ;;
    home) [ -e "$root/users/$1" ] && printf '/home/%s\n' "$1" || true ;;
    linger) [ -e "$root/linger/$1" ] ;;
    firewall) if [ -f "$root/firewall" ]; then cat "$root/firewall"; else printf 'none\n'; fi ;;
    addresses) cat "$root/addresses" 2>/dev/null || true ;;
    hostname) cat "$root/hostname" 2>/dev/null || true ;;
    listening) grep -x "$1" "$root/listening" >/dev/null 2>&1 ;;
    unit-active) [ -e "$root/units/$1/$2" ] ;;
    tcp-reachable) grep -x "$1:$2" "$root/network" >/dev/null 2>&1 ;;
    package-manager)
      # Answered from bin/, the same place the command question looks, so a
      # fixture that already carries a package manager needs no new file.
      local pm
      for pm in pacman apt-get dnf; do
        if [ -x "$root/bin/$pm" ]; then printf '%s\n' "$pm"; return 0; fi
      done
      printf 'none\n'
      ;;
    *) die "unknown machine question '$question'" ;;
  esac
}
