#!/usr/bin/env bash
# Regenerates the published single-file scripts from src/.
set -euo pipefail

cd "$(dirname "$0")"

emit() {
  local adapter="$1" out="$2"
  {
    printf '#!/usr/bin/env bash\n'
    printf '# Generated from %s, src/flow.sh and src/kiosk.sh by build.sh. Edit those files, not this one.\n' "$adapter"
    printf '\n'
    tail -n +2 "$adapter"
    printf '\n'
    tail -n +2 src/flow.sh
    printf '\n'
    tail -n +2 src/kiosk.sh
    printf '\n'
    # The entry point comes last, so sourcing the published script defines every
    # module without running anything: that is how the suite drives the flow.
    printf 'if [ "${BASH_SOURCE[0]}" = "$0" ]; then\n  main "$@"\nfi\n'
  } > "$out"
}

emit src/adapter-debian.sh setup-linux.sh
emit src/adapter-arch.sh setup-cachyos.sh

printf 'Regenerated setup-linux.sh and setup-cachyos.sh\n'
