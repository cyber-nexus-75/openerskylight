# OpenSkyLight Linux Kiosk

Vocabulary for turning a Microsoft Surface into a wall-mounted OpenSkyLight display: one device, one bring-up, one kiosk.

## The device

**Kiosk**:
A Surface device that boots straight into the OpenSkyLight display, with no login prompt and no way for a passer-by to leave the app.
_Avoid_: appliance, kiosk mode, terminal

**Kiosk user**:
The unprivileged account the device logs into automatically to run the **kiosk**. It never holds administrative rights.
_Avoid_: display user, guest, kiosk account

**Kiosk session**:
The single X11 session belonging to the **kiosk user**, started by the display manager and restarted on its own if the display crashes.
_Avoid_: desktop, autologin, seat

**Payload**:
The OpenSkyLight experience the **kiosk** presents. Either a build running on the device, or a **kiosk URL**.
_Avoid_: app, content, target, artifact

**Kiosk URL**:
The address of a **payload** hosted on another machine, shown in a fullscreen browser instead of a local build.
_Avoid_: server mode, remote URL, companion

**Companion web app**:
The phone-facing web experience the app itself serves on the LAN. It is not a **payload**; it is a second surface of the same app.
_Avoid_: companion, mobile app, admin UI

**Surface support**:
What a stock distribution cannot give the device: the **Surface kernel** and the touch and pen drivers.
_Avoid_: drivers, hardware enablement, quirks

**Surface kernel**:
The linux-surface build of the kernel. Without it the touchscreen and pen do not work at all.
_Avoid_: custom kernel, patched kernel, surface-linux

**MOK enrollment**:
The one-time on-screen confirmation at reboot that lets the **Surface kernel** load while Secure Boot stays on. An operator types a one-time password by hand at the machine.
_Avoid_: key signing, MokManager, Secure Boot setup

## The bring-up

**Bring-up**:
One run that turns a freshly installed distribution into a **kiosk**: **Surface support**, the **payload**, the **kiosk session**, and the firewall opening the **companion web app**.
_Avoid_: install, setup, provisioning

**Port**:
The bring-up for one distribution family. There are two: Debian/Ubuntu and CachyOS/Arch. A **port** is the thing an operator runs.
_Avoid_: variant, build, edition, flavor

**Flow**:
The part of a **port** that is the same everywhere: which arguments it accepts, what it refuses, the order of steps, and what it prints.
_Avoid_: pipeline, logic, core, engine

**Adapter**:
The part of a **port** that knows one distribution's package manager, repository setup, bootloader and display manager. Changing the **adapter** changes the platform and nothing else.
_Avoid_: driver, backend, plugin, shim

**Plan**:
The ordered list of actions a **bring-up** would perform, printed instead of performed.
_Avoid_: dry run, preview, simulation, diff

**Plan record**:
One action in a **plan**, in the form a test compares. A **plan** is made of **plan records**.
_Avoid_: log line, trace, event

**Skip**:
An operator's instruction to leave one step out of a **bring-up**, for a device that is already partway there.
_Avoid_: override, disable, opt-out
