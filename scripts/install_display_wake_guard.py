#!/usr/bin/env python3
"""Install Mini-only screen-power notification bridge; no playback during install."""
import json,plistlib,subprocess,uuid
from pathlib import Path
root=Path(__file__).resolve().parents[1]
name='nagbot_display_wake_pause'
def osa(script,*args):return subprocess.check_output(['/usr/bin/osascript','-',*args],input=script,text=True)
rows=json.loads(osa('tell application "BetterTouchTool" to get_triggers'))
existing=next((x for x in rows if x.get('BTTTriggerName')==name),None)
if not existing:
 command='[[ $(/bin/hostname -s) == Mac-Mini ]] || exit 0\n(/opt/homebrew/bin/python3 "$HOME/NowPlaying/scripts/dock_display_pause.py" display-wake) </dev/null >>"$HOME/Library/Logs/NagBot/dock-display-pause.log" 2>&1 &!\nprint -r -- "queued"'
 trigger={'BTTTriggerType':643,'BTTTriggerClass':'BTTTriggerTypeOtherTriggers','BTTTriggerName':name,'BTTGestureNotes':'NagBot Mini screen wake pause','BTTUUID':str(uuid.uuid4()).upper(),'BTTActionsToExecute':[{'BTTPredefinedActionType':206,'BTTShellTaskActionScript':command,'BTTShellTaskActionConfig':'/bin/zsh:::-c:::-:::'}]}
 print(osa('on run argv\n tell application "BetterTouchTool" to add_new_trigger (item 1 of argv)\nend run',json.dumps(trigger)))
subprocess.run(['/usr/bin/swiftc',str(root/'scripts/display_wake_watch.swift'),'-o',str(root/'cache/display_wake_watch')],check=True)
label='com.nagbot.display-wake-pause'
log=Path.home()/'Library/Logs/NagBot/display-wake-pause.log'
plist=Path.home()/'Library/LaunchAgents'/f'{label}.plist'
data={'Label':label,'ProgramArguments':[str(root/'cache/display_wake_watch')],'RunAtLoad':True,'KeepAlive':True,'ThrottleInterval':10,'LimitLoadToSessionType':'Aqua','StandardOutPath':str(log),'StandardErrorPath':str(log)}
plist.write_bytes(plistlib.dumps(data))
print('Installed source/configuration; bootstrap LaunchAgent separately.')
