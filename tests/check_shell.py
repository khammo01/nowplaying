"""Run one real orchestration cycle with fake sensors and network commands."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
for playing in (False, True):
    with tempfile.TemporaryDirectory() as temp:
        root = Path(temp)
        shutil.copy2(ROOT / 'NowPlaying.sh', root / 'NowPlaying.sh')
        (root / 'config.local.sh').write_text('''HA_SERVER=unused.invalid
HA_API_URL=https://ha.invalid/webhook/test
HA_BASE_URL=https://ha.invalid
HA_AUDIO_ENTITY=input_boolean.test_mac
BEARER_TOKEN=test-only
OMDB_API_KEY=test-only
''')
        mock = root / 'bin'
        mock.mkdir()
        cache = root / 'cache'
        cache.mkdir()
        (cache / 'browser-inventory.json').write_text(json.dumps({
            'tabs': [
                {'is_youtube_video': True, 'title': 'Current - YouTube',
                 'url': 'https://www.youtube.com/watch?v=active123'},
                {'is_youtube_video': True, 'title': 'Queued video - YouTube',
                 'url': 'https://www.youtube.com/watch?v=queued456'},
            ]
        }))
        commands = {
            'sleep': '#!/bin/bash\nkill -TERM "$PPID"\n',
            'osascript': '#!/bin/bash\ncase "${1:-}" in\n*safari*) echo \'{"playing":' + str(playing).lower() + ',"title":"Test video","duration":60,"currentTime":2,"video_id":"active123","url":"https://www.youtube.com/watch?v=active123"}\';;\n-e) echo \'{"isPlaying":true,"title":"ECS Tuning - Checkout","artist":"Safari","album":"Safari","appName":"Safari","bundleIdentifier":"","parentBundleIdentifier":"","duration":0}\';;\n*) echo \'{"playing":false}\';;\nesac\n',
            'pmset': '#!/bin/bash\nexit 0\n',
            'ps': '#!/bin/bash\necho "2.5 coreaudiod"\n',
            'scp': '#!/bin/bash\nexit 0\n',
            'ssh': '#!/bin/bash\nexit 0\n',
            'curl': '#!/usr/bin/python3\nimport json,os,sys\nargs=sys.argv[1:]\nwith open(os.environ["MOCK_REQUESTS"],"a") as f: f.write(json.dumps(args)+"\\n")\nif any("img.youtube.com" in arg for arg in args) and "-o" in args:\n open(args[args.index("-o")+1],"wb").write(b"0"*16001)\nprint("200",end="")\n',
        }
        for name, content in commands.items():
            p = mock / name
            p.write_text(content)
            p.chmod(0o755)
        env = dict(os.environ, PATH=str(mock) + ':' + os.environ['PATH'],
                   MOCK_REQUESTS=str(root / 'requests.jsonl'), TERM='dumb')
        env.pop('NOWPLAYING_CONFIG', None)
        # The interactive status screen now waits with Bash's built-in `read`
        # instead of an external sleep command. Send its documented quit key
        # after the first fully emitted cycle so this remains a bounded
        # orchestration test rather than depending on the obsolete sleep mock.
        result = subprocess.run(['bash', str(root / 'NowPlaying.sh')], env=env,
                                capture_output=True, text=True, input="q\n", timeout=20)
        assert result.returncode == 0, result.stderr
        assert not result.stderr, result.stderr
        requests = [json.loads(line) for line in (root / 'requests.jsonl').read_text().splitlines()]
        service = next(r for r in requests if '/api/services/' in r[-1])
        assert service[-1] == 'https://ha.invalid/api/services/input_boolean/turn_' + ('on' if playing else 'off')
        assert json.loads(service[service.index('-d') + 1]) == {'entity_id': 'input_boolean.test_mac'}
        webhook = next(r for r in requests if r[-1] == 'https://ha.invalid/webhook/test')
        payload = json.loads(webhook[webhook.index('-d') + 1])
        assert payload['youtube_playing'] == playing, payload
        if not playing:
            assert payload['media_status'] != 'Playing', payload
            assert payload['track'] != 'ECS Tuning - Checkout', payload
        queue_ids = [item['video_id'] for item in payload['youtube_queue']]
        assert 'queued456' in queue_ids, payload['youtube_queue']
        assert ('active123' not in queue_ids) == playing, payload['youtube_queue']
        queued = next(item for item in payload['youtube_queue'] if item['video_id'] == 'queued456')
        assert queued['author'] == 'YouTube', queued
        assert queued['duration_sec'] == 0, queued
print('Passed idle/playing orchestration checks with isolated config and mocked network.')

# Closed stdin must retain the normal polling interval and stay interruptible.
import time
source = (ROOT / 'NowPlaying.sh').read_text()
wait_function = source[source.index('wait_for_command_or_timeout() {'):source.index('# Timing & Thresholds')]
prefix = 'immediate_poll_requested=false; sleep_pid=""\n' + wait_function
started = time.monotonic()
subprocess.run(['bash', '-c', prefix + '\nwait_for_command_or_timeout 1'],
               stdin=subprocess.DEVNULL, check=True, timeout=3)
assert 0.9 <= time.monotonic() - started < 2.5
program = prefix + '\ntrap \'immediate_poll_requested=true; [[ -n "$sleep_pid" ]] && kill "$sleep_pid" 2>/dev/null || true\' USR1\nwait_for_command_or_timeout 5'
process = subprocess.Popen(['bash', '-c', program], stdin=subprocess.DEVNULL)
time.sleep(0.15)
started = time.monotonic()
process.send_signal(__import__('signal').SIGUSR1)
process.wait(timeout=2)
assert time.monotonic() - started < 1.5
print('Passed closed-input pacing and immediate command wake-up checks.')
