#!/usr/bin/env python3
"""A stalled native probe must not accumulate audio clients or descendants."""
import importlib.util
import json
import multiprocessing
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('mic_read', ROOT / 'microphone_mute_read.py')
mod = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = mod
spec.loader.exec_module(mod)


def main():
    with tempfile.TemporaryDirectory() as folder:
        root = Path(folder)
        helper = root / 'microphone_mute_state'
        calls = root / 'calls'
        def install(body):
            helper.write_text('#!/bin/sh\nprintf x >> "' + str(calls) + '"\n' + body)
            helper.chmod(0o755)
        for state in ('muted', 'unmuted', 'garbage'):
            install('echo ' + state + '\n')
            expected = state if state != 'garbage' else 'unknown'
            assert mod.refresh(root, publish=False, refresh_seconds=0, probe_timeout=10) == expected
        count = len(calls.read_text())
        assert mod.refresh(root, publish=False) == 'unknown'
        assert len(calls.read_text()) == count, 'Failure results must also throttle retries'
        # Concurrent callers must not spawn another native helper.
        install('sleep 1\necho muted\n')
        with multiprocessing.get_context('fork').Pool(8) as pool:
            results = pool.starmap(mod.refresh, [(root, False, 30, 10)] * 8)
        assert len(calls.read_text()) == count, 'Fresh cache must suppress parallel reads'
        (root / 'cache/microphone-mute.json').unlink()
        with multiprocessing.get_context('fork').Pool(8) as pool:
            results = pool.starmap(mod.refresh, [(root, False, 30, 10)] * 8)
        assert results.count('muted') >= 1
        assert len(calls.read_text()) == count + 1, 'Only one native probe may run'
        # A hung probe and its grandchild both have bounded lifetimes.
        pid_file = root / 'child.pid'
        install('sleep 60 &\necho $! > "' + str(pid_file) + '"\nwait\n')
        start = time.monotonic()
        assert mod.refresh(root, publish=False, refresh_seconds=0, probe_timeout=2) == 'unknown'
        assert time.monotonic() - start < 8
        if pid_file.exists():
            pid = int(pid_file.read_text())
            result = subprocess.run(['ps', '-p', str(pid), '-o', 'stat='], text=True, capture_output=True)
            assert not result.stdout.strip() or result.stdout.strip().startswith('Z'), result.stdout
        # Corrupt caches and clock rollback cannot masquerade as fresh state.
        install('echo unmuted\n')
        cache = root / 'cache/microphone-mute.json'
        for data in ('broken', json.dumps({'state': 'muted', 'checked_at': time.time() + 999})):
            cache.write_text(data)
            assert mod.refresh(root, publish=False, probe_timeout=10) == 'unmuted'
        # BTT publishing has its own deadline while the same guard is held.
        cache.unlink()
        with patch.object(mod, 'bounded_run', side_effect=['muted', 'unknown']) as run:
            assert mod.refresh(root) == 'muted'
            assert run.call_count == 2
            assert run.call_args.args[1] == mod.PUBLISH_TIMEOUT
            assert run.call_args.args[0][0] == '/usr/bin/osascript'
    print('Passed microphone single-flight, retry throttle, timeout and child cleanup checks.')


if __name__ == '__main__':
    main()
