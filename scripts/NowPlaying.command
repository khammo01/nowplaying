#!/bin/zsh

root="$HOME/NowPlaying"
cache="$root/cache"
wrapper_pid_file="$cache/nowplaying-window.pid"
restart_request="$cache/nowplaying-restart.request"
user_stopped="$cache/nowplaying-user-stopped"

mkdir -p "$cache"
# A directly launched collector also owns this kernel lock. Do nothing even
# when it has no wrapper PID, before touching Terminal windows or user state.
exec 9>"$root/.nowplaying-instance.lock"
if ! /usr/bin/perl -MFcntl=:flock -e 'flock(STDIN, LOCK_EX | LOCK_NB) or exit 1' <&9; then
  print 'NowPlaying is already running.'
  exit 0
fi
exec 9>&-
# All launchers converge here. A duplicate window must not replace the owner PID
# or wait around to become an accidental second publisher later.
exec 8>"$root/.nowplaying-window.lock"
if ! /usr/bin/perl -MFcntl=:flock -e 'flock(STDIN, LOCK_EX | LOCK_NB) or exit 1' <&8; then
  print 'NowPlaying is already running in another window.'
  exit 0
fi
existing_pid="$(cat "$wrapper_pid_file" 2>/dev/null)"
if [[ "$existing_pid" == <-> && "$existing_pid" != "$$" ]] && kill -0 "$existing_pid" 2>/dev/null; then
  print 'NowPlaying is already running in another window.'
  exit 0
fi
# Only a genuinely new owner may clean up completed dedicated windows.
# Preserve the current Terminal, all mixed-tab windows, and all busy windows.
current_tty=$(/usr/bin/tty 2>/dev/null || true)
if [[ "$current_tty" == /dev/* ]]; then
  /usr/bin/osascript "$root/scripts/close_stale_nowplaying_windows.applescript" "$current_tty" >/dev/null 2>&1 || true
fi
rm -f "$user_stopped"
print -r -- "$$" >| "$wrapper_pid_file"
printf '\033[r\033]0;NagBot NowPlaying\007'
stty echo 2>/dev/null

cleanup() {
  [[ "$(cat "$wrapper_pid_file" 2>/dev/null)" == "$$" ]] && rm -f "$wrapper_pid_file"
}
trap cleanup EXIT
trap ':' INT

while true; do
  /bin/bash "$root/NowPlaying.sh" 8>&-
  exit_code=$?
  [[ -e "$user_stopped" ]] && exit 0
  printf '\nNowPlaying stopped (status %d).\n' "$exit_code"
  printf 'Press Return to start it again, or Q then Return to quit: '
  request_seen="$(cat "$restart_request" 2>/dev/null)"
  while true; do
    if IFS= read -r -t 1 answer; then
      case "${answer:l}" in
        q|quit|exit)
          : >| "$user_stopped"
          exit 0
          ;;
        *) break ;;
      esac
    fi
    request_now="$(cat "$restart_request" 2>/dev/null)"
    if [[ -n "$request_now" && "$request_now" != "$request_seen" ]]; then
      break
    fi
  done
done
