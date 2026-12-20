#!/usr/bin/env bash
# Regenerates the published single-file scripts from a tree's src/ and wall.json.
#
#   ./build.sh                    # the tree this script lives in, in place
#   ./build.sh --out <dir>        # write there instead, leaving the tree alone
#   ./build.sh --tree <dir>       # build another tree (a copy, mutated by a test)
#
# The tree defaults to the one holding this script, so a maintainer and CI both
# run it with no arguments. --out is how the suite builds the tree without
# writing into it, and --tree is how a case builds a copy it has broken on
# purpose: one module, so the layout ("src/ plus wall.json plus build.sh make a
# tree") is stated here rather than at every caller.
#
# wall.json is the wall's one declarations file: every fact about the wall's
# layout (paths, names, ports, the payload's own tests) is declared there and
# inlined into each published script as WALL_* variables, so no module and no
# script re-declares them. Reading it needs python3, which CI and every
# maintainer machine have.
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
[ -f "$tree/wall.json" ] || {
  printf 'build.sh: %s has no wall.json to declare the wall from\n' "$tree" >&2
  exit 2
}
command -v python3 >/dev/null 2>&1 || {
  printf 'build.sh: python3 is needed to read wall.json\n' >&2
  exit 2
}

out="${out:-$tree}"
mkdir -p "$out"
out="$(cd "$out" && pwd)"
tree="$(cd "$tree" && pwd)"

# The declarations block every published script carries: wall.json's facts as
# WALL_* variables, emitted once here so no module re-declares them.
wall_declarations() {
  python3 - "$tree/wall.json" <<'PY'
import json, sys
with open(sys.argv[1]) as f:
    decls = json.load(f)
for key, value in decls.items():
    name = "WALL_" + key.upper()
    if isinstance(value, str):
        print("%s='%s'" % (name, value.replace("'", "'\\''")))
    else:
        print("%s=%s" % (name, value))
PY
}

emit() {
  local adapter="$1" name="$2"
  {
    printf '#!/usr/bin/env bash\n'
    printf '# Generated from src/%s, src/flow.sh, src/kiosk.sh and wall.json by build.sh. Edit those files, not this one.\n' "$(basename "$adapter")"
    wall_declarations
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

# The admin helper is published the same way: its source lives in src/ and the
# declarations are inlined ahead of it, so the helper never re-declares a fact
# the Flow owns. The raw URL it is fetched from does not change.
emit_helper() {
  mkdir -p "$out/scripts"
  {
    printf '#!/usr/bin/env bash\n'
    printf '# Generated from src/openskylight-admin.sh and wall.json by build.sh. Edit those files, not this one.\n'
    wall_declarations
    printf '\n'
    tail -n +2 "$tree/src/openskylight-admin.sh"
  } > "$out/scripts/openskylight-admin"
  # The helper is committed executable, as it was before it was generated.
  chmod 755 "$out/scripts/openskylight-admin"
}

emit "$tree/src/adapter-debian.sh" setup-linux.sh
emit "$tree/src/adapter-arch.sh" setup-cachyos.sh
emit_helper

printf 'Regenerated the published scripts in %s\n' "$out"
