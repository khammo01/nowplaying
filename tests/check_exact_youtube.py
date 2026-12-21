"""Exact identities and real playback acknowledgement, without browser mutations."""
import json
from pathlib import Path
import re
import subprocess
import tempfile
root=Path(__file__).resolve().parents[1]
with tempfile.TemporaryDirectory() as directory:
 compiled=Path(directory)/'controls.scpt'
 subprocess.run(['osacompile','-o',str(compiled),str(root/'youtube_control.applescript')],check=True)
 parser='''on run argv
 set controls to load script POSIX file (item 1 of argv)
 return controls's url_video_id(item 2 of argv)
end run'''
 cases={
  'https://www.youtube.com/watch?v=jNQXAC9IVRw&list=abc':'jNQXAC9IVRw',
  'https://m.youtube.com/watch?list=abc&v=jNQXAC9IVRw':'jNQXAC9IVRw',
  'https://www.youtube.com/shorts/M-PXBcudujs?feature=share':'M-PXBcudujs',
  'https://youtu.be/jNQXAC9IVRw?t=3':'jNQXAC9IVRw',
  'https://www.youtube.com/':'',
  'https://youtube.com.evil.example/watch?v=jNQXAC9IVRw':'',
  'https://example.com/?url=https://www.youtube.com/watch?v=jNQXAC9IVRw':'',
 }
 for url,expected in cases.items():
  got=subprocess.check_output(['osascript','-',str(compiled),url],input=parser,text=True).strip()
  assert got==expected,(url,got)
 invalid='''on run argv
 set controls to load script POSIX file (item 1 of argv)
 return controls's close_video_id("bad")
end run'''
 assert subprocess.check_output(['osascript','-',str(compiled)],input=invalid,text=True).startswith('ERROR|Invalid')
source=(root/'youtube_control.applescript').read_text()
new_page=re.search(r'set playResult to do JavaScript (?:\(my manual_play_guard\(\) & ";" & )?"(.+)"\)? in targetTab',source).group(1)
js='const code='+json.dumps(new_page)+r""";
var v={readyState:3,paused:false,ended:false,currentTime:4,play(){return {catch(){}}}};
var window={},document={title:'New video',querySelector:()=>v};
function expect(condition,message){if(!condition)throw new Error(message);}
expect(eval(code)==='WAIT','First observation cannot prove playback');
expect(eval(code)==='WAIT','A stationary clock is not successful playback');
v.currentTime=4.2;expect(eval(code).startsWith('OK'),'An advancing clock must acknowledge playback');
v.paused=true;v.play=()=>({catch(fn){fn(new Error('Autoplay denied'));}});
eval(code);expect(eval(code).includes('ERROR|YouTube playback was blocked: Autoplay denied'),'Rejected playback must be reported');
"""
with tempfile.TemporaryDirectory() as directory:
 script=Path(directory)/'new-playback.js';script.write_text(js)
 subprocess.run(['osascript','-l','JavaScript',str(script)],check=True)
print('Passed exact YouTube URL identities, invalid close rejection, and newly opened playback acknowledgement checks.')
