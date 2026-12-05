---
name: canada-recovery
description: Assess, prepare or restore a rootless container Tailscale exit node and PRoot Ubuntu XFCE VNC desktop using current environment evidence and stable release policy. Use after a rootless container rebuild/reset/move or for an offline rootless exit node/desktop.
---

# Rootless Exit-Container Recovery

Read `DESIGN.md` for goals and decision criteria, then `canada/RECOVERY.md` for the
rootless Alpine container implementation. For a standard Linux host with `root` and
`systemd`, use the `tailscale-exit-vnc` skill instead.

Confirm connection parameters (`CANADA_HOST`, `CANADA_PORT`, `CANADA_USER`, optional
`CANADA_KEY` / `CANADA_JUMP`) and host capabilities rather than assuming hardcoded site
details.

## Steps

1. **Assess** architecture, privileges, persistence, connectivity, and current service health.
   `canada/push.sh check` refreshes `~/canada-src` without running setup or restarting
   services. For an assessment-only request, stop after reporting findings.
   - If SSH fails with a changed host key or `Permission denied`: stop and verify the
     fingerprint with the host owner out-of-band before modifying `known_hosts`.
   - If `check: all OK`: restoration is not needed.
2. **Choose** an implementation suited to that evidence. The `canada/` scripts are a
   tested adapter for rootless Alpine x86_64; another host may warrant a native adapter
   (`tailscale-exit-vnc`). Keep the network, credential, and persistence constraints.
3. **Resolve** new installs from current official stable releases, preferring supported LTS
   for Ubuntu and Node (`canada/push.sh plan` previews choices; `canada/resolve.py` saves
   an optional per-run record). Adopt healthy existing components; upgrade only when asked.
4. **Rebuild** when requested: `canada/push.sh all`. If the run stops at "no VNC password
   yet", have the user set `VNC_PASSWORD` privately in their own terminal and rerun; never
   ask them to paste passwords in chat. Reattach after disconnects with `canada/push.sh follow`.
5. **Tailscale login:** if `check` reports `LOGIN`, guide the user through the browser
   sign-in and admin console approval (deleting any stale offline node with the same name
   first, enabling exit node, and disabling key expiry). Do not run `ts.sh up` without them.
6. **Verify:** after an authorized restoration, confirm `canada/push.sh check` passes and
   run `./verify.sh <code>` on workspace hosts during an idle window (it briefly
   disconnects the workspace to test the kill switch).

## Rules

- Never write VNC passwords, Tailscale state, private keys, or Claude credentials into
  the repo, logs, or commits.
- Do not stop or restart a live exit node or desktop unless asked; workspace Internet
  access depends on it.
- Rehearse adapter changes with `canada/test-bootstrap.sh` (strict parity) and
  `python3 canada/test_resolve.py`.
