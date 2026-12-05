---
name: tailscale-userspace-vnc
description: Use when a rootless Linux workspace needs its own Tailscale IP for direct VNC on TCP 5901, or when a Mac sees that node in Tailscale but the VNC connection times out.
---

# Tailscale userspace VNC

Run a dedicated userspace Tailscale daemon as a regular tailnet node. Keep the authenticated VNC server on loopback and publish it through Tailscale Serve. The existing gateway keeps managing the workspace's exit-node route.

1. **Inspect first.** Check the workspace user, architecture, desktop, listeners, and Tailscale sockets. Confirm that the tailnet policy permits the intended viewers only on TCP 5901 for this node. Userspace networking can also forward other local ports permitted by that policy. Record the existing gateway's exit-node selection and working egress where you have access.
2. **Reuse the desktop.** Adopt a healthy loopback TigerVNC and XFCE session. For an empty rootless Alpine x86_64 container, follow the desktop-only path in [the setup guide](SETUP.md). Ask the operator to set a missing VNC password directly in their terminal.
3. **Start the workspace's node.** Give it its own persistent state, socket, and name. Keep the existing workspace routes and DNS. Qualify each Tailscale command with the dedicated socket. If the node needs sign-in, give the operator the one-time URL for the viewer's tailnet.
4. **Publish TCP 5901.** Verify a loopback-only VNC listener. On the dedicated socket, run `serve --bg --tcp=5901 tcp://127.0.0.1:5901` for tailnet-only access.
5. **Verify from the viewer.** Read the `RFB 003.008` greeting over ordinary TCP to the node's own address. If a competing Mac IPv4 route sends traffic away from Tailscale, test the node's Tailscale IPv6 address. Use the bracketed VNC URL when that test succeeds. A Tailscale ping establishes peer reachability. An authenticated VNC session establishes that the password and desktop work.

Report the desktop status, node name, verified IP and port, peer-side RFB result, and any remaining route or authentication step. Keep credentials, state, and real site addresses out of patches and logs.
