-- Keep legacy callers on the same serialized, rate-limited native probe.
-- The worker also publishes to BTT with a deadline; do not issue another
-- unbounded AppleEvent here.

on run
	set muteState to "unknown"
	try
		set homePath to POSIX path of (path to home folder)
		set muteState to do shell script "/usr/bin/python3 " & quoted form of (homePath & "NowPlaying/microphone_mute_read.py")
	end try
	if muteState is not "muted" and muteState is not "unmuted" then set muteState to "unknown"
	return muteState
end run
