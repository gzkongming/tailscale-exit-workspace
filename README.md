# tailscale-exit-workspace

A containerized Linux development workspace whose **entire** outbound traffic and DNS are enforced through a Tailscale exit node (configured for Montréal / Canada by default), backed by an `nftables` kill switch. If the tunnel is down, starting, or not pointed at the exit node, nothing gets out at all.

The repository also includes:
- A standalone agent skill ([`.claude/skills/tailscale-exit-vnc/SKILL.md`](.claude/skills/tailscale-exit-vnc/SKILL.md)) to deploy a **Tailscale exit node + XFCE/TigerVNC (`:5901`) desktop** on any standard Linux machine with direct Tailscale VNC access (`vnc://<node-name>:5901`).
- A tested **rootless container adapter** (`canada/`) for environments without `root`, `systemd`, or `/dev/net/tun` (PRoot Ubuntu XFCE + TigerVNC + userspace `tailscaled`).
- A [rootless VNC-only skill](.claude/skills/tailscale-userspace-vnc/SKILL.md) for a workspace that needs its own Tailscale IP on TCP `5901` while keeping its existing gateway and exit-node routing.
- Design methodology in [DESIGN.md](DESIGN.md): preserve intent, inspect the target environment, resolve current stable/LTS releases, and verify capabilities.

## Architecture

```text
cw-<code>-workspace ──(shared network namespace)── cw-<code>-gateway ══ Tailscale ══ mtl-exit ── Internet
  user dev, CLI tools                                kill switch + TUN               Exit node
  no NET_ADMIN / NET_RAW                             exit node = mtl-exit            (Tailscale)
```

| Component | Where | What it does |
|---|---|---|
| `gateway` | `cw-<code>-gateway` | Loads the `nftables` kill switch before networking starts, then runs `tailscaled` (TUN mode) pointed at `CW_EXIT_NODE`. Runs in its own network namespace so the Docker host's own Tailscale is untouched. |
| `workspace` | `cw-<code>-workspace` | Your shell environment (`user dev`). Shares the gateway's network namespace without `CAP_NET_ADMIN` or `CAP_NET_RAW`, so nothing inside can modify routes or firewall rules. `/home/dev` is persisted in a Docker volume. |
| Exit node (`mtl-exit`) | Any Linux host with Tailscale (or rootless container under `canada/`) | Advertises itself as a Tailscale exit node and optionally serves an XFCE + TigerVNC desktop on port `5901` over Tailscale. |
| `<project>-follow.service` | Docker host | Runs `follow-gateway.sh <gateway> <workspace>`: if the gateway recreates/restarts with a new network namespace, restarts the workspace automatically within ~10s. |

## Instances

Deploy any number of independent instances using `hosts/<code>.env`. Two sanitized templates are tracked in Git (custom `hosts/*.env` files are gitignored):

| Template | Use case | LAN exception (`CW_LAN_CIDRS`) |
|---|---|---|
| `hosts/home.env` | Home/LAN Docker host | `192.168.1.0/24` (reaches local LAN IPs directly, public traffic stays on `tailscale0`) |
| `hosts/vps.env` | Cloud VPS (e.g., Vultr, DigitalOcean) | empty (optionally reach a private LAN via SSH jump host in `hosts/<code>/ssh_config`) |

### Quick Start

1. **Create your instance config:**

   ```bash
   cp hosts/vps.env hosts/mysite.env
   # Edit hosts/mysite.env (CW_PROJECT, CW_NODE_NAME, CW_EXIT_NODE, CW_LAN_CIDRS, CW_SSH)
   ```

2. **Deploy on your Docker host (as root):**

   ```bash
   ./deploy.sh mysite             # builds missing images, starts containers, sets up follow service & Tailscale
   ./deploy.sh mysite --rebuild   # resolve current stable/LTS inputs, rebuild images, then deploy
   ./build.sh mysite              # build images only without deploying
   ./verify.sh mysite             # runtime acceptance test (briefly disconnects the workspace to test kill switch)
   docker exec cw-mysite-gateway tailscale status
   ```

3. **Open a persistent `tmux` shell in the workspace:**

   ```bash
   docker exec -it -u dev cw-mysite-workspace tmux new-session -A -s work
   ```

   Only `/home/dev` (files, shell history, CLI logins) survives an image rebuild; packages installed inside a running container via `apt` do not. Add permanent packages to `workspace/Dockerfile`. Before replacing a running workspace, `deploy.sh` checks for hand-installed packages missing from the new image and stops unless `--drop-local-packages` is passed.

## Setting Up the Exit Node + VNC Desktop

For a rootless workspace that only needs direct access to its desktop, see [Tailscale userspace VNC](.claude/skills/tailscale-userspace-vnc/SKILL.md).

Choose the path that matches your exit-node host:

- **Standard Linux host with `root` + `systemd` + Tailscale (recommended):**
  Follow [`.claude/skills/tailscale-exit-vnc/SKILL.md`](.claude/skills/tailscale-exit-vnc/SKILL.md). It sets up native Tailscale exit-node forwarding, a `systemd`-managed XFCE + TigerVNC (`:5901`) desktop, and exposes port `5901` strictly inside the tailnet (`tailscale serve --bg --tcp=5901 tcp://127.0.0.1:5901`), so any Tailscale peer connects directly to `vnc://<node-name>:5901` with zero public exposure.
- **Rootless container without `/dev/net/tun` or `systemd`:**
  Follow [`canada/RECOVERY.md`](canada/RECOVERY.md) and [`.claude/skills/canada-recovery/SKILL.md`](.claude/skills/canada-recovery/SKILL.md). It uses `canada/bootstrap.sh` (PRoot Ubuntu XFCE + TigerVNC + userspace `tailscaled`) driven by `canada/push.sh`.

## Kill Switch

`gateway/killswitch.nft` is an `inet` table (IPv4 + IPv6) loaded by `gateway/entrypoint.sh` **before** `tailscaled` starts; if it fails to load, the container exits immediately. Default output policy is `drop`. It only allows:

- loopback (`lo`);
- `tailscale0` (traffic routed to the exit node);
- optional private LAN CIDRs configured in `CW_LAN_CIDRS` (routed via the Docker bridge at `ip rule` priority `5200`);
- the Docker host bridge gateway (`dockerhost` set) and bridge subnet ARP routing (prevents stalls on hosts with `net.ipv4.conf.all.arp_filter=1`, such as Vultr);
- `tailscaled`'s own encrypted underlay sockets (`meta mark & 0xff0000 == 0x80000`, which requires `CAP_NET_ADMIN` — dropped from `workspace`).

Plain DNS (`53`/`853`) off `tailscale0` is dropped **before** any LAN/host exceptions so a local router cannot leak DNS queries. The gateway uses `network_mode: bridge` with `dns: 100.100.100.100` (Tailscale MagicDNS / exit-node resolver) to avoid Docker's embedded user-network DNS.

## Locale, Time Zone, and Privacy Defaults

- Default workspace settings in `workspace/Dockerfile`: `TZ=America/Toronto`, `LANG=en_CA.UTF-8`, `LC_ALL=en_CA.UTF-8` (customize in `workspace/Dockerfile` for any other region).
- Telemetry/non-essential traffic opt-out `ENV` flags for Claude Code are baked into `workspace/Dockerfile` (`CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1`, `DISABLE_TELEMETRY=1`, `DO_NOT_TRACK=1`, etc.).
- Optional token login: write a `claude setup-token` token to `/home/dev/.claude/oauth-token` (mode `600`, inside the `home` volume, never in Git); `/etc/profile.d/claude-oauth-token.sh` exports `CLAUDE_CODE_OAUTH_TOKEN` in login shells.

## Moving State Between Instances (`handover.sh`)

To move `/home/dev` workspace state (`.claude/`, `.claude.json`, `.local/bin`, and visible top-level project directories — excluding `~/.ssh` and caches) from one instance host to another:

```bash
./handover.sh home vps --dry-run
./handover.sh home vps
```

`handover.sh` refuses to run while Claude Code is active in either workspace and backs up the target into `/home/dev/.cw-handover/` (keeping the newest 5 archives) before copying.

## Repository Layout

| Path | Purpose |
|---|---|
| `DESIGN.md` | Rebuild-by-intent methodology, release policy, and verification principles |
| `compose.yaml`, `gateway/`, `workspace/` | Gateway (kill switch + Tailscale) and workspace Docker definitions |
| `build.sh`, `deploy.sh`, `verify.sh`, `handover.sh` | Build, idempotent deploy, kill-switch acceptance test, and instance handover |
| `follow-gateway.sh`, `follow.service.in` | Systemd watcher that restarts the workspace when the gateway's netns changes |
| `hosts/` | Example instance configs (`home.env`, `vps.env`, `*.example`); real `hosts/*.env` are gitignored |
| `canada/` | Rootless container exit-node + PRoot Ubuntu XFCE/TigerVNC recovery kit (`resolve.py`, `bootstrap.sh`, `push.sh`, `test-bootstrap.sh`, `test_resolve.py`, `RECOVERY.md`) |
| `.claude/skills/tailscale-exit-vnc/` | Agent skill to deploy a standard Tailscale exit node + VNC (`:5901`) host |
| `.claude/skills/canada-recovery/` | Agent skill for the rootless container recovery adapter |
| `BACKLOG.md` | Deferred architectural ideas |

## Testing

Run the offline release-resolution and bundling regression tests without network access:

```bash
python3 canada/test_resolve.py
```

## License

[MIT](LICENSE)
