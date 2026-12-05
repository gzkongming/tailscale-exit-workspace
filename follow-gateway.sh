#!/bin/sh
# The workspace shares the gateway's network namespace. When the gateway restarts it
# gets a new namespace and the workspace is left in the old one with only loopback
# (fail-closed, but offline). Restart the running workspace whenever the namespaces differ.
# Usage: follow-gateway.sh <gateway container> <workspace container>
# Run by <project>-follow.service (from follow.service.in, installed by deploy.sh).
GW=${1:?usage: follow-gateway.sh <gateway> <workspace>}
WS=${2:?usage: follow-gateway.sh <gateway> <workspace>}

netns() {
    pid=$(docker inspect -f '{{if .State.Running}}{{.State.Pid}}{{end}}' "$1" 2>/dev/null)
    [ -n "$pid" ] && readlink "/proc/$pid/ns/net"
}

while :; do
    gw=$(netns "$GW")
    ws=$(netns "$WS")
    if [ -n "$gw" ] && [ -n "$ws" ] && [ "$gw" != "$ws" ]; then
        echo "$WS is not in $GW's network namespace, restarting it"
        docker restart "$WS" >/dev/null
    fi
    sleep 10
done
