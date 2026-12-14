# Architecture review, 2026-12-14

The rendered report is [architecture-review-2026-12-14.html](architecture-review-2026-12-14.html)
(open it in a browser; it needs no network beyond the Tailwind and Mermaid CDNs).

This page is the durable record of the third pass: what is being explored now,
and what is noted for later so it survives the session that found it.
Vocabulary: [`GLOSSARY.md`](../GLOSSARY.md) for the domain, `codebase-design` for
**module**, **interface**, **seam**, **depth**, **adapter**, **leverage**,
**locality**.

The pass scoped itself to the areas that have changed: the Kiosk session, the
side-effect seam, the Probe layer, and the suite. All six candidates from
2026-12-13 landed (`#18`, `#19`, `#20`, `#22`), so nothing here repeats them.

## Status

| # | Candidate | Strength | State |
|---|---|---|---|
| 1 | The Kiosk session has no module | Strong | **landed** (`vibe/kiosk-session`) |
| 2 | The display manager is a name, not a decision | Strong | **landed** (`vibe/kiosk-session`) |
| 3 | The plan invents values the run would not produce | Strong | **landed** (`vibe/kiosk-session`) |
| 4 | Seven side effects live outside the side-effect seam | Strong | **landed** |
| 5 | `. /etc/os-release` is machine text in the Flow's namespace | Strong | **landed** |
| 6 | The sign-off is the only report that reads nothing | Strong | **landed** |
| 7 | The check got a table; the step it gates did not | Worth exploring | **landed** |
| 8 | Two Probes have a fixture seam; ten do not | Worth exploring | **landed** |

## Landed in this branch

### 2 — The display manager is a name, not a decision

**Files** `src/flow.sh` (`KNOWN_DISPLAY_MANAGERS`, `AUTOLOGIN_WRITERS`,
`require_adapter_contract`, `judge_display_manager`, `probe_display_manager`,
`kiosk_display_manager`, `write_autologin`), both adapters.

**Problem** One Fact named `display_manager` is answered by "highest-preference
installed manager", judged as "the manager this machine runs", and re-tested
against one declaration in five places. A Debian machine running SDDM is refused
at preflight (`sddm found; this port configures lightdm`) although
`write_autologin` has an sddm writer; an Arch machine with both installed but
LightDM active is told `ok sddm` and gets a file the running manager never reads.
Both fail silently with every check record green.

**Direction** One module that reads what is installed and what is active, holds
the writers as a table keyed by manager, and answers which entry to write or
that this machine runs one the Flow cannot drive. It is also the first slice of
candidate 1: the Kiosk session needs one display-manager decision as an input.

**Landed** `probe_display_manager` reads the `display-manager.service` symlink
(a masked manager is not one) and records the installed managers beside it;
`judge_display_manager` asks the writer functions, so a manager this flow can
write is never refused. `ADAPTER_AUTOLOGIN_MANAGERS` is gone — the contract is
eleven members — and with it five membership tests and the invented-manager
branch.

### 1 — The Kiosk session has no module

**Files** `src/flow.sh` (`configure_kiosk`, `install_kiosk_unit`,
`write_autologin`, `kiosk_display_manager`), both adapters.

**Problem** The Kiosk session is five heredocs in four formats across three
modules, joined by a repeated path literal and by statement order. The systemd
unit has no `DISPLAY` or `XAUTHORITY` while `Restart=always` and
`RestartSec=3` turn a missing X connection into a three-second loop — and
`configure_kiosk` logs "supervised by systemd user unit" either way. The XDG
autostart fallback is launched by the running session and inherits the
environment by construction, so the fallback is better provisioned than the
default.

**Direction** One module: given the kiosk user, the session name, the display
manager and the payload argv, it emits the launcher, the supervisor and the
autologin entry, and owns the launcher path and the X environment.

**Landed** `src/kiosk.sh`, concatenated last by `build.sh`, with
`install_kiosk_session` as its interface. The unit names `DISPLAY=:0` and
`XAUTHORITY`; the enable step uses `systemctl --user --machine=<user>@.host`, so
no uid is invented and no `XDG_RUNTIME_DIR` is built by hand; `chown <user>:`
leaves the group to the target. `build.sh` now appends the entry point, since
the last module has to be defined before `main` runs.

### 3 — The plan invents values the run would not produce

**Files** `src/flow.sh` (`resolve_payload_url`, `install_browser`,
`install_kiosk_unit`, `kiosk_display_manager`, `configure_kiosk`).

**Problem** `configure_kiosk` writes the rule down — *never invent a session
name* — and enforces it for the session only, while the display manager, the
browser binary, the group, the uid and the payload URL are invented. One plan
prints three consecutive records that cannot all be true:

```
plan  check   ok     x11-session       xfce
plan  check   warn   display-manager   no display manager found (dry-run: …)
plan  write   /etc/lightdm/lightdm.conf.d/70-openskylight-kiosk.conf
```

`CHECK_DRY` governs verdicts and has nothing to say about values, so each site
decides for itself and two decide oppositely.

**Direction** Extend the dry-run policy from verdicts to values, and hold the
one-writer rule the Fact store claims.

**Landed** A step with no value is skipped by name (`skip install_appimage: no
.AppImage asset resolved`), `payload_url` has one writer again, the launcher
resolves the browser at start time, and `resolve_payload_url` is gone. The plan
no longer contains a record the check above it contradicts.

## Landed after this page

All five landed on one branch, one commit each, each verified by the suite and by
a dry-run diff of both ports: **4** as `step_write`, the same seam `run` is, for
the shape that carries content on stdin; **5** as `os_release_value`, which reads
the file's content and never sources it, with CI now guarding that; **7** as
`STEP_ORDER` and its rows, with `require_step_table` proving them before preflight;
**6** as one run record behind `summary`, which is why the MOK skip line prints
under `--skip-kernel`; and **8** as `machine`, with `machine_real` and
`machine_fixture` answering the same questions and the suite assembling a fixture
machine under `tests/fixtures/machine`. The HTML deck above is the report as it
stood on the day and is not regenerated here.

## As found

### 4 — Seven side effects live outside the side-effect seam

**Files** `src/flow.sh` (`run`, `write_file`, `append_file`), call sites
`1012`, `1048`, `1059`, `1102`, `1114`, `src/adapter-debian.sh:37`,
`src/adapter-arch.sh:34`.

**Problem** `run` documents itself as the seam every step crosses, and 44 of 51
side effects do. The seven writes cross nothing: no failure policy, unreachable
by `--plan-fail`, and a real failure is a raw redirect error that names a line
in the *generated* file (`setup-linux.sh: line 398: …`) with no
`[setup-linux.sh] ERROR:` prefix.

**Direction** One seam for both shapes — the module that performs a step also
writes a file — so policy, Plan record, `--plan-fail` and the error mode are one
vocabulary. Deletion test says it earns its keep: inlining re-derives the
dry-run branch and the content indent at seven sites.

### 5 — `. /etc/os-release` is machine text running in the Flow's namespace

**Files** `src/flow.sh:561-581` (`probe_distro`), `.github/workflows/ci.yml:33-38`.

**Problem** The Flow's rule is that a seam takes argv and never a string to
`eval`, and CI greps for `eval` to enforce it — while the only Probe that
executes machine-supplied code is a `. ` of a file whose contents come from the
machine, after `parse_args` has already validated the globals it can rebind
(`KIOSK_USER`, `KIOSK_URL`, `DRY_RUN`, the `WITH_*` flags). It also answers two
Facts, and a failing line in the file aborts preflight with no message naming
the file or the check.

**Direction** A parser, not a source: the module returns the values the check
needs, so the file is data, a bad file becomes a `warn` record, and a fixture
can express a computed `ID`.

### 6 — The sign-off is the only report that reads nothing

**Files** `src/flow.sh:1175-1176`, the skip branches at `1150-1158`, `1168`,
`1173`.

**Problem** Every other report derives from knowledge: `preflight` counts,
`report_check` derives each record from a judge, `main` logs a named skip per
`--skip-*`. The last two lines are unconditional, so a `--skip-kernel` run ends
by telling the operator to reboot to activate the kernel it just declined to
install, and then to verify a string that will not be there. Under
`--skip-kernel --skip-mok` the MOK skip line never prints at all: it is nested
inside the kernel branch.

**Direction** One summary module that reads the run's own record stream: what
changed, what was skipped, what to do next, and the MOK password where there is
one. This is the 2026-12-10 summary candidate, still unimplemented.

### 7 — The check got a table; the step it gates did not

**Files** `src/flow.sh` (`WITH_*` defaults, `step_enabled`, the four check
tables, `probe_all`, `usage`, `parse_args`, `main`), `build.sh`,
`.github/workflows/ci.yml`, `tests/run.sh`, `README.md`.

**Problem** Adding one gated step is six regions of one 1183-line file plus two
generated scripts plus the suite plus the README. The flag's spelling, default,
gate, check rows and skip line have no single home, and "does this step run" is
answered twice — a `CHECK_NEEDS` row and an `if` inside `probe_all` — with
nothing reconciling them, so a disagreement produces a Check record about a Fact
nothing asked for.

**Direction** One row per step, in the shape the check table already has, read
by every module that needs it.

### 8 — Two Probes have a fixture seam; ten do not

**Files** `src/flow.sh` (`OS_RELEASE_FILE`, `XSESSIONS_DIR`, the probes),
`tests/run.sh`, `tests/fixtures/`.

**Problem** The machine is read through six uncoordinated seams: two named
overrides, `PATH`, absolute paths (`/sys/firmware/efi/efivars`,
`/etc/pacman.conf`), real `df`/`id`, and the network. Fixtures exist for
`pacman` and `gdm3` and nothing else, and the writes have no seam at all, so
the four config formats with the most ways to be wrong are reachable only by a
root run. `case_arch_port` passes only because the CI runner has no
`[linux-surface]` block in `/etc/pacman.conf`.

**Direction** One machine module the Probes ask for a Fact, with the two
adapters that already exist: the real machine, and a fixture machine the suite
assembles in one place.

## Recorded last pass, re-verified this pass

| Finding | Verdict |
|---|---|
| `disk-boot` measures the root filesystem when `/boot` is not separate | weaker than recorded: the number is right for the question, the record's narrative is not |
| `require_root` runs after the Probes | still real: a non-root run probes, reports, then dies |
| Probe ordering matters for the `curl` Fact | still real, latent: only `probe_all`'s statement order makes it valid |
| a dry run makes up to three outbound requests | corrected: two — the payload and kiosk-URL Probes are mutually exclusive by mode |
| the sign-off lies under `--skip-*` | still real: candidate 6 |
| `usage` advertises an unreachable default repo | still real, worse: the bare `sudo ./setup-linux.sh` the README leads with dies at `parse_args` |
| `probe_distro` sources its input | still real: candidate 5 |

## Also noted, not carded

- The Plan record's kind vocabulary has no owner: `plan` validates the format,
  and the only enumeration of kinds is a regex in `tests/run.sh:110`. Add a kind
  and `assert_checks_before_actions` silently stops covering it. File content is
  not a record at all, which is why sddm's config is planned but never asserted.
- `ADAPTER_SURFACE_PACKAGES` is contract-checked and never read by the Flow;
  `MOK_PACKAGE` is read by the Flow and owned by nobody.
- The adapter is concatenated before the Flow, so its top-level assignments run
  before `set -euo pipefail`.
- `install_first` reports failure as a bare `return 1`; its two callers answer
  differently.
- `install_browser_kiosk` and `detect_distro` are pass-throughs;
  `judge_kiosk_user` is the only judge that reads a mode instead of the store;
  `run`'s `--` guard has zero call sites.
- Two load-bearing rules lived in comments — *never invent a session name* and
  *one writer per Fact* — and are now recorded as
  [ADR-0001](adr/0001-display-manager-is-the-active-one.md) and
  [ADR-0002](adr/0002-a-plan-never-invents-a-value.md), so a later review does not
  re-suggest the opposite.

## Notes for the next pass

- The status table in [architecture-review-2026-12-13.md](architecture-review-2026-12-13.md)
  is stale: it marks candidates 4, 5 and 6 open, and they landed in `#22` under
  a second numbering.
- `shellcheck` is not installed on the development machine, so a local run is
  `bash -n` plus `bash tests/run.sh`; CI is the only shellcheck pass.
- Plan output is the review surface: any candidate that changes a Plan record
  should be verified by diffing dry-run output on both ports across the flag
  matrix, not by reading the code.
