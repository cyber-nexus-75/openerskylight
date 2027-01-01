# OpenerSkyLight bring-up

The vocabulary of running the OpenSkyLight app as a wall kiosk on a Microsoft
Surface device under Linux, and of reaching that wall over SSH: what a port is,
what the flow knows, and what a run reports before it changes anything.

## Language

**Port**:
One distribution family the repo can bring up, published as a single script:
Debian/Ubuntu as `setup-linux.sh`, CachyOS/Arch as `setup-cachyos.sh`.
_Avoid_: Distro, target, variant

**Published script**:
The one file `build.sh` emits from `src/` modules under a single entry point,
with the entry point last so the file can be sourced without being run. A
**Port**'s script pairs its adapter with the Flow's seam half and depth half; a
one-run script such as **Reachability**, the **Health endpoint** or **Admin**
pairs the seam half with its own module. The generated admin helper is a separate
root tool with its own module, not a seam-crossing **Published script** and not a
consumer of the Flow seam; the Admin installer is. A Published script is what a user downloads and executes, and what
the suite tests.
_Avoid_: Artifact, bundle, generated file, output

**Test build**:
A build of the **Published scripts** made with `build.sh --fixtures`, carrying
the fixture **Machine** adapter between markers. The suite's machine cases run
it, and a case proves it differs from the published artifact by that adapter and
nothing else; the published artifact itself never carries the fixture adapter,
and a run that inherits `MACHINE_ROOT` in one refuses at start-up.
_Avoid_: Mock build, debug build, fixture script

**Flow**:
Everything a **Port** does the same way: argument policy, probing, the plan, the
kiosk session and the firewall. Platform-neutral by definition.
_Avoid_: Core, shared code, library

**Adapter seam**:
The split between the **Flow** and one **Port**. A **Port** declares what varies
and performs the steps that cannot be declared; the **Flow** does the rest.
_Avoid_: Boundary, interface layer, backend

**Machine**:
The host a **Port** brings up, asked through one seam: what a file holds, whether a
path exists, what a symlink points at, which commands are installed, how much
space is free, whether an account exists, what a host answers. Two adapters
answer it: the real machine, and a fixture machine a test assembles from a
directory. A **Probe** asks the **Machine** and never reads the host itself.
_Avoid_: Host, system, environment

**Probe**:
A read-only look at the machine that answers one **Fact** and changes nothing.
_Avoid_: Check, detection, discovery

**Fact**:
A value the run discovers and records once: what a **Probe** answers (the distro,
the package manager, the X11 session, the display manager, the payload, the disk,
the firewall, the kiosk user), or what an install turns up (which FUSE runtime
won, which browser package won). Every reader asks for a **Fact** by name, so no
reader depends on the order of the run, and a **Fact** has one writer.
_Avoid_: Result, finding, value

**Check**:
One question the run puts before it changes anything: the **Probe** that answers
it, the step that has to be on for it to be asked, the **Facts** it discovers and
the ones it reads, and the remedy a failure prints. A row states a column it does
not have rather than leaving it out, and a **Check** may only read a **Fact** a
**Check** above it records. Asked or not, it is the same declaration; a **Check
record** is the report of one the run asked, and a **Check** the run did not ask
has no record.
_Avoid_: Test, assertion, validation

**Check record**:
The plan's report of one **Fact** as `ok`, `warn` or `fail`. A `fail` stops the
run before the first side effect.
_Avoid_: Error, diagnostic, warning

**Plan record**:
The plan's report of one act — `exec` with its argv, `write` / `append` with its
path, `skip` with the step it declined, `fail` with the policy that failed and the
argv it failed on. A `write` or `append` record is followed by the content it would
place, indented under it, so a case can assert what one file says rather than
search the whole plan for the words. The suite asserts on these, never on log prose.
_Avoid_: Dry run output, transcript

**Run record**:
The run's own memory of one act, written by the same call that prints its **Plan
record** in a dry run and read by the sign-off, so a run reports what it did rather
than what it meant to do. A dry run prints it verbatim, which is what makes the
plan and the record one list; a record that a part of the run could lose would be
a run that reports less than it did. A failure's policy is its outcome: **recovered**
where the caller had an alternative and took it, **degraded** where the run went on
without something it wanted, **failed** where it stopped.
_Avoid_: Log, audit trail, transcript

**Payload**:
What the kiosk displays: an OpenSkyLight **AppImage**, or a server-hosted web app
opened in a browser kiosk.
_Avoid_: App, target, content

**Self-update**:
The app replacing its own **Payload** from GitHub Releases: the AppImage finds
its next version through `latest-linux.yml`, downloads it, and overwrites
`/opt/openskylight/openskylight.AppImage` in place, as the account running it.
That is why the kiosk user owns the install directory, and why a release
published without that metadata is a **Check record** rather than nothing.
_Avoid_: Auto-update, upgrade, hotfix

**Rollback copy**:
The known-good **Payload** kept beside the live one (`openskylight.AppImage.good`
with its `.stamp`), which the **Kiosk session**'s launcher restores when the live
payload turns out not to be an AppImage — a `.deb` an update handed over, a
half-written download — instead of exec'ing it. Written by the payload step at
install time and kept in step by the admin helper, so a wall has something to
restore before any admin install happens.
_Avoid_: Backup, fallback image, previous version

**Backup**:
The versioned, secret-free JSON file the app itself exports for moving family
data between walls: the domain tables plus the portable settings, never
credentials, the parental PIN, or pairing tokens. Named for the wall that
produced it and kept on the wall's WebDAV folder; a **Rollback copy** is not
a **Backup**, and a raw database file is not one either.
_Avoid_: Dump, raw database copy, archive

**Wall declarations**:
`wall.json`, the one home for the facts of the wall's layout: install directory,
payload file, unit name, launcher path, kiosk user, app repo, ports, the ELF
magic, the rollback and staging suffixes. `build.sh` inlines them into every
published script as `WALL_*` variables, so no module and no script re-declares
a fact; the app repo vendors a copy and checks it stays fresh. A fact of the
layout is declared here and read everywhere, never written down twice.
_Avoid_: Constants file, config, environment file

**Display manager**:
The login service that starts the X session — lightdm, sddm, gdm/gdm3 — and where
autologin is configured. A machine runs at most one: the active one is the
display-manager service the machine points at, and that, not the list of what is
installed, is what the run asks for. A **Port** does not own one.
_Avoid_: Login screen, greeter

**Kiosk session**:
The autologin session the display manager starts for the kiosk user, and the
process it supervises. Exists only where an X11 session and a display manager
are present.
_Avoid_: Desktop, GUI, seat

**Reachability**:
The wall being reachable by the agent over SSH: the SSH server installed and
enabled, the port open in the active firewall, and the agent's key authorized
for the account a human logs in as. Where inbound routing fails, a **Tunnel**
keeps the wall reachable through a hub instead. One run, idempotent, performed
by a human — not a step of the bring-up.
_Avoid_: Remote access, admin access, backdoor

**Tunnel**:
A persistent reverse SSH forward from the wall to a hub, kept open by a systemd
unit, so the agent reaches the wall through the hub when the wall cannot be
dialled into directly.
_Avoid_: VPN, reverse proxy

**Admin**:
The six privileged jobs on the wall — status, restart, logs, payload install,
latest-release install and integration configuration — exposed to one login
account through one helper and one sudo rule, never as a general root shell. The
Admin installer is a one-run **Published script**; the helper it installs remains
a separate root tool. Root and the kiosk account are never grant targets. One
run, idempotent by byte comparison, with missing display facts reported as
warnings rather than invented as failures. Not **Reachability**: Admin authorizes
jobs on a wall already reached; Reachability makes the wall reachable.
_Avoid_: root shell, backdoor, remote access

**Health endpoint**:
The wall's own read-only status server (`scripts/openskylight-health`, installed
by `scripts/enable-health.sh`, generated from `src/health.sh` under `health_main`
with `src/flow-seam.sh`; the server itself is generated from `src/health-server.py`
with wall.json's facts inlined as `WALL_*` constants, so its port, unit, payload
path and ELF magic cannot drift from the declarations), answering on the declared health port independently of
the app: it runs as the kiosk user in a user unit kept up at boot through linger,
so a wall whose display is down still answers — and says so. A monitor alerts on
the status code alone (200 only when the display unit is active and its process
is alive) and reads the JSON for which fact is wrong. One run, idempotent by byte
comparison, performed by a human — not a step of the bring-up. Its Plan records
are pinned like every seam-crossing Published script. Not a **Check**: a Check is
a preflight question the bring-up asks before it changes anything.
_Avoid_: Health check, heartbeat, status page

**Live image**:
The bootable kiosk ISO `iso/build-live.sh` produces — a Debian live image
with the Surface kernel, LightDM autologin and the AppImage baked in. Its
kiosk content is not hand-written: `iso/generate-live.sh` sources a fresh
build's Published scripts and places the **Flow**'s own content emitters'
bytes into the image's includes (the launcher, the kiosk and health units,
the autostart and session entries, the LightDM conf, the two root tools), and
emits the three chroot hooks as thin adaptations with no content heredocs
(ADR-0016). The hooks read wall facts at chroot time from the generated
`wall-declarations.sh`, as every consumer does. Not a second **Port**: the
live image reuses the Flow's content rather than re-implementing it.
_Avoid_: hand-written hooks, ISO scripts, live-build config as source
