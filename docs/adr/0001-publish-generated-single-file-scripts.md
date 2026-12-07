# Publish generated single-file scripts

Provisioning a Surface can mean getting one file onto a machine that has nothing but a shell, so each **port** has to be runnable on its own. Keeping a whole copy of the **flow** inside each one cost more than it saved: a security fix had to be landed twice (`470e54f` for Debian, `adbe564` for Arch), and three flow-level features reached only the Debian port (`d227f6c`). The **flow** now lives in `src/flow.sh`, each **port** supplies an **adapter**, and `build.sh` concatenates them into `setup-linux.sh` and `setup-cachyos.sh`, which stay checked in and are what operators run. CI regenerates them and fails on any difference, so the published files cannot drift from `src/`.

**Status**: accepted

**Considered options**

- Two hand-maintained copies plus a drift test. The copies stay the source of truth, so they diverge anyway; the test only scolds after the fact.
- A sourced library fetched at run time. Breaks the single-file promise, and adds a network fetch to the one moment the device may not have a working network.

**Consequences**

- `setup-*.sh` are read-only: an edit there is erased by the next build. The generated header says so.
- The **adapter** seam is nine hooks (`adapter_guard`, `adapter_add_surface_repo`, `adapter_install_surface_kernel`, `adapter_install_package`, `adapter_secure_boot_state`, `adapter_mok_notice`, `adapter_install_appimage_runtime`, `adapter_install_browser`, `adapter_configure_autologin`). A tenth port would supply only those.
