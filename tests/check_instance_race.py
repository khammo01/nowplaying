"""Stress the real startup path without sensors or external requests."""
import json, os, shutil, subprocess, tempfile, time
from pathlib import Path
ROOT = Path(__file__).resolve().parents[1]
with tempfile.TemporaryDirectory() as d:
    root = Path(d)
    source = (ROOT/'NowPlaying.sh').read_text().split('# Timing & Thresholds')[0]
    # Widen the exact mkdir -> owner JSON gap which previously allowed takeover.
    source = source.replace('python3 - "$LOCK_FILE"', 'sleep 0.2\npython3 - "$LOCK_FILE"')
    source += '\nprintf "%s\\n" "$$" >> "$NOWPLAYING_ROOT/winners"\nwhile true; do sleep 0.1; done\n'
    (root/'NowPlaying.sh').write_text(source)
    (root/'config.local.sh').write_text('HA_SERVER=invalid\nHA_API_URL=invalid\nHA_BASE_URL=invalid\nHA_AUDIO_ENTITY=test\nBEARER_TOKEN=test\n')
    env=dict(os.environ)
    env.pop('NOWPLAYING_LOCK_OWNER',None)
    env.pop('NOWPLAYING_CONFIG',None)
    jobs=[subprocess.Popen(['bash',str(root/'NowPlaying.sh')],env=env,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL) for _ in range(16)]
    try:
        time.sleep(2)
        winners=(root/'winners').read_text().splitlines()
        assert len(winners)==1,winners
        owner=int(winners[0])
        assert json.loads((root/'cache/nowplaying.lock/lock.json').read_text())['pid']==owner
        # Missing diagnostic metadata must never release the kernel lock.
        shutil.rmtree(root/'cache/nowplaying.lock')
        duplicate=subprocess.run(['bash',str(root/'NowPlaying.sh')],env=env,capture_output=True,timeout=5)
        assert duplicate.returncode==1
        assert len((root/'winners').read_text().splitlines())==1
    finally:
        for p in jobs:
            if p.poll() is None:p.terminate()
        for p in jobs:p.wait(timeout=5)
    # Owner exit releases the lock without unlinking its inode.
    next_job=subprocess.Popen(['bash',str(root/'NowPlaying.sh')],env=env,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
    try:
        time.sleep(1)
        assert len((root/'winners').read_text().splitlines())==2
    finally:
        next_job.terminate();next_job.wait(timeout=5)
print('Passed 16 simultaneous starts, missing metadata exclusion, and owner-exit recovery.')
