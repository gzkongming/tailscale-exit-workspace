#!/bin/bash
# Resolve this build's stable/LTS inputs, then build images. Does not recreate containers.
# Usage: build.sh <code> [docker compose build args]   (the instance in hosts/<code>.env)
set -euo pipefail
cd "$(dirname "$0")"
code=${1:-}
[ -n "$code" ] && [ -f "hosts/$code.env" ] || { echo "usage: $0 <code> [compose build args]" >&2; exit 2; }
shift
if [ -n "${REBUILD_LOCK:-}" ]; then
    [ -f "$REBUILD_LOCK" ] || { echo "resolution record not found: $REBUILD_LOCK" >&2; exit 1; }
else
    REBUILD_LOCK=.rebuild/resolved.json
    python3 canada/resolve.py --output "$REBUILD_LOCK"
fi
values=$(python3 canada/resolve.py --read "$REBUILD_LOCK" --format shell)
eval "$values"
export UBUNTU_IMAGE TS_VERSION TS_SHA256
flags=(--pull)
if [ "${REBUILD_USE_CACHE:-0}" != 1 ]; then flags+=(--no-cache); fi
docker compose --env-file "hosts/$code.env" build "${flags[@]}" "$@"
