#!/usr/bin/env python3
"""Bound native microphone reads, including when Core Audio stops responding."""
import argparse
import fcntl
import json
import os
from pathlib import Path
import signal
import subprocess
import time

ROOT = Path(__file__).resolve().parent
# Controller refreshes every 2s: a 30s cache replays the pre-toggle state.
# Coalesce near-simultaneous requests from both controllers, not user changes.
REFRESH_SECONDS = 1
PROBE_TIMEOUT = 5
PUBLISH_TIMEOUT = 2


def bounded_run(argv, timeout, **kwargs):
    # Kill the whole child group: terminating osascript alone can orphan its
    # shell/native audio child when an AppleEvent or Core Audio call hangs.
    child = subprocess.Popen(argv, start_new_session=True, stdout=subprocess.PIPE,
                             stderr=subprocess.DEVNULL, text=True, **kwargs)
    try:
        output, _ = child.communicate(timeout=timeout)
        return output.strip() if child.returncode == 0 else "unknown"
    except subprocess.TimeoutExpired:
        os.killpg(child.pid, signal.SIGKILL)
        child.communicate()
        return "unknown"


def refresh(root=ROOT, publish=True, refresh_seconds=REFRESH_SECONDS,
            probe_timeout=PROBE_TIMEOUT):
    cache = root / 'cache'
    cache.mkdir(parents=True, exist_ok=True)
    guard_dir = cache / 'microphone-mute.lock'
    guard_dir.mkdir(exist_ok=True)
    # The lock file is permanent. Never unlink it while another caller may
    # already have its inode open, or two callers can acquire different locks.
    with (guard_dir / 'guard').open('a+') as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return 'unknown'
        result_file = cache / 'microphone-mute.json'
        now = time.time()
        try:
            saved = json.loads(result_file.read_text())
            state = saved['state']
            age = now - float(saved['checked_at'])
            if state in ('muted', 'unmuted', 'unknown') and 0 <= age < refresh_seconds:
                return state
        except (OSError, ValueError, KeyError, TypeError):
            pass
        try:
            state = bounded_run([str(root / 'microphone_mute_state')], probe_timeout)
        except OSError:
            state = 'unknown'
        if state not in ('muted', 'unmuted'):
            state = 'unknown'
        tmp = result_file.with_suffix('.tmp')
        tmp.write_text(json.dumps({'state': state, 'checked_at': now}))
        tmp.replace(result_file)
        if publish:
            script = ('on run argv\n tell application "BetterTouchTool" to '
                      'set_string_variable "teams_mute_state" to (item 1 of argv)\nend run')
            # Hold the guard through publishing so slow BTT replies cannot
            # accumulate setters either. Unknown must not look like unmuted.
            bounded_run(['/usr/bin/osascript', '-e', script, state], PUBLISH_TIMEOUT)
        return state


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--state-only', action='store_true')
    args = parser.parse_args()
    print(refresh(publish=not args.state_only))


if __name__ == '__main__':
    main()
