# An explicit payload on every port

A **bring-up** has to be told what the device should display, so every **port** requires exactly one of `--appimage`, `--appimage-repo` or `--kiosk-url`. The Arch **port** previously defaulted to the latest release of the fork's `OpenSkyLight` repo when given no payload flag; unifying the **flow** removed that default, and the question is whether to restore it on both **ports** or keep the requirement explicit.

**Status**: proposed

**Considered options**

- Require a payload everywhere (current state). An operator states intent once, and a device is never pointed at a repo they did not name.
- Default to the fork's latest release on both **ports**. One command on a fresh machine, at the cost of a **bring-up** that silently installs whatever that repo last published.
