# Security Model

This repo is a bring-up script, not a network service, but the kiosk it builds has a network-exposed surface. This document describes what the script does and does not protect.

## What the script changes on the target device

- Installs packages from the linux-surface apt repo (key pinned via `signed-by` in `/etc/apt/keyrings`) and distro repos over HTTPS.
- Downloads the OpenSkyLight AppImage over HTTPS from GitHub Releases.
- Creates an unprivileged `kiosk` user (groups: `video`, `audio`, `input`, `autologin`) and enables display-manager autologin (LightDM, SDDM or GDM).
- Installs a systemd user unit (`openskylight-kiosk.service`, `Restart=always`) for the kiosk process, falling back to an XDG autostart entry.
- Optionally opens TCP 8420 in the host firewall (see below).

## Threat model

**Physical access = full session access.** Autologin means anyone who can touch the device gets the kiosk session without a password. This is intentional for a wall kiosk, but it means the device should not be in a publicly reachable location, and the `kiosk` account must never be given sudo rights.

**Companion web app port (TCP 8420).** When the OpenSkyLight companion web app is enabled in the app's settings, it listens on `0.0.0.0:8420`, and this script opens that port in ufw/firewalld for the whole LAN. Anyone on the LAN can then reach it. If you do not use the companion app from phones:

```bash
sudo ./setup-linux.sh ... --skip-firewall
```

or restrict the rule to a specific subnet instead of `ufw allow 8420/tcp`:

```bash
sudo ufw allow from 192.168.1.0/24 to any port 8420 proto tcp
```

The companion app's own authentication (e.g. `OSL_SERVER_TOKEN`) is the app's concern, not this script's — see the OpenSkyLight repo.

**Admin helper grant (optional).** `scripts/enable-admin.sh` installs one root-owned helper and authorizes the invoking account for that file alone, with zero, one or two arguments; the helper accepts only its six documented jobs and validates their arguments itself. Root, the kiosk account, malformed names and unknown accounts are refused before any write. Local and fetched helpers are syntax-checked before installation. Sudoers is staged at mode 600, checked with `visudo`, and atomically installed at mode 440. The status proof is nonfatal and its outcome comes from the run record, so a failed proof is reported as a degradation rather than a PASS. Remove the grant with `sudo rm -f /etc/sudoers.d/openskylight-admin /usr/local/sbin/openskylight-admin`.

**Wall health port (TCP 8421).** `scripts/enable-health.sh` optionally installs a read-only status server that runs as the `kiosk` user (never root) and answers on `0.0.0.0:8421`, opened through the shared ufw/firewalld mapping for the whole LAN like 8420; an installed-but-inactive firewall plans the allow under `warn`, and a failed allow is recorded as a degradation. It serves facts the kiosk account could read anyway — display unit state, restart count, payload sha256 and size, uptime, time sync, the app's own health — and nothing else: the server writes no files, accepts no commands, and refuses POST. The installer creates missing unit directories without resetting modes on existing `.config` directories. It does reveal the wall's app version and payload hash to the LAN, the same exposure as the companion port. Restrict it the same way if wanted:

```bash
sudo ufw allow from 192.168.1.0/24 to any port 8421 proto tcp
```

**Remote deploy grant (optional).** With `GRANT_USER=<account>`, the installer also writes `/etc/sudoers.d/openskylight-health-install`, allowing that one account to run one root-owned file — `/usr/local/sbin/openskylight-health-install`, a copy of the published script fetched over HTTPS and syntax-checked before install — as root with no password and no arguments. It grants no shell and no arbitrary command, and is refused for root, for the literal `kiosk` account, and for the selected service account, which must not grant itself sudo rights. The residual risk is the server binary the installer fetches on each re-run: the unit executes it as `kiosk`, not root. Remove the grant with `sudo rm -f /etc/sudoers.d/openskylight-health-install /usr/local/sbin/openskylight-health-install`.

**Server mode (`--kiosk-url`).** The kiosk browser loads the URL you pass. Use an `http://` LAN address or `https://`; do not point it at a public URL with embedded tokens — the URL is stored in plaintext in `/usr/local/bin/openskylight-kiosk` and the systemd unit, readable by the `kiosk` user and root only, but treat it as sensitive if it contains a token.

**SSH reachability (`enable-ssh.sh`).** Reachability is a separate one-run script, not part of the bring-up ([ADR-0009](docs/adr/0009-reachability-is-its-own-published-script.md)). It installs and enables an SSH server, opens TCP 22 in the firewall the machine has active — for the whole LAN, like the companion port above — and authorizes the agent's public key for the account that ran sudo. The key is passed as `AGENT_KEY` at run time and is not committed; anyone on the LAN can reach the SSH login, and only the holder of the matching private key gets in. With `HUB` set, the script also installs a root-owned `wall-tunnel.service` that dials out to the hub and keeps a reverse forward open. That unit runs `StrictHostKeyChecking=accept-new`: the hub's host key is trusted on first connect (TOFU), so an attacker who intercepts the first connection becomes the trusted hub. The tunnel key lives at `/root/.ssh/id_ed25519_walltunnel`, readable by root only.

**MOK enrollment password.** Generated fresh from `/dev/urandom` on every run, printed once to the terminal, and never written to disk or committed. Secure Boot stays enabled.

**No secrets in this repo.** The scripts contain no tokens, keys, or passwords: the agent key is passed as `AGENT_KEY` at run time, not committed. Do not commit `*.env`, credentials, or device-specific URLs.

## Reporting

If you find a security issue in this script, open a private security advisory on GitHub rather than a public issue.
