#!/usr/bin/env bash
# Regenerates the published single-file scripts from src/.
set -euo pipefail

cd "$(dirname "$0")"

emit() {
  local adapter="$1" out="$2"
  {
    printf '#!/usr/bin/env bash\n'
    printf '# Generated from %s and src/flow.sh by build.sh. Edit those files, not this one.\n' "$adapter"
    printf 'set -euo pipefail\n\n'
    tail -n +2 "$adapter"
    printf '\n'
    tail -n +2 src/flow.sh
  } > "$out"
}

emit src/adapter-debian.sh setup-linux.sh
emit src/adapter-arch.sh setup-cachyos.sh

printf 'Regenerated setup-linux.sh and setup-cachyos.sh\n'
