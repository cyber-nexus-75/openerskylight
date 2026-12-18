# The suite's subject is the build, and a stale Published script is a case

`tests/run.sh` used to prove two different things depending on the case: nine cases
copied `src/`, mutated it and built it, and the other thirty-five ran the committed
`setup-linux.sh`. So a `sed` on `src/adapter-debian.sh` left the suite at
`218 passed, 0 failed`, because those thirty-five were testing the previous commit,
and the only statement that the Published scripts equal `src/` was a `git diff`
inside CI that no local command ran.

The subject is now the build. The suite builds `src/` once per run into a temporary
directory and every case runs that build, so an edit to `src/` reaches all of them
whether or not anybody remembered to run `build.sh`. One case compares the two
committed Published scripts with that same build, so a stale one is a failing case
locally rather than a CI step a maintainer never sees. The four claims that used to
live only in `ci.yml` — no `eval` in the side-effect seam, a release file read
rather than sourced, one `command -v`/`df -Pm` outside `machine_real`, and the
freshness check — are cases, and the lint job keeps shellcheck, `bash -n` and the
two `-h` runs, which are about the shell rather than about behaviour.

## Considered Options

- **Run the committed scripts and fail fast when they are stale** (dropped). It
  proves exactly what a user downloads, which is a real virtue. But editing `src/`
  then blocks all forty-odd cases until a build runs, and the blocking is not the
  behaviour anyone is working on.
- **Leave it** (dropped). The freshness check does hold on `main`, because CI runs
  it on every pull request, so no stale file can be merged. What it cannot do is
  stop a maintainer from proving the wrong file for an hour and believing it.

## Consequences

The suite no longer executes the committed Published script at all; it diffs it.
Two things follow. A case that wants to know how the file *behaves* is right to use
the build — the build is what the next commit will be. And the generated file's own
correctness is shellcheck's job in CI, which was already true.

`build.sh` grew `--tree <dir>` and `--out <dir>` for this: the default stays next to
the script, so a maintainer and CI keep running it with no arguments, and the nine
mutation cases now say which tree they mean instead of copying `build.sh` alongside
`src/` by hand. `build.sh` is therefore a module the suite calls, not a script a
maintainer alone runs — which is why [GLOSSARY](../../GLOSSARY.md) gained
**Published script**: the artifact had no name in the language, only in
conversation.
