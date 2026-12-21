#!/bin/zsh
# Called only by an explicit dashboard press, never by polling.
set -eu
root="${0:A:h:h}"
target=$(/usr/bin/osascript -e 'tell application "BetterTouchTool" to get_string_variable "nowplaying_native_resume_target"')
kind=$(printf '%s' "$target" | jq -er '.kind')
identity=$(printf '%s' "$target" | jq -er '.identity | strings | select(length>0)')
/usr/bin/osascript "$root/scripts/resume_native_video.applescript" "$kind" "$identity"
pid=$(jq -er '.pid|numbers' "$root/cache/nowplaying.lock/lock.json" 2>/dev/null || true)
[[ "$pid" == <-> ]] && kill -USR1 "$pid" 2>/dev/null || true
