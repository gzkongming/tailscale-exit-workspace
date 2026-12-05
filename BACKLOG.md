# Backlog

Deferred ideas and decisions to revisit. Nothing here is implemented yet; the current
behavior is whatever `README.md` and `compose.yaml` describe today.

## Rootless container auto-recovery after a host reboot

When running the exit node inside a third-party rootless container (PID 1 = `sleep infinity`,
no `systemd`), automatic recovery after a host power-cycle depends on the container host:

1. Docker enabled on boot and container restart policy set to `unless-stopped`/`always`.
2. Container startup launching `sshd` (and ideally an idempotent `~/tailscale/ts.sh start`).

On a standard Linux host with `systemd` (see `.claude/skills/tailscale-exit-vnc/SKILL.md`),
both `tailscaled.service` and `vnc-desktop.service` recover automatically on boot.

## Workspace home volume durability

By default `/home/dev` lives in a Docker named volume (`<project>_home`). It survives
`docker compose up -d --build` and `down` without `-v`, but is lost on `down -v`,
`docker volume prune`, or disk failure.

Options to consider:

- Keep important code in Git and avoid storing irreplaceable data only in the volume.
- Optionally switch to an explicit local bind mount (e.g., `/srv/tailscale-exit-workspace/home`)
  so it survives `down -v` and is straightforward to snapshot/backup (excluding secrets
  from untrusted cloud sync folders).

## Direct Tailscale UDP path from VPS gateways

When a gateway container has no published Tailscale UDP port, peers behind strict NAT may
fall back to a Tailscale DERP relay (adding ~200–400 ms RTT).

To explore later: configure a fixed `tailscaled --port` on VPS gateways and publish that
UDP port on the VPS (`ports: <port>:<port>/udp`) so peers can establish direct WireGuard
paths, while verifying the `nftables` kill switch remains intact.
