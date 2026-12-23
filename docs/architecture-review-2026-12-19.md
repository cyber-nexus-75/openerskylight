# Architecture review, 2026-12-19

The rendered report is
[architecture-review-2026-12-19.html](architecture-review-2026-12-19.html) (open it
in a browser; it needs no network beyond the Tailwind and Mermaid CDNs).

This page is the durable record of the seventh pass: the seven candidates, their
evidence, and what is noted for later so it survives the session that found it.
Vocabulary: [`GLOSSARY.md`](../GLOSSARY.md) for the domain, `codebase-design` for
**module**, **interface**, **seam**, **depth**, **adapter**, **leverage**,
**locality**.

The pass scoped itself by commit heat since the sixth review (the same day): the
new `scripts/enable-ssh.sh`, the `src/flow.sh` record and policy changes
(f5a5ff7, 7bba857), `tests/run.sh` and `build.sh`. The sixth review's landed
candidates (1–5) and its still-open candidates (6–9) and notes are **not**
repeated here. [ADR-0001](adr/0001-display-manager-is-the-active-one.md) to
[ADR-0007](adr/0007-a-failures-policy-is-its-outcome.md) were treated as decided.

Method: a fresh-context sub-agent walked the tree read-only (its shell was denied
by the approval policy, so its evidence is code excerpts); every load-bearing
claim was then re-verified in the main session with `grep`/`sed` against the
working tree before the report was rendered.

## Status

| # | Candidate | Strength | State |
|---|---|---|---|
| 1 | enable-ssh.sh re-answers the Flow's questions outside every seam and guard | Strong | **landed** (as ADR-0009 + code) |
| 2 | The failure-policy word is parsed three times; `run`/`step_write` duplicate the dry-run branch | Strong | open |
| 3 | The two Machine adapters are two copies of one case statement; `command` drifted in answer shape | Strong | open |
| 4 | Sourcing a Published script arms an EXIT trap and picks a record filename at read time | Worth exploring | open |
| 5 | The suite discovers its cases by `compgen`; a renamed case silently stops running | Worth exploring | open |
| 6 | Fixture assembly duplicated between `capture`/`in_process`; the Port→script mapping has three homes | Worth exploring | open |
| 7 | build.sh strips the first line of every module without checking what it is | Speculative | open |

## What landed

Candidate 1 was chosen, grilled through three rounds of decisions, and
implemented the same session. The settled design is recorded in
[ADR-0009](adr/0009-reachability-is-its-own-published-script.md); the glossary
gained **Reachability** and **Tunnel**. In brief:

- `src/reachability.sh` is a third **Published script**'s module — seam-only:
  every host read a **Machine** question, every side effect across
  `run`/`step_write` with a policy word, Plan records as the review surface.
  `build.sh` emits it as `enable-ssh.sh` at the repo root under its own entry
  point, `reachability_main`. The hand-written `scripts/enable-ssh.sh` is deleted.
- The firewall question is now one question with one answer: the Machine seam
  answers the firewall's **state** (`none`, `<name>-inactive`, `<name>-active`),
  and both the Flow's Check and Reachability read it. On installed-but-inactive
  the Check records `warn` and the allow is still planned under the `warn`
  policy — because ufw persists rules added while inactive (verified by search;
  the nuance changed the verdict design mid-grill).
- The Machine seam gained six questions (`firewall`, `home`, `addresses`,
  `hostname`, `listening`, `tcp-reachable`, both adapters), and the one-seam
  guard was rewritten from "count == 1" to containment inside the adapter bodies
  — the seam grew, and the old proxy no longer expressed its intent.
- Interface changes: `AGENT_KEY` is a required environment variable (it was a
  committed literal); `--dry-run`/`-n` initially replaced `DRY_RUN=1`;
  `--plan-fail` was added for parity (PR #45 later restored `DRY_RUN=1` as an
  alias after review found that erasing it could turn a preview into a real
  root run); `HUB=` kept; the Tunnel keeps `StrictHostKeyChecking=accept-new`
  (TOFU), now documented in `SECURITY.md`.
- The suite went `239 → 288` cases; `tests/plans.list` gained `ssh-base` and
  `ssh-tunnel` rows pinning whole plans, and the four existing pins re-recorded
  byte-identical.

**Unverified:** the real (non-dry-run) branch of `reachability.sh` was never
executed — the same limitation as the Flow's, which is the sixth review's open
candidate 9.

## Notes for the next pass

- Candidates 2–7 above are open and not designed. Candidate 2 (the triplicated
  policy parse) and candidate 3 (the Machine adapters' duplicated case
  statement, with the `command` arm's answer-shape drift already reproduced)
  are the two Strong ones; 2 is also the natural precondition for extracting
  the seam half of `flow.sh` that ADR-0009's third Published script now shares
  wholesale.
- The sixth review's candidates 6–9 and its notes remain open; candidate 9 (the
  side-effect seam has one adapter) is now also the precondition for executing
  Reachability's real branch in a test.
- **Concurrent hand-written scripts appeared in the working tree during this
  pass** (`scripts/enable-admin.sh`, `enable-health.sh`, `enable-backup.sh`,
  `openskylight-*`, `iso/`) — ops scripts outside the seams, in tension with
  ADR-0009's recorded decision that Reachability is not hand-written outside
  them. Some were committed on main during the pass. Whether that pattern is
  accepted (and ADR-0009 amended) or those scripts should come under the seams
  too is a decision for the next pass — this one flags it and does not relitigate
  it.
- Plan output is the review surface: any candidate that changes a Plan record
  should be verified by diffing dry-run output across the flag matrix and
  re-recording with `bash tests/run.sh --plans`, whose diff is the review.
