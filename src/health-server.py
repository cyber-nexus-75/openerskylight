#!/usr/bin/env python3
# The wall's own health endpoint: a read-only status page for the machine that
# monitors the monitor. Generated into scripts/openskylight-health by build.sh,
# which inlines wall.json's facts as WALL_* constants ahead of this file —
# edit this file and wall.json, not the generated artifact.
#
# The app answers /api/health on the companion port only while it runs, and
# only when the companion web app is enabled in its settings — so a wall that
# is off, or whose display is crash-looping, answers nothing at all, which is
# exactly when a monitor needs an answer. This server stays up independently:
# it runs as the kiosk user in its own user unit, started at boot through
# linger, so it does not depend on the display session, and it answers on the
# declared health port with the wall's own facts.
#
#   GET /health   JSON facts plus a status code a monitor can alert on:
#                 200 only when the display unit is active and its process is
#                 alive; 503 otherwise, with the facts that explain why.
#   GET /         one line pointing at /health
#
# Read-only, no authentication, no secrets: the same LAN threat model as the
# companion port (see SECURITY.md). It runs as `kiosk`, not root — the worst a
# compromise of this server yields is the kiosk account, and it reads nothing
# the kiosk account could not read anyway.
#
# Every probe is failure-tolerant: a fact that cannot be read is reported as
# "unknown" rather than taking the endpoint down with it. A wall in browser
# mode (--kiosk-url) has no AppImage, so an absent payload is reported as
# "present": false and is not a failure — the display unit and its process are
# the signal in both modes.
#
# Configuration, all optional, by environment; every default is a wall.json
# declaration (WALL_*), inlined by build.sh so the server cannot drift from
# the wall's declared layout:
#   OSL_HEALTH_BIND     address to bind (default 0.0.0.0)
#   OSL_HEALTH_PORT     port (default WALL_HEALTH_PORT)
#   OSL_HEALTH_UNIT     display unit to watch (default WALL_UNIT)
#   OSL_HEALTH_PAYLOAD  AppImage to describe (default WALL_INSTALL_DIR/WALL_PAYLOAD_FILE)
#   OSL_HEALTH_APP_URL  the app's own health URL, reported as a fact
#                       (default http://127.0.0.1:WALL_COMPANION_PORT/api/health;
#                       empty disables)

import hashlib
import json
import os
import socket
import subprocess
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

# The WALL_* names are defined by the generated header build.sh inlines from
# wall.json; running this source file directly (without the header) is not
# supported — the published artifact is scripts/openskylight-health.
BIND = os.environ.get("OSL_HEALTH_BIND", "0.0.0.0")
PORT = int(os.environ.get("OSL_HEALTH_PORT", str(WALL_HEALTH_PORT)))
UNIT = os.environ.get("OSL_HEALTH_UNIT", WALL_UNIT)
PAYLOAD = os.environ.get("OSL_HEALTH_PAYLOAD", WALL_INSTALL_DIR + "/" + WALL_PAYLOAD_FILE)
APP_URL = os.environ.get(
    "OSL_HEALTH_APP_URL", "http://127.0.0.1:%d/api/health" % WALL_COMPANION_PORT
)

ELF_MAGIC = bytes.fromhex(WALL_ELF_MAGIC)
UNKNOWN = "unknown"


def _run(argv, timeout=5):
    """One probe command. stdout whatever the exit code — `is-active` answers
    'inactive' with exit 3, which is an answer, not a failure. No output at all
    (a unit that does not exist, a command that is missing) answers None."""
    try:
        out = subprocess.run(argv, capture_output=True, text=True, timeout=timeout)
        return out.stdout.strip() or None
    except (OSError, subprocess.SubprocessError):
        return None


def probe_wall():
    facts = {"host": socket.gethostname(), "uptime_seconds": UNKNOWN, "time_synced": UNKNOWN}
    try:
        with open("/proc/uptime") as f:
            facts["uptime_seconds"] = int(float(f.read().split()[0]))
    except (OSError, ValueError, IndexError):
        pass
    sync = _run(["timedatectl", "show", "-p", "NTPSynchronized", "--value"])
    if sync is not None:
        facts["time_synced"] = sync == "yes"
    return facts


def probe_app_health():
    try:
        with urllib.request.urlopen(APP_URL, timeout=3) as r:
            return json.loads(r.read().decode())
    except (OSError, ValueError):
        return "unreachable"


def probe_display():
    facts = {
        "unit": UNKNOWN,
        "restarts": UNKNOWN,
        "pid": None,
        "pid_alive": False,
        "app_health": UNKNOWN,
    }
    state = _run(["systemctl", "--user", "is-active", UNIT])
    if state is not None:
        facts["unit"] = state
    restarts = _run(["systemctl", "--user", "show", "-p", "NRestarts", "--value", UNIT])
    if restarts is not None and restarts.isdigit():
        facts["restarts"] = int(restarts)
    pid = _run(["systemctl", "--user", "show", "-p", "MainPID", "--value", UNIT])
    if pid is not None and pid.isdigit():
        facts["pid"] = int(pid)
        facts["pid_alive"] = facts["pid"] > 0 and os.path.exists("/proc/%d" % facts["pid"])
    if APP_URL:
        facts["app_health"] = probe_app_health()
    return facts


# The payload is ~169 MB; hashing it on every poll would be disk I/O a monitor
# does not need. The sha is recomputed only when the file changes (size or
# mtime), and served from this cache in between.
_sha_cache = {"key": None, "sha": None}


def probe_payload():
    facts = {"present": False, "path": PAYLOAD}
    try:
        st = os.stat(PAYLOAD)
    except OSError:
        return facts
    facts["present"] = True
    facts["size"] = st.st_size
    facts["mtime"] = int(st.st_mtime)
    key = (st.st_size, st.st_mtime_ns)
    if _sha_cache["key"] != key:
        try:
            h = hashlib.sha256()
            with open(PAYLOAD, "rb") as f:
                for chunk in iter(lambda: f.read(1 << 20), b""):
                    h.update(chunk)
            _sha_cache["key"] = key
            _sha_cache["sha"] = h.hexdigest()
        except OSError:
            pass
    facts["sha256"] = _sha_cache["sha"] if _sha_cache["key"] == key else UNKNOWN
    try:
        with open(PAYLOAD, "rb") as f:
            facts["elf"] = f.read(4) == ELF_MAGIC
    except OSError:
        facts["elf"] = UNKNOWN
    return facts


def verdict(display):
    """The one decision a monitor alerts on. Pure: every branch is testable
    without a machine. 200 only for a display that is genuinely up."""
    state = display.get("unit")
    if state == "active":
        if display.get("pid_alive"):
            return "ok", 200
        # Active on paper with no live process: the restart window of a
        # crash-loop, which Restart=always is currently carrying.
        return "degraded", 503
    if state in ("activating", "deactivating"):
        return "degraded", 503
    if state in ("inactive", "failed"):
        return "down", 503
    return "unknown", 503


def gather():
    display = probe_display()
    status, code = verdict(display)
    return code, {
        "status": status,
        "wall": probe_wall(),
        "display": display,
        "payload": probe_payload(),
    }


class Handler(BaseHTTPRequestHandler):
    def _send(self, code, body, content_type):
        data = body.encode()
        self.send_response(code)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        path = self.path.partition("?")[0]
        if path == "/health":
            code, facts = gather()
            self._send(code, json.dumps(facts, indent=2, sort_keys=True) + "\n", "application/json")
        elif path == "/":
            self._send(200, "openskylight wall health — GET /health for JSON facts\n", "text/plain")
        else:
            self._send(404, "not found — try /health\n", "text/plain")

    def do_POST(self):
        self._send(405, "read-only endpoint\n", "text/plain")

    def log_message(self, fmt, *args):
        # A monitor polls every minute; the request log would be 1400 journal
        # lines a day. systemd already records the unit's starts and stops.
        pass


def main():
    server = ThreadingHTTPServer((BIND, PORT), Handler)
    print("openskylight-health: listening on %s:%d, watching unit %s" % (BIND, PORT, UNIT), flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
