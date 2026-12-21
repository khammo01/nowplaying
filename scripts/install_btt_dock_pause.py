#!/usr/bin/env python3
import argparse,json,shlex,subprocess,sys,uuid
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1]
parser=argparse.ArgumentParser()
parser.add_argument('--preset',default='Personal Mac')
parser.add_argument('--host',default='')
parser.add_argument('--python',default=sys.executable)
args=parser.parse_args()
PREFIX='NagBot LG display pause '+(args.host+' ' if args.host else '')
def osa(script,*args):
 return subprocess.run(['/usr/bin/osascript','-',*args],input=script,text=True,capture_output=True,check=True).stdout
existing=json.loads(osa('tell application "BetterTouchTool" to get_triggers'))
by_name={x.get('BTTGestureNotes'):x for x in existing}
for kind,code in [('connect',792),('disconnect',793)]:
 name=PREFIX+kind
 host_guard=(f'[[ $(/bin/hostname -s) == {shlex.quote(args.host)} ]] || exit 0\n' if args.host else '')
 command=host_guard+f'mkdir -p "$HOME/Library/Logs/NagBot"\n({shlex.quote(args.python)} "$HOME/NowPlaying/scripts/dock_display_pause.py" {kind}) </dev/null >>"$HOME/Library/Logs/NagBot/dock-display-pause.log" 2>&1 &!\nprint -r -- "queued"'
 trigger={'BTTTriggerType':code,'BTTTriggerClass':'BTTTriggerTypeOtherTriggers','BTTAdditionalConfiguration':'.*','BTTGestureNotes':name,'BTTTriggerNotes':name,'BTTTriggerTypeDescription':name,'BTTTriggerBelongsToPreset':args.preset,'BTTEnabled2':1,'BTTUUID':by_name.get(name,{}).get('BTTUUID',str(uuid.uuid4()).upper()),'BTTActionsToExecute':[{'BTTUUID':str(uuid.uuid4()).upper(),'BTTPredefinedActionType':206,'BTTPredefinedActionName':'Execute Shell Script  or  Task','BTTShellTaskActionScript':command,'BTTShellTaskActionConfig':'/bin/zsh:::-c:::-:::','BTTEnabled2':1,'BTTOrder':0}]}
 if name in by_name:raise SystemExit('Existing dock trigger found; inspect rather than duplicate')
 print(osa('on run argv\n tell application "BetterTouchTool" to add_new_trigger (item 1 of argv)\nend run',json.dumps(trigger)))
print('Installed scoped LG display connect/disconnect triggers')
