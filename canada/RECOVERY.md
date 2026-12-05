# Rootless exit-container recovery (`canada/` adapter)

How to deploy or restore a Tailscale exit node (`mtl-exit`) and Ubuntu XFCE VNC desktop
inside a **rootless Linux container** (Alpine x86_64, non-root user `dev02`, no `systemd`,
no `/dev/net/tun`). Everything inside the container is rebuilt by `bootstrap.sh`, driven
over SSH by `push.sh`.

> **Using a normal Linux host with `root` + `systemd`?** You do not need this PRoot/userspace
> adapter — follow [`.claude/skills/tailscale-exit-vnc/SKILL.md`](../.claude/skills/tailscale-exit-vnc/SKILL.md) instead.
>
> For direct VNC on a regular rootless tailnet node, use [Tailscale userspace VNC](../.claude/skills/tailscale-userspace-vnc/SKILL.md).

Read `../DESIGN.md` for the decision method. Inspect the actual host and retained state
first before running recovery.

## Release choices and reusable inputs

New empty installations resolve current official stable Tailscale, PRoot, and nvm, plus
current supported Ubuntu LTS and Node LTS. A working older component is adopted; repair
does not silently upgrade it. An interrupted install reuses its saved resolution record at
`~/.cache/canada-recovery/resolved.json`.

Preview today's choices without installing or connecting:

```bash
canada/push.sh plan
```

Save selected URLs, versions, and checksums for a particular rebuild:

```bash
python3 canada/resolve.py --output .rebuild/choices.json
REBUILD_LOCK=.rebuild/choices.json CANADA_HOST=<exit-host> canada/push.sh all
```

`canada/resolve.py` also accepts `--tailscale`, `--proot`, `--ubuntu`, `--nvm`, and
`--node` selectors (or env vars `TS_VERSION`, `PROOT_VERSION`, `UBUNTU_SERIES`,
`NVM_VERSION`, `NODE_VERSION`).

Connection parameters for `push.sh`:
- `CANADA_HOST` *(required)*: target host/IP reachable over SSH
- `CANADA_PORT` *(default `2223`)*: SSH port
- `CANADA_USER` *(default `dev02`)*: SSH username
- `CANADA_KEY` *(optional)*: path to SSH private key (`-i`)
- `CANADA_JUMP` *(optional)*: SSH jump host (`-J user@jump-host`)

Normal `check` tests capabilities and reports source differences as notes. Use
`canada/push.sh check --strict` when testing exact file deployment for this adapter.

## What survives a container rebuild

| What | Where in container | Kept if the host... |
|---|---|---|
| `~/tailscale` (incl. login in `state/`), `~/ubuntu-desktop` (~4.5 GB rootfs), notes | `/home/dev02` (persistent home volume/disk) | re-attaches the same home volume |
| SSH host key and `authorized_keys` | mounted SSH identity volume | keeps that volume |
| `sshd`, `python3`, `curl` | container image | keeps them in the image |

## Host prerequisites (container owner checklist)

1. Mount persistent home storage at `/home/dev02` owned by `dev02` (e.g., uid 1003).
2. Persist SSH host keys and add your operator SSH public key to `authorized_keys`.
3. Publish container SSH port (e.g., `2223`).
4. Include `sshd`, `python3`, and `curl` (or `wget`) in the image, and start `sshd` on boot.
5. Enable Docker on boot with restart policy `unless-stopped` or `always`.

## Procedure

Export your connection variables first:

```bash
export CANADA_HOST=<exit-host-ip>
export CANADA_PORT=2223
export CANADA_USER=dev02
# Optional:
# export CANADA_KEY=/path/to/id_ed25519
# export CANADA_JUMP=user@jump-host
```

1. **Check.** Refreshes `~/canada-src` with the repo's recovery files, then reports what
   is installed, running, and out of date without restarting services:

   ```bash
   canada/push.sh check
   ```

   - `Host key verification failed`: confirm the new SSH host key fingerprint out-of-band
     before updating `known_hosts`.
   - `Permission denied (publickey)`: ensure your public key is in the container's `authorized_keys`.
   - `check: all OK`: nothing to rebuild.

2. **Rebuild** whatever `check` reported missing (idempotent; preserves existing rootfs
   and Tailscale state):

   ```bash
   VNC_PASSWORD='...' canada/push.sh all
   ```

   `VNC_PASSWORD` is only needed when the rootfs has no VNC password yet; it is sent over
   SSH and never written to the repo. If SSH drops, reattach with `canada/push.sh follow`
   (log is `~/bootstrap.log` in the container).

3. **Tailscale login**, only if `check` reports `LOGIN`:
   1. In the Tailscale admin console, delete any stale offline `mtl-exit` node first so
      the new node keeps the expected hostname.
   2. Run `~/tailscale/ts.sh up` inside the container and open the login URL it prints.
   3. In the admin console, approve the node, enable **Use as exit node** under *Edit
      route settings*, and disable key expiry.
   4. On each workspace host, re-apply the exit node (`docker exec <gateway> ts-up.sh`).

4. **Verify:**
   - Confirm `canada/push.sh check` reports `all OK`.
   - Confirm VNC answers `RFB 003.008` on `127.0.0.1:5901` (or over your SSH tunnel / Tailscale).
   - Run `./verify.sh <code>` on each workspace host during an idle window.

## Upgrading Tailscale inside the container

```bash
CANADA_HOST=<exit-host-ip> canada/push.sh tailscale-upgrade
CANADA_HOST=<exit-host-ip> canada/push.sh check
```

Downloads and SHA-256-verifies the release, preserves `tailscale.prev` / `tailscaled.prev`,
restarts `tailscaled` with existing state, and automatically rolls back if it does not
return to `Running`.

## Rehearsal

`canada/test-bootstrap.sh` (run on any Docker host) rehearses a full from-scratch rebuild
in a throwaway unprivileged Alpine container (`--cap-drop ALL --security-opt no-new-privileges`,
uid `1003`, `sleep infinity` as PID 1). It never logs into Tailscale (~20 min, ~5 GB disk;
set `KEEP=1` to inspect afterwards).

Run offline policy and bundling unit tests with:

```bash
python3 canada/test_resolve.py
```
