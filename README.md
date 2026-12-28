# OpenerSkyLight

One-script bring-up for running the [OpenSkyLight](https://github.com/lowerygt/OpenSkyLight) app, or your own fork of it, as a wall kiosk on a Microsoft Surface device under Linux.

Targets: Debian 13 (trixie) and CachyOS / Arch Linux, amd64 or x86_64, X11. Surface hardware requires the [linux-surface](https://github.com/linux-surface/linux-surface) kernel; stock distro kernels do not drive the touchscreen.

`setup-linux.sh` is the Debian-family port (apt, LightDM); `setup-cachyos.sh` is the Arch-family port (pacman, SDDM, LightDM or GDM). Both run the same flow, so a flag, the dry-run plan and the kiosk session behave the same on either.

## What it does

0. **Checks the machine first.** Before touching anything it probes the distro, the package manager, `curl`, Secure Boot, the X11 session and the display manager, and – only for the work the run will actually do – the linux-surface mirror, free space on `/boot` and on the payload filesystem, and the payload URL. Every finding is reported at once. Target-shape and network findings (session, display manager, disk, payload, kiosk URL) never stop a `--dry-run`, because a preview often runs on a machine that is not the target; toolchain findings (package manager, `curl`) stop either mode. The kiosk URL is checked against its scheme and host only, so a login token in the query string is never sent by the probe nor printed.
1. Adds the linux-surface package repository and installs the Surface kernel, its headers, `libwacom-surface`, and `iptsd` (the package names differ per port). Touch and pen work after the next reboot; kernel updates arrive through the package manager like any other package.
2. If Secure Boot is enabled, installs `linux-surface-secureboot-mok`, which auto-enrolls the linux-surface signing key. One interactive step at the next reboot: MOK Manager asks for a **one-time password – generated fresh on every run and printed by the Debian port; on the Arch port, use the password the package prints during install** (the run's closing summary prints `Secure Boot: at the next reboot, MOK Manager asks for this one-time password: …`). Copy it from the terminal before rebooting. Secure Boot stays on.
3. Either installs the OpenSkyLight AppImage to `/opt/openskylight` (explicit `--appimage` URL, or auto-resolved latest release via `--appimage-repo`) and hands that directory to the kiosk user, so the app can replace its own file when a release lands ([Keeping the kiosk current](#keeping-the-kiosk-current)), or installs Chromium (`--kiosk-url`) to display a server-hosted OpenSkyLight web app. The launcher finds the browser when the kiosk starts, so nothing has to guess its path at install time.
4. Creates a `kiosk` user (if missing), installs a systemd user unit (`openskylight-kiosk.service` with `Restart=always`, so a crashed display relaunches itself; falls back to an XDG autostart entry if the user manager is unavailable), and configures autologin into the X11 session. Both halves follow the machine: the display manager is the one it is actually running (the `display-manager.service` symlink), and this flow writes LightDM, SDDM and GDM entries — a machine running anything else is reported by name rather than given an entry that would never load. GDM has no drop-in directory, so its writer merges the two `[daemon]` keys into the existing `/etc/gdm/custom.conf` instead of replacing it, and pins the session in accountsservice (`XSession`), which is where GDM reads it; `gdm` and Ubuntu's `gdm3` are one writer. The unit does not name a display: a user unit is not started by the session, so it waits for the session to publish one (`ExecStartPre` polls `systemctl --user show-environment`), and the launcher reads `DISPLAY`, `XAUTHORITY` and `WAYLAND_DISPLAY` from the user manager, falling back to `$HOME/.Xauthority` and the GDM path. That matters on a Wayland session, where Xwayland's display is not `:0` and its authority file has a random name — a hardcoded `:0` starts the app on an X server nobody displays. The machine boots straight into the display.
5. Opens TCP 8420 in the firewall (ufw or firewalld) so the companion web app is reachable from phones on the LAN.

## Usage

Run the app locally from an AppImage:

```bash
sudo ./setup-linux.sh
```

By default this resolves the latest `.AppImage` asset from the [cyber-nexus-75/OpenSkyLight](https://github.com/cyber-nexus-75/OpenSkyLight) fork's GitHub Releases. Alternatives:

```bash
sudo ./setup-linux.sh --appimage https://github.com/<you>/<fork>/releases/download/vX.Y.Z/OpenSkyLight-x.y.z.AppImage
sudo ./setup-linux.sh --appimage-repo <you>/<fork>
```

Or point the device at an app running on a server instead (run `npm run start:server` on the server first; see the [Server mode](https://github.com/cyber-nexus-75/OpenSkyLight#server-mode-host-on-a-server-open-from-any-device) section of the OpenSkyLight README):

```bash
sudo ./setup-linux.sh --kiosk-url http://192.168.1.10:8080/
```

On CachyOS or Arch, use `./setup-cachyos.sh` with the same flags.

If the server sets `OSL_SERVER_TOKEN`, point at its login URL instead – it sets the session cookie and redirects to the app:

```bash
sudo ./setup-linux.sh --kiosk-url 'http://192.168.1.10:8080/api/login?t=<OSL_SERVER_TOKEN>'
```

Options (exactly one of `--appimage` / `--kiosk-url` is required):

- `--appimage <url>` – explicit https URL of the `.AppImage` release asset
- `--appimage-repo <owner/repo>` – resolve the latest `.AppImage` from this repo's Releases
- `--kiosk-url <url>` – display a server-hosted OpenSkyLight web app in a Chromium kiosk
- `--kiosk-user <name>` – autologin account (default `kiosk`, created if missing)
- `--skip-kernel` – do not add the linux-surface repo or install the kernel (already-converted machine)
- `--skip-mok` – do not enroll the Secure Boot key (Secure Boot must then be off)
- `--skip-autologin` – install kernel and payload only, no kiosk session
- `--skip-firewall` – do not open the companion web app port (TCP 8420)
- `--dry-run`, `-n` – print the plan without modifying the system; does not require root. Each action is one tab-separated record (`plan`, then `exec` or `write`, then the argv or path, or `check` then `ok`/`warn`/`fail`, the fact and a detail), with written file contents indented underneath. `--plan-fail <word>` makes a dry run fail any planned step whose argv — or, for a write, whose destination path — contains that word, so the branch a real run would take after a failure is planned and can be asserted. The `check` records are the preflight findings and always come first. CI asserts against these records, not against log prose.
- `-h` – help

Run it once on a fresh install, reboot, and the kiosk is live. Preview a run first with:

```bash
./setup-linux.sh --dry-run --kiosk-url http://192.168.1.10:8080/
```

## Keeping the kiosk current

An AppImage install updates itself. The app asks GitHub Releases 30 seconds after it starts and then every 6 hours, downloads the next release in the background, and installs it during the quiet hours (03:30) — or as soon as someone taps "Restart now" on the display.

That is why the install directory belongs to the kiosk user. The update replaces `/opt/openskylight/openskylight.AppImage` in place, as the account that is running it; root-owned, the write fails and the display silently stays on the version this run installed. `--skip-autologin` configures no session, so it also skips that handover.

A release carries two files: the `.AppImage` and `latest-linux.yml`, which is how the app finds its next version. A release that publishes only the AppImage installs a kiosk that never updates, so the `payload` check record reports that release before anything is downloaded — an explicit `--appimage` URL names a bare asset, with no release behind it to ask.

A browser kiosk (`--kiosk-url`) updates by redeploying the server it points at; nothing on the device changes.

## Reaching the wall over SSH

A wall is a machine you do not want to stand in front of to read a log. `enable-ssh.sh` — a third **Published script**, generated from `src/reachability.sh` the way the setup scripts are generated from the Flow ([ADR-0009](docs/adr/0009-reachability-is-its-own-published-script.md)) — turns SSH on and authorizes a key, in one run:

```bash
# AGENT_KEY is required: the public key to authorize, passed at run time
# rather than committed. The agent's key, as generated on the hub:
AGENT_KEY='ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJ9EaptO/ssHd3uCmSfWTIOhNH/gZ8dnsYMFyl7FiCAY vibe-swarm@10.0.1.148 (Surface kiosk bring-up)'
curl -fsSL https://raw.githubusercontent.com/cyber-nexus-75/openerskylight/main/enable-ssh.sh | sudo -E AGENT_KEY="$AGENT_KEY" bash
```

It installs `openssh-server` if missing, enables it at boot, opens port 22 in the firewall the machine actually has active, adds the key to the invoking user's `authorized_keys`, and prints the addresses to connect to. It checks before it writes, so re-running it is a no-op.

If the wall sits on a different network from the machine you want to reach it from, inbound SSH may not route. Then pass the hub and it also installs `wall-tunnel.service`, which keeps a reverse tunnel open so the wall dials out instead:

```bash
curl -fsSL …/enable-ssh.sh | sudo -E AGENT_KEY="$AGENT_KEY" HUB=you@your-hub bash
```

The public key it prints has to be authorized on the hub; after that the wall is reachable there as `ssh -p 2222 <user>@127.0.0.1`. `--dry-run` (`-n`) prints the plan — one tab-separated record per action — instead of running it, and `--plan-fail <word>` reaches the alternative branch a real failure would take. Legacy `DRY_RUN=1` remains an alias; `DRY_RUN=0` selects a real run, and values other than 0 or 1 are refused.

## Working on the wall without standing in front of it

The display runs as the `kiosk` user in a *user* unit, so the account you log in with cannot restart it or install a new AppImage — those need root, and a person at the machine. `scripts/enable-admin.sh` installs one small helper and authorizes that account to run that one file through sudo, with no password:

```bash
curl -fsSL https://raw.githubusercontent.com/cyber-nexus-75/openerskylight/main/scripts/enable-admin.sh | sudo -E bash
```

Afterwards, from any SSH session on the wall:

```bash
sudo openskylight-admin status          # running version, payload sha, unit state
sudo openskylight-admin restart         # restart the display
sudo openskylight-admin logs 200        # the unit's journal
sudo openskylight-admin install-latest  # newest release, installed and restarted
sudo openskylight-admin install /path/to/OpenSkyLight-x.y.z.AppImage
sudo openskylight-admin configure /path/to/integrations.env
```

The installer keeps its public `scripts/enable-admin.sh` path and gains `--dry-run`/`-n` and repeatable `--plan-fail`; legacy `DRY_RUN=1` remains an alias, `DRY_RUN=0` selects a real run, and values other than 0 or 1 are refused. `ADMIN_SRC=./openskylight-admin` installs a local copy. Local and fetched helpers are syntax-checked, compared by bytes and atomically renamed; sudoers is staged privately, checked with `visudo` and installed at mode 440. Missing kiosk, payload or display facts remain warnings. Root, kiosk, malformed and unknown target accounts are refused before writes.

The helper is the whole grant: its install jobs write only `/opt/openskylight/openskylight.AppImage`, only from a file that starts with the ELF magic the launcher checks, and keep the `.good` rollback copy in step. `configure` writes only the declared integrations file and only known integration keys. It gives no general root shell and does not read the kiosk account's files. Remove it with `sudo rm -f /etc/sudoers.d/openskylight-admin /usr/local/sbin/openskylight-admin`.

`status` is worth preferring over `journalctl` when an update seems not to have landed: it reports the running version *and* the sha of the payload on disk, and a stale running version next to a new payload is the signature of a rollback.

## Is the wall up? A health endpoint for the monitor

The app answers `/api/health` on 8420 only while it runs — a wall that is off or crash-looping answers nothing, which is exactly when a monitor needs an answer. `scripts/enable-health.sh` installs a small read-only status server that stays up independently:

```bash
curl -fsSL https://raw.githubusercontent.com/cyber-nexus-75/openerskylight/main/scripts/enable-health.sh | sudo -E bash
```

It runs as the `kiosk` user in its own user unit, kept up at boot through linger, so it does not depend on the display session, and answers on TCP 8421. The shared firewall mapping opens an active firewall and plans the allow under `warn` when the firewall is installed but inactive; a failed allow is recorded as a degradation, not a silent success:

- `GET /health` — JSON facts plus a status code a monitor can alert on: **200 only when the display unit is active and its process is alive**, 503 otherwise, with the facts that explain why (`down`, `degraded` — a restart window `Restart=always` is carrying — or `unknown`). The JSON carries the unit state and restart count, the payload's sha256, size and ELF header, uptime, time sync, and the app's own health when it answers. A browser-mode wall reports `"present": false` for the payload; that is normal, not a failure.
- `GET /` — one line pointing at `/health`; any other path 404s; POST is refused with 405. Read-only, no authentication, no secrets.

Point Uptime Kuma at `http://<wall-ip>:8421/health` — it alerts on any non-200 — or have Nestwatch poll the same URL. The payload sha is recomputed only when the file changes (size or mtime), so a once-a-minute poll costs no disk I/O. On a real run, re-running the installer compares bytes, not mere existence, and replaces only changed files. A real-machine dry run wrote no staging file to compare, so it conservatively plans replacement rather than claiming an identical-file skip. Existing directory modes are left unchanged. `--dry-run`/`-n` prints the Plan records and `--plan-fail` is repeatable; `DRY_RUN=0` selects a real run, legacy `DRY_RUN=1` remains an alias, and values other than 0 or 1 are refused. `HEALTH_SRC=./openskylight-health` installs a local copy and `HEALTH_PORT` changes the port. A missing kiosk account is refused in both modes rather than previewed with placeholder paths.

**Remote deploy path.** Pass `GRANT_USER=you` to also authorize that one account to re-run the installer over SSH with no password: it installs a root-owned copy of the published script at `/usr/local/sbin/openskylight-health-install` plus a sudoers rule for exactly that file, no arguments — no general root, and refused for root, the literal `kiosk` account, and the selected service account. Afterwards the whole deploy, or an update, is one command from anywhere:

```bash
ssh <wall> 'sudo -n /usr/local/sbin/openskylight-health-install'
```

Remove the grant with `sudo rm -f /etc/sudoers.d/openskylight-health-install /usr/local/sbin/openskylight-health-install`. Before a branch merges, `RAW_BASE` may point at that branch; both fetches use the same base and the public `scripts/enable-health.sh` path does not move.

## Moving from Skylight (ourskylight.com)

`scripts/openskylight-import-skylight` imports family data from a Skylight account dump into the wall's database — people, lists, recipes, meal plan, chores, rewards, reminders, messages. It is additive (existing rows are untouched) and never imports credentials, PINs, or pairing tokens — those are machine-specific and must be re-entered, same as OpenSkyLight's own backup format:

```bash
# Produce a dump with the pyskylight CLI (see the script's header for the
# per-endpoint commands), merge the JSON files into one object, then:
curl -fsSL https://raw.githubusercontent.com/cyber-nexus-75/openerskylight/main/scripts/openskylight-import-skylight -o /tmp/import-skylight
python3 /tmp/import-skylight --dump skylight-dump.json --dry-run   # preview every row
python3 /tmp/import-skylight --dump skylight-dump.json             # write
```

`--dump-dir ./skylight-json/` reads a directory of per-endpoint files instead; `--db PATH` or `OSL_DB_PATH` overrides the database path (default: wall.json's `db_path`). Run OpenSkyLight once first so the database exists. The script is generated from `src/openskylight-import-skylight.py` with wall.json's declarations inlined; its column lists mirror the app repo's schema — see ADR-0013 for that known limitation.

## Security

The kiosk uses LightDM, SDDM or GDM autologin (physical access = session access) and, unless `--skip-firewall` is passed, opens TCP 8420 for the companion web app to the LAN. See [SECURITY.md](SECURITY.md) for the full threat model and hardening options.

## License

[MIT](LICENSE).

## App features relevant on Linux (v0.6.0+)

- **Companion web app** (v0.6.0): phones on the LAN can edit lists, meals, and chores. The kiosk serves it on `0.0.0.0:8420` when enabled in the app's settings; this script opens that port in the firewall. Enable it in the app settings, then browse to `http://<kiosk-ip>:8420` from a phone.
- **Camera tile** (v0.5.0): live RTSP streams on the home screen. Requires network reachability to your camera streams; no extra system packages are needed.
- **BirdNET-Go Birds tile** (v0.7.0): recent bird detections with photos, auto-refreshing. The kiosk proxies photos from your BirdNET-Go host; configure that host in the app settings.
- **Timer tile** (v0.8.0): countdown timers with presets, persistence, and an alarm. No Linux-specific setup.
- **Auto-update**: the app checks GitHub Releases in the background and shows a "Restart now" pill on the display when an update is ready, and an AppImage install replaces itself in place ([Keeping the kiosk current](#keeping-the-kiosk-current)).

## Repository layout

`setup-linux.sh`, `setup-cachyos.sh`, `enable-ssh.sh`, `scripts/enable-health.sh`
and `scripts/enable-admin.sh` are **Published scripts**: generated, so a device
can be provisioned from one file. Edit `src/` and `wall.json`, then regenerate:

```bash
./build.sh                 # the Published scripts and the admin helper, in place
./build.sh --out /tmp/x    # write them elsewhere, leaving the tree alone
```

- `wall.json` – the wall's one declarations file: every fact about its layout (install directory, payload file, unit name, launcher path, kiosk user, app repo, ports, the ELF magic, the rollback and staging suffixes, the integrations file). `build.sh` inlines it into each published script as `WALL_*` variables, so no module and no script re-declares a fact; the OpenSkyLight app repo vendors a copy and checks it stays fresh.
- `src/flow-seam.sh` – the Flow's seam half ([ADR-0010](docs/adr/0010-the-seam-half-is-its-own-module.md)): the Machine question and real adapter, `run`/`step_write`, the plan and run record, shared flags and sign-off, the firewall action, package installation, and shared staged-install and sudoers procedures for one-run scripts. `build.sh` emits it after a Port adapter and before `src/flow.sh` in every Published script crossing this seam, and without the Flow's depth in a one-run script.
- `src/flow.sh` – the Flow's depth half: argument policy, the probes, the fact store they record into (`record_fact` / `fact` / `require_fact`), the check table — one row per check, written as one call carrying its dry-run policy, the step whose gate decides whether it is asked, the facts it records and the facts it reads, and the remedy a failure prints, with the Probe `probe_<label>` and the verdict `judge_<label>` named after the label — preflight and its check records, the payload and browser installs, the summary and the firewall policy. It crosses the seam above rather than re-declaring it.
- `src/kiosk.sh` – the kiosk session: the kiosk user, the payload handover (so the app owns the file it updates), the launcher, one supervisor (systemd user unit, else XDG autostart), and the autologin entry for the display manager the machine is running. `install_kiosk_session` is its interface; nothing above it decides which manager or which supervisor to use.
- `src/machine-fixture.sh` – the fixture Machine adapter, emitted only into test builds (`build.sh --fixtures`) between markers; the plain build never carries it, and `require_machine_adapter` refuses its name in a build that does not ([ADR-0008](docs/adr/0008-the-suite-tests-two-builds.md)).
- `src/adapter-debian.sh`, `src/adapter-arch.sh` – the port half of the seam, in two halves. Declarations say what varies, and the flow's probes read them: `ADAPTER_SUPPORTED_IDS`, `ADAPTER_DERIVATIVE_TOKENS`, `ADAPTER_PACKAGE_MANAGER`, `ADAPTER_SURFACE_REPO_URL`, `ADAPTER_SURFACE_PACKAGES`, `ADAPTER_BROWSER_PACKAGES`, `ADAPTER_APPIMAGE_RUNTIME_PACKAGES`, `ADAPTER_INSTALL_COMMAND` (the argv that installs packages named after it). Procedures say what the port does differently and cannot be declared: `adapter_add_surface_repo`, `adapter_install_surface_kernel`, `adapter_mok_notice`. The Arch port adds `adapter_refresh_bootloader`, which only its own kernel step calls. `require_adapter_contract` checks the eleven members before the first side effect, so a port whose adapter drifted stops there instead of half-installing.
- `src/reachability.sh` – Reachability ([ADR-0009](docs/adr/0009-reachability-is-its-own-published-script.md)): the one-run procedure that makes the wall reachable over SSH — the SSH server, the firewall port, the agent's key, and optionally the Tunnel to a hub. Seam-only by decision: every host read is a `machine` question, every side effect crosses `run`/`step_write`, and its entry point is `reachability_main`.
- `src/health.sh` – the Health endpoint installer: the kiosk account and linger, atomic server and user-unit installation, the shared firewall action, HTTP proof, and the optional one-file sudo grant. Its entry point is `health_main`; `build.sh` emits it with the seam as `scripts/enable-health.sh`, preserving the existing raw URL. Procedures start here until a second one-run consumer justifies moving them into the shared seam.
- `src/admin.sh` – the Admin installer: the invoking account, warning-based preflight, helper installation, argument-bearing sudo rule and nonfatal proof. Its entry point is `admin_main`; `build.sh` emits it with the seam as `scripts/enable-admin.sh`, preserving the existing raw URL. It is the second consumer of the seam's staged-install and sudoers procedures.
- `src/openskylight-admin.sh` – the admin helper's source: the six root jobs on the wall. Generated as `scripts/openskylight-admin` with the `wall.json` declarations inlined, so the helper never re-declares a fact the flow owns; the raw URL it is fetched from does not change. It is a root tool with its own module, not a seam-crossing Published script and not a consumer of the Flow seam.
- `setup-linux.sh`, `setup-cachyos.sh`, `enable-ssh.sh`, `scripts/enable-health.sh`, `scripts/enable-admin.sh`, `scripts/openskylight-admin` – the generated artifacts. A case fails if any drifts from `src/` and `wall.json`, so a stale one cannot be pushed.
- `tests/run.sh` – the suite: one case per behaviour, asserting on plan records and on the content of a named write, never on the merged output. It re-runs the script with a `--plan-fail` word to reach the alternative branch a real failure would take. Its subject is the Published scripts, which it builds from `src/` once per run — the plain artifact and the test build — so an edit to `src/` reaches every case whether or not anybody remembered to run `build.sh` ([ADR-0006](docs/adr/0006-the-suite-tests-the-build.md), [ADR-0008](docs/adr/0008-the-suite-tests-two-builds.md)). `bash tests/run.sh` runs every port, `bash tests/run.sh fuse` one case, and CI calls the same file, so a failure reproduces without a push.
- `tests/plans.list` – the invocations whose whole plan is pinned, one row each (name, port, arguments), with the expected records under `tests/fixtures/plans/`. `bash tests/run.sh` fails on any record added, removed or reordered; `bash tests/run.sh --plans` re-records them from the tree as it is and prints what changed, so regenerating a fixture is a decision with a diff, not a side effect of running the suite.
- `tests/fixtures/machine/` – a fixture machine: a Debian 13 tree with a lightdm `display-manager.service` symlink, one Xfce session, `apt-get` and `curl` in `bin/`, a login account (`users/`, `home/`), a `/boot` with free space (`df`) and a host that answers the kiosk URL (`network`). A case rewrites it with the few files that make its point — `tests/run.sh` holds those shapes next to the cases that need them, including `shape_gdm` / `shape_gdm3` for the manager and `shape_gdm_conf` for the file the writer merges into — so every check, every display-manager decision, the GDM merge and the Arch port's dry run are asserted on any CI runner.
- `docs/architecture-review-2026-12-19.md` – the latest architecture pass: seven candidates, their evidence, and what has landed (candidate 1, as ADR-0009).
- `GLOSSARY.md` – the vocabulary: port, published script, flow, adapter seam, machine, probe, fact, check, check record, plan record, run record, payload, self-update, rollback copy, wall declarations, display manager, kiosk session, reachability, tunnel, admin, health endpoint.

A fact has exactly one writer and is read by name, so no step depends on the order of `main` — the payload URL the check record reports is the one `install_appimage` downloads. Options are inputs and stay plain globals; the store holds only what a run discovers.

No value in a plan is a guess. Where the run cannot know a value before it acts (a release asset that did not resolve, a display manager that is not active), the step is skipped by name instead of being planned against an invented one; where only the target machine can know it (the browser path, the kiosk user's group), the generated command resolves it there. That is why a plan record's argv is exactly what a real run would execute.

A Published script can be sourced without being run (`source setup-linux.sh`), which is how the suite exercises the store and the plan's pure parts. Everything the run learns about the machine goes through `machine`, and `MACHINE_ROOT` points that seam at a fixture machine instead of the host — one seam, so the Arch path, every display-manager decision and the GDM merge are testable off their targets. The GDM writer reads its existing file through that seam too, so a case merges into the conf it supplied rather than into the file on the machine running the suite.

A machine with no X11 session is a preflight failure, so a real run stops before changing anything; a dry run reports the finding and plans no autologin entry, rather than naming a session the machine does not have.

A distro the port does not recognise is a warning, not a stop: the package-manager probe is the real blocker, so Debian and Ubuntu derivatives proceed with a note.

## Status

CI runs shellcheck, `bash -n` on every script, and `tests/run.sh`, whose cases assert the plan records of both ports on every push (the dry-run needs no root and touches nothing). Invocations across both Ports and the one-run scripts are pinned whole, so a side effect added anywhere is a diff in `tests/fixtures/plans/` rather than a fact nobody wrote down. The preflight is asserted too: every `check` record must precede the first action record, an unrecognised distro must warn rather than stop, and no `fail` record may reach a dry-run. A machine with no X11 session plans no autologin entry and never has a session name invented for it, a display manager the port cannot configure is reported as found rather than hidden behind "none found", and each declared preference list is tried in full, with the alternative planned when `--plan-fail` fails the first choice. A check whose step is off is not asked at all — no Probe runs, so its facts stay undiscovered and its record never prints; the row says which step was off instead ([ADR-0003](docs/adr/0003-a-check-that-is-not-asked-produces-no-verdict.md)), the kiosk user's included, which used to report a verdict with a "not used" disclaimer. Every row declares all six columns or is refused at start-up, a verdict word outside `ok`/`warn`/`fail` stops the run at the judge that wrote it, and a row that reads a fact recorded below it is named before preflight rather than asking an empty store ([ADR-0005](docs/adr/0005-a-check-row-declares-every-column.md)). A failure carries the policy that produced it, so the sign-off reports a step that fell back to its alternative as `recovered` and a nice-to-have the run went without as `degraded`, instead of counting both as failures ([ADR-0007](docs/adr/0007-a-failures-policy-is-its-outcome.md)). The AppImage install is handed to the kiosk user in the session step, which is the first place that account is known to exist, and a release that publishes no `latest-linux.yml` is reported by the payload Check rather than left behind as an updater that fails quietly ([ADR-0004](docs/adr/0004-the-install-belongs-to-the-account-that-updates-it.md)). The scripts have not yet been run on hardware outside dry-run mode. First validation target: Surface Pro 5, Debian 13 (trixie), X11, Secure Boot on. Treat the first real run as the test run.

## Roadmap

- `--verify`: a post-reboot mode over the same probes – kernel name contains `surface`, `iptsd` active, touchscreen present, kiosk unit enabled and active, autologin configured, TCP 8420 answerable
- Preseed file for repeatable fleet installs
- systemd session hardening for the Electron process (memory/CPU limits)

## References

- [linux-surface Installation and Setup](https://github.com/linux-surface/linux-surface/wiki/Installation-and-Setup)
- [secureboot-mok](https://github.com/linux-surface/secureboot-mok)
