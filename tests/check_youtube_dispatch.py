"""Never let display pause requests or unknown modes fall through to Play."""
from pathlib import Path
import subprocess
r=Path(__file__).resolve().parents[1]
s=(r/'youtube_control.applescript').read_text()
run=s[s.index('on run argv'):s.index('end run')]
assert 'if actionName is "pause_all" then return my pause_all_youtube()' in run
assert 'if actionName is "play" then return my play_youtube()' in run
assert '\n\treturn my play_youtube()' not in run
handler=s[s.index('on pause_all_youtube()'):]
assert '.play(' not in handler and 'playVideo' not in handler
assert 'activate' not in handler and 'keystroke' not in handler
assert subprocess.check_output(['osascript',str(r/'youtube_control.applescript'),'definitely_invalid_action'],text=True).startswith('ERROR|Unknown YouTube action:')
print('Pause-only dispatch and fail-closed unknown command regression passed.')
