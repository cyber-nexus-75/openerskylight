# The seam half is its own module, and every one-run script crosses it

[ADR-0009](0009-reachability-is-its-own-published-script.md) moved
`enable-ssh.sh` into `src/` as a seam-only module and promised it would be
built "from `src/reachability.sh` and the Flow's seam half". No such module
existed: `flow.sh` mixed the seam (Machine adapters, run/step_write, the plan
and run record, log/die) with the depth (Check and step tables, Probes, judges,
steps, summary, main), so `build.sh` shipped all 1597 lines into
`enable-ssh.sh` — roughly 1400 of them unreachable from `reachability_main`,
dead depth in a file a user downloads. Meanwhile three more one-run scripts
(`scripts/enable-admin.sh`, `scripts/enable-backup.sh`,
`scripts/enable-health.sh`) sat hand-written outside every seam, which is
exactly the state ADR-0009 dropped for `enable-ssh.sh`: outside the guards
(they grep `src/*.sh`), outside the suite's subject, with no case able to see
them — and the firewall contradiction and the placeholder values ADR-0009 and
ADR-0002 killed were alive again there.

The split: `src/flow-seam.sh` holds the seam, `src/flow.sh` keeps the depth, and
`build.sh` emits the seam half after a Port adapter and before `flow.sh` in every
seam-crossing Published script — `flow.sh`'s check table calls `log` and `die` at
source time (ADR-0005) — and alone with `reachability.sh`, `health.sh` or
`admin.sh` for the one-run scripts. The generated admin helper is a separate root
tool with its own module, not a consumer of this seam; the Admin installer is. The machinery that more than one Published
script needs was promoted into the seam while it moved:
`parse_common_flags` (the shared flags, `--plan-fail` repeatable with the Flow's
append semantics everywhere), `summarize_records` (the sign-off derived from the
run record, which Reachability never had), `firewall_open` (one state→action
mapping; the Flow's and Reachability's copies had diverged on policy,
`--add-service` vs `--add-port`, and reload), `machine_install` with a new
`machine package-manager` question (a one-run script has no Port adapter to
declare `ADAPTER_INSTALL_COMMAND`), and `require_safe_words` for values
interpolated into executed text — `HUB` into a unit's `ExecStart` — pass the
charset guard by construction. The common `word_is_safe` predicate is stated
once; the ExecStart wrapper also rejects `%`, whose specifier expansion is
systemd's, not a URL's percent-encoding.

## Considered Options

- **Leave `flow.sh` whole; let each one-run script duplicate the seam**
  (dropped). It is the pre-ADR-0009 failure mode: every host read and every
  side effect re-derived per script, diverging silently — the firewall
  contradiction reproduced inside `src/` itself.
- **Give one-run scripts the full Flow machinery** (dropped). ADR-0009 already
  dropped this: the Flow's depth exists for a repeatable bring-up with a
  many-mode flag matrix, and a one-run idempotent fixer does not pay for it.
- **Ship the whole Flow in every one-run script** (dropped). It keeps one
  module but puts ~1400 lines of unreachable depth in a user download, and it
  leaves "what is the seam" with no locality: the seam already has two
  consumers (the Flow's depth and Reachability), which makes it a real seam
  that deserves a module of its own.

## Consequences

- `enable-ssh.sh` shrank from ~70 KB to ~30 KB; the suite's pinned plans are
  byte-identical, because the split removed code no run ever executed.
- The firewall state→action mapping exists once. The divergences are resolved:
  the caller owns the policy for an *active* firewall (the Flow warns,
  Reachability and the Health endpoint are fatal — without the port open, the
  one-run script has not done the one thing it exists to do); an
  installed-but-inactive firewall always plans the allow under `warn`
  (ADR-0009's reasoning); firewalld uses `--add-port`
  uniformly and reloads only when active.
- The seam preserves a legacy `DRY_RUN` environment value before initializing
  the shared flag, so a one-run module cannot silently erase an expected dry
  run. This capture belongs to the seam because the seam owns `DRY_RUN`
  initialization; it is not a Health procedure waiting for a second consumer.
  Reachability, Health and Admin honor `DRY_RUN=1` as an alias for `--dry-run`;
  `DRY_RUN=0` selects a real run, and values other than 0 or 1 are refused.
  The setup Flow never had this legacy env interface and does not consume the
  capture. Health's real installs compare staged bytes; a real-machine dry run
  wrote no staging file and therefore conservatively plans replacement rather
  than claiming an identical-file skip. It creates missing directories with
  `mkdir -p`, so existing hardened directory modes are not reset.
- Every script crossing the seam uses the same repeatable, append-style
  `--plan-fail` parser; Reachability's separate parser is gone. Current `main`
  had already changed Reachability's own copy to append, so this PR preserves
  that behavior rather than changing it.
- Every script crossing the seam can sign off from its own run record
  (`summarize_records`); Reachability, the Health endpoint and Admin call it, and
  the Flow's `summary` composes it with the step table's next actions and the MOK facts.
- The ADR-0009 shape — seam-only module in `src/`, own entry point, built by
  `build.sh`, pinned whole in `tests/plans.list` — now governs every one-run
  script. The Health endpoint has migrated as `src/health.sh` → `health_main` →
  `scripts/enable-health.sh`, and Admin as `src/admin.sh` → `admin_main` →
  `scripts/enable-admin.sh`, both preserving their public URLs; backup remains.
  Procedures start in the first consumer's module and move into the shared seam
  only when a second consumer makes that seam real. Admin became the second
  consumer of `install_staged`, `fetch_and_install` and account validation, so
  those moved. `install_sudoers <account> <dest>` now owns private staging,
  `visudo` and atomic mode-440 installation with the rule on stdin; Health and
  Admin keep their own rule text and proof policy rather than widening that
  interface. `ensure_linger` and `kiosk_user` remain in Health until their own
  second consumer arrives. Health's Machine questions (`linger`, `unit-active`,
  `same-file`) landed with their first caller; Admin needed no new question, and
  `uid` remains for the backup migration.
- GLOSSARY's **Published script** no longer says "the one file a Port ships
  as": a one-run script is a Published script too, while the generated admin
  helper remains a separate root tool.
- [ADR-0011](0011-multi-wall-backup-reuses-the-app-json-module.md) resolved
  the open backup prediction by rejection rather than migration: no second
  consumer arrived, so `kiosk_user` and `ensure_linger` stay in
  `src/health.sh`, and the `uid` Machine question was never added.
