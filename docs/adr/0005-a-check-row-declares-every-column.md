# A check row declares every column, and reads only what is above it

A check used to be a key spread over four declarations: `CHECK_ORDER` plus one map
each for the dry-run policy, the gate and the remedy. The guard proved three of
the five columns and the other two defaulted — a row that forgot its gate was
asked in every mode, a row that forgot its remedy printed `see the README` as
operator advice — and a judge printed its own status word, so `OK` reached the
plan as a status and the terminal as `FAIL` with the suite green either way.

A row is now one call, and one call writes every column:

```sh
check_row <label> <dry> <gate> <records> <reads> <remedy>
```

`-` is how a row declares it has none of a column, which is a statement rather
than a default. The Probe and the judge are still named after the label rather
than passed in, because a second spelling of one name is the third list this
table replaced. `verdict()` is the one place a status word is known, and
`check_gate()` the one reader of the `-` convention.

The sixth column is the one that made the order provable. A row may only read a
fact a row above it records, because preflight asks the rows in declaration
order; the edge existed in a comment and in nothing that ran, so moving `curl` to
the end of the table printed one plan saying curl was installed and that curl was
missing. `require_check_table` now proves the dry policy is `local` or `target`,
the gate is a step, every column is present, and no row reads a fact recorded
below it.

## Considered Options

- **Keep the maps and prove the missing columns in the guard** (dropped). It is
  the smaller diff, and it fixes the silent defaults. But coverage stays a fifth
  thing a maintainer must remember when adding a row, and a reviewer cannot see
  from one place what a row is: they read four declarations and reconstruct it.
- **One packed string per row, parsed by an accessor** (dropped). One home per
  row, and no reader churn at all — but every reader then pays a parse, and the
  separators become a second convention to document and to get wrong inside a
  remedy sentence.
- **A row built by a call, with the maps still the storage** (kept). Every reader
  is untouched, coverage is structural because the writer sets all six keys, and
  the declaration site is the row. It costs one top-level call per check at
  source time, which is why `log` and `die` moved above the table: the arity is
  checked there, and under `set -u` a short row would otherwise die as "unbound
  variable" and name no column.

## Consequences

`--skip-autologin` no longer reports a `kiosk-user` verdict: the gate is the row's
column, so the check is not asked at all, which is what
[ADR-0003](0003-a-check-that-is-not-asked-produces-no-verdict.md) already required
of a Probe and the judge was quietly exempt from. The dry-run plan is unchanged
across eighteen invocations on both Ports except that one line.

A judge can no longer declare its own question paused, and it can no longer print
a word the report does not know. `check_remedy` names a check that failed while
declaring no remedy, so a row with `-` in the remedy column is a promise its judge
never fails.

The declaration is only as good as the guard: the columns are proved present, but
what a Probe actually records is still the Probe's business, so a row whose
`records` column drifts from its Probe is a lie the guard cannot see. It is a
smaller lie than a default, and the same class as the one
[ADR-0002](0002-a-plan-never-invents-a-value.md) accepts by checking a plan
against the run.
