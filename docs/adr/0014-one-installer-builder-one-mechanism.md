# One installer builder, one mechanism: the ISO-filesystem preseed

Two builders implemented the same job — stock Debian netinst in, preseeded
hybrid ISO out — with two mechanisms. `build-installer.sh` injected the
preseed into the initrd (a cpio repack that needs root for device nodes, which
is why it could never run on the build CT) and patched boot configs with sed,
which duplicated kernel arguments on re-runs. `build-installer-local.sh`
placed the preseed on the ISO filesystem and patched with
`patch-boot-config.py` — no root, idempotent — but carried maintainer-absolute
defaults (`/home/cybernexus/...`, `/tmp/osl-tools/root`), no download step, and
no documentation (the README documented only the other builder). The md5sum
refresh existed only in the local one; the EFI-image detection differed between
them.

The decision: one builder, `iso/build-installer.sh`, keeping the mechanism that
worked without root and produced the verified artifact — preseed on the ISO
filesystem, `patch-boot-config.py` for the boot configs (adds only missing
args, idempotent, keeps the ` ---` separator), md5sum.txt refreshed, BIOS +
UEFI El Torito detection covering both `efi.img` and `efiboot.img`, isohybrid
when available. The root-oriented builder's good parts are folded in: the
netinst download with `--netinst URL` / `NETINST_URL` and the `--out` flag.
Tool resolution is PATH first, then `XORRISO`/`ISOHYBRID`/`TOOLS_ROOT`
overrides for machines without root (an extracted-tools root whose lib dir is
added to `LD_LIBRARY_PATH`). `build-installer-local.sh` is deleted; the README
documents the single builder and the no-root tools path.

## Considered Options

- **Keep both builders, document both** (dropped). Two mechanisms for one job
  is the drift the review flagged; the initrd mechanism cannot even run on the
  machine that builds these ISOs.
- **Keep the initrd mechanism as the canonical one** (dropped). It needs root,
  and its sed patching duplicated args — the failure modes are in the
  mechanism, not the script quality.
- **Generate the builder from src/ like the Published scripts** (dropped for
  now). It is a maintainer tool, not a wall artifact; the suite now pins its
  shape (one mechanism, no machine-absolute paths) and its patcher's behavior
  instead.

## Consequences

- `tests/run.sh` gains `case_the_boot_patcher_adds_only_missing_args` (fixture
  grub/isolinux configs, patched twice, asserting exact output and no
  duplicate args), `case_the_installer_builder_is_one_mechanism` (no
  machine-absolute paths, no initrd repack, the -local file gone, `-h` works),
  and `case_the_app_repo_charset_guard_accepts_hyphens` (the guard pattern
  pinned verbatim plus its accept/reject behavior).
- The merged builder was run end-to-end on the build CT (no root) against the
  real Debian 13.8.0 netinst (SHA256 matched the official CD image sums) with
  extracted tools; the output ISO was verified with xorriso: El Torito BIOS +
  UEFI entries, isohybrid MBR with a bootable partition, `preseed.cfg` on the
  ISO filesystem carrying the per-build root password (no placeholder), the
  baked `setup-linux.sh` and `openskylight-install.env`, boot configs carrying
  `file=/cdrom/preseed.cfg` with no duplicate args, and md5sum.txt entries
  matching the baked files.
- The end-to-end run caught a real bug the static cases could not: the
  app_repo charset guard's bracket expression `*[!A-Za-z0-9_.-/]*` read `-` as
  the start of a `.`–`/` range, banning hyphens — every real repo name. Fixed
  by moving the hyphen last (`*[!A-Za-z0-9_./-]*`) and pinned by
  `case_the_app_repo_charset_guard_accepts_hyphens`, mutation-tested both
  directions.
- Suite: 535 passed, 0 failed.
