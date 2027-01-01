# The live image consumes the Flow's content emitters; the hooks are thin

The chroot hooks under `iso/live/hooks/` were a hand-copied second
implementation of Flow behavior, and they had drifted in ways no grep guard
could see: the 0200 launcher rolled back by `cp` over the live payload file
(ETXTBSY risk on a running image, no ELF re-check of the rollback copy, no
exit when neither copy was valid), the kiosk unit had no `ExecStartPre`
DISPLAY wait, the LightDM conf used `user-session` (a key LightDM ignores —
the Flow's writer uses `autologin-session`), the health endpoint was copied
to `/usr/local/bin` with no unit, no linger and no enable — it never ran —
and no `.good` rollback copy was ever baked, so the launcher's rollback path
was dead code. ADR-0015's Consequence claimed "the 0200 launcher mirrors the
Flow verbatim"; the claim was false and structurally undetectable, because
the suite's behavioral cases run the *build* and the hooks sat outside it.

**The decision.** `iso/generate-live.sh` is the only writer of the live
image's kiosk content. It sources a fresh `build.sh --out` build's published
scripts — entry point last, so sourcing defines every module without running
anything — and places the Flow's own bytes into the image's includes at their
final paths: the launcher from `kiosk_authority_lines` +
`kiosk_payload_exec_lines` (the payload branch; the live image always bakes
an AppImage), the kiosk and health units from the pure content emitters
extracted out of their installers (`kiosk_unit_lines`, `health_unit_lines`,
`kiosk_autostart_lines` in `src/kiosk.sh` / `src/health.sh`), the autostart
and X session entries, the LightDM conf in the Flow writer's key vocabulary,
and the two root tools at the destinations their own modules declare
(`SERVER_DEST`, `HELPER_DEST`). The three chroot hooks are generated as thin
adaptations — useradd/chown/wants-symlinks/linger (0200), apt repo + kernel
(0100), ssh/firewall/payload hand-over (0300) — with no content heredocs, and
the committed hand-copied hooks are deleted. `build-live.sh` builds fresh at
the point of use (the same contract `build-installer.sh` verifies), runs the
generator, and bakes the `.good` rollback copy so the launcher's rollback path
is live from first boot. wall.json facts stay runtime-sourced from
`wall-declarations.sh` in the hooks; facts that live in the Flow's modules
rather than wall.json (the health unit's name, the surface repo's key URL and
package list) are expanded at generation time from the sourced modules.

The installer refactors use process substitution (`write_file dest < <(emitter)`),
not pipes: a pipe would run `write_file` in a subshell, where `die` cannot
stop the run — three suite cases caught exactly that on the first attempt.

## Considered Options

- **Run the full Flow inside the live-build chroot** (still deferred, ADR-0015).
  It would share one code path entirely, but cannot be validated on the build
  CT (no root, no live-build) and risks baking a half-configured system. The
  generator takes the content half of that path — the bytes — without the
  run half.
- **Keep hand-written hooks, add more grep guards** (dropped). Grep guards
  prove the presence of strings, not the equivalence of behavior; the drift
  above happened with the guards green.
- **Generate only the launcher, keep the rest hand-written** (dropped). The
  unit, health install and LightDM conf had drifted the same way; a partial
  generation leaves the same class of bug in the ungenerated half.

## Consequences

- ADR-0015's Consequence "the 0200 launcher mirrors the Flow verbatim" is
  superseded: the mirror is now structural (one emitter, two consumers)
  rather than a claim about a hand copy.
- The suite gains `case_the_live_image_content_comes_from_the_flow`: it runs
  the generator rootless and compares its output against the emitters called
  directly, pins modes and destinations, proves the hooks carry no content,
  and proves the builder bakes the rollback copy. The emitters' own behavior
  stays pinned by the Flow's existing plan-record cases, so a change to a
  launcher line is reviewed once, in `src/`, not twice.
- The kiosk session's installers keep their behavior byte-for-byte; the
  emitters were extracted, not rewritten.
- Still deferred, unchanged: Secure Boot MOK gating in the generated 0100
  (the package install stays unconditional, as ADR-0015 records), the ufw
  commands' per-command tolerance in the generated 0300 (a build chroot's
  netfilter access is unverified on this machine), and running the full Flow
  inside the chroot. All three need a root build machine.
- Suite: 546 passed, 0 failed.
