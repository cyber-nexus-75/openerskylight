# The display manager is the one the machine is running

A machine can have several display managers installed and runs exactly one, so the
run asks systemd which one that is — the target of
`/etc/systemd/system/display-manager.service` — and writes an autologin entry only
for it. The alternative, letting each port declare the managers it supports and
preferring its first choice, was what the code did until 2026-12-14: it refused a
Debian machine running SDDM although the flow had an SDDM writer, and on a machine
with both installed it picked by declaration order rather than by what would
start, so the entry it wrote was never read and the kiosk never started — with
every check record `ok`.

## Considered Options

- **Port preference order** (dropped). It made a dry run on a non-target machine
  deterministic, which is why it existed, but it answers a different question from
  the one the entry needs, and its capability half could only ever narrow
  behaviour the flow already supported.
- **`systemctl is-enabled` over each known manager** (dropped). Same answer, one
  subprocess per candidate, and it cannot tell a masked unit from an absent one.

## Consequences

A machine running a display manager this flow has no writer for is now refused by
name instead of being given an entry for a manager it is not running. Nothing in
a port declares display managers; the writers in `src/kiosk.sh` are the whole
capability.
