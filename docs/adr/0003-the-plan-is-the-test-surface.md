# The plan is the test surface

Nothing in this repo has run on hardware, so the only executable check is a **plan**: run the **port** with `--dry-run` and inspect what it would have done. CI used to assert on log prose, grepping three substrings out of the human output, which meant a reworded log line failed the build and a changed command did not. The **plan** now emits one tab-separated **plan record** per action — `plan<TAB>exec<TAB>argv…`, `plan<TAB>write<TAB>path`, `plan<TAB>append<TAB>path` — and CI asserts exact argv, so the interface under test is the actions themselves. Log output stays human and is free to change; the record format is not.

**Status**: accepted

**Considered options**

- Assert on prose. Cheap, and it cannot tell a changed argument from a changed sentence.
- Assert by executing the **port** against a container. The real check, but it needs root, a package manager and network on every run, and the failure it catches (a wrong distro command) is one the **adapter** should carry, not the **flow**.

**Consequences**

- The record format is an interface. Changing it is a deliberate act that touches `build.sh` output, CI assertions and `README.md`.
- Only the Debian **port** can be planned on a stock CI runner. The Arch **port** gets there through `OS_RELEASE_FILE` and a stub `pacman` in `tests/fixtures/`, which is a test seam living in production code — the price of covering the second **adapter** at all.
