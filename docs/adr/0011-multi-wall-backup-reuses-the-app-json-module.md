# Multi-wall backup reuses the app's JSON module; the raw-SQLite SSH scripts are rejected

Commit `27dab89` added four hand-written scripts — `scripts/enable-backup.sh`,
`scripts/openskylight-backup`, `scripts/openskylight-restore`,
`scripts/openskylight-backup-server` — and `docs/multi-wall-sync.md`, whose
Approach 2 runs hourly raw SQLite dumps over SSH to a backup server and
restores by stopping the kiosk and swapping the database file.
[ADR-0010](0010-the-seam-half-is-its-own-module.md) left "backup remains" as
the last hand-written one-run script outside every seam; this ADR resolves
that remainder by **rejection instead of migration**. Multi-wall backup and
restore go through the app repo's existing backup module — versioned,
secret-free JSON to WebDAV — extended as the OpenSkyLight app repo's own
ADR-0002 records (`docs/adr/0002-a-backup-is-wall-scoped-and-restores-what-it-exports.md`
in that repo, not this repo's 0002). The four scripts are removed at the branch tip (`27dab89` stays in
history), and `multi-wall-sync.md` Approach 2 is rewritten to that path.

The deciding fact is the format, not the script quality. A raw database swap
transplants machine-local trust: the parental PIN, CalDAV passwords, pairing
tokens and webhook hashes move from wall A to wall B, and on headless Linux
safeStorage is unavailable, so those secrets sit in plaintext
(`basic_text` fallback) inside every dump — the backup itself becomes a
credential leak. The app module excludes all of these by construction, which
for cross-wall restore is a feature, not a gap. The module also already
provides what the scripts tried to build: a version gate, portable
table/settings allowlists, a transactional restore with rollback, scheduled
auto-upload in both Electron and headless server mode, and list/restore
channels reachable over RPC without a display. The SSH system duplicated all
of it with raw copies, outside every seam (the ADR-0009/0010 failure mode),
and with independent hazards: a fail-open `DRY_RUN`, `SUDO_USER` account
selection that names the invoker rather than the database owner,
existence-only installs that block updates, `KEEP=0` deleting every dump
including the new one, an unquoted `SSH_ORIGINAL_COMMAND`, no binding of an
SSH key to a hostname (one wall could store, fetch or prune another's
backups), and a restore that never rotates `-wal`/`-shm` and keeps unbounded
`.pre-restore.*` copies.

## Considered Options

- **Harden the SSH scripts and migrate them into `src/` seams** (dropped). It
  would make the seams real, but the secret transplant lives in the raw
  format, not in script quality — and it duplicates a module that already
  works in both app modes.
- **Raw SQLite over the existing WebDAV transport** (dropped). The same
  secret exposure, and it abandons the version gate and transactional
  restore to save a transport the module already has.
- **A new app CLI so SSH clients produce and consume the canonical JSON**
  (dropped for now). The existing WebDAV + RPC path already covers headless
  cross-wall restore — `backup:restoreFromRemote` moves a backup *name*, not
  bytes — so a CLI would add a build entry and ABI concerns for no new
  capability. It remains available if a wall ever lacks WebDAV, and would
  reuse `createBackupService` rather than re-declare its allowlists.

## Consequences

- The four scripts are deleted in a tip commit; `27dab89` is preserved
  unmodified in history. The Skylight importer and the ISO workstream are
  separate and untouched.
- `docs/multi-wall-sync.md` Approach 2 now requires WebDAV on each wall,
  uses hostname-named backup files, states the real 24h cadence and the
  keep-30-per-wall retention, and restores through `backup:listRemote` +
  `backup:restoreFromRemote`. Approach 1 (server mode) is unchanged.
- ADR-0010's open predictions resolve: with no backup migration,
  `kiosk_user` and `ensure_linger` keep their single consumer in
  `src/health.sh` and stay there, and the `uid` Machine question is never
  added — no backup caller composes `XDG_RUNTIME_DIR`.
- The app repo's ADR-0002 records the module semantics this decision relies
  on: wall-scoped filenames, per-wall retention that never prunes another
  wall's files, and a restore that applies exactly the portable settings the
  export wrote.
