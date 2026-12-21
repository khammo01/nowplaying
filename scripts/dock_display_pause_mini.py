#!/usr/bin/env python3
"""BTT display-event pause, scoped to the verified LG monitor UUID."""
import concurrent.futures,fcntl,json,shutil,subprocess,sys,time
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1]
CACHE=ROOT/'cache'
STATE=CACHE/'dock-lg-display-state.json'
LG_UUID='429F16D2-BA34-4BA0-AA8C-AE696CA34BE2'
MARKER=CACHE/'dock-guard-user-command-at'

def stamp():
 try:return MARKER.stat().st_mtime_ns
 except OSError:return 0

def presence():
 # Mini retains its verified displayplacer UUID. Work has no Homebrew tools;
 # use the OS display inventory and verified LG vendor/product/serial instead.
 tool=next((p for p in ('/usr/local/bin/displayplacer','/opt/homebrew/bin/displayplacer') if Path(p).is_file()),None)
 if tool:
  p=subprocess.run([tool,'list'],capture_output=True,text=True,timeout=3)
  if p.returncode or 'Persistent screen id:' not in p.stdout:raise RuntimeError('display snapshot unavailable')
  ids=[line.split(':',1)[1].strip() for line in p.stdout.splitlines() if line.startswith('Persistent screen id:')]
  return LG_UUID in ids
 p=subprocess.run(['/usr/sbin/system_profiler','SPDisplaysDataType','-json'],capture_output=True,text=True,timeout=3)
 if p.returncode:raise RuntimeError('display snapshot unavailable')
 data=json.loads(p.stdout)
 if not isinstance(data.get('SPDisplaysDataType'),list):raise RuntimeError('display snapshot invalid')
 screens=[d for gpu in data['SPDisplaysDataType'] for d in gpu.get('spdisplays_ndrvs',[])]
 return any(d.get('_spdisplays_display-vendor-id')=='1e6d' and d.get('_spdisplays_display-product-id')=='83cd' and d.get('_spdisplays_display-serial-number')=='1010101' and d.get('spdisplays_online')=='spdisplays_yes' for d in screens)

def system_pause_args():
 tool=next((p for p in ('/opt/homebrew/bin/nowplaying-cli','/usr/local/bin/nowplaying-cli') if Path(p).is_file()),None)
 # Work's existing Pause Media Shortcut was inspected: explicit Pause only,
 # local device. Never replace this with a media-key toggle.
 return [tool,'pause'] if tool else ['/usr/bin/shortcuts','run','Pause Media']

def save(present):
 tmp=STATE.with_suffix('.tmp');tmp.write_text(json.dumps({'present':present,'updated':time.time()}));tmp.replace(STATE)

def changed(before,after):return isinstance(before,bool) and isinstance(after,bool) and before!=after

def run_pause(label,args):
 try:
  p=subprocess.run(args,capture_output=True,text=True,timeout=4)
  print(f'{time.time():.3f} {label} exit={p.returncode} result={p.stdout.strip()}',flush=True)
 except Exception as e:print(f'{time.time():.3f} {label} failed={type(e).__name__}',flush=True)

def pause_all():
 # Run independently: a slow system media command cannot hold up Safari pause.
 with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
  pool.submit(run_pause,'system_pause',system_pause_args())
  pool.submit(run_pause,'youtube_pause_all',['/usr/bin/osascript',str(ROOT/'youtube_control.applescript'),'pause_all'])

def event_target(event,before):
 # lg-connect is emitted ONLY by the BTT LG-name-filtered trigger.
 if event=="display-wake":return before if isinstance(before,bool) else True
 if event=="lg-connect":return True
 if event=="disconnect" and before is True:return False
 return None

def main():
 CACHE.mkdir(exist_ok=True)
 if len(sys.argv)>1 and sys.argv[1]=='notify-wake':
  (CACHE/'display-wake-intent.json').write_text(json.dumps({'stamp':stamp(),'at':time.time()}))
  # Browser AppleEvents remain in BTT's established permission context.
  base=subprocess.run([str(ROOT/'scripts/find_btt_base.sh')],capture_output=True,text=True,timeout=5,check=True).stdout.strip()
  subprocess.run(['/usr/bin/curl','-fsS','--max-time','2',base+'/trigger_named_async_without_response/?trigger_name=nagbot_display_wake_pause'],capture_output=True,timeout=3,check=True)
  print(f'{time.time():.3f} screen wake dispatched to BTT',flush=True);return
 if len(sys.argv)>1 and sys.argv[1]=='seed':
  current=presence();save(current);print('seeded LG presence',current);return
 with (CACHE/'dock-display-pause.lock').open('a') as lock:
  try:fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
  except BlockingIOError:return
  try:before=json.loads(STATE.read_text()).get('present')
  except (OSError,ValueError):before=None
  event=sys.argv[1] if len(sys.argv)>1 else ''
  intent=stamp()
  if event=='display-wake':
   try: wake=json.loads((CACHE/'display-wake-intent.json').read_text())
   except (OSError,ValueError):return
   if time.time()-wake.get('at',0)>10 or wake.get('stamp')!=intent:
    print(f'{time.time():.3f} wake canceled: stale or user media command',flush=True);return
  current=event_target(event,before)
  if current is None:
   print(f'{time.time():.3f} display event ignored: {event} prior={before}',flush=True);return
  if event in ('lg-connect','disconnect'):
   guard=CACHE/'youtube-hdmi-guard-until'
   tmp=guard.with_suffix('.tmp')
   tmp.write_text(str(int(time.time()*1000)+20000));tmp.replace(guard)
  save(current)
  print(f'{time.time():.3f} BTT LG event {event} {before}->{current}',flush=True)
  # Bounded repeats catch delayed YouTube autoplay after layout settles.
  # Explicit NowPlaying play/next stops the remaining repeats.
  burst=time.monotonic()
  for offset in (0,1,3):
   wait=burst+offset-time.monotonic()
   if wait>0:time.sleep(wait)
   if stamp()!=intent:
    print(f'{time.time():.3f} pause burst canceled: user media command',flush=True);break
   if time.monotonic()-burst>4:break
   pause_all()
if __name__=='__main__':
 try:main()
 except Exception as e:print(f'{time.time():.3f} display guard skipped: {type(e).__name__}: {e}',flush=True)
