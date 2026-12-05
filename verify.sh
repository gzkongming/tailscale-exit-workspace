#!/bin/bash
# End-to-end check: traffic and DNS leave from Canada, nothing gets out while the tunnel
# is off, and the workspace has Quebec settings. Briefly clears the exit node and takes
# Tailscale down (the workspace is offline for ~30s), then restores both.
# Usage: verify.sh <code>   (the instance in hosts/<code>.env)
set -uo pipefail
cd "$(dirname "$0")" || exit 2

code=${1:-}
[ -n "$code" ] && [ -f "hosts/$code.env" ] || { echo "usage: $0 <code>  (one of: $(cd hosts && ls ./*.env | sed 's#^\./##; s/\.env$//' | tr '\n' ' '))" >&2; exit 2; }
set -a
# shellcheck source=/dev/null
. "hosts/$code.env"
set +a
GW=$CW_GATEWAY
WS=$CW_WORKSPACE
failed=0

ok()  { printf '  \033[32mOK\033[0m   %s\n' "$1"; }
bad() { printf '  \033[31mFAIL\033[0m %s\n' "$1"; failed=1; }
ws()  { docker exec "$WS" bash -c "$1" 2>/dev/null; }
trace()    { ws 'curl -s -m 10 https://1.1.1.1/cdn-cgi/trace'; }
online()   { trace | grep -q '^loc='; }
resolves() { ws 'dig +short +time=3 +tries=1 example.com' | grep -q .; }
restore() {
    docker exec "$GW" ts-up.sh >/dev/null 2>&1
    for _ in $(seq 12); do online && return 0; sleep 5; done
    return 1
}

echo "== Exit"
t=$(trace)
loc=$(sed -n 's/^loc=//p' <<<"$t")
[ "$loc" = CA ] && ok "exit IP $(sed -n 's/^ip=//p' <<<"$t") is in Canada" || bad "exit country is '${loc:-none}'"
resolver=$(ws 'dig +short TXT whoami.ds.akahelp.net' | awk -F'"' '$2 == "ns" {print $4}')
rc=$(ws "curl -s -m 10 https://ipinfo.io/$resolver/country")
[ "$rc" = CA ] && ok "DNS resolver $resolver is in Canada" || bad "DNS resolver '$resolver' is in '${rc:-unknown}'"

echo "== Kill switch"
docker exec "$GW" /usr/local/bin/healthcheck.sh && ok "kill switch loaded, exit node online" || bad "gateway healthcheck failed"
cap=$(ws "awk '/^CapEff/ {print \$2}' /proc/self/status")
(( (0x$cap >> 12) & 1 )) && bad "workspace has CAP_NET_ADMIN" || ok "workspace cannot change the firewall (no CAP_NET_ADMIN)"
hostgw=$(ws "ip -4 route show table main default | awk '{print \$3; exit}'")
ws "ping -c 1 -W 3 $hostgw" >/dev/null && ok "Docker host $hostgw reachable (ping)" || bad "cannot ping the Docker host '${hostgw:-none}'"
# The host's own firewall may drop it too, so check the kill switch's DNS drop counter
dns_drops() { docker exec "$GW" nft list chain inet killswitch output | awk '/dport \{ 53, 853 \}/ {for (i = 1; i < NF; i++) if ($i == "packets") print $(i + 1)}'; }
d0=$(dns_drops)
ws "timeout 4 bash -c '</dev/tcp/$hostgw/53'" && got=1 || got=0
d1=$(dns_drops)
[ "$got" = 0 ] && [ "${d1:-0}" -gt "${d0:-0}" ] && ok "DNS to the Docker host dropped by the kill switch" || bad "DNS to the Docker host is not blocked by the kill switch"

docker exec "$GW" tailscale set --exit-node= && sleep 3
online && bad "traffic got out with no exit node" || ok "no exit node: traffic blocked"
restore || bad "could not restore the exit node"

docker exec "$GW" tailscale down && sleep 3
online && bad "traffic got out with Tailscale down" || ok "Tailscale down: traffic blocked"
resolves && bad "DNS answered with Tailscale down" || ok "Tailscale down: DNS blocked"
restore && ok "restored" || bad "could not bring Tailscale back up"

echo "== Quebec settings"
[ "$(ws 'echo $LANG $LC_ALL')" = "en_CA.UTF-8 en_CA.UTF-8" ] && ok "language en_CA.UTF-8" || bad "LANG/LC_ALL: $(ws 'echo $LANG $LC_ALL')"
zone=$(ws 'date +%Z')
case "$zone" in EST|EDT) ok "time zone America/Toronto ($zone)" ;; *) bad "time zone abbreviation is '$zone'" ;; esac

echo
[ "$failed" = 0 ] && echo "All checks passed." || { echo "Some checks FAILED."; exit 1; }
