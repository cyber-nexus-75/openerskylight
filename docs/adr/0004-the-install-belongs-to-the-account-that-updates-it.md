# The install belongs to the account that updates it

The kiosk updates itself: the app downloads the next release from GitHub
Releases and replaces its own AppImage in place, as the process that is running.
The payload step installs that file as root, and the kiosk session runs as the
kiosk user, so the replace is a write into a root-owned directory by an account
that does not own it. On the Surface as installed, the update fails, the display
stays on whatever version the run put there, and nothing in the bring-up said
that would happen.

Two things changed. The kiosk session now hands `/opt/openskylight` to the kiosk
user, and the payload Check says when the release it resolved publishes no
`latest-linux.yml` — the metadata an AppImage reads to find its next version, so
a release without it installs a kiosk that can never update itself.

## Considered Options

- **Install the AppImage as the kiosk user** (`install -o`, or a `su` into the
  account). It would make the payload step's own output correct instead of
  correct-by-later-fix, which is the shape this repo prefers. But the payload
  step runs before the autologin step creates that account, and the plan is
  printed before either: a step that needs an account the run may never create
  is a step whose argv changes depending on what a *later* step does. That is
  exactly the order-dependence the fact store exists to remove.
- **Leave the install root-owned and update through a privileged helper** (a
  systemd unit or polkit rule that performs the replace). It keeps the payload
  directory unwritable by the kiosk process, which is a real security property.
  But it adds a second moving part that has to keep working for a display to
  stay current, and the kiosk process already runs the calendar, the database
  and the companion server on that machine; the AppImage is not the boundary
  that a wall display's threat model turns on.
- **Do nothing and document a re-run of the installer** (dropped). It works, and
  it is what happens today. An unattended wall display that silently stops
  updating is the failure this repo exists to avoid: the app shows a "Restart
  now" pill it can never honour, and nothing distinguishes "no release yet" from
  "every release fails to install".

## Consequences

The handover lives in `kiosk_hand_over_payload`, called from
`install_kiosk_session` after `kiosk_ensure_user`: the one place the account is
known to exist, and the only writer of that ownership, so no step can decide a
different answer. It reads the `payload` Fact rather than probing for the path,
so a run that resolved no payload hands over nothing instead of naming a
directory no step created.

`--skip-autologin` configures no session, so it configures no handover either: a
run that declines the kiosk leaves a root-owned AppImage, which is correct for a
machine that will not run one.

The payload Check gained a second question from the answer it already had — the
release lookup is one fetch, so "can this install update itself" costs no extra
request. `--appimage` takes a bare asset URL with no release behind it, so its
answer stays `unknown` and the record says nothing about metadata rather than
guessing.
