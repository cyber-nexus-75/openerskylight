# The Skylight importer is generated; its schema copy is a recorded limitation

`scripts/openskylight-import-skylight` (the one-wall migration tool from a
Skylight/ourskylight.com dump into the wall's database) was hand-written
outside every guard: not emitted by `build.sh`, not in the freshness case, not
parsed by CI, undocumented in the README, and its database path was a literal
that had two other homes (the since-deleted backup scripts, ADR-0011). Its
column lists are a hand copy of the app repo's schema — the deepest
maintainability risk in the file.

The decision, two parts. **Generated, like the health server**
([ADR-0012](0012-the-health-server-is-generated.md)): the source moves to
`src/openskylight-import-skylight.py`; `build.sh`'s `emit_python` (shared with
the health server) generates `scripts/openskylight-import-skylight` with
wall.json's facts inlined as `WALL_*` constants. `wall.json` gains `db_path`
(the importer's `--db`/`OSL_DB_PATH` default reads `WALL_DB_PATH`), the
freshness case covers the artifact, and
`case_the_skylight_importer_is_generated_and_runs` proves a changed `db_path`
reaches the generated file, that it parses, and that a dry run over
`tests/fixtures/skylight-dump.json` plans the fixture's people row. The README
now documents the tool.

**The schema copy stays, recorded as a limitation.** The importer's eleven
table column lists mirror the app repo's `src/main/db/schema.ts`; nothing
verifies them against it. The right fix is a freshness check against the app
repo — the precedent exists in the other direction (the app repo vendors
wall.json and CI diffs it against this repo's main) — but it is a cross-repo
CI dependency, a separate decision from this pass. Until then: the importer is
one-wall and additive-only (it does not share ADR-0011's cross-wall raw-dump
hazard — it writes through INSERTs into the app's own schema, never swaps a
database file), the dry-run fixture pins current behavior, and any app-schema
change must be mirrored here by hand. Routing *cross-wall* sync through this
importer would reopen ADR-0011 and is out of scope.

## Considered Options

- **Generate the column lists from the app repo at build time** (deferred, not
  dropped). It would kill the copy, but makes this repo's build depend on the
  app repo's tree — a cross-repo build dependency neither repo has today. The
  CI freshness check is the lighter version of the same idea.
- **Leave the importer hand-written, add a lint case** (dropped). Same
  reasoning as ADR-0012: a parse check catches syntax, not drift.
- **Move the importer into the app repo** (dropped for now). It is a
  migration tool for walls this repo brings up; the app repo has no scripts/
  directory convention for it. Revisit if the app grows a tools/ home.

## Consequences

- `wall.json` gains `db_path`. **Coordination note:** the app repo vendors
  wall.json and its CI diffs the vendored copy against this repo's *main* —
  when this branch merges, the app repo's vendored wall.json must gain the
  same key in the same timeframe or its CI fails the freshness step.
- The importer's `--db` default and `OSL_DB_PATH` override are unchanged in
  behavior; only the default's source moved (literal → declaration).
- Suite: 530 passed, 0 failed, including the new importer case.
