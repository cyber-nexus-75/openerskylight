# Architecture review, 2026-12-15

The rendered report is [architecture-review-2026-12-15.html](architecture-review-2026-12-15.html)
(open it in a browser; it needs no network beyond the Tailwind and Mermaid CDNs).

This page is the durable record of the fourth pass: the seven candidates, their
evidence, and what is noted for later so it survives the session that found it.
Vocabulary: [`GLOSSARY.md`](../GLOSSARY.md) for the domain, `codebase-design` for
**module**, **interface**, **seam**, **depth**, **adapter**, **leverage**,
**locality**.

The pass scoped itself by commit heat, not by a hunch: `src/flow.sh` (15 of the
last 40 commits), `src/adapter-arch.sh` (8), `tests/run.sh` (7),
`src/adapter-debian.sh` (7), `src/kiosk.sh` (2, all of it recent). All fourteen
candidates of the 2026-12-07, 12-10, 12-13 and 12-14 passes landed, so nothing
here repeats them. [ADR-0001](adr/0001-display-manager-is-the-active-one.md) and
[ADR-0002](adr/0002-a-plan-never-invents-a-value.md) are treated as decided and
are not reopened.

Claims about behaviour below were reproduced by running, not by reading: the
suite was `161 passed, 0 failed` when the pass was made and is `170 passed` after
candidate 2 landed, and the two records quoted in candidate 7 are copies of real
output.

## Status

| # | Candidate | Strength | State |
|---|---|---|---|
| 1 | The Fact store has no owner and cannot say "absent" | Strong | open |
| 2 | One row per preflight question, not a third list | Strong | **landed** (`docs/architecture-review-2026-12-13`) |
| 3 | The judge layer reads across the seam it claims to sit behind | Strong | open |
| 4 | The display-manager capability is discovered by reflection | Strong | open |
| 5 | Two copies of one failure policy, and a skip with no record shape | Strong | open |
| 6 | The port interface is twice the guarded contract | Worth exploring | open |
| 7 | The fixture Machine answers in a different shape | Strong | open |

## Candidates

### 1 — The Fact store has no owner and cannot say "absent"

**Files** `src/flow.sh:62-75` (`record_fact`, `fact`, `require_fact`), `:514`
(`install_first`), `:929` (`probe_payload`), `:1241` (`install_browser`),
`src/adapter-debian.sh:56-57`, `src/adapter-arch.sh:77`, `src/kiosk.sh:155`.

**Problem** `fact()` reads `${FACTS[$1]:-}`, so it cannot tell never-recorded
from recorded-empty, while `probe_payload` deliberately records `payload_url ""`
(flow.sh:932). The one function that encodes "empty means stop" is
`require_fact`, and its only caller is a test (tests/run.sh:435). Production
asks the question at five sites and answers it three ways: `install_appimage`
skips under a dry run and dies otherwise, `kiosk_write_autologin` skips by name,
and every `judge_*` treats empty as a value. The namespace also holds more than
probed **Facts**: `install_first` parks its result there (`fuse_runtime`,
`browser_package` — no check row, no judge) and both adapters write
`mok_enrollment` and `mok_password`. GLOSSARY's one-writer rule is therefore
asserted and unproven, unlike the check and step tables, which prove themselves.

**Direction** Declare the store: one row per Fact holding the question that
answers it, whether empty is a value or a refusal, and which module may write it,
with a `require_fact_table` guard in preflight. Install outcomes leave the
namespace and come back as return values.

### 2 — One row per preflight question, not a third list

**Files** `src/flow.sh:183` (`CHECK_NEEDS`), `:273` (`step_enabled`), `:929` and
`:960` (probes that gate themselves), `:1003` (`probe_all`), `:1020`
(`preflight`), `:337` (`require_check_table`).

**Problem** `preflight` reports by looping `CHECK_LABELS`, but what is actually
asked, and when, is `probe_all`'s eleven hand-written lines — a third list nobody
reconciles with the check table. Whether a Fact is gathered is decided in three
places: a `CHECK_NEEDS` row (which gates the record, not the Probe), the
`if step_enabled kernel` inside `probe_all`, and branches inside the Probes
themselves (`payload_mode_is browser` twice). The disagreement is live: browser
mode still runs `probe_payload` to record `payload skipped` while its check row
is gated off.

**Direction** One row per preflight question — the Probe that answers it, the
gate that decides whether it runs, the Check record it produces, the dry-run
policy and the remedy — with `preflight` looping the rows. The check table
already owns four of those five columns; the missing column is the question.

**Landed** `CHECK_LABELS` became `CHECK_ORDER`, the sibling of `STEP_ORDER`, and
the Probe is derived as `probe_<label>` the way the judge already was, so the
table has one list rather than three; `require_check_table` proves both
directions over Probes; `probe_disk` split into `probe_disk_boot` and
`probe_disk_payload`; and `check_enabled` is now the one gate, read by
`probe_all` and by `preflight`. Two Probes stopped gating themselves, which is
why the `skipped` Fact value and a judge arm that could only be reached by it are
gone — recorded as
[ADR-0003](adr/0003-a-check-that-is-not-asked-produces-no-verdict.md). The plan
output is byte-identical across 40 invocations; the suite grew two cases, one of
which fails against the old gate.

### 3 — The judge layer reads across the seam it claims to sit behind

**Files** `src/flow.sh:680` (`judge_payload`), `:709` (`judge_kiosk_user`),
`:622` (`judge_display_manager`), `:337` (`require_check_table`),
`src/kiosk.sh:139` (`autologin_writers`), `tests/run.sh:445`.

**Problem** The comment on the layer says a judge only reads facts; three of
thirteen read an option global (`APPIMAGE_REPO`), a gate (`step_enabled`), and a
function registry that `build.sh` concatenates *after* the flow
(`autologin_writer_exists`). `require_check_table` proves `judge_<label>` exists
and never that what the judge calls exists — delete both `write_autologin_*`
writers and the record still reads `fail gdm3 is active; this flow writes
autologin for ` with every guard green. `case_judge_is_a_pure_reader` exercises
the three judges that keep the property, so the claim is tested exactly where it
holds.

**Direction** A verdict becomes a function of the facts plus the one capability
answer the display-manager module owns, and the table's guard proves that
closure rather than the name.

### 4 — The display-manager capability is discovered by reflection

**Files** `src/flow.sh:50` (`KNOWN_DISPLAY_MANAGERS`), `:869`
(`probe_display_manager`), `:622` (`judge_display_manager`),
`src/kiosk.sh:114-153` (`write_autologin_*`, `autologin_writers`,
`autologin_writer_exists`, `write_autologin`).

**Problem** The set of managers a machine may run lives in the flow as data; the
set the flow can drive lives in the kiosk module as the names of functions,
recovered by `compgen -A function`, a `sed` prefix and `${1//-/_}`. Two
enumerations of one concept, in two modules, related by naming convention — so
the second cannot be asserted, listed or checked, and the check that reports on
it reads it across the module seam. A machine running `xdm` or `lxdm` is known,
installed and active, and is refused at preflight with `fail display-manager`,
then given no entry. This deepens 2026-12-14 #2: what landed there is a
convention, not the table the candidate asked for.

**Direction** One display-manager module owns both answers together — what the
machine runs and whether this flow can drive it — with the writers as declared
rows. ADR-0001 is honoured: it is still the active manager that is asked for.

### 5 — Two copies of one failure policy, and a skip with no record shape

**Files** `src/flow.sh:445` (`run`), `:485` (`plan_fails`), `:500`
(`install_packages`), `:531` (`step_write`), `:406` (`plan`), `:431` (`skip`),
`:723` (`report_check`), `tests/run.sh:2-4`, `:204`, `:396`.

**Problem** The policy word is re-parsed in three functions and the
dry-run/plan-fail/plan-record/failure rule is written twice — `run` for argv,
`step_write` for stdin. Meanwhile `skip()` and the skipped-check branch write no
Plan record at all, so the plan, the artifact the operator reads and CI diffs,
omits exactly the actions the operator must do by hand. The suite compensates
with 59 prose assertions against 62 record assertions
(`assert_contains "Summary:"`, `"reboot when convenient"`), and file content is
transported inside the record stream by an undocumented four-space indent whose
only decoder is `grep -v '^    '` (tests/run.sh:204).

**Direction** One side-effect module with three payload shapes — argv, stdin
content, declined — behind one policy and one record shape, so a skip is
plannable and assertable like every other action.

### 6 — The port interface is twice the guarded contract

**Files** `src/flow.sh:363` (`require_adapter_contract`),
`src/adapter-debian.sh`, `src/adapter-arch.sh:26-79`,
`.github/workflows/ci.yml:49-55`, `tests/run.sh:252`.

**Problem** The contract proves eleven names exist. The interface a Port must
actually know is about twice that: the adapters call seven flow procedures
(`run`, `install_packages`, `write_file`, `append_file`, `log`, `machine`,
`record_fact`), read two flow globals (`SURFACE_KEY_URL`, `MOK_PACKAGE`), pass an
undeclared enum of policy words, and record an undeclared enum of MOK outcomes
whose only reader is `summary`. A Port recording `mok_enrollment=generated`
passes every guard and silently loses the MOK line. `adapter_refresh_bootloader`
(adapter-arch.sh:60) is a private fourth procedure no guard sees. The Port half
is also barely exercised: `paru`, `pacman-key`, `grub-mkconfig` and
`limine-update` appear in no assertion, and the AUR arm needs `SUDO_USER` and a
fixture `bin/paru` that `shape_arch` never writes, so both conjuncts are false
under the suite forever.

**Direction** Declare the seam as the vocabulary the Flow and a Port share — what
a Port declares, what it may call, and the words it may record — and give the
Port half a fixture Machine able to reach its arms.

### 7 — The fixture Machine answers in a different shape

**Files** `src/flow.sh:106` (`machine_real`), `:129` (`machine_fixture`),
`tests/fixtures/machine/`, `tests/run.sh:266` (`case_dry_run_changes_nothing`),
`.github/workflows/ci.yml:49-55`.

**Problem** `machine` is a real seam with two adapters, and they are not
interchangeable. `command` answers a path on one and a bare name on the other:

```
fixture: plan	check	ok	curl	curl
real:    plan	check	ok	curl	/usr/bin/curl
```

`free-mb` answers by exact match against a two-row `df` file while the real one
resolves any path to its filesystem, so adding `/opt` to a fixture tree — making
it more like the machine it imitates — turns `ok disk-payload 90000 MB free` into
`warn disk-payload could not measure free space`. `users/` and `http/` have no
content at all, so `kiosk-user`, `surface-repo` and `secure-boot` have zero
assertions. And `case_dry_run_changes_nothing` reads the *host* with six
hand-copied path literals, reopening the seam the 2026-12-14 pass closed — it
passes on CI only because the runner lacks those paths.

**Direction** One answer shape per question, honoured by both adapters, with a
fixture complete enough that every question has content — and the
"changed nothing" case asking the fixture Machine.

## Top recommendation

**2.** It is the third application of an idiom this repo has already proved
twice, so the shape is not in doubt; it removes the one place where three
authorities still disagree about what the run knows, which is the only spot where
a silent lie is possible with every guard green; and it is the cheapest to
verify, because the review surface is the plan: both Ports' dry-run output across
the flag matrix is a diff, not an argument. It pulls 1 and 3 behind it — a row
that names its Probe gives each Fact an owner, and a row that names its judge is
the natural place to declare that judge's inputs.

## Notes for the next pass

- The status table in [architecture-review-2026-12-13.md](architecture-review-2026-12-13.md)
  is still stale: it marks candidates 4, 5 and 6 open, and they landed in `#22`
  under a second numbering. The 2026-12-14 page records the same thing.
- `shellcheck` is still not installed on the development machine, so a local run
  is `bash -n` plus `bash tests/run.sh`; CI remains the only shellcheck pass.
- Plan output is the review surface: any candidate that changes a Plan record
  should be verified by diffing dry-run output on both Ports across the flag
  matrix, not by reading the code. Candidates 2 and 5 both change it.
- Still open from earlier passes and still outside these seven: the summary's
  "prove the second run is a no-op" property, and `--verify`. Candidate 7 makes
  both reachable, since neither can be asserted against the host.
