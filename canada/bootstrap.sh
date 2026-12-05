#!/bin/sh
# Rebuild the Canada container's services from this repo's canada/ directory, as the
# unprivileged container user (dev02; no root, no sudo):
#   ~/tailscale        userspace Tailscale exit node mtl-exit (ts.sh)
#   ~/ubuntu-desktop   proot Ubuntu LTS + XFCE + TigerVNC desktop (desktop.sh)
# Setup adopts existing installs and skips completed work, preserving the rootfs and
# login state while refreshing repo-managed scripts/config. It can be rerun after a
# failure. See RECOVERY.md for the whole procedure.
set -eu

usage() {
    cat >&2 <<'EOF'
Usage: bootstrap.sh plan|check [--strict]|tailscale|tailscale-upgrade|desktop|start|all|bg <stage>|follow
  plan       query current stable/LTS choices; install nothing
  check      check capabilities/health; report source drift as notes; changes nothing
  --strict   also fail check on missing/different repo-managed config and scripts
  tailscale  tailscale/tailscaled binaries and ts.sh
  tailscale-upgrade
             replace the installed Tailscale with TS_VERSION (default latest) and
             restart it, keeping the login; rolls back if it doesn't come back up
  desktop    proot, Ubuntu rootfs, packages, Node + AI CLIs, Quebec settings, desktop
             user, rootfs config files, VNC password
  start      start tailscaled and the desktop (163's tunnel unit also does this)
  all        tailscale, desktop, start
  bg <stage> run a stage detached (survives a dropped SSH session), log in ~/bootstrap.log
  follow     print the background run's log until it finishes
Env: VNC_PASSWORD  VNC password, needed only while the rootfs has none yet
     PREFIX        install under this directory instead of $HOME (tests)
     REBUILD_LOCK  optional resolve.py JSON record to reuse for missing components
     TS_VERSION, PROOT_VERSION, NVM_VERSION  latest (default) or an exact release
     UBUNTU_SERIES, NODE_VERSION            lts (default) or a release series/version
EOF
    exit 2
}

SRC=$(cd "$(dirname "$0")" && pwd)
PREFIX=${PREFIX:-$HOME}
T=$PREFIX/tailscale
D=$PREFIX/ubuntu-desktop
R=$D/rootfs
LOGFILE=$PREFIX/bootstrap.log
PIDFILE=$PREFIX/bootstrap.pid

# A fresh install resolves upstream once; interrupted runs reuse their own record.
# A healthy existing component is adopted without querying or enforcing today's version.
load_versions() {
    [ -n "${VERSIONS_READY:-}" ] && return 0
    record=$PREFIX/.cache/canada-recovery/resolved.json
    input=${REBUILD_LOCK:-}
    if [ -z "$input" ] && [ -f "$SRC/rebuild-lock.json" ]; then input=$SRC/rebuild-lock.json; fi
    if [ -n "$input" ]; then
        python3 "$SRC/resolve.py" --read "$input" --output "$record" >&2
    elif [ ! -f "$record" ]; then
        python3 "$SRC/resolve.py" --output "$record" >&2
    fi
    # resolve.py emits fixed variable names and shlex-quoted data, never raw JSON as code.
    values=$(python3 "$SRC/resolve.py" --read "$record" --format shell) || return 1
    eval "$values"
    VERSIONS_READY=1
}

# Installed packages that show each setup script has finished
DESKTOP_PKGS="xfce4 xfce4-goodies tigervnc-standalone-server tigervnc-tools dbus-x11 firefox fonts-noto-cjk python3-pip"
LOCALE_PKGS="locales tzdata firefox-locale-en hunspell-en-ca"
AI_CLIS="claude codex gemini copilot opencode qodercli"
# Scripts installed into ~/ubuntu-desktop (the install ones are kept there for reference)
DESKTOP_SCRIPTS="enter.sh desktop.sh reaper.py install-packages.sh install-node-cli.sh localize.sh"

log() { printf '\n==> %s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
sha_ok() { [ -f "$1" ] && [ "$(sha256sum "$1" | cut -d' ' -f1)" = "$2" ]; }

# url dest sha256: download unless already present and verified
fetch() {
    if sha_ok "$2" "$3"; then return 0; fi
    echo "  downloading $1"
    rm -f "$2.part"
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL --retry 3 -o "$2.part" "$1"
    else
        wget -q -O "$2.part" "$1"
    fi
    sha_ok "$2.part" "$3" || { rm -f "$2.part"; die "SHA-256 mismatch for $1"; }
    mv "$2.part" "$2"
}

# src dest mode: install when missing or different; the rename keeps running programs safe
put() {
    if cmp -s "$1" "$2"; then return 0; fi
    mkdir -p "$(dirname "$2")"
    cp "$1" "$2.new"
    chmod "$3" "$2.new"
    mv -f "$2.new" "$2"
    echo "  updated ${2#"$PREFIX"/}"
}

# dest mode < content
put_text() {
    tmp=$(mktemp)
    cat > "$tmp"
    put "$tmp" "$1" "$2"
    rm -f "$tmp"
}

# Files under ubuntu-desktop/rootfs/ in the repo go to the same path in the rootfs
overlay_files() { (cd "$SRC/ubuntu-desktop/rootfs" && find . -type f | sed 's#^\./##' | sort); }
overlay_mode() { case "$1" in */bin/*) echo 755 ;; *) echo 644 ;; esac; }

pkgs_installed() {
    st=$("$D/enter.sh" dpkg-query -W -f='${db:Status-Abbrev}\n' "$@" 2>/dev/null) || return 1
    [ -z "$(printf '%s\n' "$st" | grep -v '^ii')" ]
}

clis_installed() {
    [ -x "$D/enter.sh" ] && [ -x "$R/bin/bash" ] || return 1
    # Test capabilities, including installations that use PATH rather than nvm's layout.
    # Load only the known nvm setup, not arbitrary interactive/login startup files.
    "$D/enter.sh" /bin/bash -c '
        export NVM_DIR=/usr/local/nvm
        if [ -s "$NVM_DIR/nvm.sh" ]; then . "$NVM_DIR/nvm.sh"; fi
        for cli in node "$@"; do
            command -v "$cli" >/dev/null && "$cli" --version >/dev/null 2>&1 || exit 1
        done
    ' check-cli $AI_CLIS >/dev/null 2>&1
}

localized() {
    pkgs_installed $LOCALE_PKGS \
        && grep -q '^LANG=en_CA.UTF-8' "$R/etc/default/locale" 2>/dev/null \
        && [ "$(cat "$R/etc/timezone" 2>/dev/null)" = America/Toronto ] \
        && "$D/enter.sh" locale -a 2>/dev/null | grep -qx 'en_CA.utf8'
}

# script log: run a setup script inside the rootfs as fake root
run_in_rootfs() {
    put "$D/$1" "$R/tmp/$1" 755 >/dev/null
    echo "  running $1 (log: $2)"
    # Finish any dpkg run an earlier, interrupted bootstrap left half done
    "$D/enter.sh" dpkg --configure -a > "$2" 2>&1 || true
    if ! "$D/enter.sh" env NODE_VERSION="${NODE_VERSION:-lts/*}" NVM_INSTALLER=/tmp/nvm-install.sh "/tmp/$1" >> "$2" 2>&1; then
        tail -n 30 "$2" >&2
        die "$1 failed, see $2"
    fi
    rm -f "$R/tmp/$1"
}

# Alive and not a zombie (the container's PID 1 never reaps, so kill -0 isn't enough)
# alive PIDFILE [ARGV0-PATTERN]: the pattern guards against a PID reused after a restart
alive() {
    [ -f "$1" ] || return 1
    p=$(cat "$1")
    st=$(cut -d' ' -f3 "/proc/$p/stat" 2>/dev/null) || return 1
    [ -n "$st" ] && [ "$st" != Z ] || return 1
    [ -z "${2:-}" ] && return 0
    # shellcheck disable=SC2254
    case $( { tr '\0' '\n' < "/proc/$p/cmdline" | head -n 1; } 2>/dev/null) in $2) ;; *) return 1 ;; esac
}

ts_state() {
    "$T/tailscale" --socket="$T/tailscaled.sock" status --json 2>/dev/null \
        | python3 -c 'import json,sys; print(json.load(sys.stdin).get("BackendState",""))' 2>/dev/null || true
}

preflight() {
    [ "$(uname -m)" = x86_64 ] || die "this desktop adapter supports x86_64; assess this host and select/adapt a provider (see DESIGN.md)"
    for c in tar sha256sum python3 setsid nohup cmp; do
        command -v "$c" >/dev/null 2>&1 || die "missing command: $c"
    done
    command -v curl >/dev/null 2>&1 || command -v wget >/dev/null 2>&1 || die "need curl or wget"
}

do_tailscale() {
    log "tailscale"
    mkdir -p "$T/dl" "$T/state"
    put "$SRC/tailscale/ts.sh" "$T/ts.sh" 755
    if [ -x "$T/tailscaled" ] && "$T/tailscale" version >/dev/null 2>&1; then
        echo "  adopting installed binaries ($("$T/tailscale" version | head -n 1))"
        return 0
    fi
    load_versions
    tgz=${TS_URL##*/}
    fetch "$TS_URL" "$T/dl/$tgz" "$TS_SHA256"
    tar -xzf "$T/dl/$tgz" -C "$T/dl"
    put "$T/dl/tailscale_${TS_VERSION}_amd64/tailscale" "$T/tailscale" 755
    put "$T/dl/tailscale_${TS_VERSION}_amd64/tailscaled" "$T/tailscaled" 755
}

# PID 1 here never reaps, so a stopped process can stay a zombie
gone() { st=$(cut -d' ' -f3 "/proc/$1/stat" 2>/dev/null) || return 0; [ -z "$st" ] || [ "$st" = Z ]; }

# Stop tailscaled (if running), wait for it to exit, start it, wait for state $1
ts_restart() {
    if alive "$T/tailscaled.pid" '*/tailscaled'; then
        ts_pid=$(cat "$T/tailscaled.pid")
        "$T/ts.sh" stop
        for _ in $(seq 30); do gone "$ts_pid" && break; sleep 1; done
        gone "$ts_pid" || return 1
    fi
    "$T/ts.sh" start || return 1
    for _ in $(seq 60); do [ "$(ts_state)" = "$1" ] && return 0; sleep 2; done
    return 1
}

# The tailscale stage adopts what is installed; this one replaces it with TS_VERSION
# (default: latest stable). The login state in ~/tailscale/state is kept; the previous
# binaries stay as *.prev and come back automatically if the new ones don't reach the
# same state (Running when logged in). Workspaces are offline (fail-closed) for ~10-30 s.
do_tailscale_upgrade() {
    log "tailscale upgrade"
    [ -x "$T/tailscaled" ] && "$T/tailscale" version >/dev/null 2>&1 \
        || die "no working tailscale in $T; run the tailscale stage"
    put "$SRC/tailscale/ts.sh" "$T/ts.sh" 755
    values=$(python3 "$SRC/resolve.py" --tailscale-only) || die "could not resolve the Tailscale release"
    # resolve.py emits fixed variable names and shlex-quoted data
    eval "$values"
    have=$("$T/tailscale" version | head -n 1)
    if [ "$have" = "$TS_VERSION" ]; then echo "  already $have"; return 0; fi
    echo "  $have -> $TS_VERSION"
    mkdir -p "$T/dl"
    tgz=${TS_URL##*/}
    fetch "$TS_URL" "$T/dl/$tgz" "$TS_SHA256"
    tar -xzf "$T/dl/$tgz" -C "$T/dl"
    new=$T/dl/tailscale_${TS_VERSION}_amd64
    [ "$("$new/tailscale" version | head -n 1)" = "$TS_VERSION" ] || die "the downloaded tailscale does not run"
    was_running=
    before=
    if alive "$T/tailscaled.pid" '*/tailscaled'; then was_running=1; before=$(ts_state); fi
    cp -p "$T/tailscale" "$T/tailscale.prev"
    cp -p "$T/tailscaled" "$T/tailscaled.prev"
    put "$new/tailscale" "$T/tailscale" 755
    put "$new/tailscaled" "$T/tailscaled" 755
    if [ -n "$was_running" ]; then
        echo "  restarting tailscaled (was ${before:-unknown})"
        if ! ts_restart "${before:-Running}"; then
            echo "  not ${before:-Running} after the upgrade (state '$(ts_state)'); rolling back to $have" >&2
            put "$T/tailscale.prev" "$T/tailscale" 755
            put "$T/tailscaled.prev" "$T/tailscaled" 755
            ts_restart "${before:-Running}" || die "rollback to $have did not reach ${before:-Running}; see $T/tailscaled.log"
            die "upgrade to $TS_VERSION failed; rolled back to $have"
        fi
        echo "  tailscale: $(ts_state)"
    fi
    echo "  now $("$T/tailscale" version | head -n 1) (previous kept as tailscale.prev, tailscaled.prev)"
}

prepare_node() {
    # nvm's GNU tar + --no-same-owner fails restoring directory modes under this
    # PRoot combination. Extract the verified official binary on the real filesystem;
    # nvm can then activate it without extracting or silently compiling from source.
    load_versions
    fetch "$NVM_URL" "$D/dl/nvm-install.sh" "$NVM_SHA256"
    put "$D/dl/nvm-install.sh" "$R/tmp/nvm-install.sh" 755 >/dev/null
    if [ ! -s "$R/usr/local/nvm/nvm.sh" ]; then
        mkdir -p "$R/usr/local/nvm"
        echo "  installing nvm (log: $D/install-nvm.log)"
        "$D/enter.sh" env NVM_DIR=/usr/local/nvm PROFILE=/dev/null /bin/bash /tmp/nvm-install.sh > "$D/install-nvm.log" 2>&1 || {
            tail -n 20 "$D/install-nvm.log" >&2; die "nvm setup failed";
        }
    fi
    node_dir=$R/usr/local/nvm/versions/node/v$NODE_VERSION
    if "$D/enter.sh" "/usr/local/nvm/versions/node/v$NODE_VERSION/bin/node" --version >/dev/null 2>&1; then return; fi
    [ ! -e "$node_dir" ] || die "$node_dir exists but is incomplete; assess/move it aside before retrying"
    node_archive=${NODE_URL##*/}
    fetch "$NODE_URL" "$D/dl/$node_archive" "$NODE_SHA256"
    mkdir -p "$D/node.partial" "$R/usr/local/nvm/versions/node"
    tar -xJf "$D/dl/$node_archive" -C "$D/node.partial"
    mv "$D/node.partial/${node_archive%.tar.xz}" "$node_dir"
    rmdir "$D/node.partial"
    "$D/enter.sh" "/usr/local/nvm/versions/node/v$NODE_VERSION/bin/node" --version
}

do_desktop() {
    # Consume push.sh's private input only in the stage that needs it. In particular,
    # check and follow must not read or remove a password waiting for a later rebuild.
    if [ -f "$SRC/.vnc-password" ]; then
        VNC_PASSWORD=$(cat "$SRC/.vnc-password")
        export VNC_PASSWORD
        rm -f "$SRC/.vnc-password"
    fi
    if ! "$D/bin/proot" --version >/dev/null 2>&1 || [ ! -x "$R/usr/bin/dpkg" ] || ! clis_installed; then load_versions; fi
    log "desktop: scripts"
    mkdir -p "$D/dl" "$D/bin"
    for f in $DESKTOP_SCRIPTS; do put "$SRC/ubuntu-desktop/$f" "$D/$f" 755; done

    log "desktop: proot"
    if [ -x "$D/bin/proot" ] && "$D/bin/proot" --version >/dev/null 2>&1; then
        echo "  adopting installed proot"
    else
        fetch "$PROOT_URL" "$D/dl/proot" "$PROOT_SHA256"
        put "$D/dl/proot" "$D/bin/proot" 755
    fi

    log "desktop: Ubuntu rootfs"
    if [ -x "$R/usr/bin/dpkg" ]; then
        echo "  rootfs already extracted"
    else
        [ -e "$R" ] && die "$R exists but isn't a finished rootfs; move it aside and re-run"
        fetch "$UBUNTU_URL" "$D/dl/$UBUNTU_BASE" "$UBUNTU_SHA256"
        # Extract under a temporary name so an interrupted run never looks finished
        if [ -e "$R.partial" ]; then chmod -R u+w "$R.partial" 2>/dev/null || true; rm -rf "$R.partial"; fi
        mkdir "$R.partial"
        # Fake root so tar can restore ownership. No -l (link2symlink): real hard links
        # work in this container, and -l broke dpkg's perl-base upgrade.
        "$D/bin/proot" -0 tar -xzf "$D/dl/$UBUNTU_BASE" -C "$R.partial" --exclude='dev/*'
        [ -x "$R.partial/usr/bin/dpkg" ] || die "rootfs extraction failed"
        mv "$R.partial" "$R"
    fi

    log "desktop: rootfs base config"
    put /etc/resolv.conf "$R/etc/resolv.conf" 644
    printf '127.0.0.1 localhost\n::1 localhost ip6-localhost ip6-loopback\n127.0.1.1 ubuntu-desktop\n' \
        | put_text "$R/etc/hosts" 644
    echo ubuntu-desktop | put_text "$R/etc/hostname" 644
    # No services start inside proot
    printf '#!/bin/sh\nexit 101\n' | put_text "$R/usr/sbin/policy-rc.d" 755

    # The desktop runs as the real uid (fake root's D-Bus credentials are rejected), so the
    # rootfs needs a user dev02 with the container user's uid/gid
    log "desktop: user dev02"
    uid=$(id -u); gid=$(id -g)
    if grep -q '^dev02:' "$R/etc/passwd"; then
        have=$(grep '^dev02:' "$R/etc/passwd" | cut -d: -f3)
        [ "$have" = "$uid" ] || echo "  WARNING: rootfs dev02 has uid $have, container user has $uid"
        echo "  user dev02 already exists"
    else
        "$D/enter.sh" /bin/sh -c "groupadd -o -g $gid dev02 && useradd -o -m -u $uid -g $gid -s /bin/bash dev02"
    fi

    # Before the packages: the gtk-update-icon-cache wrapper prevents a hang during install
    log "desktop: rootfs config files"
    for f in $(overlay_files); do
        put "$SRC/ubuntu-desktop/rootfs/$f" "$R/$f" "$(overlay_mode "$f")"
    done

    log "desktop: packages (XFCE, TigerVNC, Firefox, fonts)"
    if pkgs_installed $DESKTOP_PKGS; then echo "  already installed"
    else run_in_rootfs install-packages.sh "$D/install.log"; fi

    log "desktop: Node.js and AI CLIs"
    if clis_installed; then echo "  already installed"
    else
        prepare_node
        run_in_rootfs install-node-cli.sh "$D/install-node-cli.log"
        rm -f "$R/tmp/nvm-install.sh"
    fi

    log "desktop: Quebec settings (en_CA, America/Toronto)"
    if localized; then echo "  already set"
    else run_in_rootfs localize.sh "$D/localize.log"; fi

    log "desktop: VNC password"
    P=$R/home/dev02/.vnc/passwd
    if [ -s "$P" ]; then
        echo "  already set"
    elif [ -n "${VNC_PASSWORD:-}" ]; then
        mkdir -p "$(dirname "$P")"
        printf '%s\n' "$VNC_PASSWORD" | "$D/enter.sh" -u /usr/bin/vncpasswd -f > "$P.new"
        chmod 600 "$P.new"
        mv "$P.new" "$P"
        echo "  set"
    else
        die "no VNC password yet: re-run with VNC_PASSWORD=... (push.sh passes it on)"
    fi
}

do_start() {
    log "start"
    "$T/ts.sh" start
    "$D/desktop.sh" start
    st=
    for _ in $(seq 20); do
        st=$(ts_state)
        case "$st" in Running|NeedsLogin|NeedsMachineAuth) break ;; esac
        sleep 1
    done
    echo "  tailscale: ${st:-unknown}"
    if [ "$st" != Running ]; then
        cat <<'EOF'

Tailscale needs a login (the state in ~/tailscale/state was lost):
  1. In the Tailscale admin console, delete the old offline "mtl-exit" node first,
     otherwise the new one is named mtl-exit-1 and the workspace gateways can't find it.
  2. Run ~/tailscale/ts.sh up, open the printed URL, sign in, then approve the node
     and tick "Use as exit node"; disable key expiry for it.
  3. On each workspace host: docker exec <gateway> ts-up.sh
     (163: canada-gateway, tor1: cw-tor1-gateway)
EOF
    fi
}

do_check() {
    problems=0
    ok() { printf '  ok        %s\n' "$*"; }
    bad() { printf '  %-9s %s\n' "$1" "$2"; problems=$((problems + 1)); }
    same() {
        if [ ! -e "$2" ]; then
            if [ "${STRICT_CHECK:-0}" = 1 ] || [ "${4:-required}" = required ]; then bad MISSING "$3"
            else printf '  NOTE      %s (repo overlay absent; review whether still needed)\n' "$3"; fi
        elif cmp -s "$1" "$2"; then ok "$3"
        elif [ "${STRICT_CHECK:-0}" = 1 ]; then bad DIFFERS "$3 (not the repo version)"
        else printf '  NOTE      %s (source differs; functional checks decide health)\n' "$3"; fi
    }

    log "tailscale"
    if [ -x "$T/tailscaled" ] && "$T/tailscale" version >/dev/null 2>&1; then
        ok "binaries ($("$T/tailscale" version | head -n 1))"
    else bad MISSING "working tailscale binaries"; fi
    same "$SRC/tailscale/ts.sh" "$T/ts.sh" "ts.sh"
    if alive "$T/tailscaled.pid" '*/tailscaled'; then
        st=$(ts_state)
        if [ "$st" = Running ]; then ok "tailscaled running, logged in"
        else bad LOGIN "tailscaled running, state ${st:-unknown} (needs ts.sh up)"; fi
    else bad STOPPED "tailscaled (ts.sh start)"; fi

    log "desktop"
    if [ -x "$D/bin/proot" ] && "$D/bin/proot" --version >/dev/null 2>&1; then ok "proot runs"; else bad MISSING "working proot"; fi
    for f in enter.sh desktop.sh reaper.py; do same "$SRC/ubuntu-desktop/$f" "$D/$f" "$f"; done
    for f in install-packages.sh install-node-cli.sh localize.sh; do same "$SRC/ubuntu-desktop/$f" "$D/$f" "$f" optional; done
    if [ ! -x "$R/usr/bin/dpkg" ]; then
        bad MISSING "Ubuntu rootfs (the remaining desktop checks need it)"
    else
        ok "Ubuntu rootfs"
        if pkgs_installed $DESKTOP_PKGS; then ok "desktop packages"; else bad MISSING "desktop packages"; fi
        if clis_installed; then ok "Node.js + AI CLIs"; else bad MISSING "Node.js + AI CLIs"; fi
        if localized; then ok "Quebec settings"; else bad MISSING "Quebec settings (en_CA, America/Toronto)"; fi
        have=$(grep '^dev02:' "$R/etc/passwd" 2>/dev/null | cut -d: -f3)
        if [ "$have" = "$(id -u)" ]; then ok "user dev02 (uid $have)"
        else bad BAD "rootfs user dev02 uid '${have}' vs container uid $(id -u)"; fi
        for f in $(overlay_files); do same "$SRC/ubuntu-desktop/rootfs/$f" "$R/$f" "rootfs /$f" optional; done
        if [ -s "$R/home/dev02/.vnc/passwd" ]; then ok "VNC password set"; else bad MISSING "VNC password"; fi
    fi
    if "$D/desktop.sh" status >/dev/null 2>&1; then ok "desktop running, VNC on 127.0.0.1:5901"
    else bad STOPPED "desktop (desktop.sh start)"; fi

    echo
    if [ "$problems" -eq 0 ]; then echo "check: all OK"; else echo "check: $problems problem(s)"; return 1; fi
}

case "${1:-}" in
    plan) exec python3 "$SRC/resolve.py" ;;
    check)
        case "${2:-}" in "") ;; --strict) STRICT_CHECK=1 ;; *) usage ;; esac
        do_check ;;
    tailscale) preflight; do_tailscale ;;
    tailscale-upgrade) preflight; do_tailscale_upgrade ;;
    desktop) preflight; do_desktop ;;
    start) do_start ;;
    all) preflight; do_tailscale; do_desktop; do_start ;;
    bg)
        [ $# -ge 2 ] || usage
        shift
        alive "$PIDFILE" && die "a bootstrap is already running (pid $(cat "$PIDFILE")); see: bootstrap.sh follow"
        setsid nohup sh -c 'sh "$0" "$@"; echo "BOOTSTRAP EXIT $?"' "$0" "$@" > "$LOGFILE" 2>&1 < /dev/null &
        echo $! > "$PIDFILE"
        echo "started in background (pid $!), log: $LOGFILE"
        ;;
    follow)
        n=0
        while :; do
            # Test liveness before reading, so the last lines are printed after it exits
            running=1
            alive "$PIDFILE" || running=
            total=$(wc -l < "$LOGFILE" 2>/dev/null || echo 0)
            if [ "$total" -gt "$n" ]; then sed -n "$((n + 1)),${total}p" "$LOGFILE"; fi
            n=$total
            if grep -q '^BOOTSTRAP EXIT' "$LOGFILE" 2>/dev/null; then break; fi
            [ -n "$running" ] || { echo "no bootstrap is running"; break; }
            sleep 3
        done
        code=$(sed -n 's/^BOOTSTRAP EXIT //p' "$LOGFILE" 2>/dev/null | tail -n 1)
        exit "${code:-1}"
        ;;
    *) usage ;;
esac
