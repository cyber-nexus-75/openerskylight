#!/usr/bin/env bash
# Regenerates the published single-file scripts from a tree's src/.
#
#   ./build.sh                    # the tree this script lives in, in place
#   ./build.sh --out <dir>        # write there instead, leaving the tree alone
#   ./build.sh --tree <dir>       # build another tree (a copy, mutated by a test)
#
# The tree defaults to the one holding this script, so a maintainer and CI both
# run it with no arguments. --out is how the suite builds the tree without
# writing into it, and --tree is how a case builds a copy it has broken on
# purpose: one module, so the layout ("src/ plus build.sh make a tree") is stated
# here rather than at every caller.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
tree=""
out=""

while [ "$#" -gt 0 ]; do
  case "$1" in
    --out|--tree)
      [ "$#" -ge 2 ] && [ -n "$2" ] || {
        printf 'build.sh: %s needs a directory\n' "$1" >&2
        exit 2
      }
      if [ "$1" = "--out" ]; then out="$2"; else tree="$2"; fi
      shift 2
      ;;
    -h|--help)
      printf 'usage: build.sh [--tree <dir>] [--out <dir>]\n'
      exit 0
      ;;
    *)
      printf 'build.sh: unknown argument %s\n' "$1" >&2
      exit 2
      ;;
  esac
done

tree="${tree:-$here}"
[ -d "$tree/src" ] || {
  printf 'build.sh: %s has no src/ to build\n' "$tree" >&2
  exit 2
}

out="${out:-$tree}"
mkdir -p "$out"
out="$(cd "$out" && pwd)"
tree="$(cd "$tree" && pwd)"

# emit <name> <entry-point> <module>… — the modules in order and the entry point
# last, so sourcing the published script defines every module without running
# anything: that is how the suite drives the flow. The bring-up scripts take the
# Flow's main; Reachability has its own (ADR-0008). The seam half comes first in
# every script but the adapter: the Flow's check table calls log and die at
# source time (ADR-0005), and a one-run script ships the seam without the Flow's
# depth (ADR-0009).
emit() {
  local name="$1" entry="$2" module header=""
  shift 2
  for module in "$@"; do
    header="$header src/$(basename "$module")"
  done
  {
    printf '#!/usr/bin/env bash\n'
    printf '# Generated from%s by build.sh. Edit those files, not this one.\n' "$header"
    printf '\n'
    for module in "$@"; do
      tail -n +2 "$module"
      printf '\n'
    done
    printf 'if [ "${BASH_SOURCE[0]}" = "$0" ]; then\n  %s "$@"\nfi\n' "$entry"
  } > "$out/$name"
}

emit setup-linux.sh main "$tree/src/adapter-debian.sh" "$tree/src/flow-seam.sh" "$tree/src/flow.sh" "$tree/src/kiosk.sh"
emit setup-cachyos.sh main "$tree/src/adapter-arch.sh" "$tree/src/flow-seam.sh" "$tree/src/flow.sh" "$tree/src/kiosk.sh"
emit enable-ssh.sh reachability_main "$tree/src/flow-seam.sh" "$tree/src/reachability.sh"

printf 'Regenerated the published scripts in %s\n' "$out"
