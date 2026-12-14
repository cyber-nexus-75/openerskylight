# A plan never prints a value the run would not produce

A dry run is the review surface, and CI asserts on its records, so a record's argv
is exactly what a real run would execute and a skipped step says it was skipped
rather than being planned against a plausible-looking value. Until 2026-12-14 a
dry run that could not resolve a release asset planned a download from
`https://dry-run.invalid/`, which put a record in the plan that the check record
three lines above it contradicted, and gave one Fact two writers.

## Considered Options

- **Placeholder values** (dropped). They kept the download step assertable
  offline, but a plan that describes a run it would not perform is worse than a
  plan that says it cannot describe it.
- **`<unknown>` inside the argv** (dropped). It keeps the step planned but breaks
  the rule that a record's argv is what would run.
- **Deferring to the target** (kept, alongside skipping). Where only the target
  can know a value, the generated command resolves it there: the launcher finds
  the browser with `command -v`, `chown <user>:` resolves the login group, and
  `systemctl --user --machine=<user>@.host` asks systemd for the user's manager
  instead of computing a uid.

## Consequences

A branch whose step needs an unknown value is plannable only when that value is
known: the AppImage download needs a resolved release or `--appimage`, and the
autologin entry needs an active display manager and an X11 session. The suite
reaches the alternatives with `--plan-fail` instead of by inventing inputs.
