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
| 4 | One fact table: name, dry-run policy, remedy | Worth exploring | open |
| 5 | Give the test suite a module: `tests/run.sh` | Strong | open |
| 6 | Let a dry run fail a step, so fallbacks are plannable | Worth exploring | open |

#18, #19 and #20 are stacked; each PR's body carries its own before/after.

## Still open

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

**Blocks** Nothing. **Blocked by** #20 (landed shape), in practice.

### 5 — Give the test suite a module: `tests/run.sh`

**Files** `.github/workflows/ci.yml` (11 steps, ~200 lines), `tests/fixtures/`.

**Problem** Every assertion is inline bash inside the workflow, with five copies
of the `expect()` helper and no way to run the suite locally. Coverage is missing
exactly where a seam leaks: the `adapter_install_package` fallbacks, the `paru`
arm, and the arguments `parse_args` rejects.

**Direction** A sourceable harness with fixtures for `curl`, `df` and `id`, so
probes and validators are asserted directly; CI keeps one thin end-to-end layer
and calls the harness. #20 makes the script sourceable, which is the precondition
this candidate was waiting for.

### 6 — Let a dry run fail a step, so fallbacks are plannable

**Files** `src/flow.sh` (`plan`, `run`, `write_file`), the `if !`
`adapter_install_package` arms in both adapters, `install_kiosk_unit`.

**Problem** In `--dry-run` every step succeeds, so all four fallbacks
(`libfuse2`→`libfuse2t64`, `chromium`→`chromium-browser`, unit→XDG autostart,
`paru` AUR) are structurally unreachable by the plan, and a real run's failure
policy varies by call site: 19 side-effect call sites, some guarded with `|| log`,
the rest bare under `set -e`.

**Direction** A step declares its outcome in one vocabulary — fatal, warn,
fallback — and a dry run can be told a named step fails, so the alternative
branch is planned and asserted. Untested branches drop from four to one.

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
