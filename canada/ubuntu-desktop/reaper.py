#!/usr/bin/env python3
"""Run a command as a child subreaper and reap every orphaned descendant.

The container's PID 1 doesn't reap orphans, so desktop apps killed on logout or
restart would linger as zombies; Firefox then sees its profile lock owned by a
"live" PID and refuses to start.
"""
import ctypes
import os
import signal
import sys

PR_SET_CHILD_SUBREAPER = 36
if ctypes.CDLL(None, use_errno=True).prctl(PR_SET_CHILD_SUBREAPER, 1, 0, 0, 0) != 0:
    sys.exit("prctl(PR_SET_CHILD_SUBREAPER) failed")

child = os.fork()
if child == 0:
    os.execvp(sys.argv[1], sys.argv[1:])


def forward(sig, _frame):
    try:
        os.kill(child, sig)
    except ProcessLookupError:
        pass


for s in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
    signal.signal(s, forward)

status = 0
while True:
    try:
        pid, st = os.wait()
    except ChildProcessError:
        break
    if pid == child:
        status = os.waitstatus_to_exitcode(st)
sys.exit(status if status >= 0 else 128 - status)
