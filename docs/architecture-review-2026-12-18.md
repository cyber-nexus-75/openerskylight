# Architecture review, 2026-12-18

The rendered report is
[architecture-review-2026-12-18.html](architecture-review-2026-12-18.html) (open it
in a browser; it needs no network beyond the Tailwind and Mermaid CDNs).

This page is the durable record of the sixth pass: the nine candidates, their
evidence, and what is noted for later so it survives the session that found it.
Vocabulary: [`GLOSSARY.md`](../GLOSSARY.md) for the domain, `codebase-design` for
**module**, **interface**, **seam**, **depth**, **adapter**, **leverage**,
**locality**.

The pass scoped itself by commit heat, not by a hunch: `src/flow.sh` (18 of the
last 40 commits), `tests/run.sh` (13), `src/adapter-arch.sh` (7),
`src/adapter-debian.sh` (5), `src/kiosk.sh` (4). The still-open candidates of the
2026-12-15 and 2026-12-17 passes are **not** repeated here; where a candidate
touches one, its card says so. [ADR-0001](adr/0001-display-manager-is-the-active-one.md)
to [ADR-0005](adr/0005-a-check-row-declares-every-column.md) are treated as
decided.

Every claim below was reproduced by running, not by reading, in a copy of the tree
in `/tmp`: the baseline was `bash tests/run.sh` → **218 passed, 0 failed**.

## Status

| # | Candidate | Strength | State |
|---|---|---|---|
| 1 | The record loses the one write that matters | Strong | **landed** |
| 2 | A failure the run recovered from is reported as a failure | Strong | **landed** |
| 3 | The suite tests a built artifact, and no case says so | Strong | **landed** |
| 4 | A content assertion cannot say which file it means | Strong | **landed** |
| 5 | Nothing asserts a plan, only fragments of one | Strong | **landed** |
| 6 | Sixteen refusals, and no case asks the flow to refuse | Worth exploring | open |
| 7 | Existence is not readiness: the kiosk account | Worth exploring | open |
| 8 | The package index is owned by the kernel step | Worth exploring | open |
| 9 | The side-effect seam has one adapter: the plan | Worth exploring | open |

Candidates 1–5 were chosen for the design tree; 3 landed first because 1, 2 and 6
all land in `src/`, so without it they would be verified against the previous
commit. 6–9 are noted below and not designed. The suite went `218 → 223` with 3 and
`223 → 231` with 1 and `231 → 239` with 2, the extra assertions being the four
invocations that compare a plan with the record it was printed from, and the three
outcomes the sign-off now reports. 4 did not change the count; 5 added the eight
that pin four whole plans.

## Candidates

### 1 — The record loses the one write that matters — landed

**Files** `src/kiosk.sh:64-73` (the pipeline is `:71`), `src/flow.sh:651-693`
(`step_write`), `:524` (`record`), `:526-534` (`plan`), `:1428-1437` (`summary`).

**Problem** `write_file` keeps half its interface in another process: it consumes
the content on **stdin** and appends to the run's memory with `record`, so a
caller that reaches it through a pipe records into a subshell's discarded copy of
`RUN_RECORD` while the plan print survives, because stdout is inherited. Nine call
sites write through the seam and exactly one pipes into it — `kiosk_write_launcher`
— and the record it loses is `/usr/local/bin/openskylight-kiosk`, the file both the
systemd unit and the autostart entry execute.

**Evidence** One dry run, two views of it:

```
plan write lines                              → 4
${RUN_RECORD[@]} | grep '^write'              → 3   (the launcher is missing)
shopt -s lastpipe; …                          → 4
```

The suite stays green at `218 passed, 0 failed`: every plan-asserting case is a dry
run, so it reads the print, and the only summary assertion is
`assert_contains "Summary:"`, not the count.

**Landed** The record is a file, and its name is decided once when the module is
read, so a subshell, a pipeline element and a command substitution all append to
one stream: where a caller runs is no longer something a caller has to know. The
line is the plan record without its `plan` prefix, so the plan a dry run prints is
the record rather than a second rendering of it, and a case compares the two for
four invocations. Two things are visible in a dry run: the launcher write now
counts in the sign-off (`24 → 25 planned`), and a declined step prints, because a
skip is an act like any other and a plan that omits what it would decline is not
reviewable. Nothing else in the output moved.

The proof that the store was the right layer: a mutation that drops every `write`
record makes the four comparisons fail at `37 printed, 33 kept`, and
`( write_file … )` — a record opened for the first time inside a subshell — lands
in the same file as the rest of the run, which the per-process version could not
do.

### 2 — A failure the run recovered from is reported as a failure — landed

**Files** `src/flow.sh:565-601` (`run`), `:634-644` (`install_first`),
`:1428-1437` (`summary`), `src/kiosk.sh:130-134` (two `run fallback`).

**Problem** The seam has three policy words — `fatal`, `warn`, `fallback` — and two
record kinds. `fallback` means "the caller has an alternative", yet its failure is
recorded with the same kind as a step the run could not do, and the sign-off counts
that kind. Both live `fallback` sites therefore report a failure for a run that
succeeded by design. The same blindness reaches verification: a record carries
argv, not a step, so the only way to fail a step is to match a word that two steps
may share.

**Evidence** A recovered package preference, and the sign-off calling it a failure:

```
$ … --dry-run --plan-fail libfuse2
[+] FUSE 2 runtime: libfuse2t64
[+] Summary: 29 planned, 1 would fail, 1 skipped      (exit 0)
```

**Landed** ([ADR-0007](adr/0007-a-failures-policy-is-its-outcome.md)) A failure carries the policy that produced it — `fail<TAB>policy<TAB>argv` —
and the policy is the outcome: `fallback` is a recovery, `warn` a degradation,
`fatal` a stop. The sign-off counts all three and lists each by the argv it failed
on, so a run that fell back to `libfuse2t64` signs off `0 would fail, 1 would
recover` instead of `1 would fail`. `run` and `step_write` write the same word, so a
write and an exec cannot disagree. `run_records_of` stopped space-joining its
fields: a reader that joins on the way out turns every record into one opaque
string, and the policy is a field.

Injection by step — `--plan-fail curl` stops the run at the first of five steps
that use curl — is the other half of the evidence and is **not** landed: it needs
step identity on every record, which changes every plan line. Noted below.

### 3 — The suite tests a built artifact, and no case says so — landed

**Files** `build.sh`, `tests/run.sh` (`capture`, the nine rebuild cases),
`.github/workflows/ci.yml`.

**Problem** One suite had two subjects. Nine cases built from `src/`; the rest ran
the committed script, so "green" did not say which file it proved, and the only
statement that the Published scripts equal `src/` was a `git diff` in CI that no
local command ran.

**Evidence** One `sed` on `src/adapter-debian.sh`, one `build.sh` apart:

```
$ bash tests/run.sh                  → 218 passed, 0 failed
$ bash build.sh && bash tests/run.sh → 217 passed, 1 failed
```

**Landed** ([ADR-0006](adr/0006-the-suite-tests-the-build.md)) `build.sh` takes `--tree <dir>` (build a copy a case has broken) and
`--out <dir>` (write elsewhere, leaving the tree alone); the suite builds once per
run and every case runs that build, so an edit to `src/` reaches all of them. One
case checks the committed Published scripts are that same build, which replaces the
CI freshness step; the three CI greps — no `eval` in the seam, release text read
not sourced, one machine seam — became cases, so `ci.yml`'s lint job keeps only
shellcheck, `bash -n` and the two `-h` runs. `218 → 223` assertions.
[`GLOSSARY.md`](../GLOSSARY.md) gained **Published script**, and "artifact" is gone
from the repo's own prose.

### 4 — A content assertion cannot say which file it means — landed

**Files** `tests/run.sh:38` (`capture` merges `2>&1`), `:200-209`
(`assert_contains`), `src/flow.sh:672` (`sed 's/^/    /'` inlines every written
file into the same stream), `src/kiosk.sh:104-125`.

**Problem** `$out` is one merged string: log prose, `plan` records and the content
of every file the run would write. `assert_contains` is a `grep -F` over that
string, so it cannot express "the unit's content says this", and where the same
words occur twice it is satisfied by whichever copy survives.

**Evidence** Delete the unit's `ExecStartPre` line, rebuild:

```
218 passed, 0 failed       ← 'show-environment' matched the launcher, three lines away
```

**Landed** `written_content <verb> <path>` slices the stream from a write record
to the first line that is not its content, and `assert_written` /
`assert_not_written` replace `assert_contains` / `assert_lacks` for the eighteen
assertions that were about a file. Every content assertion now names its file, and
the files themselves are named once (`$KIOSK_UNIT`, `$KIOSK_LAUNCHER`, `$GDM_CONF`,
…). The proof is the case that slipped: deleting the unit's `ExecStartPre` line
used to leave the suite green, because `show-environment` matched the launcher
three lines below; it now fails.

The migration also found a defect in the assertion layer. `printf … | grep -q`
under `set -o pipefail` reports the writer's SIGPIPE as the pipeline's status, so
a large plan could fail an assertion with nothing missing — which is the most
likely explanation for a single unexplained failure seen during this pass.
Assertions are pure now (`has` is a `case` match), so a failure means the thing is
missing.

### 5 — Nothing asserts a plan, only fragments of one — landed

**Files** `tests/run.sh:143` (`records`), `:152-176` (the fragment vocabulary),
`:212-222` (`assert_checks_before_actions`, the only whole-plan case),
`src/flow.sh:526-536`.

**Problem** The glossary says the plan is the review surface, but every assertion
names a fragment of one record. Nothing asserts that a plan *is* this set of records
in this order, so a new side effect anywhere is unobservable, and the reviews' own
procedure — "diff dry-run output on both Ports across the flag matrix" — is a human
step that no command performs.

**Evidence** Two whole side effects added to `install_browser`:

```
218 passed, 0 failed
plan exec chmod 777 /etc/shadow      ← plan grew 36 → 38 records, suite unmoved
```

**Landed** `tests/plans.list` names the invocations whose whole plan is pinned —
both Ports in kiosk-url mode, the Debian Port in appimage mode, and a run that
declines three steps — and `tests/fixtures/plans/<name>.plan` holds the records,
not the written content (candidate 4 pins that per file, and content in a fixture
would be a 200-line churn per invocation). One case re-runs each row and compares;
`bash tests/run.sh --plans` re-records and prints what changed, so regenerating a
fixture is a decision with a diff. The matrix is data rather than a second list in
the suite, so the checker and the recorder cannot disagree about what runs.

The review's own procedure — "diff dry-run output across the flag matrix" — is now
a command. Adding `run chmod 777 /etc/shadow` to `install_browser` fails three of
the four fixtures with the added line and its number; before, it cost nothing.
`239 → 247` assertions.

### 6 — Sixteen refusals, and no case asks the flow to refuse

**Files** `src/flow.sh:1209-1294` (`parse_args`, sixteen `die` arms),
`:1296-1302`, `tests/run.sh:191-197` (`assert_died`), `:35-47`.

**Problem** The run's one input interface has sixteen ways to refuse and the suite
exercises none: every `capture` passes a valid invocation, and all eleven
`assert_died` sites name a table guard.

**Evidence** Delete the `--kiosk-user` refusal, rebuild, suite green — and the plan
now carries `kiosk;id` into `useradd` and `chown` as root:

```
plan exec useradd -m -s /bin/bash kiosk;id
plan exec chown -R kiosk;id: /home/kiosk;id/.config
```

**Direction** A home for invocation-level cases, so a refusal is proved behaviour.
Needs the subject of candidate 3 to be stated first, which it now is.

### 7 — Existence is not readiness: the kiosk account

**Files** `src/flow.sh:1141-1147` (`probe_kiosk_user`), `:844-849`
(`judge_kiosk_user`), `src/kiosk.sh:30-37` (`kiosk_ensure_user`), `:102,125,140,148,325`
(the home).

**Problem** The run asks one boolean about the account and treats "exists" as
"usable": the device groups are added only on the branch that *creates* the
account, while the check record says `ok kiosk-user` and the sign-off reports
nothing. The account's home is composed as `/home/$KIOSK_USER` in five places, and
no question on the seam can answer where it actually is.

**Evidence** Fixture machine with the account present:

```
plan check ok kiosk-user kiosk (existing account)
plan exec mkdir -p /home/kiosk/.config/systemd/user
       ← no usermod -aG video,audio,input: no touch screen on a Surface
```

**Direction** Deepen the question from existence to readiness — home and groups
included — owned by the kiosk module.

### 8 — The package index is owned by the kernel step

**Files** `src/adapter-debian.sh:25-39`, `src/adapter-arch.sh:46-60`,
`src/flow.sh:305-346` (the step table), `:1349-1407`.

**Problem** Both Ports refresh the package index inside a procedure named for the
kernel — Debian twice in `adapter_add_surface_repo`, Arch through a full system
upgrade in `adapter_install_surface_kernel`. No row, check or contract line
mentions it, so "the index is current" holds only because the kernel step happens
to be first and enabled.

**Evidence** `--skip-kernel`, whose usage text is "for an already-converted
machine":

```
apt-get update records: 0      (and one apt-get install follows)
pacman -Syu records:    0
```

**Direction** One owner and one record for the Port's package state, so the
invariant is declared once and a system upgrade is a decision rather than a
passenger of the kernel install.

### 9 — The side-effect seam has one adapter: the plan

**Files** `src/flow.sh:110-165` (the machine seam, two adapters), `:565-604`,
`:651-693`, `:1296-1302`, `tests/run.sh:646,673`.

**Problem** `MACHINE_ROOT` bounds every read, but writes take absolute paths and
`require_root` refuses before the first step, so the half of `run`/`step_write`
behind `DRY_RUN=0` is unreachable: 218 assertions described the planning half of
one module.

**Evidence** Preflight passes against the fixture machine and the run stops at the
door with `ERROR: run with sudo`; the only two `DRY_RUN=0` cases reach a path that
cannot exist.

**Direction** Give the side-effect seam the adapter the machine seam already has —
a destination root and a policy — so a real run is testable.

## Top recommendation

**3**, which landed, for the reason it was picked: every other candidate lands in
`src/`, and until the suite's subject was the build, landing any of them meant
proving it against the previous commit. **All of 1–5 have landed.** What is left is 6–9, and the first of those worth
taking is **9** — the side-effect seam has one adapter, so a real run is
unreachable — because it is the last thing standing between the suite and the
roadmap's "a second run is a no-op", which now has a record stream to compare.

## Notes for the next pass

- Candidates 6, 7, 8, 9 are noted above and not designed. 7 and 9 are the two that
  change what a run *does* (the touch screen groups, the real side-effect branch);
  9 is also the precondition for the roadmap's "a second run is a no-op", which
  cannot be asserted while the real branch is unreachable — and that check now has
  a record stream that survives the process that writes it.
- The run record is one stream per run rather than one per process, which is what
  makes `( … )` and a pipeline element safe. A second run's record is a different
  file: nothing yet compares two runs, which is what "a no-op" would need.
- Injection by step, the other half of candidate 2's evidence: `--plan-fail` matches
  argv words, so `curl` stops the run at the first of five steps that use it and no
  test can fail the fifth. It wants step identity on every record.
- The `STEP_MODE` words (`appimage` / `browser`) are proved against nothing and are
  spelled again in `payload_mode`: a rename there installs no payload and signs off
  `0 would fail`. That is the open step-table / reflection family, not a new card.
- Three remedy strings (`distro`, `surface-repo`, `kiosk-url`) can never print,
  because their judges only answer `ok` / `warn`. That extends ADR-0005's one-way
  promise rather than opening a seam.
- `detect_distro()` is now a body of one log line whose name claims work
  `probe_distro` did: a name to fix, not a module to deepen.
- `--verify` remains the open roadmap property. It is reachable now in a way it was
  not before: a case can build a tree, run it, and read the record stream.
- `shellcheck` is still not installed on the development machine, so a local run is
  `bash -n` plus `bash tests/run.sh`; CI remains the only shellcheck pass.
- Plan output is the review surface: any candidate that changes a Plan record
  should be verified by diffing dry-run output on both Ports across the flag
  matrix, not by reading the code. Candidates 1 and 2 both change it.
