#!/usr/bin/env python3
"""with-timeout.py SECONDS CMD...: run CMD, and stop it if it runs past SECONDS (exit 124).

CMD leads its own process group, so stopping it stops the commands it started too. A
TERM, INT or HUP sent here stops CMD the same way (exit 128 + the signal's number).
"""
import os
import signal
import subprocess
import sys
import time

GRACE = 10


def killpg(pid, sig):
    try:
        os.killpg(pid, sig)
    except ProcessLookupError:
        pass


def stop(child):
    killpg(child.pid, signal.SIGTERM)
    try:
        child.wait(GRACE)
    except subprocess.TimeoutExpired:
        pass
    killpg(child.pid, signal.SIGKILL)
    child.wait()


def main():
    seconds, cmd = int(sys.argv[1]), sys.argv[2:]
    caught = []
    for sig in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
        signal.signal(sig, lambda signum, _frame: caught.append(signum))
    child = subprocess.Popen(cmd, start_new_session=True)
    end = time.monotonic() + seconds
    while child.poll() is None:
        if caught or time.monotonic() > end:
            stop(child)
            return 128 + caught[0] if caught else 124
        time.sleep(0.2)
    return child.returncode


sys.exit(main())
