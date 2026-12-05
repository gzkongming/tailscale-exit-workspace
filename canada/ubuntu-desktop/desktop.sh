#!/bin/sh
# Manage the Ubuntu XFCE desktop (VNC on 127.0.0.1:5901). Usage: desktop.sh start|stop|restart|status
D="$(cd "$(dirname "$0")" && pwd)"
PIDFILE="$D/desktop.pid"
LOG="$D/desktop.log"

# The PID file survives a container restart, when its PID may belong to another program;
# a reaper that died stays a zombie (PID 1 never reaps), whose cmdline is empty
running() {
    [ -f "$PIDFILE" ] || return 1
    pid=$(cat "$PIDFILE")
    kill -0 "$pid" 2>/dev/null || return 1
    [ "$( { tr '\0' '\n' < "/proc/$pid/cmdline" | sed -n 2p; } 2>/dev/null)" = "$D/reaper.py" ]
}
# 5901 = 0x170D on 127.0.0.1, state 0A = LISTEN
listening() { grep -q ' 0100007F:170D 00000000:0000 0A ' /proc/net/tcp; }

start() {
    if running; then echo "desktop already running (pid $(cat "$PIDFILE"))"; return 0; fi
    setsid nohup python3 "$D/reaper.py" "$D/enter.sh" -u /usr/local/bin/desktop-session.sh > "$LOG" 2>&1 < /dev/null &
    echo $! > "$PIDFILE"
    for _ in $(seq 30); do listening && { echo "desktop started, VNC on 127.0.0.1:5901"; return 0; }; sleep 1; done
    echo "VNC did not start, see $LOG" >&2; return 1
}

stop() {
    if running; then kill -TERM -- "-$(cat "$PIDFILE")" 2>/dev/null; sleep 2; fi
    rm -f "$PIDFILE"; echo "desktop stopped"
}

case "${1:-status}" in
    start) start ;;
    stop) stop ;;
    restart) stop; start ;;
    status) if running && listening; then echo "running (pid $(cat "$PIDFILE")), VNC on 127.0.0.1:5901"; else echo "not running"; exit 1; fi ;;
    *) echo "usage: $0 start|stop|restart|status" >&2; exit 2 ;;
esac
