# The ISO consumes the declarations; the installer bakes the Published script

The ISO workstream hand-re-declared wall facts in three places, and the
installer fetched its bring-up script from a repo main branch at install time.
`iso/installer/preseed.cfg` carried a committed root password (`openskylight`)
and a `late_command` that curled `setup-linux.sh` from
`raw.githubusercontent.com/.../main` — so every install ran whatever the main
branch happened to hold that day, and every published ISO carried a known
root password. `iso/build-live.sh` hard-coded the app repo literal; the
chroot hooks (`0200-kiosk-user`, `0300-system`) re-declared the kiosk user,
ports, install dir and payload file as literals, and the 0200 launcher
diverged from the Flow's launcher (`src/kiosk.sh`): it read the session
environment through `eval`, invented `DISPLAY=:0` when unset, skipped the ELF
check, and had no rollback.

The decision, four parts. **The installer bakes, it does not fetch**:
`build-installer.sh` copies the generated `setup-linux.sh` onto the ISO
filesystem next to the preseed and writes `openskylight-install.env` carrying
`OSL_SETUP_ARGS="--appimage-repo <app_repo>"` read from `wall.json` (charset
guarded); the preseed's `late_command` copies both to `/target/tmp/`, sources
the env, and runs the baked script — no network fetch, no main-branch drift.
**No committed secrets**: the committed preseed carries a
`__OSL_ROOT_PASSWORD__` placeholder; the builder generates a per-build random
root password, substitutes it, refuses to build if the placeholder survives,
and prints the password once to the build log. **The hooks read the
declarations**: `build-live.sh` inlines `wall.json` into
`/usr/local/lib/openskylight/wall-declarations.sh` (same emission format as
`build.sh`'s `wall_declarations`), and both chroot hooks source it — ports,
kiosk user, install dir, payload file, rollback suffix, ELF magic are never
re-declared as literals. **The 0200 launcher mirrors the Flow**: the launcher
heredoc reproduces `src/kiosk.sh`'s recipe verbatim — sed-based environment
read (no eval, no invented values), XAUTHORITY candidate fallback, ELF check
against the declared magic, rollback to the `.good` copy, `exec "$payload"
--kiosk`.

## Considered Options

- **Run the full Flow (setup-linux.sh) inside the live-build chroot**
  (deferred, explicitly). It would make the live image and the flowed install
  share one code path entirely, but it cannot be validated on the build CT
  (no root, no live-build) and risks baking a half-configured system; the
  hooks still hand-roll user/session setup, now declaration-driven. Revisit
  on a root build machine.
- **Keep fetching setup-linux.sh from main at install time** (dropped). A
  published ISO must be self-contained and reproducible; "latest main" is
  neither.
- **Commit a real root password for convenience** (dropped). A published ISO
  with a known root password is a fleet-wide credential; per-build generation
  costs one line in the build log.

## Consequences

- `tests/run.sh` gains `case_the_installer_preseed_carries_no_secrets`
  (placeholder present, no committed password, no fetch from main, no repo
  literal, baked script referenced), `case_the_wall_facts_are_declared_once`
  (no hand-written file re-declares the app repo or the declared ports;
  generated files and docs excepted), and `case_the_app_repo_charset_guard_
  accepts_hyphens`; `case_the_side_effect_seam_takes_argv` now also covers the
  iso builders and chroot hooks. All mutation-tested both directions.
- The end-to-end installer build (ADR-0014) verified the baking half: the
  output ISO carries `setup-linux.sh`, `openskylight-install.env` with the
  wall.json-derived repo, and a preseed whose root password is the per-build
  random one.
- ISOs built before this ADR carry the old committed `openskylight` root
  password; re-build before publishing.
- Secure Boot MOK enrollment in the live hook `0100` still installs the MOK
  package unconditionally where the Flow gates on the secure_boot Fact —
  flagged in the architecture review, out of this ADR's scope.
- Suite: 535 passed, 0 failed.

## Addendum (ADR-0016)

The Consequence above claiming "the 0200 launcher mirrors the Flow verbatim"
was found to be false — the hand-copied hook had drifted (rollback by `cp`
over the live file, no DISPLAY wait, a LightDM key LightDM ignores, a health
endpoint that never ran, no `.good` copy) — and undetectable by the grep
guards. ADR-0016 supersedes it: the live image's content is now generated
from the Flow's content emitters by `iso/generate-live.sh`, and the
hand-copied hooks are deleted. The declarations half of this ADR (hooks
reading `wall-declarations.sh`, the installer baking, no committed secrets)
stands unchanged.
