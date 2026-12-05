#!/bin/bash
# Deploy or repair one workspace instance on this host. Run as root on the host itself,
# from the repo copy there:  ./deploy.sh <code> [--rebuild] [--drop-local-packages]
# (hosts/<code>.env)
# Each step checks first and skips what is already done, so a re-run changes nothing:
#   1. images: built by build.sh only when missing (or with --rebuild)
#   2. local packages: before a new image replaces the running workspace, packages
#      installed in it by hand (apt) and missing from the new image stop the deploy, so
#      they can be added to workspace/Dockerfile first (--drop-local-packages: drop them)
#   3. containers: docker compose up -d (recreates only what changed)
#   4. services: <project>-follow.service, plus any hosts/<code>/*.service
#   5. Tailscale: prints a login URL if the gateway node isn't logged in yet and waits
#      for the approval, then applies the exit node
#   6. Claude Code in the workspace (official native installer), if missing
#   7. hosts/<code>/ssh_config as the workspace's ~/.ssh/config, if it has none
#   8. a short, non-disruptive status; ./verify.sh <code> is the full test
set -euo pipefail
cd "$(dirname "$0")"

usage() {
    echo "usage: $0 <code> [--rebuild] [--drop-local-packages]  (one of: $(cd hosts && ls ./*.env | sed 's#^\./##; s/\.env$//' | tr '\n' ' '))" >&2
    exit 2
}
code=${1:-}
[ -n "$code" ] && [ -f "hosts/$code.env" ] || usage
shift
REBUILD=0
DROP_LOCAL=0
for arg in "$@"; do
    case "$arg" in
        --rebuild) REBUILD=1 ;;
        --drop-local-packages) DROP_LOCAL=1 ;;
        *) usage ;;
    esac
done
set -a
# shellcheck source=/dev/null
. "hosts/$code.env"
set +a
TAG=${CANADA_IMAGE_TAG:-latest}
COMPOSE=(docker compose --env-file "hosts/$code.env")
GW=$CW_GATEWAY
WS=$CW_WORKSPACE

log() { printf '\n==> %s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
ts_json() { docker exec "$GW" tailscale status --json 2>/dev/null; }
ts_field() { ts_json | python3 -c "import json,sys; d=json.load(sys.stdin); print($1)" 2>/dev/null || true; }
backend_state() { ts_field 'd.get("BackendState","")'; }
# The selected exit node's peer entry; ExitNodeStatus can stay stale (see healthcheck.sh).
exit_online() { [ "$(ts_field 'any(p.get("ExitNode") and p.get("Online") for p in (d.get("Peer") or {}).values())')" = True ]; }

# src dest mode: install when different; prints and returns 0 only if it changed
install_if_changed() {
    if cmp -s "$1" "$2"; then return 1; fi
    install -D -m "$3" "$1" "$2"
    echo "  installed $2"
}

log "preflight ($code: $GW + $WS)"
[ "$(id -u)" = 0 ] || die "run as root"
for c in docker python3 systemctl; do command -v "$c" >/dev/null || die "missing command: $c"; done
docker compose version >/dev/null || die "docker compose plugin missing"
[ -c /dev/net/tun ] || die "/dev/net/tun missing"

log "images"
if [ "$REBUILD" = 1 ] || ! docker image inspect "$GW:$TAG" >/dev/null 2>&1 \
        || ! docker image inspect "$WS:$TAG" >/dev/null 2>&1; then
    ./build.sh "$code"
else
    echo "  $GW:$TAG and $WS:$TAG present (--rebuild to rebuild)"
fi

log "local packages"
# Only the home volume survives a recreate; anything installed into the container itself
# goes with it. Compare the packages marked manual in the running workspace (apt-mark, so
# dependencies don't count) with the target image. The image the container was created
# from may already be gone once its tag moved, so it isn't needed.
indent() { sed 's/^/    /'; }
if [ "$(docker inspect -f '{{.State.Running}}' "$WS" 2>/dev/null)" = true ]; then
    manual=$(docker exec -u root "$WS" apt-mark showmanual | sort -u) || die "apt-mark failed in $WS"
    if [ "$(docker inspect -f '{{.Image}}' "$WS")" = "$(docker image inspect -f '{{.Id}}' "$WS:$TAG")" ]; then
        # Not replaced by this deploy: report what a later rebuild would drop
        image=$(docker run --rm --network none -u root --entrypoint apt-mark "$WS:$TAG" showmanual | sort -u) \
            || die "apt-mark failed in $WS:$TAG"
        missing=$(comm -23 <(printf '%s\n' "$manual") <(printf '%s\n' "$image"))
        if [ -z "$missing" ]; then echo "  none installed by hand"
        else echo "  installed in $WS only (lost when it is next rebuilt; add to workspace/Dockerfile):"; indent <<<"$missing"; fi
    else
        image=$(docker run --rm --network none --entrypoint dpkg-query "$WS:$TAG" -W -f='${db:Status-Abbrev}${Package}\n' \
            | awk '$1 == "ii" {print $2}' | sort -u) || die "dpkg-query failed in $WS:$TAG"
        missing=$(comm -23 <(printf '%s\n' "$manual") <(printf '%s\n' "$image"))
        if [ -z "$missing" ]; then
            echo "  every package installed in $WS is in the new image"
        elif [ "$DROP_LOCAL" = 1 ]; then
            echo "  dropping (--drop-local-packages):"; indent <<<"$missing"
        else
            echo "  installed in $WS but missing from the new image:"; indent <<<"$missing"
            die "add them to workspace/Dockerfile and re-run with --rebuild, or re-run with --drop-local-packages"
        fi
    fi
else
    echo "  $WS not running; nothing to check"
fi

log "containers"
"${COMPOSE[@]}" up -d --no-build

log "services"
units=()
changed=()
tmp=$(mktemp)
trap 'rm -f "$tmp"' EXIT
sed -e "s/@PROJECT@/$CW_PROJECT/g" -e "s/@GATEWAY@/$GW/g" -e "s/@WORKSPACE@/$WS/g" \
    follow.service.in > "$tmp"
follow=$CW_PROJECT-follow.service
units+=("$follow")
script_changed=0
install_if_changed follow-gateway.sh /usr/local/sbin/canada-workspace-follow 755 && script_changed=1
if install_if_changed "$tmp" "/etc/systemd/system/$follow" 644 || [ "$script_changed" = 1 ]; then
    changed+=("$follow")
fi
for f in "hosts/$code"/*.service; do
    [ -e "$f" ] || continue
    u=$(basename "$f")
    units+=("$u")
    install_if_changed "$f" "/etc/systemd/system/$u" 644 && changed+=("$u")
done
[ ${#changed[@]} -eq 0 ] || systemctl daemon-reload
for u in "${units[@]}"; do
    if ! systemctl is-enabled --quiet "$u" 2>/dev/null; then systemctl enable --quiet "$u"; echo "  enabled $u"; fi
    if printf '%s\n' "${changed[@]}" | grep -qx "$u"; then
        systemctl restart "$u"; echo "  restarted $u"
    elif ! systemctl is-active --quiet "$u"; then
        systemctl start "$u"; echo "  started $u"
    fi
done
echo "  ${units[*]}: active"

log "tailscale ($CW_NODE_NAME, exit node $CW_EXIT_NODE)"
# Right after a (re)start tailscaled reports NoState/Starting for a while; wait it out
for _ in $(seq 60); do
    state=$(backend_state)
    case "$state" in Running | NeedsLogin | NeedsMachineAuth | Stopped) break ;; esac
    sleep 2
done
if [ "$state" = NeedsLogin ]; then
    docker exec "$GW" ts-up.sh login 2>&1 | grep -Eo 'https://login\.tailscale\.com/[^ ]+' | head -n 1 \
        | sed 's/^/  Open this URL and approve the node: /' || true
    url=$(ts_field 'd.get("AuthURL","")')
    [ -z "$url" ] || echo "  (login URL: $url)"
    echo "  Then, in the admin console, disable key expiry for $CW_NODE_NAME. Waiting up to 15 min..."
    for _ in $(seq 180); do state=$(backend_state); [ "$state" = Running ] && break; sleep 5; done
fi
[ "$state" = Running ] || die "Tailscale is '$state', not logged in; approve the node, then re-run $0 $code"
if exit_online; then
    echo "  logged in, exit node online"
else
    docker exec "$GW" ts-up.sh
    for _ in $(seq 30); do exit_online && break; sleep 2; done
    exit_online || die "exit node $CW_EXIT_NODE is not online (is it up and approved as an exit node?)"
    echo "  exit node set and online"
fi

log "Claude Code"
# Native install goes to ~/.local/bin (in the home volume), already on the image's PATH
if v=$(docker exec -u dev "$WS" claude --version 2>/dev/null); then
    echo "  present: $v (update by hand: claude update)"
else
    # The installer's curl has no timeout; a stalled tunnel would otherwise hang here
    docker exec -u dev "$WS" timeout 900 bash -c 'curl -fsSL https://claude.ai/install.sh | bash' \
        || die "Claude Code install failed or timed out; re-run $0 $code"
    v=$(docker exec -u dev "$WS" claude --version) || die "Claude Code install failed"
    echo "  installed: $v"
fi

cfg=hosts/$code/ssh_config
if [ -f "$cfg" ]; then
    log "workspace ssh config"
    # Never overwrite: the user may have edited it inside the workspace
    if ! docker exec -u dev "$WS" test -e /home/dev/.ssh/config; then
        docker exec -i -u dev "$WS" sh -c 'umask 077 && mkdir -p ~/.ssh && cat > ~/.ssh/config' < "$cfg"
        echo "  installed $cfg as ~/.ssh/config"
    elif docker exec -u dev "$WS" cat /home/dev/.ssh/config | cmp -s - "$cfg"; then
        echo "  ~/.ssh/config matches $cfg"
    else
        echo "  WARNING: ~/.ssh/config differs from $cfg; left as is"
    fi
fi

log "status"
docker exec "$GW" /usr/local/bin/healthcheck.sh && echo "  gateway healthy (kill switch loaded, exit node online)" \
    || die "gateway healthcheck failed"
trace=$(docker exec "$WS" curl -s -m 10 https://1.1.1.1/cdn-cgi/trace || true)
echo "  exit IP $(sed -n 's/^ip=//p' <<<"$trace"), country $(sed -n 's/^loc=//p' <<<"$trace")"
echo
echo "Done. Shell: docker exec -it -u dev $WS tmux new-session -A -s work"
echo "Full test (takes the workspace offline for ~30 s): ./verify.sh $code"
