#!/bin/bash
# Copy this canada/ directory to the rootless exit-node container (~/canada-src) and run
# bootstrap.sh there. check runs directly; other stages run detached on the container
# (a dropped SSH session doesn't stop them) while this script follows the log.
#   CANADA_HOST=<ip-or-host> push.sh [plan|check|tailscale|tailscale-upgrade|desktop|start|all]  (default: check)
#   CANADA_HOST=<ip-or-host> push.sh check --strict    also require source/config parity
#   CANADA_HOST=<ip-or-host> push.sh follow            reattach to a run started earlier
#   VNC_PASSWORD=... CANADA_HOST=<ip-or-host> push.sh all
# Optional env: CANADA_USER (default dev02), CANADA_PORT (default 2223),
#               CANADA_KEY (optional -i path), CANADA_JUMP (optional -J jump target).
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
STAGE=${1:-check}
case "$STAGE" in plan) exec python3 "$HERE/resolve.py" ;; check|tailscale|tailscale-upgrade|desktop|start|all|follow) ;; *) echo "usage: $0 [plan|check|tailscale|tailscale-upgrade|desktop|start|all|follow]" >&2; exit 2 ;; esac
CHECK_FLAG=${2:-}
if [ -n "$CHECK_FLAG" ] && { [ "$STAGE" != check ] || [ "$CHECK_FLAG" != --strict ]; }; then echo 'only check accepts --strict' >&2; exit 2; fi

: "${CANADA_HOST:?set CANADA_HOST (target IP or hostname, e.g. 100.64.0.20)}"
SSH=(ssh -o BatchMode=yes -o ConnectTimeout=20 -o ServerAliveInterval=30 -o ServerAliveCountMax=3)
if [ -n "${CANADA_KEY:-}" ]; then SSH+=(-o IdentitiesOnly=yes -i "$CANADA_KEY"); fi
if [ -n "${CANADA_JUMP:-}" ]; then SSH+=(-J "$CANADA_JUMP"); fi
SSH+=(-p "${CANADA_PORT:-2223}" "${CANADA_USER:-dev02}@${CANADA_HOST}")

if [ "$STAGE" != follow ]; then
# Replace ~/canada-src as a whole, but not under a bootstrap that is still running.
# Include files/links only: CIFS can report changing directory metadata while read.
# tar creates writable parent directories on extraction; omit transient local inputs.
echo "==> copying canada/ to Canada ~/canada-src"
bash "$HERE/bundle.sh" | "${SSH[@]}" '
    if [ -f ~/bootstrap.pid ]; then
        st=$(cut -d" " -f3 /proc/$(cat ~/bootstrap.pid)/stat 2>/dev/null) || st=
        if [ -n "$st" ] && [ "$st" != Z ]; then
            cat > /dev/null
            echo "a bootstrap is already running; reattach with: push.sh follow" >&2
            exit 3
        fi
    fi
    rm -rf ~/canada-src.new && mkdir ~/canada-src.new && tar -xf - -C ~/canada-src.new &&
        test -s ~/canada-src.new/bootstrap.sh && test -s ~/canada-src.new/resolve.py &&
        rm -rf ~/canada-src && mv ~/canada-src.new ~/canada-src'

if [ "$STAGE" = check ]; then
    exec "${SSH[@]}" -n "sh ~/canada-src/bootstrap.sh check $CHECK_FLAG"
fi

if [ -n "${REBUILD_LOCK:-}" ]; then
    python3 "$HERE/resolve.py" --read "$REBUILD_LOCK" --format summary
    "${SSH[@]}" 'umask 077; cat > ~/canada-src/rebuild-lock.json' < "$REBUILD_LOCK"
fi
if [ -n "${VNC_PASSWORD:-}" ]; then
    printf '%s' "$VNC_PASSWORD" | "${SSH[@]}" 'umask 077 && cat > ~/canada-src/.vnc-password'
fi
"${SSH[@]}" -n "sh ~/canada-src/bootstrap.sh bg $STAGE"
fi

# ssh exits 255 when the connection drops; reconnect and keep following
for _ in $(seq 20); do
    code=0
    "${SSH[@]}" -n 'sh ~/canada-src/bootstrap.sh follow' || code=$?
    [ "$code" -ne 255 ] && exit "$code"
    echo "--- connection lost, reconnecting in 15 s (the bootstrap keeps running on Canada)" >&2
    sleep 15
done
echo "gave up following; the log is ~/bootstrap.log on Canada" >&2
exit 1
