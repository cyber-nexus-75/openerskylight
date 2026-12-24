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
# For the live ISO:
sudo apt install live-build jq curl

# For the installer ISO:
sudo apt install xorriso genisoimage cpio gzip curl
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
- `openskylight-backup` / `openskylight-restore` pre-installed
- Secure Boot MOK package installed (enroll at first boot if Secure Boot is on)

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

Options:

```bash
./build-installer.sh --netinst https://cdimage.debian.org/.../debian-13.x.x-amd64-netinst.iso
./build-installer.sh --out /tmp/iso-output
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
5. Downloads and runs `setup-linux.sh --appimage-repo cyber-nexus-75/OpenSkyLight`
6. Reboots into the kiosk

Default root password: `openskylight` — **change it after install**:

```bash
ssh root@<wall-ip>
passwd
```

### Customizing the installer

Edit `installer/preseed.cfg` before building:

- **Timezone**: `d-i time/zone string US/Eastern`
- **Root password**: `d-i passwd/root-password password ...`
- **Target disk**: `d-i partman-auto/disk string /dev/nvme0n1`
- **Kiosk URL mode**: change the late command to use `--kiosk-url` instead of `--appimage-repo`
- **AppImage repo**: change `--appimage-repo cyber-nexus-75/OpenSkyLight` to your fork

## Backup and restore

Both ISOs ship with `openskylight-backup` and `openskylight-restore` pre-installed.
See the main repo README and `scripts/enable-backup.sh` for setting up a backup
server on your Proxmox host.

Quick start on a running wall:

```bash
# One-time setup (run as root on the wall):
curl -fsSL https://raw.githubusercontent.com/cyber-nexus-75/openerskylight/main/scripts/enable-backup.sh \
  | sudo -E OSL_BACKUP_SERVER=backup@your-proxmox-backup-server bash

# Authorize the printed SSH key on the backup server, then:
sudo -u kiosk systemctl --user enable --now openskylight-backup.timer

# Manual backup / restore:
sudo -u kiosk openskylight-backup
sudo -u kiosk openskylight-restore --list
sudo -u kiosk openskylight-restore
```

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
