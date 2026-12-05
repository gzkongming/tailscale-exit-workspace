#!/bin/bash
# Hand Claude Code's working state over from one workspace instance to another.
# Claude runs in one instance at a time, like a baton: its login (the OAuth refresh
# token rotates) and its session files must not be used from two places at once.
# Run on a machine that can SSH to both hosts as root (CW_SSH/CW_SSH_PORT in
# hosts/<code>.env):   ./handover.sh <from> <to> [--dry-run]
#
# Copied from the source workspace's /home/dev, replacing the target's copies:
#   .claude/      sessions, memory, settings and hooks, skills, plugins, login
#   .claude.json  account and per-project state
#   .local/bin/   own tools (not the claude launcher; each instance installs its own)
#   every visible top-level entry, i.e. project directories such as my-project/
# Not copied: ~/.ssh (each instance keeps its own key), caches, the Claude binary.
# Files that exist only on the target are kept. The target's previous copies are saved
# first in /home/dev/.cw-handover/ (the newest 5 are kept), and memory files that are
# newer on the target, or exist only there, are listed so they can be merged by hand.
# Refuses while Claude Code is running in either workspace; the source is only read.
set -euo pipefail
cd "$(dirname "$0")"

instances() { (cd hosts && ls ./*.env | sed 's#^\./##; s/\.env$//' | tr '\n' ' '); }
usage() { echo "usage: $0 <from> <to> [--dry-run]  (one of: $(instances))" >&2; exit 2; }
from=${1:-}
to=${2:-}
[ -n "$from" ] && [ -n "$to" ] && [ "$from" != "$to" ] && [ -f "hosts/$from.env" ] && [ -f "hosts/$to.env" ] || usage
DRY=0
case ${3:-} in "") ;; --dry-run) DRY=1 ;; *) usage ;; esac

log() { printf '\n==> %s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

# code -> "ssh-target ssh-port workspace-container"
instance() {
    (
        # shellcheck source=/dev/null
        . "hosts/$1.env"
        [ -n "${CW_SSH:-}" ] && [ -n "${CW_WORKSPACE:-}" ] || exit 1
        echo "$CW_SSH ${CW_SSH_PORT:-22} $CW_WORKSPACE"
    )
}
read -r SRC_SSH SRC_PORT SRC_WS < <(instance "$from") || true
read -r DST_SSH DST_PORT DST_WS < <(instance "$to") || true
[ -n "${SRC_WS:-}" ] || die "CW_SSH or CW_WORKSPACE missing in hosts/$from.env"
[ -n "${DST_WS:-}" ] || die "CW_SSH or CW_WORKSPACE missing in hosts/$to.env"

src() { ssh -o BatchMode=yes -o ConnectTimeout=15 -p "$SRC_PORT" "$SRC_SSH" "$@"; }
dst() { ssh -o BatchMode=yes -o ConnectTimeout=15 -p "$DST_PORT" "$DST_SSH" "$@"; }

# Relative to /home/dev; --anchored so they don't match inside project copies
EXCLUDES=(--anchored --exclude=.claude/cache --exclude=.claude/downloads
    --exclude=.claude/shell-snapshots --exclude=.claude/backups --exclude=.local/bin/claude)

# Number of running Claude Code processes (the native binary lives under
# ~/.local/share/claude/versions/) in a workspace
claude_procs() {
    "$1" "docker exec -u dev $2 sh -c 'for p in /proc/[0-9]*; do readlink \$p/exe; done 2>/dev/null | grep -c /.local/share/claude/versions/ || true'"
}

# Memory files under ~/.claude/projects/*/memory/ as JSON {path: [mtime, md5]}
MEMLIST='
import hashlib, json, os, pathlib
base = pathlib.Path(os.path.expanduser("~/.claude/projects"))
out = {}
for f in base.glob("*/memory/**/*"):
    if f.is_file():
        out[str(f.relative_to(base))] = [f.stat().st_mtime, hashlib.md5(f.read_bytes()).hexdigest()]
print(json.dumps(out))
'

log "preflight ($from: $SRC_WS on $SRC_SSH -> $to: $DST_WS on $DST_SSH)"
for side in src dst; do
    if [ $side = src ]; then ws=$SRC_WS; code=$from; else ws=$DST_WS; code=$to; fi
    [ "$($side "docker inspect -f '{{.State.Running}}' $ws" 2>/dev/null)" = true ] \
        || die "$ws is not running (or the host is unreachable)"
    n=$(claude_procs $side "$ws")
    [ "$n" = 0 ] || die "Claude Code is running in $ws ($code); exit it there first"
done
src "docker exec -u dev $SRC_WS test -s /home/dev/.claude/.credentials.json" \
    || die "$SRC_WS has no Claude login (~/.claude/.credentials.json) to hand over"
echo "  both workspaces running, Claude Code not running in either"

# What to copy: Claude state plus the source home's visible top-level entries
paths=()
while IFS= read -r name; do
    case $name in .claude | .claude.json) paths+=("$name") ;; .*) ;; *) paths+=("$name") ;; esac
done < <(src "docker exec -u dev $SRC_WS ls -A /home/dev")
src "docker exec -u dev $SRC_WS test -d /home/dev/.local/bin" && paths+=(.local/bin)
qpaths=$(printf '%q ' "${paths[@]}")
qexcl=$(printf '%q ' "${EXCLUDES[@]}")
echo "  copy: ${paths[*]}"
src "docker exec -u dev -w /home/dev $SRC_WS du -sh -- $qpaths" | sed 's/^/    /'

log "memory differences on $to"
python3 -c '
import json, sys, datetime
s, d = json.loads(sys.argv[1]), json.loads(sys.argv[2])
fmt = lambda t: datetime.datetime.fromtimestamp(t).strftime("%Y-%m-%d %H:%M")
only = sorted(set(d) - set(s))
newer = sorted(p for p in set(d) & set(s) if d[p][1] != s[p][1] and d[p][0] > s[p][0])
for p in only: print("  only on target (kept):", p)
for p in newer: print("  newer on target (replaced; old copy in the backup):", p, fmt(d[p][0]), ">", fmt(s[p][0]))
if not only and not newer: print("  none (the target has nothing the source lacks)")
' "$(src "docker exec -i -u dev $SRC_WS python3 -" <<<"$MEMLIST")" \
  "$(dst "docker exec -i -u dev $DST_WS python3 -" <<<"$MEMLIST")"

if [ "$DRY" = 1 ]; then
    echo
    echo "Dry run: nothing changed."
    exit 0
fi

log "backup on $to"
ts=$(date +%Y%m%d-%H%M%S)
backup=.cw-handover/$ts-before-from-$from.tgz
dst "docker exec -u dev -w /home/dev $DST_WS sh -c 'mkdir -p .cw-handover && chmod 700 .cw-handover'"
dst "docker exec -u dev -w /home/dev $DST_WS tar -czf $backup --ignore-failed-read --warning=no-failed-read $qexcl -- $qpaths"
dst "docker exec -u dev -w /home/dev $DST_WS sh -c 'ls -1t .cw-handover/*.tgz | tail -n +6 | xargs -r rm -f'"
echo "  /home/dev/$backup ($(dst "docker exec -u dev -w /home/dev $DST_WS du -h $backup" | cut -f1))"

log "copy $from -> $to"
src "docker exec -u dev $SRC_WS tar -C /home/dev -czf - $qexcl -- $qpaths" \
    | dst "docker exec -i -u dev $DST_WS tar -C /home/dev -xzf -"
echo "  done"

log "check on $to"
dst "docker exec -u dev $DST_WS test -s /home/dev/.claude/.credentials.json" || die "login missing after the copy"
echo "  login present; sessions: $(dst "docker exec -u dev $DST_WS sh -c 'ls /home/dev/.claude/projects/*/*.jsonl 2>/dev/null | wc -l'")"
if v=$(dst "docker exec -u dev $DST_WS claude --version" 2>/dev/null); then
    echo "  Claude Code $v"
else
    echo "  Claude Code is not installed in $DST_WS: run ./deploy.sh $to on its host"
fi
echo
echo "Done. Claude now belongs to $to; don't start it in $from until you hand it back:"
echo "  ./handover.sh $to $from"
