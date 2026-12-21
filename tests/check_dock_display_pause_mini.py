#!/usr/bin/env python3
import importlib.util,tempfile
from pathlib import Path
from unittest.mock import patch
p=Path(__file__).resolve().parents[1]/'scripts/dock_display_pause_mini.py'
spec=importlib.util.spec_from_file_location('d',p);m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m)
assert m.changed(True,False) and m.changed(False,True)
assert not m.changed(None,True) and not m.changed(True,True) and not m.changed(False,False)
with tempfile.TemporaryDirectory() as d:
 m.CACHE=Path(d);m.STATE=m.CACHE/'state';m.MARKER=m.CACHE/'marker';m.save(True)
 with patch.object(m.sys,'argv',['guard','disconnect']),patch.object(m,'presence',side_effect=AssertionError('event path must not probe')),patch.object(m,'pause_all') as pause,patch.object(m.time,'sleep'):
  m.main();assert pause.call_count==3
 m.save(True)
 with patch.object(m.sys,'argv',['guard','lg-connect']),patch.object(m,'presence',side_effect=AssertionError('event path must not probe')),patch.object(m,'pause_all') as pause,patch.object(m,'stamp',side_effect=[0,1]):
  m.main();assert pause.call_count==0
text=p.read_text();assert 'togglePlayPause' not in text and 'playpause' not in text
print('LG transition scoping, bounded pause burst, manual-command cancellation and no-toggle checks passed')
# Built-in Work display inventory fallback and explicit Shortcut pause.
import json
from types import SimpleNamespace
lg={'_spdisplays_display-vendor-id':'1e6d','_spdisplays_display-product-id':'83cd','_spdisplays_display-serial-number':'1010101','spdisplays_online':'spdisplays_yes'}
with patch.object(m.Path,'is_file',return_value=False), patch.object(m.subprocess,'run') as run:
 run.return_value=SimpleNamespace(returncode=0,stdout=json.dumps({'SPDisplaysDataType':[{'spdisplays_ndrvs':[lg]}]}))
 assert m.presence() is True
 run.return_value=SimpleNamespace(returncode=0,stdout=json.dumps({'SPDisplaysDataType':[{'spdisplays_ndrvs':[]}]}))
 assert m.presence() is False
 assert m.system_pause_args()==['/usr/bin/shortcuts','run','Pause Media']
with patch.object(m.Path,'is_file',return_value=True):
 assert m.system_pause_args()==['/opt/homebrew/bin/nowplaying-cli','pause']
print('Work built-in display fallback and explicit Pause shortcut checks passed')

assert m.event_target('lg-connect',False) is True
assert m.event_target('lg-connect',True) is True
assert m.event_target('disconnect',True) is False
assert m.event_target('disconnect',False) is None
assert m.event_target('connect',False) is None
assert m.event_target('disconnect',None) is None
print('Authoritative filtered LG connect works regardless of stale cache; null disconnect cannot undo connect burst')

assert m.event_target('display-wake',False) is False
with tempfile.TemporaryDirectory() as d:
 m.CACHE=Path(d);m.STATE=m.CACHE/'state';m.MARKER=m.CACHE/'marker';m.save(False)
 (m.CACHE/'display-wake-intent.json').write_text(json.dumps({'stamp':0,'at':m.time.time()}))
 with patch.object(m.sys,'argv',['guard','display-wake']),patch.object(m,'pause_all') as pause,patch.object(m.time,'sleep'):
  m.main();assert pause.call_count==3
 (m.CACHE/'display-wake-intent.json').write_text(json.dumps({'stamp':99,'at':m.time.time()}))
 with patch.object(m.sys,'argv',['guard','display-wake']),patch.object(m,'pause_all') as pause:
  m.main();assert pause.call_count==0
print('Display-only wake independent of topology; intent during dispatch cancels pause')
