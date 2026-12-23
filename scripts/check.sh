#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP_CHECK="$(mktemp -d)"
trap 'rm -rf "$TMP_CHECK"' EXIT
bash -n "$ROOT/NowPlaying.sh" "$ROOT/config.example.sh" "$ROOT/scripts/check.sh" "$ROOT/scripts/update.sh" "$ROOT/scripts/self_update.sh" "$ROOT/media_command.sh" "$ROOT/scripts/nagbot_computer_agent.sh" "$ROOT/scripts/nca_plugins/session_state.sh"
for name in safari_youtube_nowplaying VLC_nowplaying open_youtube_window next_youtube_video browser_inventory youtube_control youtube_target_command; do
    # Resolving VLC's scripting dictionary can launch VLC even without running
    # the compiled script. Never open a media app merely to validate a change.
    if [[ "$name" == VLC_nowplaying ]] && ! pgrep -x VLC >/dev/null 2>&1; then
        echo "Skipped VLC AppleScript compilation: VLC is not already running."
        continue
    fi
    osacompile -o "$TMP_CHECK/$name.scpt" "$ROOT/$name.applescript"
done
python3 "$ROOT/tests/check_playback.py"
python3 "$ROOT/tests/check_applescript_media_hosts.py"
python3 "$ROOT/tests/check_exact_youtube.py"
python3 "$ROOT/tests/check_youtube_dispatch.py"
zsh -n "$ROOT/youtube_exact_action.sh"
python3 "$ROOT/tests/check_shell.py"
python3 "$ROOT/tests/check_volume_read.py"
python3 "$ROOT/tests/check_microphone_read.py"
python3 "$ROOT/tests/check_meeting_status.py"
python3 "$ROOT/tests/check_browser_display.py"
python3 "$ROOT/tests/check_vlc_episode.py"
python3 "$ROOT/tests/check_lock.py"
python3 "$ROOT/tests/check_instance_race.py"
python3 "$ROOT/tests/check_next_youtube.py"
python3 "$ROOT/tests/check_browser_cache.py"
python3 "$ROOT/tests/check_fullscreen_target.py"
python3 "$ROOT/tests/check_youtube_target.py"
python3 "$ROOT/tests/check_dock_display_pause.py"
python3 "$ROOT/tests/check_media_remote_fast_path.py"
python3 "$ROOT/tests/check_self_update.py"
python3 -m py_compile "$ROOT/scripts/install_btt_fast_paths.py" "$ROOT/scripts/install_btt_exact_youtube.py" "$ROOT/scripts/install_btt_conflict_actions.py"
bash -n "$ROOT/scripts/install_session_display_sampler.sh"
python3 "$ROOT/tests/check_session_probe.py"
python3 "$ROOT/tests/check_persistent_media_poll.py"
python3 "$ROOT/tests/test_computer_agent_heartbeat.py"
python3 "$ROOT/tests/check_dock_display_pause_mini.py"
python3 "$ROOT/tests/check_youtube_episode_metadata.py"
echo "All checks passed (no Home Assistant requests sent)."
