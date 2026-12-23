#!/bin/zsh

set -u

root="${NOWPLAYING_ROOT:-$HOME/NowPlaying}"
cache="$root/cache"
state_file="$cache/btt-media-state.json"
lock_dir="$cache/btt-media-state.lock"
mkdir -p "$cache"
mkdir "$lock_dir" 2>/dev/null || exit 0
trap 'rmdir "$lock_dir" 2>/dev/null || true' EXIT

configured_url="${HA_API_URL:-}"
configured_source="${SOURCE_DEVICE:-}"
if [[ -f "$root/config.local.sh" ]]; then
    source "$root/config.local.sh"
fi
[[ -n "$configured_url" ]] && HA_API_URL="$configured_url"
[[ -n "$configured_source" ]] && SOURCE_DEVICE="$configured_source"

info="${BTT_NOWPLAYING_INFO_JSON:-}"
if [[ -z "$info" ]]; then
    info=$(/usr/bin/perl -e 'alarm 2; exec {$ARGV[0]} @ARGV or die $!;' /usr/bin/osascript -e \
        'tell application "BetterTouchTool" to get_string_variable "BTTNowPlayingInfoSequoia"' \
        2>/dev/null)
fi

row=$(print -r -- "$info" | /usr/bin/jq -r '
    if (.isPlaying | type) != "boolean" then empty else
    [
      (.isPlaying | tostring),
      (.title // ""),
      (.artist // ""),
      (.album // ""),
      (.appName // ""),
      (.bundleIdentifier // ""),
      (.parentBundleIdentifier // ""),
      ((.duration // 0) | tonumber? // 0 | floor | tostring)
    ]
    | map(tostring | gsub("[\r\n]"; " ") | gsub("\u001f"; " "))
    | join("\u001f") end
' 2>/dev/null)
[[ -n "$row" ]] || exit 0

IFS=$'\x1f' read -r playing title artist album app_name bundle_id parent_bundle_id duration_sec <<< "$row"
previous_hint=$(/usr/bin/jq -c '[.info.isPlaying,.info.title,.info.artist,.info.appName,.info.bundleIdentifier,.info.parentBundleIdentifier]' "$state_file" 2>/dev/null || true)
current_hint=$(/usr/bin/jq -c '[.isPlaying,.title,.artist,.appName,.bundleIdentifier,.parentBundleIdentifier]' <<< "$info")
previous=$(/usr/bin/jq -r 'if (.is_playing|type)=="boolean" then .is_playing else empty end' "$state_file" 2>/dev/null)
observed_at=$(/bin/date -u '+%Y-%m-%dT%H:%M:%SZ')
temporary="${state_file}.$$"
/usr/bin/jq -e --argjson is_playing "$playing" --arg observed_at "$observed_at" \
    --argjson sampled_epoch "$(/bin/date +%s)" \
    '{is_playing:$is_playing,observed_at:$observed_at,sampled_epoch:$sampled_epoch,
      info:{isPlaying,title,artist,album,appName,bundleIdentifier,parentBundleIdentifier,duration}}' \
    <<< "$info" > "$temporary" || { /bin/rm -f "$temporary"; exit 0; }
/bin/mv "$temporary" "$state_file" || exit 0
[[ "$current_hint" != "$previous_hint" ]] || exit 0

# Wake the full scanner immediately. Its authoritative payload will replace the
# provisional MediaRemote payload below as soon as source discovery completes.
if [[ "${NOWPLAYING_DISABLE_SIGNAL:-false}" != "true" ]]; then
    pid=$(/usr/bin/jq -r '.pid // empty' "$root/cache/nowplaying.lock/lock.json" 2>/dev/null)
    if [[ ! "$pid" =~ ^[0-9]+$ ]]; then
        pid=$(cat "$root/cache/nowplaying.lock/pid" 2>/dev/null)
    fi
    if [[ "$pid" =~ ^[0-9]+$ ]]; then
        kill -USR1 "$pid" 2>/dev/null || true
    fi
fi

# Identity-only changes wake discovery but do not emit another provisional
# HA playback edge; the authoritative collector publishes the new metadata.
[[ "$playing" != "$previous" ]] || exit 0
[[ -n "${HA_API_URL:-}" ]] || exit 0

effective_bundle_id="${parent_bundle_id:-$bundle_id}"
case "$effective_bundle_id" in
    com.apple.Music)
        media_source="music"
        music_playing=true
        video_playing=false
        ;;
    org.videolan.vlc|org.videolan.vlc*)
        media_source="vlc"
        music_playing=false
        video_playing=true
        media_status_hint="Video"
        ;;
    com.apple.quicklook.QuickLookUIService|com.apple.quicklook.*)
        media_source="quicklook"
        music_playing=false
        video_playing=false
        media_status_hint="Playing"
        quicklook_path=""
        while IFS= read -r quicklook_pid; do
            [[ "$quicklook_pid" =~ ^[0-9]+$ ]] || continue
            quicklook_path=$(/usr/sbin/lsof -Fn -p "$quicklook_pid" 2>/dev/null |
                /usr/bin/sed -n 's/^n//p' |
                /usr/bin/grep -Ei '\.(mp3|m4a|aac|wav|aif|aiff|flac|alac|ogg|opus|wma|mp4|m4v|mov|mkv|avi|webm|mpeg|mpg|mjpeg|mjpg)$' |
                /usr/bin/tail -n 1)
            [[ -n "$quicklook_path" ]] && break
        done < <(/usr/bin/pgrep -f 'QuickLookUIService\.xpc/Contents/MacOS/QuickLookUIService' 2>/dev/null)
        quicklook_ext="${quicklook_path##*.}"
        quicklook_ext=$(printf '%s' "$quicklook_ext" | /usr/bin/tr '[:upper:]' '[:lower:]')
        case "$quicklook_ext" in
            mp3|m4a|aac|wav|aiff|aif|flac|alac|ogg|opus|wma)
                music_playing=true
                media_status_hint="Music" ;;
            mp4|m4v|mov|mkv|avi|webm|mpeg|mpg|mjpeg|mjpg)
                video_playing=true
                media_status_hint="Video" ;;
        esac
        if [[ -n "$quicklook_path" ]]; then
            title=$(/usr/bin/basename "$quicklook_path")
            title="${title%.*}"
        fi
        ;;
    com.apple.Safari|com.google.Chrome|com.google.Chrome.*)
        media_source="browser"
        music_playing=false
        video_playing=true
        ;;
    *)
        media_source="mediaremote"
        music_playing=false
        video_playing=true
        ;;
esac

# Browser MediaRemote records are not authoritative: Chrome/Safari can report
# an editor, PWA, or merely focused tab as playing, and can change owner when a
# different tab is foregrounded. Wake the authoritative browser scan above,
# but never publish browser metadata from this provisional path. The full tab
# scanner verifies real playback and publishes both playing and paused state.
if [[ "$media_source" == "browser" ]]; then
    exit 0
fi

if [[ "$playing" == "true" ]]; then
    media_status="${media_status_hint:-Playing}"
    [[ -n "$title" ]] || title="Loading media…"
    [[ -n "$artist" ]] || artist="${app_name:-Detecting source…}"
else
    media_status="Paused"
    video_playing=false
fi
[[ -n "$album" ]] || album="$app_name"

if [[ ! "$duration_sec" =~ ^[0-9]+$ ]]; then
    duration_sec=0
fi
printf -v duration_hms '%02d:%02d' $(( duration_sec / 60 )) $(( duration_sec % 60 ))
source_device="${SOURCE_DEVICE:-$(/usr/sbin/scutil --get ComputerName 2>/dev/null || /bin/hostname -s)}"
event_id="${source_device}-mediaremote-$(/usr/bin/python3 -c 'import time; print(int(time.time() * 1000))')"
volume_percent="${NOWPLAYING_VOLUME_PERCENT:-}"
if [[ -z "$volume_percent" ]]; then
    volume_percent=$(/usr/bin/python3 "$root/media_volume_read.py" 2>/dev/null || printf '0')
fi
[[ "$volume_percent" =~ ^[0-9]+$ ]] || volume_percent=0
(( volume_percent < 0 )) && volume_percent=0
(( volume_percent > 100 )) && volume_percent=100

payload=$(/usr/bin/jq -n \
    --argjson schema_version 2 \
    --arg event_id "$event_id" \
    --arg source_device "$source_device" \
    --arg sent_at "$observed_at" \
    --arg media_status "$media_status" \
    --arg media_source "$media_source" \
    --arg track "$title" \
    --arg artist "$artist" \
    --arg album "$album" \
    --arg duration "$duration_hms" \
    --argjson video_duration "$duration_sec" \
    --argjson volume_percent "${volume_percent:-0}" \
    --argjson video_playing "$video_playing" \
    --argjson music_app_playing "$music_playing" '
    {
      schema_version:$schema_version,
      event_id:$event_id,
      source_device:$source_device,
      sent_at:$sent_at,
      provisional:true,
      media_status:$media_status,
      media_source:$media_source,
      track:$track,
      artist:$artist,
      album:$album,
      summary:"",
      description:"",
      genre:"",
      year:"",
      currentTime:"00:00",
      duration:$duration,
      playback_position_percent:0,
      volume_percent:$volume_percent,
      playback_speed:"1.0",
      youtube_playing:false,
      video_playing:$video_playing,
      music_app_playing:$music_app_playing,
      idle_duration:0,
      video_duration:$video_duration,
      playlist:"",
      progress_bar_full:"",
      url:"",
      video_id:"",
      thumbnail:"",
      artwork_version:"",
      youtube_queue:[],
      youtube_queue_json:"{\"items\":[]}"
    }')

if [[ -n "${NOWPLAYING_PAYLOAD_FILE:-}" ]]; then
    print -r -- "$payload" > "$NOWPLAYING_PAYLOAD_FILE"
    exit 0
fi

/usr/bin/curl -sS --connect-timeout 1 --max-time 3 \
    -o /dev/null -X POST -H 'Content-Type: application/json' \
    -d "$payload" "$HA_API_URL" || true
