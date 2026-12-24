"""Exercise fullscreen selection and system fallback without playing user media."""
import json
from pathlib import Path
import re
import subprocess
import tempfile
ROOT=Path(__file__).resolve().parents[1]
source=(ROOT/'youtube_target_command.applescript').read_text()
def replace_handler(text,name,body):
 return re.sub(r'^on '+name+r'\([^\n]*\).*?^end '+name+r'\s*$',body,text,flags=re.M|re.S,count=1)
with tempfile.TemporaryDirectory() as directory:
 p=Path(directory)
 # Run the actual command dispatch, with browser boundaries stubbed only.
 cases=[
  ('fullscreen paused wins cached background','target','{"Safari",1,"fullscreen"}','{"Safari",1,2,"https://www.youtube.com/watch?v=background"}','{"Safari",2,"background"}','{"Safari",3,"other"}','Safari|fullscreen'),
  ('normal cached identity','target','{}','{"Safari",1,2,"https://www.youtube.com/watch?v=background"}','{"Safari",2,"background"}','{}','Safari|background'),
  ('closed cached identity fails without other video','target','{}','{"Safari",1,2,"https://www.youtube.com/watch?v=closed"}','{}','{"Safari",3,"other"}','ERROR|The selected YouTube tab is no longer open'),
  ('system key preserves non YouTube source','system_playpause','{}','{"Safari",1,2,"https://netflix.com/watch/test"}','{}','{"Safari",3,"other"}','NO_TARGET|No current YouTube video found'),
  ('system key has no arbitrary playing fallback','system_playpause','{}','{}','{}','{"Safari",3,"other"}','NO_TARGET|No current YouTube video found'),
  ('system key uses paused fullscreen even with a cached background video','system_playpause','{"Safari",1,"fullscreen"}','{"Safari",1,2,"https://www.youtube.com/watch?v=background"}','{"Safari",2,"background"}','{}','fullscreen'),
 ]
 for name,command,full,cache,resolved,fallback,expected in cases:
  s=source
  for handler,args,value in [('resolve_fullscreen_target','',full),('read_cached_target','',cache),('resolve_cached_target','targetParts',resolved),('resolve_playing_fallback','',fallback)]:
   s=replace_handler(s,handler,f'on {handler}({args})\n return {value}\nend {handler}')
  s=replace_handler(s,'javascript_on_target','on javascript_on_target(targetParts, javascriptText)\n return item 3 of targetParts\nend javascript_on_target')
  script=p/'target.applescript';script.write_text(s)
  r=subprocess.run(['osascript',str(script),command],capture_output=True,text=True,check=True)
  assert r.stdout.strip()==expected,(name,r.stdout,r.stderr)
  print('PASS',name)
 # The exact fullscreen probe must recognize paused native/DOM presentation.
 probe=re.search(r'on fullscreen_probe_js\(\)\s+return ("(?:\\.|[^"\\])*")',source).group(1)
 js=json.loads(probe)
 test='''var expression=EXPR;var modes=['none','native','presentation','dom','webkit','player'];for(var mode of modes){var v={paused:true,ended:false,readyState:4,webkitDisplayingFullscreen:mode==='native',webkitPresentationMode:mode==='presentation'?'fullscreen':'inline'};var document={querySelectorAll:()=>[v],getElementById:()=>({classList:{contains:()=>mode==='player'}}),fullscreenElement:mode==='dom'?{}:null,webkitFullscreenElement:mode==='webkit'?{}:null};var got=eval(expression);if(got!==(mode!=='none'))throw Error(mode+': '+got);}console.log('PASS paused fullscreen presentation probes');'''.replace('EXPR',json.dumps(js))
 (p/'probe.js').write_text(test);subprocess.run(['osascript','-l','JavaScript',str(p/'probe.js')],check=True)
 # Exercise the actual shell routing with process boundaries replaced.
 for result,native_expected,status_expected in [('NO_TARGET|none',True,0),('ERROR|closed',False,1),('paused',False,0),('playing',False,0)]:
  script=p/'media_command.sh';native=p/'native';called=p/'native-called'
  fake=p/'osascript';fake.write_text('#!/bin/zsh\n[[ "$2" == system_playpause && -z "${3:-}" ]] || exit 77\nprint -r -- '+repr(result)+'\n');fake.chmod(0o755)
  native.write_text('#!/bin/zsh\ntouch '+str(called)+'\n');native.chmod(0o755)
  script.write_text((ROOT/'media_command.sh').read_text().replace('/usr/bin/osascript',str(fake)).replace('/opt/homebrew/bin/nowplaying-cli',str(native)))
  called.unlink(missing_ok=True);r=subprocess.run(['zsh',str(script),'system_playpause','youtube'],capture_output=True,text=True)
  assert r.returncode==status_expected,(result,r.stderr);assert called.exists()==native_expected,result
  print('PASS system routing',result)

# Missing optional CLI uses BTT system toggle only for an explicit command.
with tempfile.TemporaryDirectory() as directory:
 p=Path(directory); log=p/'calls'; fake=p/'osascript'
 fake.write_text('#!/bin/zsh\nif [[ "$1" == "-e" ]]; then print -r -- "$2" >> "'+str(log)+'"; else print -r -- "NO_TARGET|none"; fi\n');fake.chmod(0o755)
 script=p/'media_command.sh'
 script.write_text((ROOT/'media_command.sh').read_text().replace('/usr/bin/osascript',str(fake)).replace('/opt/homebrew/bin/nowplaying-cli',str(p/'missing-cli')))
 subprocess.run(['zsh',str(script),'system_playpause'],check=True,capture_output=True,text=True)
 assert 'BTTPredefinedActionType' in log.read_text() and '23' in log.read_text()
 print('PASS explicit controller fallback without optional CLI')

# The controller can still follow the live collector if a full scan times out.
# Use the actual cache-selection handler, replacing only its fixture paths.
import os
import time

with tempfile.TemporaryDirectory() as directory:
 p=Path(directory)
 inventory=p/'inventory.json'
 collector=p/'collector.txt'
 browser='Safari'
 fresh_url='https://www.youtube.com/watch?v=live'
 prior_url='https://www.youtube.com/watch?v=closed'
 row={'browser':browser,'window_index':1,'tab_index':3,'url':prior_url}
 s=replace_handler(source,'inventory_path',f'on inventory_path()\n return "{inventory}"\nend inventory_path')
 s=replace_handler(s,'collector_target_path',f'on collector_target_path()\n return "{collector}"\nend collector_target_path')
 s=re.sub(r'^on run argv$.*?^end run$', 'on run argv\n set picked to my read_cached_target()\n if (count of picked) ≥ 4 then return item 4 of picked\n return "none"\nend run',s,flags=re.M|re.S,count=1)
 script=p/'cache.applescript'
 script.write_text(s)
 for name, age, active, collector_age, expected in [
  ('stale scan uses live collector', 3600, row, 1, fresh_url),
  ('stale scan and stale collector do not resurrect closed video', 3600, row, 90, 'none'),
  ('fresh scan keeps selected identity', 4, row, 1, prior_url),
  ('fresh empty scan does not resurrect old selection', 4, None, 30, 'none'),
  ('startup without scan uses fresh collector', None, None, 1, fresh_url),
  ('stale scan without collector leaves native fallback available', 3600, row, None, 'none'),
 ]:
  now=time.time()
  inventory.unlink(missing_ok=True)
  collector.unlink(missing_ok=True)
  if age is not None:
   inventory.write_text(json.dumps({'updated_at':now-age,'active':active,'tabs':[]}))
  if collector_age is not None:
   collector.write_text(f'{browser}|1|3|{fresh_url}')
   os.utime(collector,(now-collector_age,now-collector_age))
  result=subprocess.run(['/usr/bin/osascript',str(script)],capture_output=True,text=True)
  assert result.returncode==0,(name,result.stderr)
  assert result.stdout.strip()==expected,(name,result.stdout,result.stderr)
  print('PASS',name)

# A silent player refusal must not be reported as success. A second request
# may only request Play on the same paused video; it must not toggle again.
for name, observed, final, expected in [
 ('already resumed', 'playing', 'playing', 'playing'),
 ('retry resumes', 'paused', 'playing', 'playing'),
 ('retry refused', 'paused', 'paused', 'ERROR|Requested playing but observed paused'),
 ('changed item', 'changed', 'changed', 'ERROR|Requested playing but observed changed'),
]:
 with tempfile.TemporaryDirectory() as directory:
  script=Path(directory)/'verify.applescript'
  s=replace_handler(source,'resolve_fullscreen_target','on resolve_fullscreen_target()\n return {"Safari",1,"fullscreen"}\nend resolve_fullscreen_target')
  s='property checks : 0\n'+s
  s=replace_handler(s,'javascript_on_target',f'''on javascript_on_target(targetParts, javascriptText)
 if javascriptText contains "const videos=" then return "playing"
 if javascriptText contains "const r=t.v.play()" then
  if checks is not 1 then error "Unexpected retry"
  return "requested"
 end if
 set checks to checks + 1
 if checks is 1 then return "{observed}"
 return "{final}"
end javascript_on_target''')
  script.write_text(s)
  r=subprocess.run(['osascript',str(script),'system_playpause'],capture_output=True,text=True,check=True)
  assert r.stdout.strip()==expected,(name,r.stdout,r.stderr)
  print('PASS',name)
