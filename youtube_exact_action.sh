#!/bin/zsh
# Exact video commands never fall back to whichever browser tab happens to be active.
set -u
root="$HOME/NowPlaying"
source "$root/config.local.sh"
source_name="${SOURCE_DEVICE:-$(/usr/sbin/scutil --get ComputerName 2>/dev/null || hostname -s)}"
if [[ "${(L)source_name}" == *mini* ]]; then source_name="Mac Mini"; else source_name="Work Mac"; fi
mode="${1:-play_selected_id}"
video_id="${2:-}"
resume_seconds="${3:-0}"
if [[ -z "$video_id" ]]; then
  video_id=$(/usr/bin/osascript -e 'tell application "BetterTouchTool" to get_string_variable "youtube_video_id"' 2>/dev/null)
  resume_seconds=$(/usr/bin/osascript -e 'tell application "BetterTouchTool" to get_string_variable "youtube_resume_seconds"' 2>/dev/null)
fi
[[ "$resume_seconds" == <-> ]] || resume_seconds=0
mkdir -p "$root/cache"
lock_dir="$root/cache/youtube-exact.lock"
acquired=0
for attempt in {1..300}; do
  if mkdir "$lock_dir" 2>/dev/null; then
    print -r -- "$$" > "$lock_dir/pid"
    acquired=1
    break
  fi
  if [[ -r "$lock_dir/pid" ]]; then
    owner_pid=$(<"$lock_dir/pid")
    if [[ "$owner_pid" == <-> ]] && ! kill -0 "$owner_pid" 2>/dev/null; then
      rm -f "$lock_dir/pid"
      rmdir "$lock_dir" 2>/dev/null || true
    fi
  fi
  sleep 0.1
done
if (( acquired )); then
  trap 'rm -f "$lock_dir/pid"; rmdir "$lock_dir" 2>/dev/null || true' EXIT
  compiled="$root/cache/youtube-control.scpt"
  if [[ ! -f "$compiled" || "$root/youtube_control.applescript" -nt "$compiled" ]]; then
    /usr/bin/osacompile -o "$compiled.tmp" "$root/youtube_control.applescript" && mv "$compiled.tmp" "$compiled"
  fi
  result=$(/usr/bin/osascript "$compiled" "$mode" "$video_id" "$resume_seconds" 2>&1)
else
  result='ERROR|Another video command is still running. Try again.'
fi
print -r -- "$result"
success=false
if [[ "$result" == OK\|* ]]; then
  success=true
  if [[ "$mode" == play* ]]; then
    snapshot=$(/usr/bin/osascript "$compiled" snapshot_id "$video_id" 2>/dev/null)
    metadata=$(print -r -- "$snapshot" | /usr/bin/jq -ce --arg source "$source_name" --arg id "$video_id" '. | select(.video_id==$id) | . + {source_device:$source,sent_at:(now | todateiso8601),schema_version:2,command_confirmed:true}')
    if [[ -n "$metadata" ]]; then
      for event_type in now_playing_source_metadata_update now_playing_metadata_update; do
        /usr/bin/curl --max-time 5 -fsS -X POST -H "Authorization: Bearer ${BEARER_TOKEN}" -H 'Content-Type: application/json' -d "$metadata" "${HA_BASE_URL%/}/api/events/$event_type" >/dev/null
      done
    fi
  fi
  pid=$(/usr/bin/jq -r '.pid // empty' "$root/cache/nowplaying.lock/lock.json" 2>/dev/null)
  if [[ "$mode" != close_id && "$pid" == <-> ]]; then kill -USR1 "$pid" 2>/dev/null || true; fi
else
  /usr/bin/osascript -e 'on run argv' -e 'display notification (item 1 of argv) with title "YouTube command failed"' -e 'end run' "$result" >/dev/null 2>&1
fi
payload=$(/usr/bin/jq -n --arg action "$mode" --arg id "$video_id" --arg source "$source_name" --arg message "$result" --argjson success "$success" '{action:$action,video_id:$id,source_device:$source,message:$message,success:$success}')
/usr/bin/curl --max-time 10 -fsS -X POST -H "Authorization: Bearer ${BEARER_TOKEN}" -H 'Content-Type: application/json' -d "$payload" "${HA_BASE_URL%/}/api/events/now_playing_command_result" >/dev/null

# Acknowledge the exact close first. Then refresh the inventory before signalling
# the collector, rather than letting its 30-second idle cache show the old row.
if [[ "$mode" == close_id && "$success" == true ]]; then
  (
    for cache_wait in {1..100}; do
      [[ -d "$root/cache/browser-inventory.lock" ]] || break
      sleep 0.1
    done
    "$root/refresh_browser_cache.sh" >/dev/null 2>&1
    [[ "$pid" == <-> ]] && kill -USR1 "$pid" 2>/dev/null || true
  ) </dev/null >/dev/null 2>&1 &!
fi
