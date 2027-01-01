#!/usr/bin/env bash
# Regenerates the published single-file scripts from a tree's src/ and wall.json.
#
#   ./build.sh                    # the tree this script lives in, in place
#   ./build.sh --out <dir>        # write there instead, leaving the tree alone
#   ./build.sh --tree <dir>       # build another tree (a copy, mutated by a test)
#   ./build.sh --fixtures         # also emit the fixture machine adapter
#   ./build.sh --emit-declarations <bash|py>
#                                 # print wall.json's facts in one format and
#                                 # exit — the mode iso/build-live.sh uses for
#                                 # the chroot's wall-declarations.sh
#   ./build.sh --list             # print the artifact registry and exit — the
#                                 # suite derives its lists from this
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
#
# --fixtures emits src/machine-fixture.sh into the Published scripts, between
# markers, so a test build can answer the Machine's questions from a directory.
# The plain build — what a user downloads — never carries the fixture adapter,
# and require_machine_adapter refuses its name in a build that does not carry
# it. A case in the suite proves the two builds differ by nothing else.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
tree=""
out=""
fixtures=0
emit_format=""
list_format=""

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
    --fixtures)
      fixtures=1
      shift
      ;;
    --emit-declarations)
      [ $# -ge 2 ] && [ -n "$2" ] || {
        printf 'build.sh: --emit-declarations needs bash or py\n' >&2
        exit 2
      }
      emit_format="$2"
      shift 2
      ;;
    --list)
      list_format=1
      shift
      ;;
    -h|--help)
      printf 'usage: build.sh [--tree <dir>] [--out <dir>] [--fixtures]\n'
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
if [ "$fixtures" -eq 1 ] && [ ! -f "$tree/src/machine-fixture.sh" ]; then
  printf 'build.sh: --fixtures needs %s/src/machine-fixture.sh\n' "$tree" >&2
  exit 2
fi
command -v python3 >/dev/null 2>&1 || {
  printf 'build.sh: python3 is needed to read wall.json\n' >&2
  exit 2
}

out="${out:-$tree}"
mkdir -p "$out"
out="$(cd "$out" && pwd)"
tree="$(cd "$tree" && pwd)"

# emit_declarations <bash|py> — the ONE emitter for wall.json's facts, so the
# emission format (quoting, escaping) has one home instead of one per consumer.
# bash: WALL_*='value' lines, sourced by the published scripts and the ISO
# chroot's wall-declarations.sh. py: WALL_* = <python literal> lines, inlined
# ahead of the shipped Python artifacts. %r emits a valid Python literal for
# both the string and integer facts wall.json carries.
emit_declarations() {
  python3 - "$tree/wall.json" "$1" <<'PY'
import json, sys
with open(sys.argv[1]) as f:
    decls = json.load(f)
fmt = sys.argv[2]
for key, value in decls.items():
    name = "WALL_" + key.upper()
    if fmt == "py":
        print("%s = %r" % (name, value))
    elif isinstance(value, str):
        print("%s='%s'" % (name, value.replace("'", "'\\''")))
    else:
        print("%s=%s" % (name, value))
PY
}

# The declarations block every published script carries: wall.json's facts as
# WALL_* variables, emitted once here so no module re-declares them.
wall_declarations() { emit_declarations bash; }

# The same declarations as Python constants, for the shipped artifacts that
# are not bash: the health server and the Skylight importer.
wall_declarations_py() { emit_declarations py; }

# emit_artifact <name> <kind> <entry> <module>… — the one emitter for every
# shipped artifact. The old emit / emit_helper / emit_python were this
# function in three near-copies; the deletion test concentrates them here.
#
# kind emit:   the modules in order, then the entry point last, so sourcing
#              the published script defines every module without running
#              anything: that is how the suite drives the flow. The bring-up
#              scripts take the Flow's main; one-run scripts have their own.
#              The seam half comes after a Port adapter and before flow.sh in
#              every script crossing it (ADR-0005, ADR-0010).
# kind helper: the admin root tool — declarations + modules, no entry point;
#              its module dispatches on its arguments when executed. It does
#              not cross the seam (GLOSSARY Admin).
# kind python: declarations as WALL_* constants ahead of one Python source,
#              so the artifact never re-declares a fact the wall owns.
emit_artifact() {
  local name="$1" kind="$2" entry="$3"
  shift 3
  local module header="" modpath i
  local modules=()
  mkdir -p "$out/$(dirname "$name")"
  for module in "$@"; do
    header="$header src/$(basename "$module"),"
    modules+=("$tree/src/$module")
  done
  header="${header%,}"
  if [ "$kind" = python ]; then
    {
      printf '#!/usr/bin/env python3\n'
      printf '# Generated from%s and wall.json by build.sh. Edit those files, not this one.\n' "$header"
      wall_declarations_py
      printf '\n'
      tail -n +2 "${modules[0]}"
    } > "$out/$name"
    chmod 755 "$out/$name"
    return
  fi
  {
    printf '#!/usr/bin/env bash\n'
    printf '# Generated from%s and wall.json by build.sh. Edit those files, not this one.\n' "$header"
    wall_declarations
    printf '\n'
    for i in "${!modules[@]}"; do
      tail -n +2 "${modules[$i]}"
      # emit separates its modules (and the entry point) with a blank line;
      # the helper ends with its last module's own bytes, as it always has.
      if [ "$kind" = emit ] || [ "$i" -lt $((${#modules[@]} - 1)) ]; then
        printf '\n'
      fi
    done
    if [ "$kind" = emit ]; then
      if [ "$fixtures" -eq 1 ]; then
        # Between markers, so the suite's diff case can strip exactly this block
        # and prove the test build differs from the published artifact by nothing
        # else. The markers name the module, not the flag, so they read the same
        # in every build that carries it.
        printf '# ── fixture adapter (test builds only) ──\n'
        tail -n +2 "$tree/src/machine-fixture.sh"
        printf '# ── end fixture adapter ──\n'
      fi
      # The entry point comes last, so sourcing the published script defines every
      # module without running anything: that is how the suite drives the flow.
      printf 'if [ "${BASH_SOURCE[0]}" = "$0" ]; then\n  %s "$@"\nfi\n' "$entry"
    fi
  } > "$out/$name"
  if [ "$kind" = helper ]; then
    # The helper is committed executable, as it was before it was generated.
    chmod 755 "$out/$name"
  fi
}

# ── The registry ────────────────────────────────────────────────────────
# What this repo ships, declared once. The build loop below emits it, and
# `build.sh --list` prints it for the suite, which derives the freshness
# case and entry_of from it instead of re-declaring the list. Each row:
#   name | kind | entry point | modules (space-separated, src/-relative)
ARTIFACTS=(
  "setup-linux.sh|emit|main|adapter-debian.sh flow-seam.sh release-asset.sh flow.sh kiosk.sh"
  "setup-cachyos.sh|emit|main|adapter-arch.sh flow-seam.sh release-asset.sh flow.sh kiosk.sh"
  "enable-ssh.sh|emit|reachability_main|flow-seam.sh reachability.sh"
  "scripts/enable-health.sh|emit|health_main|flow-seam.sh health.sh"
  "scripts/enable-admin.sh|emit|admin_main|flow-seam.sh admin.sh"
  "scripts/openskylight-admin|helper||release-asset.sh openskylight-admin.sh"
  "scripts/openskylight-health|python||health-server.py"
  "scripts/openskylight-import-skylight|python||openskylight-import-skylight.py"
)

# --list: print the registry and exit — the suite's derivation source.
if [ -n "$list_format" ]; then
  printf '%s\n' "${ARTIFACTS[@]}"
  exit 0
fi

# --emit-declarations <bash|py>: print the facts in one format and exit. This
# is the mode iso/build-live.sh uses for the chroot's wall-declarations.sh,
# so the emission format is not inlined a second time outside build.sh.
if [ -n "$emit_format" ]; then
  case "$emit_format" in
    bash|py)
      emit_declarations "$emit_format"
      exit 0
      ;;
    *)
      printf 'build.sh: --emit-declarations takes bash or py, not %s\n' "$emit_format" >&2
      exit 2
      ;;
  esac
fi

# The build loop: the registry is the only list of what this repo ships.
for row in "${ARTIFACTS[@]}"; do
  IFS='|' read -r name kind entry modules <<< "$row"
  read -ra modlist <<< "$modules"
  emit_artifact "$name" "$kind" "$entry" "${modlist[@]}"
done

printf 'Regenerated the published scripts in %s\n' "$out"
