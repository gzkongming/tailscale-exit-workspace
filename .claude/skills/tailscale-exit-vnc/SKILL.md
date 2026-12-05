---
name: tailscale-exit-vnc
description: Deploy a Tailscale exit node with an XFCE + TigerVNC desktop reachable directly on port 5901 over Tailscale (no SSH jump hosts or external port-forward tunnels). Use on any standard Linux machine with Tailscale to set up a reusable exit-node desktop like mtl-exit.
---

# Tailscale Exit Node + VNC (`:5901`) Deployment

Deploy a self-contained **Tailscale exit node** and **authenticated XFCE + TigerVNC desktop** on a Linux host so any peer on the same tailnet can connect directly to `vnc://<node-name>:5901` (or `vnc://<tailscale-ip>:5901`) and route traffic through the host as an exit node.

This skill is designed to be standalone and portable across hosts. For a rootless container that must offer an exit node, see the rootless adapter (`canada-recovery` / `canada/RECOVERY.md`). For a regular rootless tailnet node with direct access to its workspace desktop, use [Tailscale userspace VNC](../tailscale-userspace-vnc/SKILL.md).

## Inputs to Confirm

Confirm or agree on sensible defaults with the user before making changes:

- **`<node-name>`**: Tailscale hostname for the exit node (e.g., `mtl-exit`, `tor-exit`).
- **`<desktop-user>`**: Non-root Linux user that runs the XFCE/VNC session (default: reuse an existing non-root user or create `dev`).
- **Locale & time zone** *(optional)*: e.g., `America/Toronto` and `en_CA.UTF-8`, or keep the host defaults.
- **Extra tools** *(optional)*: whether to install Node.js LTS and CLI tools (e.g., `claude`, `codex`, `gemini`) inside the desktop user's environment.
- **VNC exposure method** *(default: Tailscale Serve)*:
  1. **Tailscale Serve (recommended):** keep `Xtigervnc` bound strictly to `127.0.0.1:5901` and expose it to the tailnet with `tailscale serve --bg --tcp=5901 tcp://127.0.0.1:5901`.
  2. **Direct `tailscale0` bind (fallback):** bind `Xtigervnc` to the `tailscale0` IPv4 address (and restrict TCP `5901` to `tailscale0` in the host firewall) if Tailscale Serve is unavailable on the tailnet.

## Steps

### 1. Assess the Host (Read-Only First)

Inspect before modifying anything:

- OS/distribution, version, and CPU architecture (`uname -m`, `/etc/os-release`).
- Privilege level and init system (`id`, `systemctl is-system-running`).
- Existing Tailscale installation and status (`command -v tailscale`, `tailscale status`).
- Existing desktop/VNC services and listening ports (`ss -tlnp | grep 590`, existing `/home/<desktop-user>`).
- Host firewall (`ufw status`, `nft list ruleset`).

Adopt healthy existing components; do not wipe existing home directories, SSH keys, or Tailscale identity. If the host is already serving as an active exit node or desktop for other machines, confirm before restarting either service.

### 2. Set Up Tailscale as an Exit Node

1. **Install Tailscale** if missing, using the current official package repository for the distro.
2. **Enable IP forwarding** persistently so exit-node routing works:

   ```bash
   cat <<'EOF' > /etc/sysctl.d/99-tailscale-exit.conf
   net.ipv4.ip_forward = 1
   net.ipv6.conf.all.forwarding = 1
   EOF
   sysctl --system
   ```

   *(Optional performance tuning)*: if `ethtool` is available, enable UDP GRO forwarding on the default network interface per Tailscale's Linux exit-node documentation.

3. **Start and authenticate Tailscale:**
   - Ensure `tailscaled` is enabled and running (`systemctl enable --now tailscaled`).
   - Bring the node up as an exit node:

     ```bash
     tailscale up --advertise-exit-node --hostname=<node-name> --accept-dns=false
     ```

   - If login is required, pause and give the user the printed login URL.
   - Have the user complete two steps in the Tailscale admin console:
     1. Approve **Use as exit node** under *Edit route settings*.
     2. **Disable key expiry** for `<node-name>`.

### 3. Install XFCE Desktop and TigerVNC (`:5901`)

1. **Ensure `<desktop-user>` exists** (create a standard non-root user with a home directory if needed).
2. **Install desktop packages** (Debian/Ubuntu example; adapt for other distros):
   - Core desktop & VNC: `xfce4`, `xfce4-session`, `xfce4-goodies`, `xfce4-terminal`, `tigervnc-standalone-server`, `tigervnc-tools`, `dbus-x11`, `x11-xserver-utils`, `ca-certificates`, `curl`, `fonts-noto-cjk`.
   - Browser & utilities: `firefox` (on Ubuntu where `firefox` is a snap, use Mozilla's official APT repository or `ppa:mozillateam/ppa` if avoiding snaps), `git`, `tmux`, `htop`, `vim`, `python3`.
3. **Optional locale / time zone:**
   - Set time zone (`timedatectl set-timezone <timezone>` or `/etc/localtime`) and generate/apply `<locale>` if requested.
4. **Optional Node.js LTS & AI CLIs:**
   - Install current stable `nvm` + current Node.js LTS and any requested CLIs, then verify each installed CLI runs (`<cli> --version`).
5. **Set the VNC password privately:**
   - Check whether `/home/<desktop-user>/.vnc/passwd` already exists.
   - If it does **not** exist, stop and ask the user to set it directly on the host terminal:

     ```bash
     sudo -u <desktop-user> mkdir -p /home/<desktop-user>/.vnc
     sudo -u <desktop-user> vncpasswd
     chmod 600 /home/<desktop-user>/.vnc/passwd
     ```

   - Never ask for the VNC password in chat and never write it to scripts, logs, or Git.
6. **Create a launcher script and `systemd` service** so the desktop starts cleanly on boot and restarts on exit:
   - Wrapper script (e.g., `/usr/local/bin/vnc-desktop-session.sh`, executable):
     - Starts `Xtigervnc :1 -localhost yes -rfbport 5901 -SecurityTypes VncAuth -PasswordFile /home/<desktop-user>/.vnc/passwd -geometry 1920x1080 -depth 24 -AlwaysShared -desktop "<node-name>"`
     - Waits for `/tmp/.X11-unix/X1` and launches `dbus-launch --exit-with-session xfce4-session` with `DISPLAY=:1` and a per-user `XDG_RUNTIME_DIR`.
   - Unit file (`/etc/systemd/system/vnc-desktop.service`):
     - `User=<desktop-user>`, `After=network-online.target tailscaled.service`, `Restart=on-failure`, `RestartSec=5`.
     - Enable and start: `systemctl daemon-reload && systemctl enable --now vnc-desktop.service`.

### 4. Expose Port `5901` Over Tailscale Only

VNC traffic must stay strictly inside the WireGuard-encrypted tailnet and **never** be exposed to the public Internet.

- **Option A — Tailscale Serve (recommended):**
  Keep `Xtigervnc` bound to `127.0.0.1:5901` (`-localhost yes`) and publish TCP `5901` to the tailnet only:

  ```bash
  tailscale serve --bg --tcp=5901 tcp://127.0.0.1:5901
  ```

  This survives Tailscale IP changes and requires no extra firewall rules. **Never** use `tailscale funnel` for VNC.

- **Option B — Direct `tailscale0` bind (fallback):**
  If Tailscale Serve is not enabled on the tailnet, start `Xtigervnc` with `-localhost no -interface <tailscale-ip>` (resolved at service start from `tailscale ip -4`) and verify the host firewall blocks TCP `5901` on all non-`tailscale0` interfaces.

### 5. Verify End-to-End

Run these checks and report exact results:

1. **Services active:** `systemctl is-active tailscaled vnc-desktop` both return `active`.
2. **Exit node ready:** `tailscale status` shows `<node-name>` online and `offers exit node` (and `sysctl net.ipv4.ip_forward` is `1`).
3. **No public VNC exposure:** `ss -tlnp | grep 5901` confirms `Xtigervnc` is listening only on `127.0.0.1:5901` (Option A) or `<tailscale-ip>:5901` (Option B) — **never** `0.0.0.0:5901` or `*:5901`.
4. **Tailscale Serve active (Option A):** `tailscale serve status` shows TCP `5901` proxying to `tcp://127.0.0.1:5901`.
5. **Remote VNC banner check (from another tailnet peer):** connecting to `<tailscale-ip>:5901` (or `<node-name>:5901`) succeeds and returns an `RFB 003.008` banner.
6. **Client connection:** tell the user they can connect directly with any VNC client to `vnc://<node-name>:5901` (or `vnc://<tailscale-ip>:5901`).

## Rules

- **No secrets in repo, logs, or chat:** never store or print VNC passwords, Tailscale auth keys/state, SSH private keys, or AI CLI credentials.
- **Never expose VNC publicly:** never bind VNC to `0.0.0.0` without strict `tailscale0`-only firewalling, and never enable `tailscale funnel` for port `5901`.
- **Keep it portable and idempotent:** avoid hardcoding personal IPs, private tailnet domains, or machine-specific jump hosts; adopt healthy existing components and preserve user data.
- **Avoid unnecessary disruption:** do not restart an active exit node or live VNC session without warning the user when other peers rely on it.
