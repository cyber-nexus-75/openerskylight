# Reachability is its own Published script, crossing the same seams

`scripts/enable-ssh.sh` arrived as a hand-written one-run script outside every
seam the repo had drawn: its own `run()` with no policy words and no Plan
records, every host read taken directly, and its own answers to questions the
Flow already asks — divergently. The firewall was the reproduced case: the
script asked whether a firewall is *active*, the Flow's `probe_firewall` asked
only whether the binary is *installed*, recorded `ok`, and planned an allow
that opened nothing. The seventh architecture review (2026-12-18) decided the
shape: **Reachability** is a third **Published script**, built by `build.sh`
from `src/reachability.sh` and the Flow's seam half under its own entry point —
not a step of the **Flow**, and not a hand-written script outside the seams.

## Considered Options

- **A step of the Flow** (dropped). It would put an SSH server and an open
  port 22 on every kiosk install, which contradicts the posture of
  `SECURITY.md`. Reachability is run once by a human, is distro-agnostic — it
  asks the **Machine** seam rather than declaring a **Port** adapter — and is a
  different concern from what the wall displays.
- **Leave it hand-written in `scripts/`** (dropped). It keeps the firewall
  contradiction alive, outside every guard (they grep `src/*.sh`), outside the
  suite's subject ([ADR-0006](0006-the-suite-tests-the-build.md)), and with no
  case able to see it.
- **Full Flow machinery — Check table, Fact store, step table** (dropped). The
  Flow's depth exists for a repeatable bring-up with a many-mode flag matrix; a
  one-run idempotent fixer with five procedural steps does not pay for it. Its
  Plan records, pinned whole in `tests/plans.list`, are the review surface. If
  it ever grows modes, this is the later deepening, not the entry price.

## Consequences

- The module is seam-only: **Machine** questions for every host read,
  `run`/`step_write` with policy words for every side effect, Plan records as
  the review surface, and the same `--dry-run`/`-n` flags as every Published
  script. Moving it into `src/` puts it under the existing guards automatically.
- The firewall question is shared, and the **Machine** seam answers the
  firewall's *state* — none, installed-but-inactive, active — which both the
  Flow's Check and Reachability read. On installed-but-inactive the Check
  records `warn` and the step still plans the allow under the `warn` policy,
  because ufw persists rules added while inactive: the port is not open now,
  and the rule is not lost.
- `AGENT_KEY` is a required environment variable, not a literal in the published
  script. The **Tunnel** keeps `StrictHostKeyChecking=accept-new` (trust on
  first use), and `SECURITY.md` gains a section describing port 22, the agent
  key and that property.
- `GLOSSARY.md` gained **Reachability** and **Tunnel**.
