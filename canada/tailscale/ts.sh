#!/bin/sh
# Userspace-networking Tailscale exit node for this container (no root, no /dev/net/tun).
# Usage: ts.sh start|stop|restart|status|up
D="$(cd "$(dirname "$0")" && pwd)"
SOCK="$D/tailscaled.sock"
PIDFILE="$D/tailscaled.pid"
LOG="$D/tailscaled.log"

ts() { "$D/tailscale" --socket="$SOCK" "$@"; }
# PID 1 here never reaps, so a dead tailscaled stays a zombie and `kill -0` would still succeed.
# The PID file also survives a container restart, when its PID may belong to another program.
running() {
    [ -f "$PIDFILE" ] || return 1
    pid=$(cat "$PIDFILE")
    st=$(awk '{print $3}' "/proc/$pid/stat" 2>/dev/null)
    [ -n "$st" ] && [ "$st" != Z ] || return 1
    [ "$( { tr '\0' '\n' < "/proc/$pid/cmdline" | head -n 1; } 2>/dev/null)" = "$D/tailscaled" ]
}

start() {
    if running; then echo "tailscaled already running (pid $(cat "$PIDFILE"))"; return 0; fi
    rm -f "$SOCK"
    setsid nohup "$D/tailscaled" --tun=userspace-networking --statedir="$D/state" --socket="$SOCK" \
        --port=41641 --no-logs-no-support > "$LOG" 2>&1 < /dev/null &
    echo $! > "$PIDFILE"
    for _ in $(seq 20); do [ -S "$SOCK" ] && { echo "tailscaled started (pid $!)"; return 0; }; sleep 1; done
    echo "tailscaled did not start, see $LOG" >&2; return 1
}

stop() {
    if running; then kill -TERM "$(cat "$PIDFILE")"; sleep 2; fi
    rm -f "$PIDFILE"; echo "tailscaled stopped"
}

case "${1:-status}" in
    start) start ;;
    stop) stop ;;
    restart) stop; start ;;
    status) running || { echo "tailscaled not running"; exit 1; }; ts status ;;
    # First-time login; prints the auth URL. Settings persist in state/ afterwards.
    up) ts up --advertise-exit-node --hostname=mtl-exit --accept-dns=false --timeout=20s ;;
    *) echo "usage: $0 start|stop|restart|status|up" >&2; exit 2 ;;
esac
