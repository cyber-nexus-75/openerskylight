# Architecture review, 2026-12-17

The rendered report is
[architecture-review-2026-12-17.html](architecture-review-2026-12-17.html) (open
it in a browser; it needs no network beyond the Tailwind and Mermaid CDNs).

This page is the durable record of the fifth pass: the six candidates, their
evidence, and what is noted for later so it survives the session that found it.
Vocabulary: [`GLOSSARY.md`](../GLOSSARY.md) for the domain, `codebase-design` for
**module**, **interface**, **seam**, **depth**, **adapter**, **leverage**,
**locality**.

The pass scoped itself by commit heat, not by a hunch: `src/flow.sh` (17 of the
last 40 commits), `tests/run.sh` (10), `src/adapter-arch.sh` (7),
`src/adapter-debian.sh` (6), `src/kiosk.sh` (3). The six candidates still open
from the 2026-12-15 pass are **not** repeated here; where a new candidate touches
one, its card says so. [ADR-0001](adr/0001-display-manager-is-the-active-one.md)
to [ADR-0004](adr/0004-the-install-belongs-to-the-account-that-updates-it.md)
are treated as decided.

Every claim below was reproduced by running, not by reading, in a copy of the tree
in `/tmp`: the baseline was `bash tests/run.sh` → **184 passed, 0 failed**.

## Status

| # | Candidate | Strength | State |
|---|---|---|---|
| 1 | The check row's position is its dependency graph | Strong | **landed** |
| 2 | Three of the row's five columns default silently | Strong | **landed** ([ADR-0005](adr/0005-a-check-row-declares-every-column.md)) |
| 3 | The sign-off asks the step table what will happen | Strong | open |
| 4 | A release question is answered from a text blob | Strong | open |
| 5 | The payload has no module | Worth exploring | open |
| 6 | The machine seam's question list has four homes | Worth exploring | open, with one instance fixed |

## Candidates

### 1 — The check row's position is its dependency graph

**Files** `src/flow.sh:202` (`CHECK_ORDER`), `:417` (`require_check_table`),
`:1077` (`probe_payload`), the `surface-repo` and `kiosk-url` rows.

**Problem** Three rows read the `curl` fact another row records, and the only
statement of that edge is a comment — *"a row may only read facts from rows above
it: `curl` is asked before the two Checks that fetch with it"*. `curl` was third
in the list for that reason alone, and the guard proved names in both directions
and no order.

**Evidence** `curl` moved to the end of the list prints one plan saying curl is
installed and that curl is missing:

```
plan	check	warn	payload	not checked (curl missing)
plan	check	ok	curl	curl
```

Suite: `178 passed, 6 failed`, and the failures name `check payload is ok`, never
the order that broke it.

**Landed** Each row declares the facts it records and the facts it reads, and
`require_check_table` proves a read is recorded by a row above it, so the table
can be resorted and still report one machine. The `curl` case now fails at
start-up by name: `CHECK_READS[curl] reads 'payload_url', recorded by no row above
it`.

### 2 — Three of the row's five columns default silently

**Files** `src/flow.sh:243` (`verdict`), `:258` (`check_remedy`), `:269`
(`check_gate`), `:279` (`check_enabled`), `:417` (`require_check_table`), `:844`
(`judge_kiosk_user`).

**Problem** The guard proved `judge_<label>`, `probe_<label>` and the dry-run
policy. The gate defaulted to "asked in every mode", the remedy to `see the
README`, and the verdict was a `printf` string written in thirteen judges and read
in one place.

**Evidence** A row added with a Probe, a judge and a dry policy but no gate and no
remedy passed the guard, was asked in both modes, and told the operator `fix
battery: see the README`. A judge answering `OK` instead of `ok` produced
`plan check OK curl curl` with `Preflight: 3 warning(s), 0 failure(s)` while the
terminal printed `FAIL  curl` — plan and terminal disagreeing about one verdict,
with the suite green. The live instance was `judge_kiosk_user`, which branched on
`step_enabled autologin` and printed a verdict with a "not used" disclaimer beside
the skip line for the same step.

**Landed** See [ADR-0005](adr/0005-a-check-row-declares-every-column.md). One call
writes all six columns, `-` declares an absent one, `verdict()` owns the status
vocabulary, `check_gate()` owns the `-` convention, and `judge_kiosk_user` lost its
gate. `184 → 218` passing cases; the dry-run plan is byte-identical across
eighteen invocations on both Ports except the six `--skip-autologin` runs, whose
one changed line is the ADR-0003 decision.

### 3 — The sign-off asks the step table what will happen

**Files** `src/flow.sh:1428` (`summary`), `src/kiosk.sh:349`
(`install_kiosk_session`, whose `kiosk_write_autologin` records the skip),
`src/flow.sh` (`skip` / `record`).

**Problem** The module's own comment says *"the sign-off is a report, so it derives
from the run"*, and its last line then asks the plan:
`if step_enabled kernel; then … elif step_enabled autologin; then log "Next: reboot
when convenient; the kiosk session starts on its own from the next boot"`. Four
lines above, the same report lists the session it did not configure.

**Evidence** Fixture machine with `usr/share/xsessions` emptied, `--skip-kernel`:

```
[setup-linux.sh]   skipped: the autologin entry: no X11 session found
[setup-linux.sh] Next: reboot when convenient; the kiosk session starts on its own from the next boot
```

No case asserts the two lines together; `case_summary_reads_the_run` asserts the
second one on a machine that *has* a session.

**Direction** Choose the `Next:` line from the record stream the counts already
read: the record that says the entry was not written is the fact the advice needs.

### 4 — A release question is answered from a text blob

**Files** `src/flow.sh:1077` (`probe_payload`), `:802` (`judge_payload`),
`tests/run.sh` (`shape_release`, `shape_release_without_update_metadata`),
[ADR-0004](adr/0004-the-install-belongs-to-the-account-that-updates-it.md).

**Problem** One fetched body answers two questions with two ad-hoc greps —
`grep -oE '"browser_download_url":\s*"[^"]+\.AppImage"' | head -n1 | sed` for the
URL, and `grep -qF -- latest-linux.yml` over the **whole response** for the
metadata. The second asks "does this response mention the file", not "does this
release publish it".

**Evidence** A fixture release that publishes only the AppImage and mentions
`latest-linux.yml` in its body prose reads as self-updating:

```
plan	check	ok	payload	https://example.com/OpenSkyLight-9.9.9.AppImage
```

ADR-0004 exists so that release is reported rather than installed silently, and
here it is reported `ok`. No case covers it because the shape that proves the
warning writes a body with no mention at all — the shaper and the reader share the
assumption.

**Direction** Parse `assets[]` once and answer both questions from it, so the URL
and the metadata verdict cannot disagree, and the fixture can express "publishes
only the AppImage".

### 5 — The payload has no module

**Files** `src/flow.sh` (`INSTALL_DIR`, `payload_dir` at `:1047`,
`install_appimage`), `src/kiosk.sh:20` (`kiosk_exec_line`),
`src/kiosk.sh` (`kiosk_hand_over_payload`), `GLOSSARY.md` (payload, self-update).

**Problem** The self-updating file is a global, a literal name, three Facts and a
chown, named in five places across the two modules that must agree about it.
`install_appimage` writes `"$INSTALL_DIR/openskylight.AppImage"` and
`kiosk_exec_line` prints `'exec %s/openskylight.AppImage --kiosk'`.

**Evidence** The installed file renamed in `install_appimage` only:

```
plan	exec	curl	-fsSL	https://example.com/OpenSkyLight-1.0.0.AppImage	-o	/opt/openskylight/kiosk.bin
    exec /opt/openskylight/openskylight.AppImage --kiosk
```

`184 passed, 0 failed`: the run installs a file the kiosk never executes.

**Direction** One payload module owning the directory, the file name, the
download and the handover. The handover stays in the session step — ADR-0004's
reason (the account does not exist yet in the payload step) still holds.

### 6 — The machine seam's question list has four homes

**Files** `src/flow.sh:110` (`machine`), `:112` (`machine_real`), `:135`
(`machine_fixture`), the comment above them, `.github/workflows/ci.yml` (the
machine guard), `tests/fixtures/machine/`.

**Problem** The guard for the one seam every read crosses was two text patterns,
`'command -v "'` and `'df -Pm "'`, for two of ten questions. Nothing declares
which questions exist, so the adapters each list all ten, the comment lists them a
third time, and the fixture tree is the fourth.

**Evidence** `record_fact curl "$(command -v curl)"` — one unquoted call, straight
past `MACHINE_ROOT` — left the suite at `184 passed, 0 failed`, and the CI step
counted one occurrence of each pattern, because the difference was one character.

**Live instance, found and fixed** While landing candidate 2 the base branch
brought in `kiosk_write_nolock_autostart`, whose first line was
`if ! command -v gsettings >/dev/null 2>&1`. It passed on CI because the runner
ships `gsettings`, and on the fixture it answered "leaving the screen lock alone"
— a fresh install's answer given by the wrong machine. It now asks
`machine command gsettings`, the Arch fixture answers it, and the CI pattern stops
before the argument, which is the change that would have caught it. The first
attempt at that pattern also counted the launcher's *generated* text, where
`command -v chromium` resolves on the target by design
([ADR-0002](adr/0002-a-plan-never-invents-a-value.md)); the guard therefore skips
lines that build shell with `printf`.

**Direction** Declare the questions once, with arity and answer kind, and have
both adapters answer exactly that list — the idiom `require_check_table` and
`require_step_table` already are.

## Top recommendation

**2**, which landed: it was the third application of an idiom this repo had
already proved twice, and the only place where the plan could print a verdict the
terminal contradicted. It pulled 1 behind it, exactly as predicted. **Next: 3.**
It is the smallest of what is left, needs no new machinery — the record stream
already holds the skip — and it removes the last place where a report describes a
run it did not perform.

## Notes for the next pass

- Still open from the 2026-12-15 pass, and still not repeated here: the Fact store
  having no owner and no way to say "absent"; the judge layer reading across the
  seam; display-manager capability discovered by reflection; the two copies of one
  failure policy and the skip that writes no Plan record; the port interface
  being twice the guarded contract; the fixture Machine answering in a different
  shape. That last one now has a fixed instance (candidate 6 above) and no fix for
  its shape.
- The step table has the same disease candidate 2 cured, six columns across seven
  maps, with `require_step_table` proving some of them. It was deliberately left
  alone: `case_step_table_guard` mutates `[kernel]=run_kernel_step ` in the source
  text, so its representation is load-bearing for a test, and landing the idiom
  twice at once would have doubled the plan-diff surface.
- `--verify` and "prove the second run is a no-op" are still the open roadmap
  properties, and both are unreachable while the suite can only reach the flow by
  sourcing the whole published script.
- The suite's interface to the flow is `source setup-linux.sh` (seven cases) plus
  `sed` rewrites of the module text (five more). Speculative as a candidate: the
  flow cannot lose those functions, so the missing piece is a declared interface
  for a run's inputs and its record stream, not a deletion.
- `shellcheck` is still not installed on the development machine, so a local run
  is `bash -n` plus `bash tests/run.sh`; CI remains the only shellcheck pass.
- Plan output is the review surface: any candidate that changes a Plan record
  should be verified by diffing dry-run output on both Ports across the flag
  matrix, not by reading the code. Candidates 3 and 4 both change it.
