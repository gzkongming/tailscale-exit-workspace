#!/bin/sh
# Kill switch first: if it can't be loaded the container exits and tailscaled never
# starts, so the workspace (which shares this network namespace) gets no network.
set -eu

# The instance's LAN exceptions (CW_LAN_CIDRS, comma-separated, may be empty) and the
# Docker host (the bridge gateway, e.g. 172.17.0.1) go into the kill switch's lan and
# dockerhost sets in the same transaction that loads it
lans=$(printf '%s' "${CW_LAN_CIDRS:-}" | tr -d ' ')
dockerhost=$(ip -4 route show table main default dev eth0 | awk '{print $3; exit}')
{
    cat /etc/killswitch.nft
    [ -z "$lans" ] || echo "add element inet killswitch lan { $lans }"
    [ -z "$dockerhost" ] || echo "add element inet killswitch dockerhost { $dockerhost }"
} | nft -f -
nft list chain inet killswitch output | grep -q 'policy drop'

# Let traffic to those networks bypass the Tailscale exit node (direct via the bridge
# gateway) so the workspace can reach them by IP. Priority 5200 is below Tailscale's
# own rules (5210-5270), so it is consulted first and Tailscale leaves it alone. The
# main table's default route (via the Docker bridge) carries it there.
for cidr in $(printf '%s' "$lans" | tr ',' ' '); do
    ip rule add to "$cidr" lookup main priority 5200 2>/dev/null || true
done

# Same for the Docker bridge subnet itself (which includes the Docker host). Otherwise,
# once the exit node is set, the route back to the bridge gateway points at tailscale0,
# and on hosts with net.ipv4.conf.all.arp_filter=1 (inherited from e.g. Vultr's
# 90-vultr.conf) the kernel stops answering the host's ARP for eth0: the host's
# neighbour entry goes FAILED and replies to the container are dropped intermittently.
# Routing only; the kill switch still drops unmarked traffic to this subnet except to
# the Docker host.
for net in $(ip -4 route show table main dev eth0 scope link proto kernel | awk '{print $1}'); do
    ip rule add to "$net" lookup main priority 5200 2>/dev/null || true
done

mkdir -p /var/lib/tailscale /run/tailscale
exec tailscaled --state=/var/lib/tailscale/tailscaled.state --tun=tailscale0 --no-logs-no-support
