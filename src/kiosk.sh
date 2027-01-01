# shellcheck shell=bash
#
# The Kiosk session: everything between "this machine has an X11 session and an
# active display manager" and "the display comes up on its own and comes back
# after a crash". Concatenated after the flow by build.sh, because it reads
# facts the flow records and crosses the flow's side-effect seam.
#
# install_kiosk_session is the interface. It reads the facts the preflight
# recorded and the payload mode, and performs the session: the kiosk user, the
# launcher, one supervisor, and the autologin entry. No caller decides which
# display manager or which supervisor to use, and nothing here prints a value
# the run would not produce: a step that cannot be described is skipped by name,
# and a step whose value only the target machine can know resolves it there.

KIOSK_LAUNCHER="$WALL_LAUNCHER"

# The command the launcher runs. The browser is resolved on the target when the
# kiosk starts, not guessed here: a dry run on a laptop has no chromium, and the
# package that wins the install is not the same path on every port.
kiosk_exec_line() {
  if payload_mode_is browser; then
    printf 'chromium="$(command -v chromium || command -v chromium-browser)"\n'
    printf '[ -n "$chromium" ] || exit 1\n'
    printf 'exec "$chromium" --kiosk --noerrdialogs --disable-infobars --disable-session-crashed-bubble --touch-events=enabled --autoplay-policy=no-user-gesture-required %s' "$KIOSK_URL"
  else
    kiosk_payload_exec_lines
  fi
}

# The AppImage branch of the launcher, and the rollback the wall's comments have
# always described: a payload that is not an AppImage — a .deb an update handed
# over, a half-written download — is never exec'd. The launcher says so in the
# journal ("not an AppImage", the line openskylight-admin status tells the
# operator to grep), restores the rollback copy the payload step and the admin
# helper keep in step, and exits non-zero when there is no valid copy. The ELF
# magic is wall.json's declaration, the same one the admin helper's elf_ok
# compares, so the two tests cannot drift apart.
kiosk_payload_exec_lines() {
  local payload="$INSTALL_DIR/$WALL_PAYLOAD_FILE"
  printf 'payload="%s"\n' "$payload"
  printf 'rollback="%s"\n' "$payload$WALL_ROLLBACK_SUFFIX"
  printf 'elf_magic="%s"\n' "$WALL_ELF_MAGIC"
  cat <<'LAUNCHER'
elf() { [ "$(head -c 4 "$1" 2>/dev/null | od -An -tx1 | tr -d ' \n')" = "$elf_magic" ]; }
if ! elf "$payload"; then
  echo "not an AppImage: $payload; restoring the rollback copy" >&2
  payload="$rollback"
  if ! elf "$payload"; then
    echo "not an AppImage: $payload; no rollback copy to restore" >&2
    exit 1
  fi
fi
exec "$payload" --kiosk
LAUNCHER
}

kiosk_ensure_user() {
  case "$(fact kiosk_user)" in
    exists) return 0 ;;
  esac
  log "Creating kiosk user '$KIOSK_USER'"
  run useradd -m -s /bin/bash "$KIOSK_USER"
  run warn usermod -aG video,audio,input "$KIOSK_USER"
}

# The authority file belongs to the session manager, not to this flow: LightDM
# leaves it in $HOME, GDM under the user's runtime directory. The unit names one
# as a default, so a file that is not there gives way to the one that is —
# resolved here, where only the target can answer.
kiosk_authority_lines() {
  printf '%s\n' '# The display belongs to the session, not to this flow. A Wayland session'
  printf '%s\n' '# gives Xwayland a display number that is not :0 and an authority file with a'
  printf '%s\n' '# random name, and a unit started at boot has neither until the session'
  printf '%s\n' '# imports them, which every desktop does on login. So they are read from the'
  printf '%s\n' '# user manager rather than written down here.'
  printf '%s\n' '# The user manager is the only source that knows this session: an inherited or'
  printf '%s\n' '# guessed value is overridden whenever the manager has one, because on a machine'
  printf '%s\n' '# with several sessions another session also owns an X socket.'
  printf '%s\n' 'for _osl_var in DISPLAY XAUTHORITY WAYLAND_DISPLAY; do'
  printf '%s\n' '  _osl_val="$(systemctl --user show-environment 2>/dev/null | sed -n "s/^${_osl_var}=//p")"'
  printf '%s\n' '  if [ -n "$_osl_val" ]; then export "${_osl_var}=${_osl_val}"; fi'
  printf '%s\n' 'done'
  printf '%s\n' '# Last resort when the manager has nothing: the conventional paths.'
  printf '%s\n' 'if [ -z "${XAUTHORITY:-}" ] || [ ! -r "${XAUTHORITY:-/nonexistent}" ]; then'
  printf '%s\n' '  for candidate in "$HOME/.Xauthority" "${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/gdm/Xauthority"; do'
  printf '%s\n' '    if [ -r "$candidate" ]; then XAUTHORITY="$candidate"; export XAUTHORITY; break; fi'
  printf '%s\n' '  done'
  printf '%s\n' 'fi'
}

kiosk_write_launcher() {
  log "Writing kiosk launcher $KIOSK_LAUNCHER"
  # The content is built in a subshell here, which is why the run record is a
  # file: an append made on the right of a pipe lands in a copy the run discards,
  # and the launcher is the one write the unit and the autostart entry both run.
  {
    printf '#!/bin/sh\n'
    kiosk_authority_lines
    kiosk_exec_line
    printf '\n'
  } | write_file "$KIOSK_LAUNCHER"
  run chmod 755 "$KIOSK_LAUNCHER"
}

# The app updates itself: it downloads the next release and replaces its own
# AppImage in place, writing the new one beside it. The payload step installed
# that file as root and the kiosk runs as the kiosk user, so a root-owned install
# directory is an updater that fails to write — the display then stays on
# whatever version was installed here, silently.
#
# The handover belongs where the account exists, which is this step: the payload
# step runs before the kiosk user may be created, and a second writer would let
# the two disagree about whose account an update lands in. A run that resolved no
# payload has nothing to hand over, and the payload step has already said so by
# name — the fact is what this reads, not a path it hopes is there.
kiosk_hand_over_payload() {
  [ "$(fact payload)" = ready ] || return 0
  log "Handing $INSTALL_DIR to '$KIOSK_USER' so the app can replace its own AppImage"
  run chown -R "$KIOSK_USER:" "$INSTALL_DIR"
}

# The default supervisor. A user unit gives Restart=always, which the XDG
# autostart entry below cannot, so it is tried first.
#
# The unit names no display on purpose. A unit is not started by the session, so
# a value written down here is a guess: on a Wayland session Xwayland's display
# is not :0 and its authority file is randomly named, and a hardcoded :0 starts
# the app on an X server nobody displays. ExecStartPre waits for the session to
# publish one and the launcher reads it from the user manager, so Restart=always
# covers a first run that is still too early.
# The unit's content, emitted pure so the live-image generator
# (iso/generate-live.sh) can bake the same bytes into the image's includes —
# one writer for what the supervisor unit says, whether a flowed install writes
# it or a live build places it.
kiosk_unit_lines() {
  cat <<EOF
[Unit]
Description=OpenSkyLight Kiosk
After=graphical-session.target

[Service]
Type=simple
; The display is the session's, not this unit's: on a Wayland session the
; Xwayland display is not :0 and its authority file is randomly named, so the
; launcher reads both from the user manager. This waits for them to appear, which
; is after login; Restart=always covers a run that starts before that.
ExecStartPre=/bin/sh -c 'for i in \$(seq 1 300); do systemctl --user show-environment 2>/dev/null | grep -q "^DISPLAY=" && exit 0; sleep 2; done; exit 1'
ExecStart=$KIOSK_LAUNCHER
Restart=always
RestartSec=3

[Install]
WantedBy=default.target
EOF
}

kiosk_install_unit() {
  local unit_dir="/home/$KIOSK_USER/.config/systemd/user"
  run mkdir -p "$unit_dir"
  # Process substitution, not a pipe: write_file must run in this shell so a
  # fatal write still dies the run (a pipe would strand die in a subshell).
  write_file "$unit_dir/$WALL_UNIT" < <(kiosk_unit_lines)
  # The group is the kiosk user's login group, which chown resolves on the
  # target: a plan has no business naming a group it cannot know.
  run chown -R "$KIOSK_USER:" "/home/$KIOSK_USER/.config"
  # Only these two decide whether the unit will ever start, so only these two
  # are fallback: the caller has an alternative supervisor. A unit left behind
  # after a failed enable would be a second supervisor beside the autostart
  # entry, so it goes with the failure.
  if ! run fallback loginctl enable-linger "$KIOSK_USER" \
    || ! run fallback systemctl --user --machine="$KIOSK_USER@.host" enable "$WALL_UNIT"; then
    run rm -f "$unit_dir/$WALL_UNIT"
    return 1
  fi
}

# The fallback supervisor: launched by the running session, so it inherits the
# X environment, but nothing restarts it.
# The fallback supervisor's entry, emitted pure for the same reason as
# kiosk_unit_lines: the live-image generator bakes these bytes too.
kiosk_autostart_lines() {
  cat <<EOF
[Desktop Entry]
Type=Application
Name=OpenSkyLight Kiosk
Exec=$KIOSK_LAUNCHER
EOF
}

kiosk_install_autostart() {
  local autostart_dir="/home/$KIOSK_USER/.config/autostart"
  run mkdir -p "$autostart_dir"
  write_file "$autostart_dir/openskylight.desktop" < <(kiosk_autostart_lines)
  run chown -R "$KIOSK_USER:" "/home/$KIOSK_USER/.config"
}

kiosk_install_supervisor() {
  if kiosk_install_unit; then
    log "Kiosk supervised by systemd user unit $WALL_UNIT (Restart=always)"
  else
    log "Systemd user unit could not be enabled; falling back to XDG autostart for '$KIOSK_USER'"
    kiosk_install_autostart
  fi
}

# One writer per display manager. The function's existence is the capability, so
# autologin_writer_exists is the only membership test in the flow: a port no
# longer declares which managers it supports, and the flow's writers are what it
# can actually configure.
write_autologin_lightdm() {
  local user="$1" session="$2"
  log "Configuring LightDM autologin"
  log "Autologin session: $session"
  run mkdir -p /etc/lightdm/lightdm.conf.d
  write_file /etc/lightdm/lightdm.conf.d/70-openskylight-kiosk.conf <<EOF
[Seat:*]
autologin-user=$user
autologin-user-timeout=0
autologin-session=$session
EOF
}

write_autologin_sddm() {
  local user="$1" session="$2"
  log "Configuring SDDM autologin"
  log "Autologin session: $session"
  run mkdir -p /etc/sddm.conf.d
  write_file /etc/sddm.conf.d/70-openskylight-kiosk.conf <<EOF
[Autologin]
User=$user
Session=$session
EOF
}

# GDM keeps a single file and offers no drop-in directory, so its entry is
# merged into the existing [daemon] section rather than replacing the file: the
# [security] and [debug] sections beside it belong to whoever runs this machine.
#
# These are the paths on the machine being configured, so they go through the
# machine seam rather than through an override of their own: a fixture machine
# answers them from its own tree, the way it answers every other question about
# the machine.
GDM_CUSTOM_CONF=/etc/gdm/custom.conf
ACCOUNTS_SERVICE_DIR=/var/lib/AccountsService/users

# The whole file as it must end up: our keys immediately under [daemon], any
# AutomaticLogin*/FallbackSession already there dropped so they cannot contradict
# them, and every other line and section kept in place. A file with no [daemon]
# section gets one appended, and so does a missing file; the reader is GKeyFile,
# so position does not matter.
#
# FallbackSession is what makes autologin land in the X11 session: GDM prefers
# the session accountsservice remembers for the account and falls back to this
# one, so a stale or missing record cannot put the kiosk in a Wayland session
# that has no DISPLAY for the unit.
gdm_merge() {
  awk -v user="$1" -v session="$2" '
    { line = $0 }
    line ~ /^[[:space:]]*\[/ {
      section = tolower(line)
      gsub(/[^a-z0-9]/, "", section)
      in_daemon = (section == "daemon")
      print line
      if (in_daemon) {
        print "AutomaticLoginEnable=True"
        print "AutomaticLogin=" user
        print "FallbackSession=" session
        saw_daemon = 1
      }
      next
    }
    in_daemon && line ~ /^[[:space:]]*AutomaticLogin(Enable)?[[:space:]]*=/ { next }
    in_daemon && line ~ /^[[:space:]]*FallbackSession[[:space:]]*=/ { next }
    { print line }
    END {
      if (!saw_daemon) {
        print ""
        print "[daemon]"
        print "AutomaticLoginEnable=True"
        print "AutomaticLogin=" user
        print "FallbackSession=" session
      }
    }
  '
}

# GDM reads the account's session from accountsservice, not from its own
# configuration, so the kiosk account is given the probed session there. Both
# keys are written because that is the pair the session picker leaves behind,
# and a box without the daemon treats an unread file as no answer, not as a
# wrong one.
gdm_pin_session() {
  local user="$1" session="$2"
  run mkdir -p "$ACCOUNTS_SERVICE_DIR"
  write_file "$ACCOUNTS_SERVICE_DIR/$user" <<EOF
[User]
Session=$session
XSession=$session
EOF
  # The file is not enough on its own: accounts-daemon caches what it read, and
  # GDM asks the daemon, not the file. Without the reload a kiosk account that
  # logged into a Wayland session once keeps being offered that session, and the
  # FallbackSession above never applies. Not fatal: a machine without the daemon
  # reads the file directly.
  run warn systemctl try-restart accounts-daemon
}

write_autologin_gdm() {
  local user="$1" session="$2" merged
  log "Configuring GDM autologin"
  log "Autologin session: $session"
  run mkdir -p "${GDM_CUSTOM_CONF%/*}"
  # Captured before the write: write_file truncates its destination, and the
  # merge reads that same file. The read goes through the machine seam, so a
  # fixture machine merges into the conf its case supplied rather than into this
  # host's, and a machine with no such file merges into nothing.
  merged="$(machine read "$GDM_CUSTOM_CONF" | gdm_merge "$user" "$session")"
  write_file "$GDM_CUSTOM_CONF" <<EOF
$merged
EOF
  gdm_pin_session "$user" "$session"
}

# Ubuntu's manager is gdm3: the same file and the same keys, and the probe names
# a manager after the unit it found, so one writer answers to both names.
write_autologin_gdm3() { write_autologin_gdm "$@"; }

autologin_writers() { compgen -A function | sed -n 's/^write_autologin_//p' | sort | tr '\n' ' ' | sed 's/ *$//'; }

autologin_writer_exists() { declare -F "write_autologin_${1//-/_}" >/dev/null 2>&1; }

write_autologin() {
  local dm="$1" user="$2" session="$3" writer="write_autologin_${1//-/_}"
  autologin_writer_exists "$dm" \
    || die "no autologin writer for '$dm' (this flow writes: $(autologin_writers))"
  "$writer" "$user" "$session"
}

# The entry is for the display manager that is actually running, the one the
# preflight found active. A machine with no active manager, or with one this
# flow has no writer for, gets no entry and a line saying so — never a manager
# name the machine does not have. The preflight has already reported that as a
# check record, so this is the plan agreeing with it rather than guessing.
kiosk_write_autologin() {
  local session dm
  session="$(fact x11_session)"
  dm="$(fact display_manager)"
  # A declined entry is a step the run did not take, so it is recorded as one and
  # the summary can say what the operator still has to do by hand.
  if [ -z "$session" ]; then
    skip "the autologin entry: no X11 session found"
    return 0
  fi
  if [ -z "$dm" ]; then
    skip "the autologin entry: no display manager active"
    return 0
  fi
  if ! autologin_writer_exists "$dm"; then
    skip "the autologin entry: no writer for $dm (this flow writes: $(autologin_writers))"
    return 0
  fi
  write_autologin "$dm" "$KIOSK_USER" "$session"
}

# A kiosk must never lock itself. GNOME locks a session on idle, and an account
# created without a password cannot satisfy the lock screen, so the display would
# sit asking for a password nobody has until someone reboots it. This runs in the
# session at login and turns locking off for this account only; the app owns the
# sleep behaviour (its own sleep schedule and screensaver), not the desktop.
kiosk_write_nolock_autostart() {
  local dir="/home/$KIOSK_USER/.config/autostart"
  # The question goes through the machine seam like every other look at the host,
  # so a fixture can answer it: `command -v` here reads the machine the run is
  # running on rather than the one it is bringing up, which is green on a CI
  # runner that happens to have gsettings and false on a fresh install.
  if [ -z "$(machine command gsettings)" ]; then
    log "No gsettings on this machine; leaving the screen lock alone"
    return 0
  fi
  run mkdir -p "$dir"
  write_file "$dir/osl-disable-screen-lock.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=OpenSkyLight: keep the kiosk unlocked
Comment=A kiosk account has no password to satisfy a lock screen with
Exec=sh -c 'gsettings set org.gnome.desktop.screensaver lock-enabled false; gsettings set org.gnome.desktop.screensaver idle-activation-enabled false; gsettings set org.gnome.desktop.session idle-delay 0; gsettings set org.gnome.desktop.lockdown disable-lock-screen true'
X-GNOME-Autostart-enabled=true
NoDisplay=true
EOF
  run chown -R "$KIOSK_USER:" "$dir"
}

# The interface: the kiosk user, the launcher, one supervisor, the autologin
# entry, and the group that lets the account log in without a password prompt.
install_kiosk_session() {
  kiosk_ensure_user
  kiosk_hand_over_payload
  kiosk_write_launcher
  kiosk_install_supervisor
  kiosk_write_nolock_autostart
  kiosk_write_autologin
  run groupadd -f autologin
  run warn usermod -aG autologin "$KIOSK_USER"
}
