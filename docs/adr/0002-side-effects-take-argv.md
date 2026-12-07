# Side effects take argv, never a string to eval

The **bring-up** runs as root, and its side-effect seam used to accept a shell string that it `eval`ed. That made shell quoting part of the seam's contract, so every call site had to re-audit its own interpolation, and two rounds of injection fixes were needed (`470e54f`, `adbe564`) for the same class of bug. `run` now takes argv and executes `"$@"`, so an argument reaches `execve` exactly as it arrived and there is no quoting contract to get wrong. The guard on `--appimage`/`--kiosk-url`/`--kiosk-user` remains, but its remaining job is narrow and different: those values are written into generated shell files (the kiosk launcher, the unit's `Exec` line), which is a file-content concern rather than an eval concern.

**Status**: accepted

**Considered options**

- Keep `eval` and rely on the argument validator. That is what was already tried, and it fails open: one new interpolation path bypasses it silently.
- Quote at every call site. Hands a security property to 31 reviewers instead of one module.

**Consequences**

- Pipes and redirections cannot cross the seam. Where they were used, the step was split: the linux-surface key import is `download -o`, `dearmor -o`, `rm`; the firewalld rule is two `run` calls.
- Environment prefixes become arguments: `env DEBIAN_FRONTEND=noninteractive apt-get install -y …` on the Debian adapter.
- CI fails if `eval` reappears anywhere in `setup-*.sh` or `src/`.
