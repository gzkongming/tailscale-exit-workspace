# Rebuild by intent

This repository preserves a way to reach a working environment. Its scripts are a
tested implementation, not a requirement to reproduce yesterday's versions or commands.
Start with the outcome, inspect today's environment, choose an implementation, and prove
the outcome.

## What should remain true

- Public workspace traffic and DNS leave through the configured Tailscale exit node. Loss
  of that route blocks traffic. LAN access stays within its explicitly declared scope per
  instance in `hosts/<code>.env`.
- The workspace cannot rewrite the gateway firewall. The firewall is loaded before
  networking starts; a failed setup does not open an alternate public route.
- The exit-node desktop provides an authenticated desktop and a reachable exit node within
  the privileges actually available.
- Existing home data, login state, and private keys survive repair. Credentials and live
  site secrets do not enter Git, images, or logs.

These are acceptance criteria. The choice of container base, release, installer, or
process manager can change when evidence supports a better fit.

## Separate decisions from historical facts

| Layer | What belongs here | How it changes |
|---|---|---|
| Intent and constraints | Required capabilities, network boundary, persistence, and ownership | Deliberate user decisions |
| Policy and site inputs | Stable/LTS release channels, target host, SSH jump/key, paths | Parameters and current environment assessment |
| Implementation and evidence | Scripts, provider adapters, actual versions, download digests, test results | Replace or revise, then verify |

An old IP, version, or workaround is evidence about a past deployment. Do not turn it
into a permanent architectural constraint. `README.md` describes the architecture;
`canada/RECOVERY.md` and `.claude/skills/` supply practical deployment adapters.

## A rebuild is a decision loop

1. **Observe.** Inspect architecture, privilege level, network reachability, retained
   data, available tools, and service health. Distinguish missing software, lost identity,
   and a temporary network failure; each needs a different action.
2. **Choose.** Restore only missing capabilities. A standard Linux host with `root` and
   `systemd` should use native Tailscale + `systemd` VNC (see `.claude/skills/tailscale-exit-vnc/SKILL.md`).
   A rootless Alpine x86_64 container without `/dev/net/tun` can use the PRoot + userspace
   Tailscale adapter under `canada/`. Do not force PRoot or erase a working install merely
   to match a recipe.
3. **Resolve.** Select current official stable releases, with supported LTS defaults for
   Ubuntu and Node. Save what was selected for this run, including URLs and digests.
4. **Rehearse.** Exercise the selected implementation in isolation. Release discovery is
   not a compatibility test: the desktop, CLIs, and network behavior must work together.
5. **Apply.** Use small repeatable steps; preserve completed work and durable state.
   Preparing sources or building images does not imply deploying or upgrading live services.
6. **Verify and learn.** Test the required capabilities, record actual installed versions
   and remaining manual steps, and bring reusable changes back into the repo. Record the
   conditions behind a workaround so it can be reevaluated on a newer stack.

### Recorded workarounds (reevaluate on newer stacks)

- **Node extraction under PRoot:** `nvm`'s GNU tar extraction of a current Node binary
  failed restoring directory permissions under PRoot. The rootless adapter verifies the
  official Node archive and extracts it on the real filesystem, then lets `nvm` activate
  it. Reevaluate this workaround on another host or newer PRoot release.
- **ARP filtering on cloud VPS hosts (e.g., Vultr):** Hosts with
  `net.ipv4.conf.all.arp_filter=1` propagate that sysctl into the gateway's network
  namespace. With a Tailscale exit node set, the route to the Docker bridge gateway
  pointed at `tailscale0`, so the gateway stopped answering ARP on `eth0` and replies
  stalled intermittently. `gateway/entrypoint.sh` routes the Docker bridge subnet via
  `main` at priority `5200` (changing routing only, not the kill switch, and leaving host
  sysctls untouched). Reevaluate if Tailscale stops routing local subnets via table 52 or
  if the gateway moves off the default bridge network.

## Current mechanisms

- `canada/resolve.py` queries official metadata. Its default policy is Tailscale/PRoot/nvm
  stable, Ubuntu supported LTS, and Node LTS. Exact versions or a previous JSON resolution
  record are optional inputs, not constants embedded in installers.
- A fresh `bootstrap.sh` installation saves its choices in
  `~/.cache/canada-recovery/resolved.json`. An interrupted run reuses them; a new empty
  home resolves again. `REBUILD_LOCK` explicitly reuses another run's choices.
- `build.sh` resolves before Docker builds and saves `.rebuild/resolved.json`. Images
  can be built under a separate `CANADA_IMAGE_TAG` for rehearsal without replacing live
  containers. Deployment remains a separate step (`deploy.sh <code>`, which builds only
  images that are missing).
- `canada/push.sh` accepts connection parameters via environment variables (`CANADA_HOST`,
  `CANADA_PORT`, `CANADA_USER`, `CANADA_KEY`, `CANADA_JUMP`).
- Normal `check` evaluates capabilities and reports managed-file drift as notes.
  `check --strict` also requires repo file parity, useful for rehearsing this adapter.

## What to test

- **Exit-node desktop:** empty-install check is read-only; clean install starts VNC with
  authentication (never publicly exposed); required CLIs run; locale/time are correct; a
  second run preserves completed setup.
- **Workspace:** test exit IP/DNS country, privilege separation (no `CAP_NET_ADMIN`), and
  kill-switch behavior (`verify.sh` injects a brief outage, so run it in an idle window).
