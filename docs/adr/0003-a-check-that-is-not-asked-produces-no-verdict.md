# A Check that is not asked produces no verdict

Preflight pauses a question when the step it belongs to is off: browser mode has
no AppImage to check, `--skip-kernel` has no surface kernel to make room for.
Until 2026-12-15 the answer to "what does the plan say about a question that was
not put" was three different things at once — `CHECK_NEEDS` gated the record,
`probe_all` gated one Probe with an inline `if`, and two Probes gated themselves
and recorded a `skipped` Fact that no judge ever reported. A Check whose step was
off printed a prose line, while the Fact behind it either read `skipped`, read
empty, or had been written by a Probe that never ran.

The gate is now one function, `check_enabled`, read once by `probe_all` and once
by `preflight`. A Check the run does not ask is not asked and is not reported,
and its row names the step that was off.

## Considered Options

- **A `skipped` verdict in the record stream** (dropped). It keeps the plan
  complete — every row of the table appears in the output — and it is cheap,
  since `report_check` already has a status vocabulary. But a verdict is a claim
  about the machine, and a skipped one is a claim about the run's own
  configuration wearing the same shape. It also reopens the hole it was meant to
  close: a `skipped` record is `ok`-shaped enough that CI and an operator both
  have to remember which statuses mean "we did not look".
- **Leaving the gate where it was** (dropped). Three readers meant a Check and
  the Probe behind it could disagree: `payload` was asked in browser mode while
  its record was suppressed, which is exactly the quiet inconsistency the table
  exists to prevent.

## Consequences

A judge is only ever given a Fact its Probe recorded, so a judge that renders
nothing is a broken table rather than an unasked question, and `report_check`
stops the run by name instead of printing an empty record. The Fact store no
longer carries a `skipped` state, and a future step that wants to pause a
question does it by naming a step in `CHECK_NEEDS`, not by branching inside its
Probe.
