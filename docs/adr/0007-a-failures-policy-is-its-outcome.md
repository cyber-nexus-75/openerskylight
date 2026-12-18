# A failure's policy is its outcome

`run` and `step_write` knew which policy a failure was under — `fatal`, `warn`,
`fallback` — and dropped it when recording, so the sign-off counted all three as
failures. A run that fell back from `libfuse2` to `libfuse2t64` signed off as
`1 would fail` and exited 0 with a working kiosk; the kiosk unit's supervisor
choice did the same. Twelve of the seventeen policy sites are `warn`, so the same
lie covered the Arch port's camera firmware.

A fail record now reads `fail<TAB>policy<TAB>argv...` and the policy is the
outcome: `fallback` is a **recovery** in a run that went on, `warn` a
**degradation**, `fatal` a **stop**. It is true by construction rather than by
inference: a `fallback` the caller could not recover from becomes a `fatal` failure
at the call site, so a completed run's `fallback` records are exactly the ones an
alternative took over.

## Considered Options

- **Carry the step on every record, and read the outcome from whether the step
  returned success** (dropped). It answers more — including the question the other
  half of this evidence raised, where `--plan-fail curl` stops the run at the first
  of five steps that use curl, because injection matches argv words and has no
  step to name. But it puts a field on every record, which changes every plan line
  and every fragment that asserts one, to answer a question this card does not ask.
  Step identity stays open as its own candidate.
- **Carry the step on fail records only** (dropped). Cheaper, and still names where
  a failure was, but the classification would then need the step's return value —
  which the store cannot see, because it writes the record before the step ends.

## Consequences

The policy word is now part of the record's shape, so a new policy cannot be added
without deciding how the sign-off reads it; `verdict()` owns the status vocabulary
for checks and the policy words are its counterpart for outcomes.

The reader had to change with it. `run_records_of` used to space-join a record's
fields on the way out, which turned every record into one opaque string — the first
attempt at this card classified nothing, because it could not name the field. The
join now happens where prose is printed, so a record stays addressable and the
summary reads `fail` records by their policy.

A dry run shows `would recover` and `would degrade` next to `would fail`, so a
`--plan-fail libfuse2` preview says `0 would fail, 1 would recover` before anything
runs. The four assertions that pinned a fail record now pin its policy too.
