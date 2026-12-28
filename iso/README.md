# OpenSkyLight ISO images

Two bootable ISO builders for fast OpenSkyLight kiosk deployment on Surface hardware:

| ISO | What it does | Use when |
|---|---|---|
| **Live** (`build-live.sh`) | Boots straight into the kiosk from USB/RAM. No disk install. | Testing, demos, temporary walls |
| **Installer** (`build-installer.sh`) | Auto-installs Debian 13 + kiosk to internal disk via preseed. | Permanent installations |

Both target **Debian 13 (trixie), amd64**, with the **linux-surface** kernel for Surface touch/pen support.

## Prerequisites

Build on a Debian 13 (trixie) machine:

```bash
# For the live ISO (needs root — live-build builds a chroot):
sudo apt install live-build jq curl

# For the installer ISO (no root needed):
sudo apt install xorriso syslinux-utils curl python3
# ...or, without root, extract the tools once and point TOOLS_ROOT at them:
#   mkdir -p /tmp/osl-tools/root && cd /tmp/osl-tools
#   apt download xorriso syslinux-utils libisoburn1t64 libburn4t64 libisofs6t64 libjte2 libreadline8t64
#   for d in *.deb; do dpkg-deb -x "$d" root/; done
#   TOOLS_ROOT=/tmp/osl-tools/root ./build-installer.sh
```

## Building the live ISO

```bash
cd iso/
sudo ./build-live.sh
```

Options:

```bash
sudo ./build-live.sh --appimage https://github.com/.../OpenSkyLight-x.y.z.AppImage
sudo ./build-live.sh --appimage-repo you/your-fork
sudo ./build-live.sh --out /tmp/iso-output
```

The finished ISO lands in `iso/dist/`. Flash it:

```bash
sudo dd if=dist/openskylight-live-amd64.hybrid.iso of=/dev/sdX bs=4M status=progress
# or: sudo cp dist/*.iso /dev/sdX
```

Boot the Surface from the USB. The kiosk starts automatically. SSH is on port 22.

### What's in the live image

- linux-surface kernel + `iptsd` + `libwacom-surface` (touch and pen)
- LightDM autologin as `kiosk` user into a minimal Openbox X session
- OpenSkyLight AppImage at `/opt/openskylight/openskylight.AppImage`
- systemd user unit `openskylight-kiosk.service` with `Restart=always`
- SSH server enabled (port 22)
- UFW firewall open on 22, 8420 (companion app), 8421 (health)
- Secure Boot MOK package installed (enroll at first boot if Secure Boot is on)

The user, ports, paths and payload file above are the defaults from
`wall.json`; the chroot hooks read them from the generated
`wall-declarations.sh` (ADR-0015), so changing `wall.json` changes the image.

### Secure Boot

If the Surface has Secure Boot enabled, the linux-surface kernel won't boot until
its signing key is enrolled. At first boot, MOK Manager will prompt:

1. Select **Enroll MOK**
2. Choose the linux-surface key
3. Enter the one-time password (printed during kernel install — check the build log
   or re-run `sudo dpkg-reconfigure linux-surface-secureboot-mok` on a running system)

## Building the installer ISO

```bash
cd iso/
./build-installer.sh
```

One builder, one mechanism (ADR-0014): the preseed rides on the ISO filesystem
and the boot configs are patched by `patch-boot-config.py` (which adds only
missing kernel args, idempotently) — no initrd repack, no root, no sed. The
netinst downloads on first run and caches in `build-installer/`; `NETINST_ISO`
points at an already-downloaded file, `--netinst URL` changes the source, and
`--out DIR` moves the output. `XORRISO`/`ISOHYBRID`/`TOOLS_ROOT` override tool
resolution for machines without root.

Options:

```bash
./build-installer.sh --netinst https://cdimage.debian.org/.../debian-13.x.x-amd64-netinst.iso
./build-installer.sh --out /tmp/iso-output
NETINST_ISO=/path/to/netinst.iso ./build-installer.sh
```

The finished ISO lands in `iso/dist/openskylight-installer-amd64.iso`. Flash and boot:

```bash
sudo dd if=dist/openskylight-installer-amd64.iso of=/dev/sdX bs=4M status=progress
```

The installer runs **fully unattended**:

1. Partitions the entire disk with LVM (WARNING: wipes the disk)
2. Installs Debian 13 minimal
3. Sets hostname to `openskylight`
4. Enables SSH
5. Runs the `setup-linux.sh` **baked onto the ISO** with the app repo read
   from `wall.json` at build time (nothing is fetched at install time)
6. Reboots into the kiosk

The root password is **generated per build** and printed once in the build
log — there is no committed default. SSH in with it and change it:

```bash
ssh root@<wall-ip>
passwd
```

### Customizing the installer

Edit `installer/preseed.cfg` before building:

- **Timezone**: `d-i time/zone string US/Eastern`
- **Root password**: leave the `__OSL_ROOT_PASSWORD__` placeholder — the
  builder substitutes a per-build random one; set a literal only for a
  private build
- **Target disk**: `d-i partman-auto/disk string /dev/nvme0n1`
- **Kiosk URL mode**: change the late command to use `--kiosk-url` instead of `--appimage-repo`
- **AppImage repo**: change `app_repo` in `wall.json` (the builder reads it
  from there) to your fork

## Backup and restore

Backup and restore go through the app itself: **Settings → Backup & restore**
exports a versioned, secret-free JSON snapshot to a WebDAV folder (for example
Nextcloud), named for the wall and pruned to the newest 30 per wall; a restore
applies exactly what the export wrote. See `docs/multi-wall-sync.md` in the main
repo for the multi-wall flow. No backup tooling is pre-installed on the wall —
the raw-SQLite SSH scripts an earlier revision of this page documented were
rejected (a raw dump carries the parental PIN and pairing tokens in plaintext;
see ADR-0011 in the main repo) and are no longer shipped.

## File layout

```
iso/
├── build-live.sh              # Build the live-boot ISO
├── build-installer.sh         # Build the automated-install ISO
├── README.md                  # This file
├── live/                      # live-build configuration tree
│   ├── auto/config            # lb config options
│   ├── packages/
│   │   └── kiosk.list.chroot  # Packages to install in the image
│   ├── hooks/normal/
│   │   ├── 0100-surface-kernel.hook.chroot   # linux-surface repo + kernel
│   │   ├── 0200-kiosk-user.hook.chroot        # kiosk user, LightDM, session
│   │   └── 0300-system.hook.chroot            # SSH, firewall, payload dir
│   └── includes/              # Files placed in the image (scripts, AppImage)
└── installer/
    └── preseed.cfg            # debian-installer automated answers
```
