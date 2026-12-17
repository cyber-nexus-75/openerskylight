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

KIOSK_LAUNCHER="/usr/local/bin/openskylight-kiosk"

# The command the launcher runs. The browser is resolved on the target when the
# kiosk starts, not guessed here: a dry run on a laptop has no chromium, and the
# package that wins the install is not the same path on every port.
kiosk_exec_line() {
  if payload_mode_is browser; then
    printf 'chromium="$(command -v chromium || command -v chromium-browser)"\n'
    printf '[ -n "$chromium" ] || exit 1\n'
    printf 'exec "$chromium" --kiosk --noerrdialogs --disable-infobars --disable-session-crashed-bubble --touch-events=enabled --autoplay-policy=no-user-gesture-required %s' "$KIOSK_URL"
  else
    printf 'exec %s/openskylight.AppImage --kiosk' "$INSTALL_DIR"
  fi
}

kiosk_ensure_user() {
  case "$(fact kiosk_user)" in
    exists) return 0 ;;
  esac
  log "Creating kiosk user '$KIOSK_USER'"
  run useradd -m -s /bin/bash "$KIOSK_USER"
  run warn usermod -aG video,audio,input "$KIOSK_USER"
}

kiosk_write_launcher() {
  log "Writing kiosk launcher $KIOSK_LAUNCHER"
  write_file "$KIOSK_LAUNCHER" <<EOF
#!/bin/sh
$(kiosk_exec_line)
EOF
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
# DISPLAY and XAUTHORITY are written down because a unit is not started by the
# session: it is the :0 seat on both ports (see README), and without them a
# missing X is not a reported error but a restart loop every RestartSec.
kiosk_install_unit() {
  local unit_dir="/home/$KIOSK_USER/.config/systemd/user"
  run mkdir -p "$unit_dir"
  write_file "$unit_dir/openskylight-kiosk.service" <<EOF
[Unit]
Description=OpenSkyLight Kiosk
After=graphical-session.target

[Service]
Type=simple
Environment=DISPLAY=:0
Environment=XAUTHORITY=%h/.Xauthority
ExecStart=$KIOSK_LAUNCHER
Restart=always
RestartSec=3

[Install]
WantedBy=default.target
EOF
  # The group is the kiosk user's login group, which chown resolves on the
  # target: a plan has no business naming a group it cannot know.
  run chown -R "$KIOSK_USER:" "/home/$KIOSK_USER/.config"
  # Only these two decide whether the unit will ever start, so only these two
  # are fallback: the caller has an alternative supervisor. A unit left behind
  # after a failed enable would be a second supervisor beside the autostart
  # entry, so it goes with the failure.
  if ! run fallback loginctl enable-linger "$KIOSK_USER" \
    || ! run fallback systemctl --user --machine="$KIOSK_USER@.host" enable openskylight-kiosk.service; then
    run rm -f "$unit_dir/openskylight-kiosk.service"
    return 1
  fi
}

# The fallback supervisor: launched by the running session, so it inherits the
# X environment, but nothing restarts it.
kiosk_install_autostart() {
  local autostart_dir="/home/$KIOSK_USER/.config/autostart"
  run mkdir -p "$autostart_dir"
  write_file "$autostart_dir/openskylight.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=OpenSkyLight Kiosk
Exec=$KIOSK_LAUNCHER
EOF
  run chown -R "$KIOSK_USER:" "/home/$KIOSK_USER/.config"
}

kiosk_install_supervisor() {
  if kiosk_install_unit; then
    log "Kiosk supervised by systemd user unit openskylight-kiosk.service (Restart=always)"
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

# The interface: the kiosk user, the launcher, one supervisor, the autologin
# entry, and the group that lets the account log in without a password prompt.
install_kiosk_session() {
  kiosk_ensure_user
  kiosk_hand_over_payload
  kiosk_write_launcher
  kiosk_install_supervisor
  kiosk_write_autologin
  run groupadd -f autologin
  run warn usermod -aG autologin "$KIOSK_USER"
}
