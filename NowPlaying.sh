#!/usr/bin/env bash
# ============================================================
# NagMenu NowPlaying
# ============================================================

set -u
debug_mode="false"
# debug_mode="true"
debugecho() { [[ "${debug_mode:-false}" == "true" ]] && echo "$@"; }
nodebug()   { [[ "${debug_mode:-false}" != "true" ]] && "$@"; }
export JQ_COLORS="0"
echo "Starting*** NagMenu NowPlaying ***"


# ============================================================
# Paths & Environment
# ============================================================

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"; NOWPLAYING_ROOT="$SCRIPT_DIR"; CACHE_ROOT="$NOWPLAYING_ROOT/cache"
SSH_ROOT="$NOWPLAYING_ROOT/ssh"; DEFAULT_ARTWORK="$NOWPLAYING_ROOT/default_music.jpg"
DEFAULT_VIDEO_ARTWORK="$NOWPLAYING_ROOT/default_video.jpg"
MUSIC_ART_CACHE="$CACHE_ROOT/music_artwork"
mkdir -p "$CACHE_ROOT" "$SSH_ROOT" "$MUSIC_ART_CACHE"
LOCK_DIR="$CACHE_ROOT/nowplaying.lock"
# ============================================================
# Home Assistant / Network
# ============================================================

# Local configuration is intentionally excluded from Git.
CONFIG_FILE="${NOWPLAYING_CONFIG:-$NOWPLAYING_ROOT/config.local.sh}"
if [[ ! -f "$CONFIG_FILE" ]]; then
    echo "Missing $CONFIG_FILE. Copy config.example.sh and fill in this Mac's settings." >&2
    exit 1
fi
source "$CONFIG_FILE"
SSH_KEY="${SSH_KEY:-$SSH_ROOT/id_ecdsa_ha}"
: "${HA_SERVER:?Set HA_SERVER in config.local.sh}"
: "${HA_API_URL:?Set HA_API_URL in config.local.sh}"
: "${HA_BASE_URL:?Set HA_BASE_URL in config.local.sh}"
: "${HA_AUDIO_ENTITY:?Set HA_AUDIO_ENTITY in config.local.sh}"
: "${BEARER_TOKEN:?Set BEARER_TOKEN in config.local.sh}"
export OMDB_API_KEY="${OMDB_API_KEY:-}"
SOURCE_DEVICE="${SOURCE_DEVICE:-$(scutil --get ComputerName 2>/dev/null || hostname -s)}"
PAYLOAD_SCHEMA_VERSION=2
for dependency in jq python3 curl osascript perl git; do
    command -v "$dependency" >/dev/null || { echo "Missing dependency: $dependency" >&2; exit 1; }
done

# Hold a kernel lock before inspecting the diagnostic PID directory. Never unlink
# this inode: replacing it would allow two owners to lock different files.
# Keep FD 9 across exec-based restarts; $$ is unchanged by exec.
if [[ "${NOWPLAYING_LOCK_OWNER:-}" != "$$" ]]; then
    exec 9>"$NOWPLAYING_ROOT/.nowplaying-instance.lock"
    if ! perl -MFcntl=:flock -e 'flock(STDIN, LOCK_EX | LOCK_NB) or exit 1' <&9; then
        echo "NowPlaying is already running (instance lock held); exiting." >&2
        exit 1
    fi
    export NOWPLAYING_LOCK_OWNER="$$"
fi

# The lock directory is atomic; lock.json makes the owner and start context
# inspectable while retaining read support for the legacy plain-text PID file.
LOCK_FILE="$LOCK_DIR/lock.json"
read_lock_pid() {
    if [[ -r "$LOCK_FILE" ]]; then
        python3 - "$LOCK_FILE" <<'PY' 2>/dev/null || true
import json
import sys

with open(sys.argv[1], encoding="utf-8") as handle:
    pid = json.load(handle).get("pid", "")
if isinstance(pid, int) and pid > 0:
    print(pid)
PY
    elif [[ -r "$LOCK_DIR/pid" ]]; then
        cat "$LOCK_DIR/pid" 2>/dev/null || true
    fi
}
cleanup_lock() {
    local owner_pid
    owner_pid=$(read_lock_pid)
    if [[ "$owner_pid" == "$$" ]]; then
        rm -rf "$LOCK_DIR"
    fi
}
if ! mkdir "$LOCK_DIR" 2>/dev/null; then
    lock_pid=$(read_lock_pid)
    if [[ "$lock_pid" =~ ^[0-9]+$ ]] && kill -0 "$lock_pid" 2>/dev/null; then
        echo "NowPlaying is already running as PID $lock_pid; exiting." >&2
        exit 1
    fi
    rm -rf "$LOCK_DIR"
    mkdir "$LOCK_DIR" || exit 1
fi
python3 - "$LOCK_FILE" "$$" "$NOWPLAYING_ROOT/NowPlaying.sh" "$(hostname -s)" <<'PY'
import datetime
import json
import os
import sys

path, pid, script, hostname = sys.argv[1:]
payload = {
    "pid": int(pid),
    "started_at": datetime.datetime.now(datetime.timezone.utc).isoformat(),
    "script": script,
    "hostname": hostname,
}
temporary = path + ".tmp"
with open(temporary, "w", encoding="utf-8") as handle:
    json.dump(payload, handle, separators=(",", ":"))
    handle.write("\n")
os.replace(temporary, path)
PY
sleep_pid=""; browser_pid=""; inventory_pid=""; immediate_poll_requested="false"
request_immediate_poll() {
    # Coalesce media events. Wake a sleeping poller, but let an in-flight
    # browser scan finish (or hit its deadline) instead of spawning replacements.
    immediate_poll_requested="true"
    [[ -n "${sleep_pid:-}" ]] && kill "$sleep_pid" 2>/dev/null || true
}
trap request_immediate_poll SIGUSR1
RUN_TMP=$(mktemp -d "${TMPDIR:-/tmp}/nowplaying.$$.XXXXXX") || exit 1
export NOWPLAYING_MUSIC_ARTWORK="$RUN_TMP/music_artwork.jpg"
media_broker_pid=""; media_broker_dir=""
unset NOWPLAYING_MEDIA_SCRIPT_SOCKET
start_media_script_broker() {
    [[ "${NOWPLAYING_PERSISTENT_OSA:-true}" == true &&
       -f "$NOWPLAYING_ROOT/scripts/media_script_broker.py" ]] || return 0
    media_broker_dir=$(mktemp -d /tmp/nagbot-media.XXXXXX) || return 0
    export NOWPLAYING_MEDIA_SCRIPT_SOCKET="$media_broker_dir/socket"
    python3 "$NOWPLAYING_ROOT/scripts/media_script_broker.py" serve "$NOWPLAYING_MEDIA_SCRIPT_SOCKET" \
        9>&- > /dev/null 2>&1 &
    media_broker_pid=$!
    # The broker opens its socket immediately; wait no more than one second.
    local i
    for i in {1..10}; do
        [[ -S "$NOWPLAYING_MEDIA_SCRIPT_SOCKET" ]] && return 0
        /bin/sleep 0.1
    done
    unset NOWPLAYING_MEDIA_SCRIPT_SOCKET
}
cleanup_instance() {
    if [[ -n "$browser_pid" ]]; then
        kill "$browser_pid" 2>/dev/null || true
        wait "$browser_pid" 2>/dev/null || true
    fi
    if [[ -n "$inventory_pid" ]]; then
        kill "$inventory_pid" 2>/dev/null || true
        wait "$inventory_pid" 2>/dev/null || true
    fi
    if [[ -n "$media_broker_pid" ]]; then
        kill "$media_broker_pid" 2>/dev/null || true
        wait "$media_broker_pid" 2>/dev/null || true
    fi
    [[ -z "$media_broker_dir" ]] || rm -rf "$media_broker_dir"
    cleanup_lock
    rm -rf "$RUN_TMP"
}
trap 'exit 0' SIGTERM SIGINT
trap cleanup_instance EXIT

wait_for_command_or_timeout() {
    local wait_seconds="${1%%.*}" key_pressed=""
    [[ "$wait_seconds" =~ ^[0-9]+$ ]] || wait_seconds=1
    (( wait_seconds >= 1 )) || wait_seconds=1
    local wait_started=$SECONDS wait_remaining
    if IFS= read -r -n 1 -t "$wait_seconds" key_pressed; then
        case "$key_pressed" in
            ''|r|R)
                immediate_poll_requested="true"
                ;;
            x|X)
                echo ""
                echo "Restarting NowPlaying..."
                cleanup_instance
                exec /bin/bash "$NOWPLAYING_ROOT/NowPlaying.sh"
                ;;
            q|Q)
                : > "$CACHE_ROOT/nowplaying-user-stopped"
                echo ""
                echo "NowPlaying stopped by user."
                exit 0
                ;;
        esac
    elif [[ ! -t 0 && "$immediate_poll_requested" != "true" ]]; then
        # Closed background stdin returns EOF immediately. Keep the same poll
        # delay as a terminal, while allowing SIGUSR1 to wake this sleep.
        wait_remaining=$((wait_seconds - (SECONDS - wait_started)))
        if (( wait_remaining > 0 )); then
            /bin/sleep "$wait_remaining" &
            sleep_pid=$!
            wait "$sleep_pid" 2>/dev/null || true
            sleep_pid=""
        fi
    fi
}
# Timing & Thresholds
# ============================================================

PAUSED_WINDOW_SEC=8; ACTIVE_CHECK_INTERVAL=3; PAUSED_CHECK_INTERVAL=4; IDLE_RECENT_CHECK_INTERVAL=6
IDLE_WARM_CHECK_INTERVAL=10; IDLE_LONG_CHECK_INTERVAL=15; IDLE_WARM_AFTER_SEC=60; IDLE_LONG_AFTER_SEC=300
CACHE_CLEANUP_INTERVAL=3600; next_check_interval="$ACTIVE_CHECK_INTERVAL"; last_polled_time="--:--:--.---"
last_cache_cleanup=0; last_browser_inventory=0
BROWSER_INVENTORY_ACTIVE_INTERVAL=12; BROWSER_INVENTORY_IDLE_INTERVAL=30
# UI/HA updates approximately every three seconds during playback. The confirmed
# player is sampled on each active cycle (two-second minimum); alternate sources
# are reconciled less often. Leave headroom for a sub-five-second seek update.
MEDIA_ACTIVE_PROBE_INTERVAL=2; MEDIA_ALTERNATE_PROBE_INTERVAL=24; MEDIA_IDLE_PROBE_INTERVAL=15
last_music_probe=-1000; last_browser_probe=-1000; last_vlc_probe=-1000
music_sample=''; browser_sample=''; vlc_sample=''
music_sample_at=-1000; browser_sample_at=-1000; vlc_sample_at=-1000
last_media_hint=""; force_media_discovery=true
last_gui_poll_started=-2
last_media_remote_sample=-30
media_remote_json='{}'
NOWPLAYING_AUTO_UPDATE_ENABLED="${NOWPLAYING_AUTO_UPDATE_ENABLED:-true}"
NOWPLAYING_AUTO_UPDATE_INTERVAL="${NOWPLAYING_AUTO_UPDATE_INTERVAL:-3600}"
last_auto_update_check=0


# ============================================================
# Media State / Metadata
# ============================================================

media_status="Idle"; music_playing="false"; youtube_playing="false"; media_remote_playing="false"; idle_start_epoch=""; idle_duration=0
track="startup"; artist="startup"; album="startup"; genre="startup"; year="startup"; summary=""; description="startup"
view_count=""; published_date=""; subscriber_count=""
thumbnail_url="/local/default_music.jpg"; duration_hms="00:00"; duration_sec=0; currentTime=0; currentTimehms="00:00"
playback_speed="1.0"; playback_position_percent=0; volume_percent=0; progress_bar_full=""; playlist_name=""; video_id=""; url=""; media_source=""
music_shuffle_enabled="false"; music_shuffle_available="false"; music_next_track=""
btt_track=""; btt_artist=""; btt_album=""; btt_app_name=""; btt_bundle_id=""; btt_parent_bundle_id=""; btt_duration_sec=0; btt_media_source="mediaremote"
quicklook_media_kind=""
# Source lifetime is distinct from the short Paused label and HA resume timeout.
media_source_present="null"; resume_source_url=""; last_emitted_source_present=""


# ============================================================
# Persistence / Previous State
# ============================================================

youtube_video_count=0; high_score=0; last_video_id=""; last_video_timestamp=0; last_sent_video_id=""
last_thumbnail_url=""; last_generic_artwork_key=""; last_known_track=""; last_known_artist=""; last_known_description=""
last_known_youtube_active="false"; last_music_artwork_hash=""; last_music_artwork_key=""; last_ha_media_active_state=""
last_ha_update_time_utc=""; last_ha_update_time_local="--:--:--.---"; last_emitted_state=""; last_idle_bucket=""
current_idle_bucket=""; last_emitted_queue_signature=""; last_successful_ha_emit_epoch=0; force_emit_this_poll="false"
artwork_version=""
artwork_url=""; controller_artwork_url=""
local_computer_active="true"; local_computer_locked="false"; local_display_asleep="false"; local_idle_seconds=0
local_activity_reason="active"; last_local_computer_active=""; local_activity_changed="false"
LOCAL_INACTIVE_CHECK_INTERVAL="${LOCAL_INACTIVE_CHECK_INTERVAL:-1}"
meeting_state="unknown"; last_meeting_check_epoch=0


# ============================================================
# Profiling
# ============================================================

music_poll_ms=0; browser_poll_ms=0; vlc_poll_ms=0; ha_network_ms=0; loop_work_ms=0; sleep_ms=0; profile_music_ms=0
profile_browser_ms=0; profile_vlc_ms=0; profile_ha_network_ms=0; profile_sleep_ms=0

# The content stamp survives restarts and ignores unchanged file touches.
nowplaying_changed_epoch=$(python3 "$NOWPLAYING_ROOT/scripts/nowplaying_version_stamp.py" \
    "$NOWPLAYING_ROOT" "$CACHE_ROOT/nowplaying-version.json" 2>/dev/null || true)
nowplaying_update_status="Update not checked"

nowplaying_updated_relative() {
    local updated="${nowplaying_changed_epoch:-}" now delta value unit
    [[ "$updated" =~ ^[0-9]+$ ]] || { printf unknown; return; }
    now=$(epoch_now)
    delta=$(( now - updated ))
    (( delta < 0 )) && delta=0
    if (( delta < 60 )); then
        printf 'just now'
    elif (( delta < 3600 )); then
        value=$(( delta / 60 )); unit="minute"
        (( value != 1 )) && unit="minutes"
        printf '%d %s ago' "$value" "$unit"
    elif (( delta < 86400 )); then
        value=$(( delta / 3600 )); unit="hour"
        (( value != 1 )) && unit="hours"
        printf '%d %s ago' "$value" "$unit"
    else
        value=$(( delta / 86400 )); unit="day"
        (( value != 1 )) && unit="days"
        printf '%d %s ago' "$value" "$unit"
    fi
}


# ============================================================
# Generic Helpers
# ============================================================

timestamp_ms() {
    perl -MTime::HiRes=time -e 'printf "%.0f\n", time() * 1000'
}
clock_now_ms() {
    perl -MPOSIX=strftime -MTime::HiRes=time -e '
        $t = time();
        $whole = int($t);
        $ms = int(($t - $whole) * 1000);
        printf "%s.%03d\n",
            strftime("%H:%M:%S", localtime($whole)),
            $ms;
    '
}
epoch_now() { date +%s; }
# The alarm survives exec: the GUI client itself is bounded, not a wrapper
# process that can die while leaving an osascript behind.
bounded_osascript() {
    local timeout="$1"; shift
    if [[ -n "${NOWPLAYING_MEDIA_SCRIPT_SOCKET:-}" ]]; then
        exec python3 "$NOWPLAYING_ROOT/scripts/media_script_broker.py" call-fallback \
            "$NOWPLAYING_MEDIA_SCRIPT_SOCKET" "$timeout" "$@"
    fi
    exec perl -e 'my $seconds = shift; alarm($seconds); exec {$ARGV[0]} @ARGV or die $!;' "$timeout" osascript "$@"
}
# Playback hints request discovery but never establish browser playback.
media_probe_due() {
    local source="$1" previous_probe="$2" interval="$MEDIA_IDLE_PROBE_INTERVAL"
    [[ "$force_media_discovery" == true ]] && return 0
    case "$previous_media_status" in
        Music|YouTube|Playing)
            interval="$MEDIA_ALTERNATE_PROBE_INTERVAL"
            [[ "$previous_media_source" == "$source" ]] && interval="$MEDIA_ACTIVE_PROBE_INTERVAL"
            ;;
    esac
    (( SECONDS - previous_probe >= interval ))
}
# Project from the last real reading, never from another projection. Do not
# advance paused/unknown/expired samples or past the known duration.
project_media_sample() {
    local json="$1" sampled_at="$2" source="$3" rate=""
    local age=$(( SECONDS - sampled_at ))
    [[ -n "$json" ]] || return 0
    (( age > 0 && age <= MEDIA_ACTIVE_PROBE_INTERVAL + 4 )) || { printf '%s' "$json"; return; }
    if [[ "$source" == vlc && -s "$CACHE_ROOT/vlc-playback-speed" ]]; then
        rate=$(<"$CACHE_ROOT/vlc-playback-speed")
    fi
    jq -c --argjson age "$age" --arg rate "$rate" '
      if ((.playing|tostring) == "true") then
        ((.video_duration // .duration_sec // .duration // 0)|tonumber? // 0) as $duration
        | ((.currentTime // .current_time // .position // 0)|tonumber? // 0) as $position
        | (($rate|tonumber?) // ((.playbackRate // .playback_speed // 1)|tonumber? // 1)) as $speed
        | if $duration > 0 and $speed > 0 and $position >= 0 then
            ([$duration, $position + ($age * $speed)]|min|floor) as $next
            | if has("currentTime") then .currentTime=$next
              elif has("current_time") then .current_time=$next
              else .position=$next end
          else . end
      else . end' <<< "$json" 2>/dev/null || printf '%s' "$json"
}
cecho()     { printf '%b\n' "$1"; }
read_meeting_state() {
    local now response state
    now=$(epoch_now)
    (( now - last_meeting_check_epoch >= 30 )) || return 0
    last_meeting_check_epoch="$now"
    response=$(curl -fsS --connect-timeout 1 --max-time 2 \
        -H "Authorization: Bearer $BEARER_TOKEN" \
        "$HA_BASE_URL/api/states/${HA_MEETING_ENTITY:-input_boolean.in_a_work_meeting}" \
        2>/dev/null || true)
    [[ -n "$response" ]] || response='{}'
    state=$(jq -r '.state // "unknown"' <<<"$response" 2>/dev/null || printf unknown)
    case "$state" in
        on|off) meeting_state="$state" ;;
        *) meeting_state="unknown" ;;
    esac
}
meeting_status_label() {
    case "$meeting_state" in
        on) printf 'In A Meeting' ;;
        off) printf 'Not In A Meeting' ;;
        *) printf 'Meeting status unavailable' ;;
    esac
}
display_media_status() {
    if [[ "${meeting_state:-unknown}" == "on" ]]; then
        printf 'In a Meeting'
    else
        printf '%s' "$media_status"
    fi
}
is_youtube_playback_url() {
    [[ "${url:-}" =~ ^https?://([[:alnum:]-]+\.)*(youtube\.com|youtu\.be)([/?:#]|$) ]]
}
ensure_nagbot_computer_agent() {
    # Aqua launchd owns the helper when installed.
    [[ -f "$HOME/Library/LaunchAgents/com.nagbot.computer-activity.plist" ]] && return
    local pid_file="$CACHE_ROOT/nagbot-computer-agent.lock/pid" pid=""
    [[ -r "$pid_file" ]] && pid=$(<"$pid_file")
    if [[ "$pid" =~ ^[0-9]+$ ]] && kill -0 "$pid" 2>/dev/null; then
        return
    fi
    # A removed/stale lock directory must not turn a still-running agent into
    # an orphan and start another copy. This also repairs older duplicate-agent
    # states without making the one-second activity poll more expensive.
    pgrep -f "[/]scripts/nagbot_computer_agent\.sh" >/dev/null 2>&1 && return
    nohup "$NOWPLAYING_ROOT/scripts/nagbot_computer_agent.sh" \
        >"$CACHE_ROOT/nagbot-computer-agent.log" 2>&1 9>&- &
}
read_local_activity() {
    local json previous updated now
    previous="$last_local_computer_active"
    ensure_nagbot_computer_agent
    json=$(cat "$CACHE_ROOT/nagbot-computer-agent-state.json" 2>/dev/null || true)
    updated=$(jq -r '.updated_epoch // 0' <<<"${json:-{}}" 2>/dev/null || printf 0)
    now=$(epoch_now)
    if ! [[ "$updated" =~ ^[0-9]+$ ]] || (( now - updated > 5 )); then
        json=$("$NOWPLAYING_ROOT/scripts/nca_plugins/session_state.sh" 2>/dev/null || true)
        if jq -e . >/dev/null 2>&1 <<<"$json"; then
            json=$(jq -c '.in_use=.active | .screen_off=.display_asleep' <<<"$json")
        fi
    fi
    if ! jq -e . >/dev/null 2>&1 <<<"$json"; then
        json='{"in_use":true,"locked":false,"screen_off":false,"idle_seconds":0,"reason":"agent unavailable"}'
    fi
    local_computer_active=$(jq -r '
        if .locked == true or .screen_off == true or .display_asleep == true then false
        elif (.in_use | type) == "boolean" then .in_use
        elif (.active | type) == "boolean" then .active
        else true end
    ' <<<"$json")
    local_computer_locked=$(jq -r '.locked // false' <<<"$json")
    local_display_asleep=$(jq -r '.screen_off // .display_asleep // false' <<<"$json")
    local_idle_seconds=$(jq -r '.idle_seconds // 0' <<<"$json")
    local_activity_reason=$(jq -r '.reason // "unknown"' <<<"$json")
    local_activity_changed="false"
    [[ -n "$previous" && "$local_computer_active" != "$previous" ]] && local_activity_changed="true"
    last_local_computer_active="$local_computer_active"
}
normalize_ints() {
    local v
    for v; do
        [[ "${!v:-}" =~ ^[0-9]+$ ]] || printf -v "$v" '%s' "0"
    done
}
normalize_bools() {
    local v
    for v; do
        case "${!v:-}" in
            true|TRUE|1) printf -v "$v" '%s' "true" ;;
            *)           printf -v "$v" '%s' "false" ;;
        esac
    done
}
strip_newlines() {
    local s="${1:-}"
    s="${s//$'\r'/}"; s="${s//$'\n'/}"
    printf '%s' "$s"
}
sanitize_vars() {
    local v
    for v; do
        printf -v "$v" '%s' "$(strip_newlines "${!v:-}")"
    done
}
clean_track_name() {
    sed -E '
        s/[[:space:]]*\[[^]]*\]//g;
        s/[[:space:]]*\([^)]*\)//g;
        s/[[:space:]]+/ /g;
        s/^ //;
        s/ $//
    '
}
send_artwork() {
    local source_file="$1" hash remote_temp controller_remote_temp source_slug source_remote_temp controller_source_remote_temp
    local publish_file="$RUN_TMP/nowplaying_artwork_publish.jpg"
    local controller_file="$RUN_TMP/nowplaying_artwork_controller.jpg"
    # Keep a source-specific copy so a non-selected Mac cannot overwrite the
    # artwork paired with Home Assistant's selected title/last-track record.
    source_slug=$(printf '%s' "$SOURCE_DEVICE" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//')
    [[ -n "$source_slug" ]] || source_slug="unknown-mac"
    # Music.app frequently returns PNG artwork even though the shared HA path
    # has a .jpg suffix. Normalize every source to a compact, genuine JPEG so
    # small clients (including the rotary controller) can decode it quickly.
    if ! sips -s format jpeg -s formatOptions 86 -Z 600 "$source_file" --out "$publish_file" >/dev/null 2>&1; then
        cp "$source_file" "$publish_file" || return 1
    fi
    if ! sips -s format jpeg -s formatOptions 82 -Z 192 "$source_file" --out "$controller_file" >/dev/null 2>&1; then
        cp "$publish_file" "$controller_file" || return 1
    fi
    hash=$(shasum -a 256 "$publish_file" 2>/dev/null | awk '{print $1}')
    [[ -n "$hash" ]] || return 1
    remote_temp="/config/www/nowplaying/.artwork.${hash}.$$.tmp"
    controller_remote_temp="/config/www/nowplaying/.controller-artwork.${hash}.$$.tmp"
    source_remote_temp="/config/www/nowplaying/.artwork-${source_slug}.${hash}.$$.tmp"
    controller_source_remote_temp="/config/www/nowplaying/.controller-artwork-${source_slug}.${hash}.$$.tmp"
    scp -q -i "$SSH_KEY" -o IdentitiesOnly=yes "$publish_file" "$HA_SERVER:$remote_temp" || return 1
    scp -q -i "$SSH_KEY" -o IdentitiesOnly=yes "$controller_file" "$HA_SERVER:$controller_remote_temp" || return 1
    scp -q -i "$SSH_KEY" -o IdentitiesOnly=yes "$publish_file" "$HA_SERVER:$source_remote_temp" || return 1
    scp -q -i "$SSH_KEY" -o IdentitiesOnly=yes "$controller_file" "$HA_SERVER:$controller_source_remote_temp" || return 1
    ssh -q -i "$SSH_KEY" -o IdentitiesOnly=yes "$HA_SERVER" \
        "mv '$remote_temp' /config/www/nowplaying/artwork.jpg && mv '$controller_remote_temp' /config/www/nowplaying/controller-artwork.jpg && mv '$source_remote_temp' '/config/www/nowplaying/artwork-${source_slug}.jpg' && mv '$controller_source_remote_temp' '/config/www/nowplaying/controller-artwork-${source_slug}.jpg'" || return 1
    artwork_version="$hash"
    artwork_url="/local/nowplaying/artwork-${source_slug}.jpg?v=${hash}"
    controller_artwork_url="/local/nowplaying/controller-artwork-${source_slug}.jpg?v=${hash}"
}


# ============================================================
# Startup Screen
# ============================================================

draw_startup_screen() {
    nodebug printf '\e[8;27;76t'
    nodebug printf '\033[H\033[J'
    printf '\n\n\n\n\n\n'
    echo "                         Checking media..."
    echo "  -------------------------------------------------------------------"
    printf '\n\n\n\n\n\n'
    echo "                 Polling Music, browsers and VLC"
    printf '\n\n\n\n\n\n\n'
    echo "  -------------------------------------------------------------------"
    echo "     Last Polled Time: --:--:--.--- | Check Interval: --"; echo "     Last HA Update Time: --:--:--.---"
    echo "     Updated $(nowplaying_updated_relative) | $nowplaying_update_status"; echo ""
}


# ============================================================
# Cache Cleanup
# ============================================================

cleanup_cache() {
    # Locks and live activity caches are not expendable artwork. Deleting an old
    # owner record previously made a running process look abandoned.
    find "$MUSIC_ART_CACHE" "$CACHE_ROOT/vlc_metadata" -type f -mtime +1 -delete 2>/dev/null
}

check_for_self_update() {
    local now rc
    [[ "$NOWPLAYING_AUTO_UPDATE_ENABLED" == "true" ]] || { nowplaying_update_status="Auto-update off"; return 0; }
    [[ -x "$NOWPLAYING_ROOT/scripts/self_update.sh" ]] || return 0
    [[ "$NOWPLAYING_AUTO_UPDATE_INTERVAL" =~ ^[0-9]+$ ]] || NOWPLAYING_AUTO_UPDATE_INTERVAL=3600
    now=$(epoch_now)
    if (( last_auto_update_check > 0 && now - last_auto_update_check < NOWPLAYING_AUTO_UPDATE_INTERVAL )); then
        return 0
    fi
    last_auto_update_check="$now"
    "$NOWPLAYING_ROOT/scripts/self_update.sh"
    rc=$?
    case "$rc" in
        0) nowplaying_update_status="Up to date" ;;
        11) nowplaying_update_status="Local changes · auto-update deferred" ;;
        *) nowplaying_update_status="Update not verified" ;;
    esac
    if (( rc == 10 )); then
        cleanup_instance
        exec "$NOWPLAYING_ROOT/NowPlaying.sh"
    fi
    return 0
}


# ============================================================
# YouTube Artwork
# ============================================================

download_youtube_thumbnail() {
    local requested_video_id="$1"
    local temp_file="$RUN_TMP/youtube_artwork.jpg"; local size u; local -a urls=(
        "https://img.youtube.com/vi/${requested_video_id}/maxresdefault.jpg"
        "https://img.youtube.com/vi/${requested_video_id}/sddefault.jpg"
        "https://img.youtube.com/vi/${requested_video_id}/hqdefault.jpg"
    )
    for u in "${urls[@]}"; do
        curl -s "$u" -o "$temp_file"
        if [[ -s "$temp_file" ]]; then
            size=$(stat -f%z "$temp_file")
            if (( size > 15000 )); then
                send_artwork "$temp_file"
                return 0
            fi
        fi
        sleep 0.15
    done
    cp "$DEFAULT_ARTWORK" "$temp_file"
    send_artwork "$temp_file"
}


# ============================================================
# Generic Browser / VLC Artwork
# ============================================================

download_generic_artwork() {
    local image_url="$1"
    local temp_file="$RUN_TMP/nowplaying_generic_artwork.jpg"
    [[ -n "$image_url" ]] || return 1
    curl -L -s --fail "$image_url" -o "$temp_file" || return 1
    [[ -s "$temp_file" ]] || return 1
    send_artwork "$temp_file"
}

enrich_vlc_episode_json() {
    local json="$1" parsed raw series season episode episode_title cache_key cache_file
    local show_json show_id episode_json seasons_json season_json poster summary show_name episode_name genres year metadata
    local episode_code airdate airdate_display runtime rating episode_details
    # Prefer the real filename: VLC's embedded display name may be only the
    # episode title. Preserve punctuation in human-readable release filenames.
    raw=$(jq -r '.filename_guess // ""' <<< "$json" 2>/dev/null)
    parsed=$(python3 - "$raw" "$(jq -r '.raw_name // ""' <<< "$json" 2>/dev/null)" <<'PY_EPISODE'
import os, re, sys
for candidate in sys.argv[1:]:
    raw = os.path.basename(candidate)
    raw = re.sub(r'(?i)\.(?:mkv|mp4|m4v|avi|mov|wmv|webm|ts)$', '', raw)
    m = re.fullmatch(r'(?is)(.*?)[\s._-]+s(\d{1,2})e(\d{1,3})(?:[\s._-]+(.*))?', raw)
    if not m:
        continue
    def clean(value):
        # Dots separate words in release-style names, but keep punctuation such
        # as "Ava vs. Superintendent" when the filename uses spaced separators.
        value = (value or '').replace('_', ' ')
        if ' - ' not in raw:
            value = value.replace('.', ' ')
        return re.sub(r'\s+', ' ', value).strip(' ._-')
    series = re.sub(r'\s*\((?:19|20)\d{2}\)\s*$', '', clean(m[1])).strip()
    title = m[4] or ''
    # Strip technical release metadata, not ordinary title parentheses.
    title = re.split(r'(?i)[\s._-]*[\[(](?=(?:2160p|1080p|720p|480p|4k|web[- .]?dl|bluray)\b)', title)[0]
    title = re.split(r'(?i)[\s._-]+(?:2160p|1080p|720p|480p|web[- .]?dl|bluray)\b', title)[0]
    if series:
        print('\x1f'.join((series, str(int(m[2])), str(int(m[3])), clean(title))))
        break
PY_EPISODE
    )
    [[ -n "$parsed" ]] || { printf '%s' "$json"; return; }
    IFS=$'\x1f' read -r series season episode episode_title <<< "$parsed"
    [[ -n "$series" && -n "$season" && -n "$episode" ]] || { printf '%s' "$json"; return; }
    # Filename metadata must work even when TVMaze is unavailable. jq --arg
    # keeps quotes, backslashes and Unicode valid rather than interpolating JSON.
    json=$(jq -c --arg show "$series" --arg title "${episode_title:-$series}" \
        --arg season "$season" --arg episode "$episode" \
        '. + {channel:$show, title:$title, album:("Season " + $season + " · Episode " + $episode)}' <<< "$json")

    mkdir -p "$CACHE_ROOT/vlc_metadata"
    # Include a schema suffix so richer episode descriptions replace older
    # cached records that contained only the plot.
    cache_key=$(printf '%s' "${series}|${season}|${episode}|episode-details-v3" | shasum -a 256 | awk '{print $1}')
    cache_file="$CACHE_ROOT/vlc_metadata/${cache_key}.json"
    if [[ -s "$cache_file" ]]; then
        metadata=$(cat "$cache_file")
    else
        show_json=$(curl -L -sS --fail --max-time 4 --get \
            --data-urlencode "q=$series" "https://api.tvmaze.com/singlesearch/shows" 2>/dev/null || printf '{}')
        show_id=$(jq -r '.id // empty' <<< "$show_json" 2>/dev/null)
        if [[ -n "$show_id" ]]; then
            episode_json=$(curl -L -sS --fail --max-time 4 \
                "https://api.tvmaze.com/shows/${show_id}/episodebynumber?season=${season}&number=${episode}" 2>/dev/null || printf '{}')
            seasons_json=$(curl -L -sS --fail --max-time 4 \
                "https://api.tvmaze.com/shows/${show_id}/seasons" 2>/dev/null || printf '[]')
            season_json=$(jq -c --argjson n "$season" '[.[] | select(.number == $n)][0] // {}' <<< "$seasons_json" 2>/dev/null || printf '{}')
            # TVMaze exposes episode landscape art, season art, and show art.
            # Use them in that order so a missing episode still gets relevant art.
            poster=$(jq -rn --argjson e "$episode_json" --argjson s "$season_json" --argjson h "$show_json" \
                '$e.image.original // $e.image.medium // $s.image.original // $s.image.medium // $h.image.original // $h.image.medium // ""')
            summary=$(jq -r '.summary // "" | gsub("<[^>]+>"; " ") | gsub("&amp;"; "&") | gsub("&quot;"; "\"") | gsub("[[:space:]]+"; " ") | sub("^ "; "") | sub(" $"; "")' <<< "$episode_json" 2>/dev/null)
            show_name=$(jq -r '.name // empty' <<< "$show_json" 2>/dev/null)
            episode_name=$(jq -r '.name // empty' <<< "$episode_json" 2>/dev/null)
            genres=$(jq -r '(.genres // []) | join(", ")' <<< "$show_json" 2>/dev/null)
            year=$(jq -r '(.premiered // "") | split("-")[0]' <<< "$show_json" 2>/dev/null)
            episode_code=$(printf 'S%02dE%02d' "$season" "$episode")
            airdate=$(jq -r '.airdate // empty' <<< "$episode_json" 2>/dev/null)
            airdate_display="$airdate"
            if [[ -n "$airdate" ]]; then
                airdate_display=$(date -j -f '%Y-%m-%d' "$airdate" '+%B %-d, %Y' 2>/dev/null || printf '%s' "$airdate")
            fi
            runtime=$(jq -r '.runtime // empty' <<< "$episode_json" 2>/dev/null)
            rating=$(jq -r '.rating.average // empty' <<< "$episode_json" 2>/dev/null)
            episode_details="$episode_code"
            [[ -n "$episode_name" ]] && episode_details+=" · $episode_name"
            [[ -n "$airdate_display" ]] && episode_details+=" · $airdate_display"
            [[ -n "$runtime" ]] && episode_details+=" · ${runtime} min"
            [[ -n "$rating" ]] && episode_details+=" · Rating ${rating}"
            [[ -n "$summary" ]] && episode_details+="  $summary"
            metadata=$(jq -nc \
                --arg poster "$poster" --arg show "$show_name" --arg episode_name "$episode_name" \
                --arg summary "$summary" --arg description "$episode_details" --arg genres "$genres" --arg year "$year" \
                --arg season "$season" --arg episode "$episode" --arg fallback_title "$episode_title" '
                {
                  poster: $poster,
                  thumbnail: $poster,
                  channel: ($show // "VLC"),
                  title: (if $episode_name != "" then $episode_name
                          elif $fallback_title != "" then $fallback_title
                          else $show end),
                  album: ("Season " + $season + " · Episode " + $episode),
                  genre: $genres,
                  year: $year,
                  summary: $summary,
                  description: $description
                } | with_entries(select(.value != ""))')
            if [[ -n "$poster" ]]; then
                printf '%s\n' "$metadata" > "${cache_file}.tmp"
                mv "${cache_file}.tmp" "$cache_file"
            fi
        fi
    fi
    if [[ -n "${metadata:-}" ]]; then
        jq -c --argjson metadata "$metadata" '. * $metadata' <<< "$json" 2>/dev/null || printf '%s' "$json"
    else
        printf '%s' "$json"
    fi
}


# ============================================================
# Music Artwork
# ============================================================

get_music_artwork() {
    local requested_artist="${1:-}"
    local requested_track="${2:-}"
    local temp_file="$RUN_TMP/music_artwork.jpg"; local cache_file="" cache_key="" result="" clean_track=""
    local itunes_json="" itunes_url="" mb_json="" release_id=""
    if [[ -n "$requested_artist" && -n "$requested_track" ]]; then
        cache_key=$(
            printf '%s|%s' "$requested_artist" "$requested_track" |
                shasum | awk '{print $1}'
        )
        cache_file="$MUSIC_ART_CACHE/$cache_key.jpg"
        if [[ -s "$cache_file" ]]; then
            cp "$cache_file" "$temp_file"
            printf '%s\n' "$temp_file"
            return 0
        fi
    fi
    result=$(bounded_osascript 7 <<'EOF'
tell application "Music"
    try
        if player state is not stopped and (count of artworks of current track) > 0 then
            set outFilePOSIX to system attribute "NOWPLAYING_MUSIC_ARTWORK"
            set artData to data of artwork 1 of current track
            set f to open for access (POSIX file outFilePOSIX) with write permission
            set eof f to 0
            write artData to f
            close access f
            return outFilePOSIX
        end if
    end try
    return ""
end tell
EOF
    )
    if [[ -n "$result" && -s "$result" ]]; then
        [[ -n "$cache_file" ]] && cp "$result" "$cache_file"
        printf '%s\n' "$temp_file"
        return 0
    fi
    clean_track=$(printf '%s' "$requested_track" | clean_track_name)
    if [[ -n "$requested_artist" && -n "$clean_track" ]]; then
        itunes_json=$(
            curl -s --get --data-urlencode "term=${requested_artist} ${clean_track}" --data "media=music&entity=song&limit=1" https://itunes.apple.com/search
        )
        itunes_url=$(
            printf '%s' "$itunes_json" |
                jq -r '
                    if .resultCount > 0 and .results[0].artworkUrl100 then
                        .results[0].artworkUrl100
                        | sub("100x100bb"; "600x600bb")
                    else
                        empty
                    end
                '
        )
        if [[ -n "$itunes_url" ]]; then
            curl -s "$itunes_url" -o "$temp_file"
            if [[ -s "$temp_file" ]]; then
                [[ -n "$cache_file" ]] && cp "$temp_file" "$cache_file"
                printf '%s\n' "$temp_file"
                return 0
            fi
        fi
        mb_json=$(
            curl -s "https://musicbrainz.org/ws/2/recording/?query=artist:${requested_artist// /%20}%20${clean_track// /%20}&fmt=json&limit=1"
        )
        release_id=$(
            printf '%s' "$mb_json" |
                jq -r '.recordings[0].releases[0].id // empty'
        )
        if [[ -n "$release_id" ]]; then
            curl -s "https://coverartarchive.org/release/$release_id/front-500" -o "$temp_file"
            if [[ -s "$temp_file" ]]; then
                [[ -n "$cache_file" ]] && cp "$temp_file" "$cache_file"
                printf '%s\n' "$temp_file"
                return 0
            fi
        fi
    fi
    cp "$DEFAULT_ARTWORK" "$temp_file"
    printf '%s\n' "$temp_file"
}


# ============================================================
# Sensor Layer — Music.app
# ============================================================

read_music_sensor() {
if ! pgrep -x Music >/dev/null 2>&1; then
    printf '%s\n' '{"playing":false}'
    return
fi
bounded_osascript 7 <<'EOF'
on escape_text(t)
    if t is missing value then return ""
    set s to t as string
    set Q to quote
    set s to my replace_chars(s, Q, "'")
    set s to my replace_chars(s, return, "")
    set s to my replace_chars(s, linefeed, "")
    return s
end escape_text
on replace_chars(this_text, search_string, replacement_string)
    set oldTID to AppleScript's text item delimiters
    set AppleScript's text item delimiters to search_string
    set the item_list to every text item of this_text
    set AppleScript's text item delimiters to replacement_string
    set this_text to item_list as string
    set AppleScript's text item delimiters to oldTID
    return this_text
end replace_chars
with timeout of 5 seconds
    set Q to quote
    if application "Music" is not running then
        return "{" & Q & "playing" & Q & ": false}"
    end if
    tell application "Music"
        if player state is not playing then
            return "{" & Q & "playing" & Q & ": false}"
        end if
        set trackName to name of current track
        set trackArtist to artist of current track
        set trackAlbum to album of current track
        set trackGenre to genre of current track
        try
            set trackLyrics to lyrics of current track
        on error
            set trackLyrics to ""
        end try
        try
            set trackSynopsis to description of current track
        on error
            set trackSynopsis to ""
        end try
        try
            set trackYear to year of current track
        on error
            set trackYear to 0
        end try
        set trackDuration to duration of current track
        set trackPosition to player position
        try
            set shuffleState to shuffle enabled
        on error
            set shuffleState to false
        end try
        try
            set trackClass to class of current track as string
            set shuffleAvailable to trackClass is not "URL track"
        on error
            set shuffleAvailable to false
        end try
    end tell
    set trackName to escape_text(trackName)
    set trackArtist to escape_text(trackArtist)
    set trackAlbum to escape_text(trackAlbum)
    set trackGenre to escape_text(trackGenre)
    set trackLyrics to escape_text(trackLyrics)
    set trackSynopsis to escape_text(trackSynopsis)
    set json to "{"
    set json to json & Q & "playing" & Q & ": true,"
    set json to json & Q & "track" & Q & ": " & Q & trackName & Q & ","
    set json to json & Q & "artist" & Q & ": " & Q & trackArtist & Q & ","
    set json to json & Q & "album" & Q & ": " & Q & trackAlbum & Q & ","
    set json to json & Q & "genre" & Q & ": " & Q & trackGenre & Q & ","
    set json to json & Q & "lyrics" & Q & ": " & Q & trackLyrics & Q & ","
    set json to json & Q & "synopsis" & Q & ": " & Q & trackSynopsis & Q & ","
    set json to json & Q & "year" & Q & ": " & trackYear & ","
    set json to json & Q & "duration" & Q & ": " & trackDuration & ","
    set json to json & Q & "position" & Q & ": " & trackPosition & ","
    set json to json & Q & "shuffle_enabled" & Q & ": " & shuffleState & ","
    set json to json & Q & "shuffle_available" & Q & ": " & shuffleAvailable
    set json to json & "}"
    return json
end timeout
EOF
}


# ============================================================
# JSON Parsers
# ============================================================

parse_music_json() {
    local json="$1" row
    local parsed_playing parsed_track parsed_artist parsed_album
    local parsed_genre parsed_year parsed_lyrics parsed_synopsis parsed_duration parsed_position
    local parsed_shuffle_enabled parsed_shuffle_available
    row=$(
        jq -r '
            [
                (.playing // false),
                (.track // ""),
                (.artist // ""),
                (.album // ""),
                (.genre // ""),
                (.year // ""),
                (.lyrics // ""),
                (.synopsis // .description // ""),
                ((.duration // 0) | tonumber? // 0 | floor),
                ((.position // 0) | tonumber? // 0 | floor),
                (.shuffle_enabled // false),
                (.shuffle_available // false)
            ]
            | map(tostring | gsub("[\r\n]"; " ") | gsub("\u001f"; " "))
            | join("\u001f")
        ' <<< "$json" 2>/dev/null
    ) || row=$'false\x1f\x1f\x1f\x1f\x1f\x1f\x1f\x1f0\x1f0\x1ffalse\x1ffalse'
    IFS=$'\x1f' read -r parsed_playing parsed_track parsed_artist parsed_album parsed_genre parsed_year parsed_lyrics parsed_synopsis parsed_duration parsed_position parsed_shuffle_enabled parsed_shuffle_available <<< "$row"
    music_playing="$parsed_playing"; normalize_bools music_playing
    music_shuffle_enabled="$parsed_shuffle_enabled"; music_shuffle_available="$parsed_shuffle_available"
    normalize_bools music_shuffle_enabled music_shuffle_available
    if [[ "$music_playing" == "true" ]]; then
        media_source="music"
        track="$parsed_track"; artist="$parsed_artist"; album="$parsed_album"; genre="$parsed_genre"
        year="$parsed_year"; duration_sec="$parsed_duration"; currentTime="$parsed_position"
        # Music supplies its own lyrics and synopsis. Keeping these in the
        # existing description/summary fields lets every client use the same
        # metadata schema without leaking stale browser or VLC text.
        summary="$parsed_synopsis"; description="$parsed_lyrics"
        view_count=""; published_date=""; subscriber_count=""
        url=""; video_id=""; playlist_name=""
        normalize_ints duration_sec currentTime
    fi
}
parse_video_json() {
    local json="$1" row
    local source_kind="${2:-youtube}"
    local parsed_playing parsed_track parsed_artist parsed_album
    local parsed_genre parsed_year parsed_summary parsed_description parsed_speed
    local parsed_duration parsed_position parsed_url parsed_video_id; local parsed_thumbnail parsed_playlist
    local parsed_view_count parsed_published_date parsed_subscriber_count
    row=$(
        jq -r '
            [
                (.playing // false),
                ([.title, .track, .parsed_title, .raw_name] | map(select(. != null and . != "")) | .[0] // ""),
                (.channel // .artist // .director // "VLC"),
                (.album // .writer // ""),
                (.genre // ""),
                (.year // .parsed_year // ""),
                (.summary // ""),
                (.description // .plot // ""),
                (.playbackRate // .playback_speed // 1.0),
                (
                    (.video_duration // .duration_sec // .duration // 0)
                    | tonumber? // 0 | floor
                ),
                (
                    (.currentTime // .current_time // .position // 0)
                    | tonumber? // 0 | floor
                ),
                (.url // .media_path // ""),
                (.video_id // .videoId // .id // .imdbID // ""),
                (.thumbnail // .thumbnail_url // .poster // ""),
                (.playlist // .playlist_name // ""),
                (.view_count // ""),
                (.published_date // ""),
                (.subscriber_count // "")
            ]
            | map(tostring | gsub("[\r\n]"; " ") | gsub("\u001f"; " "))
            | join("\u001f")
        ' <<< "$json" 2>/dev/null
    ) || row=$'false\x1f\x1f\x1f\x1f\x1f\x1f\x1f\x1f1.0\x1f0\x1f0\x1f\x1f\x1f\x1f\x1f\x1f\x1f'
    IFS=$'\x1f' read -r parsed_playing parsed_track parsed_artist parsed_album parsed_genre parsed_year parsed_summary parsed_description parsed_speed \
        parsed_duration parsed_position parsed_url parsed_video_id parsed_thumbnail parsed_playlist parsed_view_count parsed_published_date parsed_subscriber_count <<< "$row"
    youtube_playing="$parsed_playing"; normalize_bools youtube_playing
    if [[ "$youtube_playing" == "true" ]]; then
        resume_source_url="$parsed_url"
    fi
    # VLC still reports its loaded item while paused. Retain that identity for
    # HA resume/paused cards, including a cold start, but do not let an old
    # paused VLC window replace the most recently selected other source.
    if [[ "$youtube_playing" == "true" ]] ||
       [[ "$source_kind" == "vlc" && "$music_playing" != "true" &&
          ( -z "$media_source" || "$media_source" == "vlc" ) &&
          ( -n "$parsed_track" || -n "$parsed_url" ) ]]; then
        media_source="$source_kind"
        track="$parsed_track"; artist="$parsed_artist"; album="$parsed_album"; genre="$parsed_genre"
        year="$parsed_year"; summary="$parsed_summary"; description="$parsed_description"; playback_speed="${parsed_speed:-1.0}"
        duration_sec="$parsed_duration"; currentTime="$parsed_position"; url="$parsed_url"; video_id="$parsed_video_id"
        thumbnail_url="$parsed_thumbnail"; playlist_name="$parsed_playlist"; view_count="$parsed_view_count"
        published_date="$parsed_published_date"; subscriber_count="$parsed_subscriber_count"; normalize_ints duration_sec currentTime
        if [[ "$source_kind" == "vlc" && "$youtube_playing" != "true" ]]; then
            [[ -n "$track" ]] || track="${url##*/}"
            snapshot_last_known_media
        fi
    fi
}

read_media_remote_defaults() {
    # The same persistent client supplies the fallback MediaRemote read-through.
    (bounded_osascript 2 -e 'tell application "BetterTouchTool" to get_string_variable "BTTNowPlayingInfoSequoia"') 2>/dev/null || printf '{}'
}
parse_media_remote_json() {
    local json="$1" row parsed_playing
    row=$(
        jq -r '
            if (.isPlaying | type) != "boolean" then empty else
            [
                (.isPlaying | tostring),
                (.title // ""),
                (.artist // ""),
                (.album // ""),
                (.appName // ""),
                (.bundleIdentifier // ""),
                (.parentBundleIdentifier // ""),
                ((.duration // 0) | tonumber? // 0 | floor)
            ]
            | map(tostring | gsub("[\r\n]"; " ") | gsub("\u001f"; " "))
            | join("\u001f") end
        ' <<< "$json" 2>/dev/null
    ) || row=""
    if [[ -z "$row" ]]; then
        media_remote_playing="false"
        btt_track=""; btt_artist=""; btt_album=""; btt_app_name=""; btt_bundle_id=""; btt_parent_bundle_id=""; btt_duration_sec=0; btt_media_source="mediaremote"
        return
    fi
    IFS=$'\x1f' read -r parsed_playing btt_track btt_artist btt_album btt_app_name btt_bundle_id btt_parent_bundle_id btt_duration_sec <<< "$row"
    media_remote_playing="$parsed_playing"
    normalize_bools media_remote_playing
    normalize_ints btt_duration_sec
    local effective_bundle_id="${btt_parent_bundle_id:-$btt_bundle_id}"
    case "$effective_bundle_id" in
        com.apple.Music) btt_media_source="music" ;;
        org.videolan.vlc|org.videolan.vlc*) btt_media_source="vlc" ;;
        com.apple.quicklook.QuickLookUIService|com.apple.quicklook.*) btt_media_source="quicklook" ;;
        com.apple.Safari|com.google.Chrome|com.google.Chrome.*|com.microsoft.edgemac|org.mozilla.firefox|company.thebrowser.Browser|com.brave.Browser|com.vivaldi.Vivaldi|com.operasoftware.Opera|org.chromium.Chromium)
            btt_media_source="browser" ;;
        *)
            # Some MediaRemote browser records omit both bundle identifiers.
            # Fall back to the publishing application name so an embedded
            # checkout/product clip cannot masquerade as a native player.
            case "$btt_app_name" in
                Safari|Google\ Chrome|Chrome|Microsoft\ Edge|Firefox|Arc|Brave\ Browser|Vivaldi|Opera|Chromium)
                    btt_media_source="browser" ;;
                *) btt_media_source="mediaremote" ;;
            esac
            ;;
    esac
}
read_quicklook_selection_path() {
    local selected_path
    selected_path=$(bounded_osascript 4 <<'APPLESCRIPT' 2>/dev/null
tell application "Finder"
    try
        if (count of selection) is 1 then
            return POSIX path of ((item 1 of selection) as alias)
        end if
    end try
end tell
return ""
APPLESCRIPT
    )
    if [[ -n "$selected_path" && -f "$selected_path" ]]; then
        printf '%s\n' "$selected_path"
        return
    fi

    # Finder clears its selection when some Quick Look entry points take focus.
    # The preview service still holds the actual media file open, which is a
    # stronger identity than an absent MediaRemote title.
    local pid candidate
    while IFS= read -r pid; do
        [[ "$pid" =~ ^[0-9]+$ ]] || continue
        candidate=$(lsof -Fn -p "$pid" 2>/dev/null | sed -n 's/^n//p' |
            grep -Ei '\.(mp3|m4a|aac|wav|aif|aiff|flac|ogg|mp4|m4v|mov|mkv|avi|webm|mjpeg|mjpg)$' |
            tail -n 1)
        [[ -n "$candidate" && -f "$candidate" ]] && printf '%s\n' "$candidate"
    done < <(pgrep -f 'QuickLookUIService\.xpc/Contents/MacOS/QuickLookUIService' 2>/dev/null)
}
read_quicklook_file_metadata() {
    python3 - "$1" <<'PY'
import json
import re
import subprocess
import sys

path = sys.argv[1]

def mdls_value(attribute):
    try:
        raw = subprocess.check_output(
            ["mdls", "-raw", "-name", attribute, path],
            text=True,
            stderr=subprocess.DEVNULL,
            timeout=0.8,
        ).strip()
    except (subprocess.SubprocessError, OSError):
        return ""
    if not raw or raw == "(null)":
        return ""
    if raw.startswith("("):
        values = re.findall(r'"((?:\\.|[^"\\])*)"', raw)
        return ", ".join(values)
    return raw.strip('"')

elapsed = 0
cli_duration = 0
cli = "/opt/homebrew/bin/nowplaying-cli"
try:
    lines = subprocess.check_output(
        [cli, "get", "elapsedTime", "duration"],
        text=True,
        stderr=subprocess.DEVNULL,
        timeout=0.8,
    ).splitlines()
    if len(lines) > 0 and lines[0] != "null":
        elapsed = max(0, int(float(lines[0])))
    if len(lines) > 1 and lines[1] != "null":
        cli_duration = max(0, int(float(lines[1])))
except (subprocess.SubprocessError, OSError, ValueError):
    pass

try:
    indexed_duration = max(0, int(float(mdls_value("kMDItemDurationSeconds") or 0)))
except ValueError:
    indexed_duration = 0

print(json.dumps({
    "artist": mdls_value("kMDItemAuthors"),
    "album": mdls_value("kMDItemAlbum"),
    "elapsed": elapsed,
    "duration": cli_duration or indexed_duration,
}, ensure_ascii=False))
PY
}
apply_media_remote_defaults() {
    [[ "$media_remote_playing" == "true" ]] || return

    # Safari and Chrome expose every HTML media element through macOS
    # MediaRemote, including autoplaying product clips on ordinary shopping
    # pages. Browser MediaRemote data may supplement a tab that the dedicated
    # browser probe has accepted, but it must never promote an unapproved page
    # into active/paused NowPlaying state on its own.
    if [[ "$btt_media_source" == "browser" && "$youtube_playing" != "true" ]]; then
        debugecho "DEBUG Ignoring unverified browser MediaRemote item: ${btt_track:-unknown}"
        media_remote_playing="false"
        return
    fi

    # Quick Look publishes a real MediaRemote playback edge but commonly omits
    # title, artist, and artwork. Finder's single selected item is the file being
    # previewed. Use that local identity directly and never guess an online title.
    if [[ "$btt_media_source" == "quicklook" ]]; then
        local quicklook_path quicklook_name quicklook_folder quicklook_metadata quicklook_artist quicklook_album quicklook_ext
        local quicklook_elapsed quicklook_duration
        quicklook_path=$(read_quicklook_selection_path | tail -n 1)
        if [[ -n "$quicklook_path" ]]; then
            quicklook_name=$(basename "$quicklook_path")
            quicklook_ext="${quicklook_name##*.}"
            quicklook_ext=$(printf '%s' "$quicklook_ext" | tr '[:upper:]' '[:lower:]')
            quicklook_name="${quicklook_name%.*}"
            quicklook_folder=$(basename "$(dirname "$quicklook_path")")
            quicklook_metadata=$(read_quicklook_file_metadata "$quicklook_path")
            quicklook_artist=$(jq -r '.artist // ""' <<< "$quicklook_metadata")
            quicklook_album=$(jq -r '.album // ""' <<< "$quicklook_metadata")
            quicklook_elapsed=$(jq -r '.elapsed // 0' <<< "$quicklook_metadata")
            quicklook_duration=$(jq -r '.duration // 0' <<< "$quicklook_metadata")
        fi
        media_source="quicklook"
        case "$quicklook_ext" in
            mp3|m4a|aac|wav|aiff|aif|flac|alac|ogg|opus|wma)
                quicklook_media_kind="music" ;;
            mp4|m4v|mov|mkv|avi|webm|mpeg|mpg|mjpeg|mjpg)
                quicklook_media_kind="video" ;;
            *)
                quicklook_media_kind="" ;;
        esac
        track="${quicklook_name:-Quick Look}"
        artist="${quicklook_artist:-Quick Look}"
        album="${quicklook_album:-${quicklook_folder:-Local file}}"
        genre=""; year=""; summary=""; description=""
        view_count=""; published_date=""; subscriber_count=""; playlist_name=""
        url="$quicklook_path"; video_id=""; thumbnail_url=""; playback_speed="1.0"
        duration_sec="$btt_duration_sec"
        (( duration_sec > 0 )) || duration_sec="${quicklook_duration:-0}"
        currentTime="${quicklook_elapsed:-0}"
        return
    fi

    if [[ "$music_playing" == "true" || "$youtube_playing" == "true" ]]; then
        case "$media_source:$btt_media_source" in
            music:music|youtube:browser|vlc:vlc) ;;
            *) return ;;
        esac
        [[ -n "$track" ]] || track="$btt_track"
        [[ -n "$artist" ]] || artist="${btt_artist:-$btt_app_name}"
        [[ -n "$album" ]] || album="$btt_album"
        (( duration_sec > 0 )) || duration_sec="$btt_duration_sec"
        return
    fi

    # A native player is already active but the source-specific scan has not
    # completed. Replace stale prior-media fields with MediaRemote defaults.
    media_source="$btt_media_source"
    track="${btt_track:-Loading media…}"
    artist="${btt_artist:-${btt_app_name:-Detecting source…}}"
    album="${btt_album:-$btt_app_name}"
    genre=""; year=""; summary=""; description=""
    view_count=""; published_date=""; subscriber_count=""; playlist_name=""
    url=""; video_id=""; thumbnail_url=""; playback_speed="1.0"
    duration_sec="$btt_duration_sec"; currentTime=0
}


# ============================================================
# Persistence
# ============================================================

STATE_FILE="$NOWPLAYING_ROOT/nowplaying_state.json"
load_persistent_state() {
    [[ -f "$STATE_FILE" ]] || printf '{}\n' > "$STATE_FILE"
    local state_row
    state_row=$(
        jq -r '
            [
                (.last_video_id // ""),
                (.youtube_video_count // 0),
                (.high_score // 0),
                (.last_video_timestamp // 0)
            ]
            | map(tostring | gsub("[\r\n]"; " ") | gsub("\u001f"; " "))
            | join("\u001f")
        ' "$STATE_FILE" 2>/dev/null
    ) || state_row=$'\x1f0\x1f0\x1f0'
    IFS=$'\x1f' read -r last_video_id youtube_video_count high_score last_video_timestamp <<< "$state_row"
    normalize_ints youtube_video_count high_score last_video_timestamp
}
persist_binge_state() {
    local tmp
    tmp=$(mktemp) || return
    normalize_ints youtube_video_count high_score last_video_timestamp
    jq --arg last_video_id "$last_video_id" --argjson youtube_video_count "$youtube_video_count" --argjson high_score "$high_score" \
        --argjson last_video_timestamp "$last_video_timestamp" '
        .last_video_id = $last_video_id
        | .youtube_video_count = $youtube_video_count
        | .high_score = $high_score
        | .last_video_timestamp = $last_video_timestamp
        ' "$STATE_FILE" 2>/dev/null > "$tmp" && mv "$tmp" "$STATE_FILE" || rm -f "$tmp"
}


# ============================================================
# Binge Watch Tracking
# ============================================================

binge_watch_tracker() {
    local current_timestamp="${1:-0}"
    local state_changed="false"
    [[ "$current_timestamp" =~ ^[0-9]+$ ]] || current_timestamp=0
    normalize_ints youtube_video_count high_score last_video_timestamp playback_position_percent currentTime
    if (( current_timestamp - last_video_timestamp > 3600 )) &&
       (( youtube_video_count != 0 )); then
        youtube_video_count=0; state_changed="true"
    fi
    if [[ -n "$video_id" &&
          "$video_id" != "$last_video_id" &&
          "$playback_position_percent" -gt 20 &&
          "$currentTime" -ge 30 ]]; then
        youtube_video_count=$((youtube_video_count + 1))
        last_video_timestamp="$current_timestamp"; last_video_id="$video_id"; state_changed="true"
        (( youtube_video_count > high_score )) &&
            high_score="$youtube_video_count"
    fi
    [[ "$state_changed" == "true" ]] && persist_binge_state
}


# ============================================================
# Progress Bar
# ============================================================

build_progress_bar() {
    local percent="$1"
    local bar_len=54 filled empty filled_bar="" empty_bar=""
    [[ "$percent" =~ ^[0-9]+$ ]] || percent=0
    (( percent < 0 )) && percent=0
    (( percent > 100 )) && percent=100
    filled=$(( bar_len * percent / 100 ))
    empty=$(( bar_len - filled ))
    printf -v filled_bar '%*s' "$filled" ''
    filled_bar="${filled_bar// /*}"
    printf -v empty_bar '%*s' "$empty" ''
    if (( filled > 0 )); then
        progress_bar_full="  [\033[31m${filled_bar}\033[0m ${percent}% ${empty_bar}]"
    else
        progress_bar_full="  [${filled_bar} ${percent}% ${empty_bar}]"
    fi
}


# ============================================================
# Media Status Resolution
# ============================================================

# A fresh inventory proves that a browser target still exists. Failed/stale
# inventories are unknown, not evidence that a user closed the source.
refresh_media_source_presence() {
    local previous="$media_source_present" presence_source="$media_source"
    # Retain only source identity across a collector restart, not a new pause
    # timestamp. Home Assistant remains authoritative for the resume timeout.
    if [[ -z "$presence_source" && -s "$CACHE_ROOT/resume-source.json" ]]; then
        presence_source=$(jq -r '.source // ""' "$CACHE_ROOT/resume-source.json")
        resume_source_url=$(jq -r '.url // ""' "$CACHE_ROOT/resume-source.json")
    fi
    if [[ "$music_playing" == "true" || "$youtube_playing" == "true" ]]; then
        jq -n --arg source "$media_source" --arg url "$resume_source_url" \
            --argjson inventory "$(cat "$CACHE_ROOT/browser-inventory.json" 2>/dev/null || printf '{}')" \
            '{source:$source,url:$url} + (($inventory.tabs // [] | map(select(.url == $url)) | first // {}) | {browser,window_id})' > "$CACHE_ROOT/resume-source.json.tmp"
        mv "$CACHE_ROOT/resume-source.json.tmp" "$CACHE_ROOT/resume-source.json"
    fi
    if [[ "$music_playing" == "true" || "$youtube_playing" == "true" ]]; then
        media_source_present=true
    elif [[ "$presence_source" == "youtube" ]]; then
        media_source_present=$(python3 "$NOWPLAYING_ROOT/scripts/media_source_present.py" \
            "$CACHE_ROOT/browser-inventory.json" "$resume_source_url" "$CACHE_ROOT/resume-source.json" 2>/dev/null || printf null)
    elif [[ "$presence_source" == "vlc" ]]; then
        if ! pgrep -x VLC >/dev/null 2>&1; then
            media_source_present=false
        elif [[ -n "${vlc_json:-}" ]]; then
            media_source_present=$(jq -r 'if (.media_path // "") != "" then true
                elif (.omdb_error // .probe_error // "") == "No media loaded" then false
                else null end' <<< "$vlc_json" 2>/dev/null || printf null)
        else
            media_source_present=null
        fi
    else
        media_source_present=null
    fi
    [[ "$media_source_present" == true || "$media_source_present" == false ]] || media_source_present=null
    [[ "$media_source_present" == "$previous" ]] || force_emit_this_poll=true
}

resolve_media_status() {
    if [[ "$media_source" == "quicklook" && "$quicklook_media_kind" == "music" ]]; then
        media_status="Music"
    elif [[ "$media_source" == "quicklook" && "$quicklook_media_kind" == "video" ]]; then
        media_status="Video"
    elif [[ "$music_playing" == "true" ]]; then
        media_status="Music"
    elif [[ "$youtube_playing" == "true" ]]; then
        # Keep the long-established video state for dashboard compatibility;
        # media_source distinguishes VLC from browser video everywhere that
        # source-specific controls or labels are needed.
        media_status="YouTube"
    elif [[ "$media_remote_playing" == "true" ]]; then
        media_status="Playing"
    elif [[ -n "$last_known_track" &&
            "$idle_duration" -lt "$PAUSED_WINDOW_SEC" ]]; then
        media_status="Paused"
    else
        media_status="Idle"
    fi
}
update_idle_timer() {
    local now="$1"
    [[ "$now" =~ ^[0-9]+$ ]] || now=0
    if [[ "$media_status" == "Idle" ||
          "$media_status" == "Paused" ]]; then
        [[ -n "$idle_start_epoch" ]] || idle_start_epoch="$now"
        idle_duration=$(( now - idle_start_epoch ))
    else
        idle_start_epoch=""; idle_duration=0
    fi
}


# ============================================================
# Normalize State
# ============================================================

normalize_state() {
    local now="$1"
    normalize_bools music_playing youtube_playing
    resolve_media_status
    update_idle_timer "$now"
    resolve_media_status
}


# ============================================================
# Snapshot Last Known Media
# ============================================================

snapshot_last_known_media() {
    last_known_track="$track"; last_known_artist="$artist"; last_known_description="$description"
    last_known_youtube_active="$youtube_playing"
}


# ============================================================
# Transition & Emission Logic
# ============================================================

idle_bucket() {
    local d="$idle_duration"
    [[ "$d" =~ ^[0-9]+$ ]] || d=0
    if (( d < PAUSED_WINDOW_SEC )); then
        current_idle_bucket="early"
    elif (( d < 60 )); then
        current_idle_bucket="paused"
    else
        current_idle_bucket="long"
    fi
}
should_emit() {
    idle_bucket
    local queue_signature=""
    if [[ -s "$CACHE_ROOT/browser-inventory.json" ]]; then
        queue_signature=$(jq -c '[.tabs[] | select(.is_youtube_video == true) | {title, url}]' \
            "$CACHE_ROOT/browser-inventory.json" 2>/dev/null || true)
    fi
    if [[ "$force_emit_this_poll" == "true" ]]; then
        last_emitted_queue_signature="$queue_signature"
        return 0
    fi
    if [[ "$queue_signature" != "$last_emitted_queue_signature" ]]; then
        last_emitted_queue_signature="$queue_signature"
        return 0
    fi
    # Retry/reconcile periodically so a Home Assistant restart or brief network
    # outage cannot leave otherwise-stable idle metadata stale forever.
    if (( loop_now_epoch - last_successful_ha_emit_epoch >= 60 )); then
        return 0
    fi
    if [[ "$media_status" == "Music" ||
          "$media_status" == "YouTube" ||
          "$media_status" == "Playing" ]]; then
        last_emitted_state="$media_status"; last_idle_bucket=""; return 0
    fi
    if [[ "$media_status" == "Paused" ]]; then
        if [[ "$last_emitted_state" != "Paused" ]]; then
            last_emitted_state="Paused"; last_idle_bucket="$current_idle_bucket"; return 0
        fi
        return 1
    fi
    if [[ "$media_status" == "Idle" &&
          "$last_emitted_state" != "Idle" ]]; then
        last_emitted_state="Idle"; last_idle_bucket="$current_idle_bucket"; return 0
    fi
    if [[ "$media_status" == "Idle" &&
          "$current_idle_bucket" != "$last_idle_bucket" ]]; then
        last_idle_bucket="$current_idle_bucket"
        [[ "$current_idle_bucket" == "long" ]] && return 0
    fi
    return 1
}


# ============================================================
# Adaptive Polling
# ============================================================

choose_check_interval() {
    local d="$idle_duration"
    [[ "$d" =~ ^[0-9]+$ ]] || d=0
    case "$media_status" in
        Music|YouTube|Playing)
            next_check_interval="$ACTIVE_CHECK_INTERVAL"
            ;;
        Paused)
            next_check_interval="$PAUSED_CHECK_INTERVAL"
            ;;
        Idle)
            if (( d < IDLE_WARM_AFTER_SEC )); then
                next_check_interval="$IDLE_RECENT_CHECK_INTERVAL"
            elif (( d < IDLE_LONG_AFTER_SEC )); then
                next_check_interval="$IDLE_WARM_CHECK_INTERVAL"
            else
                next_check_interval="$IDLE_LONG_CHECK_INTERVAL"
            fi
            ;;
        *)
            next_check_interval="$IDLE_RECENT_CHECK_INTERVAL"
            ;;
    esac
}


# ============================================================
# HA Media Active Boolean
# ============================================================

refresh_ha_media_active_state() {
    local desired_state service payload
    if [[ "$music_playing" == "true" ||
          "$youtube_playing" == "true" ||
          "$media_remote_playing" == "true" ]]; then
        desired_state="Active"; service="turn_on"
    else
        desired_state="Idle"; service="turn_off"
    fi
    [[ "$desired_state" == "$last_ha_media_active_state" ]] && return
    last_ha_media_active_state="$desired_state"; debugecho "DEBUG HA media-active edge -> $desired_state"
    payload=$(jq -nc --arg entity_id "$HA_AUDIO_ENTITY" '{entity_id: $entity_id}')
    curl -s -o /dev/null --fail \
        -H "Authorization: Bearer $BEARER_TOKEN" \
        -H "Content-Type: application/json" \
        -d "$payload" \
        "$HA_BASE_URL/api/services/input_boolean/$service" || true
}

# ============================================================
# Artwork Emission
# ============================================================

emit_artwork() {
    if [[ "$youtube_playing" == "true" ]]; then
        if [[ -n "$thumbnail_url" &&
              "$thumbnail_url" != "$last_thumbnail_url" ]]; then
            if [[ "$thumbnail_url" == https://img.youtube.com/* &&
                  -n "$video_id" ]]; then
                debugecho "DEBUG Emitting YouTube artwork"
                download_youtube_thumbnail "$video_id" || return 1
            else
                debugecho "DEBUG Emitting generic artwork"
                download_generic_artwork "$thumbnail_url" || return 1
            fi
            last_sent_video_id="$video_id"; last_thumbnail_url="$thumbnail_url"; last_music_artwork_key=""
        elif [[ -z "$thumbnail_url" &&
                -n "$video_id" &&
                "$video_id" != "$last_sent_video_id" ]]; then
            debugecho "DEBUG Emitting YouTube artwork by video_id"
            download_youtube_thumbnail "$video_id" || return 1
            last_sent_video_id="$video_id"; last_music_artwork_key=""
        elif [[ "$media_source" == "vlc" && -z "$thumbnail_url" ]]; then
            # VLC frequently has no poster metadata. Publishing a real placeholder
            # for each newly loaded item prevents dashboards from retaining the
            # previous browser/video artwork indefinitely.
            local generic_key="vlc|${track}|${duration_sec}"
            if [[ "$generic_key" != "$last_generic_artwork_key" ]]; then
                debugecho "DEBUG Emitting VLC placeholder artwork"
                send_artwork "$DEFAULT_VIDEO_ARTWORK" || return 1
                last_generic_artwork_key="$generic_key"
                last_thumbnail_url=""; last_sent_video_id=""; last_music_artwork_key=""
            fi
        fi
        return
    fi
    if [[ "$music_playing" == "true" ]]; then
        local artwork_key="${artist}|${album}|${track}"
        local art hash
        [[ "$artwork_key" == "$last_music_artwork_key" ]] && return
        debugecho "DEBUG Music track/source changed. Resolving artwork."
        art=$(get_music_artwork "$artist" "$track")
        hash=$(md5 -q "$art" 2>/dev/null)
        if [[ "$hash" != "$last_music_artwork_hash" ||
              -n "$last_thumbnail_url" ]]; then
            debugecho "DEBUG Emitting music artwork"
            send_artwork "$art" || return 1
            last_music_artwork_hash="$hash"
        fi
        last_music_artwork_key="$artwork_key"; last_thumbnail_url=""; last_sent_video_id=""; return
    fi
    debugecho "DEBUG Nothing playing. Not sending artwork."
}


# ============================================================
# Home Assistant Payload
# ============================================================

emit_home_assistant() {
    debugecho "DEBUG Updating HA"
    # Read SoundSource's routed level or the controller cache without opening
    # Core Audio from a short-lived process on every poll.
    local reported_volume
    reported_volume=$(/usr/bin/python3 "$NOWPLAYING_ROOT/media_volume_read.py" 2>/dev/null || true)
    if [[ "$reported_volume" =~ ^[0-9]+$ ]]; then
        volume_percent="$reported_volume"
    fi
    [[ "$volume_percent" =~ ^[0-9]+$ ]] || volume_percent=0
    (( volume_percent < 0 )) && volume_percent=0
    (( volume_percent > 100 )) && volume_percent=100
    normalize_ints idle_duration playback_position_percent volume_percent duration_sec currentTime youtube_video_count high_score
    normalize_bools youtube_playing music_playing
    sanitize_vars track artist album genre year summary description view_count published_date subscriber_count media_status media_source currentTimehms duration_hms playback_speed playlist_name progress_bar_full url video_id thumbnail_url artwork_version
    local payload; local resp_file="/tmp/nowplaying_ha_resp.txt"; local http_code
    local reported_video_playing="$youtube_playing"
    [[ "$media_status" == "Video" ]] && reported_video_playing="true"
    # Fullscreen is explicit telemetry, never inferred from video playback.
    local reported_fullscreen=false
    if [[ "$reported_video_playing" == "true" ]]; then
        if [[ "$media_source" == "youtube" ]]; then
            reported_fullscreen=$(jq -r '(.fullscreenish // false) == true' <<< "${browser_json:-null}" 2>/dev/null || printf false)
        elif [[ "$media_source" == "vlc" ]] && pgrep -x VLC >/dev/null 2>&1; then
            reported_fullscreen=$(bounded_osascript 4 -e 'if application "VLC" is running then tell application "VLC" to return «property pFsC»' 2>/dev/null || printf false)
        fi
    fi
    [[ "$reported_fullscreen" == "true" ]] || reported_fullscreen=false
    local reported_youtube_playing="$youtube_playing"
    [[ "$media_source" == "youtube" ]] || reported_youtube_playing="false"
    local youtube_queue='[]'
    local youtube_playing_tabs='[]'
    if [[ -s "$CACHE_ROOT/browser-inventory.json" ]]; then
        youtube_queue=$(jq -c --arg active_video_id "$video_id" '
            [.tabs[]
             | select(.is_youtube_video == true)
             | {
                 title: ((.title // "YouTube") | sub(" - YouTube$"; "") | .[0:72]),
                 video_id: (try (.url | capture("(?:[?&]v=|/shorts/|youtu\\.be/)(?<id>[^?&#/]+)").id) catch ""),
                 author: (if ((.media_metadata.author // "") | length) > 0
                          then .media_metadata.author[0:64]
                          else "YouTube" end),
                 description: ((.media_metadata.description // "") | tostring | .[0:420]),
                 duration_sec: ((.media_metadata.duration_sec // 0) | tonumber? // 0 | floor),
                 published_date: ((.media_metadata.published_date // "") | tostring),
                 view_count: ((.media_metadata.view_count // "") | tostring),
                 subscriber_count: ((.media_metadata.subscriber_count // "") | tostring)
               }
             | select(.video_id != "" and .video_id != $active_video_id)
             | . + {thumbnail_url: ("https://img.youtube.com/vi/" + .video_id + "/mqdefault.jpg")}
            ]
            | unique_by(.video_id)
            | .[:12]
        ' "$CACHE_ROOT/browser-inventory.json" 2>/dev/null || printf '[]')
        youtube_playing_tabs=$(jq -c --arg source_device "$SOURCE_DEVICE" '
            [.tabs[]
             | select(.is_youtube_video == true and (.media_metadata.playing // false) == true)
             | {
                 source_device: $source_device,
                 browser: (if (.browser // "") == "Google Chrome" then "Chrome" else (.browser // "") end),
                 window_index: ((.window_index // 0) | tonumber? // 0),
                 tab_index: ((.tab_index // 0) | tonumber? // 0),
                 title: ((.title // "YouTube video") | sub(" - YouTube$"; "") | .[0:96]),
                 video_id: (try (.url | capture("(?:[?&]v=|/shorts/|youtu\\.be/)(?<id>[^?&#/]+)").id) catch ""),
                 author: ((.media_metadata.author // "YouTube") | tostring | .[0:64]),
                 duration_sec: ((.media_metadata.duration_sec // 0) | tonumber? // 0 | floor)
               }
             | select(.video_id != "" and .browser != "" and .window_index > 0 and .tab_index > 0)
             | . + {thumbnail_url: ("https://img.youtube.com/vi/" + .video_id + "/mqdefault.jpg")}
            ]
        ' "$CACHE_ROOT/browser-inventory.json" 2>/dev/null || printf '[]')
    fi
    local sent_at event_id
    sent_at=$(date -u '+%Y-%m-%dT%H:%M:%SZ')
    event_id="${SOURCE_DEVICE}-$(timestamp_ms)"
    payload=$(
        jq -n --arg source_device "$SOURCE_DEVICE" --arg sent_at "$sent_at" --arg event_id "$event_id" --arg media_source "$media_source" \
            --arg track "$track" --arg artist "$artist" --arg album "$album" --arg genre "$genre" --arg year "$year" --arg summary "$summary" --arg description "$description" \
            --arg view_count "$view_count" --arg published_date "$published_date" --arg subscriber_count "$subscriber_count" \
            --arg media_status "$media_status" --arg currentTime "$currentTimehms" --arg duration "$duration_hms" --arg playback_speed "$playback_speed" \
            --arg playlist "$playlist_name" --arg progress_bar_full "$progress_bar_full" --arg url "$url" --arg video_id "$video_id" --arg thumbnail "$thumbnail_url" --arg artwork_version "$artwork_version" --arg artwork_url "$artwork_url" --arg controller_artwork_url "$controller_artwork_url" \
            --argjson media_source_present "$media_source_present" \
            --argjson schema_version "$PAYLOAD_SCHEMA_VERSION" \
            --argjson idle_duration "$idle_duration" --argjson playback_position_percent "$playback_position_percent" --argjson video_playing "$reported_video_playing" --argjson youtube_playing "$reported_youtube_playing" \
            --argjson volume_percent "$volume_percent" \
            --argjson youtube_queue "$youtube_queue" \
            --argjson youtube_playing_tabs "$youtube_playing_tabs" \
            --argjson music_app_playing "$music_playing" --argjson music_shuffle_enabled "$music_shuffle_enabled" --argjson music_shuffle_available "$music_shuffle_available" --arg music_next_track "$music_next_track" --argjson total_videos_watched "$youtube_video_count" --argjson high_score "$high_score" \
            --argjson video_fullscreen "$reported_fullscreen" --argjson video_duration "$duration_sec" '
            {
                media_source_present: $media_source_present,
                schema_version: $schema_version,
                event_id: $event_id,
                source_device: $source_device,
                sent_at: $sent_at,
                track: $track,
                artist: $artist,
                album: $album,
                genre: $genre,
                year: $year,
                summary: $summary,
                description: $description,
                view_count: $view_count,
                published_date: $published_date,
                subscriber_count: $subscriber_count,
                youtube_queue: $youtube_queue,
                youtube_queue_json: ({items: $youtube_queue} | tojson),
                youtube_playing_tabs: $youtube_playing_tabs,
                youtube_playing_count: ($youtube_playing_tabs | length),
                youtube_playing_tabs_json: ({items: $youtube_playing_tabs} | tojson),
                media_status: $media_status,
                media_source: $media_source,
                idle_duration: $idle_duration,
                currentTime: $currentTime,
                duration: $duration,
                playback_position_percent: $playback_position_percent,
                volume_percent: $volume_percent,
                playback_speed: $playback_speed,
                video_playing: $video_playing,
                video_fullscreen: $video_fullscreen,
                youtube_playing: $youtube_playing,
                music_app_playing: $music_app_playing,
                music_shuffle_enabled: $music_shuffle_enabled,
                music_shuffle_available: $music_shuffle_available,
                music_next_track: $music_next_track,
                total_videos_watched: $total_videos_watched,
                high_score: $high_score,
                video_duration: $video_duration,
                playlist:
                    (
                        $playlist |
                        if . == "" then "(None)" else . end
                    ),
                progress_bar_full: $progress_bar_full,
                url: $url,
                video_id: $video_id,
                thumbnail: $thumbnail,
                artwork_version: $artwork_version,
                artwork_url: $artwork_url,
                controller_artwork_url: $controller_artwork_url
            }
            '
    )
    http_code=$(
        curl -sS --connect-timeout 3 --max-time 8 --retry 2 --retry-delay 1 \
            -o "$resp_file" -w "%{http_code}" -X POST \
            -H "Content-Type: application/json" -d "$payload" "$HA_API_URL"
    )
    if [[ "$http_code" =~ ^2[0-9][0-9]$ ]]; then
        debugecho "DEBUG HA Result: Success"
        last_successful_ha_emit_epoch="$loop_now_epoch"
    else
        debugecho "DEBUG HA Result: Error - $http_code"
    fi
    last_ha_update_time_utc=$(date -u '+%Y-%m-%dT%H:%M:%S')
    last_ha_update_time_local=$(clock_now_ms)
}


# ============================================================
# CLI Helpers
# ============================================================

declare -a WRAPPED_LINES
wrap_words() {
    local text="$1"
    local max_len="$2"
    local max_lines="$3"
    local word line_index=0 i; WRAPPED_LINES=()
    for ((i=0; i<max_lines; i++)); do
        WRAPPED_LINES[i]=""
    done
    for word in $text; do
        if (( line_index < max_lines - 1 )) &&
           (( ${#WRAPPED_LINES[$line_index]} >= max_len )); then
            ((line_index++))
        fi
        WRAPPED_LINES[$line_index]="${WRAPPED_LINES[$line_index]} $word"
    done
}
print_title_lines() {
    local text="$1"
    local header="$2"
    local max_lines="${3:-4}"
    local max_len=$((59 - ${#header}))
    local i line
    wrap_words "$text" "$max_len" "$max_lines"
    if (( max_lines == 4 )) &&
       (( ${#WRAPPED_LINES[3]} > max_len )); then
        WRAPPED_LINES[3]="${WRAPPED_LINES[3]:1:$((max_len - 3))}..."
    fi
    for ((i=0; i<max_lines; i++)); do
        line="${WRAPPED_LINES[$i]# }"
        [[ -n "$line" ]] || continue
        if (( i == 0 )); then
            cecho "${header}\033[1m\033[33m${line}\033[0m"
        else
            cecho "                      \033[1m\033[33m${line}\033[0m"
        fi
    done
}
print_description_lines() {
    local text="$1"
    local header="     Description:   "
    local max_len=$((59 - ${#header}))
    local i line
    wrap_words "$text" "$max_len" 4
    if (( ${#WRAPPED_LINES[3]} > max_len )); then
        WRAPPED_LINES[3]="${WRAPPED_LINES[3]:0:$((max_len - 3))}..."
    fi
    for ((i=0; i<4; i++)); do
        line="${WRAPPED_LINES[$i]# }"
        [[ -n "$line" ]] || continue
        if (( i == 0 )); then
            cecho "\033[36m${header}  ${line}\033[0m"
        else
            cecho "\033[36m                      ${line}\033[0m"
        fi
    done
}


# ============================================================
# CLI Output
# ============================================================

emit_cli() {
    nodebug printf '\e[8;29;82t'
    nodebug printf '\033[H\033[J'
    local poll_time_seconds="${last_polled_time%%.*}"
    local ha_time_seconds="${last_ha_update_time_local%%.*}"
    nodebug printf '\033]0;NagBot NowPlaying — %s — %s\007' "$(display_media_status)" "$poll_time_seconds"
    printf '\n\n\n'
    if [[ "${meeting_state:-unknown}" == "on" ]]; then
        printf '\n\n'
        echo "                         NagBot NowPlaying"
        echo "  -------------------------------------------------------------------"
        printf '\n\n\n\n\n\n\n'
        echo "                       In a Meeting"
        printf '\n\n\n\n\n\n\n'
    elif [[ "$music_playing" == "true" ]]; then
        printf '\n\n\n'
        echo "                         Now Playing - Music"
        echo "  -------------------------------------------------------------------"
        printf '\n\n\n\n\n'
        print_title_lines "$track" "     Track:           " 2
        echo "     Artist:          $artist"; echo "     Album:           $album"; echo "     Genre:           $genre"
        [[ -n "$year" ]] && echo "     Year:            $year"
        echo "     Duration:        $currentTimehms / $duration_hms"; echo ""
        cecho "   $progress_bar_full"
        printf '\n\n\n\n'
    elif [[ "$youtube_playing" == "true" ]]; then
        echo "                         Now Playing - Video"
        echo "  -------------------------------------------------------------------"; echo ""
        local title="${track%" - YouTube"}"
        local desc="${description:-$last_known_description}"
        print_title_lines "$title" "     Title:           " 4
        echo "     Channel:         $artist"; echo "     Playlist:        $playlist_name"
        echo "     Speed:           ${playback_speed}"
        print_description_lines "$desc"
        if is_youtube_playback_url; then
            echo "     Video Binge:     Current score: $youtube_video_count"
            echo "                      High Score: $high_score"
        fi
        printf '\n\n\n\n'
        echo "                            $currentTimehms / $duration_hms"
        cecho "   $progress_bar_full"
    elif [[ "$media_status" == "Playing" ]]; then
        printf '\n\n'
        echo "                     Playing - Loading Details"
        echo "  -------------------------------------------------------------------"
        printf '\n\n\n\n'
        print_title_lines "$track" "     Title:           " 4
        echo "     Artist:          $artist"
        echo "     Source:          ${btt_app_name:-$media_source}"
        echo "     Duration:        $duration_hms"
        printf '\n\n\n\n\n'
    elif [[ "$media_status" == "Paused" ]]; then
        printf '\n\n'
        echo "                     Most Recent Media - Paused"
        echo "  -------------------------------------------------------------------"
        printf '\n\n\n\n\n'
        echo "     Status:          PAUSED for $idle_duration sec"
        local title="${last_known_track%" - YouTube"}"
        print_title_lines "$title" "     Title:           " 4
        echo "     Artist:          $last_known_artist"
        if [[ "$last_known_youtube_active" == "true" ]]; then
            echo "     Source:          Video"
        else
            echo "     Source:          Music"
        fi
        printf '\n\n\n\n\n\n'
    else
        local idle_hhmm="--:--"
        [[ -z "$idle_start_epoch" ]] ||
            idle_hhmm=$(date -r "$idle_start_epoch" "+%H:%M")
        printf '\n\n'
        echo "                            Media: Idle"
        echo "  -------------------------------------------------------------------"
        printf '\n\n\n\n\n\n\n'
        echo "                       Idle - since $idle_hhmm"
        printf '\n\n\n\n\n\n\n'
    fi
    echo "  -------------------------------------------------------------------"
    printf "     Poll %-8s | HA %-8s | Every %ss\n" \
        "$poll_time_seconds" "$ha_time_seconds" "$next_check_interval"
    printf "     Updated %s | %s\n" "$(nowplaying_updated_relative)" "${nowplaying_update_status:-Update not checked}"
    # printf "     Timing: Music %dms | Browser %dms | VLC %dms | HA %dms | Sleep %dms\n" "$profile_music_ms" "$profile_browser_ms" "$profile_vlc_ms" "$profile_ha_network_ms" "$profile_sleep_ms"
    echo "     [Return/R] Refresh     [X] Restart     [Q] Quit"
}


# ============================================================
# Initialization
# ============================================================

check_for_self_update
# The previous updater may have installed this revision before it knew
# about the sampler. Bootstrap it on the new collector's first startup too.
sampler="$CACHE_ROOT/session-display-sampler"
sampler_source="$NOWPLAYING_ROOT/scripts/session_display_sampler.swift"
sampler_installer="$NOWPLAYING_ROOT/scripts/install_session_display_sampler.sh"
if [[ -x "$sampler_installer" ]] &&
   [[ ! -x "$sampler" || "$sampler_source" -nt "$sampler" ]]; then
    "$sampler_installer" --reload-agent 9>&- || true
fi
start_media_script_broker
load_persistent_state
read_meeting_state
draw_startup_screen


# ============================================================
# Main Loop
# ============================================================

while true; do
    force_emit_this_poll="$immediate_poll_requested"
    immediate_poll_requested="false"
    loop_start_ms=$(timestamp_ms)
    loop_now_epoch=$(epoch_now)
    quicklook_media_kind=""
    previous_media_source="$media_source"; previous_media_status="$media_status"
    force_media_discovery="$force_emit_this_poll"
    read_meeting_state
    read_local_activity
    if [[ "$local_computer_active" != "true" ]]; then
        # On a real active -> inactive transition, publish one final idle media
        # edge, then stop the expensive Music/browser/VLC work. Activity itself
        # continues on the lightweight one-second loop so wake is detected fast.
        if [[ "$local_activity_changed" == "true" ]]; then
            music_playing="false"; youtube_playing="false"; media_remote_playing="false"
            media_status="Idle"; media_source=""; idle_start_epoch="$loop_now_epoch"; idle_duration=0
            force_emit_this_poll="true"
            refresh_ha_media_active_state
            emit_home_assistant
            clear
            echo "*** NagMenu NowPlaying ***"
            echo ""
            echo "     Media polling suspended: $local_activity_reason"
            echo "     Activity heartbeat remains online."
            echo "     $(meeting_status_label)"
            echo ""
            echo "     [Return/R] Refresh     [X] Restart     [Q] Quit"
        fi
        next_check_interval="$LOCAL_INACTIVE_CHECK_INTERVAL"
        check_for_self_update
        wait_for_command_or_timeout "$LOCAL_INACTIVE_CHECK_INTERVAL"
        continue
    fi
    if [[ "$local_activity_changed" == true ]]; then
        force_media_discovery=true
        music_sample=''; browser_sample=''; vlc_sample=''
        last_music_probe=-1000; last_browser_probe=-1000; last_vlc_probe=-1000
    fi
    # Even a burst of media commands cannot spin up unbounded GUI clients.
    while (( SECONDS - last_gui_poll_started < 2 )); do /bin/sleep 1; done
    last_gui_poll_started=$SECONDS
    # BTT updates the event cache, including pauses and source changes. In
    # steady state, query directly only as a periodic recovery/read-through.
    if event_info=$(jq -ce --argjson now "$loop_now_epoch" '
        select((.sampled_epoch|type)=="number" and .sampled_epoch <= $now
               and $now-.sampled_epoch < 15) | .info | select((.isPlaying|type)=="boolean")
    ' "$CACHE_ROOT/btt-media-state.json" 2>/dev/null); then
        media_remote_json="$event_info"
    elif (( SECONDS - last_media_remote_sample >= 15 )); then
        media_remote_json=$(read_media_remote_defaults)
        last_media_remote_sample=$SECONDS
    fi
    parse_media_remote_json "$media_remote_json"
    media_hint=$(jq -c '[.isPlaying,.title,.artist,.appName,.bundleIdentifier,.parentBundleIdentifier]' <<< "$media_remote_json" 2>/dev/null || true)
    if [[ -n "$media_hint" && "$media_hint" != "$last_media_hint" ]]; then
        force_media_discovery=true
        last_media_hint="$media_hint"
    fi
    # ========================================================
    # SENSOR READ — Music.app
    # ========================================================
    debugecho "DEBUG Checking Music..."
    timing_start_ms=$(timestamp_ms)
    if media_probe_due music "$last_music_probe"; then
        last_music_probe=$SECONDS
        music_json=$(read_music_sensor)
        if jq -e 'type=="object" and has("playing")' >/dev/null 2>&1 <<< "$music_json"; then
            music_sample="$music_json"; music_sample_at=$SECONDS
        fi
    fi
    music_json=$(project_media_sample "$music_sample" "$music_sample_at" music)
    parse_music_json "$music_json"
    if [[ "$previous_media_source" == music && "$previous_media_status" == Music && "$music_playing" != true ]]; then
        force_media_discovery=true
    fi
    timing_end_ms=$(timestamp_ms)
    music_poll_ms=$(( timing_end_ms - timing_start_ms ))
    debugecho "DEBUG Done checking Music."
    if [[ "$music_playing" == "true" ]]; then
        summary=""; description=""; view_count=""; published_date=""; subscriber_count=""; url=""; video_id=""; thumbnail_url=""; playlist_name=""
        debugecho "DEBUG Music playing track=$track"; debugecho "DEBUG Music playing artist=$artist"
    else
        debugecho "DEBUG Music not playing."
    fi
    # ========================================================
    # SENSOR READ — Safari / Chrome
    # ========================================================
    debugecho "DEBUG Checking browser video..."
    timing_start_ms=$(timestamp_ms)
    if [[ "$music_playing" == "true" ]]; then
        # Music.app is the authoritative active source. Avoid delaying its
        # controller response on unrelated browser/PWA inspection.
        youtube_playing="false"
    else
        if media_probe_due youtube "$last_browser_probe"; then
            last_browser_probe=$SECONDS
            browser_output="$CACHE_ROOT/browser-probe.$$.json"
            : > "$browser_output"
            bounded_osascript 10 "$NOWPLAYING_ROOT/safari_youtube_nowplaying.applescript" \
                > "$browser_output" 2>/dev/null 9>&- &
            browser_pid=$!
            # A USR1 can interrupt Bash wait without ending the child.
            while kill -0 "$browser_pid" 2>/dev/null; do
                wait "$browser_pid" 2>/dev/null || true
            done
            wait "$browser_pid" 2>/dev/null || true
            browser_pid=""
            browser_json=$(cat "$browser_output" 2>/dev/null)
            rm -f "$browser_output"
            # A timed-out probe is not evidence the browser video stopped.
            if jq -e 'type=="object" and has("playing")' >/dev/null 2>&1 <<< "$browser_json"; then
                browser_sample="$browser_json"; browser_sample_at=$SECONDS
            fi
        fi
        # A cached negative or positive result belongs to the browser, not VLC.
        if [[ "$previous_media_source" != youtube ]]; then youtube_playing=false; fi
        browser_json=$(project_media_sample "$browser_sample" "$browser_sample_at" youtube)
        [[ -z "$browser_json" ]] || parse_video_json "$browser_json" youtube
        if [[ "$previous_media_source" == youtube && "$previous_media_status" == YouTube && "$youtube_playing" != true ]]; then
            force_media_discovery=true
        fi
    fi
    timing_end_ms=$(timestamp_ms)
    browser_poll_ms=$(( timing_end_ms - timing_start_ms ))
    # ========================================================
    # SENSOR READ — VLC fallback
    # ========================================================
    vlc_poll_ms=0
    if [[ "$music_playing" != "true" && "$youtube_playing" != "true" &&
          "$btt_media_source" != "quicklook" ]]; then
        if pgrep -x "VLC" >/dev/null 2>&1; then
            debugecho "DEBUG VLC running. Checking VLC..."
            timing_start_ms=$(timestamp_ms)
            if media_probe_due vlc "$last_vlc_probe"; then
                last_vlc_probe=$SECONDS
                vlc_json=$(bounded_osascript 12 "$NOWPLAYING_ROOT/VLC_nowplaying.applescript" 2>/dev/null)
                if jq -e 'type=="object" and has("playing")' >/dev/null 2>&1 <<< "$vlc_json"; then
                    vlc_sample=$(enrich_vlc_episode_json "$vlc_json"); vlc_sample_at=$SECONDS
                fi
            fi
            vlc_json=$(project_media_sample "$vlc_sample" "$vlc_sample_at" vlc)
            # The parser replaces every field only when VLC wins selection.
            # Clearing here erased the known item on every paused VLC sample.
            [[ -z "$vlc_json" ]] || parse_video_json "$vlc_json" "vlc"
            if [[ -s "$CACHE_ROOT/vlc-playback-speed" ]]; then
                playback_speed=$(cat "$CACHE_ROOT/vlc-playback-speed")
            fi
            [[ -n "$artist" ]] || artist="VLC"
            timing_end_ms=$(timestamp_ms)
            vlc_poll_ms=$(( timing_end_ms - timing_start_ms ))
        else
            vlc_sample=''; vlc_json=''; last_vlc_probe=-1000
            debugecho "DEBUG VLC not running. Skipping VLC AppleScript."
        fi
    fi
    apply_media_remote_defaults
    # ========================================================
    # Poll completed
    # ========================================================
    last_polled_time=$(clock_now_ms)
    debugecho "DEBUG Done checking video source. youtube_playing=$youtube_playing"
    if [[ "$youtube_playing" == "true" ]]; then
        debugecho "DEBUG Video source url=$url"; debugecho "DEBUG Video source id=$video_id"
        debugecho "DEBUG Video source thumbnail=$thumbnail_url"
    elif [[ "$media_source" == "vlc" && "$music_playing" != "true" && -n "$track" ]]; then
        debugecho "DEBUG Retaining known paused VLC identity."
    else
        url=""; video_id=""; thumbnail_url=""; playlist_name=""; debugecho "DEBUG Video source not playing."
    fi
    # ========================================================
    # Derived Time / Playback Values
    # ========================================================
    normalize_ints currentTime duration_sec
    if (( duration_sec > 0 )); then
        playback_position_percent=$(( currentTime * 100 / duration_sec ))
    else
        playback_position_percent=0
    fi
    if [[ "$youtube_playing" == "true" && "$media_source" == "youtube" ]]; then
        debugecho "DEBUG Video playing. Running binge tracker."
        binge_watch_tracker "$loop_now_epoch"
    fi
    debugecho "DEBUG Binge info: vid='${video_id:-}' pct=${playback_position_percent:-0} t=${currentTime:-0} dur=${duration_sec:-0}"
    printf -v currentTimehms '%02d:%02d' $(( currentTime / 60 )) $(( currentTime % 60 ))
    printf -v duration_hms '%02d:%02d' $(( duration_sec / 60 )) $(( duration_sec % 60 ))
    build_progress_bar "$playback_position_percent"
    refresh_media_source_presence
    normalize_state "$loop_now_epoch"
    choose_check_interval
    current_calendar_year=$(date '+%Y')
    if [[ ! "$year" =~ ^[0-9]{4}$ ]] || (( 10#$year < 1900 || 10#$year > current_calendar_year + 1 )); then
        year=""
    fi
    debugecho "DEBUG Polling status=$media_status idle=${idle_duration}s next=${next_check_interval}s"
    if [[ "$media_status" == "Music" ||
          "$media_status" == "YouTube" ||
          "$media_status" == "Playing" ]]; then
        debugecho "DEBUG Snapshotting last known media"
        snapshot_last_known_media
    fi
    # ========================================================
    # DRAW UI FIRST
    # ========================================================
    emit_cli
    # ========================================================
    # HA / Network effects AFTER local UI draw
    # ========================================================
    ha_start_ms=$(timestamp_ms)
    refresh_ha_media_active_state
    debugecho "DEBUG NowPlaying: $track | $artist"
    if should_emit; then
        emit_artwork
        emit_home_assistant
    fi
    ha_end_ms=$(timestamp_ms)
    ha_network_ms=$(( ha_end_ms - ha_start_ms ))
    # Keep a global URL/title inventory warm without adding browser enumeration
    # to command latency or the metadata critical path. Only this loop launches
    # the writer; the writer itself uses a lock and atomic rename.
    if [[ -n "$inventory_pid" ]] && ! kill -0 "$inventory_pid" 2>/dev/null; then
        wait "$inventory_pid" 2>/dev/null || true
        inventory_pid=""
    fi
    if [[ "$media_status" != Music && "$media_status" != YouTube && "$media_source" == youtube &&
          -n "$resume_source_url" && "$idle_duration" -lt 900 ]]; then
        # A retained browser resume card should vanish promptly on tab close.
        browser_inventory_interval=6
    elif [[ "$media_status" == "Idle" ]]; then
        browser_inventory_interval="$BROWSER_INVENTORY_IDLE_INTERVAL"
    else
        browser_inventory_interval="$BROWSER_INVENTORY_ACTIVE_INTERVAL"
    fi
    if [[ -z "$inventory_pid" ]] && (( loop_now_epoch - last_browser_inventory >= browser_inventory_interval )); then
        "$NOWPLAYING_ROOT/refresh_browser_cache.sh" >/dev/null 2>&1 9>&- &
        inventory_pid=$!
        last_browser_inventory="$loop_now_epoch"
    fi
    # ========================================================
    # Cache Cleanup
    # ========================================================
    if (( loop_now_epoch - last_cache_cleanup > CACHE_CLEANUP_INTERVAL )); then
        cleanup_cache
        last_cache_cleanup="$loop_now_epoch"
    fi
    # Avoid restarting while media is active. Startup checks still happen before
    # the first poll, and periodic checks wait for the next idle cycle.
    if [[ "$media_status" == "Idle" ]]; then
        check_for_self_update
    fi
    # ========================================================
    # Finish Profiling This Loop
    # ========================================================
    loop_end_ms=$(timestamp_ms)
    loop_work_ms=$(( loop_end_ms - loop_start_ms ))
    profile_music_ms="$music_poll_ms"; profile_browser_ms="$browser_poll_ms"; profile_vlc_ms="$vlc_poll_ms"
    profile_ha_network_ms="$ha_network_ms"
    # The selected interval is the target start-to-start cadence. Previously
    # it was added after all poll work, turning a 3-second interval into 30+
    # seconds whenever a browser scan was slow.
    sleep_ms=$(python3 - "$next_check_interval" "$loop_work_ms" <<'PY'
import sys
target_ms = float(sys.argv[1]) * 1000
work_ms = int(sys.argv[2])
print(max(0, round(target_ms - work_ms)))
PY
)
    [[ "$immediate_poll_requested" == "true" ]] && sleep_ms=0
    profile_sleep_ms="$sleep_ms"
    if (( sleep_ms > 0 )); then
        sleep_seconds="$(python3 - "$sleep_ms" <<'PY'
import sys
print(int(sys.argv[1]) / 1000)
PY
)"
        wait_for_command_or_timeout "$sleep_seconds"
    fi
done
