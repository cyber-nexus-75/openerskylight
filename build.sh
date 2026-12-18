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

emit() {
  local adapter="$1" name="$2"
  {
    printf '#!/usr/bin/env bash\n'
    printf '# Generated from src/%s, src/flow.sh and src/kiosk.sh by build.sh. Edit those files, not this one.\n' "$(basename "$adapter")"
    printf '\n'
    tail -n +2 "$adapter"
    printf '\n'
    tail -n +2 "$tree/src/flow.sh"
    printf '\n'
    tail -n +2 "$tree/src/kiosk.sh"
    printf '\n'
    # The entry point comes last, so sourcing the published script defines every
    # module without running anything: that is how the suite drives the flow.
    printf 'if [ "${BASH_SOURCE[0]}" = "$0" ]; then\n  main "$@"\nfi\n'
  } > "$out/$name"
}

emit "$tree/src/adapter-debian.sh" setup-linux.sh
emit "$tree/src/adapter-arch.sh" setup-cachyos.sh

printf 'Regenerated the published scripts in %s\n' "$out"
