# Architecture review, 2026-12-13

The rendered report is [architecture-review-2026-12-13.html](architecture-review-2026-12-13.html)
(open it in a browser; it needs no network beyond the Tailwind and Mermaid CDNs).

This page is the status of its six candidates, so the unlanded ones survive the
session that found them. Vocabulary: [`GLOSSARY.md`](../GLOSSARY.md) for the
domain, `codebase-design` for **module**, **interface**, **seam**, **depth**,
**adapter**, **leverage**, **locality**.

## Status

| # | Candidate | Strength | State |
|---|---|---|---|
| 1 | Declare the adapter interface as a checked contract | Strong | **#19** |
| 2 | Move the platform-neutral probes onto the neutral side of the seam | Strong | **#18** |
| 3 | Facts cross the seam as return values, not globals | Strong | **#20** |
| 4 | One fact table: name, dry-run policy, remedy | Worth exploring | **#22** |
| 5 | Give the test suite a module: `tests/run.sh` | Strong | **#22** |
| 6 | Let a dry run fail a step, so fallbacks are plannable | Worth exploring | **#22** |

#18, #19 and #20 are stacked; #22 sits on top of #20 with candidates 4, 5 and 6.
Each PR's body carries its own before/after.

## Landed in #22

### 4 — One fact table: name, dry-run policy, remedy

**Files** `src/flow.sh` (`target_shape_fact`, `check_remedy`, `preflight`).

**Problem** A fact's name is written in four places — the probe that records it,
the `check` call site that renders it, the dry-run policy case, and the remedy
case — with nothing tying them together. `preflight` is ~150 lines with 35
`check` call sites; `target_shape_fact` carries 6 arms and `check_remedy` 12, and
`secure-boot` already has no remedy arm, so it silently degrades to "see the
README". CI names facts as strings in a dozen assertions: a fifth copy.

**Direction** One record per fact — name, dry-run policy, remedy — declared in
order, with `preflight` looping over it. A new fact becomes one line, and the
order CI asserts becomes the order of the table. #20 makes this cheap: the facts
are already a named store.

**Landed** As a check table: `CHECK_LABELS` drives `preflight`, with `CHECK_NEEDS`,
`CHECK_DRY` and `CHECK_REMEDY` beside it and `judge_<label>` supplying the verdict
as a pure reader of the fact store. `preflight` went from 153 lines to 15 and
`check` no longer takes a verdict from its caller. Two departures from the
direction above: the row is a *check*, not a *fact* (a check record can read two
facts — `distro_name` and `distro_support`), and only the checks a judge can fail
carry a remedy, because `secure-boot`, `firewall` and `kiosk-user` report `ok` or
`warn` and a remedy for them would be text nothing can print.

### 5 — Give the test suite a module: `tests/run.sh`

**Files** `.github/workflows/ci.yml` (11 steps, ~200 lines), `tests/fixtures/`.

**Problem** Every assertion is inline bash inside the workflow, with five copies
of the `expect()` helper and no way to run the suite locally. Coverage is missing
exactly where a seam leaks: the `adapter_install_package` fallbacks, the `paru`
arm, and the arguments `parse_args` rejects.

**Landed** `tests/run.sh`: 20 cases, 101 assertions, `bash tests/run.sh [case]`,
exit status is the verdict. Assertions read plan records rather than prose, and
`ci.yml` went from 246 lines to 49. Fixtures for `curl`, `df` and `id` were not
needed: `--plan-fail` puts a failure inside the plan, which is where the branches
were unreachable, and the fact store plus the judges are exercised by sourcing.

### 6 — Let a dry run fail a step, so fallbacks are plannable

**Files** `src/flow.sh` (`plan`, `run`, `write_file`), the `if !`
`adapter_install_package` arms in both adapters, `install_kiosk_unit`.

**Problem** In `--dry-run` every step succeeds, so all four fallbacks
(`libfuse2`→`libfuse2t64`, `chromium`→`chromium-browser`, unit→XDG autostart,
`paru` AUR) are structurally unreachable by the plan, and a real run's failure
policy varies by call site: 19 side-effect call sites, some guarded with `|| log`,
the rest bare under `set -e`.

**Landed** `run [fatal|warn|fallback]` and `--plan-fail <word>` (or
`OSL_PLAN_FAIL`), with `set -euo pipefail` moved out of `build.sh` into
`src/flow.sh` so the module's failure semantics are its own. `install_first`
tries a declared list in full and `ADAPTER_INSTALL_COMMAND` turned package
installation from a procedure into a declaration, which keeps the policy on the
neutral side of the seam.

This candidate was carrying two bugs: the preference lists were expanded as
`${ARR:-}`, so the Debian port planned `libfuse2` and never `libfuse2t64` on the
release that renamed it, and `install_kiosk_unit` — called as an `if` condition —
swallowed failures and reported its last command's status, so a half-installed
unit claimed systemd supervision. Both are fixed and asserted.

## Notes for the next pass

- Two prior reviews are in this directory (2026-12-07, 2026-12-10). What they
  already fixed is not re-raised here; what they raised and nobody implemented
  (the summary module, `--verify`, "prove the second run is a no-op") is still
  open and still outside these six.
- `shellcheck` is not installed on the development machine, so a local run is
  `bash -n` only; CI is the only shellcheck pass.
- Plan output is the review surface: any candidate that changes a **plan record**
  should be verified by diffing dry-run output on both ports across the flag
  matrix, not by reading the code.

## Still open, from the second pass (same day)

The review was run again against the tip of the stack, after #18–#20 landed.
Its rendered report is
[architecture-review-2026-12-13-second-pass.html](architecture-review-2026-12-13-second-pass.html).
Six new candidates came out of it; the first four are #22. Two remain.

### 7 — One module for the kiosk session

**Files** `src/flow.sh` (`configure_kiosk`, `install_kiosk_unit`,
`write_autologin`, `kiosk_display_manager`, `KNOWN_DISPLAY_MANAGERS`,
`AUTOLOGIN_WRITERS`).

**Problem** The launcher, its supervision, the autologin entry and the
display-manager choice are spread over four functions and three string constants,
and the invariants that matter — the login token stays inside the written file,
no name is invented, exactly one supervisor — are enforced by CI greps rather
than by the module. The plan still invents a display manager (`:894`) in the same
breath as refusing to invent a session (`:946`), and CI pins the invention. The
unit has no `DISPLAY` or `XAUTHORITY`, so `Restart=always` can retry a process
that can never open X.

**Direction** One module owning the writer table, the launcher content, the
supervision outcome as an explicit result, and the no-invention rule for both
names.

### 8 — A contract that checks satisfaction, not presence

**Files** `src/flow.sh` (`require_adapter_contract`), both adapters, `build.sh`.

**Problem** `declare -p` passes for an empty declaration and for a scalar where
an array was meant: an empty `ADAPTER_AUTOLOGIN_MANAGERS` passes the guard, plans
34 records and prints "Done" with no autologin entry. The contract is
one-directional — adapters read `SURFACE_KEY_URL`, `MOK_PACKAGE` and the flow's
`log`/`run`/`write_file` with nothing declared — `adapter_refresh_bootloader` is
in no list, and `ADAPTER_SURFACE_REPO_URL` is read only by the probe, while the
step that adds the repo hardcodes its own copy of the URL.

**Direction** Give each contract entry a shape, declare what the flow lends an
adapter, and move the neutral key fetch (two copies, one constant) into the flow.

### Also found, not candidates

- `disk-boot` and `disk-payload` measure the same filesystem when `/boot` lives
  in `/`; the `/boot` gate is really a root gate.
- `require_root` runs after the probes, so an unprivileged `--dry-run` answers
  with a different PATH than the real run.
- Three probes read the `curl` fact, so their order is an unstated invariant: out
  of order they degrade to "unknown" instead of failing.
- `probe_distro` sources the file it is handed, so a fixture is executed code.
- `--dry-run` makes up to three outbound requests, so a plan depends on the
  network and can block ~25 s air-gapped.
- The sign-off always says "Reboot to activate the surface kernel and start the
  kiosk", including under `--skip-kernel --skip-autologin`.
- `usage` advertises a default repo that `parse_args` makes unreachable.
