"""Exercise production VLC parsing without launching apps or sending HA events."""
import json
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
source = (ROOT / 'NowPlaying.sh').read_text()
def function(name):
    start = source.index(name + '() {')
    return source[start:source.index('\n}\n', start) + 3]

script = '\n'.join(function(name) for name in (
    'parse_video_json', 'snapshot_last_known_media', 'resolve_media_status'))
script = '''normalize_bools() { :; }
normalize_ints() { :; }
music_playing=false; media_remote_playing=false; youtube_playing=false
quicklook_media_kind=""; idle_duration=0; PAUSED_WINDOW_SEC=300
last_known_track=""; last_known_artist=""; last_known_description=""
track=Previous; artist=Previous; url=previous; video_id=old
media_source="$1"
''' + script + '''
parse_video_json "$2" vlc
resolve_media_status
jq -n --arg track "$track" --arg url "$url" --arg source "$media_source" \\
 --arg status "$media_status" --arg playing "$youtube_playing" --arg id "$video_id" \\
 --arg last "$last_known_track" '{track:$track,url:$url,source:$source,status:$status,playing:$playing,id:$id,last:$last}'
'''
paused = dict(playing=False, title='Farm', media_path='/test/Portlandia.mkv', duration=1349, position=7)
with tempfile.TemporaryDirectory() as tmp:
    path = Path(tmp) / 'test.sh'
    path.write_text(script)
    def run(owner, data):
        result = subprocess.run(['bash', str(path), owner, json.dumps(data)], capture_output=True, text=True, check=True)
        assert not result.stderr, result.stderr
        return json.loads(result.stdout)
    for owner in ('', 'vlc'):
        r = run(owner, paused)
        assert (r['track'], r['url'], r['source'], r['status'], r['playing'], r['last']) == ('Farm', '/test/Portlandia.mkv', 'vlc', 'Paused', 'false', 'Farm'), r
        assert r['id'] == '', r
    for owner in ('music', 'youtube', 'quicklook'):
        r = run(owner, paused)
        assert (r['track'], r['url'], r['source']) == ('Previous', 'previous', owner), r
    r = run('', dict(playing=False, title='', raw_name='Raw filename', media_path='/test/file.mkv'))
    assert r['track'] == 'Raw filename' and r['status'] == 'Paused', r
    r = run('', dict(playing=False, media_path='/test/file.mkv'))
    assert r['track'] == 'file.mkv' and r['status'] == 'Paused', r
    r = run('', dict(playing=False))
    assert r['source'] == '' and r['status'] == 'Idle' and r['last'] == '', r
    r = run('youtube', dict(paused, playing=True))
    assert r['source'] == 'vlc' and r['status'] == 'YouTube' and r['playing'] == 'true', r
# Selection priority remains in the real orchestration loop, before VLC probing.
assert 'if [[ "$music_playing" != "true" && "$youtube_playing" != "true" &&' in source
assert 'track=""; artist=""; album=""; genre=""; year=""; summary=""; description=""\n            view_count=' not in source
print('Passed 9 VLC paused identity/selection/resume regression cases; no app/network actions.')
