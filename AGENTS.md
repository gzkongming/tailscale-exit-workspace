# Agent notes

Read `README.md` first: it covers usage, the network layout, and the kill switch.
This file lists invariants to preserve when changing the project.
Read `DESIGN.md` for the decision process. Preserve its outcomes; the current scripts
and templates are reusable examples, not an obligation to clone historical choices.

## Commands

Every instance has a `hosts/<code>.env` (see `hosts/home.env` and `hosts/vps.env` templates).
Run these as root on that instance's host, in its repo copy:

```bash
./build.sh <code>              # resolve current stable/LTS inputs and build; no deployment
./deploy.sh <code>             # deploy (built images, or builds missing ones) when requested; idempotent
./verify.sh <code>             # runtime acceptance; briefly disconnects the workspace
docker exec <gateway> tailscale status
```

Raw compose commands need `docker compose --env-file hosts/<code>.env ...`.

## Rules

- Never weaken the kill switch to fix connectivity. Anything that must reach the
  Internet goes through `tailscale0`; only `tailscaled`'s marked sockets may use the
  underlay, and never for plain DNS.
- The LAN exception is intentional and scoped per instance: `CW_LAN_CIDRS` in
  `hosts/<code>.env` fills the kill switch's `lan` set (accepted after the DNS drop), and
  `entrypoint.sh` adds an `ip rule` at priority `5200` per network routing it via the
  bridge. Keep it limited to private LANs; public traffic must only leave through
  `tailscale0`.
- `entrypoint.sh` also routes the Docker bridge subnet via `main` (priority `5200`). Don't
  remove it: with the exit node set, the bridge gateway would route via `tailscale0`, and
  on hosts with `arp_filter=1` (e.g., Vultr) the container stops answering ARP, so replies
  are intermittently dropped. Of that subnet, the kill switch allows only the Docker host
  (the bridge gateway, `dockerhost` set), after the DNS drop.
- Software for the workspace goes into `workspace/Dockerfile`; `apt install` inside a
  container is lost on the next rebuild (only `/home/dev` is a volume). `deploy.sh` stops
  before replacing a workspace whose hand-installed packages the new image lacks.
- Instance names and settings live only in `hosts/<code>.env`; don't hardcode container,
  node, or project names in shared files. Follow the `cw-<code>` naming convention
  (`cw-<code>-gateway`, `cw-<code>-workspace`). Keep real site `hosts/*.env` out of Git.
- `CW_NODE_NAME`, `CW_EXIT_NODE`, and `CW_LAN_CIDRS` are gateway build args baked into the
  image as `ENV`, not runtime `environment:`, so they don't change the compose config hash;
  changing one requires `./deploy.sh <code> --rebuild`.
- `deploy.sh` must stay idempotent: check before acting, build only when images are
  missing (or `--rebuild`), install units only when their content changed, and never run
  the disruptive `verify.sh` itself.
- The gateway stays on `network_mode: bridge` with `dns: 100.100.100.100`. A user-defined
  network adds Docker's embedded DNS, which resolves through the host (a DNS leak).
- The workspace must not get `NET_ADMIN` (it could rewrite the firewall or set the bypass
  fwmark) and keeps `network_mode: service:gateway`.
- Keep the Claude Code opt-out `ENV` block in `workspace/Dockerfile`.
- Credentials (`~/.claude/.credentials.json`, `~/.claude/oauth-token`, VNC passwords,
  Tailscale state, private SSH keys) live only in runtime volumes/hosts, never in Git.
- Move workspace state between instances only with `handover.sh` (refuses while Claude
  runs in either). Never copy `~/.ssh` between workspaces: each has its own key.
- The kill switch is loaded before `tailscaled` starts, and `entrypoint.sh` aborts if it
  can't be loaded. Keep that order.
- Tailscale flags live only in `gateway/ts-up.sh` (names in `hosts/<code>.env`).
- After the exit node restarts, a gateway's last full netmap (and `ExitNodeStatus`) can
  stay stale while incremental updates keep the peer list current; `healthcheck.sh`
  therefore reads the exit node's peer `Online` flag. Never run `tailscale debug
  force-netmap-update`. To refresh, run `tailscale down` then `ts-up.sh` in the gateway.
- New builds resolve current stable/LTS inputs from official metadata (`canada/resolve.py`).
  Adopt healthy installed components; upgrades are separate tasks.
- Skills:
  - `.claude/skills/tailscale-exit-vnc/SKILL.md`: standard Linux exit node + VNC (`:5901`).
  - `.claude/skills/canada-recovery/SKILL.md`: rootless container exit-node adapter (`canada/RECOVERY.md`).
