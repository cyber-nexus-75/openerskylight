# The suite's subject is two builds: the artifact and the test build

[ADR-0006](0006-the-suite-tests-the-build.md) made the suite's subject the
build, so an edit to `src/` reaches every case. It left one hole: the build it
made was the artifact a user downloads, and that artifact carried the fixture
machine adapter — `machine_fixture` sat in `src/flow.sh`, so every published
script could answer the **Machine**'s questions from `MACHINE_ROOT`. The comment
said "the suite is its only caller"; nothing enforced it. A root run on the wall
that inherited `MACHINE_ROOT` would have read a fixture machine while its side
effects landed on the real one, every check record `ok`.

The subject is now two builds. `build.sh --fixtures` emits
`src/machine-fixture.sh` into the **Published scripts** between markers; the
plain build — what a user downloads — never carries the fixture adapter.
`require_machine_adapter` proves the adapter name at start-up with the same
`declare -F` idiom the port's contract uses, so a build that does not carry an
adapter refuses its name, listing what it does carry. The suite builds both:
cases that ask the Machine run the test build; cases that never ask it (the fact
store, the judges, the run and write policies, the summary) run the plain build,
so the artifact a user downloads is executed, not only diffed. One case strips
the marked block from the test build and compares the bytes with the plain
build, so the two differ by the fixture adapter and nothing else; CI runs the
suite, so that check runs on every push.

## Considered Options

- **Keep the fixture adapter in the published script and guard `MACHINE_ROOT`**
  (dropped). A guard on the variable rather than the adapter still ships the
  fixture code to every wall, and a guard is only as strong as its call sites;
  not carrying the adapter is stronger than refusing to use it.
- **Run every case against the test build** (dropped). Simpler, but then the
  artifact a user downloads is never executed — only diffed — which is the
  virtue the rejected option in ADR-0006 wanted and this ADR keeps for the
  cases that can run it.

## Consequences

`build.sh` grew `--fixtures`, and the tree contract is `src/` (including
`src/machine-fixture.sh`) plus `wall.json`. The machine seam's dispatch is
guarded at start-up, so an unknown adapter — bogus, or fixture in a plain
build — is named together with what the build carries, instead of failing at
the first Probe with "command not found". ADR-0006's freshness case is
unchanged: it compares the committed scripts with the plain build, which is
still the artifact that gets committed. The glossary gained **Test build**.
