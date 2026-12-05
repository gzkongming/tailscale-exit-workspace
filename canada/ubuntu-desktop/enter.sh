#!/bin/sh
# Run a command inside the Ubuntu rootfs via proot (default: login shell).
#   enter.sh [cmd...]      as fake root, for apt and admin work
#   enter.sh -u [cmd...]   as the desktop user dev02 (uid 1003, the real uid):
#                          D-Bus rejects the fake root's credentials, so the desktop runs this way
D="$(cd "$(dirname "$0")" && pwd)"
if [ "${1:-}" = "-u" ]; then
    shift; FAKE_ROOT=""; U=dev02; H=/home/dev02
else
    FAKE_ROOT="-0"; U=root; H=/root
fi
[ $# -eq 0 ] && set -- /bin/bash -l
unset LD_PRELOAD
exec "$D/bin/proot" $FAKE_ROOT --kill-on-exit -r "$D/rootfs" \
    -b /dev -b /proc -b /sys -b /dev/urandom:/dev/random \
    -w "$H" \
    /usr/bin/env -i HOME="$H" USER="$U" LOGNAME="$U" SHELL=/bin/bash \
    TERM="${TERM:-xterm-256color}" LANG=en_CA.UTF-8 LANGUAGE=en_CA:en TZ=America/Toronto \
    PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
    "$@"
