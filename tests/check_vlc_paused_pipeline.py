"""Run real VLC play/pause orchestration with isolated sensors/network."""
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
            'osascript': '#!/bin/bash\ncase "${1:-}" in\n*VLC_nowplaying*) echo \'{"playing":' + str(playing).lower() + ',"title":"Portlandia","raw_name":"Portlandia (2011) - S01E01","filename_guess":"Portlandia (2011) - S01E01 - Farm (1080p BluRay).mkv","media_path":"/test/Farm.mkv","duration":1349,"position":7,"poster":"https://example.test/art.jpg"}\';;\n*) echo \'{"playing":false,"isPlaying":false}\';;\nesac\n',
            'pgrep': '#!/bin/bash\n[[ "$*" == "-x VLC" ]] && exit 0\nexit 1\n',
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
        assert payload['media_source'] == 'vlc', payload
        assert payload['track'] == 'Farm', payload
        assert payload['url'] == '/test/Farm.mkv', payload
        assert payload['thumbnail'] == 'https://example.test/art.jpg', payload
        assert payload['video_duration'] == 1349, payload
        assert payload['currentTime'] == '00:07', payload
        assert payload['media_status'] == ('YouTube' if playing else 'Paused'), payload
        assert payload['video_playing'] == playing, payload
        assert payload['youtube_playing'] is False, payload
print('Passed full real-loop VLC active/paused payload identity regression with mocked sensors/network.')
