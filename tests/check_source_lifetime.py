from pathlib import Path
import importlib.util
import json
import subprocess
import tempfile
ROOT=Path(__file__).resolve().parents[1]
spec=importlib.util.spec_from_file_location('presence',ROOT/'scripts/media_source_present.py')
m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m)
u='https://youtube.com/watch?v=test';t={'url':u,'browser':'Safari','window_id':1}
for inv,old,expected in [({'updated_at':100,'tabs':[t]},None,True),({'updated_at':100,'tabs':[]},None,False),({'updated_at':0,'tabs':[]},None,None),({'updated_at':100,'tabs':[dict(t,window_id=2)]},t,False),({'updated_at':100},None,None)]:
 assert m.source_present(inv,u,101,old) is expected
# Exercise production orchestration, without apps or external network.
s=(ROOT/'NowPlaying.sh').read_text();fn=s[s.index('refresh_media_source_presence() {'):s.index('resolve_media_status() {')]
with tempfile.TemporaryDirectory() as tmp:
 p=Path(tmp);(p/'browser-inventory.json').write_text('{}')
 for source,vlc,running,expected in [('vlc','',False,'false'),('vlc',json.dumps({'media_path':'/video.mkv'}),True,'true'),('vlc',json.dumps({'omdb_error':'No media loaded'}),True,'false'),('vlc',json.dumps({'omdb_error':'timeout'}),True,'null')]:
  script=fn+'\npgrep() { return '+('0' if running else '1')+'; }\nrefresh_media_source_presence\nprintf "%s" "$media_source_present"'
  import os
  env=dict(os.environ,media_source=source,media_source_present='null',music_playing='false',youtube_playing='false',vlc_json=vlc,CACHE_ROOT=tmp,NOWPLAYING_ROOT=str(ROOT),resume_source_url='')
  got=subprocess.check_output(['bash','-c',script],env=env,text=True)
  assert got==expected,(source,got,expected)
print('Passed 9 source-lifetime scenarios: open/closed/replaced window, stale inventory, VLC quit/paused/unloaded/probe failure.')
