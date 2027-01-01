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

# emit <name> <entry-point> <module>… — the modules in order, then the entry
# point last, so sourcing the published script defines every module without
# running anything: that is how the suite drives the flow. The bring-up scripts
# take the Flow's main; one-run scripts have their own. The seam half comes after
# a Port adapter and before flow.sh in every script crossing it: the Flow's check
# table calls log and die at source time (ADR-0005), and a one-run script ships
# the seam without the Flow's depth (ADR-0010). Reachability, Health and Admin
# emit the seam alone with their own module. The admin helper is emitted
# separately as a root tool and does not cross this seam.
emit() {
  local name="$1" entry="$2" module header=""
  shift 2
  mkdir -p "$out/$(dirname "$name")"
  for module in "$@"; do
    header="$header src/$(basename "$module"),"
  done
  header="${header%,}"
  {
    printf '#!/usr/bin/env bash\n'
    printf '# Generated from%s and wall.json by build.sh. Edit those files, not this one.\n' "$header"
    wall_declarations
    printf '\n'
    for module in "$@"; do
      tail -n +2 "$module"
      printf '\n'
    done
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
  } > "$out/$name"
}

# The admin helper is published the same way: its source lives in src/ and the
# declarations are inlined ahead of it, so the helper never re-declares a fact
# the Flow owns. It also inlines src/release-asset.sh — the one AppImage-URL
# resolver the Flow, the helper and the live builder share — ahead of its own
# module. The raw URL it is fetched from does not change.
emit_helper() {
  mkdir -p "$out/scripts"
  {
    printf '#!/usr/bin/env bash\n'
    printf '# Generated from src/release-asset.sh, src/openskylight-admin.sh and wall.json by build.sh. Edit those files, not this one.\n'
    wall_declarations
    printf '\n'
    tail -n +2 "$tree/src/release-asset.sh"
    printf '\n'
    tail -n +2 "$tree/src/openskylight-admin.sh"
  } > "$out/scripts/openskylight-admin"
  # The helper is committed executable, as it was before it was generated.
  chmod 755 "$out/scripts/openskylight-admin"
}

# emit_python <name> <source> — a shipped Python artifact: wall.json's facts
# inlined ahead of the source as WALL_* constants, so the artifact never
# re-declares a fact the wall owns. Used for the health server (its port, unit,
# payload path and ELF magic used to be literals that drifted from wall.json)
# and the Skylight importer (its database path). The raw URLs they are fetched
# from do not change.
emit_python() {
  local name="$1" source="$2"
  mkdir -p "$out/$(dirname "$name")"
  {
    printf '#!/usr/bin/env python3\n'
    printf '# Generated from %s and wall.json by build.sh. Edit those files, not this one.\n' "$source"
    wall_declarations_py
    printf '\n'
    tail -n +2 "$tree/$source"
  } > "$out/$name"
  chmod 755 "$out/$name"
}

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

emit setup-linux.sh main "$tree/src/adapter-debian.sh" "$tree/src/flow-seam.sh" "$tree/src/release-asset.sh" "$tree/src/flow.sh" "$tree/src/kiosk.sh"
emit setup-cachyos.sh main "$tree/src/adapter-arch.sh" "$tree/src/flow-seam.sh" "$tree/src/release-asset.sh" "$tree/src/flow.sh" "$tree/src/kiosk.sh"
emit enable-ssh.sh reachability_main "$tree/src/flow-seam.sh" "$tree/src/reachability.sh"
emit scripts/enable-health.sh health_main "$tree/src/flow-seam.sh" "$tree/src/health.sh"
emit scripts/enable-admin.sh admin_main "$tree/src/flow-seam.sh" "$tree/src/admin.sh"
emit_helper
emit_python scripts/openskylight-health src/health-server.py
emit_python scripts/openskylight-import-skylight src/openskylight-import-skylight.py

printf 'Regenerated the published scripts in %s\n' "$out"
