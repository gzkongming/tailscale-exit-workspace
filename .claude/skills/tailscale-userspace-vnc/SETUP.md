# Rootless VNC setup

Run the Linux commands inside the target workspace from the repository root. Choose a short, unique Tailscale hostname. Keep the profile on a persistent volume owned by the workspace user.

The examples use `python3`, `curl`, `tar`, `sha256sum`, `install`, `setsid`, and `nohup`. For a minimal Alpine image, have the image owner include Python and curl with `apk add --no-cache curl python3`. The PRoot desktop also needs working PRoot tracing support and disk space for an Ubuntu root filesystem and packages.

```sh
repo=$(pwd -P)
node=workspace-vnc
profile="${XDG_DATA_HOME:-$HOME/.local/share}/tailscale-vnc/$node"
socket="$profile/tailscaled.sock"
umask 077
mkdir -p "$profile/bin" "$profile/state"
ts() { "$profile/bin/tailscale" --socket="$socket" "$@"; }
```

Keep the same profile on subsequent runs. When adopting an existing daemon, verify its socket, state directory, and node identity. Treat the host or gateway daemon as a separate service.

## Check the tailnet policy

Before enrolling, inventory listeners in the daemon's network namespace. Userspace networking can forward permitted traffic to local services even when their ports have no Serve mapping. For VNC-only access, have the tailnet administrator verify that the intended viewers can reach this node on TCP 5901 and that broad grants or ACL rules do not allow other traffic to it. A narrow grant cannot cancel a broader matching rule. [Tailscale netstack forwarding](https://github.com/tailscale/tailscale/issues/1454) · [How grants combine](https://tailscale.com/docs/features/access-control/grants/grants-explained)

For a fresh node, the administrator can configure the policy against a dedicated tag before the node has an IP. Add the approved tag during enrollment with an option such as `--advertise-tags=tag:workspace-vnc`. Verify the assigned tag and effective permissions before testing from a viewer.

## Prepare the loopback desktop

Check the existing desktop launcher and display. Inspect every listener on TCP 5901 with `ss -ltn` or the Linux proc tables.

```sh
for table in /proc/net/tcp /proc/net/tcp6; do
    [ -r "$table" ] || continue
    awk '$2 ~ /:170D$/ && $4 == "0A" { print FILENAME, $2 }' "$table"
done
```

`0100007F:170D` in `/proc/net/tcp` is IPv4 loopback port 5901. Reuse a running XFCE session if TigerVNC accepts connections on `127.0.0.1:5901`, requires a password, and listens only on loopback. Use the existing owner and launcher for a stopped desktop. If another service occupies the port, identify it before proceeding.

For an empty **rootless Alpine x86_64** container that supports PRoot, the [desktop adapter](../../../canada/RECOVERY.md) can provision Ubuntu, XFCE, and TigerVNC in a dedicated prefix. The `desktop` stage includes the adapter's browser, CLI, and locale defaults. The adapter maps its guest desktop user to the container user's UID and GID. Run the stage from a clean source checkout without a staged `canada/.vnc-password` file.

```sh
desktop_prefix="$profile/desktop"
test ! -e "$repo/canada/.vnc-password" &&
    env -u VNC_PASSWORD PREFIX="$desktop_prefix" sh "$repo/canada/bootstrap.sh" desktop
```

On a fresh install, the stage provisions the desktop and ends by reporting a missing password. Continue after confirming that this is the reported error. Set the password in an interactive terminal inside the workspace. The prompt hides input.

```sh
desktop="$desktop_prefix/ubuntu-desktop"
"$desktop/enter.sh" -u sh -eu -c '
    umask 077
    password_file="$HOME/.vnc/passwd"
    if [ ! -s "$password_file" ]; then
        mkdir -p "$HOME/.vnc"
        vncpasswd "$password_file"
        chmod 600 "$password_file"
    fi
    test -s "$password_file"
' &&
    "$desktop/desktop.sh" start &&
    "$desktop/desktop.sh" status
```

The `desktop` stage leaves Tailscale enrollment to the next section. The recovery adapter's `all`, `start`, and `ts.sh up` commands belong to its exit-node workflow.

If an existing Ubuntu desktop needs Firefox, use [Mozilla's signed APT repository](https://support.mozilla.org/en-US/kb/install-firefox-linux) inside the Ubuntu guest. Use its PRoot launcher for package administration and verify that Firefox opens a page as the desktop user on the existing XFCE display.

## Start and enroll the dedicated node

Reuse healthy installed binaries when available. The repository's resolver supplies the current stable static release and its SHA-256 checksum for new x86_64 installs.

```sh
(
    set -eu
    if [ ! -x "$profile/bin/tailscale" ] || [ ! -x "$profile/bin/tailscaled" ]; then
        release=$(python3 "$repo/canada/resolve.py" --tailscale-only)
        eval "$release"
        mkdir -p "$profile/downloads"
        archive="$profile/downloads/${TS_URL##*/}"
        curl -fsSL --retry 3 -o "$archive.part" "$TS_URL"
        printf '%s  %s\n' "$TS_SHA256" "$archive.part" | sha256sum -c
        mv "$archive.part" "$archive"
        bundle="tailscale_${TS_VERSION}_amd64"
        tar -xzf "$archive" -C "$profile/downloads" "$bundle/tailscale" "$bundle/tailscaled"
        install -m 700 "$profile/downloads/$bundle/tailscale" "$profile/bin/tailscale"
        install -m 700 "$profile/downloads/$bundle/tailscaled" "$profile/bin/tailscaled"
    fi
)
```

Start one daemon per profile. If the expected socket exists and `ts status --json >/dev/null 2>&1` succeeds, reuse that daemon. If the socket exists but the CLI fails, inspect the private log and confirm the recorded PID and command line before clearing a stale socket. For a fresh profile with no daemon or socket, run the following.

```sh
setsid nohup sh -c '
    printf "%s\n" "$$" >"$1/tailscaled.pid"
    exec "$1/bin/tailscaled" --tun=userspace-networking \
        --statedir="$1/state" --socket="$2" --port=0
' sh "$profile" "$socket" >>"$profile/tailscaled.log" 2>&1 </dev/null &
```

`--port=0` lets Tailscale choose its UDP transport port. Wait for the profile socket to answer and check the backend state and node identity without printing the peer inventory or login URL.

```sh
ts status --json --peers=false | python3 -c '
import json
import sys
status = json.load(sys.stdin)
node = status.get("Self") or {}
print("Backend state:", status.get("BackendState"))
print("Node:", node.get("HostName"))
print("Tailscale addresses:", status.get("TailscaleIPs"))
'
```

If the backend state is `NeedsLogin`, enroll the instance and open the printed URL using an account on the viewer's tailnet. Share the URL privately with the operator. If the node requires administrative approval, wait for that approval.

```sh
ts up --hostname="$node" --accept-dns=false --accept-routes=false --timeout=30s
```

If enrollment prints a login URL and then times out, finish signing in and recheck the backend state before retrying. If a retained profile is `Stopped`, resume it with `ts up --timeout=30s` after verifying its saved settings. Continue when the node is `Running` with the expected identity.

Verify that the dedicated node advertises no routes, uses no exit node of its own, and leaves workspace DNS settings in place. Filter preference output to the relevant fields.

```sh
ts ip -4
ts ip -6
ts debug prefs | python3 -c '
import json
import sys
prefs = json.load(sys.stdin)
for key in ("Hostname", "AdvertiseRoutes", "ExitNodeID", "ExitNodeIP", "RouteAll", "CorpDNS"):
    print(f"{key}: {prefs.get(key)}")
'
```

## Publish and verify TCP 5901

Use this probe inside the workspace with `host=127.0.0.1`. After publishing the service, repeat it from an authorized viewer with `host` set to the node's Tailscale address. Pass a bare IPv6 address to the probe.

```sh
python3 - "$host" <<'PY'
import socket
import sys

with socket.create_connection((sys.argv[1], 5901), timeout=5) as conn:
    with conn.makefile("rb") as stream:
        greeting = stream.readline(64)
if greeting != b"RFB 003.008\n":
    raise SystemExit(f"Unexpected VNC greeting: {greeting!r}")
print(greeting.decode().strip())
PY
```

On a Mac without Python, use `nc -6 -G 5 -w 5 "$host" 5901` for IPv6 or omit `-6` for IPv4. Close the connection after the banner appears.

Once the loopback probe passes, publish the raw TCP service on the dedicated socket. The command saves the Serve configuration for this node.

```sh
ts serve --bg --tcp=5901 tcp://127.0.0.1:5901
ts serve status
```

Confirm that TCP 5901 is **tailnet only**, then run the peer-side probe. If policy blocks the viewer, resolve the narrow permission with the tailnet administrator. When verifying VNC-only access, use policy tests to check both the approved viewer path and denied paths to this node. After a container restart, restart the desktop and daemon through the workspace's process supervisor with the same state and check the mapping again.

If Mac IPv4 times out while the Tailscale node is online, inspect the destination route with `route -n get "$host"`. If a physical interface owns the IPv4 route, test the node's Tailscale IPv6 address. A competing route for `100.64.0.0/10` can cause this symptom. The original route can stay in place when the IPv6 test succeeds. [Tailscale CGNAT troubleshooting](https://tailscale.com/docs/reference/troubleshooting/network-configuration/cgnat-conflicts)

Use `vnc://<node-v4>:5901` or `vnc://[<node-v6>]:5901` with the address that returned the greeting. In a viewer with separate host and port fields, enter the bare address and port `5901`. Finish by authenticating through the authorized viewer and opening XFCE. If you recorded the gateway's exit selection and egress before setup, verify that they still match.
