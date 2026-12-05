#!/bin/sh
# Healthy only when the kill switch is loaded and traffic is going to an online exit node.
nft list chain inet killswitch output 2>/dev/null | grep -q 'policy drop' || exit 1
# Use the selected exit node's own peer entry (PeerStatus fields Online, ExitNode are adjacent).
# ExitNodeStatus.Online comes from the last full netmap, so it stays false after the exit node
# restarts until this node happens to fetch a full netmap again, even though traffic flows.
tailscale status --json 2>/dev/null | tr -d ' \n' | grep -q '"Online":true,"ExitNode":true,'
