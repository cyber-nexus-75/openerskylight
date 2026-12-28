# The health server is generated, like every other shipped file

[ADR-0010](0010-the-seam-half-is-its-own-module.md) brought every one-run
script under the build, but the Health endpoint's *server* half —
`scripts/openskylight-health`, the Python program actually installed and run —
stayed hand-written outside it: not emitted by `build.sh`, not in the
freshness case, not parsed by CI at all. It re-declared wall facts as literals
(port 8421, the unit name, the payload path, the ELF magic) that could drift
from `wall.json` — changing `health_port` moved the installer but not the
server it installs — and `src/health.sh` fetched it with no validator while
Admin's identical call passed `bash -n`. The installer half was among the
most-tested code in the repo; the thing it installed was invisible to every
guard.

The decision, mirroring the admin helper's existing pattern
(`emit_helper`): the source moves to `src/health-server.py`, and `build.sh`
gains `emit_health_server`, which generates `scripts/openskylight-health` with
wall.json's facts inlined ahead of it as Python constants (`WALL_*`), via a
`wall_declarations_py` twin of the bash `wall_declarations`. The server's
configuration defaults become the declarations — `WALL_HEALTH_PORT`,
`WALL_UNIT`, `WALL_INSTALL_DIR`/`WALL_PAYLOAD_FILE`, `WALL_COMPANION_PORT`,
`WALL_ELF_MAGIC` — with the `OSL_HEALTH_*` environment overrides preserved
exactly as before. Both install paths in `src/health.sh` (the `HEALTH_SRC`
copy and the raw-URL fetch) now pass `python3 -m py_compile` as the validator,
the way Admin passes `bash -n`. The freshness case covers the artifact, and
`case_the_health_server_follows_wall_json` proves a changed `health_port`
reaches the generated server and that the source carries no literal port.

## Considered Options

- **Leave the server hand-written, add a lint case** (dropped). A parse check
  catches syntax, not drift: the literals would still disagree with wall.json
  silently. Generation removes the second copy, the same reasoning as ADR-0010.
- **Have the server read wall.json at runtime** (dropped). The wall may not
  carry the repo; the generated artifact must be self-contained, like every
  other published file.
- **Emit the declarations as JSON the server parses** (dropped). Python
  constants are simpler, need no parsing, and match how the bash artifacts
  carry the same facts.

## Consequences

- `scripts/openskylight-health` is now a generated artifact; editing it
  directly is overwritten by the next `build.sh`. The freshness case fails on
  a stale copy, as it does for every published script.
- The four pinned health plans each gain one record — the `python3 -m
  py_compile` validation of the staged server — recorded with `RECORD_PLANS=1`
  and reviewed as a one-line diff per plan.
- A wall whose `wall.json` changes health_port gets a server that follows it;
  the env overrides still win when set.
- GLOSSARY's **Health endpoint** entry records that the server is generated
  from `src/health-server.py` with the declarations inlined.
