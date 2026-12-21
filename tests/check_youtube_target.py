"""Shorts has hidden/preloaded videos: transport must use actual media."""
from pathlib import Path
import json,re,subprocess,tempfile
r=Path(__file__).resolve().parents[1]
s=(r/'youtube_target_command.applescript').read_text()
js=json.loads(re.search(r'set playPauseJS to (".*")',s).group(1))
inv=(r/'browser_inventory.applescript').read_text()
assert "videos.find(v=>!v.paused&&!v.ended&&v.readyState>=2)" in inv
cases=r'''
var innerHeight=1000,innerWidth=1000;
var location={pathname:'/shorts/a'}; var videos=[];var playerCalls=0;
var player={playVideo(){playerCalls++},pauseVideo(){playerCalls++}};
var document={querySelectorAll:()=>videos,querySelector:()=>null,getElementById:()=>player};
function video(paused,visible,ready=4){return {paused,ended:false,readyState:ready,currentTime:10,getBoundingClientRect:()=>({width:visible?400:0,height:visible?600:0,bottom:600,right:400,top:0,left:0}),play(){this.paused=false;this.plays=(this.plays||0)+1},pause(){this.paused=true;this.pauses=(this.pauses||0)+1}}}
function check(x,msg){if(!x)throw Error(msg)}
videos=[video(true,false,0),video(false,true),video(true,false)];
check(eval(command)==='paused','playing Shorts pauses');check(videos[1].pauses===1,'real Shorts target');check(!videos[0].plays,'hidden video not resumed');check(!playerCalls,'legacy player untouched for Shorts');
check(eval(command)==='playing','paused Shorts resumes');check(videos[1].plays===1,'visible Shorts resumes');
videos=[video(false,false),video(true,true)];check(eval(command)==='playing','visible paused Shorts beats hidden playing preload');check(videos[1].plays===1,'visible player resumes');check(!videos[0].pauses,'preload ignored');
videos=[video(true,false),video(false,false)];check(eval(command)==='paused','playing media wins even if background');
location.pathname='/watch';videos=[video(false,true)];check(eval(command)==='paused','regular watch pauses');check(playerCalls===1,'watch API paused');
videos=[];check(eval(command)==='no-video','empty does not start a player');
console.log('Passed Shorts hidden-video, resume, background, watch, and missing-video cases');
'''
with tempfile.TemporaryDirectory() as t:
 p=Path(t)/'checks.js';p.write_text('const command='+json.dumps(js)+';\n'+cases)
 subprocess.run(['osascript','-l','JavaScript',str(p)],check=True)
