# shellcheck shell=bash
# latest_appimage_url — one writer for a security-relevant parse.
#
# Read a GitHub "releases/latest" body on stdin and print the
# browser_download_url of its first .AppImage asset — https only, or
# nothing. The URL is later fetched and, on a wall, installed and executed
# as root, so the scheme policy is part of the answer: plain http is
# refused everywhere.
#
# The Flow, the admin helper and the live-ISO builder each answered this
# question with their own regex and their own scheme acceptance — the helper
# accepted http, the builder matched on the asset name — and real bugs hid
# in the differences. They now share this module: build.sh inlines it into
# the Port scripts and the admin helper, and iso/build-live.sh sources it.
# It is a pure parse, not a Flow-seam procedure: it asks the Machine
# nothing, so the helper stays a non-consumer of the seam (GLOSSARY Admin).
latest_appimage_url() {
  grep -oE '"browser_download_url":[[:space:]]*"https:[^"]+\.AppImage"' \
    | head -n 1 \
    | sed -E 's/.*"(https:[^"]+)"$/\1/'
}
