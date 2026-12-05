#!/bin/bash
# Runs inside proot: TigerVNC X server on 127.0.0.1:5901 plus an XFCE session.
# Logging out of XFCE starts a fresh session; the desktop stops when Xvnc exits.
set -u
# Login environment for every app in the session (profile.d/nvm.sh puts node and the AI CLIs on PATH)
set +u; . /etc/profile; set -u
export DISPLAY=:1 XDG_RUNTIME_DIR=/tmp/runtime-dev02
mkdir -p "$XDG_RUNTIME_DIR" && chmod 700 "$XDG_RUNTIME_DIR"
rm -f /tmp/.X1-lock /tmp/.X11-unix/X1
Xtigervnc :1 -localhost -rfbport 5901 -SecurityTypes VncAuth -PasswordFile /home/dev02/.vnc/passwd \
    -geometry 1920x1080 -depth 24 -AlwaysShared -desktop "Canada Ubuntu" &
XPID=$!
for _ in $(seq 50); do [ -S /tmp/.X11-unix/X1 ] && break; sleep 0.2; done
while kill -0 "$XPID" 2>/dev/null; do
    dbus-launch --exit-with-session xfce4-session
    sleep 2
done
