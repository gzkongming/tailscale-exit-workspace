#!/bin/sh
# The one place that applies this node's Tailscale settings. The node and exit node
# names come from the instance's hosts/<code>.env, baked into the image as CW_* ENV.
#   ts-up.sh login   first run: prints the login URL (the exit node isn't known yet)
#   ts-up.sh         afterwards: (re)applies every setting, including the exit node
set -eu

NODE_NAME=${CW_NODE_NAME:?}
EXIT_NODE=${CW_EXIT_NODE:?}

if [ "${1:-}" = login ]; then
    exec tailscale up --hostname="$NODE_NAME" --accept-dns=true --accept-routes=false --timeout=20s
fi
exec tailscale up --hostname="$NODE_NAME" --accept-dns=true --accept-routes=false \
    --exit-node="$EXIT_NODE" --exit-node-allow-lan-access=false
