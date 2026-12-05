#!/bin/bash
# Run on any Docker host: rehearse a from-scratch rootless exit-container rebuild with bootstrap.sh, in a throwaway
# container shaped like Canada's (Alpine, uid 1003, no capabilities, no-new-privileges,
# PID 1 is sleep infinity). Never logs in to Tailscale. Takes ~20 min and ~5 GB of disk;
# removes the container and image afterwards unless KEEP=1.
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
NAME=${TEST_NAME:-canada-bootstrap-test}
IMAGE=${TEST_IMAGE:-canada-bootstrap-test:latest}
B=/home/dev02/canada-src/bootstrap.sh

cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept container $NAME (docker rm -f $NAME; docker rmi $IMAGE)"; return; fi
    docker rm -f "$NAME" > /dev/null 2>&1 || true
    docker rmi "$IMAGE" > /dev/null 2>&1 || true
}
trap cleanup EXIT
fail() { echo "TEST FAILED: $*" >&2; exit 1; }

if [ "${RESUME:-0}" = 1 ]; then
    docker inspect "$NAME" >/dev/null
    echo '==> resume the preserved test container'
else
docker rm -f "$NAME" > /dev/null 2>&1 || true
docker build -q --build-arg "ALPINE_IMAGE=${ALPINE_IMAGE:-alpine:latest}" -t "$IMAGE" - <<'EOF'
ARG ALPINE_IMAGE=alpine:latest
FROM ${ALPINE_IMAGE}
RUN apk add --no-cache curl python3 && adduser -D -u 1003 dev02
USER dev02
WORKDIR /home/dev02
CMD ["sleep", "infinity"]
EOF
docker run -d --name "$NAME" --cap-drop ALL --security-opt no-new-privileges "$IMAGE" > /dev/null
fi
bash "$HERE/bundle.sh" | docker exec -i "$NAME" sh -c 'rm -rf ~/canada-src.new && mkdir ~/canada-src.new && tar -xf - -C ~/canada-src.new && test -s ~/canada-src.new/bootstrap.sh && test -s ~/canada-src.new/resolve.py && rm -rf ~/canada-src && mv ~/canada-src.new ~/canada-src'

if [ "${RESUME:-0}" != 1 ]; then
echo "==> check on an empty container (must report problems)"
docker exec "$NAME" sh -c 'umask 077; printf test-only-input > ~/canada-src/.vnc-password'
if docker exec "$NAME" sh "$B" check; then fail "check passed on an empty container"; fi
docker exec "$NAME" sh -c '
    [ "$(cat ~/canada-src/.vnc-password)" = test-only-input ] &&
    [ ! -e ~/tailscale ] && [ ! -e ~/ubuntu-desktop ] &&
    rm -f ~/canada-src/.vnc-password
' || fail "check modified an empty installation or its queued password input"
fi

echo "==> first run: bootstrap.sh all"
start=$(date +%s)
timeout --foreground 40m docker exec -e VNC_PASSWORD=bootstrap-test "$NAME" sh "$B" all || fail "bootstrap.sh all failed or timed out"
echo "first run took $(( $(date +%s) - start )) s"

echo "==> VNC answers on 127.0.0.1:5901"
banner=$(docker exec "$NAME" python3 -c 'import socket; s = socket.create_connection(("127.0.0.1", 5901), 5); print(s.recv(12).decode().strip())')
[ "$banner" = "RFB 003.008" ] || fail "unexpected VNC banner: $banner"
echo "$banner"

echo "==> check after the run: only the Tailscale login may be missing"
out=$(docker exec "$NAME" sh "$B" check --strict || true)
echo "$out"
echo "$out" | grep -q 'LOGIN' || fail "tailscaled is not up waiting for a login"
echo "$out" | grep -Fxq 'check: 1 problem(s)' || fail "check did not finish with only a missing login"
if echo "$out" | grep -E '^  (MISSING|DIFFERS|STOPPED|BAD) '; then fail "check reports problems"; fi

echo "==> second run through bg/follow: must change nothing"
docker exec "$NAME" sh "$B" bg all
out=$(timeout --foreground 5m docker exec "$NAME" sh "$B" follow) || fail "second run failed or timed out: $out"
echo "$out"
if echo "$out" | grep -E '^  (updated|running|downloading) '; then fail "second run was not a no-op"; fi

echo
echo "TEST PASSED"
